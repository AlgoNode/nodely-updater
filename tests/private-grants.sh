# shellcheck shell=bash
# Used only by integration suites that create their own private network.
# In these tests the owner wallet lives in that network's temporary kmd.
source "$root/lib/booking.sh"
source "$root/lib/delegation.sh"
# private_registry CREATOR [APPROVAL_TEAL]: a registry of this checkout's program, or of the given one.
private_registry() {
    local creator=$1 result id address
    result=$(goal app create --creator "$creator" --approval-prog "${2:-$root/contract/delegation/approval.teal}" \
        --clear-prog "$root/contract/delegation/clear.teal" --global-ints 3 --global-byteslices 0 --local-ints 0 --local-byteslices 0 --extra-pages 1) || return 1
    id=$(awk '/Created app with app index/{print $NF}' <<< "$result")
    [[ $id =~ ^[1-9][0-9]*$ ]] || return 1
    address=$(goal app info --app-id "$id" | awk '/Application account:/{print $NF}')
    goal clerk send -f "$creator" -t "$address" -a 100000 >/dev/null || return 1
    printf '%s\n' "$id"
}
# The 0.5.13 registry (tests/fixtures/v0513-registry-approval.json), which the format 3 and format 4 gate fixtures pin.
v0513_registry() {
    local fixture=$root/tests/fixtures/v0513-registry-approval.json
    jq -er '."approval-program"' "$fixture" | openssl base64 -A -d > "$lab/v0513-registry.bin" || return 1
    [[ $(openssl dgst -sha256 -r "$lab/v0513-registry.bin" | cut -c1-64) == "$(jq -er .sha256 "$fixture")" ]] || return 1
    goal clerk compile -D "$lab/v0513-registry.bin" -o "$lab/v0513-registry.teal" >/dev/null || return 1
    private_registry "$1" "$lab/v0513-registry.teal"
}
private_scope() { { printf NodeUp/v1; unhex "$(word_hex "$app")$1"; } | delegation_digest; }
private_grant() (
    set -euo pipefail
    local owner=$1 delegate=$2 scope=$3 signer=${4:-} kind=${5:-0}
    local data=$ALGORAND_DATA bin network work tip fee registry_address d txid round index
    [[ -d $lab && $data == "$lab/"* && $endpoint =~ ^127\.0\.0\.1:[0-9]+$ ]]
    bin=${private_goal_dir:-$(dirname "$(type -P goal)")}
    work="${private_grant_dir:-$lab/grants}/$kind-$owner-$scope-$delegate"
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
    d=$(prepare_delegation "$work" "$work/intent.json" "$owner" "$delegate" "$delegation" "${private_grant_expiry:-60000}" "$scope" "$kind" "$network" "$tip" "$fee")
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

# Every ID comes from a proved PAY on this ledger. A missing grant is represented
# by an absent box, and the registry itself decides if a booking can proceed.
prepare_native() {
    members_hex=$(printf '%s\n' "$@" | address_hex | LC_ALL=C sort | tr -d '\n')
    node_key="6e$(unhex "$members_hex" | delegation_digest)"
    local scope owner key grant
    scope=$(private_scope "$node_key")
    marker_refs=()
    grants_hex=''; refs=(--access --foreign-app "$delegation" --box str:calendar)
    while IFS= read -r key; do
        owner=$(delegation_address "$key")
        if [[ $owner == "${skip_owner:-}" ]]; then grant=$owner
        else grant=$(private_grant "$owner" "$delegate" "$scope") || return 1; fi
        grants_hex+=$(delegation_key "$grant")
        refs+=(--box "$delegation,addr:$grant")
        if [[ ${level_only:-0} != 1 ]]; then refs+=(--app-account "$owner"); fi
        marker_refs+=(--box "b64:$(unhex "6d$key" | openssl base64 -A)")
    done < <(printf '%s\n' "$@" | address_hex | LC_ALL=C sort)
    if (($# <= 3)) || [[ ${level_only:-0} == 1 ]]; then refs+=("${marker_refs[@]}"); fi
    refs+=(--box "b64:$(unhex "$node_key" | openssl base64 -A)" --box "b64:$(unhex "62$node_key" | openssl base64 -A)")
}
json_bytes() { unhex "$1" | openssl base64 -A | jq -Rs .; }
# no_deposit=1 sends the call alone, for a key whose receipt already paid the rent.
send_booking() {
    local signer=$1 size=$2
    if [[ ${no_deposit:-0} == 1 ]]; then cp "$lab/book" "$lab/group"
    else
        goal clerk send -f "$signer" -t "$escrow" -a "$size" --out "$lab/rent" || return 1
        cat "$lab/rent" "$lab/book" > "$lab/ungrouped"
        goal clerk group -i "$lab/ungrouped" -o "$lab/group" || return 1
    fi
    goal clerk sign -i "$lab/group" -o "$lab/signed" || return 1
    goal clerk rawsend -f "$lab/signed" > "$lab/result" || return 1
    local id inners
    id=$(awk '/^Raw transaction ID /{id=$4}END{print id}' "$lab/result")
    inners=$(api "/v2/transactions/pending/$id" | jq -er '[..|objects|."inner-txns"? // empty|length]|add // 0') || return 1
    printf '%s\n' "$inners" >> "$lab/inner-counts"
}
book_members() {
    local requested=$1; shift
    prepare_native "$@" || return 1
    local digest early=(); digest=$(jq -r . <<< "$targ")
    # An early booking (mode 1) reads the early record e||digest.
    if [[ ${book_mode:-0} == 1 ]]; then early=(--box "b64:$(early_box "$digest")"); fi
    goal app method --from "$delegate" --app-id "$app" --method 'bookNative(byte[32],byte[32],byte[32],uint64,byte[],byte[],uint64,uint8)void' \
        --arg "$targ" --arg "$approval" --arg "$consent" --arg "${expiry:-50000}" --arg "$(json_bytes "$members_hex")" \
        --arg "$(json_bytes "$grants_hex")" --arg "$requested" --arg "${book_mode:-0}" "${refs[@]}" --box "b64:$(release_box "$digest")" \
        "${early[@]}" --fee 100000 --out "$lab/book" || return 1
    send_booking "$delegate" "$(native_permit_rent $#)"
}
# A new native permit of n members pays for itself, its receipt b||key and n account markers.
# A format 4 receipt holds start, weight, payer and box rent (56 bytes); format 3 held start and weight.
receipt_bytes=${TEST_RECEIPT_BYTES:-56}
native_permit_rent() { echo $((2500+400*(33+201+32*$1) + 2500+400*(34+receipt_bytes) + 22100*$1)); }
reti_permit_rent=$((2500+400*(17+289) + 2500+400*(18+receipt_bytes) + 16100))
# The permit and receipt rent a cancel returns to the payer (marker rent stays with the gate).
native_box_rent() { echo $((2500+400*(33+201+32*$1) + 2500+400*(34+receipt_bytes))); }
reti_box_rent=$((2500+400*(17+289) + 2500+400*(18+receipt_bytes)))
book() { book_members "$2" "$1"; }
# A cancel checks whether the booking is stale, which reads the release box t||target of
# the booked permit. Prints that reference for the permit with this hex key, if it exists.
# Drop repeated --box and --app-account references from the named array (an access list takes each once).
unique_refs() {
    local -n list=$1
    local out=() seen=' ' i=0 pair
    while ((i < ${#list[@]})); do
        if [[ ${list[i]} == --box || ${list[i]} == --app-account ]]; then
            pair="${list[i]}=${list[i+1]}"
            [[ $seen == *" $pair "* ]] || { out+=("${list[i]}" "${list[i+1]}"); seen+="$pair "; }
            ((i+=2))
        else out+=("${list[i]}"); ((i+=1)); fi
    done
    list=("${out[@]}")
}
# Resources of a cancel beyond the caller's own: the release box t||target the stale check reads,
# the level record l||key and, in a format 4 gate, the payer the receipt b||key refunds.
#   cancel_refs <permit key hex> [no-release] [no-level]  (to leave out references the call already has)
cancel_refs() {
    local value receipt
    value=$({ api "/v2/applications/$app/box?name=b64:$(unhex "$1" | openssl base64 -A | jq -sRr @uri)" 2>/dev/null || :; } | jq -r '.value // empty')
    if [[ -n $value && " $* " != *" no-release "* ]]; then
        printf '%s\n' --box "b64:$(release_box "$(printf '%s' "$value" | openssl base64 -A -d | head -c 32 | openssl base64 -A)")"
    fi
    [[ " $* " == *" no-level "* ]] || printf '%s\n' --box "b64:$(unhex "6c$1" | openssl base64 -A)"
    receipt=$({ api "/v2/applications/$app/box?name=b64:$(unhex "62$1" | openssl base64 -A | jq -sRr @uri)" 2>/dev/null || :; } | jq -r '.value // empty')
    if [[ -n $receipt ]] && (( $(printf '%s' "$receipt" | openssl base64 -A -d | wc -c) == 56 )); then
        printf '%s\n' --app-account "$(printf '%s' "$receipt" | openssl base64 -A -d | tail -c +17 | head -c 32 | python3 -c '
import base64, hashlib, sys
raw = sys.stdin.buffer.read()
print(base64.b32encode(raw + hashlib.new("sha512_256", raw).digest()[-4:]).decode().rstrip("="))')"
    fi
}
cancel() {
    prepare_native "$@" || return 1
    mapfile -t -O "${#refs[@]}" refs < <(cancel_refs "$node_key")
    unique_refs refs
    goal app method --from "$delegate" --app-id "$app" --method 'cancel(byte[],byte[])void' \
        --arg "$(json_bytes "$members_hex")" --arg "$(json_bytes "$grants_hex")" "${refs[@]}" --fee 100000 > "$lab/result"
}
