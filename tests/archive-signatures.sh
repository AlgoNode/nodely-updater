#!/bin/bash
# Exercise optional archive verification using cached upstream records and real GPG keys.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/lib/sources.sh"
source "$root/lib/install.sh"
die() { echo "$*" >&2; exit 1; }
hex64() { [[ $1 =~ ^[a-f0-9]{64}$ ]]; }
hash_file() { openssl dgst -sha256 -r "$1" | cut -d' ' -f1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
state=$tmp; cache=$tmp/cache; config=$tmp/config
export GNUPGHOME=$tmp/keys
mkdir -m 700 "$GNUPGHOME" "$cache" "$tmp/official-records-v1" "$tmp/bin"
ln -s "$(command -v gpgv)" "$tmp/bin/gpgv.exe"
export PATH=$tmp/bin:$PATH
for k in signer other; do
    gpg --quiet --batch --pinentry-mode loopback --passphrase '' --quick-gen-key "$k <qa-$k@example.invalid>" ed25519 sign 0
    gpg --export "qa-$k@example.invalid" > "$tmp/$k.gpg"
done
printf 'archive test bytes' > "$tmp/payload"
gpg --batch --detach-sign "$tmp/payload"
digest=$(hash_file "$tmp/payload"); sig=$(hash_file "$tmp/payload.sig")
artifact=$cache/$digest; cp "$tmp/payload" "$artifact"; cp "$tmp/payload.sig" "$cache/$sig"
policy=$root/release-sources.json
source_paths windows-amd64-func 5.1.1
jq -n --slurpfile rules "$tmp/paths" --arg d "$digest" --arg s "$sig" \
    '{urls:$rules[0].assets,sha256:$d,signature:{urls:$rules[0].signatures,sha256:$s}}' > "$tmp/signed"
jq 'del(.signature)' "$tmp/signed" > "$tmp/unsigned"
record=$(jq -er '.id+"-"+.tag+".json"' "$tmp/paths")
jq --slurpfile rules "$tmp/paths" '{tag_name:$rules[0].tag,draft:false,prerelease:false,assets:[
    (.,.signature)|{state:"uploaded",browser_download_url:.urls[0],digest:("sha256:"+.sha256)}]}' "$tmp/signed" > "$tmp/official-records-v1/$record"
adapter=archive
verify() (
    set -e
    official_record || exit 1
    fetch "$digest" "$(jq -c .urls "$tmp/item")" 536870912 asset || exit 1
    verify_release_signature
)
refuse() { if (verify) > "$tmp/refusal" 2>&1; then die 'expected archive verification to fail'; fi; grep -Fq "$1" "$tmp/refusal" || die "unexpected refusal for $1"; }
for enforce in true false; do
    jq -n --argjson e "$enforce" '{require_signature:$e}' > "$config"
    for manifest in signed unsigned; do
        cp "$tmp/$manifest" "$tmp/item"
        for trust in none signer other; do
            ring=$tmp/$trust.gpg; [[ $trust != none ]] || ring=''
            if [[ $trust == none && $enforce == false || $manifest == signed && $trust == signer ]]; then verify
            elif [[ $manifest == unsigned ]]; then refuse 'release signature required'
            elif [[ $trust == other ]]; then refuse 'not verified by configured keyring'
            else refuse 'missing trusted release signing key'; fi
        done
    done
done
ring=''; echo '{}' > "$config"
jq '.signature.urls=["https://wrong.invalid/file.sig"]' "$tmp/signed" > "$tmp/item"; refuse 'outside the local release whitelist'
jq '.sha256=("0"*64)' "$tmp/signed" > "$tmp/item"; refuse 'official repository release record'

