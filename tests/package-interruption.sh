# shellcheck shell=bash
# These mutations require the disposable guest and private network guards in system-timer.sh.
prepare_package_interruption() {
    local adapter pid rc=0
    adapter=$(jq -er .adapter "$config"); pid=$(cat "$data/algod.pid")
    case $adapter in
      deb)
        mkdir -p /lab/unconfigured/DEBIAN
        printf '%s\n' 'Package: nodeup-qa-unconfigured' 'Version: 1' 'Architecture: all' 'Maintainer: QA <qa@example.invalid>' 'Description: Private dpkg audit fixture' > /lab/unconfigured/DEBIAN/control
        dpkg-deb --build /lab/unconfigured /lab/unconfigured.deb >/dev/null
        dpkg --unpack /lab/unconfigured.deb >/dev/null
        "$src/updater.sh" apply "$config" > /lab/preflight-result 2>&1 || rc=$?
        dpkg --purge nodeup-qa-unconfigured >/dev/null
        ((rc != 0)); grep -F 'repair dpkg first' /lab/preflight-result
        [[ $(cat "$data/algod.pid") == "$pid" && ! -e /lab/state/transaction.json ]]
        rc=0
        apt-mark hold algorand >/dev/null
        "$src/updater.sh" apply "$config" > /lab/preflight-result 2>&1 || rc=$?
        apt-mark unhold algorand >/dev/null
        ((rc != 0)); grep -F 'algorand is held' /lab/preflight-result
        mkdir /lab/apt-plan
        cat > /lab/apt-plan/apt-get <<'APT'
#!/bin/bash
set -eu
/usr/bin/apt-get "$@"
if [[ $1 == --simulate ]]; then echo 'Conf additional-dependency (1 fixture)'; fi
APT
        chmod 755 /lab/apt-plan/apt-get
        rc=0
        PATH="/lab/apt-plan:$PATH" "$src/updater.sh" apply "$config" > /lab/preflight-result 2>&1 || rc=$?
        ((rc != 0)); grep -F 'APT would change other packages' /lab/preflight-result;;
      rpm)
        if [[ ${NODEUP_TEST_STOP_BEFORE_PACKAGE:-0} == 1 ]]; then
            # The vendor post-install changes ownership under /var/lib/algorand.
            # Establish a verifiable old RPM before damaging one executable.
            rpm --setugids algorand
            rpm -V algorand
        fi
        # A conflicting installed package makes the real rpm --test fail.
        dnf -qy install rpm-build
        mkdir -p /lab/rpmbuild/{BUILD,BUILDROOT,RPMS,SOURCES,SPECS,SRPMS}
        cat >/lab/rpmbuild/SPECS/conflict.spec <<'SPEC'
Name: nodeup-qa-conflict
Version: 1
Release: 1
Summary: Disposable RPM solver test
License: MIT
BuildArch: noarch
Conflicts: algorand >= 5.1.1
%description
Private fixture for testing a rejected upgrade transaction.
%install
mkdir -p %{buildroot}/usr/share/nodeup-qa
touch %{buildroot}/usr/share/nodeup-qa/conflict
%files
/usr/share/nodeup-qa/conflict
SPEC
        rpmbuild --define '_topdir /lab/rpmbuild' -bb /lab/rpmbuild/SPECS/conflict.spec >/dev/null
        rpm -i /lab/rpmbuild/RPMS/noarch/*.rpm
        "$src/updater.sh" apply "$config" > /lab/preflight-result 2>&1 || rc=$?
        rpm -e nodeup-qa-conflict
        ((rc != 0)); grep -F nodeup-qa-conflict /lab/preflight-result;;
      *) return 2;;
    esac
    [[ $(cat "$data/algod.pid") == "$pid" && ! -e /lab/state/transaction.json ]]
    echo "PASS $adapter preflight, retained PID $pid"
    if [[ ${NODEUP_TEST_STOP_BEFORE_PACKAGE:-0} == 1 ]]; then touch /lab/pause-before-write; fi
    mkdir -p /lab/interpose "$dir/$name.service.d"
    local command=dpkg; [[ $adapter == deb ]] || command=rpm
    cat >/lab/interpose/"$command" <<'WRAP'
#!/bin/bash
set -eu
real=/usr/bin/${0##*/}
case " $* " in
  *" --install /lab/state/work/algorand.deb "*|*" -U /lab/state/work/algorand.rpm "*)
    if [[ ! -e /lab/pause-before-write ]]; then "$real" "$@"; fi
    touch /lab/package-interrupted; exec /usr/bin/sleep 600;;
