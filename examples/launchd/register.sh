#!/bin/bash
# Register a prepared system LaunchDaemon after checking as the scheduled user.
set -euo pipefail
[[ $EUID == 0 && $(uname -s) == Darwin ]] || { echo 'Run as root on macOS' >&2; exit 1; }
mode=install
case ${1:-} in --refresh|--uninstall) mode=${1#--}; shift;; esac
force=()
if [[ ${!#:-} == --force ]]; then force=(--force); set -- "${@:1:$#-1}"; fi
[[ $# == 0 || ( $# == 1 && $1 == /* ) ]] || { echo 'Usage: register.sh [--refresh|--uninstall] [absolute-prepared.plist] [--force]' >&2; exit 2; }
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
dest=/Library/LaunchDaemons/org.nodely.updater.plist
managed='/Library/Application Support/Nodely Updater/scheduler'
trusted_path "$root/lib/scheduler-files.sh"
source "$root/lib/scheduler-files.sh"
if [[ -e $managed || -L $managed ]]; then trusted_path "$managed"; fi
if [[ $mode == uninstall ]]; then
    [[ $# == 0 && -f $managed/base.plist ]] || die 'no managed launch daemon to uninstall'
    if launchctl print system/org.nodely.updater > /dev/null 2>&1; then
        if launchctl print system/org.nodely.updater | grep -Eq '^[[:space:]]*state = running'; then die 'retry after the current apply finishes'; fi
        launchctl bootout system/org.nodely.updater
    fi
    scheduler_remove "$dest" "$managed/base.plist"
    rm -f "$managed/base.plist"; rmdir "$managed"; exit 0
fi
scratch=$(mktemp -d /private/tmp/nodeup-job.XXXXXXXX); trap 'rm -rf "$scratch"' EXIT
if (( $# )); then
    plist=$1
else
    if [[ $mode == refresh && -f $managed/base.plist ]]; then cfg=$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:3' "$managed/base.plist")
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
        args=$(plutil -extract ProgramArguments json -o - "$template" |
            jq -ce --arg updater "$root/updater.sh" --arg config "$cfg" '.[1]=$updater | .[3]=$config')
        plutil -replace ProgramArguments -json "$args" "$plist"
        adapter=$(jq -er .adapter "$cfg")
        controller=$(jq -er .controller "$cfg")
        job_path=/usr/bin:/bin:/usr/sbin:/sbin
        if [[ $adapter == brew || ( $adapter == archive && $controller == goal ) ]]; then
            data=$(jq -er .data_dir "$cfg")
            uid=$(stat -Lf %u "$data")
            user=$(id -nu "$uid")
            user_home=$(dscacheutil -q user -a uid "$uid" | awk '/^dir: / {sub(/^dir: /,""); print; exit}')
            [[ $user_home == /* ]] || die 'cannot resolve scheduled user home directory'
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
        if ! PATH=$job_path command -v jq >/dev/null; then
            jq_path=$(command -v jq)
            if [[ ${uid:-0} == 0 ]]; then trusted_path "$jq_path"; fi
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
[[ $(entry Label) == org.nodely.updater && $(entry ProgramArguments:0) == /bin/bash && $(entry ProgramArguments:1) == "$root/updater.sh" && $(entry ProgramArguments:2) == apply ]] || die 'unexpected launchd program, action or label'
cfg=$(entry ProgramArguments:3)
user=$(entry UserName 2>/dev/null || echo root)
job_path=$(entry EnvironmentVariables:PATH)
sudo -n -H -u "$user" env PATH="$job_path" "$root/updater.sh" scheduler-preflight --onboard "$cfg" ${force[@]+"${force[@]}"}
if ! cmp -s "$plist" "$dest"; then
    if launchctl print system/org.nodely.updater >/dev/null 2>&1; then
        if launchctl print system/org.nodely.updater | grep -Eq '^[[:space:]]*state = running'; then die 'retry refresh after the current apply finishes'; fi
        launchctl bootout system/org.nodely.updater
    fi
    install -o root -g wheel -m 644 "$plist" "$dest"
fi
mkdir -p "$managed"; trusted_path "$managed"
if [[ $proposed != "$managed/base.plist" ]]; then install -m 600 "$proposed" "$managed/base.plist"; fi
if ! launchctl print system/org.nodely.updater >/dev/null 2>&1; then launchctl bootstrap system "$dest"; fi
if [[ $mode == install ]]; then
    sudo -n -H -u "$user" env PATH="$job_path" "$root/updater.sh" scheduler-installed "$cfg" || :
fi
terminal_line '✅' 'Scheduler installed and active'