# (7.7) B087 binary-only releases: Algorand's signature under the pinned keys (lib/algorand-keys.gpg and the
# algorand_keys fingerprints), never a fetched key or the profile's keyring.
fingerprint() { gpg --with-colons --fingerprint "qa-$1@example.invalid" | awk -F: '$1=="fpr" {print $10; exit}'; }
signer_fpr=$(fingerprint signer); other_fpr=$(fingerprint other)
# pinned_tree <ring files> <pinned fingerprint>: a NodeUp tree whose pinned keyring and whitelist name these keys.
pinned_tree() {
    rm -rf "$tmp/pinned"; mkdir -p "$tmp/pinned/lib"
    # shellcheck disable=SC2086
    cat $1 > "$tmp/pinned/lib/algorand-keys.gpg"
    jq --arg f "$2" '.algorand_keys.release=[$f]' "$root/release-sources.json" > "$tmp/pinned/release-sources.json"
}
pinned() (
    set -e
    # The profile's keyring and require_signature stay as the caller set them: the pinned check must not use them.
    root=$tmp/pinned; policy=$root/release-sources.json; pinned_reason='binary-only release'
    # A key is never fetched: any vendor key download fails the case.
    fetch_vendor_key() { echo 'fetched a vendor key' >&2; exit 1; }
    curl() { echo "network request: $*" >&2; exit 1; }
    official_record || exit 1
    fetch "$digest" "$(jq -c .urls "$tmp/item")" 536870912 asset || exit 1
    verify_release_signature
)
pinned_refuse() { if (pinned) > "$tmp/refusal" 2>&1; then die "accepted: $1"; fi; grep -Fq "$1" "$tmp/refusal" || die "refusal for '$1': $(cat "$tmp/refusal")"; }
ring=$tmp/other.gpg; echo '{"require_signature":true}' > "$config"
cp "$tmp/signed" "$tmp/item"
pinned_tree "$tmp/signer.gpg" "$signer_fpr"; pinned > "$tmp/accepted" 2>&1 || die "pinned key refused: $(cat "$tmp/accepted")"
# The profile's keyring (other) was not consulted: the pinned ring alone verified the signature.
pinned_tree "$tmp/signer.gpg $tmp/other.gpg" "$other_fpr"; pinned_refuse 'binary-only release: signature not verified by the pinned Algorand keys'
pinned_tree "$tmp/other.gpg" "$other_fpr"; : > "$tmp/pinned-status"; pinned_refuse 'binary-only release: signature not verified by the pinned Algorand keys'
grep -Fq 'NO_PUBKEY' "$tmp/pinned-status" || die 'expected an unknown signer (NO_PUBKEY)'
# pinned_sig <signature file>: the signed entry with this detached signature.
# The release record lists it too, so the case reaches the signature check.
record_of() {
    jq --slurpfile rules "$tmp/paths" '{tag_name:$rules[0].tag,draft:false,prerelease:false,assets:[
        (.,.signature)|{state:"uploaded",browser_download_url:.urls[0],digest:("sha256:"+.sha256)}]}' "$1" > "$tmp/official-records-v1/$record"
}
pinned_sig() {
    local h; h=$(hash_file "$1"); cp "$1" "$cache/$h"
    jq --arg s "$h" '.signature.sha256=$s' "$tmp/signed" > "$tmp/item"; record_of "$tmp/item"
}
# An attacker's signature that the profile keyring (other, require_signature) would accept is refused.
gpg --batch --yes -u qa-other@example.invalid --output "$tmp/attacker.sig" --detach-sign "$tmp/payload"
pinned_tree "$tmp/signer.gpg" "$signer_fpr"; pinned_sig "$tmp/attacker.sig"
pinned_refuse 'binary-only release: signature not verified by the pinned Algorand keys'
# Exactly one valid signature by a pinned key: the pinned key and another key of the pinned ring, or the pinned
# signature twice, are refused.
gpg --batch --yes -u qa-signer@example.invalid -u qa-other@example.invalid --output "$tmp/both.sig" --detach-sign "$tmp/payload"
pinned_tree "$tmp/signer.gpg $tmp/other.gpg" "$signer_fpr"; pinned_sig "$tmp/both.sig"
pinned_refuse 'binary-only release: signature not verified by the pinned Algorand keys'
grep -c VALIDSIG "$tmp/pinned-status" | grep -qx 2 || die 'expected two valid signatures'
cat "$tmp/payload.sig" "$tmp/payload.sig" > "$tmp/twice.sig"
pinned_tree "$tmp/signer.gpg" "$signer_fpr"; pinned_sig "$tmp/twice.sig"
pinned_refuse 'binary-only release: signature not verified by the pinned Algorand keys'
# A pinned signature over other bytes (BADSIG).
printf 'other bytes' > "$tmp/other-payload"
gpg --batch --yes -u qa-signer@example.invalid --output "$tmp/bad.sig" --detach-sign "$tmp/other-payload"
pinned_sig "$tmp/bad.sig"; pinned_refuse 'binary-only release: signature not verified by the pinned Algorand keys'
grep -q 'BADSIG' "$tmp/pinned-status" || die 'expected BADSIG'
# An expired pinned key, an expired signing subkey of a pinned primary, and a revoked pinned key; the signatures
# were made while the keys were valid (gpg's faked clock in 2020).
past=(--faked-system-time '20200101T000000!')
gpg --quiet --batch --pinentry-mode loopback --passphrase '' "${past[@]}" --quick-gen-key 'expired <qa-expired@example.invalid>' ed25519 sign 1d
gpg --quiet --batch --pinentry-mode loopback --passphrase '' "${past[@]}" --quick-gen-key 'subkey <qa-subkey@example.invalid>' ed25519 cert 0
gpg --quiet --batch --pinentry-mode loopback --passphrase '' "${past[@]}" --quick-add-key "$(fingerprint subkey)" ed25519 sign 1d
gpg --quiet --batch --pinentry-mode loopback --passphrase '' --quick-gen-key 'revoked <qa-revoked@example.invalid>' ed25519 sign 0
for k in expired subkey revoked; do
    gpg --batch --yes "${past[@]}" -u "qa-$k@example.invalid" --output "$tmp/$k.sig" --detach-sign "$tmp/payload" 2>/dev/null ||
        gpg --batch --yes -u "qa-$k@example.invalid" --output "$tmp/$k.sig" --detach-sign "$tmp/payload"
