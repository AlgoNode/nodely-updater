#!/bin/bash
# macOS ships Bash 3.2. Keep the validator host entry point compatible with it.
set -euo pipefail
umask 077
export LC_ALL=C
die() { echo "Stopped: $*" >&2; exit 1; }
log() { echo "$*"; }
root=$(cd -P -- "$(dirname -- "$0")" && pwd)
# shellcheck source=lib/install.sh
source "$root/lib/install.sh"
policy=$root/release-sources.json
# shellcheck source=lib/sources.sh
source "$root/lib/sources.sh"
os=$(uname -s)
case "$os" in Linux|Darwin) ;; *) die "use updater.ps1 on Windows";; esac
case $(uname -m) in x86_64|amd64) arch=amd64;; aarch64|arm64) arch=arm64;; *) die "unsupported architecture";; esac
case "$os" in Linux) platform=linux;; Darwin) platform=darwin;; esac
for cmd in jq curl openssl tar; do command -v "$cmd" >/dev/null || die "missing $cmd"; done
hash_file() { openssl dgst -sha256 -binary < "$1" | od -An -v -tx1 | tr -d ' \n'; }
hex64() { [[ $1 =~ ^[0-9a-f]{64}$ ]]; }
hex_b64() { printf '%s' "$1" | openssl base64 -d -A | od -An -v -tx1 | tr -d ' \n'; }
cfg() { jq -er "$1" "$config"; }
# shellcheck disable=SC2329
cleanup() {
    [[ -z ${tmp:-} ]] || rm -rf -- "$tmp"
    [[ -z ${maclock:-} ]] || rm -f -- "$maclock"
    return 0
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
tmp=$(mktemp -d)
usage() {
    echo 'Usage: updater.sh configure --data-dir DIR --state-dir DIR --app-id ID --creator ADDRESS --genesis-hash B64 --mirror HTTPS_URL [--controller goal|systemd|launchd | --nodekit PATH] [--keyring PATH]'
    echo '       updater.sh check|apply /absolute/path/to/node.json [--log-file /absolute/path/to/log]'
}
action=${1:-help}
case "$action" in -h|--help|help) usage; exit 0;; configure|apply|check) shift;; *) usage >&2; exit 2;; esac

