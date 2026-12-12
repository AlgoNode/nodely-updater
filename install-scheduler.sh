#!/bin/bash
# Install the standard Linux system timer for the verified installation.
set -euo pipefail
export LC_ALL=C
root=$(cd -P -- "$(dirname -- "$0")" && pwd)
mode=install suffix=''
while (( $# )); do
    case $1 in
        --refresh|--uninstall)
            [[ $mode == install ]] || { echo 'Choose refresh or uninstall' >&2; exit 2; }
            mode=${1#--}; shift;;
        --instance)
            [[ -z $suffix && ${2:-} =~ ^[a-z][a-z0-9-]{0,31}$ ]] ||
                { echo 'Supply one instance name of 1-32 lowercase letters, digits or hyphens, starting with a letter' >&2; exit 2; }
            suffix=-$2; shift 2;;
        *) break;;
    esac
done
if [[ $# -gt 2 || ( $# == 2 && $2 != --force ) || ( $# -gt 0 && $1 != /* && $1 != --force ) || ( $# == 2 && $1 == --force ) ]]; then
    echo 'Usage: install-scheduler.sh [--refresh|--uninstall] [--instance NAME] [absolute-node.json] [--force]' >&2; exit 2
fi
[[ $EUID == 0 && -d /run/systemd/system ]] || { echo 'Install as root on a running systemd host' >&2; exit 1; }
# shellcheck source=/dev/null
source "$root/updater.sh"
# Used by trusted_path in updater.sh.
# shellcheck disable=SC2034
os=Linux
# shellcheck source=lib/terminal.sh
source "$root/lib/terminal.sh"
use_terminal install-scheduler
# shellcheck disable=SC2034 # consumed by require_tools
offer_packages=true
die() { terminal_error "$@"; }
terminal_line '🔎' 'NodeUp · install systemd scheduler'
terminal_line '🧰' 'Checking scheduler installation tools'
require_tools systemctl install cmp sed cp mktemp jq
trusted_path "$root/lib/scheduler-files.sh"
source "$root/lib/scheduler-files.sh"
service=nodely-updater$suffix.service; timer=nodely-updater$suffix.timer; base=/etc/systemd/system
managed=/var/lib/nodely-updater-scheduler$suffix
if [[ -e $managed || -L $managed ]]; then trusted_path "$managed"; fi
if [[ $mode == uninstall ]]; then
    [[ $# == 0 && -f $managed/$timer && -f $managed/$service ]] || die 'no managed system timer to uninstall'
    scheduler_disable_timer "$timer" "$service"
    for name in "$timer" "$service"; do scheduler_remove "$base/$name" "$managed/$name"; done
    systemctl daemon-reload
    rm -f "$managed/$timer" "$managed/$service" "$managed/config"; rmdir "$managed"
    exit 0
fi
require_tools diff3
if [[ $mode == refresh && -s $managed/config && ( $# == 0 || $1 == --force ) ]]; then set -- "$(cat "$managed/config")" "$@"; fi
systemd_version=$(systemctl --version | awk 'NR==1 {sub(/[^0-9].*$/, "", $2); print $2}')
[[ $systemd_version =~ ^[0-9]+$ && $systemd_version -ge 247 ]] || die 'systemd 247 or newer is required for FixedRandomDelay'
if [[ $# == 0 || $1 == --force ]]; then
    [[ -z $suffix ]] || die 'supply an absolute profile for this instance'
    config=$("$root/updater.sh" select-node)
    set -- "$config" "$@"
fi
config=$1
for saved in /var/lib/nodely-updater-scheduler{,-*}/config; do
    [[ -f $saved ]] || continue
    trusted_path "$saved"
    previous=$(cat "$saved")
    if [[ $saved == "$managed/config" ]]; then
        [[ $previous == "$config" ]] || die 'existing scheduler targets another profile'
    elif [[ $previous == "$config" || $previous -ef $config ]]; then
        die 'profile already scheduled under another instance'
    fi
done
for path in "$root" "$root/install-scheduler.sh" "$root/examples/systemd/nodely-updater.service" "$root/examples/systemd/nodely-updater.timer"; do trusted_path "$path"; done
controller=$(jq -er .controller "$config")
adapter=$(jq -er .adapter "$config")
uid=0
if [[ $controller == goal && $adapter == archive ]]; then uid=$(stat -Lc %u "$(jq -er .data_dir "$config")"); fi
if [[ $uid == 0 ]]; then
    trusted_path "$config"
else
    # A standalone owner runs the job and keeps the profile private to that account.
    [[ $(owner_of "$config") == "$uid" ]] || die "profile must be owned by the job account: $config"
    [[ $(mode_of "$config") == 600 ]] || die "profile mode must be 0600: $config"
fi
runner=()
if [[ $uid != 0 ]]; then runner=(runuser -u "$(id -nu "$uid")" --); fi
# Use the same PATH as the service, including when switching to the archive owner.
job_path=$(sed -n 's/^Environment=PATH=//p' "$root/examples/systemd/nodely-updater.service")
[[ -n $job_path ]] || die 'missing PATH in the systemd service template'
if [[ $controller == goal ]]; then
    "${runner[@]}" env PATH="$job_path" busctl --version >/dev/null || die 'systemd goal controller requires busctl on the service PATH'
fi
"${runner[@]}" env PATH="$job_path" /bin/bash "$root/updater.sh" scheduler-preflight --onboard "$@"
# Quote the two explicit systemd arguments. Reject control characters.
quote_unit() {
    local v=$1
    [[ $v != *[[:cntrl:]]* ]] || die 'control character in unit argument'
    v=${v//\\/\\\\}; v=${v//\"/\\\"}; v=${v//%/%%}; v=${v//\$/\$\$}
    printf '"%s"' "$v"
}
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
sed '/^ExecStart=/d' "$root/examples/systemd/nodely-updater.service" > "$tmp/$service"
{
    printf 'ExecStart=/bin/bash %s apply %s\n' "$(quote_unit "$root/updater.sh")" "$(quote_unit "$config")"
    printf 'User=%s\n' "$uid"
    if [[ $controller == goal ]]; then echo 'KillMode=process'; fi
} >> "$tmp/$service"
cp "$root/examples/systemd/nodely-updater.timer" "$tmp/$timer"
# Older installers generated this unit with a fixed 45-minute timeout.
cp "$tmp/$service" "$tmp/legacy"
health=$(jq -er '.health_timeout // 600 | select(type=="number" and floor==. and .>=1 and .<=86400)' "$config")
timeout=$((health+2100)); ((timeout>=2700)) || timeout=2700
sed "s/^TimeoutStartSec=.*/TimeoutStartSec=${timeout}s/" "$tmp/legacy" > "$tmp/$service"
adopt=false
if [[ $mode == refresh && ! -e $managed && -f $base/$service ]]; then
    trusted_path "$base/$service"
    [[ $(sed -n '/^ExecStart=/p' "$base/$service") == "$(sed -n '/^ExecStart=/p' "$tmp/legacy")" ]] || die 'existing service targets a different updater or profile'
    if [[ -e $base/$timer ]]; then
        trusted_path "$base/$timer"
        timer_target=$(sed -n 's/^Unit=//p' "$base/$timer")
        [[ -z $timer_target || $timer_target == "$service" ]] || die 'existing timer targets a different service'
    fi
    adopt=true
fi
for name in "$service" "$timer"; do
    baseline=$managed/$name
    if [[ $adopt == true ]]; then
        if [[ $name == "$service" ]]; then baseline=$tmp/legacy; else baseline=$tmp/$timer; fi
    fi
    if [[ $mode == install && -e $base/$name && ! -e $baseline ]] && ! cmp -s "$base/$name" "$tmp/$name"; then die "existing $name differs; use --refresh for a previous standard installation"; fi
    scheduler_stage "$base/$name" "$baseline" "$tmp/$name" "$tmp/$name.merged"
done
install -d -m 700 "$managed"
for name in "$service" "$timer"; do
    install -m 644 "$tmp/$name.merged" "$base/$name"
    install -m 600 "$tmp/$name" "$managed/$name"
done
printf '%s\n' "$config" > "$managed/config"
systemctl daemon-reload
systemctl enable --now "$timer"
if [[ $mode == refresh ]]; then systemctl restart "$timer"
else "${runner[@]}" env PATH="$job_path" /bin/bash "$root/updater.sh" scheduler-installed "$config" || :; fi
terminal_line '✅' 'Scheduler installed and active'
