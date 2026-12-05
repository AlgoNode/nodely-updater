#!/bin/bash
# Exercise native Falcon-1024 transaction envelopes on an ephemeral private ledger.
set -euo pipefail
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
cat > "$lab/template.json" <<'JSON'
{"Genesis":{"LastPartKeyRound":1000,"Wallets":[{"Name":"Validator","Stake":100,"Online":true}]},"Nodes":[{"Name":"Node","Wallets":[{"Name":"Validator","ParticipationOnly":false}]}]}
JSON
goal network create --devMode -r "$net" -n f1qa -t "$lab/template.json" >/dev/null
algocfg set -d "$ALGORAND_DATA" -p EndpointAddress -v '127.0.0.1:0'
goal network start -r "$net" >/dev/null
endpoint=$(cat "$ALGORAND_DATA/algod.net")
[[ $endpoint =~ ^127\.0\.0\.1:[0-9]+$ ]]
api() {
    printf 'X-Algo-API-Token: %s\n' "$(cat "$ALGORAND_DATA/algod.token")" |
        curl -q --noproxy '*' -fsS --header @- "http://$endpoint$1"
}
generate() {
    # The generation output includes a recovery mnemonic.
    algokey pq generate --scheme f1 --keyfile "$1" >/dev/null
    algokey pq info --keyfile "$1" | awk '/Address:/{print $NF}'
}
creator=$(generate "$lab/creator.key")
validator=$(generate "$lab/validator.key")
parent=$(jq -er '.alloc[] | select(.state.onl==1) | .addr' "$ALGORAND_DATA/genesis.json")
for account in "$creator" "$validator"; do
    [[ $account =~ ^[A-Z2-7]{58}$ ]]
    goal clerk send -f "$parent" -t "$account" -a 10000000 >/dev/null
done
fee=$(api /v2/transactions/params | jq -er '."min-fee" * 3')
unsigned=$lab/unsigned.txn
signed=$lab/signed.txn
# Inspect algod's confirmed transaction, including signature category and scheme.
submit() {
    local key=$1 txid
    algokey pq sign --keyfile "$key" --txfile "$unsigned" --outfile "$signed"
    goal clerk rawsend -f "$signed" > "$lab/submission"
    txid=$(awk '/^Raw transaction ID /{print $4}' "$lab/submission")
    [[ $txid =~ ^[A-Z2-7]{52}$ ]]
    api "/v2/transactions/pending/$txid" > "$lab/confirmed.json"
    # algod's JSON encoding of the two scheme bytes "f1" is base64 "ZjE=".
    jq -e '."confirmed-round">0 and .txn.pqsig.sch=="ZjE=" and
        (.txn.pqsig.pk|length)>0 and (.txn.pqsig.sig|length)>0 and
        (.txn | has("lsig") or has("sig") or has("msig") | not)' "$lab/confirmed.json" >/dev/null
}
goal app create --creator "$creator" --approval-prog "$root/contract/approval.teal" \
    --clear-prog "$root/contract/clear.teal" --global-byteslices 32 --local-ints 1 --local-byteslices 2 \
    --fee "$fee" --out "$unsigned"
submit "$lab/creator.key"
app=$(jq -er '."application-index" | select(.>0)' "$lab/confirmed.json")
api "/v2/applications/$app" | jq -e --arg c "$creator" '.params.creator==$c' >/dev/null
app_tx() {
    local key=$1 sender=$2 action=$3; shift 3
    goal app "$action" --from "$sender" --app-id "$app" --fee "$fee" --out "$unsigned" "$@"
    submit "$key"
}
# Target the current daemon. A successful poll proves the updater reads the gate
# without downloading a release or stopping the private node.
bin=$(dirname "$(command -v algod)")
target=b64:$(openssl dgst -sha256 -binary "$bin/algod" | openssl base64 -A)
manifest=b64:$(printf 'private test manifest' | openssl dgst -sha256 -binary | openssl base64 -A)
genesis=$(api /versions | jq -er .genesis_hash_b64)
"$root/updater.sh" configure --controller goal --data-dir "$ALGORAND_DATA" --state-dir "$lab/state" \
    --app-id "$app" --creator "$creator" --genesis-hash "$genesis" --mirror https://fixture.invalid > "$lab/node.json"
poll() { "$root/updater.sh" check "$lab/node.json" | grep -F "$1"; }
goal account addpartkey -a "$validator" --roundFirstValid 1 --roundLastValid 1000 >/dev/null
goal account changeonlinestatus -a "$validator" --online --fee "$fee" --txfile "$unsigned"
submit "$lab/validator.key"
app_tx "$lab/creator.key" "$creator" call --app-arg str:approve --app-arg "$target" --app-arg "$manifest"
app_tx "$lab/validator.key" "$validator" optin
poll 'No currently authorized release'
gate() { app_tx "$lab/validator.key" "$1" call --app-arg str:gate --app-arg "$target" --app-arg int:900; }
gate "$validator"
poll 'Approved daemon already installed'
app_tx "$lab/validator.key" "$validator" call --app-arg str:cancel
poll 'No currently authorized release'
gate "$validator"
app_tx "$lab/validator.key" "$validator" closeout
poll 'No currently authorized release'

# Keep the genesis validator's participation record and gate under its original
# sender address. Only its spending authority changes to the native F1 account.
goal clerk send -f "$parent" -t "$parent" -a 0 --rekey-to "$validator" >/dev/null
api "/v2/accounts/$parent?exclude=all" | jq -e --arg v "$validator" '."auth-addr"==$v' >/dev/null
app_tx "$lab/validator.key" "$parent" optin
gate "$parent"
jq -e '.txn | has("sgnr")' "$lab/confirmed.json" >/dev/null
poll 'Approved daemon already installed'
goal app call --from "$parent" --app-id "$app" --fee "$fee" --out "$unsigned" \
    --app-arg str:remove --app-arg "$target"
algokey pq sign -k "$lab/validator.key" -t "$unsigned" -o "$signed"
if goal clerk rawsend -f "$signed" > "$lab/rejected" 2>&1; then
    echo 'Validator removed a creator approval' >&2; exit 1
fi
grep -Eiq 'logic eval error.*assert failed' "$lab/rejected"
app_tx "$lab/creator.key" "$creator" call --app-arg str:remove --app-arg "$target"
poll 'No currently authorized release'
app_tx "$lab/creator.key" "$creator" call --app-arg str:approve --app-arg "$target" --app-arg "$manifest"
poll 'No currently authorized release'
gate "$parent"
poll 'Approved daemon already installed'
app_tx "$lab/validator.key" "$parent" clear
poll 'No currently authorized release'
echo 'Native F1 creator, direct validator and rekeyed validator contract checks passed'
