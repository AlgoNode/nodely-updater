#!/bin/bash
# NodeUp one-line installer for Ubuntu and Debian. Runs under Bash 3.2+.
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
apt_policy=/etc/apt/apt.conf.d/99-nodely-updater
managed_scheduler=/var/lib/nodely-updater-scheduler

app_id='' creator='' mirror='' token='' public_name='' nodekit_path=''
telemetry=on delegate=ed25519 expiry_spec=31536000r
setup=auto no_prompt=false plan_only=false uninstall=false pinned_version='' archive_sha256=''

usage() {
    cat >&2 <<'EOF'
Usage: install-linux.sh --app-id ID --creator ADDRESS --mirror HTTPS_URL [options]

  --app-id ID            Gate application ID from the deployment operator
  --creator ADDRESS      Gate creator address
  --mirror HTTPS_URL     HTTPS manifest mirror
  --token HEX            Ignored (older releases); the updater ships its own token
  --nodekit PATH         Use a trusted NodeKit executable for a Debian package node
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
        --nodekit|--app-id|--creator|--mirror|--token|--public-name|--telemetry|--delegate|--expiry|--version|--archive-sha256|--release-base)
            (( $# >= 2 )) && [[ -n $2 ]] || die "missing value for $1"
            case $1 in
                --nodekit) nodekit_path=$2;;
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

[[ $(uname -s) == Linux ]] || die 'this installer is for Linux'
(( EUID == 0 )) || die 'run the verified bootstrap command with sudo available'
if [[ -r /etc/os-release ]]; then
    . /etc/os-release
    case ${ID:-}:${ID_LIKE:-} in
        ubuntu:*|debian:*|*:ubuntu*|*:debian*) ;;
        *) die "supported distributions are Ubuntu and Debian, this host reports ${PRETTY_NAME:-$ID}" ;;
    esac
fi
if [[ -n ${WSL_DISTRO_NAME:-} || $(uname -r) == *[Mm]icrosoft* ]]; then
    [[ -d /run/systemd/system ]] || die 'WSL needs systemd enabled for this installer. For Windows Task Scheduler see docs/install/wsl.md'
    say 'ℹ️ ' 'WSL detected. Keep the distro running and avoid a second poll job in Windows Task Scheduler.'
