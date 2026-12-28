#!/bin/bash
# Release tiers on the gate (B086, B087, B088) on an ephemeral dev-mode ledger
# with Ed25519 kmd accounts: release flags and platform masks in proposals, the
# 97-byte release record, early records with automated vouches, the lasting early
# block, binary-only proposals, the three manual booking modes, level records
# (setLevel) and automatic bookings by any account (bookAuto).
set -Eeuo pipefail
trap 'echo "Release tiers test failed at line $LINENO" >&2' ERR
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
# artifacts.py --check (near the end) reads the contract build output.
[[ -f $root/contract/out/Updater.approval.bin ]] || { echo 'Build the contract first (cd contract && bun install --frozen-lockfile && bun run build)' >&2; exit 2; }
lab=$(mktemp -d)
net=$lab/network
export ALGORAND_DATA=$net/Node
cleanup() {
    if [[ -d $ALGORAND_DATA ]]; then goal network stop -r "$net" >/dev/null || :; fi
    rm -rf -- "$lab"
}
trap cleanup EXIT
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

# Seats A0-A2, the guardian, automated attester keys U0-U4 and the delegate that books for every validator.
A=(); U=()
for i in 0 1 2; do A+=("$(goal account new | awk '{print $NF}')"); done
for i in 0 1 2 3 4; do U+=("$(goal account new | awk '{print $NF}')"); done
guardian=$(goal account new | awk '{print $NF}'); delegate=$(goal account new | awk '{print $NF}')
# The keeper books automatically for others; the Réti owner grants the delegate its node.
keeper=$(goal account new | awk '{print $NF}'); reti_owner=$(goal account new | awk '{print $NF}')
for who in "${A[@]}" "${U[@]}" "$delegate" "$keeper" "$reti_owner"; do goal clerk send -f "$parent" -t "$who" -a 10000000 >/dev/null; done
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
        --extra-pages "$1" --box str:install.sh --global-ints "$2" --local-ints 0 --local-byteslices 0 --fee 20000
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

# Pages: the program needs four extra pages; three are too few, and the gate refuses five.
if create_gate 3 17 > "$lab/deny" 2>&1; then echo 'Created the gate with three extra pages' >&2; exit 1; fi
grep -Eiq 'program too long|too large|exceeds' "$lab/deny" || { cat "$lab/deny" >&2; exit 1; }
deny 'invalid schema' create_gate 5 17
deny 'invalid schema' create_gate 4 15
deny 'unrecognized delegation registry' create_gate 4 17 0
# A registry with the pinned approval program and another clear program, and one with another approval program.
printf '#pragma version 13\npushint 2\nreturn\n' > "$lab/other-clear.teal"
awk '!done && !/^#pragma/{print "    pushbytes \"x\""; print "    pop"; done=1}{print}' "$root/contract/delegation/approval.teal" > "$lab/other-approval.teal"
other_registry() {
    goal app create --creator "$parent" --approval-prog "$1" --clear-prog "$2" --global-ints 3 --global-byteslices 0 \
        --local-ints 0 --local-byteslices 0 --extra-pages 1 | awk '/Created app with app index/{print $NF}'
}
other_clear=$(other_registry "$root/contract/delegation/approval.teal" "$lab/other-clear.teal")
other_approval=$(other_registry "$lab/other-approval.teal" "$root/contract/delegation/clear.teal")
registry_ref=$other_clear deny 'unrecognized delegation registry' create_gate 4 17 "$other_clear"
registry_ref=$other_approval deny 'unrecognized delegation registry' create_gate 4 17 "$other_approval"
app=$(create_gate 4 17 | awk '/Created app with app index/{print $NF}')
[[ $app =~ ^[1-9][0-9]*$ ]]
app_address=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
escrow=$app_address
goal clerk send -f "$parent" -t "$app_address" -a 5000000 >/dev/null
app_state() { api "/v2/applications/$app"; }
source "$root/tests/governance.sh"
app_state | jq -e '.params."global-state-schema" == {"num-byte-slice":44,"num-uint":17} and .params."extra-program-pages" == 4' >/dev/null
size() { api "/v2/applications/$app" | jq -er ".params.\"$1\"" | openssl base64 -A -d | wc -c; }
gate_size=$(size approval-program); gate_clear=$(size clear-state-program)
echo "Gate program: $gate_size + $gate_clear bytes of $((5 * 2048)) at 4 extra pages (the smallest count that fits), $((5 * 2048 - gate_size - gate_clear)) free; schema 44 byte slices, 17 uints"
early() { state_field ZWFybHk= uint; }
generation() { state_field YXR0ZXN0ZXJz uint; }
[[ $(early) == 0 && $(generation) == 0 ]]
echo "PASS the gate is created with exactly 4 extra pages and 44/17 global state; early starts closed at 0, the attester generation at 0; registry 0, a registry with another clear program (the pinned one is the 4 bytes 0d810143) and one with another approval program are refused as 'unrecognized delegation registry'"

