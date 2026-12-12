#!/bin/bash
# Booking experiments based on NodeUp tests/tiers.sh on an ephemeral private ledger.
set -Eeuo pipefail
export GOMAXPROCS=2
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
variant=$1
extra=()
pages=4
if [[ $variant == current ]]; then pages=3; fi
lab=$(mktemp -d)
net=$lab/network
export ALGORAND_DATA=$net/Node
cleanup() {
    if [[ -d $ALGORAND_DATA ]]; then goal network stop -r "$net" >/dev/null || :; fi
    rm -rf -- "$lab"
}
trap cleanup EXIT
trap 'echo "FAILED $LINENO"; tail -c 900 "$lab/out" || true' ERR
started=$SECONDS
mkdir "$lab/bin"
for tool in algod goal kmd algocfg algokey; do cp "$(command -v "$tool")" "$lab/bin/$tool"; done
export PATH=$lab/bin:$PATH
# Validator is small. V1 and V2 hold 6% each, V3 holds 3% and Big holds 11%.
# The wallets already allocate all 10 billion ALGO. Keep the extra dev-mode
# rewards pool at minimum balance so the client's supply check still holds
# after the consensus balance lookback starts including later rounds.
cat > "$lab/template.json" <<'JSON'
{"Genesis":{"RewardsPoolBalance":100000,"LastPartKeyRound":1000,"Wallets":[{"Name":"Validator","Stake":0.5,"Online":true},{"Name":"V1","Stake":6,"Online":true},
 {"Name":"V2","Stake":6,"Online":true},{"Name":"V3","Stake":3,"Online":true},{"Name":"Big","Stake":11,"Online":true},{"Name":"Other","Stake":73.5,"Online":true}]},
 "Nodes":[{"Name":"Node","Wallets":[{"Name":"Validator","ParticipationOnly":false},{"Name":"V1","ParticipationOnly":false},
 {"Name":"V2","ParticipationOnly":false},{"Name":"V3","ParticipationOnly":false},{"Name":"Big","ParticipationOnly":false}]}]}
JSON
goal network create --devMode -r "$net" -n tiers -t "$lab/template.json" >/dev/null
algocfg set -d "$ALGORAND_DATA" -p EndpointAddress -v '127.0.0.1:0'
goal network start -r "$net" >/dev/null
endpoint=$(cat "$ALGORAND_DATA/algod.net")
[[ $endpoint =~ ^127\.0\.0\.1:[0-9]+$ ]]
api() {
    printf 'X-Algo-API-Token: %s\n' "$(cat "$ALGORAND_DATA/algod.token")" |
        curl -q --noproxy '*' -fsS --header @- "http://$endpoint$1"
}
wallet() { jq -er --arg w "$1" '.alloc[] | select(.comment==$w) | .addr' "$ALGORAND_DATA/genesis.json"; }
parent=$(wallet Validator); V1=$(wallet V1); V2=$(wallet V2); V3=$(wallet V3); big=$(wallet Big)
source "$root/tests/private-grants.sh"

# Seats A0-A2, the guardian, and the delegate that books for every validator.
A=()
for i in 0 1 2; do A+=("$(goal account new | awk '{print $NF}')"); done
guardian=$(goal account new | awk '{print $NF}'); delegate=$(goal account new | awk '{print $NF}')
# The keeper books automatically for others; the Réti owner grants the delegate its node.
keeper=$(goal account new | awk '{print $NF}'); reti_owner=$(goal account new | awk '{print $NF}')
for who in "${A[@]}" "$delegate" "$keeper" "$reti_owner"; do goal clerk send -f "$parent" -t "$who" -a 10000000 >/dev/null; done
delegation=$(private_registry "$parent")
# A Réti registry test double (tests/bookings.sh): validator 1, node 1 holds one pool, its own account.
printf '#pragma version 11\nint 1\n' > "$lab/reti-clear.teal"
reti=$(goal app create --creator "$parent" --approval-prog "$root/tests/fixtures/booking-registry.teal" --clear-prog "$lab/reti-clear.teal" \
    --global-byteslices 1 --global-ints 0 --local-ints 0 --local-byteslices 0 | awk '/Created app with app index/{print $NF}')
