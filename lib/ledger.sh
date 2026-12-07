# shellcheck source=lib/booking.sh
source "$root/lib/booking.sh"
# Local algod reads and immutable application policy. Sourced by updater.sh.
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
# Read the effective gates from one source, bracketed by status reads at the same round.
read_gates() {
    local ledger_reader=$1 acct registration field encoded code last statefile cycle
    stable_snapshot=false
    "$ledger_reader" "/v2/applications/$app" "$tmp/app"
    participation_candidates "$tmp/keys" > "$tmp/candidates"
    jq -r 'keys[]' "$tmp/candidates" > "$tmp/accounts"
    # Fetch all responses inside the round bracket before processing them.
    while IFS= read -r acct; do
        if [[ $ledger_reader == public_api ]]; then
            public_api "/v2/accounts/$acct" "$tmp/account-$acct"
        else
            api "/v2/accounts/$acct?exclude=all" "$tmp/account-$acct"
            api "/v2/accounts/$acct/applications/$app" "$tmp/state-$acct" optional
        fi
    done < "$tmp/accounts"
    "$ledger_reader" /v2/status "$tmp/end"
    jq -e --argjson a "$app" --arg cr "$creator" '.id==$a and .params.creator==$cr' "$tmp/app" >/dev/null || die "unexpected application"
    for field in approval-program clear-state-program; do
        encoded=$(jq -er --arg k "$field" '.params[$k]' "$tmp/app")
        printf '%s' "$encoded" | openssl base64 -d -A > "$tmp/program"
        code=$(hash_file "$tmp/program")
        [[ $code == "$(jq -er --arg k "$field" '.[$k]' "$root/lib/contract-pins.json")" ]] || die "unrecognized contract"
    done
    last=$(jq -er '."last-round"' "$tmp/end")
    [[ $last == "$round" ]] || return 0
    cycle=$(jq -er '[.params."global-state"[] | select(.key=="Y3ljbGU=")] |
      select(length==1) | .[0].value | select(.type==2) | .uint |
      select(type=="number" and .>=0 and .<=9007199254740991 and floor==.)' "$tmp/app") || die "invalid governance cycle"
    printf '%s\n' "$cycle" > "$tmp/cycle"
    local check_enrollment=false
    if [[ ${action:-} == scheduler-preflight && -z ${reti_validator:-} ]]; then check_enrollment=true; : > "$tmp/enrolled"; fi
    : > "$tmp/pending"; : > "$tmp/members"
    : > "$tmp/registrations"
    while IFS= read -r acct; do
        registration=$(account_registration "$tmp/account-$acct" "$acct") || die "invalid ledger participation"
        [[ $(jq -er .round "$tmp/account-$acct") == "$round" ]] || return 0
        printf '%s\t%s\n' "$acct" "$registration" >> "$tmp/registrations"
        statefile="$tmp/state-$acct"
        if [[ $ledger_reader == public_api ]]; then
            jq -e --arg addr "$acct" --argjson app "$app" '
              (."apps-local-state" // []) as $states |
              select(.address==$addr and ($states|type)=="array" and ($states|length)==."total-apps-opted-in"
                and (.round|type=="number" and .>=0 and floor==.)) |
              [$states[] | select(.id==$app)] as $matches | select(($matches|length)<=1) |
              {round, "app-local-state":$matches[0]}' "$tmp/account-$acct" > "$tmp/local" || die "invalid public account state"
            statefile="$tmp/local"
        fi
        if registration_matches "$tmp/candidates" "$acct" "$registration"; then
            local balance
            balance=$(jq -er 'if .status=="Offline" then 0 elif .status=="Online" then .amount else error("invalid participation status") end |
               select(type=="number" and floor==. and .>=0 and .<=9007199254740991)' "$tmp/account-$acct") || die "invalid participating balance"
            printf '%s\t%s\n' "$acct" "$balance" >> "$tmp/members"
        fi
        if [[ $check_enrollment == true ]]; then
            if jq -e '."app-local-state" != null' "$statefile" >/dev/null; then
                jq -e --argjson a "$app" '."app-local-state".id==$a' "$statefile" >/dev/null || die 'unexpected opt-in application'
                [[ $(jq -er .round "$statefile") == "$round" ]] || return 0
                if registration_matches "$tmp/candidates" "$acct" "$registration"; then echo "$acct" >> "$tmp/enrolled"; fi
            fi
            continue
        fi
        [[ -z ${reti_validator:-} ]] || continue
        # Both registered keys must belong to one in-range local record.
        jq -r --arg addr "$acct" --argjson a "$app" --argjson r "$round" --slurpfile app "$tmp/app" \
          --argjson cycle "$cycle" --argjson reg "$registration" --slurpfile candidates "$tmp/candidates" '
          def kv: reduce .[] as $e ({}; if has($e.key) then error("duplicate state key") else .[$e.key]=$e.value end);
          select(($reg|length)==4 and $reg[2]<=$r and $r<=$reg[3] and any($candidates[0][$addr][]; .==$reg[0:2])) |
          ."app-local-state" as $l | if $l==null then empty
          elif $l.id!=$a or (.round|type)!="number" or .round!=$r then error("invalid local state")
          else (($l."key-value"//[])|kv) as $s |
            $s["dGFyZ2V0"] as $t | $s["YXBwcm92YWw="] as $b | $s["dW50aWw="] as $e |
            if $t==null then empty elif $t.type!=1 or $b.type!=1 or $e.type!=2 or ($e.uint|type)!="number"
            then error("malformed gate")
            elif ($s["Y3ljbGU="].type!=2 or ($s["Y3ljbGU="].uint|type)!="number") then error("malformed gate cycle")
            elif ($cycle%2)!=0 or $s["Y3ljbGU="].uint!=$cycle then empty
            elif .round<=$e.uint then
              $s["cGVybWl0"] as $p | if $p.type!=1 then error("missing booking") else
              [$t.bytes,$b.bytes,$addr,$e.uint,$p.bytes]|@tsv end else empty end end' "$statefile" >> "$tmp/pending"
    done < "$tmp/accounts"
    if [[ -n ${reti_validator:-} ]]; then reti_candidate "$ledger_reader" || return 0; fi
    verify_bookings "$ledger_reader" || return 0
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
    local attempt primary_round primary_hash block_hash stable_snapshot rows first_pid second_pid failed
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
            echo "Local round $round: $sync_problem; consulting both mainnet recovery endpoints" >&2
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
            cmp -s "$tmp/first/registrations" "$tmp/second/registrations" || die "mainnet recovery endpoints disagree on validator registration at round $round"
            cmp -s "$tmp/first/cycle" "$tmp/second/cycle" || die "mainnet recovery endpoints disagree on the governance cycle at round $round"
            cmp -s "$tmp/first/gates" "$tmp/second/gates" || die "mainnet recovery endpoints disagree on validator authorization at round $round"
            if [[ ${action:-} == scheduler-preflight && -z ${reti_validator:-} ]]; then
                cmp -s "$tmp/first/enrolled" "$tmp/second/enrolled" || die 'mainnet recovery endpoints disagree on contract enrollment'
                cmp -s "$tmp/first/members" "$tmp/second/members" || die 'mainnet recovery endpoints disagree on node membership'
                cp "$tmp/second/enrolled" "$tmp/enrolled"
            fi
            cp "$tmp/second/gates" "$tmp/gates"
        fi
        rows=$(cut -f1,2 "$tmp/gates" | sort -u)
        target=''; binding=''
        if [[ -n $rows ]]; then
            [[ $rows != *$'\n'* ]] || die "conflicting validator gates"
            target=$(hex_b64 "${rows%%$'\t'*}"); binding=$(hex_b64 "${rows#*$'\t'}")
            hex64 "$target" && [[ $binding =~ ^[0-9a-f]{128}$ ]] || die "malformed release binding"
        fi
        return 0
    done
    die "could not read a consistent ledger round"
}
