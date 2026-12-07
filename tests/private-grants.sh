# shellcheck shell=bash
# Used only by integration suites that create their own private network.
# In these tests the owner wallet lives in that network's temporary kmd.
source "$root/lib/booking.sh"
source "$root/lib/delegation.sh"
private_registry() {
    local creator=$1 result id address
    result=$(goal app create --creator "$creator" --approval-prog "$root/contract/delegation/approval.teal" \
        --clear-prog "$root/contract/delegation/clear.teal" --global-ints 0 --global-byteslices 0 --local-ints 0 --local-byteslices 0) || return 1
    id=$(awk '/Created app with app index/{print $NF}' <<< "$result")
    [[ $id =~ ^[1-9][0-9]*$ ]] || return 1
    address=$(goal app info --app-id "$id" | awk '/Application account:/{print $NF}')
    goal clerk send -f "$creator" -t "$address" -a 100000 >/dev/null || return 1
    printf '%s\n' "$id"
}
private_scope() { { printf NodeUp/v1; unhex "$(word_hex "$app")$1"; } | delegation_digest; }
private_grant() (
    set -euo pipefail
    local owner=$1 delegate=$2 scope=$3 signer=${4:-}
    local data=$ALGORAND_DATA bin network work tip fee registry_address d txid round index
    [[ -d $lab && $data == "$lab/"* && $endpoint =~ ^127\.0\.0\.1:[0-9]+$ ]]
    bin=$(dirname "$(command -v goal)")
    work="$lab/grants/$owner-$scope-$delegate"
    mkdir -p "$work"
    if [[ -f $work/confirmed ]]; then cat "$work/confirmed"; return; fi
    api() {
        printf 'X-Algo-API-Token: %s\n' "$(cat "$data/algod.token")" |
            curl -q --noproxy '*' -fsS --header @- "http://$endpoint$1" > "$2"
    }
    api /v2/transactions/params "$work/terms"
    network=$(jq -er '."genesis-hash"' "$work/terms"); fee=$(jq -er '."min-fee"' "$work/terms")
    api /v2/status "$work/tip"; tip=$(jq -er '."last-round"' "$work/tip")
    registry_address=$(goal app info --app-id "$delegation" | awk '/Application account:/{print $NF}')
    d=$(prepare_delegation "$work" "$work/intent.json" "$owner" "$delegate" "$delegation" 60000 "$scope" 0 "$network" "$tip" "$fee")
    goal clerk send -f "$owner" -t "$d" -a "$(jq -er .amount "$work/intent.json")" --noteb64 '' --fee "$((3*fee))" --out "$work/pay"
    if [[ -n $signer ]]; then algokey pq sign -k "$signer" -t "$work/pay" -o "$work/funded"
    else goal clerk sign -i "$work/pay" -o "$work/funded"; fi
    goal clerk rawsend -f "$work/funded" > "$work/submitted"
    txid=$(awk '/^Raw transaction ID /{print $4}' "$work/submitted")
    api "/v2/transactions/pending/$txid" "$work/pending"
    round=$(jq -er '."confirmed-round"' "$work/pending")
    api "/v2/blocks/$round/txids" "$work/ids"
    index=$(jq -er --arg id "$txid" '.blockTxids|index($id)' "$work/ids")
    settle_delegation "$work" "$work/intent.json" "$round" "$index" "$txid" "$round" "$registry_address" >&2
    printf '%s\n' "$d" > "$work/confirmed"; cat "$work/confirmed"
)