tgt() { printf '%s' "$1" | openssl dgst -sha256 -binary | openssl base64 -A | jq -Rs .; }
zero=$(head -c 32 /dev/zero | openssl base64 -A | jq -Rs .)
report=$(tgt report)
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
# A [payment, call] group: the call's new boxes are paid by its sender.
paid() {
    local sender=$1 amount=$2 sig=$3; shift 3
    method_refs "$sender" "$sig" "$@"; pointer_refs "$sender"
    goal app method --app-id "$app" --from "$sender" --method "$sig" "${refs[@]}" --fee 20000 "$@" --out "$lab/paid-call" >/dev/null || return 1
    goal clerk send -f "$sender" -t "$app_address" -a "$amount" --out "$lab/paid-pay" >/dev/null || return 1
    cat "$lab/paid-pay" "$lab/paid-call" > "$lab/paid.txn"
    goal clerk group -i "$lab/paid.txn" -o "$lab/paid.grp" >/dev/null
    goal clerk sign -i "$lab/paid.grp" -o "$lab/paid.stxn" >/dev/null
    goal clerk rawsend -f "$lab/paid.stxn" > "$lab/out" 2>&1 || { cat "$lab/out"; return 1; }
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
early_hex() { box_hex "$(early_box "$(plain_b64 "$1")")"; }
release_hex() { box_hex "$(release_box "$(plain_b64 "$1")")"; }
permit_hex() { box_hex "$(unhex "$node_key" | openssl base64 -A)"; }
# The expected early record: manifest | flags | vouch | marks | generation.
early_record() { printf '%s%02x%02x%02x%s' "$(arg_hex "$1")" "$2" "$3" "$4" "$(word_hex "$5")"; }
blocked_record() { early_record "$zero" 0 0 "$1" 0; }
# vouch <slot> <target> <manifest> <flags> <deposit> [verdict]: an automated attestation.
vouch() {
    local k=$1 t=$2 m=$3 f=$4 amount=$5 verdict=${6:-3}
    if ((amount)); then paid "${U[k]}" "$amount" "$attest_abi" --arg "$t" --arg "$m" --arg "$f" --arg "$verdict" --arg "$report"
    else call "${U[k]}" "$attest_abi" --arg "$t" --arg "$m" --arg "$f" --arg "$verdict" --arg "$report"; fi
}
# Bookings of one validator by the delegate: book_as <mode> <target> <approval> <member>...
book_as() {
    local mode=$1; shift
    book_mode=$mode targ=$1 approval=$2; shift 2
    book_members 0 "$@"
}
early_book() { book_as 1 "$1" "$zero" "${@:2}"; }
normal_book() { book_as "${3:-0}" "$1" "$(approval_arg "$(plain_b64 "$1")")" "$2"; }
permit_kind() { local p; p=$(permit_hex); echo "${p:224:2}"; }
consent=$(consent_arg)
app_min() { api "/v2/accounts/$app_address?exclude=all" | jq -er '."min-balance"'; }

# (3.11) setAutoAttesters takes the early threshold, at most the number of keys.
roster3=$(jq -cn --args '$ARGS.positional' "${U[0]}" "${U[1]}" "${U[2]}")
deny 'invalid early threshold' call "${A[0]}" "$auto_abi" --arg "$(sequence)" --arg "$roster3" --arg 4
deny 'invalid early threshold' call "${A[0]}" "$auto_abi" --arg "$(sequence)" --arg '[]' --arg 1
# Invalid signers must roll back a deciding vote, including a later roster change.
bad_roster() {
    local why=$1 method=$2 keys=$3 args=() seq
    if [[ $method == "$auto_abi" ]]; then args=(--arg 1); fi
    seq=$(sequence)
    call "${A[0]}" "$method" --arg "$seq" --arg "$keys" "${args[@]}"
    deny "$why" call "${A[1]}" "$method" --arg "$seq" --arg "$keys" "${args[@]}"
    [[ $(sequence) == "$seq" ]]
}
bad_roster 'duplicate attester' "$auto_abi" "$(jq -cn --arg k "${U[0]}" '[$k,$k]')"
bad_roster 'zero attester' "$auto_abi" '["AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAY5HFKQ"]'
bad_roster 'attester is an admin' "$auto_abi" "$(jq -cn --arg k "${A[0]}" '[$k]')"
decide "$auto_abi" --arg "$roster3" --arg 1
[[ $(event_hex 'AutoAttestersChanged(uint64,byte[32],uint64)') == *"$(word_hex 1)" ]]
[[ $(early) == 1 && $(generation) == 1 ]]
ballot=$({ printf '%s' "$auto_abi" | openssl dgst -sha512-256 -binary | head -c 4; unhex "$(word_hex $(($(sequence) - 1)))0003"
    for k in 0 1 2; do unhex "$(address_hex <<< "${U[k]}")"; done; unhex "$(word_hex 1)"; } | openssl dgst -sha256 -r | cut -c1-64)
[[ $(seat_slot 0) == "$ballot" ]]
echo "PASS (3.11) setAutoAttesters refuses an early threshold above the number of keys; the ballot covers keys and threshold; the decision sets early and advances the generation to 1"

bad_roster 'attester is an admin' 'replaceAdmins(uint64,address[])void' "$(jq -cn --args '$ARGS.positional' "${A[0]}" "${A[1]}" "${U[0]}")"
[[ $(early) == 1 && $(generation) == 1 ]]
echo 'PASS automated keys must be distinct, nonzero and separate from seats across both roster changes'

# (3.1) Proposal flags and platform masks.
M1=$(tgt M1); D1=$(tgt D1); D2=$(tgt D2)
# A seat's binary-only proposal (flags 5) of one digest, paying for its new early record: binary_only <version> <manifest> <digest> [pay]
binary_only() {
    propose_flags=5 propose_pay=${4:-$(($(proposal_deposit 32) + early_rent))} propose_group "${A[0]}" "$1" "$2" "$(digests_b64 "$3")" \
        --box "b64:$(early_box "$(plain_b64 "$3")")"
    propose_sign
}
propose_denied() { local reason=$1; shift; propose_group "$@"; propose_sign; deny "$reason" goal clerk rawsend -f "$lab/propose.stxn"; }
propose_flags=8 propose_denied 'invalid release flags' "${U[0]}" 5.2.0 "$M1" "$(digests_b64 "$D1")"
propose_flags=255 propose_denied 'invalid release flags' "${U[0]}" 5.2.0 "$M1" "$(digests_b64 "$D1")"
propose_masks='' propose_denied 'overlapping platform masks' "${U[0]}" 5.2.0 "$M1" "$(digests_b64 "$D1")"
propose_masks="$(word_hex 1)$(word_hex 2)" propose_denied 'overlapping platform masks' "${U[0]}" 5.2.0 "$M1" "$(digests_b64 "$D1")"
propose_masks="$(word_hex 1)" propose_denied 'overlapping platform masks' "${U[0]}" 5.2.0 "$M1" "$(digests_b64 "$D1" "$D2")"
propose_masks="$(word_hex 0)$(word_hex 2)" propose_denied 'overlapping platform masks' "${U[0]}" 5.2.0 "$M1" "$(digests_b64 "$D1" "$D2")"
propose_masks="$(word_hex 3)$(word_hex 6)" propose_denied 'overlapping platform masks' "${U[0]}" 5.2.0 "$M1" "$(digests_b64 "$D1" "$D2")"
propose_denied 'duplicate digest' "${U[0]}" 5.2.0 "$M1" "$(digests_b64 "$D1" "$D1")"
# Binary-only (bit2) needs the critical bit and a seat; the pipeline's automated slot cannot propose it.
propose_flags=4 propose_pay=$(($(proposal_deposit 32) + early_rent)) propose_denied 'binary-only needs a critical flag and an admin seat' \
    "${A[0]}" 5.2.0 "$M1" "$(digests_b64 "$D1")" --box "b64:$(early_box "$(plain_b64 "$D1")")"
propose_flags=5 propose_pay=$(($(proposal_deposit 32) + early_rent)) propose_denied 'binary-only needs a critical flag and an admin seat' \
    "${U[0]}" 5.2.0 "$M1" "$(digests_b64 "$D1")" --box "b64:$(early_box "$(plain_b64 "$D1")")"
echo "PASS (3.1) proposeRelease refuses flags above 7, a mask list of the wrong length, a zero mask and overlapping masks, and a binary-only release without the critical bit or from an automated attester"
# The pipeline proposes D1 and D2 (Linux amd64 and arm64 masks) with flags 0, paying exactly the rent.
masks="$(word_hex 1)$(word_hex 6)"
before=$(app_min)
propose_masks=$masks propose_group "${U[0]}" 5.2.0 "$M1" "$(digests_b64 "$D1" "$D2")"; propose_sign; propose_send
[[ $(($(app_min) - before)) == "$(proposal_deposit 64)" && $(proposal_deposit 64) == $((2500 + 400 * (34 + 24 + 80))) ]]
[[ $(proposal_hex "$M1") == "$(word_hex 5)$(word_hex 2)$(word_hex 0)$(arg_hex "$D1")$(arg_hex "$D2")$masks" ]]
[[ $(event_hex "$proposed_event") == "$(address_hex <<< "${U[0]}")$(word_hex 1)$(word_hex 5)$(word_hex 2)$(word_hex 0)$(arg_hex "$M1")006500$(printf %04x $((103 + 64)))0040$(arg_hex "$D1")$(arg_hex "$D2")0010$masks" ]]
propose_masks=$masks propose_denied 'manifest already proposed' "${A[0]}" 5.2.0 "$M1" "$(digests_b64 "$D1" "$D2")"
echo "PASS (3.1) the box p||manifest||flags holds version, digests and one mask per digest; ReleaseProposed carries flags and masks; the same manifest and flags are proposed once"

# (7.1) B086 "Impatient validators should be able to approve an upgrade of their node even if it is no yet
# attested by majority. Just as soon as autoattestation publishes a vote."
seq0=$(sequence)
deny 'release not open early' early_book "$D1" "$parent"
deny 'Txn.groupIndex > 0' vouch 0 "$D1" "$M1" 0 0
before=$(app_min)
vouch 0 "$D1" "$M1" 0 "$early_rent"
[[ $(($(app_min) - before)) == "$early_rent" ]]
[[ $(early_hex "$D1") == "$(early_record "$M1" 0 1 0 1)" ]]
[[ $(event_hex 'EarlyVouched(byte[32],byte[32],uint64)') == "$(arg_hex "$D1")$(arg_hex "$M1")$(word_hex 0)" ]]
[[ $(event_hex 'Attested(address,uint64,byte[32],byte[32],uint8,byte[32])') == "$(address_hex <<< "${U[0]}")$(word_hex 1)$(arg_hex "$D1")$(arg_hex "$M1")03$(arg_hex "$report")" ]]
early_book "$D1" "$parent"
[[ $(sequence) == "$seq0" && -z $(release_hex "$D1") ]]
[[ $(permit_kind) == 01 && $(permit_hex | cut -c65-192) == "$(arg_hex "$zero")$(arg_hex "$M1")" ]]
echo "PASS (7.1) B086 \"as soon as autoattestation publishes a vote\": after one automated \"official\" verdict an early booking (mode 1) succeeds with no majority vote; the permit stores kind 1 and the binding zero||manifest"

# Refusals of the booking modes (2.3, 3.6).
deny 'invalid booking mode' book_as 3 "$D1" "$zero" "$parent"
deny 'invalid booking mode' book_as 255 "$D1" "$zero" "$parent"
deny 'release approval changed' book_as 1 "$D1" "$(tgt 'not zero')" "$parent"
deny 'unknown release' book_as 0 "$D1" "$zero" "$parent"
deny 'unknown release' book_as 2 "$D1" "$zero" "$parent"
echo "PASS (2.3) a booking mode above 2, an early booking with a non-zero approval and a normal or binary-only booking of an unapproved release are refused"

# (7.2) B086 "No cap": early bookings carry no stake limit of their own. Two 6% validators
# (12.6% with the growth reserve) both book early; the calendar's 10% per hour moves the
# second to a later hour, and a node above 10% is refused by the calendar as any booking is.
early_book "$D1" "$V1"; v1=$(permit_hex)
early_book "$D1" "$V2"; v2=$(permit_hex)
[[ ${v1:224:2} == 01 && ${v2:224:2} == 01 ]]
s1=$((16#${v1:290:16})); s2=$((16#${v2:290:16}))
((s2 / 3600 > s1 / 3600))
deny 'node exceeds hourly capacity' early_book "$D1" "$big"
echo "PASS (7.2) B086 \"No cap\": early bookings for 6% + 6% of the online stake both succeed (hours $((s1 / 3600)) and $((s2 / 3600))); only the calendar's own 10% cap refuses an 11% node"

# Generation reset and threshold (3.11, 3.5.4e, 2.3.3).
vouch 1 "$D1" "$M1" 0 0
[[ $(early_hex "$D1") == "$(early_record "$M1" 0 3 0 1)" ]]
decide "$auto_abi" --arg "$roster3" --arg 1
[[ $(generation) == 2 ]]
deny 'release not open early' early_book "$D1" "$parent"
vouch 2 "$D1" "$M1" 0 0
[[ $(early_hex "$D1") == "$(early_record "$M1" 0 4 0 2)" ]]
early_book "$D1" "$parent"
echo "PASS (3.11) a new attester set voids earlier vouches: after the reset the release is closed early, and a new vouch starts the record over (vouch bits 0b011 -> 0b100, generation 2)"
decide "$auto_abi" --arg "$roster3" --arg 2
[[ $(early) == 2 && $(generation) == 3 ]]
vouch 0 "$D1" "$M1" 0 0
deny 'release not open early' early_book "$D1" "$parent"
vouch 1 "$D1" "$M1" 0 0
early_book "$D1" "$parent"
decide "$auto_abi" --arg "$roster3" --arg 0
vouch 0 "$D1" "$M1" 0 0
[[ $(early) == 0 && $(early_hex "$D1") == "$(early_record "$M1" 0 1 0 4)" ]]
deny 'release not open early' early_book "$D1" "$parent"
decide "$auto_abi" --arg "$roster3" --arg 1
vouch 0 "$D1" "$M1" 0 0
early_book "$D1" "$parent"
echo "PASS (2.3) the early threshold counts vouches: one of two is refused, two of two open the release, and early = 0 closes the early path"

# (3.5) attestRelease.
deny 'invalid verdict' vouch 0 "$D1" "$M1" 0 0 4
deny 'invalid verdict' call "${A[0]}" "$attest_abi" --arg "$D1" --arg "$M1" --arg 0 --arg 255 --arg "$report"
deny 'not a current admin' call "$delegate" "$attest_abi" --arg "$D1" --arg "$M1" --arg 0 --arg 3 --arg "$report"
deny 'release not proposed' vouch 0 "$(tgt unlisted)" "$M1" 0 "$early_rent"
deny 'release not proposed' vouch 0 "$D1" "$M1" 1 "$early_rent"
deny 'release not proposed' vouch 0 "$D1" "$(tgt other)" 0 "$early_rent"
# A seat's official or tested verdict is an event only: no early record.
D3=$(tgt D3)
call "${A[0]}" "$attest_abi" --arg "$D3" --arg "$M1" --arg 0 --arg 3 --arg "$report"
[[ $(event_hex 'Attested(address,uint64,byte[32],byte[32],uint8,byte[32])') == "$(address_hex <<< "${A[0]}")$(word_hex 0)$(arg_hex "$D3")$(arg_hex "$M1")03$(arg_hex "$report")" ]]
[[ -z $(early_hex "$D3") ]]
if event_hex 'EarlyVouched(byte[32],byte[32],uint64)' >/dev/null; then exit 1; fi
# A seat's concern on a new record pays for it.
deny 'Txn.groupIndex > 0' call "${A[0]}" "$attest_abi" --arg "$D3" --arg "$M1" --arg 0 --arg 2 --arg "$report"
paid "${A[0]}" "$early_rent" "$attest_abi" --arg "$D3" --arg "$M1" --arg 0 --arg 2 --arg "$report"
[[ $(early_hex "$D3") == "$(blocked_record 1)" && $(event_hex 'EarlyBlocked(byte[32])') == "$(arg_hex "$D3")" ]]
echo "PASS (3.5) attestRelease refuses verdicts above 3, non-attesters and vouches for a digest not listed under that manifest and flags; a seat's official verdict is an event only; a concern on a new record pays its rent"

# Attesters that disagree on the manifest or the flags close the early path.
Da=$(tgt Da); Db=$(tgt Db); Ma=$(tgt Ma); Mb=$(tgt Mb)
propose_release "${U[0]}" 5.2.1 "$Ma" "$Da" "$Db"
propose_release "${U[0]}" 5.2.1 "$Mb" "$Da"
propose_flags=1 propose_release "${U[0]}" 5.2.1 "$Ma" "$Da" "$Db"
vouch 0 "$Da" "$Ma" 0 "$early_rent"
vouch 1 "$Da" "$Mb" 0 0
assert_event 'EarlyBlocked(byte[32])'
[[ $(early_hex "$Da") == "$(early_record "$Ma" 0 1 1 "$(generation)")" ]]
deny 'release not open early' early_book "$Da" "$parent"
vouch 0 "$Db" "$Ma" 0 "$early_rent"
vouch 1 "$Db" "$Ma" 1 0
[[ $(early_hex "$Db") == "$(early_record "$Ma" 0 1 1 "$(generation)")" ]]
deny 'release not open early' early_book "$Db" "$parent"
# Later vouches leave a blocked record unchanged and need no deposit.
vouch 2 "$Da" "$Ma" 0 0
[[ $(early_hex "$Da") == "$(early_record "$Ma" 0 1 1 "$(generation)")" ]]
echo "PASS (3.5.4d) attesters disagreeing on the manifest, or on the flags, block the early record for good"

# Rotating the attesters replaces stale unmarked bundles without carrying votes.
Dx=$(tgt Dx); Dy=$(tgt Dy); Mx=$(tgt Mx); My=$(tgt My)
propose_release "${U[0]}" 5.2.2 "$Mx" "$Dx" "$Dy"
propose_release "${U[0]}" 5.2.2 "$My" "$Dx"
propose_flags=1 propose_release "${U[0]}" 5.2.2 "$Mx" "$Dy"
vouch 0 "$Dx" "$Mx" 0 "$early_rent"
vouch 0 "$Dy" "$Mx" 0 "$early_rent"
blocked_before=$(early_hex "$Da")
decide "$auto_abi" --arg "$roster3" --arg 1
vouch 1 "$Dx" "$My" 0 0
vouch 1 "$Dy" "$Mx" 1 0
vouch 1 "$Da" "$Mb" 0 0
[[ $(early_hex "$Dx") == "$(early_record "$My" 0 2 0 "$(generation)")" ]]
[[ $(early_hex "$Dy") == "$(early_record "$Mx" 1 2 0 "$(generation)")" ]]
[[ $(early_hex "$Da") == "$blocked_before" ]]
echo "PASS fresh attesters replace stale manifests and flags but leave lasting blocks intact"

# (7.12) B088 "Upgrade flags are set by whoever creates the voting bundle (autoattest or governor)":
# a seat proposes the pipeline's manifest with other flags and the majority approves that bundle.
M2=$(tgt M2); D4=$(tgt D4)
propose_masks=$(word_hex 4) propose_release "${U[0]}" 5.3.0 "$M2" "$D4"
propose_flags=3 propose_masks=$(word_hex 8) propose_release "${A[2]}" 5.3.0 "$M2" "$D4"
[[ $(proposal_hex "$M2" 3) == "$(word_hex 5)$(word_hex 3)$(word_hex 0)$(arg_hex "$D4")$(word_hex 8)" ]]
deny 'release not proposed' call "${A[0]}" "$approve_abi" --arg "$(sequence)" --arg "$D4" --arg "$M2" --arg 1
# Ballots of different flags do not add up; a reject names the flags too.
s=$(sequence)
call "${A[0]}" "$approve_abi" --arg "$s" --arg "$D4" --arg "$M2" --arg 0
call "${A[1]}" "$approve_abi" --arg "$s" --arg "$D4" --arg "$M2" --arg 3
[[ $(sequence) == "$s" && -z $(release_hex "$D4") ]]
call "${A[2]}" "$reject_abi" --arg "$s" --arg "$D4" --arg "$M2" --arg 3
[[ $(event_hex 'Rejected(uint64,uint64,byte[32],byte[32],uint8)') == "$(word_hex "$s")$(word_hex 2)$(arg_hex "$D4")$(arg_hex "$M2")03" ]]
ballot=$({ printf '%s' "$approve_abi" | openssl dgst -sha512-256 -binary | head -c 4; unhex "$(word_hex "$s")"
    for a in "$D4" "$M2"; do plain_b64 "$a" | openssl base64 -A -d; done; printf '\3'; } | openssl dgst -sha256 -r | cut -c1-64)
[[ $(seat_slot 1) == "$ballot" && $(seat_slot 2) == "2d$ballot" ]]
call "${A[0]}" "$approve_abi" --arg "$s" --arg "$D4" --arg "$M2" --arg 3
[[ $(sequence) == $((s + 1)) ]]
[[ $(event_hex 'ReleaseApproved(uint64,byte[32],byte[32],uint8)') == "$(word_hex "$s")$(arg_hex "$D4")$(arg_hex "$M2")03" ]]
[[ $(release_hex "$D4") == "${last_txid}$(arg_hex "$M2")03$(word_hex 5)$(word_hex 3)$(word_hex 0)$(word_hex 8)" ]]
echo "PASS (7.12) B088 \"Upgrade flags are set by whoever creates the voting bundle (autoattest or governor)\": a seat proposes the pipeline's manifest with flags 3, ballots of other flags do not add up, and the 97-byte release record carries the approved flags 3, version 5.3.0 and that bundle's mask"

# An early booking is refused once the binary is approved: book it normally.
approve "$D1" "$M1"
deny 'release approved, book it without early' early_book "$D1" "$parent"
normal_book "$D1" "$parent"
[[ $(permit_kind) == 00 && $(permit_hex | cut -c65-192) == "$(release_hex "$D1" | cut -c1-128)" ]]
[[ $(release_hex "$D1" | cut -c129-) == "00$(word_hex 5)$(word_hex 2)$(word_hex 0)$(word_hex 1)" ]]
deny 'release is not binary-only' normal_book "$D1" "$parent" 2
# The 11% node meets the same calendar cap in a normal booking: early bookings have no cap of their own.
deny 'node exceeds hourly capacity' normal_book "$D1" "$big"
echo "PASS (2.3.3) once the majority approves the binary an early booking is refused ('release approved, book it without early'); the normal booking stores kind 0 and binding = the release record's first 64 bytes; mode 2 is refused for a release that is not binary-only; the 11% node meets the same calendar cap as in an early booking"

# Measurements: early and normal bookNative for one member.
measure_booking() (
    send_booking() {
        goal clerk send -f "$1" -t "$escrow" -a "$2" --out "$lab/rent" >/dev/null || return 1
        cat "$lab/rent" "$lab/book" > "$lab/ungrouped"
        goal clerk group -i "$lab/ungrouped" -o "$lab/group" >/dev/null || return 1
        goal clerk simulate --allow-empty-signatures -t "$lab/group" > "$lab/simulate.json"
        local boxes; boxes=$(printf '%s\n' "${refs[@]}" | grep -c '^--box$')
        jq -er --arg name "$name" --argjson boxes "$((boxes + 1 + (mode == 1)))" '."txn-groups"[0] | select(."failure-message" == null) |
            (."txn-results"[1]."txn-result"."inner-txns" // [] | length) as $inner |
            "\($name): \(."app-budget-consumed") opcodes with \($inner) inner transactions (\(."app-budget-added") available); fee needed \(1000 * ($inner + 1)) + 1000 for the deposit; \($boxes) box references"' "$lab/simulate.json"
    }
    name=$1 mode=$2; shift 2
    book_as "$mode" "$@"
)
D5=$(tgt D5); M5=$(tgt M5)
propose_release "${U[0]}" 5.2.2 "$M5" "$D5"
vouch 0 "$D5" "$M5" 0 "$early_rent"
measure_booking 'Early bookNative (1 member, small validator)' 1 "$D5" "$zero" "$parent"
measure_booking 'Early bookNative (1 member, 6% validator)' 1 "$D5" "$zero" "$V2"
measure_booking 'Normal bookNative (1 member, 6% validator)' 0 "$D1" "$(approval_arg "$(plain_b64 "$D1")")" "$V2"

# (7.4, early part) B087 "never before the majority vote" and (7.5) the manual acknowledgement.
Me=$(tgt Me); De=$(tgt De)
before=$(app_min)
binary_only 5.3.1 "$Me" "$De" $(($(proposal_deposit 32) + early_rent - 1))
deny 'missing permit storage deposit' goal clerk rawsend -f "$lab/propose.stxn"
binary_only 5.3.1 "$Me" "$De"; propose_send
[[ $(($(app_min) - before)) == $(($(proposal_deposit 32) + early_rent)) && $(early_hex "$De") == "$(blocked_record 3)" ]]
deny 'binary-only release has no early path' vouch 0 "$De" "$Me" 5 0
# Relisted without bit2 by the pipeline, the digest still never opens early.
propose_flags=1 propose_release "${U[0]}" 5.3.1 "$(tgt Me-public)" "$De"
vouch 0 "$De" "$(tgt Me-public)" 1 0
[[ $(early_hex "$De") == "$(blocked_record 3)" ]]
deny 'release not open early' early_book "$De" "$parent"
deny 'unknown release' book_as 2 "$De" "$zero" "$parent"
echo "PASS (7.4) B087 binary-only \"never before the majority vote\": the seat's binary-only proposal pays for and marks the early record blocked|binary-only; vouches are refused or ignored, also under a later proposal without bit2; early and acknowledged bookings are refused without the approval"
approve "$De" "$Me" 5
[[ $(release_hex "$De" | cut -c129-130) == 05 ]]
deny 'binary-only release needs acknowledgement' normal_book "$De" "$parent"
deny 'release approved, book it without early' early_book "$De" "$parent"
normal_book "$De" "$parent" 2
[[ $(permit_kind) == 02 ]]
echo "PASS (7.5) B087 \"level manual books by hand with an explicit acknowledgement\": after the majority approves the binary-only release, mode 0 is refused, mode 2 is accepted and the permit stores kind 2"

# The lasting block from each of its four sources. Each digest is first open early
# (one vouch, an early booking succeeds); after the block early bookings are refused
# for good, and only the majority approval of the binary allows a normal booking.
open_early() {
    local d=$1 m=$2
    propose_release "${U[0]}" 5.4.0 "$m" "$d"
    vouch 0 "$d" "$m" 0 "$early_rent"
    early_book "$d" "$parent"
}
still_blocked() {
    local d=$1 m=$2 marks=$3
    deny 'release not open early' early_book "$d" "$parent"
    vouch 1 "$d" "$m" 0 0
    [[ $(early_hex "$d" | cut -c69-70) == "$marks" ]]
    deny 'release not open early' early_book "$d" "$parent"
    deny 'unknown release' book_as 0 "$d" "$zero" "$parent"
}
approved_after_block() {
    local d=$1 m=$2 marks=$3
    [[ $(early_hex "$d" | cut -c69-70) == "$marks" ]]
    normal_book "$d" "$parent"
    [[ $(permit_kind) == 00 ]]
    deny 'release approved, book it without early' early_book "$d" "$parent"
}
# 1. A binary-only proposal of the same binary.
Dp=$(tgt Dp); Mp=$(tgt Mp)
open_early "$Dp" "$Mp"
binary_only 5.4.0 "$(tgt Mp-binary-only)" "$Dp" "$(proposal_deposit 32)"; propose_send
still_blocked "$Dp" "$Mp" 03
approve "$Dp" "$Mp"
approved_after_block "$Dp" "$Mp" 03
echo "PASS lasting block (binary-only proposal): a vouched binary later proposed as binary-only is closed early for good; only the majority approval makes a normal booking possible"
# 2. removeRelease: an approved release without an early record; the app pays the new record.
Dr=$(tgt Dr); Mr=$(tgt Mr)
propose_release "${U[0]}" 5.4.0 "$Mr" "$Dr"
approve "$Dr" "$Mr"
normal_book "$Dr" "$parent"
before=$(app_min)
decide "$remove_abi" --arg "$Dr"
# The release record's rent is freed and the early record's rent is taken.
[[ $(($(app_min) - before)) == $((early_rent - (2500 + 400 * (33 + 97)))) && $(early_hex "$Dr") == "$(blocked_record 1)" && -z $(release_hex "$Dr") ]]
still_blocked "$Dr" "$Mr" 01
approve "$Dr" "$Mr"
approved_after_block "$Dr" "$Mr" 01
echo "PASS lasting block (removeRelease): the removal marks the binary blocked (app-funded record, $early_rent microAlgos); later vouches do not reopen it; only a new majority approval makes a normal booking possible"
# 3. A seat's hold; the first hold of a binary without an early record also pays for it.
Dn=$(tgt Dn)
deny 'missing permit storage deposit' paid "${A[2]}" 31700 'hold(byte[32])void' --arg "$Dn"
paid "${A[2]}" $((31700 + early_rent)) 'hold(byte[32])void' --arg "$Dn"
[[ $(early_hex "$Dn") == "$(blocked_record 1)" ]]
Dh=$(tgt Dh); Mh=$(tgt Mh)
open_early "$Dh" "$Mh"
paid "${A[2]}" 31700 'hold(byte[32])void' --arg "$Dh"
still_blocked "$Dh" "$Mh" 01
s=$(sequence)
deny 'release on hold' call "${A[0]}" "$approve_abi" --arg "$s" --arg "$Dh" --arg "$Mh" --arg 0
# The holder's own approval ends its hold.
call "${A[2]}" "$approve_abi" --arg "$s" --arg "$Dh" --arg "$Mh" --arg 0
call "${A[0]}" "$approve_abi" --arg "$s" --arg "$Dh" --arg "$Mh" --arg 0
[[ $(sequence) == $((s + 1)) ]]
approved_after_block "$Dh" "$Mh" 01
echo "PASS lasting block (hold): a seat's hold closes the early path for good (its deposit grows by $early_rent when the record is new, else 31,700 alone); after the hold ends only the majority approval makes a normal booking possible"
# 4. A concern, here from an automated attester.
Dc=$(tgt Dc); Mc=$(tgt Mc)
open_early "$Dc" "$Mc"
vouch 1 "$Dc" "$Mc" 0 0 2
assert_event 'EarlyBlocked(byte[32])'
still_blocked "$Dc" "$Mc" 01
approve "$Dc" "$Mc"
approved_after_block "$Dc" "$Mc" 01
echo "PASS lasting block (concern): an automated attester's concern closes the early path for good; only the majority approval makes a normal booking possible"
# A removal after the approval keeps the block.
decide "$remove_abi" --arg "$Dc"
deny 'release not open early' early_book "$Dc" "$parent"
echo "PASS a majority approval never clears the early record: after a removal the binary is closed early again"

# Measurement: a binary-only proposeRelease of 8 binaries by a seat (P plus 8 new early records).
eight=(); refs8=(--access)
for k in 1 2 3 4 5 6 7 8; do eight+=("$(tgt "binary-only $k")"); refs8+=(--box "b64:$(early_box "$(plain_b64 "${eight[-1]}")")"); done
M8=$(tgt M8)
propose_flags=5 propose_pay=$(($(proposal_deposit 256) + 8 * early_rent)) propose_group "${A[1]}" 5.5.0 "$M8" "$(digests_b64 "${eight[@]}")" "${refs8[@]}"
goal clerk simulate --allow-empty-signatures -t "$lab/propose.grp" > "$lab/simulate.json"
jq -er --argjson pay "$(($(proposal_deposit 256) + 8 * early_rent))" '."txn-groups"[0] | select(."failure-message" == null) |
    (."txn-results"[1]."txn-result"."inner-txns" // [] | length) as $inner |
    "Binary-only proposeRelease (8 binaries): \(."app-budget-consumed") opcodes with \($inner) inner transactions (\(."app-budget-added") available); fee needed \(1000 * ($inner + 1)) + 1000 for the deposit of \($pay); 9 box references (P and 8 early records) through the access list"' "$lab/simulate.json"
propose_sign; propose_send
for d in "${eight[@]}"; do [[ $(early_hex "$d") == "$(blocked_record 3)" ]]; done
echo "PASS a binary-only proposal of 8 binaries marks all 8 early records blocked|binary-only in one call"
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
key_b64() { unhex "$1$node_key" | openssl base64 -A; }
level_hex() { box_hex "$(key_b64 6c)"; }
receipt_hex() { box_hex "$(key_b64 62)"; }
funds() { api "/v2/accounts/$1?exclude=all" | jq -er '.amount - .rewards'; }
# The rents a delegate's first setLevel pays: the level record l||key (99 bytes + 32 per grant)
# and, while the key has no receipt b||key, the permit and its receipt.
level_rent() { echo $((2500 + 400 * (34 + 99 + 32 * $1))); }
# A native validator's setLevel from the delegate (level_sender overrides), after a payment when pay is not 0:
#   set_level <pay> <level> <platform> <declined> <member>...
set_level() {
    local pay=$1 level=$2 platform=$3 declined=$4 sender=${level_sender:-$delegate}; shift 4
    level_only=1 prepare_native "$@" || return 1
    goal app method --from "$sender" --app-id "$app" --method "$level_abi" --arg 0 --arg 0 --arg "$zero24" \
        --arg "$(json_bytes "$members_hex")" --arg "$(json_bytes "$grants_hex")" --arg "$level" --arg "$platform" --arg "$declined" \
        "${refs[@]}" --box "b64:$(key_b64 6c)" --fee 20000 --out "$lab/level-call" >/dev/null || return 1
    if ((pay)); then
        goal clerk send -f "$sender" -t "$app_address" -a "$pay" --out "$lab/level-pay" >/dev/null || return 1
        cat "$lab/level-pay" "$lab/level-call" > "$lab/level.txn"
        goal clerk group -i "$lab/level.txn" -o "$lab/level.grp" >/dev/null
    else cp "$lab/level-call" "$lab/level.grp"; fi
    goal clerk sign -i "$lab/level.grp" -o "$lab/level.stxn" >/dev/null
    goal clerk rawsend -f "$lab/level.stxn" > "$lab/out" 2>&1 || { cat "$lab/out"; return 1; }
    confirm "$lab/out"
}
# A native validator's automatic booking by the keeper (booker overrides): one call, no payment.
#   auto_book <target> <member>...
auto_refs() {
    local target=$1; shift
    prepare_native "$@" || return 1
    refs+=(--box "b64:$(key_b64 6c)" --box "b64:$(release_box "$(plain_b64 "$target")")")
}
auto_book() {
    local target=$1
    auto_refs "$@" || return 1
    goal app method --from "${booker:-$keeper}" --app-id "$app" --method "$auto_book_abi" --arg "$target" --arg 0 --arg 0 \
        --arg "$zero24" --arg "$(json_bytes "$members_hex")" "${refs[@]}" --fee "${auto_fee:-30000}" > "$lab/out" 2>&1 || { cat "$lab/out"; return 1; }
    confirm "$lab/out"
}
# Permit fields: kind, binding (approval txid || manifest), until, cycle, window end, delegate.
permit_until() { local p; p=$(permit_hex); echo $((16#${p:192:16})); }
permit_end() { local p; p=$(permit_hex); echo $((16#${p:306:16})); }
permit_delegate() { local p; p=$(permit_hex); echo "${p:338:64}"; }
# The level record: level | platform | declined | last approval txid | version | cycle | rebooks | grants.
level_record() { printf '%02x%02x%s%s%s' "$1" "$2" "$(arg_hex "$3")" "$4" "$grants_hex"; }
last_of() { local t; t=$(release_hex "$1"); printf '%s%s%s%02x' "${t:0:64}" "${t:130:48}" "$(word_hex "$(state_field Y3ljbGU= uint)")" "$(( (16#${t:128:2} & 4) + $2 ))"; }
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

# Approved releases of version 7.0.x for platform bit 0, one per flag combination:
# R0 none, R1 critical, R2 consensus upgrade, R3 both, RB binary-only (critical, bit2).
declare -A R F
for f in 0 1 2 3; do
    R[$f]=$(tgt "R$f"); F[$f]=$f
    propose_flags=$f propose_release "${U[0]}" "7.0.$f" "$(tgt "MR$f")" "${R[$f]}"
    approve "${R[$f]}" "$(tgt "MR$f")" "$f"
done
R[b]=$(tgt RB); F[b]=5
binary_only 7.0.4 "$(tgt MRB)" "${R[b]}"; propose_send
approve "${R[b]}" "$(tgt MRB)" 5
# RP: the public build of the binary-only version 7.0.4 (another digest, critical inherited).
RP=$(tgt RP)
propose_flags=1 propose_release "${U[0]}" 7.0.4 "$(tgt MRP)" "$RP"
approve "$RP" "$(tgt MRP)" 1
RU=$(tgt RU)
propose_flags=1 propose_release "${U[0]}" 7.0.9 "$(tgt MRU)" "$RU"

setup_reti_level() {
    reti_slots=$(python3 -c 'import struct,base64,sys; print(base64.b64encode(struct.pack(">QQQ",int(sys.argv[1]),0,0)).decode())' "$reti")
    node_key="72$(word_hex 1)$(word_hex 1)"
    reti_scope=$(private_scope "$node_key$(word_hex "$reti")$(word_hex 0)$(word_hex 0)$(unhex "$(delegation_key "$pool")" | delegation_digest)")
    reti_grant=$(private_grant "$reti_owner" "$delegate" "$reti_scope")
    reti_id=$(json_bytes "$(delegation_key "$reti_grant")")
    reti_refs() {
        refs=(--access --foreign-app "$reti" --foreign-app "$delegation" --box "$delegation,addr:$reti_grant" --box "$reti,$vbox"
            --box "b64:$(key_b64 '')" --box "b64:$(key_b64 62)" --box "b64:$(key_b64 6c)" --box "b64:$(key_b64 6d)" --app-account "$pool" --box str:calendar "$@")
    }
    reti_level_rent=$((2500 + 400 * (18 + 131)))
    reti_refs
    goal app method --from "$delegate" --app-id "$app" --method "$level_abi" --arg 1 --arg 1 --arg "\"$reti_slots\"" --arg '""' --arg "$reti_id" \
        --arg 3 --arg 0 --arg "$none" "${refs[@]}" --fee 20000 --out "$lab/level-call" >/dev/null
    goal clerk send -f "$delegate" -t "$app_address" -a "$((reti_level_rent + reti_permit_rent))" --out "$lab/level-pay" >/dev/null
    cat "$lab/level-pay" "$lab/level-call" > "$lab/level.txn"; goal clerk group -i "$lab/level.txn" -o "$lab/level.grp" >/dev/null
    [[ ${TEST_KEEPER:-0} == 1 ]] || measure 'setLevel (Réti node, new level record)' "$lab/level.grp" true
    goal clerk sign -i "$lab/level.grp" -o "$lab/level.stxn" >/dev/null
    goal clerk rawsend -f "$lab/level.stxn" > "$lab/out" 2>&1 || { cat "$lab/out"; exit 1; }
    [[ $(level_hex) == "0300$(arg_hex "$none")$(printf '%0130d' 0)$(delegation_key "$reti_grant")" ]]
}

# Exercise the actual separate algokey signer and fee-limited booking pass in isolation.
if [[ ${TEST_KEEPER:-0} == 1 ]]; then
    W=$(member)
    set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 3 0 "$none" "$W"
    single_key=$node_key
    group=()
    for i in 1 2 3 4 5; do group+=("$(member)"); done
    set_level "$(($(level_rent 5) + $(native_permit_rent 5)))" 3 0 "$none" "${group[@]}"
    five_key=$node_key
    setup_reti_level
    reti_key=$node_key
    # Records that bookAuto can never book: one account and its one grant, twice and six times. The gate stores them.
    X=$(member)
    for copies in 2 6; do
        repeated=()
        for ((i=0;i<copies;i++)); do repeated+=("$X"); done
        level_only=1 prepare_native "${repeated[@]}"
        unique_refs refs
        goal app method --from "$delegate" --app-id "$app" --method "$level_abi" --arg 0 --arg 0 --arg "$zero24" --arg "$(json_bytes "$members_hex")" \
            --arg "$(json_bytes "$grants_hex")" --arg 3 --arg 0 --arg "$none" "${refs[@]}" --box "b64:$(key_b64 6c)" --fee 30000 --out "$lab/book" >/dev/null
        send_booking "$delegate" "$(($(level_rent "$copies") + $(native_permit_rent "$copies")))"
        [[ $(level_hex | wc -c) -ge $((2 * (99 + 32 * copies))) ]]
    done
    echo "PASS the gate stores level records with one grant repeated 2 and 6 times"
    algokey generate -f "$lab/keeper.key" -p "$lab/keeper.pub" >/dev/null
    worker=$(cat "$lab/keeper.pub")
    goal clerk send -f "$parent" -t "$worker" -a 1000000 >/dev/null
    export AUTOATTEST_STATE=$lab/state AUTOATTEST_APP_ID=$app AUTOATTEST_KEEPER_KEYFILE=$lab/keeper.key
    pass() { python3 "${TEST_KEEPER_PROGRAM:-$root/autoattest/tiers.py}" keeper; }
    before=$(funds "$worker")
    AUTOATTEST_KEEPER_MAX_FEES=1 pass
    [[ -z $(permit_hex) && $(funds "$worker") == "$before" ]]
    pass
    for node_key in "$single_key" "$five_key" "$reti_key"; do
        [[ $(permit_hex) == "$(arg_hex "$RP")"* && $(funds "$worker") -lt $before ]]
    done
    before=$(funds "$worker")
    pass
    [[ $(funds "$worker") == "$before" ]]
    call "${A[0]}" 'pause()void'
    pass
    [[ $(funds "$worker") == "$before" ]]
    decide 'resume(uint64)void'
    pass
    [[ $(funds "$worker") == "$before" ]]
    latest_end=0
    for node_key in "$single_key" "$five_key" "$reti_key"; do
        [[ $(level_hex | cut -c181-196) == "$(word_hex 0)" ]]
        end=$(permit_end)
        if ((end > latest_end)); then latest_end=$end; fi
    done
    at "$latest_end"
    pass
    for node_key in "$single_key" "$five_key" "$reti_key"; do
        [[ $(level_hex | cut -c181-196) == "$(word_hex 2)" ]]
    done
    echo "PASS keeper simulation, critical disclosure, fee limit, no blind rebook and resume in a new cycle"
    exit 0
fi

# (3.7) setLevel refusals and its payments.
W=$(member)
deny 'no automatic level' auto_book "${R[1]}" "$W"
level_sender=$keeper deny 'invalid delegation' set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 1 0 "$none" "$W"
deny 'invalid level' set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 4 0 "$none" "$W"
deny 'invalid level' set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 1 64 "$none" "$W"
deny 'Txn.groupIndex > 0' set_level 0 1 0 "$none" "$W"
deny 'missing permit storage deposit' set_level "$(level_rent 1)" 1 0 "$none" "$W"
deny 'missing permit storage deposit' set_level "$(($(level_rent 1) + $(native_permit_rent 1) + 1))" 1 0 "$none" "$W"
app_funds=$(funds "$app_address"); before=$(app_min)
set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 1 0 "$none" "$W"
[[ $(level_hex) == "$(level_record 1 0 "$none" "$(printf '%0130d' 0)")" && $(receipt_hex | cut -c1-32) == "$(printf '%032d' 0)" && -z $(permit_hex) ]]
[[ $(event_hex 'LevelSet(byte[],uint8,uint8,byte[32])') == "00240100$(arg_hex "$none")0021$node_key" ]]
# The level record and the empty receipt are locked at once; the permit's rent waits in the app account.
[[ $(($(funds "$app_address") - app_funds)) == $(($(level_rent 1) + $(native_permit_rent 1))) ]]
[[ $(($(app_min) - before)) == $(($(level_rent 1) + 2500 + 400 * (34 + 56))) ]]
# A raise needs no payment.
set_level 0 2 0 "$none" "$W"
[[ $(level_hex | cut -c1-2) == 02 ]]
echo "PASS (3.7) setLevel: only the grants' delegate sets a level ('invalid delegation'); level above 3 or platform above 63 is refused ('invalid level'); the first setLevel pays exactly the level record ($(level_rent 1)) plus the permit and its receipt ($(native_permit_rent 1)), refused without or with a wrong payment; a raise needs no payment"

# (7.13) B088 "Anyone, checked by the gate": a third account books with no payment and the permit names the grant delegate.
deny 'unknown release' auto_book "$RU" "$W"
app_funds=$(funds "$app_address"); keeper_funds=$(funds "$keeper"); before=$(app_min)
auto_book "${R[1]}" "$W"
[[ $(jq -er '.txn.txn.snd' "$lab/confirmed.json") == "$keeper" && -z $(jq -r '.txn.txn.grp // empty' "$lab/confirmed.json") ]]
[[ $(funds "$app_address") == "$app_funds" && $(($(funds "$keeper") - keeper_funds)) == -30000 ]]
[[ $(($(app_min) - before)) == $((2500 + 400 * (33 + 233))) ]]
[[ $(permit_kind) == 03 && $(permit_hex | cut -c1-192) == "$(arg_hex "${R[1]}")$(release_hex "${R[1]}" | cut -c1-128)" ]]
[[ $(permit_delegate) == "$(address_hex <<< "$delegate")" && $(permit_delegate) != "$(address_hex <<< "$keeper")" ]]
round=$(confirmed_round)
until_v=$(permit_until); ((until_v <= round + 60000 && until_v >= round + 34000))
[[ $(level_hex) == "$(level_record 2 0 "$none" "$(last_of "${R[1]}" 0)")" ]]
[[ $(event_hex 'AutoBooked(byte[],byte[32])') == "0022$(arg_hex "${R[1]}")0021$node_key" ]]
# The manual bookings' event, with the grant delegate (not the keeper) and the permit's expiry and cycle.
[[ $(event_hex 'GateOpened(address,byte[32],uint64,uint64)') == "$(address_hex <<< "$delegate")$(arg_hex "${R[1]}")$(word_hex "$until_v")$(word_hex "$(state_field Y3ljbGU= uint)")" ]]
echo "PASS (3.8.11) bookAuto logs GateOpened(grant delegate, target, expiry, cycle) before AutoBooked, as a manual booking does"
echo "PASS (7.13) B088 \"Anyone, checked by the gate\": the keeper's bookAuto, a single transaction with no payment, books the validator; the permit (kind 3) names the grant delegate, not the keeper; the keeper pays only the fee and the permit's rent comes from the setLevel payment"
echo "PASS (7.4, bookAuto part; 7.10, on-chain part) B087 \"never before the majority vote\" and B088 \"Automatic upgrade mush pass the majority vote\": bookAuto of a proposed release with no approval is refused ('unknown release')"

# A4 re-roll, downgrade and repeat bookings.
deny 'already booked or older' auto_book "${R[1]}" "$W"
# B070: a live automatic booking is not stale; a third party with no grants cannot cancel it.
third_cancel() {
    prepare_native "$@" || return 1
    mapfile -t -O "${#refs[@]}" refs < <(cancel_refs "$node_key")
    unique_refs refs
    goal app method --from "$keeper" --app-id "$app" --method 'cancel(byte[],byte[])void' \
        --arg "$(json_bytes "$members_hex")" --arg '""' "${refs[@]}" --fee 100000 > "$lab/out" 2>&1 || { cat "$lab/out"; return 1; }
}
deny 'current booking owner required' third_cancel "$W"
echo "PASS B070 a third party cannot cancel a live automatic booking ('current booking owner required')"
deny 'already booked or older' auto_book "${R[0]}" "$W"
echo "PASS A4 (3.8.6) bookAuto of the same approval in the same cycle (a re-roll of the slot) and of an older version are refused ('already booked or older')"

# Section 9.3: up to 3 rebooks of a finished automatic booking per approval and cycle.
for try in 1 2 3; do
    at "$(permit_end)"
    auto_book "${R[1]}" "$W"
    [[ $(level_hex | cut -c197-198) == "0$try" && $(permit_kind) == 03 ]]
done
at "$(permit_end)"
# B070: a finished automatic booking is not stale either: bookAuto's rebooks need it.
deny 'current booking owner required' third_cancel "$W"
deny 'already booked or older' auto_book "${R[1]}" "$W"
# A second public approval cannot reset the counter. Only the delegate
# can deliberately delete history and re-enable the level.
reset_w() {
    set_level 0 0 0 "$none" "$W"
    set_level "$(level_rent 1)" "$1" 0 "$none" "$W"
}
approve "${R[1]}" "$(tgt MR1)" 1
deny 'already booked or older' auto_book "${R[1]}" "$W"
reset_w 2
auto_book "${R[1]}" "$W"
[[ $(level_hex) == "$(level_record 2 0 "$none" "$(last_of "${R[1]}" 0)")" ]]
echo "PASS (9.3) \"Up to 3 automatic rebooks\": after its window ends the automatic booking of the same approval and cycle is booked again 3 times (counter 1, 2, 3); the fourth is refused; a new public approval cannot reset the counter, a delegate reset can"

# A8: the delegate cancels; the keeper cannot book the same approval again.
cancel "$W"
[[ -z $(permit_hex) && $(receipt_hex | cut -c1-32) == "$(printf '%032d' 0)" ]]
deny 'already booked or older' auto_book "${R[1]}" "$W"
echo "PASS A8 (9.3) a cancelled automatic booking is never rebooked for the same approval and cycle; cancel keeps the emptied receipt, so the key's paid rent stays"
approve "${R[1]}" "$(tgt MR1)" 1
deny 'already booked or older' auto_book "${R[1]}" "$W"
reset_w 2
app_funds=$(funds "$app_address")
auto_book "${R[1]}" "$W"
[[ $(funds "$app_address") == "$app_funds" ]]
echo "PASS a new approval after a cancel requires a delegate reset: the permit's rent comes from the key's earlier payment"

# Decline: "cancel this automatic booking and never book this digest automatically".
before=$(app_min)
set_level 0 2 0 "${R[1]}" "$W"
[[ -z $(permit_hex) && $(level_hex | cut -c5-68) == "$(arg_hex "${R[1]}")" ]]
[[ $((before - $(app_min))) == $((2500 + 400 * (33 + 233))) ]]
approve "${R[1]}" "$(tgt MR1)" 1
deny 'release declined' auto_book "${R[1]}" "$W"
echo "PASS (3.7.4, 9.3) declining the booked binary deletes the automatic permit; bookAuto of the declined binary is refused ('release declined'), also after a new approval"

# A9 (7.11) B088 "Validators can change the opt-in from their delegated admin account whenever they want".
reset_w 2
auto_book "${R[1]}" "$W"
# Setting the current level again changes nothing: the automatic permit stays, no rent moves.
permit_before=$(permit_hex); level_before=$(level_hex); before=$(app_min); app_funds=$(funds "$app_address")
set_level 0 2 0 "$none" "$W"
[[ $(permit_hex) == "$permit_before" && $(level_hex) == "$level_before" && $(app_min) == "$before" && $(funds "$app_address") == "$app_funds" ]]
echo "PASS A9 (3.7.4) setLevel at the current level keeps the automatic permit and moves no rent"
set_level 0 3 0 "$none" "$W"
[[ $(permit_kind) == 03 ]]
set_level 0 1 0 "$none" "$W"
[[ -z $(permit_hex) && $(level_hex | cut -c1-2) == 01 ]]
deny 'already booked or older' auto_book "${R[1]}" "$W"
# Level 0: the level record is deleted without a refund; the receipt stays, so a later setLevel pays only the level record.
reset_w 1
auto_book "${R[1]}" "$W"
app_funds=$(funds "$app_address"); delegate_funds=$(funds "$delegate"); before=$(app_min)
set_level 0 0 0 "$none" "$W"
[[ -z $(level_hex) && -z $(permit_hex) ]]
[[ $(funds "$app_address") == "$app_funds" && $(($(funds "$delegate") - delegate_funds)) == -20000 ]]
[[ $((before - $(app_min))) == $(($(level_rent 1) + 2500 + 400 * (33 + 233))) ]]
deny 'no automatic level' auto_book "${R[1]}" "$W"
deny 'missing permit storage deposit' set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 1 0 "$none" "$W"
set_level "$(level_rent 1)" 1 0 "$none" "$W"
echo "PASS A9 (7.11) B088 \"Validators can change the opt-in from their delegated admin account whenever they want\": a raise keeps the automatic permit, a lower level deletes it, level 0 deletes the level record and the permit with no refund (the app account sends nothing; the delegate pays only the fee), and a new setLevel then pays only the level record"

# No path charges the permit rent twice: after setLevel paid it, a manual booking needs no payment.
M=$(member)
set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 3 0 "$none" "$M"
app_funds=$(funds "$app_address")
unpaid_book "${R[3]}" "$M"
[[ $(permit_kind) == 00 && $(funds "$app_address") == "$app_funds" ]]
[[ $(event_hex 'GateOpened(address,byte[32],uint64,uint64)') == "$(address_hex <<< "$delegate")$(arg_hex "${R[3]}")$(word_hex "$(permit_until)")$(word_hex "$(state_field Y3ljbGU= uint)")" ]]
# A4 (3.8.7): the validator's own booking that has not run wins over automation.
deny 'manual booking pending' auto_book "${R[3]}" "$M"
deny 'manual booking pending' auto_book "${R[b]}" "$M"
at "$(permit_end)"
auto_book "${R[b]}" "$M"
[[ $(permit_kind) == 03 ]]
# (3.8.7) A manual booking whose expiry round has passed is finished even while its window has not ended:
# it no longer holds off automation.
M2=$(member)
set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 3 0 "$none" "$M2"
# M2 is offline: an immediate 300 s window, which the gate lets expire no sooner than 150 rounds ahead.
unpaid_expiry=140 deny 'expires before its window' unpaid_book "${R[3]}" "$M2"
unpaid_expiry=160 unpaid_book "${R[3]}" "$M2"
[[ $(permit_kind) == 00 ]]
# Dev-mode blocks are 1 s apart: the expiry round passes after about 160 more blocks, the window end after 300 s.
while (( $(permit_until) >= $(last_round) )); do tick; done
(( $(permit_until) < $(last_round) && $(permit_end) > $(now) ))
auto_book "${R[3]}" "$M2"
[[ $(permit_kind) == 03 ]]
echo "PASS (3.8.7, 9.1) a manual booking past its expiry round no longer counts as pending while its window is still ahead: bookAuto replaces it"
# A validator that booked by hand first pays only for its level record.
set_level "$(level_rent 1)" 3 0 "$none" "$parent"
echo "PASS (9.1) no path charges the permit rent twice: after setLevel paid the permit and receipt, a manual booking succeeds with no payment; a validator with a permit pays only the level record. PASS A4 (3.8.7) a pending manual booking wins ('manual booking pending'); once its window ended bookAuto replaces it"

# (7.9) B088 "4 levels of upgrades. Manual validator approval, critical (consenssus or no-consensus upgrad),
# no-consensus upgrades, all": levels 0-3 against flags none, critical, consensus, both and binary-only.
declare -A covers=([0]='' [1]='1 3 b' [2]='0 1 3 b' [3]='0 1 2 3 b')
matrix=''
for level in 0 1 2 3; do
    C=$(member)
    declined=$none; if ((level == 0)); then declined=$(tgt 'declined elsewhere'); fi
    set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" "$level" 0 "$declined" "$C"
    for f in 0 1 2 3 b; do
        if [[ " ${covers[$level]} " == *" $f "* ]]; then
            auto_book "${R[$f]}" "$C"
            [[ $(permit_kind) == 03 && $(permit_hex | cut -c1-64) == "$(arg_hex "${R[$f]}")" ]]
            at "$(permit_end)"
            matrix+=" L$level/F${F[$f]}=booked"
        else
            deny 'level does not cover release' auto_book "${R[$f]}" "$C"
            matrix+=" L$level/F${F[$f]}=refused"
        fi
    done
done
echo "PASS (7.9) B088 \"opt-in to 4 levels of upgrades\":$matrix (flags 1 critical, 2 consensus upgrade, 3 both, 5 binary-only)"
echo "PASS (7.6) B087 \"after the admin majority approves, levels critical and up take it automatically\": the approved binary-only release (flags 5) is booked automatically at levels 1, 2 and 3 and refused at level 0. PASS A16: an automatic booking of a binary-only release needs level 1 or more, the delegate's consent"

# A5: the platform bit of the level record must be in the release's mask.
P=$(member)
set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 3 3 "$none" "$P"
deny 'release is for another platform' auto_book "${R[3]}" "$P"
# A10: D4 was approved from the governor's bundle with flags 3 (critical) and mask 8 (platform 3); a level-1 validator takes it.
set_level 0 1 3 "$none" "$P"
auto_book "$D4" "$P"
set_level 0 1 0 "$none" "$P"
[[ -z $(permit_hex) && $(receipt_hex | cut -c1-32) == "$(printf '%032d' 0)" ]]
deny 'release is for another platform' auto_book "$D4" "$P"
auto_book "${R[1]}" "$P"
echo 'PASS changing only the platform cancels an automatic permit and allows a newly eligible build'
# A mistaken approval can advance the version before any host runs it.
deny 'automatic booking pending' auto_book "$RP" "$P"
at "$(permit_end)"
auto_book "$RP" "$P"
deny 'already booked or older' auto_book "${R[3]}" "$P"
set_level 0 0 0 "$none" "$P"
set_level "$(level_rent 1)" 1 0 "$none" "$P"
auto_book "${R[3]}" "$P"
echo 'PASS the delegate can recover a lower corrected version by deleting and recreating the level'
echo "PASS A5 (3.8.5) a release whose mask lacks the level record's platform bit is refused ('release is for another platform'); A10: the approved bundle's flags (3, from the governor) and mask decide: a level-1 validator on platform 3 books D4 automatically"

# A2: an expiring grant gives no automatic booking (the calendar needs 24 h); a revoked grant is refused by the registry.
X=$(member)
private_grant_expiry=20000 set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 3 0 "$none" "$X"
deny 'grant expires too soon' auto_book "${R[3]}" "$X"
# 33500 rounds pass the old 31000-round floor but not 34000 (86,700 s of calendar horizon at 2.55 s per round).
X2=$(member)
private_grant_expiry=33500 set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 3 0 "$none" "$X2"
deny 'grant expires too soon' auto_book "${R[3]}" "$X2"
# Just above the floor (a few rounds of margin for the calls in between) the keeper books.
X3=$(member)
private_grant_expiry=$(($(last_round) + 34000 + 40)) set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 3 0 "$none" "$X3"
auto_book "${R[3]}" "$X3"
[[ $(permit_kind) == 03 ]]
prepare_native "$W"
private_grant "$W" "$W" "${grants_hex:0:64}" '' 1 >/dev/null
deny 'record.length === 105' auto_book "${R[3]}" "$W"
echo "PASS A2 (3.8.8, 12) a grant expiring within 34000 rounds (20000 and 33500 tried) gives no automatic booking ('grant expires too soon'), one expiring 40 rounds past the floor is booked; after the owner revokes its grant the registry refuses the keeper's bookAuto"

# A3 (3.8.8-9): bookAuto takes no expiry and no requested hour; a seventh argument is refused.
selector_b64() { printf '%s' "$1" | openssl dgst -sha512-256 -binary | head -c 4 | openssl base64 -A; }
auto_refs "${R[3]}" "$W"
deny 'wrong argument count' goal app call --app-id "$app" --from "$keeper" --app-arg "b64:$(selector_b64 "$auto_book_abi")" \
    --app-arg "b64:$(plain_b64 "${R[3]}")" --app-arg int:0 --app-arg int:0 --app-arg "b64:$(plain_b64 "$zero24")" \
    --app-arg "b64:$(unhex "0020$members_hex" | openssl base64 -A)" --app-arg "int:$(($(last_round) + 100))" "${refs[@]}" --fee 30000
echo "PASS A1 (3.8.10) the permit's delegate is the grants' delegate from the registry reply, never the caller; A3 (3.8.8-9) bookAuto has no expiry or hour argument (a seventh argument is refused, 'wrong argument count'): the expiry is min(round + 60000, the earliest grant expiry) and the window the calendar's first free one"

# Measurements, simulated: setLevel and bookAuto for one member, a 6% validator, five members (grouped references) and a Réti pool.
measure() {
    local name=$1 file=$2 paid=$3 boxes
    boxes=$(printf '%s\n' "${refs[@]}" | grep -c '^--box$')
    goal clerk simulate --allow-empty-signatures -t "$file" > "$lab/simulate.json"
    jq -er --arg name "$name" --argjson boxes "$boxes" --argjson refs "$(( $(printf '%s\n' "${refs[@]}" | grep -c '^--\(box\|foreign-app\|app-account\)$') ))" --argjson paid "$paid" \
        '."txn-groups"[0] | select(."failure-message" == null) | (."txn-results"[-1]."txn-result"."inner-txns" // [] | length) as $inner |
        "\($name): \(."app-budget-consumed") opcodes with \($inner) inner transactions (\(."app-budget-added") available); fee needed \(1000 * ($inner + 1))\(if $paid then " + 1000 for the deposit" elif (."txn-results"|length) == 2 then " + 1000 for resources" else "" end); \($boxes) box references, \($refs) references in all"' "$lab/simulate.json"
}
N1=$(member)
prepare_native "$N1"
goal app method --from "$delegate" --app-id "$app" --method "$level_abi" --arg 0 --arg 0 --arg "$zero24" --arg "$(json_bytes "$members_hex")" \
    --arg "$(json_bytes "$grants_hex")" --arg 3 --arg 0 --arg "$none" "${refs[@]}" --box "b64:$(key_b64 6c)" --fee 20000 --out "$lab/level-call" >/dev/null
refs+=(--box "b64:$(key_b64 6c)")
goal clerk send -f "$delegate" -t "$app_address" -a "$(($(level_rent 1) + $(native_permit_rent 1)))" --out "$lab/level-pay" >/dev/null
cat "$lab/level-pay" "$lab/level-call" > "$lab/level.txn"; goal clerk group -i "$lab/level.txn" -o "$lab/level.grp" >/dev/null
measure 'setLevel (1 member, new level record)' "$lab/level.grp" true
set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 3 0 "$none" "$N1"
measure_auto() {
    local name=$1 target=$2; shift 2
    auto_refs "$target" "$@"
    goal app method --from "$keeper" --app-id "$app" --method "$auto_book_abi" --arg "$target" --arg 0 --arg 0 --arg "$zero24" \
        --arg "$(json_bytes "$members_hex")" "${refs[@]}" --fee 30000 --out "$lab/auto.txn" >/dev/null
    measure "$name" "$lab/auto.txn" false
}
measure_auto 'bookAuto (1 member, small validator)' "${R[3]}" "$N1"
auto_book "${R[3]}" "$N1"
# V2 (6% of the online stake) books after its early booking ended.
prepare_native "$V2"; end=$(permit_end); if ((end > $(now))); then at "$end"; fi
set_level "$(level_rent 1)" 3 0 "$none" "$V2"
measure_auto 'bookAuto (1 member, 6% validator)' "${R[3]}" "$V2"
# Same-hour retries and replacements. V2 would also skip the charged hour
# because of the 10% cap. V3 still fits twice, so only its marker can stop it.
set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 3 0 "$none" "$V3"
permit_start() { local p; p=$(permit_hex); echo $((16#${p:290:16})); }
for weighted in "$V2" "$V3"; do
    hour=$(( $(now) / 3600 + 2 ))
    at "$((hour * 3600))"
    auto_book "${R[3]}" "$weighted"
    [[ $(permit_kind) == 03 ]]
    (( $(permit_start) == hour * 3600 + 300 ))
    deny 'automatic booking pending' auto_book "$RP" "$weighted"
    at "$(permit_start)"
    deny 'automatic booking pending' auto_book "$RP" "$weighted"
    at "$(permit_end)"
    auto_book "${R[3]}" "$weighted"
    (( $(permit_start) / 3600 == hour + 1 ))
    [[ $(level_hex | cut -c197-198) == 01 ]]
    if [[ $weighted == "$V3" ]]; then
        unpaid_hour=$((hour * 3600)) deny 'member already charged this hour' unpaid_book "$RP" "$weighted"
    fi
    unpaid_book "$RP" "$weighted"
    (( $(now) / 3600 == hour && $(permit_start) / 3600 == hour + 1 ))
    [[ $(permit_kind) == 00 ]]
done
echo "PASS 6% and 3% automatic rebooks and manual replacements skip the already charged UTC hour"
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
future_start=$(receipt_hex | cut -c1-16)
((16#$future_start > $(now)))
set_level 0 3 1 "$none" "${five[@]}"
[[ -z $(permit_hex) && $(receipt_hex | cut -c1-32) == "$(printf '%032d' 0)" ]]
echo "PASS five members use a grouped resource call, and a platform edit releases a future automatic booking"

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
mapfile -t -O "${#refs[@]}" refs < <(cancel_refs "$node_key" no-level)
unique_refs refs
goal app method --from "$reti_owner" --app-id "$app" --method 'cancelReti(uint64,uint64,byte[24],byte[32])void' --arg 1 --arg 1 \
    --arg "\"$reti_slots\"" --arg "$reti_id" "${refs[@]}" --fee 20000 > "$lab/out"
confirm "$lab/out"
[[ $(event_hex 'GateCancelled(address)') == "$(address_hex <<< "$reti_owner")" ]]
[[ -z $(permit_hex) && $(receipt_hex | cut -c1-32) == "$(printf '%032d' 0)" ]]
echo "PASS Réti pool validator: the delegate's setLevel pays the level record ($reti_level_rent) and the permit ($reti_permit_rent); the keeper's bookAuto writes the 289-byte permit (kind 3) naming the owner, the grant delegate and the grant, and logs RetiGateOpened(validator, node, target, expiry); the owner's cancelReti reads the new layout and keeps the emptied receipt"
# (7.1, Réti) An early booking of a Réti node: D5 has one automated vouch and no majority approval. The node keeps
# its receipt, so the call needs no payment: reti_book <mode> <target> <approval>.
reti_book() {
    reti_refs --box "b64:$(release_box "$(plain_b64 "$2")")" --box "b64:$(early_box "$(plain_b64 "$2")")"
    goal app method --from "$delegate" --app-id "$app" --method 'bookReti(byte[32],byte[32],byte[32],uint64,uint64,uint64,byte[24],byte[32],uint64,uint8)void' \
        --arg "$2" --arg "$3" --arg "$consent" --arg "$(($(last_round) + 1000))" --arg 1 --arg 1 --arg "\"$reti_slots\"" --arg "$reti_id" \
        --arg 0 --arg "$1" "${refs[@]}" --fee 100000 > "$lab/out" 2>&1 || { cat "$lab/out"; return 1; }
}
[[ -z $(release_hex "$D5") && $(early_hex "$D5") == "$(early_record "$M5" 0 1 0 "$(generation)")" ]]
deny 'unknown release' reti_book 0 "$D5" "$zero"
reti_book 1 "$D5" "$zero"
p=$(permit_hex)
[[ ${#p} == 578 && ${p:224:2} == 01 && ${p:64:128} == "$(arg_hex "$zero")$(arg_hex "$M5")" && ${p:450:64} == "$(address_hex <<< "$delegate")" ]]
reti_refs
mapfile -t -O "${#refs[@]}" refs < <(cancel_refs "$node_key" no-level)
unique_refs refs
goal app method --from "$reti_owner" --app-id "$app" --method 'cancelReti(uint64,uint64,byte[24],byte[32])void' --arg 1 --arg 1 \
    --arg "\"$reti_slots\"" --arg "$reti_id" "${refs[@]}" --fee 20000 >/dev/null
[[ -z $(permit_hex) ]]
echo "PASS (7.1, Réti) B086 \"as soon as autoattestation publishes a vote\" for a Réti node: with one automated vouch and no majority approval, the delegate's bookReti in mode 1 is accepted (mode 0 is refused: 'unknown release'); the 289-byte permit stores kind 1, the binding zero||manifest and the grant delegate"

# Spec 12, same-version rule: binary-only RB and public RP are both approved for 7.0.4 on platform 0.
SV=$(member)
set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 1 0 "$none" "$SV"
auto_book "${R[b]}" "$SV"
[[ $(permit_hex | cut -c1-64) == "$(arg_hex "${R[b]}")" ]]
# The one-way move from the binary-only build to its public build, in the same cycle.
auto_book "$RP" "$SV"
RP2=$(tgt RP2)
propose_flags=1 propose_release "${U[0]}" 7.0.4 "$(tgt MRP2)" "$RP2"
approve "$RP2" "$(tgt MRP2)" 1
deny 'already booked or older' auto_book "$RP2" "$SV"
[[ $(permit_kind) == 03 && $(permit_hex | cut -c1-64) == "$(arg_hex "$RP")" && $(level_hex) == "$(level_record 1 0 "$none" "$(last_of "$RP" 0)")" ]]
deny 'already booked or older' auto_book "${R[b]}" "$SV"
echo "PASS (12) two approved releases of 7.0.4, binary-only RB then public RP: bookAuto(RP) after RB is accepted (the permit moves to RP, counter 0); bookAuto(RB) after RP is refused ('already booked or older')"
cancel "$SV"
[[ -z $(permit_hex) ]]
deny 'already booked or older' auto_book "${R[b]}" "$SV"
deny 'already booked or older' auto_book "$RP" "$SV"
deny 'already booked or older' auto_book "$RP2" "$SV"
echo "PASS A8 (12, 9.3) after the validator cancels RP, neither RB nor RP is booked again automatically in the same cycle ('already booked or older')"
# Carry a stake-weighted automatic booking of the binary-only RB across the pause.
SB=$V3
cancel "$SB"
set_level 0 1 0 "$none" "$SB"
auto_book "${R[b]}" "$SB"
reserved=$(receipt_hex)
(( $(permit_start) > $(now) && 16#${reserved:16:16} < 100000 ))
# Paused: no automatic booking; after the majority resumes, the same approval books again in the new cycle.
PZ=$(member)
call "${A[0]}" 'pause()void'
deny 'paused' auto_book "${R[3]}" "$N1"
# (7.11) B088 "whenever they want": the delegate sets, raises and lowers a level while the gate is paused.
set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 1 0 "$none" "$PZ"
[[ $(level_hex | cut -c1-2) == 01 ]]
set_level 0 3 0 "$none" "$PZ"
[[ $(level_hex | cut -c1-2) == 03 ]]
set_level 0 2 0 "$none" "$PZ"
[[ $(level_hex | cut -c1-2) == 02 && $(state_field Y3ljbGU= uint) == 1 ]]
echo "PASS (7.11) B088 \"Validators can change the opt-in from their delegated admin account whenever they want\": while the gate is paused (cycle 1) setLevel sets level 1, raises it to 3 and lowers it to 2"
decide 'resume(uint64)void'
consent=$(consent_arg)
deny 'automatic booking pending' auto_book "${R[b]}" "$SB"
approve "$RU" "$(tgt MRU)" 1
deny 'automatic booking pending' auto_book "$RU" "$SB"
[[ $(level_hex | cut -c181-196) == "$(word_hex 0)" && $(receipt_hex) == "$reserved" ]]
at "$(permit_end)"
echo "PASS resume cannot replace an unfinished automatic booking, even with a newer public release"
auto_book "${R[3]}" "$N1"
[[ $(level_hex | cut -c181-196) == "$(word_hex 2)" ]]
echo "PASS (3.8.1) bookAuto is refused while paused ('paused'); after the resume the same approval is booked again in the new cycle"
auto_book "${R[b]}" "$SB"
[[ $(permit_kind) == 03 && $(permit_hex | cut -c1-64) == "$(arg_hex "${R[b]}")" && $(level_hex) == "$(level_record 1 0 "$none" "$(last_of "${R[b]}" 0)")" ]]
deny 'already booked or older' auto_book "${R[b]}" "$SB"
# The rebook rule still holds for it in the new cycle: 3 rebooks after the window ends, the fourth refused.
for try in 1 2 3; do
    at "$(permit_end)"
    auto_book "${R[b]}" "$SB"
    [[ $(level_hex | cut -c197-198) == "0$((4+try))" ]]
done
at "$(permit_end)"
deny 'already booked or older' auto_book "${R[b]}" "$SB"
echo "PASS (12, 3.8.6) a binary-only release is rebooked automatically after a pause and resume (same version, later cycle, counter 0); a re-roll in the new cycle is refused and the 3-rebook rule still holds (counter 1, 2, 3, the fourth refused)"

# Governance retires old approvals so a new opt-in cannot be walked through
# the old versions. Check refusal against each removed digest before RU.
fresh=$(member)
set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 3 0 "$none" "$fresh"
for old in "${R[@]}" "$RP" "$RP2"; do
    decide "$remove_abi" --arg "$old"
    deny 'unknown release' auto_book "$old" "$fresh"
done
[[ -z $(permit_hex) && $(receipt_hex | cut -c1-32) == "$(printf '%032d' 0)" ]]
auto_book "$RU" "$fresh"
[[ $(permit_hex | cut -c1-64) == "$(arg_hex "$RU")" ]]
echo "PASS removing superseded approvals prevents stepping through historical releases on a fresh level"
# B070: a manual booking over a level keeps the level's prepaid rent. Its cancel refunds nothing and keeps the
# receipt, so the keeper's next bookAuto still needs no payment.
unpaid_book "$RU" "$fresh"
[[ $(permit_kind) == 00 ]]
paid_by=$(funds "$delegate")
cancel "$fresh"
[[ -z $(permit_hex) && $(($(receipt_hex | wc -c) / 2)) == 56 && $(receipt_hex | cut -c1-32) == "$(printf '%032d' 0)" ]]
(( $(funds "$delegate") == paid_by - 100000 ))
RN=$(tgt RN)
propose_release "${U[0]}" 7.1.0 "$(tgt MRN)" "$RN"
approve "$RN" "$(tgt MRN)" 0
auto_book "$RN" "$fresh"
[[ $(permit_kind) == 03 && $(permit_hex | cut -c1-64) == "$(arg_hex "$RN")" ]]
echo "PASS B070 a manual booking over an automatic level: its cancel refunds nothing and keeps the 56-byte receipt (the level's prepaid rent), and the keeper's next bookAuto needs no payment"
# Section 9: the gate pays out only the rent refund of cancelBooking (B070): a payment of the receipt's stored amount
# to the receipt's stored payer. Every other inner transaction is an application call (type 6, no Amount, Receiver
# or CloseRemainderTo field); artifacts.py checks each one's exact shape and where the payment sits.
python3 "$root/contract/artifacts.py" --check >/dev/null
[[ $(grep -c 'itxn_begin' "$gate_teal") == 5 && $(grep -B1 'itxn_field TypeEnum' "$gate_teal" | grep -cE 'pushint 6$|intc.* // 6$') == 4 ]]
[[ $(grep -cE 'itxn_field (Amount|Receiver)$' "$gate_teal") == 2 ]]
if grep -qE 'itxn_field (CloseRemainderTo|AssetAmount|AssetReceiver|AssetCloseTo|RekeyTo)' "$gate_teal"; then exit 1; fi
echo "PASS (9) the gate sends ALGO only as the rent refund: of its 5 inner transactions 4 are application calls (the opcode-budget helper, the registry bind at create, the grant read and the Réti registry read) and one is cancelBooking's payment of the receipt's amount to the receipt's payer, with no close-to or rekey"
# Client runs: a real NodeUp client (updater.sh) reads this gate. Only the small validator's keys stay on the
# node; the client's clock follows the dev-mode ledger clock through a date shim (as in tests/upgrades.sh).
admin_api() {
    printf 'X-Algo-API-Token: %s\n' "$(cat "$ALGORAND_DATA/algod.admin.token")" | curl -q --noproxy '*' -fsS --header @- "$@"
}
while IFS= read -r id; do admin_api -X DELETE "http://$endpoint/v2/participation/$id" >/dev/null; done < <(
    admin_api "http://$endpoint/v2/participation" | jq -r --arg a "$parent" '.[]|select(.address!=$a)|.id')
mkdir "$lab/shim"
# shellcheck disable=SC2016 # The shim's own variables expand when it runs.
printf '#!/bin/bash\nif [[ $# == 1 && $1 == +%%s ]]; then cat %q; else exec %q "$@"; fi\n' "$lab/clock" "$(command -v date)" > "$lab/shim/date"
chmod 755 "$lab/shim/date"
tick; now > "$lab/clock"
PATH=$lab/shim:$PATH "$root/updater.sh" configure --controller goal --data-dir "$ALGORAND_DATA" --state-dir "$lab/state" --app-id "$app" \
    --creator "$parent" --genesis-hash "$(api /versions | jq -er .genesis_hash_b64)" --mirror https://fixture.invalid > "$lab/node.json"
prepare_native "$parent"
jq --arg g "$grants_hex" '.delegation_grants=[$g]' "$lab/node.json" > "$lab/node.tmp" && mv "$lab/node.tmp" "$lab/node.json"
updater() { tick; now > "$lab/clock"; client_rc=0; PATH=$lab/shim:$PATH "$root/updater.sh" "$@" > "$lab/client" 2>&1 || client_rc=$?; }
# Proceeds: the booking is accepted and the run goes on to the (unreachable) manifest mirror.
client_proceeds() {
    updater check "$lab/node.json"
    if ((client_rc != 0)) && ! grep -Fq 'Stopped: all mirrors failed verification or download' "$lab/client"; then cat "$lab/client" >&2; return 1; fi
    grep -Fq 'No currently authorized release' "$lab/client" && { cat "$lab/client" >&2; return 1; }
    for line in "$@"; do grep -Fq -- "$line" "$lab/client" || { cat "$lab/client" >&2; return 1; }; done
}
client_skips() {
    updater check "$lab/node.json"
    # shellcheck disable=SC2015
    ((client_rc == 0)) && grep -Fq 'No currently authorized release' "$lab/client" && grep -Fq -- "$1" "$lab/client" || { cat "$lab/client" >&2; return 1; }
}
# A fresh attester generation with threshold 1; releases for this platform (linux-amd64-archive, mask bit 4).
decide "$auto_abi" --arg "$roster3" --arg 1
amd64=$(word_hex 16)
CM=$(tgt CM); CD=$(tgt CD)
propose_masks=$amd64 propose_release "${U[0]}" 8.0.0 "$CM" "$CD"
vouch 0 "$CD" "$CM" 0 "$early_rent"
expiry=$(($(last_round) + 30000)) early_book "$CD" "$parent"
[[ $(permit_kind) == 01 ]]
client_proceeds 'Booking     early (1 of 1 vouches) · flags none'
echo 'PASS (client) updater.sh check accepts an early booking while its early record is open: "Booking     early (1 of 1 vouches) · flags none"'
call "${A[0]}" "$attest_abi" --arg "$CD" --arg "$CM" --arg 0 --arg 2 --arg "$report"
client_skips 'Booking skipped: the early release is closed (blocked).'
echo 'PASS (client) after a seat'"'"'s concern blocks the early record, updater.sh check refuses the same early booking: "No currently authorized release"'
approve "$CD" "$CM"
client_proceeds 'Booking     early, approved by the majority · flags none'
echo 'PASS (client) once the majority approves the same binary and manifest, the early booking is accepted again'
# A binary-only release: booking-request needs --binary-only; a kind 2 booking is accepted by check.
BM=$(tgt BM); BD=$(tgt BD)
propose_masks=$amd64 binary_only 8.1.0 "$BM" "$BD"; propose_send
approve "$BD" "$BM" 5
updater booking-request "$lab/node.json" --target "$(arg_hex "$BD")" --expiry "$(($(last_round) + 20000))" --out "$lab/binary-only.txn"
((client_rc != 0)) && grep -Fq 'Stopped: binary-only release needs --binary-only' "$lab/client" && [[ ! -e $lab/binary-only.txn ]] || { cat "$lab/client" >&2; exit 1; }
deny 'binary-only release needs acknowledgement' normal_book "$BD" "$parent" 0
expiry=$(($(last_round) + 30000)) normal_book "$BD" "$parent" 2
client_proceeds 'Booking     binary-only, acknowledged · flags critical,binary-only'
echo 'PASS (client) a binary-only release is refused without acknowledgement (booking-request without --binary-only, and mode 0 on-chain); the acknowledged booking (kind 2) is accepted by check'
# An automatic booking made by a third account (the keeper) for this node.
cancel "$parent"
pay=0
if [[ -z $(level_hex) ]]; then pay=$(level_rent 1); fi
if [[ -z $(receipt_hex) ]]; then pay=$((pay + $(native_permit_rent 1))); fi
set_level "$pay" 1 4 "$zero" "$parent"
AM=$(tgt AM); AD=$(tgt AD)
propose_flags=1 propose_masks=$amd64 propose_release "${U[0]}" 8.2.0 "$AM" "$AD"
approve "$AD" "$AM" 1
auto_book "$AD" "$parent"
[[ $(permit_kind) == 03 ]]
client_proceeds 'Booking     automatic · flags critical' 'Automatic upgrades: critical'
echo 'PASS (client) updater.sh check accepts an automatic booking made by a third account (the keeper): "Booking     automatic · flags critical", "Automatic upgrades: critical"'
# releases lists this platform's proposals: approved, early, blocked and binary-only rows.
OM=$(tgt OM); OD=$(tgt OD); XM=$(tgt XM); XD=$(tgt XD)
propose_masks=$amd64 propose_release "${U[0]}" 8.3.0 "$OM" "$OD"
vouch 0 "$OD" "$OM" 0 "$early_rent"
propose_masks=$amd64 propose_release "${U[0]}" 8.3.1 "$XM" "$XD"
vouch 0 "$XD" "$XM" 0 "$early_rent"
call "${A[0]}" "$attest_abi" --arg "$XD" --arg "$XM" --arg 0 --arg 2 --arg "$report"
updater releases "$lab/node.json"
((client_rc == 0)) || { cat "$lab/client" >&2; exit 1; }
row() { grep -A1 -E "^$1  $(arg_hex "$2")  flags $3  $4  " "$lab/client" | tail -1 | grep -Fq -- "${5:-}" || { cat "$lab/client" >&2; return 1; }; }
grep -Eq '^Releases for linux-amd64-archive at round [0-9]+ \(installed ' "$lab/client"
row 8.0.0 "$CD" none approved "--target $(arg_hex "$CD") --expiry"
row 8.1.0 "$BD" critical,binary-only approved '--binary-only'
row 8.2.0 "$AD" critical approved
row 8.3.0 "$OD" none 'early 1 of 1' "--early --manifest $(arg_hex "$OM")"
row 8.3.1 "$XD" none blocked
# The keeper's booking of 8.2.0 is this level record's last automatic booking.
grep -E "^8.2.0  $(arg_hex "$AD")  " "$lab/client" | grep -Fq 'automatic booked'
grep -E "^8.1.0  $(arg_hex "$BD")  " "$lab/client" | grep -Fq 'binary-only verifiable yes'
updater releases "$lab/node.json" --json
jq -se '.[0]|length>=5 and (map(.state)|index("blocked")) and (map(.state)|index("early 1 of 1")) and any(.[]; .flags==5 and .state=="approved" and .binary_only_verifiable=="yes")' "$lab/client" >/dev/null || { cat "$lab/client" >&2; exit 1; }
echo 'PASS (client) updater.sh releases lists approved, early (1 of 1), blocked and binary-only rows for this platform with their booking-request lines; --json gives the same rows'
# (7.11, client) set-level while the gate is paused: updater.sh writes the group, the delegate signs it off the
# node and the gate takes it.
call "${A[0]}" 'pause()void'
updater set-level "$lab/node.json" --level all --out "$lab/paused-level.txn"
((client_rc == 0)) || { cat "$lab/client" >&2; exit 1; }
goal clerk sign -i "$lab/paused-level.txn" -o "$lab/paused-level.stxn" >/dev/null
goal clerk rawsend -f "$lab/paused-level.stxn" > "$lab/out" 2>&1 || { cat "$lab/out"; exit 1; }
prepare_native "$parent"
[[ $(level_hex | cut -c1-2) == 03 && $(($(state_field Y3ljbGU= uint) % 2)) == 1 ]]
decide 'resume(uint64)void'
echo 'PASS (7.11, client) updater.sh set-level --level all while the gate is paused: the signed group is accepted and the level record reads 3'
echo "Attack rows stopped on-chain here: A1, A2, A3, A4, A5, A8, A9, A10, A16 (and A11, A13, A14 in step 1); client-side or pipeline rows: A12, A15, A17, A18, A19, A20; A6, A7 and A21 were dropped with the deposit refunds (section 9.1)"

# Governance events on a fresh gate with the short deployment wait. A0 votes via
# the ABI, then A1 passes minimal big-endian integers directly to the AVM. The
# deciding vote must count with A0's and its event must match the ARC-56 widths.
delegation=$(private_registry "$parent")
app=$(create_gate 4 17 "$delegation" 900 | awk '/Created app with app index/{print $NF}')
app_address=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
goal clerk send -f "$parent" -t "$app_address" -a 5000000 >/dev/null
short_vote() {
    local sig=$1 name=$2 seq value encoded hex event expected
    local abi=() raw=()
    shift 2
    seq=$(sequence)
    expected=''
    for value in "$seq" "$@"; do
        abi+=(--arg "$value")
        if [[ $value == \"* ]]; then
            encoded=$(plain_b64 "$value")
            expected+=$(arg_hex "$value")
        else
            printf -v hex '%x' "$value"
            if ((${#hex} % 2)); then hex=0$hex; fi
            encoded=$(unhex "$hex" | openssl base64 -A)
            expected+=$(word_hex "$value")
        fi
        raw+=(--app-arg "b64:$encoded")
    done
    case $name in
        Abstained|VoteWithdrawn) expected+=$(word_hex 1);; # seat of A1
        *) call "${A[0]}" "$sig" "${abi[@]}";;
    esac
    method_refs "${A[1]}" "$sig" "${abi[@]}"
    goal app call --app-id "$app" --from "${A[1]}" --fee 20000 "${refs[@]}" \
        --app-arg "b64:$(selector_b64 "$sig")" "${raw[@]}" > "$lab/out"
    confirm "$lab/out"
    event=$(jq -er --arg method "${sig%%(*}" --arg name "$name" '
        .methods[] | select(.name==$method) | .events[] | select(.name==$name) |
        .name+"("+([.args[].type]|join(","))+")"' "$root/contract/Updater.arc56.json")
    [[ $(event_hex "$event") == "$expected" ]] || { echo "Wrong payload for $event" >&2; exit 1; }
}
short_vote 'abstain(uint64)void' Abstained
short_vote 'withdrawVote(uint64)void' VoteWithdrawn
short_vote 'setPolicy(uint64,uint64,uint64,uint64,uint64,uint64)void' PolicyChanged 15 20 10000 500 1300
target=$(tgt policy-target); manifest=$(tgt policy-manifest)
propose_release "${A[0]}" 9.1.1 "$manifest" "$target"
approve "$target" "$manifest"
# Governance invalidates old permits without enumerating validator boxes.
# A delegate can still return a future reservation while the gate is paused.
escrow=$app_address
consent=$(consent_arg)
approval=$(approval_arg "$(plain_b64 "$target")")
targ=$target book_mode=0 book_members "$(( ($(now) / 3600 + 2) * 3600 ))" "$V1"
calendar_hex() { box_hex "$(printf calendar | openssl base64 -A)"; }
old_permit=$(permit_hex); old_receipt=$(receipt_hex); charged=$(calendar_hex)
[[ -n $old_permit && -n $old_receipt && -n $charged ]]
unchanged_reservation() {
    [[ $(permit_hex) == "$old_permit" && $(receipt_hex) == "$old_receipt" && $(calendar_hex) == "$charged" ]]
}
approve "$target" "$manifest"
[[ $(approval_arg "$(plain_b64 "$target")") != "$approval" ]]
unchanged_reservation
short_vote "$remove_abi" ReleaseRemoved "$target"
[[ -z $(release_hex "$target") ]]
unchanged_reservation
call "${A[0]}" 'pause()void'
unchanged_reservation
cancel "$V1"
after_cancel=$(calendar_hex)
[[ -z $(permit_hex) && -z $(receipt_hex) && -n $after_cancel && $after_cancel != "$charged" ]]
echo "PASS reapproval, removal and pause preserve a future reservation until the delegate cancels it"
up='approveUpgrade(uint64,uint64,byte[32],byte[32],byte[32],uint8,uint8,uint8,uint8)void'
for kind in 0 1; do
    deny 'invalid upgrade sizes' call "${A[0]}" "$up" --arg "$(sequence)" --arg "$kind" \
        --arg "$zero" --arg "$zero" --arg "$zero" --arg 8 --arg 17 --arg 44 --arg 3
    decide "$up" --arg "$kind" --arg "$zero" --arg "$zero" --arg "$zero" --arg 7 --arg 17 --arg 44 --arg 3
done
short_vote 'cancelUpgrade(uint64,uint64)void' UpgradeCancelled 1
short_vote 'enableUpgradeDelay(uint64)void' UpgradeDelayEnabled
echo "PASS all eight governance events use canonical ARC-56 fields for short integers, and upgrade votes accept seven extra pages (AVM 13) and refuse eight"

# The 2026-12-11 audits (audits/dev/20261211, B095): the auditors' private-ledger
# proofs of concept (mythos52 Appendix B: P1-P4, Q1) on a fresh gate, each now refused
# or harmless. Validator (0.5%, parent) is a small validator, V1 and V2 hold 6% each.
delegation=$(private_registry "$parent")
app=$(create_gate 4 17 "$delegation" 900 | awk '/Created app with app index/{print $NF}')
app_address=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
escrow=$app_address
goal clerk send -f "$parent" -t "$app_address" -a 5000000 >/dev/null
consent=$(consent_arg)
row_word() { local c o; c=$(calendar_hex); o=$(( ($1 % 25) * 256 )); if [[ -n $c && $((16#${c:o:16})) == "$1" ]]; then echo $((16#${c:o+$2:16})); else echo 0; fi; }
row_small() { row_word "$1" 224; }
row_total() { row_word "$1" 16; }
T=$(tgt PocT); MT=$(tgt PocM)
propose_release "${A[0]}" 9.0.0 "$MT" "$T"; approve "$T" "$MT" 0
poc_approval=$(approval_arg "$(plain_b64 "$T")")
bookit() { local req=$1; shift; book_mode=0 targ=$T approval=$poc_approval expiry=$(($(last_round) + 20000)) book_members "$req" "$@"; }
h=$(( $(now) / 3600 + 1 )); at $((h * 3600 + 5))
# mythos H1 / astra M2 and mythos M1 / astra M1 (P1): a key with no online stake gets an
# immediate window and takes no priority start, however often it books. A small validator's
# priority booking takes one start; its repeat in the same hour is refused.
S1=$(member)
for n in 1 2 3 4 5; do bookit 1 "$S1" >/dev/null; done
[[ $(row_small "$h") == 0 ]]
bookit 1 "$parent" >/dev/null
[[ $(row_small "$h") == 1 ]]
deny 'member already charged this hour' bookit 1 "$parent"
[[ $(row_small "$h") == 1 ]]
echo "PASS audit 2026-12-11 H1/M2 + M1 (P1): five priority bookings of a zero-stake key take no start; a small validator's priority takes one start and its repeat in the hour is refused"
# mythos H1 / astra M2 (P2): keys with no online stake cannot reserve a start of the small
# calendar, at a requested hour or at the first free one, and the hour stays open.
H2=$(( $(now) / 3600 + 3 ))
for n in 1 2; do s=$(member); deny 'below scheduling floor' bookit $((H2 * 3600)) "$s"; done
for n in 1 2 3; do s=$(member); bookit 0 "$s" >/dev/null; done
for hour in $(seq "$((h + 1))" "$((h + 24))"); do [[ $(row_small "$hour") == 0 ]]; done
bookit $((H2 * 3600)) "$parent" >/dev/null
[[ $(row_small "$H2") == 1 ]]
echo "PASS audit 2026-12-11 H1/M2 (P2): zero-stake keys are refused an hour ('below scheduling floor'), first-free bookings of zero-stake keys take no start in any hour, and the small validator books the hour"
# mythos M2 / astra M5 (P3): another member list that contains V1 cannot reserve V1's stake
# again while V1's reservation is in the future, so V2 still finds room in the next hours.
H3=$(( $(now) / 3600 + 5 ))
bookit $((H3 * 3600)) "$V1" >/dev/null
(( $(row_total "$H3") > 60000 ))
for k in 1 2 3; do x=$(member); deny 'member already booked' bookit $(((H3 + k) * 3600)) "$V1" "$x"; done
deny 'requested hour full' bookit $((H3 * 3600)) "$V2"
bookit $(((H3 + 1) * 3600)) "$V2" >/dev/null
(( $(row_total "$((H3 + 1))") > 60000 && $(row_total "$((H3 + 2))") == 0 && $(row_total "$((H3 + 3))") == 0 ))
echo "PASS audit 2026-12-11 M2/M5 (P3): {V1, x} lists are refused while V1 holds a future start ('member already booked'); V2 (6%) books the next hour"
# mythos L3 / astra L2 (P4): a digest listed twice is refused at proposal time.
Dd=$(tgt PocDup); Md=$(tgt PocMdup)
propose_masks="$(word_hex 1)$(word_hex 2)" propose_denied 'duplicate digest' "${A[0]}" 9.1.0 "$Md" "$(digests_b64 "$Dd" "$Dd")"
[[ -z $(proposal_hex "$Md") ]]
echo "PASS audit 2026-12-11 L2/L3 (P4): a proposal with one digest twice (masks 1 and 2) is refused ('duplicate digest')"
# astra M4: two public builds of one version cannot replace each other's automatic booking.
# mythos L5 / astra M3 (Q1): a platform edit releases the automatic booking of the old platform.
X=$(tgt PlatT); MX=$(tgt PlatM); X2=$(tgt PlatT2); MX2=$(tgt PlatM2)
propose_masks=$(word_hex 1) propose_release "${A[0]}" 9.2.0 "$MX" "$X"; approve "$X" "$MX" 0
propose_masks=$(word_hex 1) propose_release "${A[0]}" 9.2.0 "$MX2" "$X2"; approve "$X2" "$MX2" 0
W=$(member)
set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 3 0 "$none" "$W"
auto_book "$X" "$W"
[[ $(permit_kind) == 03 && $(permit_hex | cut -c1-64) == "$(arg_hex "$X")" ]]
deny 'already booked or older' auto_book "$X2" "$W"
[[ $(permit_hex | cut -c1-64) == "$(arg_hex "$X")" ]]
echo "PASS audit 2026-12-11 M4: a second public build of the same version cannot replace the automatic booking ('already booked or older')"
set_level 0 3 1 "$none" "$W"
[[ -z $(permit_hex) ]]
deny 'release is for another platform' auto_book "$X" "$W"
echo "PASS audit 2026-12-11 M3/L5 (Q1): a platform-only setLevel removes the platform-0 automatic booking, and the same booking is then refused"
# astra L1 / mythos L6: an approved, overstated version (9.10.0 for 9.3.0) that was booked
# automatically blocks the corrected lower version until the delegate resets the level record.
Xhi=$(tgt OverT); MXhi=$(tgt OverM); Xok=$(tgt FixT); MXok=$(tgt FixM)
propose_masks=$(word_hex 1) propose_release "${A[0]}" 9.10.0 "$MXhi" "$Xhi"; approve "$Xhi" "$MXhi" 0
W2=$(member)
set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 3 0 "$none" "$W2"
auto_book "$Xhi" "$W2"
[[ $(permit_hex | cut -c1-64) == "$(arg_hex "$Xhi")" ]]
decide "$remove_abi" --arg "$Xhi"
propose_masks=$(word_hex 1) propose_release "${A[0]}" 9.3.0 "$MXok" "$Xok"; approve "$Xok" "$MXok" 0
deny 'already booked or older' auto_book "$Xok" "$W2"
set_level 0 0 0 "$none" "$W2"
[[ -z $(level_hex) ]]
set_level "$(level_rent 1)" 3 0 "$none" "$W2"
auto_book "$Xok" "$W2"
[[ $(permit_kind) == 03 && $(permit_hex | cut -c1-64) == "$(arg_hex "$Xok")" ]]
echo "PASS audit 2026-12-11 L1/L6: after an overstated version was booked automatically, the corrected lower version is refused ('already booked or older') until the delegate resets the level record (level 0, then the level again)"
echo "Release tier tests passed in $((SECONDS - started)) s"
