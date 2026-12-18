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
if [[ ${TEST_BOOKING_LAG:-0} == 1 ]]; then
    jq '.Genesis.Wallets[0].Stake=6 | .Genesis.Wallets[1].Stake=94' "$lab/template.json" > "$lab/reserved.json"
    mv "$lab/reserved.json" "$lab/template.json"
fi
if [[ ${TEST_STAKE_DRIFT:-0} == 1 ]]; then
    jq '.Genesis.RewardsPoolBalance=100000 | .Genesis.Wallets=[
        {Name:"Validator",Stake:6,Online:true},{Name:"Other",Stake:74,Online:true},{Name:"Idle",Stake:20,Online:false}] |
        .Nodes[0].Wallets += [{Name:"Other"},{Name:"Idle"}]' "$lab/template.json" > "$lab/drift.json"
    mv "$lab/drift.json" "$lab/template.json"
fi
if [[ ${TEST_OFFHOST_REVOKE:-0} == 1 ]]; then
    jq '.Nodes[0].IsRelay=false | .Nodes += [{Name:"Peer",IsRelay:true,Wallets:[{Name:"Other"}]}]' "$lab/template.json" > "$lab/peers.json"
    goal network create -r "$net" -n f1qa -t "$lab/peers.json" >/dev/null
    algocfg set -d "$net/Peer" -p EndpointAddress -v '127.0.0.1:0'
elif [[ ${TEST_DELEGATION_PAYSET:-0} == 1 ]]; then
    # A consensus node with all voting stake produces blocks independently of
    # transaction submission, allowing several standalone PAYs in one block.
    jq '.Nodes[0].Wallets += [{"Name":"Other","ParticipationOnly":true}]' "$lab/template.json" > "$lab/consensus.json"
    goal network create -r "$net" -n f1qa -t "$lab/consensus.json" >/dev/null
else
    goal network create --devMode -r "$net" -n f1qa -t "$lab/template.json" >/dev/null
