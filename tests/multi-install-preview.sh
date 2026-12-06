#!/bin/bash
# Called with a live package grant in the disposable mixed installation fixture.
set -euo pipefail
lab=$1 oldpid=$2
src=$(cd "$(dirname "$0")/.." && pwd)
config=$lab/node.json
archive=$NODEUP_TEST_COHOST
data=$lab/net/Primary
report=$lab/preview.log
state_snapshot() { find "$lab/state" -printf '%p %i %s %T@\n' | sort; }
before=$(state_snapshot)
"$src/dry-upgrade.sh" "$config" | tee "$report"
grep -Fq '5.0.5 → 5.1.1' "$report"
grep -Fq 'Planned actions' "$report"
grep -Fq "PID $oldpid holds the data lock" "$report"
refused() {
    local method=$1 cfg=$2 reason=$3
    if "$method" "$cfg" > "$lab/preview-refusal" 2>&1; then echo "Unexpected acceptance for $reason" >&2; exit 1; fi
    grep -F "$reason" "$lab/preview-refusal"
}
# The sibling directory is dormant, and the same executable is reached via an alias.
mkdir "$lab/dormant"
ln -s /usr/bin "$lab/pkg-alias"
jq --arg d "$lab/dormant" --arg b "$lab/pkg-alias" '.+[{data_dir:$d,binary_dir:$b}]' "$lab/installations.json" > "$lab/shared.json"
jq --arg list "$lab/shared.json" '.installation_inventory=$list' "$config" > "$lab/ambiguous.json"
refused "$src/dry-upgrade.sh" "$lab/ambiguous.json" 'shared binary or data directory'
if "$src/updater.sh" apply "$lab/ambiguous.json" > "$lab/refusal" 2>&1; then exit 1; fi
grep -F 'shared binary or data directory' "$lab/refusal"
jq 'del(.installation_inventory)' "$config" > "$lab/unlisted.json"
refused "$src/dry-upgrade.sh" "$lab/unlisted.json" 'supply a complete installation inventory'
# Copy plausible PID, socket, token and lock metadata into an unrelated directory.
# Its copied lock has a different inode from the one actually held by the target.
cp "$data"/{algod.pid,algod.net,algod.admin.token,algod.lock} "$lab/dormant/"
jq --arg d "$lab/dormant" '.data_dir=$d | .token_file=($d+"/algod.admin.token")' "$config" > "$lab/crossed.json"
refused "$src/dry-upgrade.sh" "$lab/crossed.json" "does not hold the configured data directory"
# The configured keyless installation cannot use the package's grant. An
# unprivileged user may also lack visibility into the peer process or its data.
if [[ $NODEUP_TEST_NEIGHBOR_MODE == active ]]; then
    jq --arg a "$archive" '.data_dir=($a+"/data") | .binary_dir=$a | .state_dir=($a+"/preview-state") |
      .token_file=($a+"/data/algod.admin.token") | .adapter="archive" | del(.release_keyring,.require_signature)' "$config" > "$lab/keyless.json"
    chmod 644 "$lab/keyless.json" "$lab/installations.json"
    if runuser -u archiveqa -- env ALGORAND_DATA="$data" "$src/dry-upgrade.sh" "$lab/keyless.json" > "$lab/keyless-report" 2>&1; then
        grep -F 'No currently authorized release' "$lab/keyless-report"
    else
        grep -E 'cannot identify neighboring|cannot verify neighboring|cannot identify declared installation' "$lab/keyless-report"
    fi
    [[ ! -e $archive/preview-state ]]
fi
[[ $(cat "$data/algod.pid") == "$oldpid" && ! -e $lab/state/transaction.json ]]
[[ $(state_snapshot) == "$before" ]]
echo "PASS dry preview and ambiguous-target refusals, target PID and persistent state preserved"
