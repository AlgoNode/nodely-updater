#!/bin/bash
# Build the nup.run site for testnet from the current release tag and check what the one-liners will run.
set -euo pipefail
cd "$(dirname "$0")/.."
tag=v$(cat lib/VERSION)
if ! git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then echo "SKIP site: tag $tag is not fetched"; exit 0; fi
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
site/build.sh testnet "$out" "$tag" >/dev/null
# shellcheck source=/dev/null
source site/networks/testnet.env
fail() { echo "FAIL site: $*" >&2; exit 1; }
grep -Fq -- "--app-id '$APP_ID' --creator '$CREATOR' --mirror '$MIRROR'" "$out/install.sh" || fail 'install.sh lacks the testnet gate'
grep -Fq "AppId = '$APP_ID'; Creator = '$CREATOR'; Mirror = '$MIRROR'" "$out/install.ps1" || fail 'install.ps1 lacks the testnet gate'
for f in install-macos.sh install-linux.sh install-windows.ps1; do
    cmp -s "$out/$f" <(git show "$tag:$f") || fail "$f differs from $tag"
    grep -Fq "$(sha256sum "$out/$f" | cut -d' ' -f1)" "$out/install.sh" "$out/install.ps1" || fail "no dispatcher pins $f"
done
(cd "$out" && sha256sum --quiet -c SHA256SUMS) || fail 'SHA256SUMS does not match'
! grep -l '@[A-Z_]*@' "$out"/*.html "$out"/install.sh "$out"/install.ps1 || fail 'unfilled placeholder'
{ sh -n "$out/install.sh" && shellcheck -s sh "$out/install.sh"; } || fail 'install.sh lint'
grep -Fq "Algorand testnet" "$out/index.html" || fail 'page does not name the network'
echo "PASS site: testnet one-liners from $tag carry the gate, pin the installers and match SHA256SUMS"
