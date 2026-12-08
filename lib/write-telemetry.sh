#!/bin/bash
# Called as the data directory owner. Keep global and sibling configurations intact.
set -euo pipefail
umask 077
# shellcheck source=lib/telemetry.sh
source "$(dirname -- "$0")/telemetry.sh"
cd -P -- "$1"
if [[ $(uname -s) == Linux ]]; then id=$(stat -Lc '%d:%i' .); else id=$(stat -Lf '%d:%i' .); fi
[[ $id == "$3" ]] || { echo 'Data directory changed' >&2; exit 1; }
file=logging.config
lock=.nodeup-telemetry.lock
mkdir "$lock" || { echo 'Telemetry configuration is busy' >&2; exit 1; }
trap 'rm -f -- "$lock/input" "$lock/output"; rmdir "$lock"' EXIT
[[ ! -L $file && ( ! -e $file || -f $file ) ]] || { echo 'Unexpected telemetry file type' >&2; exit 1; }
if [[ -f $file ]]; then cp "$file" "$lock/input"; else printf '{}\n' > "$lock/input"; fi
if [[ $(uname -s) == Linux ]]; then uuid=$(cat /proc/sys/kernel/random/uuid); else uuid=$(uuidgen); fi
if [[ ! -f $file && $2 != off && -n ${4:-} && -f $4 && ! -L $4 ]]; then
    inherited=$(jq -er --arg pattern "$telemetry_guid_pattern" '.GUID | strings | select(test($pattern))' "$4") || inherited=''
    uuid=${inherited:-$uuid}
fi
jq -se --arg guid_pattern "$telemetry_guid_pattern" --arg uuid "$uuid" --arg name "$2" '
    select(length==1) | .[0] | select(type=="object") |
    if $name=="off" then .Enable=false else
    if (.URI//""|rtrimstr("/"))!="https://tel.4160.nodely.io" then del(.UserName,.Password) else . end |
    .Enable=true | .URI="https://tel.4160.nodely.io" | .Name=$name |
    if (.GUID|type=="string" and test($guid_pattern)) then . else .GUID=$uuid end end' "$lock/input" > "$lock/output"
if [[ -f $file ]]; then
    cmp -s "$file" "$lock/input" || { echo 'Telemetry configuration changed' >&2; exit 1; }
    if jq -e --slurpfile replacement "$lock/output" '.==$replacement[0]' "$file" >/dev/null; then exit 0; fi
fi
mv -f "$lock/output" "$file"
