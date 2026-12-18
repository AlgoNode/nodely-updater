# shellcheck source=lib/booking.sh
source "$root/lib/booking.sh"
# Local algod reads and gate program policy. Sourced by updater.sh.
api() {
    local route=$1 out=$2 status token
    token=$(cat "$tokenfile"); [[ $token =~ ^[A-Za-z0-9._-]+$ ]] || die "invalid local API token"
    status=$(printf 'X-Algo-API-Token: %s\n' "$token" | curl -q --silent --show-error --noproxy '*' \
        --proto '=http' --max-time 12 --max-filesize 8388608 --header @- -o "$out" -w '%{http_code}' "$endpoint$route")
    check_api_response "$status" "$route" "$out" "${3:-}"
    # Algod 5.1.1 serializes an empty participation inventory as JSON null.
    if [[ $route == /v2/participation ]] && jq -se 'length==1 and .[0]==null' "$out" >/dev/null; then
        printf '[]\n' > "$out"
    fi
}
public_api() {
    local route=$1 out=$2 status
    status=$(curl -q --silent --show-error --proto '=https' --max-time 12 --max-filesize 8388608 -o "$out" -w '%{http_code}' -- "$recovery_endpoint$route") || die "public recovery endpoint unavailable"
    check_api_response "$status" "$route" "$out" "${3:-}"
}
check_api_response() {
    local status=$1 route=$2 out=$3
    if [[ $status == 404 && ${4:-} == optional ]] && jq -e '.message=="account application info not found"' "$out" >/dev/null; then echo '{}' > "$out"
    elif [[ $status == 404 && ${4:-} == box ]] && jq -e '.message=="box not found"' "$out" >/dev/null; then echo '{}' > "$out"
    elif [[ $status != 200 ]]; then die "algod returned HTTP $status for $route"; fi
}
read_build() {
    api /versions "$tmp/ver"
    jq -e --arg g "$genesis" '.genesis_hash_b64==$g and (.build|[.major,.minor,.build_number]|all(.[];type=="number" and .>=0 and floor==.))' "$tmp/ver" >/dev/null || die "unexpected network/build"
    version=$(jq -r '.build|[.major,.minor,.build_number]|join(".")' "$tmp/ver")
    channel=$(jq -er '.build.channel' "$tmp/ver")
}
# A valid but stale status can select recovery. Transport, identity and malformed data errors stop the poll.
read_round_status() {
    local reader=$1
    sync_problem=''
    "$reader" /v2/status "$tmp/status"
    round=$(jq -er 'def uint: type=="number" and .>=0 and floor==.;
      select((."last-round"|uint) and (."catchup-time"|uint) and (."time-since-last-round"|uint)
        and ((.catchpoint//"")|type=="string") and ((."stopped-at-unsupported-round"//false)|type=="boolean")) | ."last-round"' "$tmp/status") || die "invalid algod status"
    if ! jq -e '."last-round">0 and (.catchpoint//"")=="" and ."catchup-time"==0 and ."time-since-last-round"<120000000000 and (."stopped-at-unsupported-round"!=true)' "$tmp/status" >/dev/null; then
        sync_problem="node stalled or catching up"; return 0
    fi
}
check_round_header() {
    local reader=$1 ts now
    "$reader" "/v2/blocks/$round?format=json&header-only=true" "$tmp/block"
    ts=$(jq -er --argjson r "$round" '.block|select(.rnd==$r)|.ts|select(type=="number" and floor==. and .>=0)' "$tmp/block") || die "invalid block header"
    ledger_time=$ts
    now=$(date +%s)
    ((ts <= now+30)) || die "block timestamp is in the future"
    if ((ts < now-120)); then sync_problem="stale ledger"; fi
}
probe_round() {
    read_round_status "$1"
    if [[ -z $sync_problem ]]; then check_round_header "$1"; fi
}
read_synced_round() {
    probe_round api
    [[ -z $sync_problem ]] || die "$sync_problem"
}
participation_candidates() {
    jq -se --argjson r "$round" '
      def uint: type=="number" and .>=0 and floor==.;
      select(length==1) | .[0] |
      if type!="array" or any(.[]; (.address|test("^[A-Z2-7]{58}\\z")|not) or
        ([.key."vote-first-valid",.key."vote-last-valid", (."effective-first-valid"//0),(."effective-last-valid"//0)] | all(.[];uint)|not))
      then error("invalid participation response") else
        map(select(.key."vote-first-valid"<=$r and .key."vote-last-valid">=$r
          and (."effective-first-valid"//0)<=$r and (."effective-last-valid"//$r)>=$r)) |
        group_by(.address) | map({key:.[0].address, value:map(.key | [."vote-participation-key",."selection-participation-key"])}) |
        from_entries end' "$1"
}
account_registration() {
    jq -ce --arg addr "$2" '
          def uint: type=="number" and .>=0 and floor==.;
          def pubkey: type=="string" and test("^[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=\\z") and .!=("A"*43+"=");
          select(.address==$addr and (.round|uint)) |
          .participation | if .==null then [] else
            [."vote-participation-key",."selection-participation-key",."vote-first-valid",."vote-last-valid"] |
            select((.[0:2]|all(.[];pubkey)) and (.[2:]|all(.[];uint))) end' "$1"
}
registration_matches() {
    jq -e --arg a "$2" --argjson r "$round" --argjson reg "$3" \
        '($reg|length)==4 and $reg[2]<=$r and $r<=$reg[3] and any(.[$a][]?; .==$reg[0:2])' "$1" >/dev/null
}
# Interface numbers of the upgradable gate and registry that this client knows how to read.
known_gate_formats=' 2 3 4 5 '
known_registry_formats=' 1 '
# UTC date of a Unix time through jq, the same on every date implementation. A time
# after year 9999 cannot be shown as a date; both clients print it as a number.
utc_time() {
    if (($1 > 253402300799)); then printf 'unix time %s\n' "$1"
    else jq -nr --argjson t "$1" '$t|strftime("%Y-%m-%d %H:%M:%S UTC")'; fi
}
# One unsigned integer global of an application response, or failure when it is missing or of another type.
global_uint() {
    jq -er --arg k "$2" '[.params."global-state"[]? | select(.key==$k)] | select(length==1) | .[0].value |
        select(.type==2) | .uint | select(type=="number" and .>=0 and .<=9007199254740991 and floor==.)' "$1"
}
# Classify the gate's programs. A legacy pinned approval program keeps its fixed
# behaviour and pinned clear program. Every other program, the current pin
# included, can be replaced through the gate's own upgrade process, so it is
# followed by the interface number it reports in "format". The trust anchor for
# such a gate is the application ID and creator in the node's profile, checked
# here first, not the program bytes. An unknown or missing format stops the run
# before any other gate state is parsed.
gate_program() {
    local encoded code clear kind
    jq -e --argjson a "$app" --arg cr "$creator" '.id==$a and .params.creator==$cr' "$tmp/app" >/dev/null || die "unexpected application"
    encoded=$(jq -er '.params."approval-program"' "$tmp/app") || die "unrecognized contract"
    printf '%s' "$encoded" | openssl base64 -d -A > "$tmp/program"
    code=$(hash_file "$tmp/program")
    encoded=$(jq -er '.params."clear-state-program"' "$tmp/app") || die "unrecognized contract"
    printf '%s' "$encoded" | openssl base64 -d -A > "$tmp/program"
    clear=$(hash_file "$tmp/program")
    count_calendar=false; proposals=false; gate_format=''
    kind=$(jq -r --arg d "$code" 'if ."v0.5.2-approval-program"==$d or ."fixed-reserve-calendar-approval-program"==$d then "calendar"
        elif ."v0.5.0-approval-program"==$d or ."v0.5.1-approval-program"==$d then "legacy" else "format" end' "$root/lib/contract-pins.json")
    if [[ $kind == format ]]; then
        gate_format=$(global_uint "$tmp/app" Zm9ybWF0) || die "unrecognized contract"
        [[ $known_gate_formats == *" $gate_format "* ]] || die "unrecognized contract"
        count_calendar=true; proposals=true
    else
        [[ $clear == "$(jq -er '."clear-state-program"' "$root/lib/contract-pins.json")" ]] || die "unrecognized contract"
        if [[ $kind == calendar ]]; then count_calendar=true; fi
    fi
    printf '%s %s\n' "$code" "${gate_format:-legacy}" > "$tmp/gate-program"
}
# A gate on the format path is bound to its registry. Refuse a registry that names
# another gate or reports an unknown interface number. The registry's program and
# format join the gate's in gate-program, so a registry upgrade also ends a pass.
gate_registry() {
    local reader=$1 id encoded code format
    id=$(global_uint "$tmp/app" ZGVsZWdhdGlvbg==) || die 'invalid delegation registry'
    ((id>0)) || die 'invalid delegation registry'
    "$reader" "/v2/applications/$id" "$tmp/gate-registry"
    jq -e --argjson r "$id" '.id==$r' "$tmp/gate-registry" >/dev/null || die 'unexpected delegation registry'
    [[ $(global_uint "$tmp/gate-registry" Z2F0ZQ== || :) == "$app" ]] || die 'delegation registry is bound to another gate'
    format=$(global_uint "$tmp/gate-registry" Zm9ybWF0) || die 'unrecognized delegation registry program'
    [[ $known_registry_formats == *" $format "* ]] || die 'unrecognized delegation registry program'
    registry_done=$(global_uint "$tmp/gate-registry" ZG9uZQ==) || die 'invalid delegation registry'
    encoded=$(jq -er '.params."approval-program"' "$tmp/gate-registry") || die 'unrecognized delegation registry program'
    printf '%s' "$encoded" | openssl base64 -d -A > "$tmp/program"
    code=$(hash_file "$tmp/program")
    printf '%s %s %s\n' "$(cat "$tmp/gate-program")" "$code" "$format" > "$tmp/gate-program.new"
    mv -f "$tmp/gate-program.new" "$tmp/gate-program"
}
# Write the pending upgrade decisions as kind, approval program hash and ready
# time. A decision is pending while upgrades are not given up, it was approved
# in the current epoch (keys and upgrade wait) and its 30-day execution window has not lapsed.
# The registry decision ends when the registry records its ready time as done.
read_upgrades() {
    local renounced epoch slot kind key value ready
    # Written whole or not at all: a failed read leaves no partial list.
    rm -f "$tmp/upgrades"
    : > "$tmp/upgrades.new"
    if [[ -z $gate_format ]]; then mv -f "$tmp/upgrades.new" "$tmp/upgrades"; return 0; fi
    renounced=$(global_uint "$tmp/app" cmVub3VuY2Vk) || die 'invalid upgrade state'
    epoch=$(global_uint "$tmp/app" ZXBvY2g=) || die 'invalid upgrade state'
    if ((renounced!=0)); then mv -f "$tmp/upgrades.new" "$tmp/upgrades"; return 0; fi
    for slot in 0 1 2; do
        case $slot in 0) kind=gate key=dXBnMA==;; 1) kind=registry key=dXBnMQ==;; *) kind=renounce key=dXBnMg==;; esac
        value=$(jq -er --arg k "$key" '[.params."global-state"[]? | select(.key==$k)] |
            if length==0 then "" elif length==1 and .[0].value.type==1 and (.[0].value.bytes|type)=="string" then .[0].value.bytes
            else error("invalid") end' "$tmp/app") || die 'invalid pending upgrade'
        [[ -n $value ]] || continue
        value=$(hex_b64 "$value")
        [[ ${#value} == 232 ]] || die 'invalid pending upgrade'
        [[ ${value:216:16} == "$(word_hex "$epoch")" ]] || continue
        if [[ ${value:200:2} == 00 ]]; then
            ready=$((16#${value:200:16}))
            ((ledger_time <= ready+2592000)) || continue
            if [[ $kind == registry && $registry_done == "$ready" ]]; then continue; fi
        else ready=never; fi
        printf '%s\t%s\t%s\n' "$kind" "${value:0:64}" "$ready" >> "$tmp/upgrades.new"
    done
    mv -f "$tmp/upgrades.new" "$tmp/upgrades"
}
# Format the pending decisions for check, status and preview output.
upgrade_lines() {
    local kind program ready when
    while IFS=$'\t' read -r kind program ready; do
        if [[ $ready == never ]]; then when=never; else when=$(utc_time "$ready") || when="unix time $ready"; fi
        case $kind in
            gate) printf 'gate upgrade pending: program %s ready %s\n' "$program" "$when";;
            registry) printf 'registry upgrade pending: program %s ready %s\n' "$program" "$when";;
            renounce) printf 'upgrades will be given up at %s\n' "$when";;
        esac
    done < "$tmp/upgrades"
}
# The early record of the running build when its receipt says it is binary-only, read inside the round bracket:
# same-version replacement (install.sh) decides from this copy, never from a later read at another round.
running_early() {
    local receipt=${state:-}/installed-release.json running
    : > "$tmp/running-early"
    [[ -n ${gate_format:-} && -n ${state:-} && -f $receipt && ! -L $receipt ]] || return 0
    # No jq -e: an empty selection must not fail the substitution, which Bash 3.2's inherited ERR trap would log.
    running=$(jq -r 'select(.binary_only==true) | .target | select(type=="string" and test("^[0-9a-f]{64}\\z"))' "$receipt" 2>/dev/null || :)
    [[ $running =~ ^[0-9a-f]{64}$ ]] || return 0
    box_read "$1" "$app" "65$running" "$tmp/running-early" || return 2
}
# Read the effective gates from one source, bracketed by status reads at the same round.
read_gates() {
    local ledger_reader=$1 acct registration last cycle registry_done=''
    stable_snapshot=false
    "$ledger_reader" "/v2/applications/$app" "$tmp/app"
    gate_program
    if [[ -n $gate_format ]]; then gate_registry "$ledger_reader"; fi
    participation_candidates "$tmp/keys" > "$tmp/candidates"
    jq -r 'keys[]' "$tmp/candidates" > "$tmp/accounts"
    # Fetch all responses inside the round bracket before processing them.
    while IFS= read -r acct; do
        "$ledger_reader" "/v2/accounts/$acct?exclude=all" "$tmp/account-$acct"
    done < "$tmp/accounts"
    "$ledger_reader" /v2/status "$tmp/end"
    read_upgrades
    last=$(jq -er '."last-round"' "$tmp/end")
    [[ $last == "$round" ]] || return 0
    cycle=$(jq -er '[.params."global-state"[] | select(.key=="Y3ljbGU=")] |
      select(length==1) | .[0].value | select(.type==2) | .uint |
      select(type=="number" and .>=0 and .<=9007199254740991 and floor==.)' "$tmp/app") || die "invalid governance cycle"
    printf '%s\n' "$cycle" > "$tmp/cycle"
    : > "$tmp/enrolled"
    local delegation
    delegation=$(jq -er '[.params."global-state"[]|select(.key=="ZGVsZWdhdGlvbg==" and .value.type==2)] |
        select(length==1)|.[0].value.uint|select(.>0 and floor==. and .<=9007199254740991)' "$tmp/app") || die 'invalid delegation registry'
    : > "$tmp/pending"; : > "$tmp/members"; : > "$tmp/level"; : > "$tmp/held"; : > "$tmp/level-until"
    : > "$tmp/registrations"
    while IFS= read -r acct; do
        registration=$(account_registration "$tmp/account-$acct" "$acct") || die "invalid ledger participation"
        [[ $(jq -er .round "$tmp/account-$acct") == "$round" ]] || return 0
        printf '%s\t%s\n' "$acct" "$registration" >> "$tmp/registrations"
        if registration_matches "$tmp/candidates" "$acct" "$registration"; then
            local balance
            balance=$(jq -er 'if .status=="Offline" then 0 elif .status=="Online" then .amount else error("invalid participation status") end |
               select(type=="number" and floor==. and .>=0 and .<=9007199254740991)' "$tmp/account-$acct") || die "invalid participating balance"
            printf '%s\t%s\n' "$acct" "$balance" >> "$tmp/members"
        fi
    done < "$tmp/accounts"
    if [[ -s $tmp/members ]]; then
        delegated_candidate "$ledger_reader" || return 0
    fi
    verify_bookings "$ledger_reader" || return 0
    running_early "$ledger_reader" || return 0
    "$ledger_reader" /v2/status "$tmp/end"
    [[ $(jq -er '."last-round"' "$tmp/end") == "$round" ]] || return 0
    stable_snapshot=true
}
# Collect one provider's round in a private directory. Only a complete, stable
# response gets an identity file. Network and validation errors fail the poll.
public_snapshot() {
    local recovery_endpoint=$1 tmp=$2 keys_file=$3 block_hash round sync_problem stable_snapshot
    rm -f "$tmp/identity"
    cp "$keys_file" "$tmp/keys"
    public_api /versions "$tmp/public-ver"
    jq -e --arg g "$genesis" '.genesis_hash_b64==$g' "$tmp/public-ver" >/dev/null || die "unexpected public network"
    read_round_status public_api
    [[ -z $sync_problem && $round -ge $local_round ]] || die "public recovery ledger is stale or behind the node"
    check_round_header public_api
    [[ -z $sync_problem ]] || die "public recovery ledger is stale or behind the node"
    read_gates public_api
    [[ $stable_snapshot == true ]] || return 0
    public_api "/v2/blocks/$round/hash" "$tmp/block-hash"
    block_hash=$(jq -er '.blockHash | select(type=="string" and test("^[A-Z2-7]{52}\\z"))' "$tmp/block-hash") || die "invalid public block hash"
    printf '%s %s %s\n' "$round" "$block_hash" "$ledger_time" > "$tmp/identity"
}
decision() {
    local attempt primary_round primary_hash block_hash stable_snapshot rows first_pid second_pid failed file
    for attempt in 1 2 3 4; do
        read_build
        probe_round api
        local_round=$round
        if [[ -z $sync_problem ]]; then
            api /v2/participation "$tmp/keys"
            read_gates api
            [[ $stable_snapshot == true ]] || continue
        else
            [[ ${mainnet_recovery:-false} == true ]] || die "$sync_problem"
            # Provider agreement cannot authenticate application or box contents.
            [[ ${action:-} == preview || ${action:-} == configure ]] ||
                die "$sync_problem. Authorization requires a synced local node"
            echo "Local round $round: $sync_problem; consulting both mainnet recovery endpoints for diagnostics only" >&2
            api /v2/participation "$tmp/keys"
            mkdir -p "$tmp/first" "$tmp/second"
            public_snapshot "${recovery_endpoints[0]}" "$tmp/first" "$tmp/keys" &
            first_pid=$!
            public_snapshot "${recovery_endpoints[1]}" "$tmp/second" "$tmp/keys" &
            second_pid=$!
            failed=0
            wait "$first_pid" || failed=1
            wait "$second_pid" || failed=1
            (( failed == 0 )) || die "could not verify both mainnet recovery endpoints"
            [[ -f $tmp/first/identity && -f $tmp/second/identity ]] || continue
            read -r primary_round primary_hash primary_time < "$tmp/first/identity"
            read -r round block_hash ledger_time < "$tmp/second/identity"
            [[ $round == "$primary_round" ]] || continue
            [[ $block_hash == "$primary_hash" && $ledger_time == "$primary_time" ]] || die "mainnet recovery endpoints disagree on the block hash at round $round"
            cmp -s "$tmp/first/gate-program" "$tmp/second/gate-program" || die "mainnet recovery endpoints disagree on the gate program at round $round"
            cmp -s "$tmp/first/upgrades" "$tmp/second/upgrades" || die "mainnet recovery endpoints disagree on pending upgrades at round $round"
            cp "$tmp/second/gate-program" "$tmp/gate-program"; cp "$tmp/second/upgrades" "$tmp/upgrades"
            cmp -s "$tmp/first/registrations" "$tmp/second/registrations" || die "mainnet recovery endpoints disagree on validator registration at round $round"
            cmp -s "$tmp/first/cycle" "$tmp/second/cycle" || die "mainnet recovery endpoints disagree on the governance cycle at round $round"
            cmp -s "$tmp/first/gates" "$tmp/second/gates" || die "mainnet recovery endpoints disagree on validator authorization at round $round"
            cmp -s "$tmp/first/level" "$tmp/second/level" || die "mainnet recovery endpoints disagree on the level record at round $round"
            cp "$tmp/second/level" "$tmp/level"
            cmp -s "$tmp/first/running-early" "$tmp/second/running-early" || die "mainnet recovery endpoints disagree on the running build's early record at round $round"
            cp "$tmp/second/running-early" "$tmp/running-early"
            # Status only: the gate's interface and a booking that holds the automatic slot.
            read -r _ gate_format _ < "$tmp/gate-program"; [[ $gate_format != legacy ]] || gate_format=''
            for file in held level-until; do
                if [[ -f $tmp/second/$file ]]; then cp "$tmp/second/$file" "$tmp/$file"; else : > "$tmp/$file"; fi
            done
            cp "$tmp/second/gates" "$tmp/gates"
        fi
        rows=$(cut -f1,2 "$tmp/gates" | sort -u)
        target=''; binding=''; booking_kind=''; release_flags=0; early_record=-
        if [[ -n $rows ]]; then
            [[ $rows != *$'\n'* ]] || die "conflicting validator gates"
            target=$(hex_b64 "${rows%%$'\t'*}"); binding=$(hex_b64 "${rows#*$'\t'}")
            hex64 "$target" && [[ $binding =~ ^[0-9a-f]{128}$ ]] || die "malformed release binding"
            IFS=$'\t' read -r _ _ _ _ _ _ _ _ _ booking_kind release_flags early_record < "$tmp/gates"
        fi
        return 0
    done
    die "could not read a consistent ledger round"
}

# The current program lists each approvable binary in a proposal box p||manifest||flags
# that names one version: version (24) | digests (32 each) | platform masks (8 each).
# Older pinned programs have no proposals.
check_proposal() {
    local value i listed=false
    value=$(cut -f9 "$tmp/gates" | sort -u)
    [[ $value != - ]] || return 0
    [[ $value =~ ^[0-9a-f]+$ && ${#value} -ge 128 && ${#value} -le 688 && $(((${#value}-48)%80)) == 0 ]] || die 'release proposal mismatch'
    for ((i=48;i<48+(${#value}-48)/80*64;i+=64)); do [[ ${value:i:64} != "$target" ]] || listed=true; done
    [[ $listed == true && ( $# == 0 || $1 == "$((16#${value:0:16})).$((16#${value:16:16})).$((16#${value:32:16}))" ) ]] || die 'release proposal mismatch'
}

booking_declined() {
    local receipt=$state/declined/$target saved
    [[ -e $receipt ]] || return 1
    [[ -f $receipt && ! -L $receipt ]] || die 'invalid rollback receipt'
    saved=$(cat "$receipt") || die 'cannot read rollback receipt'
    [[ $saved == legacy ]] && return 0
    hex64 "$saved" || die 'invalid rollback receipt'
    [[ $saved == "$1" ]]
}

# Refresh the complete staged authorization while the host is inside a permit
# whose start the ledger has yet to reach. The caller checks both clocks again
# after its final installation checks.
wait_for_staged_booking() {
    local now deadline=$((SECONDS+60))
    while :; do
        decision
        # The program and interface seen at the pass's first decision must hold until the stop.
        cmp -s "$tmp/staged-program" "$tmp/gate-program" || die 'gate program changed during this pass; the next pass starts fresh'
        [[ $target == "$selected" && $binding == "$ticket" && $version == "$previous" && $channel == stable ]] ||
            die "authorization or installation changed during staging"
        cut -f1-7 "$tmp/gates" > "$tmp/fresh-consent"
        cmp -s "$tmp/staged-consent" "$tmp/fresh-consent" || die 'booking changed during staging'
        now=$(date +%s)
        if booking_open "$now" "$ledger_time" "$tmp/gates"; then return 0; fi
        if ((ledger_time>=now || SECONDS>=deadline)) || ! booking_open "$now" "$now" "$tmp/gates"; then return 0; fi
        sleep 2
    done
}
