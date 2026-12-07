#!/bin/bash
# Exercise delegation settlement on a disposable AVM 13 network.
set -Eeuo pipefail
trap 'echo "Private ledger check failed at line $LINENO" >&2' ERR
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
lab=$(mktemp -d)
net=$lab/network
export ALGORAND_DATA=$net/Node
cleanup() {
    if [[ -d $ALGORAND_DATA ]]; then goal network stop -r "$net" >/dev/null || :; fi
    rm -rf -- "$lab"
}
trap cleanup EXIT
# The updater checks that one daemon owns its binary. Each private network
# gets a separate inode even when multiple acceptance jobs share the host.
mkdir "$lab/bin"
for tool in algod goal kmd algocfg algokey; do cp "$(command -v "$tool")" "$lab/bin/$tool"; done
export PATH=$lab/bin:$PATH
cat > "$lab/template.json" <<'JSON'
{"Genesis":{"LastPartKeyRound":1000,"Wallets":[{"Name":"Validator","Stake":0.5,"Online":true},{"Name":"Other","Stake":99.5,"Online":true}]},"Nodes":[{"Name":"Node","Wallets":[{"Name":"Validator","ParticipationOnly":false}]}]}
JSON
goal network create --devMode -r "$net" -n f1qa -t "$lab/template.json" >/dev/null
algocfg set -d "$ALGORAND_DATA" -p EndpointAddress -v '127.0.0.1:0'
goal network start -r "$net" >/dev/null
endpoint=$(cat "$ALGORAND_DATA/algod.net")
[[ $endpoint =~ ^127\.0\.0\.1:[0-9]+$ ]]
api() {
    printf 'X-Algo-API-Token: %s\n' "$(cat "$ALGORAND_DATA/algod.token")" |
        curl -q --noproxy '*' -fsS --header @- "http://$endpoint$1"
}
owner=$(jq -er '.alloc[]|select(.comment=="Validator")|.addr' "$ALGORAND_DATA/genesis.json")
delegate=$(goal account new | awk '{print $NF}')
program=$root/contract/delegation
goal app create --creator "$owner" --approval-prog "$program/approval.teal" --clear-prog "$program/clear.teal" \
    --global-ints 0 --global-byteslices 0 --local-ints 0 --local-byteslices 0 > "$lab/created"
