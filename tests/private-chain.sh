#!/bin/bash
set -euo pipefail
lab=$1 bin=$2 artifact=$3 adapter=$4 controller=${5:-goal}
src=$(cd "$(dirname "$0")/.." && pwd)
os=$(uname -s)
source "$src/lib/install.sh"
data=$lab/net/Primary
[[ $(jq -r .network "$data/genesis.json") == updaterqa ]] || exit 1
# The peer keeps the private chain advancing during the swap. Give it its own
# executable inode, just as a validator on a separate host would have.
peer=$lab/net/Secondary
if [[ -d $peer ]]; then
    "$bin/algocfg" set -d "$data" -p NetAddress -v "$(sed 's|^http://||' "$data/algod-listen.net")"
    mkdir -p "$lab/peer-tools"
    if [[ -s $peer/algod.pid ]]; then
        peer_exe=$(process_path "$(cat "$peer/algod.pid")")
        if [[ $peer_exe -ef $bin/algod ]]; then "$bin/goal" node stop -d "$peer"; fi
    fi
    if [[ ! -s $peer/algod.pid ]]; then
        cp "$bin/goal" "$bin/algod" "$lab/peer-tools/"
        "$lab/peer-tools/goal" node start -d "$peer" -p "$(cat "$data/algod-listen.net")"
    fi
fi
goal() { "$bin/goal" "$@" -d "$data"; }
accounts=$(goal account list | awk '/^\[online\]/{print $2}')
creator=$(sed -n '1p' <<< "$accounts"); val=$(sed -n '2p' <<< "$accounts"); val2=$(sed -n '3p' <<< "$accounts")
root=$src
export ALGORAND_DATA=$data
private_goal_dir=$bin
endpoint=$(cat "$data/algod.net")
endpoint="127.0.0.1:${endpoint##*:}"
source "$root/tests/private-grants.sh"
delegation=$(private_registry "$creator")
delegate=$(goal account new | awk '{print $NF}')
source "$src/tests/governance.sh"
# Use fresh admin accounts so the two validator-only accounts exercise separate roles.
admin=$(goal account new | awk '{print $NF}')
third=$(goal account new | awk '{print $NF}')
for addr in "$admin" "$third"; do goal clerk send -f "$creator" -t "$addr" -a 1000000; done
roster=$(jq -cn --args '$ARGS.positional' "$creator" "$admin" "$third")
app=$(goal app method --create --from "$creator" --method 'create(address[],address,uint64,uint64,uint64)void' \
    --arg "$roster" --arg "\"$third\"" --arg 0 --arg "$delegation" --arg 259200 --foreign-app "$delegation" --approval-prog "$src/contract/approval.teal" --clear-prog "$src/contract/clear.teal" \
    --fee 20000 --extra-pages 4 --box str:install.sh --global-byteslices 44 --global-ints 17 --local-byteslices 0 --local-ints 0 | awk '/Created app with app index/{print $NF}')
api() {
    local endpoint
    endpoint=$(cat "$data/algod.net")
    printf 'X-Algo-API-Token: %s\n' "$(cat "$data/algod.token")" |
        curl -q --noproxy '*' -fsS --header @- "http://127.0.0.1:${endpoint##*:}$1"
}
app_state() { api "/v2/applications/$app"; }
escrow=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
goal clerk send -f "$creator" -t "$escrow" -a 2000000
[[ $app =~ ^[0-9]+$ ]]
release_version=${NODELY_TEST_RELEASE_VERSION:-5.1.1}
case $(uname -m) in x86_64) arch=amd64;; aarch64|arm64) arch=arm64;; *) exit 2;; esac
case $os in Linux) platform=linux;; Darwin) platform=darwin;; *) exit 2;; esac
url=https://github.com/algorand/go-algorand/releases/download/v${release_version}-stable/${artifact##*/}
release_args=()
if [[ $controller == nodekit ]]; then config_args=(--nodekit /usr/local/bin/nodekit)
else config_args=(--controller "$controller"); fi
if [[ -d $peer ]]; then
    jq -n --arg d "$data" --arg b "$bin" --arg p "$peer" --arg pb "$lab/peer-tools" --arg a "${NODEUP_TEST_COHOST:-}" \
        '[{data_dir:$d,binary_dir:$b},{data_dir:$p,binary_dir:$pb}] + (if $a!="" then [{data_dir:($a+"/data"),binary_dir:$a}] else [] end)' > "$lab/installations.json"
    config_args+=(--installation-inventory "$lab/installations.json")
