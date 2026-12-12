# Present checks already made by the current action. Messages never supply decision inputs.
# With no-telemetry the telemetry line is left out: the telemetry action prints the status after its change.
report_layout() {
    local d b seen neighbor_pid service=$controller
    case $controller in systemd) service="$controller ($unit)";; launchd) service="$controller ($label)";; esac
    report_line '✅' "PID $pid holds the data lock and owns $endpoint"
    report_line '🔧' "Adapter     $adapter / Controller  $service"
    if [[ -n $inventory ]]; then
        report_line '📋' "Inventory   $(printf '%q' "$inventory")"
        while IFS= read -r -d '' d && IFS= read -r -d '' b; do
            seen='no verified live PID'
            if [[ $d -ef $data ]]; then seen="selected PID $pid"
            elif [[ -r $d/algod.pid ]]; then
                neighbor_pid=$(cat "$d/algod.pid")
                if grep -Fxq -- "$neighbor_pid" "$tmp/algod-pids"; then seen="neighbor PID $neighbor_pid"; fi
            fi
            report_line '  ' "$(printf '%-20s %q → %q' "$seen" "$d" "$b")"
        done < "$tmp/installations"
    fi
    [[ ${1:-} == no-telemetry ]] || report_line '📡' "Telemetry   $(telemetry_status)"
}
report_decision() {
    local snapshot=$tmp account owner
    if [[ -n $sync_problem ]]; then snapshot=$tmp/second; fi
    report_line '🔑' "$(jq length "$tmp/keys") local participation key(s), $(awk 'END{print NR}' "$snapshot/members") matching registered account(s)"
    while IFS=$'\t' read -r account _; do report_line '  ' "$account"; done < "$snapshot/members"
    report_line '⛓' "App $app · round $round · installed $version ($channel)"
    if [[ -n $target ]]; then
        while IFS= read -r owner; do report_line '✅' "Consent     $owner"; done < <(cut -f3 "$tmp/gates" | sort -u)
    fi
    report_upgrades
    report_tiers
}
# Release flag names: bit0 critical, bit1 consensus upgrade, bit2 binary-only.
flag_names() {
    local names=''
    if (($1 & 1)); then names+=',critical'; fi
    if (($1 & 2)); then names+=',consensus'; fi
    if (($1 & 4)); then names+=',binary-only'; fi
    if [[ -n $names ]]; then printf '%s\n' "${names:1}"; else echo none; fi
}
booking_kind_name() { case $1 in 1) echo early;; 2) echo binary-only;; 3) echo automatic;; *) echo normal;; esac; }
# The booking's kind and flags, the automatic level and declined binary, a booking that holds the automatic slot,
# the installed build and whether binary-only releases can be verified here. In recovery the gate state is the
# second endpoint's, which the decision compared with the first.
report_tiers() {
    local names=(manual critical no-consensus all) label level configured problem threshold snapshot=$tmp kind end expiry
    if [[ -n $sync_problem ]]; then snapshot=$tmp/second; fi
    if [[ -n $target ]]; then
        label=$(booking_kind_name "$booking_kind")
        case $booking_kind in
            1) if [[ $early_record == - ]]; then label+=', approved by the majority'
               else
                   threshold=$(global_uint "$snapshot/app" ZWFybHk=) || threshold='?'
                   label+=" ($(popcount "$((16#${early_record:66:2}))") of $threshold vouches)"
               fi;;
            2) label+=', acknowledged';;
        esac
        report_line '🎫' "Booking     $label · flags $(flag_names "$release_flags")"
    fi
    if [[ -n ${gate_format:-} ]]; then
        level=$(cat "$tmp/level" 2>/dev/null || :)
        configured=$(jq -r '(.delegation_grants // []) | join("")' "$config")
        # The level record is keyed by the members, not by a booking: it is shown with or without a permit.
        if [[ -n $level ]]; then
            if [[ -n $configured && ${level:198} != "$configured" ]]; then report_line '🤖' 'Automatic upgrades: level void: run set-level'
            else
                report_line '🤖' "Automatic upgrades: ${names[16#${level:0:2}]}"
                if ((16#${level:0:2})); then report_level_refusals "$level"; fi
            fi
            if [[ ${level:4:64} != "$(printf '%064d' 0)" ]]; then report_line '🚫' "Declined binary: ${level:4:64}"; fi
        # No level record on a participating node: manual.
        elif [[ -s $snapshot/members ]]; then report_line '🤖' 'Automatic upgrades: manual'; fi
        if [[ -z $target && -s $tmp/held ]]; then
            IFS=$'\t' read -r kind end expiry < "$tmp/held"
            if ((end)); then end="the window end $(utc_time "$end")"; else end="expiry round $expiry"; fi
            report_line '⏸' "Your $(booking_kind_name "$kind") booking cannot install and holds the automatic slot until $end; book the approved release with booking-request or cancel it"
        fi
    fi
    if installed_binary_only; then report_line '🔒' 'Installed build is binary-only'; fi
    problem=$(pinned_verification_problem)
    if [[ -n $problem ]]; then report_line '⚠️' "Binary-only releases: not verifiable here ($problem)"; fi
}
# What makes bookAuto refuse every release for this level, whatever the release: a level set on a node of another
# platform, and grants that expire within the gate's floor of 34000 rounds.
report_level_refusals() {
    local level=$1 bit until
    if bit=$(jq -er --arg k "${platform:-}-${arch:-}-${adapter:-}" '.platform_index[$k] | select(type=="number")' "$policy" 2>/dev/null) &&
        ((16#${level:2:2} != bit)); then
        report_line '⚠️' "Automatic upgrades: level set for platform bit $((16#${level:2:2})), not this host's bit $bit; run set-level here"
    fi
    until=$(cat "$tmp/level-until" 2>/dev/null || :)
    if [[ -n $until ]] && ((until < round+34000)); then
        report_line '⚠️' "Automatic upgrades: refused, the level's grants expire before round $((round+34000)); renew them and run set-level"
    fi
}
# One line per pending contract upgrade decision read by the last decision.
report_upgrades() {
    local line
    [[ -s $tmp/upgrades ]] || return 0
    while IFS= read -r line; do report_line '⏳' "$line"; done < <(upgrade_lines)
}
# pinned_ready's refusals without fetching anything, in its order: the entry's Algorand signature (only when the
# manifest entry is cached), then gpgv and the pinned keyring.
preview_pinned_refusal() {
    local problem
    [[ -n $pinned_reason ]] || return 0
    if [[ $1 == cached ]]; then jq -e '.signature.sha256' "$tmp/item" >/dev/null || die "$pinned_reason needs an Algorand signature"; fi
    problem=$(pinned_verification_problem)
    [[ -z $problem ]] || die "$pinned_reason needs gpgv and the pinned Algorand keyring ($problem)"
}
preview_upgrade() {
    local original_pid original_install current manifest file next_version='' window start end expiry
    if [[ -e $state ]]; then
        [[ -d $state && -r $state && -x $state && $(owner_of "$state") == "$EUID" && $(mode_of "$state") == 700 ]] || die 'cannot verify private updater state'
        if ((EUID==0)); then trusted_path "$state"; fi
        if [[ $os == Linux && -e $state/lock ]]; then
            [[ -f $state/lock && ! -L $state/lock ]] || die 'invalid updater lock'
            exec 9<"$state/lock"; flock -sn 9 || die 'another updater is running'
        fi
    fi
    [[ ! -e $state/native.lock && ! -e $state/transaction.json ]] || die 'updater is busy or has an interrupted transaction'
    if ((EUID==0)); then
        local path
        for path in "$bin" "$nodekit" "$ring"; do [[ -z $path ]] || trusted_path "$path"; done
    fi
    layout; original_pid=$pid; original_install=$(installation_id)
    report_layout
    if [[ $adapter == deb || $adapter == rpm || $adapter == brew ]]; then
        local conflict
        conflict=$(package_auto_reason) || die 'cannot inspect automatic package updates'
        report_line '📅' "Automatic package upgrades: ${conflict:-no overlapping standard job detected}"
        [[ -z $conflict ]] || die "$conflict"
        check_package_writer
        if [[ $adapter == deb ]]; then check_debian_updates; fi
    fi
    decision
    current=$(hash_file "$bin/algod")
    layout
    [[ $pid == "$original_pid" && $(installation_id) == "$original_install" && ! -e $state/transaction.json && ! -e $state/native.lock ]] || die 'installation changed during preview'
    report_decision
    if [[ -z $target ]]; then report_line '⏸' 'No currently authorized release. Action: leave the node running.'; return; fi
    if [[ $current == "$target" ]]; then report_line '✅' 'Approved daemon already installed. Action: leave the node running.'; return; fi
    cut -f1-7 "$tmp/gates" > "$tmp/staged-consent"
    if booking_declined "$(hash_file "$tmp/staged-consent")"; then
        report_line '⏸' 'Operator rolled back this booking; waiting for fresh authorization'; return
    fi
    manifest=${binding:64}; file=$state/cache/$manifest
    echo '{"urls":[]}' > "$tmp/item"
    if [[ -f $file && ! -L $file && $(wc -c < "$file") -le 1048576 && $(hash_file "$file") == "$manifest" ]]; then
        next_version=$(jq -er --arg k "$platform-$arch-$adapter" --arg t "$target" '.artifacts[$k] | select(.algod_sha256==$t) | .version | select(test("^[0-9]+\\.[0-9]+\\.[0-9]+\\z"))' "$file") || die 'cached manifest does not describe the approved target'
        jq --arg k "$platform-$arch-$adapter" '.artifacts[$k]' "$file" > "$tmp/item"
        check_proposal "$next_version"
        report_line '📦' "Target      $version → $next_version"
    else check_proposal; fi
    # The same rule as the installation: a release this host cannot verify is refused here too.
    local pinned_reason record_source
    release_checks "$release_flags" "$booking_kind"
    if [[ -n $next_version ]]; then preview_pinned_refusal cached; else preview_pinned_refusal uncached; fi
    report_line '  ' "SHA-256     $target"
    if booking_open "$(date +%s)" "$ledger_time" "$tmp/gates"; then window=open; else window=waiting; fi
    report_line '🕒' "Booking     $window"
    while IFS=$'\t' read -r start end expiry; do
        if ((end)); then end=$(utc_time "$end"); else end="consent expiry at round $expiry"; fi
        report_line '  ' "$(utc_time "$start") → $end"
    done < <(cut -f4-6 "$tmp/gates" | awk -F '\t' 'BEGIN{OFS="\t"} {print $2,$3,$1}' | sort -u)
    report_line '📝' 'Planned actions when the booking opens and release verification passes'
    report_line '  ' '1. Verify and stage the release. Recheck consent and installation identity.'
    report_line '  ' "2. Stop the selected daemon via $controller. Install using $adapter."
    report_line '  ' '3. Start the selected daemon and verify its digest and advancing rounds.'
}
