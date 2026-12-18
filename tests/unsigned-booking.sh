# shellcheck shell=bash
# All signatures in this suite are added outside the operator's generator.
target_hex=$(printf '%s' "$target" | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n')
ln -s "$bin/goal" "$bin/goal.exe"
make_config() {
    local config=$1 grant_id=$2
    shift 2
    "$root/updater.sh" configure --controller goal --data-dir "$ALGORAND_DATA" --state-dir "$lab/state" --creator "$owner" \
        --app-id "$gate" --genesis-hash "$genesis" --mirror https://fixture.invalid "$@" |
        jq --arg id "$grant_id" '.delegation_grants=[$id]' > "$config"
}
generate_booking() {
    local kind=$1 grant_id=$2 expected=$3
    shift 3
    local config=$lab/$kind.json unsigned=$lab/$kind.txn
    [[ -s $config ]] || make_config "$config" "$grant_id" "$@"
    local requested=0 encoded priority=() ps_priority=()
    if [[ $kind == renewal ]]; then requested=1; priority=(--priority); ps_priority=(-Priority); fi
    "$root/updater.sh" booking-request "$config" --target "$target_hex" --expiry 8000 ${priority[@]+"${priority[@]}"} --out "$unsigned" > "$lab/$kind-display"
    grep -F "Permit deposit $expected microAlgos" "$lab/$kind-display"
    grep -F "delegate $grant_delegate" "$lab/$kind-display"
    local files=("$unsigned")
    # The PowerShell client is checked where pwsh is installed.
    if command -v pwsh >/dev/null; then
        pwsh -NoProfile -File "$root/tests/unsigned-booking.ps1" "$config" "$target_hex" "$unsigned.ps" ${ps_priority[@]+"${ps_priority[@]}"} > "$lab/$kind-ps-display"
        grep -F "Permit deposit $expected microAlgos" "$lab/$kind-ps-display"
        files+=("$unsigned.ps")
    fi
    encoded=$(unhex "$(word_hex "$requested")" | openssl base64 -A)
    for tx in "${files[@]}"; do
        goal clerk inspect "$tx" | sed '/^.*\[[0-9][0-9]*\]$/d' |
            jq -se --arg window "$encoded" 'all(.[]; has("sig") or has("lsig") or has("msig") or has("pqsig") | not)
                and last.txn.apaa[-2]==$window and last.txn.apaa[-1]=="AA=="' >/dev/null
        goal clerk simulate --allow-empty-signatures -t "$tx" -o "$lab/simulation"
        jq -e '."txn-groups"|length==1 and all(.[];has("failure-message")|not)' "$lab/simulation" >/dev/null
    done
    if [[ $kind != renewal ]]; then unsigned=${files[-1]}; fi
    goal clerk sign -i "$unsigned" -o signed
    goal clerk rawsend -f signed > booked
    grep -F 'committed in round' booked
}
# (7.15) B088 "no key on the node": set-level and decline-release write unsigned groups that the delegate signs
# off the node; the first level record is paid in the same group, a decline needs no payment.
level_box() {
    local key
    key=6c6e$(unhex "$(delegation_key "$owner")" | openssl dgst -sha256 -r | cut -d' ' -f1)
    api "/v2/applications/$gate/box?name=b64:$(unhex "$key" | openssl base64 -A | jq -sRr @uri)" | jq -er .value | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n'
}
# The PowerShell client writes the same request where pwsh is installed; its file is the one sent for a raise, a
# change of level, a second decline and a lowering. Every level request is signed with algokey, as a delegate signs
# off the node: algokey sign (Ed25519) here, algokey pq (Falcon-1024) in tests/delegation-registry.sh f1.
# The delegate's words go from kmd into the key file without being printed.
algokey import -f "$lab/delegate-ed25519.key" -m "$(goal account export -a "$grant_delegate" | sed -E 's/^[^"]*"([^"]*)".*$/\1/')" >/dev/null
level_request() {
    local name=$1 expected=$2 sent ps_args=()
    shift 2
    "$root/updater.sh" "$@" --out "$lab/$name.txn" > "$lab/$name-display"
    grep -F "Deposit $expected microAlgos to " "$lab/$name-display"
    local files=("$lab/$name.txn")
    if command -v pwsh >/dev/null; then
        local ps_target=$target_hex
        case $1 in set-level) ps_args=(-Request set-level -Level "$4");; decline-release) ps_args=(-Request decline-release); ps_target=$4;; esac
        pwsh -NoProfile -File "$root/tests/unsigned-booking.ps1" "$2" "$ps_target" "$lab/$name.ps.txn" "${ps_args[@]}" > "$lab/$name-ps-display"
        grep -F "Deposit $expected microAlgos to " "$lab/$name-ps-display"
        files+=("$lab/$name.ps.txn")
    fi
    for tx in "${files[@]}"; do
        goal clerk inspect "$tx" | sed '/^.*\[[0-9][0-9]*\]$/d' |
            jq -se 'all(.[]; has("sig") or has("lsig") or has("msig") or has("pqsig") | not)' >/dev/null
        goal clerk simulate --allow-empty-signatures -t "$tx" -o "$lab/simulation"
        jq -e '."txn-groups"|length==1 and all(.[];has("failure-message")|not)' "$lab/simulation" >/dev/null
    done
    sent=${files[0]}; if [[ $name != set-level && $name != decline ]]; then sent=${files[-1]}; fi
    algokey sign -k "$lab/delegate-ed25519.key" -t "$sent" -o signed >/dev/null
    goal clerk rawsend -f signed > booked
    grep -F 'committed in round' booked
}
# The first opt-in comes before any booking: it pays the level record, the permit and the receipt (section 9.1),
# from the configured grants.
make_config "$lab/native.json" "$granthex"
level_request set-level "$((2500+400*(34+99+32) + 2500+400*(33+233) + 2500+400*(34+56) + 22100))" set-level "$lab/native.json" --level critical
grep -F "(level record $((2500+400*(34+99+32))), permit and receipt $((2500+400*(33+233) + 2500+400*(34+56) + 22100)))" "$lab/set-level-display"
[[ $(level_box | cut -c1-4) == 0104 && $(level_box | cut -c5-68) == "$(printf '%064d' 0)" ]]
# The receipt the opt-in paid stays, so the first manual booking pays nothing more.
generate_booking native "$granthex" 0
generate_booking renewal "$granthex" 0
level_request decline "0" decline-release "$lab/native.json" --target "$target_hex"
[[ $(level_box | cut -c1-2) == 01 && $(level_box | cut -c5-68) == "$target_hex" ]]
level_request raise "0" set-level "$lab/native.json" --level all
[[ $(level_box | cut -c1-2) == 03 && $(level_box | cut -c5-68) == "$target_hex" ]]
# Level 2 (no-consensus): both clients write level byte 02 as setLevel's sixth argument, and the gate stores it.
level_request middle "0" set-level "$lab/native.json" --level no-consensus
for tx in "$lab/middle.txn" "$lab/middle.ps.txn"; do
    [[ ! -e $tx ]] || goal clerk inspect "$tx" | sed '/^.*\[[0-9][0-9]*\]$/d' | jq -se 'last.txn.apaa[6]=="Ag=="' >/dev/null
