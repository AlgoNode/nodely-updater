#!/bin/bash
set -Eeuo pipefail
trap 'echo "Installer app test failed at line $LINENO" >&2' ERR
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
lab=$(mktemp -d)
net=$lab/network
export ALGORAND_DATA=$net/Node
cleanup() {
    if [[ -d $ALGORAND_DATA ]]; then goal network stop -r "$net" >/dev/null || :; fi
    rm -rf -- "$lab"
}
trap cleanup EXIT
mkdir "$lab/bin"
for tool in algod goal kmd algocfg algokey; do cp "$(command -v "$tool")" "$lab/bin/$tool"; done
export PATH=$lab/bin:$PATH
# Validator is a small validator; V1 and V2 hold 6% and Big 11% of the online stake.
cat > "$lab/template.json" <<'JSON'
{"Genesis":{"LastPartKeyRound":1000,"Wallets":[{"Name":"Validator","Stake":0.5,"Online":true},{"Name":"V1","Stake":6,"Online":true},
 {"Name":"V2","Stake":6,"Online":true},{"Name":"Big","Stake":11,"Online":true},{"Name":"Other","Stake":76.5,"Online":true}]},
 "Nodes":[{"Name":"Node","Wallets":[{"Name":"Validator","ParticipationOnly":false},{"Name":"V1","ParticipationOnly":false},
 {"Name":"V2","ParticipationOnly":false},{"Name":"Big","ParticipationOnly":false}]}]}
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
parent=$(wallet Validator); V1=$(wallet V1); V2=$(wallet V2); big=$(wallet Big)
multisig=$(goal account multisig new -T 2 "$V1" "$V2" "$big" | awk 'END {print $NF}')
goal clerk send -f "$parent" -t "$multisig" -a 1000000 >/dev/null
request=$root/contract/installer/request.sh
sign() {
    goal clerk multisig sign -t "$1" -a "$V1" >/dev/null
    goal clerk multisig sign -t "$1" -a "$V2" >/dev/null
    goal clerk rawsend -f "$1"
}
"$request" create "$multisig" "$lab/create"
sign "$lab/create"
id=$(api "/v2/accounts/$multisig" | jq -er '."created-apps"[0].id')
account=$(goal app info --app-id "$id" | awk '/Application account:/{print $NF}')
goal clerk send -f "$parent" -t "$account" -a 200000 >/dev/null
unix=$(printf 'one' | sha256sum | cut -d' ' -f1)
windows=$(printf 'two' | sha256sum | cut -d' ' -f1)
"$request" approve "$multisig" "$id" "$unix" "$windows" "$lab/set"
sign "$lab/set"
check_pin() {
    local value
    value=$(goal app box info --app-id "$id" -n "str:$1")
    grep -Fxq "Value: str:$2" <<< "$value"
}
check_pin install.sh "$unix"
check_pin install.ps1 "$windows"
if goal app call --from "$V1" --app-id "$id" --app-arg "str:$windows" --app-arg "str:$unix" \
    --box str:install.sh --box str:install.ps1 > "$lab/denied" 2>&1; then exit 1; fi
check_pin install.sh "$unix"
"$request" approve "$multisig" "$id" "$windows" "$unix" "$lab/swap"
sign "$lab/swap"
check_pin install.sh "$windows"
check_pin install.ps1 "$unix"
echo 'PASS installer hashes, 2-of-3 multisig approval, unapproved sender and atomic rotation'
