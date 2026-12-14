#!/bin/bash
# Before signing a release: rebuild its archive locally from the signed tag and check that the GitHub Actions
# release workflow attested exactly this file (same SHA-256), built from the same tagged commit.
# Sign SHA256SUMS only when this prints OK. See docs/RELEASE-ATTESTATION.md.
#   release-attest-check.sh VERSION [OUTPUT_DIR]
# Needs git, gpg, sha256sum (or shasum) and an authenticated gh. Run it from a clean clone of AlgoNode/nodely-updater.
set -euo pipefail
export LC_ALL=C
repo=AlgoNode/nodely-updater
workflow=$repo/.github/workflows/release.yml
fingerprint=B13C12D9898E128C1136B022931AB1B112491E63
die() { echo "release-attest-check: $*" >&2; exit 1; }
[[ $# -ge 1 && $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die 'usage: release-attest-check.sh VERSION [OUTPUT_DIR]'
version=$1 tag=v$1 out=${2:-$PWD}
name=nodely-updater-$version.tar.gz
for tool in git gpg gh jq; do command -v "$tool" > /dev/null || die "$tool is required"; done
sha() { if command -v sha256sum > /dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
mkdir -p "$out"; out=$(cd "$out" && pwd)
cd "$(dirname -- "$0")"

# 1. The tag is annotated and signed by the release key.
[[ $(git cat-file -t "$tag" 2> /dev/null) == tag ]] || die "$tag is not an annotated tag here (git fetch --tags)"
status=$(git verify-tag --raw "$tag" 2>&1) || die "$tag has no good signature"
grep -Eq "^\[GNUPG:\] VALIDSIG ($fingerprint .*|.* $fingerprint)$" <<< "$status" || die "$tag is not signed by $fingerprint"
commit=$(git rev-parse "$tag^{commit}")

# 2. The local build, with the exact command of the release procedure.
[[ ! -e $out/$name ]] || die "$out/$name exists; use an empty directory"
git -c core.autocrlf=false -c tar.umask=0002 archive --prefix="nodely-updater-$version/" --format=tar.gz -o "$out/$name" "$tag"
digest=$(sha "$out/$name")

# 3. CI attested this exact digest: its release workflow, on the tag ref, from the tagged commit, on a hosted runner.
# gh looks the attestation up by the file's digest, so a match proves both sides built the same bytes.
json=$(gh attestation verify "$out/$name" --repo "$repo" --signer-workflow "$workflow" \
    --source-ref "refs/tags/$tag" --source-digest "$commit" --deny-self-hosted-runners --format json) ||
    die "no valid CI attestation for $name with sha256 $digest; do not sign"
subjects=$(jq -r '.[].verificationResult.statement.subject[] | "\(.name) \(.digest.sha256)"' <<< "$json")
grep -Fxq "$name $digest" <<< "$subjects" || die "attested subjects do not include $name $digest; do not sign"

(cd "$out" && printf '%s  %s\n' "$digest" "$name" > SHA256SUMS)
echo "OK $tag ($commit): local $name sha256 $digest equals the CI-attested digest"
echo "Next: gpg --local-user $fingerprint --armor --detach-sign $out/SHA256SUMS"
