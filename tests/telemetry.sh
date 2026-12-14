#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/lib/install.sh"
source "$root/lib/telemetry.sh"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
data=$t/node; mkdir "$data"; os=$(uname -s); pid=$$
echo '{"Enable":false,"URI":"https://other.invalid","Password":"old-provider-token","GUID":"a5b382aa-f797-42bB-bc8a-000000000123","MinLogLevel":3}' > "$data/logging.config"
[[ $(telemetry_status) == disabled* ]]
bash "$root/lib/write-telemetry.sh" "$data" anon "$(directory_id "$data")"
grep -q 'Nodely enabled (anonymous name)' <<< "$(telemetry_status)"
jq -e '.GUID=="a5b382aa-f797-42bB-bc8a-000000000123" and .MinLogLevel==3 and (has("Password")|not)' "$data/logging.config" >/dev/null
bash "$root/lib/write-telemetry.sh" "$data" @MyNode "$(directory_id "$data")"
grep -q 'Nodely enabled (public name)' <<< "$(telemetry_status)"
mv "$data/logging.config" "$t/neighbor"; ln -s "$t/neighbor" "$data/logging.config"
if bash "$root/lib/write-telemetry.sh" "$data" anon "$(directory_id "$data")"; then exit 1; fi
jq -e '.Name=="@MyNode"' "$t/neighbor" >/dev/null
echo 'PASS anonymous and public telemetry, GUID and config preservation, unrelated endpoint credentials removed, linked sibling refused'

# Enabling a per-instance override retains the daemon account's effective GUID.
mkdir "$t/fresh"
bash "$root/lib/write-telemetry.sh" "$t/fresh" anon "$(directory_id "$t/fresh")" "$t/neighbor"
jq -e '.GUID=="a5b382aa-f797-42bB-bc8a-000000000123"' "$t/fresh/logging.config" >/dev/null

