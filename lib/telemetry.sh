# The updater events token is public, like algod's telemetry credentials: it ships in these scripts and the
# telemetry proxy accepts it only on the updater intake.
updater_events_token=9e37afec7795d86bb516d3aa8e815a27113a0c293d74c733ad35f4974f51fa55
testnet_genesis_hash='SGO1GKSzyE7IEPItTxCByw9x8FmnrCDexi9/cOUJOiI='
# The intake path for this installation's network: mainnet and testnet report, other networks never do.
updater_events_network() {
    if [[ $genesis == "$(jq -r .mainnet_recovery.genesis_hash "$policy")" ]]; then echo mainnet-v1.0
    elif [[ $genesis == "$testnet_genesis_hash" ]]; then echo testnet-v1.0
    fi
}
telemetry_guid_pattern='\A(?!00000000-0000-0000-0000-000000000000\z)[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\z'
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
    status=$(jq -ser --arg guid_pattern "$telemetry_guid_pattern" 'select(length==1) | .[0] | select(type=="object" and (.Enable|type)=="boolean") |
        if .Enable==false then "disabled" elif (.URI//""|rtrimstr("/"))!="https://tel.4160.nodely.io" then "enabled with another provider"
        elif (.GUID|type!="string" or (test($guid_pattern)|not)) then "Nodely configured with invalid GUID (enable telemetry to repair)"
        elif .Name=="anon" then "Nodely enabled (anonymous name)" elif (.Name//""|startswith("@")) then "Nodely enabled (public name)"
        else "Nodely enabled (custom or default name)" end' "$telemetry_file" 2>/dev/null) || status='unknown (invalid configuration)'
    printf '%s · %s configuration\n' "$status" "$telemetry_scope"
}
# The settings algod runs with, normalized (a trailing slash on the URI makes no difference), or nothing when Nodely
# telemetry is not on. Equal before and after enable_telemetry: the node already runs with them, no restart needed.
telemetry_settings() {
    [[ $(telemetry_status) == 'Nodely enabled ('* ]] || return 0
    telemetry_source
    jq -c '{Enable, URI: (.URI // "" | rtrimstr("/")), Name, GUID}' "$telemetry_file" 2>/dev/null || :
}
enable_telemetry() {
    local uid live_uid id_at_start original_pid=$pid before after
    uid=$(owner_of "$data"); live_uid=$(ps -p "$pid" -o uid= | tr -d ' ')
    [[ $uid == "$live_uid" || $live_uid == 0 ]] || die 'daemon could lack access to a private per-instance telemetry file'
    id_at_start=$(directory_id "$data")
    layout
    [[ $pid == "$original_pid" && $(directory_id "$data") == "$id_at_start" ]] || die 'installation changed during setup'
    local writer=() inherited=""
    telemetry_source
    if [[ $telemetry_scope == account ]]; then inherited=$telemetry_file; fi
    if [[ $uid != "$EUID" ]]; then
        [[ $EUID == 0 ]] || die 'run telemetry setup as the data owner'
        if [[ $os == Linux ]]; then writer=(runuser -u "$(id -nu "$uid")" --)
        else writer=(sudo -n -u "#$uid" --); fi
    fi
    before=$(telemetry_settings)
    ${writer[@]+"${writer[@]}"} /bin/bash "$root/lib/write-telemetry.sh" "$data" "$telemetry_name" "$id_at_start" "$inherited"
    after=$(telemetry_settings)
    if [[ -n $before && $before == "$after" ]]; then
        report_line '📡' "$(telemetry_status). Nodely telemetry is already on: no restart needed."
    else
        report_line '📡' "$(telemetry_status). Settings take effect at the selected daemon's next restart."
    fi
}

# git archive expands lib/BUILD. A checkout can resolve the same identity locally.
read_updater_build() {
    local build
    report_git_hash=''; report_tag=''
    build=$(cat "$root/lib/BUILD" 2>/dev/null) || return 1
    if [[ $build == '$Format:'* && -e $root/.git ]]; then
        build=$(git -C "$root" log -1 '--format=%H %(describe:tags,match=v[0-9]*)' HEAD 2>/dev/null) || return 1
    fi
    if [[ $build =~ ^([0-9a-f]{40}|[0-9a-f]{64})[[:blank:]]*([[:alnum:]][[:alnum:].+_-]{0,95})?$ ]]; then
        report_git_hash=${BASH_REMATCH[1]}; report_tag=${BASH_REMATCH[2]:-untagged}
        return 0
    fi
    return 1
}

# The installed daemon is a binary-only build recorded by recover().
installed_binary_only() {
    local receipt=$state/installed-release.json
    [[ -n ${bin:-} && -f $receipt && ! -L $receipt && -r $receipt ]] && jq -e --arg t "$(hash_file "$bin/algod")" '.target==$t and .binary_only==true' "$receipt" >/dev/null 2>&1
}
# Record only bounded codes. Never copy shell errors, URLs or response bodies
# to a durable record. The caller has already locked this private state.
write_poll_status() (
    local outcome=$1 phase=$poll_phase target=${poll_target:-} reason='' file journal_phase upgrades
    if [[ -f $state/transaction.json ]]; then
        journal_phase=$(jq -r '.phase' "$state/transaction.json" 2>/dev/null) || journal_phase=''
        case $journal_phase in
            starting|rollback-starting) phase=restart;;
            stopping|rollback-stopping|swapping|rollback-swapping|package) phase=apply;;
        esac
        if [[ -z $target ]]; then target=$(jq -r '.target // ""' "$state/transaction.json" 2>/dev/null) || target=''; fi
    fi
    hex64 "$target" || target=''
    [[ $outcome != failed ]] || reason=$phase
    file=$(mktemp "$state/.poll.XXXXXXXX") || return 1
    trap 'rm -f -- "$file"' EXIT
    # Pending contract upgrades read by this poll's first decision: kind, approval program hash and ready time.
    upgrades='[]'
    if [[ -s ${tmp:-}/poll-upgrades ]]; then
        upgrades=$(jq -csR 'split("\n") | map(select(length>0) | split("\t") |
            {kind:.[0], program:.[1]} + (if .[2]=="never" then {} else {ready:(.[2]|tonumber)} end))' "$tmp/poll-upgrades") || upgrades='[]'
    fi
    # The booking kind and release flags of the first decision, and whether the running build is binary-only.
    local binary=false
    if installed_binary_only; then binary=true; fi
    jq -cn --argjson time "$poll_time" --arg phase "$phase" --arg outcome "$outcome" \
        --arg reason "$reason" --arg target "$target" --argjson upgrades "$upgrades" \
        --arg booking "${poll_booking:-}" --argjson flags "${poll_flags:-0}" --argjson binary "$binary" '{time:$time,outcome:$outcome,phase:$phase}
        + (if $reason!="" then {reason:$reason} else {} end)
        + (if $target!="" then {target:$target} else {} end)
        + (if $booking!="" then {booking:$booking,flags:$flags} else {} end) + {running_binary_only:$binary}
        + (if $upgrades!=[] then {pending_upgrades:$upgrades} else {} end)' > "$file" && mv -f "$file" "$state/last-poll.json" || return 1
)
finish_poll() {
    local rc=$1 reason
    if ((rc==0)); then write_poll_status succeeded; return; fi
    write_poll_status failed || return 1
    if [[ -n ${report_git_hash:-} && -n ${report_settings:-} ]]; then
        reason=$(jq -er .reason "$state/last-poll.json") || return 1
        report_target=$(jq -r '.target // ""' "$state/last-poll.json") || return 1
        post_upgrade_event Failed "$reason"
    fi
}

