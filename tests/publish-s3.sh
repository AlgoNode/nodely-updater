#!/bin/bash
# Offline checks of autoattest/publish-s3.sh with a stubbed curl.
set -Eeuo pipefail
export LC_ALL=C
root=$(cd "$(dirname "$0")/.." && pwd)
script=$root/autoattest/publish-s3.sh
die() { echo "FAIL $*" >&2; exit 1; }
trap 'echo "publish-s3 test failed at line $LINENO" >&2' ERR
tmp=$(mktemp -d); trap 'rm -rf -- "$tmp"' EXIT

# Stub: logs its arguments and its standard input (the curl config), answers a PUT with STUB_PUT and a read with
# STUB_GET, and serves STUB_BODY as the existing object.
curl() {
    local out='' upload=''
    printf '%s\n' "$*" >> "$STUB_DIR/args"; cat >> "$STUB_DIR/stdin"
    while (($#)); do case $1 in -o) out=$2; shift 2;; -T) upload=$2; shift 2;; *) shift;; esac; done
    if [[ -n $upload ]]; then cp -- "$upload" "$STUB_DIR/uploaded"; printf '%s' "${STUB_PUT:-200}"; return "${STUB_PUT_RC:-0}"; fi
    if [[ -n $out && -n ${STUB_BODY:-} ]]; then cp -- "$STUB_BODY" "$out"; fi
    printf '%s' "${STUB_GET:-200}"
}
export -f curl
export STUB_DIR=$tmp
printf '{"schema":1,"artifacts":{}}\n' > "$tmp/manifest"
digest=$(openssl dgst -sha256 -r "$tmp/manifest" | cut -c1-64)
export PUBLISH_S3_ENDPOINT=https://account.r2.example.invalid PUBLISH_S3_BUCKET=manifests \
    PUBLISH_S3_ACCESS_KEY_ID=keyid0123 PUBLISH_S3_SECRET_ACCESS_KEY=secret4567
run() { rm -f "$tmp/args" "$tmp/stdin" "$tmp/uploaded"; "$@" > "$tmp/out" 2>&1; }
refuse() { local reason=$1; shift; if run "$@"; then die "expected a refusal: $reason"; fi; grep -Fq -- "$reason" "$tmp/out" || { cat "$tmp/out" >&2; die "missing refusal: $reason"; }; }

run "$script" "$tmp/manifest"
grep -Fq "stored $digest.json" "$tmp/out" || die "no stored line"
cmp -s "$tmp/manifest" "$tmp/uploaded" || die "uploaded other bytes"
grep -Fq -- "https://account.r2.example.invalid/manifests/$digest.json" "$tmp/args" || die "wrong object URL"
grep -Fq -- 'If-None-Match: *' "$tmp/args" || die "the upload may overwrite"
grep -Fq -- '--aws-sigv4 aws:amz:auto:s3' "$tmp/args" || die "request is not signed"
grep -Fq 'user = "keyid0123:secret4567"' "$tmp/stdin" || die "credentials did not reach curl's config"
if grep -Eq 'keyid0123|secret4567' "$tmp/args" "$tmp/out"; then die "credentials on a command line or in the output"; fi
echo "PASS a new manifest is uploaded once as <sha256>.json, signed, with the credentials on standard input only"

printf 'fileid\n' > "$tmp/id"; printf 'filesecret\n' > "$tmp/secret"
chmod 400 "$tmp/id" "$tmp/secret"
mounted=(env -u PUBLISH_S3_ACCESS_KEY_ID -u PUBLISH_S3_SECRET_ACCESS_KEY
    PUBLISH_S3_ACCESS_KEY_ID_FILE="$tmp/id" PUBLISH_S3_SECRET_ACCESS_KEY_FILE="$tmp/secret")
run "${mounted[@]}" "$script" --check
[[ ! -e $tmp/args && ! -s $tmp/out ]] || die 'configuration check reached curl or printed credentials'
run "${mounted[@]}" "$script" "$tmp/manifest"
grep -Fq 'user = "fileid:filesecret"' "$tmp/stdin" || die 'file credentials missing'
if grep -Eq 'fileid|filesecret' "$tmp/args" "$tmp/out"; then die 'file credentials leaked'; fi
PUBLISH_S3_SECRET_ACCESS_KEY_FILE="$tmp/secret" refuse 'set only one' "$script" --check
chmod 644 "$tmp/secret"
refuse 'needs a private file' "${mounted[@]}" "$script" --check
[[ ! -e $tmp/args ]] || die 'invalid configuration reached curl'
echo 'PASS mounted credentials, offline validation and permissions'

printf '{"manifest":"%s"}\n' "$digest" > "$tmp/$digest.report.json"
PUBLISH_S3_PREFIX=m/ run "$script" "$tmp/$digest.report.json"
grep -Fq -- "/manifests/m/$digest.report.json" "$tmp/args" || die "report key not bound to manifest"
cmp -s "$tmp/$digest.report.json" "$tmp/uploaded" || die "report changed"
echo "PASS the vote report uses the manifest digest and report suffix"

PUBLISH_S3_PREFIX=m/ run "$script" "$tmp/manifest"
grep -Fq -- "/manifests/m/$digest.json" "$tmp/args" || die "prefix not used"
STUB_PUT=412 STUB_BODY=$tmp/manifest run "$script" "$tmp/manifest"
grep -Fq "$digest.json is already stored" "$tmp/out" || die "an identical existing object was not accepted"
printf '{"schema":1,"artifacts":{"x":1}}\n' > "$tmp/other"
STUB_PUT=412 STUB_BODY=$tmp/other refuse 'exists with other bytes' "$script" "$tmp/manifest"
STUB_PUT=412 STUB_GET=403 refuse 'cannot read the existing object (HTTP 403)' "$script" "$tmp/manifest"
echo "PASS an existing object is accepted only with the same bytes; the prefix is used"

STUB_PUT=403 refuse 'upload refused (HTTP 403)' "$script" "$tmp/manifest"
STUB_PUT=000 STUB_PUT_RC=7 refuse 'upload failed' "$script" "$tmp/manifest"
refuse 'usage: publish-s3.sh MANIFEST' "$script"
refuse 'usage: publish-s3.sh MANIFEST' "$script" "$tmp/missing"
refuse 'missing configuration: PUBLISH_S3_BUCKET PUBLISH_S3_SECRET_ACCESS_KEY' env -u PUBLISH_S3_BUCKET -u PUBLISH_S3_SECRET_ACCESS_KEY "$script" "$tmp/manifest"
PUBLISH_S3_ENDPOINT=http://account.r2.example.invalid refuse 'PUBLISH_S3_ENDPOINT must be https://host' "$script" "$tmp/manifest"
PUBLISH_S3_ENDPOINT=https://account.example.invalid/path refuse 'PUBLISH_S3_ENDPOINT must be https://host' "$script" "$tmp/manifest"
PUBLISH_S3_BUCKET='../x' refuse 'invalid PUBLISH_S3_BUCKET' "$script" "$tmp/manifest"
PUBLISH_S3_PREFIX='../' refuse 'PUBLISH_S3_PREFIX must be empty or end with /' "$script" "$tmp/manifest"
PUBLISH_S3_SECRET_ACCESS_KEY=$'a"\nurl = "https://example.invalid' refuse 'invalid credentials' "$script" "$tmp/manifest"
head -c 1048577 /dev/zero > "$tmp/big"
refuse 'manifest is larger than 1 MiB' "$script" "$tmp/big"
[[ ! -e $tmp/args ]] || die "a refused call reached curl"
echo "PASS refusals: HTTP errors, missing or invalid configuration, config injection, oversized file"
# The image must carry every file its Dockerfile copies: the ignore file lists them one by one.
while read -r src; do
    grep -Fxq -- "!$src" "$root/autoattest/Dockerfile.dockerignore" || die "$src is copied by the Dockerfile but ignored by Dockerfile.dockerignore"
done < <(sed -n 's/^COPY \([^-].*\) [^ ]*$/\1/p' "$root/autoattest/Dockerfile" | tr ' ' '\n')
grep -Fq 'autoattest/publish-s3.sh' "$root/autoattest/Dockerfile" || die "the image does not carry publish-s3.sh"
echo "PASS the image carries publish-s3.sh and every other copied file"
echo "publish-s3 checks passed"
