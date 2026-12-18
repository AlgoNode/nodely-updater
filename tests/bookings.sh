#!/bin/bash
# Real AVM execution on a disposable dev-mode network.
set -Eeuo pipefail
trap 'echo "Calendar test failed at ${BASH_SOURCE[0]}:$LINENO" >&2' ERR
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
lab=$(mktemp -d)
net=$lab/network
export ALGORAND_DATA=$net/Node
trap 'goal network stop -r "$net" >/dev/null 2>&1 || :; rm -rf "$lab"' EXIT
# The updater checks that one daemon owns its binary. Each private network
# gets a separate inode even when multiple acceptance jobs share the host.
mkdir "$lab/bin"
for tool in algod goal kmd algocfg algokey; do cp "$(command -v "$tool")" "$lab/bin/$tool"; done
export PATH=$lab/bin:$PATH
cat > "$lab/template" <<'JSON'
{"Genesis":{"LastPartKeyRound":1000,"Wallets":[{"Name":"Tiny","Stake":0.5,"Online":true},{"Name":"Large","Stake":6,"Online":true},{"Name":"Medium","Stake":5,"Online":true},{"Name":"Two","Stake":2,"Online":true},{"Name":"One","Stake":1,"Online":true},{"Name":"Ten","Stake":10,"Online":true},{"Name":"Partial","Stake":3.6,"Online":true},{"Name":"Rest","Stake":71.9,"Online":true}]},"Nodes":[{"Name":"Node","Wallets":[{"Name":"Tiny"},{"Name":"Large"},{"Name":"Medium"},{"Name":"Two"},{"Name":"One"},{"Name":"Ten"},{"Name":"Partial"},{"Name":"Rest"}]}]}
JSON
# Genesis stake is a percentage of 10 billion ALGO. Check the generated balances
# below so that rounding cannot silently move either test across the boundary.
# Keep rewards from pushing the all-online fixture above the real network's
# supply limit during the optional Réti participation lookback.
jq '.Genesis.RewardsPoolBalance=100000 |
    ([{Name:"Below",Stake:0.00029999999999,Online:true},{Name:"Floor",Stake:0.0003,Online:true}] +
    [range(20)|{Name:("Small"+tostring),Stake:0.1,Online:true}]) as $extra |
    .Genesis.Wallets[-1].Stake -= ($extra|map(.Stake)|add) |
    .Genesis.Wallets += $extra |
    .Nodes[0].Wallets += [$extra[]|{Name}]' "$lab/template" > "$lab/with-small"
