#!/bin/bash
# Exercise real OpenPGP verification while the vendor endpoint changes its key.
set -euo pipefail
export LC_ALL=C
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/lib/sources.sh"
die() { echo "$*" >&2; exit 1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
state=$tmp/state
export GNUPGHOME=$tmp/keys
mkdir -m 700 "$GNUPGHOME"
if [[ ${1:-} == --rpm ]]; then
    [[ $# -eq 3 ]] || die 'usage: --rpm PACKAGE SIGNATURE'
    source "$root/lib/install.sh"
    pkg=$2
    work=$tmp/work
    db=$tmp/systemdb
    mkdir "$work" "$db"
    key_url=$(jq -er .signing_keys.rpm "$root/release-sources.json")
    verify_detached_signature "" "$3" "$pkg" "$key_url"
    if rpm_signature_ok "$pkg" --dbpath "$db"; then die 'expected missing embedded RPM key'; fi
    stage_rpm_signer "$pkg" "$verified_ring"
    if rpm_signature_ok "$pkg" --dbpath "$db"; then die 'staging imported a system key'; fi
    rpmkeys --dbpath "$db" --import "$work/rpm-key.asc"
    rpm_signature_ok "$pkg" --dbpath "$db"
    echo 'Passed published detached and embedded signatures in an initially empty RPM database'
    exit 0
fi
key_url=$(jq -er .signing_keys.release "$root/release-sources.json")
for key in Old New Unrelated; do
    gpg --batch --pinentry-mode loopback --passphrase '' --quick-gen-key "$key <test-$key@example.invalid>" ed25519 sign 0
    gpg --export "test-$key@example.invalid" > "$tmp/$key.gpg"
done
printf 'package bytes' > "$tmp/package"
sign() { gpg --batch --yes --local-user "test-$1@example.invalid" --output "$tmp/package.sig" --detach-sign "$tmp/package"; }
curl() {
    local out='' url=''
    while (($#)); do case $1 in -o) out=$2; shift 2;; --) url=$2; break;; *) shift;; esac; done
    [[ $url == "$key_url" && -s $tmp/online ]] || return 1
    cp "$tmp/online" "$out"; echo fetch >> "$tmp/requests"; printf 200
}
verify() { verify_detached_signature "${1:-}" "$tmp/package.sig" "$tmp/package" "$key_url"; }
reject_signature() {
    local expected=$1; shift
    if ("$@") > "$tmp/refusal" 2>&1; then die "expected refusal: $expected"; fi
    grep -Fxq "$expected" "$tmp/refusal" || { cat "$tmp/refusal" >&2; exit 1; }
}
sign Old; verify "$tmp/Old.gpg"
[[ ! -e $tmp/requests ]]
cp "$tmp/Old.gpg" "$tmp/online"; verify
cp "$tmp/New.gpg" "$tmp/online"; sign New
verify
rm "$tmp/online"; verify
[[ $(wc -l < "$tmp/requests") -eq 2 ]]
reject_signature 'release signature not verified by configured keyring' verify "$tmp/Old.gpg"
reject_signature 'trusted release keyring required' verify "$tmp/absent.gpg"
[[ $(wc -l < "$tmp/requests") -eq 2 ]]
cat "$tmp/Old.gpg" "$tmp/New.gpg" > "$tmp/rotated.gpg"
verify "$tmp/rotated.gpg"
if (state="$tmp/offline-state"; verify); then die "accepted new signer without a trusted key"; fi
cp "$tmp/New.gpg" "$tmp/online"
sign Unrelated
if (verify); then die "accepted unrelated signer"; fi
sign New; printf tampered >> "$tmp/package"
before=$(wc -l < "$tmp/requests")
if (verify); then die "accepted bad signature"; fi
[[ $(wc -l < "$tmp/requests") == "$before" ]]
sign New
fingerprint=$(gpg --with-colons --list-keys 'test-New@example.invalid' | awk -F: '$1=="fpr"{print $10; exit}')
sed -n '/^:-----BEGIN PGP PUBLIC KEY BLOCK-----/,$p' "$GNUPGHOME/openpgp-revocs.d/$fingerprint.rev" | sed '1s/^://' | gpg --batch --import
gpg --export "$fingerprint" > "$tmp/revoked.gpg"
if (state="$tmp/revoked-state"; verify_detached_signature "$tmp/revoked.gpg" "$tmp/package.sig" "$tmp/package" "") > "$tmp/revoked-result" 2>&1; then
    die 'accepted a revoked signer'
fi
grep -Fxq 'expired or invalid signing key' "$tmp/revoked-result"
echo 'Passed existing signer, rotation, offline retry, unrelated signer, tampered package and revoked signer'

if [[ ${1:-} == --embedded ]]; then
    source "$root/lib/install.sh"
    # An empty package has a real RPM signature and no external dependencies.
    cat > "$tmp/fixture.spec" <<'SPEC'
Name: nodeup-key-test
Version: 1
Release: 1
Summary: Disposable signing fixture
License: MIT
BuildArch: noarch
%description
RPM signing fixture.
%files
SPEC
    rpmbuild -bb --define "_topdir $tmp/build" "$tmp/fixture.spec"
    pkg="$tmp/build/RPMS/noarch/nodeup-key-test-1-1.noarch.rpm"
    gpg --batch --pinentry-mode loopback --passphrase '' --quick-gen-key 'Package <rpm@example.invalid>' rsa2048 sign 0
    gpg --export rpm@example.invalid > "$tmp/package.gpg"
    rpmsign --define "__gpg $(command -v gpg)" --define '_gpg_name rpm@example.invalid' --addsign "$pkg"
    work=$tmp/work; systemdb=$tmp/systemdb
    mkdir "$work" "$systemdb"
    rpmkeys() {
        if [[ $1 == --dbpath ]]; then command rpmkeys "$@"
        else command rpmkeys --dbpath "$systemdb" "$@"; fi
    }
    rpm() { command rpm --dbpath "$systemdb" "$@"; }
    ring=$tmp/package.gpg; check_rpm_transaction "$pkg"
    [[ -s $work/rpm-key.asc ]]
    rpmkeys --import "$work/rpm-key.asc"
    check_rpm_transaction "$pkg"
    [[ ! -e $work/rpm-key.asc ]]
    ring=$tmp/Old.gpg
    reject_signature 'RPM signature not verified by configured keyring' check_rpm_transaction "$pkg"
    ring=''; check_rpm_transaction "$pkg"
    echo 'Passed embedded RPM pin with empty and pretrusted system databases, wrong pin refusal and default system trust'
    # The pinned path tries and imports only the algorand_keys.rpm key of the pinned ring: an RPM signed by the
    # other pinned key (Algorand's deb/tar release key) is refused, and that key never reaches the system database.
    gpg --batch --pinentry-mode loopback --passphrase '' --quick-gen-key 'Release <release@example.invalid>' rsa2048 sign 0
    rpm_fpr=$(gpg --with-colons --list-keys rpm@example.invalid | awk -F: '$1=="fpr"{print $10; exit}')
    gpg --export release@example.invalid rpm@example.invalid > "$tmp/pinned.gpg"
    jq --arg f "$rpm_fpr" '.algorand_keys.rpm=[$f]' "$root/release-sources.json" > "$tmp/pinned-policy.json"
    cp "$pkg" "$tmp/release-signed.rpm"
    rpmsign --define "__gpg $(command -v gpg)" --define '_gpg_name release@example.invalid' --resign "$tmp/release-signed.rpm"
    rm -rf "$systemdb"; mkdir "$systemdb"; rm -f "$work/rpm-key.asc"
    (
        policy=$tmp/pinned-policy.json; pinned_ring=$tmp/pinned.gpg; ring=''
        reject_signature 'RPM signature not verified by the pinned Algorand keys' check_rpm_transaction "$tmp/release-signed.rpm"
        [[ ! -e $work/rpm-key.asc ]] || die 'staged the release key for the RPM database'
        check_rpm_transaction "$pkg"
        [[ $(gpg --show-keys --with-colons "$work/rpm-key.asc" | awk -F: '$1=="fpr"{print $10}' | head -1) == "$rpm_fpr" ]] || die 'staged another key than the pinned RPM key'
    )
    echo 'Passed pinned RPM path: only the algorand_keys.rpm key is tried and staged for import'
fi
