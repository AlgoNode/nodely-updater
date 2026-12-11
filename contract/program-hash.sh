#!/bin/bash
# Prints the upgrade hash of a program: the SHA-512/256 of the concatenated
# SHA-512/256 of each 4,096-byte page of the compiled program. approveUpgrade
# takes this value and upgrade() compares it with the update transaction.
# Usage: contract/program-hash.sh <compiled program | file.teal>
# Output: the hash in hex on the first line, in base64 on the second.
# A .teal file is assembled first with goal clerk compile (offline).
set -euo pipefail
if [[ $# != 1 || ! -f $1 ]]; then echo "usage: $0 <compiled program | file.teal>" >&2; exit 2; fi
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
program=$1
if [[ $program == *.teal ]]; then
    goal clerk compile -o "$work/program.bin" "$program" > "$work/compile.out" 2>&1 || { cat "$work/compile.out" >&2; exit 1; }
    program=$work/program.bin
fi
size=$(wc -c < "$program")
if ((size == 0)); then echo "empty program: $1" >&2; exit 1; fi
for ((page = 0; page * 4096 < size; page++)); do
    dd if="$program" bs=4096 skip="$page" count=1 status=none | openssl dgst -sha512-256 -binary
done > "$work/pages"
openssl dgst -sha512-256 -binary "$work/pages" > "$work/hash"
od -An -v -tx1 "$work/hash" | tr -d ' \n'; echo
openssl base64 -A < "$work/hash"; echo
