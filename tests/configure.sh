#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
mkdir "$tmp/data" "$tmp/bin"
cp "$(command -v python3)" "$tmp/bin/algod"
"$tmp/bin/algod" "$root/tests/offline-node.py" "$tmp/data" &
fixture=$!
trap 'kill "$fixture" 2>/dev/null || :; wait "$fixture" 2>/dev/null || :; rm -rf "$tmp"' EXIT
for ((i=0;i<100;i++)); do [[ ! -s $tmp/data/algod.net ]] || break; sleep .05; done
"$root/updater.sh" configure --controller goal --data-dir "$tmp/data" --state-dir "$tmp/state" --creator "$(printf 'A%.0s' {1..58})" --app-id 1 --genesis-hash "$(printf 'A%.0s' {1..43})=" --mirror https://fixture.invalid > "$tmp/config"
jq -e --arg b "$tmp/bin" '.adapter=="archive" and .controller=="goal" and .binary_dir==$b' "$tmp/config" >/dev/null
"$root/updater.sh" check "$tmp/config" | grep -F 'No currently authorized release'
# A different executable cannot take over an already configured instance.
jq --arg b "$tmp/data" '.binary_dir=$b' "$tmp/config" > "$tmp/wrong"
if "$root/updater.sh" check "$tmp/wrong" > "$tmp/result" 2>&1; then exit 1; fi
grep -Fq 'unexpected running executable' "$tmp/result"
