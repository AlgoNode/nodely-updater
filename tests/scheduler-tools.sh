#!/bin/bash
# Inject absent tools into an isolated PATH without changing the host.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/updater.sh"
source "$root/lib/install.sh"
source "$root/lib/sources.sh"
die() { echo "$*" >&2; exit 1; }
lab=$(mktemp -d)
trap 'rm -rf "$lab"' EXIT
bin=$lab/bin; data=$lab; nodekit=$lab/nodekit
mkdir "$bin" "$lab/path"
true_bin=$(type -P true)
false_bin=$(type -P false)
for tool in awk cat chmod cmp cp cut date df dirname find grep mkdir mktemp mv od ps readlink rm sed sleep sort stat sync tail touch tr uname wc getent dscacheutil hostname ioreg cksum apt-config apt-get apt-mark dpkg dpkg-deb dpkg-query gpg ln lslocks rpm rpmkeys brew git xcrun launchctl sudo systemctl; do
    ln -s "$true_bin" "$lab/path/$tool"
done
for tool in "$bin/goal" "$bin/algod" "$nodekit"; do ln -s "$true_bin" "$tool"; done
probe() { (PATH=$lab/path; check_scheduler_tools); }
expect_missing() {
    local tool=$1 expected=$2
    mv "$tool" "$tool.hidden"
    if probe > "$lab/result" 2>&1; then echo "accepted missing $tool" >&2; exit 1; fi
    grep -Fq "$expected" "$lab/result"
    mv "$tool.hidden" "$tool"
}
touch "$lab/path/gpgv"
if (PATH=$lab/path; signature_verifier) > "$lab/result" 2>&1; then exit 1; fi
grep -Fq 'gpgv or gpgv2' "$lab/result"
ln -s "$true_bin" "$lab/path/gpgv2"
[[ $(PATH=$lab/path signature_verifier) == "$lab/path/gpgv2" ]]
os=Linux; adapter=archive; controller=goal
probe
expect_missing "$bin/goal" "$bin/goal"
expect_missing "$lab/path/sync" sync
adapter=deb; controller=systemd
for tool in apt-config apt-get apt-mark dpkg dpkg-deb dpkg-query gpg lslocks systemctl; do expect_missing "$lab/path/$tool" "$tool"; done
adapter=rpm; controller=nodekit
for tool in rpm rpmkeys gpg lslocks; do expect_missing "$lab/path/$tool" "$tool"; done
expect_missing "$nodekit" "$nodekit"
os=Darwin; adapter=brew; controller=nodekit
probe
for tool in brew git xcrun ioreg sudo launchctl; do expect_missing "$lab/path/$tool" "$tool"; done
ln -sf "$false_bin" "$lab/path/xcrun"
if probe > "$lab/result" 2>&1; then exit 1; fi
grep -Fq 'developer tools' "$lab/result"
echo 'PASS scheduler tool checks for archive, DEB, RPM, Homebrew and NodeKit'
