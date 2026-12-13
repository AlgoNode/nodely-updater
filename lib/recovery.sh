# Persist operation phases and verify service recovery. Sourced by updater.sh.
phase() {
    jq --arg p "$1" '.phase=$p' "$work/plan" > "$journal.new"
    sync; mv -f "$journal.new" "$journal"; sync
}
running_daemon() {
    local p exe
    [[ -f $data/algod.pid ]] || return 1
    p=$(cat "$data/algod.pid")
    [[ $p =~ ^[1-9][0-9]*$ ]] || return 1
    if exe=$(process_path "$p" 2>/dev/null); then
        if [[ ! "$exe" -ef "$bin/algod" ]]; then
            [[ ${exe##*/} != algod ]] || die "data directory PID belongs to another algod"
            return 1
        fi
        check_data_process "$p"
        return 0
    fi
    if [[ $os == Linux && -d /proc/$p ]]; then die "cannot verify process identity for PID $p"; fi
    if [[ $os == Darwin ]]; then
        local command_name
        command_name=$(ps -p "$p" -o comm=) || return 1
        if [[ ${command_name##*/} == algod ]]; then die "cannot verify process identity for PID $p"; fi
    fi
    return 1
}
stop_rebooted_swap() {
    local reason=$1 boot digest end
    running_daemon || return 0
    boot=$(jq -er 'select(.installation and .boot)|.boot' "$journal") || die "$reason"
    [[ $boot != "$(boot_identity)" ]] || die "$reason"
    layout
    digest=$(hash_file "$bin/algod")
    jq -e --arg h "$digest" '.target==$h or .old==$h' "$journal" >/dev/null || die 'unexpected daemon after reboot'
    check_backup
    service_action stop
    end=$((SECONDS+60))
    while running_daemon; do ((SECONDS<end)) || die 'rebooted daemon failed to stop'; sleep 1; done
}
# The DEB postinst starts algorand.service itself (deb-systemd-invoke). When that
# unit is the configured controller, adopt its main process once it is this data
# directory's algod: running algod.pid and holding the data lock. Sets
# package_pid. Called directly, not in $(...), whose expected failure would
# trip Bash 3.2's inherited ERR trap.
package_start_wait=60
package_started_daemon() {
    package_pid=''
    [[ $adapter == deb && -d /run/systemd/system ]] || return 1
    [[ $controller == nodekit || ( $controller == systemd && $unit == algorand.service ) ]] || return 1
    local main exe end=$((SECONDS+package_start_wait))
    while :; do
        # Substitutions must not fail: a guarded failure inside one still trips the inherited ERR trap.
        main=$(systemctl show -p MainPID --value algorand.service 2>/dev/null || :)
        [[ $main =~ ^[1-9][0-9]*$ ]] || return 1
        exe=$(process_path "$main" 2>/dev/null || :)
        [[ -n $exe && $exe -ef $bin/algod ]] || return 1
        if [[ -f $data/algod.pid && $(cat "$data/algod.pid" 2>/dev/null || :) == "$main" ]] &&
            (running_daemon) >/dev/null 2>&1; then
            package_pid=$main; return 0
        fi
        ((SECONDS < end)) || return 1
        sleep 1
    done
}
start_if_needed() {
    running_daemon && return 0
    if package_started_daemon; then
        # Any other process running the configured algod is still refused.
        check_binary_users "$package_pid"
        log "Adopted PID $package_pid, started by the package's maintainer script"
        return 0
    fi
    check_binary_users ''; service_action start
}
# The journal records which backup belongs to an explicitly requested rollback.
rollback_phase() {
    jq --arg p "$1" '.phase=$p' "$journal" > "$journal.new"
    sync; mv -f "$journal.new" "$journal"; sync
}
check_backup() {
    local n digest
    [[ -s $work/names && -s $work/backup-digests ]] || die "missing verified rollback set"
    while IFS= read -r n; do
        [[ $n =~ ^[a-z][a-z0-9_]*$ ]] || die "invalid backup member"
        digest=$(awk -v n="$n" '$2==n {print $1}' "$work/backup-digests")
        hex64 "$digest" && [[ $(hash_file "$work/backup/$n") == "$digest" ]] || die "backup digest mismatch: $n"
    done < "$work/names"
    [[ $(hash_file "$work/backup/algod") == "$(jq -er .old "$work/plan")" ]] || die "backup daemon differs"
}
begin_rollback() {
    [[ $adapter == archive || $adapter == func ]] || die "rollback requires archive or FUNC installation"
    local source=previous p
    if [[ -f $journal ]]; then
        p=$(jq -er .phase "$journal")
        case $p in rollback-*) recover; return;; starting) source=work;; *) die "apply must first recover the interrupted transaction";; esac
    fi
    work=$state/$source
    [[ -f $work/plan ]] || die "no retained rollback set"
    profile_matches_plan "$work/plan" || die "rollback configuration changed"
    if [[ $source == work ]]; then
        jq -e --slurpfile plan "$work/plan" 'del(.phase)==$plan[0]' "$journal" >/dev/null || die "rollback plan differs from journal"
    fi
    [[ $(hash_file "$bin/algod") == "$(jq -er .target "$work/plan")" ]] || die "installed daemon differs from rollback plan"
    local recorded
    recorded=$(jq -r '.installation // ""' "$work/plan")
    [[ -z $recorded || $(installation_id) == "$recorded" ]] || die "installation directory changed since upgrade"
    check_backup
    jq --arg source "$source" --arg boot "$(boot_identity)" '.boot=$boot | .phase="rollback-stopping" | .rollback_source=$source' "$work/plan" > "$journal.new"
    sync; mv -f "$journal.new" "$journal"; sync
    recover
}
resume_rollback() {
    local p=$1 source end
    source=$(jq -er .rollback_source "$journal")
    [[ $source == work || $source == previous ]] || die "invalid rollback source"
    work=$state/$source
    check_backup
    if [[ $p == rollback-stopping ]]; then
        [[ $(hash_file "$bin/algod") == "$(jq -er .target "$journal")" ]] || die "installed daemon differs from rollback plan"
        if running_daemon; then
            layout
            if [[ ${terminal:-false} == true ]]; then report_layout; terminal_line '⏹' "Stopping PID $pid via $controller"; fi
            service_action stop
            end=$((SECONDS+60))
            while running_daemon; do (( SECONDS < end )) || die "service failed to stop"; sleep 1; done
        fi
        rollback_phase rollback-swapping; p=rollback-swapping
    fi
    if [[ $p == rollback-swapping ]]; then
        stop_rebooted_swap "node restarted during interrupted rollback"
        check_binary_users ''
        if [[ ${terminal:-false} == true ]]; then terminal_line '⏪' 'Restoring the verified backup'; fi
        swap_files backup
        rollback_phase rollback-starting; p=rollback-starting
    fi
    [[ $p == rollback-starting ]] || die "unknown rollback phase"
    local oldsum
    oldsum=$(jq -er .old "$journal")
    [[ $(hash_file "$bin/algod") == "$oldsum" ]] || die "restored daemon differs"
    start_if_needed
    health "$oldsum" "$(jq -er .previous "$journal")" "$(jq -er .round "$journal")" stopping
    local rejected booking
    rejected=$(jq -er .target "$journal"); hex64 "$rejected" || die "invalid rollback target"
    booking=$(jq -er '.booking // "legacy"' "$journal")
    [[ $booking == legacy ]] || hex64 "$booking" || die "invalid rollback booking"
    mkdir -p "$state/declined"
    printf '%s\n' "$booking" > "$state/declined/$rejected.new"
    sync; mv -f "$state/declined/$rejected.new" "$state/declined/$rejected"; sync
    rm -f "$journal"; sync; rm -rf "$work"
    log "Previous installation restored"
}
# Restart the selected daemon through its controller and wait up to health_timeout for a new daemon with fresh,
# advancing rounds. The caller holds the update lock and has run layout and read_synced_round.
restart_node() {
    local oldpid=$pid live end first='' observed rc saved_err
    terminal_line '🔄' "Restarting PID $oldpid via $controller"
    service_action stop
    end=$((SECONDS+60))
    # A lookup failure is expected once the stopped process exits (Bash 3's inherited ERR trap, as in apply).
    while live=$(process_path "$oldpid" 2>/dev/null || exit 1) && [[ "$live" -ef "$bin/algod" ]]; do
        ((SECONDS < end)) || die "service failed to stop"; sleep 1
    done
    start_if_needed
    end=$((SECONDS+${health_timeout:-600}))
    while ((SECONDS < end)); do
        saved_err=$(trap -p ERR); trap - ERR
        set +e
        (
            set -e
            layout
            [[ $pid != "$oldpid" ]] || die "PID $oldpid is still the running daemon"
            read_synced_round
            echo "$pid $round"
        ) > "$tmp/restarted" 2>"$tmp/probe-error"
        rc=$?; set -e
        [[ -z $saved_err ]] || eval "$saved_err"
        if ((rc==0)); then
            observed=$(tail -n 1 "$tmp/restarted")
            if [[ -n $first ]] && ((${observed#* } > first)); then
                report_line '✅' "Node restarted: algod PID ${observed%% *} is synced at round ${observed#* }"
                return 0
            fi
            first=${observed#* }
        fi
        sleep 2
    done
    cat "$tmp/probe-error" >&2
    die "the node did not come back synced within ${health_timeout:-600} seconds of the restart"
}
health() {
    local wanted=$1 build=$2 baseline=$3 recovery_phase=$4 end=$((SECONDS+${health_timeout:-600})) observed='' first='' rc
    while ((SECONDS < end)); do
        # Run probes in a separate strict subshell so a failed assertion can be retried.
        # Its non-zero exit would trip the caller's ERR trap (errexit off or not), so park it.
        local saved_err; saved_err=$(trap -p ERR); trap - ERR
        set +e
        (
            set -e
            layout; read_build
            [[ $version == "$build" && $channel == stable ]] || die "unexpected running build $version ($channel)"
            echo "checking sync"
            read_synced_round
            echo "$round"
        ) > "$tmp/healthy" 2>"$tmp/probe-error"
        rc=$?; set -e
        [[ -z $saved_err ]] || eval "$saved_err"
        if ((rc==0)); then
            observed=$(tail -n 1 "$tmp/healthy")
            if ((observed > baseline)); then
                if [[ -n $first && $observed -gt $first ]]; then
                    [[ $(hash_file "$bin/algod") == "$wanted" ]] || die "installed digest differs"
                    return
                fi
                first=$observed
            fi
        fi
        sleep 2
    done
    cat "$tmp/probe-error" >&2
    if [[ $recovery_phase != stopping ]] && grep -Fxq 'checking sync' "$tmp/healthy"; then
        die "Could not confirm post-upgrade sync for algod $build in ${health_timeout:-600} seconds (pre-upgrade round $baseline, last verified fresh round ${observed:-unavailable}). Journal retained. Open https://g.nodely.io for interactive diagnostics with the NoA agent."
    fi
    die "node health check failed; journal retained"
}
recover() {
    local p wanted build baseline h pv status current
    profile_matches_plan "$journal" || die "pre-whitelist transaction or configuration changed; inspect journal"
    local recorded
    recorded=$(jq -r '.installation // ""' "$journal")
    [[ -z $recorded || $(installation_id) == "$recorded" ]] || die "installation directory changed since transaction"
    p=$(jq -er .phase "$journal"); baseline=$(jq -er .round "$journal")
    if [[ $p == rollback-* ]]; then resume_rollback "$p"; return; fi
    if [[ $p == swapping ]]; then
        stop_rebooted_swap "node restarted during interrupted swap; inspect journal"
        check_binary_users ''
        swap_files backup; phase stopping; p=stopping
    fi
    h=$(hash_file "$bin/algod")
    if [[ $p == package && $adapter == brew && $h == "$(jq -er .old "$journal")" ]]; then p=stopping; fi
    if [[ $p == package && $h == "$(jq -r .old "$journal")" && -f $work/old-package ]]; then
        if [[ $adapter == deb ]]; then
            current=$(dpkg-query -W '-f=${Status} ${Version}' algorand)
            status=$(dpkg --audit); [[ -z $status ]] || die "repair incomplete package"
            status=$(dpkg --verify algorand)
            [[ -n $status || $current != "install ok installed $(cat "$work/old-package")" ]] || p=stopping
        elif [[ $adapter == rpm ]]; then
            current=$(rpm -q --qf '%{VERSION}-%{RELEASE}' algorand)
            if [[ $current == "$(cat "$work/old-package")" ]] && rpm -V algorand; then p=stopping; fi
        fi
    fi
    case "$p" in
      stopping) wanted=$(jq -er .old "$journal"); build=$(jq -er .previous "$journal");;
      starting|package) wanted=$(jq -er .target "$journal"); build=$(jq -er .version "$journal")
        if [[ $p == package ]]; then
            pv=$(jq -er '.package_version // "-"' "$journal")
            case "$adapter" in
              deb) [[ $(dpkg-query -W '-f=${Status} ${Version}' algorand) == "install ok installed $pv" ]] || die "incomplete DEB transaction";;
              rpm) [[ $(rpm -q --qf '%{VERSION}-%{RELEASE}' algorand) == "$pv" ]] || die "incomplete RPM transaction";;
            esac
        fi;;
      *) die "unknown transaction phase";;
    esac
    [[ $h == "$wanted" ]] || die "incomplete installation; inspect package and journal"
    start_if_needed; health "$wanted" "$build" "$baseline" "$p"
    if [[ $p == starting && ( $adapter == archive || $adapter == func ) && -s $work/backup-digests ]]; then
        rm -rf "$state/previous"
        mv "$work" "$state/previous"; sync
        rm -rf "$state/previous/files"
    fi
    # The receipt of the running build: same-version replacement and status read its binary-only field.
    if [[ $p != stopping ]] && jq -e 'has("manifest")' "$journal" >/dev/null; then
        jq '{target,version,manifest,binary_only}' "$journal" > "$state/.installed-release.json"
        mv -f "$state/.installed-release.json" "$state/installed-release.json"
    fi
    rm -f "$journal"; sync; rm -rf "$work"
    if [[ $p == stopping ]]; then log "Previous installation restored"; else log "Verified the installed daemon and advancing ledger"; fi
}
