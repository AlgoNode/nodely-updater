#!/bin/bash
# Linux amd64 release archives, supplied in oldest/newest order. A separate
# private peer keeps consensus running while the 6% or 0.6% validator upgrades.
set -Eeuo pipefail
trap 'echo "Booked upgrade failed at line $LINENO" >&2' ERR
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
old=$(realpath "$1"); new=$(realpath "$2")
case ${3:-booked} in
    booked) share=6;;
    small) share=0.6;;
    reti) share=6;;
    *) echo 'Expected booked, small or reti' >&2; exit 2;;
esac
echo "312ce90bc4b1f5ded20b005ea8173209c2740f4ea84cfe14f79c050a874bc8b1  $old" | sha256sum -c
echo "d4b1519ab3e7270591e5c0feccc573c23545b85e31208aa52874c5f3740ea2f5  $new" | sha256sum -c
lab=$(mktemp -d)
net=$lab/net
export ALGORAND_DATA=$net/Primary
transition=${NODEUP_TEST_TRANSITION:-}; relays=()
updater=$root/updater.sh
source "$root/tests/scheduled-transition.sh"
name=nodeup-booked-${lab##*.}
dir=${XDG_RUNTIME_DIR:?}/systemd/user
cleanup() {
    for child in "${relays[@]}"; do kill "$child" 2>/dev/null || :; done
    systemctl --user stop "$name.timer" "$name.service" >/dev/null 2>&1 || :
    rm -f "$dir/$name.timer" "$dir/$name.service" "$dir/$name.service.d/goal.conf" "$dir/$name.service.d/transition.conf"
    rmdir "$dir/$name.service.d" 2>/dev/null || :
    systemctl --user daemon-reload
    "$lab/bin/goal" network stop -r "$net" >/dev/null 2>&1 || :
    rm -rf "$lab"
}
trap cleanup EXIT
tar -xzf "$old" -C "$lab" bin
export PATH=$lab/bin:$PATH
# Leave a reserve offline on the pool network. Synthetic genesis rewards can
# otherwise push the private network's online supply above the mainnet ceiling.
reserve=0; [[ ${3:-} != reti ]] || reserve=1
jq --argjson share "$share" --argjson reserve "$reserve" '
    .Genesis.Wallets=[{Name:"A",Stake:$share,Online:($reserve==0)},{Name:"Peer",Stake:(100-$share-$reserve),Online:true}]
      + (if $reserve>0 then [{Name:"Reserve",Stake:$reserve,Online:false}] else [] end)
    | .Nodes[0].Wallets=[{Name:"A"}]' "$root/tests/fixtures/upgrade-network.json" > "$lab/template"
if [[ $transition == cohost ]]; then
    [[ ${3:-} == small ]]
    jq '.Genesis.Wallets[0].Stake=0.3 | .Genesis.Wallets += [{Name:"B",Stake:0.3,Online:true}]
      | .Nodes[0].Wallets += [{Name:"B"}]' "$lab/template" > "$lab/two-members"
    mv "$lab/two-members" "$lab/template"
fi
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
endpoint=$(cat "$ALGORAND_DATA/algod.net")
endpoint="127.0.0.1:${endpoint##*:}"
source "$root/tests/private-grants.sh"
delegation=$(private_registry "$owner")
delegate=$(goal account new | awk '{print $NF}')
registry=0; node_args=()
if [[ ${3:-} == reti ]]; then
    source "$root/tests/reti-scheduled.sh"
    start_reti_pool; node_args=(--reti-validator 1 --reti-node 1)
fi
app=$(goal app method --create --from "$owner" --method 'create(address[],address,uint64,uint64,uint64)void' \
   --arg "$roster" --arg "\"$owner\"" --arg "$registry" --arg "$delegation" --arg 259200 --foreign-app "$delegation" --approval-prog "$root/contract/approval.teal" --clear-prog "$root/contract/clear.teal" \
   --extra-pages 3 --global-ints 17 --global-byteslices 44 --local-ints 0 --local-byteslices 0 --fee 20000 | awk '/Created app with app index/{print $NF}')
app_state() { api "/v2/applications/$app"; }
escrow=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
goal clerk send -f "$owner" -t "$escrow" -a 3000000 >/dev/null
source "$root/tests/governance.sh"
genesis=$(api /versions | jq -er .genesis_hash_b64)
if [[ $transition == recovery || $transition == diverge ]]; then
    source "$root/tests/recovery-scheduled.sh"; recovery_fixture
fi
jq -n --arg d "$ALGORAND_DATA" --arg b "$lab/bin" --arg pd "$net/Secondary" --arg pb "$lab/peer" \
    '[{data_dir:$d,binary_dir:$b},{data_dir:$pd,binary_dir:$pb}]' > "$lab/inventory.json"
node_args+=(--installation-inventory "$lab/inventory.json")
"$updater" configure --controller goal --data-dir "$ALGORAND_DATA" --state-dir "$lab/state" --creator "$owner" --app-id "$app" --genesis-hash "$genesis" --mirror https://fixture.invalid "${node_args[@]}" > "$lab/config"
url=https://github.com/algorand/go-algorand/releases/download/v5.1.1-stable/node_stable_linux-amd64_5.1.1.tar.gz
"$root/release.sh" "$new" --version 5.1.1 --platform linux-amd64-archive --url "$url" --output "$lab/catalog" > "$lab/args"
mkdir -p "$lab/state/cache"
if [[ -n ${NODEUP_TEST_RELEASE_RECORD:-} ]]; then
    # Initialize the dedicated state through the closed gate before warming the cache.
    "$updater" apply "$lab/config" | grep -F 'No currently authorized release'
    mkdir -p "$lab/state/official-records-v1"
    cp "$NODEUP_TEST_RELEASE_RECORD" "$lab/state/official-records-v1/191266671-v5.1.1-stable.json"
fi
for f in "$lab"/catalog/*.json "$new"; do cp "$f" "$lab/state/cache/$(sha256sum "$f" | cut -d' ' -f1)"; done
t=$(awk '/^algod /{print $3}' "$lab/args"); m=$(awk '/^manifest /{print $3}' "$lab/args")
# B078: the manifest's version and daemon digest are proposed on chain before the vote.
propose_release "$owner" 5.1.1 "$m" "$t"
[[ $(proposal_version "$m") == 5.1.1 ]]
args=(--arg 1 --arg "\"${t#b64:}\"" --arg "\"${m#b64:}\"" --arg 0)
for a in "$owner" "$admin"; do
    method_refs "$a" "$approve_abi" "${args[@]}"
    goal app method --app-id "$app" --from "$a" --method "$approve_abi" "${args[@]}" "${refs[@]}" --fee 20000 >/dev/null
done
mkdir -p "$dir/$name.service.d"
sed "s|^ExecStart=.*|ExecStart=/bin/bash $updater apply $lab/config|" "$root/examples/systemd/nodely-updater.service" > "$dir/$name.service"
cp "$root/examples/systemd/goal-controller.conf" "$dir/$name.service.d/goal.conf"
cp "$root/examples/systemd/nodely-updater.timer" "$dir/$name.timer"
prepare_transition
systemctl --user daemon-reload
if [[ $transition != missed && $transition != cohost ]]; then systemctl --user start "$name.timer"; fi
original_digest=$(sha256sum "$lab/bin/algod" | cut -d' ' -f1)
pid=$(cat "$ALGORAND_DATA/algod.pid")
expiry=5000
if [[ $transition == expire ]]; then
    expiry=$(( $(api /v2/status | jq -er '."last-round"') + 270 ))
    private_grant_expiry=$expiry
fi
targ="\"${t#b64:}\""
approval=$(approval_arg "$t"); consent=$(consent_arg)
args=(--arg "$targ" --arg "$approval" --arg "$consent" --arg "$expiry")
native_members=("$owner")
if [[ ${3:-} == reti ]]; then
    book_reti_pool
else
    requested=0
    if [[ $share == 0.6 ]]; then requested=1; fi
    if [[ $transition == future ]]; then requested=$(( ($(date +%s)/3600+2)*3600 )); fi
    if [[ $transition == cohost ]]; then
        other_owner=$(jq -er '.alloc[]|select(.comment=="B")|.addr' "$ALGORAND_DATA/genesis.json")
        native_members+=("$other_owner")
    fi
    native_requested "$requested"
    box=$(unhex "$node_key" | openssl base64 -A | jq -sRr @uri)
    receipt=$(api "/v2/applications/$app/box?name=b64:$box" | jq -er .value | python3 -c 'import sys,base64;print(base64.b64encode(base64.b64decode(input())[113:169]).decode())')
    if [[ $transition == cohost ]]; then systemctl --user start "$name.timer"; fi
fi
read -r start end weight < <(python3 -c 'import struct,sys,base64;print(*struct.unpack(">QQQ",base64.b64decode(sys.argv[1])[32:]))' "$receipt")
if [[ ${3:-} == reti ]]; then
    ((weight>10000 && weight<=25000 && end==start+300)); deadline=$((end+240))
elif [[ $transition == cohost ]]; then
    ((weight==1010000 && end>start && end<=start+300))
    deadline=$((start+900))
elif [[ $share == 6 ]]; then
    ((weight>=62998 && weight<=63003 && end==start+300))
    deadline=$((end+180))
else
    ((weight==1010000 && end>start && end<=start+300))
    deadline=$((start+900))
fi
echo "${3:-booked} grant start=$start end=$end reserved=$weight at $(date +%s), PID $pid"
if [[ -n $transition && $transition != recovery ]]; then verify_transition; exit; fi
while [[ $(date +%s) -lt $start ]]; do [[ $(cat "$ALGORAND_DATA/algod.pid") == "$pid" ]]; sleep 1; done
while (( $(date +%s)<deadline )); do
    if journalctl --user -u "$name.service" -o cat --no-pager | grep -F 'Verified the installed daemon and advancing ledger' >/dev/null; then break; fi
    sleep 2
done
journalctl --user -u "$name.service" -o short-unix --no-pager > "$lab/activations"
cat "$lab/activations"
grep -Fq 'Verified the installed daemon and advancing ledger' "$lab/activations"
[[ ! -e $lab/state/transaction.json ]]
actual=$(journalctl --user -u "$name.service" -o short-unix --no-pager | awk '/Starting scheduled upgrade at decision round/{print int($1)}')
[[ $actual =~ ^[0-9]+$ ]]
((actual>=start && (end==0 || actual<end)))
[[ $(cat "$ALGORAND_DATA/algod.pid") != "$pid" ]]
[[ $(sha256sum "$lab/bin/algod" | cut -d' ' -f1) == "$(awk '/^algod /{print $2}' "$lab/args")" ]]
# The installed release record that same-version replacement reads.
jq -e --arg t "$(awk '/^algod /{print $2}' "$lab/args")" --arg m "$(awk '/^manifest /{print $2}' "$lab/args")" \
    '.target==$t and .version=="5.1.1" and .manifest==$m and .binary_only==false' "$lab/state/installed-release.json" >/dev/null
if [[ $transition == recovery ]]; then
    for provider in primary secondary; do
        [[ $(grep -c '/hash$' "$lab/$provider.requests") -ge 2 ]]
        grep -Fq "/v2/applications/$app" "$lab/$provider.requests"
    done
    journalctl --user -u "$name.service" -o cat --no-pager | grep -F 'consulting both mainnet recovery endpoints'
fi
if [[ ${3:-} == reti ]]; then
    local_port=$(cat "$ALGORAND_DATA/algod.net")
    printf 'X-Algo-API-Token: %s\n' "$(cat "$ALGORAND_DATA/algod.admin.token")" | curl -fsS --noproxy '*' -H @- "http://127.0.0.1:${local_port##*:}/v2/participation" |
        jq -ce --arg pool "$pool" 'map(.address)|unique|select(.==[$pool])'
fi
updated_pid=$(cat "$ALGORAND_DATA/algod.pid")
"$updater" apply "$lab/config" | tee "$lab/repeat-poll"
if ! grep -Fq 'Approved daemon already installed' "$lab/repeat-poll"; then
    grep -Fq 'No currently authorized release' "$lab/repeat-poll"
    repeat_round=$(api /v2/status | jq -er '."last-round"')
    repeat_time=$(api "/v2/blocks/$repeat_round?format=json&header-only=true" | jq -er .block.ts)
    ((end>0 && repeat_time>=end && $(date +%s)>=end))
    [[ $(cat "$ALGORAND_DATA/algod.pid") == "$updated_pid" && ! -e $lab/state/transaction.json ]]
    "$updater" apply "$lab/config" | grep -F 'No currently authorized release'
    echo "Repeat poll confirmed expired booking after round $repeat_round"
fi
[[ $(cat "$ALGORAND_DATA/algod.pid") == "$updated_pid" && ! -e $lab/state/transaction.json ]]
echo "PASS $HOSTNAME: ${3:-booked} grant ($weight millionths), five-minute production timer, authorized archive upgrade 5.0.5 to 5.1.1"
