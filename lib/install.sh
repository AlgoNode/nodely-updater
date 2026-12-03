# Sourced by updater.sh. Inputs are authenticated artifacts or trusted local configuration.
process_path() {
    if [[ $os == Linux ]]; then readlink "/proc/$1/exe"
    else /usr/sbin/lsof -a -p "$1" -d txt -Fn | awk '/^n.*\/algod$/{print substr($0,2); found++} END {if(found!=1)exit 1}'; fi
}
owner_of() { if [[ $os == Linux ]]; then stat -c %u "$1"; else stat -f %u "$1"; fi; }
mode_of() { if [[ $os == Linux ]]; then stat -c %a "$1"; else stat -f %Lp "$1"; fi; }
trusted_path() {
    local p=$1 owner mode
    # macOS places these three root-owned system aliases under /private.
    if [[ $os == Darwin ]]; then
        local alias
        for alias in etc var tmp; do
            if [[ $p == "/$alias/"* && -L /$alias && $(readlink "/$alias") == "private/$alias" ]]; then
                p=/private$p
                break
            fi
        done
    fi
    local leaf=$p
    while [[ $p != / ]]; do
        [[ ! -L $p ]] || die "symlink in privileged path: $p"
        owner=$(owner_of "$p"); mode=$(mode_of "$p")
        [[ $owner == 0 ]] || die "untrusted privileged path owner: $p"
        if (( (8#$mode & 022) != 0 )); then
            [[ $p != "$leaf" && -d $p && -k $p ]] || die "writable privileged path: $p"
        fi
        p=${p%/*}; [[ -n $p ]] || p=/
    done
}
discover() {
    local directory=$1 exe=$2 result rootdir prefix
    rootdir=${FUNC_DATA_DIR:-/usr/share/func}
    [[ $os != Darwin ]] || rootdir=${FUNC_DATA_DIR:-/usr/local/share/func}
    discovered=archive
    if [[ $os == Linux ]] && command -v pacman >/dev/null && result=$(pacman -Qqo -- "$exe" 2>/dev/null); then
        die "pacman owns $exe ($result); unsupported package manager"
    fi
    if [[ "$directory" -ef "$rootdir/bin" ]]; then discovered=func; return; fi
    if [[ $os == Linux ]]; then
        if command -v dpkg-query >/dev/null && result=$(dpkg-query -S "$exe" 2>/dev/null); then
            [[ ${result%%: *} == algorand ]] || die "unexpected Debian owner: $result"; discovered=deb
        elif command -v rpm >/dev/null && result=$(rpm -qf --qf '%{NAME}' "$exe" 2>/dev/null); then
            [[ $result == algorand ]] || die "unexpected RPM owner: $result"; discovered=rpm
        fi
    elif command -v brew >/dev/null && prefix=$(brew --prefix algorandfoundation/node/algorand 2>/dev/null) && [[ "$prefix/bin/algod" -ef "$exe" ]]; then discovered=brew
    fi
}
check_func() {
    local parent=${bin%/*}
    [[ ! -e $parent/algorand.json && ! -e $parent/voi && ! -e $parent/voi.data ]] || die "adopted or shared FUNC node"
    if [[ -e $parent/node-update.json ]]; then jq -e '.mode=="notify" or .mode=="manual"' "$parent/node-update.json" >/dev/null || die "disable automatic FUNC node updates"; fi
    if [[ $os == Linux ]]; then
        local load; load=$(systemctl show voi.service -p LoadState --value)
        [[ $load != loaded ]] || die "shared FUNC Voi service"
    else [[ ! -e /Library/LaunchDaemons/func.voi.plist ]] || die "shared FUNC Voi service"; fi
}
check_goal_owner() {
    local uid; uid=$(owner_of "$data")
    if [[ $uid != "$EUID" ]]; then
        [[ $os == Linux && $adapter =~ ^(deb|rpm)$ && $EUID == 0 && $uid == "$(id -u algorand)" ]] || die "standalone goal requires the data owner"
        command -v runuser >/dev/null || die "missing runuser"
    fi
}
service_action() {
    local act=$1
    case "$controller" in
      goal) if [[ $(owner_of "$data") == "$EUID" ]]; then "$bin/goal" node "$act" -d "$data"; else runuser -u algorand -- "$bin/goal" node "$act" -d "$data"; fi;;
      nodekit) if "$nodekit" "$act" -d "$data" </dev/null; then return; fi
        echo "NodeKit failed; using its native service" >&2
        if [[ $os == Linux ]]; then systemctl "$act" algorand.service; else sudo -n launchctl "$act" com.algorand.algod; fi;;
      systemd) systemctl "$act" "$unit";;
      launchd) if [[ $act == stop ]]; then launchctl bootout "system/$label"; else launchctl bootstrap system "/Library/LaunchDaemons/$label.plist"; fi;;
    esac
} 9>&-  # Daemons must not inherit the updater lock.
fetch() {
    local sum=$1 urls=$2 limit=$3 kind=${4:-manifest} targetfile part url size
    hex64 "$sum" || die "invalid content digest"
    targetfile=$cache/$sum
    if [[ -f $targetfile && ! -L $targetfile && $(wc -c < "$targetfile") -le $limit && $(hash_file "$targetfile") == "$sum" ]]; then return; fi
    jq -er 'select(type=="array" and length>=1 and length<=8 and all(.[];type=="string" and test("^https://[^[:space:]#@]+$")))[]' <<< "$urls" > "$tmp/mirrors" || die "invalid HTTPS mirrors"
    part=$(mktemp "$cache/.download.XXXXXXXX")
    while IFS= read -r url; do
        if (ulimit -f "$((limit/1024+1))"; download_file "$url" "$part" "$limit" "$kind"); then
            size=$(wc -c < "$part")
            if ((size > 0 && size <= limit)) && [[ $(hash_file "$part") == "$sum" ]]; then mv -f "$part" "$targetfile"; return; fi
        fi
    done < "$tmp/mirrors"
    rm -f "$part"; die "all mirrors failed verification or download"
}
verify_sig() {
    local sig verifier
    sig=$(jq -er '.signature.sha256' "$tmp/item")
    fetch "$sig" "$(jq -c '.signature.urls' "$tmp/item")" 1048576 asset
    verifier=$(command -v gpgv || command -v gpgv2) || die "missing gpgv"
    [[ $ring == /* && -f $ring ]] || die "trusted release keyring required"
    "$verifier" --status-fd 1 --keyring "$ring" "$cache/$sig" "$artifact" > "$tmp/sig-status"
    grep -q '^\[GNUPG:\] VALIDSIG ' "$tmp/sig-status" || die "missing valid release signature"
    if grep -Eq '^\[GNUPG:\] (EXPKEYSIG|EXPSIG|REVKEYSIG|KEYEXPIRED|SIGEXPIRED|BADSIG|ERRSIG) ' "$tmp/sig-status"; then die "expired or invalid signing key"; fi
}
stage_archive() {
    local raw=$work/source.tar n name mode
    (ulimit -f 1572864; gzip -dc "$artifact" > "$raw")
    tar -tf "$raw" > "$tmp/members"
    [[ $(wc -l < "$tmp/members") -le 4096 ]] || die "too many archive members"
    mkdir "$work/files" "$work/backup"
    : > "$work/names"
    for n in algod goal algoh algotmpl kmd algokey algocfg diagcfg carpenter catchpointdump netgoal catchupsrv msgpacktool node_exporter tealcut tealdbg; do
        name=$(awk -v n="bin/$n" '$0==n || $0=="./"n {print}' "$tmp/members")
        [[ -n $name ]] || continue
        [[ $name != *$'\n'* ]] || die "duplicate $n"
        tar -tvf "$raw" "$name" > "$tmp/member"
        [[ $(cut -c1 "$tmp/member") == '-' ]] || die "non-regular archive member"
        (ulimit -f 393216; tar -xOf "$raw" "$name" > "$work/files/$n")
        if [[ -e $bin/$n && $adapter != brew ]]; then
            [[ -f $bin/$n && ! -L $bin/$n && $(owner_of "$bin/$n") == "$EUID" ]] || die "unsafe binary owner/type: $n"
            mode=$(mode_of "$bin/$n"); (( (8#$mode & 06000) == 0 )) || die "privileged file mode"
            cp -p "$bin/$n" "$work/backup/$n"
            printf '%s\n' "$n" >> "$work/names"
        fi
    done
    rm "$raw"
    [[ -s $work/files/goal && $(hash_file "$work/files/algod") == "$target" ]] || die "archive daemon digest mismatch"
}
prepare_brew() {
    local tap expected commit name=algorandfoundation/node/algorand cached
    export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1
    local upstream branch recipe head
    upstream=$(jq -er .homebrew.repository "$policy"); branch=$(jq -er .homebrew.branch "$policy")
    recipe=$(jq -er .homebrew.formula "$policy")
    tap=$(brew --repository algorandfoundation/node); formula=$tap/$recipe
    expected=$(jq -er .formula_sha256 "$tmp/item"); hex64 "$expected" || die "bad recipe digest"
    commit=$(jq -er .tap_commit "$tmp/item")
    [[ $commit =~ ^[0-9a-f]{40}$ && -z $(git -C "$tap" status --porcelain) && $(git -C "$tap" branch --show-current) == "$branch" ]] || die "tap has changed"
    git -C "$tap" -c http.followRedirects=false fetch --no-tags --no-recurse-submodules "$upstream" "refs/heads/$branch"
    head=$(git -C "$tap" rev-parse FETCH_HEAD)
    git -C "$tap" merge-base --is-ancestor "$commit" "$head" || die "recipe commit is outside the official branch"
    git -C "$tap" merge-base --is-ancestor HEAD "$head" || die "local tap is outside the official branch"
    git -C "$tap" show "$commit:$recipe" > "$tmp/formula"
    [[ $(hash_file "$tmp/formula") == "$expected" ]] || die "incorrect pinned recipe"
    if [[ $(hash_file "$formula") != "$expected" ]]; then
        git -C "$tap" merge-base --is-ancestor HEAD "$commit"
        git -C "$tap" merge --ff-only "$commit"
    fi
    [[ $(hash_file "$formula") == "$expected" ]] || die "incorrect Homebrew formula"
    brew info --json=v2 --formula "$name" | jq -e --arg v "$newver" --arg s "$sum" --slurpfile rules "$tmp/paths" '
        .formulae[0] | .urls.stable.url as $url | .versions.stable==$v and .urls.stable.checksum==$s and
        ($rules[0].assets | index($url)!=null) and (.installed|length)>0' >/dev/null || die "unexpected Homebrew source"
    cached=$(brew --cache --build-from-source "$name")
    if [[ ! -f $cached || $(hash_file "$cached") != "$sum" ]]; then
        local t; mkdir -p "$(dirname "$cached")"; t=$(mktemp "${cached}.XXXXXXXX"); cp "$artifact" "$t"; mv -f "$t" "$cached"
    fi
    brew fetch --build-from-source "$name"
    [[ $(hash_file "$cached") == "$sum" ]] || die "Homebrew cache differs"
}
prepare() {
    if [[ $adapter =~ ^(rpm|deb)$ ]] || jq -e '.signature!=null' "$tmp/item" >/dev/null || jq -e '.require_signature==true' "$config" >/dev/null; then verify_sig; fi
    case "$adapter" in
      func|archive|brew)
        stage_archive
        if [[ $adapter == brew ]]; then prepare_brew; fi;;
      deb)
        local pkg=$work/algorand.deb pv old audit changes
        [[ $bin/algod == /usr/bin/algod ]] || die "unexpected package layout"
        ln "$artifact" "$pkg"; pv=$(jq -er .package_version "$tmp/item")
        [[ $(dpkg-deb -f "$pkg" Package) == algorand && $(dpkg-deb -f "$pkg" Version) == "$pv" && ${pv%%-*} == "$newver" && $(dpkg-deb -f "$pkg" Architecture) == "$(dpkg --print-architecture)" ]] || die "Debian package identity mismatch"
        old=$(dpkg-query -W '-f=${Version}' algorand); dpkg --compare-versions "$pv" gt "$old"
        audit=$(dpkg --audit); [[ -z $audit ]] || die "repair dpkg first"
        apt-mark showhold > "$tmp/holds"; if grep -qx algorand "$tmp/holds"; then die "algorand is held"; fi
        dpkg-deb -x "$pkg" "$work/deb"
        [[ ! -L $work/deb/usr/bin/algod && $(hash_file "$work/deb/usr/bin/algod") == "$target" ]] || die "DEB daemon digest mismatch"
        apt-get --simulate --no-download --no-remove --no-install-recommends install "$pkg" > "$tmp/apt"
        changes=$(awk '/^(Inst|Remv|Conf) /{print $2}' "$tmp/apt" | sort -u)
        [[ $changes == algorand ]] || die "APT would change other packages"
        printf '%s\n' "$old" > "$work/old-package";;
      rpm)
        local pkg=$work/algorand.rpm pv
        [[ $bin/algod == /usr/bin/algod ]] || die "unexpected package layout"
        ln "$artifact" "$pkg"; pv=$(jq -er .package_version "$tmp/item")
        [[ $(rpm -qp --qf '%{NAME} %{VERSION}-%{RELEASE} %{VERSION} %{ARCH} %{FILEDIGESTALGO}' "$pkg") == "algorand $pv $newver $(uname -m) 8" ]] || die "RPM package identity mismatch"
        rpm -qp --qf '[%{FILENAMES} %{FILEDIGESTS}\n]' "$pkg" | grep -Fx "$bin/algod $target" >/dev/null || die "RPM daemon digest mismatch"
        rpmkeys --checksig --verbose "$pkg" > "$tmp/rpm"
        grep -Ei 'signature.*: OK' "$tmp/rpm" >/dev/null || die "RPM signature invalid"
        rpm -U --test "$pkg"; rpm -q --qf '%{VERSION}-%{RELEASE}' algorand > "$work/old-package";;
    esac
}
swap_files() {
    local source=$1 n t
    while IFS= read -r n; do
        [[ $n =~ ^[a-z][a-z0-9_]*$ ]] || die "invalid journal member"
        t=$(mktemp "$bin/.nodely.XXXXXXXX")
        cp -p "$work/backup/$n" "$t"
        if [[ $source == files ]]; then cat "$work/files/$n" > "$t"; fi
        mv -f "$t" "$bin/$n"
    done < "$work/names"
    sync
}
install_prepared() {
    case "$adapter" in
      func|archive) swap_files files;;
      deb) DEBIAN_FRONTEND=noninteractive dpkg --refuse-downgrade --force-confold --install "$work/algorand.deb";;
      rpm) rpm -U "$work/algorand.rpm";;
      brew) [[ $(hash_file "$formula") == "$(jq -er .formula_sha256 "$tmp/item")" ]] || die "formula changed"; brew upgrade --build-from-source --formula algorandfoundation/node/algorand;;
    esac
}
