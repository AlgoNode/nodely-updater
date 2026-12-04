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
verify() { verify_detached_signature "$tmp/Old.gpg" "$tmp/package.sig" "$tmp/package" "$key_url"; }
sign Old; verify
[[ ! -e $tmp/requests ]]
cp "$tmp/New.gpg" "$tmp/online"
sign New
verify
(
    state="$tmp/cold-state"
    verify_detached_signature "$tmp/absent.gpg" "$tmp/package.sig" "$tmp/package" "$key_url"
)
rm "$tmp/online"; verify
[[ $(wc -l < "$tmp/requests") -eq 2 ]]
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
