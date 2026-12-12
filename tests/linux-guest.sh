#!/bin/bash
# Provision only a fresh disposable guest created for this suite.
set -Eeuo pipefail
trap 'echo "Guest setup failed at line $LINENO" >&2' ERR
[[ -f /run/nodeup-qa-guest && ! -e /lab && $(systemd-detect-virt) =~ ^(kvm|qemu)$ ]]
mode=$1
case $mode in archive-goal|archive-systemd|func-systemd|deb-systemd|deb-nodekit|deb-goal|rpm-systemd|rpm-goal|rpm-nodekit) ;; *) exit 2;; esac
src=$(cd "$(dirname "$0")/.." && pwd); lab=/lab
mkdir -m 700 "$lab"; cd "$lab"
fetch() { curl -fsS --retry 3 "$2/$1" -o "$1"; }
origin=${NODEUP_FIXTURE_ORIGIN:?}
ctl=${mode##*-}; adapter=${mode%-*}
if command -v apt-get >/dev/null; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y --no-install-recommends jq curl ca-certificates gnupg openssl >/dev/null
else
    dnf -qy install jq gnupg2 tar gzip util-linux dnf-automatic hostname procps-ng
fi
fetch template.json "$origin"
case $(uname -m) in
  x86_64)
    arch=amd64; machine=x86_64; kit=nodekit
    kit_hash=defae9d451b9c1a6cd0b3d1392fff89cafd61726d049fc11214916ba0abcd825
    deb_hash=23cb80280a2c925896b01dd97e1b279fec24992a8b67e6172fe47e775895215b
    rpm_hash=264852cc02ee37faab14bf6914732ea063783127c302d6337dfa843529fc7ba8
    archive_hash=312ce90bc4b1f5ded20b005ea8173209c2740f4ea84cfe14f79c050a874bc8b1;;
  aarch64)
    arch=arm64; machine=aarch64; kit=nodekit-arm64
    kit_hash=f3049652d46608962b5c8fddc6329882a57fb3ea30f81d4ada35e2b0bd6d2a35
    deb_hash=41ce6af3c3e4567f013a628f652580c0ff25e56ce141aa2781d9ce8273d04423
    rpm_hash=7e20b238cf6695e727dc8b4a0e1d4a3480ee76b726744afc1b9e0b587b94479c
    archive_hash=c43964aa12a327e2dde3f91b4dbc9aef4c7ace68b62ff5b3a5ac7a70040bb157;;
  *) exit 2;;
esac
if [[ $ctl == nodekit ]]; then
    fetch "$kit" "$origin"; echo "$kit_hash  $kit" | sha256sum -c
    install -m755 "$kit" /usr/local/bin/nodekit
fi
case $adapter in
  deb)
    systemctl mask algorand.service
    for v in 5.0.5 5.1.1; do fetch "algorand_stable_linux-${arch}_$v.deb" "$origin"; done
    echo "$deb_hash  algorand_stable_linux-${arch}_5.0.5.deb" | sha256sum -c
    apt-get install -y ./algorand_stable_linux-${arch}_5.0.5.deb >/dev/null
    printf '%s\n' 'Unattended-Upgrade::Package-Blacklist { "^algorand$"; };' >/etc/apt/apt.conf.d/99-nodely-updater
    fetch release.gpg "$origin"; artifact=algorand_stable_linux-${arch}_5.1.1.deb; fetch "$artifact.sig" "$origin"; bin=/usr/bin;;
  rpm)
    systemctl mask algorand.service
    fetch rpm.asc "$origin"; fetch rpm.gpg "$origin"; rpm --import rpm.asc
    for v in 5.0.5 5.1.1; do fetch "algorand-$v-1.$machine.rpm" "$origin"; done
    echo "$rpm_hash  algorand-5.0.5-1.$machine.rpm" | sha256sum -c
    dnf -qy install ./algorand-5.0.5-1.$machine.rpm
    artifact=algorand-5.1.1-1.$machine.rpm; fetch "$artifact.sig" "$origin"; bin=/usr/bin;;
  archive|func)
    old=5.0.5; old_hash=$archive_hash; target=5.1.1
    if [[ ${NODELY_TEST_ROLLBACK:-0} == 1 ]]; then
        [[ $arch == amd64 ]] || exit 2
        old=5.0.4; old_hash=b989e6cf54d378a554dfbef6a747e49379f6c6f2bcb3e4f182c9402aab27c042
        target=5.0.5; export NODELY_TEST_RELEASE_VERSION=$target
    fi
    for v in "$old" "$target"; do fetch "node_stable_linux-${arch}_$v.tar.gz" "$origin"; done
    echo "$old_hash  node_stable_linux-${arch}_$old.tar.gz" | sha256sum -c
    installroot=$lab/installation; [[ $adapter != func ]] || installroot=/usr/share/func
    mkdir -p "$installroot"; tar xzf "node_stable_linux-${arch}_$old.tar.gz" -C "$installroot" bin
    bin=$installroot/bin; artifact=node_stable_linux-${arch}_$target.tar.gz;;
esac
export PATH="$bin:$PATH"
# goal loads optional private consensus parameters from the supplied data directory.
if jq -e '.Consensus|type=="object"' template.json >/dev/null; then jq .Consensus template.json > "$lab/consensus.json"; fi
goal network create -d "$lab" -r "$lab/net" -t template.json -n updaterqa >/dev/null
if [[ $ctl == goal ]]; then
    goal node start -d "$lab/net/Primary"
else
    systemctl unmask algorand.service || :
    cat > /etc/systemd/system/algorand.service <<UNIT
[Unit]
Description=Private validator for nodeup Linux acceptance
[Service]
ExecStart=$bin/algod -d $lab/net/Primary
[Install]
WantedBy=multi-user.target
UNIT
    systemctl daemon-reload; systemctl enable --now algorand.service
fi
for _ in {1..60}; do [[ ! -s $lab/net/Primary/algod-listen.net ]] || break; sleep 1; done
NODELY_TEST_SYSTEM_TIMER=${NODELY_TEST_SYSTEM_TIMER:-1} bash "$src/tests/private-chain.sh" "$lab" "$bin" "$lab/$artifact" "$adapter" "$ctl"
echo "PASS $mode"
