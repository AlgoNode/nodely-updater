#!/bin/bash
# NodeUp one-line installer for macOS. Runs under the system Bash 3.2.
#
#   Run from a verified dispatcher. See contract/installer/README.md.
#
# It refuses before downloading unless a running, synchronized node holds an
# active participation key registered for its account. One prompt offers the
# automated setup or a custom one; the only other pause is the owner funding the
# delegation escrow from Pera Wallet.
set -Eeuo pipefail
export LC_ALL=C
umask 022

release_base=''
release_fingerprint='B13C12D9898E128C1136B022931AB1B112491E63'
install_dir=/opt/nodely-updater
config_dir=/etc/nodely-updater
state_dir=/var/lib/nodely-updater
config_file=$config_dir/node.json
log_file=/var/log/nodely-updater.log
job_label=org.nodely.updater
prepared_dir='/Library/Application Support/Nodely Updater'
sudoers_file=/etc/sudoers.d/nodely-updater

app_id='' creator='' mirror='' token='' public_name=''
telemetry=on delegate=ed25519 expiry_spec=31536000r
setup=auto no_prompt=false plan_only=false uninstall=false pinned_version='' archive_sha256=''
brew_bin='' brew_owner='' native_lock=''

usage() {
    cat >&2 <<'EOF'
Usage: install-macos.sh --app-id ID --creator ADDRESS --mirror HTTPS_URL [options]

  --app-id ID            Gate application ID from the deployment operator
  --creator ADDRESS      Gate creator address
  --mirror HTTPS_URL     HTTPS manifest mirror
  --token HEX            Ignored (older releases); the updater ships its own token
  --public-name NAME     Publish telemetry under @NAME instead of anon
  --telemetry on|off     Enable Nodely telemetry (default on)
  --delegate ed25519|falcon|ADDRESS   Delegate wallet to enroll (default ed25519)
  --expiry ROUND|7776000r|31536000r|63072000r   Absolute round or rounds to add (default 31536000r)
  --version X.Y.Z        Required NodeUp release (except --plan)
  --archive-sha256 HEX   Required SHA-256 from the approved dispatcher
  --release-base URL     Fetch the release from a mirror instead of GitHub
  --uninstall            Remove the managed job and archive the installation, preserving grant data
  --yes                  Automated setup without prompting
  --custom               Ask for telemetry, delegate and expiry
  --plan                 Show the plan and the verified node, then exit; installs nothing
EOF
}

say() { printf '%s  %s\n' "$1" "$2" >&2; }
die() { printf '🛑  Stopped: %s\n' "$*" >&2; exit 1; }
step() { printf '\n%s\n' "$1" >&2; }

while (( $# )); do
    case $1 in
        --app-id|--creator|--mirror|--token|--public-name|--telemetry|--delegate|--expiry|--version|--archive-sha256|--release-base)
            (( $# >= 2 )) && [[ -n $2 ]] || die "missing value for $1"
            case $1 in
                --app-id) app_id=$2;; --creator) creator=$2;; --mirror) mirror=$2;;
                --token) token=$2;; --public-name) public_name=${2#@};;
                --telemetry) telemetry=$2;; --delegate) delegate=$2;;
                --expiry) expiry_spec=$2;; --version) pinned_version=${2#v};;
                --archive-sha256) archive_sha256=$2;;
                --release-base) release_base=${2%/};;
            esac
            shift 2;;
        --yes|-y) setup=auto; no_prompt=true; shift;;
        --custom) setup=custom; shift;;
        --plan) plan_only=true; shift;;
        --uninstall) uninstall=true; shift;;
        -h|--help) usage; exit 0;;
        *) usage; die "unknown option $1";;
    esac
done

