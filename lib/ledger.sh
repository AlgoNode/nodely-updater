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
tip() {
    read_build
    ledger_reader=api
    probe_round api
    local_round=$round
    [[ -n $sync_problem ]] || return 0
    [[ ${mainnet_recovery:-false} == true ]] || die "$sync_problem"
    echo "Local round $round: $sync_problem; consulting $recovery_endpoint for mainnet authorization" >&2
    public_api /versions "$tmp/public-ver"
    jq -e --arg g "$genesis" '.genesis_hash_b64==$g' "$tmp/public-ver" >/dev/null || die "unexpected public network"
    probe_round public_api
    [[ -z $sync_problem && $round -ge $local_round ]] || die "public recovery ledger is stale or behind the node"
    ledger_reader=public_api
}
decision() {
    local attempt acct eligible last rows code encoded field ledger_reader=api
    for attempt in 1 2 3 4; do
        tip
        "$ledger_reader" "/v2/applications/$app" "$tmp/app"
        jq -e --argjson a "$app" --arg cr "$creator" '.id==$a and .params.creator==$cr' "$tmp/app" >/dev/null || die "unexpected application"
        for field in approval-program clear-state-program; do
            encoded=$(jq -er --arg k "$field" '.params[$k]' "$tmp/app")
            printf '%s' "$encoded" | openssl base64 -d -A > "$tmp/program"
            code=$(hash_file "$tmp/program")
            [[ $code == "$(jq -er --arg k "$field" '.[$k]' "$root/lib/contract-pins.json")" ]] || die "unrecognized contract"
        done
        api /v2/participation "$tmp/keys"
        jq -r --argjson r "$round" '
          def uint: type=="number" and .>=0 and floor==.;
          if type!="array" or any(.[]; (.address|test("^[A-Z2-7]{58}\\z")|not) or
            ([.key."vote-first-valid",.key."vote-last-valid", (."effective-first-valid"//0),(."effective-last-valid"//0)] | all(.[];uint)|not))
          then error("invalid participation response") else group_by(.address)[] |
            [.[0].address,any(.[]; .key."vote-first-valid"<=$r and .key."vote-last-valid">=$r
              and (."effective-first-valid"//0)<=$r and (."effective-last-valid"//$r)>=$r)]|@tsv end' "$tmp/keys" > "$tmp/accounts"
        : > "$tmp/gates"
        while IFS=$'\t' read -r acct eligible; do
            "$ledger_reader" "/v2/accounts/$acct/applications/$app" "$tmp/local" optional
            [[ $eligible == true ]] || continue
            jq -r --argjson a "$app" --argjson r "$round" --slurpfile app "$tmp/app" '
              def kv: reduce .[] as $e ({}; if has($e.key) then error("duplicate state key") else .[$e.key]=$e.value end);
              ."app-local-state" as $l | if $l==null then empty
              elif $l.id!=$a or (.round|type)!="number" or .round<$r then error("invalid local state")
              else (($l."key-value"//[])|kv) as $s |
                $s["dGFyZ2V0"] as $t | $s["YXBwcm92YWw="] as $b | $s["dW50aWw="] as $e |
                if $t==null then empty elif $t.type!=1 or $b.type!=1 or $e.type!=2 or ($e.uint|type)!="number"
                then error("malformed gate") else (($app[0].params."global-state"//[])|kv)[$t.bytes] as $g |
                select(.round<=$e.uint and $g.type==1 and $g.bytes==$b.bytes) | [$t.bytes,$b.bytes]|@tsv end end' "$tmp/local" >> "$tmp/gates"
        done < "$tmp/accounts"
        "$ledger_reader" /v2/status "$tmp/end"; last=$(jq -er '."last-round"' "$tmp/end")
        [[ $round == "$last" ]] || continue
        rows=$(sort -u "$tmp/gates")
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
