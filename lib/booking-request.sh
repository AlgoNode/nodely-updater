# Build only unsigned transactions. The delegate can inspect them on a separate signer.
# The validator's permit key, its delegate, grants and the references and rents shared by every request.
request_context() {
    local id record index offset registry_state reti bytes
    [[ -z $sync_problem && -s $tmp/enrolled ]] || die 'booking requires a synchronized local node and live grants for every member'
    read -r key delegate_key summary < "$tmp/enrolled"
    delegate=$(delegation_address "$delegate_key")
    registry=$(jq -er '.params."global-state"[]|select(.key=="ZGVsZWdhdGlvbg==")|.value.uint' "$tmp/app")
    refs=(--access --foreign-app "$registry"); grants=''; args=()
    members_hex=$(cut -f1 "$tmp/members" | address_hex | LC_ALL=C sort | tr -d '\n')
    while IFS=$'\t' read -r account _; do printf 'Participation account %s\n' "$account"; refs+=(--app-account "$account"); done < "$tmp/members"
    for ((index=0;index<${#summary};index+=274)); do
        id=${summary:index:64}; record=${summary:index+64:210}
        [[ -z $booking_expiry ]] || ((booking_expiry<=16#${record:192:16})) || die 'booking would outlive a delegation grant'
        printf 'Owner %s, grant %s\n' "$(delegation_address "${record:0:64}")" "$(delegation_address "$id")"
        refs+=(--box "$registry,b64:$(booking_b64 "$id")"); grants+=$id
    done
    if [[ -n ${reti_validator:-} ]]; then
        reti=$(jq -er '.params."global-state"[]|select(.key=="cmVnaXN0cnk=")|.value.uint' "$tmp/app")
        registry_state=$(cat "$tmp/reti-registry"); offset=$((${#registry_state}-384+(reti_node-1)*48)); slots=${registry_state:offset:48}
        refs+=(--foreign-app "$reti" --box "$reti,b64:$(booking_b64 "76$(word_hex "$reti_validator")")")
        printf 'Réti validator %s, node %s, pool slots %s\n' "$reti_validator" "$reti_node" "$slots"
        bytes=288
    else
        bytes=$((200+${#grants}/2))
    fi
    for id in "$key" "62$key"; do refs+=(--box "b64:$(booking_b64 "$id")"); done
    refs+=(--box str:calendar)
    # A format gate's permit has a kind byte, and its rent with the receipt b||key is paid while the receipt is absent.
    permit_rent=0
    if [[ -n ${gate_format:-} ]]; then
        # A newer round here is the caller's to handle (round_moved): every value must come from one round.
        if ! box_read api "$app" "62$key" "$tmp/receipt"; then round_moved=true; return 0; fi
        # Format 4 receipts also hold the payer and the box rent it paid (56 bytes, 16 before).
        [[ -s $tmp/receipt ]] || permit_rent=$((5000+400*(${#key}+bytes+1+(gate_format>=4 ? 57 : 17))))
    elif [[ -z $(cat "$tmp/delegated-permit") ]]; then
        permit_rent=$((2500+400*(${#key}/2+bytes)))
    fi
    marker_refs=()
    if ((${gate_format:-0} >= 3)); then
        local marker_rent=16100
        if [[ -n ${reti_validator:-} ]]; then
            refs+=(--box "b64:$(booking_b64 "6d$key")")
        else
            marker_rent=$((22100 * ${#members_hex} / 64))
            for ((index=0;index<${#members_hex};index+=64)); do
                marker_refs+=(--box "b64:$(booking_b64 "6d${members_hex:index:64}")")
            done
            # A four- or five-member call needs a second transaction for markers.
            if ((${#members_hex} <= 3*64)); then refs+=("${marker_refs[@]}"); marker_refs=(); fi
        fi
        if ((permit_rent)); then permit_rent=$((permit_rent+marker_rent)); fi
    fi
    api /v2/transactions/params "$tmp/terms"
    fee=$(jq -er --arg g "$genesis" 'select(."genesis-hash"==$g)|."min-fee"|select(type=="number" and .>0 and floor==. and .<=1000000)' "$tmp/terms") || die 'invalid network fee'
    gate_address=$(delegation_address "$({ printf appID; unhex "$(word_hex "$app")"; } | sha512_256)")
}
# Write [resources +] [deposit payment +] application call as one unsigned group.
write_unsigned_group() {
    local method=$1 deposit=$2 call_fee=$3 parent stage
    if ((EUID==0)); then trusted_path "$bin/goal"; fi
    delegation_goal app method --from "$delegate" --app-id "$app" --method "$method" "${args[@]}" "${refs[@]}" --fee "$call_fee" --out "$tmp/book"
    # Keep any rent payment immediately before the action that checks it.
    local group=()
    if ((${#marker_refs[@]})); then
        delegation_goal app method --from "$delegate" --app-id "$app" --method 'resources()void' --access "${marker_refs[@]}" --fee "$fee" --out "$tmp/markers"
        group+=("$tmp/markers")
        printf 'Additional box references in a resources call, fee %s microAlgos\n' "$fee"
    fi
    if ((deposit)); then
        delegation_goal clerk send -f "$delegate" -t "$gate_address" -a "$deposit" --fee "$fee" --out "$tmp/rent"
        group+=("$tmp/rent")
    fi
    if ((${#group[@]})); then
        cat "${group[@]}" "$tmp/book" > "$tmp/members.tx"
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
# The release this booking names, verified for this platform as an installation would verify it, before a
# calendar slot is spent: manifest entry, newer version, proposal, whitelist, the GitHub record for an early
# release and the pinned Algorand signature for a binary-only release or a signed early release. Files already
# in the updater's cache are reused after their hash check; everything else is fetched into scratch space.
verify_booking_release() {
    local manifest=$1 flags=$2 proposal=$3 saved=$state reason=''
    # Scratch copies of every name the checks write: the caller's gates, state and target stay untouched.
    local tmp=$tmp/verify
    local state=$tmp/state target=$booking_target newver sum artifact name
    local cache=$state/cache
    mkdir -p "$cache" "$state/official-records-v1"
    if [[ -r $saved/official-records-v1 ]]; then cp "$saved"/official-records-v1/*.json "$state/official-records-v1/" 2>/dev/null || :; fi
    if [[ -r $saved/cache/$manifest ]]; then cp "$saved/cache/$manifest" "$cache/" 2>/dev/null || :; fi
    fetch "$manifest" "$(jq -c --arg m "$manifest" '[.manifest_mirrors[]|rtrimstr("/")+"/"+$m+".json"]' "$config")" 1048576
    jq -se --arg k "$platform-$arch-$adapter" 'select(length==1)|.[0]|select(.schema==1)|.artifacts[$k] // error("missing platform")' "$cache/$manifest" > "$tmp/item" ||
        die 'the manifest has no entry for this platform'
    jq -e --arg t "$booking_target" --arg old "$version" '.algod_sha256==$t and .channel=="stable" and (.version|test("^[0-9]+\\.[0-9]+\\.[0-9]+\\z")) and
        ((.version|split(".")|map(tonumber))>($old|split(".")|map(tonumber)))' "$tmp/item" >/dev/null || die 'release mismatch or downgrade'
    newver=$(jq -er .version "$tmp/item")
    printf '\t\t\t\t\t\t\t\t%s\n' "$proposal" > "$tmp/gates"
    check_proposal "$newver"
    source_paths "$platform-$arch-$adapter" "$newver"
    local pinned_reason record_source
    release_checks "$flags" "$booking_mode"; reason=$pinned_reason
    if [[ -n $reason ]]; then pinned_ready "$reason"; fi
    official_record "$record_source"
    if [[ -n $reason ]]; then
        sum=$(jq -er .sha256 "$tmp/item")
        for name in "$sum" "$(jq -r '.signature.sha256' "$tmp/item")"; do
            if [[ -r $saved/cache/$name ]]; then cp "$saved/cache/$name" "$cache/" 2>/dev/null || :; fi
        done
        fetch "$sum" "$(jq -c .urls "$tmp/item")" 536870912 asset; artifact=$cache/$sum
        verify_pinned_signature "$reason"
    fi
    printf 'Verified %s %s for %s\n' "${reason:-release}" "$newver" "$platform-$arch-$adapter"
}
# The request context and the gate's release records at the decision round. A read answered at a newer round sets
# round_moved and stops; build_booking_request then repeats the decision and every read.
booking_snapshot() {
    request_context
    [[ $round_moved == false ]] || return 0
    [[ $round -lt $booking_expiry && $booking_expiry -le $((round+60000)) && $(( $(cat "$tmp/cycle")%2 )) == 0 ]] || die 'gate paused or booking expiry outside the next 60000 rounds'
    consent=$(jq -er '.params."global-state"[]|select(.key=="Y29uc2VudA==")|.value.bytes' "$tmp/app")
    if ! box_read api "$app" "74$target" "$tmp/release"; then round_moved=true; return 0; fi
    release=$(cat "$tmp/release")
    if [[ $booking_mode == 1 ]]; then
        # Early (mode 1): no majority approval yet, an open early record and the approval argument zero.
        [[ -n ${gate_format:-} ]] || die 'this gate has no early releases'
        [[ -z $release ]] || die 'release approved, book it without --early'
        if ! box_read api "$app" "65$target" "$tmp/early"; then round_moved=true; return 0; fi
        early=$(cat "$tmp/early"); early_open "$early" || die 'release not open early'
        manifest=${early:0:64}; flags=$((16#${early:64:2}))
        [[ -z $booking_manifest || $booking_manifest == "$manifest" ]] || die 'the attesters vouched for another manifest'
        approval=$(printf '%064d' 0)
        refs+=(--box "b64:$(booking_b64 "65$target")")
    else
        [[ ${#release} == $((${gate_format:+66}+128)) ]] || die 'target has no current release approval'
        manifest=${release:64:64}; approval=${release:0:64}
        if [[ -n ${gate_format:-} ]]; then flags=$((16#${release:128:2})); fi
        if ((flags & 4)); then [[ $booking_mode == 2 ]] || die 'binary-only release needs --binary-only'
        else [[ $booking_mode == 0 ]] || die 'release is not binary-only'; fi
    fi
    if ((booking_mode)); then
        if ! box_read api "$app" "70$manifest$(printf '%02x' "$flags")" "$tmp/proposal"; then round_moved=true; return 0; fi
    fi
}
build_booking_request() {
    local target release early manifest flags approval deposit method attempt round_moved
    local key delegate_key delegate summary registry refs marker_refs grants args members_hex slots permit_rent fee gate_address
    if [[ $booking_mode == 2 ]] && [[ -n $(pinned_verification_problem) ]]; then
        die "binary-only release needs gpgv and the pinned Algorand keyring ($(pinned_verification_problem))"
    fi
    # Every value the request uses comes from one round. A block between two reads makes a read answer at a newer
    # round: the decision and all reads are then repeated at the new round, a bounded number of times.
    for attempt in 1 2 3 4 5; do
        if ((attempt > 1)); then
            printf 'Ledger advanced during booking preparation; reading again at a new round (attempt %s of 5)\n' "$attempt" >&2
            decision
        fi
        target=$booking_target; flags=0; round_moved=false
        booking_snapshot
        [[ $round_moved == true ]] || break
        ((attempt < 5)) || die 'release changed during booking preparation, retry'
    done
    if ((booking_mode)); then verify_booking_release "$manifest" "$flags" "$(cat "$tmp/proposal")"; fi
    if [[ $booking_mode == 2 ]]; then binary_only_acknowledgement; fi
    refs+=(--box "b64:$(booking_b64 "74$target")")
    args=(--arg "$(abi_bytes "$target")" --arg "$(abi_bytes "$approval")" --arg "\"$consent\"" --arg "$booking_expiry")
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
    # The gate refuses a manual booking whose expiry round comes before its window ends, counting a round as
    # 2 seconds. A requested hour ends by the next UTC hour; the earliest window is chosen on-chain.
    if ((booking_window >= 3600)); then
        local minimum=$((round + (booking_window + 3600 - ledger_time + 1) / 2))
        ((booking_expiry >= minimum)) || die "booking expiry ends before the requested window; use at least round $minimum"
    fi
    printf 'Gate %s, delegate %s, SHA-256 %s, expiry round %s, requested window %s (0 = earliest, 1 = priority), booking mode %s (0 normal, 1 early, 2 binary-only)\n' \
        "$app" "$delegate" "$target" "$booking_expiry" "$booking_window" "$booking_mode"
    if [[ -n ${reti_validator:-} ]]; then
        args+=(--arg "$reti_validator" --arg "$reti_node" --arg "$(abi_bytes "$slots")" --arg "$(abi_bytes "$grants")")
        method='bookReti(byte[32],byte[32],byte[32],uint64,uint64,uint64,byte[24],byte[32],uint64)void'
    else
        method='bookNative(byte[32],byte[32],byte[32],uint64,byte[],byte[],uint64)void'
        args+=(--arg "$(abi_bytes "$members_hex")" --arg "$(abi_bytes "$grants")")
    fi
    args+=(--arg "$booking_window")
    # A format gate takes the booking mode and stores it as the permit's kind byte.
    if [[ -n ${gate_format:-} ]]; then method=${method/uint64)void/uint64,uint8)void}; args+=(--arg "$booking_mode"); fi
    deposit=$permit_rent
    printf 'Permit deposit %s microAlgos to %s, application call fee %s microAlgos\n' "$deposit" "$gate_address" "$((257*fee))"
    write_unsigned_group "$method" "$deposit" "$((257*fee))"
}
# The acknowledgement a binary-only booking needs (section 10): the warning, and at a terminal the typed word yes.
binary_only_acknowledgement() {
    printf 'BINARY ONLY: the source code of this critical release is not public yet; Algorand-signed; approved by the admin majority\n'
    if [[ $terminal == true && -t 0 ]]; then
        local reply
        printf 'Type yes to book it: ' >&2
        IFS= read -r reply || reply=''
        [[ $reply == yes ]] || die 'booking cancelled'
    fi
}
# setLevel for set-level and decline-release: the level, this platform's bit and the declined binary. A new level
# record is paid with this group, and so are the permit and its receipt while the key has no receipt. The grants
# are the configured ones (delegated_candidate). Lowering to manual keeps a declined binary, so a later raise
# still refuses it; the level record is deleted only at level manual with nothing declined.
build_level_request() {
    local key delegate_key delegate summary registry refs marker_refs grants args members_hex slots permit_rent fee gate_address
    local level declined platform_bit lkey current deposit=0 level_rent=0 names=(manual critical no-consensus all) zero permit problem
    [[ -n ${gate_format:-} ]] || die 'this gate has no automatic upgrades'
    local round_moved=false
    booking_expiry=''
    request_context
    [[ $round_moved == false ]] || die 'ledger moved during preparation, retry'
    zero=$(printf '%064d' 0)
    lkey=6c$key
    box_read api "$app" "$lkey" "$tmp/level-now" || die 'level record changed during preparation, retry'
    current=$(cat "$tmp/level-now")
    platform_bit=$(jq -er --arg k "$platform-$arch-$adapter" '.platform_index[$k] | select(type=="number" and floor==. and .>=0 and .<64)' "$policy") ||
        die 'this platform has no automatic upgrade index in the local whitelist'
    if [[ $action == decline-release ]]; then
        [[ -n $current ]] || die 'no automatic level: run set-level first'
        level=$((16#${current:0:2})); declined=$booking_target
    else
        level=$level_number; declined=${current:4:64}; [[ -n $declined ]] || declined=$zero
    fi
    if [[ -z $current ]] && ! [[ $level == 0 && $declined == "$zero" ]]; then
        level_rent=$((2500+400*(${#lkey}/2+99+${#grants}/2)))
        deposit=$((level_rent+permit_rent))
    fi
    if [[ -n ${reti_validator:-} ]]; then
        args=(--arg "$reti_validator" --arg "$reti_node" --arg "$(abi_bytes "$slots")" --arg '""' --arg "$(abi_bytes "$grants")")
    else
        args=(--arg 0 --arg 0 --arg "$(abi_bytes "$(printf '%048d' 0)")" --arg "$(abi_bytes "$members_hex")" --arg "$(abi_bytes "$grants")")
        if ((${#members_hex} > 5*64)); then echo 'Automatic bookings cover nodes with up to 5 participation accounts; this node has more.' >&2; fi
    fi
    args+=(--arg "$level" --arg "$platform_bit" --arg "$(abi_bytes "$declined")")
    refs+=(--box "b64:$(booking_b64 "$lkey")")
    printf 'Gate %s, delegate %s, automatic level %s (%s), platform %s (bit %s), declined %s\n' \
        "$app" "$delegate" "$level" "${names[level]}" "$platform-$arch-$adapter" "$platform_bit" "$declined"
    # What this call changes besides the level.
    if [[ -n $current && $level == 0 && $declined == "$zero" ]]; then
        echo 'This deletes the level record and automatic booking history. Restoring a level requires a new level deposit.'
    elif [[ -n $current && ${current:4:64} != "$zero" && ${current:4:64} != "$declined" ]]; then
        printf 'Replaces the earlier declined binary %s; that binary becomes automatically bookable again\n' "${current:4:64}"
    elif [[ $action == set-level && $declined != "$zero" ]]; then
        printf 'Keeps the declined binary %s; it is never booked automatically\n' "$declined"
    fi
    permit=$(cat "$tmp/delegated-permit" 2>/dev/null || :)
    local moved=false
    if [[ ${gate_format:-0} -ge 3 && -n $current ]] && ((platform_bit != 16#${current:2:2})); then
        moved=true
        echo 'Changing platform resets automatic booking history'
    fi
    if [[ -n $permit && ${#permit} -gt 226 && ${permit:224:2} == 03 ]] &&
        { [[ -n $current ]] && ((level < 16#${current:0:2})) || [[ $moved == true || $level == 0 || $declined == "${permit:0:64}" ]]; }; then
        printf 'This deletes your pending automatic booking of %s\n' "${permit:0:64}"
    fi
    problem=$(pinned_verification_problem)
    if ((level >= 1)) && [[ -n $problem ]]; then
        printf 'Levels critical and above also book critical binary-only releases; this host cannot verify them (%s) and will refuse them, holding the calendar slot until the window ends\n' "$problem" >&2
    fi
    if ((deposit)); then
        if ((permit_rent)); then
            printf 'Deposit %s microAlgos to %s (level record %s, permit and receipt %s), application call fee %s microAlgos\n' "$deposit" "$gate_address" "$level_rent" "$permit_rent" "$((20*fee))"
        else
            printf 'Deposit %s microAlgos to %s (level record %s), application call fee %s microAlgos\n' "$deposit" "$gate_address" "$level_rent" "$((20*fee))"
        fi
    else
        printf 'Deposit 0 microAlgos to %s, application call fee %s microAlgos\n' "$gate_address" "$((20*fee))"
    fi
    write_unsigned_group 'setLevel(uint64,uint64,byte[24],byte[],byte[],uint8,uint8,byte[32])void' "$deposit" "$((20*fee))"
}
booking_b64() { unhex "$1" | openssl base64 -A; }
abi_bytes() { printf '"%s"' "$(booking_b64 "$1")"; }
