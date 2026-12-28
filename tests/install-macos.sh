#!/bin/bash
# Exercise the macOS one-line installer. Argument handling and the platform
# refusal run everywhere; the adapter and telemetry scenarios need macOS.
# Stub functions below are called by installer functions pulled in with eval.
# shellcheck disable=SC2329
set -euo pipefail
root=$(cd -P -- "$(dirname -- "$0")/.." && pwd)
installer=$root/install-macos.sh
creator=$(printf 'A%.0s' $(seq 58))

bash "$installer" --help >/dev/null 2>&1 || { echo 'FAIL installer --help'; exit 1; }
if bash "$installer" --app-id 1 --creator "$creator" --mirror https://example.com --unknown >/dev/null 2>&1; then
    echo 'FAIL installer accepted an unknown option'; exit 1
fi
if bash "$installer" --telemetry maybe >/dev/null 2>&1; then
    echo 'FAIL installer accepted an invalid telemetry choice'; exit 1
fi
echo 'PASS installer argument handling'

# The closing lines name only steps that exist: the grant funds the delegate, and a booking is written by
# booking-request and signed by the delegate.
scratch=$(mktemp -d); trap 'rm -rf "$scratch"' EXIT
closing_lines() { # $1 config directory
    (
        eval "$(awk '/^(algod_telemetry_on|telemetry_state|summary)\(\) \{$/,/^}$/' "$installer")"
        # shellcheck disable=SC2034
        version=9.9.9 install_dir=/opt/x config_file=$1/node.json state_dir=/var/x telemetry=on \
            delegate_address=DELEGATE config_dir=$1 job_label=job scheduled_user=nobody log_file=/var/x/log
        summary
    ) 2>&1
}
out=$(closing_lines "$scratch")
if grep -qi 'approve the upgrade window\|fund the delegate\|delegate\.mnemonic' <<< "$out"; then
    echo 'FAIL closing lines name a step that does not exist'; printf '%s\n' "$out" >&2; exit 1
fi
for expected_line in 'already funded the delegate' 'booking-request' 'See the signing instructions at' \
    'for about 11 bookings' 'blob/main/docs/USER-GUIDE.md#when-a-new-release-is-approved-booking'; do
    grep -qF -- "$expected_line" <<< "$out" || { echo "FAIL closing lines lack: $expected_line"; printf '%s\n' "$out" >&2; exit 1; }
done
grep -qx '## When a new release is approved (booking)' "$root/docs/USER-GUIDE.md" ||
    { echo 'FAIL the closing lines link to a guide section that does not exist'; exit 1; }
: > "$scratch/delegate.mnemonic"
out=$(closing_lines "$scratch")
grep -qF "A copy is in $scratch/delegate.mnemonic" <<< "$out" ||
    { echo 'FAIL closing lines do not say to remove the stored delegate words'; exit 1; }
rm -f "$scratch/delegate.mnemonic"
echo 'PASS installer closing lines'

# B111 "Report the real state": --telemetry off never disables algod telemetry, so on a node whose logging.config
# already has Enable true the telemetry step and the closing summary say telemetry is on. Also without jq.
# The installer functions read these variables and call say; the subshell's PATH is meant to stay local.
# shellcheck disable=SC2034,SC2030,SC2329
telemetry_report() { # $1 --telemetry, $2 Enable in the node's logging.config (true, false or none), $3 PATH
    (
        eval "$(awk '/^(algod_telemetry_on|telemetry_state|summary|enable_telemetry)\(\) \{$/,/^}$/' "$installer")"
        say() { printf '%s  %s\n' "$1" "$2" >&2; }
        node_data=$scratch/node-$2 node_uid=''
        mkdir -p "$node_data"
        [[ $2 == none ]] || printf '{"Enable":%s,"URI":"https://tel.example","GUID":"x"}\n' "$2" > "$node_data/logging.config"
        version=9.9.9 install_dir=/opt/x config_file=$scratch/node.json state_dir=/var/x telemetry=$1 \
            delegate_address='' config_dir=$scratch job_label=job scheduled_user=nobody log_file=/var/x/log
        # shellcheck disable=SC2123
        PATH=$3
        if [[ $1 == off ]]; then enable_telemetry; fi
        summary
    ) 2>&1
}
nojq=$scratch/nojq; mkdir -p "$nojq"
for tool in cat grep mkdir; do ln -sf "$(command -v "$tool")" "$nojq/$tool"; done
# shellcheck disable=SC2031
for path in "$PATH" "$nojq"; do
    out=$(telemetry_report off true "$path")
    if ! grep -qx '  Telemetry      on (already enabled on this node)' <<< "$out" ||
        ! grep -qF "📡  Nodely telemetry not enabled by NodeUp; algod telemetry is already on in this node's configuration" <<< "$out" ||
        grep -qF 'left disabled' <<< "$out"; then
        echo "FAIL --telemetry off on a node with algod telemetry on (PATH $path)"; printf '%s\n' "$out" >&2; exit 1
    fi
    for state in false none; do
        out=$(telemetry_report off "$state" "$path")
        if ! grep -qx '  Telemetry      off' <<< "$out" || ! grep -qF '📡  Nodely telemetry left disabled' <<< "$out"; then
            echo "FAIL --telemetry off on a node with algod telemetry $state (PATH $path)"; printf '%s\n' "$out" >&2; exit 1
        fi
    done
done
# shellcheck disable=SC2031
grep -qx '  Telemetry      on' <<< "$(telemetry_report on false "$PATH")" || { echo 'FAIL --telemetry on summary'; exit 1; }
echo 'PASS installer reports the real telemetry state: off + algod on says on (already enabled), off + off says off, on says on'

# Pull named installer functions into the current shell; the tests below stub what they call.
installer_functions() { # names...
    local name
    for name in "$@"; do awk -v n="$name" 'index($0, n "() {") == 1 {p=1} p {print} p && /^}$/ {exit}' "$installer"; done
}

