# shellcheck shell=bash
# Enrollment uses the selected installation's goal. No signing key is loaded.
delegation_goal() { "$bin/goal" -d "$data" "$@" 9>&-; }
delegation_digest() { openssl dgst -sha256 -r | cut -d' ' -f1; }
# SHA-512/256 of stdin as hex. macOS's system LibreSSL has no SHA-512/256 and its system shasum (Perl Digest::SHA)
# has, so a root job never runs Homebrew's openssl.
sha512_256() {
    if [[ ${os:-$(uname -s)} == Darwin ]]; then /usr/bin/shasum -a 512256 | cut -d' ' -f1
    else openssl dgst -sha512-256 -r | cut -d' ' -f1; fi
}
delegation_address() {
    local key=$1 digest
    [[ $key =~ ^[0-9a-f]{64}$ ]] || return 1
    digest=$(unhex "$key" | sha512_256) || return 1
    printf '%s\n' "$key${digest:56:8}" | awk '
      BEGIN { h="0123456789abcdef"; a="ABCDEFGHIJKLMNOPQRSTUVWXYZ234567" }
      { for(i=1;i<=length;i++) {v=16*v+index(h,substr($0,i,1))-1; n+=4
        if(n>=5){n-=5;printf "%s",substr(a,1+int(v/(2^n)),1);v%=2^n}}
        if(n)printf "%s",substr(a,1+v*(2^(5-n)),1);print ""}'
}
delegation_key() {
    local key
    [[ $1 =~ ^[A-Z2-7]{58}$ ]] || return 1
    key=$(printf '%s\n' "$1" | address_hex) || return 1
    [[ $(delegation_address "$key") == "$1" && $key != "$(printf '%064d' 0)" ]] || return 1
    printf '%s\n' "$key"
}
# The public request describes all inputs required to reconstruct the escrow,
# including its refund path. All scratch files live in the caller's private dir.
compile_delegation() {
    local work=$1 request=$2 a b chain registry expiry nonce scope kind
    local ak bk h digest program first format settle_by payload
    IFS=$'\t' read -r a b chain registry expiry nonce scope kind < <(
        jq -er '[.owner,.delegate,.genesis,.registry,.expiry,.nonce,.scope,.kind]|@tsv' "$request"
    ) || return 1
    ak=$(delegation_key "$a") && bk=$(delegation_key "$b") || return 1
    [[ $chain =~ ^[A-Za-z0-9+/]{43}=$ && $registry =~ ^[1-9][0-9]{0,14}$ &&
       $expiry =~ ^[1-9][0-9]{0,14}$ && $kind =~ ^[01]$ &&
       $scope =~ ^[0-9a-f]{64}$ && $nonce =~ ^[0-9a-f]{64}$ ]] || return 1
    [[ $kind == 0 || $a == "$b" ]] || return 1
    format=$(jq -er .version "$request") || return 1
    payload="0$kind$scope$nonce"
    case $format in
        1) jq -e 'has("settle_by")|not' "$request" >/dev/null || return 1; settle_by=$expiry;;
        2) settle_by=$(jq -er 'select((.start|type=="number" and floor==. and .>0 and .<1e15) and
              .settle_by==([.expiry,.start+1200]|min) and .start<.settle_by)|.settle_by' "$request") || return 1
           payload+=$(word_hex "$expiry");;
        *) return 1;;
    esac
    unhex "$payload" > "$work/request"
    digest=$({ printf '%s' "$chain" | openssl base64 -A -d; cat "$work/request"; } | delegation_digest) || return 1
    h="$ak$bk$(word_hex "$registry")$(word_hex "$settle_by")$digest"
    unhex "$h" > "$work/params"
    sed "s/TMPL_GRANT/$h/" "$root/contract/delegation/escrow.teal" > "$work/escrow.teal"
    delegation_goal clerk compile "$work/escrow.teal" -o "$work/escrow.bin" > "$work/compiled" || return 1
    program=$(sed -En '1s/^.*: ([A-Z2-7]{58})( \(salted: [A-Z2-7]{58}\))?$/\1/p' "$work/compiled")
    [[ $program =~ ^[A-Z2-7]{58}$ ]] || return 1
    # AVM 13 may append an off-curve salt. Choose a new nonce when this happens
    # so the registry and goal agree on the one canonical program for the tuple.
    { IFS= read -r first; printf '%s\n#pragma autosalt false\n' "$first"; cat; } < "$work/escrow.teal" > "$work/plain.teal"
    delegation_goal clerk compile "$work/plain.teal" -o "$work/plain.bin" > "$work/compiled-plain" 2>"$work/assembler.log" || return 1
    cmp -s "$work/escrow.bin" "$work/plain.bin" || return 2
    printf '%s\n' "$program"
}
# Create-or-resume without replacing another enrollment after a concurrent run.
# The same directory must contain the temporary file and destination for ln.
prepare_delegation() (
    set -euo pipefail
    umask 077
    local work=$1 file=$2 owner=$3 delegate=$4 registry=$5 expiry=$6 scope=$7 kind=$8 request_genesis=$9
    local format=${delegation_request_version:-2}
    local first_round=${10} minfee=${11} nonce derived rc quote storage stage attempt
    [[ $minfee =~ ^[1-9][0-9]{0,6}$ && $first_round =~ ^[1-9][0-9]{0,14}$ ]] || return 1
    [[ $kind =~ ^[01]$ ]] || return 1
    storage=$((2500+400*(32+(kind==0 ? 105 : 1))))
    quote=$((100000+storage+16*minfee+(kind==0 ? 12*259*minfee : 0)))
    if [[ ! -e $file ]]; then
        stage=$(mktemp "$(dirname "$file")/.nodeup-grant.XXXXXXXX")
        trap 'rm -f -- "$stage"' EXIT
        for ((attempt=0;attempt<128;attempt++)); do
            nonce=$(openssl rand -hex 32)
            jq -n --arg owner "$owner" --arg b "$delegate" --argjson app "$registry" --argjson e "$expiry" \
                --arg scope "$scope" --argjson k "$kind" --arg g "$request_genesis" --arg n "$nonce" \
                --argjson r "$first_round" --argjson m "$minfee" --argjson q "$quote" \
                --argjson version "$format" '{version:$version,owner:$owner,delegate:$b,registry:$app,expiry:$e,scope:$scope,kind:$k,genesis:$g,nonce:$n,start:$r,min_fee:$m,amount:$q}
                + (if $version==2 then {settle_by:([$e,$r+1200]|min)} else {} end)' > "$work/candidate"
            if derived=$(compile_delegation "$work" "$work/candidate"); then
                jq --arg d "$derived" '.+{escrow:$d}' "$work/candidate" > "$stage"
                ln "$stage" "$file" || [[ -f $file ]]
                break
            else rc=$?; [[ $rc == 2 ]] || return 1; fi
        done
    fi
    [[ -f $file && ! -L $file ]] || return 1
    jq -e --arg a "$owner" --arg b "$delegate" --argjson id "$registry" --argjson e "$expiry" --arg s "$scope" \
        --argjson k "$kind" --arg g "$request_genesis" --argjson m "$minfee" --argjson q "$quote" \
        --argjson v "$format" '.version==$v and (.start|type=="number" and .>0 and floor==. and .<1e15) and .owner==$a and .delegate==$b and .registry==$id and .expiry==$e and .scope==$s and .kind==$k and .genesis==$g and .min_fee==$m and .amount==$q' "$file" >/dev/null || return 1
    derived=$(compile_delegation "$work" "$file") || return 1
    [[ $derived == "$(jq -er .escrow "$file")" ]] || return 1
    printf '%s\n' "$derived"
)
# Build and submit only the three D-authorized transactions for this request.
# The original payment fields come from the confirmed block, including its
# compressed genesis-ID flag. The on-chain verifier enforces their TXID.
settle_delegation() (
    set -euo pipefail
    local work=$1 file=$2 inclusion=$3 idx=$4 txid=$5 tip=$6 registry_address=$7
    local escrow account registry_id expiry amount minfee kind storage scope first last raw_fields fv lv fee network_id h field
    local valid args extra=()
    [[ $inclusion =~ ^[1-9][0-9]{0,14}$ && $tip =~ ^[1-9][0-9]{0,14}$ && $idx =~ ^(0|[1-9][0-9]{0,7})$ &&
       $txid =~ ^[A-Z2-7]{52}$ ]] || return 1
    escrow=$(compile_delegation "$work" "$file") || return 1
    [[ $escrow == "$(jq -er .escrow "$file")" ]] || return 1
    IFS=$'\t' read -r account registry_id expiry amount minfee kind scope < <(jq -er '[.delegate,.registry,(.settle_by//.expiry),.amount,.min_fee,.kind,.scope]|@tsv' "$file")
    first=$((tip+1)); last=$((first+12))
    (( last<=inclusion+1001 )) || last=$((inclusion+1001))
    (( last<=expiry )) || last=$expiry
    (( inclusion<first && first<=last )) || { echo 'Payment proof or settlement window has expired' >&2; return 1; }
    api "/v2/blocks/$inclusion?format=json" "$work/block"
    raw_fields=$(jq -er --argjson i "$idx" --argjson q "$amount" --argjson r "$inclusion" \
        --arg a "$(jq -er .owner "$file")" \
        --arg d "$escrow" '
        .block|select(.rnd==$r) as $block|.txns[$i] as $entry|$entry.txn|
        select(.type=="pay" and .snd==$a and .rcv==$d and .amt==$q and
          ((keys-["type","snd","rcv","amt","fee","fv","lv"])|length==0))|
        [.fv,.lv,.fee,(if $entry.hgi then $block.gen else "-" end)]|@tsv' "$work/block") || return 1
    IFS=$'\t' read -r fv lv fee network_id <<< "$raw_fields"
    for field in "$fv" "$lv" "$fee"; do [[ $field =~ ^[1-9][0-9]{0,14}$ ]] || return 1; done
    api "/v2/blocks/$inclusion/transactions/$txid/proof?hashtype=sha512_256" "$work/proof"
    jq -e --argjson i "$idx" '.idx==$i and .hashtype=="sha512_256" and (.stibhash|length)==44 and (.proof|type)=="string"' "$work/proof" >/dev/null || return 1
    h=''; for field in "$inclusion" "$idx" "$amount" "$fee" "$fv" "$lv"; do h+=$(word_hex "$field"); done
    unhex "$h" > "$work/fields"
    : > "$work/gen"
    if [[ $network_id != '-' ]]; then printf '%s' "$network_id" > "$work/gen"; fi
    jq -jr .stibhash "$work/proof" | openssl base64 -A -d > "$work/branch"
    jq -jr .proof "$work/proof" | openssl base64 -A -d >> "$work/branch"
    valid=(--firstvalid "$first" --lastvalid "$last")
    storage=$((2500+400*(32+(kind==0 ? 105 : 1))))
    delegation_goal clerk send -f "$escrow" -t "$registry_address" -a "$storage" --fee "$minfee" "${valid[@]}" --out "$work/deposit" || return 1
    delegation_goal clerk send -f "$escrow" -t "$account" -a 0 --close-to "$account" --fee "$minfee" "${valid[@]}" --out "$work/close" || return 1
    args=(--app-arg str:settle)
    for field in params fields gen branch request; do args+=(--app-arg "b64:$(openssl base64 -A < "$work/$field")"); done
    if ((kind)); then extra=(--box "b64:$(unhex "$scope" | openssl base64 -A)"); fi
    delegation_goal app call --from "$escrow" --app-id "$registry_id" "${args[@]}" --fee "$((14*minfee))" "${valid[@]}" \
        --box "addr:$escrow" ${extra[@]+"${extra[@]}"} --out "$work/call" || return 1
    cat "$work/deposit" "$work/call" "$work/close" > "$work/ungrouped"
    delegation_goal clerk group -i "$work/ungrouped" -o "$work/group" || return 1
    delegation_goal clerk sign -i "$work/group" -o "$work/signed" --program "$work/escrow.teal" || return 1
    delegation_goal clerk rawsend -f "$work/signed"
)
delegation_box() {
    local id=$1 key=$2 out=$3 name
    name=$(unhex "$key" | openssl base64 -A)
    api "/v2/applications/$id/box?name=b64:$(printf '%s' "$name" | jq -sRr @uri)" "$out" box || return 1
    if jq -e ' .=={} ' "$out" >/dev/null; then return 0; fi
    jq -er --arg name "$name" 'select(.name==$name and (.value|type)=="string")|.value' "$out" | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n'
}
delegation_registry() {
    local code clear bound format
    api "/v2/applications/$1" "$2/registry"
    jq -e --argjson app "$1" '.id==$app' "$2/registry" >/dev/null || die 'unexpected delegation registry'
    delegation_request_version=2
    code=$(jq -er '.params."approval-program"' "$2/registry" | openssl base64 -A -d | delegation_digest)
    clear=$(jq -er '.params."clear-state-program"' "$2/registry" | openssl base64 -A -d | delegation_digest)
    if [[ $clear == "$(jq -er '."clear-state-program"' "$root/lib/delegation-pins.json")" ]] &&
        jq -e --arg d "$code" '."approval-program"==$d or ."immutable-approval-program"==$d or ."v0.5.8-approval-program"==$d' "$root/lib/delegation-pins.json" >/dev/null; then
        return 0
    fi
    if [[ $clear == "$(jq -er '."clear-state-program"' "$root/lib/delegation-pins.json")" &&
        $code == "$(jq -er '."v0.5.0-approval-program"' "$root/lib/delegation-pins.json")" ]]; then
        delegation_request_version=1; return 0
    fi
    # An upgraded registry is followed like its gate: it must be bound to the
    # profile's gate and report an interface number this client knows. Off-host
    # (no profile) the registry's own gate stands in when the binding holds both
    # ways and the gate reports a known interface number. Needs lib/ledger.sh.
    bound=$(global_uint "$2/registry" Z2F0ZQ==) || bound=''
    format=$(global_uint "$2/registry" Zm9ybWF0) || format=''
    [[ -n $bound && -n $format && $known_registry_formats == *" $format "* ]] || die 'unrecognized delegation registry program'
    if [[ -n ${app:-} ]]; then
        [[ $bound == "$app" ]] || die 'unrecognized delegation registry program'
        return 0
    fi
    ((bound>0)) || die 'unrecognized delegation registry program'
    api "/v2/applications/$bound" "$2/registry-gate"
    jq -e --argjson g "$bound" '.id==$g' "$2/registry-gate" >/dev/null || die 'unrecognized delegation registry program'
    [[ $(global_uint "$2/registry-gate" ZGVsZWdhdGlvbg== || :) == "$1" ]] || die 'unrecognized delegation registry program'
    format=$(global_uint "$2/registry-gate" Zm9ybWF0) || die 'unrecognized delegation registry program'
    [[ $known_gate_formats == *" $format "* ]] || die 'unrecognized delegation registry program'
}
# Optional display information. The scope comes from the registry assignment.
delegation_pool_number() {
    api "/v2/applications/$1" "$4" || return 1
    jq -er --argjson app "$1" --argjson v "$2" --argjson reti "$3" '
        select(.id==$app)|.params."global-state"|map(select(.value.type==2))|from_entries|
        select(.["Y3JlYXRvckFwcA=="].uint==$reti and .["dmFsaWRhdG9ySWQ="].uint==$v)|
        .["cG9vbElk"].uint|select(type=="number" and .>0 and floor==.)' "$4"
}
# Resolve assigned pool IDs using the pinned Réti registry on the local ledger.
# Discovery suggests a node. Read its current assignment again before showing a QR.
discover_delegation_scope() {
    local work=$1 reti=$2 validator record node slots pool member offset seen count i
    local low high owner_hex members_hash mapping native_key pool_app pool_id
    local discovered_validator='' discovered_node='' discovered_slots=''
    : > "$work/subjects"; : > "$work/pools"
    cut -f1 "$tmp/members" | address_hex | LC_ALL=C sort -u > "$work/member-hex"
    [[ -s $work/member-hex ]] || die 'no local participation key matches an active registration'
    members_hash=$(unhex "$(tr -d '\n' < "$work/member-hex")" | delegation_digest)
    if [[ $reti != 0 ]]; then
        if [[ -n ${reti_validator:-} ]]; then low=$reti_validator; high=$reti_validator
        else
            api "/v2/applications/$reti" "$work/reti"
            high=$(jq -er '.params."global-state"[]|select(.key=="bnVtVg==" and .value.type==2)|.value.uint|select(.>=0 and floor==. and .<1e15)' "$work/reti") || die 'could not resolve Réti validators'
            low=1
        fi
        for ((validator=low;validator<=high;validator++)); do
            record=$(delegation_box "$reti" "76$(word_hex "$validator")" "$work/roles") || die "could not read Réti validator $validator"
            [[ ${#record} -ge 464 && ${record:0:16} == "$(word_hex "$validator")" ]] || die 'invalid Réti validator record'
            for ((node=1;node<=8;node++)); do
                offset=$((${#record}-384+(node-1)*48)); slots=${record:offset:48}; seen=0; count=0
                for i in 0 16 32; do
                    pool=${slots:i:16}; [[ $pool != 0000000000000000 ]] || continue
                    member=$({ printf appID; unhex "$pool"; } | sha512_256)
                    count=$((count+1))
                    if grep -Fqx "$member" "$work/member-hex"; then
                        seen=$((seen+1))
                        pool_app=$((16#$pool))
                        pool_id=$(delegation_pool_number "$pool_app" "$validator" "$reti" "$work/pool-info" 2>/dev/null) || pool_id=''
                        printf 'Réti validator %s · node %s · pool %s(app %s) · %s\n' "$validator" "$node" "${pool_id:+$pool_id }" "$pool_app" "$(delegation_address "$member")" >&2
                    fi
                done
                (( seen )) || continue
                [[ -z $discovered_validator && $seen == "$count" && $seen -eq $(wc -l < "$work/member-hex") ]] || die 'local accounts span incomplete or multiple Réti assignments'
                discovered_validator=$validator; discovered_node=$node; discovered_slots=$slots
                owner_hex=${record:16:64}
                [[ $owner_hex != "$(printf '%064d' 0)" ]] || die 'Réti validator has no owner'
            done
        done
    fi
    if [[ -n ${reti_validator:-} && ( $discovered_validator != "$reti_validator" || $discovered_node != "$reti_node" ) ]]; then
        die 'configured Réti assignment does not match the running node'
    fi
    if [[ -n $discovered_validator ]]; then
        mapping="72$(word_hex "$discovered_validator")$(word_hex "$discovered_node")$discovered_slots$members_hash"
        record=$(delegation_box "$reti" "76$(word_hex "$discovered_validator")" "$work/roles") || die 'Réti owner unavailable'
        offset=$((${#record}-384+(discovered_node-1)*48))
        [[ ${record:16:64} == "$owner_hex" && ${record:offset:48} == "$discovered_slots" ]] || die 'Réti owner or assignment changed'
        delegation_address "$owner_hex" > "$work/subjects"
        printf '%s %s\n' "$discovered_validator" "$discovered_node" > "$work/reti-node"
    else
        native_key="6e$members_hash"; mapping=$native_key
        while IFS= read -r member; do delegation_address "$member" >> "$work/subjects"; done < "$work/member-hex"
        : > "$work/reti-node"
    fi
    { printf NodeUp/v1; unhex "$(word_hex "$app")$mapping"; } | delegation_digest
}
draw_delegation_qr() {
    awk 'NR%2 {top=$0; next} {draw($0);top=""} END {if(top!="")draw("")}
        function draw(bottom, i,line,a,b) {
            for(i=1;i<=length(top);i++){a=substr(top,i,1)=="1";b=substr(bottom,i,1)=="1";line=line (a?(b?"█":"▀"):(b?"▄":" "))}
            printf "\033[30;107m%s\033[0m\n",line
        }'
}
select_delegation_address() (
    set +x
    local choice response address phrase output screen prefix line
    if [[ -n ${enroll_address:-} ]]; then
        delegation_key "$enroll_address" >/dev/null || die 'invalid delegate address'
        printf '%s\n' "$enroll_address"
        return 0
    fi
    if [[ -n ${enroll_mode:-} ]]; then
        case $enroll_mode in
            ed25519) choice=2;;
            falcon) choice=1;;
            *) die 'unknown delegate mode';;
        esac
    else
        printf '%s\n' 'Choose the wallet that will approve upgrades (B)' \
            '1. New post-quantum Falcon-1024 address' '2. New classic Ed25519 address' '3. Existing account address' >&2
        printf 'Choose 1, 2 or 3: ' >&2
        IFS= read -r choice || die 'enrollment cancelled'
    fi
    case $choice in
        3) printf 'Enter the address of the wallet that will approve upgrades (B): ' >&2
           IFS= read -r address || die 'enrollment cancelled';;
        1|2)
            [[ -t 0 && -t 2 ]] || die 'key generation requires a private interactive terminal'
            [[ -x $bin/algokey ]] || die 'the selected installation needs algokey to generate an account'
            if ((EUID==0)); then trusted_path "$bin/algokey"; fi
            if [[ $choice == 1 ]]; then
                screen='Import Quantum account'; prefix='Address: '
                output=$("$bin/algokey" pq generate --scheme f1 --keyfile /dev/null 2>/dev/null) || die 'Falcon-1024 generation requires algokey with pq support'
            else
                screen='Recover an account > Algo25 (25 words)'; prefix='Public key: '
                output=$("$bin/algokey" generate 2>/dev/null) || die 'Ed25519 generation failed'
            fi
            while IFS= read -r line; do
                case $line in 'Private key mnemonic: '*) phrase=${line#Private key mnemonic: };; "$prefix"*) address=${line#"$prefix"};; esac
            done < <(printf '%s\n' "$output")
            unset output line
            [[ ${phrase:-} =~ ^[a-z]{1,8}([[:space:]][a-z]{1,8}){24}$ ]] && delegation_key "${address:-}" >/dev/null || die 'invalid algokey output'
            printf 'Private recovery phrase for B. Anyone with these words or this QR can sign as B.\n%s\n' "$phrase" >&2
            printf 'For optional Pera recovery choose %s, then Scan QR Code. Never enter words on a website.\n' "$screen" >&2
            printf '%s\n' "$phrase" | LC_ALL=C awk -v recovery=1 -f "$root/lib/payment-qr.awk" | draw_delegation_qr >&2 || die 'could not render recovery QR'
            if [[ -n ${enroll_mnemonic_out:-} ]]; then
                printf '%s\n' "$phrase" > "$enroll_mnemonic_out" || die 'cannot write the delegate words'
            fi
            unset phrase
            if [[ ${enroll_assume_yes:-0} == 1 ]]; then
                printf 'Delegate (B) %s\nVerify your backup against this address before funding the grant.\n' "$address" >&2
            else
                printf 'Delegate (B) %s\nSave the words and enter the address shown by your wallet to confirm the backup: ' "$address" >&2
                IFS= read -r response && [[ $response == "$address" ]] || die 'imported address does not match B; enrollment cancelled'
            fi;;
        *) die 'choose 1, 2 or 3';;
    esac
    delegation_key "$address" >/dev/null || die 'invalid delegate address or checksum'
    printf '%s\n' "$address"
)
show_delegation_qr() {
    local file=$1 d amount owner settle_by
    IFS=$'\t' read -r owner d amount settle_by < <(jq -er '[.owner,.escrow,.amount,(.settle_by//.expiry)]|@tsv' "$file")
    printf '\nRequired Pera sender and refund address (A)\n%s\n' "$owner" >&2
    printf 'Last settlement round: %s. First refund round: %s.\n' "$settle_by" "$((settle_by+1))" >&2
    printf 'perawallet://%s?amount=%s\n' "$d" "$amount" | LC_ALL=C awk -f "$root/lib/payment-qr.awk" |
        draw_delegation_qr >&2
    printf 'Destination (D)  %s\nAmount           %s microAlgos\nSelect A in Pera and leave the note empty.\n' "$d" "$amount" >&2
}
# Locate the confirmed PAY in algod's ordered block payset. Pending transaction
# cache eviction cannot hide a valid payment inside the accessible block window.
watch_delegation() {
    local work=$1 file=$2 registry_address=$3 cursor tip expiry owner escrow amount registry idx txid record balance balance_round kind settle_by
    IFS=$'\t' read -r cursor expiry owner escrow amount registry kind settle_by < <(jq -er '[.start,.expiry,.owner,.escrow,.amount,.registry,(.kind//0),(.settle_by//.expiry)]|@tsv' "$file")
    while :; do
        api /v2/status "$work/tip"
        tip=$(jq -er '."last-round"|select(.>0 and floor==.)' "$work/tip")
        record=$(delegation_box "$registry" "$(delegation_key "$escrow")" "$work/grant-state") || die 'could not read delegation escrow status'
        if [[ -n $record ]]; then
            if [[ $kind == 1 && $record == 00 ]]; then return 0; fi
            [[ $kind == 0 && ${#record} == 210 && ${record:208:2} == 01 && $tip -le $expiry ]] || die 'delegation is consumed, revoked or expired'
            return 0
        fi
        ((tip<settle_by)) || die "settlement window ended; refund to $owner after round $settle_by using the saved request"
        # A request can be old while its payment is recent. Only an included
        # payment ages out of the proof window.
        if ((cursor+1000<tip)); then cursor=$((tip-1000)); fi
        api "/v2/accounts/$escrow?exclude=all" "$work/watched-account"
        read -r balance balance_round < <(jq -er --arg d "$escrow" '
            select(.address==$d)|[.amount,.round]|select(all(.[];type=="number" and .>=0 and floor==.))|@tsv' "$work/watched-account") || die 'invalid escrow account'
        if ((balance==0 && cursor<=balance_round)); then cursor=$((balance_round+1)); fi
        while ((cursor<=tip)); do
            api "/v2/blocks/$cursor?format=json" "$work/block"
            idx=$(jq -er --arg a "$owner" --arg d "$escrow" --argjson q "$amount" --argjson r "$cursor" '
                .block|select(.rnd==$r)|[(.txns//[])|to_entries[]|select(.value.txn|
                    .type=="pay" and .snd==$a and .rcv==$d and .amt==$q and
                    ((keys-["type","snd","rcv","amt","fee","fv","lv"])|length==0))|.key]|first // "-"' "$work/block") || die 'invalid funding block'
            if [[ $idx != '-' ]]; then
                api "/v2/blocks/$cursor/txids" "$work/ids"
                txid=$(jq -er --argjson i "$idx" '.blockTxids[$i]|select(test("^[A-Z2-7]{52}\\z"))' "$work/ids") || die 'funding transaction ID unavailable'
                settle_delegation "$work" "$file" "$cursor" "$idx" "$txid" "$tip" "$registry_address" || die 'escrow settlement failed; keep the saved request and retry'
                break
            fi
            cursor=$((cursor+1))
        done
        if ((balance>0 && cursor>tip && balance_round<=tip)); then
            die "Funded escrow has no matching payment in the proof window. Keep the request for refund to $owner after round $settle_by."
        fi
        sleep 2
    done
}
# An optional display label. Ownership always uses the complete ledger address.
delegation_nfd() {
    [[ $2 == "$3" && $1 =~ ^[A-Z2-7]{58}$ ]] || return 1
    curl -q -fsS --proto '=https' --max-time 3 --max-filesize 32768 \
        "https://api.nf.domains/nfd/lookup?address=$1&view=tiny" 2>/dev/null |
        jq -er --arg a "$1" '.[$a].name|strings|select(test("^[a-z0-9.-]{1,253}\\.algo\\z"))' 2>/dev/null
}
# Called only from an operator-requested interactive scheduler preflight.
enroll_delegation() {
    local work="$tmp/enrollment" gate_state="$tmp/app" registry reti scope registry_address owner delegate expiry
    local minfee workfile first owner_key ids='' d existing response metadata addr last round_start key registration
    local settle_by tip delegation_request_version
    local rv='' rn='' nfd network data_file scope_now account_state
    [[ $terminal == true && $onboarding == true && -z $sync_problem ]] || die 'delegation enrollment requires a synchronized local node and an interactive terminal'
    [[ -x $bin/goal ]] || die "selected installation is missing $bin/goal"
    if ((EUID==0)); then
        for data_file in "$bin/goal" "$root/contract/delegation/escrow.teal" "$root/lib/payment-qr.awk" "$root/lib/delegation-pins.json"; do trusted_path "$data_file"; done
    fi
    mkdir -p "$work"
    registry=$(jq -er '.params."global-state"[]|select(.key=="ZGVsZWdhdGlvbg==" and .value.type==2)|.value.uint|select(.>0 and floor==. and .<1e15)' "$gate_state") || die 'missing delegation registry'
    reti=$(jq -er '.params."global-state"[]|select(.key=="cmVnaXN0cnk=" and .value.type==2)|.value.uint|select(.>=0 and floor==. and .<1e15)' "$gate_state") || die 'missing Réti registry ID'
    delegation_registry "$registry" "$work"
    registry_address=$(delegation_address "$({ printf appID; unhex "$(word_hex "$registry")"; } | sha512_256)")
    printf 'Participation keys on %s at round %s\n' "$data" "$round" >&2
    network=$(jq -er .mainnet_recovery.genesis_hash "$policy")
    while IFS= read -r key; do
        IFS=$'\t' read -r addr first last < <(jq -er '[.address,.key."vote-first-valid",.key."vote-last-valid"]|@tsv' <<< "$key")
        [[ $addr =~ ^[A-Z2-7]{58}$ ]] || die 'invalid participation account'
        nfd=$(delegation_nfd "$addr" "$genesis" "$network") || nfd=''
        response='unmatched or expired'
        if [[ -f $tmp/account-$addr ]] && grep -Fq "$addr"$'\t' "$tmp/members"; then
            registration=$(account_registration "$tmp/account-$addr" "$addr") || die 'invalid ledger participation'
            jq -s '.' <<< "$key" > "$work/display-key"
            participation_candidates "$work/display-key" > "$work/display-candidate"
            if registration_matches "$work/display-candidate" "$addr" "$registration"; then response=matched; fi
        fi
        printf '  %s  %s–%s  %s  %s\n' "$addr" "$first" "$last" "$response" "$nfd" >&2
    done < <(jq -c '.[]' "$tmp/keys")
    scope=$(discover_delegation_scope "$work" "$reti") || die 'cannot verify node ownership and scope'
    [[ $scope =~ ^[a-f0-9]{64}$ ]] || die 'invalid authorization scope'
    if [[ -s $work/reti-node ]]; then read -r rv rn < "$work/reti-node"; fi
    api /v2/transactions/params "$work/params.json"
    minfee=$(jq -er --arg g "$genesis" 'select(."genesis-hash"==$g)|."min-fee"|select(.>0 and .<=1000000 and floor==.)' "$work/params.json") || die 'unexpected network or fee'
    round_start=$round
    local anchor='' pending='' unfinished='' stale=false requests=() states=() idx=0 status backup
    while IFS= read -r owner; do
        owner_key=$(delegation_key "$owner") || die 'invalid grant owner'
        workfile="$config.delegation-$(unhex "$scope$owner_key" | delegation_digest).json"
        requests+=("$workfile"); status=new
        if [[ -e $workfile || -L $workfile ]]; then
            [[ -f $workfile && ! -L $workfile ]] || die 'invalid saved request file'
            if ((EUID==0)); then trusted_path "$workfile"; fi
            jq -e --arg owner "$owner" --arg s "$scope" --arg g "$genesis" --argjson app "$registry" \
                '.kind==0 and .owner==$owner and .scope==$s and .genesis==$g and .registry==$app' "$workfile" >/dev/null || die 'saved request does not match this owner and scope'
            d=$(compile_delegation "$work" "$workfile") || die 'invalid saved request'
            [[ $d == "$(jq -er .escrow "$workfile")" ]] || die 'could not reproduce saved escrow'
            existing=$(delegation_box "$registry" "$(delegation_key "$d")" "$work/record") || die 'could not read saved grant status'
            expiry=$(jq -er .expiry "$workfile")
            if [[ -n $existing ]]; then
                [[ ${#existing} == 210 && ${existing:208:2} =~ ^0[01]$ ]] || die 'invalid saved grant record'
                if [[ ${existing:208:2} == 00 ]] || ((round_start>expiry)); then status=ended
                else
                    status=live; anchor=${anchor:-$workfile}
                    if ! jq -e --arg id "$(delegation_key "$d")" '(.delegation_grants//[])|index($id)!=null' "$config" >/dev/null; then unfinished=${unfinished:-$workfile}; fi
                fi
            elif ((round_start >= $(jq -er '.settle_by//.expiry' "$workfile"))); then
                api "/v2/accounts/$d?exclude=all" "$work/escrow-account"
                jq -e --arg d "$d" '.address==$d and .amount==0' "$work/escrow-account" >/dev/null || die "settlement ended; refund the funded escrow using $workfile before starting a new request"
                status=ended
            else status=pending; pending=${pending:-$workfile}; fi
            if [[ $status == ended ]]; then stale=true; fi
        fi
        states+=("$status")
    done < "$work/subjects"
    metadata=${pending:-$unfinished}
    if [[ -z $metadata && $stale == false ]]; then metadata=$anchor; fi
    printf '%s\n' "If B's keys are lost, each owner (A) can revoke its grant using the saved public request and authorize a new B. Only A needs to sign." >&2
    if [[ -n $metadata ]]; then
        delegate=$(jq -er .delegate "$metadata"); expiry=$(jq -er .expiry "$metadata")
        # Resolve all pending terms before asking any owner for another payment.
        for ((idx=0;idx<${#requests[@]};idx++)); do
            if [[ ${states[idx]} == pending ]]; then
                jq -e --arg d "$delegate" --argjson e "$expiry" '.delegate==$d and .expiry==$e' "${requests[idx]}" >/dev/null ||
                    die "pending request has different delegate or expiry: ${requests[idx]}"
            fi
        done
        idx=0
        printf 'Resuming the saved public request %s\n' "$metadata" >&2
    else
        delegate=$(select_delegation_address) || die 'delegate selection cancelled'
        if [[ -n ${enroll_expiry:-} ]]; then
            expiry=$enroll_expiry
        else
            printf 'Enter the last round of delegated authority (current round %s): ' "$round_start" >&2
            IFS= read -r expiry || die 'enrollment cancelled'
        fi
    fi
    [[ $expiry =~ ^[1-9][0-9]{0,14}$ && $expiry -gt $round_start ]] || die 'delegation expiry must be in the future'
    printf 'Gate %s · registry %s · scope %s\nDelegate (B) %s · expires at round %s\n' "$app" "$registry" "$scope" "$delegate" "$expiry" >&2
    printf 'Required senders (A), each also the refund destination after the settlement deadline:\n' >&2
    cat "$work/subjects" >&2
    if [[ ${enroll_assume_yes:-0} == 1 ]]; then
        printf 'Amount per grant: %s microAlgos.\n' "$((100000+57300+(16+12*259)*minfee))" >&2
    else
        printf 'Amount per grant: %s microAlgos. Type yes to continue: ' "$((100000+57300+(16+12*259)*minfee))" >&2
        IFS= read -r response && [[ $response == yes ]] || die 'enrollment cancelled'
    fi
    while IFS= read -r owner; do
        owner_key=$(delegation_key "$owner") || die 'invalid owner address'
        workfile=${requests[idx]}; status=${states[idx]}; idx=$((idx+1))
        if [[ $status == ended ]] || { [[ $status == live ]] && ! jq -e --arg d "$delegate" --argjson e "$expiry" '.delegate==$d and .expiry==$e' "$workfile" >/dev/null; }; then
            backup="$workfile.$(jq -er .escrow "$workfile").saved"
            if [[ -e $backup || -L $backup ]]; then
                [[ ! -L $backup && $backup -ef $workfile ]] || die "saved request archive already exists: $backup"
            else ln "$workfile" "$backup" || die 'could not preserve old grant request'; fi
            rm -- "$workfile"
            printf 'Previous request preserved at %s\n' "$backup" >&2
            if [[ $status == live ]]; then printf 'This previous grant stays valid until expiry or owner revocation.\n' >&2; fi
        fi
        d=$(prepare_delegation "$work" "$workfile" "$owner" "$delegate" "$registry" "$expiry" "$scope" 0 "$genesis" "$round_start" "$minfee") || die "cannot prepare or resume request: $workfile"
        existing=$(delegation_box "$registry" "$(delegation_key "$d")" "$work/record") || die 'could not read delegation escrow status'
        if [[ -z $existing ]]; then
            if [[ -n $rv ]]; then
                local roles offset old_slots
                roles=$(delegation_box "$reti" "76$(word_hex "$rv")" "$work/roles") || die 'cannot recheck Réti validator'
                offset=$((${#roles}-384+(rn-1)*48)); old_slots=${roles:offset:48}
                scope_now=$({ printf NodeUp/v1; unhex "$(word_hex "$app")72$(word_hex "$rv")$(word_hex "$rn")$old_slots"; unhex "$(tr -d '\n' < "$work/member-hex")" | openssl dgst -sha256 -binary; } | delegation_digest)
                [[ ${roles:16:64} == "$owner_key" && $scope_now == "$scope" ]] || die 'Réti ownership or pool assignment changed'
            fi
            api "/v2/accounts/$d?exclude=all" "$work/escrow-account"
            account_state=$(jq -er --arg d "$d" 'select(.address==$d)|.amount|select(.>=0 and floor==.)' "$work/escrow-account") || die 'cannot verify escrow balance'
            if [[ $account_state == 0 ]]; then
                api /v2/status "$work/tip"
                tip=$(jq -er '."last-round"' "$work/tip")
                settle_by=$(jq -er '.settle_by//.expiry' "$workfile")
                ((tip+1<settle_by)) || die "insufficient rounds to fund and settle; preserve the saved request and start a fresh enrollment"
                printf 'Saved request %s. Fund it once.\n' "$workfile" >&2
                show_delegation_qr "$workfile"
            else printf 'Escrow already funded. Checking the confirmed payment.\n' >&2; fi
        fi
        watch_delegation "$work" "$workfile" "$registry_address"
        ids+="$(delegation_key "$d") "
    done < "$work/subjects"
    # Preserve the configuration's permissions, including existing group read access.
    local staged
    staged=$(mktemp "$config.XXXXXXXX")
    if ! cp -p "$config" "$staged" || ! jq --arg ids "${ids% }" --arg rv "$rv" --arg rn "$rn" \
        '.delegation_grants=($ids|split(" ")) | if $rv!="" then .reti_validator=($rv|tonumber)|.reti_node=($rn|tonumber) else . end' "$config" > "$staged"; then
        rm -f -- "$staged"; die 'cannot persist enrollment profile'
    fi
    # Promote a v0.5.0 retained backup while its exact pre-renewal config
    # still matches. A changed installation keeps its original refusal.
    local plan="$state/previous/plan"
    if [[ -f $plan ]] && jq -e --arg c "$(hash_file "$config")" '.native==2 and .config==$c and .profile_identity==null' "$plan" >/dev/null; then
        jq --arg identity "$(profile_identity "$config")" '.profile_identity=$identity' "$plan" > "$plan.new"
        mv -f "$plan.new" "$plan"
    fi
    mv -f "$staged" "$config"
    reti_validator=$rv; reti_node=$rn
}
# The stored public request is sufficient even if the owner's participation
# keys have moved. A refund requires only the genesis, escrow and expiry.
manage_delegation() {
    local file=$1 work owner delegate expiry registry scope escrow key fee amount record reply until
    local revocation_file revocation_address registry_address settle_by delegation_request_version
    work=$(mktemp -d "$tmp/manage.XXXXXXXX")
    if ((EUID==0)); then trusted_path "$bin/goal"; trusted_path "$root/contract/delegation/escrow.teal"; fi
    jq -e --arg g "$genesis" '(.version==1 or .version==2) and .genesis==$g' "$file" >/dev/null || die 'request is for a different network or version'
    escrow=$(compile_delegation "$work" "$file") || die 'cannot reconstruct request'
    [[ $escrow == "$(jq -er .escrow "$file")" ]] || die 'saved escrow address differs from compiled program'
    IFS=$'\t' read -r owner delegate expiry registry scope < <(jq -er '[.owner,.delegate,.expiry,.registry,.scope]|@tsv' "$file")
    api /v2/transactions/params "$work/terms"
    fee=$(jq -er --arg g "$genesis" 'select(."genesis-hash"==$g)|."min-fee"|select(type=="number" and .>0 and .<=1000000 and floor==.)' "$work/terms") || die 'invalid network fee'
    if [[ $action == refund-delegation ]]; then
        settle_by=$(jq -er '.settle_by//.expiry' "$file")
        ((round>=settle_by)) || die "escrow refundable after round $settle_by"
        api "/v2/accounts/$escrow?exclude=all" "$work/account"
        amount=$(jq -er --arg d "$escrow" 'select(.address==$d)|.amount|select(type=="number" and .>=0 and floor==.)' "$work/account") || die 'invalid escrow account'
        if ((amount==0)); then printf 'Escrow %s has zero balance.\n' "$escrow"; return; fi
        printf 'Closing %s to original sender %s at a fee of %s microAlgos.\n' "$escrow" "$owner" "$fee"
        delegation_goal clerk send -f "$escrow" -t "$owner" -a 0 --close-to "$owner" --fee "$fee" \
            --firstvalid "$((round+1))" --lastvalid "$((round+13))" --out "$work/refund"
        delegation_goal clerk sign -i "$work/refund" -o "$work/signed" --program "$work/escrow.teal"
        delegation_goal clerk rawsend -f "$work/signed"
        return
    fi
    [[ $terminal == true && $(jq -er .kind "$file") == 0 ]] || die 'revocation requires an interactive terminal and a grant request'
    delegation_registry "$registry" "$work"
    key=$(delegation_key "$escrow")
    record=$(delegation_box "$registry" "$key" "$work/record") || die 'cannot verify grant'
    [[ ${#record} == 210 && ${record:0:208} == "$(delegation_key "$owner")$(delegation_key "$delegate")$scope$(word_hex "$expiry")" ]] || die 'grant does not match request'
    if [[ ${record:208:2} == 00 || $round -ge $expiry ]]; then printf 'Delegated authority has ended.\n'; return; fi
    [[ ${record:208:2} == 01 ]] || die 'invalid grant status'
    revocation_file="$(dirname "$file")/revoke-$key.json"
    if ((EUID==0)); then trusted_path "$root/lib/payment-qr.awk"; fi
    if [[ -e $revocation_file || -L $revocation_file ]]; then
        [[ -f $revocation_file && ! -L $revocation_file ]] || die 'invalid saved revocation request'
        if ((EUID==0)); then trusted_path "$revocation_file"; fi
        jq -e --arg owner "$owner" --arg s "$key" --arg g "$genesis" --argjson app "$registry" \
            '.kind==1 and .owner==$owner and .delegate==$owner and .scope==$s and .genesis==$g and .registry==$app' "$revocation_file" >/dev/null ||
            die 'saved revocation request does not match this grant'
        local saved_d saved_box saved_deadline saved_amount backup
        saved_d=$(compile_delegation "$work" "$revocation_file") || die 'invalid saved revocation request'
        [[ $saved_d == "$(jq -er .escrow "$revocation_file")" ]] || die 'could not reproduce saved revocation escrow'
        saved_box=$(delegation_box "$registry" "$(delegation_key "$saved_d")" "$work/revoke-record") || die 'could not read saved revocation status'
        if [[ -z $saved_box ]]; then
            saved_deadline=$(jq -er '.settle_by//.expiry' "$revocation_file")
            api "/v2/accounts/$saved_d?exclude=all" "$work/saved-revoke"
            saved_amount=$(jq -er --arg d "$saved_d" 'select(.address==$d)|.amount|select(type=="number" and .>=0 and floor==.)' "$work/saved-revoke") ||
                die 'invalid revocation escrow account'
            if (( round >= saved_deadline )) || { (( saved_amount == 0 )) && { (( round+1 >= saved_deadline )) || ! jq -e --argjson f "$fee" '.min_fee==$f' "$revocation_file" >/dev/null; }; }; then
                backup="$revocation_file.$saved_d.saved"
                if [[ -e $backup || -L $backup ]]; then
                    [[ ! -L $backup && $backup -ef $revocation_file ]] || die "saved request archive already exists: $backup"
                else ln "$revocation_file" "$backup" || die 'could not preserve old revocation request'; fi
                rm -- "$revocation_file"
                printf 'Previous request preserved at %s\n' "$backup" >&2
                if (( saved_amount > 0 )); then printf 'Settlement ended for %s; refund it using %s\n' "$saved_d" "$backup" >&2; fi
            fi
        fi
    fi
    until=$expiry
    printf 'Revoke grant %s from %s to %s for %s microAlgos. Type yes to continue: ' "$escrow" "$owner" "$delegate" "$((115700+16*fee))" >&2
    IFS= read -r reply && [[ $reply == yes ]] || die 'revocation cancelled'
    revocation_address=$(prepare_delegation "$work" "$revocation_file" "$owner" "$owner" "$registry" "$until" "$key" 1 "$genesis" "$round" "$fee") || die 'cannot prepare revocation'
    api "/v2/accounts/$revocation_address?exclude=all" "$work/account"
    amount=$(jq -er --arg d "$revocation_address" 'select(.address==$d)|.amount|select(type=="number" and .>=0 and floor==.)' "$work/account") || die 'invalid revocation escrow account'
    printf 'Saved revocation request %s\n' "$revocation_file" >&2
    if ((amount==0)); then
        settle_by=$(jq -er '.settle_by//.expiry' "$revocation_file")
        read_synced_round
        ((round+1<settle_by)) || die "insufficient rounds to fund and settle; preserve the saved revocation request"
        show_delegation_qr "$revocation_file"
    fi
    registry_address=$(delegation_address "$({ printf appID; unhex "$(word_hex "$registry")"; } | sha512_256)")
    watch_delegation "$work" "$revocation_file" "$registry_address"
    printf 'Revoked grant %s.\n' "$escrow"
}
