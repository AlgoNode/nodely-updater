#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
help=$(PATH=/nonexistent /bin/bash "$root/updater.sh" help)
for flag in version preview telemetry --unit --label --binary-dir --algod-url --health-timeout; do
    [[ $help == *"$flag"* ]]
done
tmp=$(mktemp -d)
tmp=$(cd -P "$tmp" && pwd)
mkdir "$tmp/data" "$tmp/bin"
genesis=$(jq -er .mainnet_recovery.genesis_hash "$root/release-sources.json")
echo "$genesis" > "$tmp/data/genesis-hash"
cp "$(command -v python3)" "$tmp/bin/algod"
"$tmp/bin/algod" "$root/tests/offline-node.py" "$tmp/data" &
fixture=$!
trap 'kill "$fixture" 2>/dev/null || :; wait "$fixture" 2>/dev/null || :; rm -rf "$tmp"' EXIT
# The fixture poses as a mainnet node with Nodely telemetry, and the updater ships a working events token:
# intercept every POST to the telemetry proxy from the start, so no test event reaches the real intake.
mkdir -p "$tmp/report-path"
export NODEUP_TEST_REAL_CURL NODEUP_TEST_EVENTS="$tmp/events"
NODEUP_TEST_REAL_CURL=$(type -P curl)
cat > "$tmp/report-path/curl" <<'STUB'
#!/bin/bash
if [[ ${!#} != https://tel.4160.nodely.io/* ]]; then exec "$NODEUP_TEST_REAL_CURL" "$@"; fi
while (($#)); do
    if [[ $1 == --data ]]; then printf '%s\n' "$2" >> "$NODEUP_TEST_EVENTS"; break; fi
    shift
done
cat >/dev/null
printf 202
STUB
chmod +x "$tmp/report-path/curl"
export PATH="$tmp/report-path:$PATH"
for ((i=0;i<100;i++)); do [[ ! -s $tmp/data/algod.net ]] || break; sleep .05; done
configure=("$root/updater.sh" configure --controller goal --data-dir "$tmp/data" --state-dir "$tmp/state"
    --creator "$(printf 'A%.0s' {1..58})" --app-id 1 --genesis-hash "$genesis" --mirror https://fixture.invalid)
"${configure[@]}" > "$tmp/config"
before=$(cat "$tmp/data/algod.pid")
if "$root/updater.sh" scheduler-preflight "$tmp/config" --force > "$tmp/result" 2>&1; then exit 1; fi
grep -Fq "$tmp/bin/goal" "$tmp/result"
ln -s "$(type -P true)" "$tmp/bin/goal"
if "$root/updater.sh" scheduler-preflight "$tmp/config" --force > "$tmp/result" 2>&1; then exit 1; fi
grep -Fq 'no live delegation covers the selected node' "$tmp/result"
jq '.base.keys' "$root/tests/fixtures/gates.json" > "$tmp/data/keys.json"
jq '.base | {address:.keys[0].address, round:10, participation:.registration, status:"Online", amount:1}' "$root/tests/fixtures/gates.json" > "$tmp/data/account.json"
if "$root/updater.sh" scheduler-preflight "$tmp/config" > "$tmp/result" 2>&1; then exit 1; fi
grep -Fq 'no live delegation covers the selected node' "$tmp/result"
jq '.delegation_grants=["11"*32]' "$tmp/config" > "$tmp/config.enrolled"
mv "$tmp/config.enrolled" "$tmp/config"
touch "$tmp/data/grant.active"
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
"$root/enable-nodely-telemery.sh" --public-name original </dev/null
"$root/updater.sh" telemetry --off </dev/null
jq -e '.Enable==false and .Name=="@original"' "$tmp/data/logging.config" >/dev/null
"$root/enable-nodely-telemetry.sh" --public-name fixture </dev/null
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
jq -e '.health_timeout==600' "$tmp/config" >/dev/null
for bad in 0 86401 1.5; do
    if "${configure[@]}" --health-timeout "$bad" > "$tmp/unexpected" 2>&1; then exit 1; fi
    grep -Fq 'health_timeout must be' "$tmp/unexpected"
done
"${configure[@]}" --health-timeout 86400 --mainnet-recovery > "$tmp/recovery"
jq -e '.health_timeout==86400' "$tmp/recovery" >/dev/null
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

[[ -d $tmp/state ]] || mkdir -m 700 "$tmp/state"
rm -f "$NODEUP_TEST_EVENTS"
"$root/updater.sh" check "$tmp/config" > "$tmp/result"
[[ ! -e $NODEUP_TEST_EVENTS ]]
"$root/updater.sh" scheduler-installed "$tmp/config"
jq -se --slurpfile logging "$tmp/data/logging.config" 'length==1 and (first | .phase=="Installed"
    and .uuid==$logging[0].GUID and (.os=="linux" or .os=="macos") and (.arch=="amd64" or .arch=="arm64")
    and .install_type=="archive" and .algod_version=="5.1.1" and (has("target")|not))' "$NODEUP_TEST_EVENTS" >/dev/null
: > "$NODEUP_TEST_EVENTS"; rm -f "$tmp/state/last-reported-heartbeat"
for _ in 1 2; do
    "$root/updater.sh" apply "$tmp/config" > "$tmp/result"
    grep -Fq 'No currently authorized release' "$tmp/result"
done
jq -se --slurpfile logging "$tmp/data/logging.config" 'length==1 and (.[0] | .uuid==$logging[0].GUID and .phase=="Heartbeat" and .algod_version=="5.1.1" and .install_type=="archive" and (.git_hash|test("^([a-f0-9]{40}|[a-f0-9]{64})$")) and (.tag|length>0) and (has("target")|not))' "$NODEUP_TEST_EVENTS" >/dev/null
[[ -s $tmp/state/last-reported-heartbeat && $(cat "$tmp/data/algod.pid") == "$before" ]]
echo 'PASS scheduled idle apply sends one build-identified heartbeat across two polls'
jq -e '.outcome=="succeeded" and .phase=="authorization" and (.time>0) and (has("target")|not)' "$tmp/state/last-poll.json" >/dev/null
# A monitoring reader can distinguish a missed timer activation by the recorded
# time. A subsequent failed activation replaces that stale observation.
jq '.time=1' "$tmp/state/last-poll.json" > "$tmp/missed"
mv "$tmp/missed" "$tmp/state/last-poll.json"
"$root/updater.sh" check "$tmp/config" > /dev/null
[[ $(jq -er .time "$tmp/state/last-poll.json") == 1 ]]
if "$root/updater.sh" apply "$tmp/wrong" > "$tmp/result" 2>&1; then exit 1; fi
grep -Fq 'unexpected running executable' "$tmp/result"
jq -e '.time>1 and .outcome=="failed" and .phase=="layout" and .reason=="layout" and (has("target")|not)' "$tmp/state/last-poll.json" >/dev/null
jq -se --slurpfile logging "$tmp/data/logging.config" 'last | .uuid==$logging[0].GUID and .phase=="Failed" and .code=="layout" and (has("target")|not)' "$NODEUP_TEST_EVENTS" >/dev/null
# Retain a starting journal whose expected version the local fixture cannot run.
jq '.health_timeout=1' "$tmp/config" > "$tmp/restart.json"
hash=$(openssl dgst -sha256 -r "$tmp/bin/algod" | cut -d' ' -f1)
mkdir -p "$tmp/state/work"
jq -n --arg hash "$hash" --arg config "$(openssl dgst -sha256 -r "$tmp/restart.json" | cut -d' ' -f1)" \
    '{native:2,config:$config,target:$hash,old:$hash,phase:"starting",round:1,version:"9.9.9",previous:"1.0.0"}' > "$tmp/state/transaction.json"
if "$root/updater.sh" apply "$tmp/restart.json" > "$tmp/result" 2>&1; then exit 1; fi
grep -Fq 'node health check failed' "$tmp/result"
jq -e --arg h "$hash" '.outcome=="failed" and .phase=="restart" and .reason=="restart" and .target==$h' "$tmp/state/last-poll.json" >/dev/null
jq -se --arg h "$hash" 'last|.phase=="Failed" and .code=="restart" and .target==$h' "$NODEUP_TEST_EVENTS" >/dev/null
echo 'PASS missed poll, pre-target layout failure and failed restart have distinct monitoring records'
