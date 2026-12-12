#!/bin/bash
# Build whole-version manifests offline: fixture packages, a test signing key and a stubbed release record.
set -euo pipefail
export LC_ALL=C
root=$(cd "$(dirname "$0")/.." && pwd)
die() { echo "$*" >&2; exit 1; }
tmp=$(mktemp -d)
export GNUPGHOME=$tmp/gnupg
trap 'rc=$?; ((rc == 0)) || cat "$tmp/log" >&2 2>/dev/null || :; gpgconf --kill all >/dev/null 2>&1 || :; rm -rf "$tmp"' EXIT
mkdir -m 700 "$GNUPGHOME"
v=5.1.1
policy=$root/release-sources.json
hash_file() { openssl dgst -sha256 -r "$1" | cut -d' ' -f1; }
hash_text() { printf '%s' "$1" | openssl dgst -sha256 -r | cut -d' ' -f1; }
b64hex() { printf '%s' "$1" | sed 's/../\\x&/g' | { IFS= read -r bytes || :; printf '%b' "$bytes"; } | openssl base64 -A; }
refuse() {
    local reason=$1; shift
    if ( "$@" ) > "$tmp/refusal" 2>&1; then die "expected a refusal: $reason"; fi
    grep -Fq -- "$reason" "$tmp/refusal" || { cat "$tmp/refusal" >&2; die "missing refusal: $reason"; }
}

# Official files: the same algod per Linux architecture in DEB, RPM and tarball, one macOS universal tarball.
gpg --quiet --batch --pinentry-mode loopback --passphrase '' --quick-gen-key 'release <qa-release@example.invalid>' ed25519 sign 0
ring=$tmp/release.gpg; gpg --export > "$ring"
origin=$tmp/origin; mkdir -p "$origin/algorand" "$origin/func-windows"
tarball() { mkdir -p "$tmp/tree/bin"; printf '%s' "$2" > "$tmp/tree/bin/$3"; tar -czf "$1" -C "$tmp/tree" bin; rm -rf "$tmp/tree"; }
for arch in amd64 arm64; do
    mkdir -p "$tmp/deb/DEBIAN" "$tmp/deb/usr/bin"
    printf 'Package: algorand\nVersion: %s\nArchitecture: %s\nMaintainer: qa <qa@example.invalid>\nDescription: fixture\n' "$v" "$arch" > "$tmp/deb/DEBIAN/control"
    printf 'algod linux-%s' "$arch" > "$tmp/deb/usr/bin/algod"
    dpkg-deb --root-owner-group -b "$tmp/deb" "$origin/algorand/algorand_stable_linux-${arch}_$v.deb" > /dev/null
    rm -rf "$tmp/deb"
    rpmarch=x86_64; [[ $arch == amd64 ]] || rpmarch=aarch64
    printf 'rpm fixture %s' "$arch" > "$origin/algorand/algorand-$v-1.$rpmarch.rpm"
    tarball "$origin/algorand/node_stable_linux-${arch}_$v.tar.gz" "algod linux-$arch" algod
