#!/bin/bash
# autoattest service checks.
#   bash tests/autoattest.sh             offline: stubbed GitHub, mirror, algod, goal and builder
#   bash tests/autoattest.sh ledger      private ledger: the real gate, goal and algokey, a fake builder
#   bash tests/autoattest.sh container IMAGE
#                                        one real pass in the image against a private ledger; needs
#                                        AUTOATTEST_RUN_FILES (the version's official files), AUTOATTEST_RUN_KEYRING,
#                                        AUTOATTEST_RUN_TAP and AUTOATTEST_RUN_VERSION
set -Eeuo pipefail
export LC_ALL=C
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
mode=${1:-offline}
script=$root/autoattest/autoattest.sh
die() { echo "FAIL $*" >&2; exit 1; }
trap 'echo "autoattest test failed at line $LINENO" >&2' ERR
tmp=$(mktemp -d)
holders=()
cleanup() {
    local p
    for p in "${holders[@]}"; do kill "$p" 2> /dev/null || :; done
    if [[ -n ${ALGORAND_DATA:-} && -d ${ALGORAND_DATA:-} ]]; then goal network stop -r "$tmp/lab/network" > /dev/null 2>&1 || :; fi
    chmod -R u+w "$tmp" 2> /dev/null || :
    rm -rf -- "$tmp"
}
trap cleanup EXIT
hash_text() { printf '%s' "$1" | openssl dgst -sha256 -r | cut -c1-64; }
hex2b64() { printf '%s' "$1" | sed 's/../\\x&/g' | { IFS= read -r bytes || :; printf '%b' "$bytes"; } | openssl base64 -A; }

# Fake release-version.sh (AUTOATTEST_BUILDER is for tests only): records its arguments and writes one manifest
# and its proposal.json for the version and set. FAKE_DIGESTS digests; FAKE_SALT changes the manifest bytes;
# FAKE_PKG_VERSION is the package version of the first (deb) entry; FAKE_NO_SIG drops its signature;
# FAKE_BUILDER_SLEEP makes it sleep (its PID in FAKE_BUILDER_PIDFILE) instead of building.
cat > "$tmp/builder" <<'SH'
#!/bin/bash
set -euo pipefail
echo "$*" >> "$FAKE_BUILDER_LOG"
v=$1; shift; s='' out=''
while (($#)); do case $1 in --set) s=$2; shift 2;; --output) out=$2; shift 2;; --download) shift;; *) shift 2;; esac; done
if [[ -n ${FAKE_BUILDER_FAIL:-} ]]; then echo 'release.sh failed for linux-amd64-deb' >&2; exit 1; fi
if [[ -n ${FAKE_BUILDER_SLEEP:-} ]]; then echo "$$" > "$FAKE_BUILDER_PIDFILE"; exec sleep "$FAKE_BUILDER_SLEEP"; fi
d=(); for ((i = 0; i < ${FAKE_DIGESTS:-2}; i++)); do d+=("$(printf 'algod %s %s %d' "$s" "$v" "$i" | openssl dgst -sha256 -r | cut -c1-64)"); done
mapfile -t d < <(printf '%s\n' "${d[@]}" | sort)
if [[ -n ${FAKE_DUPLICATE:-} ]]; then d[1]=${d[0]}; fi
mkdir -p "$out"
jq -n --arg v "$v" --arg s "$s" --arg salt "${FAKE_SALT:-}" --arg pv "${FAKE_PKG_VERSION:-$v}" --arg nosig "${FAKE_NO_SIG:-}" '{schema:1,artifacts:([$ARGS.positional|to_entries[]|
  {key:("k\(.key)-\($s)"+(if .key==0 then "-deb" else "" end)),value:({version:$v,channel:"stable",algod_sha256:.value,salt:$salt,sha256:.value,urls:[("https://example.invalid/"+.value)]}
   +(if .key==0 then {package_version:$pv} else {} end)
   +(if .key==0 and $nosig!="" then {} else {signature:{sha256:.value,urls:[("https://example.invalid/"+.value)]}} end))}]|from_entries)}' --args "${d[@]}" > "$out/m"
m=$(openssl dgst -sha256 -r "$out/m" | cut -c1-64); mv "$out/m" "$out/$m.json"
IFS=. read -r a b c <<< "$v"
jq -n --arg v "$v" --arg s "$s" --arg m "$m" --argjson a "$a" --argjson b "$b" --argjson c "$c" --argjson n "${#d[@]}" \
  --argjson k "$(for ((i = 0; i < ${#d[@]}; i++)); do printf '"%016x"' $((1 << i)); done | jq -s .)" \
  '{version:$v,major:$a,minor:$b,patch:$c,set:$s,manifest:$m,digests:$ARGS.positional,masks:$k,deposit:(2500+400*(58+40*$n))}' --args "${d[@]}" \
  > "$out/$m.proposal.json"
if [[ ${AUTOATTEST_VOTE:-0} == 1 ]]; then
    # Give the watcher local files matching the fake manifest. The test gpgv
    # below checks that it is actually called on those cached bytes.
    mkdir -p "$AUTOATTEST_FILES/$v"
    for ((i = 0; i < ${FAKE_DIGESTS:-2}; i++)); do
        data="algod $s $v $i"
        file=$AUTOATTEST_FILES/$v/$(printf '%s' "$data" | openssl dgst -sha256 -r | cut -c1-64)
        printf '%s' "$data" > "$file"
        cp "$file" "$file.sig"
    done
    jq -n --arg tag "v$v-stable" '{tag_name:$tag,draft:false,prerelease:false,published_at:"2020-01-01T00:00:00Z",
      assets:[$ARGS.positional[]|{state:"uploaded",browser_download_url:("https://example.invalid/"+.),digest:("sha256:"+.)}]}' \
      --args "${d[@]}" > "$out/$m.upstream.json"
    cp "$out/$m.upstream.json" "$stub/fresh.json"
