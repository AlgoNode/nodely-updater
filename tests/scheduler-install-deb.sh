#!/bin/bash
# Continue the disposable Debian mixed-install guest after its upgrade.
set -euo pipefail
[[ -f /run/nodeup-qa-guest && $(systemd-detect-virt) =~ ^(kvm|qemu)$ && $EUID == 0 ]]
src=/opt/nodeup-qa; cfg=/lab/node.json
[[ $(jq -er .adapter "$cfg") == deb && ! -e /etc/systemd/system/nodely-updater.timer ]]
bin=$src/install-scheduler.sh
export DEBIAN_FRONTEND=noninteractive
apt-get install -y --no-install-recommends unattended-upgrades >/dev/null
mkdir /lab/apt-qa
mv /etc/apt/apt.conf.d/99-nodely-updater /lab/apt-qa/
policy=/etc/apt/apt.conf.d/99-nodeup-qa-periodic
trap 'rm -f "$policy"; mv /lab/apt-qa/99-nodely-updater /etc/apt/apt.conf.d/; systemctl disable --now nodely-updater.timer >/dev/null 2>&1 || :' EXIT
printf 'APT::Periodic::Enable "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > "$policy"
systemctl enable --now apt-daily-upgrade.timer
if "$bin" "$cfg" >/lab/policy-result 2>&1; then exit 1; fi
grep -F 'APT periodic unattended installation' /lab/policy-result
[[ ! -e /etc/systemd/system/nodely-updater.timer ]]
# Hold the actual POSIX frontend lock used by apt, independently of NodeUp.
python3 - <<'PY' &
import fcntl, pathlib, time
with open('/var/lib/dpkg/lock-frontend', 'a') as lock:
    fcntl.lockf(lock, fcntl.LOCK_EX)
    pathlib.Path('/lab/apt-qa/locked').touch()
    time.sleep(20)
PY
locker=$!
for _ in {1..100}; do [[ ! -e /lab/apt-qa/locked ]] || break; sleep .1; done
if "$bin" "$cfg" --force >/lab/forced-lock-result 2>&1; then exit 1; fi
grep -F 'package manager transaction in progress' /lab/forced-lock-result
kill "$locker"; wait "$locker" || :
"$bin" "$cfg" --force
systemctl is-enabled nodely-updater.timer; systemctl is-active nodely-updater.timer
before=$(cat /lab/net/Primary/algod.pid)
if "$src/updater.sh" apply "$cfg" >/lab/forced-apply 2>&1; then exit 1; fi
[[ $(cat /lab/net/Primary/algod.pid) == "$before" && ! -f /lab/state/transaction.json ]]
systemctl stop nodely-updater.timer
cp /lab/apt-qa/99-nodely-updater /etc/apt/apt.conf.d/
"$bin" "$cfg"
systemctl is-enabled nodely-updater.timer
echo "PASS refused before unit creation, refused --force under real dpkg lock, forced registration, runtime refusal, excluded registration; PID=$before"
