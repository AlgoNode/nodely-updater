#!/bin/bash
# Publish a manifest as <sha256>.json or its vote report as <manifest>.report.json.
# Use as AUTOATTEST_PUBLISH_CMD. An object is written once and never overwritten: an existing object must
# already hold the same bytes. The credentials reach curl on its standard input, never on a command line.
#   PUBLISH_S3_ENDPOINT           https://<account-id>.r2.cloudflarestorage.com
#   PUBLISH_S3_BUCKET             bucket name
#   PUBLISH_S3_ACCESS_KEY_ID      for R2: the id of an API token limited to this bucket
#   PUBLISH_S3_SECRET_ACCESS_KEY  for R2: the SHA-256 (hex) of that token's value
#   PUBLISH_S3_PREFIX             optional key prefix, for example "m/"
#   Add _FILE to either credential name to read it from a private file.
set -euo pipefail
export LC_ALL=C
die() { echo "publish-s3: $*" >&2; exit 1; }
[[ $# == 1 && ( $1 == --check || ( -f $1 && -r $1 ) ) ]] || die "usage: publish-s3.sh MANIFEST or --check"
# Keep mounted credentials out of the environment passed to child processes.
credential() {
    local name=$1 source_name=${1}_FILE file
    file=${!source_name:-}
    if [[ -z $file ]]; then printf '%s' "${!name:-}"; return; fi
    [[ -z ${!name:-} ]] || die "set only one of $name and $source_name"
    [[ $file == /* && -f $file && -r $file && $(stat -Lc %a "$file") =~ ^[46]00$ ]] ||
        die "$source_name needs a private file with mode 0400 or 0600"
    cat -- "$file"
}
access_id=$(credential PUBLISH_S3_ACCESS_KEY_ID)
secret=$(credential PUBLISH_S3_SECRET_ACCESS_KEY)
unset PUBLISH_S3_ACCESS_KEY_ID PUBLISH_S3_SECRET_ACCESS_KEY
missing=()
for name in PUBLISH_S3_ENDPOINT PUBLISH_S3_BUCKET; do
    [[ -n ${!name:-} ]] || missing+=("$name")
done
[[ -n $access_id ]] || missing+=(PUBLISH_S3_ACCESS_KEY_ID)
[[ -n $secret ]] || missing+=(PUBLISH_S3_SECRET_ACCESS_KEY)
((${#missing[@]} == 0)) || die "missing configuration: ${missing[*]}"
endpoint=${PUBLISH_S3_ENDPOINT%/} prefix=${PUBLISH_S3_PREFIX:-}
[[ $endpoint =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?$ ]] || die "PUBLISH_S3_ENDPOINT must be https://host"
[[ $PUBLISH_S3_BUCKET =~ ^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$ ]] || die "invalid PUBLISH_S3_BUCKET"
[[ $prefix =~ ^([A-Za-z0-9][A-Za-z0-9._-]*/)*$ ]] || die "PUBLISH_S3_PREFIX must be empty or end with /"
[[ $access_id =~ ^[A-Za-z0-9]+$ && $secret =~ ^[A-Za-z0-9/+=]+$ ]] || die "invalid credentials"
if [[ $1 == --check ]]; then exit 0; fi
(($(wc -c < "$1") <= 1048576)) || die "manifest is larger than 1 MiB"
digest=$(openssl dgst -sha256 -r "$1" | cut -c1-64)
[[ $digest =~ ^[0-9a-f]{64}$ ]] || die "cannot hash the manifest"
if [[ ${1##*/} =~ ^([0-9a-f]{64})\.report\.json$ ]]; then
    manifest=${BASH_REMATCH[1]}
    jq -e --arg manifest "$manifest" '.manifest==$manifest' "$1" >/dev/null || die "report manifest mismatch"
    digest=$manifest.report
fi
url=$endpoint/$PUBLISH_S3_BUCKET/$prefix$digest.json
tmp=$(mktemp -d); trap 'rm -rf -- "$tmp"' EXIT
s3() {
    curl -q --globoff --proto '=https' -sS --connect-timeout 12 --max-time 120 --max-filesize 1048576 \
        --aws-sigv4 aws:amz:auto:s3 -K - -w '%{http_code}' "$@" <<< "user = \"$access_id:$secret\""
}
code=$(s3 -o /dev/null -H 'If-None-Match: *' -H 'Content-Type: application/json' -T "$1" -- "$url") || die "upload failed"
case $code in
    200) echo "publish-s3: stored $prefix$digest.json";;
    412)
        code=$(s3 -o "$tmp/existing" -- "$url") || die "cannot read the existing object"
        [[ $code == 200 ]] || die "cannot read the existing object (HTTP $code)"
        cmp -s "$1" "$tmp/existing" || die "an object named $prefix$digest.json exists with other bytes"
        echo "publish-s3: $prefix$digest.json is already stored";;
    *) die "upload refused (HTTP $code)";;
esac