[[ $telemetry == on || $telemetry == off ]] || die 'telemetry must be on or off'
[[ $delegate == ed25519 || $delegate == falcon || $delegate =~ ^[A-Z2-7]{58}$ ]] || die 'delegate must be ed25519, falcon or an Algorand address'
[[ $expiry_spec == 7776000r || $expiry_spec == 31536000r || $expiry_spec == 63072000r || $expiry_spec =~ ^[1-9][0-9]{0,14}$ ]] || die 'expiry must be a round or 7776000r, 31536000r or 63072000r'
[[ -z $public_name ]] || { [[ ${#public_name} -le 254 && $public_name != *[[:cntrl:]]* ]] || die 'invalid public name'; }
if [[ $plan_only == false ]]; then
    [[ $pinned_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $archive_sha256 =~ ^[0-9a-f]{64}$ ]] ||
        die 'installation requires --version and --archive-sha256 from an approved dispatcher'
fi
[[ -n $release_base ]] || release_base=https://github.com/AlgoNode/nodely-updater/releases/download/v$pinned_version
case $release_base in
    https://*) release_proto='=https';;
    http://127.0.0.1*) release_proto='=https,http';;
    http://localhost*) release_proto='=https,http';;
    *) die 'release base must be https (http is allowed for loopback mirrors)';;
esac

[[ $(uname -s) == Darwin ]] || die 'this installer is for macOS'
(( EUID == 0 )) || die 'run the verified bootstrap command with sudo available'
# Root uses the system's own tools first. Homebrew's folders, /usr/local/bin on an Intel Mac included, belong to its user.
system_path=/usr/bin:/bin:/usr/sbin:/sbin
PATH=$system_path${PATH:+:$PATH}; export PATH; hash -r

prompt_fd=''
if [[ -t 0 ]]; then prompt_fd=0
elif { exec 3</dev/tty; } 2>/dev/null; then prompt_fd=3
fi
ask() { # $1 variable, $2 prompt, $3 default
    # The local must not share a name with any caller's variable, or printf -v writes the answer into this local.
    local ask_answer=''
    if [[ -n $prompt_fd ]]; then
        printf '%s' "$2" >&2
        IFS= read -r -u "$prompt_fd" ask_answer || ask_answer=''
    fi
    [[ -n $ask_answer ]] || ask_answer=$3
    printf -v "$1" '%s' "$ask_answer"
}

tmp=$(mktemp -d "${TMPDIR:-/private/tmp}/nodeup-install.XXXXXXXX") || die 'cannot create a temporary directory'
cleanup() {
    local rc=$?
    [[ -z ${native_lock:-} ]] || rm -f -- "$native_lock"
    rm -rf -- "$tmp"
    return "$rc"
}
trap cleanup EXIT

show_plan() {
    local telemetry_line='Enable Nodely telemetry for remote upgrade monitoring'
    [[ $telemetry == on ]] || telemetry_line="Do not enable Nodely telemetry (--telemetry off); telemetry already on in algod's configuration stays on"
    # The custom setup asks again, defaulting to this choice; --yes never asks.
    [[ $no_prompt == true ]] || telemetry_line="$telemetry_line; the custom setup asks first"
    sed "s/TELEMETRY_LINE/$telemetry_line/" >&2 <<'EOF'
NodeUp · macOS setup

 1  Check jq, curl and the release tools; setup installs missing ones with Homebrew, --plan only names them
 2  Locate the running validator and prove it is synced with an active participation key
 3  Verify the signed checksum list with GnuPG and check the NodeUp archive against the pinned SHA-256
 4  Replace any previous installation, write the node profile and grant the scheduled account passwordless launchctl
 5  TELEMETRY_LINE
 6  Create the upgrade delegate wallet and show its private recovery words and QR
 7  Print the payment QR and wait while your validator owner wallet funds the grant (a few ALGO, shown first)
 8  Install the five-minute job
 9  Remove the download and the scratch directory, keeping tools the job needs
EOF
}

# Find a Homebrew binary and its owner without assuming PATH under sudo.
find_brew() {
    local candidate
    brew_bin=''; brew_owner=''
    for candidate in /opt/homebrew/bin/brew /usr/local/bin/brew /usr/local/Homebrew/bin/brew; do
        if [[ -x $candidate ]]; then brew_bin=$candidate; break; fi
    done
    [[ -n $brew_bin ]] || return 1
    brew_owner=$(stat -f %Su "$(dirname "$brew_bin")/.." 2>/dev/null) || brew_owner=''
    [[ -n $brew_owner && $brew_owner != root ]] || brew_owner=${SUDO_USER:-root}
    [[ $brew_owner != root ]] || return 1
    case ":$PATH:" in
        *":$(dirname "$brew_bin"):"*) ;;
        *) PATH="$PATH:$(dirname "$brew_bin")"; export PATH; hash -r;;
    esac
    return 0
}

brew_as_owner() {
    sudo -n -u "$brew_owner" -H env HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 "$brew_bin" "$@"
}

# System LibreSSL has no SHA-512/256, which the delegation proofs need; the updater takes it from the system
# shasum (Perl Digest::SHA), so no Homebrew openssl ever runs in the job.
ensure_sha512_256() {
    [[ $(printf abc | /usr/bin/shasum -a 512256 2>/dev/null | cut -d' ' -f1) == 53048e2681941ef99b2e29b76b4c7dabe4c2d0c634fc6d46e0e2f13107e7af23 ]] ||
        die '/usr/bin/shasum has no SHA-512/256'
}

# A tool's path with every symlink followed.
resolved_tool() {
    local p=$1 dir
    while [[ -L $p ]]; do dir=$(cd -P "$(dirname "$p")" && pwd); p=$(readlink "$p"); [[ $p == /* ]] || p=$dir/$p; done
    printf '%s\n' "$p"
}
# A tool a root job may run: its resolved path and every directory above it are root-owned and not writable by
# others, and so is every library it loads outside /usr/lib and /System.
root_owned_tool() {
    local p lib libs
    p=$(resolved_tool "$1")
    root_owned_chain "$p" || return 1
    # Without the command line tools otool exists but fails: an unread library list is a refusal.
    libs=$(otool -L "$p" 2>/dev/null | awk 'NR>1 {print $1}' || :)
    [[ -n $libs ]] || return 1
    while read -r lib; do
        case $lib in /usr/lib/*|/System/*) continue;; esac
        root_owned_chain "$lib" || return 1
    done <<< "$libs"
}
# The folder a root job finds this tool in: the file's own, not that of a link someone else could repoint.
root_tool_dir() {
    local p
    p=$(resolved_tool "$1")
    [[ ${p##*/} == "${1##*/}" ]] && root_owned_tool "$p" || return 1
    printf '%s\n' "${p%/*}"
}
root_owned_chain() {
    local p=$1
    while [[ -n $p && $p != / ]]; do
        [[ -e $p && ! -L $p && $(stat -f %u "$p" 2>/dev/null) == 0 ]] || return 1
        (( (8#$(stat -f %Lp "$p") & 022) == 0 )) || [[ -d $p && -k $p ]] || return 1
        p=${p%/*}
    done
}

ensure_tools() {
    step '🧰  Checking jq, curl and the release tools'
    local missing='' tool
    for tool in jq curl tar shasum; do
        command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
    done
    if [[ -n $missing ]]; then
        find_brew || die "missing$missing; install Homebrew or install the tools with your package manager"
        [[ $plan_only == false ]] ||
            die "missing$missing: --plan installs nothing; setup would install the missing tools with Homebrew"
        # macOS ships curl, tar and shasum; Homebrew's curl is keg-only, so installing it would not put it on PATH.
        case " $missing " in *' curl '*|*' tar '*|*' shasum '*)
            die "missing$missing: curl, tar and shasum are part of macOS; check root's PATH includes /usr/bin";;
        esac
        brew_as_owner install jq || die 'could not install jq'
        hash -r
        for tool in jq curl tar shasum; do
            command -v "$tool" >/dev/null 2>&1 || die "still missing $tool"
        done
    fi
    jq -e . >/dev/null <<<'{}' || die 'jq is unusable'
    ensure_sha512_256
}

# Binary-only releases install only after gpgv verifies Algorand's signature with the keys pinned in NodeUp.
# Without gpgv the node keeps running and refuses those releases and early releases on platforms Algorand signs
# (lib/sources.sh release_checks); setup offers Homebrew gnupg, --plan names it.
binary_only_releases() {
    step '🔏  Binary-only releases'
    local answer=Y
    if ! command -v gpgv >/dev/null 2>&1 && [[ $plan_only == false ]] && find_brew; then
        [[ $no_prompt == true ]] || ask answer 'Install gnupg with Homebrew to verify binary-only releases? [Y/n]: ' Y
        case ${answer:0:1} in [nN]) ;; *) brew_as_owner install gnupg >&2 || say '⚠️ ' 'could not install gnupg'; hash -r;; esac
    fi
    if command -v gpgv >/dev/null 2>&1; then
        gpgv_dir=$(dirname "$(command -v gpgv)")
        say '✅' 'gpgv found: binary-only releases are verified with the pinned Algorand keys'
    else
        say '⚠️ ' 'gpgv is missing: this node will refuse binary-only releases and early releases that Algorand signs; install gnupg (Homebrew) to verify them'
    fi
}

# Local algod reads. The token stays on the machine and the API is loopback only.
api_get() { # data dir, port, route, output
    local token status
    token=$(cat "$1/algod.admin.token" 2>/dev/null) || token=$(cat "$1/algod.token" 2>/dev/null) || return 1
    [[ $token =~ ^[A-Za-z0-9._-]+$ ]] || return 1
    status=$(curl -q --silent --show-error --noproxy '*' --proto '=http' --max-time 12 \
        --max-filesize 8388608 --header "X-Algo-API-Token: $token" -o "$4" -w '%{http_code}' \
        "http://127.0.0.1:$2$3") || return 1
    [[ $status == 200 ]]
}

# Before anything is downloaded or replaced: the gate this installer was given must exist on the node's network
# with the expected creator. A one-liner for another network stops here, leaving any installation untouched.
check_gate() {
    [[ -n $app_id ]] || return 0
    [[ $app_id =~ ^[1-9][0-9]*$ ]] || die 'supply --app-id from the deployment operator'
    [[ $creator =~ ^[A-Z2-7]{58}$ ]] || die 'supply --creator from the deployment operator'
    local found
    if ! api_get "$node_data" "$port" "/v2/applications/$app_id" "$tmp/gate" ||
        ! found=$(jq -er '.params.creator|strings' "$tmp/gate"); then
        die "gate app $app_id does not exist on this node's network: this installer targets another network"
    fi
    [[ $found == "$creator" ]] ||
        die "app $app_id on this node's network was not created by the gate creator: this installer targets another network"
    say '🚦' "Gate app $app_id found on this node's network"
}

node_pid='' node_data='' node_bin='' node_round='' node_uid='' node_user='' node_port=''

# algod's own telemetry switch on the selected node: Enable in the instance logging.config, else in the daemon
# account's ~/.algorand/logging.config, as algod reads them. --telemetry off never turns it off.
# With nodely, only telemetry sent to Nodely counts.
algod_telemetry_on() {
    local file=$node_data/logging.config home
    [[ -n $node_data ]] || return 1
    if [[ ! -e $file && ! -L $file ]]; then
        [[ -n $node_uid ]] || return 1
        home=$(dscacheutil -q user -a uid "$node_uid" 2>/dev/null | awk '/^dir: /{sub(/^dir: /,""); print; exit}') || home=''
        [[ $home == /* ]] || return 1
        file=$home/.algorand/logging.config
    fi
    [[ -f $file && ! -L $file && -r $file ]] || return 1
    if [[ ${1:-} == nodely ]]; then
        jq -e '.Enable==true and ((.URI // "") | tostring | rtrimstr("/")) == "https://tel.4160.nodely.io"' "$file" >/dev/null 2>&1
    elif command -v jq >/dev/null 2>&1; then jq -e '.Enable==true' "$file" >/dev/null 2>&1
    else grep -Eq '"Enable"[[:space:]]*:[[:space:]]*true' "$file"; fi
}
# The telemetry this node ends up with, for the plan line, the telemetry step and the summary.
telemetry_state() {
    if [[ $telemetry == on ]]; then echo on
    elif algod_telemetry_on; then echo 'on (already enabled on this node)'
    else echo off; fi
}

# probe_synced=true once the node passed the sync checks, so a refusal can tell catchup from a missing key.
probe_node() { # pid, data dir, binary dir
    probe_synced=false
    local pid=$1 data=$2 bin=$3 net port round acct
    [[ -f $data/algod.pid && $(cat "$data/algod.pid") == "$pid" ]] || return 1
    net=$(cat "$data/algod.net" 2>/dev/null) || return 1
    port=${net##*:}
    [[ $port =~ ^[1-9][0-9]{0,4}$ && $port -le 65535 ]] || return 1
    api_get "$data" "$port" /v2/status "$tmp/status" || return 1
    jq -e '(."last-round"|type=="number" and .>0 and floor==.) and ."catchup-time"==0 and (."time-since-last-round"//0)<120000000000
        and (."stopped-at-unsupported-round"!=true)' "$tmp/status" >/dev/null || return 1
    round=$(jq -er '."last-round"' "$tmp/status") || return 1
    api_get "$data" "$port" "/v2/blocks/$round?format=json&header-only=true" "$tmp/block" || return 1
    jq -e --argjson r "$round" --argjson now "$(date +%s)" \
        '.block|select(.rnd==$r and (.ts|type=="number") and .ts<=($now+30) and .ts>=($now-120))' "$tmp/block" >/dev/null || return 1
    probe_synced=true
    api_get "$data" "$port" /v2/participation "$tmp/keys" || return 1
    # Match the updater's local effective windows as well as each key's
    # nominal vote interval. A superseded key can still be present on disk.
    jq -e --argjson r "$round" '
        def uint: type=="number" and .>=0 and floor==.;
        select(type=="array") |
        map(select((.address|test("^[A-Z2-7]{58}\\z")) and
            ([.key."vote-first-valid",.key."vote-last-valid",(."effective-first-valid"//0),(."effective-last-valid"//$r)]|all(.[];uint)) and
            .key."vote-first-valid"<=$r and .key."vote-last-valid">=$r and
            (."effective-first-valid"//0)<=$r and (."effective-last-valid"//$r)>=$r)) |
        group_by(.address) | map({key:.[0].address, value:map(.key | [."vote-participation-key",."selection-participation-key"])}) |
        from_entries' "$tmp/keys" > "$tmp/eligible" || return 1
    jq -er 'keys[]' "$tmp/eligible" > "$tmp/active" || return 1
    while IFS= read -r acct; do
        api_get "$data" "$port" "/v2/accounts/$acct?exclude=all" "$tmp/account" || return 1
        if jq -e --arg a "$acct" --argjson r "$round" --slurpfile eligible "$tmp/eligible" '
            def uint: type=="number" and .>=0 and floor==.;
            def pubkey: type=="string" and test("^[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=\\z") and .!=("A"*43+"=");
            select(.address==$a and .status=="Online" and (.round|uint) and .round>=$r) | .participation |
            select((."vote-first-valid"|uint) and (."vote-last-valid"|uint) and ."vote-first-valid"<=$r and $r<=."vote-last-valid") |
            [."vote-participation-key",."selection-participation-key"] |
            select(all(.[];pubkey)) as $reg | any($eligible[0][$a][]; .==$reg)' "$tmp/account" >/dev/null; then
            node_pid=$pid; node_data=$data; node_bin=$bin; node_round=$round
            node_uid=$(ps -p "$pid" -o uid= | tr -d ' ')
            [[ $node_uid =~ ^[0-9]+$ ]] || return 1
            node_user=$(id -un "$node_uid") || return 1
            node_port=$port
            return 0
        fi
    done < "$tmp/active"
    return 1
}

find_running_nodes() {
    local pid stat comm bin data
    ps -A -o pid=,stat=,comm= > "$tmp/processes" || die 'cannot list processes'
    : > "$tmp/candidates"
    while read -r pid stat comm; do
        case $stat in Z*) continue;; esac
        case ${comm##*/} in algod*) ;; *) continue;; esac
        bin=$(/usr/sbin/lsof -a -p "$pid" -d txt -Fn 2>/dev/null | awk '/^n.*\/algod$/{print substr($0,2); exit}') || bin=''
        [[ -n $bin ]] || continue
        data=$(/usr/sbin/lsof -nP -a -p "$pid" -Fn 2>/dev/null | awk '/^n\/.*\/algod\.lock$/{print substr($0,2,length($0)-12); exit}') || data=''
        [[ -n $data ]] || continue
        printf '%s\t%s\t%s\n' "$pid" "$data" "${bin%/*}" >> "$tmp/candidates"
    done < "$tmp/processes"
}

discover_node() {
    step '🔎  Finding the running validator'
    find_running_nodes
    [[ -s $tmp/candidates ]] || die 'no running algod: start the node and wait for it to sync, then rerun this installer'
    local pid data bin count=0 found='' p d synced=false
    while IFS=$'\t' read -r pid data bin; do
        if probe_node "$pid" "$data" "$bin"; then
            count=$((count+1)); found="$pid"$'\t'"$data"$'\t'"$bin"
        elif [[ $probe_synced == true ]]; then synced=true
        fi
    done < "$tmp/candidates"
    if (( count == 0 )) && [[ $synced == true ]]; then
        die 'the running node is synced but has no active participation key registered on chain: generate a participation key on this node, register it on chain by taking the account online with it, then rerun'
    fi
    (( count > 0 )) || die 'the running node is not synced: wait for catchup to finish and rerun'
    if (( count > 1 )); then
        printf 'More than one eligible node is running:\n' >&2
        while IFS=$'\t' read -r p d _; do printf '  PID %s  %q\n' "$p" "$d" >&2; done < "$tmp/candidates"
        die 'stop or reconfigure the other node, or use updater.sh configure for this one'
    fi
    node_pid=${found%%$'\t'*}
    found=${found#*$'\t'}
    node_data=${found%%$'\t'*}
    node_bin=${found#*$'\t'}
    say '✅' "Running validator PID $node_pid at $node_data"
    say '🔑' "Active participation key registered on chain at round $node_round"
}

# A system LaunchDaemon owns the daemon when its label reports this PID.
find_label() {
    local pid=$1 plist label
    for plist in /Library/LaunchDaemons/*.plist; do
        [[ -f $plist ]] || continue
        label=${plist##*/}; label=${label%.plist}
        [[ $label =~ ^[A-Za-z0-9_.-]+$ ]] || continue
        if launchctl print "system/$label" 2>/dev/null | awk -v p="$pid" '$1=="pid" && $3==p {found=1} END {exit !found}'; then
            printf '%s\n' "$label"; return 0
        fi
    done
    return 1
}

adapter='' controller='' controller_label='' scheduled_user='' scheduled_uid=''
decide_node() {
    step '⚙️   Selecting the installation adapter and controller'
    local prefix nodekit
    adapter=archive
    if [[ ${node_bin%/} == "${FUNC_DATA_DIR:-/usr/local/share/func}/bin" ]]; then
        adapter=func
    elif [[ -n $brew_bin ]]; then
        prefix=$(sudo -n -u "$brew_owner" -H "$brew_bin" --prefix algorandfoundation/node/algorand 2>/dev/null) || prefix=''
        if [[ -n $prefix && "$prefix/bin/algod" -ef "$node_bin/algod" ]]; then adapter=brew; fi
    fi
    nodekit=''
    [[ -z $brew_bin ]] || nodekit=$brew_bin
    [[ -z $nodekit ]] || nodekit=$(dirname "$brew_bin")/nodekit
    case $adapter in
        func) controller=launchd; controller_label=func.algorand; scheduled_user=root; scheduled_uid=0;;
        brew|archive)
            if controller_label=$(find_label "$node_pid"); then
                controller=launchd; scheduled_user=$node_user; scheduled_uid=$node_uid
            elif [[ $adapter == brew && -x $nodekit ]]; then
                controller=nodekit; scheduled_user=$node_user; scheduled_uid=$node_uid
            else
                controller=goal; scheduled_user=$node_user; scheduled_uid=$node_uid
            fi;;
    esac
    [[ $scheduled_uid == "$node_uid" || $scheduled_uid == 0 ]] || die 'scheduled account must be the node owner or root'
    say '🧩' "Adapter $adapter · controller $controller${controller_label:+ ($controller_label)} · job runs as $scheduled_user"
}

