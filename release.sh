#!/bin/bash
# Run on a release workstation after authenticating the upstream artifact.
set -euo pipefail
export LC_ALL=C
root=$(cd -P -- "$(dirname -- "$0")" && pwd)
# shellcheck source=lib/terminal.sh
source "$root/lib/terminal.sh"
use_terminal release
die() { terminal_error "$@"; }
terminal_line '🔎' 'NodeUp · prepare release manifest'
sha() { openssl dgst -sha256 -binary | od -An -v -tx1 | tr -d ' \n'; }
[[ $# -ge 1 ]] || die 'Usage: release.sh ARTIFACT --platform PLATFORM --version VERSION --url URL --output DIR [--signature FILE --signature-url URL --keyring ABSOLUTE_PATH] [--formula FILE] [--extend MANIFEST]'
file=$1; shift
platform='' version='' output='' signature='' ring='' formula='' extend='' urls='[]' sigurls='[]'
while (($#)); do
    [[ $# -ge 2 ]] || die "missing value for $1"
    case $1 in
      --platform) platform=$2;; --version) version=$2;; --output) output=$2;; --signature) signature=$2;; --keyring) ring=$2;;
      --formula) formula=$2;; --extend) extend=$2;;
      --url|--signature-url) [[ $2 =~ ^https://[^[:space:]#@]+$ ]] || die "immutable HTTPS URL required"
        if [[ $1 == --url ]]; then urls=$(jq -c --arg u "$2" '.+[$u]' <<< "$urls"); else sigurls=$(jq -c --arg u "$2" '.+[$u]' <<< "$sigurls"); fi;;
      *) die "unknown option $1";;
    esac
    shift 2
done
[[ $platform =~ ^(linux|darwin|windows)-(amd64|arm64)-(deb|rpm|archive|brew|func)$ && $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && -n $output && $urls != '[]' ]] || die "invalid release arguments"
tmp=$(mktemp -d); state=$tmp; trap 'rm -rf "$tmp"' EXIT
# A caller building several entries shares one state directory (official records, vendor keys).
# Its cached records and keys are trusted as they are: only a private directory of this user, one per build.
if [[ -n ${NODEUP_RELEASE_STATE:-} ]]; then
    [[ -d $NODEUP_RELEASE_STATE && ! -L $NODEUP_RELEASE_STATE && -O $NODEUP_RELEASE_STATE ]] || die "NODEUP_RELEASE_STATE must be a directory owned by you"
    [[ -z $(find "$NODEUP_RELEASE_STATE" -prune \( -perm -020 -o -perm -002 \)) ]] || die "NODEUP_RELEASE_STATE must not be group or world writable"
    state=$NODEUP_RELEASE_STATE
fi
policy=$root/release-sources.json
# shellcheck source=lib/sources.sh
source "$root/lib/sources.sh"
terminal_line '📦' "Inspecting $platform artifact for $version"
source_paths "$platform" "$version"
kind=${platform##*-}; pkg='' recipe='' commit=''
case $kind in
  deb) pkg=$(dpkg-deb -f "$file" Version); dpkg-deb -x "$file" "$tmp/tree"; target=$(sha < "$tmp/tree/usr/bin/algod");;
  rpm) pkg=$(rpm -qp --qf '%{VERSION}-%{RELEASE}' "$file"); target=$(rpm -qp --qf '[%{FILENAMES} %{FILEDIGESTS}\n]' "$file" | awk '$1=="/usr/bin/algod"{print $2}');;
  *) name=algod; [[ $platform != windows-* ]] || name=algod.exe
     member=$(tar -tzf "$file" | awk -v n="bin/$name" '$0==n || $0=="./"n{print}')
     [[ -n $member && $member != *$'\n'* ]] || die "expected a single daemon member"
     target=$(tar -xzOf "$file" "$member" | sha);;
esac
[[ $target =~ ^[0-9a-f]{64}$ ]] || die "invalid daemon digest"
sigsum=''
if [[ $kind == rpm || $kind == deb || -n $signature ]]; then
    [[ -f $signature && $sigurls != '[]' ]] || die "detached signature and URL required"
    key_url=''
    case $kind in
        deb) key_url=$(jq -er .signing_keys.release "$policy");;
        rpm) key_url=$(jq -er .signing_keys.rpm "$policy");;
    esac
    verify_detached_signature "$ring" "$signature" "$file" "$key_url"
    sigsum=$(sha < "$signature")
fi
if [[ $kind == brew ]]; then
    [[ -f $formula ]] || die "pass --formula"
    # The last commit that changed the formula: every checkout of the branch at or after it gives the same manifest.
    dir=$(dirname "$formula"); base=$(basename "$formula"); commit=$(git -C "$dir" rev-list -1 HEAD -- "$base")
    [[ $commit =~ ^[0-9a-f]{40}$ ]] || die "formula has no commit"
    [[ -z $(git -C "$dir" status --porcelain -- "$base") ]] || die "uncommitted formula"
    git -C "$dir" show "$commit:./$base" > "$tmp/formula" || die "formula has no commit"
    recipe=$(sha < "$tmp/formula")
    [[ $recipe == "$(sha < "$formula")" ]] || die "uncommitted formula"
fi
if [[ -n $extend ]]; then cp "$extend" "$tmp/base"; else echo '{"schema":1,"artifacts":{}}' > "$tmp/base"; fi
jq -e --arg k "$platform" --arg v "$version" --arg t "$target" --arg sum "$(sha < "$file")" --argjson u "$urls" \
   --arg sig "$sigsum" --argjson su "$sigurls" --arg p "$pkg" --arg f "$recipe" --arg c "$commit" '
   select(.schema==1 and (.artifacts|type)=="object")|.artifacts[$k]=({version:$v,channel:"stable",algod_sha256:$t,sha256:$sum,urls:$u}
   +(if $p!="" then {package_version:$p} else {} end)+(if $sig!="" then {signature:{sha256:$sig,urls:$su}} else {} end)
   +(if $f!="" then {formula_sha256:$f,tap_commit:$c} else {} end))' "$tmp/base" > "$tmp/manifest"
# Validate every entry, including ones inherited through --extend.
jq -er '.artifacts|keys[]' "$tmp/manifest" > "$tmp/keys"
while IFS= read -r key; do
    jq -e --arg k "$key" '.artifacts[$k]' "$tmp/manifest" > "$tmp/item"
    source_paths "$key" "$(jq -er .version "$tmp/item")"
    terminal_line '🔎' "Verifying the official release record for $key"
    official_record ''
done < "$tmp/keys"
manifest=$(sha < "$tmp/manifest"); mkdir -p "$output"; cp "$tmp/manifest" "$output/$manifest.json"
terminal_line '✅' "Manifest saved to $output/$manifest.json"
for what in algod manifest; do
    val=$manifest; [[ $what != algod ]] || val=$target
    b64=$(printf '%s' "$val" | sed 's/../\\x&/g' | { IFS= read -r bytes || :; printf '%b' "$bytes"; } | openssl base64 -A)
    echo "$what $val b64:$b64"
done
