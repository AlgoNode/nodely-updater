#!/bin/bash
# Keep the prototype, build artifacts and wallets outside the checkout.
set -euo pipefail
umask 077
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
mode=${1:-paged}
case "$mode" in current|paged|split) ;; *) echo "Use current, paged or split" >&2; exit 2;; esac
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir -p contract/delegation tests/fixtures lib
cp "$root"/contract/{*.algo.ts,package.json,approval.teal,clear.teal} contract/
cp "$root"/contract/delegation/{*.algo.ts,*.teal} contract/delegation/
cp "$root"/tests/{avm-refusal.py,governance.sh,private-grants.sh} tests/
cp "$root"/tests/fixtures/booking-registry.teal tests/fixtures/
cp "$root"/lib/{booking,delegation}.sh lib/
cp "$here"/{trial,split}.sh tests/
if [[ $mode != current ]]; then
    git apply "$here/contract.patch" "$here/fixtures.patch"
    cp "$here/pages.algo.ts" contract/
    ln -s "$root/contract/node_modules" contract/node_modules
    (
        cd contract
        bun run build:registry
        hash=$(sha256sum out/DelegationRegistry.approval.bin | cut -d' ' -f1)
        grep -q "$hash" updater.algo.ts
        bun run build:gate
        cp out/DelegationRegistry.approval.teal delegation/approval.teal
        cp out/Updater.approval.teal approval.teal
        wc -c out/*.bin
    )
fi
bash tests/trial.sh "$mode"