mv "$lab/with-small" "$lab/template"
goal network create --devMode -r "$net" -n calendar -t "$lab/template" >/dev/null
algocfg set -d "$ALGORAND_DATA" -p EndpointAddress -v '127.0.0.1:0'
# Importing 30 participation keys can exceed algod's default lock timer on a busy runner.
algocfg set -d "$ALGORAND_DATA" -p DeadlockDetectionThreshold -v 180
goal network start -r "$net" >/dev/null
endpoint=$(cat "$ALGORAND_DATA/algod.net")
[[ $endpoint =~ ^127\.0\.0\.1:[0-9]+$ ]]
api() { curl -q --noproxy '*' -fsS -H "X-Algo-API-Token: $(cat "$ALGORAND_DATA/algod.token")" "http://$endpoint$1"; }
addr() { jq -er --arg n "$1" '.alloc[]|select(.comment==$n)|.addr' "$ALGORAND_DATA/genesis.json"; }
tiny=$(addr Tiny); large=$(addr Large); medium=$(addr Medium); two=$(addr Two); one=$(addr One); ten=$(addr Ten); rest=$(addr Rest)
# Advance only this disposable dev-mode ledger's timestamps.
timestamp() { local r; r=$(api /v2/status | jq -r '."last-round"'); api "/v2/blocks/$r?header-only=true&format=json" | jq -r .block.ts; }
set_offset() {
    curl -q --noproxy '*' -fsS -X POST -H "X-Algo-API-Token: $(cat "$ALGORAND_DATA/algod.admin.token")" "http://$endpoint/v2/devmode/blocks/offset/$1" >/dev/null
}
advance_to() {
    set_offset "$(($1-$(timestamp)))"
    goal clerk send -f "$tiny" -t "$tiny" -a 0 >/dev/null
    set_offset 1
}
# Pin the ledger clock one minute into the next UTC hour. From here every block
# adds one second, so the checks below see the same hour positions on every run:
# Tiny's next-hour booking starts about 3,500 ledger seconds later, while the
# test needs about 100 blocks until its last 'member already booked' check. On
# the wall clock that booking could open mid-test and no longer hold Tiny, as
# 'member already booked' guards only a future start. The genesis block has no
# timestamp, so a first block takes the wall clock.
goal clerk send -f "$tiny" -t "$tiny" -a 0 >/dev/null
advance_to "$(( ( $(timestamp)/3600 + 1 )*3600 + 60 ))"
source "$root/tests/governance.sh"
source "$root/tests/private-grants.sh"
delegation=$(private_registry "$tiny")
roster=$(jq -cn --args '$ARGS.positional' "$tiny" "$medium" "$two")
printf '#pragma version 11\nint 1\n' > "$lab/reti-clear.teal"
registry=$(goal app create --creator "$tiny" --approval-prog "$root/tests/fixtures/booking-registry.teal" --clear-prog "$lab/reti-clear.teal" --global-byteslices 1 --global-ints 0 --local-ints 0 --local-byteslices 0 | awk '/Created app with app index/{print $NF}')
pool=$(goal app info --app-id "$registry" | awk '/Application account:/{print $NF}')
goal clerk send -f "$tiny" -t "$pool" -a 2000000 >/dev/null
vbox=b64:dgAAAAAAAAAB
assign() {
    goal app call --from "$tiny" --app-id "$registry" --app-arg str:set --app-arg "addr:$1" --app-arg "addr:$medium" --app-arg "int:$2" --box "$vbox" >/dev/null
}
assign "$tiny" "$registry"
app=$(goal app method --create --from "$tiny" --method 'create(address[],address,uint64,uint64,uint64)void' \
    --arg "$roster" --arg "\"$tiny\"" --arg "$registry" --arg "$delegation" --arg 259200 --foreign-app "$delegation" --approval-prog "$root/contract/approval.teal" \
    --clear-prog "$root/contract/clear.teal" --extra-pages 4 --box str:install.sh --global-byteslices 44 --global-ints 17 --local-ints 0 --local-byteslices 0 \
    --fee 20000 | awk '/Created app with app index/{print $NF}')
