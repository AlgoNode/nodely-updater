#!/bin/bash
# Exercise native Falcon-1024 transaction envelopes on an ephemeral private ledger.
set -Eeuo pipefail
trap 'echo "Private ledger check failed at line $LINENO" >&2' ERR
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
lab=$(mktemp -d)
net=$lab/network
export ALGORAND_DATA=$net/Node
cleanup() {
    if [[ -d $ALGORAND_DATA ]]; then goal network stop -r "$net" >/dev/null || :; fi
    rm -rf -- "$lab"
}
trap cleanup EXIT
# The updater checks that one daemon owns its binary. Each private network
# gets a separate inode even when multiple acceptance jobs share the host.
mkdir "$lab/bin"
for tool in algod goal kmd algocfg algokey; do cp "$(command -v "$tool")" "$lab/bin/$tool"; done
export PATH=$lab/bin:$PATH
cat > "$lab/template.json" <<'JSON'
{"Genesis":{"LastPartKeyRound":1000,"Wallets":[{"Name":"Validator","Stake":0.5,"Online":true},{"Name":"Other","Stake":99.5,"Online":true}]},"Nodes":[{"Name":"Node","Wallets":[{"Name":"Validator","ParticipationOnly":false}]}]}
JSON
goal network create --devMode -r "$net" -n f1qa -t "$lab/template.json" >/dev/null
algocfg set -d "$ALGORAND_DATA" -p EndpointAddress -v '127.0.0.1:0'
goal network start -r "$net" >/dev/null
endpoint=$(cat "$ALGORAND_DATA/algod.net")
[[ $endpoint =~ ^127\.0\.0\.1:[0-9]+$ ]]
api() {
    printf 'X-Algo-API-Token: %s\n' "$(cat "$ALGORAND_DATA/algod.token")" |
        curl -q --noproxy '*' -fsS --header @- "http://$endpoint$1"
}
generate() {
    # The generation output includes a recovery mnemonic.
    algokey pq generate --scheme f1 --keyfile "$1" >/dev/null
    algokey pq info --keyfile "$1" | awk '/Address:/{print $NF}'
}
creator=$(generate "$lab/creator.key")
validator=$(generate "$lab/validator.key")
admin=$(generate "$lab/admin.key")
third=$(generate "$lab/third.key")
parent=$(jq -er '.alloc[] | select(.comment=="Validator") | .addr' "$ALGORAND_DATA/genesis.json")
for account in "$creator" "$validator" "$admin" "$third"; do
    [[ $account =~ ^[A-Z2-7]{58}$ ]]
    goal clerk send -f "$parent" -t "$account" -a 10000000 >/dev/null
done
fee=$(api /v2/transactions/params | jq -er '."min-fee" * 3')
unsigned=$lab/unsigned.txn
signed=$lab/signed.txn
# Inspect algod's confirmed transaction, including signature category and scheme.
submit() {
    local key=$1 txid
    algokey pq sign --keyfile "$key" --txfile "$unsigned" --outfile "$signed"
    goal clerk rawsend -f "$signed" > "$lab/submission"
    txid=$(awk '/^Raw transaction ID /{print $4}' "$lab/submission")
    [[ $txid =~ ^[A-Z2-7]{52}$ ]]
    api "/v2/transactions/pending/$txid" > "$lab/confirmed.json"
    # algod's JSON encoding of the two scheme bytes "f1" is base64 "ZjE=".
    jq -e '."confirmed-round">0 and .txn.pqsig.sch=="ZjE=" and
        (.txn.pqsig.pk|length)>0 and (.txn.pqsig.sig|length)>0 and
        (.txn | has("lsig") or has("sig") or has("msig") | not)' "$lab/confirmed.json" >/dev/null
}
source "$root/tests/private-grants.sh"
delegation=$(private_registry "$parent")
roster=$(jq -cn --args '$ARGS.positional' "$creator" "$admin" "$third")
goal app method --create --from "$creator" --method 'create(address[],address,uint64,uint64)void' \
    --arg "$roster" --arg "\"$validator\"" --arg 0 --arg "$delegation" --foreign-app "$delegation" --approval-prog "$root/contract/approval.teal" \
    --clear-prog "$root/contract/clear.teal" --extra-pages 2 --global-byteslices 24 --global-ints 10 --local-ints 0 --local-byteslices 0 \
    --fee "$((fee+10000))" --out "$unsigned"