fi
algocfg set -d "$ALGORAND_DATA" -p EndpointAddress -v '127.0.0.1:0'
goal network start -r "$net" >/dev/null
endpoint=$(cat "$ALGORAND_DATA/algod.net")
[[ $endpoint =~ ^127\.0\.0\.1:[0-9]+$ ]]
private_api() {
    printf 'X-Algo-API-Token: %s\n' "$(cat "$ALGORAND_DATA/algod.token")" |
        curl -q --noproxy '*' -fsS --header @- "http://$endpoint$1"
}
api() {
    if [[ $# == 2 ]]; then private_api "$1" > "$2"; else private_api "$1"; fi
}
owner=$(jq -er '.alloc[]|select(.comment=="Validator")|.addr' "$ALGORAND_DATA/genesis.json")
if [[ ${TEST_STAKE_DRIFT:-0} == 1 ]]; then
    other=$(jq -er '.alloc[]|select(.comment=="Other")|.addr' "$ALGORAND_DATA/genesis.json")
    idle=$(jq -er '.alloc[]|select(.comment=="Idle")|.addr' "$ALGORAND_DATA/genesis.json")
    keyid=$(printf 'X-Algo-API-Token: %s\n' "$(cat "$ALGORAND_DATA/algod.admin.token")" |
        curl -q --noproxy '*' -fsS --header @- "http://$endpoint/v2/participation" | jq -er --arg a "$other" '.[]|select(.address==$a)|.id')
    goal account deletepartkey --partkeyid "$keyid" >/dev/null
fi
if [[ ${1:-ed25519} == f1 ]]; then
    algokey pq generate --scheme f1 --keyfile "$lab/delegate.key" >/dev/null
    delegate=$(algokey pq info --keyfile "$lab/delegate.key" | awk '/Address:/{print $NF}')
else
    delegate=$(goal account new | awk '{print $NF}')
fi
program=$root/contract/delegation
goal app create --creator "$owner" --approval-prog "$program/approval.teal" --clear-prog "$program/clear.teal" \
    --global-ints 3 --global-byteslices 0 --local-ints 0 --local-byteslices 0 --extra-pages 1 > "$lab/created"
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
request=bytes([int(kind)])+bytes.fromhex(scope)+os.urandom(32)+struct.pack('>Q',int(expiry))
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
    if [[ ${TEST_DELEGATION_PAYSET:-0} == 1 ]]; then
        local n r
        for n in 1 2 3; do
            goal clerk send -f "$owner" -t "$owner" -a "$n" --out "self.$n"
            goal clerk sign -i "self.$n" -o "signed.$n"
        done
        goal clerk send -f "$owner" -t "$d" -a "$quote" --noteb64 '' --out pay
        goal clerk sign -i pay -o payment
        r=$(api /v2/status | jq -er '."last-round"')
        api "/v2/status/wait-for-block-after/$r" >/dev/null
        for n in signed.1 payment signed.2 signed.3; do
            goal clerk rawsend --no-wait -f "$n" > "sent-$n"
        done
        txid=$(awk '/^Raw transaction ID /{print $4}' sent-payment)
        for n in {1..10}; do
            if api "/v2/transactions/pending/$txid" | jq -e '."confirmed-round">0' >/dev/null; then break; fi
            r=$(api /v2/status | jq -er '."last-round"')
            api "/v2/status/wait-for-block-after/$r" >/dev/null
        done
    else
        goal clerk send -f "$owner" -t "$d" -a "$quote" --noteb64 '' > sent
        txid=$(awk '/committed in round/{print $2}' sent)
    fi
    load_funding_proof
}
load_funding_proof() {
    [[ $txid =~ ^[A-Z2-7]{52}$ ]]
    api "/v2/transactions/pending/$txid" > pending
    round=$(jq -er '."confirmed-round"' pending)
    api "/v2/blocks/$round/transactions/$txid/proof?hashtype=sha512_256" > proof
    python3 - <<'PYTHON'
import json,base64,struct
from pathlib import Path
p=json.loads(Path('pending').read_text())
tx=p['txn']['txn']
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
refuse() {
    if goal clerk rawsend -f signed > rejection 2>&1; then
        echo "Unexpected acceptance of $1" >&2; exit 1
    fi
    python3 "$root/tests/avm-refusal.py" rejection "$2" "$app=$program/approval.teal" \
        "${gate:-undeployed}=$root/contract/approval.teal" "lsig=$lab/escrow.teal"
    echo "PASS refused $1"
}
# Balances leave out participation rewards: a rewards level step pays every
# account one microAlgo per whole Algo, in a block that depends on how many
# rounds earlier steps took.
balance() { api "/v2/accounts/$1" | jq -er '.amount - .rewards'; }
source "$root/lib/booking.sh"
source "$root/tests/governance.sh"
app_state() { api "/v2/applications/$gate"; }
create_gate() {
    local second third roster
    second=$(goal account new | awk '{print $NF}')
    third=$(goal account new | awk '{print $NF}')
    printf '#pragma version 11\nint 1\n' > reti-clear.teal
    sed 's/^bz ok$/bz create/' "$root/tests/fixtures/booking-registry.teal" > reti-fixture.teal
    printf '\nreturn\ncreate:\nbyte "numV"\nint 0\napp_global_put\nb ok\n' >> reti-fixture.teal
    goal app create --creator "$owner" --approval-prog reti-fixture.teal \
        --clear-prog reti-clear.teal --global-byteslices 1 --global-ints 1 --local-ints 0 --local-byteslices 0 > created-reti
    reti=$(awk '/Created app with app index/{print $NF}' created-reti)
    pool=$(goal app info --app-id "$reti" | awk '/Application account:/{print $NF}')
    goal clerk send -f "$owner" -t "$pool" -a 1000000 >/dev/null
    roster=$(jq -cn --args '$ARGS.positional' "$owner" "$second" "$third")
    goal app method --create --from "$owner" --method 'create(address[],address,uint64,uint64,uint64)void' \
        --arg "$roster" --arg "\"$owner\"" --arg "$reti" --arg "$app" --arg 259200 --foreign-app "$app" --fee 10000 \
        --approval-prog "$root/contract/approval.teal" --clear-prog "$root/contract/clear.teal" \
        --extra-pages 4 --box str:install.sh --global-ints 17 --global-byteslices 44 --local-ints 0 --local-byteslices 0 > created-gate
    gate=$(awk '/Created app with app index/{print $NF}' created-gate)
    gate_address=$(goal app info --app-id "$gate" | awk '/Application account:/{print $NF}')
    goal clerk send -f "$owner" -t "$gate_address" -a "${gate_funding:-2500000}" >/dev/null
    goal clerk send -f "$owner" -t "$second" -a 200000 >/dev/null
    target=$(printf 'private binary' | openssl dgst -sha256 -binary | openssl base64 -A)
    if [[ ${TEST_ROLLBACK_POLLS:-0} == 1 ]]; then target=$(openssl dgst -sha256 -binary < "$lab/bin/algod" | openssl base64 -A); fi
    # The manifest digest is the target digest itself; a seat proposes it first.
    propose_app=$gate propose_release "$owner" 5.1.1 "$target" "$target"
    for voter in "$owner" "$second"; do
        goal app method --app-id "$gate" --from "$voter" --method "$approve_abi" --arg 1 \
            --arg "\"$target\"" --arg "\"$target\"" --arg 0 --box "b64:$(release_box "$target")" --box "b64:$(hold_box "$target")" \
            --box "b64:$(proposal_box "$target")" --fee 10000 >/dev/null
    done
    members=$(printf '%s\n' "$owner" | address_hex)
    nodekey="6e$(unhex "$members" | openssl dgst -sha256 -r | cut -d' ' -f1)"
    scope=$({ printf NodeUp/v1; unhex "$(word_hex "$gate")$nodekey"; } | openssl dgst -sha256 -r | cut -d' ' -f1)
}
book() {
    local approval binding
    binding=$(api "/v2/applications/$gate/box?name=b64:$(release_box "$target" | jq -sRr @uri)" | jq -er .value)
    approval=$(printf '%s' "$binding" | openssl base64 -d -A | head -c 32 | openssl base64 -A)
    local refs=(--app-account "$owner" --foreign-app "$app" --box "$app,addr:$grant"
        --box "b64:$(release_box "$target")" --box "b64:$(unhex "$nodekey" | openssl base64 -A)"
        --box "b64:$(unhex "62$nodekey" | openssl base64 -A)")
    refs+=(--access --box str:calendar --box "b64:$(unhex "6d$members" | openssl base64 -A)")
    goal app method --app-id "$gate" --from "$grant_delegate" \
        --method 'bookNative(byte[32],byte[32],byte[32],uint64,byte[],byte[],uint64,uint8)void' \
        --arg "\"$target\"" --arg "\"$approval\"" --arg "$(consent_arg)" --arg "${booking_expiry:-8000}" \
        --arg "\"$(unhex "$members" | openssl base64 -A)\"" --arg "\"$(unhex "$granthex" | openssl base64 -A)\"" \
        --arg "${booking_hour:-0}" --arg 0 "${refs[@]}" --fee "${booking_fee:-12000}" --out book
    if [[ ${1:-} == reuse ]]; then
        algokey pq sign --keyfile "$lab/delegate.key" --txfile book --outfile signed
        return
    fi
    # A new permit pays for itself and its receipt b||key.
    goal clerk send -f "$grant_delegate" -t "$gate_address" -a "$((2500+400*(33+233) + 2500+400*(34+56) + 22100))" --out rent
    sign_booking
}
sign_booking() {
    cat rent book > booking
    goal clerk group -i booking -o grouped
    if [[ -f $lab/delegate.key ]]; then
        goal clerk split -i grouped -o member.txn
        for index in 0 1; do
            algokey pq sign --keyfile "$lab/delegate.key" --txfile "member-$index.txn" --outfile "sig-$index"
        done
        cat sig-0 sig-1 > signed
    else
        goal clerk sign -i grouped -o signed
    fi
}
snapshot() (
    local phase=$1
    local app=$gate creator=$owner action=check reti_validator='' tmp="$lab/read-$phase"
    mkdir "$tmp"
    local captures="${DELEGATION_SNAPSHOTS:-$lab/captures}/$phase"
    mkdir -p "$captures"
    source "$root/lib/ledger.sh"
    endpoint="http://$endpoint"
    tokenfile="$ALGORAND_DATA/algod.admin.token"
    die() { echo "$*" >&2; exit 1; }
    hash_file() { openssl dgst -sha256 -r "$1" | cut -d' ' -f1; }
    hex64() { [[ $1 =~ ^[0-9a-f]{64}$ ]]; }
    hex_b64() { printf '%s' "$1" | openssl base64 -d -A | od -An -v -tx1 | tr -d ' \n'; }
    capture() {
        local name
        api "$@"
        name=$(printf '%s' "$1" | openssl dgst -sha256 -r | cut -d' ' -f1)
        cp "$2" "$captures/$name.json"
    }
    capture /v2/participation "$tmp/keys"
    capture /v2/status "$tmp/status"
    round=$(jq -er '."last-round"' "$tmp/status")
    capture "/v2/blocks/$round?format=json&header-only=true" "$tmp/block"
    ledger_time=$(jq -er .block.ts "$tmp/block")
    jq -n --argjson app "$app" --arg owner "$owner" --argjson round "$round" --argjson ts "$ledger_time" \
        '{app_id:$app,creator:$owner,round:$round,timestamp:$ts}' > "$captures/config.json"
    config="$captures/config.json"
    read_gates capture
    [[ $stable_snapshot == true ]]
    if [[ $phase == expired || $phase == drift-over ]]; then
        [[ ! -s $tmp/gates && -s $tmp/enrolled ]]
    elif [[ $phase != revoked ]]; then
        [[ -s $tmp/gates && -s $tmp/enrolled ]]
    else
        [[ ! -s $tmp/gates && ! -s $tmp/enrolled ]]
        if [[ -f $lab/profile.json ]]; then
            config=$lab/profile.json
            action=scheduler-preflight
            read_gates capture
            [[ $stable_snapshot == true && -s $tmp/enrolled && ! -s $tmp/gates ]]
            action=check
            read_gates capture
            [[ $stable_snapshot == true && ! -s $tmp/gates && ! -s $tmp/enrolled ]]
            echo 'PASS independent live enrollment cannot reopen a booking tied to a revoked grant'
        fi
    fi
    echo "PASS Bash read-only snapshot for $phase at round $round"
)
if [[ ${TEST_DELEGATION_PAYSET:-0} == 1 ]]; then scope=$(printf 'multi-transaction block' | openssl dgst -sha256 -r | cut -d' ' -f1)
else
    if [[ ${TEST_BOOKING_LAG:-0} == 1 || ${TEST_STAKE_DRIFT:-0} == 1 ]]; then gate_funding=2500000; booking_fee=100000; fi
    create_gate
fi
if [[ ${TEST_GRANT_RENEWAL:-0} == 1 ]]; then
    source "$root/tests/grant-renewal.sh"
    exit 0
fi
if [[ ${TEST_OFFHOST_REVOKE:-0} == 1 ]]; then
    source "$root/tests/offhost-revocation.sh"
    exit 0
fi
if [[ ${TEST_DELEGATION_WIZARD:-0} == 1 ]]; then
    genesis=$(jq -er '."genesis-hash"' network.json)
    "$root/updater.sh" configure --controller goal --data-dir "$ALGORAND_DATA" --state-dir "$lab/state" --creator "$owner" \
        --genesis-hash "$genesis" --app-id "$gate" --mirror https://fixture.invalid > "$lab/profile.json"
    wizard_delegate=$(goal account new | awk '{print $NF}')
    python3 "$root/tests/delegated-onboarding.py" "$root" "$lab/profile.json" "$owner" "$wizard_delegate" 901
fi
make_request 0 "$delegate" 900 "$scope"
source "$root/lib/delegation.sh"
bin=$lab/bin
data=$ALGORAND_DATA
mkdir product
# Compare the product's persisted request against the independent test encoder.
first_round=$(api /v2/status | jq -er '."last-round"')
genesis=$(jq -er '."genesis-hash"' network.json)
# The product grant outlives a small validator's next-hour window: the gate refuses a booking that may expire first.
grant_expiry=9000
# The reserved-window case books windows up to an hour ahead, which the gate lets expire no sooner than 2,000 rounds ahead.
if [[ ${TEST_LONG_REFUND:-0} == 1 || ${TEST_BOOKING_LAG:-0} == 1 ]]; then grant_expiry=50000; fi
d=$(prepare_delegation product product/grant.json "$owner" "$delegate" "$app" "$grant_expiry" "$scope" 0 "$genesis" "$first_round" 1000)
[[ $d == "$(prepare_delegation product product/grant.json "$owner" "$delegate" "$app" "$grant_expiry" "$scope" 0 "$genesis" "$first_round" 1000)" ]]
python3 - <<'PYTHON'
import base64, json, hashlib, struct
from pathlib import Path
p=json.loads(Path("product/grant.json").read_text())
raw=lambda a:base64.b32decode(a+'======')[:32]
request=bytes([p['kind']])+bytes.fromhex(p['scope']+p['nonce'])+struct.pack('>Q',p['expiry'])
params=raw(p['owner'])+raw(p['delegate'])+struct.pack('>QQ',p['registry'],p['settle_by'])+hashlib.sha256(base64.b64decode(p['genesis'])+request).digest()
assert params == Path("product/params").read_bytes() and request == Path("product/request").read_bytes()
PYTHON
cp product/{escrow.teal,params,request} .
fund
grant=$d
granthex=$(od -An -v -tx1 -N32 < <(printf '%s======' "$d" | base32 -d) | tr -d ' \n')
# Submit real payments with individual disallowed variations to this private
# escrow. Feed each actual proof to the AVM and verify atomic refusal.
if [[ ${TEST_DELEGATION_FIELDS:-0} == 1 ]]; then
    original_txid=$txid
    other=$(goal account new | awk '{print $NF}')
    goal clerk send -f "$owner" -t "$other" -a "$((quote+200000))" >/dev/null
    for variation in sender amount note rekey group; do
        from=$owner; paid=$quote; options=(--noteb64 '')
        case $variation in
            sender) from=$other;;
            amount) paid=$((quote+1));;
            note) options=(--note 'private test');;
            rekey) options+=(--rekey-to "$owner");;
        esac
        goal clerk send -f "$from" -t "$d" -a "$paid" "${options[@]}" --out variation-pay
        if [[ $variation == group ]]; then
            goal clerk send -f "$owner" -t "$owner" -a 1 --out variation-peer
            cat variation-pay variation-peer > both
            goal clerk group -i both -o variation-pay
        fi
        goal clerk sign -i variation-pay -o variation-signed
        goal clerk rawsend -f variation-signed > variation-sent
        txid=$(awk '/^Raw transaction ID /{print $4; exit}' variation-sent)
        load_funding_proof
        before_registry=$(balance "$registry"); before_d=$(balance "$d")
        group "$((round+1))" "$((round+20))" 10000
        reason='invalid historical payment'
        if [[ $variation == amount ]]; then reason='amount === Global.minBalance + storage'; fi
        refuse "funding PAY with wrong $variation" "$reason"
        [[ $(balance "$registry") == "$before_registry" && $(balance "$d") == "$before_d" ]]
    done
    txid=$original_txid
    load_funding_proof
