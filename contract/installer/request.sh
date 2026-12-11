#!/bin/bash
# Produce unsigned goal files. Never read a digest from the web site.
set -euo pipefail
umask 077
here=$(cd "$(dirname "$0")" && pwd)
[[ ${2:-} =~ ^[A-Z2-7]{58}$ ]] || { echo 'supply the admin multisig as argument 2' >&2; exit 2; }
case $1 in
    create)
        [[ $# == 3 ]] || exit 2
        goal app create --creator "$2" --approval-prog "$here/approval.teal" --clear-prog "$here/clear.teal" \
            --global-ints 0 --global-byteslices 0 --local-ints 0 --local-byteslices 0 --out "$3";;
    approve)
        [[ $# == 6 && $3 =~ ^[1-9][0-9]*$ && $4 =~ ^[a-f0-9]{64}$ && $5 =~ ^[a-f0-9]{64}$ ]] || exit 2
        goal app call --from "$2" --app-id "$3" --app-arg "str:$4" --app-arg "str:$5" \
            --box str:install.sh --box str:install.ps1 --out "$6";;
    *) echo "usage: $0 create MULTISIG FILE | approve MULTISIG APP_ID SH_SHA256 PS_SHA256 FILE" >&2; exit 2;;
esac