submit "$lab/creator.key"
app=$(jq -er '."application-index" | select(.>0)' "$lab/confirmed.json")
api "/v2/applications/$app" | jq -e --arg c "$creator" '.params.creator==$c' >/dev/null
app_address=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
goal clerk send -f "$parent" -t "$app_address" -a 6000000 >/dev/null
app_balance() { api "/v2/accounts/$app_address?exclude=all" | jq -c '{addr:."auth-addr",amount}'; }
initial_app_balance=$(app_balance)
app_tx() {
    local key=$1 sender=$2 action=$3; shift 3
    refs=(); if [[ $action == method ]]; then method_refs "$sender" "$2" "$@"; fi
    goal app "$action" "${refs[@]}" --from "$sender" --app-id "$app" --fee "$((fee + 10000))" --out "$unsigned" "$@"
    submit "$key"
}
# Target the current daemon. A successful poll proves the updater reads the gate
# without downloading a release or stopping the private node.
bin=$(dirname "$(command -v algod)")
target=b64:$(openssl dgst -sha256 -binary "$bin/algod" | openssl base64 -A)
manifest=b64:$(printf 'private test manifest' | openssl dgst -sha256 -binary | openssl base64 -A)
genesis=$(api /versions | jq -er .genesis_hash_b64)
"$root/updater.sh" configure --controller goal --data-dir "$ALGORAND_DATA" --state-dir "$lab/state" \
    --app-id "$app" --creator "$creator" --genesis-hash "$genesis" --mirror https://fixture.invalid > "$lab/node.json"
poll() { "$root/updater.sh" check "$lab/node.json" | grep -F "$1"; }
goal account addpartkey -a "$validator" --roundFirstValid 1 --roundLastValid 1000 >/dev/null
goal account changeonlinestatus -a "$validator" --online --fee "$fee" --txfile "$unsigned"
submit "$lab/validator.key"
# goal's ABI JSON encodes byte arrays as base64 strings.
target_arg=$(jq -Rn --arg x "${target#b64:}" '$x')
manifest_arg=$(jq -Rn --arg x "${manifest#b64:}" '$x')
app_state() { api "/v2/applications/$app"; }
source "$root/tests/governance.sh"
approve=$approve_abi
remove=$remove_abi
method() { local key=$1 addr=$2 sig=$3; shift 3; app_tx "$key" "$addr" method --method "$sig" "$@"; }
reject() {
    local reason=$1; shift
    local key=$1 sender=$2 action=$3; shift 3
    refs=(); if [[ $action == method ]]; then method_refs "$sender" "$2" "$@"; fi
    goal app "$action" "${refs[@]}" --from "$sender" --app-id "$app" --fee "$((fee + 10000))" --out "$unsigned" "$@"
    algokey pq sign -k "$key" -t "$unsigned" -o "$signed"
    if goal clerk rawsend -f "$signed" > "$lab/rejected" 2>&1; then
        echo 'Unexpectedly accepted a forbidden operation' >&2; exit 1
    fi
    python3 "$root/tests/avm-refusal.py" "$lab/rejected" "$reason" "$app=$root/contract/approval.teal"
}
vote() {
    local who=$1 sig=$2 sequence=$3; shift 3
    method "$lab/$who.key" "${!who}" "$sig" --arg "$sequence" "$@"
}
native_abi='bookNative(byte[32],byte[32],byte[32],uint64,byte[],byte[],uint64)void'
membership=$(printf '%s\n' "$parent" "$validator" | address_hex | LC_ALL=C sort | tr -d '\n')
node_key="6e$(unhex "$membership" | delegation_digest)"
scope=$(private_scope "$node_key")
encoded_members=$(unhex "$membership" | openssl base64 -A | jq -Rs .)
# Create independent scopes for the two delegates before the parent rekeys.
# Each delegate must have a grant from BOTH matched parents.
for signer in "$validator" "$parent"; do
    ids=''
    while IFS= read -r hex; do
        a=$(delegation_address "$hex"); key=''
        if [[ $a == "$validator" ]]; then key=$lab/validator.key; fi
        grant=$(private_grant "$a" "$signer" "$scope" "$key")
        ids+=$(delegation_key "$grant")
        printf '%s\n' "$grant" >> "$lab/grants-$signer"
    done < <(printf '%s\n' "$parent" "$validator" | address_hex | LC_ALL=C sort)
    unhex "$ids" | openssl base64 -A | jq -Rs . > "$lab/ids-$signer"
