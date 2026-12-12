# The chooser reads local public participation metadata. Selection does not
# authorize an upgrade; normal entry points independently validate the config.
# shellcheck source=lib/ledger.sh
source "$root/lib/ledger.sh"

node_lock_path() {
    local p=$1 path dir=''
    if [[ $os == Linux ]]; then
        while IFS= read -r -d '' path; do
            [[ $path == /*/algod.lock ]] || continue
            if [[ -n $dir && ! $dir -ef ${path%/*} ]]; then return 1; fi
            dir=${path%/*}
        done < <(readlink -z /proc/"$p"/fd/* || :)
        [[ -n $dir ]] || return 1
        printf '%s\n' "$dir"
        return
    else
        /usr/sbin/lsof -nP -a -p "$p" -Fn | awk '/^n\/.*\/algod\.lock$/ {print substr($0,2,length($0)-12); found++} END{if(found!=1)exit 1}'
        return
    fi
    return 1
}

node_config_files() {
    local dir f prior service
    for dir in /etc/nodely-updater "${XDG_CONFIG_HOME:-$HOME/.config}/nodely-updater" "$root" "$PWD" "$@"; do
        [[ -n $dir && -d $dir ]] || continue
        for f in "$dir"/*.json "$dir"/nodes/*.json "$dir"/*/node.json; do
            [[ -f $f ]] && printf '%s\0' "$f"
        done
    done
    if [[ $os == Linux && -d /run/systemd/system ]] && command -v busctl >/dev/null; then
        for f in /var/lib/nodely-updater-scheduler-*/config; do
            [[ -f $f && -r $f ]] && printf '%s\0' "$(cat "$f")"
        done
        service=/org/freedesktop/systemd1/unit/nodely_2dupdater_2eservice
        for prior in --system --user; do
            busctl "$prior" --json=short get-property org.freedesktop.systemd1 "$service" org.freedesktop.systemd1.Service ExecStart 2>/dev/null |
                jq -j '.. | arrays | select(.[2]=="apply" and (.[1]|type=="string") and (.[1]|endswith("/updater.sh"))) | .[3],"\u0000"' || :
        done
    elif [[ $os == Darwin ]]; then
        for f in /Library/LaunchDaemons/org.nodely.updater{,-*}.plist "$HOME/Library/LaunchAgents/org.nodely.updater.plist"; do
            [[ -f $f ]] || continue
            prior=$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:3' "$f" 2>/dev/null) && printf '%s\0' "$prior"
        done
    fi
    return 0
}

# Write one account per line and a flag for whether this node has an online
# matching registration. An unreadable or moving snapshot must not break ties.
node_accounts() (
    set -e
    local pid=$1 data=$2 endpoint host port net tokenfile src uid round acct attempt active match registration
    [[ -f $data/algod.pid && $(cat "$data/algod.pid") == "$pid" ]] || die 'PID mismatch'
    check_data_process "$pid"
    [[ -f $data/algod.net ]] || die 'no socket information'
    net=$(cat "$data/algod.net"); port=${net##*:}
    [[ $port =~ ^[1-9][0-9]{0,4}$ && $port -le 65535 ]] || die 'invalid port'
    if [[ $net == '[::1]:'* || $net == '[::]:'* ]]; then host='[::1]'; else host=127.0.0.1; fi
    verify_api_listener "$pid" "$port" "$host"
    endpoint="http://$host:$port"
    src=$data/algod.admin.token; tokenfile=$tmp/chooser-token
    [[ -f $src && ! -L $src ]] || die 'no per-instance admin token'
    uid=$(ps -p "$pid" -o uid= | tr -d ' ')
    if [[ $EUID == 0 && $uid != 0 ]]; then
        if [[ $os == Linux ]]; then runuser -u "$(id -nu "$uid")" -- head -c 1024 "$src" > "$tokenfile" || die 'token is unreadable'
        else sudo -n -u "#$uid" head -c 1024 "$src" > "$tokenfile" || die 'token is unreadable'; fi
    else head -c 1024 "$src" > "$tokenfile" || die 'token is unreadable'; fi
    for attempt in 1 2 3; do
        probe_round api
        api /v2/participation "$tmp/chooser-keys"
        participation_candidates "$tmp/chooser-keys" > "$tmp/chooser-candidates" || die 'invalid participation inventory'
        jq -r 'map(.address)|unique[]' "$tmp/chooser-keys" > "$tmp/chooser-addresses" || die 'invalid account list'
        : > "$tmp/chooser-summary"
        active=0
        while IFS= read -r acct; do
            api "/v2/accounts/$acct?exclude=all" "$tmp/chooser-account"
            registration=$(account_registration "$tmp/chooser-account" "$acct") || die 'invalid account registration'
            [[ $(jq -er .round "$tmp/chooser-account") == "$round" ]] || continue 2
            match=inactive
            case $(jq -er .status "$tmp/chooser-account") in
                Online)
                    [[ $registration != '[]' ]] || die 'missing online registration'
                    if registration_matches "$tmp/chooser-candidates" "$acct" "$registration"; then match=active; active=1; fi;;
                Offline|'Not Participating') ;;
                *) die 'unknown account status';;
            esac
            printf '%s %s\n' "$acct" "$match" >> "$tmp/chooser-summary"
        done < "$tmp/chooser-addresses"
        api /v2/status "$tmp/chooser-end"
        [[ $(jq -er '."last-round"' "$tmp/chooser-end") == "$round" ]] || continue
        if [[ -n $sync_problem && -s $tmp/chooser-addresses ]]; then active=unknown; fi
        printf '%s\n' "$active"
        cat "$tmp/chooser-summary"
        exit 0
    done
    die 'could not read consistent participation information'
)