# B122 telemetry restart with consent (operator: "Restart with consent", "Yes, same on all three"): algod reads
# logging.config only when it starts. When this run turned Nodely telemetry on for a running node, the installer
# asks (default no); --yes never restarts. Both print that telemetry starts at the next restart, in the step line
# and the summary. Each installer's own functions run with the updater stubbed.
nodely_settings='{"Enable":true,"URI":"https://tel.4160.nodely.io","GUID":"a5b382aa-f797-42bb-bc8a-000000000123","Name":"anon"}'
# shellcheck disable=SC2034,SC2329,SC2030,SC2031
telemetry_restart_case() { # installer, no_prompt, answer (none: no terminal), logging.config before ('' for none)
    local from=$1 node=$scratch/restart-node
    rm -rf "$node"; mkdir -p "$node"
    [[ -z $4 ]] || printf '%s\n' "$4" > "$node/logging.config"
    (
        eval "$(installer=$root/$from installer_functions ask algod_telemetry_on telemetry_state enable_telemetry confirm_telemetry_restart restart_node summary)"
        say() { printf '%s  %s\n' "$1" "$2" >&2; }; step() { printf '%s\n' "$1" >&2; }; die() { printf 'DIE %s\n' "$*"; exit 1; }
        run_as_scheduled() { # The updater: telemetry writes logging.config as it does; restart-node is recorded.
            case $3 in
                telemetry) printf '%s\n' "$nodely_settings" > "$node_data/logging.config";;
                restart-node) echo 'UPDATER restart-node' >&2;;
                *) return 1;;
            esac
        }
        node_data=$node node_uid='' node_pid=$$ telemetry=on no_prompt=$2 public_name='' token=''
        version=9.9.9 install_dir=/opt/x config_file=$scratch/node.json state_dir=/var/x delegate_address='' \
            config_dir=$scratch job_label=job scheduled_user=nobody log_file=/var/x/log
        if [[ $3 == none ]]; then prompt_fd=''; else prompt_fd=4; exec 4<<< "$3"; fi
        enable_telemetry
        echo '--- summary' >&2
        summary
    ) 2>&1
}
restart_prompt='Restart the node now so Nodely telemetry starts? A restart pauses participation for about a minute. [y/N]: '
later="Nodely telemetry starts at the node's next restart"
for from in install-linux.sh install-macos.sh; do
    check_restart_case() { # label, expected prompts, expected restarts, next-restart lines expected (yes|no), case arguments...
        local label=$1 prompts=$2 restarts=$3 note=$4 out step_part summary_part; shift 4
        out=$(telemetry_restart_case "$from" "$@")
        step_part=${out%%--- summary*}; summary_part=${out#*--- summary}
        if [[ $(grep -cF -- "$restart_prompt" <<< "$out") != "$prompts" || $(grep -c '^UPDATER restart-node$' <<< "$out") != "$restarts" ]] ||
            grep -q '^DIE' <<< "$out"; then
            echo "FAIL $from $label: expected $prompts question(s) and $restarts restart(s)"; printf '%s\n' "$out" >&2; exit 1
        fi
        if [[ $note == yes ]]; then
            if ! grep -qF "$later" <<< "$step_part" || ! grep -qF "$later" <<< "$summary_part"; then
                echo "FAIL $from $label does not say telemetry starts at the next restart"; printf '%s\n' "$out" >&2; exit 1
            fi
        elif grep -qF "$later" <<< "$out"; then
            echo "FAIL $from $label says telemetry starts at the next restart"; printf '%s\n' "$out" >&2; exit 1
        fi
    }
    check_restart_case '--yes' 0 0 yes true y ''
    check_restart_case 'answer n' 1 0 yes false n '{"Enable":false}'
    check_restart_case 'the default answer' 1 0 yes false '' ''
    check_restart_case 'answer y' 1 1 no false y ''
    check_restart_case 'without a terminal' 0 0 yes false none ''
    check_restart_case 'telemetry already on' 0 0 no false y "$nodely_settings"
    # --plan exits before the telemetry step, so it never asks or restarts.
    # shellcheck disable=SC2016 # literal installer text
    plan_exit=$(grep -n '^if \[\[ \$plan_only == true \]\]; then$' "$root/$from" | head -n 1 | cut -d: -f1)
    telemetry_call=$(grep -n '^enable_telemetry$' "$root/$from" | cut -d: -f1)
    # shellcheck disable=SC2016 # literal installer text
    if [[ -z $plan_exit || -z $telemetry_call ]] || ((plan_exit > telemetry_call)) ||
        ! grep -qF 'restart-node "$config_file"' "$root/$from"; then
        echo "FAIL $from: the restart question is reachable with --plan, or the restart does not go through the updater"; exit 1
    fi
    # B122 live test: a launchd node run by an account without passwordless sudo stops through `sudo -n launchctl`,
    # so the installer must grant launchctl before the telemetry step that can restart the node.
    if [[ $from == install-macos.sh ]]; then
        sudoers_call=$(grep -n '^install_sudoers$' "$root/$from" | cut -d: -f1)
        if [[ -z $sudoers_call ]] || ((sudoers_call > telemetry_call)); then
            echo "FAIL $from grants launchctl after the telemetry step, so a consented restart by a non-root job account fails"; exit 1
        fi
    fi
done
# The updater's restart-node: one stop through the controller, one start, then a new daemon with advancing rounds.
restart_out=$(
    (
        tmp=$scratch/restart-updater; rm -rf "$tmp"; mkdir -p "$tmp"; echo 0 > "$tmp/probes"
        # shellcheck source=lib/recovery.sh
        source "$root/lib/recovery.sh"
        die() { echo "DIE $*"; exit 1; }; terminal_line() { :; }; report_line() { echo "REPORT $2"; }; sleep() { :; }
        service_action() { echo "SERVICE $1"; }; start_if_needed() { echo 'SERVICE start'; }
        process_path() { return 1; }
        layout() { local n; n=$(( $(cat "$tmp/probes") + 1 )); echo "$n" > "$tmp/probes"; if ((n < 2)); then pid=100; else pid=200; fi; }
        read_synced_round() { round=$((1000 + $(cat "$tmp/probes"))); }
        pid=100 round=1000 controller=systemd bin=/nowhere health_timeout=30
        restart_node
        echo "PROBES $(cat "$tmp/probes")"
    ) 2>&1
)
[[ $restart_out == $'SERVICE stop\nSERVICE start\nREPORT Node restarted: algod PID 200 is synced at round 1003\nPROBES 3' ]] ||
    { echo 'FAIL the updater restart-node sequence'; printf '%s\n' "$restart_out" >&2; exit 1; }
echo 'PASS telemetry restart with consent on Linux and macOS: --yes and n never restart and say next restart, y restarts once, already on asks nothing'

# The plan states what this run will do: both mandatory release checks and telemetry as chosen,
# noting that the custom setup asks again unless --yes rules the question out.
plan_text() ( # $1 telemetry, $2 no_prompt
    eval "$(installer_functions show_plan)"
    # shellcheck disable=SC2034 # read by show_plan
    telemetry=$1 no_prompt=$2
    show_plan 2>&1
)
out=$(plan_text on true)
grep -qF 'Verify the signed checksum list with GnuPG and check the NodeUp archive against the pinned SHA-256' <<< "$out" ||
    { echo 'FAIL plan lacks mandatory release checks'; printf '%s\n' "$out" >&2; exit 1; }
grep -qx ' 5  Enable Nodely telemetry for remote upgrade monitoring' <<< "$out" ||
    { echo 'FAIL plan with telemetry on'; printf '%s\n' "$out" >&2; exit 1; }
grep -qx " 5  Do not enable Nodely telemetry (--telemetry off); telemetry already on in algod's configuration stays on" <<< "$(plan_text off true)" ||
    { echo 'FAIL plan with telemetry off still says it enables telemetry'; exit 1; }
grep -qx " 5  Do not enable Nodely telemetry (--telemetry off); telemetry already on in algod's configuration stays on; the custom setup asks first" <<< "$(plan_text off false)" ||
    { echo 'FAIL plan does not say the custom setup asks about telemetry'; exit 1; }
grep -qF 'a few ALGO, shown first' <<< "$out" || { echo 'FAIL plan hides that the grant costs ALGO'; exit 1; }
echo 'PASS installer plan text follows the chosen setup'

# Answers reach the caller: the A/C choice and customize both read them into a variable named reply.
answer_to_reply() (
    eval "$(installer_functions ask)"
    printf 'C\n' > "$scratch/answers"; exec 3< "$scratch/answers"
    # shellcheck disable=SC2034 # read by ask
    prompt_fd=3; reply=''
    ask reply 'Automated setup [A] or custom [C]? [A]: ' A 2>/dev/null
    printf '%s\n' "$reply"
)
[[ $(answer_to_reply) == C ]] || { echo 'FAIL the answer to the automated or custom question was lost'; exit 1; }

# The custom setup's telemetry question defaults to the --telemetry choice; only an answer changes it.
custom_telemetry() ( # $1 --telemetry value, $2 answer
    eval "$(installer_functions ask customize)"
    printf '%s\n\n\n' "$2" > "$scratch/answers"
    exec 3< "$scratch/answers"
    # shellcheck disable=SC2034 # read by customize and ask
    setup=custom telemetry=$1 prompt_fd=3
    customize 2>/dev/null
    printf '%s\n' "$telemetry"
)
custom_rest() (
    eval "$(installer_functions ask customize)"
    printf 'n\n2\n3\n' > "$scratch/answers"; exec 3< "$scratch/answers"
    # shellcheck disable=SC2034 # read by customize and ask
    setup=custom telemetry=on prompt_fd=3
    customize 2>/dev/null
    # shellcheck disable=SC2154 # set by customize
    printf '%s %s %s\n' "$telemetry" "$delegate" "$expiry_spec"
)
[[ $(custom_rest) == 'off falcon 63072000r' ]] || { echo "FAIL custom answers ignored: $(custom_rest)"; exit 1; }
for case_line in 'off - off' 'on - on' 'off y on' 'on n off' 'off N off'; do
    read -r given answer expected <<< "$case_line"
    [[ $answer != - ]] || answer=''
    got=$(custom_telemetry "$given" "$answer")
    [[ $got == "$expected" ]] ||
        { echo "FAIL custom setup with --telemetry $given and answer '$answer' gave telemetry $got"; exit 1; }
done
echo 'PASS installer custom setup keeps --telemetry as the default'

# The release is archived with umask 0002 (docs/GOVERNANCE.md). --uninstall runs register.sh / install-scheduler.sh
# from the unpacked tree, whose helpers refuse a group-writable privileged path, so the unpack drops group and other
# write bits on both platforms.
release_tree=$scratch/release-src/nodely-updater-1.2.3
mkdir -p "$release_tree/lib"
printf '#!/bin/bash\n' > "$release_tree/updater.sh"; printf '{}\n' > "$release_tree/release-sources.json"
printf '#!/bin/bash\n' > "$release_tree/lib/scheduler-files.sh"
chmod 775 "$release_tree" "$release_tree/lib"; chmod 664 "$release_tree/release-sources.json" "$release_tree/lib/scheduler-files.sh"
chmod 775 "$release_tree/updater.sh"
tar -czf "$scratch/nodely-updater-1.2.3.tar.gz" -C "$scratch/release-src" nodely-updater-1.2.3
for unix_installer in "$root/install-macos.sh" "$root/install-linux.sh"; do
    out=$(
        tmp=$scratch/unpack-${unix_installer##*-}; mkdir "$tmp"; cp "$scratch/nodely-updater-1.2.3.tar.gz" "$tmp/"
        eval "$(awk 'index($0, "extract_release() {") == 1 {p=1} p {print} p && /^}$/ {exit}' "$unix_installer")"
        die() { printf 'DIE %s\n' "$*"; exit 1; }
        # shellcheck disable=SC2034 # read by extract_release
        release_name=nodely-updater-1.2.3.tar.gz version=1.2.3
        extract_release
        find "$tmp/extract" -perm -g+w -o -perm -o+w
    ) || { echo "FAIL ${unix_installer##*/} did not unpack the release"; printf '%s\n' "$out" >&2; exit 1; }
    [[ -z $out ]] || { echo "FAIL ${unix_installer##*/} left writable paths in the unpacked release"; printf '%s\n' "$out" >&2; exit 1; }
done
echo 'PASS both installers unpack a umask-0002 release without group or other write bits'
# gpg and jq can be in Homebrew only, outside a sudo PATH: --uninstall looks for Homebrew before it fetches the release.
uninstall_block=$(awk '/^if \[\[ \$uninstall == true \]\]; then$/ {p=1} p {print} p && /^fi$/ {exit}' "$installer")
grep -n 'find_brew\|fetch_release' <<< "$uninstall_block" | head -1 | grep -q find_brew ||
    { echo 'FAIL --uninstall fetches the release before looking for Homebrew'; exit 1; }
echo 'PASS --uninstall finds Homebrew gpg and jq before it fetches the release'

# B127: --uninstall right after an install. RunAtLoad starts the job's first poll, which sleeps up to 290 s (--splay)
# before it takes the updater lock. The uninstall waits for a held lock with a progress line, then boots out a job that
# has not taken it; it never boots out a job without holding the lock. lib/uninstall.sh runs with the real shlock and
# PlistBuddy, against a stand-in launchctl and a register.sh --uninstall that refuses a running job as the real one does.
if [[ $(uname -s) == Darwin ]]; then
    mac_uninstall_case() { # name, lock (free|brief|held), poll (running|idle), lock_wait_seconds
        local u=$scratch/b127-$1 holder=''
        rm -rf "$u"; mkdir -p "$u/bin" "$u/src/examples/launchd" "$u/state" "$u/config" "$u/opt" "$u/prepared/scheduler"
        : > "$u/calls"; touch "$u/opt/updater.sh" "$u/loaded"
        if [[ $3 == running ]]; then touch "$u/poll"; fi
        cat > "$u/bin/launchctl" <<'FAKE'
#!/bin/bash
echo "launchctl $*" >> "$B127/calls"
case $1 in
    print) [[ -e $B127/loaded ]] || exit 113
        if [[ -e $B127/poll ]]; then printf '\tstate = running\n'; else printf '\tstate = not running\n'; fi;;
    bootout) rm -f "$B127/loaded" "$B127/poll";;
    bootstrap) touch "$B127/loaded";;
esac
exit 0
FAKE
        cat > "$u/src/examples/launchd/register.sh" <<'FAKE'
#!/bin/bash
# The real register.sh --uninstall check: refuse while the job runs.
set -euo pipefail
if launchctl print system/org.nodely.updater >/dev/null 2>&1; then
    if launchctl print system/org.nodely.updater | grep -Eq '^[[:space:]]*state = running'; then echo 'retry after the current apply finishes' >&2; exit 1; fi
    launchctl bootout system/org.nodely.updater
fi
echo 'SCHEDULER removed' >&2
FAKE
        chmod +x "$u/bin/launchctl"
        if [[ $2 != free ]]; then # An apply holds the lock: briefly, or past the uninstall's wait.
            local hold=2; [[ $2 == brief ]] || hold=8
            # Not a child of this shell: an unreaped zombie would still look alive to shlock.
            holder=$(sleep "$hold" >/dev/null 2>&1 & echo $!)
            shlock -p "$holder" -f "$u/state/native.lock"
        fi
        printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>ProgramArguments</key><array><string>/bin/bash</string><string>%s</string><string>apply</string><string>%s</string></array></dict></plist>\n' \
            "$u/opt/updater.sh" "$u/config/node.json" > "$u/prepared/scheduler/base.plist"
        (
            export B127=$u PATH=$u/bin:$PATH
            source=$root
            # shellcheck source=lib/uninstall.sh
            source "$root/lib/uninstall.sh"
            source=$u/src
            say() { printf '%s  %s\n' "$1" "$2" >&2; }; die() { printf 'DIE %s\n' "$*" >&2; exit 1; }
            trusted_path() { :; }
            # shellcheck disable=SC2034 # read by lib/uninstall.sh
            install_dir=$u/opt config_dir=$u/config state_dir=$u/state config_file=$u/config/node.json \
                prepared_dir=$u/prepared sudoers_file=$u/sudoers lock_wait_seconds=$4 lock_retry_seconds=1
            jq -n --arg s "$state_dir" '{state_dir:$s,app_id:1}' > "$config_file"
            remove_installation
        ) 2>&1 || :
        if [[ -n $holder ]]; then kill "$holder" 2>/dev/null || :; fi
    }
    mac_calls() { paste -sd ' ' "$scratch/b127-$1/calls"; }
    # The first poll after an install: the job runs (splay), the lock is free.
    out=$(mac_uninstall_case first-poll free running 30)
    if grep -q '^DIE' <<< "$out" || ! grep -q "Saved $scratch/b127-first-poll/state.removed-" <<< "$out" ||
        [[ $(mac_calls first-poll) != *'launchctl bootout system/org.nodely.updater'* || -e $scratch/b127-first-poll/loaded ]]; then
        echo 'FAIL --uninstall right after an install does not boot out the unlocked first poll and remove NodeUp'
        printf '%s\n%s\n' "$out" "$(mac_calls first-poll)" >&2; exit 1
    fi
    # An apply holds the lock for two seconds: the uninstall waits with a progress line, then removes NodeUp.
    out=$(mac_uninstall_case brief-apply brief idle 30)
    if grep -q '^DIE' <<< "$out" || ! grep -q 'A scheduled poll holds the updater lock: waiting up to' <<< "$out" ||
        ! grep -q "Saved $scratch/b127-brief-apply/state.removed-" <<< "$out"; then
        echo 'FAIL --uninstall does not wait for a running apply to release the lock'; printf '%s\n' "$out" >&2; exit 1
    fi
    # An apply holds the lock past the wait: the uninstall stops, and never boots out the job or removes anything.
    out=$(mac_uninstall_case long-apply held running 2)
    if ! grep -q '^DIE a scheduled poll still holds the updater lock after' <<< "$out" ||
        grep -q 'launchctl bootout' <<< "$(mac_calls long-apply)" || [[ ! -d $scratch/b127-long-apply/state ]]; then
        echo 'FAIL --uninstall booted out the job or removed NodeUp while an apply held the lock'
        printf '%s\n%s\n' "$out" "$(mac_calls long-apply)" >&2; exit 1
    fi
    echo 'PASS --uninstall right after an install boots out the unlocked first poll, waits for a running apply, never interrupts one'
