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
      {api:(.release_api|expand),cdn:(.delivery_base | if type=="string" then [.] else . end | map(expand) | select(length>0 and all(.[];startswith("https://") and endswith("/")))),id:$repo.id,tag:("v"+$v+"-stable"),
       assets:$assets,signatures:[$assets[] + $policy.signature_suffix]}' "$policy" > "$tmp/paths" ||
        die "unsupported platform or invalid local release whitelist"
}
check_source_urls() {
    jq -e --slurpfile rules "$tmp/paths" '
      def allowed($list): type=="array" and length>=1 and length<=8 and all(.[]; type=="string" and (. as $u | $list|index($u)!=null));
      (.urls|allowed($rules[0].assets)) and
      (.signature==null or (.signature.urls|allowed($rules[0].signatures)))' "$1" >/dev/null ||
        die "asset or signature URL is outside the local release whitelist"
}
official_record() {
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
    jq -e --slurpfile item "$tmp/item" --arg tag "$tag" '
      . as $record | def published:
        . as $blob | ($blob.sha256|type=="string" and test("^[0-9a-f]{64}\\z")) and
        all($blob.urls[]; . as $url | any($record.assets[];
            .state=="uploaded" and .browser_download_url==$url and .digest==("sha256:"+$blob.sha256)));
      .tag_name==$tag and .draft==false and .prerelease==false and
      ($item[0]|published and (.signature==null or (.signature|published)))' "$record" >/dev/null ||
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

verify_detached_signature() {
    local ring=$1 signature=$2 artifact=$3 verifier
    verifier=$(command -v gpgv || command -v gpgv2) || die "missing gpgv"
    [[ $ring == /* && -f $ring ]] || die "trusted release keyring required"
    "$verifier" --status-fd 1 --keyring "$ring" "$signature" "$artifact" > "$tmp/sig-status"
    grep -q '^\[GNUPG:\] VALIDSIG ' "$tmp/sig-status" || die "missing valid release signature"
    if grep -Eq '^\[GNUPG:\] (EXPKEYSIG|EXPSIG|REVKEYSIG|KEYEXPIRED|SIGEXPIRED|BADSIG|ERRSIG) ' "$tmp/sig-status"; then die "expired or invalid signing key"; fi
}
