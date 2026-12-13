# Enrollment renewals may replace grant IDs and reserialize the profile.
# All other fields, including the installation paths and gate, remain bound.
profile_identity() {
    jq -ceS 'del(.delegation_grants)' "$1" | openssl dgst -sha256 -r | cut -d' ' -f1
}
profile_matches_plan() {
    local plan=$1 expected
    jq -e --arg c "$(hash_file "$config")" '.native==2 and .config==$c' "$plan" >/dev/null && return 0
    expected=$(jq -er 'select(.native==2)|.profile_identity // empty' "$plan") || return 1
    [[ $expected == "$(profile_identity "$config")" ]]
}
# Sourced by updater.sh. Inputs are authenticated artifacts or trusted local configuration.
refuse_container() {
    local directory=$1 node_pid='' scope
    if [[ -f /.dockerenv || -f /run/.containerenv ]]; then die "unsupported install method: Docker/container"; fi
    if [[ $os == Linux && -r $directory/algod.pid ]]; then
        node_pid=$(cat "$directory/algod.pid")
        if [[ $node_pid =~ ^[1-9][0-9]*$ && -d /proc/$node_pid ]]; then
            scope=/proc/$node_pid
            if [[ -e $scope/root/.dockerenv || -e $scope/root/run/.containerenv ]] ||
               grep -Eq '(/docker/|docker-[[:xdigit:]]{12,}|/kubepods|/libpod-)' "$scope/cgroup"; then
                die "unsupported install method: Docker/container"
            fi
        fi
    fi
    # A bind mount can expose a container-local PID in a host-side data
    # directory. Check only a local Docker socket and request mount metadata.
    if [[ -d $directory ]] && command -v docker >/dev/null; then
        local socket=/var/run/docker.sock ids id mount real attempt
        if [[ ! -S $socket && -n ${XDG_RUNTIME_DIR:-} ]]; then socket=$XDG_RUNTIME_DIR/docker.sock; fi
        if [[ -S $socket && -w $socket ]]; then
            real=$(cd -P -- "$directory" && pwd)
            local docker_ids=()
            for attempt in 1 2; do
                ids=$(docker --host "unix://$socket" ps -aq) || die "cannot inspect local Docker installations"
                docker_ids=()
                while IFS= read -r id; do [[ -z $id ]] || docker_ids+=("$id"); done <<< "$ids"
                [[ -n ${docker_ids[0]:-} ]] || break
                # A container can disappear between list and inspect.
                if ! docker --host "unix://$socket" inspect --format '{{json .Mounts}}' "${docker_ids[@]}" > "$tmp/docker-mounts"; then
                    if [[ $attempt == 1 ]]; then continue; fi
                    die "cannot inspect local Docker mounts"
                fi
                jq -r '.[] | select(.Destination=="/algod" or .Destination=="/algod/data" or .Destination=="/var/lib/algorand") | .Source' "$tmp/docker-mounts" > "$tmp/docker-paths" || die "cannot identify Docker mount sources"
                while IFS= read -r mount; do
                    if [[ $directory -ef $mount || $real == "$mount/"* ]]; then die "unsupported install method: Docker/container"; fi
                done < "$tmp/docker-paths"
                break
            done
        fi
    fi
}
process_path() {
    if [[ $os == Linux ]]; then readlink "/proc/$1/exe"
    else /usr/sbin/lsof -a -p "$1" -d txt -Fn | awk '/^n.*\/algod$/{print substr($0,2); found++} END {if(found!=1)exit 1}'; fi
}
directory_id() {
    if [[ $os == Linux ]]; then stat -Lc '%d:%i' "$1"; else stat -Lf '%d:%i' "$1"; fi
}
boot_identity() {
    local id
    if [[ $os == Linux ]]; then id=$(cat /proc/sys/kernel/random/boot_id)
    else id=$(/usr/sbin/sysctl -n kern.bootsessionuuid); fi
    [[ $id =~ ^[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}$ ]] || die 'cannot identify the current boot'
    printf '%s\n' "$id"
}
installation_id() {
    local d b=brew
    d=$(directory_id "$data") || die "cannot identify data directory"
    # Homebrew legitimately moves its opt symlink to the new keg.
    if [[ $adapter != brew ]]; then b=$(directory_id "$bin") || die "cannot identify binary directory"; fi
    printf '%s/%s\n' "$d" "$b"
}
check_data_process() {
    local node_pid=$1 fd holders
    [[ -f $data/algod.lock && ! -L $data/algod.lock ]] || die "missing or linked algod data lock"
    if [[ $os == Linux ]]; then
        for fd in /proc/"$node_pid"/fd/*; do
            if [[ $fd -ef $data/algod.lock ]]; then return 0; fi
        done
    else
        # A failed lsof proves nothing; drop its output without failing the substitution.
        holders=$(/usr/sbin/lsof -nP -a -p "$node_pid" -Fp "$data/algod.lock" 2>/dev/null || echo 'lsof failed')
        [[ $holders != *'lsof failed' ]] || holders=''
        if grep -Fxq "p$node_pid" <<< "$holders"; then return 0; fi
    fi
    die "algod PID does not hold the configured data directory's lock file"
}
# Refresh the declared topology before every control operation, including
# crash recovery while the selected daemon is stopped.
check_installation_scope() {
    local allowed_pid=$1 d b other live found i count=0 selected=0
    local dirs=() bins=()
    if [[ -n ${inventory:-} ]]; then
        [[ -f $inventory && -r $inventory ]] || die "cannot read installation inventory"
        if ((EUID==0)); then trusted_path "$inventory"; fi
        jq -ej 'def path: type=="string" and startswith("/") and (test("[[:cntrl:]]")|not);
          select(type=="array" and length>0 and all(.[];(.data_dir|path) and (.binary_dir|path))) |
          .[] | .data_dir,"\u0000",.binary_dir,"\u0000"' "$inventory" > "$tmp/installations" || die "invalid installation inventory"
        while IFS= read -r -d '' d && IFS= read -r -d '' b; do
            [[ -d $d && -f $b/algod ]] || die "cannot identify declared installation: $d ($b/algod)"
            if [[ $d -ef $data || $b/algod -ef $bin/algod ]]; then
                [[ $d -ef $data && $b/algod -ef $bin/algod ]] || die "shared binary or data directory in inventory: $d ($b/algod)"
                selected=$((selected+1))
            else
                dirs+=("$d"); bins+=("$b"); count=$((count+1))
            fi
        done < "$tmp/installations"
        [[ $selected == 1 ]] || die "inventory must identify configured installation exactly once"
    fi
    ps -A -o pid=,stat=,comm= > "$tmp/processes" || die "cannot inspect running daemons"
    awk '$2 !~ /^Z/ && $0 ~ /(^|[[:space:]\/])algod$/ {print $1}' "$tmp/processes" > "$tmp/algod-pids"
    while IFS= read -r other; do
        [[ $other != "$allowed_pid" ]] || continue
        live=$(process_path "$other") || die "cannot identify neighboring algod PID $other"
        if [[ $os == Linux && ${live##*/} != algod && $live != *' (deleted)' && ! $live -ef $bin/algod ]]; then continue; fi
        [[ -n ${inventory:-} ]] || die "another algod is running; supply a complete installation inventory"
        found=false
        for ((i=0;i<count;i++)); do
            if [[ $live -ef ${bins[i]}/algod && -r ${dirs[i]}/algod.pid && $(cat "${dirs[i]}/algod.pid") == "$other" ]]; then
                (data=${dirs[i]}; check_data_process "$other") || die "cannot verify neighboring data directory for PID $other"
                found=true; break
            fi
        done
        [[ $found == true ]] || die "unidentified or shared algod PID $other"
    done < "$tmp/algod-pids"
}
check_binary_users() {
    local allowed_pid=$1 p holders
    check_installation_scope "$allowed_pid"
    if [[ $os == Linux ]]; then
        for p in /proc/[0-9]*/exe; do
            if [[ $p != "/proc/$allowed_pid/exe" && $p -ef $bin/algod ]]; then die "another process shares algod"; fi
        done
    else
        # -d txt limits the query to mapped executables, excluding ordinary reads. The substitution
        # itself must not fail: Bash 3.2's inherited ERR trap would log the guarded lsof exit.
        holders=$(/usr/sbin/lsof -nP -a -d txt -Fp "$bin/algod" 2>/dev/null || echo 'lsof failed')
        if [[ $holders == *'lsof failed' ]]; then
            holders=${holders%lsof failed}
            # lsof returns one when a stopped daemon has no matching process.
            [[ -z $holders && -z $allowed_pid && -f $bin/algod ]] || die "cannot verify users of the configured algod"
        fi
        while IFS= read -r p; do
            if [[ $p == p[0-9]* && ${p#p} != "$allowed_pid" ]]; then die "another process shares algod"; fi
        done <<< "$holders"
    fi
}
# The DEB maintainer script can restart both the default unit and instantiated
# algorand@ units. Refuse when either could act on a different node.
check_deb_services() {
    local listing instances default_state
    listing=$(systemctl list-units --all --plain --no-legend 'algorand@*.service') || die "cannot inspect Algorand service instances"
    instances=$(systemctl list-unit-files --no-legend 'algorand@*.service') || die "cannot inspect installed Algorand services"
    if awk '$1 ~ /^algorand@.+\.service$/ {found=1} END{exit !found}' <<< "$listing
$instances"; then die "DEB install hooks could restart an Algorand service instance"; fi
    if [[ $controller == nodekit || ( $controller == systemd && $unit == algorand.service ) ]]; then return 0; fi
    default_state=$(systemctl show -p LoadState --value algorand.service) || die "cannot inspect default Algorand service"
    [[ $default_state == masked ]] || die "DEB install hooks could restart algorand.service outside the configured controller"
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
    elif command -v brew >/dev/null; then
        # Probe without tripping the caller's ERR trap on macOS bash 3.2.
        local saved_err; saved_err=$(trap -p ERR)
        trap - ERR
        prefix=$(brew --prefix algorandfoundation/node/algorand 2>/dev/null) || prefix=''
        if [[ -n $prefix && "$prefix/bin/algod" -ef "$exe" ]]; then discovered=brew; fi
        [[ -z $saved_err ]] || eval "$saved_err"
    fi
}
check_debian_updates() {
    local settings
    settings=$(apt-config dump) || die "cannot inspect unattended-upgrade policy"
    if grep -Ei '^Unattended-Upgrade::(Allowed-Origins|Origins-Pattern):: ".*Algorand' <<< "$settings" >/dev/null; then
        awk 'tolower($1)=="unattended-upgrade::package-blacklist::" &&
            ($2=="\"algorand\";" || $2=="\"^algorand$\";") {found=1} END {exit !found}' <<< "$settings" ||
            die "exclude algorand in Unattended-Upgrade::Package-Blacklist before enabling gated updates"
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
        if [[ $action == scheduler-preflight ]]; then
            require_tools env
            runuser -u algorand -- /bin/bash -c '[[ -f $1 && -x $1 ]]' _ "$bin/goal" || die "algorand service account cannot execute $bin/goal"
        fi
    fi
}
# Check commands used after a release is authorized, including recovery paths.
check_scheduler_tools() {
    local tools=(awk cat chmod cmp cp cut date df dirname find grep mkdir mktemp mv od ps
                 readlink rm sed sleep sort stat sync tail touch tr uname wc "$bin/algod")
    case $os in
        Linux) tools+=(getent);;
        Darwin) tools+=(dscacheutil hostname ioreg cksum);;
    esac
    case $adapter in
        deb) tools+=(apt-config apt-get apt-mark dpkg dpkg-deb dpkg-query gpg ln lslocks);;
        rpm) tools+=(rpm rpmkeys gpg ln lslocks);;
        brew) tools+=(brew git xcrun launchctl);;
    esac
    case $controller in
        goal) tools+=("$bin/goal");;
        systemd) tools+=(systemctl);;
        launchd)
            tools+=(launchctl /bin/launchctl)
            if ((EUID != 0)); then tools+=(/usr/bin/sudo); fi;;
        nodekit)
            tools+=("$nodekit")
            if [[ $os == Linux ]]; then tools+=(systemctl); else tools+=(launchctl sudo); fi;;
    esac
    if [[ $os == Linux && -d /run/systemd/system && ( $adapter == deb || $adapter == rpm ) ]]; then tools+=(systemctl); fi
    require_tools "${tools[@]}"
    if [[ $adapter == brew ]]; then
        xcrun --find clang >/dev/null && xcrun --show-sdk-path >/dev/null || die 'Homebrew needs the active macOS developer tools and SDK (xcrun)'
        git --version >/dev/null || die 'Homebrew requires a working git executable'
    fi
}
check_scheduler() {
    [[ $os == Linux && $controller == goal && -n ${INVOCATION_ID:-} ]] || return 0
    local scope mode invocation
    for scope in --user --system; do
        # The self object identifies the calling process's unit in this manager.
        invocation=$(busctl "$scope" get-property org.freedesktop.systemd1 /org/freedesktop/systemd1/unit/self org.freedesktop.systemd1.Unit InvocationID 2>/dev/null) || continue
        invocation=$(awk '$1=="ay" && $2==16 {for(i=3;i<=NF;i++) printf "%02x",$i}' <<< "$invocation")
        [[ $invocation == "$INVOCATION_ID" ]] || continue
        mode=$(busctl "$scope" get-property org.freedesktop.systemd1 /org/freedesktop/systemd1/unit/self org.freedesktop.systemd1.Service KillMode 2>/dev/null) || continue
        [[ $mode != 's "process"' ]] || return 0
    done
    # Minimal systemd user managers can have a private control socket without
    # a session bus. Verify the calling cgroup's unit and the same invocation.
    local unit properties
    unit=$(awk -F: -v manager="/user@$EUID.service/" '($2=="" || $2=="name=systemd") && index($3,manager) {
        n=split($3, path, "/")
        for (i=n; i>0; i--) if (path[i] ~ /\.service$/) { print path[i]; exit }
    }' /proc/self/cgroup)
    if [[ -n $unit ]] && properties=$(systemctl --user show -p InvocationID -p KillMode -- "$unit" 2>/dev/null); then
        if grep -Fxq "InvocationID=$INVOCATION_ID" <<< "$properties" && grep -Fxq 'KillMode=process' <<< "$properties"; then return 0; fi
    fi
    die "scheduled goal controller requires KillMode=process in the updater service"
}
service_action() {
    local act=$1
    case "$controller" in
      goal) if [[ $(owner_of "$data") == "$EUID" ]]; then ALGORAND_DATA="$data" "$bin/goal" node "$act" -d "$data"; else runuser -u algorand -- env ALGORAND_DATA="$data" "$bin/goal" node "$act" -d "$data"; fi;;
      nodekit) if ALGORAND_DATA="$data" "$nodekit" "$act" -d "$data" </dev/null; then return; fi
        echo "NodeKit failed; using its native service" >&2
        if [[ $os == Linux ]]; then systemctl "$act" algorand.service; else sudo -n launchctl "$act" com.algorand.algod; fi;;
      systemd) systemctl "$act" "$unit";;
      launchd)
        local launch=(/bin/launchctl)
        if ((EUID != 0)); then launch=(/usr/bin/sudo -n /bin/launchctl); fi
        if [[ $act == stop ]]; then "${launch[@]}" bootout "system/$label"
        else "${launch[@]}" bootstrap system "/Library/LaunchDaemons/$label.plist"; fi;;
    esac
} 9>&-  # Daemons must not inherit the updater lock.
prune_cache() {
    local f name
    # The cache is private and locked. Limit removal to updater-managed names.
    find "$cache" -type f -mtime +30 -print > "$tmp/prune"
    while IFS= read -r f; do
        name=${f##*/}
        [[ $f == "$cache/$name" ]] || continue
        if [[ $name =~ ^[0-9a-f]{64}(\.part)?$ || $name == .download.* ]]; then rm -f "$f"; fi
    done < "$tmp/prune"
}
fetch() {
    local sum=$1 urls=$2 limit=$3 kind=${4:-manifest} targetfile part url size resumed transfer_rc
    hex64 "$sum" || die "invalid content digest"
    targetfile=$cache/$sum
    if [[ -f $targetfile && ! -L $targetfile && $(wc -c < "$targetfile") -le $limit && $(hash_file "$targetfile") == "$sum" ]]; then touch "$targetfile"; return; fi
    jq -er 'select(type=="array" and length>=1 and length<=8 and all(.[];type=="string" and test("^https://[^[:space:]#@]+\\z")))[]' <<< "$urls" > "$tmp/mirrors" || die "invalid HTTPS mirrors"
    part=$cache/$sum.part
    [[ ! -L $part && ( ! -e $part || -f $part ) ]] || die "invalid partial cache file"
    while IFS= read -r url; do
        resumed=false; size=0
        if [[ -s $part ]]; then
            size=$(wc -c < "$part")
            if ((size <= limit)) && [[ $(hash_file "$part") == "$sum" ]]; then mv -f "$part" "$targetfile"; return; fi
            if ((size >= limit)); then rm -f "$part"; else resumed=true; fi
        fi
        # A server may decline Range, or a stale partial may not match the digest.
        # Retry that origin once from zero after a failed resume.
        while :; do
            transfer_rc=0
            if (ulimit -f "$((limit/1024+1))"; download_file "$url" "$part" "$limit" "$kind"); then
                size=$(wc -c < "$part")
                if ((size > 0 && size <= limit)) && [[ $(hash_file "$part") == "$sum" ]]; then mv -f "$part" "$targetfile"; return; fi
                rm -f "$part"
            else transfer_rc=$?; fi
            [[ $resumed == true ]] || break
            # Preserve forward progress across several interrupted range requests.
            if [[ $transfer_rc =~ ^(18|28|56)$ && -s $part && $(wc -c < "$part") -gt $size ]]; then break; fi
            resumed=false; rm -f "$part"
        done
    done < "$tmp/mirrors"
    die "all mirrors failed verification or download"
}
# An installed binary-only build (its receipt names the running daemon and the ledger's early record of that
# digest carries the lasting binary-only mark) may be replaced by the same version's majority-approved public
# build, booked as a normal or automatic booking. Archive and FUNC only: packages need a newer package version.
# The early record was read by the decision at its round (ledger.sh running_early), from the same receipt.
same_version_replacement() {
    local receipt=$state/installed-release.json running
    [[ -f $receipt && ! -L $receipt ]] && jq -e --arg t "$old" '.target==$t and .binary_only==true' "$receipt" >/dev/null || return 1
    running=$(cat "$tmp/running-early" 2>/dev/null) || return 1
    [[ ${#running} == 86 ]] && (( (16#${running:68:2} & 2) && (release_flags & 4) == 0 )) && [[ $booking_kind == 0 || $booking_kind == 3 ]] || return 1
    [[ $adapter == archive || $adapter == func ]] || die 'same-version replacement needs a newer package version'
}
verify_release_signature() {
    # Set by the caller for a binary-only release or a signed early release: only the pinned Algorand keys count.
    if [[ -n ${pinned_reason:-} ]]; then verify_pinned_signature "$pinned_reason"; return; fi
    if [[ $adapter =~ ^(rpm|deb)$ || -n ${ring:-} ]] || jq -e '.require_signature==true' "$config" >/dev/null; then verify_sig; fi
}
verify_sig() {
    local sig
    sig=$(jq -er '.signature.sha256' "$tmp/item") || die "release signature required"
    fetch "$sig" "$(jq -c '.signature.urls' "$tmp/item")" 1048576 asset
    local key_url=''
    case ${adapter:-} in
        deb) key_url=$(jq -er .signing_keys.release "$policy");;
        rpm) key_url=$(jq -er .signing_keys.rpm "$policy");;
    esac
    verify_detached_signature "$ring" "$cache/$sig" "$artifact" "$key_url"
}
stage_archive() {
    local raw=$work/source.tar n name mode
    (ulimit -f 1572864; gzip -dc "$artifact" > "$raw")
    tar -tf "$raw" > "$tmp/members"
    [[ $(wc -l < "$tmp/members") -le 4096 ]] || die "too many archive members"
    mkdir "$work/files" "$work/backup"
    : > "$work/names"
    : > "$work/backup-digests"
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
            printf '%s %s\n' "$(hash_file "$work/backup/$n")" "$n" >> "$work/backup-digests"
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
        git -C "$tap" merge-base --is-ancestor HEAD "$commit" || die "incorrect Homebrew formula: local tap cannot fast-forward to the pinned recipe"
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
rpm_signature_ok() {
    local pkg=$1; shift
    rpmkeys "$@" --checksig --verbose "$pkg" > "$tmp/rpm-status" 2>&1 &&
        grep -Eiq 'signature.*: OK' "$tmp/rpm-status"
}

# With a third argument (space-separated primary fingerprints) only those keys of the ring are tried and imported:
# the pinned path imports only the pinned RPM key, never Algorand's deb/tar release key.
stage_rpm_signer() {
    local pkg=$1 keyring=$2 allowed=${3:-} fingerprint db
    [[ -s $keyring ]] || return 1
    mkdir -p -m 700 "$tmp/rpm-gpg"
    local gpg_args=(--no-options --batch --homedir "$tmp/rpm-gpg" --no-default-keyring --keyring "$keyring")
    while IFS= read -r fingerprint; do
        [[ $fingerprint =~ ^[[:xdigit:]]{40,64}$ ]] || continue
        [[ -z $allowed || " $allowed " == *" $fingerprint "* ]] || continue
        db=$(mktemp -d "$tmp/rpmdb.XXXXXXXX") || return 1
        gpg "${gpg_args[@]}" --armor --export-options export-minimal --export "$fingerprint" > "$tmp/rpm-key.asc" || return 1
        # Discover the actual embedded signer in a disposable RPM database.
        if rpmkeys --dbpath "$db" --import "$tmp/rpm-key.asc" && rpm_signature_ok "$pkg" --dbpath "$db"; then
            cp "$tmp/rpm-key.asc" "$work/rpm-key.asc" || return 1
            return 0
        fi
    done < <(gpg "${gpg_args[@]}" --with-colons --list-keys | awk -F: '$1=="pub"{primary=1} $1=="fpr" && primary {print $10; primary=0}')
    return 1
}

check_rpm_transaction() {
    local pkg=$1 trusted=${pinned_ring:-$ring} signer='configured keyring' allowed=''
    if [[ -n ${pinned_ring:-} ]]; then
        signer='the pinned Algorand keys'
        allowed=$(jq -er '.algorand_keys.rpm | select(type=="array" and length>0) | join(" ")' "$policy") || die 'missing pinned Algorand key fingerprints'
    fi
    if [[ -n $trusted ]]; then
        stage_rpm_signer "$pkg" "$trusted" "$allowed" || die "RPM signature not verified by $signer"
    fi
    if rpm_signature_ok "$pkg"; then
        rm -f "$work/rpm-key.asc"
        rpm -U --test "$pkg"; return
    fi
    grep -Eiq 'NOKEY|NOTFOUND|public key.*not (available|found)' "$tmp/rpm-status" || die "RPM signature invalid"
    if [[ -z $trusted ]] && ! stage_rpm_signer "$pkg" "${verified_ring:-}"; then
        fetch_vendor_key "$(jq -er .signing_keys.rpm "$policy")"
        stage_rpm_signer "$pkg" "$tmp/vendor.gpg" || die "vendor key does not verify RPM signature"
    fi
    # The embedded signature was just verified above. Simulate dependencies with
    # the real package database without changing the machine's keys during check.
    rpm -U --test --nosignature "$pkg"
}
prepare() {
    verify_release_signature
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
        # Simulation never downloads; --no-download would refuse when the node's APT lists
        # carry the same version from the vendor repo and APT plans that copy instead (B116).
        apt-get --simulate --no-remove --no-install-recommends install "$pkg" > "$tmp/apt"
        changes=$(awk '/^(Inst|Remv|Conf) /{print $2}' "$tmp/apt" | sort -u)
        [[ $changes == algorand ]] || die "APT would change other packages"
        printf '%s\n' "$old" > "$work/old-package";;
      rpm)
        local pkg=$work/algorand.rpm pv
        [[ $bin/algod == /usr/bin/algod ]] || die "unexpected package layout"
        ln "$artifact" "$pkg"; pv=$(jq -er .package_version "$tmp/item")
        [[ $(rpm -qp --qf '%{NAME} %{VERSION}-%{RELEASE} %{VERSION} %{ARCH} %{FILEDIGESTALGO}' "$pkg") == "algorand $pv $newver $(uname -m) 8" ]] || die "RPM package identity mismatch"
        rpm -qp --qf '[%{FILENAMES} %{FILEDIGESTS}\n]' "$pkg" | grep -Fx "$bin/algod $target" >/dev/null || die "RPM daemon digest mismatch"
        check_rpm_transaction "$pkg"; rpm -q --qf '%{VERSION}-%{RELEASE}' algorand > "$work/old-package";;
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
check_brew_formula() {
    [[ $(hash_file "$formula") == "$(jq -er .formula_sha256 "$tmp/item")" ]] || die "formula changed"
}
install_prepared() {
    case "$adapter" in
      func|archive) swap_files files;;
      deb) DEBIAN_FRONTEND=noninteractive dpkg --refuse-downgrade --force-confold --install "$work/algorand.deb";;
      rpm) rpm -U "$work/algorand.rpm";;
      brew) check_brew_formula; brew upgrade --build-from-source --formula algorandfoundation/node/algorand;;
    esac
}