fi
echo "version $v"; echo "set $s"; echo "manifest $m"
SH
chmod +x "$tmp/builder"
export FAKE_BUILDER_LOG=$tmp/builder.log
# What the fake builder gives for a version and set: "manifest-hex digest-hex...".
fake_build() {
    local dir; dir=$(mktemp -d "$tmp/fake.XXXXXX")
    FAKE_BUILDER_LOG=/dev/null "$tmp/builder" "$1" --set "$2" --output "$dir" > /dev/null
    jq -r '[.manifest] + .digests | join(" ")' "$dir"/*.proposal.json
}
builds() { if [[ -f $FAKE_BUILDER_LOG ]]; then wc -l < "$FAKE_BUILDER_LOG"; else echo 0; fi; }

# GitHub and mirror stubs: an exported curl that autoattest.sh inherits, as tests/sources.sh stubs the network.
# The release list of repository owner/name is $stub/releases-owner_name.json; its ETag is its SHA-256.
# $stub/code forces a status. The mirror https://mirror.test/m serves $stub/mirror. With STUB_ALGOD, the
# algod at 127.0.0.1:1 is stubbed too; otherwise loopback requests go to the real curl.
stub=$tmp/stub; mkdir -p "$stub/mirror" "$stub/boxes"
export stub
curl() {
    local last=${*: -1}
    if [[ -n ${FAKE_READBACK:-} && $last == http://127.0.0.1:*/v2/applications/*/box\?name=* ]]; then
        local status
        status=$(command curl "$@") || return 1
        while [[ $1 != -o ]]; do shift; done
        if [[ $status == 200 ]]; then printf '{"value":"YmFk"}' > "$2"; fi
        printf '%s' "$status"
        return
    fi
    if [[ -z ${STUB_ALGOD:-} && $last == http://127.0.0.1:* ]]; then command curl "$@"; return; fi
    local out=/dev/null hdr=/dev/null u='' inm='' line code=200 f etag name slug hex
    while (($#)); do
        case $1 in
            -o) out=$2; shift 2;; -D) hdr=$2; shift 2;; -w) shift 2;;
            --header) if [[ $2 == @- ]]; then IFS= read -r line || :; else line=$2; fi
                if [[ -n ${AUTOATTEST_GITHUB_HEADER_FILE:-} && $line == "@$AUTOATTEST_GITHUB_HEADER_FILE" ]]; then
                    echo "$last" >> "$stub/auth-used"
                fi
                if [[ $line == If-None-Match:* ]]; then inm=${line#If-None-Match: }; fi; shift 2;;
            --) u=$2; break;;
            *) shift;;
        esac
    done
    echo "$u inm=${inm:-none}" >> "$stub/calls"
    case $u in
        https://api.github.com/repos/*/releases\?per_page=30)
            slug=${u#https://api.github.com/repos/}; slug=${slug%/releases*}; f=$stub/releases-${slug//\//_}.json
            etag="W/\"$(openssl dgst -sha256 -r "$f" | cut -c1-64)\""
            if [[ -f $stub/code ]]; then code=$(cat "$stub/code"); echo '{"message":"rate limit"}' > "$out"
            elif [[ $inm == "$etag" ]]; then code=304; : > "$out"
            else cp "$f" "$out"; fi
            printf 'HTTP/2 %s\r\netag: %s\r\nx-ratelimit-remaining: 59\r\n\r\n' "$code" "$etag" > "$hdr";;
        https://mirror.test/m/*)
            name=${u##*/}
            if [[ -f $stub/mirror/$name ]]; then cp "$stub/mirror/$name" "$out"; else code=404; echo 'not found' > "$out"; fi;;
        http://127.0.0.1:1/genesis) echo '{"network":"stubnet","id":"v1"}' > "$out";;
        http://127.0.0.1:1/v2/accounts/*\?exclude=all)
            printf '{"amount":7000000,"min-balance":%s,"round":17}' "${STUB_MINIMUM:-2000000}" > "$out";;
        http://127.0.0.1:1/v2/applications/*/box\?name=b64:*)
            hex=$(printf '%b' "${u##*name=b64:}" | sed 's/%2B/+/g;s/%2F/\//g;s/%3D/=/g' | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n')
            if [[ -f $stub/boxes/${hex#70} ]]; then jq -n --arg v "$(cat "$stub/boxes/${hex#70}")" '{value:$v}' > "$out"
            else code=404; echo '{"message":"box not found"}' > "$out"; fi;;
        *) printf '000'; return 7;;
    esac
    printf '%s' "$code"
}
export -f curl
# The proposal box value of a fake build, base64, written where the algod stub serves it: box name p||manifest||flags
# (SEED_FLAGS, default 2 as the service), value version, digests and the fake builder's masks (bit i for digest i).
seed_box() {
    local manifest=$1; shift
    local v=$1 a b c d all='' i; shift
    IFS=. read -r a b c <<< "$v"
    for d; do all+=${d// /}; done
    { printf '%016x%016x%016x%s' "$a" "$b" "$c" "$all"; for ((i = 0; i < ${#all} / 64; i++)); do printf '%016x' $((1 << i)); done; } |
        sed 's/../\\x&/g' | { IFS= read -r bytes || :; printf '%b' "$bytes"; } | openssl base64 -A > "$stub/boxes/$manifest$(printf %02x "${SEED_FLAGS:-2}")"
}
releases() {
    local file=$stub/releases-$1.json; shift
    jq -n '$ARGS.positional|map(split(" ")|{tag_name:.[0],draft:(.[1]=="draft"),prerelease:(.[1]=="pre"),published_at:.[2]})' --args "$@" > "$file"
}
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
old=$(iso $(($(date -u +%s) - 400000)))

# Common configuration; each scenario gets its own state directory.
mkdir -p "$tmp/algod" "$tmp/files"
printf '127.0.0.1:1' > "$tmp/algod/algod.net"; printf 'a0%062d' 7 > "$tmp/algod/algod.token"
head -c 32 /dev/zero > "$tmp/attester.key"; : > "$tmp/ring.gpg"
export AUTOATTEST_APP_ID=1234 AUTOATTEST_ALGOD_DIR=$tmp/algod AUTOATTEST_KEYFILE=$tmp/attester.key AUTOATTEST_FILES=$tmp/files \
    AUTOATTEST_KEYRING=$tmp/ring.gpg AUTOATTEST_MIRROR_URL=https://mirror.test/m AUTOATTEST_PUBLISH_DIR=$stub/mirror \
    AUTOATTEST_BUILDER=$tmp/builder
fresh() { AUTOATTEST_STATE=$tmp/state-$1; mkdir -p "$AUTOATTEST_STATE"; export AUTOATTEST_STATE; }
# Run a command; keep its output in $tmp/out.
ok() { "$@" > "$tmp/out" 2>&1 || { cat "$tmp/out" >&2; die "expected success: $*"; }; }
no() { if "$@" > "$tmp/out" 2>&1; then cat "$tmp/out" >&2; die "expected failure: $*"; fi; }
has() { grep -Fq -- "$1" "$tmp/out" || { cat "$tmp/out" >&2; die "missing output: $1"; }; }
lacks() { if grep -Fq -- "$1" "$tmp/out"; then cat "$tmp/out" >&2; die "unexpected output: $1"; fi; }

# git: clone and fetch of the policy tap URL go to a local origin; everything else is the real git.
REAL_GIT=$(type -P git); mkdir -p "$tmp/stubbin"
cat > "$tmp/stubbin/git" <<'SH'
#!/bin/bash
a=() net=false
for x; do [[ $x == clone || $x == fetch ]] && net=true; done
for x; do [[ $net == true && $x == https://github.com/algorandfoundation/homebrew-node.git ]] && x=$TAP_ORIGIN; a+=("$x"); done
exec "$REAL_GIT" "${a[@]}"
SH
chmod +x "$tmp/stubbin/git"
export REAL_GIT TAP_ORIGIN=$tmp/tap-origin PATH=$tmp/stubbin:$PATH GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

offline() {
    # Offline goal and algokey: goal must never run here; algokey gives a fixed attester address.
    cat > "$tmp/stubbin/goal" <<'SH'
#!/bin/bash
echo "goal $*" >> "$stub/goal-calls"
exit 1
SH
    cat > "$tmp/stubbin/algokey" <<'SH'
#!/bin/bash
[[ $1 == export && $4 == -p ]] || exit 1
printf '%s' AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAY5HFKQ > "$5"
SH
    chmod +x "$tmp/stubbin/goal" "$tmp/stubbin/algokey"
    export STUB_ALGOD=1
    local fw=GalaxyPay_go-algo-win al=algorand_go-algorand manifest digests m2 d2

    # Missing configuration: every required variable is named, nothing runs.
    fresh config
    no env -u AUTOATTEST_APP_ID -u AUTOATTEST_ALGOD_DIR -u AUTOATTEST_KEYFILE -u AUTOATTEST_STATE -u AUTOATTEST_FILES \
        -u AUTOATTEST_KEYRING -u AUTOATTEST_MIRROR_URL -u AUTOATTEST_PUBLISH_DIR "$script" once
    has 'missing configuration: AUTOATTEST_APP_ID AUTOATTEST_ALGOD_DIR AUTOATTEST_KEYFILE AUTOATTEST_STATE AUTOATTEST_FILES AUTOATTEST_KEYRING AUTOATTEST_MIRROR_URL AUTOATTEST_PUBLISH_DIR or AUTOATTEST_PUBLISH_CMD'
    no env -u AUTOATTEST_MIRROR_URL "$script" once; has 'missing configuration: AUTOATTEST_MIRROR_URL'
    lacks 'AUTOATTEST_APP_ID'
    no env AUTOATTEST_MIRROR_URL=http://mirror.test/m "$script" once; has 'AUTOATTEST_MIRROR_URL must be an https URL'
    no env AUTOATTEST_MIRROR_URL=http://mirror.test/m AUTOATTEST_TEST_HTTP_MIRROR=1 "$script" once
    has 'AUTOATTEST_TEST_HTTP_MIRROR allows only http://127.0.0.1 or http://localhost'
    no env AUTOATTEST_SETS=other "$script" once; has 'unknown set other in AUTOATTEST_SETS'
    no env AUTOATTEST_APP_ID=x "$script" once; has 'AUTOATTEST_APP_ID must be an application id'
    # Binary-only (4 and up) needs an admin seat; the service only proposes with flags 0 to 3.
    for f in 1 3 4 5 7 x; do no env AUTOATTEST_FLAGS=$f "$script" once; has 'AUTOATTEST_FLAGS must be 0 or 2'; done
    no env -u AUTOATTEST_STATE "$script" status; has 'missing configuration: AUTOATTEST_STATE'
    cp "$tmp/attester.key" "$tmp/open.key"; chmod 644 "$tmp/open.key"
    no env AUTOATTEST_KEYFILE="$tmp/open.key" "$script" once
    has 'AUTOATTEST_KEYFILE must not be readable by group or others (mode 644; run chmod 400)'
    [[ ! -e $stub/calls && $(builds) == 0 ]] || die "a refused configuration made a call"
    echo "PASS missing or invalid configuration stops before any call, naming each missing variable; an open key file is refused"

    # A fleet check can run before funding or enrolment. Use synthetic metadata
    # for the public keyring and fail if either signing tool is invoked.
    mkdir "$tmp/verify"
    cat > "$tmp/verify/gpg" <<'SH'
#!/bin/bash
[[ $* == *--show-keys* ]] || exit 1
cat "${*: -1}"
SH
    cp "$tmp/stubbin/goal" "$tmp/verify/algokey"
    chmod +x "$tmp/verify/"*
    jq -r '.algorand_keys[][] | "pub:::::::::\nfpr:::::::::"+. + ":"' "$root/release-sources.json" > "$tmp/public"
    head -c 32 /dev/zero > "$tmp/keeper"
    local check=(env -u AUTOATTEST_BUILDER PATH="$tmp/verify:$PATH" AUTOATTEST_KEYRING="$tmp/public")
    no "$script" check; has 'unset test overrides'
    ok "${check[@]}" "$script" check; has 'vote=0 keeper=off'
    ok "${check[@]}" AUTOATTEST_VOTE=1 AUTOATTEST_KEEPER_KEYFILE="$tmp/keeper" "$script" check
    has 'vote=1 keeper=on'; has 'offline, no signing or publishing'
    no "${check[@]}" AUTOATTEST_KEEPER_KEYFILE="$tmp/attester.key" "$script" check
    has 'keeper and attester must use separate keys'
    no "${check[@]}" AUTOATTEST_PUBLISH_CMD="$root/autoattest/publish-s3.sh" "$script" check
    has 'invalid S3 publisher configuration'
    printf 'pub:::::::::\nfpr:::::::::extra:\n' >> "$tmp/public"
    no "${check[@]}" "$script" check; has 'does not match the pinned Algorand fingerprints'
    [[ ! -e $stub/calls && ! -e $stub/goal-calls && $(builds) == 0 && -z $(ls -A "$AUTOATTEST_STATE") ]] ||
        die 'fleet check made a call or changed persistent state'
    echo 'PASS offline fleet validation without publication, signing, network or persistent state'

    # Selection: drafts, prereleases and other tag shapes are ignored; the highest X.Y.Z wins, not the first.
    export AUTOATTEST_SETS=func-windows
    releases "$fw" "v5.0.5-stable x $old" "v9.0.0-stable draft $old" "v8.0.0-stable pre $old" "v7.0.0-beta x $old" \
        "v6.0.0 x $old" "x5.9.0-stable x $old" "v5.8.0-stable-1 x $old" "v05.7.0-stable x $old" "v5.6-stable x $old" \
        "v5.1.1-stable x $old" "v5.1.0-stable x $old"
    read -r manifest digests <<< "$(fake_build 5.1.1 func-windows)"
    seed_box "$manifest" 5.1.1 "$digests"
    fresh select
    printf 'Authorization: Bearer test_token\n' > "$tmp/gh"
    chmod 600 "$tmp/gh"
    ok env AUTOATTEST_GITHUB_HEADER_FILE="$tmp/gh" "$script" once
    [[ $(cat "$stub/auth-used") == 'https://api.github.com/repos/GalaxyPay/go-algo-win/releases?per_page=30' ]] ||
        die "GitHub token was not limited to the API"
    lacks test_token
    printf 'Other: injected\n' >> "$tmp/gh"
    cp "$tmp/out" "$tmp/select.log"
    no env AUTOATTEST_GITHUB_HEADER_FILE="$tmp/gh" "$script" once
    has "expected one GitHub Authorization header"
    mv "$tmp/select.log" "$tmp/out"
    [[ $(builds) == 1 && $(cat "$FAKE_BUILDER_LOG") == "5.1.1 --set func-windows --files $tmp/files/5.1.1 --output $AUTOATTEST_STATE/work/func-windows/out --keyring $tmp/ring.gpg --download" ]] ||
        die "unexpected build: $(cat "$FAKE_BUILDER_LOG")"
    has "release set=func-windows version=5.1.1"
    has "already-proposed set=func-windows version=5.1.1 manifest=$manifest"
    jq -e --arg m "$manifest" '.version=="5.1.1" and .manifest==$m and .how=="found on chain" and .txid==null' \
        "$AUTOATTEST_STATE/sets/func-windows/done/5.1.1.json" > /dev/null || die "done record"
    cmp -s "$stub/mirror/$manifest.json" "$AUTOATTEST_STATE/sets/func-windows/manifests/$manifest.json" || die "published bytes"
    grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z pass-end ok$' "$tmp/out" || die "log line format"
    grep -q 'box?name=' "$stub/calls" || die "the pass did not reach algod"
    lacks "$(cat "$tmp/algod/algod.token")"
    ok "$script" status
    has "set func-windows version 5.1.1 manifest $manifest txid - round - found on chain"
    has 'last-pass '
    echo "PASS the highest published vX.Y.Z-stable is selected; draft, prerelease and other tag shapes are ignored"
    ok "$script" health

    # ETag: the second pass sends If-None-Match, gets 304 and does nothing more.
    etag=$(cat "$AUTOATTEST_STATE/sets/func-windows/etag")
    ok "$script" once
    [[ $(grep -c 'api.github.com' "$stub/calls") == 2 && $(grep 'api.github.com' "$stub/calls" | tail -n 1) == *"inm=$etag" ]] ||
        die "no conditional request"
    has 'unchanged (HTTP 304, ETag reused)'; has 'already-done set=func-windows version=5.1.1'
    [[ $(builds) == 1 ]] || die "a done version was built again"
    echo "PASS the stored ETag is reused: HTTP 304, no build, the done version is skipped"

    ok env STUB_MINIMUM=2000001 "$script" once; has 'gate-low-reserve'
    no "$script" health; has 'gate-low-reserve'
    ok "$script" status; has '"free":4999999'
    echo "PASS reserve health includes proposal-only passes and subtracts minimum balance"

    # A lower version than one already done is refused.
    releases "$fw" "v5.0.5-stable x $old"
    no "$script" once
    has 'refusing version 5.0.5: not higher than 5.1.1, already done for this set'
    [[ $(builds) == 1 ]] || die "a lower version was built"
    echo "PASS a version lower than the highest done one is refused"

    # 403 and 429: logged, the set is skipped, the pass does not fail but is not a success either.
    releases "$al" "v5.1.1-stable x $old"
    for code in 403 429; do
        fresh "limit-$code"; echo "$code" > "$stub/code"
        echo "$(( $(date -u +%s) - 10000 )) stale" > "$AUTOATTEST_STATE/last-success"
        ok env AUTOATTEST_SETS='algorand,func-windows' "$script" once
        has 'pass-start sets=algorand func-windows'
        has "rate-limited set=func-windows GitHub answered HTTP $code; skipping this set for this pass"
        has 'pass-end ok rate-limited=algorand func-windows'
        [[ $(builds) == 1 ]] || die "built while rate limited"
        [[ $(cut -d' ' -f2 "$AUTOATTEST_STATE/last-success") == stale ]] || die "a rate-limited pass counted as successful"
        echo $(( $(date -u +%s) - 10000 )) > "$AUTOATTEST_STATE/started"
        no "$script" health; has 'unhealthy: no successful pass'
        rm "$stub/code"
    done
    echo "PASS HTTP 403 and 429 skip the set for the pass without counting as a success; comma-separated sets work"

    # The mirror must serve the exact bytes before any proposal: not served, then other bytes.
    releases "$fw" "v5.1.1-stable x $old"
    rm -f "$stub/boxes/$manifest"* "$stub/mirror"/*
    fresh mirror; mkdir -p "$tmp/elsewhere"
    : > "$stub/calls"
    no env AUTOATTEST_PUBLISH_DIR="$tmp/elsewhere" "$script" once
    has "mirror-missing https://mirror.test/m/$manifest.json (HTTP 404) does not serve the manifest bytes; not proposing"
    echo 'other bytes' > "$stub/mirror/$manifest.json"
    no env AUTOATTEST_PUBLISH_DIR="$tmp/elsewhere" "$script" once
    has "mirror-missing https://mirror.test/m/$manifest.json (HTTP 200)"
    ! grep -q '/box?' "$stub/calls" || die "the gate was queried after a mirror failure"
    [[ ! -e $stub/goal-calls && ! -e $AUTOATTEST_STATE/sets/func-windows/done/5.1.1.json ]] || die "proposed or recorded without the mirror"
    rm -f "$stub/mirror"/*
    echo "PASS a mirror that does not serve the exact manifest bytes stops the set before the gate is touched"

    # A different proposal already on the gate for the same manifest is reported and not recorded.
    fresh conflict
    seed_box "$manifest" 5.1.1 "$(hash_text other)"
    no "$script" once
    has "proposal-conflict manifest=$manifest expected=$(printf '%016x%016x%016x' 5 1 1)${digests// /}$(printf '%016x%016x' 1 2) onchain=$(printf '%016x%016x%016x' 5 1 1)$(hash_text other)$(printf '%016x' 1): not recorded"
    [[ ! -e $AUTOATTEST_STATE/sets/func-windows/done/5.1.1.json ]] || die "a conflicting proposal was recorded"
    # The conflict is remembered: the next pass fails again without building.
    local bc; bc=$(builds)
    no "$script" once
    has "proposal-conflict-known version=5.1.1 manifest=$manifest; delete $AUTOATTEST_STATE/sets/func-windows/conflict/5.1.1.json to retry"
    [[ $(builds) == "$bc" ]] || die "a known conflict was built again"
    ok "$script" status; has "set func-windows conflict version 5.1.1 manifest $manifest"
    seed_box "$manifest" 5.1.1 "$digests"
    echo "PASS a different on-chain proposal for the manifest is reported, not recorded, and not rebuilt on later passes"

    # A failed build fails the pass and records nothing.
    fresh build
    no env FAKE_BUILDER_FAIL=1 "$script" once
    has 'build failed for 5.1.1: release.sh failed for linux-amd64-deb'
    [[ ! -e $AUTOATTEST_STATE/sets/func-windows/done/5.1.1.json ]] || die "a failed build was recorded"

    fresh duplicate; mkdir -p "$tmp/pub-duplicate"
    no env FAKE_DUPLICATE=1 AUTOATTEST_PUBLISH_DIR="$tmp/pub-duplicate" "$script" once
    has 'the build proposal does not match'
    [[ -z $(ls -A "$tmp/pub-duplicate") ]] || die "published a proposal with duplicate digests"
    echo "PASS duplicate digests stop the set before publishing"

    # The tag must match the signed package version: a 5.1.0 package under the 5.1.1 tag is not proposed.
    fresh pkgver; mkdir -p "$tmp/pub-pkgver"
    no env FAKE_PKG_VERSION=5.1.0 AUTOATTEST_PUBLISH_DIR="$tmp/pub-pkgver" "$script" once
    has 'a signed package version in the manifest is not 5.1.1; not proposing'
    [[ -z $(ls -A "$tmp/pub-pkgver") && ! -e $AUTOATTEST_STATE/sets/func-windows/done/5.1.1.json ]] || die "published or recorded a mismatched package version"
    echo "PASS a package version other than the tag stops the set before publishing"

    # AUTOATTEST_PUBLISH_CMD: run with the manifest path as its only argument; a failure stops the set.
    cat > "$tmp/pubcmd" <<'SH'
#!/bin/bash
printf '%s\n' "$#" "$@" > "$STUB_PUBLOG"
if [[ -n ${PUB_FAIL:-} ]]; then echo boom; exit 1; fi
cp -- "$1" "$STUB_MIRROR/"
SH
    chmod 755 "$tmp/pubcmd"
    rm -f "$stub/mirror"/*
    fresh pubcmd
    ok env -u AUTOATTEST_PUBLISH_DIR AUTOATTEST_PUBLISH_CMD="$tmp/pubcmd" STUB_PUBLOG="$tmp/publog" STUB_MIRROR="$stub/mirror" "$script" once
    has "published set=func-windows manifest=$manifest cmd"; has 'mirror-ok set=func-windows'
    [[ $(sed -n 1p "$tmp/publog") == 1 && $(sed -n 2p "$tmp/publog") == "$AUTOATTEST_STATE/sets/func-windows/manifests/$manifest.json" ]] ||
        die "publish command arguments: $(cat "$tmp/publog")"
    [[ -f $AUTOATTEST_STATE/sets/func-windows/done/5.1.1.json ]] || die "not recorded after the publish command"
    fresh pubfail
    no env -u AUTOATTEST_PUBLISH_DIR AUTOATTEST_PUBLISH_CMD="$tmp/pubcmd" PUB_FAIL=1 STUB_PUBLOG="$tmp/publog" STUB_MIRROR="$stub/mirror" "$script" once
    has 'publish command failed: boom'; lacks 'mirror-ok'
    [[ ! -e $AUTOATTEST_STATE/sets/func-windows/done/5.1.1.json ]] || die "recorded after a failed publish command"
    echo "PASS AUTOATTEST_PUBLISH_CMD gets the manifest path as its only argument; its failure stops the set"

    # The lock is the pass's own: when the service shells die during a build, the builder does not keep it.
    fresh lockfd
    rm -f "$tmp/builder.pid"
    env FAKE_BUILDER_SLEEP=60 FAKE_BUILDER_PIDFILE="$tmp/builder.pid" "$script" once > "$tmp/out" 2>&1 & local main=$!
    for ((i = 0; i < 100; i++)); do [[ -s $tmp/builder.pid ]] && break; sleep 0.1; done
    local bpid tpid spid; bpid=$(cat "$tmp/builder.pid"); tpid=$(ps -o ppid= -p "$bpid" | tr -d ' '); spid=$(ps -o ppid= -p "$tpid" | tr -d ' ')
    [[ $(ps -o ppid= -p "$spid" | tr -d ' ') == "$main" ]] || die "unexpected process tree"
    kill -9 "$main" "$spid"; wait "$main" 2> /dev/null || :
    holders+=("$bpid" "$tpid")
    # SIGKILL of the second shell can finish after wait returns for the first.
    flock -w 3 "$AUTOATTEST_STATE/lock" true || die "the orphaned builder still holds the state lock"
    kill "$bpid" "$tpid" 2> /dev/null || :; holders=()
    echo "PASS the state lock is released when the service is killed during a build"

    # Homebrew: wait for the tap to name the version; after AUTOATTEST_BREW_WAIT build without it.
    export AUTOATTEST_SETS=algorand
    git init -q -b main "$TAP_ORIGIN"; mkdir "$TAP_ORIGIN/Formula"
    formula() {
        printf 'class Algorand < Formula\n  url "https://github.com/algorand/go-algorand/releases/download/v%s-stable/node_stable_darwin-universal_%s.tar.gz"\n  sha256 "%s"\nend\n' \
            "$1" "$1" "$(hash_text "$1")" > "$TAP_ORIGIN/Formula/algorand.rb"
        git -C "$TAP_ORIGIN" add -A; git -C "$TAP_ORIGIN" -c user.name=qa -c user.email=qa@example.invalid commit -qm "Update Algorand version to $1"
    }
    formula 5.1.0
    releases "$al" "v5.1.1-stable x $(iso $(($(date -u +%s) - 60)))" "v5.1.0-stable x $old"
    read -r m2 d2 <<< "$(fake_build 5.1.1 algorand)"
    # shellcheck disable=SC2086 # one argument per digest
    seed_box "$m2" 5.1.1 $d2
    fresh brew
    local b0; b0=$(builds)
    ok "$script" once
    has "tap-cloned set=algorand"; has "waiting for the Homebrew tap set=algorand version=5.1.1 tap=5.1.0"
    [[ $(builds) == "$b0" && ! -e $AUTOATTEST_STATE/sets/algorand/done/5.1.1.json ]] || die "built while waiting for the tap"
    ok env AUTOATTEST_BREW_WAIT=30 "$script" once
    has 'brew-timeout set=algorand version=5.1.1 tap=5.1.0'
    [[ $(builds) == $((b0 + 1)) && $(tail -n 1 "$FAKE_BUILDER_LOG") != *--tap* ]] || die "the timeout build used the tap"
    [[ -f $AUTOATTEST_STATE/sets/algorand/done/5.1.1.json ]] || die "not recorded after the timeout build"
    formula 5.1.1
    fresh brew-ready
    ok "$script" once
    [[ $(builds) == $((b0 + 2)) && $(tail -n 1 "$FAKE_BUILDER_LOG") == *"--tap $AUTOATTEST_STATE/tap --download" ]] || die "the tap was not used"
    [[ $("$REAL_GIT" -C "$AUTOATTEST_STATE/tap" remote get-url origin) == https://github.com/algorandfoundation/homebrew-node.git ]]
    echo "PASS the service waits for the Homebrew tap, builds with it once it names the version, and without it after the wait"

    # An algorand entry without its upstream signature is not published or proposed.
    fresh nosig; mkdir -p "$tmp/pub-nosig"
    no env FAKE_NO_SIG=1 AUTOATTEST_PUBLISH_DIR="$tmp/pub-nosig" "$script" once
    has 'an entry of the algorand manifest has no upstream signature; not proposing'
    [[ -z $(ls -A "$tmp/pub-nosig") && ! -e $AUTOATTEST_STATE/sets/algorand/done/5.1.1.json ]] || die "published or recorded an unsigned entry"
    echo "PASS an algorand manifest entry without an upstream signature stops the set before publishing"

    # One instance per state directory.
    fresh lock
    ( exec 8>> "$AUTOATTEST_STATE/lock"; flock 8; exec sleep 60 ) > /dev/null 2>&1 & holders+=($!)
    for ((i = 0; i < 50; i++)); do if ! flock -n "$AUTOATTEST_STATE/lock" true; then break; fi; sleep 0.1; done
    no "$script" once; has "another autoattest instance holds $AUTOATTEST_STATE/lock"
    [[ ! -d $AUTOATTEST_STATE/work ]] || die "a second instance started a pass"
    kill "${holders[@]}"; wait 2> /dev/null || :; holders=()
    echo "PASS a second instance on the same state directory exits"

    # loop goes on after a failed pass; health follows the last successful pass.
    fresh loop
    rc=0; env AUTOATTEST_INTERVAL=1 FAKE_BUILDER_FAIL=1 timeout 5 "$script" loop > "$tmp/out" 2>&1 || rc=$?
    [[ $rc == 124 && $(grep -c 'pass-end failed=algorand' "$tmp/out") -ge 2 ]] || { cat "$tmp/out" >&2; die "loop stopped after a failed pass"; }
    ok env AUTOATTEST_INTERVAL=1 "$script" status; has 'last-pass '; has 'failed algorand'; has 'last-success none'
    echo $(( $(date -u +%s) - 10 )) > "$AUTOATTEST_STATE/started"
    no env AUTOATTEST_INTERVAL=1 "$script" health; has 'unhealthy: no successful pass'
    ok "$script" health; has 'healthy'
    mkdir -p "$AUTOATTEST_STATE/sets/algorand"
    touch "$AUTOATTEST_STATE/sets/algorand/source-overdue"
    no env AUTOATTEST_VOTE=1 "$script" health; has 'unhealthy: source-overdue'
    rm "$AUTOATTEST_STATE/sets/algorand/source-overdue"
    ok env AUTOATTEST_VOTE=1 "$script" health; has 'healthy'
    echo "PASS loop logs a failed pass and goes on; health fails after three intervals without a successful pass"
    echo "autoattest offline checks passed"
}

# ---- private ledger ----
ledger_setup() {
    lab=$tmp/lab; net=$lab/network
    export ALGORAND_DATA=$net/Node
    mkdir -p "$lab/bin"
    for tool in algod goal kmd algocfg algokey; do cp "$(command -v "$tool")" "$lab/bin/$tool"; done
    export PATH=$lab/bin:$PATH
    cat > "$lab/template.json" <<'JSON'
{"Genesis":{"LastPartKeyRound":1000,"Wallets":[{"Name":"Validator","Stake":0.5,"Online":true},{"Name":"Other","Stake":99.5,"Online":true}]},"Nodes":[{"Name":"Node","Wallets":[{"Name":"Validator","ParticipationOnly":false}]}]}
JSON
    goal network create --devMode -r "$net" -n autoattest -t "$lab/template.json" > /dev/null
    algocfg set -d "$ALGORAND_DATA" -p EndpointAddress -v '127.0.0.1:0'
    goal network start -r "$net" > /dev/null
    endpoint=$(cat "$ALGORAND_DATA/algod.net")
    [[ $endpoint =~ ^127\.0\.0\.1:[0-9]+$ ]]
    api() {
        printf 'X-Algo-API-Token: %s\n' "$(cat "$ALGORAND_DATA/algod.token")" |
            curl -q --noproxy '*' -fsS --header @- "http://$endpoint$1"
    }
    parent=$(jq -er '.alloc[] | select(.comment=="Validator") | .addr' "$ALGORAND_DATA/genesis.json")
    # shellcheck source=tests/private-grants.sh
    source "$root/tests/private-grants.sh"
    delegation=$(private_registry "$parent")
    S=(); for i in 0 1 2; do S+=("$(goal account new | awk '{print $NF}')"); goal clerk send -f "$parent" -t "${S[i]}" -a 3000000 > /dev/null; done
    app=$(goal app method --create --from "$parent" --method 'create(address[],address,uint64,uint64,uint64)void' \
        --arg "$(jq -cn '$ARGS.positional' --args "${S[@]}")" --arg "\"$parent\"" --arg 0 --arg "$delegation" --arg 900 --foreign-app "$delegation" \
        --approval-prog "$root/contract/approval.teal" --clear-prog "$root/contract/clear.teal" --extra-pages 4 --box str:install.sh \
        --global-byteslices 44 --global-ints 17 --local-ints 0 --local-byteslices 0 --fee 20000 | awk '/Created app with app index/{print $NF}')
    app_address=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
    goal clerk send -f "$parent" -t "$app_address" -a 2000000 > /dev/null
    app_state() { api "/v2/applications/$app"; }
    # shellcheck source=tests/governance.sh
    source "$root/tests/governance.sh"
    gov() {
        local i=$1 sig=$2 id; shift 2
        method_refs "${S[i]}" "$sig" "$@"
        goal app method --app-id "$app" --from "${S[i]}" --method "$sig" "${refs[@]}" --fee 20000 "$@" > "$lab/out"
        id=$(grep -oE 'Transaction [A-Z2-7]{52} committed' "$lab/out" | tail -1 | awk '{print $2}')
        api "/v2/transactions/pending/$id" > "$lab/confirmed.json"
    }
    # A fresh algokey key becomes the automated attester by a majority of the three seats (2 of 3).
    algokey generate -f "$lab/attester.key" -p "$lab/attester.pub" > /dev/null
    attester=$(cat "$lab/attester.pub")
    local s; s=$(sequence)
    for i in 0 1; do gov "$i" "$auto_abi" --arg "$s" --arg "[\"$attester\"]" --arg 0; done
    [[ $(global_hex "75$(word_hex 0)") == "$(address_hex <<< "$attester")" && $(sequence) == $((s + 1)) ]]
    # The service gets a read-only copy of only algod.net and algod.token, not the node's data directory.
    mkdir "$lab/client"; cp "$ALGORAND_DATA/algod.net" "$ALGORAND_DATA/algod.token" "$lab/client/"; chmod 500 "$lab/client"
}
balance() { api "/v2/accounts/$1?exclude=all" | jq -er .amount; }
# The service proposes with AUTOATTEST_FLAGS, default 2 (consensus upgrade): its box is p||manifest||02.
auto_hex() { proposal_hex "$1" 2; }
auto_version() { local value; value=$(auto_hex "$1"); [[ -n $value ]] || return 1; echo "$((16#${value:0:16})).$((16#${value:16:16})).$((16#${value:32:16}))"; }

ledger() {
    ledger_setup
    export AUTOATTEST_APP_ID=$app AUTOATTEST_ALGOD_DIR=$lab/client AUTOATTEST_KEYFILE=$lab/attester.key FAKE_DIGESTS=3
    local al=algorand_go-algorand fw=GalaxyPay_go-algo-win manifest digests d before m2 d2 m3 b0 real_goal
    # Match the image. Unsigned commands must work without kmd alongside goal.
    mkdir "$lab/tools"
    cp "$(command -v goal)" "$(command -v algokey)" "$lab/tools/"
    svc() { env -u ALGORAND_DATA PATH="$lab/tools:$PATH" "$script" "$@"; }
    releases "$al" "v5.1.1-stable x $old"; releases "$fw" "v5.1.1-stable x $old"
    # The tap names 5.1.1, so the Homebrew wait does not apply. It is a local clone with the policy origin.
    git init -q -b main "$TAP_ORIGIN"; mkdir "$TAP_ORIGIN/Formula"
    printf 'class Algorand < Formula\n  url "https://github.com/algorand/go-algorand/releases/download/v5.1.1-stable/node_stable_darwin-universal_5.1.1.tar.gz"\nend\n' \
        > "$TAP_ORIGIN/Formula/algorand.rb"
    git -C "$TAP_ORIGIN" add -A; git -C "$TAP_ORIGIN" -c user.name=qa -c user.email=qa@example.invalid commit -qm 'Update Algorand version to 5.1.1'
    read -r manifest digests <<< "$(fake_build 5.1.1 algorand)"
    read -r -a d <<< "$digests"
    fresh ledger
    export AUTOATTEST_SETS=algorand
    local pending=$AUTOATTEST_STATE/sets/algorand/pending/5.1.1.json

    # Unfunded attester: refused before anything is signed or sent.
    no svc once
    has "attester $attester has 0 microAlgo and cannot cover deposit 73700"; has 'nothing was sent'; lacks 'sending'
    [[ -z $(auto_hex "$(hex2b64 "$manifest")") && ! -e $AUTOATTEST_STATE/sets/algorand/done/5.1.1.json && ! -e $pending ]] || die "proposed while unfunded"
    echo "PASS an unfunded attester is refused before sending"

    # A send that never confirms, or fails, is not recorded; the attempt stays pending until its last valid round.
    goal clerk send -f "$parent" -t "$attester" -a 1000000 > /dev/null
    real_goal=$lab/tools/goal; mkdir -p "$lab/fakesend"
    cat > "$lab/fakesend/goal" <<SH
#!/bin/bash
if [[ \$1 == clerk && \$2 == rawsend ]]; then
    if [[ -n \${FAKE_SEND_FAIL:-} ]]; then echo 'rawsend failed'; exit 1; fi
    echo "Raw transaction ID $(printf 'A%.0s' {1..52}) issued"; exit 0
fi
exec "$real_goal" "\$@"
SH
    chmod +x "$lab/fakesend/goal"
    for variant in unconfirmed failed; do
        local fail_env=(); [[ $variant == failed ]] && fail_env=(FAKE_SEND_FAIL=1)
        no env -u ALGORAND_DATA PATH="$lab/fakesend:$PATH" "${fail_env[@]}" "$script" once
        if [[ $variant == failed ]]; then has 'goal clerk rawsend: rawsend failed'; else has 'is not confirmed'; fi
        [[ ! -e $AUTOATTEST_STATE/sets/algorand/done/5.1.1.json && -z $(auto_hex "$(hex2b64 "$manifest")") ]] || die "recorded before confirmation"
        jq -e --arg m "$manifest" '.manifest==$m and .last_valid>0' "$pending" > /dev/null || die "no pending record"
        # The next pass waits for the attempt instead of building and paying again.
        b0=$(builds)
        ok svc once; has 'pending set=algorand version=5.1.1'; lacks 'sending'
        [[ $(builds) == "$b0" ]] || die "built again while a send was pending"
        ok svc status; has 'set algorand pending version 5.1.1'
        # Its last valid round has passed (simulated): the next pass builds again.
        jq '.last_valid=1' "$pending" > "$pending.x"; mv "$pending.x" "$pending"
    done
    echo "PASS a send that never confirms or fails is not recorded, stays pending until its last valid round, and is not rebuilt meanwhile"

    # Funded: the pass proposes on-chain as automated = 1.
    ok svc once
    has 'pending-expired set=algorand version=5.1.1'
    has "proposed set=algorand version=5.1.1 manifest=$manifest txid="
    [[ ! -e $pending ]] || die "the pending record stayed after the proposal"
    # Nothing secret in the log: not the algod token, not the attester mnemonic.
    if grep -Fq -- "$(cat "$lab/client/algod.token")" "$tmp/out"; then die "the algod token is in the log"; fi
    local mn; mn=$(algokey export -f "$lab/attester.key" | sed -n 's/^Private key mnemonic: //p')
    [[ -n $mn ]] || die 'no mnemonic from algokey export'
    if grep -Fq -- "$mn" "$tmp/out"; then die "the attester mnemonic is in the log"; fi
    mn=''
    txid=$(jq -er .txid "$AUTOATTEST_STATE/sets/algorand/done/5.1.1.json")
    api "/v2/transactions/pending/$txid" > "$lab/confirmed.json"
    local b64=() x; for x in "${d[@]}"; do b64+=("$(hex2b64 "$x")"); done
    # proposed_hex expects flags 0: the flags byte follows the 96 fixed bytes and the 2-byte digests offset.
    local want; want=$(proposed_hex "$attester" 1 5.1.1 "$(hex2b64 "$manifest")" "${b64[@]}"); want=${want:0:196}02${want:198}
    [[ $(event_hex "$proposed_event") == "$want" ]] || die "ReleaseProposed event"
    [[ $(auto_hex "$(hex2b64 "$manifest")") == "$(word_hex 5)$(word_hex 1)$(word_hex 1)${d[0]}${d[1]}${d[2]}$(default_masks 3)" ]] || die "proposal box"
    [[ -z $(proposal_hex "$(hex2b64 "$manifest")" 0) ]] || die "proposed without the consensus flag"
    [[ $(auto_version "$(hex2b64 "$manifest")") == 5.1.1 ]]
    [[ $(balance "$attester") == $((1000000 - 73700 - 3000)) ]] || die "attester paid more than the deposit, the payment fee and the 2,000 call fee"
    ok svc status; has "set algorand version 5.1.1 manifest $manifest txid $txid round "
    echo "PASS once proposes 5.1.1 with automated = 1 and flags 2; the box and the ReleaseProposed event carry the expected bytes and masks; no secret is logged"

    # A second pass does nothing.
    before=$(balance "$attester")
    ok svc once; has 'already-done set=algorand version=5.1.1'; lacks 'sending'
    [[ $(balance "$attester") == "$before" ]] || die "the second pass spent funds"
    echo "PASS a second pass is a no-op"
    mkdir "$lab/recovered"
    no env -u ALGORAND_DATA AUTOATTEST_STATE="$lab/recovered" FAKE_SALT=changed "$script" once
    has "proposal-duplicate version=5.1.1 flags=2 existing=$manifest"; lacks 'sending'
    [[ $(balance "$attester") == "$before" && ! -f $lab/recovered/sets/algorand/done/5.1.1.json ]]
    echo "PASS a lost state volume and changed build inputs cannot pay twice for the same digests"

    # A seat proposed the same manifest with other digests first: reported, not recorded.
    export AUTOATTEST_SETS=func-windows
    read -r m2 d2 <<< "$(fake_build 5.1.1 func-windows)"
    propose_flags=2 propose_release "${S[2]}" 5.1.1 "$(hex2b64 "$m2")" "$(hex2b64 "$(hash_text 'a seat digest')")"
    no svc once
    has "proposal-conflict manifest=$m2"; lacks 'sending'
    [[ ! -e $AUTOATTEST_STATE/sets/func-windows/done/5.1.1.json && $(balance "$attester") == "$before" ]] || die "a conflicting proposal was recorded"
    echo "PASS a different pre-existing proposal for the manifest is reported and not recorded"

    # The proposal is usable: a seat majority approves one listed digest.
    local s; s=$(sequence)
    for i in 0 1; do gov "$i" "$approve_abi" --arg "$s" --arg "\"${b64[1]}\"" --arg "\"$(hex2b64 "$manifest")\"" --arg 2; done
    assert_event 'ReleaseApproved(uint64,byte[32],byte[32],uint8)'
    [[ $(sequence) == $((s + 1)) ]]
    approval_arg "${b64[1]}" > /dev/null
    echo "PASS two of three seats approve a digest listed in the automated proposal"

    # The send reaches the chain but the service dies before recording it; the next build would give another
    # manifest (here FAKE_SALT, as a tap or .sig change would). The next pass records the sent one, pays nothing.
    export AUTOATTEST_SETS=algorand
    releases "$al" "v5.1.2-stable x $old" "v5.1.1-stable x $old"
    read -r m3 _ <<< "$(fake_build 5.1.2 algorand)"
    cat > "$lab/fakesend/goal" <<SH
#!/bin/bash
if [[ \$1 == clerk && \$2 == rawsend ]]; then "$real_goal" "\$@" > /dev/null 2>&1; echo 'killed after the send'; exit 1; fi
exec "$real_goal" "\$@"
SH
    before=$(balance "$attester")
    no env -u ALGORAND_DATA PATH="$lab/fakesend:$PATH" "$script" once
    has 'killed after the send'
    [[ ! -e $AUTOATTEST_STATE/sets/algorand/done/5.1.2.json && $(auto_version "$(hex2b64 "$m3")") == 5.1.2 ]] || die "crash scenario"
    b0=$(builds)
    ok env -u ALGORAND_DATA FAKE_SALT=later "$script" once
    has "already-proposed set=algorand version=5.1.2 manifest=$m3: the earlier send confirmed; recorded"; lacks 'sending'
    [[ $(builds) == "$b0" ]] || die "built again after an unrecorded send"
    jq -e --arg m "$m3" '.manifest==$m' "$AUTOATTEST_STATE/sets/algorand/done/5.1.2.json" > /dev/null || die "the sent manifest was not recorded"
    [[ $(balance "$attester") == $((before - 73700 - 3000)) ]] || die "paid twice for 5.1.2"
    echo "PASS a send that reached the chain but was not recorded is recorded by the next pass, which neither rebuilds nor pays again"
    releases "$al" "v5.1.3-stable x $old"
    before=$(balance "$attester")
    no env -u ALGORAND_DATA FAKE_DIGESTS=8 FAKE_READBACK=1 "$script" once
    has 'is not the expected value: not recorded'
    [[ ! -e $AUTOATTEST_STATE/sets/algorand/done/5.1.3.json && -s $AUTOATTEST_STATE/sets/algorand/pending/5.1.3.json ]]
    ok env -u ALGORAND_DATA FAKE_DIGESTS=8 "$script" once
    has 'the earlier send confirmed'; lacks 'sending'
    echo 'PASS wrong proposal read-back after confirmation stays pending and recovers without another payment'
    jq -e '.digests==8 and .deposit==153700' "$AUTOATTEST_STATE/sets/algorand/done/5.1.3.json" >/dev/null
    [[ $(balance "$attester") == $((before - 153700 - 5000)) ]] || die "wrong fees for eight digests"
    echo "PASS eight distinct digests are accepted with the larger call fee"
    # The Python vote pass uses curl directly. Keep all upstream and mirror reads local.
    mkdir -p "$lab/vote"
    cat > "$lab/vote/curl" <<'SH'
#!/bin/bash
set -eu
case "${*: -1}" in
    https://mirror.test/*|https://api.github.com/*)
        url=${*: -1}
        while [[ $1 != -o ]]; do shift; done
        if [[ $url == https://mirror.test/* ]]; then cp "$stub/mirror/${url##*/}" "$2"; else cp "$stub/fresh.json" "$2"; fi
        printf 200;;
    *) exec /usr/bin/curl "$@";;
esac
SH
    cat > "$lab/vote/gpgv" <<'SH'
#!/bin/bash
set -eu
[[ $1 == --status-fd && $2 == 1 && $3 == --keyring && $4 == "$AUTOATTEST_KEYRING" && $5 == "$6.sig" ]]
cmp -s "$5" "$6"
echo "[GNUPG:] VALIDSIG fake"
SH
    chmod +x "$lab/vote/curl" "$lab/vote/gpgv"
    releases "$al" "v5.1.4-stable x $old"
    ok svc critical algorand 5.1.4
    export AUTOATTEST_VOTE=1
    # Still settling. A changed asset after publication must not get a vouch.
    sed -i "s/2020-01-01T00:00:00Z/$(iso "$(date -u +%s)")/" "$tmp/builder"
    PATH="$lab/vote:$PATH" ok svc once
    has 'waiting for release to settle version=5.1.4'
    no svc health; has 'gate-low-reserve'
    goal clerk send -f "$parent" -t "$app_address" -a 8000000 > /dev/null
    PATH="$lab/vote:$PATH" ok svc once
    ok svc health; has 'healthy'
    echo 'PASS low reserve trips health until the gate receives a top-up'
    before=$(balance "$attester")
    cp "$stub/fresh.json" "$stub/good.json"
    jq '.assets[0].digest="sha256:"+("0"*64)' "$stub/good.json" > "$stub/fresh.json"
    export AUTOATTEST_SETTLE=0
    PATH="$lab/vote:$PATH" no svc once
    has 'upstream release changed before attestation'
    [[ $(balance "$attester") == "$before" ]] || die 'paid for a changed release'
    cp "$stub/good.json" "$stub/fresh.json"
    PATH="$lab/vote:$PATH" ok svc once
    has 'vouched 5.1.4'
    jq -e '.flags==3' "$AUTOATTEST_STATE/sets/algorand/done/5.1.4.json" >/dev/null
    before=$(balance "$attester")
    PATH="$lab/vote:$PATH" ok svc once
    [[ $(balance "$attester") == "$before" ]] || die 'repeated vouch'
    jq '.draft=true' "$stub/fresh.json" > "$stub/change"
    mv "$stub/change" "$stub/fresh.json"
    PATH="$lab/vote:$PATH" ok svc once
    has 'concern 5.1.4'
    echo 'PASS critical version, verified automated vouch, no duplicate, withdrawn upstream concern'
    echo "autoattest private-ledger checks passed"
}

container() {
    local image=${2:?image}
    local ver=${AUTOATTEST_RUN_VERSION:?} files=${AUTOATTEST_RUN_FILES:?} ring=${AUTOATTEST_RUN_KEYRING:?} tap=${AUTOATTEST_RUN_TAP:?}
    ledger_setup
    goal clerk send -f "$parent" -t "$app_address" -a 8000000 > /dev/null
    goal clerk send -f "$parent" -t "$attester" -a 1000000 > /dev/null
    mkdir -p "$tmp/c/state" "$tmp/c/files" "$tmp/c/publish" "$tmp/c/keys"
    cp "$lab/attester.key" "$tmp/c/keys/attester.key"; cp "$ring" "$tmp/c/keys/algorand.gpg"
    cp -a "$tap" "$tmp/c/tap"; mkdir -p "$tmp/c/files/$ver"
    # A throwaway static server exposes the publish directory as the mirror.
    local port=$((20000 + RANDOM % 20000)) nonce server i
    nonce=$(openssl rand -hex 16)
    printf '%s' "$nonce" > "$tmp/c/publish/ready"
    busybox httpd -f -p "127.0.0.1:$port" -h "$tmp/c/publish" > "$tmp/c/http.log" 2>&1 &
    server=$!; holders+=("$server")
    for ((i = 0; i < 50; i++)); do
        kill -0 "$server" 2>/dev/null || die "BusyBox httpd failed to start"
        if [[ $(command curl -q --noproxy '*' -fs --max-time 1 "http://127.0.0.1:$port/ready") == "$nonce" ]]; then break; fi
        sleep 0.1
    done
    ((i < 50)) || die "mirror did not become ready"
    rm "$tmp/c/publish/ready"
    run_pass() {
        docker run --rm --network host --read-only --user "$(id -u):$(id -g)" \
            -v "$tmp/c/state:/state" -v "$tmp/c/files:/files" -v "$files:/files/$ver:ro" -v "$tmp/c/tap:/tap" \
            -v "$tmp/c/keys:/keys:ro" -v "$lab/client:/algod:ro" -v "$tmp/c/publish:/publish" \
            -e AUTOATTEST_APP_ID="$app" -e AUTOATTEST_ALGOD_DIR=/algod -e AUTOATTEST_KEYFILE=/keys/attester.key \
            -e AUTOATTEST_STATE=/state -e AUTOATTEST_FILES=/files -e AUTOATTEST_KEYRING=/keys/algorand.gpg -e AUTOATTEST_TAP=/tap \
            -e AUTOATTEST_PUBLISH_DIR=/publish -e AUTOATTEST_MIRROR_URL="http://127.0.0.1:$port" -e AUTOATTEST_TEST_HTTP_MIRROR=1 \
            "$image" "$@"
    }
    local t0=$SECONDS
    run_pass once 2>&1 | tee "$tmp/out"
    echo "first pass: $((SECONDS - t0)) s"
    local set m n
    for set in algorand func-windows; do
        m=$(jq -er .manifest "$tmp/c/state/sets/$set/done/$ver.json")
        n=$(jq -er .digests "$tmp/c/state/sets/$set/done/$ver.json")
        [[ $(auto_version "$(hex2b64 "$m")") == "$ver" ]] || die "$set: no on-chain proposal for $ver"
        api "/v2/transactions/pending/$(jq -er .txid "$tmp/c/state/sets/$set/done/$ver.json")" > "$lab/confirmed.json"
        [[ $(event_hex "$proposed_event" | cut -c65-80) == "$(word_hex 1)" ]] || die "$set: not automated = 1"
        echo "on-chain $set version $(auto_version "$(hex2b64 "$m")") manifest $m digests $n automated 1 txid $(jq -r .txid "$tmp/c/state/sets/$set/done/$ver.json")"
    done
    t0=$SECONDS
    run_pass once > "$tmp/out" 2>&1 || { cat "$tmp/out" >&2; die "second pass"; }
    has "already-done set=algorand version=$ver"; has "already-done set=func-windows version=$ver"; lacks 'sending'; lacks 'build set='
    echo "second pass: $((SECONDS - t0)) s, no build, no transaction"
    run_pass status
    run_pass health
    echo "image $(docker image inspect --format '{{.Size}}' "$image") bytes"
}

case $mode in
    offline) offline;;
    ledger) ledger;;
    container) container "$@";;
    *) die "usage: tests/autoattest.sh [offline|ledger|container IMAGE]";;
esac
