# Sourced only by the read-only preview entry point.
preview_time() {
    if [[ $os == Darwin ]]; then date -ur "$1" '+%Y-%m-%d %H:%M:%S UTC'
    else date -u -d "@$1" '+%Y-%m-%d %H:%M:%S UTC'; fi
}
preview_upgrade() {
    local original_pid original_install snapshot current manifest file next_version owner window start end expiry d b seen neighbor_pid
    printf '🔎  NodeUp · dry upgrade\n    Config      %q\n    Data        %q\n    Executable  %q\n' "$config" "$data" "$bin/algod"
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
    printf '✅  PID %s holds the data lock and owns %s\n    Adapter     %s\n    Controller  %s' "$pid" "$endpoint" "$adapter" "$controller"
    case $controller in systemd) printf ' (%s)' "$unit";; launchd) printf ' (%s)' "$label";; esac
    printf '\n'
    if [[ -n $inventory ]]; then
        printf '📋  Inventory   %q\n' "$inventory"
        while IFS= read -r -d '' d && IFS= read -r -d '' b; do
            seen='no verified live PID'
            if [[ $d -ef $data ]]; then seen="selected PID $pid"
            elif [[ -r $d/algod.pid ]]; then
                neighbor_pid=$(cat "$d/algod.pid")
                if grep -Fxq -- "$neighbor_pid" "$tmp/algod-pids"; then seen="neighbor PID $neighbor_pid"; fi
            fi
            printf '    %-20s %q → %q\n' "$seen" "$d" "$b"
        done < "$tmp/installations"
    fi
    printf '📡  Telemetry   %s\n' "$(telemetry_status)"
    if [[ $adapter == deb || $adapter == rpm || $adapter == brew ]]; then
        local conflict
        conflict=$(package_auto_reason) || die 'cannot inspect automatic package updates'
        printf '📅  Automatic package upgrades: %s\n' "${conflict:-no overlapping standard job detected}"
        [[ -z $conflict ]] || die "$conflict"
        check_package_writer
        if [[ $adapter == deb ]]; then check_debian_updates; fi
    fi
    decision
    snapshot=$tmp
    if [[ -f $tmp/second/identity ]]; then snapshot=$tmp/second; fi
    current=$(hash_file "$bin/algod")
    layout
    [[ $pid == "$original_pid" && $(installation_id) == "$original_install" && ! -e $state/transaction.json && ! -e $state/native.lock ]] || die 'installation changed during preview'
    printf '🔑  %s local participation key(s), %s matching registered account(s)\n' "$(jq length "$tmp/keys")" "$(awk 'END{print NR}' "$snapshot/members")"
    cut -f1 "$snapshot/members" | sed 's/^/    /'
    printf '⛓   App %s · round %s · installed %s (%s)\n' "$app" "$round" "$version" "$channel"
    if [[ -z $target ]]; then printf '⏸   No currently authorized release. Action: leave the node running.\n'; return; fi
    cut -f3 "$tmp/gates" | sort -u | while IFS= read -r owner; do printf '✅  Consent     %s\n' "$owner"; done
    if [[ $current == "$target" ]]; then printf '✅  Approved daemon already installed. Action: leave the node running.\n'; return; fi
    manifest=${binding:64}; file=$state/cache/$manifest
    if [[ -f $file && ! -L $file && $(wc -c < "$file") -le 1048576 && $(hash_file "$file") == "$manifest" ]]; then
        next_version=$(jq -er --arg k "$platform-$arch-$adapter" --arg t "$target" '.artifacts[$k] | select(.algod_sha256==$t) | .version | select(test("^[0-9]+\\.[0-9]+\\.[0-9]+\\z"))' "$file") || die 'cached manifest does not describe the approved target'
        printf '📦  Target      %s → %s\n' "$version" "$next_version"
    fi
    printf '    SHA-256     %s\n' "$target"
    if booking_open "$(date +%s)" "$ledger_time" "$tmp/gates"; then window=open; else window=waiting; fi
    printf '🕒  Booking     %s\n' "$window"
    while IFS=$'\t' read -r start end expiry; do
        if ((end)); then end=$(preview_time "$end"); else end="consent expiry at round $expiry"; fi
        printf '    %s → %s\n' "$(preview_time "$start")" "$end"
    done < <(cut -f4-6 "$tmp/gates" | awk -F '\t' 'BEGIN{OFS="\t"} {print $2,$3,$1}' | sort -u)
    printf '📝  Planned actions when the booking opens and release verification passes\n    1. Verify and stage the release. Recheck consent and installation identity.\n    2. Stop the selected daemon via %s. Install using %s.\n    3. Start the selected daemon and verify its digest and advancing rounds.\n' "$controller" "$adapter"
}