fi
# B127: the job's splay comes before the updater lock, and SIGTERM (systemctl stop, launchctl bootout) ends it at once:
# Bash would defer its TERM trap until a foreground sleep of up to 290 s returned.
splay_dir=$scratch/b127-splay; mkdir -p "$splay_dir"; echo '{}' > "$splay_dir/node.json"
# Not a child of this shell, so kill -0 sees it exit.
splay_pid=$(bash "$root/updater.sh" apply "$splay_dir/node.json" --splay 3600 >/dev/null 2>&1 & echo $!)
for _ in $(seq 100); do pgrep -P "$splay_pid" sleep >/dev/null && break; sleep 0.1; done
pgrep -P "$splay_pid" sleep >/dev/null || { kill -KILL "$splay_pid" 2>/dev/null || :; echo 'FAIL the updater did not reach its splay'; exit 1; }
splay_sleep=$(pgrep -P "$splay_pid" sleep)
kill -TERM "$splay_pid"
for _ in $(seq 30); do kill -0 "$splay_pid" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$splay_pid" 2>/dev/null; then
    kill -KILL "$splay_pid" "$splay_sleep" 2>/dev/null || :
    echo 'FAIL a poll in its splay ignores SIGTERM until the sleep returns'; exit 1
fi
if kill -0 "$splay_sleep" 2>/dev/null; then kill "$splay_sleep"; echo 'FAIL the stopped poll left its splay sleep running'; exit 1; fi
echo 'PASS a poll in its splay, before the updater lock, ends at once on SIGTERM'

