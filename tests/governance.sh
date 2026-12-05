# shellcheck shell=bash
# Shared ABI arguments for private-ledger tests. app_state reads the selected app from algod.
state_field() {
    app_state | jq -er --arg key "$1" --arg field "$2" '.params."global-state"[] | select(.key==$key) | .value[$field]'
}
sequence() { state_field c2VxdWVuY2U= uint; }
consent_arg() { state_field Y29uc2VudA== bytes | jq -R .; }
# goal's box references are assembled on the signing workstation.
release_box() { { printf t; printf '%s' "$1" | openssl base64 -A -d; } | openssl base64 -A; }
booking_box() { { printf b; printf '%s======' "$1" | base32 -d | head -c 32; } | openssl base64 -A; }
approval_arg() {
    local encoded value
    encoded=$(release_box "${1#b64:}" | jq -sRr @uri)
    value=$(api "/v2/applications/$app/box?name=b64:$encoded" | jq -er .value) || return 1
    printf '%s' "$value" | openssl base64 -A -d | head -c 32 | openssl base64 -A | jq -Rs .
}
# Populate refs for the method-specific resources without changing its signed arguments.
method_refs() {
    local sender=$1 sig=$2 arg=''
    shift 2; refs=()
    local values=()
    while (($#)); do if [[ $1 == --arg ]]; then values+=("$2"); shift 2; else shift; fi; done
    case "$sig" in
      approveRelease*|removeRelease*) arg=${values[1]:-};;
      gate\(*|bookNative*) arg=${values[0]:-}; refs+=(--box "b64:$(booking_box "$sender")");;
      cancel\(\)void) refs+=(--box "b64:$(booking_box "$sender")");;
    esac
    if [[ -n $arg ]]; then refs+=(--box "b64:$(release_box "$(jq -r . <<< "$arg")")"); fi
}
gate_abi='gate(byte[32],byte[32],byte[32],uint64)void'
approve_abi='approveRelease(uint64,byte[32],byte[32])void'
remove_abi='removeRelease(uint64,byte[32])void'