done
# A fixed tarball (bin/algod = "algod linux-amd64") keeps the recorded release.sh output below byte-stable.
fixtures=$root/tests/fixtures/release-version
cp "$fixtures/node_stable_linux-amd64_$v.tar.gz" "$origin/algorand/"
tarball "$origin/algorand/node_stable_darwin-universal_$v.tar.gz" 'algod darwin-universal' algod
for f in "$origin"/algorand/*; do gpg --batch --detach-sign "$f"; done
tarball "$origin/func-windows/node.tar.gz" 'algod windows' algod.exe
linux_amd64=$(hash_text 'algod linux-amd64'); linux_arm64=$(hash_text 'algod linux-arm64'); darwin=$(hash_text 'algod darwin-universal')

# Transport stub, the same mechanism as tests/sources.sh: an exported curl that release.sh inherits.
# It answers the GitHub release API from the origin folder and serves asset downloads with resume.
stub_origin=$origin stub_calls=$tmp/calls
export stub_origin stub_calls
curl() {
    local dest='' u='' resume=false head=false
    if [[ -n ${AUTOATTEST_GITHUB_HEADER_FILE:-} && " $* " == *" --header @$AUTOATTEST_GITHUB_HEADER_FILE "* ]]; then
        echo "${*: -1}" >> "$stub_calls.auth"
    fi
    while (($#)); do case $1 in -o) dest=$2; shift 2;; -C) resume=true; shift 2;; --head) head=true; shift;; --) u=$2; break;; *) shift;; esac; done
    echo "$u" >> "$stub_calls"
    if [[ $u =~ ^https://api\.github\.com/repos/([^/]+/[^/]+)/releases/tags/(v[0-9.]+-stable)$ ]]; then
        local slug=${BASH_REMATCH[1]} tag=${BASH_REMATCH[2]} set=algorand f
        [[ $slug == algorand/go-algorand ]] || set=func-windows
        for f in "$stub_origin/$set"/*; do
            jq -n --arg u "https://github.com/$slug/releases/download/$tag/${f##*/}" --arg d "$(openssl dgst -sha256 -r "$f" | cut -d' ' -f1)" \
                --argjson s "$(wc -c < "$f")" '{state:"uploaded",browser_download_url:$u,digest:("sha256:"+$d),size:$s}'
        done | jq -s --arg t "$tag" '{tag_name:$t,draft:false,prerelease:false,assets:.}' > "$dest"
        printf 200; return 0
    fi
    [[ $u =~ ^https://github\.com/[^/]+/[^/]+/releases/download/v[0-9.]+-stable/(.+)$ ]] || return 22
    local src
    src=$(find "$stub_origin" -name "${BASH_REMATCH[1]}" -type f | head -n1)
    [[ -n $src ]] || return 22
    if [[ $head == true ]]; then printf '200 '; return 0; fi
    if [[ $resume == true ]]; then
        local have; have=$(wc -c < "$dest"); tail -c +"$((have + 1))" "$src" >> "$dest"; printf 206
    else cp "$src" "$dest"; printf '200 '; fi
}
# RPM queries answered from the fixture name; the real rpm tool is not needed offline.
rpm() {
    local file=${*: -1} arch=amd64
    [[ $file == *aarch64* ]] && arch=arm64
    if [[ $* == *FILENAMES* ]]; then printf '/usr/bin/algod %s\n' "$(printf 'algod linux-%s' "$arch" | openssl dgst -sha256 -r | cut -d' ' -f1)"
    else printf '5.1.1-1'; fi
}
export -f curl rpm
calls() { if [[ -f $stub_calls ]]; then grep -c 'api.github.com' "$stub_calls"; else echo 0; fi; }
files=$tmp/files; cp -R "$origin/algorand" "$files"; cp "$origin/func-windows/node.tar.gz" "$files/"
# Diagnostics (gpgv lines) go to a log; the summary starts at the "version" line, after release.sh's own lines.
run() { "$root/release-version.sh" "$v" "$@"; }
build() { run "$@" 2>> "$tmp/log" || die "release-version.sh failed: $*"; }
summary() { sed -n '/^version /,$p' "$1"; }
final() { summary "$1" | awk '$1=="manifest"{print $2}'; }

# Set algorand without a tap: 12 keys in byte order, Homebrew skipped, one record call for all runs.
before=$(calls)
build --set algorand --files "$files" --output "$tmp/out" --keyring "$ring" > "$tmp/stdout"
[[ $(($(calls) - before)) -eq 1 ]] || die "expected one release API call per set"
manifest=$(final "$tmp/stdout")
[[ -f $tmp/out/$manifest.json && $(hash_file "$tmp/out/$manifest.json") == "$manifest" ]] || die "manifest file is not named by its digest"
expected_keys=$(jq -r --arg s algorand '.platforms|to_entries[]|select(.value[0]==$s)|.key|select(endswith("-brew")|not)' "$policy" | sort)
[[ $(jq -r '.artifacts|keys_unsorted[]' "$tmp/out/$manifest.json") == "$expected_keys" ]] || die "entries are not in sorted key order"
[[ $(wc -l <<< "$expected_keys") -eq 12 ]] || die "unexpected key count"
sorted=$(printf '%s\n' "$linux_amd64" "$linux_arm64" "$darwin" | sort)
algod_line() {
    local d=$1 keys
    keys=$(jq -r --arg d "$d" '[.artifacts|to_entries[]|select(.value.algod_sha256==$d)|.key]|join(",")' "$tmp/out/$manifest.json")
    echo "algod $d b64:$(b64hex "$d") $keys"
}
concat=$(tr -d '\n' <<< "$sorted")
# The masks argument as docs/GOVERNANCE.md "Propose a release" step 1 computes it, independent of release-version.sh.
docs_masks=$(jq -er --slurpfile p "$policy" '.artifacts | to_entries | group_by(.value.algod_sha256)[] |
    map($p[0].platform_index[.key] | pow(2; .)) | add' "$tmp/out/$manifest.json" | while read -r m; do printf '%016x' "$m"; done)
[[ ${#docs_masks} -eq 48 ]] || die "expected three documented masks"
{
    echo "version $v"; echo 'set algorand'; echo 'platforms 12'; echo 'skipped darwin-amd64-brew darwin-arm64-brew'
    echo "manifest $manifest b64:$(b64hex "$manifest")"
    while read -r d; do algod_line "$d"; done <<< "$sorted"
    echo "digests b64:$(b64hex "$concat")"; echo "masks $docs_masks b64:$(b64hex "$docs_masks")"
    echo "deposit $((2500 + 400 * (58 + 40 * 3)))"
} > "$tmp/want"
summary "$tmp/stdout" | diff "$tmp/want" - || die "summary lines differ"
grep -Fxq "algod $linux_amd64 b64:$(b64hex "$linux_amd64") linux-amd64-archive,linux-amd64-deb,linux-amd64-func,linux-amd64-rpm" "$tmp/stdout" ||
    die "linux amd64 keys not grouped"
[[ $(jq '[.artifacts[]|select(.signature!=null)]|length' "$tmp/out/$manifest.json") -eq 12 ]] || die "signatures missing"
# The digests argument equals the GOVERNANCE.md jq computation.
docs_hex=$(jq -er '[.artifacts[].algod_sha256] | unique | join("")' "$tmp/out/$manifest.json")
[[ $(grep '^digests ' "$tmp/stdout") == "digests b64:$(b64hex "$docs_hex")" ]] || die "digests differ from the documented computation"
jq -e --arg m "$manifest" --argjson d "$(jq -R . <<< "$sorted" | jq -s .)" --argjson k "$(jq -R . <<< "$expected_keys" | jq -s .)" \
    --argjson x "$(grep -oE '.{16}' <<< "$docs_masks" | jq -R . | jq -s .)" \
    '.=={version:"5.1.1",major:5,minor:1,patch:1,set:"algorand",manifest:$m,digests:$d,masks:$x,deposit:73700,platforms:$k}' \
    "$tmp/out/$manifest.proposal.json" > /dev/null || die "unexpected proposal.json"
[[ $(find "$tmp/out" -type f | wc -l) -eq 2 ]] || die "only the final manifest and its proposal land in the output"

# Determinism: other directory order, fresh work directory, and the manual release.sh chain.
mkdir "$tmp/files2"
while IFS= read -r f; do cp -p "$files/$f" "$tmp/files2/$f"; done < <(find "$files" -type f -printf '%f\n' | sort -r)
build --set algorand --files "$tmp/files2" --output "$tmp/out2" --keyring "$ring" > "$tmp/stdout2"
[[ $(final "$tmp/stdout2") == "$manifest" ]] || die "second build differs"
previous=()
while IFS= read -r key; do
    name=$(jq -er --arg k "$key" '.platforms[$k][1]|sub("\\{version\\}";"5.1.1";"g")' "$policy")
    base=$(jq -er '.asset_base|sub("\\{repo\\}";"algorand/go-algorand")|sub("\\{version\\}";"5.1.1")' "$policy")
    "$root/release.sh" "$files/$name" --platform "$key" --version "$v" --url "$base$name" --signature "$files/$name.sig" \
        --signature-url "$base$name.sig" --keyring "$ring" --output "$tmp/manual" "${previous[@]}" > "$tmp/manual-run" 2>> "$tmp/log" ||
        die "release.sh failed for $key"
    previous=(--extend "$tmp/manual/$(awk '$1=="manifest"{print $2}' "$tmp/manual-run").json")
done <<< "$expected_keys"
[[ ${previous[1]} == "$tmp/manual/$manifest.json" ]] || die "the manual --extend chain gives another manifest"

# Inputs that must stop the build.
mkdir "$tmp/partial"; cp "$files"/* "$tmp/partial/"; rm "$tmp/partial/node_stable_linux-arm64_$v.tar.gz"
refuse "missing $tmp/partial/node_stable_linux-arm64_$v.tar.gz for linux-arm64-archive; download https://github.com/algorand/go-algorand/releases/download/v5.1.1-stable/node_stable_linux-arm64_$v.tar.gz" \
    run --set algorand --files "$tmp/partial" --output "$tmp/bad" --keyring "$ring"
cp "$files/node_stable_linux-arm64_$v.tar.gz" "$tmp/partial/"; rm "$tmp/partial/algorand_stable_linux-amd64_$v.deb.sig"
refuse "missing $tmp/partial/algorand_stable_linux-amd64_$v.deb.sig for linux-amd64-deb" \
    run --set algorand --files "$tmp/partial" --output "$tmp/bad" --keyring "$ring"
cp "$files/algorand_stable_linux-amd64_$v.deb.sig" "$tmp/partial/"; rm "$tmp/partial/algorand-$v-1.x86_64.rpm.sig"
refuse "missing $tmp/partial/algorand-$v-1.x86_64.rpm.sig for linux-amd64-rpm" \
    run --set algorand --files "$tmp/partial" --output "$tmp/bad" --keyring "$ring"
cp "$files/algorand-$v-1.x86_64.rpm.sig" "$tmp/partial/"
rm "$tmp/partial/node_stable_linux-arm64_$v.tar.gz.sig"
refuse "missing $tmp/partial/node_stable_linux-arm64_$v.tar.gz.sig for linux-arm64-archive" \
    run --set algorand --files "$tmp/partial" --output "$tmp/bad" --keyring "$ring"
refuse 'darwin-amd64-archive has a signature' run --set algorand --files "$files" --output "$tmp/bad"
refuse 'unknown set other' run --set other --files "$files" --output "$tmp/bad"
[[ ! -e $tmp/bad ]] || die "a refused build wrote output"

# Windows FUNC: its own set, no signature, one digest.
build --set func-windows --files "$files" --output "$tmp/win" > "$tmp/win-out"
if ! grep -Fxq 'platforms 1' "$tmp/win-out" || grep -q '^skipped' "$tmp/win-out"; then die "unexpected Windows summary"; fi
[[ $(summary "$tmp/win-out" | grep -c '^algod ') -eq 1 && $(grep '^deposit' "$tmp/win-out") == 'deposit 41700' ]] || die "unexpected Windows digests"
# windows-amd64-func is platform_index 14: mask bit 14 alone.
[[ $(grep '^masks ' "$tmp/win-out" | cut -d' ' -f2) == 0000000000004000 ]] || die "unexpected Windows mask"
summary "$tmp/win-out" | grep -q "^algod $(hash_text 'algod windows') b64:[^ ]* windows-amd64-func$" || die "Windows algod line"

# --download: fetch into an empty folder, resume a partial file, never rewrite a complete one.
mkdir "$tmp/dl"
head -c 100 "$origin/algorand/algorand_stable_linux-arm64_$v.deb" > "$tmp/dl/algorand_stable_linux-arm64_$v.deb"
cp -p "$origin/algorand/node_stable_darwin-universal_$v.tar.gz" "$tmp/dl/"
touch -d '2020-01-01 00:00:00' "$tmp/dl/node_stable_darwin-universal_$v.tar.gz"
before=$(calls)
printf 'Authorization: Bearer test_token\n' > "$tmp/gh"
chmod 600 "$tmp/gh"
AUTOATTEST_GITHUB_HEADER_FILE="$tmp/gh" build --set algorand --files "$tmp/dl" --output "$tmp/out3" --keyring "$ring" --download > "$tmp/stdout3"
[[ $(wc -l < "$stub_calls.auth") -eq 2 && $(grep -c '^https://api.github.com/repos/' "$stub_calls.auth") -eq 2 ]] ||
    die "expected API-only authorization on both release record calls"
[[ $(final "$tmp/stdout3") == "$manifest" ]] || die "downloaded files give another manifest"
[[ $(($(calls) - before)) -eq 2 ]] || die "expected two release API calls for a set with --download"
cmp "$tmp/dl/algorand_stable_linux-arm64_$v.deb" "$origin/algorand/algorand_stable_linux-arm64_$v.deb" || die "partial file not resumed"
[[ $(date -r "$tmp/dl/node_stable_darwin-universal_$v.tar.gz" +%Y) == 2020 ]] || die "a complete file was rewritten"
! grep -Fq 'node_stable_darwin-universal_5.1.1.tar.gz' <(grep -v -e '\.sig$' -e api.github.com "$stub_calls") || die "a complete file was requested"
build --set func-windows --files "$tmp/dl" --output "$tmp/win2" --download > /dev/null
[[ -f $tmp/dl/node.tar.gz && ! -e $tmp/dl/node.tar.gz.sig ]] || die "Windows download"
cat "$origin/func-windows/node.tar.gz" "$origin/func-windows/node.tar.gz" > "$tmp/dl/node.tar.gz"
refuse 'is larger than the official asset' run --set func-windows --files "$tmp/dl" --output "$tmp/bad" --download
# node.tar.gz has the same name in every version: a complete-size file of another version is refused, not kept.
tr '\000-\377' '\001-\377\000' < "$origin/func-windows/node.tar.gz" > "$tmp/dl/node.tar.gz"
refuse "$tmp/dl/node.tar.gz does not match the official asset" run --set func-windows --files "$tmp/dl" --output "$tmp/bad" --download
# A partial file of another version resumes into the official size with wrong bytes: refused after the download.
head -c 20 "$origin/func-windows/node.tar.gz" | tr '\000-\377' '\001-\377\000' > "$tmp/dl/node.tar.gz"
refuse 'after download; remove it and retry' run --set func-windows --files "$tmp/dl" --output "$tmp/bad" --download

# Homebrew: the tap must be the official origin, clean, on its branch, and name this version and file.
upstream=$tmp/upstream; git init -q -b main "$upstream"; mkdir "$upstream/Formula"
formula() {
    printf 'class Algorand < Formula\n  desc "fixture"\n  url "https://github.com/algorand/go-algorand/releases/download/v%s-stable/node_stable_darwin-%s_%s.tar.gz"\n  sha256 "%s"\nend\n' \
        "$1" "${3:-universal}" "$1" "$2" > "$upstream/Formula/algorand.rb"
    git -C "$upstream" add Formula/algorand.rb
    git -C "$upstream" -c user.name=test -c user.email=test@example.invalid commit -qm "$1"
}
formula "$v" "$(hash_file "$files/node_stable_darwin-universal_$v.tar.gz")"
formula_commit=$(git -C "$upstream" rev-parse HEAD)
git clone -q "$upstream" "$tmp/tap"
# The official branch is fetched from .homebrew.repository: a copy of the scripts whose policy names the local upstream.
broot=$tmp/broot; mkdir "$broot"; cp -R "$root/lib" "$root/release.sh" "$root/release-version.sh" "$broot/"
official=file://$upstream
jq --arg u "$official" '.homebrew.repository=$u' "$policy" > "$broot/release-sources.json"
git -C "$tmp/tap" remote set-url origin "$official"
tapped=("$broot/release-version.sh" "$v" --set algorand --files "$files" --keyring "$ring" --tap "$tmp/tap" --output)
"${tapped[@]}" "$tmp/brew" > "$tmp/brew-out" 2>> "$tmp/log" || die "Homebrew build failed"
brew_digest=$(final "$tmp/brew-out"); brew_manifest=$tmp/brew/$brew_digest.json
if ! grep -Fxq 'platforms 14' "$tmp/brew-out" || grep -q '^skipped' "$tmp/brew-out"; then die "Homebrew keys not built"; fi
jq -e --arg c "$formula_commit" --arg f "$(hash_file "$tmp/tap/Formula/algorand.rb")" \
    '[.artifacts["darwin-amd64-brew","darwin-arm64-brew"]|.tap_commit==$c and .formula_sha256==$f]|all' "$brew_manifest" > /dev/null || die "Homebrew entries"
# A later tap commit that does not touch the formula (maintenance bot) gives the same manifest.
echo maintenance > "$upstream/README"; git -C "$upstream" add README
git -C "$upstream" -c user.name=test -c user.email=test@example.invalid commit -qm maintenance
git -C "$tmp/tap" pull -q --ff-only "$upstream" main
[[ $(git -C "$tmp/tap" rev-parse HEAD) != "$formula_commit" ]] || die "the tap did not move"
"${tapped[@]}" "$tmp/brew2" > "$tmp/brew2-out" 2>> "$tmp/log" || die "Homebrew build after a maintenance commit failed"
[[ $(final "$tmp/brew2-out") == "$brew_digest" ]] || die "a tap commit that does not touch the formula changed the manifest"
git -C "$tmp/tap" remote set-url origin https://github.com/other/homebrew-node.git
refuse "the tap origin is not $official" "${tapped[@]}" "$tmp/bad"
git -C "$tmp/tap" remote set-url origin "$official"
echo '# local' >> "$tmp/tap/Formula/algorand.rb"
refuse 'uncommitted changes in the tap formula' "${tapped[@]}" "$tmp/bad"
# skip-worktree hides the edit from git status; the committed formula is what counts.
git -C "$tmp/tap" update-index --skip-worktree Formula/algorand.rb
refuse 'the tap formula differs from HEAD:Formula/algorand.rb' "${tapped[@]}" "$tmp/bad"
brew_args=("$files/node_stable_darwin-universal_$v.tar.gz" --platform darwin-amd64-brew --version "$v" --output "$tmp/bad" --keyring "$ring"
    --url "https://github.com/algorand/go-algorand/releases/download/v5.1.1-stable/node_stable_darwin-universal_$v.tar.gz"
    --signature "$files/node_stable_darwin-universal_$v.tar.gz.sig" --formula "$tmp/tap/Formula/algorand.rb"
    --signature-url "https://github.com/algorand/go-algorand/releases/download/v5.1.1-stable/node_stable_darwin-universal_$v.tar.gz.sig")
refuse 'uncommitted formula' "$broot/release.sh" "${brew_args[@]}"
git -C "$tmp/tap" update-index --no-skip-worktree Formula/algorand.rb
git -C "$tmp/tap" -c user.name=test -c user.email=test@example.invalid commit -qam local
refuse 'the tap commit is not on the official main' "${tapped[@]}" "$tmp/bad"
# A remote-tracking ref set by hand does not make a side commit official.
git -C "$tmp/tap" update-ref refs/remotes/origin/main HEAD
refuse 'the tap commit is not on the official main' "${tapped[@]}" "$tmp/bad"
git -C "$tmp/tap" fetch -q "$upstream" +main:refs/remotes/origin/main; git -C "$tmp/tap" reset -q --hard origin/main
formula 5.1.0 "$(hash_file "$files/node_stable_darwin-universal_$v.tar.gz")"
git -C "$tmp/tap" fetch -q "$upstream" main:refs/remotes/origin/main; git -C "$tmp/tap" reset -q --hard origin/main
refuse 'the tap formula is for 5.1.0, not 5.1.1' "${tapped[@]}" "$tmp/bad"
formula "$v" "$(printf '%064d' 0)"
git -C "$tmp/tap" fetch -q "$upstream" main:refs/remotes/origin/main; git -C "$tmp/tap" reset -q --hard origin/main
refuse 'the tap formula sha256 differs' "${tapped[@]}" "$tmp/bad"
formula "$v" "$(hash_file "$files/node_stable_darwin-universal_$v.tar.gz")" arm64
git -C "$tmp/tap" fetch -q "$upstream" main:refs/remotes/origin/main; git -C "$tmp/tap" reset -q --hard origin/main
refuse 'the tap formula URL is not https://github.com/algorand/go-algorand/releases/download/v5.1.1-stable/node_stable_darwin-universal_5.1.1.tar.gz' "${tapped[@]}" "$tmp/bad"
refuse '--tap is only for a set with Homebrew keys' run --set func-windows --files "$files" --output "$tmp/bad" --tap "$tmp/tap"

# Mixed results: a wrapped release.sh changes the version, or the digests, in the last run.
mix=$tmp/mix; mkdir -p "$mix"; cp -R "$root/lib" "$root/release-sources.json" "$root/release-version.sh" "$mix/"
cp "$root/release.sh" "$mix/release-real.sh"
cat > "$mix/release.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
dir=$(cd "$(dirname "$0")" && pwd)
"$dir/release-real.sh" "$@" > "$dir/last"
d=$(awk '$1=="manifest"{print $2}' "$dir/last"); out='' platform=''
while (($#)); do case $1 in --output) out=$2;; --platform) platform=$2;; esac; shift; done
# LAST: tamper only the final run (release.sh re-verifies inherited entries against their version's record).
if [[ -n ${LAST:-} && $platform != "$LAST" ]]; then cat "$dir/last"; exit 0; fi
f=$out/$d.json
case ${TAMPER:-} in
  version) jq --arg k "$KEY" '.artifacts|=with_entries(if .key==$k then .value.version="5.1.2" else . end)' "$f" > "$f.new";;
  digests) jq --argjson m "$MOD" '[.artifacts|keys[]] as $k | .artifacts|=with_entries(.key as $n | (($k|index($n)) % $m|tostring) as $i | .value.algod_sha256=("0"*(64-($i|length))+$i))' "$f" > "$f.new";;
esac
if [[ -f $f.new ]]; then mv "$f.new" "$f"; fi; cat "$dir/last"
EOF
chmod +x "$mix/release.sh"
# One entry of many at another version (all, not any); and the one-entry Windows set.
TAMPER=version KEY=linux-amd64-deb LAST=$(tail -n1 <<< "$expected_keys") refuse 'an entry does not carry version 5.1.1' "$mix/release-version.sh" "$v" --set algorand --files "$files" --output "$tmp/bad" --keyring "$ring"
TAMPER=version KEY=windows-amd64-func refuse 'an entry does not carry version 5.1.1' "$mix/release-version.sh" "$v" --set func-windows --files "$files" --output "$tmp/bad"
# Both sides of the 8-digest limit: 12 keys modulo 9 give 9 distinct digests, modulo 8 give 8.
TAMPER=digests MOD=9 refuse 'the manifest has 9 distinct algod digests' "$mix/release-version.sh" "$v" --set algorand --files "$files" --output "$tmp/bad" --keyring "$ring"
TAMPER=digests MOD=8 "$mix/release-version.sh" "$v" --set algorand --files "$files" --output "$tmp/eight" --keyring "$ring" > "$tmp/eight.out" 2>> "$tmp/log" ||
    die "8 distinct digests must be accepted"
[[ $(summary "$tmp/eight.out" | grep -c '^algod ') -eq 8 && $(grep '^deposit' "$tmp/eight.out") == "deposit $((2500 + 400 * (58 + 40 * 8)))" ]] || die "expected 8 algod lines"
[[ ! -e $tmp/bad ]] || die "a refused build wrote output"

# NODEUP_RELEASE_STATE unset keeps release.sh as before: private state per run, same bytes.
one=("$root/release.sh" "$files/node_stable_linux-amd64_$v.tar.gz" --platform linux-amd64-archive --version "$v"
     --url "https://github.com/algorand/go-algorand/releases/download/v5.1.1-stable/node_stable_linux-amd64_$v.tar.gz")
before=$(calls)
"${one[@]}" --output "$tmp/plain1" > "$tmp/plain1.out"
"${one[@]}" --output "$tmp/plain2" > "$tmp/plain2.out"
[[ $(($(calls) - before)) -eq 2 ]] || die "unset state must not be shared between runs"
mkdir -m 700 "$tmp/shared"; before=$(calls)
NODEUP_RELEASE_STATE=$tmp/shared "${one[@]}" --output "$tmp/shared1" > "$tmp/shared1.out"
NODEUP_RELEASE_STATE=$tmp/shared "${one[@]}" --output "$tmp/shared2" > "$tmp/shared2.out"
[[ $(($(calls) - before)) -eq 1 ]] || die "a shared state must reuse the release record"
cmp "$tmp/plain1.out" "$tmp/shared1.out" || die "shared state changed the output"
cmp "$tmp/plain1.out" "$tmp/plain2.out" || die "repeated run changed the output"
diff -r "$tmp/plain1" "$tmp/shared1" || die "shared state changed the manifest"
refuse 'NODEUP_RELEASE_STATE must be a directory owned by you' env NODEUP_RELEASE_STATE="$tmp/absent" "${one[@]}" --output "$tmp/bad"
mkdir -m 777 "$tmp/open"; chmod 777 "$tmp/open"
refuse 'NODEUP_RELEASE_STATE must not be group or world writable' env NODEUP_RELEASE_STATE="$tmp/open" "${one[@]}" --output "$tmp/bad"
chmod 770 "$tmp/open"
refuse 'NODEUP_RELEASE_STATE must not be group or world writable' env NODEUP_RELEASE_STATE="$tmp/open" "${one[@]}" --output "$tmp/bad"
ln -s "$tmp/shared" "$tmp/link"
refuse 'NODEUP_RELEASE_STATE must be a directory owned by you' env NODEUP_RELEASE_STATE="$tmp/link" "${one[@]}" --output "$tmp/bad"
[[ ! -e $tmp/bad ]] || die "a refused release.sh run wrote output"
# Output and manifest recorded from release.sh before NODEUP_RELEASE_STATE existed (commit 945c73f), same fixture.
cmp "$fixtures/plain.out" "$tmp/plain1.out" || die "release.sh output differs from the recorded output"
diff -r "$fixtures/plain-manifest" "$tmp/plain1" || die "release.sh manifest differs from the recorded manifest"
echo 'PASS release-version: order, determinism, refusals, Homebrew tap checks, downloads, summary and proposal'
