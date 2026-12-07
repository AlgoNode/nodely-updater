#!/bin/bash
# Register a prepared system LaunchDaemon after checking as the scheduled user.
set -euo pipefail
[[ $EUID == 0 && $(uname -s) == Darwin ]] || { echo 'Run as root on macOS' >&2; exit 1; }
force=()
if [[ ${!#:-} == --force ]]; then force=(--force); set -- "${@:1:$#-1}"; fi
[[ $# == 0 || ( $# == 1 && $1 == /* ) ]] || { echo 'Usage: register.sh [absolute-prepared.plist] [--force]' >&2; exit 2; }
root=$(cd -P -- "$(dirname -- "$0")/../.." && pwd)
# shellcheck source=/dev/null
source "$root/updater.sh"
# shellcheck disable=SC2034
os=Darwin
# shellcheck source=lib/terminal.sh
source "$root/lib/terminal.sh"
use_terminal
# shellcheck disable=SC2034 # consumed by require_tools
offer_packages=true
die() { terminal_error "$@"; }
terminal_line '🔎' 'NodeUp · install launchd scheduler'
terminal_line '🧰' 'Checking scheduler installation tools'
require_tools jq /usr/libexec/PlistBuddy sudo env install cmp launchctl
dest=/Library/LaunchDaemons/org.nodely.updater.plist
if (( $# )); then
    plist=$1
else
    cfg=$("$root/updater.sh" select-node)
    trusted_path "$cfg"
    if [[ -e $dest || -L $dest ]]; then
        trusted_path "$dest"
        [[ $(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:3' "$dest") == "$cfg" ]] || die 'existing launch daemon targets another configuration'
        plist=$dest
    else
        template=$root/examples/launchd/org.nodely.updater.plist
        trusted_path "$template"
        tmp=$(mktemp -d /private/tmp/nodeup-job.XXXXXXXX); trap 'rm -rf "$tmp"' EXIT
        plist=$(cd -P "$tmp" && pwd)/job.plist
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
entry() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist"; }
[[ $(entry Label) == org.nodely.updater && $(entry ProgramArguments:0) == /bin/bash && $(entry ProgramArguments:1) == "$root/updater.sh" && $(entry ProgramArguments:2) == apply ]] || die 'unexpected launchd program, action or label'
cfg=$(entry ProgramArguments:3)
user=$(entry UserName 2>/dev/null || echo root)
job_path=$(entry EnvironmentVariables:PATH)
sudo -n -H -u "$user" env PATH="$job_path" "$root/updater.sh" scheduler-preflight --onboard "$cfg" ${force[@]+"${force[@]}"}
if [[ -e $dest || -L $dest ]]; then cmp -s "$plist" "$dest" || die 'existing launch daemon differs'; else install -o root -g wheel -m 644 "$plist" "$dest"; fi
if ! launchctl print system/org.nodely.updater >/dev/null 2>&1; then launchctl bootstrap system "$dest"; fi
terminal_line '✅' 'Scheduler installed and active'
