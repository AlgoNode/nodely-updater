# shellcheck shell=bash
# Shared ABI arguments for private-ledger tests. app_state reads the selected app from algod.
state_field() {
    app_state | jq -er --arg key "$1" --arg field "$2" '.params."global-state"[] | select(.key==$key) | .value[$field]'
}
sequence() { state_field c2VxdWVuY2U= uint; }
consent_arg() { state_field Y29uc2VudA== bytes | jq -R .; }
approval_arg() {
    local binding
    binding=$(state_field "${1#b64:}" bytes) || return 1
    printf '%s' "$binding" | openssl base64 -A -d | head -c 32 | openssl base64 -A | jq -Rs .
}
gate_abi='gate(byte[32],byte[32],byte[32],uint64)void'
approve_abi='approveRelease(uint64,byte[32],byte[32])void'
remove_abi='removeRelease(uint64,byte[32])void'