customize() {
    local reply=''
    [[ $setup == custom ]] || return 0
    if [[ $telemetry == on ]]; then ask reply 'Enable Nodely telemetry? [Y/n]: ' y
    else ask reply 'Enable Nodely telemetry? [y/N]: ' n; fi
    case ${reply:0:1} in [yY]) telemetry=on;; [nN]) telemetry=off;; esac
    ask reply 'Delegate wallet: [1] Ed25519 (Pera Algo25)  [2] Falcon-1024: ' 1
    case $reply in 2) delegate=falcon;; *) delegate=ed25519;; esac
    ask reply 'Grant length in rounds [1] 7,776,000  [2] 31,536,000  [3] 63,072,000: ' 2
    case $reply in 1) expiry_spec=7776000r;; 3) expiry_spec=63072000r;; *) expiry_spec=31536000r;; esac
}

expiry_round() {
    local rounds
    case $expiry_spec in
        *r) rounds=${expiry_spec%r};;
        *) printf '%s\n' "$expiry_spec"; return;;
    esac
    printf '%s\n' "$((node_round+rounds))"
}

fetch_release() {
    local actual
    command -v gpg >/dev/null 2>&1 || die 'install GnuPG to verify the NodeUp release signature'
    version=$pinned_version
    release_name=nodely-updater-$version.tar.gz
    step '📦  Downloading and verifying the NodeUp release'
    curl -q -fsSL --proto "$release_proto" --connect-timeout 12 --max-time 60 \
        -o "$tmp/SHA256SUMS" -- "$release_base/SHA256SUMS" ||
        die 'cannot download SHA256SUMS'
    curl -q -fsSL --proto "$release_proto" --connect-timeout 12 --max-time 60 \
        -o "$tmp/SHA256SUMS.asc" -- "$release_base/SHA256SUMS.asc" || die 'cannot download SHA256SUMS.asc'
    # Only the embedded public key is trusted. Never use or clean up the caller's keyring.
    mkdir -m 700 "$tmp/gnupg"
    local gpg_args=(--no-options --batch --no-autostart --homedir "$tmp/gnupg")
    gpg "${gpg_args[@]}" --quiet --import <<'EOF'
-----BEGIN PGP PUBLIC KEY BLOCK-----

mDMEZ4QSzBYJKwYBBAHaRw8BAQdAnY+fRUmskzSTHJD40KuC8ib+DeSvtrCyh8xX
JndS4Vy0KFBhd2XFgiBQaWVyxZtjaW9uZWsgPHNlY3VyaXR5QG5vZGVseS5pbz6I
mQQTFgoAQRYhBLE8EtmJjhKMETawIpMasbESSR5jBQJnhBLMAhsDBQkFo5qABQsJ
CAcCAiICBhUKCQgLAgQWAgMBAh4HAheAAAoJEJMasbESSR5jAZIA/0OZc1fZTO8S
kAL+Ao9Ju2lGdY7nFQDTHx75w/CFlgpgAQDnB9DU92S1l4tNO39xceUq3qp/Ywxm
5zgIXc9/roQ5Bbg4BGeEEswSCisGAQQBl1UBBQEBB0CeCoLpZcpgsezqhNrwSmxg
lt6mwmnAXyKPiG/kZs/SYAMBCAeIfgQYFgoAJhYhBLE8EtmJjhKMETawIpMasbES
SR5jBQJnhBLMAhsMBQkFo5qAAAoJEJMasbESSR5jHeYBANxUhi6QevxUv2TDxXE7
5/awmpuj12BXxSZrxX8UCoroAP94HAt0qgfPpL2CgzhmlNQ3fOuN1nH6If5cO9ER
/fTzCA==
=n1zm
-----END PGP PUBLIC KEY BLOCK-----
EOF
    gpg "${gpg_args[@]}" --verify "$tmp/SHA256SUMS.asc" "$tmp/SHA256SUMS" >/dev/null 2>&1 ||
        die 'release signature does not verify against the NodeUp release key'
    say '🔏' "Signature verified for $release_fingerprint"
    awk -v n="$release_name" -v pin="$archive_sha256" '
        $2 == n { count++; if ($0 != pin "  " n) bad=1 }
        END { exit (count != 1 || bad) }' "$tmp/SHA256SUMS" ||
        die 'signed archive checksum does not match the pinned release'
    curl -q -fsSL --proto "$release_proto" --connect-timeout 12 --max-time 300 \
        -o "$tmp/$release_name" -- "$release_base/$release_name" || die 'cannot download the release archive'
    actual=$(shasum -a 256 "$tmp/$release_name")
    [[ ${actual%% *} == "$archive_sha256" ]] || die 'release archive digest mismatch'
    say '✅' "NodeUp $version downloaded and verified"
}

