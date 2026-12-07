#!/bin/bash
# Run as the node owner on an isolated host with matching goal and algod in PATH.
set -euo pipefail
root=$(cd -P "$(dirname "$0")/.." && pwd)
if pgrep -x algod >/dev/null; then echo 'Use a test host with no other running algod' >&2; exit 1; fi
lab=$(mktemp -d)
lab=$(cd -P "$lab" && pwd)
net=$lab/net
cleanup() { if [[ -d $net ]]; then goal network stop -r "$net" >/dev/null || :; fi; rm -rf "$lab"; }
trap cleanup EXIT
export XDG_CONFIG_HOME=$lab/conf
cd "$lab"
profiles=$XDG_CONFIG_HOME/nodely-updater
mkdir -p "$profiles"
jq '.Nodes[0].Wallets += .Nodes[1].Wallets | .Nodes[1].Wallets=[]' "$root/tests/fixtures/upgrade-network.json" > template
goal network create -r "$net" -n chooser -t "$lab/template" >/dev/null
goal network start -r "$net"
binary=$(dirname "$(command -v algod)")
for node in Primary Secondary; do
    jq -n --arg d "$net/$node" --arg b "$binary" '{data_dir:$d,binary_dir:$b,app_id:1,controller:"goal"}' > "$profiles/$node.json"
done
for _ in {1..20}; do
    if "$root/updater.sh" select-node </dev/null > picked 2>menu; then break; fi
    sleep 1
done
cat menu
[[ $(cat picked) == "$profiles/Primary.json" ]]
grep -Eq '[A-Z2-7]{58} active' menu
goal node stop -d "$net/Primary"
[[ $("$root/updater.sh" select-node </dev/null) == "$profiles/Secondary.json" ]]
echo 'PASS private network selects the sole active validator, then the sole running observer'
