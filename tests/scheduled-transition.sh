# shellcheck shell=bash
# Interpose only the test service's tar executable, after the updater has read
# authorization. The actual tar and all updater verification still run.
prepare_transition() {
    case $transition in
      cancel|pause|withdraw|replace|overrun|long-run|diverge|cohost|rotate|expire)
        mkdir -p "$lab/interpose"
        cat > "$lab/interpose/tar" <<'SH'
#!/bin/bash
set -eu
dir=${0%/interpose/tar}
touch "$dir/entered-staging"
until [[ -f $dir/release-staging ]]; do sleep 0.25; done
exec /usr/bin/tar "$@"
SH
        chmod 755 "$lab/interpose/tar"
        printf '[Service]\nEnvironment=PATH=%s/interpose:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\n' "$lab" > "$dir/$name.service.d/transition.conf";;
      recovery) printf '[Service]\nEnvironment=PATH=%s/interpose:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\n' "$lab" > "$dir/$name.service.d/transition.conf";;
      future|missed|suspend|'') ;;
      *) echo "Unknown transition $transition" >&2; return 2;;
    esac
}
wait_result() {
    local needle=$1 deadline=$((SECONDS+1000))
    while ((SECONDS<deadline)); do
        journalctl --user -u "$name.service" --since "@${observed_since:-0}" -o cat --no-pager > "$lab/observed"
        if grep -Fq "$needle" "$lab/observed"; then return; fi
        sleep 1
    done
    cat "$lab/observed" >&2; return 1
}
verify_transition() {
    local deadline=$((SECONDS+1000)) expect
    case $transition in
      recovery) expect='Authorization requires a synced local node';;
      future) expect='Release cached; outside booking window';;
      missed) observed_since=$end; while (( $(date +%s)<end+1 )); do sleep 1; done
        systemctl --user start "$name.timer"; expect='No currently authorized release';;
      suspend)
        # An external guest controller performs S3 suspend across this permit.
        [[ -n ${NODEUP_TEST_SLEEP_MARKER:-} ]]; observed_since=$end
        printf '%s %s %s %s\n' "$start" "$end" "$pid" "$name" > "$NODEUP_TEST_SLEEP_MARKER"
        while (( $(date +%s)<end+1 )); do sleep 1; done
        expect='No currently authorized release';;
      *)
        while [[ ! -e $lab/entered-staging ]]; do ((SECONDS<deadline)) || return 1; sleep 1; done
        if "$updater" apply "$lab/config" >"$lab/overlap" 2>&1; then return 1; fi
        grep -F 'another poll is running' "$lab/overlap"
        case $transition in
          cancel) cancel "$owner";;
          pause) goal app method --app-id "$app" --from "$owner" --method 'pause()void' --box str:install.sh >/dev/null;;
          withdraw)
            local a seq; seq=$(sequence)
            for a in "$owner" "$admin"; do goal app method --app-id "$app" --from "$a" --method "$remove_abi" --arg "$seq" --arg "\"${t#b64:}\"" --box "b64:$(release_box "${t#b64:}")" --fee 20000 >/dev/null; done;;
          replace) native_requested "$(( (end/3600+2)*3600 ))";;
          cohost)
            local grant scope
            scope=$(private_scope "$node_key")
            grant=$(private_grant "$other_owner" "$delegate" "$scope")
            private_grant "$other_owner" "$other_owner" "$(delegation_key "$grant")" '' 1 >/dev/null;;
          expire)
            while (( $(api /v2/status | jq -er '."last-round"') <= expiry )); do ((SECONDS<deadline)) || return 1; sleep 2; done;;
          rotate)
            goal account addpartkey -d "$net/Secondary" -a "$owner" --roundFirstValid 1 --roundLastValid 5000 >/dev/null
            goal account changeonlinestatus -d "$net/Secondary" -a "$owner" --online --txfile "$lab/rotate.tx"
            goal clerk sign -i "$lab/rotate.tx" -o "$lab/rotate.signed"
            goal clerk rawsend -f "$lab/rotate.signed"
            ;;
          diverge) touch "$lab/diverge";;
          long-run)
            first_run=$(systemctl --user show -p InvocationID --value "$name.service")
            [[ $first_run =~ ^[0-9a-f]{32}$ ]]
            sleep 610
            [[ $(systemctl --user show -p InvocationID --value "$name.service") == "$first_run" ]]
            ;;
          overrun) while (( $(date +%s)<end+6 )); do sleep 1; done;;
        esac
        touch "$lab/release-staging"
        expect='authorization or installation changed during staging'
        if [[ $transition == replace ]]; then expect='booking changed during staging'; fi
        if [[ $transition == diverge ]]; then expect='Authorization requires a synced local node'; fi;;
    esac
    wait_result "$expect"
    if [[ $transition == long-run ]]; then
        observed_since=$(date +%s)
        wait_result 'No currently authorized release'
        echo "PASS same service invocation across two five-minute intervals, following tick reevaluated expired grant"
    fi
    [[ $(cat "$ALGORAND_DATA/algod.pid") == "$pid" && ! -e $lab/state/transaction.json && /proc/$pid/exe -ef $lab/bin/algod ]]
    [[ $(sha256sum "$lab/bin/algod" | cut -d' ' -f1) == "$original_digest" ]]
    echo "PASS $transition: $expect; PID $pid and installed digest preserved, no journal"
}
native_requested() { book_members "$1" "${native_members[@]}"; }
