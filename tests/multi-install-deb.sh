#!/bin/bash
# Inside a new disposable Debian QA guest with /fixtures mounted read-only.
set -euo pipefail
[[ -f /run/nodeup-qa-guest && $(systemd-detect-virt) =~ ^(kvm|qemu)$ ]]
[[ $EUID == 0 && ! -e /lab && ! -e /usr/bin/algod ]]
lab=/lab
archive=/home/archiveqa/node
data=$lab/net/Primary
src=/opt/nodeup-qa
mode=${1:-active}
[[ $mode == active || $mode == stopped ]]
export NODEUP_TEST_NEIGHBOR_MODE=$mode
mkdir -m 755 "$lab"
cp -R /fixtures/src "$src"
chmod -R go-w "$src"
useradd -m archiveqa
tarball=/fixtures/node_stable_linux-amd64_5.1.1.tar.gz
echo "d4b1519ab3e7270591e5c0feccc573c23545b85e31208aa52874c5f3740ea2f5  $tarball" | sha256sum -c -
mkdir "$lab/bootstrap"
tar xzf "$tarball" -C "$lab/bootstrap"
runuser -u archiveqa -- "$lab/bootstrap/bin/update.sh" -i -r -c stable -p "$archive" -d "$archive/data" -n
[[ -x $archive/algod && -z $(find "$archive/data" -name '*.partkey' -print -quit) ]]
echo 'PASS upstream update.sh installation first, without participation keys'
previous=/fixtures/algorand_stable_linux-amd64_5.0.5.deb
release=/fixtures/algorand_stable_linux-amd64_5.1.1.deb
echo "23cb80280a2c925896b01dd97e1b279fec24992a8b67e6172fe47e775895215b  $previous" | sha256sum -c -
cp /fixtures/release.gpg "$lab"
gpgv --keyring "$lab/release.gpg" "$release.sig" "$release"
systemctl mask algorand.service
dpkg -i "$previous"
echo 'Unattended-Upgrade::Package-Blacklist { "^algorand$"; };' >/etc/apt/apt.conf.d/99-nodely-updater
goal network create -r "$lab/net" -t "$src/tests/fixtures/upgrade-network.json" -n updaterqa
for node in "$data" "$lab/net/Secondary"; do algocfg set -d "$node" -p EndpointAddress -v '127.0.0.1:0'; done
algocfg set -d "$data" -p NetAddress -v '127.0.0.1:46113'
install -o archiveqa -g archiveqa -m 600 "$data/genesis.json" "$archive/data/genesis.json"
runuser -u archiveqa -- "$archive/algocfg" set -d "$archive/data" -p EndpointAddress -v '127.0.0.1:0'
chmod 755 "$lab/net"
chown -R algorand:algorand "$data"
runuser -u algorand -- /usr/bin/goal node start -d "$data"
runuser -u archiveqa -- env ALGORAND_DATA="$archive/data" "$archive/algod" -p 127.0.0.1:46113 >"$lab/archive.log" 2>&1 &
for ((i=0;i<60;i++)); do [[ ! -s $archive/data/algod.net ]] || break; sleep 1; done
neighbor_pid=$(cat "$archive/data/algod.pid")
neighbor_state() {
    local net
    net=$(cat "$archive/data/algod.net")
    printf 'X-Algo-API-Token: %s\n' "$(cat "$archive/data/algod.admin.token")" |
        curl -q --noproxy '*' -fsS --header @- "http://127.0.0.1:${net##*:}$1"
}
neighbor_files() { sha256sum "$archive"/{algod,goal,updater,update.sh} "$archive/data"/{genesis.json,config.json,algod.admin.token}; }
[[ $(neighbor_state /v2/participation | jq length) == 0 ]]
before=$(neighbor_files)
echo "PASS two live installations: archive PID=$neighbor_pid (archiveqa, zero keys), DEB PID=$(cat "$data/algod.pid") (algorand)"
if [[ $mode == stopped ]]; then
    runuser -u archiveqa -- "$archive/goal" node stop -d "$archive/data"
    [[ ! -e /proc/$neighbor_pid/exe ]]
fi
export NODEUP_TEST_COHOST="$archive" ALGORAND_DATA="$archive/data"
bash "$src/tests/private-chain.sh" "$lab" /usr/bin "$release" deb goal
[[ $(neighbor_files) == "$before" ]]
if [[ $mode == active ]]; then
    [[ $(cat "$archive/data/algod.pid") == "$neighbor_pid" && /proc/$neighbor_pid/exe -ef $archive/algod ]]
    [[ $(neighbor_state /v2/participation | jq length) == 0 ]]
    neighbor_state /v2/status | jq -e '."last-round">0'
else
    [[ ! -e "$archive/data/algod.pid" && ! -e /proc/$neighbor_pid/exe ]]
fi
[[ $(dpkg-query -W '-f=${Version}' algorand) == 5.1.1* ]]
echo "PASS only the keyed package upgraded; archive $mode, binaries and configuration preserved"
