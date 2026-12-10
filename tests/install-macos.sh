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
# booking-request and signed by the delegate, not approved in Pera Wallet.
scratch=$(mktemp -d); trap 'rm -rf "$scratch"' EXIT
closing_lines() { # $1 config directory
    (
        eval "$(awk '/^summary\(\) \{$/,/^}$/' "$installer")"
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
for expected_line in 'already funded the delegate' 'booking-request' 'Pera Wallet cannot sign bookings' \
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

# Pull named installer functions into the current shell; the tests below stub what they call.
installer_functions() { # names...
    local name
    for name in "$@"; do awk -v n="$name" 'index($0, n "() {") == 1 {p=1} p {print} p && /^}$/ {exit}' "$installer"; done
}

# The plan states what this run will do: the digest check always, the signature only with gpg, and telemetry as chosen.
plan_text() ( # $1 telemetry, $2 setup
    eval "$(installer_functions show_plan)"
    # shellcheck disable=SC2034 # read by show_plan
    telemetry=$1 setup=$2
    show_plan 2>&1
)
out=$(plan_text on auto)
grep -qF 'check its SHA-256 digest, and the maintainer signature when gpg is installed' <<< "$out" ||
    { echo 'FAIL plan promises a signature check that needs gpg'; printf '%s\n' "$out" >&2; exit 1; }
grep -qF ' 5  Enable Nodely telemetry for remote upgrade monitoring' <<< "$out" ||
    { echo 'FAIL plan with telemetry on'; printf '%s\n' "$out" >&2; exit 1; }
grep -qF ' 5  Leave Nodely telemetry off' <<< "$(plan_text off auto)" ||
    { echo 'FAIL plan with telemetry off still says it enables telemetry'; exit 1; }
grep -qF 'unless you answer no in the custom setup' <<< "$(plan_text on custom)" ||
    { echo 'FAIL plan for the custom setup'; exit 1; }
grep -qF 'a few ALGO, shown first' <<< "$out" || { echo 'FAIL plan hides that the grant costs ALGO'; exit 1; }
echo 'PASS installer plan text follows the chosen setup'

# Homebrew keeps openssl@3 under /opt/homebrew on Apple silicon and /usr/local on Intel: either is found, and an
# openssl without sha512-256 is skipped.
real_openssl=$(command -v openssl || :)
if [[ -n $real_openssl ]] && printf '' | "$real_openssl" dgst -sha512-256 >/dev/null 2>&1; then
    mkdir -p "$scratch/arm/bin" "$scratch/intel/bin" "$scratch/weak/bin"
    ln -s "$real_openssl" "$scratch/intel/bin/openssl"
    printf '#!/bin/sh\nexit 1\n' > "$scratch/weak/bin/openssl"; chmod +x "$scratch/weak/bin/openssl"
    found=$(
        eval "$(installer_functions homebrew_openssl)"
        # shellcheck disable=SC2034 # read by homebrew_openssl
        openssl_candidates=("$scratch/arm/bin/openssl" "$scratch/weak/bin/openssl" "$scratch/intel/bin/openssl")
        homebrew_openssl
    ) || { echo 'FAIL openssl@3 under the Intel Homebrew prefix was not found'; exit 1; }
    [[ $found == "$scratch/intel/bin/openssl" ]] || { echo "FAIL wrong openssl chosen: $found"; exit 1; }
    if (
        eval "$(installer_functions homebrew_openssl)"
        # shellcheck disable=SC2034 # read by homebrew_openssl
        openssl_candidates=("$scratch/arm/bin/openssl" "$scratch/weak/bin/openssl")
        homebrew_openssl
    ) >/dev/null; then echo 'FAIL an openssl without sha512-256 was accepted'; exit 1; fi
    grep -qF '/usr/local/opt/openssl@3/bin/openssl' "$installer" || { echo 'FAIL Intel openssl@3 path missing'; exit 1; }
    echo 'PASS installer finds openssl@3 on Apple silicon and Intel Homebrew'
else
    echo 'SKIP openssl candidate check needs an openssl with sha512-256'
fi

# With both jq and curl missing, setup installs both before checking again.
tools_farm=$scratch/tools; mkdir "$tools_farm"
for tool in tar shasum; do
    command -v "$tool" >/dev/null 2>&1 || continue
    ln -s "$(command -v "$tool")" "$tools_farm/$tool"
done
if [[ -e $tools_farm/tar && -e $tools_farm/shasum ]] && command -v jq >/dev/null && command -v curl >/dev/null; then
    real_jq=$(command -v jq) real_curl=$(command -v curl) real_ln=$(command -v ln)
    out=$(
        eval "$(installer_functions ensure_tools)"
        step() { :; }; die() { printf 'DIE %s\n' "$*"; exit 1; }; find_brew() { :; }; ensure_openssl() { :; }
        brew_as_owner() { # install TOOL
            printf 'brew %s\n' "$*"
            case $2 in jq) "$real_ln" -s "$real_jq" "$tools_farm/jq";; curl) "$real_ln" -s "$real_curl" "$tools_farm/curl";; esac
        }
        # shellcheck disable=SC2034 # read by ensure_tools
        plan_only=false PATH=$tools_farm
        ensure_tools && echo READY
    ) || :
    for expected_line in 'brew install jq' 'brew install curl' READY; do
        grep -qx "$expected_line" <<< "$out" ||
            { echo "FAIL missing jq and curl: no '$expected_line'"; printf '%s\n' "$out" >&2; exit 1; }
    done
    echo 'PASS installer installs both jq and curl when both are missing'
