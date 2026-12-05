#!/bin/bash
# Run as an ordinary Linux user with a systemd user manager. Uses a loopback fixture.
set -euo pipefail
src=$(cd "$(dirname "$0")/.." && pwd)
lab=$(mktemp -d)
name=nodeup-cadence-${lab##*.}
dir=${XDG_RUNTIME_DIR:?}/systemd/user
fixture=''
cleanup() {
    systemctl --user stop "$name.timer" "$name.service" >/dev/null 2>&1 || :
    rm -f "$dir/$name.timer" "$dir/$name.service" "$dir/$name.service.d/goal.conf"
    rmdir "$dir/$name.service.d" 2>/dev/null || :
    systemctl --user daemon-reload
    if [[ -n $fixture ]]; then kill "$fixture" 2>/dev/null || :; wait "$fixture" 2>/dev/null || :; fi
    rm -rf "$lab"
}
trap cleanup EXIT
mkdir -p "$dir/$name.service.d" "$lab/data" "$lab/bin"
cp "$(command -v python3)" "$lab/bin/algod"
genesis=$(jq -er .mainnet_recovery.genesis_hash "$src/release-sources.json")
echo "$genesis" > "$lab/data/genesis-hash"
"$lab/bin/algod" "$src/tests/offline-node.py" "$lab/data" &
fixture=$!
for _ in {1..100}; do [[ ! -s $lab/data/algod.net ]] || break; sleep .05; done
"$src/updater.sh" configure --controller goal --data-dir "$lab/data" --state-dir "$lab/state" \
    --app-id 1 --creator "$(printf 'A%.0s' {1..58})" --genesis-hash "$genesis" --mirror https://fixture.invalid > "$lab/config"
sed "s|^ExecStart=.*|ExecStart=/bin/bash $src/updater.sh apply $lab/config|" "$src/examples/systemd/nodely-updater.service" > "$dir/$name.service"
cp "$src/examples/systemd/goal-controller.conf" "$dir/$name.service.d/goal.conf"
cp "$src/examples/systemd/nodely-updater.timer" "$dir/$name.timer"
systemctl --user daemon-reload
systemctl --user start "$name.timer"
start=$SECONDS; times=()
while ((SECONDS-start<650)); do
    mapfile -t times < <(journalctl --user -u "$name.service" -o short-unix --no-pager | awk '/No currently authorized release/{print int($1)}')
    (( ${#times[@]} < 2 )) || break
    sleep 3
done
[[ ${#times[@]} -ge 2 && -e /proc/$fixture/exe ]]
delta=$((times[1]-times[0]))
((delta>=295 && delta<=305))
echo "PASS $HOSTNAME: two read-only scheduled apply polls at ${times[*]}, interval ${delta}s, fixture PID $fixture survived"
