#!/bin/bash
set -eu
source "$(dirname "$0")/../lib/package-policy.sh"
die() { echo "$*" >&2; exit 1; }
timers=''; config=''; mock_locks=''
timer_scheduled() { [[ $1 == "$timers" ]]; }
apt_unattended_installed() { return 0; }
apt-config() { echo "$config"; }
lslocks() { echo "$mock_locks"; }
systemctl() { echo 'FragmentPath=/usr/lib/systemd/system/dnf-automatic.service'; }
refuses() {
    local output
    if output=$(check_package_policy 2>&1); then exit 1; fi
    grep -Fxq "$1" <<< "$output" || { echo "$output" >&2; exit 1; }
}
action=scheduler-preflight; adapter=deb
timers=apt-daily-upgrade.timer
config='APT::Periodic::Unattended-Upgrade "1";'
refuses 'APT periodic unattended installation is scheduled and algorand has no verified exclusion'
force_scheduler=true; check_package_policy
action=apply
refuses 'APT periodic unattended installation is scheduled and algorand has no verified exclusion'
config+=$'\nUnattended-Upgrade::Package-Blacklist:: "^algorand$";'
check_package_policy
action=scheduler-preflight
mock_locks=/var/lib/dpkg/lock-frontend; refuses 'package manager transaction in progress'
mock_locks=''; force_scheduler=false; config='APT::Periodic::Unattended-Upgrade "0";'
check_package_policy
adapter=rpm; timers=dnf-automatic-install.timer
refuses 'dnf-automatic-install.timer may install algorand'
timers=dnf-automatic-download.timer; check_package_policy
timers=dnf-automatic.timer
dnf_apply_setting() { echo yes; }; refuses 'dnf-automatic.timer may install algorand (apply_updates=yes)'
dnf_apply_setting() { echo no; }; check_package_policy
mock_locks=/usr/lib/sysimage/rpm/.rpm.lock; refuses 'package manager transaction in progress'
echo 'PASS automated package installation, download-only, exclusion, force and live lock cases'