extract_release() {
    local stage="$tmp/extract"
    mkdir -m 700 "$stage"
    tar -tzf "$tmp/$release_name" > "$tmp/members" || die 'cannot list the release archive'
    awk -v p="nodely-updater-$version/" 'index($0,p)!=1 || $0 ~ /\/\.\.\// || $0 ~ /^\// {print; bad=1} END {exit bad}' "$tmp/members" ||
        die 'unexpected member in the release archive'
    tar -tvzf "$tmp/$release_name" | awk 'substr($1,1,1)=="l" {print; bad=1} END {exit bad}' ||
        die 'the release archive contains a symlink'
    tar -xzf "$tmp/$release_name" -C "$stage" || die 'cannot unpack the release archive'
    # The release is archived with umask 0002 and root keeps those modes; uninstall runs helpers from here, and they
    # refuse a group-writable privileged path.
    chmod -R go-w "$stage" || die 'cannot protect the unpacked release'
    source=$stage/nodely-updater-$version
    [[ -f $source/updater.sh && -f $source/release-sources.json ]] || die 'release archive is incomplete'
}

install_files() {
    local path
    step '📂  Installing NodeUp scripts'
    if [[ -e $install_dir ]]; then
        say '🧹' "Replacing the previous installation at $install_dir"
        rm -rf -- "$install_dir"
    fi
    install -d -m 755 -o root -g wheel "$install_dir" || die "cannot create $install_dir"
    for path in updater.sh dry-upgrade.sh enable-nodely-telemetry.sh enable-nodely-telemery.sh install-scheduler.sh install-macos.sh release-sources.json examples lib contract; do
        [[ -e $source/$path ]] || continue
        cp -R "$source/$path" "$install_dir/" || die "cannot copy $path"
    done
    chown -R root:wheel "$install_dir"
    chmod -R go-w "$install_dir"
    [[ -x $install_dir/updater.sh ]] || die 'installed updater.sh is not executable'
    local guard_output
    guard_output=$("$install_dir/updater.sh" help 2>&1) || true
    [[ $guard_output == *'updater.sh enroll'* ]] ||
        die "release $version predates the one-line installer; publish a newer release or pass --release-base"
    say '✅' "Scripts installed under $install_dir"
}