done
signed_booking() {
    local sender=$1 operation=$2 expected=$3; shift 3
    local id refs=(--access --box str:calendar --foreign-app "$delegation" --app-account "$parent" --app-account "$validator"
        --box "b64:$(unhex "$node_key" | openssl base64 -A)" --box "b64:$(unhex "62$node_key" | openssl base64 -A)")
    while IFS= read -r id; do refs+=(--box "$delegation,addr:$id"); done < "$lab/grants-$sender"
    local args=(--arg "$encoded_members" --arg "$(cat "$lab/ids-$sender")")
    if [[ $operation == cancel ]]; then
        goal app method --app-id "$app" --from "$sender" --method 'cancel(byte[],byte[])void' "${args[@]}" "${refs[@]}" --fee 20000 --out "$unsigned"
        submit "$lab/validator.key"
        return
    fi
    goal app method --app-id "$app" --from "$sender" --method "$native_abi" --arg "$target_arg" --arg "$1" --arg "$2" --arg "$3" \
        "${args[@]}" --arg 0 "${refs[@]}" --box "b64:$(release_box "${target#b64:}")" --fee 20000 "${@:4}" --out "$lab/booking-call" || return 1
    goal clerk send -f "$sender" -t "$app_address" -a "$((2500+400*(33+264)))" --fee "$fee" --out "$lab/rent" || return 1
    cat "$lab/rent" "$lab/booking-call" > "$lab/ungrouped"
    goal clerk group -i "$lab/ungrouped" -o "$lab/group" || return 1
    goal clerk split -i "$lab/group" -o "$lab/member.txn" >/dev/null || return 1
    for i in 0 1; do algokey pq sign -k "$lab/validator.key" -t "$lab/member-$i.txn" -o "$lab/sig-$i" || return 1; done
    cat "$lab/sig-0" "$lab/sig-1" > "$signed"
    if [[ $expected != accepted ]]; then
        if goal clerk rawsend -f "$signed" > "$lab/rejected" 2>&1; then return 1; fi
        python3 "$root/tests/avm-refusal.py" "$lab/rejected" "$expected" "$app=$root/contract/approval.teal"
    else
        goal clerk rawsend -f "$signed" > "$lab/submission" || return 1
        id=$(awk '/^Raw transaction ID /{id=$4}END{print id}' "$lab/submission")
        api "/v2/transactions/pending/$id" > "$lab/confirmed.json"
        jq -e '."confirmed-round">0 and .txn.pqsig.sch=="ZjE="' "$lab/confirmed.json" >/dev/null
    fi
}
gate() { signed_booking "$1" book accepted "$(approval_arg "$target")" "$(consent_arg)" 900; }
reject 'unexpected rekey' "$lab/validator.key" "$validator" optin --rekey-to "$third"
reject 'wrong argument count' "$lab/validator.key" "$validator" optin --app-arg str:unused
reject 'not a current admin' "$lab/validator.key" "$validator" method --method "$approve" --arg 1 --arg "$target_arg" --arg "$manifest_arg"
reject 'txn OnCompletion ! assert' "$lab/validator.key" "$validator" optin
selector() { printf '%s' "$1" | openssl dgst -sha512-256 -binary | head -c 4 | openssl base64 -A; }
reject 'wrong argument count' "$lab/admin.key" "$admin" call --app-arg "b64:$(selector 'pause()void')" --app-arg str:surplus
reject 'wrong argument count' "$lab/admin.key" "$admin" call --app-arg "b64:$(selector "$approve")" --app-arg int:1
[[ $(sequence) == 1 ]]
vote creator "$approve" 1 --arg "$target_arg" --arg "$manifest_arg"
signed_booking "$validator" book 'unknown release' "$target_arg" "$(consent_arg)" 900
vote creator 'withdrawVote(uint64)void' 1
vote admin "$approve" 1 --arg "$target_arg" --arg "$manifest_arg"
[[ $(sequence) == 1 ]]
vote creator "$approve" 1 --arg "$target_arg" --arg "$manifest_arg"
signed_booking "$validator" book 'unexpected rekey' "$(approval_arg "$target")" "$(consent_arg)" 900 --rekey-to "$third"
signed_booking "$validator" book 'invalid expiry' "$(approval_arg "$target")" "$(consent_arg)" 0
signed_booking "$validator" book 'invalid expiry' "$(approval_arg "$target")" "$(consent_arg)" 80000
gate "$validator"
poll 'Approved daemon already installed'
reject 'unexpected rekey' "$lab/admin.key" "$admin" method --method 'pause()void' --rekey-to "$third"
reject 'txn OnCompletion ! assert' "$lab/creator.key" "$creator" delete
reject 'txn OnCompletion ! assert' "$lab/creator.key" "$creator" update --approval-prog "$root/contract/approval.teal" --clear-prog "$root/contract/clear.teal"
pre_pause=$(consent_arg)
method "$lab/admin.key" "$admin" 'pause()void'
poll 'No currently authorized release'
signed_booking "$validator" cancel accepted
signed_booking "$validator" book paused "$(approval_arg "$target")" "$(consent_arg)" 900
reject 'not a current admin' "$lab/validator.key" "$validator" method --method 'resume(uint64)void' --arg 3
vote creator 'resume(uint64)void' 3
vote third 'resume(uint64)void' 3
signed_booking "$validator" book 'consent predates resume' "$(approval_arg "$target")" "$pre_pause" 900
gate "$validator"
method "$lab/validator.key" "$validator" 'pause()void'
vote admin 'resume(uint64)void' 5
vote third 'resume(uint64)void' 5
poll 'No currently authorized release'
gate "$validator"
poll 'Approved daemon already installed'
signed_booking "$validator" cancel accepted
poll 'No currently authorized release'

# A previously rekeyed account authorizes a gate under its original address.
goal clerk send -f "$parent" -t "$parent" -a 0 --rekey-to "$validator" >/dev/null
reject 'txn OnCompletion ! assert' "$lab/validator.key" "$parent" optin
gate "$parent"
jq -e '.txn | has("sgnr")' "$lab/confirmed.json" >/dev/null
poll 'Approved daemon already installed'
reject 'not a current admin' "$lab/validator.key" "$parent" method --method "$remove" --arg 6 --arg "$target_arg"
old_approval=$(approval_arg "$target")
vote creator "$remove" 6 --arg "$target_arg"
vote admin "$remove" 6 --arg "$target_arg"
poll 'No currently authorized release'
vote creator "$approve" 7 --arg "$target_arg" --arg "$manifest_arg"
vote admin "$approve" 7 --arg "$target_arg" --arg "$manifest_arg"
signed_booking "$parent" book 'release approval changed' "$old_approval" "$(consent_arg)" 900
poll 'No currently authorized release'
gate "$parent"
poll 'Approved daemon already installed'
signed_booking "$parent" cancel accepted
poll 'No currently authorized release'
# Fill the release table before growing the roster to its maximum size.
# Governance must remain usable with every approval slot occupied.
for release in {1..63}; do
    other=$(printf '%s' "$release" | openssl dgst -sha256 -binary | openssl base64 -A | jq -Rs .)
    seq=$(sequence)
    vote creator "$approve" "$seq" --arg "$other" --arg "$manifest_arg"
    vote admin "$approve" "$seq" --arg "$other" --arg "$manifest_arg"
done
overflow=$(printf overflow | openssl dgst -sha256 -binary | openssl base64 -A | jq -Rs .)
seq=$(sequence)
vote creator "$approve" "$seq" --arg "$overflow" --arg "$manifest_arg"
reject 'release table full' "$lab/admin.key" "$admin" method --method "$approve" --arg "$seq" --arg "$overflow" --arg "$manifest_arg"
[[ $(state_field cmVsZWFzZXM= uint) == 64 ]]
# Change the roster under the old majority. Exercise each allowed size,
# including the largest quorum, then remove the creator and rotate the guardian.
members=("$creator" "$admin" "$third")
member_keys=("$lab/creator.key" "$lab/admin.key" "$lab/third.key")
for i in {3..10}; do
    key="$lab/member-$i.key"
    addr=$(generate "$key")
    member_keys+=("$key"); members+=("$addr")
    # The genesis account now spends with the validator's F1 key.
    goal clerk send -f "$parent" -t "$addr" -a 300000 --fee "$fee" -o "$unsigned"
    submit "$lab/validator.key"
done
gov='replaceAdmins(uint64,address[])void'
for n in 5 7 9 11 3; do
    previous=$(state_field c2VhdHM= uint)
    seq=$(sequence)
    offset=0
    if (( n == 3 )); then offset=8; fi
    next=$(jq -cn --args '$ARGS.positional' "${members[@]:offset:n}")
    for ((i=0;i<previous/2;i++)); do
        method "${member_keys[i]}" "${members[i]}" "$gov" --arg "$seq" --arg "$next"
    done
    [[ $(sequence) == "$seq" ]]
    # Repeat a vote. The same seat cannot supply the deciding vote.
    method "${member_keys[0]}" "${members[0]}" "$gov" --arg "$seq" --arg "$next"
    [[ $(sequence) == "$seq" ]]
    i=$((previous-1))
    method "${member_keys[i]}" "${members[i]}" "$gov" --arg "$seq" --arg "$next"
    [[ $(state_field c2VhdHM= uint) == "$n" ]]
done
reject 'not a current admin' "$lab/creator.key" "$creator" method --method 'pause()void'
seq=$(sequence)
for invalid in "$(jq -cn --args '$ARGS.positional' "$creator")" \
               "$(jq -cn --args '$ARGS.positional' "${members[@]:0:4}")" \
               "$(jq -cn --args '$ARGS.positional' "$creator" "$admin" "$admin")" \
               "$(jq -cn --args '$ARGS.positional' "$creator" "$admin" AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAY5HFKQ)" \
               "$(jq -cn --args '$ARGS.positional' "${members[@]}" "$parent" "$validator")"; do
    method "${member_keys[8]}" "${members[8]}" "$gov" --arg "$seq" --arg "$invalid"
    case $(jq length <<< "$invalid") in
        3) if [[ $(jq -r '.[2]' <<< "$invalid") == "$admin" ]]; then invalid_reason='duplicate admin'; else invalid_reason='zero admin'; fi;;
        *) invalid_reason='expected 3 to 11 odd seats';;
    esac
    reject "$invalid_reason" "${member_keys[9]}" "${members[9]}" method --method "$gov" --arg "$seq" --arg "$invalid"
    [[ $(sequence) == "$seq" ]]
done
for i in 8 9; do
    method "${member_keys[i]}" "${members[i]}" 'rotateGuardian(uint64,address)void' --arg "$seq" --arg "\"$creator\""
done
reject 'not a current admin' "$lab/validator.key" "$validator" method --method 'pause()void'
method "$lab/creator.key" "$creator" 'pause()void'
final_app_balance=$(app_balance)
printf 'Application account before/after: %s %s\n' "$initial_app_balance" "$final_app_balance"
jq -en --argjson before "$initial_app_balance" --argjson after "$final_app_balance" '$after.addr==$before.addr and $after.addr==null and $after.amount >= $before.amount' >/dev/null
echo 'Native F1, all majority thresholds, pause, consent, immutability and application account checks passed'