done
revoked_fpr=$(fingerprint revoked)
sed 's/^:-----/-----/' "$GNUPGHOME/openpgp-revocs.d/$revoked_fpr.rev" | gpg --quiet --batch --import
for k in expired subkey revoked; do
    gpg --export "qa-$k@example.invalid" > "$tmp/$k.gpg"
    pinned_tree "$tmp/$k.gpg" "$(fingerprint "$k")"; pinned_sig "$tmp/$k.sig"
    pinned_refuse 'binary-only release: signature not verified by the pinned Algorand keys'
    grep -Eq 'EXPKEYSIG|REVKEYSIG' "$tmp/pinned-status" || die "expected an expired or revoked key for $k: $(cat "$tmp/pinned-status")"
done
pinned_tree "$tmp/signer.gpg" "$signer_fpr"; record_of "$tmp/signed"
cp "$tmp/unsigned" "$tmp/item"; pinned_refuse 'binary-only release needs an Algorand signature'
cp "$tmp/signed" "$tmp/item"
rm "$tmp/pinned/lib/algorand-keys.gpg"; pinned_refuse 'binary-only release needs gpgv and the pinned Algorand keyring (the pinned Algorand keyring is missing)'
pinned_tree "$tmp/signer.gpg" "$signer_fpr"
farm=$tmp/no-gpgv; mkdir "$farm"
for dir in /usr/local/bin /usr/bin /bin; do
    for tool in "$dir"/*; do
        name=${tool##*/}; [[ $name != gpgv* && -x $tool && ! -e $farm/$name ]] || continue
        ln -s "$tool" "$farm/$name"
    done