pool=$(goal app info --app-id "$reti" | awk '/Application account:/{print $NF}')
goal clerk send -f "$parent" -t "$pool" -a 2000000 >/dev/null
vbox=b64:dgAAAAAAAAAB
goal app call --from "$parent" --app-id "$reti" --app-arg str:set --app-arg "addr:$reti_owner" --app-arg "addr:$reti_owner" \
    --app-arg "int:$reti" --box "$vbox" >/dev/null
create_abi='create(address[],address,uint64,uint64,uint64)void'
# create_gate <extra pages> <global uints> [registry] [upgrade wait]
create_gate() {
    goal app method --create --from "$parent" --method "$create_abi" --arg "$(jq -cn --args '$ARGS.positional' "${A[@]}")" \
        --arg "\"$guardian\"" --arg "$reti" --arg "${3:-$delegation}" --arg "${4:-259200}" --foreign-app "${registry_ref:-$delegation}" \
        --approval-prog "$root/contract/approval.teal" --clear-prog "$root/contract/clear.teal" --global-byteslices 44 \
        --box str:program --extra-pages "$1" --global-ints "$2" --local-ints 0 --local-byteslices 0 --fee 20000
}
gate_teal=$root/contract/approval.teal
app=''
# An AVM refusal with the source assertion that refused.
deny() {
    local reason=$1 failed; shift
    if "$@" > "$lab/deny" 2>&1; then echo "Unexpected acceptance ($reason): $*" >&2; exit 1; fi
    failed=$(grep -o 'app=[0-9]*' "$lab/deny" | head -1 | cut -d= -f2)
    python3 "$root/tests/avm-refusal.py" "$lab/deny" "$reason" "${failed:-0}=$gate_teal" \
        ${app:+"$app=$gate_teal"} "$delegation=$root/contract/delegation/approval.teal"
}

app=$(create_gate "$pages" 17 | awk '/Created app with app index/{print $NF}')
[[ $app =~ ^[1-9][0-9]*$ ]]
app_address=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
escrow=$app_address
goal clerk send -f "$parent" -t "$app_address" -a 5000000 >/dev/null
app_state() { api "/v2/applications/$app"; }
source "$root/tests/governance.sh"
app_state | jq -e '.params."global-state-schema" == {"num-byte-slice":44,"num-uint":17} and .params."extra-program-pages" == $pages' --argjson pages "$pages" >/dev/null
size() { api "/v2/applications/$app" | jq -er ".params.\"$1\"" | openssl base64 -A -d | wc -c; }
gate_size=$(size approval-program); gate_clear=$(size clear-state-program)
echo "Gate program: $gate_size + $gate_clear bytes of $(((1+pages) * 2048)) at $pages extra pages (the smallest count that fits), $(((1+pages) * 2048 - gate_size - gate_clear)) free; schema 44 byte slices, 17 uints"
early() { state_field ZWFybHk= uint; }
generation() { state_field YXR0ZXN0ZXJz uint; }
[[ $(early) == 0 && $(generation) == 0 ]]


