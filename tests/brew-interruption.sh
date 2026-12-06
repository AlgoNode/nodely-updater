# shellcheck shell=bash
# Interrupt the updater immediately before or after the real Homebrew transaction.
crash_brew_upgrade() (
    export NODEUP_TEST_REAL_BREW NODEUP_TEST_BREW_POINT=$1
    NODEUP_TEST_REAL_BREW=$(type -P brew)
    brew() {
        if [[ $1 != upgrade ]]; then "$NODEUP_TEST_REAL_BREW" "$@"; return; fi
        if [[ $NODEUP_TEST_BREW_POINT == after ]]; then "$NODEUP_TEST_REAL_BREW" "$@" || return; fi
        # Bash 3 keeps $$ equal to the updater PID inside the package worker.
        # Stop the supervisor before terminating both processes so neither
        # can advance the journal after the simulated interruption.
        /bin/sh -c 'kill -STOP "$1" && kill -KILL "$PPID" "$1"' nodeup-test "$$"
    }
    export -f brew
    exec "$src/updater.sh" apply "$lab/node.json"
)

interrupt_brew() {
    local point=$1 rc expected_digest expected_message baseline healthy_round attempt
    baseline=$(round)
    for attempt in 1 2 3; do
        rc=0
        crash_brew_upgrade "$point" > "$lab/interrupt-$point.log" 2>&1 || rc=$?
        cat "$lab/interrupt-$point.log"
        if [[ $rc == 137 ]]; then break; fi
        [[ $rc == 0 ]] && grep -Fq 'Outside authorized start window' "$lab/interrupt-$point.log" || return 1
        sleep 5
    done
    [[ $rc == 137 && $(jq -er .phase "$lab/state/transaction.json") == package ]] || return 1
    expected_digest=$initial_digest
    expected_message='Previous installation restored'
    if [[ $point == after ]]; then
        expected_digest=$(awk '$1=="algod"{print $2}' "$lab/args")
        expected_message='Verified the installed daemon and advancing ledger'
    fi
    [[ $(sha256sum "$bin/algod" | cut -d' ' -f1) == "$expected_digest" ]] || return 1
    poll apply > "$lab/recover-$point.log" || { cat "$lab/recover-$point.log"; return 1; }
    grep -F "$expected_message" "$lab/recover-$point.log" || return 1
    [[ ! -e $lab/state/transaction.json && $(keys) == "$initial_keys" ]] || return 1
    healthy_round=$(advance "$baseline") || return 1
    echo "PASS interrupted $point Homebrew upgrade, recovered digest $expected_digest at round $healthy_round"
}
