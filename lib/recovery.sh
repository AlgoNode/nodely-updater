# Persist operation phases and verify service recovery. Sourced by updater.sh.
phase() {
    jq --arg p "$1" '.phase=$p' "$work/plan" > "$journal.new"
    sync; mv -f "$journal.new" "$journal"; sync
}
start_if_needed() {
    local p exe
    if [[ -f $data/algod.pid ]]; then
        p=$(cat "$data/algod.pid")
        if [[ $p =~ ^[1-9][0-9]*$ ]] && exe=$(process_path "$p" 2>/dev/null) && [[ "$exe" -ef "$bin/algod" ]]; then return; fi
    fi
    service_action start
}
health() {
    local wanted=$1 build=$2 baseline=$3 recovery_phase=$4 end=$((SECONDS+120)) observed='' first='' rc
    while ((SECONDS < end)); do
        # Run probes in a separate strict subshell so a failed assertion can be retried.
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
        die "Could not confirm post-upgrade sync for algod $build in 120 seconds (pre-upgrade round $baseline, last verified fresh round ${observed:-unavailable}). Journal retained. Open https://g.nodely.io for interactive diagnostics with the NoA agent."
    fi
    die "node health check failed; journal retained"
}
recover() {
    local p wanted build baseline h pv status current cfgsum
    cfgsum=$(hash_file "$config")
    jq -e --arg h "$cfgsum" '.native==2 and .config==$h' "$journal" >/dev/null || die "pre-whitelist transaction or configuration changed; inspect journal"
    p=$(jq -er .phase "$journal"); baseline=$(jq -er .round "$journal")
    if [[ $p == swapping ]]; then
        if [[ -e $data/algod.pid ]] && kill -0 "$(cat "$data/algod.pid")" 2>/dev/null; then die "node restarted during interrupted swap; inspect journal"; fi
        swap_files backup; phase stopping; p=stopping
    fi
    h=$(hash_file "$bin/algod")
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
    rm -f "$journal"; sync; rm -rf "$work"
    if [[ $p == stopping ]]; then log "Previous installation restored"; else log "Verified the installed daemon and advancing ledger"; fi
}
