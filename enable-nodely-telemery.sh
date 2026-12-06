#!/bin/bash
set -eu
root=$(cd -P -- "$(dirname -- "$0")" && pwd)
if [[ $# != 1 && $# != 3 ]] || [[ $# == 3 && $2 != --public-name ]]; then
    echo 'Usage: enable-nodely-telemery.sh NODE.json [--public-name NAME]' >&2; exit 2
fi
case $(uname -s) in
    MINGW*|MSYS*|CYGWIN*)
        args=()
        if [[ $# == 3 ]]; then args=(-PublicName "$3"); fi
        exec powershell.exe -NoProfile -File "$(cygpath -w "$root/updater.ps1")" telemetry "$(cygpath -w "$1")" ${args[@]+"${args[@]}"};;
    *) exec "$root/updater.sh" telemetry "$@";;
esac
