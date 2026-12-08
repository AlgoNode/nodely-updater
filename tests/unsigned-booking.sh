# shellcheck shell=bash
# All signatures in this suite are added outside the operator's generator.
target_hex=$(printf '%s' "$target" | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n')
ln -s "$bin/goal" "$bin/goal.exe"
generate_booking() {
    local kind=$1 grant_id=$2 expected=$3
    shift 3
    local config=$lab/$kind.json unsigned=$lab/$kind.txn
    "$root/updater.sh" configure --controller goal --data-dir "$ALGORAND_DATA" --state-dir "$lab/state" --creator "$owner" \
        --app-id "$gate" --genesis-hash "$genesis" --mirror https://fixture.invalid "$@" |
        jq --arg id "$grant_id" '.delegation_grants=[$id]' > "$config"
    local requested=0 encoded priority=() ps_priority=()
    if [[ $kind == renewal ]]; then requested=1; priority=(--priority); ps_priority=(-Priority); fi
    "$root/updater.sh" booking-request "$config" --target "$target_hex" --expiry 800 ${priority[@]+"${priority[@]}"} --out "$unsigned" > "$lab/$kind-display"
    grep -F "Permit deposit $expected microAlgos" "$lab/$kind-display"
    grep -F "delegate $grant_delegate" "$lab/$kind-display"
    pwsh -NoProfile -File "$root/tests/unsigned-booking.ps1" "$config" "$target_hex" "$unsigned.ps" ${ps_priority[@]+"${ps_priority[@]}"} > "$lab/$kind-ps-display"
    grep -F "Permit deposit $expected microAlgos" "$lab/$kind-ps-display"
    encoded=$(unhex "$(word_hex "$requested")" | openssl base64 -A)
    for tx in "$unsigned" "$unsigned.ps"; do
        goal clerk inspect "$tx" | sed '/^.*\[[0-9][0-9]*\]$/d' |
            jq -se --arg window "$encoded" 'all(.[]; has("sig") or has("lsig") or has("msig") or has("pqsig") | not)
                and last.txn.apaa[-1]==$window' >/dev/null
        goal clerk simulate --allow-empty-signatures -t "$tx" -o "$lab/simulation"
        jq -e '."txn-groups"|length==1 and all(.[];has("failure-message")|not)' "$lab/simulation" >/dev/null
    done
    if [[ $kind != renewal ]]; then unsigned=$unsigned.ps; fi
    goal clerk sign -i "$unsigned" -o signed
    goal clerk rawsend -f signed > booked
    grep -F 'committed in round' booked
}
generate_booking native "$granthex" "$((2500+400*(33+232)))"
generate_booking renewal "$granthex" 0
assign_pool() {
    goal app call --from "$owner" --app-id "$reti" --app-arg str:set --app-arg "addr:$owner" --app-arg "addr:$grant_delegate" \
        --app-arg "int:$reti" --box b64:dgAAAAAAAAAB >/dev/null
}
assign_pool
goal account addpartkey -a "$pool" --roundFirstValid 1 --roundLastValid 900 >/dev/null
inventory() {
    printf 'X-Algo-API-Token: %s\n' "$(cat "$ALGORAND_DATA/algod.admin.token")" | curl -q --noproxy '*' -fsS --header @- "http://$endpoint/v2/participation"
}
key_info=$(inventory | jq -ce --arg p "$pool" '.[]|select(.address==$p)|.key')
fields=()
for f in vote-participation-key selection-participation-key state-proof-key; do fields+=(--app-arg "b64:$(jq -er --arg f "$f" '.[$f]' <<< "$key_info")"); done
for f in vote-first-valid vote-last-valid vote-key-dilution; do fields+=(--app-arg "int:$(jq -er --arg f "$f" '.[$f]' <<< "$key_info")"); done
goal app call --from "$owner" --app-id "$reti" --app-arg str:online "${fields[@]}" --fee 3000 >/dev/null
while read -r part; do goal account deletepartkey --partkeyid "$part" >/dev/null; done < <(inventory | jq -r --arg pool "$pool" '.[]|select(.address!=$pool)|.id')
rawkey="72$(word_hex 1)$(word_hex 1)"
poolhash=$(unhex "$(delegation_key "$pool")" | delegation_digest)
scope=$({ printf NodeUp/v1; unhex "$(word_hex "$gate")$rawkey$(word_hex "$reti")$(word_hex 0)$(word_hex 0)$poolhash"; } | delegation_digest)
reti_grant=$(source "$root/tests/private-grants.sh"; delegation=$app; private_grant "$owner" "$grant_delegate" "$scope")
generate_booking reti "$(delegation_key "$reti_grant")" "$((2500+400*(17+288)))" --reti-validator 1 --reti-node 1
echo 'PASS unsigned native, replacement and Réti bookings signed independently and accepted on ledger'
