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
pwsh -NoLogo -NoProfile -File "$root/tests/archive-signatures.ps1" "$tmp"
echo 'PASS archive and FUNC trust settings, signature verification, origin and digest refusals'
