#!/bin/bash
# B114: a guarded failure inside $(...) still trips the inherited ERR trap (set -E) and logged
# "Command failed at lib/install.sh:135" or "lib/ledger.sh:197" on a pass that succeeds.
# The checks run with updater.sh's trap; none may print that line. Bash 3.2 (macOS) shows the defect; newer bash does not.
# Stub functions below are called by the sourced library functions.
# shellcheck disable=SC2329,SC2034
set -Eeuo pipefail
root=$(cd -P -- "$(dirname -- "$0")/.." && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
die() { echo "Stopped: $*" >&2; exit 1; }
# macOS lsof is called by its absolute path; load the functions with a stub-able name.
eval "$(awk '/^check_binary_users\(\) \{$/,/^}$/' "$root/lib/install.sh" | sed 's#/usr/sbin/lsof#lsof#g')"
check_installation_scope() { :; }
os=Darwin bin=$t/bin; mkdir "$bin"; : > "$bin/algod"
lsof_out=''
lsof() { if [[ -n $lsof_out ]]; then printf '%s\n' "$lsof_out"; else return 1; fi; }
# Run like updater.sh: its ERR trap, errexit, and not in a guarded context, which would suppress the trap.
run() {
    set +e
    (set -e; trap 'echo "Command failed at ${BASH_SOURCE[0]}:$LINENO" >&2' ERR; "$@") > "$t/out" 2>&1
    rc=$?; set -e
}

# A stopped daemon: lsof exits 1 with no holders.
run check_binary_users ''
((rc == 0)) || { echo 'FAIL a stopped daemon without holders was refused'; cat "$t/out" >&2; exit 1; }
if grep -Fq 'Command failed' "$t/out"; then echo 'FAIL check_binary_users logged a guarded lsof exit'; cat "$t/out" >&2; exit 1; fi
# The refusals stay: another holder, and no holders while a running daemon is expected.
lsof_out=p4242
run check_binary_users ''
if ((rc == 0)) || ! grep -Fxq 'Stopped: another process shares algod' "$t/out"; then
    echo 'FAIL another holder of algod was not refused'; cat "$t/out" >&2; exit 1
fi
lsof_out=''
run check_binary_users 77
if ((rc == 0)) || ! grep -Fxq 'Stopped: cannot verify users of the configured algod' "$t/out"; then
    echo 'FAIL lsof without holders for a running daemon was accepted'; cat "$t/out" >&2; exit 1
fi
echo 'PASS check_binary_users: no "Command failed" for a stopped daemon on macOS, refusals kept'

# The installed receipt is not binary-only: running_early reads nothing and logs nothing.
eval "$(awk '/^running_early\(\) \{$/,/^}$/' "$root/lib/ledger.sh")"
box_read() { echo "box $3" >> "$t/boxes"; }
state=$t/state tmp=$t/tmp gate_format=3 app=1; mkdir "$state" "$tmp"
running=$(printf 'a%.0s' {1..64})
jq -n --arg t "$running" '{target:$t,version:"5.1.1",binary_only:false}' > "$state/installed-release.json"
run running_early source
((rc == 0)) || { echo 'FAIL running_early with a public build'; cat "$t/out" >&2; exit 1; }
if grep -Fq 'Command failed' "$t/out" || [[ -e $t/boxes ]]; then echo 'FAIL running_early logged or read for a public build'; cat "$t/out" >&2; exit 1; fi
jq -n --arg t "$running" '{target:$t,version:"5.1.1",binary_only:true}' > "$state/installed-release.json"
run running_early source
((rc == 0)) || { echo 'FAIL running_early with a binary-only build'; cat "$t/out" >&2; exit 1; }
grep -Fxq "box 65$running" "$t/boxes" || { echo 'FAIL running_early did not read the binary-only build'; exit 1; }
echo 'PASS running_early: no "Command failed" for a public build, binary-only build still read'

# Starting a node that is not a DEB package: the package-start probe declines without logging.
(
    eval "$(awk '/^package_start_wait=/; /^package_started_daemon\(\) \{$/,/^}$/; /^start_if_needed\(\) \{$/,/^}$/' "$root/lib/recovery.sh")"
    running_daemon() { return 1; }
    check_binary_users() { :; }
    service_action() { echo "service $1"; }
    log() { echo "$*"; }
    adapter=archive controller=goal unit=''
    run start_if_needed
    ((rc == 0)) && grep -Fxq 'service start' "$t/out" || { echo 'FAIL start_if_needed for an archive node'; cat "$t/out" >&2; exit 1; }
    if grep -Fq 'Command failed' "$t/out"; then echo 'FAIL start_if_needed logged the declined package-start probe'; cat "$t/out" >&2; exit 1; fi
) || exit 1
echo 'PASS start_if_needed: no "Command failed" when the package-start probe declines'

# The post-upgrade health probe: a probe that fails while algod comes up is retried without logging.
# Not in a || list: that context would suppress the ERR trap this checks.
(
    eval "$(awk '/^health\(\) \{$/,/^}$/' "$root/lib/recovery.sh")"
    probes=0
    layout() { :; }
    read_build() { version=5.1.1 channel=stable; }
    read_synced_round() {
        probes=$(( $(cat "$t/probes" 2>/dev/null || echo 0) + 1 )); echo "$probes" > "$t/probes"
        ((probes > 2)) || die 'algod API not answering yet'
        round=$((100 + probes))
    }
    hash_file() { echo want; }
    sleep() { :; }
    tmp=$t bin=$t/bin health_timeout=60
    run health want 5.1.1 100 upgrade
    ((rc == 0)) || { echo 'FAIL health did not pass after the daemon came up'; cat "$t/out" >&2; exit 1; }
    if grep -Fq 'Command failed' "$t/out"; then echo 'FAIL health logged a retried probe failure'; cat "$t/out" >&2; exit 1; fi
    # A daemon that never answers still fails the check.
    echo -1000 > "$t/probes"; health_timeout=1
    sleep() { command sleep 1; }
    run health want 5.1.1 100 upgrade
    if ((rc == 0)) || ! grep -Fq 'Stopped: Could not confirm post-upgrade sync' "$t/out"; then
        echo 'FAIL health accepted a daemon that never answered'; cat "$t/out" >&2; exit 1
    fi
)
echo 'PASS health: no "Command failed" for a retried probe, a dead daemon still fails'

# An early release skips the release channel: the unread channel list must not end in a broken pipe.
(
    eval "$(awk '/^official_record\(\) \{$/,/^}$/' "$root/lib/sources.sh")"
    check_source_urls() { :; }
    release=https://github.com/algorand/go-algorand/releases/download/v5.1.1-stable/node.tar.gz
    channel=https://algorand-releases.s3.us-east-1.amazonaws.com/channel/stable
    fetch_release_record() {
        jq -n --arg u "$release" --arg s "$digest" \
            '{tag_name:"v5.1.1-stable",draft:false,prerelease:false,assets:[{state:"uploaded",browser_download_url:$u,digest:("sha256:"+$s)}]}' > "$2"
    }
    download_file() { echo "$1" >> "$t/downloads"; return 1; }
    digest=$(printf 'b%.0s' {1..64})
    jq -n --arg c "$channel" '{channel:$c,api:"https://api.github.com/x",id:"algorand",tag:"v5.1.1-stable"}' > "$tmp/paths"
    jq -n --arg s "$digest" --arg c "$channel/node.tar.gz" --arg u "$release" '{sha256:$s,urls:[$c,$u],signature:null}' > "$tmp/item"
    # The list's writer runs in the background: wait for its message before reading the output.
    early_record() { trap '' PIPE; official_record github; sleep 1; }
    run early_record
    ((rc == 0)) || { echo 'FAIL official_record for an early release'; cat "$t/out" >&2; exit 1; }
    if grep -Eq 'Command failed|Broken pipe' "$t/out" || [[ -e $t/downloads ]]; then
        echo 'FAIL official_record logged a broken pipe or read the channel for an early release'; cat "$t/out" >&2; exit 1
    fi
    # A normal release still tries the channel first.
    rm -rf "$state/official-records-v1"
    run official_record
    ((rc == 0)) && grep -Fxq "$channel/node.tar.gz" "$t/downloads" || { echo 'FAIL official_record skipped the release channel'; cat "$t/out" >&2; exit 1; }
)
echo 'PASS official_record: no "Command failed" for an early release, a normal release still reads the channel'
