# shellcheck shell=bash
# Shared ABI arguments for private-ledger tests. app_state reads the selected app from algod.
state_field() {
    app_state | jq -er --arg key "$1" --arg field "$2" '.params."global-state"[] | select(.key==$key) | .value[$field]'
}
sequence() { state_field c2VxdWVuY2U= uint; }
consent_arg() { state_field Y29uc2VudA== bytes | jq -R .; }
# goal's box references are assembled on the signing workstation.
prefixed_box() { { printf '%s' "$1"; printf '%s' "$2" | openssl base64 -A -d; } | openssl base64 -A; }
release_box() { prefixed_box t "$1"; }
hold_box() { prefixed_box H "$1"; }
booking_box() { { printf b; printf '%s======' "$1" | base32 -d | head -c 32; } | openssl base64 -A; }
# The sourcing suite sets app and lab.
# shellcheck disable=SC2154
approval_arg() {
    local encoded value
    encoded=$(release_box "${1#b64:}" | jq -sRr @uri)
    value=$(api "/v2/applications/$app/box?name=b64:$encoded" | jq -er .value) || return 1
    printf '%s' "$value" | openssl base64 -A -d | head -c 32 | openssl base64 -A | jq -Rs .
}
# Populate refs for the method-specific resources without changing its signed arguments.
method_refs() {
    local sender=$1 sig=$2 arg='' held='' proposal=''
    shift 2; refs=()
    local values=()
    while (($#)); do if [[ $1 == --arg ]]; then values+=("$2"); shift 2; else shift; fi; done
    case "$sig" in
      approveRelease*) arg=${values[1]:-}; held=$arg; proposal=${values[2]:-};;
      proposeRelease*) proposal=${values[3]:-};;
      removeRelease*) arg=${values[1]:-};;
      reject\(*) held=${values[1]:-};;
      hold\(*) held=${values[0]:-};;
      gate\(*|bookNative*) arg=${values[0]:-}; refs+=(--box "b64:$(booking_box "$sender")");;
      cancel\(\)void) refs+=(--box "b64:$(booking_box "$sender")");;
    esac
    if [[ -n $arg ]]; then refs+=(--box "b64:$(release_box "$(jq -r . <<< "$arg")")"); fi
    if [[ -n $held ]]; then refs+=(--box "b64:$(hold_box "$(jq -r . <<< "$held")")"); fi
    if [[ -n $proposal ]]; then refs+=(--box "b64:$(proposal_box "$(plain_b64 "$proposal")")"); fi
}
# Release proposals: box p || manifest = itob(major) || itob(minor) || itob(patch) || digests.
proposal_box() { prefixed_box p "$1"; }
# A digest given as b64:..., a goal JSON string or plain base64, as plain base64.
plain_b64() { local v=${1#b64:}; v=${v#\"}; printf '%s' "${v%\"}"; }
# Concatenated raw digests as one base64 byte[] value.
digests_b64() { local d; for d; do plain_b64 "$d" | openssl base64 -A -d; done | openssl base64 -A; }
# The documented proposal deposit for a digest list of this many bytes.
proposal_deposit() { echo $((2500 + 400 * (57 + $1))); }
# Build the unsigned [deposit, proposeRelease] group in $lab/propose.grp:
#   propose_group <sender> <major.minor.patch> <manifest> <digests_b64> [goal args]
# propose_app (default app), propose_fee, propose_pay_fee, propose_payer and
# propose_pay (an amount, or none for the call alone) override the defaults.
# shellcheck disable=SC2154
propose_group() {
    local sender=$1 major minor patch manifest digests=$4 size gate_app=${propose_app:-$app} address
    manifest=$(plain_b64 "$3")
    IFS=. read -r major minor patch <<< "$2"
    shift 4
    size=$(printf '%s' "$digests" | openssl base64 -A -d | wc -c)
    address=$(goal app info --app-id "$gate_app" | awk '/Application account:/{print $NF}')
    goal app method --app-id "$gate_app" --from "$sender" --method "$propose_abi" --arg "$major" --arg "$minor" --arg "$patch" \
        --arg "\"$manifest\"" --arg "\"$digests\"" --box "b64:$(proposal_box "$manifest")" --fee "${propose_fee:-20000}" \
        "$@" --out "$lab/propose-call" >/dev/null
    if [[ ${propose_pay:-} == none ]]; then cp "$lab/propose-call" "$lab/propose.grp"; return; fi
    goal clerk send -f "${propose_payer:-$sender}" -t "$address" -a "${propose_pay:-$(proposal_deposit "$size")}" \
        ${propose_pay_fee:+--fee "$propose_pay_fee"} --out "$lab/propose-pay" >/dev/null
    cat "$lab/propose-pay" "$lab/propose-call" > "$lab/propose.txn"
    goal clerk group -i "$lab/propose.txn" -o "$lab/propose.grp" >/dev/null
}
# Sign the group with kmd keys into $lab/propose.stxn.
propose_sign() { goal clerk sign -i "$lab/propose.grp" -o "$lab/propose.stxn" >/dev/null; }
# Send $lab/propose.stxn and keep the confirmed proposeRelease in $lab/confirmed.json.
propose_send() {
    local id
    goal clerk rawsend -f "$lab/propose.stxn" > "$lab/propose.out" || { cat "$lab/propose.out" >&2; return 1; }
    id=$(awk '/^Raw transaction ID /{id=$4}END{print id}' "$lab/propose.out")
    api "/v2/transactions/pending/$id" > "$lab/confirmed.json"
}
# Propose a release from a kmd account:
#   propose_release <sender> <major.minor.patch> <manifest> <digest>...
propose_release() {
    local sender=$1 version=$2 manifest=$3; shift 3
    propose_group "$sender" "$version" "$manifest" "$(digests_b64 "$@")"
    propose_sign
    propose_send
}
# The proposal box value as hex, empty when the manifest has no proposal.
# shellcheck disable=SC2154
proposal_hex() {
    local encoded; encoded=$(proposal_box "$(plain_b64 "$1")" | jq -sRr @uri)
    { api "/v2/applications/${propose_app:-$app}/box?name=b64:$encoded" 2>/dev/null || :; } | jq -r '.value // empty' | b64hex
}
# Expected ReleaseProposed fields: sender, automated, major, minor, patch,
# manifest, then the byte[] digests at offset 98.
proposed_hex() {
    local sender=$1 automated=$2 manifest=$4 digests v
    IFS=. read -r -a v <<< "$3"
    shift 4
    digests=$(digests_b64 "$@" | b64hex)
    printf '%s%s%s%s%s%s0062%04x%s' "$(address_hex <<< "$sender")" "$(word_hex "$automated")" "$(word_hex "${v[0]}")" \
        "$(word_hex "${v[1]}")" "$(word_hex "${v[2]}")" "$(plain_b64 "$manifest" | b64hex)" "$((${#digests} / 2))" "$digests"
}
# The proposed version read back from chain as major.minor.patch.
proposal_version() {
    local value; value=$(proposal_hex "$1")
    [[ -n $value ]] || return 1
    echo "$((16#${value:0:16})).$((16#${value:16:16})).$((16#${value:32:16}))"
}
# Governor state read back through algod: hex values, empty when a key is absent.
b64hex() { base64 -d | od -An -v -tx1 | tr -d ' \n'; }
arg_hex() { jq -r . <<< "$1" | b64hex; }
global_hex() {
    app_state | jq -r --arg key "$(unhex "$1" | openssl base64 -A)" '.params."global-state"[] | select(.key==$key) | .value.bytes' | b64hex
}
seat_slot() { global_hex "76$(word_hex "$1")"; }
hold_pointer() { global_hex "68$(address_hex <<< "$1")"; }
seen_round() { local seen; seen=$(global_hex 7365656e); echo $((16#${seen:$1*16:16})); }
hold_ref() { hold_box "$(jq -r . <<< "$1")"; }
hold_table() {
    local encoded; encoded=$(hold_ref "$1" | jq -sRr @uri)
    api "/v2/applications/$app/box?name=b64:$encoded" | jq -er .value | b64hex
}
# The until round of the holder's entry in the target's hold table.
hold_until() {
    local table pk at; table=$(hold_table "$1"); pk=$(address_hex <<< "$2")
    for ((at=0; at<${#table}; at+=80)); do
        if [[ ${table:at:64} == "$pk" ]]; then echo $((16#${table:at+64:16})); return; fi
    done
    return 1
}
last_round() { api /v2/status | jq -er '."last-round"'; }
# shellcheck disable=SC2154
confirmed_round() { jq -er '."confirmed-round"' "$lab/confirmed.json"; }
# Fields of each ARC-28 event with this signature in the last confirmed transaction.
event_hex() {
    local selector log hex
    selector=$(printf '%s' "$1" | openssl dgst -sha512-256 -binary | head -c 4 | od -An -v -tx1 | tr -d ' \n')
    jq -r '.logs[]?' "$lab/confirmed.json" | while IFS= read -r log; do
        hex=$(b64hex <<< "$log")
        if [[ ${hex:0:8} == "$selector" ]]; then echo "${hex:8}"; fi
    done | grep .
}
assert_event() { event_hex "$1" >/dev/null; }
# The sourcing suites use the ABI names.
# shellcheck disable=SC2034
gate_abi='gate(byte[32],byte[32],byte[32],uint64)void'
# shellcheck disable=SC2034
approve_abi='approveRelease(uint64,byte[32],byte[32])void'
# shellcheck disable=SC2034
remove_abi='removeRelease(uint64,byte[32])void'
propose_abi='proposeRelease(uint64,uint64,uint64,byte[32],byte[])void'
# shellcheck disable=SC2034
proposed_event='ReleaseProposed(address,uint64,uint64,uint64,uint64,byte[32],byte[])'