fi
escrow_balance_before=$(balance "$d")
registry_balance_before=$(balance "$registry")
registry_before=$(api "/v2/accounts/$registry" | jq -er '."min-balance"')
group "$round" "$((round+20))" 10000
refuse 'current-round proof' 'block BlkSha512_256TxnCommitment'
# At the intersection of both inclusive boundaries the AVM can read exactly
# one block. Increasing both validity bounds by one excludes this same proof.
group "$((round+1))" "$((round+1001))" 10000
goal clerk simulate -t signed -o boundary.json
jq -e '."txn-groups"[0]|(."failure-message"//"")=="" and (."txn-results"|length)==3' boundary.json >/dev/null
echo 'PASS inclusion at FirstValid-1 and LastValid-MaxTxnLife-1'
group "$((round+2))" "$((round+1002))" 10000
refuse 'historical proof one round outside lower bound' 'block BlkSha512_256TxnCommitment'
cp branch original-proof
printf '\xff' >> branch
group "$((round+1))" "$((round+20))" 10000
refuse 'malformed proof' 'branch.length >= 32'
mv original-proof branch
cp request original-request
python3 - <<'PYTHON'
from pathlib import Path
path = Path("request")
request = bytearray(path.read_bytes())
request[1] ^= 1
path.write_bytes(request)
PYTHON
group "$((round+1))" "$((round+20))" 10000
refuse 'different validator scope for the same escrow' 'params.slice(80).equals'
mv original-request request
group "$((round+1))" "$((round+20))" 10000
for shape in incomplete reordered; do
    if [[ $shape == incomplete ]]; then cat deposit close > ungrouped
    else cat call deposit close > ungrouped; fi
    goal clerk group -i ungrouped -o group
    goal clerk sign -i group -o signed --program escrow.teal
    reason='global GroupSize pushint 3 == assert'
    if [[ $shape == reordered ]]; then reason='gtxn 1 TypeEnum pushint 6 == assert'; fi
    refuse "$shape settlement group" "$reason"