# Read the selected daemon's public version endpoint even when the poll has not
# reached authorization yet. Missing or stopped components have no version field.
event_algod_version() (
    local live listener port exe
    live=$(cat "$data/algod.pid") && [[ $live =~ ^[1-9][0-9]*$ ]] || return 1
    exe=$(process_path "$live") && [[ "$bin/algod" -ef "$exe" ]] || return 1
    listener=$(cat "$data/algod.net") || return 1
    port=${listener##*:}
    [[ $port =~ ^[1-9][0-9]{0,4}$ && $port -le 65535 ]] || return 1
    verify_api_listener "$live" "$port" "$host"
    curl -q --silent --fail --noproxy '*' --proto '=http' --max-time 2 --max-filesize 16384 \
        "http://$host:$port/versions" | jq -er --arg g "$genesis" 'select(.genesis_hash_b64==$g)
        | .build | [.major,.minor,.build_number] | select(all(.[]; type=="number" and .>=0 and floor==.)) | join(".")'
)

event_environment() {
    local system=linux subsystem=native kind=$adapter algod_ver kit_ver='' func_ver=''
    if [[ $os == Darwin ]]; then system=macos
    elif [[ -n ${WSL_INTEROP:-} || -n ${WSL_DISTRO_NAME:-} || $(uname -r) == *[Mm]icrosoft* ]]; then subsystem=wsl; fi
    algod_ver=$(event_algod_version) || algod_ver=''
    if [[ $controller == nodekit ]]; then
        kind=nodekit
        # The published Go executable embeds its linker setting. Reading it avoids
        # starting NodeKit, whose --version path also checks the network.
        kit_ver=$(LC_ALL=C grep -aoE -- '-X main\.version=v?[0-9][0-9A-Za-z.+-]{0,63}' "$nodekit" | sed -n '1s/.*=//p') || kit_ver=''
    elif [[ $adapter == func ]]; then
        if [[ $os == Darwin ]]; then
            # The macOS single-file .NET bundle contains the application's deps.json.
            func_ver=$(LC_ALL=C grep -aoE '"FUNC/[0-9][0-9A-Za-z.+-]{0,63}"' /opt/func/FUNC | sed -n '1s@^"FUNC/\(.*\)"$@\1@p') || func_ver=''
        elif command -v dpkg-query >/dev/null; then
            func_ver=$(dpkg-query -W '-f=${db:Status-Status} ${Version}' func) || func_ver=''
            if [[ $func_ver == installed\ * ]]; then func_ver=${func_ver#installed }; else func_ver=''; fi
        fi
    elif [[ $adapter == brew ]]; then kind=homebrew
    elif [[ $adapter == archive && -x $bin/update.sh ]]; then kind=update-script; fi
    jq -cn --arg os "$system" --arg arch "$arch" --arg sub "$subsystem" --arg kind "$kind" \
        --arg algod "$algod_ver" --arg kit "$kit_ver" --arg func "$func_ver" '
        {os:$os,arch:$arch,subsystem:$sub,install_type:$kind} +
        ({algod_version:$algod,nodekit_version:$kit,func_version:$func}
         | with_entries(select(.value | length<=64 and test("^v?[0-9]+([.][0-9]+){2,3}([+-][A-Za-z0-9.-]+)*\\z"))))'
}

# Effective Nodely telemetry on a mainnet or testnet node opts it into reporting.
# Return a delivery result only to the caller's best-effort bookkeeping.
post_upgrade_event() (
    set +x
    local phase=$1 code=${2:-} secret=$updater_events_token body network
    network=$(updater_events_network)
    [[ -n $network ]] || return 1
    [[ -f $report_settings && ! -L $report_settings ]] || return 1
    # A new per-instance override takes precedence over an account-wide setting.
    if [[ -e $data/logging.config && $report_settings != "$data/logging.config" ]]; then return 1; fi
    hex64 "$secret" || return 1
    local digest=''
    if [[ $phase == Failed && -z ${report_target:-} ]]; then
        case $code in layout|authorization|recovery|preparation|restart|apply) ;; *) return 1;; esac
    elif [[ $phase != Heartbeat && $phase != Installed ]]; then hex64 "$report_target" || return 1; digest=$report_target; fi
    [[ -n ${report_git_hash:-} && -n ${report_tag:-} ]] || return 1
    body=$(jq -cse --arg guid_pattern "$telemetry_guid_pattern" --arg tag "$report_tag" --arg hash "$report_git_hash" --arg p "$phase" --arg t "$digest" --arg c "$code" '
        select(length==1) | .[0] | select(.Enable==true and (.URI|rtrimstr("/"))=="https://tel.4160.nodely.io")
        | .GUID | select(type=="string" and test($guid_pattern))
        | {uuid:.,phase:$p,tag:$tag,git_hash:$hash}
          + (if $t=="" then {} else {target:$t} end)
          + (if $c=="" then {} else {code:$c} end)' "$report_settings") || return 1
    local environment
    environment=$(event_environment) || return 1
    body=$(jq -c --argjson environment "$environment" '. + $environment' <<< "$body") || return 1
    printf 'Authorization: Bearer %s\n' "$secret" | curl -q --silent --fail --noproxy '*' --proto '=https' --max-time 2 \
        --header @- --header 'Content-Type: application/json' --data "$body" --output /dev/null \
        --write-out '%{http_code}' "https://tel.4160.nodely.io/v1/$network/upgrader" | grep -qx 202
) 2>/dev/null

# Called under the same per-installation lock as apply. Only a 202 starts a new day.
report_due_heartbeat() {
    local report_settings=$1 marker=$state/last-reported-heartbeat now last='' receipt
    now=$(date +%s) || return 1
    if [[ -f $marker && ! -L $marker && $(wc -c < "$marker") -le 16 ]]; then last=$(cat "$marker") || return 1; fi
    if [[ $last =~ ^[1-9][0-9]{0,11}$ ]] && ((last<=now && now-last<86400)); then return 0; fi
    post_upgrade_event Heartbeat || return 1
    receipt=$(mktemp "$state/.heartbeat.XXXXXXXX") || return 1
    if date +%s > "$receipt" && mv -f "$receipt" "$marker"; then return 0; fi
    rm -f "$receipt"; return 1
}

begin_upgrade_reporting() {
    [[ $action == apply && -n $(updater_events_network) ]] || return 0
    [[ -n ${report_git_hash:-} ]] || return 0
    telemetry_source
    [[ $telemetry_scope == account || $telemetry_scope == instance ]] || return 0
    report_settings=$telemetry_file
    report_target=$target
    if [[ ! -f $state/last-reported-intent || $(cat "$state/last-reported-intent") != "$binding" ]]; then
        if post_upgrade_event Intent; then
            (umask 077; printf '%s\n' "$binding" > "$tmp/reported" && mv -f "$tmp/reported" "$state/last-reported-intent") || :
        fi
    fi
}

# A later poll's recovery that finishes an upgrade reports Succeeded for the
# journal's target. Restoring the old build or a rollback reports nothing.
# The account-wide telemetry file belongs to the running daemon's user.
report_recovered_upgrade() (
    local target=$1 live report_settings report_target
    [[ $action == apply && -n $(updater_events_network) && -n ${report_git_hash:-} ]] || return 0
    hex64 "$target" || return 0
    [[ $(hash_file "$bin/algod") == "$target" ]] || return 0
    live=$(cat "$data/algod.pid" 2>/dev/null || :)
    [[ $live =~ ^[1-9][0-9]*$ ]] || return 1
    pid=$live telemetry_source
    [[ $telemetry_scope == account || $telemetry_scope == instance ]] || return 0
    report_settings=$telemetry_file report_target=$target
    post_upgrade_event Succeeded
)

# Send one updater event per newly seen pending contract upgrade decision. The
# marker keeps only the decisions still pending, so each is reported once.
report_upgrade_events() {
    [[ $action == apply && -n $(updater_events_network) && -n ${report_git_hash:-} && -f $tmp/upgrades ]] || return 0
    telemetry_source
    [[ $telemetry_scope == account || $telemetry_scope == instance ]] || return 0
    local report_settings=$telemetry_file report_target marker=$state/last-reported-upgrades kind program ready line receipt
    : > "$tmp/reported-upgrades"
    while IFS=$'\t' read -r kind program ready; do
        line="$kind $program $ready"
        if [[ -f $marker && ! -L $marker ]] && grep -Fxq -- "$line" "$marker"; then
            printf '%s\n' "$line" >> "$tmp/reported-upgrades"; continue
        fi
        report_target=$program
        if post_upgrade_event UpgradePending "$kind"; then printf '%s\n' "$line" >> "$tmp/reported-upgrades"; fi
    done < "$tmp/upgrades"
    receipt=$(mktemp "$state/.upgrades.XXXXXXXX") || return 1
    if cp "$tmp/reported-upgrades" "$receipt" && mv -f "$receipt" "$marker"; then return 0; fi
    rm -f "$receipt"; return 1
}
