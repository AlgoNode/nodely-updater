#!/bin/sh
# Inside an empty disposable rootful container ONLY. Mount fixtures read-only at /fixtures.
set -eu
test -f /.dockerenv
test ! -e /lab
mkdir -m 700 /lab
cd /lab
case "$1" in
deb)
    apt-get update -qq
    apt-get install -y --no-install-recommends jq curl openssl gpgv ca-certificates adduser apt-utils
    echo '23cb80280a2c925896b01dd97e1b279fec24992a8b67e6172fe47e775895215b  /fixtures/algorand_stable_linux-amd64_5.0.5.deb' | sha256sum -c -
    dpkg -i /fixtures/algorand_stable_linux-amd64_5.0.5.deb
printf '%s\n' 'Unattended-Upgrade::Package-Blacklist { "^algorand$"; };' > /etc/apt/apt.conf.d/99-nodely-updater
    cp /fixtures/release.gpg .
    ;;
rpm)
    microdnf install -y jq openssl tar gzip util-linux gnupg2 dnf-automatic systemd shadow-utils procps-ng diffutils findutils
    echo '264852cc02ee37faab14bf6914732ea063783127c302d6337dfa843529fc7ba8  /fixtures/algorand-5.0.5-1.x86_64.rpm' | sha256sum -c -
    rpm --import /fixtures/rpm.asc
    rpm -U /fixtures/algorand-5.0.5-1.x86_64.rpm
    cp /fixtures/rpm.gpg .
    ;;
*) exit 2 ;;
esac
if [ "$1" = deb ]; then
    if command -v python >/dev/null || command -v python3 >/dev/null; then
        echo 'Debian acceptance requires a fixture without Python' >&2
        exit 1
    fi
    echo 'Verified Python is absent from the Debian node'
fi
cp -R /fixtures/src /lab/updater
chown -R root:root /lab/updater
chmod -R go-w /lab/updater
goal network create -r /lab/net -t /fixtures/template.json -n updaterqa -s
data=/lab/net/Primary
pid=$(cat "$data/algod.pid")
digest=$(sha256sum /usr/bin/algod)
if /lab/updater/updater.sh configure --data-dir "$data" --state-dir /lab/state \
    --creator "$(printf '%058d' 0 | tr 0 A)" --app-id 1 --genesis-hash fixture \
    --mirror https://fixture.invalid --controller goal >/lab/result 2>&1; then exit 1; fi
grep -F 'unsupported install method: Docker/container' /lab/result
test "$(cat "$data/algod.pid")" = "$pid"
test "$(sha256sum /usr/bin/algod)" = "$digest"
test ! -e /lab/state
echo "PASS $1 in Docker refused with original daemon and executable"
