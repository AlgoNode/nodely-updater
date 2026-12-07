#!/bin/bash
# Install the standard Linux system timer for the verified installation.
set -euo pipefail
export LC_ALL=C
root=$(cd -P -- "$(dirname -- "$0")" && pwd)
if [[ $# -gt 2 || ( $# == 2 && $2 != --force ) || ( $# -gt 0 && $1 != /* && $1 != --force ) || ( $# == 2 && $1 == --force ) ]]; then
    echo 'Usage: install-scheduler.sh [absolute-node.json] [--force]' >&2; exit 2
fi
[[ $EUID == 0 && -d /run/systemd/system ]] || { echo 'Install as root on a running systemd host' >&2; exit 1; }
# shellcheck source=/dev/null
source "$root/updater.sh"
# Used by trusted_path in updater.sh.
# shellcheck disable=SC2034
os=Linux
die() { echo "$*" >&2; exit 1; }
if [[ $# == 0 || $1 == --force ]]; then
    config=$("$root/updater.sh" select-node)
    set -- "$config" "$@"
fi
config=$1
for path in "$root" "$root/install-scheduler.sh" "$root/examples/systemd/nodely-updater.service" "$root/examples/systemd/nodely-updater.timer" "$config"; do trusted_path "$path"; done
controller=$(jq -er .controller "$config")
adapter=$(jq -er .adapter "$config")
uid=0
if [[ $controller == goal && $adapter == archive ]]; then uid=$(stat -Lc %u "$(jq -er .data_dir "$config")"); fi
runner=()
if [[ $uid != 0 ]]; then runner=(runuser -u "$(id -nu "$uid")" --); fi
"${runner[@]}" "$root/updater.sh" scheduler-preflight "$@"
# Quote the two explicit systemd arguments. Reject control characters.
quote_unit() {
    local v=$1
    [[ $v != *[[:cntrl:]]* ]] || die 'control character in unit argument'
    v=${v//\\/\\\\}; v=${v//\"/\\\"}; v=${v//%/%%}; v=${v//\$/\$\$}
    printf '"%s"' "$v"
}
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
service=nodely-updater.service; timer=nodely-updater.timer
base=/etc/systemd/system
sed '/^ExecStart=/d' "$root/examples/systemd/$service" > "$tmp/$service"
{
    printf 'ExecStart=/bin/bash %s apply %s\n' "$(quote_unit "$root/updater.sh")" "$(quote_unit "$config")"
    printf 'User=%s\n' "$uid"
    if [[ $controller == goal ]]; then echo 'KillMode=process'; fi
} >> "$tmp/$service"
cp "$root/examples/systemd/$timer" "$tmp/$timer"
for name in "$service" "$timer"; do
    if [[ -e $base/$name || -L $base/$name ]]; then cmp -s "$tmp/$name" "$base/$name" || die "existing $name differs; inspect it before replacement"; fi
done
for name in "$service" "$timer"; do install -m 644 "$tmp/$name" "$base/$name"; done
systemctl daemon-reload
systemctl enable --now "$timer"
