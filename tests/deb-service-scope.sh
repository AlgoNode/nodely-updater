#!/bin/bash
set -eu
source "$(dirname "$0")/../lib/install.sh"
die() { echo "$*" >&2; exit 1; }
controller=systemd; unit=algorand.service; mock_listing=''; installed='algorand@.service disabled'; load=loaded
systemctl() {
    case $1 in list-units) echo "$mock_listing";; list-unit-files) echo "$installed";; show) echo "$load";; *) return 2;; esac
}
refuses() {
    local message
    if message=$(check_deb_services 2>&1); then exit 1; fi
    [[ $message == "$1" ]]
}
check_deb_services
mock_listing='algorand@test.service loaded inactive dead'; refuses 'DEB install hooks could restart an Algorand service instance'
mock_listing=''; installed='algorand@other.service enabled'; refuses 'DEB install hooks could restart an Algorand service instance'
installed=''; controller=goal; refuses 'DEB install hooks could restart algorand.service outside the configured controller'
load=masked; check_deb_services
echo 'PASS DEB maintainer hook service scope'