configure() {
    local data_dir='' state_dir='' creator='' app_id='' genesis='' nodekit='' ring='' ctl='' binary='' url='' mirrors='[]' unit='algorand.service' label='' follow=true
    while (( $# )); do
        [[ $# -ge 2 && -n $2 ]] || die "missing value for $1"
        case "$1" in
            --data-dir) data_dir=$2;; --state-dir) state_dir=$2;; --creator) creator=$2;;
            --app-id) app_id=$2;; --genesis-hash) genesis=$2;; --nodekit) nodekit=$2;;
            --keyring) ring=$2;; --controller) ctl=$2;; --binary-dir) binary=$2;;
            --algod-url) url=$2; follow=false;; --unit) unit=$2;; --label) label=$2;;
            --mirror) mirrors=$(jq -c --arg u "$2" '.+[$u]' <<< "$mirrors");;
            *) die "unknown option $1";;
        esac
        shift 2
    done
    [[ $data_dir == /* && $state_dir == /* && $app_id =~ ^[1-9][0-9]*$ && $creator =~ ^[A-Z2-7]{58}$ && -n $genesis ]] || die "supply absolute directories and deployment identity"
    local pid exe kind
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
    jq -n --arg d "$data_dir" --arg s "$state_dir" --arg b "$binary" --arg a "$kind" --arg c "$ctl" \
      --arg cr "$creator" --argjson id "$app_id" --arg g "$genesis" --argjson m "$mirrors" --arg u "$url" \
      --argjson f "$follow" --arg n "$nodekit" --arg k "$ring" --arg unit "$unit" --arg joblabel "${label:-func.algorand}" \
      '{data_dir:$d,state_dir:$s,binary_dir:$b,adapter:$a,controller:$c,creator:$cr,app_id:$id,genesis_hash:$g,
        manifest_mirrors:$m,algod_url:$u,follow_algod_port:$f,token_file:($d+"/algod.admin.token")}
        + (if $n!="" then {nodekit:$n} else {} end)
        + (if $k!="" then {release_keyring:$k,require_signature:true} else {} end)
        + (if $c=="systemd" then {unit:$unit} elif $c=="launchd" then {label:$joblabel} else {} end)' > "$tmp/config"
}
if [[ $action == configure ]]; then configure "$@"; config=$tmp/config
else
    if [[ $# == 3 && $2 == --log-file && $3 == /* ]]; then
        logfile=$3
        if [[ -f $logfile && $(wc -c < "$logfile") -ge 1048576 ]]; then mv -f "$logfile" "$logfile.1"; fi
        exec >> "$logfile" 2>&1
        set -- "$1"
    fi
    [[ $# == 1 && -f $1 ]] || { usage >&2; exit 2; }; config=$1
fi
data=$(cfg .data_dir); bin=$(cfg .binary_dir); state=$(cfg .state_dir); tokenfile=$(cfg .token_file)
adapter=$(cfg .adapter); controller=$(cfg .controller); app=$(cfg .app_id); genesis=$(cfg .genesis_hash)
creator=$(cfg .creator); url=$(cfg .algod_url); unit=$(cfg '.unit // "algorand.service"')
label=$(cfg '.label // "func.algorand"'); ring=$(jq -r '.release_keyring // ""' "$config")
for path in "$data" "$bin" "$state" "$tokenfile"; do [[ $path == /* && $path != / ]] || die "expected absolute path"; done
[[ $app =~ ^[1-9][0-9]*$ && $creator =~ ^[A-Z2-7]{58}$ && $genesis =~ ^[A-Za-z0-9+/]{43}=$ ]] || die "invalid deployment identity"
[[ $url =~ ^http://(127\.0\.0\.1|\[::1\]):([0-9]{1,5})/?$ ]] || die "numeric loopback URL required"
host=${BASH_REMATCH[1]}; configured_port=${BASH_REMATCH[2]}
[[ $unit =~ ^[A-Za-z0-9@_.-]+\.service$ && $unit != -* && $label =~ ^[A-Za-z0-9_.-]+$ ]] || die "invalid service identifier"
jq -e '.manifest_mirrors | type=="array" and length>=1 and length<=8 and all(.[];test("^https://[^[:space:]#@]+$"))' "$config" >/dev/null || die "invalid manifest mirror list"
case "$os:$adapter:$controller" in
  Linux:func:systemd|Darwin:func:launchd|Linux:archive:goal|Linux:archive:systemd|Darwin:archive:goal|Darwin:archive:launchd|Linux:deb:systemd|Linux:rpm:systemd|Linux:deb:nodekit|Linux:rpm:nodekit|Linux:deb:goal|Linux:rpm:goal|Darwin:brew:nodekit|Darwin:brew:goal|Darwin:brew:launchd) ;;
  *) die "unsupported adapter/controller combination";;
esac
nodekit=''
if [[ $controller == nodekit ]]; then
    nodekit=$(cfg .nodekit); [[ $nodekit == /* && -x $nodekit ]] || die "invalid NodeKit path"
    unit=algorand.service
fi
if [[ $adapter == deb || $adapter == rpm || $(jq -r '.require_signature // false' "$config") == true ]]; then
    [[ $ring == /* && -f $ring ]] || die "supply a dedicated release signing keyring"
fi

layout() {
    local net listeners fd inodes owner p
    pid=$(cat "$data/algod.pid")
    [[ $pid =~ ^[1-9][0-9]*$ && $pid != 1 ]] || die "invalid algod PID"
    local exe; exe=$(process_path "$pid"); [[ "$bin/algod" -ef "$exe" ]] || die "unexpected running executable"
    net=$(cat "$data/algod.net"); port=${net##*:}
    [[ $port =~ ^[1-9][0-9]{0,4}$ && $port -le 65535 ]] || die "invalid algod port"
    [[ $port == "$configured_port" || $(jq -r '.follow_algod_port // false' "$config") == true ]] || die "port changed"
    if [[ $os == Linux ]]; then
        local tables=(/proc/net/tcp); [[ ! -e /proc/net/tcp6 ]] || tables+=(/proc/net/tcp6)
        inodes=$(awk -v port="$(printf '%04X' "$port")" '$4=="0A" && substr($2,length($2)-3)==port {print $10}' "${tables[@]}")
        [[ -n $inodes ]] || die "no listening socket"
        # Read all descriptor links in one process. A disappearing non-listening FD is harmless.
        listeners=$(readlink /proc/"$pid"/fd/* || :)
        for fd in $inodes; do grep -Fxq "socket:[$fd]" <<< "$listeners" || die "API port ownership mismatch"; done
        for p in /proc/[0-9]*/exe; do
            if [[ "$p" != "/proc/$pid/exe" && "$p" -ef "$bin/algod" ]]; then die "another process shares algod"; fi
        done
        if [[ $controller == systemd || $controller == nodekit ]]; then
            [[ $(systemctl show "$unit" -p MainPID --value) == "$pid" ]] || die "systemd PID mismatch"
        fi
    else
        listeners=$(/usr/sbin/lsof -nP -iTCP:"$port" -sTCP:LISTEN -Fp | sort -u)
        [[ $listeners == "p$pid" ]] || die "API port ownership mismatch"
        if [[ $controller == launchd || $controller == nodekit ]]; then
            local job=$label; [[ $controller != nodekit ]] || job=com.algorand.algod
            launchctl print "system/$job" | grep -E "^[[:space:]]*pid = ${pid}[[:space:]]*$" >/dev/null || die "launchd PID mismatch"
        fi
    fi
    # Recheck ownership even for hand-edited configurations.
    discover "$bin" "$exe"; [[ $discovered == "$adapter" ]] || die "install ownership changed ($discovered)"
    if [[ $adapter == func ]]; then check_func; fi
    if [[ $controller == goal ]]; then check_goal_owner; fi
    endpoint="http://$host:$port"
}

# shellcheck source=lib/ledger.sh
source "$root/lib/ledger.sh"
jq -e --arg k "$platform-$arch-$adapter" '.schema==1 and (.platforms[$k]|type=="array")' "$policy" >/dev/null || die "missing local release whitelist for this installation"
if [[ $action == configure ]]; then layout; decision; cat "$config"; exit 0; fi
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
cache=$state/cache; work=$state/work; journal=$state/transaction.json
if [[ ! -e $state/nodely-state-v1 ]]; then
    for path in "$state"/* "$state"/.[!.]*; do
        [[ ! -e $path || $path == "$state/lock" || $path == "$state/native.lock" || $path == "$cache" ]] || die "select an empty dedicated state directory"
    done
    echo '{"format":1}' > "$state/nodely-state-v1"
fi
jq -e '.format==1' "$state/nodely-state-v1" >/dev/null || die "unknown state format"
mkdir -p "$cache"
# shellcheck source=lib/recovery.sh
source "$root/lib/recovery.sh"
if [[ -f $journal ]]; then [[ $action == apply ]] || die "interrupted transaction; apply to recover"; recover; exit 0; fi
layout; decision
if [[ -z $target ]]; then log "No currently authorized release"; exit 0; fi
old=$(hash_file "$bin/algod")
if [[ $old == "$target" ]]; then log "Approved daemon already installed"; exit 0; fi
previous=$version; selected=$target; ticket=$binding
manifest=${binding:64}
fetch "$manifest" "$(jq -c --arg m "$manifest" '[.manifest_mirrors[]|rtrimstr("/")+"/"+$m+".json"]' "$config")" 1048576
jq -se --arg k "$platform-$arch-$adapter" 'select(length==1)|.[0]|select(.schema==1)|.artifacts[$k] // error("missing platform")' "$cache/$manifest" > "$tmp/item"
jq -e --arg t "$target" --arg c "$channel" --arg old "$version" '
  .algod_sha256==$t and .channel=="stable" and $c=="stable" and (.version|test("^[0-9]+\\.[0-9]+\\.[0-9]+$")) and
  ((.version|split(".")|map(tonumber))>($old|split(".")|map(tonumber)))' "$tmp/item" >/dev/null || die "release mismatch or downgrade"
newver=$(jq -er .version "$tmp/item"); sum=$(jq -er .sha256 "$tmp/item")
source_paths "$platform-$arch-$adapter" "$newver"
check_source_urls "$tmp/item"
official_record
fetch "$sum" "$(jq -c .urls "$tmp/item")" 536870912 asset; artifact=$cache/$sum
rm -rf "$work"; mkdir "$work"
size=$(wc -c < "$artifact"); avail=$(df -Pk "$work" | awk 'END{print $4}')
((avail*1024 > size*3+134217728)) || die "insufficient staging space"
prepare
if [[ $action == check ]]; then rm -rf "$work"; log "Verified $newver; ready to apply"; exit 0; fi
if [[ -e $work/files/algod ]]; then
    chmod 700 "$work/files/algod"
    "$work/files/algod" -v > "$tmp/banner"
    [[ $(awk 'NR==2{print $1}' "$tmp/banner") == "$newver.stable" ]] || die "daemon build mismatch"
fi
layout; decision
[[ $target == "$selected" && $binding == "$ticket" && $previous == "$version" && $channel == stable && $(hash_file "$bin/algod") == "$old" ]] || die "authorization or installation changed during staging"
avail=$(df -Pk "$bin" | awk 'END{print $4}'); ((avail*1024 > size*2+134217728)) || die "insufficient installation space"
oldpid=$pid
jq -n --arg c "$(hash_file "$config")" --arg t "$target" --arg o "$old" --arg v "$newver" --arg p "$previous" \
  --argjson r "$round" --arg pv "$(jq -r '.package_version // "-"' "$tmp/item")" \
  '{native:2,config:$c,target:$t,old:$o,version:$v,previous:$p,round:$r,package_version:$pv}' > "$work/plan"
phase stopping
set +e
(
  set -e
  service_action stop
  end=$((SECONDS+60))
  while live=$(process_path "$oldpid" 2>/dev/null) && [[ "$live" -ef "$bin/algod" ]]; do
      ((SECONDS < end)) || die "service failed to stop"; sleep 1
  done
  if [[ $adapter == archive || $adapter == func ]]; then phase swapping; else phase package; fi
  install_prepared 9>&-
  [[ $(hash_file "$bin/algod") == "$target" ]] || die "installed daemon differs"
  phase starting
)
rc=$?; set -e
recover
exit "$rc"
