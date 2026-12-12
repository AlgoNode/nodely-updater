#!/bin/bash
# Verify a locally loaded image with synthetic mounts and no network or signer.
set -euo pipefail
image=${1:?usage: bash tests/autoattest-image.sh IMAGE}
mounts=()
for path in /algod /keys /state /files; do
    mounts+=(--tmpfs "$path:rw,noexec,nosuid,nodev,size=8m,uid=10001,gid=10001,mode=0700")
done
docker run --rm -i --pull never --network none --read-only --cap-drop ALL \
    --security-opt no-new-privileges:true "${mounts[@]}" --entrypoint /bin/bash "$image" -se <<'CHECK'
set -eu
[[ $(id -u) == 10001 ]]
umask 077
printf 'algod.invalid:4001' > /algod/algod.net
printf 'placeholder' > /algod/algod.token
printf '%032d' 1 > /keys/attester.key
printf '%032d' 2 > /keys/keeper.key
printf 'Authorization: Bearer placeholder\n' > /keys/github.header
printf 'placeholderid' > /keys/r2.id
printf 'placeholdersecret' > /keys/r2.secret
export AUTOATTEST_APP_ID=123 AUTOATTEST_ALGOD_DIR=/algod AUTOATTEST_KEYFILE=/keys/attester.key
export AUTOATTEST_GITHUB_HEADER_FILE=/keys/github.header AUTOATTEST_MIRROR_URL=https://mirror.invalid/m
export AUTOATTEST_PUBLISH_CMD=/opt/nodeup/autoattest/publish-s3.sh
export PUBLISH_S3_ENDPOINT=https://s3.invalid PUBLISH_S3_BUCKET=manifests PUBLISH_S3_PREFIX=m/
export PUBLISH_S3_ACCESS_KEY_ID_FILE=/keys/r2.id PUBLISH_S3_SECRET_ACCESS_KEY_FILE=/keys/r2.secret
service=/opt/nodeup/autoattest/autoattest.sh
"$service" check
AUTOATTEST_VOTE=1 AUTOATTEST_KEEPER_KEYFILE=/keys/keeper.key "$service" check
[[ -z $(ls -A /state) && -z $(ls -A /files) ]]
CHECK