run_as_scheduled() {
    if [[ $scheduled_uid == 0 ]]; then
        if [[ -n $prompt_fd ]]; then env PATH="$job_path" "$@" <&$prompt_fd
        else env PATH="$job_path" "$@" </dev/null; fi
    else
        if [[ -n $prompt_fd ]]; then
            sudo -n -u "$scheduled_user" -H env PATH="$job_path" HOME="$job_home" "$@" <&$prompt_fd
        else
            sudo -n -u "$scheduled_user" -H env PATH="$job_path" HOME="$job_home" "$@" </dev/null
        fi
    fi
}

write_profile() {
    step '🧾  Writing the node profile'
    local genesis args=()
    api_get "$node_data" "$port" /v2/transactions/params "$tmp/params" || die 'cannot read the network parameters from the local node'
    genesis=$(jq -er '."genesis-hash"|select(type=="string" and test("^[A-Za-z0-9+/]{43}=\\z"))' "$tmp/params") ||
        die 'cannot read the network genesis hash from the local node'
    install -d -m 700 "$config_dir" "$state_dir"
    if [[ $scheduled_uid == 0 ]]; then chown root "$config_dir" "$state_dir"
    else chown "$scheduled_user" "$config_dir" "$state_dir"; fi
    args=( configure --data-dir "$node_data" --state-dir "$state_dir"
        --app-id "$app_id" --creator "$creator" --genesis-hash "$genesis" --mirror "$mirror" )
    case $controller in
        launchd) args+=(--controller launchd); [[ -z $controller_label ]] || args+=(--label "$controller_label");;
        nodekit) args+=(--nodekit "$(dirname "$brew_bin")/nodekit");;
        goal) args+=(--controller goal);;
    esac
    run_as_scheduled /bin/bash "$install_dir/updater.sh" "${args[@]}" > "$tmp/node.json" || die 'configuration was refused'
    [[ -s $tmp/node.json ]] || die 'configuration produced no profile'
    jq -e '.app_id>0 and (.manifest_mirrors|length)>=1' "$tmp/node.json" >/dev/null || die 'invalid generated profile'
    if [[ $scheduled_uid == 0 ]]; then
        install -m 600 -o root -g wheel "$tmp/node.json" "$config_file"
    else
        install -m 600 -o "$scheduled_user" "$tmp/node.json" "$config_file"
    fi
    say '✅' "Profile written to $config_file"
}