app_state() { api "/v2/applications/$app"; }
escrow=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
goal clerk send -f "$tiny" -t "$escrow" -a 8000000 >/dev/null
delegate=$(goal account new | awk '{print $NF}')
target=$(printf 'calendar test' | openssl dgst -sha256 -binary | openssl base64 -A)
targ="\"$target\""
call() { local sender=$1 sig=$2; shift 2; method_refs "$sender" "$sig" "$@"; goal app method --from "$sender" --app-id "$app" --method "$sig" --fee 100000 "${refs[@]}" "$@" > "$lab/result"; }
# The manifest (here the target digest itself) lists this release and the second one approved below.
propose_release "$tiny" 5.1.1 "$targ" "$targ" "$(printf 'second release' | openssl dgst -sha256 -binary | openssl base64 -A)"
for addr in "$tiny" "$medium"; do call "$addr" "$approve_abi" --arg 1 --arg "$targ" --arg "$targ" --arg 0; done
approval=$(approval_arg "$target"); consent=$(consent_arg)
deny() {
    local reason=$1; shift
    if "$@" > "$lab/deny" 2>&1; then echo "Unexpected acceptance: $*" >&2; exit 1; fi
    python3 "$root/tests/avm-refusal.py" "$lab/deny" "$reason" "$app=$root/contract/approval.teal" "$delegation=$root/contract/delegation/approval.teal"
}
permit() {
    local key members
    members=$(printf '%s\n' "$@" | address_hex | LC_ALL=C sort | tr -d '\n')
    key="6e$(unhex "$members" | delegation_digest)"
    api "/v2/applications/$app/box?name=b64:$(unhex "$key" | openssl base64 -A | jq -sRr @uri)" | jq -er .value |
      python3 -c 'import base64,struct; print(*struct.unpack(">QQQ",base64.b64decode(input())[145:169]))'

}
# Tiny's first permit with a faulty storage deposit: none, one microAlgo short, to
# another receiver, or from another sender. The subshell keeps the shared helper.
faulty_deposit() (
    payer=$1 receiver=$2 short=$3
    # shellcheck disable=SC2329 # book calls it.
    send_booking() {
        if [[ $payer == none ]]; then cp "$lab/book" "$lab/group"
        else
            goal clerk send -f "$payer" -t "$receiver" -a "$(($2 - short))" --out "$lab/rent" || return 1
            cat "$lab/rent" "$lab/book" > "$lab/ungrouped"
            goal clerk group -i "$lab/ungrouped" -o "$lab/group" || return 1
        fi
        goal clerk sign -i "$lab/group" -o "$lab/signed" || return 1
        goal clerk rawsend -f "$lab/signed" > "$lab/result"
    }
    book "$tiny" 0
)
deny 'Txn.groupIndex > 0' faulty_deposit none '' 0
deny 'missing permit storage deposit' faulty_deposit "$delegate" "$escrow" 1
deny 'missing permit storage deposit' faulty_deposit "$delegate" "$tiny" 0
deny 'missing permit storage deposit' faulty_deposit "$tiny" "$escrow" 0
echo 'PASS a new permit needs its exact storage deposit, paid by the caller to the app account in the preceding transaction'
book "$tiny" 0
# The booking call is the last raw transaction of the group; its log carries GateOpened(sender, target, expiry, cycle).
booked_event() { api "/v2/transactions/pending/$(awk '/^Raw transaction ID /{id=$4}END{print id}' "$lab/result")" > "$lab/confirmed.json"; event_hex "$1"; }
[[ $(booked_event 'GateOpened(address,byte[32],uint64,uint64)') == "$(address_hex <<< "$delegate")$(arg_hex "$targ")$(word_hex 50000)$(word_hex 0)" ]]
echo 'PASS bookNative logs GateOpened(sender, target, expiry, cycle) with the same bytes as before the booking event moved into book()'
read -r start end weight <<< "$(permit "$tiny")"
((start%3600==0 && end==start+300 && weight==1010000))
deny 'node exceeds hourly capacity' book "$rest" 0
ts=$(api /v2/status | jq -r '."last-round"')
ts=$(api "/v2/blocks/$ts?header-only=true&format=json" | jq -r .block.ts)
hour=$(( (ts/3600+2)*3600 ))
book "$one" 0
read -r start end weight <<< "$(permit "$one")"
((end==start+300 && weight>=10500 && weight<=10502))
book "$ten" "$((hour+25200))"
read -r start end weight <<< "$(permit "$ten")"
((end==start+300 && weight==100000))
deny 'requested hour full' book "$two" "$((hour+25200))"
echo "PASS $HOSTNAME: exactly 1% takes stake-weighted path, exactly 10% fits and consumes a full hour"
deny 'hour outside calendar' book "$large" "$((hour+1))"
deny 'hour outside calendar' book "$large" "$((hour+86400))"
book "$large" "$hour"
read -r a end weight <<< "$(permit "$large")"
((a/3600==hour/3600 && end==a+300 && weight>=62998 && weight<=63003))
# Capacity is shared even when the owner selects a different approved release.
first_target=$targ; first_approval=$approval
second=$(printf 'second release' | openssl dgst -sha256 -binary | openssl base64 -A)
for addr in "$tiny" "$medium"; do call "$addr" "$approve_abi" --arg 2 --arg "\"$second\"" --arg "$targ" --arg 0; done
targ="\"$second\""; approval=$(approval_arg "$second")
deny 'requested hour full' book "$medium" "$hour"
targ=$first_target; approval=$first_approval
book "$two" "$hour"
read -r b end weight <<< "$(permit "$two")"
((b/3600==hour/3600 && b>=a+2700))
book "$medium" 0
read -r c end weight <<< "$(permit "$medium")"
((c>ts && c<hour))
cancel "$large"
book "$medium" "$hour"
read -r c end weight <<< "$(permit "$medium")"
((c/3600==hour/3600))
echo "PASS $HOSTNAME: small next-hour start, oversized refusal, requested horizon, 10% capacity, five-minute staggering, first available, replacement and cancellation"
# A second native participant must delegate the exact account set to the signer.
skip_owner=$tiny
deny 'record.length === 105' book_members 0 "$large" "$tiny"
skip_owner=''
# The single-account booking still holds Tiny, even for a different hour.
deny 'member already booked' book_members 0 "$large" "$tiny"
cancel "$tiny"
book_members 0 "$large" "$tiny"
read -r start end weight <<< "$(permit "$large" "$tiny")"
((weight>=68248 && weight<=68253 && end==start+300))
deny 'member already booked' book "$large" "$((hour+4*3600))"
deny 'member already booked' book "$tiny" 1
[[ $(permit "$large" "$tiny") == "$start $end $weight" ]]
cancel "$large" "$tiny"
# Mixed rosters still count the online member. An offline key alone never uses the calendar.
offline=$(goal account new | awk '{print $NF}')
goal clerk send -f "$tiny" -t "$offline" -a 10000000 >/dev/null
calendar_value() { api "/v2/applications/$app/box?name=str:calendar" | jq -er .value; }
before=$(calendar_value)
# These calls still use the genesis balance round for voting stake.
below=$(addr Below); floor=$(addr Floor)
jq -e '(.alloc|map(select(.comment=="Below" or .comment=="Floor")|{key:.comment,value:.state.algo})|from_entries) |
    .Below==29999999999 and .Floor==30000000000' "$ALGORAND_DATA/genesis.json" >/dev/null
