#!/bin/bash
# Build the release manifest of one version and one repository set with a single command.
# Same files, same tap commit and same release-sources.json give the same manifest bytes.
set -euo pipefail
export LC_ALL=C
root=$(cd -P -- "$(dirname -- "$0")" && pwd)
# shellcheck source=lib/terminal.sh
source "$root/lib/terminal.sh"
use_terminal release
die() { terminal_error "$@"; }
terminal_line '🔎' 'NodeUp · build release manifest for a version'
usage='Usage: release-version.sh VERSION --set SET --files DIR --output DIR [--keyring ABSOLUTE_PATH] [--tap DIR] [--download]'
sha() { openssl dgst -sha256 -binary | od -An -v -tx1 | tr -d ' \n'; }
b64hex() { printf '%s' "$1" | sed 's/../\\x&/g' | { IFS= read -r bytes || :; printf '%b' "$bytes"; } | openssl base64 -A; }
[[ $# -ge 1 && $1 != -* ]] || die "$usage"
version=$1; shift
set_name='' files='' output='' ring='' tap='' download=false
while (($#)); do
    if [[ $1 == --download ]]; then download=true; shift; continue; fi
    [[ $# -ge 2 ]] || die "missing value for $1"
    case $1 in
      --set) set_name=$2;; --files) files=$2;; --output) output=$2;; --keyring) ring=$2;; --tap) tap=$2;;
      *) die "unknown option $1";;
    esac
    shift 2
