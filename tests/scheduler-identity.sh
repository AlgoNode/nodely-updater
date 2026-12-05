#!/bin/bash
# Exercise the real calling cgroup and manager, including systems without a session bus.
set -euo pipefail
src=$(cd "$(dirname "$0")/.." && pwd)
if [[ ${1:-} == probe ]]; then
    source "$src/lib/install.sh"
    os=Linux; controller=goal; die() { echo "$*" >&2; exit 1; }
    if [[ ${2:-} == mismatch ]]; then INVOCATION_ID=00000000000000000000000000000000; fi
    check_scheduler
    exit
fi
name=nodeup-identity-$$
for test_case in control-group process mismatch; do
    mode=$test_case; [[ $mode != mismatch ]] || mode=process
    unit=$name-$test_case
    # Poll the service result. --wait requires a session bus on older systemd.
    rc=0
    systemd-run --user --unit="$unit" -p Type=oneshot -p RemainAfterExit=yes -p KillMode="$mode" /bin/bash "$src/tests/scheduler-identity.sh" probe "$test_case" || rc=$?
    for _ in {1..100}; do
        state=$(systemctl --user show -p ActiveState --value "$unit")
        [[ $state == activating ]] || break
        sleep .1
    done
    if [[ $test_case == process ]]; then
        [[ $rc == 0 && $state == active ]]
    else
        [[ $state == failed ]]
        for _ in {1..50}; do
            log=$(journalctl --user -u "$unit.service" --no-pager -o cat)
            if grep -Fq 'requires KillMode=process' <<< "$log"; then break; fi
            sleep .1
        done
        grep -F 'requires KillMode=process' <<< "$log"
    fi
    systemctl --user stop "$unit.service"
    systemctl --user reset-failed "$unit.service" 2>/dev/null || :
    echo "PASS scheduler identity $test_case"
done
