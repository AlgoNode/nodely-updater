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
    local sender=$1 sig=$2 arg='' held=''
    shift 2; refs=()
    local values=()
    while (($#)); do if [[ $1 == --arg ]]; then values+=("$2"); shift 2; else shift; fi; done
    case "$sig" in
      approveRelease*) arg=${values[1]:-}; held=$arg;;
      removeRelease*) arg=${values[1]:-};;
      reject\(*) held=${values[1]:-};;
      hold\(*) held=${values[0]:-};;
      gate\(*|bookNative*) arg=${values[0]:-}; refs+=(--box "b64:$(booking_box "$sender")");;
      cancel\(\)void) refs+=(--box "b64:$(booking_box "$sender")");;
    esac
    if [[ -n $arg ]]; then refs+=(--box "b64:$(release_box "$(jq -r . <<< "$arg")")"); fi
    if [[ -n $held ]]; then refs+=(--box "b64:$(hold_box "$(jq -r . <<< "$held")")"); fi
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
