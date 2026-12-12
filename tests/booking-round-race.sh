#!/bin/bash
# B110: a block between the decision and a box read must not fail a booking request. Every value comes from one
# round, so build_booking_request repeats the decision and all reads at the new round, at most five times.
# Offline: the decision and algod are stubs; the request context, box reads and round checks are the real ones.
set -euo pipefail
export LC_ALL=C
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
source "$root/lib/booking.sh"
source "$root/lib/delegation.sh"
source "$root/lib/booking-request.sh"
die() { echo "$*" >&2; exit 1; }
pinned_verification_problem() { :; }
app=7; genesis=fixture-genesis; gate_format=2; booking_mode=0; booking_manifest=''; booking_priority=false
booking_window=0; count_calendar=false; terminal=false; sync_problem=''; reti_validator=''
booking_target=$(printf 'ab%.0s' {1..32})
key=$(printf '11%.0s' {1..32}); delegate_key=$(printf '22%.0s' {1..32}); grant=$(printf '33%.0s' {1..32})
# A grant record: owner key, delegate, scope, expiry far beyond the booking.
printf '%s %s %s%s%s%s%016x%s\n' "$key" "$delegate_key" "$grant" "$key" "$delegate_key" "$(printf '00%.0s' {1..32})" 999999 01 > "$tmp/enrolled"
printf '%s\t100\n' "$(delegation_address "$key")" > "$tmp/members"
echo 2 > "$tmp/cycle"
jq -n '{params:{"global-state":[{key:"ZGVsZWdhdGlvbg==",value:{type:2,uint:5}},{key:"Y29uc2VudA==",value:{type:1,bytes:"Y29uc2VudA=="}}]}}' > "$tmp/app"
# The ledger: decision() reads round $ledger. A box read listed in $moves (1 = the first read of the run) sees a new
# block first, so it answers at a newer round than the decision's.
decision() { round=$ledger; decisions=$((decisions+1)); }
api() {
    local route=$1 out=$2 name value
    case $route in
        /v2/transactions/params) jq -n --arg g "$genesis" '{"genesis-hash":$g,"min-fee":1000}' > "$out";;
        /v2/applications/$app/box\?name=b64:*)
            box_calls=$((box_calls+1))
            if [[ $moves == all || " $moves " == *" $box_calls "* ]]; then ledger=$((ledger+1)); fi
            name=$(python3 -c 'import sys,urllib.parse;print(urllib.parse.unquote(sys.argv[1]))' "${route#*b64:}")
            # The receipt b||key exists; the release record has an approval, a manifest, flags 0 and the rest of a format record.
            value=$(printf '%s' "$name" | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n')
            case $value in
                62*) value=$(printf 'cd%.0s' {1..56});;
                74*) value=$(printf 'ee%.0s' {1..64})00$(printf 'ff%.0s' {1..32});;
                *) die "unexpected box $value";;
            esac
            jq -n --argjson r "$ledger" --arg n "$name" --arg v "$(unhex "$value" | openssl base64 -A)" '{round:$r,name:$n,value:$v}' > "$out";;
        *) die "unexpected route $route";;
    esac
}
write_unsigned_group() { printf 'Unsigned group at round %s\n' "$round"; }
run() {
    moves=$1; ledger=100; decisions=0; box_calls=0; booking_expiry=900
    decision
    build_booking_request > "$tmp/out" 2> "$tmp/err"
    printf '%s\n' "$decisions" > "$tmp/decisions"
}
for case in 1 2; do
    ( run "$case" ) || { cat "$tmp/err" >&2; exit 1; }
    grep -Fx 'Unsigned group at round 101' "$tmp/out" >/dev/null
    grep -F 'reading again at a new round (attempt 2 of 5)' "$tmp/err" >/dev/null
    [[ $(cat "$tmp/decisions") == 2 ]]
done
echo 'PASS a block before the receipt or the release read: one new decision and the request at the new round'
( run "" ) || { cat "$tmp/err" >&2; exit 1; }
grep -Fx 'Unsigned group at round 100' "$tmp/out" >/dev/null
[[ $(cat "$tmp/decisions") == 1 && ! -s $tmp/err ]]
echo 'PASS a quiet ledger: one decision, no retry'
if ( run all ); then exit 1; fi
grep -Fx 'release changed during booking preparation, retry' "$tmp/err" >/dev/null
grep -F '(attempt 5 of 5)' "$tmp/err" >/dev/null
[[ ! -s $tmp/out || $(grep -c 'Unsigned group' "$tmp/out") == 0 ]]
echo 'PASS a ledger that moves at every read: five attempts, then the same refusal'