else
    echo 'SKIP missing-tools check needs tar, shasum, jq and curl'
fi

# The installer gives up unless the node answers as synced with an active participation key that is registered on
# chain. probe_node runs against canned algod answers; every refusal and the one accepted node are checked.
if command -v python3 >/dev/null && command -v jq >/dev/null && command -v curl >/dev/null; then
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
    node_case() { # status-patch block-age-seconds participation-json account-participation-json
        local now; now=$(date +%s)
        jq -n --argjson r "$round" "{\"last-round\":\$r,\"catchup-time\":0,\"time-since-last-round\":2000000000} | $1" > "$api/status.json"
        jq -n --argjson r "$round" --argjson ts "$((now - $2))" '{block:{rnd:$r,ts:$ts}}' > "$api/block.json"
        printf '%s\n' "$3" > "$api/participation.json"
        jq -n --arg a "$acct" --argjson p "$4" '{address:$a,participation:$p}' > "$api/account-$acct.json"
        (
            eval "$(installer_functions api_get probe_node)"
            tmp=$scratch/probe; rm -rf "$tmp"; mkdir "$tmp"
            # shellcheck disable=SC2154 # set by probe_node
            probe_node "$$" "$data" /nowhere && printf 'ACCEPTED %s %s\n' "$node_round" "$node_user"
        ) 2>&1 || :
    }
    key='{"vote-participation-key":"dm90ZQ==","selection-participation-key":"c2Vs"}'
    keys() { # first last
        jq -nc --arg a "$acct" --argjson k "$key" --argjson f "$1" --argjson l "$2" \
            '[{address:$a,key:($k+{"vote-first-valid":$f,"vote-last-valid":$l})}]'
    }
    onchain() { # first last [vote key]
        jq -nc --argjson k "$key" --argjson f "$1" --argjson l "$2" --arg v "${3:-dm90ZQ==}" \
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
    refuse_node 'an account that is offline on chain' . 3 "$(keys 1 2000)" null
    refuse_node 'another key registered on chain' . 3 "$(keys 1 2000)" "$(onchain 1 2000 b3RoZXI=)"
    printf '%s\n' 999999 > "$data/algod.pid"
    refuse_node 'algod.pid naming another process' . 3 "$(keys 1 2000)" "$(onchain 1 2000)"
    printf '%s\n' "$$" > "$data/algod.pid"
    out=$(
        eval "$(installer_functions discover_node)"
        step() { :; }; die() { printf 'DIE %s\n' "$*"; exit 1; }
        tmp=$scratch/probe; find_running_nodes() { : > "$tmp/candidates"; }
        discover_node
    ) || :
    grep -qF 'DIE no running algod' <<< "$out" || { echo 'FAIL installer went on without a running algod'; exit 1; }
    echo 'PASS installer refuses a node that is not running, not synced or without a registered active key'
else
    echo 'SKIP node refusal checks need python3, jq and curl'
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

out=$(plan on) || true
if grep -q -- '--plan installs nothing' <<< "$out"; then
    echo 'SKIP plan scenarios need the tools that setup installs; --plan installs nothing'
    exit 0
fi
# A plan with jq outside the system directories must not copy it onto the root job PATH. Only a job that runs
# as root (the FUNC layout) gets that copy, so the check counts on that layout only.
ln -s "$(command -v jq)" "$farm/jq"
out=$(without_jq --yes --plan --telemetry on --delegate ed25519 --mirror https://mirror.invalid) ||
    { echo 'FAIL plan with jq outside the system directories'; printf '%s\n' "$out" >&2; exit 1; }
[[ $(jq_copies) == "$before" ]] || { echo 'FAIL plan placed jq on the root job PATH'; exit 1; }
unlink "$farm/jq"
if grep -q 'Plan only: func' <<< "$out"; then echo 'PASS installer plan leaves the root job PATH alone'
else echo 'SKIP the root job PATH check needs the FUNC layout'; fi

for telemetry in on off; do
    out=$(plan "$telemetry") || { echo "FAIL plan with telemetry $telemetry"; printf '%s\n' "$out" >&2; exit 1; }
    grep -q 'Adapter brew\|Adapter func\|Adapter archive' <<< "$out" || { echo 'FAIL no adapter detected'; printf '%s\n' "$out" >&2; exit 1; }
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
echo 'PASS macOS installer scenarios'