app=$(awk '/Created app with app index/{print $NF}' "$lab/created")
registry=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
goal clerk send -f "$owner" -t "$registry" -a 100000 >/dev/null
cd "$lab"
api /v2/transactions/params > network.json
# Independent test encoder; none of these Python calls run on operator hosts.
make_request() {
    local kind=$1 target=$2 expires=$3 scope=$4
    delegate=$target
    while :; do
        python3 - "$owner" "$delegate" "$app" "$kind" "$expires" "$scope" <<'PYTHON'
import base64, hashlib, json, os, struct, sys
from pathlib import Path
def address(s):
    return base64.b32decode(s+'======')[:32]
network=base64.b64decode(json.loads(Path('network.json').read_text())['genesis-hash'])
owner, delegate, registry, kind, expiry, scope = sys.argv[1:]
request=bytes([int(kind)])+bytes.fromhex(scope)+os.urandom(32)
params=address(owner)+address(delegate)+struct.pack('>QQ',int(registry),int(expiry))+hashlib.sha256(network+request).digest()
Path('params').write_bytes(params)
Path('request').write_bytes(request)
PYTHON
        local hex
        hex=$(od -An -v -tx1 params | tr -d ' \n')
        sed "s/TMPL_GRANT/$hex/" "$root/contract/delegation/escrow.teal" > escrow.teal
        d=$(goal clerk compile escrow.teal -o escrow.bin | awk '{print $2}')
        sed '1a #pragma autosalt false' escrow.teal > unsalted.teal
        goal clerk compile unsalted.teal -o unsalted.bin >/dev/null
        if cmp -s unsalted.bin escrow.bin; then break; fi
    done
    storage=$((2500+400*(32+(kind==0 ? 105 : 1))))
    quote=$((100000+storage+16000+(kind==0 ? 12*259000 : 0)))
}
fund() {
    goal clerk send -f "$owner" -t "$d" -a "$quote" --noteb64 '' > sent
    txid=$(awk '/committed in round/{print $2}' sent)
    [[ $txid =~ ^[A-Z2-7]{52}$ ]]
    api "/v2/transactions/pending/$txid" > pending
    round=$(jq -er '."confirmed-round"' pending)
    api "/v2/blocks/$round/transactions/$txid/proof?hashtype=sha512_256" > proof
    python3 - <<'PYTHON'
import json,base64,struct
from pathlib import Path
p=json.loads(Path('pending').read_text())
tx=p['txn']['txn']
assert not tx.get('note'),tx
proof=json.loads(Path('proof').read_text())
Path('fields').write_bytes(struct.pack('>6Q',p['confirmed-round'],proof['idx'],tx['amt'],tx['fee'],tx['fv'],tx['lv']))
Path('gen').write_bytes(tx.get('gen','').encode())
Path('branch').write_bytes(base64.b64decode(proof['stibhash'])+base64.b64decode(proof['proof']))
PYTHON
    # The commitment first becomes available in the following round.
    goal clerk send -f "$owner" -t "$owner" -a 1 >/dev/null
}
group() {
    local fv=$1 lv=$2 call_fee=$3 field
    shift 3
    local valid=(--firstvalid "$fv" --lastvalid "$lv")
    goal clerk send -f "$d" -t "$registry" -a "$storage" --fee 1000 "${valid[@]}" --out deposit
    goal clerk send -f "$d" -t "$delegate" -a 0 --close-to "$delegate" --fee 1000 "${valid[@]}" --out close
    local args=(--app-arg str:settle)
    for field in params fields gen branch request; do args+=(--app-arg "b64:$(openssl base64 -A < "$field")"); done
    goal app call --from "$d" --app-id "$app" "${args[@]}" --fee "$call_fee" "${valid[@]}" --box "addr:$d" "$@" --out call
    cat deposit call close > ungrouped
    goal clerk group -i ungrouped -o group
    goal clerk sign -i group -o signed --program escrow.teal
}
reject() {
    if goal clerk rawsend -f signed > rejection 2>&1; then
        echo "Unexpected acceptance of $1" >&2; exit 1
    fi
    if ! grep -Eiq 'logic eval error|rejected by logic' rejection; then cat rejection >&2; exit 1; fi
    echo "PASS refused $1"
}
balance() { api "/v2/accounts/$1" | jq -er .amount; }
scope=$(printf 'native private test' | openssl dgst -sha256 -r | cut -d' ' -f1)
make_request 0 "$delegate" 900 "$scope"
fund
grant=$d
granthex=$(od -An -v -tx1 -N32 < <(printf '%s======' "$d" | base32 -d) | tr -d ' \n')
registry_before=$(api "/v2/accounts/$registry" | jq -er '."min-balance"')
group "$round" "$((round+20))" 10000
reject 'current-round proof'
cp branch original-proof
printf '\xff' >> branch
group "$((round+1))" "$((round+20))" 10000
reject 'malformed proof'
mv original-proof branch
group "$((round+1))" "$((round+20))" 16000
reject 'over-budget settlement fee'
[[ $(balance "$registry") == 100000 && $(balance "$d") == "$quote" ]]
group "$((round+1))" "$((round+20))" 10000
goal clerk rawsend -f signed > accepted
[[ $(grep -c 'committed in round' accepted) == 3 ]]
api "/v2/accounts/$delegate" | jq -e --argjson min "$((12*259000))" '.amount-."min-balance">=$min' >/dev/null
registry_after=$(api "/v2/accounts/$registry" | jq -er '."min-balance"')
[[ $((registry_after-registry_before)) == "$storage" && $(balance "$registry") == "$((100000+storage))" ]]
mkdir grant-fixture
cp params fields gen branch request escrow.teal grant-fixture/
grant_delegate=$delegate; grant_storage=$storage
echo "PASS historical PAY and three D signatures; registry MBR increased by $storage microAlgos"
make_request 1 "$owner" 900 "$granthex"
fund
group "$((round+1))" "$((round+20))" 10000 --box "addr:$grant"
goal clerk rawsend -f signed >/dev/null
goal app call --from "$owner" --app-id "$app" --app-arg str:grant --app-arg "addr:$grant" --box "addr:$grant" --out check
goal clerk sign -i check -o signed
reject 'revoked grant lookup'
# Refund D into existence and resubmit the original proof with fresh validity.
cp grant-fixture/* .
d=$grant; delegate=$grant_delegate; storage=$grant_storage
goal clerk send -f "$owner" -t "$d" -a 200000 >/dev/null
fv=$(api /v2/status | jq -er '."last-round"')
group "$fv" "$((fv+20))" 10000
reject 'settlement replay after revocation'
echo 'PASS revocation by ordinary PAY and permanent consumed escrow'
expiry=$((fv+5))
make_request 0 "$delegate" "$expiry" "$scope"
fund
refund() {
    goal clerk send -f "$d" -t "$owner" -a 0 --close-to "$owner" --firstvalid "$1" --lastvalid "$(($1+10))" --fee 1000 --out close
    goal clerk sign -i close -o signed --program escrow.teal
}
refund "$round"
reject 'early refund'
while (( $(api /v2/status | jq -er '."last-round"') <= expiry )); do
    goal clerk send -f "$owner" -t "$owner" -a 1 >/dev/null
done
refund "$((expiry+1))"
before=$(balance "$owner")
goal clerk rawsend -f signed >/dev/null
[[ $(balance "$owner") == "$((before+quote-1000))" ]]
echo 'PASS permissionless expiry refund with one minimum fee'
