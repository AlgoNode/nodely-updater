# shellcheck shell=bash
# Used by the two-node booked upgrade fixture. Bootstrap the actual pool
# account and let consensus advance its balance lookback on the independent peer.
start_reti_pool() {
    printf '#pragma version 11\nint 1\n' > "$lab/reti-clear.teal"
    registry=$(goal app create --creator "$owner" --approval-prog "$root/tests/fixtures/booking-registry.teal" --clear-prog "$lab/reti-clear.teal" --global-byteslices 1 --global-ints 0 --local-ints 0 --local-byteslices 0 | awk '/Created app with app index/{print $NF}')
    pool=$(goal app info --app-id "$registry" | awk '/Application account:/{print $NF}')
    goal clerk send -f "$owner" -t "$pool" -a 200000000000000 >/dev/null
    vbox=b64:dgAAAAAAAAAB
    goal app call --from "$owner" --app-id "$registry" --app-arg str:set --app-arg "addr:$owner" --app-arg "addr:$admin" --app-arg "int:$registry" --box "$vbox" >/dev/null
    goal account addpartkey -a "$pool" --roundFirstValid 1 --roundLastValid 5000 >/dev/null
    local inventory key f part
    inventory=$(cat "$ALGORAND_DATA/algod.net")
    localparts() { curl -fsS --noproxy '*' -H "X-Algo-API-Token: $(cat "$ALGORAND_DATA/algod.admin.token")" "http://127.0.0.1:${inventory##*:}/v2/participation"; }
    key=$(localparts | jq -ce --arg p "$pool" '.[]|select(.address==$p)|.key')
    local fields=()
    for f in vote-participation-key selection-participation-key state-proof-key; do fields+=(--app-arg "b64:$(jq -er --arg f "$f" '.[$f]' <<< "$key")"); done
    for f in vote-first-valid vote-last-valid vote-key-dilution; do fields+=(--app-arg "int:$(jq -er --arg f "$f" '.[$f]' <<< "$key")"); done
    goal app call --from "$owner" --app-id "$registry" --app-arg str:online "${fields[@]}" --fee 3000 >/dev/null
    lookback=$(( $(api /v2/status | jq -er '."last-round"') + 322 ))
    while read -r part; do goal account deletepartkey --partkeyid "$part" >/dev/null; done < <(localparts | jq -r --arg p "$pool" '.[]|select(.address!=$p)|.id')
    echo "Réti voting balance ready at round $lookback"
}
book_reti_pool() {
    local slots rkey bkey deadline=$((SECONDS+1500))
    while (( $(api /v2/status | jq -er '."last-round"') < lookback )); do ((SECONDS<deadline)) || return 1; sleep 6; done
    rkey=$(printf 'r\0\0\0\0\0\0\0\1\0\0\0\0\0\0\0\1' | openssl base64 -A)
    bkey=$({ printf b; printf '%s' "$rkey" | openssl base64 -A -d; } | openssl base64 -A)
    slots=$(python3 -c 'import struct,sys,base64;print(base64.b64encode(struct.pack(">QQQ",int(sys.argv[1]),0,0)).decode())' "$registry")
    local poolkey scope grant rawkey="72$(word_hex 1)$(word_hex 1)"
    poolkey=$(delegation_key "$pool")
    scope=$(private_scope "$rawkey$(word_hex "$registry")$(word_hex 0)$(word_hex 0)$(unhex "$poolkey" | delegation_digest)")
    grant=$(private_grant "$owner" "$delegate" "$scope")
    goal app method --app-id "$app" --from "$delegate" --method 'bookReti(byte[32],byte[32],byte[32],uint64,uint64,uint64,byte[24],byte[32],uint64,uint8)void' \
        "${args[@]}" --arg 1 --arg 1 --arg "\"$slots\"" --arg "$(json_bytes "$(delegation_key "$grant")")" --arg 0 --arg 0 --fee 100000 \
        --access --foreign-app "$delegation" --foreign-app "$registry" --app-account "$pool" --box "$delegation,addr:$grant" --box "$registry,$vbox" \
        --box "b64:$rkey" --box "b64:$bkey" --box "b64:$(unhex "6d$rawkey" | openssl base64 -A)" --box "b64:$(release_box "${t#b64:}")" --box str:calendar --out "$lab/book"
    send_booking "$delegate" "$reti_permit_rent"
    receipt=$(api "/v2/applications/$app/box?name=b64:$(printf '%s' "$rkey" | jq -sRr @uri)" | jq -er .value | python3 -c 'import sys,base64;print(base64.b64encode(base64.b64decode(input())[113:169]).decode())')
}