select_node() {
    local p exe d file b i j idx count=0 profiles=0 choices=0 active_count=0 unknown=0 preferred=-1 answer choice match seen
    local pids=() dirs=() bins=() activity=() files=() rows=() selectable=() scan_dirs=()
    ps -A -o pid=,stat=,comm= > "$tmp/chooser-processes" || die 'cannot enumerate running nodes'
    awk '$2 !~ /^Z/ && $0 ~ /(^|[[:space:]\/])algod$/ {print $1}' "$tmp/chooser-processes" > "$tmp/chooser-pids"
    report_line '🔎' 'Local Algorand nodes' >&2
    while IFS= read -r p; do
        exe=$(process_path "$p" 2>/dev/null) || exe=''
        d=$(node_lock_path "$p" 2>/dev/null) || d=''
        pids[count]=$p; dirs[count]=$d; bins[count]=$exe
        if [[ -n $d ]]; then scan_dirs+=("$d" "${d%/*}"); fi
        if [[ -n $exe ]]; then scan_dirs+=("${exe%/*}"); fi
        if [[ -n $d && ${exe##*/} == algod ]] && (node_accounts "$p" "$d") > "$tmp/chooser.$p" 2>"$tmp/chooser-error"; then
            activity[count]=$(head -1 "$tmp/chooser.$p")
            printf '  RUNNING  PID %s  %q\n' "$p" "$d" >&2
            if [[ ${activity[count]} == unknown ]]; then echo '    Stale or catching up; accounts below are from the local round.' >&2; fi
            if [[ $(wc -l < "$tmp/chooser.$p") -gt 1 ]]; then tail -n +2 "$tmp/chooser.$p" | sed 's/^/    /' >&2
            else echo '    No local participation accounts' >&2; fi
        else
            activity[count]=unknown
            printf '  PID %s  %q  · accounts or process identity could not be verified\n' "$p" "$d" >&2
        fi
        case ${activity[count]} in 1) preferred=$count; active_count=$((active_count+1));; unknown) unknown=$((unknown+1));; esac
        count=$((count+1))
    done < "$tmp/chooser-pids"
    if ((count==1)); then preferred=0
    elif ((active_count!=1 || unknown!=0)); then preferred=-1; fi
    node_config_files ${scan_dirs[@]+"${scan_dirs[@]}"} > "$tmp/chooser-files"
    while IFS= read -r -d '' file; do
        [[ $file == /* && $file != *[[:cntrl:]]* && -f $file && -r $file && ! -L $file ]] || continue
        seen=false
        for ((i=0;i<profiles;i++)); do if [[ $file -ef ${files[i]} ]]; then seen=true; break; fi; done
        [[ $seen == false ]] || continue
        if ((EUID==0)); then (trusted_path "$file") 2>/dev/null || continue; fi
        [[ $(wc -c < "$file") -le 1048576 ]] || continue
        jq -se 'length==1 and (.[0]|type=="object" and (.data_dir|type=="string" and startswith("/")) and (.binary_dir|type=="string" and startswith("/")) and (.app_id|type=="number" and floor==. and .>0) and has("controller"))' "$file" >/dev/null 2>&1 || continue
        d=$(jq -r .data_dir "$file"); b=$(jq -r .binary_dir "$file")
        idx=-1
        for ((i=0;i<count;i++)); do
            if [[ -n ${dirs[i]} && $d -ef ${dirs[i]} && $b/algod -ef ${bins[i]} && -f $d/algod.pid && $(cat "$d/algod.pid") == "${pids[i]}" ]]; then idx=$i; break; fi
        done
        if ((idx>=0)); then
            for ((i=0;i<profiles;i++)); do
                if [[ ${rows[i]} == "$idx" ]] && cmp -s "$file" "${files[i]}"; then
                    printf '  · %q duplicates %q\n' "$file" "${files[i]}" >&2
                    continue 2
                fi
            done
        fi
        files[profiles]=$file; rows[profiles]=$idx
        if ((idx>=0 && (preferred<0 || idx==preferred))); then
            selectable[choices]=$profiles; choices=$((choices+1))
            printf '  [%d] PID %s  %q  (app %s)\n' "$choices" "${pids[idx]}" "$file" "$(jq -r '.app_id|tonumber' "$file")" >&2
        elif ((idx>=0)); then printf '  · PID %s  %q (another node has active keys)\n' "${pids[idx]}" "$file" >&2
        else printf '  —  No verified running match  %q  (%q)\n' "$file" "$d" >&2; fi
        profiles=$((profiles+1))
    done < "$tmp/chooser-files"
    for ((i=0;i<count;i++)); do
        match=false
        for ((j=0;j<profiles;j++)); do if [[ ${rows[j]} == "$i" ]]; then match=true; break; fi; done
        if [[ $match == false ]]; then printf '  PID %s has no matching NodeUp configuration.\n' "${pids[i]}" >&2; fi
    done
    if ((preferred>=0)); then
        ((choices>0)) || die 'the detected node needs a matching NodeUp deployment profile'
        if ((choices==1)); then
            choice=${selectable[0]}
            report_line '✅' "Selected PID ${pids[preferred]} · $(printf '%q' "${files[choice]}")" >&2
            printf '%s\n' "${files[choice]}"; return 0
        fi
    fi
    ((choices>0)) || die 'no selectable running node. Use configure to save a deployment profile under /etc/nodely-updater or ~/.config/nodely-updater.'
    printf 'Choose a configuration number (Enter to cancel): ' >&2
    IFS= read -r answer || die 'selection required; run interactively or supply the configuration explicitly'
    [[ $answer =~ ^[1-9][0-9]{0,6}$ ]] && ((answer<=choices)) || die 'selection cancelled or invalid'
    printf '%s\n' "${files[selectable[answer-1]]}"
}
