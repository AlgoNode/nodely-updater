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
out=$(plan on) || true
if grep -q 'no running algod' <<< "$out"; then
    echo 'SKIP no running node; start one and rerun for the adapter scenarios'
    exit 0
fi
expected=${NODEUP_TEST_ADAPTER:-}
for telemetry in on off; do
    out=$(plan "$telemetry") || { echo "FAIL plan with telemetry $telemetry"; printf '%s\n' "$out" >&2; exit 1; }
    grep -q 'Adapter deb\|Adapter func\|Adapter archive' <<< "$out" || { echo 'FAIL no adapter detected'; printf '%s\n' "$out" >&2; exit 1; }
    grep -q 'controller systemd\|controller goal' <<< "$out" || { echo 'FAIL no controller detected'; printf '%s\n' "$out" >&2; exit 1; }
    grep -q "telemetry $telemetry" <<< "$out" || { echo "FAIL telemetry $telemetry not planned"; printf '%s\n' "$out" >&2; exit 1; }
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
