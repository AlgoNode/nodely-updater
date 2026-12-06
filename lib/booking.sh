# shellcheck shell=bash
# Read-only booking and public account encodings. Sourced by ledger.sh.
# Convert base32 account addresses into the 32-byte public key, ignoring the checksum.
address_hex() {
    awk 'BEGIN{alphabet="ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"}
      length($0)!=58 {exit 1}
      {v=0; bits=0; n=0; for(i=1;i<=52;i++) {
        digit=index(alphabet,substr($0,i,1))-1; if(digit<0)exit 1
        v=v*32+digit; bits+=5
        if(bits>=8){bits-=8; if(++n<=32)printf "%02x",int(v/(2^bits)); v%=2^bits}
      } print ""}'
}
unhex() { local escaped; escaped=$(printf '%s' "$1" | sed 's/../\\x&/g'); printf '%b' "$escaped"; }
word_hex() { printf '%016x' "$1"; }
box_read() {
    local reader=$1 id=$2 key=$3 dest=$4 encoded
    encoded=$(unhex "$key" | openssl base64 -A | jq -sRr @uri)
    "$reader" "/v2/applications/$id/box?name=b64:$encoded" "$dest.json" box || return 2
    if jq -e 'has("value")' "$dest.json" >/dev/null; then
        jq -e --argjson r "$round" --arg name "$(unhex "$key" | openssl base64 -A)" \
          '.round==$r and .name==$name and (.value|type=="string")' "$dest.json" >/dev/null || return 2
        jq -r .value "$dest.json" | openssl base64 -d -A | od -An -v -tx1 | tr -d ' \n' > "$dest"
    else : > "$dest"; fi
}
# Decode only the defined fixed-size receipt. Its on-chain weight is measured in millionths.
parse_permit() {
    local value=$1
    [[ $value =~ ^[0-9a-f]{112}$ && ${value:64:6} == 000000 && ${value:80:6} == 000000 && ${value:96:8} == 00000000 ]] || die 'malformed booking'
    permit_scope=${value:0:64}; permit_start=$((16#${value:64:16})); permit_end=$((16#${value:80:16})); permit_weight=$((16#${value:96:16}))
    ((permit_start>0 && ((permit_weight<=10000 && permit_end==0) ||
        (permit_weight>10000 && permit_weight<=100000 && permit_end==permit_start+300 && permit_start%300==0)))) || die 'invalid booking window'
}
reti_candidate() {
    local reader=$1 key permit state registry account_hex slots slot_offset cycle_hex expiry_hex
    registry=$(jq -er '.params."global-state"[]|select(.key=="cmVnaXN0cnk=" and .value.type==2)|.value.uint|select(.>0)' "$tmp/app") || die 'invalid reti registry'
    key="72$(word_hex "$reti_validator")$(word_hex "$reti_node")"
    box_read "$reader" "$app" "$key" "$tmp/reti-permit" || return 2
    state=$(cat "$tmp/reti-permit"); [[ -n $state ]] || return 0
    [[ ${#state} == 448 && $state != *[!a-f0-9]* ]] || die 'malformed reti consent'
    box_read "$reader" "$registry" "76$(word_hex "$reti_validator")" "$tmp/reti-registry" || return 2
    local config; config=$(cat "$tmp/reti-registry")
    [[ ${#config} -ge 464 && ${config:0:16} == "$(word_hex "$reti_validator")" ]] || die 'invalid reti registry record'
    slot_offset=$((${#config}-384+(reti_node-1)*48)); slots=${config:slot_offset:48}; account_hex=${config:16:64}
    [[ $slots == "${state:336:48}" && $account_hex == "${state:384:64}" ]] || return 0
    expiry_hex=${state:192:16}; cycle_hex=${state:208:16}
    [[ $cycle_hex == "$(word_hex "$cycle")" && ${expiry_hex:0:4} == 0000 ]] || return 0
    ((16#$expiry_hex >= round && cycle%2==0)) || return 0
    permit=${state:224:112}
    printf '%s\t%s\t%s\t%s\t%s\n' "$(unhex "${state:0:64}" | openssl base64 -A)" \
      "$(unhex "${state:64:128}" | openssl base64 -A)" "reti-$reti_validator-$reti_node-$account_hex-$slots" \
      "$((16#$expiry_hex))" "$(unhex "$permit" | openssl base64 -A)" >> "$tmp/pending"
}
verify_bookings() {
    local reader=$1 t b owner expiry encoded digest release scope permit_scope permit_start permit_end permit_weight
    local key total=0 balance supply
    : > "$tmp/gates"
    [[ -s $tmp/pending && -s $tmp/members ]] || return 0
    scope=$(cut -f1 "$tmp/members" | address_hex | LC_ALL=C sort | tr -d '\n')
    scope=$(unhex "$scope" | openssl dgst -sha256 -r | cut -d' ' -f1)
    "$reader" /v2/ledger/supply "$tmp/supply"
    supply=$(jq -er --argjson r "$round" 'select(.current_round==$r)|."online-stake"|select(type=="number" and floor==. and .>0 and .<=10000000000000000) | if .>9007199254740991 then .-2 else . end' "$tmp/supply") || return 2
    while IFS=$'\t' read -r key balance; do total=$((total+balance)); done < "$tmp/members"
    while IFS=$'\t' read -r t b owner expiry encoded; do
        digest=$(hex_b64 "$t"); hex64 "$digest" || die 'malformed target'
        parse_permit "$(hex_b64 "$encoded")"
        ((permit_end==0 || permit_end>ledger_time)) || continue
        if [[ $scope != "$permit_scope" ]]; then
            [[ -z ${reti_validator:-} && $permit_weight -le 10000 ]] || continue
            local single
            single=$(printf '%s\n' "$owner" | address_hex)
            [[ $(unhex "$single" | openssl dgst -sha256 -r | cut -d' ' -f1) == "$permit_scope" ]] || continue
        fi
        # Compare as integers, without multiplying a network-sized balance.
        local limit=$permit_weight
        ((limit>10000)) || limit=10000
        ((total <= (supply/1000000)*limit+((supply%1000000)*limit)/1000000)) || continue
        box_read "$reader" "$app" "74$digest" "$tmp/approval-box" || return 2
        release=$(cat "$tmp/approval-box"); [[ $release == "$(hex_b64 "$b")" && ${#release} -eq 128 ]] || continue
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$t" "$b" "$owner" "$expiry" "$permit_start" "$permit_end" "$encoded" "$total/$supply" >> "$tmp/gates"
    done < "$tmp/pending"
}
# The final stop must lie inside one individual permit, using both the checked
# ledger timestamp and the local clock. Never fill a gap between two windows.
booking_open() {
    local now=$1 ts=$2 gates=$3 t b owner expiry start end rest
    while IFS=$'\t' read -r t b owner expiry start end rest; do
        if ((now>=start && ts>=start && (end==0 || (now<end && ts<end)))); then return 0; fi
    done < "$gates"
    return 1
}