book "$below" 0
read -r start end weight <<< "$(permit "$below")"
((weight==1000000 && end==start+300))
[[ $(calendar_value) == "$before" ]]
book "$floor" 0
read -r start end weight <<< "$(permit "$floor")"
((weight==1010000 && start%60==0))
[[ $(calendar_value) != "$before" ]]
cancel "$floor"
echo 'PASS one microAlgo below 30,000 ALGO is immediate, exactly 30,000 ALGO uses the calendar'
before=$(calendar_value)
for mode in 0 1; do
    book "$offline" "$mode"
    read -r start end weight <<< "$(permit "$offline")"
    ((weight==1000000 && end==start+300))
    [[ $(calendar_value) == "$before" ]]
done
deny 'below scheduling floor' book "$offline" "$hour"
book_members 0 "$large" "$offline"
read -r start end weight <<< "$(permit "$large" "$offline")"
((weight>=62998 && weight<=63003))
cancel "$large" "$offline"
echo 'PASS overlapping rosters cannot double reserve a member, cancellation releases it, and offline bookings leave the calendar unchanged'
echo "PASS $HOSTNAME: native multi-account booking requires explicit delegation and charges combined stake"
# The registry is a test double with the upstream getter signatures and validator box layout.
rkey=$(printf 'r\0\0\0\0\0\0\0\1\0\0\0\0\0\0\0\1' | openssl base64 -A)
bkey=$({ printf b; printf '%s' "$rkey" | openssl base64 -A -d; } | openssl base64 -A)
slots=$(python3 -c 'import struct,base64,sys; print(base64.b64encode(struct.pack(">QQQ",int(sys.argv[1]),0,0)).decode())' "$registry")
pool_key=$(delegation_key "$pool")
reti_scope=$(private_scope "72$(word_hex 1)$(word_hex 1)$(word_hex "$registry")$(word_hex 0)$(word_hex 0)$(unhex "$pool_key" | delegation_digest)")
reti_grant=$(private_grant "$tiny" "$delegate" "$reti_scope")
reti() {
    local sender=$1 node=$2
    res=(--access --foreign-app "$registry" --foreign-app "$delegation" --box "$delegation,addr:$reti_grant" --box "$registry,$vbox"
        --box "b64:$rkey" --box "b64:$bkey" --box "b64:$(prefixed_box m "$rkey")" --box "b64:$(release_box "$(jq -r . <<< "$targ")")" --app-account "$pool" --box str:calendar)
    goal app method --app-id "$app" --from "$sender" --method 'bookReti(byte[32],byte[32],byte[32],uint64,uint64,uint64,byte[24],byte[32],uint64,uint8)void' \
        --arg "$targ" --arg "$approval" --arg "$consent" --arg 50000 --arg 1 --arg "$node" --arg "\"$slots\"" \
        --arg "$(json_bytes "$(delegation_key "$reti_grant")")" --arg 0 --arg 0 "${res[@]}" --fee 100000 --out "$lab/book" || return 1
    send_booking "$sender" "$reti_permit_rent"
}
deny 'invalid delegation' reti "$medium" 1
deny 'assignment changed' reti "$delegate" 2
reti "$delegate" 1
[[ $(booked_event 'RetiGateOpened(uint64,uint64,byte[32],uint64)') == "$(word_hex 1)$(word_hex 1)$(arg_hex "$targ")$(word_hex 50000)" ]]
echo 'PASS bookReti logs RetiGateOpened(validator, node, target, expiry) with the same bytes as before the booking event moved into book()'
# Read the real receipt with the production decoder and a scoped participation inventory.
source "$root/lib/booking.sh"
tmp=$lab/view; mkdir "$tmp"; reti_validator=1; reti_node=1; cycle=0; gate_format=3
die() { echo "$*" >&2; exit 1; }
hex_b64() { printf '%s' "$1" | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n'; }
hex64() { [[ $1 =~ ^[0-9a-f]{64}$ ]]; }
# Like the production reader, an absent box (here the level record l||key, HTTP 404) reads as {}.
reader() { api "$1" > "$2" || { [[ ${3:-} == box && $1 == */box\?name=* ]] && echo '{}' > "$2"; }; }
check_view() {
    ledger_time=$(timestamp)
    round=$(api /v2/status | jq -r '."last-round"')
    app_state > "$tmp/app"; : > "$tmp/pending"
    printf '%s\t0\n' "$pool" > "$tmp/members"
    delegated_candidate reader
    count_calendar=true; verify_bookings reader
    if command -v pwsh >/dev/null; then
        local expected=0
        if [[ -s $tmp/gates ]]; then expected=1; fi
        pwsh -NoProfile -File "$root/tests/reti-reader.ps1" "$endpoint" "$ALGORAND_DATA/algod.token" "$app" "$registry" "$round" "$expected" "$delegation" "$pool_key"
    fi
}
check_view; [[ -s $tmp/gates ]]
assign "$two" "$registry"
check_view; [[ ! -s $tmp/gates ]]
deny 'invalid delegation' reti "$delegate" 1
reti_grant=$(private_grant "$two" "$delegate" "$reti_scope")
reti "$delegate" 1
assign "$two" 0
check_view; [[ ! -s $tmp/gates ]]
deny 'assignment changed' reti "$delegate" 1
assign "$two" "$registry"
reti_cancel() {
    local all=("${res[@]}")
    mapfile -t -O "${#all[@]}" all < <(cancel_refs "72$(word_hex 1)$(word_hex 1)" no-release)
    unique_refs all
    goal app method --from "$1" --app-id "$app" --method 'cancelReti(uint64,uint64,byte[24],byte[32])void' \
        --arg 1 --arg 1 --arg "\"$slots\"" --arg "$(json_bytes "$(delegation_key "$reti_grant")")" "${all[@]}" --fee 100000
}
reti_cancel "$delegate" >/dev/null
reti "$delegate" 1
private_grant "$two" "$two" "$(delegation_key "$reti_grant")" '' 1 >/dev/null
deny 'record.length === 105' reti_cancel "$delegate"
deny 'record.length === 105' reti_cancel "$medium"
reti_cancel "$two" >/dev/null
echo "PASS $HOSTNAME: Reti registry owner, manager refusal, node scope, owner transfer, reassignment, cancellation"
# Optional full pool registration takes a protocol balance lookback of private rounds.
if [[ ${NODEUP_TEST_RETI_POOL:-0} == 1 ]]; then
    source "$root/tests/reti-pool.sh"
fi
# 6% reserves 6.30%. A 3.60% validator fits alongside it, using only
# 3.70% of its desired 3.78%. Both stored charges exhaust the 10% cap.
partial=$(addr Partial)
reserve_hour=$((hour+5*3600))
book "$large" "$reserve_hour"
book "$partial" "$reserve_hour"
before_large=$(permit "$large"); before_partial=$(permit "$partial")
read -r _ _ large_charge <<< "$before_large"
read -r partial_start _ partial_charge <<< "$before_partial"
((partial_start/3600==reserve_hour/3600 && partial_charge>=36997 && partial_charge<=37002 && large_charge+partial_charge==100000))
deny 'requested hour full' book "$two" "$reserve_hour"

# The growth reserve is part of the one policy vote; the other values keep their defaults.
reserve_abi='setPolicy(uint64,uint64,uint64,uint64,uint64,uint64)void'
reserve_vote() { call "$1" "$reserve_abi" --arg "$2" --arg 15 --arg 20 --arg 10000 --arg "$3" --arg 30900; }
reserve_bps() { state_field Z3Jvd3RoQnBz uint; }
seq=$(sequence)
[[ $(reserve_bps) == 500 ]]
deny 'invalid growth reserve' reserve_vote "$tiny" "$seq" 10001
deny 'not a current admin' reserve_vote "$delegate" "$seq" 200
reserve_vote "$tiny" "$seq" 200
reserve_vote "$two" "$seq" 0
[[ $(sequence) == "$seq" && $(reserve_bps) == 500 ]]
reserve_vote "$medium" "$seq" 200
[[ $(reserve_bps) == 200 && $(sequence) == "$((seq+1))" ]]
deny 'stale governance sequence' reserve_vote "$two" "$seq" 0
[[ $(permit "$large") == "$before_large" && $(permit "$partial") == "$before_partial" ]]
deny 'requested hour full' book "$two" "$reserve_hour"
# Replacement refunds the original charge and uses the new policy in the same hour.
book "$large" "$reserve_hour"
read -r start _ charge <<< "$(permit "$large")"
((start/3600==reserve_hour/3600 && charge>=61198 && charge<=61203))
[[ $(permit "$partial") == "$before_partial" ]]
echo 'PASS governed 5% growth reserve, partial fit up to exactly 10%, and original charges retained until rebooking'

future=$(( ( $(timestamp)/3600 + 3 )*3600 ))
book "$large" "$future"
read -r start end weight <<< "$(permit "$large")"
deny 'txn OnCompletion ! assert' goal app optin --app-id "$app" --box str:install.sh --from "$large"
deny 'requested hour full' book "$medium" "$future"
advance_to "$((start+1))"
cancel "$large"
deny 'requested hour full' book "$medium" "$future"
book "$medium" 0
read -r next end weight <<< "$(permit "$medium")"
((next/3600==future/3600+1))
advance_to "$((future+25*3600+1))"
book "$medium" "$((future+25*3600))"
read -r next end weight <<< "$(permit "$medium")"
((next/3600==future/3600+25))
echo "PASS $HOSTNAME: unrelated application calls preserve charge, opened capacity survives cancellation, full hour rolls forward, ring reuse after 25 hours"
# Revoke after booking, before the start. Only an owner can release the
# capacity. The original grant remains revoked when another scope books it.
owner_cancel() {
    local signer=$1 member=$2
    prepare_native "$member"
    mapfile -t -O "${#refs[@]}" refs < <(cancel_refs "$node_key")
    unique_refs refs
    goal app method --from "$signer" --app-id "$app" --method 'cancel(byte[],byte[])void' \
        --arg "$(json_bytes "$members_hex")" --arg '""' "${refs[@]}" --fee 100000
}
future=$(( ( $(timestamp)/3600 + 2 )*3600 ))
book "$large" "$future"
deny 'requested hour full' book "$medium" "$future"
# prepare_native resets node_key from the given member, independent of the last call.
prepare_native "$large"
large_grant=$(delegation_address "$grants_hex")
private_grant "$large" "$large" "$(delegation_key "$large_grant")" '' 1 >/dev/null
deny 'record.length === 105' cancel "$large"
deny 'current booking owner required' owner_cancel "$delegate" "$large"
owner_cancel "$large" "$large" >/dev/null
deny 'record.length === 105' book "$large" "$future"
book "$medium" "$future"
read -r start end weight <<< "$(permit "$medium")"
((start/3600==future/3600))
prepare_native "$medium"
medium_grant=$(delegation_address "$grants_hex")
private_grant "$medium" "$medium" "$(delegation_key "$medium_grant")" '' 1 >/dev/null
advance_to "$((start+1))"
owner_cancel "$medium" "$medium" >/dev/null
# A validator at or just below 10% cannot fit beside the opened window's 5%.
deny 'requested hour full' book "$ten" "$future"
echo 'PASS owner cancellation reclaimed a future reservation while the delegate stayed revoked, and preserved the charge after opening'
printf 'Maximum confirmed inner transactions across these booking cases: %s\n' "$(sort -nr "$lab/inner-counts" | head -1)"

source "$root/tests/small-calendar.sh"
