#!/bin/bash
# Register a prepared system LaunchDaemon after checking as the scheduled user.
set -euo pipefail
export LC_ALL=C
[[ $EUID == 0 && $(uname -s) == Darwin ]] || { echo 'Run as root on macOS' >&2; exit 1; }
# sudo keeps the caller's PATH, where Homebrew's user-owned tools can come first: root uses the system's own.
PATH=/usr/bin:/bin:/usr/sbin:/sbin${PATH:+:$PATH}; export PATH
mode=install suffix=''
while (( $# )); do
    case $1 in
        --refresh|--uninstall)
            [[ $mode == install ]] || { echo 'Choose refresh or uninstall' >&2; exit 2; }
            mode=${1#--}; shift;;
        --instance)
            [[ -z $suffix && ${2:-} =~ ^[a-z][a-z0-9-]{0,31}$ ]] ||
                { echo 'Supply one instance name of 1-32 lowercase letters, digits or hyphens, starting with a letter' >&2; exit 2; }
            suffix=-$2; shift 2;;
        *) break;;
    esac
done
selected_config=''
if [[ ${1:-} == --config ]]; then
    [[ ${2:-} == /* && $mode != uninstall ]] || { echo 'Expected absolute profile path' >&2; exit 2; }
    selected_config=$2; shift 2
fi
force=()
if [[ ${!#:-} == --force ]]; then force=(--force); set -- "${@:1:$#-1}"; fi
[[ $# == 0 || ( $# == 1 && $1 == /* ) ]] || { echo 'Usage: register.sh [--refresh|--uninstall] [--instance NAME] [--config PROFILE | absolute-prepared.plist] [--force]' >&2; exit 2; }
root=$(cd -P -- "$(dirname -- "$0")/../.." && pwd)
# shellcheck source=/dev/null
source "$root/updater.sh"
# shellcheck disable=SC2034
os=Darwin
# shellcheck source=lib/terminal.sh
source "$root/lib/terminal.sh"
use_terminal register
# shellcheck disable=SC2034 # consumed by require_tools
offer_packages=true
die() { terminal_error "$@"; }
terminal_line '🔎' 'NodeUp · install launchd scheduler'
terminal_line '🧰' 'Checking scheduler installation tools'
require_tools jq /usr/libexec/PlistBuddy sudo env install cmp launchctl
label=org.nodely.updater$suffix
dest=/Library/LaunchDaemons/$label.plist
managed='/Library/Application Support/Nodely Updater/scheduler'$suffix
trusted_path "$root/lib/scheduler-files.sh"
source "$root/lib/scheduler-files.sh"
trusted_path "$root/lib/sources.sh"
# shellcheck source=/dev/null
source "$root/lib/sources.sh"
if [[ -e $managed || -L $managed ]]; then trusted_path "$managed"; fi
if [[ $mode == uninstall ]]; then
    [[ $# == 0 && -f $managed/base.plist ]] || die 'no managed launch daemon to uninstall'
    if launchctl print "system/$label" > /dev/null 2>&1; then
        if launchctl print "system/$label" | grep -Eq '^[[:space:]]*state = running'; then die 'retry after the current apply finishes'; fi
        launchctl bootout "system/$label"
    fi
    scheduler_remove "$dest" "$managed/base.plist"
    rm -f "$managed/base.plist"; rmdir "$managed"; exit 0
fi
require_tools plutil dscacheutil
scratch=$(mktemp -d /private/tmp/nodeup-job.XXXXXXXX); trap 'rm -rf "$scratch"' EXIT
if (( $# )); then
    [[ -z $selected_config ]] || die 'choose a prepared plist or --config'
    plist=$1
else
    if [[ -n $selected_config ]]; then cfg=$selected_config
    elif [[ $mode == refresh && -f $managed/base.plist ]]; then cfg=$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:3' "$managed/base.plist")
    elif [[ -n $suffix ]]; then die 'supply --config PROFILE or a prepared plist for this instance'
    else cfg=$("$root/updater.sh" select-node); fi
    trusted_path "$cfg"
    if [[ $mode != refresh && ( -e $dest || -L $dest ) ]]; then
        trusted_path "$dest"
        [[ $(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:3' "$dest") == "$cfg" ]] || die 'existing launch daemon targets another configuration'
        plist=$dest
    else
        template=$root/examples/launchd/org.nodely.updater.plist
        trusted_path "$template"
        plist=$scratch/job.plist
        cp "$template" "$plist"
        plutil -replace Label -string "$label" "$plist"
        args=$(plutil -extract ProgramArguments json -o - "$template" |
            jq -ce --arg updater "$root/updater.sh" --arg config "$cfg" '.[1]=$updater | .[3]=$config')
        plutil -replace ProgramArguments -json "$args" "$plist"
        log_path=/var/log/nodely-updater$suffix.log
        adapter=$(jq -er .adapter "$cfg")
        controller=$(jq -er .controller "$cfg")
        job_path=/usr/bin:/bin:/usr/sbin:/sbin
        if [[ $adapter == brew || ( $adapter == archive && $controller == goal ) ]]; then
            data=$(jq -er .data_dir "$cfg")
            uid=$(stat -Lf %u "$data")
            user=$(id -nu "$uid")
            user_home=$(dscacheutil -q user -a uid "$uid" | awk '/^dir: / {sub(/^dir: /,""); print; exit}')
            [[ $user_home == /* ]] || die 'cannot resolve scheduled user home directory'
            # Rotation requires write access to the log's parent directory.
            if [[ $uid != 0 ]]; then log_path=$user_home/nodely-updater$suffix.log; fi
            plutil -insert UserName -string "$user" "$plist"
            plutil -insert EnvironmentVariables.HOME -string "$user_home" "$plist"
            if [[ $adapter == brew ]]; then
                [[ $uid != 0 ]] || die 'Homebrew needs its installation owner'
                bin=$(jq -er .binary_dir "$cfg")
                prefix=${bin%/opt/algorand/bin}
                [[ $prefix != "$bin" && -x $prefix/bin/brew ]] || die 'use a prepared plist for a custom Homebrew PATH'
                job_path=$job_path:$prefix/bin
            fi
        fi
        launchd_set_log "$plist" "$log_path"
        # hash -r: Bash 3.2 answers with the jq it ran last and ignores a PATH given to one lookup.
        if ! (PATH=$job_path; hash -r; command -v jq) >/dev/null; then
            jq_path=$(command -v jq)
            # The PATH of a root job is checked below, for prepared and saved plists too.
            if [[ ${uid:-0} == 0 ]]; then jq_path=$(resolved_tool "$jq_path"); fi
            job_path=$job_path:${jq_path%/*}
        fi
        plutil -replace EnvironmentVariables.PATH -string "$job_path" "$plist"
    fi
fi
trusted_path "$plist"
proposed=$plist
if [[ $proposed == "$dest" && -f $managed/base.plist ]]; then proposed=$managed/base.plist; fi
if [[ -f $dest && ! -L $dest && -f $managed/base.plist && ! -L $managed/base.plist ]] &&
   ! cmp -s "$managed/base.plist" "$dest" && ! cmp -s "$managed/base.plist" "$proposed"; then
    # Plist editors can rewrite every line. Merge dictionary keys, treating
    # arrays (including ProgramArguments and triggers) as indivisible values.
    for source_plist in "$dest" "$managed/base.plist" "$proposed"; do
        plutil -convert json -o - "$source_plist"; echo
    done > "$scratch/inputs"
    scheduler_merge_plist "$scratch/inputs" > "$scratch/merged.json" || die 'conflicting scheduler edits in launch daemon'
    plutil -convert xml1 -o "$scratch/merged.plist" "$scratch/merged.json"
else scheduler_stage "$dest" "$managed/base.plist" "$proposed" "$scratch/merged.plist"; fi
plist=$scratch/merged.plist
entry() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist"; }
[[ $(entry Label) == "$label" && $(entry ProgramArguments:0) == /bin/bash && $(entry ProgramArguments:1) == "$root/updater.sh" && $(entry ProgramArguments:2) == apply ]] || die 'unexpected launchd program, action or label'
cfg=$(entry ProgramArguments:3)
for saved in '/Library/Application Support/Nodely Updater/scheduler'{,-*}/base.plist; do
    [[ -f $saved ]] || continue
    trusted_path "$saved"
    previous=$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:3' "$saved")
    if [[ $saved == "$managed/base.plist" ]]; then
        [[ $previous == "$cfg" ]] || die 'existing scheduler targets another profile'
    elif [[ $previous == "$cfg" || $previous -ef $cfg ]]; then
        die 'profile already scheduled under another instance'
    fi
done
user=$(entry UserName 2>/dev/null || echo root)
job_path=$(entry EnvironmentVariables:PATH)
if [[ $(id -u "$user") == 0 ]]; then
    problem=$(root_job_path_problem "$job_path")
    [[ -z $problem ]] || die "a root job cannot use PATH $job_path: $problem. Rerun the install command, or prepare a plist with root-owned folders only"
fi
sudo -n -H -u "$user" env PATH="$job_path" "$root/updater.sh" scheduler-preflight --onboard "$cfg" ${force[@]+"${force[@]}"}
if ! cmp -s "$plist" "$dest"; then
    if launchctl print "system/$label" >/dev/null 2>&1; then
        if launchctl print "system/$label" | grep -Eq '^[[:space:]]*state = running'; then die 'retry refresh after the current apply finishes'; fi
        launchctl bootout "system/$label"
    fi
    install -o root -g wheel -m 644 "$plist" "$dest"
fi
mkdir -p "$managed"; trusted_path "$managed"
if [[ $proposed != "$managed/base.plist" ]]; then install -m 600 "$proposed" "$managed/base.plist"; fi
if ! launchctl print "system/$label" >/dev/null 2>&1; then launchctl bootstrap system "$dest"; fi
if [[ $mode == install ]]; then
    sudo -n -H -u "$user" env PATH="$job_path" "$root/updater.sh" scheduler-installed "$cfg" || :
fi
terminal_line '✅' 'Scheduler installed and active'