# Setup installs a missing jq with Homebrew. curl, tar and shasum come with macOS (Homebrew's curl is keg-only and would
# not reach PATH), so a PATH without them stops with a pointer to /usr/bin instead of a Homebrew install.
tools_farm=$scratch/tools; mkdir "$tools_farm"
for tool in tar shasum curl; do
    command -v "$tool" >/dev/null 2>&1 || continue
    ln -s "$(command -v "$tool")" "$tools_farm/$tool"
done
if [[ -e $tools_farm/tar && -e $tools_farm/shasum && -e $tools_farm/curl ]] && command -v jq >/dev/null; then
    real_jq=$(command -v jq) real_ln=$(command -v ln)
    missing_tools() (
        eval "$(installer_functions ensure_tools)"
        step() { :; }; die() { printf 'DIE %s\n' "$*"; exit 1; }; find_brew() { :; }; ensure_sha512_256() { :; }
        brew_as_owner() { # install TOOL
            printf 'brew %s\n' "$*"
            [[ $2 != jq ]] || "$real_ln" -s "$real_jq" "$tools_farm/jq"
        }
        # shellcheck disable=SC2034 # read by ensure_tools
        plan_only=false PATH=$tools_farm
        ensure_tools && echo READY
    )
    out=$(missing_tools) || :
    [[ $out == $'brew install jq\nREADY' ]] ||
        { echo 'FAIL setup did not install a missing jq'; printf '%s\n' "$out" >&2; exit 1; }
    rm "$tools_farm/curl"
    out=$(missing_tools) || :
    if ! grep -qF 'DIE missing curl: curl, tar and shasum are part of macOS' <<< "$out" || grep -q '^brew' <<< "$out"; then
        echo 'FAIL a missing curl was not reported as a PATH problem'; printf '%s\n' "$out" >&2; exit 1
    fi
    echo 'PASS installer installs a missing jq and reports a missing curl'
else
    echo 'SKIP missing-tools check needs tar, shasum, curl and jq'
fi

