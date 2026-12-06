#!/bin/bash
# Supply the two official Darwin universal archives in ascending version order.
set -euo pipefail
umask 077
[[ $(uname -s) == Darwin && $# == 2 ]] || exit 2
case $(uname -m) in arm64|x86_64) ;; *) exit 2;; esac
if ! command -v base32 >/dev/null; then
    # The signing fixture needs a decoder for Algorand account addresses.
    python3 -c 'import base64' || exit 1
    base32() { [[ $1 == -d ]] && python3 -c 'import base64,sys; sys.stdout.buffer.write(base64.b32decode(sys.stdin.buffer.read().strip()))'; }
    export -f base32
fi
root=$(cd "$(dirname "$0")/.." && pwd)
old=$(realpath "$1"); new=$(realpath "$2")
case "${old##*/}:${new##*/}" in
    node_stable_darwin-universal_5.0.5.tar.gz:node_stable_darwin-universal_5.1.1.tar.gz)
        previous=4de5a6a6bbc3166472b918eda9e557ef52eed85f4520c30364eaafc82acb496f
        target=bc139efe4e99d19e823bb78e79c426cc705de01940a817b2a610b12376de2499
        export NODELY_TEST_RELEASE_VERSION=5.1.1 NODELY_TEST_ROLLBACK=0;;
    node_stable_darwin-universal_5.0.4.tar.gz:node_stable_darwin-universal_5.0.5.tar.gz)
        previous=e27f40b1ef59d64b2e8bff3673e871763ba6d1df6b726996a73c88811040979d
        target=4de5a6a6bbc3166472b918eda9e557ef52eed85f4520c30364eaafc82acb496f
        export NODELY_TEST_RELEASE_VERSION=5.0.5 NODELY_TEST_ROLLBACK=1;;
    *) echo 'Expected 5.0.5 and 5.1.1, or 5.0.4 and 5.0.5 for rollback' >&2; exit 2;;
esac
[[ $(shasum -a 256 "$old" | cut -d' ' -f1) == "$previous" && $(shasum -a 256 "$new" | cut -d' ' -f1) == "$target" ]]
# Keep the Unix socket path short enough for kmd on macOS.
lab=$(mktemp -d /private/tmp/nodeup.XXXXXX)
cleanup() {
    if [[ -d $lab/net ]]; then "$lab/bin/goal" network stop -r "$lab/net" || return; fi
    rm -rf "$lab"
}
trap cleanup EXIT
tar xzf "$old" -C "$lab" bin
export PATH="$lab/bin:$PATH"
goal network create -d "$lab" -r "$lab/net" -t "$root/tests/fixtures/upgrade-network.json" -n updaterqa
for node in Primary Secondary; do algocfg set -d "$lab/net/$node" -p EndpointAddress -v '127.0.0.1:0'; done
goal node start -d "$lab/net/Primary"
bash "$root/tests/private-chain.sh" "$lab" "$lab/bin" "$new" archive goal