tgt() { printf '%s' "$1" | openssl dgst -sha256 -binary | openssl base64 -A | jq -Rs .; }
zero=$(head -c 32 /dev/zero | openssl base64 -A | jq -Rs .)
# Calls reference the hold box that the sender's live hold pointer names.
pointer_refs() {
    local pointer box
    pointer=$(hold_pointer "$1")
    if [[ -n $pointer ]]; then
        box=b64:$(unhex "48${pointer:0:64}" | openssl base64 -A)
        if [[ " ${refs[*]} " != *" $box "* ]]; then refs+=(--box "$box"); fi
    fi
}
# Keeps the last confirmed transaction and its ID as hex in last_txid.
confirm() {
    local id
    while read -r id; do
        api "/v2/transactions/pending/$id" > "$lab/confirmed.json"
        if jq -e '.txn.txn.type == "appl"' "$lab/confirmed.json" >/dev/null; then break; fi
    done < <(grep -oE 'Transaction [A-Z2-7]{52} committed' "$1" | awk '{print $2}')
    last_txid=$(printf '%s====' "$id" | base32 -d | od -An -v -tx1 | tr -d ' \n')
}
call() {
    local sender=$1 sig=$2; shift 2
    method_refs "$sender" "$sig" "$@"; pointer_refs "$sender"
    goal app method --app-id "$app" --from "$sender" --method "$sig" "${refs[@]}" --fee 20000 "$@" > "$lab/out" 2>&1 || { cat "$lab/out"; return 1; }
    confirm "$lab/out"
}
# A0 and A1 decide.
decide() {
    local sig=$1 s; shift
    s=$(sequence)
    call "${A[0]}" "$sig" --arg "$s" "$@"
    call "${A[1]}" "$sig" --arg "$s" "$@"
    [[ $(sequence) == $((s + 1)) ]]
}
approve() { decide "$approve_abi" --arg "$1" --arg "$2" --arg "${3:-0}"; }
box_hex() { { api "/v2/applications/$app/box?name=b64:$(jq -rn --arg n "$1" '$n|@uri')" 2>/dev/null || :; } | jq -r '.value // empty' | b64hex; }
permit_hex() {
    if [[ $variant == current ]]; then box_hex "$(unhex "$node_key" | openssl base64 -A)"; return; fi
    local b; b=$(box_hex "$(key_b64 '')")
    if [[ ${node_key:0:2} == 72 ]]; then echo -n "${b:64}"
    else echo -n "${b:128:226}${node_key:2}${b:354}"; fi
}
# Bookings of one validator by the delegate: book_as <mode> <target> <approval> <member>...
book_as() {
    local mode=$1; shift
    book_mode=$mode targ=$1 approval=$2; shift 2
    book_members 0 "$@"
}
permit_kind() { local p; p=$(permit_hex); echo "${p:224:2}"; }
consent=$(consent_arg)
app_min() { api "/v2/accounts/$app_address?exclude=all" | jq -er '."min-balance"'; }
# Measurements: early and normal bookNative for one member.
measure_booking() (
    send_booking() {
        goal clerk send -f "$1" -t "$escrow" -a "$2" --out "$lab/rent" >/dev/null || return 1
        cat "$lab/rent" "$lab/book" > "$lab/ungrouped"
        goal clerk group -i "$lab/ungrouped" -o "$lab/group" >/dev/null || return 1
        goal clerk simulate --allow-empty-signatures -t "$lab/group" > "$lab/simulate.json"
        jq -r '."txn-groups"[0]."failure-message" // empty' "$lab/simulate.json"
        local boxes; boxes=$(printf '%s\n' "${refs[@]}" | grep -c '^--box$')
        jq -er --arg name "$name" --argjson boxes "$((boxes + 1 + (mode == 1)))" '."txn-groups"[0] | select(."failure-message" == null) |
            ([."txn-results"[] | .. | objects | ."inner-txns"? // empty | length] | add // 0) as $inner |
            "\($name): \(."app-budget-consumed") opcodes with \($inner) inner transactions (\(."app-budget-added") available); fee needed \(1000 * ($inner + 1)) + 1000 for the deposit; \($boxes) box references"' "$lab/simulate.json"
    }
    name=$1 mode=$2; shift 2
    book_as "$mode" "$@"
)
# ---- Step 2: level records (setLevel) and automatic bookings by anyone (bookAuto). ----
level_abi='setLevel(uint64,uint64,byte[24],byte[],byte[],uint8,uint8,byte[32])void'
auto_book_abi='bookAuto(byte[32],uint64,uint64,byte[24],byte[])void'
zero24=$(head -c 24 /dev/zero | openssl base64 -A | jq -Rs .)
none=$zero
# Block time control: each block one second after the previous one, at T sets the last block's time to T.
devmode() {
    printf 'X-Algo-API-Token: %s\n' "$(cat "$ALGORAND_DATA/algod.admin.token")" |
        curl -q --noproxy '*' -fsS -X POST --header @- "http://$endpoint/v2/devmode/blocks/offset/$1" >/dev/null
}
ticks=0
tick() { ticks=$((ticks + 1)); goal clerk send -f "$parent" -t "$parent" -a 0 --note "tick $ticks" >/dev/null; }
now() { api "/v2/blocks/$(last_round)?header-only=true&format=json" | jq -er .block.ts; }
at() { local gap; gap=$(($1 - $(now))); ((gap >= 1)); devmode "$gap"; tick; devmode 1; [[ $(now) == "$1" ]]; }
devmode 1
key_b64() {
    if [[ $variant == current ]]; then unhex "$1$node_key" | openssl base64 -A; return; fi
    local n=$((${#members_hex}/64)) width=32 code=128
    if [[ ${node_key:0:2} == 72 ]]; then n=0; width=16; fi
    case "$1" in
      6c) code=160;;
      6d) code=193;;
    esac
    page "$((code+n))" "$width"
}
level_hex() {
    if [[ $variant == current ]]; then box_hex "$(key_b64 6c)"
    else box_hex "$(key_b64 6c)" | cut -c65-; fi
}
level_rent() { echo $((2500 + 400 * (34 + 99 + 32 * $1))); }
# A native validator's setLevel from the delegate (level_sender overrides), after a payment when pay is not 0:
#   set_level <pay> <level> <platform> <declined> <member>...
set_level() {
    local pay=$1 level=$2 platform=$3 declined=$4 sender=${level_sender:-$delegate}; shift 4
    level_only=1 prepare_native "$@" || return 1
    goal app method --from "$sender" --app-id "$app" --method "$level_abi" --arg 0 --arg 0 --arg "$zero24" \
        --arg "$(json_bytes "$members_hex")" --arg "$(json_bytes "$grants_hex")" --arg "$level" --arg "$platform" --arg "$declined" \
        "${refs[@]}" "${extra[@]}" --box "b64:$(key_b64 6c)" --fee 20000 --out "$lab/level-call" >/dev/null || return 1
    if ((pay)); then
        goal clerk send -f "$sender" -t "$app_address" -a "$pay" --out "$lab/level-pay" >/dev/null || return 1
        cat "$lab/level-pay" "$lab/level-call" > "$lab/level.txn"
        goal clerk group -i "$lab/level.txn" -o "$lab/level.grp" >/dev/null
    else cp "$lab/level-call" "$lab/level.grp"; fi
    if [[ $variant == split && ${i:-} == 9 ]]; then
        refs+=(--box "b64:$(key_b64 6c)" "${extra[@]}")
        measure "split ninth permit" "$lab/level.grp" true
    fi
    goal clerk sign -i "$lab/level.grp"  -o "$lab/level.stxn" >/dev/null
    goal clerk rawsend -f "$lab/level.stxn" > "$lab/out" 2>&1 || { cat "$lab/out"; return 1; }
    confirm "$lab/out"
}
# A native validator's automatic booking by the keeper (booker overrides): one call, no payment.
#   auto_book <target> <member>...
auto_refs() {
    local target=$1; shift
    prepare_native "$@" || return 1
    refs+=("${extra[@]}" --box "b64:$(key_b64 6c)" --box "b64:$(release_box "$(plain_b64 "$target")")")
}
auto_book() {
    local target=$1
    auto_refs "$@" || return 1
    goal app method --from "${booker:-$keeper}" --app-id "$app" --method "$auto_book_abi" --arg "$target" --arg 0 --arg 0 \
        --arg "$zero24" --arg "$(json_bytes "$members_hex")" "${refs[@]}" --fee "${auto_fee:-30000}" > "$lab/out" 2>&1 || { cat "$lab/out"; return 1; }
    confirm "$lab/out"
}
member() { local a; a=$(goal account new | awk '{print $NF}'); goal clerk send -f "$parent" -t "$a" -a 10000000 >/dev/null; echo "$a"; }
# A manual booking (mode 0) by the delegate with no payment in its group.
unpaid_book() {
    local target=$1; shift
    prepare_native "$@" || return 1
    goal app method --from "$delegate" --app-id "$app" --method 'bookNative(byte[32],byte[32],byte[32],uint64,byte[],byte[],uint64,uint8)void' \
        --arg "$target" --arg "$(approval_arg "$(plain_b64 "$target")")" --arg "$consent" --arg "$(($(last_round) + ${unpaid_expiry:-20000}))" \
        --arg "$(json_bytes "$members_hex")" --arg "$(json_bytes "$grants_hex")" --arg "${unpaid_hour:-0}" --arg 0 "${refs[@]}" \
        --box "b64:$(release_box "$(plain_b64 "$target")")" --fee 100000 > "$lab/out" 2>&1 || { cat "$lab/out"; return 1; }
    confirm "$lab/out"
}

setup_reti_level() {
    reti_slots=$(python3 -c 'import struct,base64,sys; print(base64.b64encode(struct.pack(">QQQ",int(sys.argv[1]),0,0)).decode())' "$reti")
    node_key="72$(word_hex 1)$(word_hex 1)"
    reti_scope=$(private_scope "$node_key$(word_hex "$reti")$(word_hex 0)$(word_hex 0)$(unhex "$(delegation_key "$pool")" | delegation_digest)")
    reti_grant=$(private_grant "$reti_owner" "$delegate" "$reti_scope")
    reti_id=$(json_bytes "$(delegation_key "$reti_grant")")
    reti_refs() {
        local grant_ref="addr:$reti_grant" receipt=()
        if [[ $variant == current ]]; then receipt=(--box "b64:$(key_b64 62)")
        else grant_ref="b64:$(page 71 32)"; fi
        refs=(--access --foreign-app "$reti" --foreign-app "$delegation" --box "$delegation,$grant_ref" "${receipt[@]}" --box "$reti,$vbox"
            --box "b64:$(key_b64 '')" --box "b64:$(key_b64 6c)" --box "b64:$(key_b64 6d)" --app-account "$pool" --box str:calendar "$@")
    }
    reti_level_rent=$((2500 + 400 * (18 + 131)))
    reti_refs
    goal app method --from "$delegate" --app-id "$app" --method "$level_abi" --arg 1 --arg 1 --arg "\"$reti_slots\"" --arg '""' --arg "$reti_id" \
        --arg 3 --arg 0 --arg "$none" "${refs[@]}" --fee 20000 --out "$lab/level-call" >/dev/null
    goal clerk send -f "$delegate" -t "$app_address" -a "$((reti_level_rent + reti_permit_rent))" --out "$lab/level-pay" >/dev/null
    cat "$lab/level-pay" "$lab/level-call" > "$lab/level.txn"; goal clerk group -i "$lab/level.txn" -o "$lab/level.grp" >/dev/null
    measure 'setLevel (Réti node, new level record)' "$lab/level.grp" true
    goal clerk sign -i "$lab/level.grp" -o "$lab/level.stxn" >/dev/null
    goal clerk rawsend -f "$lab/level.stxn" > "$lab/out" 2>&1 || { cat "$lab/out"; exit 1; }
    [[ $(level_hex) == "0300$(arg_hex "$none")$(printf '%0130d' 0)$(delegation_key "$reti_grant")" ]]
}
# Measurements, simulated: setLevel and bookAuto for one member, a 6% validator, five members (grouped references) and a Réti pool.
measure() {
    local name=$1 file=$2 paid=$3 boxes
    boxes=$(printf '%s\n' "${refs[@]}" | grep -c '^--box$')
    goal clerk simulate --allow-empty-signatures -t "$file" > "$lab/simulate.json"
    jq -r '."txn-groups"[0]."failure-message" // empty' "$lab/simulate.json"
    jq -er --arg name "$name" --argjson boxes "$boxes" --argjson refs "$(( $(printf '%s\n' "${refs[@]}" | grep -c '^--\(box\|foreign-app\|app-account\)$') ))" --argjson paid "$paid" \
        '."txn-groups"[0] | select(."failure-message" == null) | ([."txn-results"[] | .. | objects | ."inner-txns"? // empty | length] | add // 0) as $inner |
        "\($name): \(."app-budget-consumed") opcodes with \($inner) inner transactions (\(."app-budget-added") available); fee needed \(1000 * ($inner + 1))\(if $paid then " + 1000 for the deposit" elif (."txn-results"|length) == 2 then " + 1000 for resources" else "" end); \($boxes) box references, \($refs) references in all"' "$lab/simulate.json"
}
declare -A R
R[3]=$(tgt R3)
propose_flags=3 propose_release "${A[0]}" 7.0.3 "$(tgt MR3)" "${R[3]}"
approve "${R[3]}" "$(tgt MR3)" 3
at "$(( ($(now)/3600 + 1)*3600 + 30 ))"
echo "Running $variant"
measure_auto() {
    local name=$1 target=$2; shift 2
    auto_refs "$target" "$@"
    goal app method --from "$keeper" --app-id "$app" --method "$auto_book_abi" --arg "$target" --arg 0 --arg 0 --arg "$zero24" \
        --arg "$(json_bytes "$members_hex")" "${refs[@]}" --fee 30000 --out "$lab/auto.txn" >/dev/null
    measure "$name" "$lab/auto.txn" false
}
if [[ $variant == split ]]; then
    source "$root/tests/split.sh"
    exit 0
fi
if [[ ${WORKLOAD:-mixed} == cycle ]]; then
    # Compare one real sequence on the same UTC grid and release versions.
    set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 3 0 "$none" "$parent"
    for release in 3 4 5 6; do
        if ((release > 3)); then
            R[$release]=$(tgt "R$release")
            propose_flags=3 propose_release "${A[0]}" "7.0.$release" "$(tgt "MR$release")" "${R[$release]}"
            approve "${R[$release]}" "$(tgt "MR$release")" 3
            at "$(( ($(now)/3600 + 2)*3600 + 30 ))"
        fi
        measure_auto "automatic release $release" "${R[$release]}" "$parent"
        auto_book "${R[$release]}" "$parent"
    done
    echo "PASS $variant four scheduled releases"
    exit 0
fi
N1=$(member)
prepare_native "$N1"
goal app method --from "$delegate" --app-id "$app" --method "$level_abi" --arg 0 --arg 0 --arg "$zero24" --arg "$(json_bytes "$members_hex")" \
    --arg "$(json_bytes "$grants_hex")" --arg 3 --arg 0 --arg "$none" "${refs[@]}" "${extra[@]}" --box "b64:$(key_b64 6c)" --fee 20000 --out "$lab/level-call" >/dev/null
refs+=(--box "b64:$(key_b64 6c)")
goal clerk send -f "$delegate" -t "$app_address" -a "$(($(level_rent 1) + $(native_permit_rent 1)))" --out "$lab/level-pay" >/dev/null
cat "$lab/level-pay" "$lab/level-call" > "$lab/level.txn"; goal clerk group -i "$lab/level.txn" -o "$lab/level.grp" >/dev/null
measure 'setLevel (1 member, new level record)' "$lab/level.grp" true
set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 3 0 "$none" "$N1"
measure_auto 'bookAuto (1 member, below floor)' "${R[3]}" "$N1"
auto_book "${R[3]}" "$N1"
cancel "$N1"
unpaid_book "${R[3]}" "$N1"
cancel "$N1"
echo "PASS keeper, cancel and manual rebook without payment"
measure_booking 'first manual small' 0 "${R[3]}" "$(approval_arg "$(plain_b64 "${R[3]}")")" "$parent"
measure_booking 'first manual weighted' 0 "${R[3]}" "$(approval_arg "$(plain_b64 "${R[3]}")")" "$V1"
set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 3 0 "$none" "$V2"
measure_auto 'bookAuto weighted' "${R[3]}" "$V2"
auto_book "${R[3]}" "$V2"
cancel "$V2"
# Four offline members plus the online parent exercise all five markers.
cancel "$parent"
five=("$parent"); for k in 1 2 3 4; do five+=("$(member)"); done
set_level "$(($(level_rent 5) + $(native_permit_rent 5)))" 3 0 "$none" "${five[@]}"
auto_refs "${R[3]}" "${five[@]}"
goal app method --from "$keeper" --app-id "$app" --method 'resources()void' --access "${marker_refs[@]}" --out "$lab/markers" >/dev/null
goal app method --from "$keeper" --app-id "$app" --method "$auto_book_abi" --arg "${R[3]}" --arg 0 --arg 0 --arg "$zero24" \
    --arg "$(json_bytes "$members_hex")" "${refs[@]}" --fee 30000 --out "$lab/five" >/dev/null
cat "$lab/markers" "$lab/five" > "$lab/five.txn"
goal clerk group -i "$lab/five.txn" -o "$lab/five.grp"
refs+=("${marker_refs[@]}")
measure 'bookAuto (5 members, grouped)' "$lab/five.grp" false
goal clerk sign -i "$lab/five.grp" -o "$lab/five.signed"
goal clerk rawsend -f "$lab/five.signed" >/dev/null
[[ $(permit_kind) == 03 && $(permit_hex | wc -c) == $((2 * (201 + 5 * 32))) ]]
# Réti: setLevel by the owner's delegate, bookAuto by the keeper, cancelReti by the owner with the new layout.
setup_reti_level
reti_refs --box "b64:$(release_box "$(plain_b64 "${R[3]}")")"
goal app method --from "$keeper" --app-id "$app" --method "$auto_book_abi" --arg "${R[3]}" --arg 1 --arg 1 --arg "\"$reti_slots\"" --arg '""' \
    "${refs[@]}" --fee 30000 --out "$lab/auto.txn" >/dev/null
measure 'bookAuto (Réti node, one pool)' "$lab/auto.txn" false
goal clerk sign -i "$lab/auto.txn" -o "$lab/auto.stxn" >/dev/null
goal clerk rawsend -f "$lab/auto.stxn" > "$lab/out" 2>&1 || { cat "$lab/out"; exit 1; }
confirm "$lab/out"
p=$(permit_hex)
[[ $(event_hex 'RetiGateOpened(uint64,uint64,byte[32],uint64)') == "$(word_hex 1)$(word_hex 1)$(arg_hex "${R[3]}")${p:192:16}" ]]
[[ ${#p} == 578 && ${p:224:2} == 03 && ${p:338:48} == "$(arg_hex "\"$reti_slots\"")" && ${p:386:64} == "$(address_hex <<< "$reti_owner")" ]]
[[ ${p:450:64} == "$(address_hex <<< "$delegate")" && ${p:514:64} == "$(delegation_key "$reti_grant")" ]]
reti_refs
goal app method --from "$reti_owner" --app-id "$app" --method 'cancelReti(uint64,uint64,byte[24],byte[32])void' --arg 1 --arg 1 \
    --arg "\"$reti_slots\"" --arg "$reti_id" "${refs[@]}" --fee 20000 > "$lab/out"
confirm "$lab/out"

echo "PASS $variant mixed workload"
