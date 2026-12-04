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
genesis=fixture-genesis
recovery_endpoint=https://whitelist.example
local_stalled=false; public_stalled=false; local_age=0; remote_genesis=$genesis
api() { fixture_api local "$@"; }
public_api() { fixture_api public "$@"; }
fixture_api() {
    local source=$1 route=$2 out=$3 r=10 stalled=$local_stalled age=$local_age network=$genesis
    echo "$source $route" >> "$tmp/requests"
    if [[ $source == public ]]; then
        [[ $route != /v2/participation ]] || die 'participation requested remotely'
        stalled=$public_stalled; age=0; network=$remote_genesis
    elif [[ $stalled == true ]]; then r=5; fi
    case $route in
        /versions) jq -n --arg g "$network" '{genesis_hash_b64:$g,build:{major:5,minor:0,build_number:5,channel:"stable"}}';;
        /v2/blocks/*) jq -n --argjson r "$r" --argjson t "$(($(date +%s)-age))" '{block:{rnd:$r,ts:$t}}';;
        /v2/applications/1) jq --slurpfile p "$root/tests/fixtures/programs.json" '{id:1,params:($p[0]+{creator:"fixture","global-state":.approved})}' "$tmp/case";;
        /v2/participation) jq .keys "$tmp/case";;
        /v2/accounts/*) local addr=${route#/v2/accounts/}; jq --arg a "${addr%%/*}" '.accounts[$a]' "$tmp/case";;
        /v2/status) jq -n --argjson r "$r" --argjson stopped "$stalled" '{"last-round":$r,"catchup-time":0,"time-since-last-round":0,"stopped-at-unsupported-round":$stopped}';;
        *) die "unexpected route $route";;
    esac > "$out"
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

jq '.base' "$root/tests/fixtures/gates.json" > "$tmp/case"
: > "$tmp/requests"
mainnet_recovery=true; decision
if grep -q '^public ' "$tmp/requests"; then die 'healthy node used public endpoint'; fi
local_stalled=true
: > "$tmp/requests"; decision
[[ $local_round == 5 && $round == 10 && $version == 5.0.5 && $target == "$(printf '%064d' 0)" ]]
grep -Fxq 'public /v2/applications/1' "$tmp/requests"
grep -q '^public /v2/accounts/' "$tmp/requests"
grep -Fxq 'local /v2/participation' "$tmp/requests"
if grep -Eq '^local /v2/(applications|accounts)/' "$tmp/requests"; then die 'mixed ledger sources'; fi
jq '.base + (.cases[]|select(.name=="revoked"))' "$root/tests/fixtures/gates.json" > "$tmp/case"
decision
[[ -z $target ]]
local_stalled=false; local_age=300
decision
mainnet_recovery=false; : > "$tmp/requests"
if (decision); then die 'recovery enabled by default'; fi
if grep -q '^public ' "$tmp/requests"; then die 'public request with recovery disabled'; fi
mainnet_recovery=true; public_stalled=true
if (decision); then die 'public stalled ledger accepted'; fi
public_stalled=false; remote_genesis=other
if (decision); then die 'public genesis mismatch accepted'; fi
: > "$tmp/requests"
if (read_synced_round); then die 'post-install health used public ledger'; fi
if grep -q '^public ' "$tmp/requests"; then die 'public request during health check'; fi

# Exercise the real transport without making a network request.
(
    source "$root/lib/ledger.sh"
    curl() {
        [[ " $* " == *" --proto =https "* && ${!#} == "$recovery_endpoint/v2/status" ]] || return 1
        for arg; do case $arg in --header|-H|--location|-L) return 1;; esac; done
        printf 200
    }
    public_api /v2/status "$tmp/test-response"
)
echo 'Mainnet recovery ledger checks passed'