fi
[[ -d /run/systemd/system ]] || die 'a running systemd host is required'
if [[ -n $nodekit_path ]]; then
    [[ $nodekit_path == /* && -f $nodekit_path && -x $nodekit_path ]] || die 'supply an absolute path to the NodeKit executable'
fi

prompt_fd=''
if [[ -t 0 ]]; then prompt_fd=0
elif { exec 3</dev/tty; } 2>/dev/null; then prompt_fd=3
fi
ask() { # $1 variable, $2 prompt, $3 default
    local ask_answer=''
    if [[ -n $prompt_fd ]]; then
        printf '%s' "$2" >&2
        IFS= read -r -u "$prompt_fd" ask_answer || ask_answer=''
    fi
    [[ -n $ask_answer ]] || ask_answer=$3
    printf -v "$1" '%s' "$ask_answer"
}

tmp=$(mktemp -d) || die 'cannot create a temporary directory'
cleanup() {
    local rc=$?
    rm -rf -- "$tmp"
    return "$rc"
}
trap cleanup EXIT

show_plan() {
    local telemetry_line='Enable Nodely telemetry for remote upgrade monitoring'
    [[ $telemetry == on ]] || telemetry_line="Do not enable Nodely telemetry (--telemetry off); telemetry already on in algod's configuration stays on"
    sed "s/TELEMETRY_LINE/$telemetry_line/" >&2 <<'EOF'
NodeUp · Ubuntu/Debian setup

 1  Check jq, curl and the release tools; setup installs missing ones with APT, --plan only names them
 2  Locate the running validator and prove it is synced with an active participation key
 3  Download NodeUp from GitHub and verify the signed release archive
 4  Replace any previous installation and write the node profile
 5  Exclude algod from unattended package upgrades
 6  TELEMETRY_LINE
 7  Create the upgrade delegate wallet and show its private recovery words and QR
 8  Print the payment QR and wait while your validator owner wallet funds the grant
 9  Install the five-minute systemd timer and confirm the scheduler
10  Remove the download and the scratch directory, keeping tools the job needs
EOF
}

apt_updated=false
apt_install() {
    if [[ $apt_updated == false ]]; then
        DEBIAN_FRONTEND=noninteractive apt-get update || return 1
        apt_updated=true
    fi
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$@"
}

ensure_tools() {
    step '🧰  Checking jq, curl and the release tools'
    local missing='' tool
    for tool in jq curl tar sha256sum; do
        command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
    done
    if [[ -n $missing ]]; then
        local packages=()
        case " $missing " in *' jq '*) packages+=(jq);; esac
        case " $missing " in *' curl '*) packages+=(curl);; esac
        (( ${#packages[@]} )) || die "missing$missing and APT cannot supply it"
        [[ $plan_only == false ]] ||
            die "missing$missing: --plan installs nothing; setup would install ${packages[*]} with APT"
        apt_install "${packages[@]}" ||
            die "could not install ${packages[*]}"
        hash -r
        for tool in jq curl tar sha256sum; do
            command -v "$tool" >/dev/null 2>&1 || die "still missing $tool"
        done
    fi
    jq -e . >/dev/null <<<'{}' || die 'jq is unusable'
}

# Binary-only releases install only after gpgv verifies Algorand's signature with the keys pinned in NodeUp.
# Without gpgv the node keeps running and refuses those releases and early releases on platforms Algorand signs
# (lib/sources.sh release_checks); setup offers the package, --plan names it.
# The updater accepts gpgv or gpgv2 (lib/sources.sh signature_verifier); so does this step.
have_gpgv() { command -v gpgv >/dev/null 2>&1 || command -v gpgv2 >/dev/null 2>&1; }
binary_only_releases() {
    step '🔏  Binary-only releases'
    if have_gpgv; then say '✅' 'gpgv found: binary-only releases are verified with the pinned Algorand keys'; return; fi
    local package=gpgv manager=apt-get answer=Y
    if ! command -v apt-get >/dev/null 2>&1 && command -v dnf >/dev/null 2>&1; then package=gnupg2; manager=dnf; fi
    if [[ $plan_only == true ]] || ! command -v "$manager" >/dev/null 2>&1; then
        say '⚠️ ' "gpgv is missing: this node will refuse binary-only releases and early releases that Algorand signs; install $package to verify them"; return
    fi
    [[ $no_prompt == true ]] || ask answer "Install $package to verify binary-only releases? [Y/n]: " Y
    case ${answer:0:1} in [nN]) say '⚠️ ' "gpgv is missing: this node will refuse binary-only releases and early releases that Algorand signs; install $package to verify them"; return;; esac
    if [[ $manager == dnf ]]; then dnf install -y "$package" >&2; else apt_install "$package" >&2; fi ||
        { say '⚠️ ' "could not install $package: this node will refuse binary-only releases and early releases that Algorand signs"; return; }
    hash -r
    if ! have_gpgv; then say '⚠️ ' "gpgv is still missing after installing $package: this node will refuse binary-only releases and early releases that Algorand signs"; return; fi
    say '✅' "Installed $package: binary-only releases are verified with the pinned Algorand keys"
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

node_pid='' node_data='' node_bin='' node_round='' node_uid='' node_user=''

# algod's own telemetry switch on the selected node: Enable in the instance logging.config, else in the daemon
# account's ~/.algorand/logging.config, as algod reads them. --telemetry off never turns it off.
# With nodely, only telemetry sent to Nodely counts.
algod_telemetry_on() {
    local file=$node_data/logging.config home
    [[ -n $node_data ]] || return 1
    if [[ ! -e $file && ! -L $file ]]; then
        [[ -n $node_uid ]] || return 1
        home=$(getent passwd "$node_uid" | cut -d: -f6) || home=''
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
    local pid=$1 data=$2 bin=$3 net port round acct registered local_keys
    [[ -f $data/algod.pid && $(cat "$data/algod.pid") == "$pid" ]] || return 1
    net=$(cat "$data/algod.net" 2>/dev/null) || return 1
    port=${net##*:}
    [[ $port =~ ^[1-9][0-9]{0,4}$ && $port -le 65535 ]] || return 1
    api_get "$data" "$port" /v2/status "$tmp/status" || return 1
    jq -e '."last-round">0 and ."catchup-time"==0 and (."time-since-last-round"//0)<120000000000
        and (."stopped-at-unsupported-round"!=true)' "$tmp/status" >/dev/null || return 1
    round=$(jq -er '."last-round"' "$tmp/status") || return 1
    api_get "$data" "$port" "/v2/blocks/$round?format=json&header-only=true" "$tmp/block" || return 1
    jq -e --argjson r "$round" --argjson now "$(date +%s)" \
        '.block|select(.rnd==$r and (.ts|type=="number") and .ts<=($now+30) and .ts>=($now-120))' "$tmp/block" >/dev/null || return 1
    probe_synced=true
    api_get "$data" "$port" /v2/participation "$tmp/keys" || return 1
    jq -e 'type=="array" and all(.[]; (.address|test("^[A-Z2-7]{58}\\z")) and (.key|type=="object"))' "$tmp/keys" >/dev/null || return 1
    jq -r --argjson r "$round" '.[] | select(.key."vote-first-valid"<=$r and .key."vote-last-valid">=$r) | .address' "$tmp/keys" > "$tmp/active" || return 1
    [[ -s $tmp/active ]] || return 1
    while IFS= read -r acct; do
        api_get "$data" "$port" "/v2/accounts/$acct?exclude=all" "$tmp/account" || return 1
        registered=$(jq -ce --arg a "$acct" --argjson r "$round" '
            def uint: type=="number" and .>=0 and floor==.;
            select(.address==$a) | .participation | if .==null then empty else
            select((."vote-first-valid"|uint) and (."vote-last-valid"|uint) and ."vote-first-valid"<=$r and $r<=."vote-last-valid") |
            [."vote-participation-key",."selection-participation-key"] end' "$tmp/account") || continue
        local_keys=$(jq -c --arg a "$acct" --argjson r "$round" \
            '[.[] | select(.address==$a and .key."vote-first-valid"<=$r and .key."vote-last-valid">=$r)
              | .key | [."vote-participation-key",."selection-participation-key"]] | unique' "$tmp/keys")
        if jq -e --argjson reg "$registered" --argjson keys "$local_keys" 'any($keys[]; .==$reg)' >/dev/null <<<'true'; then
            node_pid=$pid; node_data=$data; node_bin=$bin; node_round=$round
            node_uid=$(ps -p "$pid" -o uid= | tr -d ' ')
            [[ $node_uid =~ ^[0-9]+$ ]] || return 1
            node_user=$(id -un "$node_uid") || return 1
            return 0
        fi
    done < "$tmp/active"
    return 1
}

find_running_nodes() {
    local pid stat comm bin data lock
    ps -A -o pid=,stat=,comm= > "$tmp/processes" || die 'cannot list processes'
    : > "$tmp/candidates"
    while read -r pid stat comm; do
        case $stat in Z*) continue;; esac
        case ${comm##*/} in algod*) ;; *) continue;; esac
        bin=$(readlink "/proc/$pid/exe" 2>/dev/null) || bin=''
        [[ ${bin##*/} == algod ]] || continue
        data=''
        for lock in /proc/"$pid"/fd/*; do
            lock=$(readlink "$lock" 2>/dev/null) || continue
            case $lock in */algod.lock) data=${lock%/algod.lock};; esac
        done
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

# The systemd unit whose MainPID is this daemon.
find_unit() {
    local pid=$1 unit
    while IFS= read -r unit; do
        [[ -n $unit ]] || continue
        if [[ $(systemctl show "$unit" -p MainPID --value 2>/dev/null) == "$pid" ]]; then
            printf '%s\n' "$unit"; return 0
        fi
    done < <(systemctl list-units --type=service --state=running --no-legend --plain 2>/dev/null | awk '{print $1}')
    return 1
}

adapter='' controller='' controller_unit='' scheduled_user='' scheduled_uid=''
decide_node() {
    step '⚙️   Selecting the installation adapter and controller'
    local owner_result
    adapter=archive
    if [[ ${node_bin%/} == "${FUNC_DATA_DIR:-/usr/share/func}/bin" ]]; then
        adapter=func
    elif owner_result=$(dpkg-query -S "$node_bin/algod" 2>/dev/null); then
        case $owner_result in algorand:*) adapter=deb;; *) die "unexpected Debian owner: $owner_result";; esac
    fi
    controller_unit=''
    case $adapter in
        deb|func)
            controller_unit=$(find_unit "$node_pid") || die "no running systemd unit owns PID $node_pid"
            controller=systemd; scheduled_user=root; scheduled_uid=0;;
        archive)
            if controller_unit=$(find_unit "$node_pid"); then
                controller=systemd; scheduled_user=root; scheduled_uid=0
            else
                controller=goal; scheduled_user=$node_user; scheduled_uid=$node_uid
            fi;;
    esac
    if [[ -n $nodekit_path ]]; then
        [[ $adapter == deb ]] || die 'NodeKit requires a Debian package node'
        [[ $controller_unit == algorand.service ]] || die "NodeKit requires algorand.service"
        controller=nodekit
    fi
    say '🧩' "Adapter $adapter · controller $controller${controller_unit:+ ($controller_unit)} · job runs as $scheduled_user"
}