fi
if [[ $adapter == brew ]]; then release_args+=(--formula "${NODEUP_TEST_BREW_FORMULA:?supply the approved Homebrew formula}"); fi
if [[ $adapter == deb || $adapter == rpm ]]; then
    ring=release; [[ $adapter != rpm ]] || ring=rpm
    release_args+=(--signature "$artifact.sig" --signature-url "$url.sig" --keyring "$lab/$ring.gpg")
    config_args+=(--keyring "$lab/$ring.gpg")
elif [[ -n ${NODEUP_TEST_ARCHIVE_KEYRING:-} ]]; then
    release_args+=(--signature "$artifact.sig" --signature-url "$url.sig" --keyring "$NODEUP_TEST_ARCHIVE_KEYRING")
    config_args+=(--keyring "$NODEUP_TEST_ARCHIVE_KEYRING")
fi
# Bash 3 / nounset compatibility for an empty array.
"$src/release.sh" "$artifact" --version "$release_version" --platform "$platform-$arch-$adapter" --url "$url" --output "$lab/catalog" \
    ${release_args[@]+"${release_args[@]}"} > "$lab/args"
target=$(awk '$1=="algod"{print $3}' "$lab/args"); manifest=$(awk '$1=="manifest"{print $3}' "$lab/args")
genesis=$(goal node status | awk '/Genesis hash:/{print $NF}')
round() { goal node status | awk '/Last committed block:/{print $NF}'; }
advance() {
    local baseline=$1 now wait_seconds=${NODEUP_TEST_ROUND_WAIT_SECONDS:-30}
    [[ $wait_seconds =~ ^[1-9][0-9]*$ ]] || { echo "Invalid round wait: $wait_seconds" >&2; return 2; }
    local deadline=$((SECONDS+wait_seconds))
    while ((SECONDS < deadline)); do
        now=$(round)
        if [[ $now =~ ^[0-9]+$ ]] && (( now > baseline )); then echo "$now"; return; fi
        sleep 1
    done
    echo "Ledger stayed at $baseline" >&2; return 1
}
keys() {
    local port
    port=$(cat "$data/algod.net")
    printf 'X-Algo-API-Token: %s\n' "$(cat "$data/algod.admin.token")" |
        curl -q --noproxy '*' -fsS --header @- "http://127.0.0.1:${port##*:}/v2/participation" |
        jq -ceS 'select(length>=2) | map({id,address,key}) | sort_by(.id)'
}
poll() { "$src/updater.sh" "$1" "$lab/node.json"; }
initial_pid=$(cat "$data/algod.pid")
initial_digest=$(sha256sum "$bin/algod" | cut -d' ' -f1)
initial_round=$(round)
initial_keys=$(keys)
config_hash=$(sha256sum "$data/config.json")
case $adapter in
    deb) dpkg-query -W algorand;;
    rpm) rpm -q algorand;;
