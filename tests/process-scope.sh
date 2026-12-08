#!/bin/bash
# Verify display-name candidates against executable identity in the Linux path.
set -euo pipefail
[[ $(uname -s) == Linux ]] || exit 0
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/lib/install.sh"
die() { echo "$*" >&2; exit 1; }
os=Linux; tmp=$(mktemp -d); bin=$tmp/bin; mkdir "$bin"
cp "$(type -P bash)" "$bin/algod"
mkfifo "$tmp/hold"
"$bin/algod" -c 'echo ready > "$1/first"; read -r marker < "$1/hold"' _ "$tmp" & daemon=$!
until [[ -f $tmp/first ]]; do sleep 0.02; done
trap 'kill "$daemon" 2>/dev/null || :; rm -rf "$tmp"' EXIT
# A display-name candidate can point to an entirely unrelated executable.
ps() { printf '%d S algod\n' "$$" "$daemon"; }
check_binary_users "$daemon"
"$bin/algod" -c 'echo ready > "$1/second"; read -r marker < "$1/hold"' _ "$tmp" & second=$!
until [[ -f $tmp/second ]]; do sleep 0.02; done
trap 'kill "$daemon" "$second" 2>/dev/null || :; rm -rf "$tmp"' EXIT
# Even when the display-name enumeration omits it, the shared inode is in use.
if (check_binary_users "$daemon") > "$tmp/refusal" 2>&1; then exit 1; fi
grep -Fxq 'another process shares algod' "$tmp/refusal"
echo 'PASS unrelated process display name and shared daemon executable'
