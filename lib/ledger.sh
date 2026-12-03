# Local algod reads and immutable application policy. Sourced by updater.sh.
api() {
    local route=$1 out=$2 status token
    token=$(cat "$tokenfile"); [[ $token =~ ^[A-Za-z0-9._-]+$ ]] || die "invalid local API token"
    status=$(printf 'X-Algo-API-Token: %s\n' "$token" | curl -q --silent --show-error --noproxy '*' \
        --proto '=http' --max-time 12 --max-filesize 8388608 --header @- -o "$out" -w '%{http_code}' "$endpoint$route")
    if [[ $status == 404 && ${3:-} == optional ]] && jq -e '.message=="account application info not found"' "$out" >/dev/null; then echo '{}' > "$out"
    elif [[ $status != 200 ]]; then die "algod returned HTTP $status for $route"; fi
}
read_build() {
    api /versions "$tmp/ver"
    jq -e --arg g "$genesis" '.genesis_hash_b64==$g and (.build|[.major,.minor,.build_number]|all(.[];type=="number" and .>=0 and floor==.))' "$tmp/ver" >/dev/null || die "unexpected network/build"
    version=$(jq -r '.build|[.major,.minor,.build_number]|join(".")' "$tmp/ver")
    channel=$(jq -er '.build.channel' "$tmp/ver")
}
read_synced_round() {
    api /v2/status "$tmp/status"
    round=$(jq -er 'select((.catchpoint//"")=="" and ."catchup-time"==0 and (."time-since-last-round"|type=="number" and .>=0 and .<120000000000))|."last-round"|select(type=="number" and .>0 and floor==.)' "$tmp/status") || die "node stalled or catching up"
    api "/v2/blocks/$round?format=json&header-only=true" "$tmp/block"
    jq -e --argjson r "$round" --argjson t "$(date +%s)" '.block|.rnd==$r and (.ts|type=="number" and .>=$t-120 and .<=$t+30)' "$tmp/block" >/dev/null || die "stale ledger"
}
tip() { read_build; read_synced_round; }
decision() {
    local attempt acct eligible last rows code encoded field
    for attempt in 1 2 3 4; do
        tip
        api "/v2/applications/$app" "$tmp/app"
        jq -e --argjson a "$app" --arg cr "$creator" '.id==$a and .params.creator==$cr' "$tmp/app" >/dev/null || die "unexpected application"
        for field in approval-program clear-state-program; do
            encoded=$(jq -er --arg k "$field" '.params[$k]' "$tmp/app")
            printf '%s' "$encoded" | openssl base64 -d -A > "$tmp/program"
            code=$(hash_file "$tmp/program")
            case "$field:$code" in approval-program:08e9474a9a36438f25e4ba8ba8002e2e41a9da00803ba6046ecb4ef27820d198|clear-state-program:231654048e28b40e1a7d043b5ebd2f998843458fba11c2bc5891bb97bfc27c0b) ;; *) die "unrecognized contract";; esac
        done
        api /v2/participation "$tmp/keys"
        jq -r --argjson r "$round" '
          def uint: type=="number" and .>=0 and floor==.;
          if type!="array" or any(.[]; (.address|test("^[A-Z2-7]{58}$")|not) or
            ([.key."vote-first-valid",.key."vote-last-valid", (."effective-first-valid"//0),(."effective-last-valid"//0)] | all(.[];uint)|not))
          then error("invalid participation response") else group_by(.address)[] |
            [.[0].address,any(.[]; .key."vote-first-valid"<=$r and .key."vote-last-valid">=$r
              and (."effective-first-valid"//0)<=$r and (."effective-last-valid"//$r)>=$r)]|@tsv end' "$tmp/keys" > "$tmp/accounts"
        : > "$tmp/gates"
        while IFS=$'\t' read -r acct eligible; do
            api "/v2/accounts/$acct/applications/$app" "$tmp/local" optional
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
        api /v2/status "$tmp/end"; last=$(jq -er '."last-round"' "$tmp/end")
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
