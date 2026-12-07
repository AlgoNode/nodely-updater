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
      {channel:((.release_channel // "") + "/"),api:(.release_api|expand),cdn:(.delivery_base | if type=="string" then [.] else . end | map(expand) | select(length>0 and all(.[];startswith("https://") and endswith("/")))),id:$repo.id,tag:("v"+$v+"-stable"),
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
official_record() {
    local channel blob channel_url digest limit marker name github_urls
    check_source_urls "$tmp/item"
    channel=$(jq -er .channel "$tmp/paths")
    echo '[]' > "$tmp/repository-blobs"
    while IFS= read -r blob; do
        digest=$(jq -er '.sha256 | select(test("^[a-f0-9]{64}\\z"))' <<< "$blob") || die "invalid release digest"
        limit=$(jq -r .limit <<< "$blob")
        github_urls=$(jq -c --arg c "$channel" '[.urls[]|select(startswith($c)|not)]' <<< "$blob")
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
        done < <(jq -r --arg c "$channel" '.urls[]|select(startswith($c))' <<< "$blob")
        [[ $github_urls != '[]' ]] || die "release channel could not verify $digest"
        jq --arg s "$digest" --argjson u "$github_urls" '.+[{sha256:$s,urls:$u}]' "$tmp/repository-blobs" > "$tmp/next-blobs"
        mv "$tmp/next-blobs" "$tmp/repository-blobs"
    done < <(jq -c '(. + {limit:536870912}), (.signature|select(.!=null) + {limit:1048576})' "$tmp/item")
    [[ $(cat "$tmp/repository-blobs") != '[]' ]] || return 0
    local api id tag file record code staged
    api=$(jq -er .api "$tmp/paths"); id=$(jq -er .id "$tmp/paths"); tag=$(jq -er .tag "$tmp/paths")
    mkdir -p "$state/official-records-v1"
    file=$state/official-records-v1/$id-$tag.json
    record=$file
    # Only an HTTPS 200 from the configured repository can create a record.
    if [[ ! -f $file ]]; then
        code=$(curl -q --globoff --proto '=https' -sS --connect-timeout 12 --max-time 30 --max-filesize 2097152 -o "$tmp/record" -w '%{http_code}' -- "$api") ||
            die "official release record unavailable"
        [[ $code != 403 && $code != 429 ]] || die "official release API access or rate limit (HTTP $code); retry later"
        [[ $code == 200 ]] || die "official release API returned HTTP $code"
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

signature_verifier() {
    local tool path
    for tool in gpgv gpgv2; do
        path=$(type -P "$tool") || continue
        if [[ -f $path && -x $path ]]; then printf '%s\n' "$path"; return 0; fi
    done
    die 'missing executable gpgv or gpgv2'
}
verify_detached_signature() {
    local ring=$1 signature=$2 artifact=$3 key_url=${4:-} verifier rc file dir
    verifier=$(signature_verifier) || return 1
    if [[ -n $ring && -n $key_url && $ring == /* && ! -e $ring && ! -L $ring ]]; then ring=''; fi
    if [[ -n $ring ]]; then
        [[ $ring == /* && -f $ring ]] || die "trusted release keyring required"
        if check_detached_key "$verifier" "$ring" "$signature" "$artifact"; then verified_ring=$ring; return 0; else rc=$?; fi
        ((rc == 2)) || die "invalid release signature"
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