# The installer gives up unless the node answers as synced with an active participation key that is registered on
# chain. probe_node runs against canned algod answers; every refusal and the one accepted node are checked.
if python3 -c '' >/dev/null 2>&1 && command -v jq >/dev/null && command -v curl >/dev/null; then
    api=$scratch/api data=$scratch/node; mkdir -p "$api" "$data"
    token=$(printf 'a%.0s' $(seq 64))
    printf '%s' "$token" > "$data/algod.admin.token"
    python3 -I "$root/tests/fake-algod-api.py" "$token" "$api" > "$scratch/port" &
    api_pid=$!
    trap 'kill "$api_pid" 2>/dev/null || :; rm -rf "$scratch"' EXIT
    for _ in $(seq 50); do [[ -s $scratch/port ]] && break; sleep 0.1; done
    port=$(cat "$scratch/port")
    [[ $port =~ ^[0-9]+$ ]] || { echo 'FAIL fake algod did not start'; exit 1; }
    printf '%s\n' "$$" > "$data/algod.pid"
    printf '127.0.0.1:%s\n' "$port" > "$data/algod.net"
    acct=$(printf 'B%.0s' $(seq 58)) round=1000
    node_case() { # status-patch block-age-seconds participation-json account-participation-json [account-status]
        local now; now=$(date +%s)
        jq -n --argjson r "$round" "{\"last-round\":\$r,\"catchup-time\":0,\"time-since-last-round\":2000000000} | $1" > "$api/status.json"
        jq -n --argjson r "$round" --argjson ts "$((now - $2))" '{block:{rnd:$r,ts:$ts}}' > "$api/block.json"
        printf '%s\n' "$3" > "$api/participation.json"
        jq -n --arg a "$acct" --argjson r "$round" --arg status "${5:-Online}" --argjson p "$4" \
            '{address:$a,round:$r,status:$status,participation:$p}' > "$api/account-$acct.json"
        (
            eval "$(installer_functions api_get probe_node)"
            tmp=$scratch/probe; rm -rf "$tmp"; mkdir "$tmp"
            # shellcheck disable=SC2154 # set by probe_node
            probe_node "$$" "$data" /nowhere && printf 'ACCEPTED %s %s\n' "$node_round" "$node_user"
        ) 2>&1 || :
    }
    vote=$(jq -nr '"B"*42+"E="')
    selection=$(jq -nr '"C"*42+"I="')
    key=$(jq -nc --arg v "$vote" --arg s "$selection" '{"vote-participation-key":$v,"selection-participation-key":$s}')
    keys() { # first last
        jq -nc --arg a "$acct" --argjson k "$key" --argjson f "$1" --argjson l "$2" \
            '[{address:$a,key:($k+{"vote-first-valid":$f,"vote-last-valid":$l})}]'
    }
    onchain() { # first last [vote key]
        jq -nc --argjson k "$key" --argjson f "$1" --argjson l "$2" --arg v "${3:-$vote}" \
            '$k+{"vote-first-valid":$f,"vote-last-valid":$l,"vote-participation-key":$v}'
    }
    out=$(node_case . 3 "$(keys 1 2000)" "$(onchain 1 2000)")
    grep -qx "ACCEPTED $round $(id -un)" <<< "$out" ||
        { echo 'FAIL a synced node with a registered active key was refused'; printf '%s\n' "$out" >&2; exit 1; }
    refuse_node() { # label, node_case arguments...
        local label=$1; shift
        out=$(node_case "$@")
        if grep -q ACCEPTED <<< "$out"; then echo "FAIL installer accepted a node with $label"; exit 1; fi
    }
    refuse_node 'catchup in progress' '."catchup-time"=5000000000' 3 "$(keys 1 2000)" "$(onchain 1 2000)"
    refuse_node 'no round for two minutes' '."time-since-last-round"=130000000000' 3 "$(keys 1 2000)" "$(onchain 1 2000)"
    refuse_node 'an unsupported protocol' '."stopped-at-unsupported-round"=true' 3 "$(keys 1 2000)" "$(onchain 1 2000)"
    refuse_node 'a ten-minute-old last block' . 600 "$(keys 1 2000)" "$(onchain 1 2000)"
    refuse_node 'no participation key' . 3 '[]' "$(onchain 1 2000)"
    refuse_node 'an expired participation key' . 3 "$(keys 1 900)" "$(onchain 1 900)"
    refuse_node 'a participation key not yet valid' . 3 "$(keys 1500 3000)" "$(onchain 1500 3000)"
    refuse_node 'no on-chain registration' . 3 "$(keys 1 2000)" null
    refuse_node 'an offline account with stale registration' . 3 "$(keys 1 2000)" "$(onchain 1 2000)" Offline
    refuse_node 'another key registered on chain' . 3 "$(keys 1 2000)" "$(onchain 1 2000 "$selection")"
    refuse_node 'a superseded local key' . 3 "$(keys 1 2000 | jq '.[0]."effective-last-valid"=999')" "$(onchain 1 2000)"
    refuse_node 'a pending local key' . 3 "$(keys 1 2000 | jq '.[0]."effective-first-valid"=1001')" "$(onchain 1 2000)"
    refuse_node 'missing matching key fields' . 3 "$(keys 1 2000 | jq 'del(.[0].key."selection-participation-key")')" \
        "$(onchain 1 2000 | jq 'del(."selection-participation-key")')"
    refuse_node 'zero key material' . 3 "$(keys 1 2000 | jq '.[0].key."vote-participation-key"=("A"*43+"=")')" \
        "$(onchain 1 2000 | jq '."vote-participation-key"=("A"*43+"=")')"
    printf '%s\n' 999999 > "$data/algod.pid"
    refuse_node 'algod.pid naming another process' . 3 "$(keys 1 2000)" "$(onchain 1 2000)"
    printf '%s\n' "$$" > "$data/algod.pid"
    # The refusals above count only if the stub still answers: the accepted node must still be accepted.
    out=$(node_case . 3 "$(keys 1 2000)" "$(onchain 1 2000)")
    grep -q ACCEPTED <<< "$out" || { echo 'FAIL the stub algod stopped answering during the refusal checks'; exit 1; }
    out=$(
        eval "$(installer_functions discover_node)"
        step() { :; }; die() { printf 'DIE %s\n' "$*"; exit 1; }
        tmp=$scratch/probe; find_running_nodes() { : > "$tmp/candidates"; }
        discover_node
    ) || :
    grep -qF 'DIE no running algod' <<< "$out" || { echo 'FAIL installer went on without a running algod'; exit 1; }
    # B122: the refusal says why, with the same words on Linux, macOS and Windows: a synced node without an active
    # participation key registered on chain is told to register one, not to wait for catchup.
    discover_refusal() { # installer, node_case arguments...
        local from=$1; shift
        node_case "$@" >/dev/null
        (
            eval "$(installer=$root/$from installer_functions api_get probe_node discover_node)"
            step() { :; }; say() { :; }; die() { printf 'DIE %s\n' "$*"; exit 1; }
            tmp=$scratch/probe; rm -rf "$tmp"; mkdir "$tmp"
            find_running_nodes() { printf '%s\t%s\t%s\n' "$$" "$data" /nowhere > "$tmp/candidates"; }
            discover_node
        ) 2>&1 || :
    }
    no_key='DIE the running node is synced but has no active participation key registered on chain: generate a participation key on this node, register it on chain by taking the account online with it, then rerun'
    for from in install-macos.sh install-linux.sh; do
        for fixture in 'no participation key|[]|null' "another key registered on chain|$(keys 1 2000)|$(onchain 1 2000 "$selection")"; do
            IFS='|' read -r label local_keys registration <<< "$fixture"
            out=$(discover_refusal "$from" . 3 "$local_keys" "$registration")
            [[ $out == "$no_key" ]] || { echo "FAIL $from refused a synced node with $label as: $out"; exit 1; }
        done
        out=$(discover_refusal "$from" '."catchup-time"=5000000000' 3 "$(keys 1 2000)" "$(onchain 1 2000)")
        [[ $out == 'DIE the running node is not synced: wait for catchup to finish and rerun' ]] ||
            { echo "FAIL $from refused a catching-up node as: $out"; exit 1; }
    done
    node_case . 3 "$(keys 1 2000)" "$(onchain 1 2000)" >/dev/null  # the plan scenarios below need the accepted node again
    echo 'PASS macOS and Linux refusals tell catchup from a missing registered participation key'
    echo 'PASS installer refuses a node that is not running, not synced or without a registered active key'

    # Run the setup menu through the plan exit, with real REST calls to
    # the fixture. Stub only the host tools and process enumeration. No
    # release fetch or installation code is included in the test shell.
    mkdir -p "$scratch"/{brew,func}/bin
    touch "$scratch/brew/bin/algod" "$scratch/func/bin/algod"
    jq -n --arg creator "$creator" '{params:{creator:$creator}}' > "$api/app-123.json"
    plan_body=$(awk '/^show_plan$/ {p=1} p {print} /"Plan only: / {end=1} end && /^fi$/ {exit}' "$installer")
    [[ $plan_body == *'"Plan only: '* && $plan_body != *'fetch_release'* ]] || { echo 'FAIL missing plan boundary'; exit 1; }
    # shellcheck disable=SC2034 # variables used by the installer code
    fixture_plan() { # adapter, initial telemetry, answers, [gate app], [creator]
        eval "$(grep -E '^(say|die|step)\(\) \{.*\}$' "$installer")"
        eval "$(installer_functions show_plan ask customize api_get probe_node discover_node decide_node check_gate expiry_round binary_only_releases algod_telemetry_on telemetry_state)"
        # shellcheck disable=SC2034 # read by the plan code
        local system_path=/usr/bin:/bin:/usr/sbin:/sbin
        root_tool_dir() { return 1; }
        local tmp=$scratch/probe FUNC_DATA_DIR=$scratch/func fixture_data=$data
        setup=auto no_prompt=false plan_only=true telemetry=$2 delegate=ed25519 expiry_spec=31536000r
        local prompt_fd=3 app_id=${4:-123} creator=${5:-$creator} node_port='' gpgv_dir=''
        exec 3<<< "$3"
        fixture_bin="$scratch/$1/bin"
        ensure_tools() { :; }
        find_running_nodes() { printf '%s\t%s\t%s\n' "$$" "$fixture_data" "$fixture_bin" > "$tmp/candidates"; }
        find_label() { return 1; }
        find_brew() { brew_bin=$scratch/brew/bin/brew; brew_owner=$(id -un); }
        sudo() {
            [[ $* == *' --prefix algorandfoundation/node/algorand' ]] || return 1
            printf '%s\n' "$scratch/brew"
        }
        dscacheutil() { printf 'dir: %s\n' "$scratch"; }
        eval "$plan_body"
        echo 'FAIL missing plan exit'; exit 1
    }
    for pair in 'brew / goal' 'func / launchd'; do
        for choice in on off; do
            out=$(fixture_plan "${pair%% *}" "$choice" A 2>&1) || { printf '%s\n' "$out" >&2; exit 1; }
            grep -qF "Plan only: $pair, telemetry $choice, delegate ed25519, expiry 31537000" <<< "$out" ||
                { echo 'FAIL automatic plan'; printf '%s\n' "$out" >&2; exit 1; }
            grep -qF 'Gate app 123 found' <<< "$out" || { echo 'FAIL missing gate confirmation'; exit 1; }
        done
        out=$(fixture_plan "${pair%% *}" on $'C\nn\n2\n3' 2>&1) || { printf '%s\n' "$out" >&2; exit 1; }
        grep -qF "Plan only: $pair, telemetry off, delegate falcon, expiry 63073000" <<< "$out" ||
            { echo 'FAIL custom plan'; printf '%s\n' "$out" >&2; exit 1; }
        echo "PASS mock $pair plans with telemetry on, off and custom setup"
    done
    # B111: the plan line names the real state of a node whose algod telemetry is already on.
    printf '{"Enable":true}\n' > "$data/logging.config"
    out=$(fixture_plan brew off A 2>&1) || { printf '%s\n' "$out" >&2; exit 1; }
    rm -f "$data/logging.config"
    grep -qF 'Plan only: brew / goal, telemetry on (already enabled on this node), delegate ed25519' <<< "$out" ||
        { echo 'FAIL plan with --telemetry off on a node with algod telemetry on'; printf '%s\n' "$out" >&2; exit 1; }
    echo 'PASS mock plan with --telemetry off on a node with algod telemetry on says on (already enabled)'
    if out=$(fixture_plan brew on A 999 2>&1); then echo 'FAIL missing gate accepted'; exit 1; fi
    grep -qF "does not exist on this node's network" <<< "$out" || { printf '%s\n' "$out" >&2; exit 1; }
    if out=$(fixture_plan func off A 123 "$acct" 2>&1); then echo 'FAIL wrong gate creator accepted'; exit 1; fi
    grep -qF 'was not created by the gate creator' <<< "$out" || { printf '%s\n' "$out" >&2; exit 1; }
    echo 'PASS mock plans refuse missing gate and wrong gate creator'
