#!/bin/bash
# Exercise the official installer and both upgrade procedures on disposable nodes.
set -euo pipefail
umask 077
[[ $# == 2 ]] || { echo "Usage: $0 5.0.5-archive 5.1.1-archive" >&2; exit 2; }
old=$(realpath "$1"); new=$(realpath "$2")
root=$(cd "$(dirname "$0")/.." && pwd -P)
case "$(uname -s):$(uname -m)" in
    Linux:x86_64)
        platform=linux-amd64
        old_digest=312ce90bc4b1f5ded20b005ea8173209c2740f4ea84cfe14f79c050a874bc8b1
        new_digest=d4b1519ab3e7270591e5c0feccc573c23545b85e31208aa52874c5f3740ea2f5;;
    Darwin:arm64)
        platform=darwin-universal
        old_digest=4de5a6a6bbc3166472b918eda9e557ef52eed85f4520c30364eaafc82acb496f
        new_digest=bc139efe4e99d19e823bb78e79c426cc705de01940a817b2a610b12376de2499;;
    *) echo 'Expected Linux x86-64 or macOS arm64' >&2; exit 2;;
esac
[[ ${old##*/} == "node_stable_${platform}_5.0.5.tar.gz" && ${new##*/} == "node_stable_${platform}_5.1.1.tar.gz" ]]
[[ $(shasum -a 256 "$old" | cut -d' ' -f1) == "$old_digest" && $(shasum -a 256 "$new" | cut -d' ' -f1) == "$new_digest" ]]
if ! command -v base32 >/dev/null; then
    base32() { [[ $1 == -d ]] && python3 -c 'import base64,sys; sys.stdout.buffer.write(base64.b32decode(sys.stdin.buffer.read().strip()))'; }
    export -f base32
fi
lab=$(mktemp -d /tmp/nu.XXXXXX)
lab=$(cd "$lab" && pwd -P)
bin=$lab/node
data=$bin/data
cleanup() {
    if [[ -d $lab/net && -x $bin/goal ]]; then "$bin/goal" network stop -r "$lab/net" || return; fi
    for install in "$lab/live" "$lab/vendor" "$bin"; do
        if [[ -x $install/goal ]]; then "$install/goal" kmd stop -d "$install/data" >/dev/null 2>&1 || :; fi
    done
    rm -rf "$lab"
}
trap cleanup EXIT
mkdir "$lab/release"
tar xzf "$old" -C "$lab/release"
installer=$lab/release/bin/update.sh

# The normal entry point looks up and downloads today's stable release.
"$installer" -i -c stable -p "$lab/live" -d "$lab/live/data" -n
[[ -s $lab/live/data/genesis.json && -x $lab/live/updater ]]
live_version=$("$lab/live/algod" -v | sed -n '2p')
echo "PASS $platform upstream stable install: $live_version"

# -r runs the same installation stage the downloader invokes after extraction.
# It lets the test start from an authenticated historical release on both paths.
install_previous() {
    local dest=$1
    "$installer" -i -r -c stable -p "$dest" -d "$dest/data" -n
    cmp "$lab/release/bin/algod" "$dest/algod"
    [[ -s $dest/data/genesis.json && -x $dest/update.sh && -x $dest/updater ]]
}
install_previous "$lab/vendor"
"$lab/vendor/update.sh" -u -c stable -p "$lab/vendor" -d "$lab/vendor/data" -n
vendor_version=$("$lab/vendor/algod" -v | sed -n '2p')
[[ $vendor_version == "$live_version" ]]
echo "PASS $platform upstream update: 5.0.5 to $vendor_version"

install_previous "$bin"
export PATH="$bin:$PATH"
goal network create -r "$lab/net" -t "$root/tests/fixtures/upgrade-network.json" -n updaterqa
# Keep the installer's real data directory and use a private genesis and keys
# for consent. No public-network daemon is started by either installer run.
cp -R "$lab/net/Primary/." "$data/"
mv "$lab/net/Primary" "$lab/generated-primary"
ln -s "$data" "$lab/net/Primary"
algod -d "$data" -G > "$data/wallet-genesis.id"
for node in "$data" "$lab/net/Secondary"; do algocfg set -d "$node" -p EndpointAddress -v '127.0.0.1:0'; done
goal node start -d "$data"
export NODELY_TEST_RELEASE_VERSION=5.1.1
bash "$root/tests/private-chain.sh" "$lab" "$bin" "$new" archive goal
[[ $(jq -er .adapter "$lab/node.json") == archive && $(jq -er .controller "$lab/node.json") == goal ]]
[[ $(jq -er .data_dir "$lab/node.json") -ef $data && $(jq -er .binary_dir "$lab/node.json") -ef $bin ]]
echo "PASS $platform NodeUp upgrade of upstream-installed node: 5.0.5 to 5.1.1, archive/goal"
