#!/bin/bash
set -euo pipefail
export LC_ALL=C
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/lib/sources.sh"
die() { echo "$*" >&2; exit 1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
policy=$root/release-sources.json
state=$tmp/state
source_paths linux-amd64-deb 5.1.1
url=$(jq -er '.assets[0]' "$tmp/paths"); cdn=$(jq -er '.cdn[0]' "$tmp/paths")
sum=229e86c02dd3a91999b0b836f3ee6bd05cc8d97cd29e8b2e971e75746ed01650
sig=bbe601506a27ca51e56f4b2c51a2c5f212b717ff30bd30da611b3414dbbd3876
jq -n --arg url "$url" --arg s "$sum" --arg sig "$sig" \
    '{urls:[$url],sha256:$s,signature:{sha256:$sig,urls:[$url+".sig"]}}' > "$tmp/item"
check_source_urls "$tmp/item"
refuse() {
    local reason=$1; shift
    if ( "$@" ) > "$tmp/refusal" 2>&1; then die "expected a refusal for $1"; fi
    grep -Fq "$reason" "$tmp/refusal" || { cat "$tmp/refusal" >&2; die "missing refusal: $reason"; }
}
for bad in "https://example.invalid/node" "${url/algorand\/go-algorand/other\/go-algorand}" "$url?next=x" \
           "${url/amd64/arm64}" "${url/5.1.1-stable/5.1.1-beta}" "$url/../payload" "${url/github.com/github.com:444}"; do
    jq --arg u "$bad" '.urls+=[$u]' "$tmp/item" > "$tmp/bad"
    refuse 'outside the local release whitelist' check_source_urls "$tmp/bad"
done
jq '.signature.urls=["https://example.invalid/node.sig"]' "$tmp/item" > "$tmp/bad"
refuse 'outside the local release whitelist' check_source_urls "$tmp/bad"
for invalid in 'https://cdn.invalid/' 'https://cdn.invalid/{id}/../' 'https://cdn.invalid/?other=/{id}/'; do
    jq --arg url "$invalid" '.delivery_base+=[$url]' "$policy" > "$tmp/missing-id"
    policy=$tmp/missing-id refuse 'unsupported platform or invalid local release whitelist' source_paths linux-amd64-deb 5.1.1
done
refuse 'invalid stable version' source_paths linux-amd64-deb '../other'
refuse 'unsupported platform or invalid local release whitelist' source_paths windows-arm64-func 5.1.1
source_paths linux-amd64-deb 5.1.1

# Direct channel sources establish provenance even when the digest was preseeded.
(
    state=$tmp/channel-test
    base=$(jq -er .release_channel "$policy")
    asset="$base/stable/${url##*/}"
    for bad in "${asset/stable/..}" "${asset/stable/./stable}" "${asset/stable/%2e%2e}" \
               "${asset/channel/channel-other}" "${asset/amd64/arm64}" "$asset?x=1" "${asset/.com\//.com.evil.invalid/}"; do
        jq --arg u "$bad" '.urls=[$u]' "$tmp/item" > "$tmp/bad"
        refuse 'outside the local release whitelist' check_source_urls "$tmp/bad"
    done
    printf channel-bytes > "$tmp/origin"
    digest=$(openssl dgst -sha256 -r "$tmp/origin" | cut -d' ' -f1)
    jq -n --arg url "$asset" --arg s "$digest" '{urls:[$url],sha256:$s}' > "$tmp/channel-item"
    cp "$tmp/item" "$tmp/original-item"; cp "$tmp/channel-item" "$tmp/item"
    trap 'mv "$tmp/original-item" "$tmp/item"' EXIT
    mkdir -p "$state/cache"; cp "$tmp/origin" "$state/cache/$digest"
    curl() {
        local dest='' u=''
        while (($#)); do case $1 in -o) dest=$2; shift 2;; --) u=$2; break;; *) shift;; esac; done
        [[ $u == "$asset" ]] || return 1
        if [[ $reply == 200 ]]; then cp "$tmp/origin" "$dest"; fi
        printf '%s %s' "$reply" "${cdn}test?token=example"
    }
    reply=302; refuse 'release channel could not verify' official_record
    reply=200; official_record
    reply=503; official_record
    jq --arg s "$(printf '%064d' 0)" '.sha256=$s' "$tmp/channel-item" > "$tmp/item"
    refuse 'release channel could not verify' official_record
)
# The publisher applies the same path rules to new and inherited entries.
mkdir -p "$tmp/archive/bin"
echo fixture > "$tmp/archive/bin/algod"
tar -czf "$tmp/node.tar.gz" -C "$tmp/archive" bin
archive_url=https://github.com/algorand/go-algorand/releases/download/v5.1.1-stable/node_stable_linux-amd64_5.1.1.tar.gz
publish=("$root/release.sh" "$tmp/node.tar.gz" --platform linux-amd64-archive --version 5.1.1 --output "$tmp/catalog")
(
    # Isolate the publisher's transport while keeping its real release-record checks.
    fixture_url=$archive_url
    fixture_digest=$(openssl dgst -sha256 -r "$tmp/node.tar.gz" | cut -d' ' -f1)
    export fixture_url fixture_digest
    curl() {
        local file=''
        while (($#)); do case "$1" in -o) file=$2; shift 2;; *) shift;; esac; done
        jq -n --arg url "$fixture_url" --arg digest "$fixture_digest" '{tag_name:"v5.1.1-stable",draft:false,prerelease:false,assets:[{state:"uploaded",browser_download_url:$url,digest:("sha256:"+$digest)}]}' > "$file"
        printf 200
    }
    export -f curl
    "${publish[@]}" --url "$archive_url" > /dev/null
    refuse 'outside the local release whitelist' "${publish[@]}" --url 'https://other.invalid/binary'
    jq '.artifacts["linux-arm64-archive"]=.artifacts["linux-amd64-archive"]' "$tmp"/catalog/*.json > "$tmp/extended"
    refuse 'outside the local release whitelist' "${publish[@]}" --url "$archive_url" --extend "$tmp/extended"
    fixture_digest=$(printf '%064d' 0)
    refuse 'official repository release record' "${publish[@]}" --url "$archive_url"
    grep -Fq 'official repository release record' "$tmp/refusal"
)

# Test the actual HTTP handling with a recording transport; no rejected hop may be requested.
test_hop() (
    local test_location=$1 test_kind=$2 test_second=$3 want=$4
    : > "$tmp/requests"
    curl() {
        local destination
        for destination; do :; done
        echo "$destination" >> "$tmp/requests"
        if [[ $destination == "$url" ]]; then printf '302 %s' "$test_location"; else printf '%s' "$test_second"; fi
    }
    if download_file "$url" "$tmp/out" 4096 "$test_kind"; then [[ $want == pass ]]; else [[ $want == fail ]]; fi
    if [[ $want == pass || ( $test_location == "${cdn}a-b?sig=ok" && $test_kind == asset ) ]]; then [[ $(wc -l < "$tmp/requests") -eq 2 ]]
    else [[ $(wc -l < "$tmp/requests") -eq 1 ]]; fi
)
test_hop "${cdn}a-b?sig=ok" asset 200 pass
test_hop "${cdn}a-b?sig=ok" asset 302 fail
test_hop "${cdn}a-b?sig=ok" manifest 200 fail
test_hop 'https://other.invalid/file' asset 200 fail
test_hop "${cdn/191266671/999}a-b?sig=ok" asset 200 fail
test_hop "${cdn}../other?sig=ok" asset 200 fail

jq '.cdn+=["https://alternate.invalid/repo/"]' "$tmp/paths" > "$tmp/multiple"; mv "$tmp/multiple" "$tmp/paths"
test_hop 'https://alternate.invalid/repo/a-b?sig=ok' asset 200 pass
for mock_status in 403 429; do
    ( curl() { printf '%s' "$mock_status"; }; refuse "rate limit (HTTP $mock_status)" official_record; grep -Fq "rate limit (HTTP $mock_status)" "$tmp/refusal" )
done

if [[ ${1:-} == --live ]]; then
    official_record
    download_file "$url.sig" "$tmp/signature" 1048576 asset
    [[ $(openssl dgst -sha256 -r "$tmp/signature" | cut -d' ' -f1) == "$sig" ]]
    (
        channel_url="$(jq -er .release_channel "$policy")/stable/${url##*/}.sig"
        jq --arg u "$channel_url" '.signature.urls=[$u]' "$tmp/item" > "$tmp/mixed"
        cp "$tmp/item" "$tmp/original-item"; cp "$tmp/mixed" "$tmp/item"
        trap 'mv "$tmp/original-item" "$tmp/item"' EXIT
        official_record
        [[ $(openssl dgst -sha256 -r "$state/cache/$sig" | cut -d' ' -f1) == "$sig" ]]
    )
else
    curl() {
        local file=''
        while (($#)); do case "$1" in -o) file=$2; shift 2;; *) shift;; esac; done
        jq -n --arg u "$url" --arg s "$sum" --arg sig "$sig" '{
          tag_name:"v5.1.1-stable", draft:false, prerelease:false,
          assets:[{state:"uploaded",browser_download_url:$u,digest:("sha256:"+$s)},
                  {state:"uploaded",browser_download_url:($u+".sig"),digest:("sha256:"+$sig)}]}' > "$file"
        printf 200
    }
    official_record
fi
# A forged package can carry its own valid SHA-256 and be preseeded under that name.
mkdir -p "$state/cache"; echo forged > "$tmp/forged"
forged=$(openssl dgst -sha256 -r "$tmp/forged" | cut -d' ' -f1)
cp "$tmp/forged" "$state/cache/$forged"
jq --arg s "$forged" '.sha256=$s' "$tmp/item" > "$tmp/new"; mv "$tmp/new" "$tmp/item"
refuse 'official repository release record' official_record
grep -q 'official repository release record' "$tmp/refusal"
# Even an already present formula must belong to the official tap branch before Brew evaluates it.
(
    source "$root/lib/install.sh"
    # shellcheck disable=SC2329 # called by prepare_brew
    hex64() { [[ $1 =~ ^[0-9a-f]{64}$ ]]; }
    hash_file() { openssl dgst -sha256 -r "$1" | cut -d' ' -f1; }
    fixture=$tmp/upstream
    git init -q -b main "$fixture"
    mkdir "$fixture/Formula"; echo original > "$fixture/Formula/algorand.rb"
    git -C "$fixture" add Formula/algorand.rb
    git -C "$fixture" -c user.name=test -c user.email=test@example.invalid commit -qm upstream
    git clone -q "$fixture" "$tmp/tap"
    echo unreviewed > "$tmp/tap/Formula/algorand.rb"
    git -C "$tmp/tap" -c user.name=test -c user.email=test@example.invalid commit -qam local
    jq --arg upstream "$fixture" '.homebrew.repository=$upstream' "$policy" > "$tmp/test-policy"
    policy=$tmp/test-policy
    jq -n --arg hash "$(hash_file "$tmp/tap/Formula/algorand.rb")" --arg commit "$(git -C "$tmp/tap" rev-parse HEAD)" \
        '{formula_sha256:$hash,tap_commit:$commit}' > "$tmp/item"
    # shellcheck disable=SC2329 # called by prepare_brew
    brew() { [[ $1 == --repository ]] || die 'unexpected formula evaluation'; echo "$tmp/tap"; }
    refuse 'outside the official branch' prepare_brew
    grep -q 'outside the official branch' "$tmp/refusal"
)
echo 'Release source checks passed'
