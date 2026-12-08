#!/bin/bash
# Runs in a disposable root-owned directory, including under the CI runner's sudo.
set -euo pipefail
(( EUID==0 )) || { echo 'Run as root for privileged log destination checks' >&2; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd -P)
source "$root/updater.sh"
os=$(uname -s)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
die() { echo "$*" >&2; exit 1; }
trusted_log_path "$tmp/poll.log"
touch "$tmp/poll.log" "$tmp/poll.log.1"
trusted_log_path "$tmp/poll.log"
reject() {
    local expected=$1
    if (trusted_log_path "$tmp/poll.log") 2>"$tmp/error"; then exit 1; fi
    grep -Fq "$expected" "$tmp/error"
}
rm "$tmp/poll.log.1"; ln -s "$tmp/poll.log" "$tmp/poll.log.1"; reject 'symlink in privileged path'
rm "$tmp/poll.log.1"; ln "$tmp/poll.log" "$tmp/alias"; reject 'hard-linked privileged log file'
rm "$tmp/alias"; chmod o+w "$tmp/poll.log"; reject 'writable privileged path'
chmod 600 "$tmp/poll.log"; chmod 777 "$tmp"; reject 'writable privileged path'; chmod 700 "$tmp"
rm "$tmp/poll.log"; mkfifo "$tmp/poll.log"; reject 'expected a regular log file'
echo 'PASS privileged log creation, rotation target, hard link, permissions, ancestor and file type'
