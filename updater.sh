#!/bin/bash
# macOS ships Bash 3.2. Keep the validator host entry point compatible with it.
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
trusted_log_path() {
    local file=$1 parent links
    [[ $file == /* && $file != */ && $file != *'/../'* && $file != *'/./'* ]] || die 'expected an absolute log file path'
    parent=$(dirname -- "$file")
    trusted_path "$parent"
    for file in "$1" "$1.1"; do
        if [[ -e $file || -L $file ]]; then
            trusted_path "$file"
            [[ -f $file ]] || die "expected a regular log file: $file"
            if [[ $os == Linux ]]; then links=$(stat -c %h "$file"); else links=$(stat -f %l "$file"); fi
            [[ $links == 1 ]] || die "hard-linked privileged log file: $file"
        fi
    done
}
# Only offer packages for known dependency names during interactive setup.
offer_tool_packages() {
    [[ ${offer_packages:-false} == true && ${terminal:-false} == true && -t 0 && -t 2 ]] || return 1
    local manager tool package reply existing duplicate
    local packages=() command=()
    if [[ $os == Darwin ]]; then
        manager=brew
    elif type -P apt-get >/dev/null; then manager=apt-get
    elif type -P dnf >/dev/null; then manager=dnf
    else return 1
    fi
    for tool in "$@"; do
        case "$manager:$tool" in
            *:jq|*:curl) package=$tool;;
            brew:gpg|brew:gpgv) package=gnupg;;
            dnf:gpg) package=gnupg2;;
            dnf:gpgv) package='/usr/bin/gpgv*';;
            apt-get:gpg|apt-get:gpgv) package=$tool;;
            *) return 1;;
        esac
        duplicate=false
        for existing in ${packages[@]+"${packages[@]}"}; do
            if [[ $existing == "$package" ]]; then duplicate=true; fi
        done
        if [[ $duplicate == false ]]; then packages+=("$package"); fi
    done
    if [[ $manager == brew ]]; then
        local brew
        brew=$(type -P brew) || {
            printf 'Missing %s. Install with Homebrew as the Homebrew owner: brew install %s\n' "$*" "${packages[*]}" >&2
            return 1
        }
        if ((EUID == 0)); then
            [[ -n ${SUDO_USER:-} && $SUDO_USER != root ]] || {
                printf 'Run brew install %s as the Homebrew owner.\n' "${packages[*]}" >&2
                return 1
            }
            command=(sudo -H -u "$SUDO_USER" --)
        fi
        command+=("$brew" install)
    else
        if ((EUID != 0)); then
            type -P sudo >/dev/null || return 1
            command=(sudo --)
        fi
        command+=("$manager" install)
    fi
    command+=("${packages[@]}")
    printf '📦  Missing %s. Run' "$*" >&2
    printf ' %q' "${command[@]}" >&2
    printf '? [y/N] ' >&2
    IFS= read -r reply || return 1
    case $reply in [yY]|[yY][eE][sS]) ;; *) return 1;; esac
    "${command[@]}" >&2 || die "dependency installation failed"
    hash -r
}

