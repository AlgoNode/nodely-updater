#!/bin/bash
# Exercise the Ubuntu/Debian one-line installer. Argument handling and the
# platform refusal run everywhere; adapter and telemetry scenarios need a
# running, synchronized node.
set -euo pipefail
root=$(cd -P -- "$(dirname -- "$0")/.." && pwd)
installer=$root/install-linux.sh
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
if grep -qF 'an updater token' "$root/lib/terminal.sh"; then
    echo 'FAIL the setup menu still asks for an updater token'; exit 1
fi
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

# (4.4) The "Binary-only releases" step reports gpgv: found, or missing with the package to install
# (--plan installs nothing; setup offers it). Run with a PATH that has no gpgv.
binary_only_step() { # $1 plan_only, $2 reply
    (
        eval "$(grep -E '^(say|step)\(\) \{.*\}$' "$installer"; awk '/^ask\(\) \{/,/^}$/' "$installer")"
        apt_updated=false
        eval "$(awk '/^apt_install\(\) \{$/,/^}$/' "$installer")"
        eval "$(grep -E '^have_gpgv\(\) \{.*\}$' "$installer"; awk '/^binary_only_releases\(\) \{$/,/^}$/' "$installer")"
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
grep -qF 'Binary-only releases' <<< "$out" && grep -qF 'gpgv is missing: this node will refuse binary-only releases and early releases that Algorand signs; install gpgv to verify them' <<< "$out" ||
    { echo 'FAIL the plan does not report the missing gpgv'; printf '%s\n' "$out" >&2; exit 1; }
# Setup offers the package; a "n" keeps the node running without it.
printf '#!/bin/sh\necho "apt-get $*" >&2\n' > "$scratch/step-bin/apt-get"; chmod 755 "$scratch/step-bin/apt-get"
out=$(binary_only_step false n)
# shellcheck disable=SC2015
grep -qF 'Install gpgv to verify binary-only releases? [Y/n]' <<< "$out" && ! grep -qF 'apt-get install' <<< "$out" ||
    { echo 'FAIL setup did not offer gpgv'; printf '%s\n' "$out" >&2; exit 1; }
out=$(binary_only_step false y)
grep -qF 'apt-get install -y --no-install-recommends gpgv' <<< "$out" || { echo 'FAIL setup did not install gpgv'; printf '%s\n' "$out" >&2; exit 1; }
# A package manager that installs nothing is reported, not taken for success.
# shellcheck disable=SC2015
grep -qF 'gpgv is still missing after installing gpgv' <<< "$out" && ! grep -qF 'Installed gpgv' <<< "$out" ||
    { echo 'FAIL setup claimed gpgv after an install that provided none'; printf '%s\n' "$out" >&2; exit 1; }
rm "$scratch/step-bin/apt-get"
# Without apt-get, dnf installs gnupg2.
printf '#!/bin/sh\necho "dnf $*" >&2\n' > "$scratch/step-bin/dnf"; chmod 755 "$scratch/step-bin/dnf"
out=$(binary_only_step false y)
grep -qF 'dnf install -y gnupg2' <<< "$out" || { echo 'FAIL setup did not install gnupg2 with dnf'; printf '%s\n' "$out" >&2; exit 1; }
rm "$scratch/step-bin/dnf"
# gpgv2 alone is enough, as for the updater.
printf '#!/bin/sh\n' > "$scratch/step-bin/gpgv2"; chmod 755 "$scratch/step-bin/gpgv2"
out=$(binary_only_step true '')
grep -qF 'gpgv found: binary-only releases are verified with the pinned Algorand keys' <<< "$out" ||
    { echo 'FAIL the step does not accept gpgv2'; printf '%s\n' "$out" >&2; exit 1; }
rm "$scratch/step-bin/gpgv2"
printf '#!/bin/sh\n' > "$scratch/step-bin/gpgv"; chmod 755 "$scratch/step-bin/gpgv"
out=$(binary_only_step true '')
grep -qF 'gpgv found: binary-only releases are verified with the pinned Algorand keys' <<< "$out" ||
    { echo 'FAIL the step does not report gpgv'; printf '%s\n' "$out" >&2; exit 1; }
echo 'PASS installer step "Binary-only releases" reports gpgv or the package to install'

# B127: --uninstall right after an install. The job's first poll can be running without the updater lock; it takes the
# lock before it changes anything (updater.sh lock_update_state). The uninstall waits for a held lock with a progress
# line, then stops a poll that has not taken it; it never stops a job without holding the lock. lib/uninstall.sh runs
# with the real flock and scheduler_disable_timer, against a stand-in systemctl and install-scheduler.sh.
if command -v flock >/dev/null; then
    uninstall_case() { # name, lock (free|brief|held), poll (running|idle), lock_wait_seconds
        local u=$scratch/b127-$1
        rm -rf "$u"; mkdir -p "$u/bin" "$u/src" "$u/state" "$u/config" "$u/opt" "$u/sched"
        : > "$u/state/lock"; : > "$u/calls"; touch "$u/opt/updater.sh" "$u/timer"
        if [[ $3 == running ]]; then touch "$u/poll"; fi
        cat > "$u/bin/systemctl" <<'FAKE'
#!/bin/bash
echo "systemctl $*" >> "$B127/calls"
unit=${!#}
case $1 in
    show) if [[ $* == *LoadState* ]]; then echo loaded; elif [[ -e $B127/poll ]]; then echo activating; else echo inactive; fi;;
    is-active) [[ $unit == *.timer && -e $B127/timer ]] || exit 3;;
    stop) if [[ $unit == *.service ]]; then rm -f "$B127/poll"; else rm -f "$B127/timer"; fi;;
    start) if [[ $unit == *.timer ]]; then touch "$B127/timer"; fi;;