done
(PATH=$farm; pinned_refuse 'binary-only release needs gpgv and the pinned Algorand keyring (gpgv is missing')
# A root job (macOS FUNC) uses only a root-owned gpgv: a copy owned by another user (Homebrew's) is refused before
# it runs; the root-owned system gpgv, also through a symlink, verifies.
mkdir "$tmp/user-gpgv"; cp "$(type -P gpgv)" "$tmp/user-gpgv/gpgv"
system=$(readlink -f "$(type -P -a gpgv | grep -v "^$tmp" | head -1)")
(
    # shellcheck disable=SC2329 # Called by pinned_verifier and pinned_verification_problem.
    privileged() { return 0; }
    PATH=$tmp/user-gpgv:$farm; pinned_refuse 'binary-only release needs gpgv and the pinned Algorand keyring (gpgv is not root-owned'
    if (pinned_verifier) > "$tmp/refusal" 2>&1; then die 'a root job accepted a gpgv it does not own'; fi
    # A profile keyring (require_signature or --keyring) keeps the rule it had before release tiers: any gpgv.
    [[ $(signature_verifier) == "$tmp/user-gpgv/gpgv" ]] || die 'a root job refused its gpgv for the profile keyring'
    [[ $(stat -c %u "$system") == 0 ]] || { echo "SKIP root-owned gpgv case: $system is not root-owned" >&2; exit 0; }
    ln -s "$system" "$tmp/user-gpgv/gpgv2"; rm "$tmp/user-gpgv/gpgv"
    PATH=$tmp/user-gpgv:$farm; pinned > "$tmp/accepted" 2>&1 || die "root-owned gpgv refused: $(cat "$tmp/accepted")"
    # The link sits in a directory another user can write: the resolved root-owned gpgv runs, never the link.
    [[ $(pinned_verifier) == "$system" ]] || die "a root job runs the link $(pinned_verifier), not $system"
    echo 'root-owned gpgv accepted for a root job, by its resolved path'
) || die 'root job gpgv ownership'
echo "PASS (7.7) B087 \"requires Algorand's signature with a key pinned in NodeUp\": the pinned key verifies; another key in the pinned ring is refused by fingerprint; an unknown signer (NO_PUBKEY) is refused without fetching a key, even when the profile keyring trusts it; two signatures, a bad signature, an expired key or signing subkey and a revoked key are refused; a missing signature, keyring or gpgv refuses, and a root job refuses a gpgv it does not own for the pinned keys and runs the resolved path of a linked one"
# (7.8) B087 "Files from Algorand's hosts": a binary-only entry with a signature or asset URL outside the whitelist is refused.
jq '.signature.urls=["https://wrong.invalid/file.sig"]' "$tmp/signed" > "$tmp/item"; pinned_refuse 'outside the local release whitelist'
jq '.urls=["https://wrong.invalid/node.tar.gz"]' "$tmp/signed" > "$tmp/item"; pinned_refuse 'outside the local release whitelist'
echo 'PASS (7.8) B087 "Files from Algorand'"'"'s hosts (release host or GitHub)": a binary-only entry with a non-whitelisted signature or asset URL is refused'
# An early release needs the GitHub release record: an entry with only release channel URLs is refused.
(
    source_paths linux-amd64-archive 5.1.1
    jq -n --slurpfile rules "$tmp/paths" --arg d "$digest" '{sha256:$d,urls:[$rules[0].channel+"stable/node_stable_linux-amd64_5.1.1.tar.gz"]}' > "$tmp/item"
    download_file() { echo "channel download: $1" >&2; return 1; }
    if (official_record github) > "$tmp/refusal" 2>&1; then exit 1; fi
    grep -Fxq "early release needs the GitHub release record" "$tmp/refusal" && ! grep -q "channel download" "$tmp/refusal" || { cat "$tmp/refusal" >&2; exit 1; }
) || die 'early release accepted the release channel'
echo 'PASS early releases need the GitHub release record: the release channel shortcut is not used'
# The pinned keyring in this tree verifies Algorand's current official signature (5.1.1, linux amd64 hashes file,
# signed by subkey A2696A69...5791 of 611DE94A...4EA6) and the primary key is the pinned release fingerprint.
fixture=$root/tests/fixtures/algorand-signatures
gpgv --status-fd 1 --keyring "$root/lib/algorand-keys.gpg" "$fixture/hashes_stable_linux_amd64_5.1.1.sig" "$fixture/hashes_stable_linux_amd64_5.1.1" 2>/dev/null > "$tmp/real-status"
[[ $(awk '$2=="VALIDSIG" {print $12}' "$tmp/real-status") == "$(jq -er '.algorand_keys.release[0]' "$root/release-sources.json")" ]] || die 'the pinned keyring does not verify the 5.1.1 signature'
grep -q '^d4b1519ab3e7270591e5c0feccc573c23545b85e31208aa52874c5f3740ea2f5  node_stable_linux-amd64_5.1.1.tar.gz$' "$fixture/hashes_stable_linux_amd64_5.1.1"
primaries=$(gpg --no-default-keyring --keyring "$root/lib/algorand-keys.gpg" --with-colons --list-keys 2>/dev/null |
    awk -F: '$1=="pub" {p=1; next} $1=="fpr" && p {print $10; p=0}' | sort | tr '\n' ' ')
[[ $primaries == "$(jq -r '[.algorand_keys[][]]|sort|join(" ")+" "' "$root/release-sources.json")" ]] || die "pinned keyring and algorand_keys differ: $primaries"
echo 'PASS the pinned keyring holds exactly the algorand_keys primary keys and verifies the official 5.1.1 signature'
pwsh -NoLogo -NoProfile -File "$root/tests/archive-signatures.ps1" "$tmp" "$signer_fpr" "$other_fpr"
echo 'PASS archive and FUNC trust settings, signature verification, origin and digest refusals'
