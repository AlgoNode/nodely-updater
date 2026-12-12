#!/bin/bash
# NodeUp autoattest: for each new upstream release, build the manifest with release-version.sh, publish it,
# check the mirror serves it, and propose it on the gate as an automated attester (proposeRelease).
# The optional vote and keeper passes use separate keys. See README.md.
set -euo pipefail
export LC_ALL=C
umask 077
root=$(cd -P -- "$(dirname -- "$0")/.." && pwd)
policy=$root/release-sources.json
propose_abi='proposeRelease(uint64,uint64,uint64,byte[32],byte[],uint8,byte[])void'
usage='Usage: autoattest.sh check|once|loop|status|health|critical SET VERSION'
build_timeout=10800 publish_timeout=600 goal_timeout=120 send_timeout=300 git_timeout=600

# One line per event: UTC time, event name, details. Control characters never reach the log.
log() { local line="$*"; printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${line//[$'\001'-$'\037']/ }" >&2; }
die() { log "stop $*"; exit 1; }
# Inside a set: log the error and end the set's subshell.
fail() { log "error set=$set $*"; exit 1; }
last_line() { { grep -v '^[[:space:]]*$' "$1" 2>/dev/null || :; } | tail -n 1 | cut -c1-300; }
sha() { openssl dgst -sha256 -binary | od -An -v -tx1 | tr -d ' \n'; }
unhex() { printf '%b' "$(printf '%s' "$1" | sed 's/../\\x&/g')"; }
b64hex() { printf '%s' "$1" | sed 's/../\\x&/g' | { IFS= read -r bytes || :; printf '%b' "$bytes"; } | openssl base64 -A; }
hexb64() { openssl base64 -A -d <<< "$1" | od -An -v -tx1 | tr -d ' \n'; }
# A 27-digit key that sorts versions numerically as strings.
vkey() { local a b c; IFS=. read -r a b c <<< "$1"; printf '%09d%09d%09d' "$((10#$a))" "$((10#$b))" "$((10#$c))"; }
epoch() { date -u +%s; }

# ---- configuration ----
state_config() {
    [[ -n ${AUTOATTEST_STATE:-} ]] || die "missing configuration: AUTOATTEST_STATE"
    st=$AUTOATTEST_STATE
    interval=${AUTOATTEST_INTERVAL:-300}
    [[ $interval =~ ^[1-9][0-9]{0,6}$ ]] || die "AUTOATTEST_INTERVAL must be a number of seconds"
}
check_signing_file() {
    local name=$1 file=${!1} mode
    [[ -f $file && -r $file && $(stat -Lc %s "$file") == 32 ]] || die "$name must be a readable algokey key file"
    mode=$(stat -Lc %a "$file") || die "cannot stat $name"
    if (( 8#$mode & 8#077 )); then die "$name must not be readable by group or others (mode $mode; run chmod 400)"; fi
}
check_keyring() (
    local dir expected actual
    dir=$(mktemp -d "$st/.verify.XXXXXXXX")
    trap 'rm -rf -- "$dir"' EXIT
    expected=$(jq -er '.algorand_keys | [.release[], .rpm[]] | sort | join(" ")' "$policy")
    actual=$(gpg --no-options --homedir "$dir" --no-autostart --batch --with-colons --show-keys "$ring" 2>"$dir/gpg.log" |
        awk -F: '$1=="pub" {primary=1} $1=="fpr" && primary {print $10; primary=0}' | sort | paste -sd ' ' -) ||
        die 'cannot inspect AUTOATTEST_KEYRING'
    [[ -n $expected && $actual == "$expected" ]] || die 'AUTOATTEST_KEYRING does not match the pinned Algorand fingerprints'
)
config() {
    local name missing=() s
    for name in AUTOATTEST_APP_ID AUTOATTEST_ALGOD_DIR AUTOATTEST_KEYFILE AUTOATTEST_STATE AUTOATTEST_FILES \
        AUTOATTEST_KEYRING AUTOATTEST_MIRROR_URL; do
        [[ -n ${!name:-} ]] || missing+=("$name")
    done
    [[ -n ${AUTOATTEST_PUBLISH_DIR:-}${AUTOATTEST_PUBLISH_CMD:-} ]] || missing+=('AUTOATTEST_PUBLISH_DIR or AUTOATTEST_PUBLISH_CMD')
    ((${#missing[@]} == 0)) || die "missing configuration: ${missing[*]}"
    state_config
    app=$AUTOATTEST_APP_ID algod_dir=$AUTOATTEST_ALGOD_DIR keyfile=$AUTOATTEST_KEYFILE files=$AUTOATTEST_FILES
    ring=$AUTOATTEST_KEYRING publish_dir=${AUTOATTEST_PUBLISH_DIR:-} publish_cmd=${AUTOATTEST_PUBLISH_CMD:-}
    tap=${AUTOATTEST_TAP:-$st/tap} brew_wait=${AUTOATTEST_BREW_WAIT:-21600}
    builder=${AUTOATTEST_BUILDER:-$root/release-version.sh}
    [[ $app =~ ^[1-9][0-9]{0,19}$ ]] || die "AUTOATTEST_APP_ID must be an application id"
    [[ -f $algod_dir/algod.net && -r $algod_dir/algod.net && -f $algod_dir/algod.token && -r $algod_dir/algod.token ]] ||
        die "AUTOATTEST_ALGOD_DIR needs readable algod.net and algod.token"
    [[ $(head -c 300 "$algod_dir/algod.net") =~ ^([A-Za-z0-9.-]+|\[[0-9A-Fa-f:]+\]):[0-9]{1,5}[[:space:]]*$ ]] ||
        die "AUTOATTEST_ALGOD_DIR/algod.net must hold host:port"
    check_signing_file AUTOATTEST_KEYFILE
    if [[ -n ${AUTOATTEST_KEEPER_KEYFILE:-} ]]; then
        check_signing_file AUTOATTEST_KEEPER_KEYFILE
        [[ ! $keyfile -ef $AUTOATTEST_KEEPER_KEYFILE ]] || die 'keeper and attester must use separate keys'
    fi
    [[ -d $st && -w $st ]] || die "AUTOATTEST_STATE must be a writable directory"
    [[ -d $files && -w $files ]] || die "AUTOATTEST_FILES must be a writable directory"
    [[ $ring == /* && -f $ring && -r $ring ]] || die "AUTOATTEST_KEYRING must be the absolute path of a readable keyring"
    [[ -z $publish_dir || ( -d $publish_dir && -w $publish_dir ) ]] || die "AUTOATTEST_PUBLISH_DIR must be a writable directory"
    [[ -z $publish_cmd || ( $publish_cmd == /* && -f $publish_cmd && -x $publish_cmd ) ]] ||
        die "AUTOATTEST_PUBLISH_CMD must be the absolute path of an executable"
    if [[ $publish_cmd -ef $root/autoattest/publish-s3.sh ]]; then
        "$root/autoattest/publish-s3.sh" --check || die 'invalid S3 publisher configuration'
    fi
    [[ $brew_wait =~ ^[0-9]{1,9}$ ]] || die "AUTOATTEST_BREW_WAIT must be a number of seconds"
    # Critical is per release. Never apply it to a whole feed.
    flags=${AUTOATTEST_FLAGS:-2}
    [[ $flags == auto || $flags =~ ^[02]$ ]] || die "AUTOATTEST_FLAGS must be 0 or 2 or auto. Use critical SET VERSION for one release"
    if [[ $flags == auto ]]; then flags=0; fi
    vote=${AUTOATTEST_VOTE:-0}
    if [[ ${AUTOATTEST_FLAGS:-} == auto && $vote != 1 ]]; then die 'auto flags require AUTOATTEST_VOTE=1'; fi
    keeper_interval=${AUTOATTEST_KEEPER_INTERVAL:-60}
    [[ $vote =~ ^[01]$ && ${AUTOATTEST_SETTLE:-1800} =~ ^[0-9]{1,8}$ &&
       ${AUTOATTEST_HOLD_FOR_FLAGS:-0} =~ ^(0|[1-9][0-9]{0,7})$ &&
       ${AUTOATTEST_SOURCE_DELAY_DAYS:-30} =~ ^[1-9][0-9]{0,3}$ && $keeper_interval =~ ^[1-9][0-9]{0,6}$ && ${AUTOATTEST_KEEPER_MAX_FEES:-100000} =~ ^[1-9][0-9]{0,9}$ ]] ||
        die "invalid vote, settlement or source delay, keeper interval or fee cap"
    if [[ -n ${AUTOATTEST_GITHUB_HEADER_FILE:-} ]]; then
        local header_file=$AUTOATTEST_GITHUB_HEADER_FILE
        [[ $header_file == /* && -f $header_file && -r $header_file && $(stat -c %a "$header_file") =~ ^[46]00$ ]] ||
            die 'AUTOATTEST_GITHUB_HEADER_FILE needs a private file with mode 0400 or 0600'
        awk 'NR != 1 || !/^Authorization: Bearer [A-Za-z0-9._-]+$/ {exit 1} END{if (NR!=1) exit 1}' "$header_file" ||
            die 'expected one GitHub Authorization header'
    fi
    [[ -f $builder && -x $builder ]] || die "release builder $builder is not executable"
    mirror=${AUTOATTEST_MIRROR_URL%/} mirror_proto='=https'
    if [[ ${AUTOATTEST_TEST_HTTP_MIRROR:-} == 1 ]]; then
        # Test only: a plain HTTP mirror on this host's loopback.
        [[ $mirror =~ ^http://(127\.0\.0\.1|localhost)(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?$ ]] ||
            die "AUTOATTEST_TEST_HTTP_MIRROR allows only http://127.0.0.1 or http://localhost"
        mirror_proto='=http'
    else
        [[ $mirror =~ ^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?$ ]] || die "AUTOATTEST_MIRROR_URL must be an https URL"
    fi
    local all want
    all=$(jq -r '.repositories|keys[]' "$policy")
    want=${AUTOATTEST_SETS:-$all}; want=${want//,/ }
    sets=()
    for s in $want; do
        grep -Fxq -- "$s" <<< "$all" || die "unknown set $s in AUTOATTEST_SETS; sets: $(tr '\n' ' ' <<< "$all")"
        sets+=("$s")
    done
    ((${#sets[@]})) || die "AUTOATTEST_SETS names no set"
    for name in goal algokey curl jq git openssl flock timeout python3; do
        command -v "$name" > /dev/null || die "missing tool $name"
    done
    if [[ -n ${AUTOATTEST_BUILDER:-} ]]; then
        log "test-builder path=$builder (AUTOATTEST_BUILDER is for tests only)"
    else
        check_keyring
    fi
}

# ---- algod and goal ----
# goal needs a writable data directory (goal.cache) and genesis.json even for --out files, and a kmd directory.
# The private copy holds only algod.net, algod.token and genesis.json. Its kmd directory names this process as
# kmd, so goal never starts kmd (the image has none) and any attempt to reach it fails on 127.0.0.1:1.
prepare_goal() {
    gd=$st/goal
    rm -rf -- "$gd"; mkdir -m 700 "$gd" "$gd/kmd"
    cp -- "$algod_dir/algod.net" "$algod_dir/algod.token" "$gd/"
    printf '127.0.0.1:1' > "$gd/kmd/kmd.net"; openssl rand -hex 32 > "$gd/kmd/kmd.token"; echo "$$" > "$gd/kmd/kmd.pid"
    local code
    code=$(algod_get /genesis "$gd/genesis.json") || { log "error algod unreachable at $(cat "$gd/algod.net")"; return 1; }
    [[ $code == 200 ]] || { log "error algod returned HTTP $code for /genesis"; return 1; }
    jq -e '.network|type=="string"' "$gd/genesis.json" > /dev/null || { log 'error algod gave no genesis'; return 1; }
    # Attester address from the key file; algokey prints the mnemonic on stdout, which is discarded.
    algokey export -f "$keyfile" -p "$gd/attester.pub" > /dev/null 2>&1 || { log 'error cannot read AUTOATTEST_KEYFILE with algokey'; return 1; }
    attester=$(head -c 58 "$gd/attester.pub")
    [[ $attester =~ ^[A-Z2-7]{58}$ ]] || { log 'error algokey gave no address'; return 1; }
}
g() { ALGORAND_DATA=$gd timeout "$goal_timeout" goal "$@" -k "$gd/kmd" 9>&-; }
# GET an algod path into a file and print the HTTP code. The token travels on stdin, never in argv.
algod_get() {
    local net
    net=$(head -n 1 "$gd/algod.net" | tr -d '[:space:]')
    printf 'X-Algo-API-Token: %s\n' "$(cat "$gd/algod.token")" |
        curl -q --globoff --proto '=http' -sS --connect-timeout 10 --max-time 30 --max-filesize 16777216 \
            --header @- -o "$2" -w '%{http_code}' -- "http://$net$1" 9>&-
}
gate_reserve() {
    local gd=$st/goal data=$st/work/gate-account.json tmp=$st/gate-reserve.tmp
    [[ $(algod_get "/v2/accounts/$gate_account?exclude=all" "$data") == 200 ]] || return 1
    jq -ce --argjson app "$app" '
      ((.amount | numbers) - (."min-balance" | numbers)) as $free |
      {app:$app, round:(.round | numbers), free:$free, low:($free < 5000000)}
    ' "$data" > "$tmp" || return 1
    mv -f "$tmp" "$st/gate-reserve.json" || return 1
    if jq -e '.low' "$st/gate-reserve.json" >/dev/null; then
        log "gate-low-reserve $(cat "$st/gate-reserve.json")"
    fi
}
# The 32-byte public key of an address (base32, checksum ignored).
address_hex() { printf '%s======' "$1" | base32 -d 2>/dev/null | head -c 32 | od -An -v -tx1 | tr -d ' \n'; }

# ---- GitHub releases ----
# The list URL and tag shape come from release_api in release-sources.json (…/releases/tags/v{version}-stable).
fetch_releases() {
    local api slug url tagpat code etag args=()
    rate_limited=false
    api=$(jq -er .release_api "$policy"); slug=$(jq -er --arg s "$set" '.repositories[$s].slug' "$policy")
    url="${api%%/tags/*}?per_page=30"; url=${url//\{repo\}/$slug}
    tagpat=${api##*/tags/}; tag_prefix=${tagpat%%\{version\}*}; tag_suffix=${tagpat#*\{version\}}
    if [[ -f $sd/etag && -f $sd/releases.json ]]; then args=(--header "If-None-Match: $(cat "$sd/etag")"); fi
    if [[ -n ${AUTOATTEST_GITHUB_HEADER_FILE:-} ]]; then
        [[ $url == https://api.github.com/repos/* ]] || fail 'refusing GitHub authorization for another origin'
        args+=(--header "@$AUTOATTEST_GITHUB_HEADER_FILE")
    fi
    code=$(curl -q --globoff --proto '=https' -sS --connect-timeout 12 --max-time 30 --max-filesize 8388608 \
        --header 'Accept: application/vnd.github+json' --header 'User-Agent: nodeup-autoattest' ${args[@]+"${args[@]}"} \
        -D "$w/headers" -o "$w/releases" -w '%{http_code}' -- "$url" 9>&-) || fail "GitHub release list unavailable: $url"
    case $code in
        304) log "release-list set=$set unchanged (HTTP 304, ETag reused)";;
        200)
            jq -e 'type=="array"' "$w/releases" > /dev/null || fail "GitHub release list is not a JSON array"
            etag=$(tr -d '\r' < "$w/headers" | awk 'tolower($1)=="etag:"{sub(/^[^:]*:[ \t]*/,""); e=$0} END{print e}')
            mv -f "$w/releases" "$sd/releases.json"
            if [[ $etag =~ ^(W/)?\"[!-~]{1,200}\"$ ]]; then printf '%s' "$etag" > "$sd/etag.tmp"; mv -f "$sd/etag.tmp" "$sd/etag"
            else rm -f "$sd/etag"; fi
            log "release-list set=$set fetched (HTTP 200)";;
        403|429) log "rate-limited set=$set GitHub answered HTTP $code; skipping this set for this pass"; rate_limited=true;;
        *) fail "GitHub release list answered HTTP $code";;
    esac
}
# The highest X.Y.Z among published releases (not draft, not prerelease) whose tag is exactly <prefix>X.Y.Z<suffix>.
latest_release() {
    jq -r --arg p "$tag_prefix" --arg s "$tag_suffix" '
      [.[] | select(type=="object" and .draft==false and .prerelease==false and (.tag_name|type)=="string")
       | .tag_name as $t | select(($t|startswith($p)) and ($t|endswith($s)) and ($t|length) > ($p|length)+($s|length))
       | ($t[($p|length):(($t|length)-($s|length))]) as $v
       | select($v|test("^(0|[1-9][0-9]{0,8})\\.(0|[1-9][0-9]{0,8})\\.(0|[1-9][0-9]{0,8})$"))
       | {v:$v, k:($v|split(".")|map(tonumber)), at:(.published_at // "")}]
      | max_by(.k) // empty | "\(.v) \(.at)"' "$sd/releases.json"
}
highest_done() {
    local f v best='' bk=''
    for f in "$sd"/done/*.json; do
        [[ -f $f ]] || continue
        v=$(basename "$f" .json)
        [[ $v =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
        if [[ -z $best || $(vkey "$v") > $bk ]]; then best=$v; bk=$(vkey "$v"); fi
    done
    printf '%s' "$best"
}

# ---- Homebrew tap ----
update_tap() {
    local remote branch
    remote=$(jq -er .homebrew.repository "$policy"); branch=$(jq -er .homebrew.branch "$policy")
    if [[ ! -d $tap/.git ]]; then
        [[ ! -e $tap ]] || fail "AUTOATTEST_TAP $tap exists and is not a git clone"
        timeout "$git_timeout" git -c http.followRedirects=false clone -q --no-tags --single-branch --branch "$branch" -- "$remote" "$tap" 9>&- \
            > "$w/git.log" 2>&1 || fail "cannot clone the Homebrew tap: $(last_line "$w/git.log")"
        git -C "$tap" remote set-url origin "$remote"
        log "tap-cloned set=$set from $remote"
    fi
    [[ $(git -C "$tap" remote get-url origin) == "$remote" ]] || fail "the tap origin is not $remote"
    timeout "$git_timeout" git -C "$tap" -c http.followRedirects=false fetch -q --no-tags --no-recurse-submodules "$remote" "refs/heads/$branch" 9>&- \
        > "$w/git.log" 2>&1 || fail "cannot fetch the Homebrew tap: $(last_line "$w/git.log")"
    git -C "$tap" checkout -q --force --detach FETCH_HEAD 9>&- > "$w/git.log" 2>&1 || fail "cannot check out the Homebrew tap: $(last_line "$w/git.log")"
}
# The version the committed formula installs: its version field, else the version in its url.
tap_version() {
    local recipe f ver url
    recipe=$(jq -er .homebrew.formula "$policy")
    f=$(git -C "$tap" show "HEAD:$recipe" 2>/dev/null) || return 0
    ver=$(sed -nE 's/^[[:space:]]*version[[:space:]]+"([^"]*)"[[:space:]]*$/\1/p' <<< "$f" | head -n 1)
    url=$(sed -nE 's/^[[:space:]]*url[[:space:]]+"([^"]*)"[[:space:]]*$/\1/p' <<< "$f" | head -n 1)
    if [[ -z $ver ]]; then ver=$(sed -nE 's/.*_([0-9]+\.[0-9]+\.[0-9]+)\.tar\.gz$/\1/p' <<< "$url"); fi
    printf '%s' "$ver"
}

# ---- one set ----
process_set() {
    local version published highest age tap_args=() proposal manifest count digests_hex masks_hex deposit call_fee major minor patch
    local expected code value box enc amount minimum fees need txid round src pending lastvalid now_round
    sd=$st/sets/$set w=$work/$set
    mkdir -p "$sd/done" "$sd/manifests" "$w"
    fetch_releases
    # Rate limited: neither failed nor successful (exit 75), so health turns red when it lasts.
    if [[ $rate_limited == true ]]; then note "rate-limited"; exit 75; fi
    [[ -f $sd/releases.json ]] || fail "no release list"
    read -r version published <<< "$(latest_release)" || :
    [[ -n ${version:-} ]] || fail "no published release with a ${tag_prefix}X.Y.Z${tag_suffix} tag"
    if [[ -f $sd/done/$version.json ]]; then
        log "already-done set=$set version=$version manifest=$(jq -r .manifest "$sd/done/$version.json")"
        note "already-done $version"; return 0
    fi
    if [[ -f $sd/conflict/$version.json ]]; then
        fail "proposal-conflict-known version=$version manifest=$(jq -r .manifest "$sd/conflict/$version.json"); delete $sd/conflict/$version.json to retry"
    fi
    if [[ ! -f $sd/pending/$version.json && ${AUTOATTEST_HOLD_FOR_FLAGS:-0} != 0 ]]; then
        [[ -n $published ]] || fail 'missing publication time'
        age=$(( $(epoch) - $(date -u -d "$published" +%s) ))
        if ((age < AUTOATTEST_HOLD_FOR_FLAGS)); then note "waiting for flags $version"; return 0; fi
    fi
    highest=$(highest_done)
    if [[ -n $highest && ! $(vkey "$version") > $(vkey "$highest") ]]; then
        fail "refusing version $version: not higher than $highest, already done for this set"
    fi
    # A send of this version that was never recorded (killed, timed out, not confirmed yet): settle it before
    # building again, because a new build can give another manifest and a second paid proposal of the version.
    pending=$sd/pending/$version.json
    if [[ -f $pending ]]; then
        manifest=$(jq -er .manifest "$pending"); digests_hex=$(jq -er .digests_hex "$pending")
        masks_hex=$(jq -er .masks_hex "$pending"); flags=$(jq -er .flags "$pending")
        count=$(jq -er .digests "$pending"); deposit=$(jq -er .deposit "$pending"); lastvalid=$(jq -er .last_valid "$pending")
        IFS=. read -r major minor patch <<< "$version"
        expected=$(printf '%016x%016x%016x%s%s' "$major" "$minor" "$patch" "$digests_hex" "$masks_hex")
        proposal_box
        if [[ $code == 200 ]]; then
            [[ $value == "$expected" ]] || conflict
            record "$version" "$manifest" "$count" "$deposit" '' '' 'found on chain after an unrecorded send'
            rm -f -- "$pending"
            log "already-proposed set=$set version=$version manifest=$manifest: the earlier send confirmed; recorded"
            note "already-proposed $version"; return 0
        fi
        code=$(algod_get /v2/status "$w/status.json") || fail "algod unreachable"
        [[ $code == 200 ]] || fail "algod answered HTTP $code for /v2/status"
        now_round=$(jq -er '."last-round"' "$w/status.json")
        if ((now_round <= lastvalid)); then
            log "pending set=$set version=$version manifest=$manifest: sent earlier and not on the gate yet; valid until round $lastvalid, now $now_round; not building again"
            note "pending $version"; return 0
        fi
        log "pending-expired set=$set version=$version manifest=$manifest: last valid round $lastvalid passed (now $now_round) without the proposal; building again"
        rm -f -- "$pending"
    fi
    log "release set=$set version=$version published=${published:-unknown}"

    # Homebrew: wait for the tap to name the version, up to AUTOATTEST_BREW_WAIT after publication.
    if jq -e --arg s "$set" '[.platforms|to_entries[]|select(.value[0]==$s and (.key|endswith("-brew")))]|length>0' "$policy" > /dev/null; then
        update_tap
        if [[ $(tap_version) == "$version" ]]; then
            tap_args=(--tap "$tap")
        else
            age=0; if [[ -n ${published:-} ]]; then age=$(( $(epoch) - $(date -u -d "$published" +%s 2>/dev/null || epoch) )); fi
            if ((age < brew_wait)); then
                log "waiting for the Homebrew tap set=$set version=$version tap=$(tap_version) age=${age}s wait=${brew_wait}s"
                note "waiting for the Homebrew tap $version"; return 0
            fi
            log "brew-timeout set=$set version=$version tap=$(tap_version) age=${age}s: building without the Homebrew keys"
        fi
    fi

    # Build: one files folder per version (node.tar.gz has the same name in every version).
    mkdir -p "$files/$version"; rm -rf -- "$w/out"
    log "build set=$set version=$version tap=$( ((${#tap_args[@]})) && echo yes || echo no)"
    timeout "$build_timeout" "$builder" "$version" --set "$set" --files "$files/$version" --output "$w/out" \
        --keyring "$ring" "${tap_args[@]}" --download 9>&- > "$w/build.out" 2> "$w/build.err" < /dev/null ||
        fail "build failed for $version: $(last_line "$w/build.err")"
    proposal=$(find "$w/out" -maxdepth 1 -name '*.proposal.json' -type f)
    [[ -n $proposal && $proposal != *$'\n'* ]] || fail "the build wrote no single proposal"
    manifest=$(jq -r .manifest "$proposal")
    [[ $manifest =~ ^[0-9a-f]{64}$ && -f $w/out/$manifest.json && $(sha < "$w/out/$manifest.json") == "$manifest" ]] ||
        fail "the build manifest is not named by its digest"
    jq -e --arg v "$version" --arg s "$set" '.version==$v and .set==$s and (.digests|type=="array" and length>=1 and length<=8 and (unique|length)==length
        and all(.[]; type=="string" and test("^[0-9a-f]{64}$")))' "$proposal" > /dev/null || fail "the build proposal does not match $set $version"
    count=$(jq -r '.digests|length' "$proposal"); digests_hex=$(jq -r '.digests|join("")' "$proposal")
    jq -e --argjson n "$count" '.masks|type=="array" and length==$n and all(.[]; type=="string" and test("^[0-9a-f]{16}$"))' \
        "$proposal" > /dev/null || fail "the build proposal has no platform mask per digest"
    masks_hex=$(jq -r '.masks|join("")' "$proposal")
    deposit=$((2500 + 400 * (58 + 40 * count)))
    [[ $(jq -r .deposit "$proposal") == "$deposit" ]] || fail "the build deposit is not $deposit"
    # The proposed version comes from the release tag, never typed by a person.
    IFS=. read -r major minor patch <<< "$version"
    jq -e --arg v "$version" '[.artifacts[].version]|unique==[$v]' "$w/out/$manifest.json" > /dev/null || fail "the manifest entries are not all $version"
    # The tag must match the version inside the signed packages: a deb is X.Y.Z, an rpm X.Y.Z-N.
    jq -e --arg v "$version" '[.artifacts|to_entries[]|select(.value|has("package_version"))
        | (if (.key|endswith("-rpm")) then "-[0-9]+" else "" end) as $tail
        | .value.package_version|type=="string" and test("^"+($v|gsub("\\.";"\\."))+$tail+"$")]|all' \
        "$w/out/$manifest.json" > /dev/null || fail "a signed package version in the manifest is not $version; not proposing"
    # Every algorand entry carries its upstream signature (release-version.sh accepts a missing .sig outside deb and rpm).
    if [[ $set == algorand ]]; then
        jq -e '.artifacts|length>0 and all(.[]; (.signature.sha256|type)=="string")' "$w/out/$manifest.json" > /dev/null ||
            fail "an entry of the algorand manifest has no upstream signature; not proposing"
    fi
    cp -f "$w/out/$manifest.json" "$sd/manifests/.$manifest.tmp"; mv -f "$sd/manifests/.$manifest.tmp" "$sd/manifests/$manifest.json"
    src=$sd/manifests/$manifest.json
    if [[ -f $sd/critical/$version ]]; then flags=$((flags | 1)); fi
    if [[ $vote == 1 ]]; then
        [[ -s $w/out/$manifest.upstream.json ]] || fail "build has no upstream record"
        flags=$(ALGORAND_DATA=$gd python3 "$root/autoattest/tiers.py" flags "$sd" "$proposal" "$flags" 9>&-) || fail "release classification failed"
        [[ $flags =~ ^[0-3]$ ]] || fail "invalid release classification"
        cp "$w/out/$manifest.upstream.json" "$sd/manifests/.$manifest.upstream.tmp"
        mv -f "$sd/manifests/.$manifest.upstream.tmp" "$sd/manifests/$manifest.upstream.json"
    fi
    log "built set=$set version=$version manifest=$manifest digests=$count flags=$flags deposit=$deposit"

    # Publish, then require the mirror to serve the exact bytes: no vote starts on a manifest nodes cannot fetch.
    if [[ -n $publish_dir ]]; then
        cp -f "$src" "$publish_dir/.$manifest.json.tmp"; chmod 644 "$publish_dir/.$manifest.json.tmp"
        mv -f "$publish_dir/.$manifest.json.tmp" "$publish_dir/$manifest.json"
    fi
    if [[ -n $publish_cmd ]]; then
        timeout "$publish_timeout" "$publish_cmd" "$src" 9>&- > "$w/publish.log" 2>&1 < /dev/null ||
            fail "publish command failed: $(last_line "$w/publish.log")"
    fi
    log "published set=$set manifest=$manifest${publish_dir:+ dir}${publish_cmd:+ cmd}"
    rm -f "$w/mirror.json"
    code=$(curl -q --globoff --proto "$mirror_proto" -sS --connect-timeout 12 --max-time 60 --max-filesize 4194304 \
        -o "$w/mirror.json" -w '%{http_code}' -- "$mirror/$manifest.json" 9>&- 2> "$w/mirror.err") || code=${code:-000}
    if [[ $code != 200 ]] || ! cmp -s "$w/mirror.json" "$src"; then
        fail "mirror-missing $mirror/$manifest.json (HTTP $code) does not serve the manifest bytes; not proposing"
    fi
    log "mirror-ok set=$set url=$mirror/$manifest.json"

    # An existing proposal of this manifest: equal means done, different is reported and not recorded.
    expected=$(printf '%016x%016x%016x%s%s' "$major" "$minor" "$patch" "$digests_hex" "$masks_hex")
    proposal_box
    if [[ $code == 200 ]]; then
        if [[ $value == "$expected" ]]; then
            record "$version" "$manifest" "$count" "$deposit" '' '' 'found on chain'
            log "already-proposed set=$set version=$version manifest=$manifest: the gate holds the expected proposal; recorded"
            note "already-proposed $version"; return 0
        fi
        conflict
    fi

    # Only an address in an automated attester slot proposes as automated = 1.
    attester_in_slot || fail "attester $attester is not in an automated attester slot of gate $app"
    local prior
    prior=$(ALGORAND_DATA=$gd python3 "$root/autoattest/tiers.py" matching-proposal "$version" "$digests_hex" "$flags" 9>&-) ||
        fail "cannot rule out an existing proposal for $version"
    if [[ -n $prior ]]; then
        fail "proposal-duplicate version=$version flags=$flags existing=$prior rebuilt=$manifest: same daemon digests, review before retrying"
    fi

    # [payment, proposeRelease], built as docs/GOVERNANCE.md "Propose a release" step 3, signed by algokey.
    rm -f "$w"/propose*
    g clerk send -f "$attester" -t "$gate_account" -a "$deposit" --out "$w/propose-pay.txn" > "$w/goal.log" 2>&1 ||
        fail "goal clerk send: $(last_line "$w/goal.log")"
    # Larger lists need extra budget for pairwise digest checks.
    call_fee=2000
    if ((count > 3)); then call_fee=4000; fi
    g app method --app-id "$app" --from "$attester" --box "b64:$box" --fee "$call_fee" --method "$propose_abi" \
        --arg "$major" --arg "$minor" --arg "$patch" --arg "$(jq -Rn --arg x "$(b64hex "$manifest")" '$x')" \
        --arg "$(jq -Rn --arg x "$(b64hex "$digests_hex")" '$x')" --arg "$flags" \
        --arg "$(jq -Rn --arg x "$(b64hex "$masks_hex")" '$x')" --out "$w/propose-call.txn" > "$w/goal.log" 2>&1 ||
        fail "goal app method: $(last_line "$w/goal.log")"
    cat "$w/propose-pay.txn" "$w/propose-call.txn" > "$w/propose.txn"
    g clerk group -i "$w/propose.txn" -o "$w/propose.grouped" > "$w/goal.log" 2>&1 || fail "goal clerk group: $(last_line "$w/goal.log")"
    g clerk inspect "$w/propose.grouped" > "$w/inspect.log" 2> /dev/null || fail "goal clerk inspect failed"
    fees=$(awk '$1=="\"fee\":"{gsub(/,/,"",$2); s+=$2} END{print s+0}' "$w/inspect.log")
    lastvalid=$(awk '$1=="\"lv\":"{gsub(/,/,"",$2); if ($2+0 > m) m=$2+0} END{print m+0}' "$w/inspect.log")
    ((lastvalid > 0)) || fail "cannot read the last valid round of the group"

    # The attester pays the deposit and both fees and keeps its minimum balance.
    code=$(algod_get "/v2/accounts/$attester?exclude=all" "$w/account.json") || fail "algod unreachable"
    [[ $code == 200 ]] || fail "algod answered HTTP $code for the attester account"
    amount=$(jq -er '.amount' "$w/account.json"); minimum=$(jq -er '."min-balance"' "$w/account.json")
    need=$((minimum + deposit + fees))
    ((amount >= need)) || fail "attester $attester has $amount microAlgo and cannot cover deposit $deposit + fees $fees + minimum $minimum = $need; fund it, nothing was sent"

    algokey sign -k "$keyfile" -t "$w/propose.grouped" -o "$w/propose.signed" 9>&- > "$w/sign.log" 2>&1 ||
        fail "algokey sign failed: $(last_line "$w/sign.log")"
    # Written before the send: a later pass settles this attempt instead of building and paying again.
    mkdir -p "$sd/pending"
    jq -n --arg v "$version" --arg m "$manifest" --arg d "$digests_hex" --arg k "$masks_hex" --argjson f "$flags" \
        --argjson n "$count" --argjson dep "$deposit" --argjson lv "$lastvalid" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '{version:$v,manifest:$m,digests_hex:$d,masks_hex:$k,flags:$f,digests:$n,deposit:$dep,last_valid:$lv,time:$t}' > "$sd/pending/.$version.tmp"
    mv -f "$sd/pending/.$version.tmp" "$pending"
    log "sending set=$set version=$version manifest=$manifest flags=$flags from=$attester deposit=$deposit fees=$fees last-valid=$lastvalid"
    ALGORAND_DATA=$gd timeout "$send_timeout" goal clerk rawsend --filename "$w/propose.signed" -k "$gd/kmd" 9>&- > "$w/send.log" 2>&1 ||
        fail "goal clerk rawsend: $(last_line "$w/send.log")"
    txid=$(awk '/^Raw transaction ID /{id=$4} END{print id}' "$w/send.log")
    [[ $txid =~ ^[A-Z2-7]{52}$ ]] || fail "no transaction id from goal clerk rawsend"
    code=$(algod_get "/v2/transactions/pending/$txid" "$w/confirmed.json") || fail "algod unreachable"
    round=$(jq -r '."confirmed-round" // 0' "$w/confirmed.json")
    [[ $code == 200 && $round =~ ^[1-9][0-9]*$ ]] || fail "proposeRelease $txid is not confirmed"
    proposal_box
    [[ $code == 200 && $value == "$expected" ]] || fail "proposal box after $txid is not the expected value: not recorded"
    record "$version" "$manifest" "$count" "$deposit" "$txid" "$round" proposed
    rm -f -- "$pending"
    log "proposed set=$set version=$version manifest=$manifest txid=$txid round=$round"
    note "proposed $version"
}
# The gate's proposal box p||manifest||flags: sets box, enc, code (200 or 404) and value (hex, empty when absent).
proposal_box() {
    box=$({ printf p; unhex "$manifest"; unhex "$(printf '%02x' "$flags")"; } | openssl base64 -A)
    enc=$(printf '%s' "$box" | jq -sRr @uri)
    value=''
    code=$(algod_get "/v2/applications/$app/box?name=b64:$enc" "$w/box.json") || fail "algod unreachable"
    if [[ $code == 200 ]]; then value=$(hexb64 "$(jq -r '.value // ""' "$w/box.json")"); return 0; fi
    [[ $code == 404 ]] || fail "algod answered HTTP $code for the proposal box"
}
# Another proposal of this manifest is on the gate: remember it, so later passes stop before building, and fail.
conflict() {
    mkdir -p "$sd/conflict"
    jq -n --arg v "$version" --arg m "$manifest" --arg e "$expected" --arg o "$value" \
        '{version:$v,manifest:$m,expected:$e,onchain:$o}' > "$sd/conflict/.$version.tmp"
    mv -f "$sd/conflict/.$version.tmp" "$sd/conflict/$version.json"
    fail "proposal-conflict manifest=$manifest expected=$expected onchain=$value: not recorded"
}
attester_in_slot() {
    local pk i
    pk=$(address_hex "$attester")
    [[ $(algod_get "/v2/applications/$app" "$w/app.json") == 200 ]] || return 1
    for i in 0 1 2 3 4; do
        [[ $(jq -r --arg k "$( { printf u; unhex "$(printf '%016x' "$i")"; } | openssl base64 -A)" \
            '[.params."global-state"[]?|select(.key==$k)|.value.bytes][0] // ""' "$w/app.json" | { IFS= read -r v || :; hexb64 "$v"; }) == "$pk" ]] && return 0
    done
    return 1
}
# Record a set and version as done: one JSON file written atomically.
record() {
    jq -n --arg set "$set" --arg v "$1" --arg m "$2" --argjson n "$3" --argjson d "$4" --arg tx "$5" --arg r "$6" --arg how "$7" \
        --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg app "$app" --argjson f "$flags" --arg digests "$digests_hex" --arg masks "$masks_hex" \
        '{set:$set,version:$v,manifest:$m,digests_hex:$digests,masks_hex:$masks,digests:$n,flags:$f,deposit:$d,app:($app|tonumber),txid:(if $tx=="" then null else $tx end),
          round:(if $r=="" then null else ($r|tonumber) end),how:$how,time:$t}' > "$sd/done/.$1.tmp"
    mv -f "$sd/done/.$1.tmp" "$sd/done/$1.json"
}
note() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" > "$sd/last.tmp"; mv -f "$sd/last.tmp" "$sd/last"; }

# ---- pass ----
run_pass() {
    local failed=() limited=() rc
    work=$st/work; rm -rf -- "$work"; mkdir -p "$work"
    log "pass-start sets=${sets[*]} app=$app"
    if ! prepare_goal; then
        failed=("${sets[@]}")
    else
        for set in "${sets[@]}"; do
            set +e
            (
                set -eE
                trap 'log "error set=$set unexpected failure at line $LINENO"' ERR
                process_set
            )
            rc=$?
            set -e
            # Keep watching previous votes if a newer build failed or a tag disappeared.
            if [[ $vote == 1 && $rc != 75 ]]; then
                ALGORAND_DATA=$gd python3 "$root/autoattest/tiers.py" vote "$st/sets/$set" 9>&- || rc=1
            fi
            if ((rc == 75)); then limited+=("$set"); elif ((rc != 0)); then failed+=("$set"); fi
        done
        if [[ -n ${AUTOATTEST_KEEPER_KEYFILE:-} ]]; then
            run_keeper || failed+=(keeper)
        elif ! gate_reserve; then
            log 'error reading gate reserve'
            failed+=(reserve)
        fi
    fi
    local now; now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    if ((${#failed[@]})); then
        printf '%s failed %s\n' "$now" "${failed[*]}" > "$st/last-pass.tmp"; mv -f "$st/last-pass.tmp" "$st/last-pass"
        log "pass-end failed=${failed[*]}"
        return 1
    fi
    if ((${#limited[@]})); then
        # Not a failure, not a success: last-success stays, so continuous rate limiting turns health red.
        printf '%s rate-limited %s\n' "$now" "${limited[*]}" > "$st/last-pass.tmp"; mv -f "$st/last-pass.tmp" "$st/last-pass"
        log "pass-end ok rate-limited=${limited[*]}"
        return 0
    fi
    printf '%s ok\n' "$now" > "$st/last-pass.tmp"; mv -f "$st/last-pass.tmp" "$st/last-pass"
    printf '%s %s\n' "$(epoch)" "$now" > "$st/last-success.tmp"; mv -f "$st/last-success.tmp" "$st/last-success"
    log "pass-end ok"
}
run_keeper() {
    if ! gate_reserve; then
        printf '%s failed reading gate reserve\n' "$(epoch)" > "$st/keeper-health"
        return 1
    fi
    if ALGORAND_DATA=$st/goal python3 "$root/autoattest/tiers.py" keeper 9>&- 2> "$st/keeper-error"; then
        printf '%s ok (automatic rebooking disabled without evidence)\n' "$(epoch)" > "$st/keeper-health"
    else
        cat "$st/keeper-error" >&2
        printf '%s failed %s\n' "$(epoch)" "$(last_line "$st/keeper-error")" > "$st/keeper-health"
        return 1
    fi
}
lock() {
    exec 9>> "$st/lock"
    flock -n 9 || die "another autoattest instance holds $st/lock"
}
start() {
    config
    # TMPDIR and, when HOME is not writable (the image), HOME live in the state folder.
    export TMPDIR=${TMPDIR:-$st/tmp}
    if [[ -z ${HOME:-} || ! -d $HOME || ! -w $HOME ]]; then export HOME=$st/home; fi
    mkdir -p "$TMPDIR" "$st/sets" "$HOME" 2> /dev/null || :
    [[ -d $TMPDIR && -w $TMPDIR ]] || die "TMPDIR $TMPDIR is not a writable directory"
    [[ -d $HOME && -w $HOME ]] || die "HOME $HOME is not a writable directory"
    lock
    gate_account=$(python3 "$root/autoattest/tiers.py" gate-account 9>&-) || die "cannot derive account of gate $app"
    [[ $gate_account =~ ^[A-Z2-7]{58}$ ]] || die "invalid account of gate $app"
    printf '%s\n' "$(epoch)" > "$st/started"
}

if [[ $# == 3 && $1 == critical ]]; then
    state_config
    [[ $3 =~ ^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$ ]] || die 'expected version X.Y.Z'
    jq -e --arg s "$2" '.repositories|has($s)' "$policy" >/dev/null || die 'unknown repository'
    sd=$st/sets/$2
    [[ ! -e $sd/done/$3.json && ! -e $sd/pending/$3.json ]] || die 'already proposed or pending'
    mkdir -p "$sd/critical"
    touch "$sd/critical/$3"
    log "critical requested set=$2 version=$3"
    exit 0
fi
[[ $# -eq 1 ]] || die "$usage"
case $1 in
    check)
        [[ -z ${AUTOATTEST_BUILDER:-}${AUTOATTEST_TEST_HTTP_MIRROR:-} ]] || die 'unset test overrides for a fleet check'
        config
        keeper=off
        if [[ -n ${AUTOATTEST_KEEPER_KEYFILE:-} ]]; then keeper=on; fi
        echo "configuration ok app=$app sets=${sets[*]} vote=$vote keeper=$keeper (offline, no signing or publishing)";;
    once) start; run_pass;;
    loop)
        start
        while true; do
            set +e; (run_pass); set -e
            remaining=$interval
            while [[ -n ${AUTOATTEST_KEEPER_KEYFILE:-} ]] && ((remaining > keeper_interval)); do
                sleep "$keeper_interval" 9>&-
                remaining=$((remaining - keeper_interval))
                run_keeper || log 'keeper failed'
            done
            sleep "$remaining" 9>&-
        done;;
    status)
        state_config
        if [[ -f $st/gate-reserve.json ]]; then echo "gate-reserve $(cat "$st/gate-reserve.json")"; fi
        if [[ -f $st/keeper-health ]]; then echo "keeper $(cat "$st/keeper-health")"; fi
        if [[ -f $st/last-pass ]]; then echo "last-pass $(cat "$st/last-pass")"; else echo 'last-pass none'; fi
        if [[ -f $st/last-success ]]; then echo "last-success $(cut -d' ' -f2 "$st/last-success")"; else echo 'last-success none'; fi
        for d in "$st"/sets/*/; do
            [[ -d $d ]] || continue
            set=$(basename "$d") sd=${d%/}
            v=$(highest_done)
            if [[ -n $v ]]; then
                jq -r '"set \(.set) version \(.version) manifest \(.manifest) txid \(.txid // "-") round \(.round // "-") \(.how) at \(.time)"' "$sd/done/$v.json"
            else echo "set $set version none"; fi
            if [[ -f $sd/last ]]; then echo "set $set last $(cat "$sd/last")"; fi
            for c in "$sd"/conflict/*.json; do
                [[ -f $c ]] || continue
                jq -r --arg s "$set" --arg f "$c" '"set \($s) conflict version \(.version) manifest \(.manifest): delete \($f) to retry"' "$c"
            done
            for c in "$sd"/pending/*.json; do
                [[ -f $c ]] || continue
                jq -r --arg s "$set" '"set \($s) pending version \(.version) manifest \(.manifest) last-valid \(.last_valid)"' "$c"
            done
        done;;
    health)
        state_config
        if [[ -f $st/gate-reserve.json ]] &&
           ! jq -e '.low == false' "$st/gate-reserve.json" >/dev/null; then
            echo "unhealthy: gate-low-reserve $(cat "$st/gate-reserve.json")"
            exit 1
        fi
        if [[ -n ${AUTOATTEST_KEEPER_KEYFILE:-} && -f $st/keeper-health ]] && grep -q failed "$st/keeper-health"; then exit 1; fi
        if [[ ${AUTOATTEST_VOTE:-0} == 1 ]]; then
            for alarm in "$st"/sets/*/source-overdue; do
                if [[ -f $alarm ]]; then echo "unhealthy: source-overdue $alarm"; exit 1; fi
            done
        fi
        since=0
        if [[ -f $st/last-success ]]; then since=$(cut -d' ' -f1 "$st/last-success"); fi
        if [[ -f $st/started ]] && (( $(cat "$st/started") > since )); then since=$(cat "$st/started"); fi
        age=$(( $(epoch) - since ))
        if ((age > 3 * interval)); then echo "unhealthy: no successful pass for ${age}s (limit $((3 * interval))s)"; exit 1; fi
        echo "healthy: ${age}s since the last successful pass or start";;
    *) die "$usage";;
esac