else
    echo 'SKIP node refusal checks need python3, jq and curl'
fi

# (4.4) The "Binary-only releases" step reports gpgv: found, or missing with the package to install
# (--plan installs nothing; setup offers it). Run with a PATH that has no gpgv.
binary_only_step() { # $1 plan_only, $2 reply
    (
        eval "$(grep -E '^(say|step)\(\) \{.*\}$' "$installer"; awk '/^ask\(\) \{/,/^}$/' "$installer")"
        eval "$(awk '/^binary_only_releases\(\) \{$/,/^}$/' "$installer")"
        # shellcheck disable=SC2034
        plan_only=$1 no_prompt=false prompt_fd=0
        # shellcheck disable=SC2123
        PATH=$scratch/step-bin
        binary_only_releases <<< "$2"
    ) 2>&1
}
mkdir -p "$scratch/step-bin"
for tool in dirname awk; do ln -sf "$(command -v "$tool")" "$scratch/step-bin/$tool"; done
out=$(binary_only_step true '')
# shellcheck disable=SC2015
grep -qF 'Binary-only releases' <<< "$out" && grep -qF 'gpgv is missing: this node will refuse binary-only releases and early releases that Algorand signs; install gnupg (Homebrew) to verify them' <<< "$out" ||
    { echo 'FAIL the plan does not report the missing gpgv'; printf '%s\n' "$out" >&2; exit 1; }

printf '#!/bin/sh\n' > "$scratch/step-bin/gpgv"; chmod 755 "$scratch/step-bin/gpgv"
out=$(binary_only_step true '')
grep -qF 'gpgv found: binary-only releases are verified with the pinned Algorand keys' <<< "$out" ||
    { echo 'FAIL the step does not report gpgv'; printf '%s\n' "$out" >&2; exit 1; }
echo 'PASS installer step "Binary-only releases" reports gpgv or the package to install'

# A root job's PATH gets only a root-owned gpgv: the user-owned one above is refused (Homebrew's belongs to the
# Homebrew user); on macOS the system's root-owned /usr/bin/true, with only /usr/lib libraries, passes.
(
    eval "$(installer_functions resolved_tool root_owned_tool root_owned_chain)"
    if root_owned_tool "$scratch/step-bin/gpgv"; then echo 'FAIL a user-owned gpgv passed as root-owned'; exit 1; fi
    if [[ $(uname -s) == Darwin ]] && command -v otool >/dev/null; then root_owned_tool /usr/bin/true || { echo 'FAIL /usr/bin/true refused'; exit 1; }; fi
) || exit 1
grep -qF 'is not root-owned: this root job will refuse binary-only releases and early releases that Algorand signs' "$installer" || { echo 'FAIL no warning for a gpgv a root job cannot use'; exit 1; }
echo 'PASS a root job (FUNC) gets only a root-owned gpgv on its PATH'