done
group "$((round+1))" "$((round+20))" 16000
refuse 'over-budget settlement fee' 'fees <= 16 * Global.minTxnFee'
[[ $(balance "$registry") == "$registry_balance_before" && $(balance "$d") == "$escrow_balance_before" ]]
group "$((round+1))" "$((round+20))" 10000
[[ $(balance "$delegate") == 0 ]]
settle_delegation product product/grant.json "$round" "$(jq -er .idx proof)" "$txid" \
    "$(api /v2/status | jq -er '."last-round"')" "$registry" > accepted
[[ $(grep -c 'committed in round' accepted) == 3 ]]
api "/v2/accounts/$delegate" | jq -e --argjson min "$((12*259000))" '.amount-."min-balance">=$min' >/dev/null
registry_after=$(api "/v2/accounts/$registry" | jq -er '."min-balance"')
[[ $((registry_after-registry_before)) == "$storage" && $(balance "$registry") == "$((registry_balance_before+storage))" ]]
# Re-fund the closed address so a duplicate settlement can reach the registry.
# Its original proof is still valid, and the fresh group has distinct TXIDs.
grant_record() {
    api "/v2/applications/$app/box?name=b64:$(unhex "$granthex" | openssl base64 -A | jq -sRr @uri)" | jq -er .value
}
active_record=$(grant_record)
if [[ ${TEST_LONG_REFUND:-0} == 1 ]]; then
    source "$root/tests/enrollment-refund.sh"
    exit 0
