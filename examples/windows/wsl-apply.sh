#!/bin/bash
# Called by the Windows task as the configured Linux identity.
set -euo pipefail
updater=$1 config=$2 logfile=$3
data=$(jq -er .data_dir "$config")
bin=$(jq -er .binary_dir "$config")
state=$(jq -er .state_dir "$config")

# A cold distro can retain yesterday's PID and port. Allow the node's normal
# startup to bind its listener. An interrupted update may need a stopped daemon.
ready() {
    local pid address port
    [[ -s $data/algod.pid && -s $data/algod.net ]] || return 1
    read -r pid < "$data/algod.pid" || [[ -n $pid ]] || return 1
    [[ $pid =~ ^[1-9][0-9]*$ && /proc/$pid/exe -ef "$bin/algod" ]] || return 1
    read -r address < "$data/algod.net" || [[ -n $address ]] || return 1
    port=${address##*:}
    [[ $port =~ ^[0-9]{1,5}$ ]] || return 1
    curl -q --noproxy '*' --proto '=http' -fsS --max-time 2 --output /dev/null "http://127.0.0.1:$port/health" 2>/dev/null
}
end=$((SECONDS+120))
while [[ ! -f $state/transaction.json ]] && (( SECONDS < end )) && ! ready; do sleep 2; done
exec /bin/bash "$updater" apply "$config" --log-file "$logfile"
