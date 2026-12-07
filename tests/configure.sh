#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
tmp=$(cd -P "$tmp" && pwd)
mkdir "$tmp/data" "$tmp/bin"
genesis=$(jq -er .mainnet_recovery.genesis_hash "$root/release-sources.json")
echo "$genesis" > "$tmp/data/genesis-hash"
cp "$(command -v python3)" "$tmp/bin/algod"
"$tmp/bin/algod" "$root/tests/offline-node.py" "$tmp/data" &
fixture=$!
trap 'kill "$fixture" 2>/dev/null || :; wait "$fixture" 2>/dev/null || :; rm -rf "$tmp"' EXIT
for ((i=0;i<100;i++)); do [[ ! -s $tmp/data/algod.net ]] || break; sleep .05; done
configure=("$root/updater.sh" configure --controller goal --data-dir "$tmp/data" --state-dir "$tmp/state"
    --creator "$(printf 'A%.0s' {1..58})" --app-id 1 --genesis-hash "$genesis" --mirror https://fixture.invalid)
"${configure[@]}" > "$tmp/config"
before=$(cat "$tmp/data/algod.pid")
if "$root/updater.sh" scheduler-preflight "$tmp/config" --force > "$tmp/result" 2>&1; then exit 1; fi
grep -Fq "$tmp/bin/goal" "$tmp/result"
ln -s "$(type -P true)" "$tmp/bin/goal"
if "$root/updater.sh" scheduler-preflight "$tmp/config" --force > "$tmp/result" 2>&1; then exit 1; fi
grep -Fq 'no matching participation account is opted in' "$tmp/result"
jq '.base.keys' "$root/tests/fixtures/gates.json" > "$tmp/data/keys.json"
jq '.base | {address:.keys[0].address, round:10, participation:.registration, status:"Online", amount:1}' "$root/tests/fixtures/gates.json" > "$tmp/data/account.json"
if "$root/updater.sh" scheduler-preflight "$tmp/config" > "$tmp/result" 2>&1; then exit 1; fi
grep -Fq 'no matching participation account is opted in' "$tmp/result"
echo '{"round":10,"app-local-state":{"id":1,"key-value":[]}}' > "$tmp/data/optin.json"
"$root/updater.sh" scheduler-preflight "$tmp/config" | grep -F 'Scheduler preflight passed'
[[ ! -e $tmp/state && $(cat "$tmp/data/algod.pid") == "$before" ]]
export XDG_CONFIG_HOME=$tmp/conf
mkdir -p "$XDG_CONFIG_HOME/nodely-updater"
cp "$tmp/config" "$XDG_CONFIG_HOME/nodely-updater/node.json"
"$root/dry-upgrade.sh" </dev/null > "$tmp/report"
grep -Fq "PID $before holds the data lock" "$tmp/report"
"$root/updater.sh" upgrade --dry </dev/null | grep -F 'No currently authorized release'
"$root/updater.sh" apply "$tmp/config" --dry | grep -F "PID $before holds the data lock"
if "$root/updater.sh" apply --dry "$tmp/config" --log-file "$tmp/unwanted-log"; then exit 1; fi
[[ ! -e $tmp/state && ! -e $tmp/unwanted-log && $(cat "$tmp/data/algod.pid") == "$before" ]]
"$root/enable-nodely-telemery.sh" --public-name fixture </dev/null
jq -e '.Name=="@fixture"' "$tmp/data/logging.config" >/dev/null
"$root/dry-upgrade.sh" "$tmp/config" > "$tmp/preview"
grep -Fq 'No currently authorized release' "$tmp/preview"
grep -Fq "PID $before holds the data lock" "$tmp/preview"
[[ ! -e $tmp/state && $(cat "$tmp/data/algod.pid") == "$before" ]]
if "$root/updater.sh" preview "$tmp/config" --log-file "$tmp/unwanted-log"; then exit 1; fi
[[ ! -e $tmp/unwanted-log ]]
if grep -Eq '🔎|🔑|📡|✅|⛓' "$tmp/preview"; then exit 1; fi
if grep -Evq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[^ ]+ ' "$tmp/preview"; then exit 1; fi
python3 "$root/tests/terminal-output.py" "$root" "$tmp/config" "${configure[@]}"
jq -e 'has("mainnet_recovery")|not' "$tmp/config" >/dev/null
"${configure[@]}" --mainnet-recovery > "$tmp/recovery"
jq -e '.mainnet_recovery==true' "$tmp/recovery" >/dev/null
"$root/updater.sh" check "$tmp/recovery" | grep -F 'No currently authorized release'
jq '.mainnet_recovery="true"' "$tmp/config" > "$tmp/bad-flag"
if "$root/updater.sh" check "$tmp/bad-flag" > "$tmp/result" 2>&1; then exit 1; fi
grep -Fq 'mainnet_recovery must be a boolean' "$tmp/result"
jq '.genesis_hash=("A"*43+"=")' "$tmp/recovery" > "$tmp/wrong-network"
if "$root/updater.sh" check "$tmp/wrong-network" > "$tmp/result" 2>&1; then exit 1; fi
grep -Fq 'missing matching mainnet recovery endpoint' "$tmp/result"
jq -e --arg b "$tmp/bin" '.adapter=="archive" and .controller=="goal" and .binary_dir==$b' "$tmp/config" >/dev/null
"$root/updater.sh" check "$tmp/config" | grep -F 'No currently authorized release'
# A different executable cannot take over an already configured instance.
jq --arg b "$tmp/data" '.binary_dir=$b' "$tmp/config" > "$tmp/wrong"
if "$root/updater.sh" check "$tmp/wrong" > "$tmp/result" 2>&1; then exit 1; fi
grep -Fq 'unexpected running executable' "$tmp/result"