fi
goal clerk send -f "$owner" -t "$d" -a 200000 >/dev/null
tip=$(api /v2/status | jq -er '."last-round"')
group "$tip" "$((tip+20))" 10000
refuse 'duplicate settlement while the grant is active' 'escrow already consumed or wrong storage deposit'
[[ $(grant_record) == "$active_record" && $(balance "$d") == 200000 && $(balance "$registry") == "$((registry_balance_before+storage))" ]]
mkdir grant-fixture
cp params fields gen branch request escrow.teal grant-fixture/
grant_delegate=$delegate; grant_storage=$storage
echo "PASS historical PAY and three D signatures; registry MBR increased by $storage microAlgos"
if [[ ${TEST_DELEGATION_PAYSET:-0} == 1 ]]; then
    jq -e '.idx>0 and .treedepth>=2 and (.proof|length)>0' proof >/dev/null
    echo "PASS standalone PAY settled from a multi-transaction consensus block, leaf $(jq -r .idx proof) at depth $(jq -r .treedepth proof)"
    # A leftmost revocation at depth seven used to exhaust the AVM budget.
    # Submit the payment first, followed by 64 standalone self-payments.
    make_request 1 "$owner" 900 "$granthex"
    goal clerk send -f "$owner" -t "$d" -a "$quote" --noteb64 '' --out revoke
    goal clerk sign -i revoke -o revoke.signed
    for n in {1..64}; do
        goal clerk send -f "$owner" -t "$owner" -a "$((1000+n))" --out filler
        goal clerk sign -i filler -o "filler.$n"
    done
    txid=$(python3 - "$endpoint" "$ALGORAND_DATA" <<'PYTHON'
from http.client import HTTPConnection
from pathlib import Path
import json, sys
client = HTTPConnection(sys.argv[1], timeout=20)
headers = {"X-Algo-API-Token": (Path(sys.argv[2]) / "algod.token").read_text().strip()}
def call(route, payload=None):
    client.request("GET" if payload is None else "POST", "/v2/" + route, payload, headers)
    response = client.getresponse()
    data = response.read()
    assert response.status == 200, data
    return json.loads(data)
call("status/wait-for-block-after/" + str(call("status")["last-round"]))
payment = call("transactions", Path("revoke.signed").read_bytes())["txId"]
for n in range(1, 65):
    call("transactions", Path(f"filler.{n}").read_bytes())
for _ in range(10):
    tip = call("status")["last-round"]
    receipt = call("transactions/pending/" + payment)
    if receipt.get("confirmed-round"):
        break
    assert not receipt.get("pool-error"), receipt["pool-error"]
    call("status/wait-for-block-after/" + str(tip))
else:
    raise SystemExit("Revocation payment was not confirmed")
print(payment)
PYTHON
)
    load_funding_proof
    jq -e '.idx==0 and .treedepth==7' proof >/dev/null
    group "$((round+1))" "$((round+20))" 10000 --box "addr:$grant"
    goal clerk rawsend -f signed >/dev/null
    [[ $(grant_record | openssl base64 -A -d | od -An -tu1 -j104 | xargs) == 0 ]]
    echo 'PASS depth-seven leaf-zero revocation settled and disabled the grant'
    exit 0
