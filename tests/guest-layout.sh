#!/bin/bash
# Follow a compatible FUNC rollback in a disposable systemd guest with a canceled grant.
set -euo pipefail
src=$(cd "$(dirname "$0")/.." && pwd)
config=/lab/node.json
[[ -f /run/nodeup-qa-guest && $(jq -er .adapter "$config") == func ]]
data=$(jq -er .data_dir "$config"); bin=$(jq -er .binary_dir "$config"); func=${bin%/bin}
[[ $(jq -er .network "$data/genesis.json") == updaterqa && ! -e /lab/state/transaction.json ]]
for file in algorand.json voi.data node-update.json; do [[ ! -e $func/$file ]]; done
tmp=$(mktemp -d /lab/layout.XXXXXX); pid=$(cat "$data/algod.pid"); listener=''
cleanup() {
    [[ ! -f $tmp/net ]] || cp "$tmp/net" "$data/algod.net"
    [[ -z $listener ]] || kill "$listener" 2>/dev/null || :
    rm -f "$func/algorand.json" "$func/voi.data" "$func/node-update.json"
    rm -rf "$tmp"
}
trap cleanup EXIT
refuse() {
    if "$src/updater.sh" apply "${2:-$config}" > "$tmp/result" 2>&1; then return 1; fi
    grep -F "$1" "$tmp/result"
    [[ ! -e /lab/state/transaction.json ]]
}
for mode in notify manual; do
    jq -n --arg m "$mode" '{mode:$m}' > "$func/node-update.json"
    "$src/updater.sh" apply "$config" | grep -F 'No currently authorized release'
done
echo '{"mode":"auto"}' > "$func/node-update.json"; refuse 'disable automatic FUNC node updates'
rm "$func/node-update.json"
for file in algorand.json voi.data; do touch "$func/$file"; refuse 'adopted or shared FUNC node'; rm "$func/$file"; done
jq '.unit="ssh.service"' "$config" > "$tmp/changed"; refuse 'systemd PID mismatch' "$tmp/changed"
mkdir -m 0755 "$tmp/open"
jq --arg s "$tmp/open" '.state_dir=$s' "$config" > "$tmp/changed"; refuse 'state must be owned by updater and mode 0700' "$tmp/changed"
printf '\n' > "$tmp/bad-token"
jq --arg s "$tmp/bad-token" '.token_file=$s' "$config" > "$tmp/changed"; refuse 'invalid local API token' "$tmp/changed"
jq '.algod_url="http://127.0.0.1:1"|.follow_algod_port=false' "$config" > "$tmp/changed"; refuse 'port changed' "$tmp/changed"
jq '.follow_algod_port=true' "$tmp/changed" > "$tmp/follow"; "$src/updater.sh" apply "$tmp/follow" | grep -F 'No currently authorized release'
cp "$data/algod.net" "$tmp/net"
python3 -c 'import socket,time,sys; s=socket.socket(); s.bind(("127.0.0.1",0)); s.listen(); print(s.getsockname()[1],file=open(sys.argv[1],"w")); time.sleep(120)' "$tmp/port" & listener=$!
for _ in {1..100}; do [[ ! -s $tmp/port ]] || break; sleep .1; done
printf '127.0.0.1:%s\n' "$(cat "$tmp/port")" > "$data/algod.net"; refuse 'API port ownership mismatch'
cp "$tmp/net" "$data/algod.net"; rm "$tmp/net"
[[ $(cat "$data/algod.pid") == "$pid" && /proc/$pid/exe -ef $bin/algod ]]
systemctl stop algorand.service
refuse 'algod.pid'
[[ $(systemctl is-active algorand.service || :) == inactive ]]
echo "PASS dedicated FUNC policy, service identity, state permissions, token, socket owner, discovery and stopped-daemon checks"
