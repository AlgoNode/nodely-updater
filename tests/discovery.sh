#!/bin/bash
# Two independent real processes hold their own locks and serve loopback APIs.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
lab=$(mktemp -d)
lab=$(cd -P "$lab" && pwd)
cd "$lab"
pids=()
cleanup() { for p in ${pids[@]+"${pids[@]}"}; do kill "$p" 2>/dev/null || :; wait "$p" 2>/dev/null || :; done; rm -rf "$lab"; }
trap cleanup EXIT
export XDG_CONFIG_HOME=$lab/configs
configs=$XDG_CONFIG_HOME/nodely-updater
mkdir -p "$configs"
start_node() {
    local name=$1 dir=$lab/$1
    mkdir -p "$dir"/{data,bin}
    echo fixture > "$dir/data/genesis-hash"
    cp "$(command -v python3)" "$dir/bin/algod"
    "$dir/bin/algod" "$root/tests/offline-node.py" "$dir/data" &
    pids+=("$!")
    for _ in {1..100}; do [[ ! -s $dir/data/algod.net ]] || break; sleep .05; done
    jq -n --arg d "$dir/data" --arg b "$dir/bin" '{data_dir:$d,binary_dir:$b,app_id:1,controller:"goal"}' > "$configs/$name.json"
}
select_node() { "$root/updater.sh" select-node 2>"$lab/menu"; }
start_node one
[[ $(select_node </dev/null) == "$configs/one.json" ]]
grep -q 'No local participation accounts' "$lab/menu"
start_node two
if select_node </dev/null; then exit 1; fi
grep -Fq 'selection required' "$lab/menu"
[[ $(select_node <<< 2) == "$configs/two.json" ]]
set_keys() {
    jq '.base.keys' "$root/tests/fixtures/gates.json" > "$lab/$1/data/keys.json"
    jq --arg status "$2" '.base as $b | {address:$b.keys[0].address,round:10,status:$status,participation:$b.registration}' "$root/tests/fixtures/gates.json" > "$lab/$1/data/account.json"
}
set_keys two Online
[[ $(select_node </dev/null) == "$configs/two.json" ]]
grep -E 'A{58} active' "$lab/menu"
set_keys one Offline
[[ $(select_node </dev/null) == "$configs/two.json" ]]
# Unreadable participation on a second daemon cannot establish a unique winner.
mv "$lab/one/data/algod.admin.token" "$lab/saved-token"
if select_node </dev/null; then exit 1; fi
grep -q 'could not be verified' "$lab/menu"
mv "$lab/saved-token" "$lab/one/data/algod.admin.token"
set_keys one Online
if select_node </dev/null; then exit 1; fi
grep -Fq 'selection required' "$lab/menu"
jq '.participation."vote-last-valid"=9' "$lab/one/data/account.json" > "$lab/expired"; mv "$lab/expired" "$lab/one/data/account.json"
[[ $(select_node </dev/null) == "$configs/two.json" ]]
mv "$configs/two.json" "$lab/unconfigured"
if select_node </dev/null; then exit 1; fi
grep -q 'needs a matching NodeUp deployment profile' "$lab/menu"
mv "$lab/unconfigured" "$configs/two.json"
cp "$configs/two.json" "$configs/another.json"
[[ $(select_node </dev/null) == "$configs/another.json" ]]
jq '.app_id=2' "$configs/two.json" > "$configs/another.json"
if select_node </dev/null; then exit 1; fi
grep -Fq 'selection required' "$lab/menu"
if select_node <<< 3; then exit 1; fi
grep -Fq 'selection cancelled or invalid' "$lab/menu"
[[ $(select_node <<< 1) == "$configs/another.json" ]]
kill "${pids[1]}"; wait "${pids[1]}" || :
[[ $(select_node </dev/null) == "$configs/one.json" ]]
grep -q 'No verified running match' "$lab/menu"
echo 'PASS single daemon, empty/tied accounts, numbered choice, active and expired registrations, missing/duplicate profiles, stopped sibling'
