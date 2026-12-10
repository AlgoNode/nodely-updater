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
    if [[ ${count_calendar:-false} == true ]]; then
        if ((permit_weight>1000000 && permit_weight<=1100000)); then
            ((permit_start>0 && permit_end>permit_start && permit_end<=permit_start+300 &&
                (permit_end-1)/3600==permit_start/3600)) || die 'invalid small booking window'
        else
            ((permit_start>0 && permit_start%300==0 && permit_end==permit_start+300 && permit_weight>0 && permit_weight<=100000)) || die 'invalid booking window'
        fi
    else
        ((permit_start>0 && ((permit_weight<=10000 && permit_end==0) ||
            (permit_weight>10000 && permit_weight<=100000 && permit_end==permit_start+300 && permit_start%300==0)))) || die 'invalid booking window'
    fi
}
# Every grant lookup uses the same source and round as the permit. The ordered
# IDs and complete records also identify the authorization in recovery snapshots.
delegated_candidate() {
    local reader=$1 key slots='' subject member_keys owner delegate_hex grant_scope ids state
    local offset i name expires grant summary='' record members_hex scope_input expected_size count
    members_hex=$(cut -f1 "$tmp/members" | address_hex | LC_ALL=C sort | tr -d '\n')
    member_keys=$members_hex
    count=$((${#member_keys}/64))
    if [[ -n ${reti_validator:-} ]]; then
        local registry registry_state
        registry=$(jq -er '.params."global-state"[]|select(.key=="cmVnaXN0cnk=" and .value.type==2)|.value.uint|select(.>0)' "$tmp/app") || die 'invalid reti registry'
        key="72$(word_hex "$reti_validator")$(word_hex "$reti_node")"
        box_read "$reader" "$registry" "76$(word_hex "$reti_validator")" "$tmp/reti-registry" || return 2
        registry_state=$(cat "$tmp/reti-registry")
        [[ ${#registry_state} -ge 464 && ${registry_state:0:16} == "$(word_hex "$reti_validator")" ]] || die 'invalid reti registry record'
        offset=$((${#registry_state}-384+(reti_node-1)*48))
        slots=${registry_state:offset:48}; owner=${registry_state:16:64}
        member_keys=$owner; count=1; expected_size=576
    else
        key="6e$(unhex "$member_keys" | openssl dgst -sha256 -r | cut -d' ' -f1)"
        expected_size=$((400+64*count))
    fi
    scope_input="$key$slots"
    if [[ -n $slots ]]; then scope_input+=$(unhex "$members_hex" | openssl dgst -sha256 -r | cut -d' ' -f1); fi
    grant_scope=$({ printf NodeUp/v1; unhex "$(word_hex "$app")$scope_input"; } | openssl dgst -sha256 -r | cut -d' ' -f1)
    box_read "$reader" "$app" "$key" "$tmp/delegated-permit" || return 2
    state=$(cat "$tmp/delegated-permit")
    # A previous booking may still name a revoked grant. Installation checks
    # the operator's configured grants. A scheduled poll checks the booked IDs.
    if [[ ${action:-} == scheduler-preflight || ${action:-} == booking-request || ${action:-} == enroll ]] && jq -e '(.delegation_grants // []) != []' "$config" >/dev/null; then
        state=''
    fi
    if [[ -n $state ]]; then
        [[ ${#state} == "$expected_size" ]] || die 'malformed delegated permit'
        if [[ -n ${reti_validator:-} ]]; then
            [[ ${state:336:48} == "$slots" && ${state:384:64} == "$owner" ]] || return 0
            offset=448
        else offset=336; fi
        delegate_hex=${state:offset:64}; ids=${state:offset+64}
    else
        [[ ${action:-} == scheduler-preflight || ${action:-} == booking-request || ${action:-} == enroll ]] || return 0
        ids=$(jq -er '(.delegation_grants // []) | select(type=="array" and all(.[];type=="string" and test("^[0-9a-f]{64}\\z"))) | join("")' "$config") || die 'invalid configured delegation grants'
        [[ ${#ids} == $((64*count)) ]] || return 0
        delegate_hex=''
    fi
    for ((i=0;i<count;i++)); do
        name=${ids:i*64:64}; subject=${member_keys:i*64:64}
        box_read "$reader" "$delegation" "$name" "$tmp/grant" || return 2
        record=$(cat "$tmp/grant")
        [[ ${#record} == 210 && ${record:0:64} == "$subject" && ${record:128:64} == "$grant_scope" &&
           ${record:208:2} == 01 && ${record:192:4} == 0000 ]] || return 0
        expires=$((16#${record:192:16}))
        ((expires >= round)) || return 0
        [[ -n $delegate_hex ]] || delegate_hex=${record:64:64}
        [[ ${record:64:64} == "$delegate_hex" ]] || return 0
        summary+="$name$record"
    done
    printf '%s\n' "$key $delegate_hex $summary" > "$tmp/enrolled"
    [[ -n $state ]] || return 0
    [[ ${state:208:16} == "$(word_hex "$cycle")" && ${state:192:4} == 0000 ]] || return 0
    expires=$((16#${state:192:16})); ((expires>=round && cycle%2==0)) || return 0
    printf '%s\t%s\t%s\t%s\t%s\n' "$(unhex "${state:0:64}" | openssl base64 -A)" \
        "$(unhex "${state:64:128}" | openssl base64 -A)" "$key-$delegate_hex-$summary" "$expires" \
        "$(unhex "${state:224:112}" | openssl base64 -A)" >> "$tmp/pending"
}
verify_bookings() {
    local reader=$1 t b owner expiry encoded digest release proposal scope permit_scope permit_start permit_end permit_weight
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
        [[ $scope == "$permit_scope" ]] || continue
        # Compare as integers, without multiplying a network-sized balance.
        local limit=$permit_weight
        local exclusive=0
        if ((limit>1000000)); then limit=$((limit-1000000)); exclusive=1
        elif [[ ${count_calendar:-false} != true ]] && ((limit<=10000)); then limit=10000; fi
        local remainder=$((supply%1000000*limit))
        local maximum=$((supply/1000000*limit+remainder/1000000))
        if ((exclusive && remainder%1000000==0)); then maximum=$((maximum-1)); fi
        if ((total>maximum)); then
            if ((exclusive)); then
                printf 'Booking skipped: current stake reaches or exceeds the small-validator threshold of %s millionths of online stake.\n' "$limit" >&2
                continue
            fi
            printf 'Booking skipped: current stake exceeds the authorized share of %s millionths of online stake.\n' "$limit" >&2
            continue
        fi
        box_read "$reader" "$app" "74$digest" "$tmp/approval-box" || return 2
        release=$(cat "$tmp/approval-box"); [[ $release == "$(hex_b64 "$b")" && ${#release} -eq 128 ]] || continue
        proposal=-
        if [[ ${proposals:-false} == true ]]; then
            box_read "$reader" "$app" "70${release:64:64}" "$tmp/proposal-box" || return 2
            proposal=$(cat "$tmp/proposal-box")
        fi
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$t" "$b" "$owner" "$expiry" "$permit_start" "$permit_end" "$encoded" "$total/$supply" "$proposal" >> "$tmp/gates"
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
