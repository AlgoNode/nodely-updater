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
    apt-get install -y --no-install-recommends python3 gpgv ca-certificates adduser apt-utils
    echo '23cb80280a2c925896b01dd97e1b279fec24992a8b67e6172fe47e775895215b  /fixtures/algorand_stable_linux-amd64_5.0.5.deb' | sha256sum -c -
    dpkg -i /fixtures/algorand_stable_linux-amd64_5.0.5.deb
    cp /fixtures/release.gpg .
    artifact=/fixtures/algorand_stable_linux-amd64_5.1.1.deb
    ;;
rpm)
    microdnf install -y python3 gnupg2 dnf-automatic systemd shadow-utils procps-ng diffutils findutils
    echo '264852cc02ee37faab14bf6914732ea063783127c302d6337dfa843529fc7ba8  /fixtures/algorand-5.0.5-1.x86_64.rpm' | sha256sum -c -
    rpm --import /fixtures/rpm.asc
    rpm -U /fixtures/algorand-5.0.5-1.x86_64.rpm
    cp /fixtures/rpm.gpg .
    artifact=/fixtures/algorand-5.1.1-1.x86_64.rpm
    ;;
*) exit 2 ;;
esac
goal network create -r /lab/net -t /fixtures/template.json -n updaterqa -s
python3 /fixtures/src/tests/private_chain.py /lab /usr/bin "$artifact" "$1"