fi
if [[ ${TEST_STAKE_DRIFT:-0} == 1 ]]; then
    source "$root/tests/stake-drift.sh"
    exit 0
fi
if [[ ${TEST_BOOKING_LAG:-0} == 1 ]]; then
    source "$root/tests/booking-lag.sh"
    exit 0
fi

if [[ ${TEST_UNSIGNED_BOOKING:-0} == 1 ]]; then
    source "$root/tests/unsigned-booking.sh"
    exit 0
fi

book
goal clerk rawsend -f signed > booked
bookid=$(awk '/^Raw transaction ID /{id=$4}END{print id}' booked)
api "/v2/transactions/pending/$bookid" > booking.json
inner=$(jq '[..|objects|."inner-txns"? // empty|length]|add // 0' booking.json)
if [[ -f $lab/delegate.key ]]; then jq -e '.txn.pqsig.sch=="ZjE="' booking.json >/dev/null; fi
echo "PASS ${1:-ed25519} delegate booked scoped native permit through pinned registry with $inner inner transactions"
if [[ -f $lab/delegate.key ]]; then
    # The first booking paid the permit deposit. Subsequent approvals need only
    # the native Falcon-signed application call and its inner execution fee.
    remaining=$(balance "$grant_delegate")
    for ((approval_number=2;approval_number<=12;approval_number++)); do
        book reuse
        goal clerk rawsend -f signed > rebooked
        grep -q 'committed in round' rebooked
    done
    [[ $(balance "$grant_delegate") == "$((remaining-11*12000))" ]]
    echo 'PASS twelve confirmed native Falcon approvals funded by one owner payment with no delegate top-up'
    # (7.15) The set-level and decline-release files updater.sh writes, signed off the node with algokey pq by the
    # Falcon-1024 delegate member by member, are accepted; the level record reads back.
    "$root/updater.sh" configure --controller goal --data-dir "$ALGORAND_DATA" --state-dir "$lab/falcon-state" --creator "$owner" \
        --app-id "$gate" --genesis-hash "$genesis" --mirror https://fixture.invalid |
        jq --arg id "$granthex" '.delegation_grants=[$id]' > falcon.json
    falcon_send() {
        rm -f falcon-member-*.txn falcon-sig-*
        goal clerk split -i "$1" -o falcon-member.txn >/dev/null
        local count; count=$(find . -maxdepth 1 -name 'falcon-member-*.txn' | wc -l)
        for ((index=0; index<count; index++)); do
            algokey pq sign --keyfile "$lab/delegate.key" --txfile "falcon-member-$index.txn" --outfile "falcon-sig-$index" >/dev/null
            cat "falcon-sig-$index"
        done > falcon-signed
        goal clerk rawsend -f falcon-signed > falcon-sent
        grep -q 'committed in round' falcon-sent
    }
    falcon_level() {
        api "/v2/applications/$gate/box?name=b64:$(unhex "6c$nodekey" | openssl base64 -A | jq -sRr @uri)" | jq -er .value |
            openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n'
    }
    declined_hex=$(printf 'ab%.0s' {1..32})
    "$root/updater.sh" set-level falcon.json --level critical --out "$lab/falcon-level.txn" > falcon-display
    grep -Fq "Deposit $((2500+400*(34+99+32))) microAlgos to " falcon-display
    falcon_send "$lab/falcon-level.txn"
    [[ $(falcon_level | cut -c1-2) == 01 && $(falcon_level | cut -c5-68) == "$(printf '%064d' 0)" ]]
    "$root/updater.sh" decline-release falcon.json --target "$declined_hex" --out "$lab/falcon-decline.txn" > falcon-display
    falcon_send "$lab/falcon-decline.txn"
    [[ $(falcon_level | cut -c1-2) == 01 && $(falcon_level | cut -c5-68) == "$declined_hex" ]]
    jq -e '.txn.pqsig.sch=="ZjE="' <(api "/v2/transactions/pending/$(awk '/^Raw transaction ID /{id=$4}END{print id}' falcon-sent)") >/dev/null
    echo 'PASS (7.15) updater.sh set-level (paying the level record, 68500) and decline-release files signed with algokey pq by a Falcon-1024 delegate are accepted; the level record reads level 1, then the declined binary'
