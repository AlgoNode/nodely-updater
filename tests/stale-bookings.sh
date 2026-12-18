#!/bin/bash
# Stale bookings and the minimum booking lifetime on a disposable dev-mode network (B070).
# Anyone can cancel a booking the node can no longer install: its release was removed or
# reapproved, the gate was paused after it, or (manual bookings) its window ended. A live
# booking stays protected. A manual booking must not expire before its window ends. A cancel
# returns the permit and receipt rent to the account that paid it. One vote sets the policy.
# NODEUP_GATE_APPROVAL=<approval.teal> runs the same cases against another gate program
# (TEST_RECEIPT_BYTES=16 for a format 3 program, whose receipts hold no payer);
# every case runs and reports PASS or FAIL, and the suite fails when any case fails.
set -Eeuo pipefail
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
gate_teal=${NODEUP_GATE_APPROVAL:-$root/contract/approval.teal}
lab=$(mktemp -d)
net=$lab/network
export ALGORAND_DATA=$net/Node
trap 'goal network stop -r "$net" >/dev/null 2>&1 || :; rm -rf "$lab"' EXIT
mkdir "$lab/bin"
for tool in algod goal kmd algocfg algokey; do cp "$(command -v "$tool")" "$lab/bin/$tool"; done
export PATH=$lab/bin:$PATH
# Genesis stake is a percentage of 10 billion ALGO: Small is below the 30,000 ALGO scheduling floor.
cat > "$lab/template" <<'JSON'
{"Genesis":{"LastPartKeyRound":1000,"RewardsPoolBalance":100000,"Wallets":[{"Name":"Admin","Stake":2,"Online":true},{"Name":"Large","Stake":6,"Online":true},{"Name":"Medium","Stake":5,"Online":true},{"Name":"Four","Stake":4,"Online":true},{"Name":"Three","Stake":3,"Online":true},{"Name":"Two","Stake":2,"Online":true},{"Name":"Small","Stake":0.0001,"Online":true},{"Name":"Rest","Stake":77.9999,"Online":true}]},"Nodes":[{"Name":"Node","Wallets":[{"Name":"Admin"},{"Name":"Large"},{"Name":"Medium"},{"Name":"Four"},{"Name":"Three"},{"Name":"Two"},{"Name":"Small"},{"Name":"Rest"}]}]}
JSON
goal network create --devMode -r "$net" -n stale -t "$lab/template" >/dev/null
algocfg set -d "$ALGORAND_DATA" -p EndpointAddress -v '127.0.0.1:0'
algocfg set -d "$ALGORAND_DATA" -p DeadlockDetectionThreshold -v 180
goal network start -r "$net" >/dev/null
endpoint=$(cat "$ALGORAND_DATA/algod.net")
[[ $endpoint =~ ^127\.0\.0\.1:[0-9]+$ ]]
api() { curl -q --noproxy '*' -fsS -H "X-Algo-API-Token: $(cat "$ALGORAND_DATA/algod.token")" "http://$endpoint$1"; }
addr() { jq -er --arg n "$1" '.alloc[]|select(.comment==$n)|.addr' "$ALGORAND_DATA/genesis.json"; }
admin=$(addr Admin); large=$(addr Large); medium=$(addr Medium); four=$(addr Four); three=$(addr Three); two=$(addr Two)
small=$(addr Small); rest=$(addr Rest)
source "$root/tests/governance.sh"
source "$root/tests/private-grants.sh"
delegation=$(private_registry "$admin")
roster=$(jq -cn --args '$ARGS.positional' "$admin" "$rest" "$two")
printf '#pragma version 11\nint 1\n' > "$lab/reti-clear.teal"
registry=$(goal app create --creator "$admin" --approval-prog "$root/tests/fixtures/booking-registry.teal" --clear-prog "$lab/reti-clear.teal" \
    --global-byteslices 1 --global-ints 0 --local-ints 0 --local-byteslices 0 | awk '/Created app with app index/{print $NF}')
