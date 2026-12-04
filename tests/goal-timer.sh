#!/bin/bash
# Called with a staged, authorized upgrade on the disposable private-chain fixture.
set -euo pipefail
src=$(cd "$(dirname "$0")/.." && pwd)
config=$1
data=$(jq -er .data_dir "$config"); bin=$(jq -er .binary_dir "$config")
[[ $(jq -er .network "$data/genesis.json") == updaterqa && $(jq -er .controller "$config") == goal ]]
dir=${XDG_RUNTIME_DIR:?}/systemd/user
mkdir -p "$dir"
name=nodely-updater-test-$$
cleanup() {
    systemctl --user stop "$name.timer" || :
    rm -f "$dir/$name.timer" "$dir/$name.service"
    rm -f "$dir/$name.service.d/goal-controller.conf"
    rmdir "$dir/$name.service.d" 2>/dev/null || :
    systemctl --user daemon-reload
}
trap cleanup EXIT
# Preserve the shipped service and timer settings, overriding only the fixture paths and trigger.
sed "s|^ExecStart=.*|ExecStart=/bin/bash \"$src/updater.sh\" apply \"$config\"|" \
    "$src/examples/systemd/nodely-updater.service" > "$dir/$name.service"
sed '/^OnCalendar=/d; /^RandomizedDelaySec=/d; /^AccuracySec=/d; /^\[Timer\]/a OnActiveSec=1s\nAccuracySec=1s' \
    "$src/examples/systemd/nodely-updater.timer" > "$dir/$name.timer"
systemctl --user daemon-reload
# First prove that the guard rejects the default cgroup cleanup mode with the node still up.
oldpid=$(cat "$data/algod.pid")
if systemctl --user start "$name.service"; then echo 'Unsafe scheduled service accepted' >&2; exit 1; fi
journalctl --user -u "$name.service" -o cat --no-pager | grep -F 'requires KillMode=process'
[[ $(cat "$data/algod.pid") == "$oldpid" && "/proc/$oldpid/exe" -ef "$bin/algod" ]]
systemctl --user reset-failed "$name.service"
mkdir "$dir/$name.service.d"
cp "$src/examples/systemd/goal-controller.conf" "$dir/$name.service.d/"
systemctl --user daemon-reload
prior_exit=$(systemctl --user show -p ExecMainExitTimestampMonotonic --value "$name.service")
systemctl --user start "$name.timer"
end=$((SECONDS+600))
while :; do
    exited=$(systemctl --user show -p ExecMainExitTimestampMonotonic --value "$name.service")
    if [[ $exited =~ ^[1-9] && $exited != "$prior_exit" ]]; then break; fi
    (( SECONDS < end )) || exit 1
    sleep 1
done
journalctl --user -u "$name.service" --no-pager
[[ $(systemctl --user show -p Result --value "$name.service") == success ]]
journalctl --user -u "$name.service" --no-pager -o cat | grep -F 'Verified the installed daemon and advancing ledger'
pid=$(cat "$data/algod.pid")
round() { "$bin/goal" node status -d "$data" | awk '/Last committed block:/{print $NF}'; }
before=$(round); sleep 30
[[ $(cat "$data/algod.pid") == "$pid" && "/proc/$pid/exe" -ef "$bin/algod" && $(round) -gt $before ]]
