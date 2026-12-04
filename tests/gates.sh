#!/bin/bash
set -euo pipefail
export LC_ALL=C
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/lib/ledger.sh"
source "$root/lib/sources.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
policy=$root/release-sources.json
die() { echo "$*" >&2; exit 1; }
source_paths windows-amd64-func 5.1.1
while IFS= read -r item; do
    echo "$item" > "$tmp/item"
    if ( check_source_urls "$tmp/item" ) 2>/dev/null; then result=true; else result=false; fi
    [[ $result == "$(jq -r .allowed "$tmp/item")" ]]
done < <(jq -c '.[]' "$root/tests/fixtures/source-urls.json")
hash_file() { openssl dgst -sha256 -r "$1" | cut -d' ' -f1; }
hex64() { [[ $1 =~ ^[0-9a-f]{64}$ ]]; }
hex_b64() { printf '%s' "$1" | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n'; }
app=1; creator=fixture
tip() { round=10; }
api() {
    case $1 in
        /v2/applications/1) jq --slurpfile p "$root/tests/fixtures/programs.json" '{id:1,params:($p[0]+{creator:"fixture","global-state":.approved})}' "$tmp/case";;
        /v2/participation) jq .keys "$tmp/case";;
        /v2/accounts/*) local addr=${1#/v2/accounts/}; jq --arg a "${addr%%/*}" '.accounts[$a]' "$tmp/case";;
        /v2/status) echo '{"last-round":10}';;
        *) die "unexpected route $1";;
    esac > "$2"
}
while IFS= read -r item; do
    echo "$item" > "$tmp/case"
    # Preserve errexit inside decision (conditional functions suppress it in Bash).
    set +e
    ( set -e; decision; echo "$target" ) > "$tmp/result" 2> "$tmp/error"
    rc=$?
    if (( rc != 0 )) && [[ $(jq -r .expect "$tmp/case") != error ]]; then cat "$tmp/error" >&2; fi
    set -e
    case $(jq -r .expect "$tmp/case") in
        target) [[ $rc == 0 && $(cat "$tmp/result") == "$(printf '%064d' 0)" ]];;
        closed) [[ $rc == 0 && -z $(cat "$tmp/result") ]];;
        error) [[ $rc != 0 ]]; grep -Fiq "$(jq -er .error "$tmp/case")" "$tmp/error";;
        *) exit 1;;
    esac
done < <(jq -c '.base as $b | .cases[] | $b+.' "$root/tests/fixtures/gates.json")
echo 'Shared gate vectors passed'
