#!/bin/bash
# Exercise onboarding scope discovery before a payment request is created.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/lib/booking.sh"
source "$root/lib/delegation.sh"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
work=$tmp/discovery; mkdir "$work"
fixture=$root/tests/fixtures/reti-enrollment-scope.json
die() { echo "$*" >&2; exit 1; }
app=9
owner=$(jq -r .owner "$fixture" | address_hex)
manager=$(jq -r .manager "$fixture" | address_hex)
slots="$(word_hex 100)$(word_hex 101)$(word_hex 0)"
empty=$(printf '%048d' 0)
assignment="$empty$slots$(printf '%0288d' 0)"
roles="$(word_hex 1)$owner$manager$assignment"
api() {
    case $1 in
        /v2/applications/10) echo '{"params":{"global-state":[{"key":"bnVtVg==","value":{"type":2,"uint":1}}]}}' > "$2";;
        *) return 1;; # Older pools can lack display metadata.
    esac
}
delegation_box() { [[ $1 == 10 && $2 == "76$(word_hex 1)" ]] || return 1; printf '%s\n' "$roles"; }
jq -r '.pool101,.pool100' "$fixture" > "$tmp/members"
actual=$(discover_delegation_scope "$work" 10)
[[ $actual == "$(jq -r .scope "$fixture")" && $(cat "$work/subjects") == "$(jq -r .owner "$fixture")" && $(cat "$work/reti-node") == '1 2' ]]
refuses() {
    if (discover_delegation_scope "$work" 10) > /dev/null 2>"$tmp/error"; then return 1; fi
    grep -Fq "$1" "$tmp/error"
}
roles="$(word_hex 1)$(printf '%064d' 0)$manager$assignment"
refuses 'no owner'
roles="$(word_hex 1)$owner$manager$slots$slots$(printf '%0288d' 0)"
refuses 'multiple Réti assignments'
roles="$(word_hex 1)$owner$manager$assignment"
jq -r .pool100 "$fixture" > "$tmp/members"
refuses 'incomplete'
roles=''
refuses 'invalid Réti validator record'
echo 'PASS Réti enrollment selects the owner of the exact pool set and refuses unresolved or ambiguous assignments'
addr=$(jq -r .pool100 "$fixture")
curl() { cat "$tmp/names"; }
jq -n --arg a "$addr" '{($a):{name:"validator.algo"}}' > "$tmp/names"
[[ $(delegation_nfd "$addr" mainnet mainnet) == validator.algo ]]
jq -n --arg a "$addr" '{($a):{name:"invalid.algo\n"}}' > "$tmp/names"
if delegation_nfd "$addr" mainnet mainnet; then exit 1; fi
curl() { touch "$tmp/lookup"; return 1; }
if delegation_nfd "$addr" private mainnet || [[ -e $tmp/lookup ]]; then exit 1; fi
if delegation_nfd "$addr" mainnet mainnet || [[ ! -e $tmp/lookup ]]; then exit 1; fi
echo 'PASS NFD display validates the label, skips private networks and tolerates an unavailable service'
