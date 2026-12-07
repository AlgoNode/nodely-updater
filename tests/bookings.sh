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
{"Genesis":{"LastPartKeyRound":1000,"Wallets":[{"Name":"Tiny","Stake":0.5,"Online":true},{"Name":"Large","Stake":6,"Online":true},{"Name":"Medium","Stake":5,"Online":true},{"Name":"Two","Stake":2,"Online":true},{"Name":"One","Stake":1,"Online":true},{"Name":"Ten","Stake":10,"Online":true},{"Name":"Rest","Stake":75.5,"Online":true}]},"Nodes":[{"Name":"Node","Wallets":[{"Name":"Tiny"},{"Name":"Large"},{"Name":"Medium"},{"Name":"Two"},{"Name":"One"},{"Name":"Ten"},{"Name":"Rest"}]}]}
JSON
goal network create --devMode -r "$net" -n calendar -t "$lab/template" >/dev/null
algocfg set -d "$ALGORAND_DATA" -p EndpointAddress -v '127.0.0.1:0'
goal network start -r "$net" >/dev/null
endpoint=$(cat "$ALGORAND_DATA/algod.net")
[[ $endpoint =~ ^127\.0\.0\.1:[0-9]+$ ]]
api() { curl -q --noproxy '*' -fsS -H "X-Algo-API-Token: $(cat "$ALGORAND_DATA/algod.token")" "http://$endpoint$1"; }
addr() { jq -er --arg n "$1" '.alloc[]|select(.comment==$n)|.addr' "$ALGORAND_DATA/genesis.json"; }
tiny=$(addr Tiny); large=$(addr Large); medium=$(addr Medium); two=$(addr Two); one=$(addr One); ten=$(addr Ten); rest=$(addr Rest)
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
app=$(goal app method --create --from "$tiny" --method 'create(address[],address,uint64,uint64)void' \
    --arg "$roster" --arg "\"$tiny\"" --arg "$registry" --arg "$delegation" --foreign-app "$delegation" --approval-prog "$root/contract/approval.teal" \
    --clear-prog "$root/contract/clear.teal" --extra-pages 1 --global-byteslices 24 --global-ints 6 --local-ints 0 --local-byteslices 0 \
    --fee 20000 | awk '/Created app with app index/{print $NF}')
