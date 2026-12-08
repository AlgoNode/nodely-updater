# Build only unsigned transactions. The delegate can inspect them on a separate signer.
build_booking_request() {
    local target=$booking_target key delegate_key summary delegate record id grants='' members_hex consent binding
    local deposit=0 index registry fee gate_address permit bytes method account asset slots offset parent stage
    local refs=() args=()
    [[ -z $sync_problem && -s $tmp/enrolled ]] || die 'booking requires a synchronized local node and live grants for every member'
    [[ $round -lt $booking_expiry && $booking_expiry -le $((round+60000)) && $(( $(cat "$tmp/cycle")%2 )) == 0 ]] || die 'gate paused or booking expiry outside the next 60000 rounds'
    read -r key delegate_key summary < "$tmp/enrolled"
    delegate=$(delegation_address "$delegate_key")
    consent=$(jq -er '.params."global-state"[]|select(.key=="Y29uc2VudA==")|.value.bytes' "$tmp/app")
    registry=$(jq -er '.params."global-state"[]|select(.key=="ZGVsZWdhdGlvbg==")|.value.uint' "$tmp/app")
    refs=(--access --foreign-app "$registry")
    box_read api "$app" "74$target" "$tmp/release" || die 'release changed during booking preparation, retry'
    binding=$(cat "$tmp/release"); [[ ${#binding} == 128 ]] || die 'target has no current release approval'
    args=(--arg "$(abi_bytes "$target")" --arg "$(abi_bytes "${binding:0:64}")" --arg "\"$consent\"" --arg "$booking_expiry")
    members_hex=$(cut -f1 "$tmp/members" | address_hex | LC_ALL=C sort | tr -d '\n')
    if [[ $count_calendar == true && $booking_priority == false && $booking_window == 0 && $terminal == true ]]; then
        local keypress mark
        while :; do
            mark=' '; [[ $booking_priority == false ]] || mark=x
            printf '\r[%s] Priority upgrade (small validators, current UTC hour). Space toggles, Enter confirms, q cancels. ' "$mark" >&2
            IFS= read -rsn1 keypress || die 'booking cancelled'
            case $keypress in ' ') if [[ $booking_priority == true ]]; then booking_priority=false; else booking_priority=true; fi;;
                ''|$'\r') break;; q|Q) die 'booking cancelled';; esac
        done
        printf '\n' >&2
    fi
    if [[ $booking_priority == true ]]; then
        [[ $count_calendar == true ]] || die 'priority requires a gate with a small-validator calendar'
        booking_window=1
        printf 'Priority upgrade requested in the current UTC hour. A full hour rejects the request.\n'
    fi
    printf 'Gate %s, delegate %s, SHA-256 %s, expiry round %s, requested window %s (0 = earliest, 1 = priority)\n' "$app" "$delegate" "$target" "$booking_expiry" "$booking_window"
    while IFS=$'\t' read -r account _; do printf 'Participation account %s\n' "$account"; refs+=(--app-account "$account"); done < "$tmp/members"
    for ((index=0;index<${#summary};index+=274)); do
        id=${summary:index:64}; record=${summary:index+64:210}
        ((booking_expiry<=16#${record:192:16})) || die 'booking would outlive a delegation grant'
        printf 'Owner %s, grant %s\n' "$(delegation_address "${record:0:64}")" "$(delegation_address "$id")"
        refs+=(--box "$registry,b64:$(booking_b64 "$id")"); grants+=$id
    done
    if [[ -n ${reti_validator:-} ]]; then
        local reti registry_state
        reti=$(jq -er '.params."global-state"[]|select(.key=="cmVnaXN0cnk=")|.value.uint' "$tmp/app")
        registry_state=$(cat "$tmp/reti-registry"); offset=$(("${#registry_state}"-384+(reti_node-1)*48)); slots=${registry_state:offset:48}
        refs+=(--foreign-app "$reti" --box "$reti,b64:$(booking_b64 "76$(word_hex "$reti_validator")")")
        args+=(--arg "$reti_validator" --arg "$reti_node" --arg "$(abi_bytes "$slots")" --arg "$(abi_bytes "$grants")")
        method='bookReti(byte[32],byte[32],byte[32],uint64,uint64,uint64,byte[24],byte[32],uint64)void'
        bytes=288
        printf 'Réti validator %s, node %s, pool slots %s\n' "$reti_validator" "$reti_node" "$slots"
    else
        method='bookNative(byte[32],byte[32],byte[32],uint64,byte[],byte[],uint64)void'
        args+=(--arg "$(abi_bytes "$members_hex")" --arg "$(abi_bytes "$grants")")
        bytes=$((200+${#grants}/2))
    fi
    args+=(--arg "$booking_window")
    for asset in "74$target" "$key" "62$key"; do refs+=(--box "b64:$(booking_b64 "$asset")"); done
    refs+=(--box str:calendar)
    permit=$(cat "$tmp/delegated-permit")
    if [[ -z $permit ]]; then deposit=$((2500+400*(${#key}/2+bytes))); fi
    api /v2/transactions/params "$tmp/terms"
    fee=$(jq -er --arg g "$genesis" 'select(."genesis-hash"==$g)|."min-fee"|select(type=="number" and .>0 and floor==. and .<=1000000)' "$tmp/terms") || die 'invalid network fee'
    gate_address=$(delegation_address "$({ printf appID; unhex "$(word_hex "$app")"; } | openssl dgst -sha512-256 -r | cut -d' ' -f1)")
    printf 'Permit deposit %s microAlgos to %s, application call fee %s microAlgos\n' "$deposit" "$gate_address" "$((257*fee))"
    if ((EUID==0)); then trusted_path "$bin/goal"; fi
    delegation_goal app method --from "$delegate" --app-id "$app" --method "$method" "${args[@]}" "${refs[@]}" --fee "$((257*fee))" --out "$tmp/book"
    if ((deposit)); then
        delegation_goal clerk send -f "$delegate" -t "$gate_address" -a "$deposit" --fee "$fee" --out "$tmp/rent"
        cat "$tmp/rent" "$tmp/book" > "$tmp/members.tx"
        delegation_goal clerk group -i "$tmp/members.tx" -o "$tmp/output.tx"
    else cp "$tmp/book" "$tmp/output.tx"; fi
    parent=$(dirname -- "$booking_output")
    if ((EUID==0)); then trusted_path "$parent"; fi
    [[ ! -e $booking_output && ! -L $booking_output ]] || die 'output path already exists'
    stage=$(mktemp "$parent/.nodeup-booking.XXXXXXXX")
    if ! cp "$tmp/output.tx" "$stage" || ! ln "$stage" "$booking_output"; then rm -f "$stage"; die 'could not create unsigned transaction file'; fi
    rm -f "$stage"
    printf 'Unsigned transaction file %s\n' "$booking_output"
}
booking_b64() { unhex "$1" | openssl base64 -A; }
abi_bytes() { printf '"%s"' "$(booking_b64 "$1")"; }