fi
snapshot booked
if [[ ${TEST_ROLLBACK_POLLS:-0} == 1 ]]; then
    source "$root/tests/rollback-polls.sh"
    exit 0
fi
if [[ ${TEST_DELEGATION_MANAGEMENT:-0} == 1 ]]; then
    (
        tmp="$lab/operator"; mkdir "$tmp"
        terminal=true; action=revoke-delegation; endpoint="http://$endpoint"; tokenfile=$ALGORAND_DATA/algod.admin.token
        source "$root/lib/ledger.sh"
        die() { echo "$*" >&2; exit 1; }
        round=$(jq -er '."confirmed-round"' booking.json)
        show_delegation_qr() {
            local revoke=$1
            jq -e --arg owner "$owner" --arg grant "$granthex" \
                '.kind==1 and .owner==$owner and .delegate==$owner and .scope==$grant and .amount==131700' "$revoke" >/dev/null
            goal clerk send -f "$owner" -t "$(jq -er .escrow "$revoke")" -a 131700 --noteb64 '' >/dev/null
        }
        prior_file=$lab/product/revoke-$granthex.json
        prior_addr=$(prepare_delegation "$tmp" "$prior_file" "$owner" "$owner" "$app" "$round" "$granthex" 1 "$genesis" "$((round-2))" 1000)
        cp "$prior_file" "$tmp/original"
        goal clerk send -f "$owner" -t "$prior_addr" -a 131700 --noteb64 '' >/dev/null
        manage_delegation "$lab/product/grant.json" <<< yes
        cmp "$tmp/original" "$prior_file.$prior_addr.saved"
        api "/v2/accounts/$prior_addr" "$tmp/funded"
        [[ $(jq -er .escrow "$prior_file") != "$prior_addr" && $(jq -er '.amount - .rewards' "$tmp/funded") == 131700 ]]
        echo 'PASS expired funded revocation preserved for refund and a fresh request settled'
    )
else
    make_request 1 "$owner" 900 "$granthex"
    fund
    group "$((round+1))" "$((round+20))" 10000 --box "addr:$grant"
    goal clerk rawsend -f signed >/dev/null
