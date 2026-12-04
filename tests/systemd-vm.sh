#!/bin/bash
# Destructive to this disposable guest only. cloud-init sets the test marker.
set -euo pipefail
test -f /run/nodely-disposable-vm
test "$(systemd-detect-virt)" = kvm || test "$(systemd-detect-virt)" = qemu
test ! -e /lab
cd /fixtures
cp -R /fixtures/src /opt/nodely-qa-updater
chown -R root:root /opt/nodely-qa-updater
echo '23cb80280a2c925896b01dd97e1b279fec24992a8b67e6172fe47e775895215b  algorand_stable_linux-amd64_5.0.5.deb' | sha256sum -c -
echo 'defae9d451b9c1a6cd0b3d1392fff89cafd61726d049fc11214916ba0abcd825  nodekit' | sha256sum -c -
echo '312ce90bc4b1f5ded20b005ea8173209c2740f4ea84cfe14f79c050a874bc8b1  node_stable_linux-amd64_5.0.5.tar.gz' | sha256sum -c -
if [[ ${1:-both} != func ]]; then
mkdir /lab
install -m 755 nodekit /usr/local/bin/nodekit
systemctl mask algorand.service
dpkg -i algorand_stable_linux-amd64_5.0.5.deb
printf '%s\n' 'Unattended-Upgrade::Package-Blacklist { "^algorand$"; };' > /etc/apt/apt.conf.d/99-nodely-updater
systemctl unmask algorand.service
cp release.gpg /lab
goal network create -r /lab/net -t template.json -n updaterqa
cat >/etc/systemd/system/algorand.service <<'UNIT'
[Unit]
Description=Nodely disposable private ledger
[Service]
ExecStart=/usr/bin/algod -d /lab/net/Primary
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl start algorand
sleep 5
bash /opt/nodely-qa-updater/tests/private-chain.sh /lab /usr/bin /fixtures/algorand_stable_linux-amd64_5.1.1.deb deb nodekit
systemctl stop algorand
fi
# Re-create the service layout from FUNC's Linux node.service template.
mkdir /labfunc /usr/share/func
tar -xzf node_stable_linux-amd64_5.0.5.tar.gz -C /usr/share/func bin
/usr/share/func/bin/goal network create -r /labfunc/net -t template.json -n updaterqa
chmod 0755 /labfunc /labfunc/net
useradd --system --no-create-home func-node
chown -R func-node /labfunc/net/Primary
cat >/etc/systemd/system/algorand.service <<'UNIT'
[Unit]
Description=Algod for algorand
[Service]
User=func-node
Environment=ALGOTEST=1
WorkingDirectory=/labfunc/net/Primary
ExecStart=/usr/share/func/bin/algod -d /labfunc/net/Primary
Restart=always
RestartSec=5s
NoNewPrivileges=true
PrivateTmp=true
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl start algorand
sleep 5
systemctl status --no-pager algorand || { journalctl -u algorand -n 40; exit 1; }
/usr/share/func/bin/goal node status -d /labfunc/net/Primary
bash /opt/nodely-qa-updater/tests/private-chain.sh /labfunc /usr/share/func/bin /fixtures/node_stable_linux-amd64_5.1.1.tar.gz func systemd