pool=$(goal app info --app-id "$registry" | awk '/Application account:/{print $NF}')
goal clerk send -f "$admin" -t "$pool" -a 2000000 >/dev/null
vbox=b64:dgAAAAAAAAAB
goal app call --from "$admin" --app-id "$registry" --app-arg str:set --app-arg "addr:$admin" --app-arg "addr:$medium" --app-arg "int:$registry" --box "$vbox" >/dev/null
# The guardian is the Admin seat.
app=$(goal app method --create --from "$admin" --method 'create(address[],address,uint64,uint64,uint64)void' \
    --arg "$roster" --arg "\"$admin\"" --arg "$registry" --arg "$delegation" --arg 259200 --foreign-app "$delegation" --approval-prog "$gate_teal" \
    --clear-prog "$root/contract/clear.teal" --extra-pages 4 --box str:install.sh --global-byteslices 44 --global-ints 17 --local-ints 0 --local-byteslices 0 \
    --fee 20000 | awk '/Created app with app index/{print $NF}')
app_state() { api "/v2/applications/$app"; }
escrow=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
goal clerk send -f "$admin" -t "$escrow" -a 8000000 >/dev/null
delegate=$(goal account new | awk '{print $NF}')
# A third party: no seat, no member, no grant.
anyone=$(goal account new | awk '{print $NF}')
for account in "$delegate" "$anyone"; do goal clerk send -f "$admin" -t "$account" -a 100000000 >/dev/null; done
digest() { printf '%s' "$1" | openssl dgst -sha256 -binary | openssl base64 -A; }
r1=$(digest 'stale release one'); r2=$(digest 'stale release two')
call() { local sender=$1 sig=$2; shift 2; method_refs "$sender" "$sig" "$@"; goal app method --from "$sender" --app-id "$app" --method "$sig" --fee 100000 "${refs[@]}" "$@" > "$lab/result"; }
propose_release "$admin" 5.1.1 "\"$r1\"" "\"$r1\"" "\"$r2\""
approve() { local seq; seq=$(sequence); for a in "$admin" "$rest"; do call "$a" "$approve_abi" --arg "$seq" --arg "\"$1\"" --arg "\"$r1\"" --arg 0; done; }
approve "$r1"; approve "$r2"
consent=$(consent_arg)
deny() {
    local reason=$1; shift
    if "$@" > "$lab/deny" 2>&1; then echo "Unexpected acceptance: $*" >&2; return 1; fi
    python3 "$root/tests/avm-refusal.py" "$lab/deny" "$reason" "$app=$gate_teal" "$delegation=$root/contract/delegation/approval.teal"
}
last_round() { api /v2/status | jq -er '."last-round"'; }
timestamp() { api "/v2/blocks/$(last_round)?header-only=true&format=json" | jq -er .block.ts; }
set_offset() {
    curl -q --noproxy '*' -fsS -X POST -H "X-Algo-API-Token: $(cat "$ALGORAND_DATA/algod.admin.token")" "http://$endpoint/v2/devmode/blocks/offset/$1" >/dev/null
}
advance_to() { set_offset "$(($1 - $(timestamp)))"; goal clerk send -f "$admin" -t "$admin" -a 0 >/dev/null; set_offset 1; }
box_b64() { api "/v2/applications/$app/box?name=b64:$(printf '%s' "$1" | jq -sRr @uri)" 2>/dev/null | jq -r '.value // empty'; }
# The permit key n||sha256(sorted members) as hex.
node_hex() { local members; members=$(printf '%s\n' "$@" | address_hex | LC_ALL=C sort | tr -d '\n'); echo "6e$(unhex "$members" | delegation_digest)"; }
node_b64() { unhex "$(node_hex "$@")" | openssl base64 -A; }
# A booking of the release in $target for these members, with expiry round $expiry (default: 30000 ahead).
book_target() {
    local requested=$1; shift
    targ="\"$target\""; approval=$(approval_arg "$target")
    expiry=${expiry:-$(($(last_round) + 45000))} book_members "$requested" "$@"
}
# start end weight of a native permit.
permit() {
    local value; value=$(box_b64 "$(node_b64 "$@")")
    [[ -n $value ]] || return 1
    python3 -c 'import base64,struct,sys; print(*struct.unpack(">QQQ",base64.b64decode(sys.argv[1])[145:169]))' "$value"
}
# The stake-weighted total charged in the calendar hour of a start.
hour_total() {
    api "/v2/applications/$app/box?name=str:calendar" | jq -er .value |
        python3 -c 'import base64,struct,sys; t=base64.b64decode(input()); h=int(sys.argv[1])//3600; o=h%25*128
print(struct.unpack(">Q",t[o+8:o+16])[0] if struct.unpack(">Q",t[o:o+8])[0]==h else 0)' "$1"
}
receipt() { box_b64 "$(unhex "62$(node_hex "$@")" | openssl base64 -A)"; }
balance() { api "/v2/accounts/$1?exclude=all" | jq -er '.amount - .rewards'; }
# The gate's balance above its minimum balance.
surplus() { api "/v2/accounts/$escrow?exclude=all" | jq -er '.amount - ."min-balance"'; }
# A cancel by the third party with no grants: allowed only for a stale booking.
third_cancel() {
    prepare_native "$@" || return 1
    mapfile -t -O "${#refs[@]}" refs < <(cancel_refs "$node_key")
    unique_refs refs
    goal app method --from "$anyone" --app-id "$app" --method 'cancel(byte[],byte[])void' \
        --arg "$(json_bytes "$members_hex")" --arg '""' "${refs[@]}" --fee 100000 > "$lab/result"
}
# After a stale cancel: the permit and receipt are gone, the payer (the delegate, balance paid_before before the
# cancel) got the permit and receipt rent back, and the hour lost the charge (or kept it once started).
cleared() {
    local start=$1 weight=$2 before=$3 freed=$4; shift 4
    if permit "$@" >/dev/null; then return 1; fi
    [[ -z $(receipt "$@") ]]
    (( $(balance "$delegate") == paid_before + $(native_box_rent $#) ))
    if ((freed)); then [[ $(hour_total "$start") == $((before - weight)) ]]; else [[ $(hour_total "$start") == "$before" ]]; fi
    assert_event_last 'GateCancelled(address)' "$(address_hex <<< "$anyone")"
}
# The fields of an event in the confirmed application call of the last goal output.
assert_event_last() {
    local id
    id=$(grep -oE 'Transaction [A-Z2-7]{52} committed' "$lab/result" | tail -1 | cut -d' ' -f2)
    api "/v2/transactions/pending/$id" > "$lab/confirmed.json"
    [[ $(event_hex "$1") == "$2" ]]
}
hour=$(( ($(timestamp) / 3600 + 2) * 3600 ))
failed=0
# STALE_CASE=<function> runs only that case.
run_case() {
    local name=$1; shift
    [[ -z ${STALE_CASE:-} || $1 == "$STALE_CASE" ]] || return 0
    set +e
    ( set -Eeuo pipefail; "$@" ) > "$lab/case.log" 2>&1
    local rc=$?
    set -e
    if ((rc == 0)); then echo "PASS $name"; else echo "FAIL $name"; sed 's/^/    /' "$lab/case.log" | tail -5; failed=$((failed + 1)); fi
}

# A manual booking below the scheduling floor starts now and ends 300 s later: 150 rounds at 2 s per round.
lifetime_small() {
    target=$r1
    expiry=$(($(last_round) + 20)) deny 'expires before its window' book_target 0 "$small"
    expiry=$(($(last_round) + 200)) book_target 0 "$small"
    read -r start end weight <<< "$(permit "$small")"
    ((weight == 1000000 && end == start + 300))
    cancel "$small"
}
# A requested hour ends at most 3,900 s after its start: an expiry short of the window end is refused.
lifetime_weighted() {
    target=$r1
    local requested=$((hour + 3 * 3600)) now round
    now=$(timestamp); round=$(last_round)
    expiry=$((round + (requested + 300 - now) / 2 - 100)) deny 'expires before its window' book_target "$requested" "$three"
    expiry=$((round + (requested + 3600 - now) / 2 + 100)) book_target "$requested" "$three"
    read -r start end weight <<< "$(permit "$three")"
    ((start / 3600 == requested / 3600 && end == start + 300))
    cancel "$three"
}
# A live normal booking: same cycle, release still approved, window ahead.
live_refused() {
    target=$r1
    book_target "$hour" "$two"
    deny 'current booking owner required' third_cancel "$two"
    permit "$two" >/dev/null
    cancel "$two"
}
removed_release() {
    target=$r2
    book_target "$((hour + 3600))" "$large"
    read -r start _ weight <<< "$(permit "$large")"
    local before; before=$(hour_total "$start")
    deny 'current booking owner required' third_cancel "$large"
    local seq; seq=$(sequence)
    for a in "$admin" "$rest"; do call "$a" "$remove_abi" --arg "$seq" --arg "\"$r2\""; done
    paid_before=$(balance "$delegate")
    third_cancel "$large"
    cleared "$start" "$weight" "$before" 1 "$large"
}
reapproved_release() {
    target=$r1
    book_target "$((hour + 2 * 3600))" "$medium"
    read -r start _ weight <<< "$(permit "$medium")"
    local before; before=$(hour_total "$start")
    deny 'current booking owner required' third_cancel "$medium"
    approve "$r1"
    paid_before=$(balance "$delegate")
    third_cancel "$medium"
    cleared "$start" "$weight" "$before" 1 "$medium"
}
window_ended() {
    target=$r1
    book_target 0 "$four"
    read -r start end weight <<< "$(permit "$four")"
    local before; before=$(hour_total "$start")
    deny 'current booking owner required' third_cancel "$four"
    advance_to "$((end + 1))"
    paid_before=$(balance "$delegate")
    third_cancel "$four"
    # An opened window keeps its charge.
    cleared "$start" "$weight" "$before" 0 "$four"
}
# Approvals of new digests fill the 64-entry release table (r1 and any earlier case's releases already hold
# entries). The first vote for a new digest is then refused, and so is the deciding one; a reapproval needs
# no new entry.
table_full() {
    local k i seq manifest digests=() fill=()
    for ((i = 0; i < 64; i++)); do fill+=("\"$(digest "fill $i")\""); done
    for ((k = 0; k < 8; k++)); do
        manifest=\"$(digest "fill batch $k")\"
        propose_release "$admin" "6.0.$k" "$manifest" "${fill[@]:k*8:8}"
    done
    for ((i = 0; $(state_field cmVsZWFzZXM= uint) < 64; i++)); do
        manifest=\"$(digest "fill batch $((i / 8))")\"; seq=$(sequence)
        for a in "$admin" "$rest"; do call "$a" "$approve_abi" --arg "$seq" --arg "${fill[i]}" --arg "$manifest" --arg 0; done
    done
    (( i < 64 ))
    manifest=\"$(digest "fill batch $((i / 8))")\"; seq=$(sequence)
    deny 'release table full' call "$admin" "$approve_abi" --arg "$seq" --arg "${fill[i]}" --arg "$manifest" --arg 0
    deny 'release table full' call "$rest" "$approve_abi" --arg "$seq" --arg "${fill[i]}" --arg "$manifest" --arg 0
    [[ $(state_field cmVsZWFzZXM= uint) == 64 && $(sequence) == "$seq" ]]
    for a in "$admin" "$rest"; do call "$a" "$approve_abi" --arg "$seq" --arg "\"$r1\"" --arg "\"$r1\"" --arg 0; done
    [[ $(sequence) == "$((seq + 1))" && $(state_field cmVsZWFzZXM= uint) == 64 ]]
}
# The delegate pays a booking; a second delegate replaces it without paying; the second delegate's cancel
# returns the permit and receipt rent to the first delegate, the payer, and the gate stays above its minimum.
refund_to_payer() {
    target=$r1
    local payer=$delegate second surplus0 payer_before second_before
    second=$(goal account new | awk '{print $NF}')
    goal clerk send -f "$admin" -t "$second" -a 100000000 >/dev/null
    surplus0=$(surplus)
    book_target "$((hour + 5 * 3600))" "$three"
    delegate=$second no_deposit=1 book_target "$((hour + 6 * 3600))" "$three"
    [[ $(box_b64 "$(node_b64 "$three")" | openssl base64 -A -d | od -An -v -tx1 -j 169 -N 32 | tr -d ' \n') == "$(address_hex <<< "$second")" ]]
    payer_before=$(balance "$payer"); second_before=$(balance "$second")
    delegate=$second cancel "$three"
    [[ -z $(receipt "$three") ]]
    (( $(balance "$payer") == payer_before + $(native_box_rent 1) ))
    (( $(balance "$second") == second_before - 100000 ))
    (( $(surplus) >= surplus0 ))
}
# One vote of the majority sets the whole policy: hourly limits, small stake threshold, growth reserve and hold length.
policy_vote() {
    local seq; seq=$(sequence)
    local abi='setPolicy(uint64,uint64,uint64,uint64,uint64,uint64)void' a
    deny 'invalid hold length' call "$admin" "$abi" --arg "$seq" --arg 14 --arg 19 --arg 9000 --arg 400 --arg 1299
    for a in "$admin" "$rest"; do call "$a" "$abi" --arg "$seq" --arg 14 --arg 19 --arg 9000 --arg 400 --arg 2000; done
    assert_event_last 'PolicyChanged(uint64,uint64,uint64,uint64,uint64,uint64)' "$(word_hex "$seq")$(word_hex 14)$(word_hex 19)$(word_hex 9000)$(word_hex 400)$(word_hex 2000)"
    [[ $(state_field b3JkaW5hcnk= uint) == 14 && $(state_field aG91ckxpbWl0 uint) == 19 && $(state_field dGhyZXNob2xk uint) == 9000 ]]
    [[ $(state_field Z3Jvd3RoQnBz uint) == 400 && $(state_field aG9sZFJvdW5kcw== uint) == 2000 && $(sequence) == "$((seq + 1))" ]]
}
# Decode a pinned fixture program (tests/fixtures/formatN-approval.json) to $lab/formatN.teal.
fixture_teal() {
    local fixture=$root/tests/fixtures/$1-approval.json
    jq -er '."approval-program"' "$fixture" | openssl base64 -A -d > "$lab/$1.bin"
    [[ $(openssl dgst -sha256 -r < "$lab/$1.bin" | cut -c1-64) == "$(jq -er .sha256 "$fixture")" ]]
    goal clerk compile -D "$lab/$1.bin" -o "$lab/$1.teal" >/dev/null
}
# gate_upgrade <approval.teal> <pages> <uints> <slices> <format>: a majority approves, the wait passes and
# a third party runs upgrade() (with non-zero sizes it carries the new minimum balance).
gate_upgrade() {
    local seq sizes=()
    seq=$(sequence)
    for a in "$admin" "$rest"; do
        call "$a" 'approveUpgrade(uint64,uint64,byte[32],byte[32],byte[32],uint8,uint8,uint8,uint8)void' --arg "$seq" --arg 0 \
            --arg "$("$root/contract/program-hash.sh" "$1" | sed -n 2p | jq -R .)" \
            --arg "$("$root/contract/program-hash.sh" "$root/contract/clear.teal" | sed -n 2p | jq -R .)" \
            --arg "$(printf 'source commit' | openssl dgst -sha256 -binary | openssl base64 -A | jq -Rs .)" --arg "$2" --arg "$3" --arg "$4" --arg "$5"
    done
    advance_to $(($(timestamp) + 901))
    if (($2 != 0)); then sizes=(--extra-pages "$2" --global-ints "$3" --global-byteslices "$4"); fi
    goal app method --app-id "$app" --from "$anyone" --method 'upgrade()void' --on-completion UpdateApplication \
        --approval-prog "$1" --clear-prog "$root/contract/clear.teal" "${sizes[@]}" --box str:install.sh --fee 2000 >/dev/null
    [[ $(state_field Zm9ybWF0 uint) == "$5" ]]
}
# A gate upgraded from format 3 keeps 16-byte receipts (no payer, no rent). Format 3 approves at most 3 extra
# pages, so the gate takes two upgrades: format 4 (tests/fixtures/format4-approval.json, which approves up to 7)
# at 3 pages, then this program at 4. Its cancel deletes such a receipt with a 0 payment to the caller, and the
# next booking pays the format 4 deposit.
format3_receipt() {
    local seq
    fixture_teal format3
    fixture_teal format4
    # A second gate, with its own registry (a registry binds one gate) and a 15-minute upgrade wait.
    delegation=$(private_registry "$admin")
    app=$(goal app method --create --from "$admin" --method 'create(address[],address,uint64,uint64,uint64)void' \
        --arg "$roster" --arg "\"$admin\"" --arg "$registry" --arg "$delegation" --arg 900 --foreign-app "$delegation" \
        --approval-prog "$lab/format3.teal" --clear-prog "$root/contract/clear.teal" --extra-pages 3 --global-byteslices 44 \
        --global-ints 17 --local-ints 0 --local-byteslices 0 --fee 20000 | awk '/Created app with app index/{print $NF}')
    escrow=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
    goal clerk send -f "$admin" -t "$escrow" -a 8000000 >/dev/null
    [[ $(state_field Zm9ybWF0 uint) == 3 ]]
    consent=$(consent_arg)
    propose_release "$admin" 5.1.1 "\"$r1\"" "\"$r1\""
    approve "$r1"
    target=$r1
    receipt_bytes=16 book_target 0 "$four"
    (( $(receipt "$four" | openssl base64 -A -d | wc -c) == 16 ))
    seq=$(sequence)
    gate_teal=$lab/format3.teal deny 'ops:pushint 3;<=' call "$admin" 'approveUpgrade(uint64,uint64,byte[32],byte[32],byte[32],uint8,uint8,uint8,uint8)void' \
        --arg "$seq" --arg 0 --arg "$(printf x | openssl dgst -sha256 -binary | openssl base64 -A | jq -Rs .)" \
        --arg "$(printf x | openssl dgst -sha256 -binary | openssl base64 -A | jq -Rs .)" \
        --arg "$(printf x | openssl dgst -sha256 -binary | openssl base64 -A | jq -Rs .)" --arg 4 --arg 17 --arg 44 --arg 5
    gate_upgrade "$lab/format4.teal" 0 0 0 4
    gate_upgrade "$gate_teal" 4 17 44 5
    api "/v2/applications/$app" | jq -e '.params."extra-program-pages" == 4' >/dev/null
    before=$(balance "$delegate")
    cancel "$four"
    [[ -z $(receipt "$four") ]]
    (( $(balance "$delegate") == before - 100000 ))
    before=$(balance "$delegate")
    book_target 0 "$four"
    (( $(balance "$delegate") == before - 100000 - 1000 - $(native_permit_rent 1) ))
    [[ $(receipt "$four" | openssl base64 -A -d | od -An -v -tx1 -j 16 -N 32 | tr -d ' \n') == "$(address_hex <<< "$delegate")" ]]
}
# Réti node 1 of validator 1, booked by its owner's delegate.
rkey=$(printf 'r\0\0\0\0\0\0\0\1\0\0\0\0\0\0\0\1' | openssl base64 -A)
bkey=$({ printf b; printf '%s' "$rkey" | openssl base64 -A -d; } | openssl base64 -A)
slots=$(python3 -c 'import struct,base64,sys; print(base64.b64encode(struct.pack(">QQQ",int(sys.argv[1]),0,0)).decode())' "$registry")
reti_refs() {
    res=(--access --foreign-app "$registry" --foreign-app "$delegation" --box "$delegation,addr:$reti_grant" --box "$registry,$vbox"
        --box "b64:$rkey" --box "b64:$bkey" --box "b64:$(prefixed_box m "$rkey")" --box "b64:$(release_box "$target")" --app-account "$pool" --box str:calendar)
}
reti_book() {
    reti_refs
    goal app method --app-id "$app" --from "$delegate" --method 'bookReti(byte[32],byte[32],byte[32],uint64,uint64,uint64,byte[24],byte[32],uint64,uint8)void' \
        --arg "\"$target\"" --arg "$(approval_arg "$target")" --arg "$(consent_arg)" --arg "$(($(last_round) + 45000))" --arg 1 --arg 1 --arg "\"$slots\"" \
        --arg "$(json_bytes "$(delegation_key "$reti_grant")")" --arg "$1" --arg 0 "${res[@]}" --fee 100000 --out "$lab/book" || return 1
    send_booking "$delegate" "$reti_permit_rent"
}
reti_third_cancel() {
    reti_refs
    mapfile -t -O "${#res[@]}" res < <(cancel_refs "72$(word_hex 1)$(word_hex 1)" no-release)
    unique_refs res
    goal app method --from "$anyone" --app-id "$app" --method 'cancelReti(uint64,uint64,byte[24],byte[32])void' \
        --arg 1 --arg 1 --arg "\"$slots\"" --arg "$(json_bytes "$(delegation_key "$reti_grant")")" "${res[@]}" --fee 100000 > "$lab/result"
}
reti_permit() { box_b64 "$rkey"; }
paused() {
    target=$r1
    book_target "$((hour + 4 * 3600))" "$two"
    read -r start _ weight <<< "$(permit "$two")"
    local pool_key reti_scope
    pool_key=$(delegation_key "$pool")
    reti_scope=$(private_scope "72$(word_hex 1)$(word_hex 1)$(word_hex "$registry")$(word_hex 0)$(word_hex 0)$(unhex "$pool_key" | delegation_digest)")
    reti_grant=$(private_grant "$admin" "$delegate" "$reti_scope")
    # The pool account is offline: the Réti node books an immediate window below the scheduling floor.
    reti_book 0
    [[ -n $(reti_permit) ]]
    local before; before=$(hour_total "$start")
    deny 'current booking owner required' third_cancel "$two"
    deny 'invalid delegation' reti_third_cancel
    call "$admin" 'pause()void'
    paid_before=$(balance "$delegate")
    third_cancel "$two"
    cleared "$start" "$weight" "$before" 1 "$two"
    paid_before=$(balance "$delegate")
    reti_third_cancel
    [[ -z $(reti_permit) && -z $(box_b64 "$bkey") ]]
    (( $(balance "$delegate") == paid_before + reti_box_rent ))
    assert_event_last 'GateCancelled(address)' "$(address_hex <<< "$anyone")"
}

run_case 'a manual booking that expires before its immediate window ends is refused (expires before its window); 200 rounds for a 300 s window is accepted' lifetime_small
run_case 'a manual booking of a requested hour that expires before the window ends is refused; one that outlives the latest window end is accepted' lifetime_weighted
run_case 'a third party cannot cancel a live booking (current booking owner required)' live_refused
run_case 'after removeRelease a third party cancels the booking: permit and receipt deleted, the rent back to its payer, the future charge returned, GateCancelled(caller)' removed_release
run_case 'after a reapproval of the same digest a third party cancels the old booking and its future charge returns' reapproved_release
run_case 'after its window ended a third party cancels a manual booking; the opened window keeps its charge' window_ended
run_case 'a cancel returns the permit and receipt rent to the account that paid it, not to a later booker; the gate stays above its minimum balance' refund_to_payer
run_case 'with the release table full, the first and the deciding vote for a new digest are refused (release table full); a reapproval is still decided' table_full
run_case 'after a pause a third party cancels native and Réti bookings of the earlier cycle (the native future charge returns, each rent goes to its payer); before it, both are refused' paused
run_case 'one majority vote sets the whole policy (setPolicy, PolicyChanged)' policy_vote
run_case 'format 3 refuses a 4-page upgrade; after upgrades 3 -> 4 (3 pages) -> 5 (4 pages) a cancel deletes the 16-byte receipt with a 0 payment to the caller; the next booking pays the format 4 deposit' format3_receipt
((failed == 0)) || { echo "$failed stale booking case(s) failed against $gate_teal" >&2; exit 1; }
echo "PASS $HOSTNAME: stale bookings and minimum booking lifetime ($gate_teal)"