app_state() { api "/v2/applications/$app"; }
escrow=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
goal clerk send -f "$tiny" -t "$escrow" -a 8000000 >/dev/null
delegate=$(goal account new | awk '{print $NF}')
target=$(printf 'calendar test' | openssl dgst -sha256 -binary | openssl base64 -A)
targ="\"$target\""
call() { local sender=$1 sig=$2; shift 2; method_refs "$sender" "$sig" "$@"; goal app method --from "$sender" --app-id "$app" --method "$sig" --fee 100000 "${refs[@]}" "$@" > "$lab/result"; }
for addr in "$tiny" "$medium"; do call "$addr" "$approve_abi" --arg 1 --arg "$targ" --arg "$targ"; done
approval=$(approval_arg "$target"); consent=$(consent_arg)
# Every ID comes from a proved PAY on this ledger. A missing grant is represented
# by an absent box, and the registry itself decides if a booking can proceed.
prepare_native() {
    members_hex=$(printf '%s\n' "$@" | address_hex | LC_ALL=C sort | tr -d '\n')
    node_key="6e$(unhex "$members_hex" | delegation_digest)"
    local scope owner key grant
    scope=$(private_scope "$node_key")
    grants_hex=''; refs=(--access --foreign-app "$delegation" --box str:calendar)
    while IFS= read -r key; do
        owner=$(delegation_address "$key")
        if [[ $owner == "${skip_owner:-}" ]]; then grant=$owner
        else grant=$(private_grant "$owner" "$delegate" "$scope") || return 1; fi
        grants_hex+=$(delegation_key "$grant")
        refs+=(--box "$delegation,addr:$grant" --app-account "$owner")
    done < <(printf '%s\n' "$@" | address_hex | LC_ALL=C sort)
    refs+=(--box "b64:$(unhex "$node_key" | openssl base64 -A)" --box "b64:$(unhex "62$node_key" | openssl base64 -A)")
}
json_bytes() { unhex "$1" | openssl base64 -A | jq -Rs .; }
send_booking() {
    local signer=$1 size=$2
    goal clerk send -f "$signer" -t "$escrow" -a "$size" --out "$lab/rent" || return 1
    cat "$lab/rent" "$lab/book" > "$lab/ungrouped"
    goal clerk group -i "$lab/ungrouped" -o "$lab/group" || return 1
    goal clerk sign -i "$lab/group" -o "$lab/signed" || return 1
    goal clerk rawsend -f "$lab/signed" > "$lab/result" || return 1
    local id inners
    id=$(awk '/^Raw transaction ID /{id=$4}END{print id}' "$lab/result")
    inners=$(api "/v2/transactions/pending/$id" | jq -er '[..|objects|."inner-txns"? // empty|length]|add // 0') || return 1
    printf '%s\n' "$inners" >> "$lab/inner-counts"
}
book_members() {
    local requested=$1; shift
    prepare_native "$@" || return 1
    goal app method --from "$delegate" --app-id "$app" --method 'bookNative(byte[32],byte[32],byte[32],uint64,byte[],byte[],uint64)void' \
        --arg "$targ" --arg "$approval" --arg "$consent" --arg 10000 --arg "$(json_bytes "$members_hex")" \
        --arg "$(json_bytes "$grants_hex")" --arg "$requested" "${refs[@]}" --box "b64:$(release_box "$(jq -r . <<< "$targ")")" \
        --fee 100000 --out "$lab/book" || return 1
    send_booking "$delegate" "$((2500+400*(33+200+32*$#)))"
}
book() { book_members "$2" "$1"; }
cancel() {
    prepare_native "$1" || return 1
    goal app method --from "$delegate" --app-id "$app" --method 'cancel(byte[],byte[])void' \
        --arg "$(json_bytes "$members_hex")" --arg "$(json_bytes "$grants_hex")" "${refs[@]}" --fee 100000 > "$lab/result"
}
deny() {
    if "$@" > "$lab/deny" 2>&1; then echo "Unexpected acceptance: $*" >&2; exit 1; fi
    grep -Eq 'logic eval error' "$lab/deny" || { cat "$lab/deny" >&2; exit 1; }
}
permit() {
    local key members
    members=$(printf '%s\n' "$@" | address_hex | LC_ALL=C sort | tr -d '\n')
    key="6e$(unhex "$members" | delegation_digest)"
    api "/v2/applications/$app/box?name=b64:$(unhex "$key" | openssl base64 -A | jq -sRr @uri)" | jq -er .value |
      python3 -c 'import base64,struct; print(*struct.unpack(">QQQ",base64.b64decode(input())[144:168]))'

}
book "$tiny" 0
read -r start end weight <<< "$(permit "$tiny")"
((start>0 && end==0 && weight<=10000))
deny book "$rest" 0
ts=$(api /v2/status | jq -r '."last-round"')
ts=$(api "/v2/blocks/$ts?header-only=true&format=json" | jq -r .block.ts)
hour=$(( (ts/3600+2)*3600 ))
book "$one" 0
read -r start end weight <<< "$(permit "$one")"
((end==0 && weight==10000))
book "$ten" "$((hour+25200))"
read -r start end weight <<< "$(permit "$ten")"
((end==start+300 && weight==100000))
deny book "$two" "$((hour+25200))"
echo "PASS $HOSTNAME: exactly 1% takes small path, exactly 10% fits and consumes a full hour"
deny book "$large" "$((hour+1))"
deny book "$large" "$((hour+86400))"
book "$large" "$hour"
read -r a end weight <<< "$(permit "$large")"
((a/3600==hour/3600 && end==a+300 && weight>=60058 && weight<=60063))
# Capacity is shared even when the owner selects a different approved release.
first_target=$targ; first_approval=$approval
second=$(printf 'second release' | openssl dgst -sha256 -binary | openssl base64 -A)
for addr in "$tiny" "$medium"; do call "$addr" "$approve_abi" --arg 2 --arg "\"$second\"" --arg "$targ"; done
targ="\"$second\""; approval=$(approval_arg "$second")
deny book "$medium" "$hour"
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
echo "PASS $HOSTNAME: small ASAP, oversized refusal, requested horizon, 10% capacity, five-minute staggering, first available, replacement and cancellation"
# A second native participant must delegate the exact account set to the signer.
skip_owner=$tiny
deny book_members 0 "$large" "$tiny"
skip_owner=''
book_members 0 "$large" "$tiny"
read -r start end weight <<< "$(permit "$large" "$tiny")"
((weight>=65063 && weight<=65068 && end==start+300))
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
        --box "b64:$rkey" --box "b64:$bkey" --box "b64:$(release_box "$(jq -r . <<< "$targ")")" --app-account "$pool" --box str:calendar)
    goal app method --app-id "$app" --from "$sender" --method 'bookReti(byte[32],byte[32],byte[32],uint64,uint64,uint64,byte[24],byte[32],uint64)void' \
        --arg "$targ" --arg "$approval" --arg "$consent" --arg 10000 --arg 1 --arg "$node" --arg "\"$slots\"" \
        --arg "$(json_bytes "$(delegation_key "$reti_grant")")" --arg 0 "${res[@]}" --fee 100000 --out "$lab/book" || return 1
    send_booking "$sender" "$((2500+400*(17+288)))"
}
deny reti "$medium" 1
deny reti "$delegate" 2
reti "$delegate" 1
# Read the real receipt with the production decoder and a scoped participation inventory.
source "$root/lib/booking.sh"
tmp=$lab/view; mkdir "$tmp"; reti_validator=1; reti_node=1; cycle=0
die() { echo "$*" >&2; exit 1; }
hex_b64() { printf '%s' "$1" | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n'; }
hex64() { [[ $1 =~ ^[0-9a-f]{64}$ ]]; }
reader() { api "$1" > "$2"; }
check_view() {
    ledger_time=$(date +%s)
    round=$(api /v2/status | jq -r '."last-round"')
    app_state > "$tmp/app"; : > "$tmp/pending"
    printf '%s\t0\n' "$pool" > "$tmp/members"
    delegated_candidate reader
    verify_bookings reader
    if command -v pwsh >/dev/null; then
        local expected=0
        if [[ -s $tmp/gates ]]; then expected=1; fi
        pwsh -NoProfile -File "$root/tests/reti-reader.ps1" "$endpoint" "$ALGORAND_DATA/algod.token" "$app" "$registry" "$round" "$expected" "$delegation" "$pool_key"
    fi
}
check_view; [[ -s $tmp/gates ]]
assign "$two" "$registry"
check_view; [[ ! -s $tmp/gates ]]
deny reti "$delegate" 1
reti_grant=$(private_grant "$two" "$delegate" "$reti_scope")
reti "$delegate" 1
assign "$two" 0
check_view; [[ ! -s $tmp/gates ]]
deny reti "$delegate" 1
assign "$two" "$registry"
goal app method --from "$delegate" --app-id "$app" --method 'cancelReti(uint64,uint64,byte[24],byte[32])void' \
    --arg 1 --arg 1 --arg "\"$slots\"" --arg "$(json_bytes "$(delegation_key "$reti_grant")")" "${res[@]}" --fee 100000 >/dev/null
echo "PASS $HOSTNAME: Reti registry owner, manager refusal, node scope, owner transfer, reassignment, cancellation"
# Optional full pool registration takes a protocol balance lookback of private rounds.
if [[ ${NODEUP_TEST_RETI_POOL:-0} == 1 ]]; then
    source "$root/tests/reti-pool.sh"
fi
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
future=$(( ( $(timestamp)/3600 + 3 )*3600 ))
book "$large" "$future"
read -r start end weight <<< "$(permit "$large")"
deny goal app optin --app-id "$app" --from "$large"
deny book "$medium" "$future"
advance_to "$((start+1))"
cancel "$large"
deny book "$medium" "$future"
book "$medium" 0
read -r next end weight <<< "$(permit "$medium")"
((next/3600==future/3600+1))
advance_to "$((future+25*3600+1))"
book "$medium" "$((future+25*3600))"
read -r next end weight <<< "$(permit "$medium")"
((next/3600==future/3600+25))
echo "PASS $HOSTNAME: unrelated application calls preserve charge, opened capacity survives cancellation, full hour rolls forward, ring reuse after 25 hours"
printf 'Maximum confirmed inner transactions across these booking cases: %s\n' "$(sort -nr "$lab/inner-counts" | head -1)"
