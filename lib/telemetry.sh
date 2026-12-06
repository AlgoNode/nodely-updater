# Algod reads per-instance logging.config before its OS account's global file.
telemetry_source() {
    local node_uid home_dir
    telemetry_file=$data/logging.config
    telemetry_scope=instance
    [[ ! -e $telemetry_file && ! -L $telemetry_file ]] || return 0
    node_uid=$(ps -p "$pid" -o uid= | tr -d ' ')
    if [[ $os == Linux ]]; then home_dir=$(getent passwd "$node_uid" | cut -d: -f6) || home_dir=''
    else home_dir=$(dscacheutil -q user -a uid "$node_uid" | awk '/^dir: / {sub(/^dir: /,""); print; exit}'); fi
    if [[ $home_dir != /* || ! -x $home_dir ]]; then telemetry_scope=unknown; return; fi
    telemetry_file=$home_dir/.algorand/logging.config
    telemetry_scope=account
    if [[ ! -e $telemetry_file && ! -L $telemetry_file ]]; then telemetry_scope=absent; fi
}
telemetry_status() {
    telemetry_source
    case $telemetry_scope in
        unknown) echo 'unknown (daemon account configuration inaccessible)'; return;;
        absent) echo 'unconfigured'; return;;
    esac
    if [[ ! -f $telemetry_file || -L $telemetry_file || ! -r $telemetry_file ]]; then echo 'unknown (unreadable configuration)'; return; fi
    local status
    status=$(jq -ser 'select(length==1) | .[0] | select(type=="object" and (.Enable|type)=="boolean") |
        if .Enable==false then "disabled" elif (.URI//""|rtrimstr("/"))!="https://tel.4160.nodely.io" then "enabled with another provider"
        elif .Name=="anon" then "Nodely enabled (anonymous name)" elif (.Name//""|startswith("@")) then "Nodely enabled (public name)"
        else "Nodely enabled (custom or default name)" end' "$telemetry_file" 2>/dev/null) || status='unknown (invalid configuration)'
    printf '%s · %s configuration\n' "$status" "$telemetry_scope"
}
enable_telemetry() {
    local uid live_uid id_at_start original_pid=$pid
    uid=$(owner_of "$data"); live_uid=$(ps -p "$pid" -o uid= | tr -d ' ')
    [[ $uid == "$live_uid" || $live_uid == 0 ]] || die 'daemon could lack access to a private per-instance telemetry file'
    id_at_start=$(directory_id "$data")
    layout
    [[ $pid == "$original_pid" && $(directory_id "$data") == "$id_at_start" ]] || die 'installation changed during setup'
    local writer=()
    if [[ $uid != "$EUID" ]]; then
        [[ $EUID == 0 ]] || die 'run telemetry setup as the data owner'
        if [[ $os == Linux ]]; then writer=(runuser -u "$(id -nu "$uid")" --)
        else writer=(sudo -n -u "#$uid" --); fi
    fi
    ${writer[@]+"${writer[@]}"} /bin/bash "$root/lib/write-telemetry.sh" "$data" "$telemetry_name" "$id_at_start"
    printf '📡  %s. Settings take effect at the selected daemon\047s next restart.\n' "$(telemetry_status)"
}
