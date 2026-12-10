# Present checks already made by the current action. Messages never supply decision inputs.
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
    report_line '📡' "Telemetry   $(telemetry_status)"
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
}
# One line per pending contract upgrade decision read by the last decision.
report_upgrades() {
    local line
    [[ -s $tmp/upgrades ]] || return 0
    while IFS= read -r line; do report_line '⏳' "$line"; done < <(upgrade_lines)
}
preview_upgrade() {
    local original_pid original_install current manifest file next_version window start end expiry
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
    if [[ -f $file && ! -L $file && $(wc -c < "$file") -le 1048576 && $(hash_file "$file") == "$manifest" ]]; then
        next_version=$(jq -er --arg k "$platform-$arch-$adapter" --arg t "$target" '.artifacts[$k] | select(.algod_sha256==$t) | .version | select(test("^[0-9]+\\.[0-9]+\\.[0-9]+\\z"))' "$file") || die 'cached manifest does not describe the approved target'
        check_proposal "$next_version"
        report_line '📦' "Target      $version → $next_version"
    else check_proposal; fi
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