customize() {
    local reply=''
    [[ $setup == custom ]] || return 0
    ask reply 'Enable Nodely telemetry? [Y/n]: ' y
    case ${reply:0:1} in [nN]) telemetry=off;; *) telemetry=on;; esac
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
    actual=$(sha256sum "$tmp/$release_name")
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
    install -d -m 755 -o root -g root "$install_dir" || die "cannot create $install_dir"
    for path in updater.sh dry-upgrade.sh enable-nodely-telemetry.sh enable-nodely-telemery.sh install-scheduler.sh install-macos.sh install-linux.sh release-sources.json examples lib contract; do
        [[ -e $source/$path ]] || continue
        cp -R "$source/$path" "$install_dir/" || die "cannot copy $path"
    done
    chown -R root:root "$install_dir"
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
            runuser -u "$scheduled_user" -- env PATH="$job_path" HOME="$job_home" "$@" <&$prompt_fd
        else
            runuser -u "$scheduled_user" -- env PATH="$job_path" HOME="$job_home" "$@" </dev/null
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
        nodekit) args+=(--nodekit "$nodekit_path");;
        systemd) args+=(--controller systemd); [[ -z $controller_unit ]] || args+=(--unit "$controller_unit");;
        goal) args+=(--controller goal);;
    esac
    run_as_scheduled /bin/bash "$install_dir/updater.sh" "${args[@]}" > "$tmp/node.json" || die 'configuration was refused'
    [[ -s $tmp/node.json ]] || die 'configuration produced no profile'
    jq -e '.app_id>0 and (.manifest_mirrors|length)>=1' "$tmp/node.json" >/dev/null || die 'invalid generated profile'
    if [[ $scheduled_uid == 0 ]]; then
        install -m 600 -o root -g root "$tmp/node.json" "$config_file"
    else
        install -m 600 -o "$scheduled_user" "$tmp/node.json" "$config_file"
    fi
    say '✅' "Profile written to $config_file"
}