esac
mkdir -p "$lab/state/cache"; chmod 700 "$lab/state"
(
    # Observe the closed gate before populating the release cache. Record any
    # attempted HTTPS request even if the updater handles its transport error.
    export NODELY_TEST_EXTERNAL_REQUEST="$lab/closed-gate-external"
    # shellcheck disable=SC2329 # Invoked by the child updater process.
    curl() {
        local arg
        for arg in "$@"; do
            if [[ $arg == https://* ]]; then echo attempted >> "$NODELY_TEST_EXTERNAL_REQUEST"; return 1; fi
        done
        command curl "$@"
    }
    export -f curl
    "$src/updater.sh" configure --data-dir "$data" --state-dir "$lab/state" --creator "$creator" --app-id "$app" --genesis-hash "$genesis" --mirror https://fixture.invalid "${config_args[@]}" > "$lab/node.json"
    poll check | grep 'No currently'
    poll apply | grep 'No currently'
    [[ ! -e $NODELY_TEST_EXTERNAL_REQUEST ]]
)
closed_round=$(advance "$initial_round")
[[ $(cat "$data/algod.pid") == "$initial_pid" ]]
echo "Closed gate PID=$initial_pid rounds=$initial_round..$closed_round sha256=$initial_digest genesis=$genesis external_requests=0"
for path in "$lab"/catalog/*.json "$artifact" "$artifact.sig"; do
    [[ -f $path ]] || continue
    sum=$(sha256sum "$path" | cut -d' ' -f1); cp "$path" "$lab/state/cache/$sum"
done
method() { local acct=$1 sig=$2; shift 2; method_refs "$acct" "$sig" "$@"; goal app method ${refs[@]+"${refs[@]}"} --fee 10000 --app-id "$app" --from "$acct" --method "$sig" "$@"; }
release_vote() {
    local sig=$1 seq target_json acct
    shift
    seq=$(sequence)
    target_json=$(jq -Rn --arg t "${1#b64:}" '$t')
    local args=(--arg "$seq" --arg "$target_json")
    if [[ $# == 2 ]]; then args+=(--arg "$(jq -Rn --arg m "${2#b64:}" '$m')" --arg 0); fi
    for acct in "$creator" "$admin"; do method "$acct" "$sig" "${args[@]}"; done
}
gate() {
    local requested=$1 digest=$2; shift 2
    targ=$(jq -Rn --arg t "${digest#b64:}" '$t')
    approval=$(approval_arg "$digest"); consent=$(consent_arg)
    book_members "$requested" "$@"
}
native_members=("$creator" "$val" "$val2")
poll apply | grep 'No currently'
expiry=$(goal node status | awk '/Last committed block/{print $NF+2500}')
# A genuine validator gate and cached official package cannot authorize a different origin.
jq --arg k "$platform-$arch-$adapter" '.artifacts[$k].urls+=["https://unlisted.invalid/node"]' "$lab"/catalog/*.json > "$lab/other-origin.json"
bad=$(sha256sum "$lab/other-origin.json" | cut -d' ' -f1)
cp "$lab/other-origin.json" "$lab/state/cache/$bad"
badarg=b64:$(openssl dgst -sha256 -binary < "$lab/other-origin.json" | openssl base64 -A)
# B078: approvals name a daemon listed in its manifest's proposal, with the
# manifest's version on chain. The release manifest also lists the subset release.
other=b64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=
propose_release "$creator" "$release_version" "$manifest" "$target" "$other"
propose_release "$creator" "$release_version" "$badarg" "$target"
[[ $(proposal_version "$manifest") == "$release_version" ]]
# A validator without an admin seat cannot approve a proposed release.
if method "$val" "$approve_abi" --arg "$(sequence)" --arg "\"${target#b64:}\"" --arg "\"${manifest#b64:}\"" --arg 0 > "$lab/non-admin-approval" 2>&1; then exit 1; fi
PATH=$bin:$PATH python3 "$src/tests/avm-refusal.py" "$lab/non-admin-approval" 'not a current admin' "$app=$src/contract/approval.teal"
release_vote "$approve_abi" "$target" "$badarg"
# Reserve future slots during the refusal checks. Once a priority slot
# opens, the same members cannot be charged again in that UTC hour.
gate 0 "$target" "${native_members[@]}"
if poll apply > "$lab/refusal" 2>&1; then exit 1; fi
grep 'outside the local release whitelist' "$lab/refusal"
[[ $(cat "$data/algod.pid") == "$initial_pid" && ! -f $lab/state/transaction.json ]]
release_vote "$approve_abi" "$target" "$manifest"
gate 0 "$target" "${native_members[@]}"
release_vote "$remove_abi" "$target"
poll apply | grep 'No currently'
release_vote "$approve_abi" "$target" "$manifest"
poll apply | grep 'No currently'
gate 0 "$target" "${native_members[@]}"
# A conflicting booking for a subset cannot replace the booking for this daemon.
release_vote "$approve_abi" "$other" "$manifest"
if gate 0 "$other" "$val2" > "$lab/subset" 2>&1; then exit 1; fi
PATH=$bin:$PATH python3 "$src/tests/avm-refusal.py" "$lab/subset" 'member already booked' "$app=$src/contract/approval.teal"
poll check | grep 'ready to apply'
cancel "${native_members[@]}"
poll check | grep 'No currently'
gate 1 "$target" "${native_members[@]}"
before_check=$(round)
poll check | grep 'ready to apply'
after_check=$(advance "$before_check")
[[ $(cat "$data/algod.pid") == "$initial_pid" ]]
echo "Verified dry run PID=$initial_pid rounds=$before_check..$after_check"
if [[ -n ${NODEUP_TEST_COHOST:-} ]]; then bash "$src/tests/multi-install-preview.sh" "$lab" "$initial_pid"; fi
if [[ ${NODEUP_TEST_REVOKE_AFTER_STOP:-0} == 1 ]]; then
    [[ ${NODEUP_TEST_PACKAGE_INTERRUPTION:-0} == 1 && -d $peer ]]
    seq=$(sequence)
    for voter in "$creator" "$admin"; do
        goal app method --from "$voter" --app-id "$app" --method "$remove_abi" --arg "$seq" --arg "\"${target#b64:}\"" \
            --box "b64:$(release_box "${target#b64:}")" --box "b64:$(early_box "${target#b64:}")" --fee 20000 --sign --out "$lab/withdraw-$voter.tx"
    done
fi
if [[ ${NODEUP_TEST_ARCHIVE_CRASH:-0} == 1 ]]; then
    source "$src/tests/swap-interruption.sh"
    interrupt_swap apply 'Previous installation restored' swapping
fi
if [[ ${NODEUP_TEST_STOP_BEFORE_PACKAGE:-0} == 1 ]]; then
    [[ ${NODEUP_TEST_PACKAGE_INTERRUPTION:-0} == 1 && ${NODELY_TEST_SYSTEM_TIMER:-0} == 1 ]]
    NODEUP_TEST_RECOVERY_MESSAGE='Previous installation restored' bash "$src/tests/system-timer.sh" "$lab/node.json"
    [[ $(sha256sum "$bin/algod" | cut -d' ' -f1) == "$initial_digest" && $(keys) == "$initial_keys" ]]
    [[ ! -e $lab/state/transaction.json && $(cat "$data/algod.pid") != "$initial_pid" ]]
    advance "$after_check"
    echo "PASS $adapter timer verified intact previous package after interruption before package write"
    exit 0
fi
if [[ ${NODELY_TEST_SYSTEM_TIMER:-0} == 1 ]]; then
    bash "$src/tests/system-timer.sh" "$lab/node.json"
elif [[ ${NODELY_TEST_GOAL_TIMER:-0} == 1 ]]; then
    bash "$src/tests/goal-timer.sh" "$lab/node.json"
elif [[ ${NODEUP_TEST_BREW_INTERRUPTION:-0} == 1 ]]; then
    [[ $adapter == brew && $controller == goal ]]
    source "$src/tests/brew-interruption.sh"
    interrupt_brew before
    interrupt_brew after
    recovered_pid=$(cat "$data/algod.pid")
    if poll rollback > "$lab/rollback-refusal" 2>&1; then exit 1; fi
    grep -F 'rollback requires archive or FUNC installation' "$lab/rollback-refusal"
    [[ $(cat "$data/algod.pid") == "$recovered_pid" && ! -e $lab/state/transaction.json ]]
else
    # A fresh block may still precede the booking start when the clock first crosses it.
    for ((attempt=0;attempt<65;attempt++)); do
        poll apply > "$lab/apply-result" || { cat "$lab/apply-result"; exit 1; }
        cat "$lab/apply-result"
        if grep -Fq 'Verified the installed' "$lab/apply-result"; then break; fi
        grep -Fq 'Outside authorized start window' "$lab/apply-result" || exit 1
        sleep 5
    done
    grep -Fq 'Verified the installed' "$lab/apply-result"
fi
updated_pid=$(cat "$data/algod.pid")
[[ $updated_pid != "$initial_pid" && $(keys) == "$initial_keys" && $(sha256sum "$data/config.json") == "$config_hash" ]]
[[ $(goal node status | awk '/Genesis hash:/{print $NF}') == "$genesis" ]]
[[ $(sha256sum "$bin/algod" | cut -d' ' -f1) == "$(awk '$1=="algod"{print $2}' "$lab/args")" ]]
updated_round=$(advance "$after_check")
if [[ ${NODEUP_TEST_REVOKE_AFTER_STOP:-0} == 1 ]]; then
    poll apply | grep 'No currently authorized release'
else
    poll apply | grep 'already installed'
fi
[[ $(cat "$data/algod.pid") == "$updated_pid" ]]
echo "Upgraded PID=$updated_pid round=$updated_round participation_keys=preserved config=preserved noop_pid=$updated_pid"
test ! -f "$lab/state/transaction.json"
if [[ ${NODELY_TEST_ROLLBACK:-0} == 1 ]]; then
    # Renew the profile between a real activation and restoration. The active
    # permit still references the original grant set.
    endpoint=$(cat "$data/algod.net"); endpoint="127.0.0.1:${endpoint##*:}"
    private_grant_dir=$lab/renewed-grants prepare_native "${native_members[@]}"
    jq --arg ids "$grants_hex" '.delegation_grants=[$ids|scan(".{64}")]' "$lab/node.json" > "$lab/renewed.json"
    mv "$lab/renewed.json" "$lab/node.json"
    if [[ ${NODEUP_TEST_ARCHIVE_CRASH:-0} == 1 ]]; then
        interrupt_swap rollback 'Previous installation restored' rollback-swapping
    else
        poll rollback | grep -F 'Previous installation restored'
    fi
    [[ $(sha256sum "$bin/algod" | cut -d' ' -f1) == "$initial_digest" ]]
    goal node status
    restored_pid=$(cat "$data/algod.pid")
    for _ in 1 2; do
        poll apply | grep -F 'Operator rolled back this booking'
        [[ $(cat "$data/algod.pid") == "$restored_pid" && $(sha256sum "$bin/algod" | cut -d' ' -f1) == "$initial_digest" ]]
    done
    expiry=$((expiry+1))
    gate 0 "$target" "${native_members[@]}"
    poll check | grep -F 'ready to apply'
    test ! -f "$lab/state/transaction.json"
fi