esac
exit 0
FAKE
        cat > "$u/src/install-scheduler.sh" <<'FAKE'
#!/bin/bash
# The real install-scheduler.sh --uninstall check: refuse while the poll runs.
set -euo pipefail
source "$B127_ROOT/lib/scheduler-files.sh"
die() { echo "$*" >&2; exit 1; }
scheduler_disable_timer nodely-updater.timer nodely-updater.service
echo 'SCHEDULER removed' >&2
FAKE
        chmod +x "$u/bin/systemctl"
        if [[ $2 != free ]]; then # An apply holds the lock: briefly, or past the uninstall's wait.
            local hold=2; [[ $2 == brief ]] || hold=8
            flock "$u/state/lock" bash -c "touch '$u/held'; sleep $hold" >/dev/null 2>&1 &
            while [[ ! -e $u/held ]]; do sleep 0.1; done
        fi
        (
            export B127=$u B127_ROOT=$root PATH=$u/bin:$PATH
            source=$root
            # shellcheck source=lib/uninstall.sh
            source "$root/lib/uninstall.sh"
            source=$u/src
            say() { printf '%s  %s\n' "$1" "$2" >&2; }; die() { printf 'DIE %s\n' "$*" >&2; exit 1; }
            trusted_path() { :; }; uname() { echo Linux; }
            # shellcheck disable=SC2034 # read by lib/uninstall.sh
            install_dir=$u/opt config_dir=$u/config state_dir=$u/state config_file=$u/config/node.json \
                managed_scheduler=$u/sched apt_policy=$u/apt lock_wait_seconds=$4 lock_retry_seconds=1
            printf '%s\n' "$config_file" > "$u/sched/config"
            jq -n --arg s "$state_dir" '{state_dir:$s,app_id:1}' > "$config_file"
            remove_installation
        ) 2>&1 || :
        wait
    }
    calls() { paste -sd ' ' "$scratch/b127-$1/calls"; }
    # The first poll after an install: the job runs, the lock is free.
    out=$(uninstall_case first-poll free running 30)
    if grep -q '^DIE' <<< "$out" || ! grep -q "Saved $scratch/b127-first-poll/state.removed-" <<< "$out" ||
        [[ $(calls first-poll) != *'systemctl stop nodely-updater.timer systemctl stop nodely-updater.service'* ]]; then
        echo 'FAIL --uninstall right after an install does not stop the unlocked first poll and remove NodeUp'
        printf '%s\n%s\n' "$out" "$(calls first-poll)" >&2; exit 1
    fi
    # An apply holds the lock for two seconds: the uninstall waits with a progress line, then removes NodeUp.
    out=$(uninstall_case brief-apply brief idle 30)
    if grep -q '^DIE' <<< "$out" || ! grep -q 'A scheduled poll holds the updater lock: waiting up to' <<< "$out" ||
        ! grep -q "Saved $scratch/b127-brief-apply/state.removed-" <<< "$out"; then
        echo 'FAIL --uninstall does not wait for a running apply to release the lock'; printf '%s\n' "$out" >&2; exit 1
    fi
    # An apply holds the lock past the wait: the uninstall stops, and never stops the job or removes anything.
    out=$(uninstall_case long-apply held running 2)
    if ! grep -q '^DIE a scheduled poll still holds the updater lock after' <<< "$out" ||
        grep -q 'systemctl stop' <<< "$(calls long-apply)" || [[ ! -d $scratch/b127-long-apply/state ]]; then
        echo 'FAIL --uninstall stopped the job or removed NodeUp while an apply held the lock'
        printf '%s\n%s\n' "$out" "$(calls long-apply)" >&2; exit 1
    fi
    echo 'PASS --uninstall right after an install stops the unlocked first poll, waits for a running apply, never interrupts one'