enable_telemetry() {
    if [[ $telemetry != on ]]; then
        if algod_telemetry_on; then say '📡' "Nodely telemetry not enabled by NodeUp; algod telemetry is already on in this node's configuration"
        else say '📡' 'Nodely telemetry left disabled'; fi
        return 0
    fi
    step '📡  Enabling Nodely telemetry'
    local was_on=false
    if algod_telemetry_on nodely; then was_on=true; fi
    local name_args=()
    [[ -z $public_name ]] || name_args=(--public-name "$public_name")
    run_as_scheduled /bin/bash "$install_dir/updater.sh" telemetry "$config_file" ${name_args[@]+"${name_args[@]}"} ||
        die 'telemetry setup was refused'
    say '📈' 'Upgrade events report to Nodely with the built-in updater token (mainnet and testnet)'
    [[ -z $token ]] || say 'ℹ️ ' '--token is no longer used: the updater ships its own events token'
    confirm_telemetry_restart "$was_on"
}

# algod reads logging.config only when it starts. When this run turned Nodely telemetry on for a running node,
# ask before restarting it (default no); --yes never restarts. Sets telemetry_restart for the summary.
telemetry_restart=''
confirm_telemetry_restart() { # $1 true when Nodely telemetry was already on
    local reply=''
    if [[ $1 == true ]] || ! algod_telemetry_on nodely; then return 0; fi
    if [[ $no_prompt == false && -n $prompt_fd ]] && ps -p "$node_pid" >/dev/null 2>&1; then
        ask reply 'Restart the node now so Nodely telemetry starts? A restart pauses participation for about a minute. [y/N]: ' n
        case ${reply:0:1} in [yY]) restart_node; return 0;; esac
    fi
    telemetry_restart="Nodely telemetry starts at the node's next restart"
    say '⏳' "$telemetry_restart: algod reads its telemetry settings only when it starts"
}
# The updater restarts the node through its controller under the poll's lock and waits for a new synced daemon.
restart_node() {
    step '🔄  Restarting the node so Nodely telemetry starts'
    run_as_scheduled /bin/bash "$install_dir/updater.sh" restart-node "$config_file" ||
        die 'the node restart failed: check the node service, then rerun'
}

