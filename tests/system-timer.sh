#!/bin/bash
# Called inside a disposable Linux systemd guest with an authorized private ledger.
set -euo pipefail
src=$(cd "$(dirname "$0")/.." && pwd)
config=$(realpath "$1")
data=$(jq -er .data_dir "$config")
[[ -f /run/nodeup-qa-guest && $(jq -er .network "$data/genesis.json") == updaterqa ]]
name=nodeup-qa-upgrade
dir=/etc/systemd/system
cleanup() {
    systemctl disable --now "$name.timer" >/dev/null 2>&1 || :
    rm -f "$dir/$name.timer" "$dir/$name.service" "$dir/$name.service.d/goal.conf" "$dir/$name.service.d/interruption.conf"
    rmdir "$dir/$name.service.d" 2>/dev/null || :
    systemctl daemon-reload
}
if [[ ${NODEUP_TEST_KEEP_TIMER:-0} != 1 ]]; then trap cleanup EXIT; fi
if [[ ${NODEUP_TEST_PACKAGE_INTERRUPTION:-0} == 1 ]]; then source "$src/tests/package-interruption.sh"; fi
sed "s|^ExecStart=.*|ExecStart=/bin/bash $src/updater.sh apply $config|" "$src/examples/systemd/nodely-updater.service" > "$dir/$name.service"
cp "$src/examples/systemd/nodely-updater.timer" "$dir/$name.timer"
if [[ $(jq -r .controller "$config") == goal ]]; then
    mkdir -p "$dir/$name.service.d"
    cp "$src/examples/systemd/goal-controller.conf" "$dir/$name.service.d/goal.conf"
fi
if [[ ${NODEUP_TEST_PACKAGE_INTERRUPTION:-0} == 1 ]]; then prepare_package_interruption; fi
systemctl daemon-reload
# A prior invocation can have failed before this timer was installed.
if systemctl is-failed --quiet "$name.service"; then systemctl reset-failed "$name.service"; fi
since=$(date +%s)
systemctl enable --now "$name.timer"
if [[ ${NODEUP_TEST_PACKAGE_INTERRUPTION:-0} == 1 ]]; then interrupt_package; fi
message=${NODEUP_TEST_RECOVERY_MESSAGE:-Verified the installed daemon and advancing ledger}
deadline=$((SECONDS+1200))
while ((SECONDS<deadline)); do
    journalctl -u "$name.service" --since "@$since" -o cat --no-pager > /run/nodeup-qa-activation
    if grep -Fq "$message" /run/nodeup-qa-activation; then break; fi
    if systemctl is-failed --quiet "$name.service"; then cat /run/nodeup-qa-activation; exit 1; fi
    sleep 2
done
cat /run/nodeup-qa-activation
if [[ -z ${NODEUP_TEST_RECOVERY_MESSAGE:-} ]]; then grep -Fq 'Starting scheduled upgrade at decision round' /run/nodeup-qa-activation; fi
grep -Fq "$message" /run/nodeup-qa-activation