verify_api_listener() {
    local pid=$1 port=$2 host=$3 inodes listeners fd
    [[ $host == 127.0.0.1 || $host == '[::1]' ]] || die 'expected a loopback API address'
    if [[ $os == Linux ]]; then
        local tables=(/proc/net/tcp); [[ ! -e /proc/net/tcp6 ]] || tables+=(/proc/net/tcp6)
        inodes=$(awk -v port="$(printf '%04X' "$port")" -v host="$host" '
            $4=="0A" && substr($2,length($2)-3)==port {
                ip=substr($2,1,length($2)-5)
                if ((host=="127.0.0.1" && (ip=="0100007F" || ip=="0000000000000000FFFF00000100007F")) ||
                    (host=="[::1]" && ip=="00000000000000000000000001000000")) exact=exact " " $10
                else if (ip=="00000000000000000000000000000000" || (host=="127.0.0.1" && ip=="00000000")) wildcard=wildcard " " $10
            }
            END {print (exact?exact:wildcard)}' "${tables[@]}") || die "cannot enumerate listening sockets"
        [[ -n $inodes ]] || die "no listening socket"
        listeners=$(readlink /proc/"$pid"/fd/* || :)
        for fd in $inodes; do grep -Fxq "socket:[$fd]" <<< "$listeners" || die "API port ownership mismatch"; done
    else
        listeners=$(/usr/sbin/lsof -nP -iTCP:"$port" -sTCP:LISTEN -Fptn | awk -v host="$host" -v port="$port" '
            /^p/ {pid=substr($0,2)}
            /^t/ {family=substr($0,2)}
            /^n/ {
                ip=substr($0,2); sub(":" port "$","",ip)
                if (ip==host || (host=="127.0.0.1" && ip=="[::ffff:127.0.0.1]")) exact[pid]=1
                else if ((ip=="*" && (family=="IPv6" || host=="127.0.0.1")) || ip=="[::]" || (ip=="0.0.0.0" && host=="127.0.0.1")) wildcard[pid]=1
            }
            END {for(p in exact) {print p; found=1}; if(!found) for(p in wildcard) print p}') || die "cannot enumerate listening sockets"
        [[ $listeners == "$pid" ]] || die "API port ownership mismatch"
    fi
}