fi
goal app call --from "$owner" --app-id "$app" --app-arg str:grant --app-arg "addr:$grant" --box "addr:$grant" --out check
goal clerk sign -i check -o signed
refuse 'revoked grant lookup' 'record.length === 105'
book
refuse 'booking with revoked grant' 'record.length === 105'
snapshot revoked
# Refund D into existence and resubmit the original proof with fresh validity.
cp grant-fixture/* .
d=$grant; delegate=$grant_delegate; storage=$grant_storage
goal clerk send -f "$owner" -t "$d" -a 200000 >/dev/null
fv=$(api /v2/status | jq -er '."last-round"')
revoked_record=$(grant_record)
[[ $revoked_record != "$active_record" ]]
group "$fv" "$((fv+20))" 10000
refuse 'settlement replay after revocation' 'escrow already consumed or wrong storage deposit'
[[ $(grant_record) == "$revoked_record" && $(balance "$d") == 400000 ]]
echo 'PASS revocation by ordinary PAY and permanent consumed escrow'
expiry=$((fv+5))
make_request 0 "$delegate" "$expiry" "$scope"
fund
refund() {
    goal clerk send -f "$d" -t "$owner" -a 0 --close-to "$owner" --firstvalid "$1" --lastvalid "$(($1+10))" --fee 1000 --out close
    goal clerk sign -i close -o signed --program escrow.teal
}
refund "$round"
refuse 'early refund' 'txn FirstValid load 0 extract 72 8 btoi > assert'
while (( $(api /v2/status | jq -er '."last-round"') <= expiry )); do
    goal clerk send -f "$owner" -t "$owner" -a 1 >/dev/null
done
refund "$((expiry+1))"
before=$(balance "$owner")
goal clerk rawsend -f signed >/dev/null
# The escrow's own few microAlgo of participation rewards close out with it.
refunded=$(($(balance "$owner")-before-(quote-1000)))
(( refunded >= 0 && refunded < 100 ))
echo 'PASS permissionless expiry refund with one minimum fee'
if [[ ${TEST_DELEGATION_MANAGEMENT:-0} == 1 ]]; then
    (
        tmp="$lab/operator-refund"; mkdir "$tmp"
        terminal=false; action=refund-delegation; endpoint="http://$endpoint"; tokenfile=$ALGORAND_DATA/algod.admin.token
        source "$root/lib/ledger.sh"
        die() { echo "$*" >&2; exit 1; }
        read_synced_round
        expiry=$((round+2))
        d=$(prepare_delegation product product/refundable.json "$owner" "$grant_delegate" "$app" "$expiry" "$scope" 0 "$genesis" "$round" 1000)
        goal clerk send -f "$owner" -t "$d" -a 3281300 --noteb64 '' >/dev/null
        read_synced_round
        if (manage_delegation "$lab/product/refundable.json") > "$tmp/early" 2>&1; then exit 1; fi
        grep -Fq 'refundable after round' "$tmp/early"
        goal clerk send -f "$owner" -t "$owner" -a 1 >/dev/null
        read_synced_round
        manage_delegation "$lab/product/refundable.json"
        api "/v2/accounts/$d?exclude=all" "$tmp/empty"
        jq -e '.amount==0' "$tmp/empty" >/dev/null
        tmp="$lab/operator-repeat"; mkdir "$tmp"
        manage_delegation "$lab/product/refundable.json" | grep -F 'zero balance'
        echo 'PASS operator revocation and expiry refund from the saved public request'
    )
fi


# Run the owner/manager and assignment checks against a private Réti registry
# with the upstream getter signatures and validator box layout.
assign_pool() {
    goal app call --from "$owner" --app-id "$reti" --app-arg str:set --app-arg "addr:$1" \
        --app-arg "addr:$2" --app-arg "int:$3" --box b64:dgAAAAAAAAAB >/dev/null
}
reti_key="72$(word_hex 1)$(word_hex 1)"
slots="$(word_hex "$reti")$(word_hex 0)$(word_hex 0)"
pool_digest=$(printf '%s\n' "$pool" | address_hex | { read -r h; unhex "$h"; } | openssl dgst -sha256 -r | cut -d' ' -f1)
reti_scope=$({ printf NodeUp/v1; unhex "$(word_hex "$gate")$reti_key$slots$pool_digest"; } | openssl dgst -sha256 -r | cut -d' ' -f1)
make_request 0 "$grant_delegate" 900 "$reti_scope"
fund
group "$((round+1))" "$((round+20))" 10000
goal clerk rawsend -f signed >/dev/null
reti_booking() {
    local binding approval
    binding=$(api "/v2/applications/$gate/box?name=b64:$(release_box "$target" | jq -sRr @uri)" | jq -er .value)
    approval=$(printf '%s' "$binding" | openssl base64 -d -A | head -c 32 | openssl base64 -A)
    goal app method --app-id "$gate" --from "$grant_delegate" \
        --method 'bookReti(byte[32],byte[32],byte[32],uint64,uint64,uint64,byte[24],byte[32],uint64,uint8)void' \
        --arg "\"$target\"" --arg "\"$approval\"" --arg "$(consent_arg)" --arg 800 --arg 1 --arg 1 \
        --arg "\"$(unhex "$slots" | openssl base64 -A)\"" --arg "\"$(printf '%s\n' "$d" | address_hex | { read -r h; unhex "$h"; } | openssl base64 -A)\"" --arg 0 --arg 0 \
        --access --foreign-app "$reti" --foreign-app "$app" --app-account "$pool" --box "$app,addr:$d" \
        --box "$reti,b64:dgAAAAAAAAAB" --box str:calendar --box "b64:$(unhex "6d$reti_key" | openssl base64 -A)" --box "b64:$(release_box "$target")" \
        --box "b64:$(unhex "$reti_key" | openssl base64 -A)" --box "b64:$(unhex "62$reti_key" | openssl base64 -A)" --fee 20000 --out book
    goal clerk send -f "$grant_delegate" -t "$gate_address" -a "$((2500+400*(17+289) + 2500+400*(18+56) + 16100))" --out rent
    sign_booking
}
assign_pool "$owner" "$grant_delegate" "$reti"
reti_booking
goal clerk rawsend -f signed >/dev/null
echo 'PASS current Réti owner delegated node booking to manager'
other_owner=$(goal account new | awk '{print $NF}')
assign_pool "$other_owner" "$owner" "$reti"
reti_booking
refuse 'grant from manager after Réti owner transfer' 'invalid delegation'
assign_pool "$owner" "$grant_delegate" 0
reti_booking
refuse 'Réti booking after pool reassignment' 'assignment changed'

# The macOS installer drives enrollment without prompts: a generated delegate,
# a fixed expiry, and one payment from the owner. Exercise that entry point.
if [[ ${TEST_AUTO_ENROLL:-0} == 1 ]]; then
    genesis=$(jq -er '."genesis-hash"' network.json)
    auto_profile=$lab/auto.json
    "$root/updater.sh" configure --controller goal --data-dir "$ALGORAND_DATA" --state-dir "$lab/state-auto" \
        --creator "$owner" --genesis-hash "$genesis" --app-id "$gate" --mirror https://fixture.invalid > "$auto_profile"
    tip=$(api /v2/status | jq -er '."last-round"')
    python3 "$root/tests/delegated-onboarding.py" "$root" "$auto_profile" "$owner" ed25519 "$((tip+50))" auto
fi