done
[[ $(level_box | cut -c1-2) == 02 && $(level_box | cut -c5-68) == "$target_hex" ]]
# One declined binary at a time: declining another says which one becomes bookable again.
other_hex=$(printf 'ab%.0s' {1..32})
level_request redecline "0" decline-release "$lab/native.json" --target "$other_hex"
for display in "$lab/redecline-display" "$lab/redecline-ps-display"; do
    [[ ! -e $display ]] || grep -F "Replaces the earlier declined binary $target_hex; that binary becomes automatically bookable again" "$display"
done
[[ $(level_box | cut -c5-68) == "$other_hex" ]]
# Lowering to manual keeps the level record while a binary is declined, so a later raise still refuses it.
level_request lower "0" set-level "$lab/native.json" --level manual
grep -F "Keeps the declined binary $other_hex" "$lab/lower-display"
[[ $(level_box | cut -c1-2) == 00 && $(level_box | cut -c5-68) == "$other_hex" ]]
echo 'PASS (7.15) B088 "no key on the node": unsigned set-level (the first opt-in, before any booking, paying the level record, permit and receipt) and decline-release groups signed off the node with algokey (Ed25519) and accepted on ledger; a raise, a change to no-consensus (level byte 02) and a lowering to manual keep the declined binary'
# The documented reset when the manual record still carries a decline.
level_request clear-decline 0 decline-release "$lab/native.json" --target "$(printf '%064d' 0)"
for display in "$lab/clear-decline-display" "$lab/clear-decline-ps-display"; do
    [[ ! -e $display ]] || grep -F 'This deletes the level record and automatic booking history' "$display"
done
level_request restore 68500 set-level "$lab/native.json" --level critical
[[ $(level_box | cut -c1-2) == 01 && $(level_box | cut -c5-198) == "$(printf '%0194d' 0)" ]]
echo 'PASS clearing the last decline at manual deletes history and restoring the level pays only the level deposit'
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
generate_booking reti "$(delegation_key "$reti_grant")" "$((2500+400*(17+289) + 2500+400*(18+56) + 16100))" --reti-validator 1 --reti-node 1
echo 'PASS unsigned native, replacement and Réti bookings signed independently and accepted on ledger'