exclude_unattended() {
    [[ $adapter == deb ]] || return 0
    step '📥  Excluding algod from unattended package upgrades'
    local expected='Unattended-Upgrade::Package-Blacklist { "^algorand$"; };'
    if [[ -f $apt_policy ]] && grep -Fxq "$expected" "$apt_policy"; then
        say '✅' "$apt_policy is current"
        return 0
    fi
    cp "$apt_policy" "$tmp/apt-policy" 2>/dev/null || : > "$tmp/apt-policy"
    printf '%s\n' "$expected" >> "$tmp/apt-policy"
    install -m 644 -o root -g root "$tmp/apt-policy" "$apt_policy" || die 'cannot write the APT policy'
    say '✅' 'algod excluded from unattended upgrades'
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

install_scheduler() {
    step '⏱️   Installing the five-minute systemd timer'
    /bin/bash "$install_dir/install-scheduler.sh" "$config_file" </dev/null || die 'scheduler installation was refused'
    systemctl is-enabled --quiet nodely-updater.timer || die 'the timer is not enabled'
    say '✅' 'Timer nodely-updater.timer is active'
}

summary() {
    cat >&2 <<EOF

NodeUp $version is installed.

  Scripts        $install_dir
  Profile        $config_file
  State          $state_dir
  Timer          nodely-updater.timer (every five minutes)
  Log            journalctl -u nodely-updater.service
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
binary_only_releases
discover_node
decide_node
port=$(sed 's/.*://' "$node_data/algod.net")
check_gate
job_path=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
job_home=$(getent passwd "$scheduled_uid" | cut -d: -f6)
[[ $job_home == /* ]] || die "cannot read the home directory of $scheduled_user"
systemd_version=$(systemctl --version | awk 'NR==1 {sub(/[^0-9].*$/, "", $2); print $2}')
[[ $systemd_version =~ ^[0-9]+$ && $systemd_version -ge 247 ]] || die "systemd 247 or newer is required, this host has $systemd_version"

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
if [[ -n $nodekit_path ]]; then os=Linux; trusted_path "$nodekit_path"; fi
check_installed_target Linux "$node_data"
lock_installed_state Linux
install_files
unlock_installed_state Linux
write_profile
exclude_unattended
enable_telemetry
enroll_delegate
install_scheduler
summary
