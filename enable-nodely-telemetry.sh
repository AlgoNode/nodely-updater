#!/bin/bash
set -eu
root=$(cd -P -- "$(dirname -- "$0")" && pwd)
args=()
if [[ $# -gt 0 && $1 != -* ]]; then args+=("$1"); shift; fi
if [[ $# != 0 && ( $# != 2 || $1 != --public-name ) ]]; then
    echo 'Usage: enable-nodely-telemetry.sh [node.json] [--public-name NAME]' >&2; exit 2
fi
case $(uname -s) in
    MINGW*|MSYS*|CYGWIN*)
        if [[ -n ${args[0]:-} ]]; then args[0]=$(cygpath -w "${args[0]}"); fi
        if [[ $# == 2 ]]; then args+=(-PublicName "$2"); fi
        exec powershell.exe -NoProfile -File "$(cygpath -w "$root/updater.ps1")" telemetry ${args[@]+"${args[@]}"};;
    *) exec "$root/updater.sh" telemetry ${args[@]+"${args[@]}"} "$@";;
esac