delegate_address=''
enroll_delegate() {
    step '🔐  Creating the upgrade delegate'
    local expiry request=''
    expiry=$(expiry_round)
    say '🗝️ ' "Delegated authority ends at round $expiry"
    if [[ $delegate =~ ^[A-Z2-7]{58}$ ]]; then
        run_as_scheduled /bin/bash "$install_dir/updater.sh" enroll "$config_file" \
            --delegate "$delegate" --expiry "$expiry" --assume-yes || die 'delegation enrollment was refused'
        delegate_address=$delegate
    else
        run_as_scheduled /bin/bash "$install_dir/updater.sh" enroll "$config_file" \
            --delegate "$delegate" --expiry "$expiry" --assume-yes \
            --mnemonic-out "$config_dir/delegate.mnemonic" || die 'delegation enrollment was refused'
        if [[ -f $config_dir/delegate.mnemonic ]]; then
            say '🧠' 'Delegate recovery words (store securely):'
            sed 's/^/    /' "$config_dir/delegate.mnemonic" >&2
        fi
    fi
    # The profile and its requests share one private directory.
    # shellcheck disable=SC2012
    request=$(ls -t "$config_file".delegation-*.json 2>/dev/null | head -1) || request=''
    [[ -z $request ]] || delegate_address=$(jq -r '.delegate // empty' "$request" 2>/dev/null) || :
    say '✅' 'Delegated authority is live for this node'
}

install_sudoers() {
    [[ $scheduled_uid != 0 && $controller == launchd ]] || return 0
    step '🛡️   Granting the scheduled account launchctl'
    [[ $scheduled_user != *[[:space:]]* ]] || die "cannot grant launchctl to $scheduled_user"
    local line="$scheduled_user ALL=(root) NOPASSWD: /bin/launchctl bootout system/$controller_label, /bin/launchctl bootstrap system /Library/LaunchDaemons/$controller_label.plist"
    printf '%s\n' "$line" > "$tmp/sudoers"
    if [[ -f $sudoers_file ]] && cmp -s "$tmp/sudoers" "$sudoers_file"; then
        say '✅' "$sudoers_file is current"
        return 0
    fi
    visudo -c -f "$tmp/sudoers" >/dev/null 2>&1 || die 'the sudoers rule is invalid'
    install -m 440 -o root -g wheel "$tmp/sudoers" "$sudoers_file" || die 'cannot install the sudoers rule'
    say '✅' "Passwordless launchctl granted to $scheduled_user"
}

