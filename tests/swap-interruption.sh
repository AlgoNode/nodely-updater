# shellcheck shell=bash
# Used only with the compatible patch pair in a disposable systemd guest.
interrupt_swap() {
    local action=$1 expected=$2 phase=$3 state=$lab/state worker=nodeup-crash-$1
    [[ -f /run/nodeup-qa-guest && $controller == systemd && ${NODELY_TEST_ROLLBACK:-0} == 1 ]]
    mkdir -p "$lab/interpose"
    cat > "$lab/interpose/mv" <<'WRAP'
#!/bin/bash
set -eu
/usr/bin/mv "$@"
if [[ ${!#} == "$QA_ALGOD" && ! -e $QA_MARKER ]]; then
    touch "$QA_MARKER"
    exec /usr/bin/sleep 600
fi
WRAP
    chmod 755 "$lab/interpose/mv"
    systemd-run --unit="$worker" --no-block /usr/bin/env "PATH=$lab/interpose:$PATH" "QA_ALGOD=$bin/algod" "QA_MARKER=$lab/$worker" "$src/updater.sh" "$action" "$lab/node.json"
    local deadline=$((SECONDS+800))
    while [[ ! -e $lab/$worker ]]; do ((SECONDS<deadline)) || return 1; sleep 1; done
    [[ $(jq -er .phase "$state/transaction.json") == "$phase" ]]
    systemctl kill --signal=KILL "$worker.service"
    while systemctl is-active --quiet "$worker.service"; do sleep .2; done
    local entry; entry=$(sha256sum "$state/transaction.json")
    systemctl start algorand.service
    if poll apply >"$lab/$worker-refused" 2>&1; then return 1; fi
    grep -F 'node restarted during interrupted' "$lab/$worker-refused"
    [[ $(sha256sum "$state/transaction.json") == "$entry" ]]
    systemctl stop algorand.service
    # The next natural activation recovers the original files from the journal.
    NODEUP_TEST_RECOVERY_MESSAGE="$expected" bash "$src/tests/system-timer.sh" "$lab/node.json"
    [[ ! -e $state/transaction.json && $(sha256sum "$bin/algod" | cut -d' ' -f1) == "$initial_digest" ]]
    echo "PASS $action interrupted after first atomic rename; refused unexpected restart, restored prior digest on timer"
}
