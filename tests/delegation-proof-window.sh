#!/bin/bash
# Exercise enrollment resumed long after request creation, with an algod clock
# that advances independently between the status and account calls.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/lib/delegation.sh"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
die() { echo "$*" >&2; exit 1; }
delegation_key() { printf '%064d\n' 0; }
delegation_box() { if [[ -f $tmp/settled ]]; then printf '%0208d01' 0; fi; }
sleep() { :; }
api() {
    if [[ ${stale_payment:-false} == true && $1 =~ ^/v2/blocks/([0-9]+)\?format=json$ ]]; then
        local r=${BASH_REMATCH[1]}
        echo "$r" >> "$tmp/reads"
        if ((r==1000)); then
            printf '{"block":{"rnd":%s,"txns":[{"txn":{"type":"pay","snd":"A","rcv":"D","amt":7}}]}}' "$r" > "$2"
        else printf '{"block":{"rnd":%s}}' "$r" > "$2"; fi
        return
    fi
    case $1 in
        /v2/status) printf '{"last-round":2001}' > "$2";;
        /v2/accounts/*) printf '{"address":"D","amount":%s,"round":2001}' "$fixture_balance" > "$2"
            if [[ $fixture_balance == 0 ]]; then touch "$tmp/settled"; fi;;
        */txids) jq -n '{blockTxids:[("A"*52)]}' > "$2";;
        '/v2/blocks/1001?format=json') echo '{"block":{"rnd":1001,"txns":[{"txn":{"type":"pay","snd":"A","rcv":"D","amt":7}}]}}' > "$2";;
        '/v2/blocks/2001?format=json') echo '{"block":{"rnd":2001,"txns":[{"txn":{"type":"pay","snd":"other","rcv":"D","amt":7}}]}}' > "$2";;
        *) die "unexpected read $1";;
    esac
}
settle_delegation() {
    [[ $3 == 1001 && $4 == 0 && $6 == 2001 ]] || exit 1
    touch "$tmp/settled"
}
printf '{"start":1,"expiry":2200,"owner":"A","escrow":"D","amount":7,"registry":5}' > "$tmp/request"
fixture_balance=7
watch_delegation "$tmp" "$tmp/request" registry
rm "$tmp/settled"
fixture_balance=0
watch_delegation "$tmp" "$tmp/request" registry
rm "$tmp/settled"
jq '.start=2001' "$tmp/request" > "$tmp/recent"
fixture_balance=7
if (watch_delegation "$tmp" "$tmp/recent" registry) 2> "$tmp/reason"; then exit 1; fi
grep -Fq 'no matching payment' "$tmp/reason"
echo 'PASS old unpaid request, oldest provable payment, and funded escrow with wrong sender'
stale_payment=true
if (watch_delegation "$tmp" "$tmp/request" registry) 2> "$tmp/reason"; then exit 1; fi
grep -Fq 'no matching payment in the proof window' "$tmp/reason"
[[ $(head -1 "$tmp/reads") == 1001 && $(tail -1 "$tmp/reads") == 2001 && $(wc -l < "$tmp/reads") -eq 1001 && ! -e $tmp/settled ]]
echo 'PASS funding one round too old cannot settle or trigger another payment'
