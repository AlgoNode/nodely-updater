#!/bin/bash
# Exercise the macOS one-line installer. Argument handling and the platform
# refusal run everywhere; the adapter and telemetry scenarios need macOS.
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
    eval "$(awk '/^root_owned_tool\(\) \{$/,/^}$/; /^root_owned_chain\(\) \{$/,/^}$/' "$installer")"
    if root_owned_tool "$scratch/step-bin/gpgv"; then echo 'FAIL a user-owned gpgv passed as root-owned'; exit 1; fi
    if [[ $(uname -s) == Darwin ]] && command -v otool >/dev/null; then root_owned_tool /usr/bin/true || { echo 'FAIL /usr/bin/true refused'; exit 1; }; fi
) || exit 1
grep -qF 'is not root-owned: this root job will refuse binary-only releases and early releases that Algorand signs' "$installer" || { echo 'FAIL no warning for a gpgv a root job cannot use'; exit 1; }
echo 'PASS a root job (FUNC) gets only a root-owned gpgv on its PATH'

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
        PATH=$scratch/user-gpgv
        pinned_verification_problem
    )
    [[ $problem == 'gpgv is not root-owned;'* ]] || { echo "FAIL the updater accepted a gpgv a root job does not own: '$problem'"; exit 1; }
    echo 'PASS the updater refuses a gpgv that a root job does not own'
else
    echo 'SKIP no gpgv for the updater root-owned gpgv check'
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
if grep -q 'no running algod' <<< "$out"; then
    echo 'SKIP no running node; start one and rerun for the plan scenarios'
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
