#!/bin/bash
# B115: the DEB postinst starts algorand.service itself (deb-systemd-invoke start). Recovery must adopt that
# unit's daemon once it is the configured data directory's algod, and still refuse any other algod.
# Stub functions below are called by lib/install.sh and lib/recovery.sh.
# shellcheck disable=SC2329,SC2034,SC2016,SC2015
set -Eeuo pipefail
[[ $(uname -s) == Linux ]] || { echo 'SKIP DEB package start needs Linux /proc'; exit 0; }
root=$(cd -P -- "$(dirname -- "$0")/.." && pwd)
source "$root/lib/install.sh"
source "$root/lib/recovery.sh"
t=$(mktemp -d)
# Daemons are recorded in a file: recovery runs in a subshell and starts some of them there.
daemons() { cat "$t/daemons" 2>/dev/null || :; }
stop_daemons() {
    local p
    for p in $(daemons); do kill "$p" 2>/dev/null || :; done
    for p in $(daemons); do while kill -0 "$p" 2>/dev/null; do sleep 0.05; done; done
    rm -f "$t/daemons"
}
trap 'stop_daemons; rm -rf "$t"' EXIT
die() { echo "$*" >&2; exit 1; }
log() { echo "$*"; }
hash_file() { sha256sum < "$1" | cut -d' ' -f1; }
hex64() { [[ $1 =~ ^[0-9a-f]{64}$ ]]; }
profile_matches_plan() { :; }
installation_id() { echo fixture; }
health() { echo "health $1" >> "$t/actions"; }
os=Linux adapter=deb controller=systemd unit=algorand.service package_start_wait=4
bin=$t/bin data=$t/data other=$t/other state=$t/state tmp=$t/tmp
work=$state/work journal=$state/transaction.json
mkdir -p "$bin" "$data" "$other" "$state" "$tmp" "$work"
cp "$(type -P bash)" "$bin/algod"
target=$(hash_file "$bin/algod")
# Only the fixture's daemons are enumerated; /proc still shows any process sharing the executable.
ps() { local p; for p in $(daemons); do printf '%d S algod\n' "$p"; done; }
systemctl() {
    [[ $* == 'show -p MainPID --value algorand.service' ]] || return 2
    cat "$t/mainpid" 2>/dev/null || echo 0
}
# A daemon that holds the data lock of $1 and writes its PID file after $2 seconds, as algod does after startup.
start_algod() {
    : > "$1/algod.lock"
    "$bin/algod" -c 'exec 7<>"$1/algod.lock"; sleep "$2"; echo $$ > "$1/algod.pid.new"; mv "$1/algod.pid.new" "$1/algod.pid"; while :; do sleep 1; done' _ "$1" "$2" &
    echo $! >> "$t/daemons"
}
reset() {
    stop_daemons
    rm -f "$t/mainpid" "$t/actions" "$data/algod.pid" "$other/algod.pid"
    : > "$t/actions"
    jq -n --arg t "$target" '{phase:"starting",target:$t,old:("0"*64),version:"5.1.1",previous:"5.0.5",round:1}' > "$journal"
}
# The package postinst: deb-systemd-invoke start algorand.service for the data directory $1.
dpkg() { start_algod "$1" 2; tail -n 1 "$t/daemons" > "$t/mainpid"; }
service_action() { echo "$1" >> "$t/actions"; [[ $1 != start ]] || start_algod "$data" 0; }
recovered() { (recover) > "$t/out" 2>&1; }

# The postinst started the configured unit; its algod writes algod.pid two seconds later.
reset
dpkg "$data"
recovered || { echo 'FAIL recovery refused the algod that the DEB postinst started'; cat "$t/out" >&2; exit 1; }
grep -Fxq "health $target" "$t/actions" && ! grep -Fxq start "$t/actions" ||
    { echo 'FAIL recovery did not adopt the package-started daemon'; cat "$t/actions" >&2; exit 1; }
[[ ! -e $journal ]] || { echo 'FAIL journal kept after adopting the package-started daemon'; exit 1; }
echo 'PASS DEB recovery adopts the algorand.service daemon that the package postinst started'

# The unit's main process is an algod for another data directory: refused, nothing started.
reset
dpkg "$other"
if recovered; then echo 'FAIL recovery adopted an algod of another data directory'; exit 1; fi
grep -Fq 'another algod is running' "$t/out" && ! grep -Fxq start "$t/actions" ||
    { echo 'FAIL wrong refusal for an algod of another data directory'; cat "$t/out" "$t/actions" >&2; exit 1; }
[[ -e $journal ]] || { echo 'FAIL journal removed after a refusal'; exit 1; }

# The package started the configured daemon, but another process also runs the configured algod: refused.
reset
dpkg "$data"
start_algod "$other" 0
if recovered; then echo 'FAIL recovery adopted the daemon while another algod shares the executable'; exit 1; fi
grep -Fq 'another algod is running' "$t/out" || { echo 'FAIL wrong refusal for a foreign algod'; cat "$t/out" >&2; exit 1; }
echo 'PASS DEB recovery still refuses an algod of another data directory and a foreign algod'

# The unit stayed inactive (or is not the controller): the existing start path runs unchanged.
reset
recovered || { echo 'FAIL recovery with an inactive unit'; cat "$t/out" >&2; exit 1; }
grep -Fxq start "$t/actions" || { echo 'FAIL inactive unit was not started'; exit 1; }
reset
controller=goal
dpkg "$data"
if recovered; then echo 'FAIL recovery adopted algorand.service for a goal-controlled node'; exit 1; fi
grep -Fq 'another algod is running' "$t/out" || { echo 'FAIL wrong refusal for a goal-controlled node'; cat "$t/out" >&2; exit 1; }
echo 'PASS DEB recovery starts an inactive unit and adopts only the controller unit'