require_tools() {
    local tool resolved missing=()
    for tool in "$@"; do
        resolved=$(type -P -- "$tool" || :)
        if [[ ! -f $resolved || ! -x $resolved ]]; then missing+=("$tool"); fi
    done
    if [[ -n ${missing[0]:-} ]]; then
        offer_tool_packages "${missing[@]}" || die "missing required executable(s): ${missing[*]}"
        for tool in "${missing[@]}"; do
            if [[ $tool == gpgv ]] && type -P gpgv2 >/dev/null; then continue; fi
            type -P -- "$tool" >/dev/null || die "installation completed but $tool is missing from the preflight PATH"
        done
    fi
}
# Offline tests use the same path validation without running an updater action.
if [[ ${BASH_SOURCE[0]} != "$0" ]]; then return 0; fi
usage() {
    echo 'Usage: updater.sh configure --data-dir DIR --state-dir DIR --app-id ID --creator ADDRESS --genesis-hash B64 --mirror HTTPS_URL [--binary-dir DIR] [--algod-url URL] [--unit UNIT] [--label LABEL] [--health-timeout SECONDS] [--controller goal|systemd|launchd | --nodekit PATH] [--installation-inventory FILE] [--keyring PATH] [--mainnet-recovery] [--reti-validator ID --reti-node 1..8]'
    echo '       updater.sh help|version'
    echo '       updater.sh preview [node.json]'
    echo '       updater.sh telemetry [node.json] [--public-name NAME | --off]'
    echo '       updater.sh restart-node /absolute/path/to/node.json'
    echo '       updater.sh select-node'
    echo '       updater.sh booking-request [node.json] --target SHA256 --expiry ROUND [--window UNIX_HOUR | --priority] [--early [--manifest SHA256] | --binary-only] --out /absolute/path/group.txn'
    echo '       updater.sh set-level [node.json] --level manual|critical|no-consensus|all --out /absolute/path/group.txn'
    echo '       updater.sh decline-release [node.json] --target SHA256 --out /absolute/path/group.txn'
    echo '       updater.sh releases [node.json] [--all] [--json]'
    echo '       updater.sh scheduler-preflight [--onboard] /absolute/path/to/node.json [--force]'
    echo '       updater.sh enroll /absolute/path/to/node.json --delegate ed25519|falcon|ADDRESS --expiry ROUND [--assume-yes] [--mnemonic-out /absolute/path]'
    echo '       updater.sh revoke-delegation|refund-delegation /absolute/path/to/node.json /absolute/path/to/request.json'
    echo '       updater.sh revoke-delegation|refund-delegation --data-dir /absolute/path/to/peer/data /absolute/path/to/request.json'
    echo '       updater.sh apply|upgrade --dry [node.json]'
    echo '       dry-upgrade.sh [node.json]'
    echo '       enable-nodely-telemetry.sh [node.json] [--public-name NAME]'
    echo '       updater.sh check|apply|rollback /absolute/path/to/node.json [--splay SECONDS (apply only)] [--log-file /absolute/path/to/log]'
}
case ${1:-help} in -h|--help|help) usage; exit 0;; esac
set -Eeuo pipefail
umask 077
export LC_ALL=C
terminal=false
stamp() { date -u '+%Y-%m-%dT%H:%M:%SZ'; }
die() {
    if [[ ${terminal:-false} == true ]]; then terminal_line '🛑' "Stopped: $*"
    else echo "$(stamp) Stopped: $*" >&2; fi
    exit 1
}
log() {
    if [[ $terminal == true ]]; then terminal_line '📋' "$*"; else echo "$(stamp) $*"; fi
}
# The preview also serves redirected callers. Emit one plain log record per detail.
report_line() {
    if [[ $terminal == true ]]; then terminal_line "$1" "$2"; else log "$2"; fi
}
# Called by the ERR trap.
# shellcheck disable=SC2317,SC2329
command_failed() {
    if [[ $terminal == true ]]; then terminal_line '🛑' "Command failed at $1:$2"
    else echo "$(stamp) Command failed at $1:$2" >&2; fi
}
trap 'command_failed "${BASH_SOURCE[0]}" "$LINENO"' ERR
root=$(cd -P -- "$(dirname -- "$0")" && pwd)
os=$(uname -s)
policy=$root/release-sources.json
if (( EUID == 0 )); then
    trusted_path "$root"; trusted_path "$policy"; trusted_path "$root/lib/contract-pins.json"; trusted_path "$root/lib/algorand-keys.gpg"
    for path in "$root/updater.sh" "$root"/lib/*.sh; do trusted_path "$path"; done
fi
# shellcheck source=lib/terminal.sh
source "$root/lib/terminal.sh"
use_terminal "${1:-}"
offer_packages=false
case ${1:-} in configure|select-node|scheduler-preflight|enroll) offer_packages=true;; esac
for arg in "$@"; do if [[ $arg == --log-file ]]; then terminal=false; fi; done
# Dispatch before creating scratch/state, sleeping for a booking or opening a log.
dry_requested=false
case ${1:-} in
    --dry) shift; dry_requested=true; dry_args=("$@");;
    apply|upgrade)
        dry_args=()
        for arg in "${@:2}"; do
            if [[ $arg == --dry ]]; then dry_requested=true
            else dry_args+=("$arg"); fi
        done;;
esac
if [[ $dry_requested == true ]]; then
    if (( EUID == 0 )); then trusted_path "$root/dry-upgrade.sh"; fi
    exec "$root/dry-upgrade.sh" ${dry_args[@]+"${dry_args[@]}"}
fi
if [[ ${1:-} == upgrade ]]; then shift; set -- apply "$@"; fi
# shellcheck source=lib/install.sh
source "$root/lib/install.sh"
# shellcheck source=lib/sources.sh
source "$root/lib/sources.sh"
# shellcheck source=lib/package-policy.sh
source "$root/lib/package-policy.sh"
case "$os" in Linux|Darwin) ;; *) die "use updater.ps1 on Windows";; esac
case $(uname -m) in x86_64|amd64) arch=amd64;; aarch64|arm64) arch=arm64;; *) die "unsupported architecture";; esac
case "$os" in Linux) platform=linux;; Darwin) platform=darwin;; esac
if [[ ${1:-} == version ]]; then cat "$root/lib/VERSION"; exit 0; fi
case ${1:-} in
    preview) terminal_line '🔎' 'NodeUp · dry upgrade';;
    apply|check|configure|rollback|scheduler-preflight|select-node|telemetry) terminal_line '🔎' "NodeUp · $1";;
esac
terminal_line '🧰' 'Checking required tools'
if ((BASH_VERSINFO[0] < 3 || (BASH_VERSINFO[0] == 3 && BASH_VERSINFO[1] < 2))); then die 'Bash 3.2 or newer required'; fi
require_tools jq curl openssl tar gzip
if [[ $os == Linux ]]; then require_tools flock
else
    require_tools shlock /usr/sbin/lsof
fi
minimum_version() {
    awk -v actual="$1" -v major="$2" -v minor="$3" 'BEGIN {split(actual,v,"."); exit !(v[1]+0>major || (v[1]+0==major && v[2]+0>=minor))}'
}
jq_version=$(jq --version); minimum_version "${jq_version#jq-}" 1 6 || die "jq 1.6 or newer required"
curl_version=$(curl --version | awk 'NR==1 {print $2}'); minimum_version "$curl_version" 7 55 || die "curl 7.55 or newer required"
hash_file() { openssl dgst -sha256 -binary < "$1" | od -An -v -tx1 | tr -d ' \n'; }
hex64() { [[ $1 =~ ^[0-9a-f]{64}$ ]]; }
hex_b64() { printf '%s' "$1" | openssl base64 -d -A | od -An -v -tx1 | tr -d ' \n'; }
cfg() { jq -er "$1" "$config"; }
# Called indirectly by the EXIT trap.
# shellcheck disable=SC2317,SC2329
cleanup() {
    local rc=$?
    if [[ ${BASH_SUBSHELL:-0} == 0 && -n ${poll_time:-} ]]; then finish_poll "$rc" || :; fi
    # tmp_root, not tmp: a function may shadow tmp with a scratch subdirectory (verify_booking_release) and stop.
    [[ -z ${tmp_root:-} ]] || rm -rf -- "$tmp_root"
    [[ -z ${maclock:-} ]] || rm -f -- "$maclock"
    [[ -z ${splay_pid:-} ]] || kill "$splay_pid" 2>/dev/null || :
    return 0
}
report_target=''; report_git_hash=''; report_tag=''
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
tmp=$(mktemp -d); tmp_root=$tmp
action=${1:-help}
case "$action" in configure|apply|check|rollback|preview|telemetry|restart-node|enroll|scheduler-preflight|scheduler-installed|select-node|booking-request|set-level|decline-release|releases|refund-delegation|revoke-delegation) shift;; *) usage >&2; exit 2;; esac

if [[ ( $action == revoke-delegation || $action == refund-delegation ) && ${1:-} == --data-dir ]]; then
    [[ $# == 3 && $2 == /* && -d $2 && $3 == /* && -f $3 && ! -L $3 ]] || { usage >&2; exit 2; }
    data=$2; saved_request=$3
    goal_path=$(type -P goal) || die 'AVM 13 goal is required on the recovery host'
    bin=$(cd -P -- "$(dirname "$goal_path")" && pwd)
    tokenfile=$data/algod.token
    if ((EUID==0)); then
        for path in "$data" "$data/algod.net" "$tokenfile" "$saved_request" "$root/lib/delegation-pins.json"; do trusted_path "$path"; done
    fi
    net=$(cat "$data/algod.net")
    [[ $net =~ ^(127\.0\.0\.1|0\.0\.0\.0|\[::1\]):([0-9]{1,5})$ ]] || die 'recovery host needs a local algod endpoint'
    port=${BASH_REMATCH[2]}; host=${BASH_REMATCH[1]}; [[ $host != 0.0.0.0 ]] || host=127.0.0.1
    endpoint="http://$host:$port"
    genesis=$(jq -er '.genesis|select(type=="string" and test("^[A-Za-z0-9+/]{43}=\\z"))' "$saved_request") || die 'invalid request genesis'
    source "$root/lib/ledger.sh"
    source "$root/lib/delegation.sh"
    read_build; read_synced_round
    manage_delegation "$saved_request"; exit 0
fi

if [[ $action == select-node || ( $action =~ ^(booking-request|set-level|decline-release|releases)$ && ${1:-} == --* ) || ( $action == releases && $# == 0 ) || ( $action == preview && $# == 0 ) || ( $action == telemetry && ( $# == 0 || ${1:-} == --public-name || ${1:-} == --off ) ) ]]; then
    # shellcheck source=lib/discovery.sh
    source "$root/lib/discovery.sh"
    if [[ $action == select-node ]]; then
        [[ $# == 0 ]] || die 'select-node takes no arguments'
        select_node
        exit 0
    fi
    chosen=$(select_node)
    set -- "$chosen" "$@"
fi

configure() {
    local data_dir='' state_dir='' creator='' app_id='' genesis='' nodekit='' ring='' ctl='' binary='' url='' mirrors='[]' unit='algorand.service' label='' follow=true
    local timeout_seconds=600 inventory_file='' recovery=false rv='' rn=''
    while (( $# )); do
        if [[ $1 == --mainnet-recovery ]]; then recovery=true; shift; continue; fi
        [[ $# -ge 2 && -n $2 ]] || die "missing value for $1"
        case "$1" in
            --data-dir) data_dir=$2;; --state-dir) state_dir=$2;; --creator) creator=$2;;
            --app-id) app_id=$2;; --genesis-hash) genesis=$2;; --nodekit) nodekit=$2;;
            --installation-inventory) inventory_file=$2;; --keyring) ring=$2;; --controller) ctl=$2;; --binary-dir) binary=$2;;
            --reti-validator) rv=$2;; --reti-node) rn=$2;;
            --algod-url) url=$2; follow=false;; --unit) unit=$2;; --label) label=$2;;
            --health-timeout)
                [[ $2 =~ ^[1-9][0-9]{0,4}$ && $2 -le 86400 ]] || die 'health_timeout must be 1 to 86400 seconds'
                timeout_seconds=$2;;
            --mirror) mirrors=$(jq -c --arg u "$2" '.+[$u]' <<< "$mirrors");;
            *) die "unknown option $1";;
        esac
        shift 2
    done
    [[ $data_dir == /* && $state_dir == /* && $app_id =~ ^[1-9][0-9]*$ && $creator =~ ^[A-Z2-7]{58}$ && -n $genesis ]] || die "supply absolute directories and deployment identity"
    local pid exe kind
    refuse_container "$data_dir"
    pid=$(cat "$data_dir/algod.pid"); [[ $pid =~ ^[1-9][0-9]*$ ]] || die "bad algod.pid"
    exe=$(process_path "$pid")
    [[ ${exe##*/} == algod ]] || die "algod.pid does not identify a live algod"
    binary=${binary:-${exe%/*}}
    [[ "$binary/algod" -ef "$exe" ]] || die "binary directory differs from live process"
    discover "$binary" "$exe"; kind=$discovered
    if [[ $kind == brew ]]; then binary="$(brew --prefix algorandfoundation/node/algorand)/bin"; fi
    if [[ -n $nodekit ]]; then
        [[ -z $ctl && $nodekit == /* && -x $nodekit && $kind =~ ^(deb|rpm|brew)$ ]] || die "NodeKit requires a package-managed node"
        ctl=nodekit
    elif [[ -z $ctl ]]; then
        case "$os:$kind" in Linux:func) ctl=systemd;; Darwin:func) ctl=launchd;;
            Linux:deb|Linux:rpm) [[ ! -d /run/systemd/system ]] || ctl=systemd;; esac
    fi
    [[ -n $ctl ]] || die "specify --controller for this installation"
    if [[ $ctl == launchd && $kind != func && -z $label ]]; then die "supply --label for the system launch daemon"; fi
    if [[ -z $url ]]; then
        local net; net=$(cat "$data_dir/algod.net"); url="http://127.0.0.1:${net##*:}"
    fi
    if [[ -n $rv || -n $rn ]]; then
        [[ $rv =~ ^[1-9][0-9]{0,14}$ && $rn =~ ^[1-8]$ ]] || die 'supply a valid reti validator and node'
    fi
    jq -n --argjson timeout "$timeout_seconds" --arg inventory "$inventory_file" --arg rv "$rv" --arg rn "$rn" --arg d "$data_dir" --arg s "$state_dir" --arg b "$binary" --arg a "$kind" --arg c "$ctl" \
      --arg cr "$creator" --argjson id "$app_id" --arg g "$genesis" --argjson m "$mirrors" --arg u "$url" \
      --argjson recovery "$recovery" --argjson f "$follow" --arg n "$nodekit" --arg k "$ring" --arg unit "$unit" --arg joblabel "${label:-func.algorand}" \
      '{data_dir:$d,state_dir:$s,binary_dir:$b,health_timeout:$timeout,adapter:$a,controller:$c,creator:$cr,app_id:$id,genesis_hash:$g,
        manifest_mirrors:$m,algod_url:$u,follow_algod_port:$f,token_file:($d+"/algod.admin.token")}
        + (if $inventory!="" then {installation_inventory:$inventory} else {} end)
        + (if $rv!="" then {reti_validator:($rv|tonumber),reti_node:($rn|tonumber)} else {} end)
        + (if $recovery then {mainnet_recovery:true} else {} end)
        + (if $n!="" then {nodekit:$n} else {} end)
        + (if $k!="" then {release_keyring:$k,require_signature:true} else {} end)
        + (if $c=="systemd" then {unit:$unit} elif $c=="launchd" then {label:$joblabel} else {} end)' > "$tmp/config"
}
if [[ $action == configure ]]; then configure "$@"; config=$tmp/config
else
    if [[ $action == revoke-delegation || $action == refund-delegation ]]; then
        [[ $# == 2 && $2 == /* && -f $2 && ! -L $2 ]] || { usage >&2; exit 2; }
        saved_request=$2
        if ((EUID==0)); then trusted_path "$saved_request"; fi
        set -- "$1"
    fi
    # Unsigned transaction groups: bookings (mode 0 normal, 1 early, 2 binary-only) and the automatic level.
    if [[ $action == booking-request || $action == set-level || $action == decline-release ]]; then
        profile=${1:?supply profile or options}; shift
        booking_target=''; booking_expiry=''; booking_window=0; booking_output=''; booking_priority=false
        booking_mode=0; booking_manifest=''; level_name=''; given=''
        while (($#)); do
            given+=" $1"
            case $1 in
                --priority) booking_priority=true; shift; continue;;
                --early|--binary-only)
                    [[ $booking_mode == 0 ]] || die 'choose --early or --binary-only'
                    if [[ $1 == --early ]]; then booking_mode=1; else booking_mode=2; fi
                    shift; continue;;
            esac
            [[ $# -ge 2 ]] || die "missing argument for $1"
            case $1 in --target) booking_target=$2;; --expiry) booking_expiry=$2;; --window) booking_window=$2;; --out) booking_output=$2;;
                --manifest) booking_manifest=$2;; --level) level_name=$2;; *) die "unknown booking argument: $1";; esac
            shift 2
        done
        [[ $booking_output == /* && ! -e $booking_output && ! -L $booking_output ]] || die 'supply a new absolute output path'
        case $action in
            booking-request)
                if ! hex64 "$booking_target" || ! [[ $booking_expiry =~ ^[1-9][0-9]{0,14}$ && $booking_window =~ ^(0|[1-9][0-9]{0,11})$ ]] ||
                    ((booking_window%3600!=0)) || [[ $given == *' --level'* ]]; then
                    die 'supply a SHA-256, expiry round, aligned UTC hour and new absolute output path'
                fi
                [[ $booking_priority == false || $booking_window == 0 ]] || die 'choose priority or a requested hour'
                [[ -z $booking_manifest ]] || { [[ $booking_mode == 1 ]] && hex64 "$booking_manifest"; } || die '--manifest takes the SHA-256 of an early release manifest and needs --early';;
            set-level)
                case $level_name in manual) level_number=0;; critical) level_number=1;; no-consensus) level_number=2;; all) level_number=3;;
                    *) die 'supply --level manual|critical|no-consensus|all';; esac
                [[ $given == ' --level --out' || $given == ' --out --level' ]] || die 'set-level takes only --level and --out';;
            decline-release)
                hex64 "$booking_target" || die 'supply --target SHA256'
                [[ $given == ' --target --out' || $given == ' --out --target' ]] || die 'decline-release takes only --target and --out';;
        esac
        set -- "$profile"
    fi
    if [[ $action == releases ]]; then
        profile=$1; shift; releases_all=false; releases_json=false
        for arg; do case $arg in --all) releases_all=true;; --json) releases_json=true;; *) die "unknown releases argument: $arg";; esac; done
        set -- "$profile"
    fi
    onboarding=false
    if [[ $action == scheduler-preflight && ${1:-} == --onboard ]]; then onboarding=$terminal; shift; fi
    if [[ $action == scheduler-preflight && $# == 2 && $2 == --force ]]; then force_scheduler=true; set -- "$1"; else force_scheduler=false; fi
    if [[ $action == telemetry ]]; then
        telemetry_name=anon
        if [[ $# == 2 && $2 == --off ]]; then telemetry_name=off; set -- "$1"
        elif [[ $# == 3 && $2 == --public-name ]]; then
            public_name=${3#@}
            [[ -n $public_name && ${#public_name} -le 254 && $public_name != *[[:cntrl:]]* && $public_name != *:* && $public_name != @* ]] || die 'invalid public telemetry name'
            telemetry_name=@$public_name; set -- "$1"
        fi
    fi
    if [[ $action == enroll ]]; then
        enroll_mode=''; enroll_address=''; enroll_expiry=''; enroll_assume_yes=0; enroll_mnemonic_out=''; profile_arg=''
        while (( $# )); do
            case $1 in
                --delegate)
                    [[ $# -ge 2 && -n $2 ]] || die 'missing value for --delegate'
                    case $2 in
                        ed25519|falcon) enroll_mode=$2;;
                        *) enroll_address=$2;;
                    esac
                    shift 2;;
                --expiry)
                    [[ ${2:-} =~ ^[1-9][0-9]{0,14}$ ]] || die 'invalid expiry round'
                    enroll_expiry=$2; shift 2;;
                --assume-yes) enroll_assume_yes=1; shift;;
                --mnemonic-out)
                    [[ ${2:-} == /* ]] || die 'mnemonic output must be an absolute path'
                    enroll_mnemonic_out=$2; shift 2;;
                --*) die "unknown enroll option: $1";;
                *)
                    [[ -z $profile_arg ]] || die 'enroll takes one profile path'
                    profile_arg=$1; shift;;
            esac
        done
        [[ -n $profile_arg ]] || die 'supply the profile path'
        [[ -z $enroll_mode || -z $enroll_address ]] || die 'choose --delegate ed25519|falcon or an address, not both'
        [[ -n $enroll_mode || -n $enroll_address ]] || die 'supply --delegate'
        set -- "$profile_arg"
        onboarding=true
    fi
    if [[ $action == apply && ${2:-} == --splay ]]; then
        [[ ${3:-} =~ ^[1-9][0-9]{0,3}$ && $3 -le 3600 ]] || die "splay must be 1 to 3600 seconds"
        # Include the config path to spread multiple installations on one host.
        identity=$(hostname)
        if [[ $os == Darwin ]]; then
            identity=$(ioreg -rd1 -c IOPlatformExpertDevice | awk -F'"' '/"IOPlatformUUID"/ {print $4}')
            [[ -n $identity ]] || die "cannot read host UUID for scheduler delay"
        fi
        slot=$(printf '%s\n' "$identity" "$1" | cksum | awk '{print $1}')
        # Before the lock: an uninstall may stop the job here. Wait on a background sleep so SIGTERM ends the poll at
        # once; Bash defers a trap until a foreground command returns.
        sleep "$((slot % $3))" & splay_pid=$!
        wait "$splay_pid"; splay_pid=''
        config_arg=$1; shift 3; set -- "$config_arg" "$@"
    fi
    if [[ $action != preview && $action != telemetry && $action != enroll && $action != scheduler-preflight && $# == 3 && $2 == --log-file && $3 == /* ]]; then
        logfile=$3
        if ((EUID==0)); then trusted_log_path "$logfile"; fi
        if [[ -f $logfile && $(wc -c < "$logfile") -ge 1048576 ]]; then mv -f "$logfile" "$logfile.1"; fi
        exec >> "$logfile" 2>&1
        set -- "$1"
    fi
    [[ $# == 1 && -f $1 ]] || { usage >&2; exit 2; }; config=$1
    if (( EUID == 0 )); then
        [[ $config == /* ]] || config=$PWD/$config
        trusted_path "$config"
    fi
fi
data=$(cfg .data_dir); bin=$(cfg .binary_dir); state=$(cfg .state_dir); tokenfile=$(cfg .token_file)
adapter=$(cfg .adapter)
[[ $adapter != docker && $adapter != container ]] || die "unsupported install method: Docker/container"
refuse_container "$data"
controller=$(cfg .controller); app=$(cfg .app_id); genesis=$(cfg .genesis_hash)
reti_validator=$(jq -er 'if has("reti_validator") or has("reti_node") then .reti_validator | select(type=="number" and floor==. and .>0 and .<1e15) else "" end' "$config") || die 'invalid reti validator'
reti_node=$(jq -er 'if has("reti_validator") or has("reti_node") then .reti_node | select(type=="number" and floor==. and .>=1 and .<=8) else "" end' "$config") || die 'invalid reti node'
creator=$(cfg .creator); url=$(cfg .algod_url); unit=$(cfg '.unit // "algorand.service"')
label=$(cfg '.label // "func.algorand"'); ring=$(jq -r '.release_keyring // ""' "$config")
for path in "$data" "$bin" "$state" "$tokenfile"; do [[ $path == /* && $path != / ]] || die "expected absolute path"; done
[[ $app =~ ^[1-9][0-9]*$ && $creator =~ ^[A-Z2-7]{58}$ && $genesis =~ ^[A-Za-z0-9+/]{43}=$ ]] || die "invalid deployment identity"
[[ $url =~ ^http://(127\.0\.0\.1|\[::1\]):([0-9]{1,5})/?$ ]] || die "numeric loopback URL required"
host=${BASH_REMATCH[1]}; configured_port=${BASH_REMATCH[2]}
[[ $unit =~ ^[A-Za-z0-9@_.-]+\.service$ && $unit != -* && $label =~ ^[A-Za-z0-9_.-]+$ ]] || die "invalid service identifier"
jq -e '.manifest_mirrors | type=="array" and length>=1 and length<=8 and all(.[];test("^https://[^[:space:]#@]+\\z"))' "$config" >/dev/null || die "invalid manifest mirror list"
case "$os:$adapter:$controller" in
  Linux:func:systemd|Darwin:func:launchd|Linux:archive:goal|Linux:archive:systemd|Darwin:archive:goal|Darwin:archive:launchd|Linux:deb:systemd|Linux:rpm:systemd|Linux:deb:nodekit|Linux:rpm:nodekit|Linux:deb:goal|Linux:rpm:goal|Darwin:brew:nodekit|Darwin:brew:goal|Darwin:brew:launchd) ;;
  *) die "unsupported adapter/controller combination";;
esac
if [[ $action == apply || $action == rollback ]]; then check_scheduler; fi
nodekit=''
if [[ $controller == nodekit ]]; then
    nodekit=$(cfg .nodekit); [[ $nodekit == /* && -f $nodekit && -x $nodekit ]] || die "invalid NodeKit executable: $nodekit"
    unit=algorand.service
fi
if [[ $adapter == deb || $adapter == rpm || $(jq -r '.require_signature // false' "$config") == true || -n $ring ]]; then
    if [[ $adapter =~ ^(deb|rpm)$ ]]; then
        [[ -z $ring || $ring == /* ]] || die "use an absolute release signing keyring path"
        [[ -z $ring || -f $ring ]] || die "invalid release signing keyring"
    else
        [[ $ring == /* && -f $ring ]] || die "supply a dedicated release signing keyring"
    fi
    if [[ -n $ring && ! -r $ring ]]; then die "cannot read release signing keyring: $ring"; fi
    if [[ $offer_packages == true ]]; then
        signature_tools=()
        if [[ $adapter == deb || $adapter == rpm ]]; then signature_tools+=(gpg); fi
        if ! type -P gpgv >/dev/null && ! type -P gpgv2 >/dev/null; then signature_tools+=(gpgv); fi
        require_tools ${signature_tools[@]+"${signature_tools[@]}"}
    fi
    signature_verifier >/dev/null
fi

inventory=$(jq -er 'if has("installation_inventory") then .installation_inventory | select(type=="string" and startswith("/")) else "" end' "$config") || die "invalid installation inventory path"
mainnet_recovery=$(jq -r 'if has("mainnet_recovery") then .mainnet_recovery | select(type=="boolean") else false end' "$config")
[[ $mainnet_recovery == true || $mainnet_recovery == false ]] || die "mainnet_recovery must be a boolean"
if [[ $mainnet_recovery == true ]]; then
    recovery_urls=$(jq -er --arg g "$genesis" '.mainnet_recovery | select(.genesis_hash==$g) | .algod_urls
      | select(type=="array" and length==2 and all(.[]; type=="string" and test("^https://[a-zA-Z0-9.-]+[a-zA-Z0-9]\\z"))
        and (map(ascii_downcase)|unique|length)==2) | @tsv' "$policy") || die "missing matching mainnet recovery endpoints in the local whitelist"
    IFS=$'\t' read -r -a recovery_endpoints <<< "$recovery_urls"
fi

health_timeout=$(jq -er '.health_timeout // 600 | select(type=="number" and floor==. and .>=1 and .<=86400)' "$config") || die "health_timeout must be 1 to 86400 seconds"

layout() {
    local net
    refuse_container "$data"
    [[ -r $data/algod.pid ]] || die "no readable algod.pid for $data"
    pid=$(cat "$data/algod.pid")
    [[ $pid =~ ^[1-9][0-9]*$ && $pid != 1 ]] || die "invalid algod PID"
    local exe; exe=$(process_path "$pid") || die "cannot verify executable for PID $pid"; [[ "$bin/algod" -ef "$exe" ]] || die "unexpected running executable"
    check_data_process "$pid"
    if [[ $controller == goal ]]; then
        [[ $(ps -p "$pid" -o uid= | tr -d ' ') == "$(owner_of "$data")" ]] || die "standalone algod must run as the data owner"
    fi
    net=$(cat "$data/algod.net"); port=${net##*:}
    [[ $port =~ ^[1-9][0-9]{0,4}$ && $port -le 65535 ]] || die "invalid algod port"
    [[ $port == "$configured_port" || $(jq -r '.follow_algod_port // false' "$config") == true ]] || die "port changed"
    verify_api_listener "$pid" "$port" "$host"
    if [[ $os == Linux ]]; then
        if [[ $controller == systemd || $controller == nodekit ]]; then
            [[ $(systemctl show "$unit" -p MainPID --value) == "$pid" ]] || die "systemd PID mismatch"
        fi
    else
        if [[ $controller == launchd || $controller == nodekit ]]; then
            local job=$label; [[ $controller != nodekit ]] || job=com.algorand.algod
            launchctl print "system/$job" | grep -E "^[[:space:]]*pid = ${pid}[[:space:]]*$" >/dev/null || die "launchd PID mismatch"
        fi
    fi
    check_binary_users "$pid"
    # Recheck ownership even for hand-edited configurations.
    discover "$bin" "$exe"; [[ $discovered == "$adapter" ]] || die "install ownership changed ($discovered)"
    if [[ $adapter == func ]]; then check_func; fi
    if [[ $adapter == deb ]]; then
        case $action in check|apply|rollback) check_debian_updates;; esac
        if [[ -d /run/systemd/system ]]; then check_deb_services; fi
    fi
    case $action in check|apply|rollback|scheduler-preflight) check_package_policy;; esac
    if [[ $controller == goal ]]; then check_goal_owner; fi
    endpoint="http://$host:$port"
}

# shellcheck source=lib/ledger.sh
source "$root/lib/ledger.sh"
jq -e --arg k "$platform-$arch-$adapter" '.schema==1 and (.platforms[$k]|type=="array")' "$policy" >/dev/null || die "missing local release whitelist for this installation"
# shellcheck source=lib/telemetry.sh
source "$root/lib/telemetry.sh"
# shellcheck source=lib/preview.sh
source "$root/lib/preview.sh"
if [[ $action == preview || $terminal == true ]]; then
    if [[ $action != configure ]]; then report_line '📄' "Config      $(printf '%q' "$config")"; fi
    report_line '📂' "Data        $(printf '%q' "$data")"
    report_line '⚙️' "Executable  $(printf '%q' "$bin/algod")"
fi
lock_update_state() {
    # Use a dedicated, private work root. Never remove an operator's existing work directory.
    mkdir -p "$state"
    state=$(cd -P -- "$state" && pwd)
    [[ $(owner_of "$state") == "$EUID" && $(mode_of "$state") == 700 ]] || die "state must be owned by updater and mode 0700"
    for path in "$data" "$bin"; do
        real=$(cd -P -- "$path" && pwd)
        [[ "$state/" != "$real/"* && "$real/" != "$state/"* ]] || die "state must be separate from installation"
    done
    if ((EUID==0)); then
        for path in "$state" "$bin" "$nodekit" "$ring"; do [[ -z $path ]] || trusted_path "$path"; done
    fi
    if [[ $os == Linux ]]; then exec 9>>"$state/lock"; flock -n 9 || die "another poll is running"
    else shlock -p "$$" -f "$state/native.lock" || die "another poll is running"; maclock=$state/native.lock; fi
}
case $action in
    revoke-delegation|refund-delegation)
        layout; read_build; read_synced_round
        # shellcheck source=lib/delegation.sh
        source "$root/lib/delegation.sh"
        manage_delegation "$saved_request"; exit 0;;
    configure)
        layout
        if [[ $terminal == true ]]; then report_layout; else printf 'Telemetry: %s\n' "$(telemetry_status)" >&2; fi
        decision
        if [[ $terminal == true ]]; then report_decision; fi
        cat "$config"; exit 0;;
    enroll)
        layout
        decision
        # shellcheck source=lib/delegation.sh
        source "$root/lib/delegation.sh"
        lock_update_state
        [[ ! -e $state/transaction.json ]] || die 'apply must recover the interrupted transaction before enrollment'
        enroll_delegation
        decision
        [[ -s $tmp/enrolled ]] || die "no live delegation covers the selected node for gate $app"
        report_line '🔑' "Verified delegated authority for gate $app at round $round"
        exit 0;;
    telemetry)
        layout
        if [[ $terminal == true ]]; then report_layout no-telemetry; fi
        enable_telemetry; exit 0;;
    restart-node)
        # The installer's consented restart, so algod reads the telemetry it just turned on. Holds the poll's lock.
        layout; read_synced_round
        lock_update_state
        [[ ! -e $state/transaction.json ]] || die 'apply must recover the interrupted transaction before a restart'
        # shellcheck source=lib/recovery.sh
        source "$root/lib/recovery.sh"
        restart_node; exit 0;;
    scheduler-installed)
        if [[ -n $(updater_events_network) ]] && read_updater_build; then
            [[ $(owner_of "$state") == "$EUID" && $(mode_of "$state") == 700 ]] || exit 0
            if ((EUID==0)); then trusted_path "$state"; fi
            layout; telemetry_source; report_settings=$telemetry_file
            post_upgrade_event Installed || :
        fi
        exit 0;;
    scheduler-preflight)
        terminal_line '🧰' "Checking scheduled tools for $adapter / $controller"
        check_scheduler_tools; layout
        if [[ $terminal == true ]]; then report_layout; fi
        decision
        if [[ ! -s $tmp/enrolled && $onboarding == true ]]; then
            # shellcheck source=lib/delegation.sh
            source "$root/lib/delegation.sh"
            lock_update_state
            [[ ! -e $state/transaction.json ]] || die 'apply must recover the interrupted transaction before enrollment'
            enroll_delegation
            decision
        fi
        [[ -s $tmp/enrolled ]] || die "no live delegation covers the selected node for gate $app"
        report_line '🔑' "Verified delegated authority for gate $app at round $round"
        if [[ $onboarding == true ]]; then
            telemetry_name=$(onboarding_menu "$(telemetry_status)" "$data") || die 'onboarding cancelled'
            if [[ $telemetry_name != keep ]]; then enable_telemetry; fi
        fi
        if [[ $(telemetry_status) != 'Nodely enabled ('* || -z $(updater_events_network) ]]; then
            echo 'Warning: Remote upgrade monitoring needs Nodely telemetry on a mainnet or testnet node. Check the local updater log for progress.' >&2
        fi
        report_line '✅' "Scheduler preflight passed ($adapter / $controller)"
        exit 0;;
    booking-request|set-level|decline-release)
        layout; decision
        source "$root/lib/delegation.sh"
        source "$root/lib/booking-request.sh"
        if [[ $action == booking-request ]]; then build_booking_request; else build_level_request; fi
        exit 0;;
    releases)
        # The local algod only: never the recovery endpoints.
        mainnet_recovery=false
        layout; decision
        # shellcheck source=lib/releases.sh
        source "$root/lib/releases.sh"
        list_releases; exit 0;;
    preview) preview_upgrade; exit 0;;
esac
lock_update_state
cache=$state/cache; work=$state/work; journal=$state/transaction.json
if [[ ! -e $state/nodely-state-v1 ]]; then
    for path in "$state"/* "$state"/.[!.]*; do
        [[ ! -e $path || $path == "$state/lock" || $path == "$state/native.lock" || $path == "$state/updater-events.token" || $path == "$cache" ]] || die "select an empty dedicated state directory"
    done
    echo '{"format":1}' > "$state/nodely-state-v1"
fi
jq -e '.format==1' "$state/nodely-state-v1" >/dev/null || die "unknown state format"
if [[ $action == apply ]]; then
    poll_time=$(date +%s); poll_phase=layout; poll_target=''
    write_poll_status running || :
fi
mkdir -p "$cache"
heartbeat_after_layout=false
if [[ $action == apply && -n $(updater_events_network) ]]; then
    if ! read_updater_build; then
        log 'Updater telemetry pending: install a git archive or use a NodeUp checkout with Git available'
    elif [[ -e $data/logging.config || -L $data/logging.config ]]; then
        report_settings=$data/logging.config
        report_due_heartbeat "$report_settings" || :
    else
        # The account-wide telemetry file belongs to the verified running daemon's user.
        heartbeat_after_layout=true
    fi
fi
# shellcheck source=lib/recovery.sh
source "$root/lib/recovery.sh"
if [[ $action == rollback ]]; then terminal_line '⏪' 'Checking the recorded installation for rollback'; begin_rollback; exit 0; fi
if [[ -f $journal ]]; then
    [[ $action == apply ]] || die "interrupted transaction; apply to recover"
    terminal_line '🔧' 'Recovering the interrupted transaction'; poll_phase=recovery; check_package_writer
    # recover removes the journal; keep its target for the Succeeded event of a finished upgrade.
    recovered_target=$(jq -r '.target // ""' "$journal" 2>/dev/null || :)
    recover
    report_recovered_upgrade "$recovered_target" || :
    exit 0
fi
# Keep recently preseeded files available for offline gates and prune older inactive content.
prune_cache
layout
if [[ $heartbeat_after_layout == true ]]; then
    telemetry_source; report_settings=$telemetry_file
    report_due_heartbeat "$report_settings" || :
fi
if [[ $terminal == true ]]; then report_layout; else log "Telemetry: $(telemetry_status)"; fi
poll_phase=authorization
oldpid=$pid; selected_install=$(installation_id); decision
poll_target=$target
# The poll status lists the decisions of the pass's first decision, as on Windows.
cp "$tmp/upgrades" "$tmp/poll-upgrades"
if [[ $terminal == true ]]; then report_decision; else report_upgrades; report_tiers; fi
if [[ -n $target ]]; then poll_booking=$(booking_kind_name "$booking_kind"); poll_flags=$release_flags; fi
report_upgrade_events || :
if [[ -z $target ]]; then log "No currently authorized release"; exit 0; fi
old=$(hash_file "$bin/algod")
if [[ $old == "$target" ]]; then log "Approved daemon already installed"; exit 0; fi
cut -f1-7 "$tmp/gates" > "$tmp/staged-consent"
cp "$tmp/gate-program" "$tmp/staged-program"
booking_digest=$(hash_file "$tmp/staged-consent")
if booking_declined "$booking_digest"; then
    log 'Operator rolled back this booking; waiting for fresh authorization'; exit 0
fi
poll_phase=preparation
begin_upgrade_reporting || :
previous=$version; selected=$target; ticket=$binding
terminal_line '📦' "Verifying the approved release for $platform-$arch-$adapter"
manifest=${binding:64}
fetch "$manifest" "$(jq -c --arg m "$manifest" '[.manifest_mirrors[]|rtrimstr("/")+"/"+$m+".json"]' "$config")" 1048576
jq -se --arg k "$platform-$arch-$adapter" 'select(length==1)|.[0]|select(.schema==1)|.artifacts[$k] // error("missing platform")' "$cache/$manifest" > "$tmp/item"
order=$(jq -er --arg t "$target" --arg c "$channel" --arg old "$version" '
  select(.algod_sha256==$t and .channel=="stable" and $c=="stable" and (.version|test("^[0-9]+\\.[0-9]+\\.[0-9]+\\z"))) |
  (.version|split(".")|map(tonumber)) as $new | ($old|split(".")|map(tonumber)) as $installed |
  if $new>$installed then "newer" elif $new==$installed then "same" else empty end' "$tmp/item") || die "release mismatch or downgrade"
# The same version is installed only to replace a binary-only build by its majority-approved public build.
if [[ $order == same ]]; then same_version_replacement || die "release mismatch or downgrade"; fi
newver=$(jq -er .version "$tmp/item"); sum=$(jq -er .sha256 "$tmp/item")
check_proposal "$newver"
source_paths "$platform-$arch-$adapter" "$newver"
release_checks "$release_flags" "$booking_kind"
if [[ -n $pinned_reason ]]; then pinned_ready "$pinned_reason"; fi
official_record "$record_source"
fetch "$sum" "$(jq -c .urls "$tmp/item")" 536870912 asset; artifact=$cache/$sum
if [[ $action == apply ]]; then
    # Verified bytes stay in the content-addressed cache during a long wait.
    now=$(date +%s)
    next=$(awk -v now="$now" '$6==0 || $6>now {if(!seen++ || $5<first)first=$5} END{if(seen)printf "%.0f",first}' "$tmp/gates")
    if [[ -z $next ]] || ((next>now+300)); then log "Release cached; outside booking window"; exit 0; fi
fi
if [[ -n $report_target ]]; then post_upgrade_event Started || :; fi
rm -rf "$work"; mkdir "$work"
size=$(wc -c < "$artifact"); avail=$(df -Pk "$work" | awk 'END{print $4}')
((avail*1024 > size*6+134217728)) || die "insufficient staging space"
prepare
if [[ $action == check ]]; then rm -rf "$work"; log "Verified $newver; ready to apply"; exit 0; fi
if [[ -e $work/files/algod ]]; then
    chmod 700 "$work/files/algod"
    "$work/files/algod" -v > "$tmp/banner"
    [[ $(awk 'NR==2{print $1}' "$tmp/banner") == "$newver.stable" ]] || die "daemon build mismatch"
fi
now=$(date +%s)
if ((next>now)); then sleep "$((next-now))"; fi
avail=$(df -Pk "$bin" | awk 'END{print $4}'); ((avail*1024 > size*2+134217728)) || die "insufficient installation space"
if [[ $adapter == brew ]]; then check_brew_formula; fi
if [[ $adapter == rpm && -s $work/rpm-key.asc ]]; then
    rpmkeys --import "$work/rpm-key.asc"
    rpm_signature_ok "$work/algorand.rpm" || die "RPM signature invalid after key import"
    rpm -U --test "$work/algorand.rpm"
fi
layout; [[ $pid == "$oldpid" && $(installation_id) == "$selected_install" ]] || die "algod PID changed during staging"
wait_for_staged_booking
[[ $(hash_file "$bin/algod") == "$old" ]] || die "authorization or installation changed during staging"
jq -n --arg boot "$(boot_identity)" --arg installation "$selected_install" --arg booking "$booking_digest" --arg identity "$(profile_identity "$config")" --arg c "$(hash_file "$config")" --arg t "$target" --arg o "$old" --arg v "$newver" --arg p "$previous" \
  --argjson r "$local_round" --arg pv "$(jq -r '.package_version // "-"' "$tmp/item")" --arg m "$manifest" --argjson bo "$(( (release_flags & 4) != 0 ))" \
  '{native:2,boot:$boot,installation:$installation,config:$c,profile_identity:$identity,booking:$booking,target:$t,old:$o,version:$v,previous:$p,round:$r,package_version:$pv,
    manifest:$m,binary_only:($bo==1)}' > "$work/plan"
layout; [[ $pid == "$oldpid" && $(installation_id) == "$selected_install" ]] || die "algod PID changed before stop"
if ! booking_open "$(date +%s)" "$ledger_time" "$tmp/gates"; then log "Outside authorized start window"; exit 0; fi
poll_phase=apply
phase stopping
if ! booking_open "$(date +%s)" "$ledger_time" "$tmp/gates"; then
    rm -f "$journal"; log "Outside authorized start window"; exit 0
fi
log "Starting scheduled upgrade at decision round $round (ledger timestamp $ledger_time)"
set +e
(
  set -e
  terminal_line '⏹' "Stopping PID $oldpid via $controller"
  service_action stop
  end=$((SECONDS+60))
  # A lookup failure is expected once the stopped process exits. Keep Bash 3's
  # inherited ERR trap from logging that normal exit as an updater failure.
  while live=$(process_path "$oldpid" 2>/dev/null || exit 1) && [[ "$live" -ef "$bin/algod" ]]; do
      ((SECONDS < end)) || die "service failed to stop"; sleep 1
  done
  [[ $(installation_id) == "$selected_install" ]] || die "installation directory changed after stop"
  check_binary_users ''
  check_package_policy
  [[ $(hash_file "$bin/algod") == "$old" ]] || die "installed daemon changed after stop"
  if [[ $adapter == deb && -d /run/systemd/system ]]; then check_deb_services; fi
  if [[ $adapter == archive || $adapter == func ]]; then phase swapping; else phase package; fi
  terminal_line '📦' "Installing verified $newver via $adapter"
  install_prepared 9>&-
  [[ $(hash_file "$bin/algod") == "$target" ]] || die "installed daemon differs"
  phase starting
  terminal_line '▶️' "Starting the selected node and checking for advancing rounds"
)
rc=$?; set -e
recover
if [[ $rc == 0 && -n $report_target ]]; then post_upgrade_event Succeeded || :; fi
exit "$rc"
