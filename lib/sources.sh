# The caller supplies the path to the locally installed release-sources.json.
# None of these network destinations come from the ledger.
source_paths() {
    local key=$1 version=$2
    [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "invalid stable version"
    jq -e --arg key "$key" --arg v "$version" '
      select(.schema==1) | . as $policy | .platforms[$key] as $entry |
      select($entry|type=="array" and length>=2) | .repositories[$entry[0]] as $repo |
      def expand: split("{version}")|join($v)|split("{repo}")|join($repo.slug)|split("{id}")|join($repo.id);
      (.asset_base|expand) as $base | [$entry[1:][] | $base+expand] as $assets |
      (.delivery_base | if type=="string" then [.] else . end) as $delivery |
      select(($repo.id | test("^[1-9][0-9]*\\z")) and ($delivery | type=="array" and length>0 and
        all(.[]; type=="string" and contains("/{id}/") and
          (expand | test("^https://[a-zA-Z0-9.-]+/([a-zA-Z0-9_-][a-zA-Z0-9._-]*/)+\\z"))))) |
      {channel:((.release_channel // "") + "/"),api:(.release_api|expand),cdn:($delivery|map(expand)),id:$repo.id,tag:("v"+$v+"-stable"),
       assets:$assets,signatures:[$assets[] + $policy.signature_suffix]}' "$policy" > "$tmp/paths" ||
        die "unsupported platform or invalid local release whitelist"
}
check_source_urls() {
    jq -e --slurpfile rules "$tmp/paths" '
      def allowed($list):
        type=="array" and length>=1 and length<=8 and all(.[]; . as $url | type=="string" and
          (($list|index($url)!=null) or ($rules[0].channel as $base | ($base|startswith("https://")) and
            startswith($base) and (ltrimstr($base)|test("^([A-Za-z0-9_-][A-Za-z0-9._-]*/)*[A-Za-z0-9_-][A-Za-z0-9._-]*\\z")) and
            (($url|split("/")|last) as $name | any($list[]; (split("/")|last)==$name)))));
      (.urls|allowed($rules[0].assets)) and
      (.signature==null or (.signature.urls|allowed($rules[0].signatures)))' "$1" >/dev/null ||
        die "asset or signature URL is outside the local release whitelist"
}
# Only manifest builders pass a header file. Never follow a redirect with it.
fetch_release_record() {
    local api=$1 dest=$2 header=${3:-} code auth=()
    if [[ -n $header ]]; then
        [[ $api == https://api.github.com/repos/* ]] || die 'refusing GitHub authorization for another origin'
        auth=(--header "@$header")
    fi
    code=$(curl -q --globoff --proto '=https' -sS --connect-timeout 12 --max-time 30 --max-filesize 2097152 \
        ${auth[@]+"${auth[@]}"} -o "$dest" -w '%{http_code}' -- "$api") || die "official release record unavailable"
    [[ $code != 403 && $code != 429 ]] || die "official release API access or rate limit (HTTP $code); retry later"
    [[ $code == 200 ]] || die "official release API returned HTTP $code"
}
# An early release needs the GitHub release record: pass "github" to skip the release channel.
official_record() {
    local channel blob channel_url digest limit marker name github_urls github_only=${1:-}
    check_source_urls "$tmp/item"
    channel=$(jq -er .channel "$tmp/paths")
    echo '[]' > "$tmp/repository-blobs"
    while IFS= read -r blob; do
        digest=$(jq -er '.sha256 | select(test("^[a-f0-9]{64}\\z"))' <<< "$blob") || die "invalid release digest"
        limit=$(jq -r .limit <<< "$blob")
        github_urls=$(jq -c --arg c "$channel" '[.urls[]|select(startswith($c)|not)]' <<< "$blob")
        [[ -z $github_only || $github_urls != '[]' ]] || die 'early release needs the GitHub release record'
        while IFS= read -r channel_url; do
            name=$(printf '%s' "$channel_url" | openssl dgst -sha256 -r | cut -d' ' -f1)
            mkdir -p "$state/official-channel-v1" "$state/cache"
            marker="$state/official-channel-v1/$name"
            if [[ -f $marker && $(cat "$marker") == "$digest" ]]; then continue 2; fi
            rm -f "$tmp/channel-download"
            if (ulimit -f "$((limit/1024+1))"; download_file "$channel_url" "$tmp/channel-download" "$limit" channel) &&
               [[ -s $tmp/channel-download && $(wc -c < "$tmp/channel-download") -le $limit ]] &&
               [[ $(openssl dgst -sha256 -r "$tmp/channel-download" | cut -d' ' -f1) == "$digest" ]]; then
                mv -f "$tmp/channel-download" "$state/cache/$digest"
                printf '%s\n' "$digest" > "$marker.tmp"; mv -f "$marker.tmp" "$marker"
                continue 2
            fi
        done < <(jq -r --arg c "$channel" --arg only "$github_only" '.urls[]|select($only=="" and startswith($c))' <<< "$blob")
        [[ $github_urls != '[]' ]] || die "release channel could not verify $digest"
        jq --arg s "$digest" --argjson u "$github_urls" '.+[{sha256:$s,urls:$u}]' "$tmp/repository-blobs" > "$tmp/next-blobs"
        mv "$tmp/next-blobs" "$tmp/repository-blobs"
    done < <(jq -c '(. + {limit:536870912}), (.signature|select(.!=null) + {limit:1048576})' "$tmp/item")
    [[ $(cat "$tmp/repository-blobs") != '[]' ]] || return 0
    local api id tag file record staged
    api=$(jq -er .api "$tmp/paths"); id=$(jq -er .id "$tmp/paths"); tag=$(jq -er .tag "$tmp/paths")
    mkdir -p "$state/official-records-v1"
    file=$state/official-records-v1/$id-$tag.json
    record=$file
    # Only an HTTPS 200 from the configured repository can create a record.
    if [[ ! -f $file ]]; then
        fetch_release_record "$api" "$tmp/record" "${NODEUP_RELEASE_STATE:+${AUTOATTEST_GITHUB_HEADER_FILE:-}}"
        record=$tmp/record
    fi
    jq -e --slurpfile blobs "$tmp/repository-blobs" --arg tag "$tag" '
      . as $record | def published:
        . as $blob | ($blob.sha256|type=="string" and test("^[0-9a-f]{64}\\z")) and
        all($blob.urls[]; . as $url | any($record.assets[];
            .state=="uploaded" and .browser_download_url==$url and .digest==("sha256:"+$blob.sha256)));
      .tag_name==$tag and .draft==false and .prerelease==false and
      (all($blobs[0][]; published))' "$record" >/dev/null ||
        die "hash does not match the official repository release record"
    if [[ $record != "$file" ]]; then
        staged=$(mktemp "$state/official-records-v1/.record.XXXXXXXX")
        cp "$record" "$staged"; mv -f "$staged" "$file"
    fi
}
# Only the canonical release URL may delegate a single hop to its own GitHub asset store.
download_file() {
    local url=$1 dest=$2 limit=$3 kind=$4 response status location base suffix
    local args=(-q --globoff --proto '=https' -fsS --connect-timeout 12 --max-time 3600 --speed-limit 1024 --speed-time 90 --max-filesize "$limit")
    local first=(-o "$dest") transfer=(-o "$dest") resumed=false
    if [[ -s $dest ]]; then
        # Resolve the canonical hop without appending a redirect body to cached data.
        first=(--head -o /dev/null); transfer+=(-C -); resumed=true
    fi
    response=$(curl "${args[@]}" "${first[@]}" -w '%{http_code} %{redirect_url}' -- "$url") || return $?
    status=${response%% *}; location=${response#* }
    if [[ $status == 200 ]]; then
        if [[ $resumed == true ]]; then
            status=$(curl "${args[@]}" "${transfer[@]}" -w '%{http_code}' -- "$url") || return $?
            [[ $status == 206 ]] || return 1
        fi
        return 0
    fi
    [[ $kind == asset && $status =~ ^(301|302|303|307|308)$ ]] || return 1
    if [[ -f $tmp/paths ]] && [[ $url == "$(jq -r '.channel // "unused:"' "$tmp/paths")"* ]]; then return 1; fi
    local allowed=false
    while IFS= read -r base; do
        [[ -n $base && $location == "$base"* ]] || continue
        suffix=${location#"$base"}
        if [[ $suffix =~ ^[a-zA-Z0-9-]+\?[^[:space:]\#]+$ && $suffix != *'\'* ]]; then allowed=true; break; fi
    done < <(jq -er '.cdn[]' "$tmp/paths")
    [[ $allowed == true ]] || return 1
    if [[ $resumed == false ]]; then : > "$dest"; fi
    status=$(curl "${args[@]}" "${transfer[@]}" -w '%{http_code}' -- "$location") || return $?
    [[ ( $resumed == true && $status == 206 ) || ( $resumed == false && $status == 200 ) ]]
}

# Return 2 only for an unknown signer. Other verification failures are final.
check_detached_key() {
    local verifier=$1 keyring=$2 signature=$3 artifact=$4 rc=0
    "$verifier" --status-fd 1 --keyring "$keyring" "$signature" "$artifact" > "$tmp/sig-status" || rc=$?
    if grep -Eq '^\[GNUPG:\] (EXPKEYSIG|EXPSIG|REVKEYSIG|KEYEXPIRED|SIGEXPIRED|BADSIG) ' "$tmp/sig-status"; then
        die "expired or invalid signing key"
    fi
    if grep -q '^\[GNUPG:\] NO_PUBKEY ' "$tmp/sig-status"; then return 2; fi
    ((rc == 0)) && grep -q '^\[GNUPG:\] VALIDSIG ' "$tmp/sig-status" && ! grep -q '^\[GNUPG:\] ERRSIG ' "$tmp/sig-status"
}

fetch_vendor_key() {
    local key_url=$1
    [[ $key_url == https://* ]] || die "missing vendor signing key source"
    local status vendor_home
    vendor_home=$(mktemp -d "$tmp/vendor-gpg.XXXXXXXX") || die "cannot create signing key directory"
    status=$(curl -q --globoff --proto '=https' -fsS --connect-timeout 12 --max-time 30 --max-filesize 1048576 \
        -o "$tmp/vendor.pub" -w '%{http_code}' -- "$key_url") || die "vendor signing key unavailable"
    [[ $status == 200 ]] || die "vendor signing key returned HTTP $status"
    gpg --no-options --homedir "$vendor_home" --batch --import-options import-minimal --import "$tmp/vendor.pub" || die "invalid vendor signing key"
    gpg --no-options --homedir "$vendor_home" --batch --export > "$tmp/vendor.gpg"
    rm -rf "$vendor_home"
    [[ -s $tmp/vendor.gpg ]] || die "empty vendor signing key"
}

# A root job trusts the pinned-signature verdict (binary-only and signed early releases) only from a root-owned
# gpgv: its resolved path and every directory above it root-owned and not writable by others, and on macOS every
# library it loads outside /usr/lib and /System too (Homebrew's gpgv belongs to the Homebrew user). The resolved
# path is the one that runs, so a link in a directory another user can write cannot be repointed after the check.
privileged() { ((EUID == 0)); }
root_owned_chain() {
    local p=$1 owner mode
    while [[ -n $p && $p != / ]]; do
        [[ -e $p && ! -L $p ]] || return 1
        if [[ $(uname -s) == Darwin ]]; then owner=$(stat -f %u "$p"); mode=$(stat -f %Lp "$p")
        else owner=$(stat -c %u "$p"); mode=$(stat -c %a "$p"); fi
        [[ $owner == 0 ]] || return 1
        (( (8#$mode & 022) == 0 )) || [[ -d $p && -k $p ]] || return 1
        p=${p%/*}
    done
}
# A tool's path with every symlink followed.
resolved_tool() {
    local p=$1 dir
    while [[ -L $p ]]; do dir=$(cd -P "$(dirname "$p")" && pwd); p=$(readlink "$p"); [[ $p == /* ]] || p=$dir/$p; done
    printf '%s\n' "$p"
}
root_owned_tool() {
    local p lib libs
    p=$(resolved_tool "$1")
    root_owned_chain "$p" || return 1
    [[ $(uname -s) == Darwin ]] || return 0
    # Without the command line tools otool exists but fails: an unread library list is a refusal.
    libs=$(otool -L "$p" 2>/dev/null | awk 'NR>1 {print $1}' || :)
    [[ -n $libs ]] || return 1
    while read -r lib; do
        case $lib in /usr/lib/*|/System/*) continue;; esac
        root_owned_chain "$lib" || return 1
    done <<< "$libs"
}
# A root job's PATH (macOS): every folder on it, or the nearest existing parent of a missing one, belongs to root, and
# so does the jq it finds with its libraries. Prints what is wrong, or nothing.
root_job_path_problem() {
    local rest=$1: dir tool
    while [[ -n $rest ]]; do
        dir=${rest%%:*}; rest=${rest#*:}
        [[ $dir == /* ]] || { echo "'$dir' is not an absolute folder"; return; }
        while [[ ! -e $dir && ! -L $dir ]]; do dir=${dir%/*}; dir=${dir:-/}; done
        # The chain rule allows a sticky folder such as /private/tmp, where anyone can still add a program.
        root_owned_chain "${dir%/}" && [[ -z $(find "$dir" -prune \( -perm -020 -o -perm -002 \) 2>&1) ]] ||
            { echo "$dir can be changed by another user"; return; }
    done
    # Bash 3.2 (macOS) answers with the jq it ran last and ignores a PATH given to one lookup: forget it first.
    tool=$(PATH=$1; hash -r; type -P jq) || { echo 'no jq in it'; return; }
    case $tool in /usr/bin/*|/bin/*|/usr/sbin/*|/sbin/*) return;; esac
    root_owned_tool "$tool" || echo "$tool or a library it loads can be changed by another user"
}
# gpgv for a profile keyring (require_signature or --keyring): any executable gpgv or gpgv2, as before release tiers.
signature_verifier() {
    local tool path
    for tool in gpgv gpgv2; do
        path=$(type -P "$tool") || continue
        [[ -f $path && -x $path ]] || continue
        printf '%s\n' "$path"; return 0
    done
    die 'missing executable gpgv or gpgv2'
}
# gpgv for the pinned Algorand keys: a root job takes only a root-owned one and runs its resolved path.
pinned_verifier() {
    local tool path
    for tool in gpgv gpgv2; do
        path=$(type -P "$tool") || continue
        [[ -f $path && -x $path ]] || continue
        if privileged; then
            path=$(resolved_tool "$path")
            root_owned_tool "$path" || continue
        fi
        printf '%s\n' "$path"; return 0
    done
    if privileged; then die 'missing root-owned gpgv or gpgv2'; fi
    die 'missing executable gpgv or gpgv2'
}
verify_detached_signature() {
    local ring=$1 signature=$2 artifact=$3 key_url=${4:-} verifier rc file dir
    verifier=$(signature_verifier) || return 1
    if [[ -n $ring ]]; then
        [[ $ring == /* && -f $ring && -r $ring ]] || die "trusted release keyring required"
        check_detached_key "$verifier" "$ring" "$signature" "$artifact" || die "release signature not verified by configured keyring"
        verified_ring=$ring
        return 0
    fi
    [[ -n $key_url ]] || die "missing trusted release signing key"
    dir=$state/vendor-keys
    mkdir -p "$dir"
    file="$dir/$(printf '%s' "$key_url" | openssl dgst -sha256 -r | cut -d' ' -f1).gpg"
    if [[ -f $file ]]; then
        if check_detached_key "$verifier" "$file" "$signature" "$artifact"; then verified_ring=$file; return 0; else rc=$?; fi
        ((rc == 2)) || die "invalid release signature"
    fi
    fetch_vendor_key "$key_url"
    check_detached_key "$verifier" "$tmp/vendor.gpg" "$signature" "$artifact" || die "vendor key does not verify release signature"
    local staged
    staged=$(mktemp "$dir/.key.XXXXXXXX")
    cp "$tmp/vendor.gpg" "$staged"; mv -f "$staged" "$file"
    verified_ring=$file
}

# Binary-only releases, and early releases whose manifest entry is signed, are verified with gpgv against the
# Algorand keys pinned in this tree (lib/algorand-keys.gpg and the algorand_keys fingerprints of the local
# whitelist). No key is ever fetched and the profile's keyring is not used.
pinned_keyring() { printf '%s\n' "$root/lib/algorand-keys.gpg"; }
# Why this host cannot verify a binary-only release, or nothing when it can.
pinned_verification_problem() {
    [[ -f $(pinned_keyring) && -r $(pinned_keyring) ]] || { echo 'the pinned Algorand keyring is missing'; return; }
    local tool path found=''
    for tool in gpgv gpgv2; do
        path=$(type -P "$tool") || continue
        found=1
        if ! privileged || root_owned_tool "$path"; then return 0; fi
    done
    if [[ -n $found ]]; then echo 'gpgv is not root-owned; a root job uses only a root-owned gpgv and libraries, such as the GnuPG for macOS package'
    else echo 'gpgv is missing; install gpgv (Debian, Ubuntu), gnupg2 (Fedora) or gnupg (Homebrew)'; fi
}
# Whether local policy says this platform's chosen asset carries an Algorand signature: its repository is
# marked signed and none of the item's URLs names an asset listed in unsigned_assets. The manifest cannot
# switch the signature check off by leaving .signature out.
signed_platform() {
    jq -e --arg k "$platform-$arch-$adapter" --slurpfile item "$tmp/item" '. as $p | $item[0] as $i | .platforms[$k] as $e |
        ($e|type=="array") and $p.repositories[$e[0]].signed==true and
        ([($p.unsigned_assets // [])[] | split("{version}") | join($i.version|tostring)] as $unsigned |
         all($i.urls[]; (split("/")|last) as $n | $unsigned | index($n) == null))' "$policy" >/dev/null
}
# The same rule without a manifest entry (the releases list): this platform's repository is marked signed and its
# first listed asset is not an unsigned one.
signed_policy_platform() {
    jq -e --arg k "$platform-$arch-$adapter" '.platforms[$k] as $e | ($e|type=="array") and .repositories[$e[0]].signed==true and
        ((.unsigned_assets // []) | index($e[1]) == null)' "$policy" >/dev/null
}
# The checks a release needs beyond the whitelist, from its flags, the booking kind (or booking mode) and local
# policy. pinned_reason: the pinned Algorand signature is required (a binary-only release; an early release
# whose platform is signed or whose entry has a signature). record_source: github when the GitHub release
# record is mandatory (early releases; no release channel shortcut). Used by the installation and by
# booking-request, so both decide alike.
release_checks() {
    local flags=$1 kind=$2
    pinned_reason=''; record_source=''
    if ((flags & 4)); then pinned_reason='binary-only release'
    elif [[ $kind == 1 ]]; then
        if signed_platform || jq -e '.signature != null' "$tmp/item" >/dev/null; then pinned_reason='early release'; fi
    fi
    if [[ $kind == 1 ]]; then record_source=github; fi
}
# Refuse before any download when the release cannot be verified here.
pinned_ready() {
    local problem
    jq -e '.signature.sha256' "$tmp/item" >/dev/null || die "$1 needs an Algorand signature"
    problem=$(pinned_verification_problem)
    [[ -z $problem ]] || die "$1 needs gpgv and the pinned Algorand keyring ($problem)"
}
verify_pinned_signature() {
    local what=$1 sig verifier keys rc=0
    pinned_ready "$what"
    sig=$(jq -er '.signature.sha256' "$tmp/item")
    fetch "$sig" "$(jq -c '.signature.urls' "$tmp/item")" 1048576 asset
    verifier=$(pinned_verifier)
    keys=$(jq -c --arg a "$adapter" '.algorand_keys[if $a=="rpm" then "rpm" else "release" end] | select(type=="array" and length>0)' "$policy") || die 'missing pinned Algorand key fingerprints'
    "$verifier" --status-fd 1 --keyring "$(pinned_keyring)" "$cache/$sig" "$artifact" > "$tmp/pinned-status" 2>/dev/null || rc=$?
    # gpgv status: [GNUPG:] VALIDSIG <signing key> <date> <time> <expiry> <version> <reserved> <algorithm> <hash> <class> <primary key>
    ((rc == 0)) && ! grep -Eq '^\[GNUPG:\] (BADSIG|ERRSIG|EXPSIG|EXPKEYSIG|REVKEYSIG|NO_PUBKEY) ' "$tmp/pinned-status" &&
        awk '$1=="[GNUPG:]" && $2=="VALIDSIG" {n++; p=$12} END {if (n!=1) exit 1; print p}' "$tmp/pinned-status" |
        jq -Re --argjson k "$keys" '. as $p | $k | index($p) != null' >/dev/null ||
        die "$what: signature not verified by the pinned Algorand keys"
    verified_ring=$(pinned_keyring); pinned_ring=$verified_ring
}