esac
exec "$real" "$@"
WRAP
    chmod 755 "/lab/interpose/$command"
    printf '[Service]\nEnvironment=PATH=/lab/interpose:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\n' > "$dir/$name.service.d/interruption.conf"
}
interrupt_package() {
    local journal=/lab/state/transaction.json deadline=$((SECONDS+800)) adapter output=/lab/refused
    adapter=$(jq -er .adapter "$config")
    while [[ ! -e /lab/package-interrupted ]]; do ((SECONDS<deadline)) || return 1; sleep 1; done
    [[ $(jq -er .phase "$journal") == package ]]
    systemctl kill --signal=KILL "$name.service"
    while systemctl is-active --quiet "$name.service"; do sleep .2; done
    local expected; expected=$(sha256sum "$journal")
    if "$src/updater.sh" check "$config" > "$output" 2>&1; then return 1; fi
    grep -F 'interrupted transaction; apply to recover' "$output"
    if "$src/updater.sh" rollback "$config" > "$output" 2>&1; then return 1; fi
    grep -F 'rollback requires archive or FUNC' "$output"
    # DEB maintainer scripts may already have started the target. Stop it to
    # observe whether a failed recovery starts a daemon with an inconsistent DB.
    systemctl stop algorand.service
    if [[ ${NODEUP_TEST_STOP_BEFORE_PACKAGE:-0} == 1 ]]; then
        local tool=/usr/bin/algokey
        cp -p "$tool" /lab/algokey.original
        printf x >> "$tool"
        if "$src/updater.sh" apply "$config" > "$output" 2>&1; then return 1; fi
        grep -F "incomplete ${adapter^^} transaction" "$output"
        [[ $(sha256sum "$journal") == "$expected" && $(systemctl is-active algorand.service || :) == inactive ]]
        cp -p /lab/algokey.original "$tool"
        systemctl reset-failed "$name.service"
        echo "PASS $adapter rejected damaged old installation before restart; restored original package files"
        return
    fi
    if [[ ${NODEUP_TEST_REVOKE_AFTER_STOP:-0} == 1 ]]; then
        local vote
        for vote in /lab/withdraw-*.tx; do
            /lab/peer-tools/goal clerk rawsend -d /lab/net/Secondary -f "$vote"
        done
        echo 'PASS publisher withdrawal confirmed on independent peer after shutdown'
    fi
    if [[ $adapter == deb ]]; then
        dpkg --unpack /lab/state/work/algorand.deb >/dev/null
    else
        rpm -U --justdb --noscripts --notriggers --oldpackage /lab/algorand-5.0.5-1.x86_64.rpm
    fi
    if "$src/updater.sh" apply "$config" > "$output" 2>&1; then return 1; fi
    grep -F "incomplete ${adapter^^} transaction" "$output"
    [[ $(sha256sum "$journal") == "$expected" ]]
    [[ $(systemctl is-active algorand.service || :) == inactive ]]
    if [[ $adapter == deb ]]; then dpkg --configure algorand; else rpm -U --justdb --noscripts --notriggers /lab/algorand-5.1.1-1.x86_64.rpm; fi
    systemctl reset-failed "$name.service"
    echo "PASS $adapter interrupted after package write, refused inconsistent database and retained journal; awaiting next timer"
}