register_job() {
    step '⏱️   Installing the five-minute LaunchDaemon'
    install -d -m 755 -o root -g wheel "$prepared_dir"
    local plist="$prepared_dir/prepared.plist"
    cp "$install_dir/examples/launchd/org.nodely.updater.plist" "$tmp/job.plist"
    /usr/libexec/PlistBuddy -c "Set :ProgramArguments:3 $config_file" "$tmp/job.plist" || die 'cannot set the profile path'
    /usr/libexec/PlistBuddy -c "Set :UserName $scheduled_user" "$tmp/job.plist" >/dev/null 2>&1 ||
        /usr/libexec/PlistBuddy -c "Add :UserName string $scheduled_user" "$tmp/job.plist" || die 'cannot set the job account'
    plutil -replace EnvironmentVariables.PATH -string "$job_path" "$tmp/job.plist" ||
        plutil -insert EnvironmentVariables.PATH -string "$job_path" "$tmp/job.plist" || die 'cannot set the job PATH'
    plutil -replace EnvironmentVariables.HOME -string "$job_home" "$tmp/job.plist" ||
        plutil -insert EnvironmentVariables.HOME -string "$job_home" "$tmp/job.plist" || die 'cannot set the job HOME'
    # The updater rotates its own log. Non-root jobs need a writable parent.
    if [[ $scheduled_uid != 0 ]]; then log_file=$job_home/nodely-updater.log; fi
    # As lib/scheduler-files.sh launchd_set_log, inlined because an installer can install an older release
    # without it. On macOS 26 plutil -replace ProgramArguments.7 inserts a ninth argument; PlistBuddy Set replaces.
    /usr/libexec/PlistBuddy -c "Set :ProgramArguments:7 $log_file" "$tmp/job.plist" || die 'cannot set the job log'
    if [[ $(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:6' "$tmp/job.plist") != --log-file ||
          $(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:7' "$tmp/job.plist") != "$log_file" ]] ||
        /usr/libexec/PlistBuddy -c 'Print :ProgramArguments:8' "$tmp/job.plist" >/dev/null 2>&1; then
        die "the job must have eight arguments ending in --log-file $log_file"
    fi
    install -m 644 -o root -g wheel "$tmp/job.plist" "$plist"
    /bin/bash "$install_dir/examples/launchd/register.sh" "$plist" </dev/null || die 'launchd registration was refused'
    say '✅' "Job $job_label installed; log $log_file"
}

summary() {
    cat >&2 <<EOF

NodeUp $version is installed.

  Scripts        $install_dir
  Profile        $config_file
  State          $state_dir
  Job            $job_label (every five minutes, runs as $scheduled_user)
  Log            $log_file
  Telemetry      $(telemetry_state)
EOF
    [[ -z ${telemetry_restart:-} ]] || printf '                 %s\n' "$telemetry_restart" >&2
    [[ -z $delegate_address ]] || printf '  Delegate       %s\n' "$delegate_address" >&2
    [[ ! -f $config_dir/delegate.mnemonic ]] || printf '  Delegate words %s\n' "$config_dir/delegate.mnemonic" >&2
    printf '\nNext:\n' >&2
    [[ ! -f $config_dir/delegate.mnemonic ]] || cat >&2 <<EOF
  - Keep the delegate words safe. A copy is in $config_dir/delegate.mnemonic;
    delete it once your own copy is safe.
EOF
    cat >&2 <<'EOF'
  - The grant payment already funded the delegate for about 11 bookings.
  - When a release is approved, book it for this node: "updater.sh booking-request" writes the
    booking file for the delegate to sign. See the signing instructions at
    https://github.com/AlgoNode/nodely-updater/blob/main/docs/USER-GUIDE.md#when-a-new-release-is-approved-booking
EOF
}

if [[ $uninstall == true ]]; then
    say '🧹' 'Remove the managed job and archive the scripts, profile and state in place.'
    say '⚠️ ' 'Grant and node telemetry stay active. Revoke first to end delegated authority. Keep the saved words and requests private.'
    [[ $plan_only == false ]] || exit 0
    # gpg and jq may be in Homebrew only, which a sudo PATH leaves out.
    find_brew || :
    fetch_release
    extract_release
    # Run only the signed copy, including the scheduler removal helpers.
    # shellcheck source=lib/uninstall.sh
    source "$source/lib/uninstall.sh"
    remove_installation
    exit 0
fi

show_plan
if [[ $setup == auto && -n $prompt_fd && $no_prompt == false ]]; then
    ask reply 'Automated setup [A] or custom [C]? [A]: ' A
    case ${reply:0:1} in [cC]) setup=custom;; *) setup=auto;; esac
fi
customize

ensure_tools
find_brew || :
binary_only_releases
discover_node
decide_node
port=$node_port
check_gate
if [[ $scheduled_uid == 0 ]]; then
    # A root job's PATH holds only folders that belong to root: a user who can write to one of them, or to a library
    # of a tool in it, runs code as root at the next poll. Homebrew's gpgv could also fake its verdict.
    job_path=$system_path
    if [[ -z ${gpgv_dir:-} ]]; then :
    elif tool_dir=$(root_tool_dir "$gpgv_dir/gpgv"); then gpgv_dir=$tool_dir
    else
        say '⚠️ ' "gpgv in $gpgv_dir is not root-owned: this root job will refuse binary-only releases and early releases that Algorand signs; install the GnuPG for macOS package (gnupg.org) for a root-owned gpgv"
        gpgv_dir=''
    fi
    # hash -r: Bash 3.2 answers with the jq it ran last and ignores a PATH given to one lookup.
    if ! (PATH=$job_path; hash -r; type -P jq) >/dev/null; then
        jq_dir=''
        while read -r jq_path; do
            if jq_dir=$(root_tool_dir "$jq_path"); then break; fi
        done <<< "$(type -aP jq)"
        [[ -n $jq_dir ]] || die 'the job for this node runs as root and needs a jq that only root can change (Homebrew'"'"'s is not): update to a macOS that has /usr/bin/jq, or put the official jq binary (jqlang.org) in a folder where it and every parent belong to root, install Apple'"'"'s command line tools (xcode-select --install) so that its libraries can be checked, add that folder to PATH and rerun'
        job_path=$job_path:$jq_dir
    fi
else
    job_path=$system_path:/usr/local/bin
    [[ $adapter != brew ]] || job_path="$job_path:$(dirname "$brew_bin")"
fi
if [[ -n ${gpgv_dir:-} && ":$job_path:" != *":$gpgv_dir:"* ]]; then job_path=$job_path:$gpgv_dir; fi
job_home=$(dscacheutil -q user -a uid "$scheduled_uid" | awk '/^dir: /{sub(/^dir: /,""); print; exit}')
[[ $job_home == /* ]] || die "cannot read the home directory of $scheduled_user"

if [[ $plan_only == true ]]; then
    say '🧭' "Plan only: $adapter / $controller, telemetry $(telemetry_state), delegate $delegate, expiry $(expiry_round)"
    exit 0
fi

[[ $app_id =~ ^[1-9][0-9]*$ ]] || die 'supply --app-id from the deployment operator'
[[ $creator =~ ^[A-Z2-7]{58}$ ]] || die 'supply --creator from the deployment operator'
[[ $mirror =~ ^https://[^[:space:]#@]+$ ]] || die 'supply --mirror as an HTTPS URL'

fetch_release
extract_release
# shellcheck source=lib/uninstall.sh
source "$source/lib/uninstall.sh"
check_installed_target Darwin "$node_data"
lock_installed_state Darwin
install_files
unlock_installed_state Darwin
write_profile
# Grant launchctl first: a consented telemetry restart runs as the job account and stops the node through it.
install_sudoers
enable_telemetry
enroll_delegate
register_job
summary