done
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && -n $set_name && -n $files && -n $output ]] || die "$usage"
[[ -d $files ]] || die "files directory $files does not exist"
[[ -z $ring || ( $ring == /* && -f $ring && -r $ring ) ]] || die "--keyring needs the absolute path of a readable keyring"
policy=$root/release-sources.json
jq -e --arg s "$set_name" '.repositories[$s]|type=="object"' "$policy" > /dev/null ||
    die "unknown set $set_name; sets: $(jq -r '.repositories|keys|join(", ")' "$policy")"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
state=$tmp/state; mkdir -m 700 "$state"
# shellcheck source=lib/sources.sh
source "$root/lib/sources.sh"

# Platform keys of the set in fixed byte order; Homebrew keys only with a tap.
keys=() skipped=()
while IFS= read -r key; do
    if [[ $key == *-brew && -z $tap ]]; then skipped+=("$key"); else keys+=("$key"); fi
done < <(jq -r --arg s "$set_name" '.platforms|to_entries[]|select(.value[0]==$s)|.key' "$policy" | sort)
((${#keys[@]})) || die "set $set_name has no platform to build"
has_brew=false; for key in "${keys[@]}"; do [[ $key != *-brew ]] || has_brew=true; done
[[ -z $tap || $has_brew == true ]] || die "--tap is only for a set with Homebrew keys"

# Primary asset name and URL of every key, as release.sh will whitelist them (indexed like keys).
name=() url=() sigurl=()
for i in "${!keys[@]}"; do
    source_paths "${keys[i]}" "$version"
    url[i]=$(jq -er '.assets[0]' "$tmp/paths"); sigurl[i]=$(jq -er '.signatures[0]' "$tmp/paths")
    name[i]=${url[i]##*/}
    [[ ${name[i]} =~ ^[A-Za-z0-9._-]+$ ]] || die "invalid asset name ${name[i]}"
done

if [[ $download == true ]]; then
    # One record per set: every key of a set shares the repository and the tag.
    source_paths "${keys[0]}" "$version"
    api=$(jq -er .api "$tmp/paths"); tag=$(jq -er .tag "$tmp/paths")
    terminal_line '🌐' "Reading the official release record $tag"
    code=$(curl -q --globoff --proto '=https' -sS --connect-timeout 12 --max-time 30 --max-filesize 2097152 \
        -o "$tmp/record" -w '%{http_code}' -- "$api") || die "official release record unavailable"
    [[ $code != 403 && $code != 429 ]] || die "official release API access or rate limit (HTTP $code); retry later"
    [[ $code == 200 ]] || die "official release API returned HTTP $code for $api"
    jq -e --arg tag "$tag" '.tag_name==$tag and .draft==false and .prerelease==false' "$tmp/record" > /dev/null ||
        die "the official release record is not the published release $tag"
    fetch_asset() {
        local key=$1 asset_url=$2 dest=$3 limit=$4 size have want
        size=$(jq -er --arg u "$asset_url" '[.assets[]|select(.state=="uploaded" and .browser_download_url==$u)|.size][0]|numbers' "$tmp/record") ||
            return 3
        # Size decides resume; the record digest catches a file of another version under the same name (node.tar.gz).
        want=$(jq -r --arg u "$asset_url" '[.assets[]|select(.state=="uploaded" and .browser_download_url==$u)|.digest][0]//""|ltrimstr("sha256:")' "$tmp/record")
        have=0; [[ ! -f $dest ]] || have=$(wc -c < "$dest")
        ((have <= size)) || die "$dest is larger than the official asset $asset_url"
        if ((have == size)); then
            [[ -z $want || $(sha < "$dest") == "$want" ]] || die "$dest does not match the official asset $asset_url (stale file from another version?); remove it"
            return 0
        fi
        source_paths "$key" "$version"
        terminal_line '⬇️' "Downloading $asset_url"
        download_file "$asset_url" "$dest" "$limit" asset || die "download failed: $asset_url"
        [[ $(wc -c < "$dest") -eq $size ]] || die "incomplete download: $dest"
        [[ -z $want || $(sha < "$dest") == "$want" ]] || die "$dest does not match the official asset $asset_url after download; remove it and retry"
    }
    for i in "${!keys[@]}"; do
        rc=0; fetch_asset "${keys[i]}" "${url[i]}" "$files/${name[i]}" 536870912 || rc=$?
        ((rc != 3)) || die "the official release record does not list ${url[i]}"
        rc=0; fetch_asset "${keys[i]}" "${sigurl[i]}" "$files/${name[i]}.sig" 1048576 || rc=$?
        ((rc == 0 || rc == 3)) || exit "$rc"
    done
fi

for i in "${!keys[@]}"; do
    key=${keys[i]} file=$files/${name[i]}
    [[ -f $file ]] || die "missing $file for $key; download ${url[i]} or pass --download"
    if [[ ! -f $file.sig ]]; then
        [[ $key != *-deb && $key != *-rpm ]] || die "missing $file.sig for $key; download ${sigurl[i]} or pass --download"
    elif [[ -z $ring && $key != *-deb && $key != *-rpm ]]; then
        die "$key has a signature ($file.sig): pass --keyring"
    fi
done

formula=''
if [[ -n $tap ]]; then
    remote=$(jq -er .homebrew.repository "$policy"); branch=$(jq -er .homebrew.branch "$policy"); recipe=$(jq -er .homebrew.formula "$policy")
    [[ -d $tap ]] || die "tap directory $tap does not exist"
    formula=$(cd -P -- "$tap" && pwd)/$recipe
    [[ -f $formula ]] || die "the tap has no $recipe"
    [[ $(git -C "$tap" remote get-url origin) == "$remote" ]] || die "the tap origin is not $remote"
    [[ -z $(git -C "$tap" status --porcelain -- "$recipe") ]] || die "uncommitted changes in the tap formula"
    # The committed formula is what release.sh records and what nodes check (skip-worktree hides edits from status).
    git -C "$tap" show "HEAD:$recipe" > "$tmp/formula.rb" || die "the tap has no committed $recipe"
    [[ $(sha < "$tmp/formula.rb") == "$(sha < "$formula")" ]] || die "the tap formula differs from HEAD:$recipe"
    # The official branch, fetched from upstream as lib/install.sh does; local remote-tracking refs are not trusted.
    git -C "$tap" -c http.followRedirects=false fetch -q --no-tags --no-recurse-submodules "$remote" "refs/heads/$branch" ||
        die "cannot fetch $branch from $remote"
    git -C "$tap" merge-base --is-ancestor HEAD FETCH_HEAD || die "the tap commit is not on the official $branch"
    # Fields Homebrew reads for a URL formula: url, sha256 and an optional explicit version.
    field() { sed -nE "s/^[[:space:]]*$1[[:space:]]+\"([^\"]*)\"[[:space:]]*$/\\1/p" "$tmp/formula.rb"; }
    for i in "${!keys[@]}"; do
        [[ ${keys[i]} == *-brew ]] || continue
        f_url=$(field url); f_sum=$(field sha256); f_ver=$(field version)
        [[ $f_url != *$'\n'* && $f_sum != *$'\n'* && $f_ver != *$'\n'* ]] || die "the formula has more than one url, sha256 or version"
        if [[ -z $f_ver ]]; then f_ver=$(sed -nE 's/.*_([0-9]+\.[0-9]+\.[0-9]+)\.tar\.gz$/\1/p' <<< "$f_url"); fi
        [[ $f_ver == "$version" ]] || die "the tap formula is for ${f_ver:-an unknown version}, not $version"
        [[ $f_url == "${url[i]}" ]] || die "the tap formula URL is not ${url[i]}"
        [[ $f_sum == "$(sha < "$files/${name[i]}")" ]] || die "the tap formula sha256 differs from $files/${name[i]}"
    done
fi

# One release.sh run per key in fixed order, each extending the previous manifest.
mkdir "$tmp/out"; previous=''
for i in "${!keys[@]}"; do
    key=${keys[i]} file=$files/${name[i]}
    args=("$file" --platform "$key" --version "$version" --url "${url[i]}" --output "$tmp/out")
    if [[ -f $file.sig ]]; then args+=(--signature "$file.sig" --signature-url "${sigurl[i]}"); fi
    if [[ -n $ring ]]; then args+=(--keyring "$ring"); fi
    if [[ $key == *-brew ]]; then args+=(--formula "$formula"); fi
    if [[ -n $previous ]]; then args+=(--extend "$previous"); fi
    NODEUP_RELEASE_STATE=$state "$root/release.sh" "${args[@]}" > "$tmp/run" || die "release.sh failed for $key"
    cat "$tmp/run"
    digest=$(awk '$1=="manifest"{print $2}' "$tmp/run")
    [[ $digest =~ ^[0-9a-f]{64}$ && -f $tmp/out/$digest.json ]] || die "release.sh gave no manifest for $key"
    previous=$tmp/out/$digest.json
done

# Refuse mixed results before anything lands in the output directory.
jq -e --arg v "$version" '[.artifacts[]|.version==$v]|all' "$previous" > /dev/null || die "an entry does not carry version $version"
jq -r '[.artifacts|to_entries[]|{d:.value.algod_sha256,k:.key}]|group_by(.d)[]|.[0].d+" "+([.[].k]|join(","))' "$previous" > "$tmp/algod"
count=$(wc -l < "$tmp/algod")
((count >= 1 && count <= 8)) || die "the manifest has $count distinct algod digests; a proposal takes 1 to 8"
manifest=$(sha < "$previous")
digests=$(cut -d' ' -f1 "$tmp/algod" | tr -d '\n')
# One 8-byte platform mask per digest, in digest order: bit i set for each key with platform_index i in release-sources.json.
masks=$(while read -r _ list; do
    jq -er --arg l "$list" '[($l|split(","))[] as $k | .platform_index[$k] // error("no platform_index for \($k)") | pow(2;.)] | add' "$policy" |
        { read -r m; printf '%016x' "$m"; }
done < "$tmp/algod")
[[ ${#masks} -eq $((16 * count)) ]] || die "could not build the platform masks"
# Box rent of the proposal (docs/GOVERNANCE.md, Propose a release, step 2); a binary-only proposal adds early records.
deposit=$((2500 + 400 * (58 + 40 * count)))
IFS=. read -r major minor patch <<< "$version"
mkdir -p "$output"
cp "$previous" "$tmp/final"; mv -f "$tmp/final" "$output/$manifest.json"
jq -n --arg v "$version" --argjson ma "$major" --argjson mi "$minor" --argjson pa "$patch" --arg s "$set_name" \
    --arg m "$manifest" --rawfile d "$tmp/algod" --arg k "$masks" --argjson dep "$deposit" --slurpfile man "$previous" \
    '{version:$v,major:$ma,minor:$mi,patch:$pa,set:$s,manifest:$m,digests:[$d|split("\n")[]|select(.!="")|split(" ")[0]],
      masks:[$k|scan(".{16}")],deposit:$dep,platforms:($man[0].artifacts|keys)}' > "$tmp/proposal"
mv -f "$tmp/proposal" "$output/$manifest.proposal.json"
if [[ ${AUTOATTEST_VOTE:-0} == 1 && -s $tmp/record ]]; then
    cp "$tmp/record" "$output/$manifest.upstream.json"
fi
terminal_line '✅' "Manifest saved to $output/$manifest.json"
echo "version $version"
echo "set $set_name"
echo "platforms ${#keys[@]}"
if ((${#skipped[@]})); then echo "skipped ${skipped[*]}"; fi
echo "manifest $manifest b64:$(b64hex "$manifest")"
while read -r hex list; do echo "algod $hex b64:$(b64hex "$hex") $list"; done < "$tmp/algod"
echo "digests b64:$(b64hex "$digests")"
echo "masks $masks b64:$(b64hex "$masks")"
echo "deposit $deposit"
