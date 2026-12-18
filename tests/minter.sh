#!/bin/bash
# App-ID minter (B133) on a private ledger: the mint group lands a placeholder on an exact app ID,
# refuses targets out of reach without committing anything, and only the placeholder key may update it.
set -Eeuo pipefail
trap 'echo "Minter test failed at line $LINENO" >&2' ERR
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
lab=$(mktemp -d)
net=$lab/network
export ALGORAND_DATA=$net/Node
cleanup() {
    if [[ -d $ALGORAND_DATA ]]; then goal network stop -r "$net" >/dev/null || :; fi
    rm -rf -- "$lab"
}
trap cleanup EXIT; [[ -n ${KEEP_LAB:-} ]] && trap - EXIT
cat > "$lab/template.json" <<'JSON'
{"Genesis":{"LastPartKeyRound":1000,"Wallets":[{"Name":"Owner","Stake":50,"Online":true},{"Name":"Other","Stake":50,"Online":true}]},
 "Nodes":[{"Name":"Node","Wallets":[{"Name":"Owner","ParticipationOnly":false},{"Name":"Other","ParticipationOnly":false}]}]}
JSON
goal network create --devMode -r "$net" -n minter -t "$lab/template.json" >/dev/null
algocfg set -d "$ALGORAND_DATA" -p EndpointAddress -v '127.0.0.1:0'
goal network start -r "$net" >/dev/null
endpoint=$(cat "$ALGORAND_DATA/algod.net")
export ALGOD_URL=http://$endpoint ALGOD_TOKEN=$(cat "$ALGORAND_DATA/algod.token")
api() { curl -q --noproxy '*' -fsS -H "X-Algo-API-Token: $ALGOD_TOKEN" "$ALGOD_URL$1"; }
wallet() { jq -er --arg w "$1" '.alloc[] | select(.comment==$w) | .addr' "$ALGORAND_DATA/genesis.json"; }
ownr=$(wallet Owner); other=$(wallet Other)
MINTER_MNEMONIC=$(goal account export -a "$ownr" | sed -n 's/.*"\(.*\)".*/\1/p'); export MINTER_MNEMONIC
dir=$root/contract/minter
goal clerk compile -o "$lab/minter.bin" "$dir/minter.teal" >/dev/null
goal clerk compile -o "$lab/clear.bin" "$dir/clear.teal" >/dev/null
mint=(python3 "$dir/mint.py")
app=$("${mint[@]}" deploy --approval "$lab/minter.bin" --clear "$lab/clear.bin" | awk '{print $2}')
minter=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
"${mint[@]}" fund --app "$app" --amount 10000000 >/dev/null
key=$(goal account new | awk '{print $NF}')
goal clerk send -f "$ownr" -t "$key" -a 2000000 >/dev/null
last_round() { api /v2/status | jq -er '."last-round"'; }
counter() { api "/v2/blocks/$(last_round)?header-only=true&format=json" | jq -er '.block.tc'; }
created() { api "/v2/accounts/$minter" | jq -er '."created-apps" | length'; }
placeholder() {
    sed -e "s/@TARGET@/$1/g" -e "s/@KEY@/$key/g" "$dir/placeholder.teal.in" > "$lab/p$1.teal"
    goal clerk compile -o "$lab/p$1.bin" "$lab/p$1.teal" >/dev/null
}
once() { "${mint[@]}" once --app "$app" --target "$1" --approval "$lab/p$1.bin" --clear "$lab/clear.bin"; }
# lands GAP: the app on counter + GAP is the placeholder, created by the minter; the probe is gone.
lands() {
    local target apps; target=$(( $(counter) + $1 )); apps=$(created)
    placeholder "$target"
    once "$target" > "$lab/out"
    [[ $(api "/v2/applications/$target" | jq -er .params.creator) == "$minter" ]]
    [[ $(api "/v2/applications/$target" | jq -er '.params."approval-program"') == "$(base64 -w0 "$lab/p$target.bin")" ]]
    (( $(created) == apps + 1 ))
    echo "PASS gap $1 lands on $target"
}
# refused GAP: the group is refused at submission and nothing is committed.
refused() {
    local round target; round=$(last_round); target=$(( $(counter) + $1 ))
    placeholder "$target"
    ! once "$target" > "$lab/out" 2>&1 || { cat "$lab/out" >&2; false; }
    grep -q "^refused:" "$lab/out" || { cat "$lab/out" >&2; false; }
    [[ $(last_round) == "$round" ]]
    echo "PASS gap $1 refused, nothing committed"
}
for g in 2 3 100 256; do lands "$g"; done
for g in 1 0 -5 257 400; do refused "$g"; done
# Only the owner may mint.
target=$(( $(counter) + 50 )); placeholder "$target"
OTHER_MNEMONIC=$(goal account export -a "$other" | sed -n 's/.*"\(.*\)".*/\1/p')
! MINTER_MNEMONIC=$OTHER_MNEMONIC once "$target" > "$lab/out"
grep -q '^refused:' "$lab/out"
echo "PASS another account cannot mint"
# The key updates the placeholder and grows it (extra pages, global schema); no one else can,
# and no one can delete it.
target=$(( $(counter) + 10 )); placeholder "$target"; once "$target" >/dev/null
printf '#pragma version 13\npushint 1\n' > "$lab/next.teal"
! goal app update --app-id "$target" --from "$other" --approval-prog "$lab/next.teal" --clear-prog "$dir/clear.teal" > "$lab/out" 2>&1
! goal app delete --app-id "$target" --from "$key" > "$lab/out" 2>&1
goal app update --app-id "$target" --from "$key" --approval-prog "$lab/next.teal" --clear-prog "$dir/clear.teal" \
    --extra-pages 1 --global-ints 2 --global-byteslices 3 >/dev/null
api "/v2/applications/$target" | jq -e '.params."extra-program-pages" == 1 and .params."global-state-schema"."num-uint" == 2
    and .params."global-state-schema"."num-byte-slice" == 3' >/dev/null
echo "PASS only the key updates the placeholder, growing its size; delete refused"
echo "PASS minter on a private ledger"
