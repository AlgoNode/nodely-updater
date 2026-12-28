#!/bin/bash
# Exercise the registrar in a disposable scheduler environment (CI runner).
# It refuses to touch a pre-existing NodeUp job, profile or baseline.
set -euo pipefail
umask 022
((EUID==0)) || { echo 'Run in a disposable host job as root' >&2; exit 2; }
src=$(cd "$(dirname "$0")/.." && pwd -P)
tmp=$(mktemp -d /tmp/nodeup-scheduler.XXXXXXXX); tmp=$(cd -P "$tmp" && pwd); chmod 755 "$tmp"
dest=$tmp/src
mkdir -p "$dest/lib" "$dest/examples" "$tmp/data"
cp -R "$src/examples/systemd" "$src/examples/launchd" "$dest/examples/"
cp "$src/lib/scheduler-files.sh" "$src/lib/terminal.sh" "$src/lib/sources.sh" "$dest/lib/"
cp "$src/install-scheduler.sh" "$dest/"
# Isolate only node selection and preflight; use the actual registrar and OS scheduler.
sed '/^set -Eeuo/,$d' "$src/updater.sh" > "$dest/updater.sh"
cat >> "$dest/updater.sh" <<'STUB'
case $1 in
    select-node) printf '%s/node.json\n' "${0%/src/updater.sh}";;
    scheduler-preflight) [[ $2 == --onboard && -f $3 ]];;
    scheduler-installed) [[ -f $2 ]] && echo installed >> "${2%/*}/events";;
    # B127: a poll before the updater lock, like the real splay: SIGTERM ends it at once.
    apply) if [[ -e ${2%/*}/splay ]]; then trap 'exit 143' TERM; sleep 290 & wait $!; fi;;
    *) exit 2;;
esac
STUB
chmod 755 "$dest/updater.sh"
jq -n --arg d "$tmp/data" '{adapter:"archive",controller:"goal",data_dir:$d,health_timeout:600}' > "$tmp/node.json"
case $(uname -s) in
    Linux)
        reg=$dest/install-scheduler.sh; live=/etc/systemd/system/nodely-updater.service
        baseline=/var/lib/nodely-updater-scheduler
        [[ ! -e $live && ! -e $baseline && ! -e /etc/systemd/system/nodely-updater.timer ]]
        ;;
    Darwin)
        reg=$dest/examples/launchd/register.sh; live=/Library/LaunchDaemons/org.nodely.updater.plist
        baseline='/Library/Application Support/Nodely Updater/scheduler'
        [[ ! -e $live && ! -e $baseline ]] && ! launchctl print system/org.nodely.updater >/dev/null 2>&1 || exit 1
        ;;
esac
for backup in "$live".saved.*; do [[ ! -e $backup && ! -L $backup ]] || exit 1; done
instance=qa$$
if [[ $(uname -s) == Linux ]]; then
    other_live=/etc/systemd/system/nodely-updater-$instance.service
    other_config=("$tmp/other/node.json")
else
    other_live=/Library/LaunchDaemons/org.nodely.updater-$instance.plist
    other_config=(--config "$tmp/other/node.json")
fi
[[ ! -e $other_live && ! -e $baseline-$instance ]]
trap 'if [[ -d $baseline-$instance ]]; then "$reg" --instance "$instance" --uninstall || :; fi; if [[ -d $tmp/legacy-state && ! -e $baseline ]]; then mv "$tmp/legacy-state" "$baseline"; fi; if [[ -d $baseline ]]; then "$reg" --uninstall || :; fi; rm -rf "$tmp"' EXIT
"$reg"
[[ $(cat "$tmp/events") == installed ]]
if [[ $(uname -s) == Darwin ]]; then
    # B112: exactly eight arguments, the last the root job's log (macOS 26 plutil inserted a ninth).
    [[ $(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:7' "$live") == /var/log/nodely-updater.log ]]
    if /usr/libexec/PlistBuddy -c 'Print :ProgramArguments:8' "$live" >/dev/null 2>&1; then exit 1; fi
fi
mkdir "$tmp/other" "$tmp/other/data"
jq --arg d "$tmp/other/data" '.data_dir=$d' "$tmp/node.json" > "$tmp/other/node.json"
cp "$live" "$tmp/original"
"$reg" --instance "$instance" "${other_config[@]}"
[[ -f $other_live && -d $baseline-$instance ]]
"$reg" --instance "$instance" --refresh
"$reg" --instance "$instance" --uninstall
[[ ! -e $other_live && ! -e $baseline-$instance ]]
cmp "$live" "$tmp/original"
if [[ $(uname -s) == Linux ]]; then
    sed -i '/^Description=/a Documentation=https://fixture.invalid/operator' "$live"
    # Recreate an installation made by the preceding registrar, which stored
    # no baseline and wrote a fixed timeout. Keep the operator's unit edit.
    mv "$baseline" "$tmp/legacy-state"
    sed -i 's/^TimeoutStartSec=.*/TimeoutStartSec=45min/' "$live"
    jq '.health_timeout=9000' "$tmp/node.json" > "$tmp/new"; mv "$tmp/new" "$tmp/node.json"
    "$reg" --refresh
    rm -rf "$tmp/legacy-state"
    grep -Fxq 'TimeoutStartSec=11100s' "$live"
    grep -Fxq 'Documentation=https://fixture.invalid/operator' "$live"
    systemctl is-enabled nodely-updater.timer
else
    # PlistBuddy reformats the document; preserve its equivalent structure when
    # refreshing a prepared definition with a new scheduling field.
    cp "$live" "$tmp/prepared"
    plutil -replace StandardErrorPath -string "$tmp/updated.err" "$tmp/prepared"
    /usr/libexec/PlistBuddy -c 'Add :Nice integer 3' "$live"
    "$reg" --refresh "$tmp/prepared"
    [[ $(/usr/libexec/PlistBuddy -c 'Print :Nice' "$live") == 3 && $(/usr/libexec/PlistBuddy -c 'Print :StandardErrorPath' "$live") == "$tmp/updated.err" ]]
fi
"$reg" --uninstall
[[ $(cat "$tmp/events") == installed ]]
[[ ! -e $live && ! -e $baseline ]]
for backup in "$live".saved.*; do [[ -f $backup ]]; cp "$backup" "$tmp/saved"; rm "$backup"; done
[[ -s $tmp/saved && -f $tmp/node.json ]]
echo 'PASS scheduler installed without arguments, refreshed operator settings and saved customizations on removal'

# B127: --uninstall right after an install, on the real scheduler. The new job's first poll runs and has not taken the
# updater lock (launchd: RunAtLoad and the splay; systemd: a poll that has just started). lib/uninstall.sh takes the
# lock, stops that poll and removes the job, instead of refusing until the poll ends.
touch "$tmp/splay"
"$reg"
if [[ $(uname -s) == Linux ]]; then systemctl start --no-block nodely-updater.service; fi
poll_running() {
    if [[ $(uname -s) == Linux ]]; then [[ $(systemctl show --property=ActiveState --value nodely-updater.service) == activating ]]
    else
        local job
        job=$(launchctl print system/org.nodely.updater 2>/dev/null) && grep -Eq '^[[:space:]]*state = running' <<< "$job"
    fi
}
for _ in $(seq 60); do poll_running && break; sleep 0.5; done
poll_running || { echo 'FAIL the first poll is not running'; exit 1; }
install -d -m 700 "$tmp/state"; : > "$tmp/state/lock"
started=$SECONDS
(
    source=$src
    # shellcheck source=lib/uninstall.sh
    source "$src/lib/uninstall.sh"
    source=$dest
    say() { printf '%s  %s\n' "$1" "$2"; }; die() { echo "DIE $*" >&2; exit 1; }
    # shellcheck disable=SC2034 # read by lib/uninstall.sh
    os=$(uname -s) config_file=$tmp/node.json state_dir=$tmp/state managed_scheduler=$baseline prepared_dir=${baseline%/scheduler}
    lock_installed_state "$os"
    if [[ $os == Linux ]]; then remove_linux_job; else remove_macos_job; fi
    unlock_installed_state "$os"
)
((SECONDS - started < 30)) || { echo "FAIL stopping the first poll took $((SECONDS - started)) s"; exit 1; }
[[ ! -e $live && ! -e $baseline ]] || { echo 'FAIL the job definition was not removed'; exit 1; }
if poll_running; then echo 'FAIL the first poll still runs'; exit 1; fi
if [[ $(uname -s) == Darwin ]] && launchctl print system/org.nodely.updater >/dev/null 2>&1; then echo 'FAIL the job is still loaded'; exit 1; fi
if [[ $(uname -s) == Linux && $(systemctl show --property=LoadState --value nodely-updater.timer) != not-found ]]; then echo 'FAIL the timer is still loaded'; exit 1; fi
echo 'PASS --uninstall right after an install stops the unlocked first poll and removes the job'