# Capture the real curl interface without sending fixture credentials off the host.
source "$root/updater.sh"
hex64() { [[ $1 =~ ^[0-9a-f]{64}$ ]]; }
state=$t/state; tmp=$t/tmp; bin=$t/bin; mkdir "$state" "$tmp" "$bin"
arch=amd64; adapter=archive; controller=goal
# Stub the local version probe independently of the outgoing POST capture.
event_algod_version() { echo 5.1.1; }
expected_env=$(event_environment)
jq -e '.algod_version=="5.1.1" and .arch=="amd64" and .install_type=="archive"' <<< "$expected_env" >/dev/null
(
    os=Linux; WSL_DISTRO_NAME=Ubuntu
    touch "$bin/update.sh"; chmod +x "$bin/update.sh"
    event_environment | jq -e '.os=="linux" and .subsystem=="wsl" and .install_type=="update-script"' >/dev/null
    rm "$bin/update.sh"
    adapter=deb; controller=nodekit; nodekit=$bin/nodekit
    printf 'build\t-ldflags="-X main.version=1.7.1"\n' > "$nodekit"
    event_environment | jq -e '.nodekit_version=="1.7.1" and .install_type=="nodekit"' >/dev/null
    controller=systemd; adapter=func
    dpkg-query() { echo 'installed 5.5.4'; }
    event_environment | jq -e '.func_version=="5.5.4" and .install_type=="func" and (has("nodekit_version")|not)' >/dev/null
    dpkg-query() { echo 'installed path/to/manager'; }
    event_algod_version() { return 1; }
    event_environment | jq -e '(has("func_version") or has("algod_version"))|not' >/dev/null
)
policy=$root/release-sources.json
genesis=$(jq -r .mainnet_recovery.genesis_hash "$policy")
target=$(printf '%064d' 1); binding=$target$target
rm "$data/logging.config"; mv "$t/neighbor" "$data/logging.config"
curl() {
    printf '%s\n' "$@" >> "$t/args"
    cat >> "$t/headers"
    printf %s "${response:-202}"
}
# Exercise the release archive substitution as well as running a checkout.
(
    src=$t/source
    mkdir -p "$src/lib" "$t/export/lib"
    cp "$root/.gitattributes" "$src/"
    cp "$root/lib/BUILD" "$src/lib/"
    git init -q "$src"; git -C "$src" add .
    git -C "$src" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false commit -qm fixture
    git -C "$src" -c tag.gpgSign=false tag v2.3.4
    commit=$(git -C "$src" rev-parse HEAD)
    git -C "$src" archive v2.3.4 lib/BUILD | tar -xf - -C "$t/export"
    for root in "$src" "$t/export"; do
        read_updater_build
        [[ $report_git_hash == "$commit" && $report_tag == v2.3.4 ]]
    done
    cp "$src/lib/BUILD" "$t/export/lib/BUILD"
    if read_updater_build; then exit 1; fi
)
action=apply; report_target=''
read_updater_build
[[ $report_git_hash =~ ^([a-f0-9]{40}|[a-f0-9]{64})$ && -n $report_tag ]]
for action in preview check rollback; do begin_upgrade_reporting; done
[[ ! -e $t/args ]]
# Without a token file the built-in public token reports.
action=apply; begin_upgrade_reporting; begin_upgrade_reporting
[[ $(wc -l < "$t/headers") -eq 1 && $(cat "$state/last-reported-intent") == "$binding" ]]
grep -Fxq "Authorization: Bearer $updater_events_token" "$t/headers"
# A leftover token file from older releases is ignored.
(umask 077; printf '%064d\n' 42 > "$state/updater-events.token")
for phase in Started Succeeded; do post_upgrade_event "$phase"; done
[[ $(tail -n 1 "$t/headers") == "Authorization: Bearer $updater_events_token" ]]
post_upgrade_event Failed apply
post_upgrade_event Installed
[[ $(wc -l < "$t/headers") -eq 5 ]]
jq -se --arg h "$report_git_hash" --arg t "$report_tag" --argjson env "$expected_env" 'length==5 and .[4].phase=="Installed" and (.[4]|has("target")|not) and all(.[]; contains($env) and .git_hash==$h and .tag==$t and .uuid=="a5b382aa-f797-42bB-bc8a-000000000123")' < <(grep '^{' "$t/args") >/dev/null
grep -Fq '"code":"apply"' "$t/args"
grep -Fxq 'https://tel.4160.nodely.io/v1/mainnet-v1.0/upgrader' "$t/args"
if grep -Fq "$updater_events_token" "$t/args"; then exit 1; fi
response=429
if post_upgrade_event Intent; then exit 1; fi
echo '{"Enable":false,"URI":"https://tel.4160.nodely.io"}' > "$data/logging.config"
if post_upgrade_event Started; then exit 1; fi
[[ $(wc -l < "$t/headers") -eq 6 ]]
# Testnet reports on its own path; any other network never reports.
echo '{"Enable":true,"URI":"https://tel.4160.nodely.io","GUID":"a5b382aa-f797-42bB-bc8a-000000000123"}' > "$data/logging.config"
rm -f "$state/updater-events.token"
response=202; (genesis=$testnet_genesis_hash; post_upgrade_event Started)
[[ $(tail -n 1 "$t/args") == https://tel.4160.nodely.io/v1/testnet-v1.0/upgrader && $(wc -l < "$t/headers") -eq 7 ]]
(genesis=$(printf 'A%.0s' {1..43})=; if post_upgrade_event Started; then exit 1; fi)
[[ $(wc -l < "$t/headers") -eq 7 ]]
echo 'PASS opt-in, built-in token, mainnet and testnet paths, silent private networks, intent deduplication, lifecycle payloads and rate-limit refusal'

# A successful receipt survives separate polls and advances once after missed days.
(
    clock=1800000000
    date() { if [[ $1 == +%s ]]; then echo "$clock"; else command date "$@"; fi; }
    report_target=''
    marker=$state/last-reported-heartbeat
    : > "$t/args"
    poll() { (report_due_heartbeat "$data/logging.config") || :; }
    count() { [[ $(grep -c '^{' "$t/args" || :) == "$1" ]]; }
    for invalid in null '"invalid"' '"00000000-0000-0000-0000-000000000000"'; do
        jq -n --argjson id "$invalid" '{Enable:true,URI:"https://tel.4160.nodely.io",GUID:$id}' > "$data/logging.config"
        poll; count 0; [[ ! -e $marker ]]
    done
    response=202
    for invalid in null '"invalid"' '123' '"00000000-0000-0000-0000-000000000000"'; do
        jq -n --argjson id "$invalid" '{Enable:true,URI:"https://tel.4160.nodely.io"} + (if $id==null then {} else {GUID:$id} end)' > "$data/logging.config"
        grep -Fq 'invalid GUID' <<< "$(telemetry_status)"
        bash "$root/lib/write-telemetry.sh" "$data" anon "$(directory_id "$data")"
        repaired=$(jq -er .GUID "$data/logging.config")
        bash "$root/lib/write-telemetry.sh" "$data" anon "$(directory_id "$data")"
        [[ $(jq -er .GUID "$data/logging.config") == "$repaired" && $(telemetry_status) == 'Nodely enabled ('* ]]
        report_settings=$data/logging.config; post_upgrade_event Heartbeat
        grep '^{' "$t/args" | tail -n 1 | jq -e --arg uuid "$repaired" '.phase=="Heartbeat" and .uuid==$uuid' >/dev/null
    done
    : > "$t/args"
    echo '{"Enable":true,"URI":"https://tel.4160.nodely.io","GUID":"c8af7576-f54a-4177-91e3-dc5b89081751"}' > "$data/logging.config"
    response=429; poll; count 1; [[ ! -e $marker ]]
    response=202; poll; count 2; [[ $(cat "$marker") == "$clock" ]]
    poll; count 2
    clock=$((clock+86399)); poll; count 2
    clock=$((clock+1)); poll; count 3; [[ $(cat "$marker") == "$clock" ]]
    clock=$((clock+4*86400)); response=503; poll; count 4
    [[ $(cat "$marker") == "$((clock-4*86400))" ]]
    response=202; poll; poll; count 5; [[ $(cat "$marker") == "$clock" ]]
    echo corrupted > "$marker"; poll; count 6
    clock=$((clock-120)); poll; count 7
    jq -se --arg h "$report_git_hash" --arg t "$report_tag" --argjson env "$expected_env" 'all(.[]; .==($env+{uuid:"c8af7576-f54a-4177-91e3-dc5b89081751",phase:"Heartbeat",git_hash:$h,tag:$t}))' \
        < <(grep '^{' "$t/args") >/dev/null
)
echo 'PASS heartbeat first-run retry, 24-hour boundary, catch-up, clock rollback and receipt repair'

# B111: the telemetry action shows the status after its change, not the stale one before it.
(
    source "$root/lib/preview.sh"
    report_line() { printf '%s %s\n' "$1" "$2"; }
    telemetry_status() { echo 'disabled · instance configuration'; }
    controller=goal pid=1 endpoint=http://127.0.0.1:1 adapter=archive inventory=''
    grep -qF '📡 Telemetry   disabled' <<< "$(report_layout)"
    if grep -qF '📡' <<< "$(report_layout no-telemetry)"; then exit 1; fi
    grep -qF 'then report_layout no-telemetry; fi' "$root/updater.sh"
    # shellcheck disable=SC2016
    grep -qF 'if ($terminal) { Show-Layout -NoTelemetry }' "$root/updater.ps1"
)
echo 'PASS the telemetry action leaves the pre-change status out of its layout lines'

# B115: a later poll's recovery that finishes the upgrade sends Succeeded for the journal's target, also when the
# account-wide telemetry file applies; restoring the old build or a rollback sends nothing.
(
    : > "$t/args"; response=202; action=apply
    hash_file() { sha256sum < "$1" | cut -d' ' -f1; }
    sent() { grep '^{' "$t/args" | jq -sc --arg t "$1" '[.[] | select(.phase=="Succeeded" and .target==$t)] | length'; }
    echo '{"Enable":true,"URI":"https://tel.4160.nodely.io","GUID":"c8af7576-f54a-4177-91e3-dc5b89081751"}' > "$data/logging.config"
    printf '%s\n' "$$" > "$data/algod.pid"
    printf 'upgraded daemon\n' > "$bin/algod"; installed=$(hash_file "$bin/algod")
    report_recovered_upgrade "$installed"
    [[ $(sent "$installed") == 1 && $(grep -c '^{' "$t/args") == 1 ]]
    # Restored old build or finished rollback: the installed daemon is not the journal's target.
    report_recovered_upgrade "$target"
    [[ $(grep -c '^{' "$t/args") == 1 ]]
    # shellcheck disable=SC2016
    grep -Fq 'report_recovered_upgrade "$recovered_target"' "$root/updater.sh"
    awk '/recovered_target=\$\(jq/ {seen=1} /^    recover$/ && seen {ok=1} END {exit !ok}' "$root/updater.sh"
    # Account-wide telemetry: the running daemon's user's ~/.algorand/logging.config.
    mkdir -p "$t/home/.algorand"; mv "$data/logging.config" "$t/home/.algorand/logging.config"
    getent() { [[ $1 == passwd ]] && printf 'algorand:x:%s:%s::%s:/bin/sh\n' "$2" "$2" "$t/home"; }
    report_recovered_upgrade "$installed"
    [[ $(sent "$installed") == 2 ]]
    mv "$t/home/.algorand/logging.config" "$data/logging.config"
)
echo 'PASS recovery that finishes an upgrade reports Succeeded (instance and account telemetry); a restored old build reports nothing'

# B127: the telemetry step says when Nodely telemetry was already on with the same settings, so the node needs no
# restart, and keeps the next-restart line when this run turned it on or changed it (another name, another provider).
(
    layout() { :; }
    report_line() { printf '%s\n' "$2"; }
    pid=$$
    node=$t/already; mkdir -p "$node"; data=$node
    later="Settings take effect at the selected daemon's next restart."
    already='Nodely telemetry is already on: no restart needed.'
    step() { # logging.config before ('' for none), name; prints the report line
        rm -f "$data/logging.config"
        [[ -z $1 ]] || printf '%s\n' "$1" > "$data/logging.config"
        telemetry_name=$2 enable_telemetry
    }
    on='{"Enable":true,"URI":"https://tel.4160.nodely.io/","GUID":"a5b382aa-f797-42bb-bc8a-000000000123","Name":"anon"}'
    out=$(step "$on" anon)
    [[ $out == *"$already"* && $out != *'next restart'* ]] ||
        { echo "FAIL telemetry already on still says it takes effect at the next restart: $out"; exit 1; }
    for before in '' '{"Enable":false}' '{"Enable":true,"URI":"https://other.invalid","GUID":"a5b382aa-f797-42bb-bc8a-000000000123"}'; do
        out=$(step "$before" anon)
        [[ $out == *"$later"* && $out != *'already on'* ]] ||
            { echo "FAIL telemetry turned on from '$before' does not say the next restart: $out"; exit 1; }
    done
    out=$(step "$on" @MyNode)
    [[ $out == *"$later"* && $out != *'already on'* ]] ||
        { echo "FAIL a new telemetry name does not say the next restart: $out"; exit 1; }
)
echo 'PASS telemetry step says already on (no restart) when the settings were unchanged, next restart when it turned on or changed them'