else
    echo 'SKIP the Linux --uninstall lock checks need flock'
fi

if [[ $(uname -s) != Linux ]]; then
    if bash "$installer" --yes >/dev/null 2>&1; then
        echo 'FAIL installer ran on a non-Linux host'; exit 1
    fi
    echo 'PASS installer refuses non-Linux hosts; Linux scenarios skipped'
    exit 0
fi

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
for dir in /usr/local/sbin /usr/local/bin /usr/sbin /usr/bin /sbin /bin; do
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
# --plan installs nothing: with jq missing it stops and names what setup would install. The same run without
# --plan reaches the package manager, which shows the stub would have recorded a call.
printf '#!/bin/bash\nprintf "%%s\\n" "$*" >> %q\n[[ $1 == update ]]\n' "$scratch/apt-calls" > "$farm/apt-get"
chmod 755 "$farm/apt-get"
if out=$(without_jq --yes --plan --telemetry on --delegate ed25519 --mirror https://mirror.invalid); then
    echo 'FAIL plan passed without jq'; printf '%s\n' "$out" >&2; exit 1
fi
grep -qE 'missing jq( [a-z0-9]+)*: --plan installs nothing; setup would install jq.* with APT' <<< "$out" ||
    { echo 'FAIL plan without jq stopped for another reason'; printf '%s\n' "$out" >&2; exit 1; }
[[ ! -e $scratch/apt-calls ]] || { echo 'FAIL plan called the package manager'; cat "$scratch/apt-calls" >&2; exit 1; }
if out=$(without_jq --yes --version 9.9.9 --mirror https://mirror.invalid); then
    echo 'FAIL setup accepted a missing archive pin'; exit 1
fi
grep -qF 'installation requires --version and --archive-sha256' <<< "$out" && [[ ! -e $scratch/apt-calls ]] ||
    { echo 'FAIL setup must reject a missing pin before calling APT'; printf '%s\n' "$out" >&2; exit 1; }
if out=$(without_jq --yes --version 9.9.9 --archive-sha256 "$(printf '%064d' 0)" \
    --telemetry on --delegate ed25519 --mirror https://mirror.invalid); then
    echo 'FAIL setup passed without jq'; printf '%s\n' "$out" >&2; exit 1
fi
[[ $(head -1 "$scratch/apt-calls") == update ]] || { echo 'FAIL installer skipped apt-get update'; exit 1; }
grep -q 'install .*jq' "$scratch/apt-calls" ||
    { echo 'FAIL setup without jq did not reach the package manager'; printf '%s\n' "$out" >&2; exit 1; }
echo 'PASS installer plan installs nothing'

out=$(plan on) || true
if grep -q -- '--plan installs nothing' <<< "$out"; then
    echo 'SKIP plan scenarios need the tools that setup installs; --plan installs nothing'
    exit 0
fi
if grep -q 'no running algod' <<< "$out"; then
    echo 'SKIP no running node; start one and rerun for the adapter scenarios'
    exit 0
fi
expected=${NODEUP_TEST_ADAPTER:-}
for telemetry in on off; do
    out=$(plan "$telemetry") || { echo "FAIL plan with telemetry $telemetry"; printf '%s\n' "$out" >&2; exit 1; }
    grep -q 'Adapter deb\|Adapter func\|Adapter archive' <<< "$out" || { echo 'FAIL no adapter detected'; printf '%s\n' "$out" >&2; exit 1; }
    grep -q 'controller systemd\|controller goal' <<< "$out" || { echo 'FAIL no controller detected'; printf '%s\n' "$out" >&2; exit 1; }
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
echo 'PASS Linux installer scenarios'
