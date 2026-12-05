#!/bin/bash
# Linux amd64 release archives, supplied in oldest/newest order. A separate
# private peer keeps consensus running while the 6% or 0.6% validator upgrades.
set -Eeuo pipefail
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
old=$(realpath "$1"); new=$(realpath "$2")
case ${3:-booked} in
    booked) share=6;;
    small) share=0.6;;
    *) echo 'Expected booked or small' >&2; exit 2;;
esac
echo "312ce90bc4b1f5ded20b005ea8173209c2740f4ea84cfe14f79c050a874bc8b1  $old" | sha256sum -c
echo "d4b1519ab3e7270591e5c0feccc573c23545b85e31208aa52874c5f3740ea2f5  $new" | sha256sum -c
lab=$(mktemp -d)
net=$lab/net
export ALGORAND_DATA=$net/Primary
name=nodeup-booked-${lab##*.}
dir=${XDG_RUNTIME_DIR:?}/systemd/user
cleanup() {
    systemctl --user stop "$name.timer" "$name.service" >/dev/null 2>&1 || :
    rm -f "$dir/$name.timer" "$dir/$name.service" "$dir/$name.service.d/goal.conf"
    rmdir "$dir/$name.service.d" 2>/dev/null || :
    systemctl --user daemon-reload
    "$lab/bin/goal" network stop -r "$net" >/dev/null 2>&1 || :
    rm -rf "$lab"
}
trap cleanup EXIT
tar -xzf "$old" -C "$lab" bin
export PATH=$lab/bin:$PATH
jq --argjson share "$share" '.Genesis.Wallets=[{Name:"A",Stake:$share,Online:true},{Name:"Peer",Stake:(100-$share),Online:true}] | .Nodes[0].Wallets=[{Name:"A"}]' "$root/tests/fixtures/upgrade-network.json" > "$lab/template"
goal network create -r "$net" -t "$lab/template" -n updaterqa >/dev/null
goal node start -d "$ALGORAND_DATA" >/dev/null
algocfg set -d "$ALGORAND_DATA" -p NetAddress -v "$(sed 's|^http://||' "$ALGORAND_DATA/algod-listen.net")"
mkdir "$lab/peer"; cp "$lab/bin/"{algod,goal} "$lab/peer/"
"$lab/peer/goal" node start -d "$net/Secondary" -p "$(cat "$ALGORAND_DATA/algod-listen.net")" >/dev/null
api() {
    local endpoint; endpoint=$(cat "$ALGORAND_DATA/algod.net")
    curl -q --noproxy '*' -fsS -H "X-Algo-API-Token: $(cat "$ALGORAND_DATA/algod.token")" "http://127.0.0.1:${endpoint##*:}$1"
}
owner=$(jq -er '.alloc[]|select(.comment=="A")|.addr' "$ALGORAND_DATA/genesis.json")
admin=$(goal account new | awk '{print $NF}')
third=$(goal account new | awk '{print $NF}')
goal clerk send -f "$owner" -t "$admin" -a 1000000 >/dev/null
roster=$(jq -cn --args '$ARGS.positional' "$owner" "$admin" "$third")
app=$(goal app method --create --from "$owner" --method 'create(address[],address,uint64)void' \
   --arg "$roster" --arg "\"$owner\"" --arg 0 --approval-prog "$root/contract/approval.teal" --clear-prog "$root/contract/clear.teal" \
   --extra-pages 1 --global-ints 5 --global-byteslices 24 --local-ints 2 --local-byteslices 4 --fee 20000 | awk '/Created app with app index/{print $NF}')
app_state() { api "/v2/applications/$app"; }
escrow=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
goal clerk send -f "$owner" -t "$escrow" -a 3000000 >/dev/null
goal app optin --app-id "$app" --from "$owner" >/dev/null
source "$root/tests/governance.sh"
genesis=$(api /versions | jq -er .genesis_hash_b64)
"$root/updater.sh" configure --controller goal --data-dir "$ALGORAND_DATA" --state-dir "$lab/state" --creator "$owner" --app-id "$app" --genesis-hash "$genesis" --mirror https://fixture.invalid > "$lab/config"
url=https://github.com/algorand/go-algorand/releases/download/v5.1.1-stable/node_stable_linux-amd64_5.1.1.tar.gz
"$root/release.sh" "$new" --version 5.1.1 --platform linux-amd64-archive --url "$url" --output "$lab/catalog" > "$lab/args"
mkdir -p "$lab/state/cache"
for f in "$lab"/catalog/*.json "$new"; do cp "$f" "$lab/state/cache/$(sha256sum "$f" | cut -d' ' -f1)"; done
t=$(awk '/^algod /{print $3}' "$lab/args"); m=$(awk '/^manifest /{print $3}' "$lab/args")
args=(--arg 1 --arg "\"${t#b64:}\"" --arg "\"${m#b64:}\"")
for a in "$owner" "$admin"; do
    method_refs "$a" "$approve_abi" "${args[@]}"
    goal app method --app-id "$app" --from "$a" --method "$approve_abi" "${args[@]}" "${refs[@]}" --fee 20000 >/dev/null
done
mkdir -p "$dir/$name.service.d"
sed "s|^ExecStart=.*|ExecStart=/bin/bash $root/updater.sh apply $lab/config|" "$root/examples/systemd/nodely-updater.service" > "$dir/$name.service"
cp "$root/examples/systemd/goal-controller.conf" "$dir/$name.service.d/goal.conf"
cp "$root/examples/systemd/nodely-updater.timer" "$dir/$name.timer"
systemctl --user daemon-reload
systemctl --user start "$name.timer"
pid=$(cat "$ALGORAND_DATA/algod.pid")
args=(--arg "\"${t#b64:}\"" --arg "$(approval_arg "$t")" --arg "$(consent_arg)" --arg 5000)
method_refs "$owner" "$gate_abi" "${args[@]}"
goal app method --app-id "$app" --from "$owner" --method "$gate_abi" "${args[@]}" "${refs[@]}" --box str:calendar --fee 100000 >/dev/null
receipt=$(api "/v2/accounts/$owner/applications/$app" | jq -er '."app-local-state"."key-value"[]|select(.key=="cGVybWl0")|.value.bytes')
read -r start end weight < <(python3 -c 'import struct,sys,base64;print(*struct.unpack(">QQQ",base64.b64decode(sys.argv[1])[32:]))' "$receipt")
if [[ $share == 6 ]]; then
    ((weight>=60058 && weight<=60063 && end==start+300))
    deadline=$((end+180))
else
    ((weight>=5999 && weight<=6001 && end==0))
    deadline=$((start+900))
fi
echo "$share% owner start=$start end=$end reserved=$weight at $(date +%s), PID $pid"
while [[ $(date +%s) -lt $start ]]; do [[ $(cat "$ALGORAND_DATA/algod.pid") == "$pid" ]]; sleep 1; done
while (( $(date +%s)<deadline )); do
    if journalctl --user -u "$name.service" -o cat --no-pager | grep -F 'Verified the installed daemon and advancing ledger' >/dev/null; then break; fi
    sleep 2
done
journalctl --user -u "$name.service" -o short-unix --no-pager
actual=$(journalctl --user -u "$name.service" -o short-unix --no-pager | awk '/Starting scheduled upgrade at decision round/{print int($1)}')
[[ $actual =~ ^[0-9]+$ ]]
((actual>=start && (end==0 || actual<end)))
[[ $(cat "$ALGORAND_DATA/algod.pid") != "$pid" ]]
[[ $(sha256sum "$lab/bin/algod" | cut -d' ' -f1) == "$(awk '/^algod /{print $2}' "$lab/args")" ]]
"$root/updater.sh" apply "$lab/config" | grep -F 'already installed'
echo "PASS $HOSTNAME: $share% validator, five-minute production timer, authorized archive upgrade 5.0.5 to 5.1.1"
