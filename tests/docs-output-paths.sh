#!/bin/bash
# Every documented Linux and macOS --out path must pass the trusted-path check of a root run (B113).
# shellcheck disable=SC2317,SC2329
set -euo pipefail
root=$(cd -P -- "$(dirname -- "$0")/.." && pwd)
source "$root/updater.sh"
os=$(uname -s)
die() { echo "$*" >&2; exit 1; }
config_dir=''
for installer in "$root"/install-{linux,macos}.sh; do
    dir=$(sed -n 's/^config_dir=//p' "$installer")
    [[ -z $config_dir || $dir == "$config_dir" ]] || die "installers disagree on the profile folder: $dir"
    config_dir=$dir
    # shellcheck disable=SC2016
    grep -Fq 'install -d -m 700 "$config_dir"' "$installer" || die "$installer no longer creates $config_dir for its owner only"
done
mapfile -t paths < <(grep -ohE -- '--out /[^ `"]+' "$root"/README.md "$root"/docs/*.md | cut -d' ' -f2 | sort -u)
(( ${#paths[@]} )) || die 'no documented --out path'
for path in "${paths[@]}"; do
    dir=${path%/*}
    # The installer creates the profile folder for the job's account only; its parents are system folders.
    if [[ $dir == "$config_dir" ]]; then dir=${dir%/*}; fi
    (trusted_path "$dir") || die "documented output path refused for a root run: $path"
done
echo "PASS documented --out paths pass the root trusted-path check: ${paths[*]}"
