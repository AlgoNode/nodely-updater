# shellcheck shell=bash
# The releases command: an informational list of the gate's release proposals for this platform, read from
# the local algod at one round. Sourced by updater.sh after decision(); it decides nothing.

# Every box of the gate whose name starts with a prefix, at the decision round: lines "name value" in hex.
list_boxes() {
    local prefix=$1 out=$2 next='' route name value
    : > "$out"
    while :; do
        route="/v2/applications/$app/boxes?include=values&limit=1000&round=$round&prefix=b64:$(unhex "$prefix" | openssl base64 -A | jq -sRr @uri)"
        [[ -z $next ]] || route+="&next=$(jq -rn --arg n "$next" '$n|@uri')"
        api "$route" "$tmp/box-page"
        jq -e --argjson r "$round" '.round==$r and (.boxes|type=="array")' "$tmp/box-page" >/dev/null || die 'invalid box listing'
        while read -r name value; do
            printf '%s %s\n' "$(hex_b64 "$name")" "$(hex_b64 "$value")" >> "$out"
        done < <(jq -r '.boxes[] | .name + " " + .value' "$tmp/box-page")
        next=$(jq -r '."next-token" // ""' "$tmp/box-page")
        [[ -n $next ]] || break
    done
}
# Whether an automatic level takes a release of these flags: 1 critical, 2 critical or no consensus upgrade, 3 all.
level_covers() {
    case $1 in 1) (($2 & 1));; 2) (($2 & 1 || ($2 & 2) == 0));; 3) return 0;; *) return 1;; esac
}
list_releases() {
    local bit threshold generation level='' problem name value manifest flags count release i digest mask
    local t e state vouches declined automatic verifiable request base rows=$tmp/release-rows held_kind=''
    if [[ -s $tmp/held ]]; then read -r held_kind _ < "$tmp/held"; fi
    [[ -n ${gate_format:-} ]] || die 'this gate has no release proposals'
    bit=$(jq -er --arg k "$platform-$arch-$adapter" '.platform_index[$k] | select(type=="number" and floor==. and .>=0 and .<64)' "$policy") ||
        die 'this platform has no index in the local whitelist'
    threshold=$(global_uint "$tmp/app" ZWFybHk=) && generation=$(global_uint "$tmp/app" YXR0ZXN0ZXJz) || die 'invalid early release state'
    # The level record is keyed by the members: it is read with or without a booking.
    local void=false configured last_version='' last_id='' last_cycle='' level_bit=0 cycle_now until=0 early_problem=''
    cycle_now=$(cat "$tmp/cycle")
    if [[ -s $tmp/level ]]; then
        level=$(cat "$tmp/level")
        configured=$(jq -r '(.delegation_grants // []) | join("")' "$config")
        if [[ -n $configured && ${level:198} != "$configured" ]]; then void=true; fi
        last_id=${level:68:64}; last_version=${level:132:48}; last_cycle=$((16#${level:180:16})); level_bit=$((16#${level:2:2}))
        until=$(cat "$tmp/level-until" 2>/dev/null || :); until=${until:-0}
    fi
    problem=$(pinned_verification_problem)
    # Every early release on a signed platform needs the pinned signature (release_checks): without gpgv here,
    # booking-request --early would refuse, so no request is offered.
    if [[ -n $problem ]] && signed_policy_platform; then early_problem=$problem; fi
    list_boxes 70 "$tmp/proposals"; list_boxes 74 "$tmp/releases"; list_boxes 65 "$tmp/early-records"
    base="updater.sh booking-request $(printf '%q' "$config")"
    : > "$rows"
    while read -r name value; do
        manifest=${name:2:64}; flags=$((16#${name:66:2})); count=$(((${#value}-48)/80))
        release=$((16#${value:0:16})).$((16#${value:16:16})).$((16#${value:32:16}))
        if [[ $releases_all == false ]] && ! jq -en --arg v "$release" --arg old "$version" \
            '($v|split(".")|map(tonumber)) > ($old|split(".")|map(tonumber))' >/dev/null; then continue; fi
        for ((i=0;i<count;i++)); do
            digest=${value:48+64*i:64}; mask=$((16#${value:48+64*count+16*i:16}))
            (( (mask >> bit) & 1 )) || continue
            t=$(awk -v n="74$digest" '$1==n {print $2}' "$tmp/releases"); e=$(awk -v n="65$digest" '$1==n {print $2}' "$tmp/early-records")
            vouches=0; [[ ${#e} != 86 ]] || vouches=$(popcount "$((16#${e:66:2}))")
            if [[ ${t:64:66} == "$manifest$(printf '%02x' "$flags")" ]]; then state=approved
            # The majority approved another bundle of this binary (another manifest or other flags).
            elif [[ -n $t ]]; then state="superseded (approved with flags $(flag_names "$((16#${t:128:2}))"))"
            # A binary-only proposal closes its early record with the binary-only mark until the majority votes.
            elif [[ -n $e ]] && (( (16#${e:68:2} & 3) == 3 )); then state='proposed (binary-only, waiting for the majority)'
            elif [[ -n $e ]] && ((16#${e:68:2} & 1)); then state=blocked
            elif [[ ${e:0:66} == "$manifest$(printf '%02x' "$flags")" && $((16#${e:70:16})) == "$generation" ]] && ((threshold > 0)); then
                state="early $vouches of $threshold"
            else state=proposed; fi
            declined=-; automatic=-
            if [[ -n $level ]]; then
                declined=no; [[ ${level:4:64} != "$digest" || $digest == "$(printf '%064d' 0)" ]] || declined=yes
                automatic=no
                if [[ $void == true ]]; then automatic='no (level void)'
                elif [[ $state == approved && $declined == no ]] && level_covers "$((16#${level:0:2}))" "$flags"; then
                    # What bookAuto refuses as well, in its order: a release not built for the level's platform, the
                    # same approval already booked this cycle, a version below the last automatic booking (or the same
                    # version without an allowed build transition), any booking of yours that has not ended,
                    # and grants that expire within 34000 rounds.
                    if (( ((16#${t:178:16} >> level_bit) & 1) == 0 )); then automatic="no (level set for platform bit $level_bit; run set-level here)"
                    elif [[ ${t:0:64} == "$last_id" && $last_cycle == "$cycle_now" ]]; then automatic=booked
                    elif [[ ${value:0:48} < "$last_version" ]]; then automatic='no (older than your last automatic booking)'
                    elif [[ ${value:0:48} == "$last_version" && $last_cycle == "$cycle_now" ]] &&
                        (( (flags & 4) || (gate_format >= 3 && !(16#${level:196:2} & 4)) )); then
                        automatic='no (same version already booked this cycle)'
                    elif [[ $held_kind == 3 ]] && { [[ ${value:0:48} != "$last_version" ]] || (( (flags & 4) || !(16#${level:196:2} & 4) )); }; then
                        automatic='no (automatic booking pending)'
                    elif [[ -n $held_kind && $held_kind != 3 ]] || [[ -n $target && $booking_kind != 3 ]]; then automatic='no (your pending booking)'
                    elif ((until < round+34000)); then automatic='no (grants expire too soon)'
                    else automatic=yes; fi
                fi
            fi
            verifiable=-
            if ((flags & 4)); then verifiable=yes; [[ -z $problem ]] || verifiable="no ($problem)"; fi
            request=-
            if [[ $state == approved ]] && ((flags & 4)) && [[ -n $problem ]]; then
                request="not bookable here: binary-only releases are not verifiable ($problem)"
            elif [[ $state == approved ]]; then
                request="$base --target $digest --expiry ROUND"
                if ((flags & 4)); then request+=' --binary-only'; fi
                request+=' --out FILE'
            elif [[ $state == early* ]] && ((vouches >= threshold)) && [[ -n $early_problem ]]; then
                request="not bookable here: early releases need gpgv and the pinned Algorand keyring ($early_problem)"
            elif [[ $state == early* ]] && ((vouches >= threshold)); then
                request="$base --target $digest --early --manifest $manifest --expiry ROUND --out FILE"
            fi
            printf '%020d%020d%020d\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$((16#${value:0:16}))" "$((16#${value:16:16}))" "$((16#${value:32:16}))" \
                "$release" "$digest" "$manifest" "$flags" "$state" "$declined" "$automatic" "$verifiable" "$request" >> "$rows"
        done
    done < "$tmp/proposals"
    sort -r -o "$rows" "$rows"
    if [[ $releases_json == true ]]; then
        jq -Rn '[inputs | split("\t") | {version:.[1],digest:.[2],manifest:.[3],flags:(.[4]|tonumber),state:.[5],declined:.[6],
            automatic:.[7],binary_only_verifiable:.[8],booking_request:.[9]}]' < "$rows"
        return 0
    fi
    printf 'Releases for %s at round %s (installed %s)\n' "$platform-$arch-$adapter" "$round" "$version"
    [[ -s $rows ]] || { echo 'No release proposals for this platform'; return 0; }
    while IFS=$'\t' read -r _ release digest manifest flags state declined automatic verifiable request; do
        printf '%s  %s  flags %s  %s  declined %s  automatic %s  binary-only verifiable %s\n  %s\n' "$release" "$digest" "$(flag_names "$flags")" \
            "$state" "$declined" "$automatic" "$verifiable" "$request"
    done < "$rows"
}
