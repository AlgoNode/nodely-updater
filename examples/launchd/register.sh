#!/bin/bash
# Register a prepared system LaunchDaemon after checking as the scheduled user.
set -euo pipefail
[[ $EUID == 0 && $(uname -s) == Darwin ]] || { echo 'Run as root on macOS' >&2; exit 1; }
[[ $# == 1 || ( $# == 2 && $2 == --force ) ]] || { echo 'Usage: register.sh /absolute/path/to/prepared.plist [--force]' >&2; exit 2; }
plist=$1
[[ $plist == /* ]] || exit 2
root=$(cd -P -- "$(dirname -- "$0")/../.." && pwd)
# shellcheck source=/dev/null
source "$root/updater.sh"
# shellcheck disable=SC2034
os=Darwin
die() { echo "$*" >&2; exit 1; }
trusted_path "$plist"
entry() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist"; }
[[ $(entry Label) == org.nodely.updater && $(entry ProgramArguments:0) == /bin/bash && $(entry ProgramArguments:1) == "$root/updater.sh" && $(entry ProgramArguments:2) == apply ]] || die 'unexpected launchd program, action or label'
cfg=$(entry ProgramArguments:3)
user=$(entry UserName 2>/dev/null || echo root)
job_path=$(entry EnvironmentVariables:PATH)
sudo -n -H -u "$user" env PATH="$job_path" "$root/updater.sh" scheduler-preflight "$cfg" ${2:+"$2"}
dest=/Library/LaunchDaemons/org.nodely.updater.plist
if [[ -e $dest || -L $dest ]]; then cmp -s "$plist" "$dest" || die 'existing launch daemon differs'; else install -o root -g wheel -m 644 "$plist" "$dest"; fi
if ! launchctl print system/org.nodely.updater >/dev/null 2>&1; then launchctl bootstrap system "$dest"; fi