# The folders and tools a root job may use, on every platform with stand-ins for stat and otool: everything under a
# folder named brewuser belongs to the Homebrew user, the rest to root; a tool's libraries are listed in FILE.libs.
rj=$(cd -P "$scratch" && pwd)/rootjob
mkdir -p "$rj"/{sys,emptysys,safe,brewuser/bin,brewuser/lib}
printf '#!/bin/sh\n' | tee "$rj/sys/jq" "$rj/safe/jq" "$rj/safe/gpgv" "$rj/brewuser/bin/jq" "$rj/brewuser/bin/gpgv" >/dev/null
chmod 755 "$rj"/sys/jq "$rj"/safe/{jq,gpgv} "$rj"/brewuser/bin/{jq,gpgv}
touch "$rj/brewuser/lib/libonig.5.dylib"
mkdir "$rj/copied" "$rj/brewuser/links" "$rj/unread"
cp "$rj/safe/jq" "$rj/copied/jq"; cp "$rj/safe/jq" "$rj/unread/jq"
ln -s "$rj/safe/jq" "$rj/brewuser/links/jq"; ln -s "$rj/safe/gpgv" "$rj/brewuser/links/gpgv"
echo /usr/lib/libSystem.B.dylib | tee "$rj/safe/jq.libs" "$rj/safe/gpgv.libs" "$rj/brewuser/bin/jq.libs" "$rj/brewuser/bin/gpgv.libs" >/dev/null
printf '%s\n' /usr/lib/libSystem.B.dylib "$rj/brewuser/lib/libonig.5.dylib" > "$rj/copied/jq.libs"
rootjob_stubs() {
    stat() { case $2:${*: -1} in %u:*/brewuser*) echo 501;; %u:*) echo 0;; *) echo 755;; esac; }
    otool() { [[ -f $2.libs ]] || return 1; echo "$2:"; sed 's/$/ (compatibility version 1.0.0)/' "$2.libs"; }
    uname() { echo Darwin; }
}
root_block=$(awk '/^if \[\[ \$scheduled_uid == 0 \]\]; then$/ {p=1} p {print} p && /job_path=\$job_path:\$gpgv_dir/ {exit}' "$installer")
[[ $root_block == *'job_path=$job_path:$gpgv_dir; fi'* ]] || { echo 'FAIL the root job PATH block was not found'; exit 1; }
installer_path() ( # $1 job uid, $2 system folders, $3 other folders on the installer's PATH, $4 gpgv folder
    eval "$(installer_functions resolved_tool root_owned_tool root_owned_chain root_tool_dir)"
    rootjob_stubs
    say() { echo "SAY $2" >&2; }; die() { echo "DIE $*"; exit 1; }
    install() { :; }
    # shellcheck disable=SC2034 # read by the installer block
    scheduled_uid=$1 system_path=$2 gpgv_dir=${4:-} adapter=func brew_bin=$rj/brewuser/bin/brew job_path=''
    PATH=$2:$3:$PATH
    # The machine running this test has its own jq; the block must see only the fixture's.
    type() { local out d IFS=:; out=''; for d in $PATH; do case $d in "$rj"/*) [[ ! -x $d/jq ]] || { echo "$d/jq"; out=1; [[ $1 == -aP ]] || break; };; esac; done; [[ -n $out ]]; }
    eval "$root_block"
    echo "$job_path"
)
expect_path() { # name, wanted, arguments of installer_path
    local got
    got=$(installer_path "${@:3}" 2>"$scratch/rootjob-said") || :
    # shellcheck disable=SC2053 # the wanted value is a pattern
    [[ $got == $2 ]] || { echo "FAIL root job PATH, $1: got '$got', wanted '$2'"; exit 1; }
}
expect_path 'the system jq wins over Homebrew' "$rj/sys" 0 "$rj/sys" "$rj/brewuser/bin"
expect_path "Homebrew's jq is refused" 'DIE *needs a jq that only root can change*' 0 "$rj/emptysys" "$rj/brewuser/bin"
expect_path "a root-owned copy of Homebrew's jq still loads a user's library" 'DIE *needs a jq*' 0 "$rj/emptysys" "$rj/copied"
expect_path 'a jq whose libraries cannot be read is refused' 'DIE *needs a jq*' 0 "$rj/emptysys" "$rj/unread"
expect_path "a user's link to a root-owned jq gives the real folder" "$rj/emptysys:$rj/safe" 0 "$rj/emptysys" "$rj/brewuser/links"
expect_path 'a later root-owned jq is found behind Homebrew' "$rj/emptysys:$rj/safe" 0 "$rj/emptysys" "$rj/brewuser/bin:$rj/safe"
expect_path "a user's gpgv is left out" "$rj/sys" 0 "$rj/sys" "$rj/brewuser/bin" "$rj/brewuser/bin"
grep -qF 'is not root-owned: this root job will refuse' "$scratch/rootjob-said" || { echo 'FAIL no warning for the refused gpgv'; exit 1; }
expect_path "a user's link to a root-owned gpgv gives the real folder" "$rj/sys:$rj/safe" 0 "$rj/sys" "$rj/brewuser/bin" "$rj/brewuser/links"
expect_path "a node owner's job looks in the system folders first" "$rj/sys:/usr/local/bin" 501 "$rj/sys" "$rj/brewuser/bin"
! grep -q 'install .*/usr/local/bin' "$installer" || { echo 'FAIL the installer writes into /usr/local/bin'; exit 1; }
echo 'PASS a root job gets only root-owned folders and a jq with root-owned libraries'

# Homebrew never comes before the system folders while the installer runs as root.
brew_order=$(
    eval "$(installer_functions find_brew | sed "s#/opt/homebrew/bin/brew#$rj/brewuser/bin/brew#")"
    printf '#!/bin/sh\n' > "$rj/brewuser/bin/brew"; chmod 755 "$rj/brewuser/bin/brew"
    stat() { echo alice; }
    PATH=/usr/bin:/bin; find_brew; echo "$PATH"
)
[[ $brew_order == "/usr/bin:/bin:$rj/brewuser/bin" ]] || { echo "FAIL Homebrew precedes the system folders: $brew_order"; exit 1; }
grep -qF 'PATH=$system_path${PATH:+:$PATH}' "$installer" || { echo 'FAIL the installer trusts the order of the PATH it was given'; exit 1; }
echo 'PASS the installer looks in the system folders before Homebrew'

# register.sh applies the same rule to every root job it registers or refreshes, prepared plists included.
job_problem() (
    # shellcheck source=lib/sources.sh
    source "$root/lib/sources.sh"
    rootjob_stubs
    # The caller has already run another jq, which Bash 3.2 would find again on any PATH.
    PATH=$rj/brewuser/bin:$PATH; jq
    root_job_path_problem "$1"
)
find "$rj" -type d -exec chmod 755 {} +  # whatever the umask
mkdir -m 1777 "$rj/sticky"
for job_case in "$rj/safe:$rj/sticky|*can be changed by another user" "$rj/safe:$rj/sticky/absent|*can be changed by another user" "$rj/safe|" "$rj/safe:$rj/absent|" "$rj/safe:$rj/brewuser/bin|*can be changed by another user" \
    "$rj/safe:$rj/brewuser/absent|*can be changed by another user" "$rj/safe:bin|*is not an absolute folder" "$rj/safe::$rj/sys|*is not an absolute folder" \
    "$rj/copied|*or a library it loads can be changed by another user" "$rj/emptysys|no jq in it"; do
    got=$(job_problem "${job_case%%|*}")
    # shellcheck disable=SC2053 # the wanted value is a pattern
    [[ $got == ${job_case#*|} ]] || { echo "FAIL root job PATH ${job_case%%|*}: '$got'"; exit 1; }
done
[[ $(grep -c 'root_job_path_problem "$job_path"' "$root/examples/launchd/register.sh") == 1 ]] || { echo 'FAIL register.sh does not check the PATH of a root job'; exit 1; }
echo 'PASS register.sh refuses a root job PATH that another user can change'

# The updater's own rule (lib/sources.sh) agrees: a root job refuses a gpgv it does not own for the pinned keys.
# On a macOS runner the copy is Homebrew's gpgv, checked with stat -f and otool; elsewhere the system's.
if gpgv_path=$(type -P gpgv); then
    mkdir "$scratch/user-gpgv"; cp "$gpgv_path" "$scratch/user-gpgv/gpgv"
    for tool in uname stat dirname readlink otool awk; do
        if command -v "$tool" >/dev/null; then ln -sf "$(command -v "$tool")" "$scratch/user-gpgv/$tool"; fi
    done
    problem=$(
        # shellcheck source=lib/sources.sh
        source "$root/lib/sources.sh"
        # shellcheck disable=SC2329 # Called by pinned_verification_problem.
        privileged() { return 0; }
        # shellcheck disable=SC2123 # isolate discovery to the fixture
        PATH=$scratch/user-gpgv
        pinned_verification_problem
    )
    [[ $problem == 'gpgv is not root-owned;'* ]] || { echo "FAIL the updater accepted a gpgv a root job does not own: '$problem'"; exit 1; }
    echo 'PASS the updater refuses a gpgv that a root job does not own'
else
    echo 'SKIP no gpgv for the updater root-owned gpgv check'
fi

# B112: on macOS 26 `plutil -replace ProgramArguments.7` inserts a ninth argument instead of replacing the log path,
# and updater.sh then refuses every poll with its usage text. The fake plutil follows that insert behaviour; both
# the installer's register_job and register.sh's template path must end with exactly the eight intended arguments.
if command -v python3 >/dev/null; then
    fake_plist=$root/tests/fixtures/fake-plist-tools.py
    # The stubs replace the absolute PlistBuddy path, which bash would never resolve to a function.
    plist_tools() {
        plutil() { python3 -I "$fake_plist" plutil "$@"; }
        PlistBuddy() { python3 -I "$fake_plist" PlistBuddy "$@"; }
    }
    unstub_plistbuddy() { sed 's#/usr/libexec/PlistBuddy#PlistBuddy#g' "$@"; }
    job_arguments() { python3 -I -c 'import json, plistlib, sys; print(json.dumps(plistlib.load(open(sys.argv[1], "rb"))["ProgramArguments"], separators=(",", ":")))' "$1"; }
    expected_arguments() { # updater, profile, log
        jq -cn --arg u "$1" --arg c "$2" --arg l "$3" '["/bin/bash",$u,"apply",$c,"--splay","290","--log-file",$l]'
    }
    installer_job() ( # $1 scheduled uid, $2 scheduled user: prints the prepared plist's ProgramArguments
        prefix=$scratch/installer-job-$1; mkdir -p "$prefix/install/examples/launchd" "$prefix/install/lib" "$prefix/tmp" "$prefix/prepared"
        cp "$root/examples/launchd/org.nodely.updater.plist" "$prefix/install/examples/launchd/"
        printf '#!/bin/bash\n' > "$prefix/install/examples/launchd/register.sh"
        plist_tools
        install() { [[ $1 != -d ]] || return 0; cp "${@: -2:1}" "${@: -1}"; }
        step() { :; }; say() { :; }; die() { printf 'DIE %s\n' "$*"; exit 1; }
        eval "$(installer_functions register_job | unstub_plistbuddy)"
        # shellcheck disable=SC2034 # read by register_job
        install_dir=$prefix/install tmp=$prefix/tmp prepared_dir=$prefix/prepared config_file=/etc/nodely-updater/node.json \
            scheduled_uid=$1 scheduled_user=$2 job_path=/usr/bin:/bin job_home=/Users/$2 \
            log_file=/var/log/nodely-updater.log job_label=org.nodely.updater
        register_job >&2
        job_arguments "$prefix/prepared/prepared.plist"
    )
    template_block=$(awk 'index($0, "template=$root/examples/launchd/org.nodely.updater.plist") {p=1} p {print} p && /plutil -replace EnvironmentVariables.PATH/ {exit}' "$root/examples/launchd/register.sh")
    [[ $template_block == *'plutil -replace EnvironmentVariables.PATH'* ]] || { echo 'FAIL register.sh template block not found'; exit 1; }
    register_job_from_template() ( # $1 adapter, $2 controller, $3 data owner uid, $4 instance suffix
        jobdir=$scratch/register-$1$4; mkdir -p "$jobdir/data" "$jobdir/home" "$jobdir/brew/bin" "$jobdir/brew/opt/algorand/bin"
        printf '#!/bin/sh\n' > "$jobdir/brew/bin/brew"; chmod 755 "$jobdir/brew/bin/brew"
        jq -n --arg a "$1" --arg c "$2" --arg d "$jobdir/data" --arg b "$jobdir/brew/opt/algorand/bin" \
            '{adapter:$a,controller:$c,data_dir:$d,binary_dir:$b}' > "$jobdir/node.json"
        plist_tools
        eval "$(unstub_plistbuddy "$root/lib/scheduler-files.sh")"
        trusted_path() { :; }; die() { printf 'DIE %s\n' "$*"; exit 1; }
        fake_uid=$3
        stat() { printf '%s\n' "$fake_uid"; }
        id() { if [[ $fake_uid == 0 ]]; then echo root; else echo alice; fi; }
        dscacheutil() { printf 'dir: %s\n' "$jobdir/home"; }
        # shellcheck disable=SC2034 # read by the template block
        cfg=$jobdir/node.json label=org.nodely.updater$4 suffix=$4
        # The block writes its plist under register.sh's scratch directory; use this case's directory instead.
        eval "$(unstub_plistbuddy <<< "${template_block//\$scratch/\$jobdir}")"
        # shellcheck disable=SC2154 # set by the template block
        job_arguments "$plist"
    )
    for job_case in '0 root /var/log/nodely-updater.log' '501 alice /Users/alice/nodely-updater.log'; do
        read -r job_uid job_user job_log <<< "$job_case"
        got=$(installer_job "$job_uid" "$job_user" 2>"$scratch/job-error") ||
            { echo "FAIL installer job for uid $job_uid"; cat "$scratch/job-error" >&2; exit 1; }
        want=$(expected_arguments /opt/nodely-updater/updater.sh /etc/nodely-updater/node.json "$job_log")
        [[ $got == "$want" ]] || { echo "FAIL installer job ProgramArguments for uid $job_uid"; printf 'got  %s\nwant %s\n' "$got" "$want" >&2; exit 1; }
    done
    for job_case in "func launchd 0 _ /var/log/nodely-updater.log" "brew goal 501 -blue $scratch/register-brew-blue/home/nodely-updater-blue.log"; do
        read -r job_adapter job_controller job_uid job_suffix job_log <<< "$job_case"
        [[ $job_suffix != _ ]] || job_suffix=''
        got=$(register_job_from_template "$job_adapter" "$job_controller" "$job_uid" "$job_suffix" 2>"$scratch/job-error") ||
            { echo "FAIL register.sh job for $job_adapter"; cat "$scratch/job-error" >&2; exit 1; }
        want=$(expected_arguments "$root/updater.sh" "$scratch/register-$job_adapter$job_suffix/node.json" "$job_log")
        [[ $got == "$want" ]] || { echo "FAIL register.sh job ProgramArguments for $job_adapter"; printf 'got  %s\nwant %s\n' "$got" "$want" >&2; exit 1; }
    done
    echo 'PASS launchd jobs have exactly eight ProgramArguments with the intended log (installer and register.sh, root and non-root)'
else
    echo 'SKIP launchd ProgramArguments check needs python3'
fi

if [[ $(uname -s) != Darwin ]]; then
    if bash "$installer" --yes >/dev/null 2>&1; then
        echo 'FAIL installer ran on a non-macOS host'; exit 1
    fi
    echo 'PASS installer refuses non-macOS hosts; macOS scenarios skipped'
    exit 0
fi

# A node must be running for the plan; the test covers whichever adapter is
# live, so run it once per installation (Homebrew and FUNC).
expected=${NODEUP_TEST_ADAPTER:-}
if (( EUID != 0 )); then
    sudo -n true >/dev/null 2>&1 || { echo 'SKIP plan scenarios need root'; exit 0; }
    runner=(sudo -n bash "$installer")
else
    runner=(bash "$installer")
fi
plan() {
    "${runner[@]}" --yes --plan --telemetry "$1" --delegate ed25519 \
        --mirror https://mirror.invalid "${@:2}" 2>&1
}
# A PATH with every system tool except jq, so the installer sees jq as missing.
farm=$scratch/bin; mkdir "$farm"
for dir in /usr/local/bin /usr/bin /bin /usr/sbin /sbin; do
    for tool in "$dir"/*; do
        name=${tool##*/}
        [[ -f $tool && -x $tool && $name != jq && $name != apt-get ]] || continue
        [[ -e $farm/$name || -L $farm/$name ]] || ln -s "$tool" "$farm/$name"
    done
done
without_jq() {
    if (( EUID != 0 )); then sudo -n env "PATH=$farm" /bin/bash "$installer" "$@" 2>&1
    else env "PATH=$farm" /bin/bash "$installer" "$@" 2>&1; fi
}
# The installer adds the system folders to its PATH, so jq can be missing only on a macOS without its own.
if [[ ! -x /usr/bin/jq ]]; then
# --plan installs nothing: with jq missing it stops and names what setup would do, and no jq appears.
jq_copies() { ls -l /opt/homebrew/bin/jq /usr/local/bin/jq 2>/dev/null || :; }
before=$(jq_copies)
if out=$(without_jq --yes --plan --telemetry on --delegate ed25519 --mirror https://mirror.invalid); then
    echo 'FAIL plan passed without jq'; printf '%s\n' "$out" >&2; exit 1
fi
grep -qF 'missing jq: --plan installs nothing; setup would install the missing tools with Homebrew' <<< "$out" ||
    grep -qF 'missing jq; install Homebrew' <<< "$out" ||
    { echo 'FAIL plan without jq stopped for another reason'; printf '%s\n' "$out" >&2; exit 1; }
[[ $(jq_copies) == "$before" ]] || { echo 'FAIL plan without jq installed jq'; exit 1; }
echo 'PASS installer plan installs nothing'
else echo 'SKIP a missing jq: this macOS has /usr/bin/jq'; fi

out=$(plan on) || true
if grep -q -- '--plan installs nothing' <<< "$out"; then
    echo 'SKIP plan scenarios need the tools that setup installs; --plan installs nothing'
    exit 0
fi
if grep -q 'no running algod' <<< "$out"; then
    echo 'SKIP no running node; start one and rerun for the plan scenarios'
    exit 0
fi
# With jq outside the system directories a job that runs as root (the FUNC layout) refuses one that is not
# root-owned; the installer never copies it. A node owner's job takes it.
if [[ ! -x /usr/bin/jq ]]; then
    ln -s "$(command -v jq)" "$farm/jq"
    out=$(without_jq --yes --plan --telemetry on --delegate ed25519 --mirror https://mirror.invalid) ||
        grep -qF 'needs a jq that only root can change' <<< "$out" ||
        { echo 'FAIL plan with jq outside the system directories'; printf '%s\n' "$out" >&2; exit 1; }
    [[ $(jq_copies) == "$before" ]] || { echo 'FAIL plan copied jq'; exit 1; }
    unlink "$farm/jq"
    echo 'PASS installer plan with jq outside the system directories'
fi

for telemetry in on off; do
    out=$(plan "$telemetry") || { echo "FAIL plan with telemetry $telemetry"; printf '%s\n' "$out" >&2; exit 1; }
    grep -q 'Adapter brew\|Adapter func\|Adapter archive' <<< "$out" || { echo 'FAIL no adapter detected'; printf '%s\n' "$out" >&2; exit 1; }
    # --telemetry off leaves algod telemetry that the node already has on (B111).
    planned="telemetry $telemetry,"; [[ $telemetry == on ]] || planned='telemetry (off|on \(already enabled on this node\)),'
    grep -qE "$planned" <<< "$out" || { echo "FAIL telemetry $telemetry not planned"; printf '%s\n' "$out" >&2; exit 1; }
    grep -q 'delegate ed25519' <<< "$out" || { echo 'FAIL delegate choice not planned'; printf '%s\n' "$out" >&2; exit 1; }
    grep -qE 'expiry [0-9]+' <<< "$out" || { echo 'FAIL expiry round not planned'; printf '%s\n' "$out" >&2; exit 1; }
    if [[ -n $expected ]]; then
        grep -q "Adapter $expected" <<< "$out" || { echo "FAIL expected adapter $expected"; printf '%s\n' "$out" >&2; exit 1; }
    fi
    echo "PASS installer plan with telemetry $telemetry"
done
# The gate must exist on the node's network with the expected creator before anything is downloaded.
out=$(plan on --app-id 1 --creator "$creator") && { echo 'FAIL installer accepted a gate absent from this network'; exit 1; }
grep -q "does not exist on this node's network\|was not created by the gate creator" <<< "$out" ||
    { echo 'FAIL wrong-network gate refused for another reason'; printf '%s\n' "$out" >&2; exit 1; }
echo 'PASS installer refuses a gate from another network before downloading'
if [[ -n ${NODEUP_TEST_GATE:-} ]]; then
    read -r gate_app gate_creator <<< "$NODEUP_TEST_GATE"
    out=$(plan on --app-id "$gate_app" --creator "$gate_creator") || { echo 'FAIL plan with the network gate'; printf '%s\n' "$out" >&2; exit 1; }
    grep -q "Gate app $gate_app found" <<< "$out" || { echo 'FAIL gate not confirmed'; exit 1; }
    echo "PASS installer confirms gate $gate_app on this network"
fi
echo 'PASS macOS installer scenarios'
