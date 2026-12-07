#!/bin/bash
set -eu
if [[ $# -gt 1 || ${1:-} == -* ]]; then echo 'Usage: dry-upgrade.sh [node.json]' >&2; exit 2; fi
root=$(cd -P -- "$(dirname -- "$0")" && pwd)
case $(uname -s) in
    MINGW*|MSYS*|CYGWIN*)
        if [[ $# == 1 ]]; then set -- "$(cygpath -w "$1")"; fi
        exec powershell.exe -NoProfile -File "$(cygpath -w "$root/updater.ps1")" preview "$@";;
    *) exec "$root/updater.sh" preview "$@";;
esac
