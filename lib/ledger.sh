# Local algod reads and immutable application policy. Sourced by updater.sh.
api() {
    local route=$1 out=$2 status token
    token=$(cat "$tokenfile"); [[ $token =~ ^[A-Za-z0-9._-]+$ ]] || die "invalid local API token"
    status=$(printf 'X-Algo-API-Token: %s\n' "$token" | curl -q --silent --show-error --noproxy '*' \
        --proto '=http' --max-time 12 --max-filesize 8388608 --header @- -o "$out" -w '%{http_code}' "$endpoint$route")
    check_api_response "$status" "$route" "$out" "${3:-}"
}
public_api() {
    local route=$1 out=$2 status
    status=$(curl -q --silent --show-error --proto '=https' --max-time 12 --max-filesize 8388608 -o "$out" -w '%{http_code}' -- "$recovery_endpoint$route") || die "public recovery endpoint unavailable"
    check_api_response "$status" "$route" "$out" "${3:-}"
}
check_api_response() {
    local status=$1 route=$2 out=$3
    if [[ $status == 404 && ${4:-} == optional ]] && jq -e '.message=="account application info not found"' "$out" >/dev/null; then echo '{}' > "$out"
    elif [[ $status != 200 ]]; then die "algod returned HTTP $status for $route"; fi
}
read_build() {
    api /versions "$tmp/ver"
    jq -e --arg g "$genesis" '.genesis_hash_b64==$g and (.build|[.major,.minor,.build_number]|all(.[];type=="number" and .>=0 and floor==.))' "$tmp/ver" >/dev/null || die "unexpected network/build"
    version=$(jq -r '.build|[.major,.minor,.build_number]|join(".")' "$tmp/ver")
    channel=$(jq -er '.build.channel' "$tmp/ver")
}
# A valid but stale status can select recovery. Transport, identity and malformed data errors stop the poll.
probe_round() {
    local reader=$1 ts now
    sync_problem=''
    "$reader" /v2/status "$tmp/status"
    round=$(jq -er 'def uint: type=="number" and .>=0 and floor==.;
      select((."last-round"|uint) and (."catchup-time"|uint) and (."time-since-last-round"|uint)
        and ((.catchpoint//"")|type=="string") and ((."stopped-at-unsupported-round"//false)|type=="boolean")) | ."last-round"' "$tmp/status") || die "invalid algod status"
    if ! jq -e '."last-round">0 and (.catchpoint//"")=="" and ."catchup-time"==0 and ."time-since-last-round"<120000000000 and (."stopped-at-unsupported-round"!=true)' "$tmp/status" >/dev/null; then
        sync_problem="node stalled or catching up"; return 0
    fi
    "$reader" "/v2/blocks/$round?format=json&header-only=true" "$tmp/block"
    ts=$(jq -er --argjson r "$round" '.block|select(.rnd==$r)|.ts|select(type=="number" and floor==. and .>=0)' "$tmp/block") || die "invalid block header"
    now=$(date +%s)
    ((ts <= now+30)) || die "block timestamp is in the future"
    if ((ts < now-120)); then sync_problem="stale ledger"; fi
}
read_synced_round() {
    probe_round api
    [[ -z $sync_problem ]] || die "$sync_problem"
}
# Read the effective gates from one source, bracketed by status reads at the same round.
read_gates() {
    local ledger_reader=$1 acct eligible field encoded code last statefile
    stable_snapshot=false
    "$ledger_reader" "/v2/applications/$app" "$tmp/app"
    jq -e --argjson a "$app" --arg cr "$creator" '.id==$a and .params.creator==$cr' "$tmp/app" >/dev/null || die "unexpected application"
    for field in approval-program clear-state-program; do
        encoded=$(jq -er --arg k "$field" '.params[$k]' "$tmp/app")
        printf '%s' "$encoded" | openssl base64 -d -A > "$tmp/program"
        code=$(hash_file "$tmp/program")
        [[ $code == "$(jq -er --arg k "$field" '.[$k]' "$root/lib/contract-pins.json")" ]] || die "unrecognized contract"
    done
    jq -r --argjson r "$round" '
      def uint: type=="number" and .>=0 and floor==.;
      if type!="array" or any(.[]; (.address|test("^[A-Z2-7]{58}\\z")|not) or
        ([.key."vote-first-valid",.key."vote-last-valid", (."effective-first-valid"//0),(."effective-last-valid"//0)] | all(.[];uint)|not))
      then error("invalid participation response") else group_by(.address)[] |
        [.[0].address,any(.[]; .key."vote-first-valid"<=$r and .key."vote-last-valid">=$r
          and (."effective-first-valid"//0)<=$r and (."effective-last-valid"//$r)>=$r)]|@tsv end' "$tmp/keys" > "$tmp/accounts"
    # Read all account responses before processing them so that local JSON
    # validation does not consume the remainder of a short consensus round.
    while IFS=$'\t' read -r acct eligible; do
        if [[ $ledger_reader == public_api ]]; then
            [[ $eligible == true ]] || continue
            public_api "/v2/accounts/$acct" "$tmp/account-$acct"
        else
            api "/v2/accounts/$acct/applications/$app" "$tmp/account-$acct" optional
        fi
    done < "$tmp/accounts"
    "$ledger_reader" /v2/status "$tmp/end"
    last=$(jq -er '."last-round"' "$tmp/end")
    : > "$tmp/gates"
    while IFS=$'\t' read -r acct eligible; do
        [[ $eligible == true ]] || continue
        statefile="$tmp/account-$acct"
        if [[ $ledger_reader == public_api ]]; then
            jq -e --arg addr "$acct" --argjson app "$app" '
              (."apps-local-state" // []) as $states |
              select(.address==$addr and ($states|type)=="array" and ($states|length)==."total-apps-opted-in"
                and (.round|type=="number" and .>=0 and floor==.)) |
              [$states[] | select(.id==$app)] as $matches | select(($matches|length)<=1) |
              {round, "app-local-state":$matches[0]}' "$tmp/account-$acct" > "$tmp/local" || die "invalid public account state"
            [[ $(jq -er .round "$tmp/local") == "$round" ]] || return 0
            statefile="$tmp/local"
        fi
        jq -r --arg addr "$acct" --argjson a "$app" --argjson r "$round" --slurpfile app "$tmp/app" '
          def kv: reduce .[] as $e ({}; if has($e.key) then error("duplicate state key") else .[$e.key]=$e.value end);
          ."app-local-state" as $l | if $l==null then empty
          elif $l.id!=$a or (.round|type)!="number" or .round<$r then error("invalid local state")
          else (($l."key-value"//[])|kv) as $s |
            $s["dGFyZ2V0"] as $t | $s["YXBwcm92YWw="] as $b | $s["dW50aWw="] as $e |
            if $t==null then empty elif $t.type!=1 or $b.type!=1 or $e.type!=2 or ($e.uint|type)!="number"
            then error("malformed gate") else (($app[0].params."global-state"//[])|kv)[$t.bytes] as $g |
            select(.round<=$e.uint and $g.type==1 and $g.bytes==$b.bytes) | [$t.bytes,$b.bytes,$addr,$e.uint]|@tsv end end' "$statefile" >> "$tmp/gates"
    done < "$tmp/accounts"
    if [[ $round == "$last" ]]; then stable_snapshot=true; fi
}
decision() {
    local attempt recovery_endpoint primary_round primary_hash block_hash stable_snapshot rows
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
            primary_round=''
            for recovery_endpoint in "${recovery_endpoints[@]}"; do
                public_api /versions "$tmp/public-ver"
                jq -e --arg g "$genesis" '.genesis_hash_b64==$g' "$tmp/public-ver" >/dev/null || die "unexpected public network"
                probe_round public_api
                [[ -z $sync_problem && $round -ge $local_round ]] || die "public recovery ledger is stale or behind the node"
                [[ -z $primary_round || $primary_round == "$round" ]] || continue 2
                read_gates public_api
                [[ $stable_snapshot == true ]] || continue 2
                public_api "/v2/blocks/$round/hash" "$tmp/block-hash"
                block_hash=$(jq -er '.blockHash | select(type=="string" and test("^[A-Z2-7]{52}\\z"))' "$tmp/block-hash") || die "invalid public block hash"
                if [[ -z $primary_round ]]; then
                    primary_round=$round; primary_hash=$block_hash
                    cp "$tmp/gates" "$tmp/primary-gates"
                else
                    [[ $block_hash == "$primary_hash" ]] || die "mainnet recovery endpoints disagree on the block hash at round $round"
                    cmp -s "$tmp/primary-gates" "$tmp/gates" || die "mainnet recovery endpoints disagree on validator authorization at round $round"
                fi
            done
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
