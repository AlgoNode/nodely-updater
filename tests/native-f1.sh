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
base_fee=$(api /v2/transactions/params | jq -er '."min-fee" * 3')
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
# The registry accepts bind only from a gate of its own creator, so the Falcon creator creates both.
goal app create --creator "$creator" --approval-prog "$root/contract/delegation/approval.teal" \
    --clear-prog "$root/contract/delegation/clear.teal" --global-ints 3 --global-byteslices 0 --local-ints 0 --local-byteslices 0 \
    --extra-pages 1 --fee "$base_fee" --out "$unsigned"
submit "$lab/creator.key"
delegation=$(jq -er '."application-index" | select(.>0)' "$lab/confirmed.json")
goal clerk send -f "$parent" -t "$(goal app info --app-id "$delegation" | awk '/Application account:/{print $NF}')" -a 100000 >/dev/null
roster=$(jq -cn --args '$ARGS.positional' "$creator" "$admin" "$third")
create_app() {
    goal app method --create --from "$creator" --method 'create(address[],address,uint64,uint64,uint64)void' \
        --arg "$roster" --arg "\"$validator\"" --arg 0 --arg "$delegation" --arg 259200 --foreign-app "$delegation" --approval-prog "$root/contract/approval.teal" \
        --clear-prog "$root/contract/clear.teal" --extra-pages 4 --box str:install.sh --local-ints 0 --local-byteslices 0 \
        --fee "$((base_fee+10000))" --out "$unsigned" "$@"
}
# The previous release's schema is refused.
create_app --global-byteslices 24 --global-ints 10
algokey pq sign -k "$lab/creator.key" -t "$unsigned" -o "$signed"
if goal clerk rawsend -f "$signed" > "$lab/rejected" 2>&1; then echo 'Created an application with the old schema' >&2; exit 1; fi
python3 "$root/tests/avm-refusal.py" "$lab/rejected" 'invalid schema' "$(grep -o 'app=[0-9]*' "$lab/rejected" | head -1 | cut -d= -f2)=$root/contract/approval.teal"
create_app --global-byteslices 44 --global-ints 17
submit "$lab/creator.key"
app=$(jq -er '."application-index" | select(.>0)' "$lab/confirmed.json")
api "/v2/applications/$app" | jq -e --arg c "$creator" '.params.creator==$c' >/dev/null
app_address=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
goal clerk send -f "$parent" -t "$app_address" -a 6000000 >/dev/null
app_balance() { api "/v2/accounts/$app_address?exclude=all" | jq -c '{addr:."auth-addr",amount}'; }
initial_app_balance=$(app_balance)
app_tx() {
    local key=$1 sender=$2 action=$3; shift 3
    refs=("${budget_ref[@]}"); if [[ $action == method ]]; then method_refs "$sender" "$2" "$@"; fi
    goal app "$action" "${refs[@]}" --from "$sender" --app-id "$app" --fee "$((base_fee + 10000))" --out "$unsigned" "$@"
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
goal account changeonlinestatus -a "$validator" --online --fee "$base_fee" --txfile "$unsigned"
submit "$lab/validator.key"
# goal's ABI JSON encodes byte arrays as base64 strings.
target_arg=$(jq -Rn --arg x "${target#b64:}" '$x')
manifest_arg=$(jq -Rn --arg x "${manifest#b64:}" '$x')
app_state() { api "/v2/applications/$app"; }
source "$root/tests/governance.sh"
# Created with a 24-hour hold length (30,900 rounds) and no recorded activity.
[[ $(state_field aG9sZFJvdW5kcw== uint) == 30900 && $(global_hex 7365656e) == "$(printf '0%.0s' {1..176})" ]]
approve=$approve_abi
remove=$remove_abi
method() { local key=$1 addr=$2 sig=$3; shift 3; app_tx "$key" "$addr" method --method "$sig" "$@"; }
reject() {
    local reason=$1; shift
    local key=$1 sender=$2 action=$3; shift 3
    refs=("${budget_ref[@]}"); if [[ $action == method ]]; then method_refs "$sender" "$2" "$@"; fi
    goal app "$action" "${refs[@]}" --from "$sender" --app-id "$app" --fee "$((base_fee + 10000))" --out "$unsigned" "$@"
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
native_abi='bookNative(byte[32],byte[32],byte[32],uint64,byte[],byte[],uint64,uint8)void'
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
    refs+=(--box "b64:$(unhex "6d${membership:0:64}" | openssl base64 -A)" --box "b64:$(unhex "6d${membership:64}" | openssl base64 -A)")
    while IFS= read -r id; do refs+=(--box "$delegation,addr:$id"); done < "$lab/grants-$sender"
    local args=(--arg "$encoded_members" --arg "$(cat "$lab/ids-$sender")")
    if [[ $operation == cancel ]]; then
        mapfile -t -O "${#refs[@]}" refs < <(cancel_refs "$node_key")
        unique_refs refs
        goal app method --app-id "$app" --from "$sender" --method 'cancel(byte[],byte[])void' "${args[@]}" "${refs[@]}" --fee 20000 --out "$unsigned"
        submit "$lab/validator.key"
        return
    fi
    goal app method --app-id "$app" --from "$sender" --method "$native_abi" --arg "$target_arg" --arg "$1" --arg "$2" --arg "$3" \
        "${args[@]}" --arg 0 --arg 0 "${refs[@]}" --box "b64:$(release_box "${target#b64:}")" --fee 20000 "${@:4}" --out "$lab/booking-call" || return 1
    goal clerk send -f "$sender" -t "$app_address" -a "$(native_permit_rent 2)" --fee "$base_fee" --out "$lab/rent" || return 1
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
# A 0.5% validator books the next UTC hour: the gate refuses an expiry that may come before that window ends.
gate() { signed_booking "$1" book accepted "$(approval_arg "$target")" "$(consent_arg)" 9000; }
# A [deposit, proposeRelease] group signed with the proposer's F1 key:
#   f1_propose <key> <sender> <major.minor.patch> <manifest> <digest>...
f1_propose() {
    local key=$1 sender=$2 version=$3 manifest=$4 m; shift 4
    propose_fee=$((base_fee + 10000)) propose_pay_fee=$base_fee propose_group "$sender" "$version" "$manifest" "$(digests_b64 "$@")"
    goal clerk split -i "$lab/propose.grp" -o "$lab/member.txn" >/dev/null
    for m in 0 1; do algokey pq sign -k "$key" -t "$lab/member-$m.txn" -o "$lab/sig-$m"; done
    cat "$lab/sig-0" "$lab/sig-1" > "$lab/propose.stxn"
    propose_send
    jq -e '."confirmed-round">0 and .txn.pqsig.sch=="ZjE="' "$lab/confirmed.json" >/dev/null
}
# B078: only a daemon listed in its manifest's proposal can be approved.
reject 'release not proposed' "$lab/creator.key" "$creator" method --method "$approve" --arg 1 --arg "$target_arg" --arg "$manifest_arg" --arg 0
f1_propose "$lab/creator.key" "$creator" 5.1.1 "$manifest_arg" "$target_arg"
[[ $(event_hex "$proposed_event") == "$(proposed_hex "$creator" 0 5.1.1 "$manifest_arg" "$target_arg")" && $(proposal_version "$manifest_arg") == 5.1.1 ]]
reject 'unexpected rekey' "$lab/validator.key" "$validator" optin --rekey-to "$third"
reject 'wrong argument count' "$lab/validator.key" "$validator" optin --app-arg str:unused
reject 'not a current admin' "$lab/validator.key" "$validator" method --method "$approve" --arg 1 --arg "$target_arg" --arg "$manifest_arg" --arg 0
reject 'txn OnCompletion ! assert' "$lab/validator.key" "$validator" optin
selector() { printf '%s' "$1" | openssl dgst -sha512-256 -binary | head -c 4 | openssl base64 -A; }
reject 'wrong argument count' "$lab/admin.key" "$admin" call --app-arg "b64:$(selector 'pause()void')" --app-arg str:surplus
reject 'wrong argument count' "$lab/admin.key" "$admin" call --app-arg "b64:$(selector "$approve")" --app-arg int:1
[[ $(sequence) == 1 ]]
vote creator "$approve" 1 --arg "$target_arg" --arg "$manifest_arg" --arg 0
signed_booking "$validator" book 'unknown release' "$target_arg" "$(consent_arg)" 9000
vote creator 'withdrawVote(uint64)void' 1
vote admin "$approve" 1 --arg "$target_arg" --arg "$manifest_arg" --arg 0
[[ $(sequence) == 1 ]]
vote creator "$approve" 1 --arg "$target_arg" --arg "$manifest_arg" --arg 0
signed_booking "$validator" book 'unexpected rekey' "$(approval_arg "$target")" "$(consent_arg)" 9000 --rekey-to "$third"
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
signed_booking "$validator" book paused "$(approval_arg "$target")" "$(consent_arg)" 9000
reject 'not a current admin' "$lab/validator.key" "$validator" method --method 'resume(uint64)void' --arg 3
vote creator 'resume(uint64)void' 3
vote third 'resume(uint64)void' 3
signed_booking "$validator" book 'consent predates resume' "$(approval_arg "$target")" "$pre_pause" 9000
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
vote creator "$approve" 7 --arg "$target_arg" --arg "$manifest_arg" --arg 0
vote admin "$approve" 7 --arg "$target_arg" --arg "$manifest_arg" --arg 0
signed_booking "$parent" book 'release approval changed' "$old_approval" "$(consent_arg)" 9000
poll 'No currently authorized release'
gate "$parent"
poll 'Approved daemon already installed'
signed_booking "$parent" cancel accepted
poll 'No currently authorized release'
# Fill the release table before growing the roster to its maximum size.
# Governance must remain usable with every approval slot occupied.
# The 63 releases and the overflow are proposed as eight manifests of eight digests.
batch_manifest() { printf 'release batch %s' "$1" | openssl dgst -sha256 -binary | openssl base64 -A | jq -Rs .; }
batch=()
for release in {1..63}; do batch+=("$(printf '%s' "$release" | openssl dgst -sha256 -binary | openssl base64 -A | jq -Rs .)"); done
overflow=$(printf overflow | openssl dgst -sha256 -binary | openssl base64 -A | jq -Rs .)
batch+=("$overflow")
for k in {0..7}; do f1_propose "$lab/third.key" "$third" 5.1.1 "$(batch_manifest "$k")" "${batch[@]:k*8:8}"; done
(( $(proposal_hex "$(batch_manifest 7)" | wc -c) == 2 * (24 + 8 * 40) ))
for release in {1..63}; do
    other=${batch[release - 1]}
    seq=$(sequence)
    vote creator "$approve" "$seq" --arg "$other" --arg "$(batch_manifest $(((release - 1) / 8)))" --arg 0
    vote admin "$approve" "$seq" --arg "$other" --arg "$(batch_manifest $(((release - 1) / 8)))" --arg 0
done
seq=$(sequence)
reject 'release table full' "$lab/creator.key" "$creator" method --method "$approve" --arg "$seq" --arg "$overflow" --arg "$(batch_manifest 7)" --arg 0
reject 'release table full' "$lab/admin.key" "$admin" method --method "$approve" --arg "$seq" --arg "$overflow" --arg "$(batch_manifest 7)" --arg 0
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
    goal clerk send -f "$parent" -t "$addr" -a 300000 --fee "$base_fee" -o "$unsigned"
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
# The guardian, no longer a seat, pauses; no seat is marked active.
seen=$(global_hex 7365656e)
method "$lab/creator.key" "$creator" 'pause()void'
[[ $(global_hex 7365656e) == "$seen" ]]

# Governor votes (B061-B063): abstain, reject, hold, check-in, attestations and automated attesters.
# Members are addressed by their index in members; each replaceAdmins below names the seat order.
S=("${members[@]}"); K=("${member_keys[@]}")
seat_tx() { local i=$1 sig=$2; shift 2; method "${K[i]}" "${S[i]}" "$sig" "$@"; }
seat_refused() { local reason=$1 i=$2 sig=$3; shift 3; reject "$reason" "${K[i]}" "${S[i]}" method --method "$sig" "$@"; }
fund() { goal clerk send -f "$parent" -t "$1" -a "$2" --fee "$base_fee" -o "$unsigned"; submit "$lab/validator.key"; }
for i in {3..10}; do fund "${S[i]}" 3000000; done
tgt() { printf '%s' "$1" | openssl dgst -sha256 -binary | openssl base64 -A | jq -Rs .; }
# Each test release below has its own manifest, proposed by a current seat or attester.
mf() { printf 'manifest for %s' "$(plain_b64 "$1")" | openssl dgst -sha256 -binary | openssl base64 -A | jq -Rs .; }
propose_each() { local key=$1 sender=$2 t; shift 2; for t; do f1_propose "$key" "$sender" 5.1.1 "$(mf "$t")" "$t"; done; }
seat_propose() { local i=$1; shift; propose_each "${K[i]}" "${S[i]}" "$@"; }
pk() { address_hex <<< "$1"; }
roster_of() { local i list=(); for i; do list+=("${S[i]}"); done; jq -cn --args '$ARGS.positional' "${list[@]}"; }
first() { local i list=(); for ((i=0; i<$1; i++)); do list+=("$i"); done; roster_of "${list[@]}"; }
ballot_hex() {
    local sig=$1 sequence=$2 a; shift 2
    { printf '%s' "$sig" | openssl dgst -sha512-256 -binary | head -c 4; unhex "$(word_hex "$sequence")"
      for a; do printf '%s' "$(jq -r . <<< "$a")" | openssl base64 -A -d; done; printf '\0'; } | openssl dgst -sha256 -r | cut -c1-64
}
rej=$reject_abi
hold_abi='hold(byte[32])void'
attest=$attest_abi
pol='setPolicy(uint64,uint64,uint64,uint64,uint64,uint64)void'
auto=$auto_abi
report=$(tgt 'test report')
holding() { state_field aG9sZFJvdW5kcw== uint; }
growth() { state_field Z3Jvd3RoQnBz uint; }
# The five setPolicy values after the sequence: the current policy with the growth reserve or the hold length replaced.
#   policy growth|hold <value>
policy() {
    local g h; g=$(growth); h=$(holding)
    case $1 in growth) g=$2;; hold) h=$2;; esac
    echo "--arg $(state_field b3JkaW5hcnk= uint) --arg $(state_field aG91ckxpbWl0 uint) --arg $(state_field dGhyZXNob2xk uint) --arg $g --arg $h"
}
# A [pay, hold] group signed with the holder's F1 key. Extra arguments add box references.
hold_group() {
    local key=$1 sender=$2 held=$3 amount=$4 expected=$5; shift 5
    paid_call "$key" "$sender" "$amount" "$expected" "$hold_abi" --arg "$held" "$@"
}
# A [pay, call] group signed with the caller's F1 key:
#   paid_call <key> <sender> <amount> <accepted|refusal> <method> [goal args]
paid_call() {
    local key=$1 sender=$2 amount=$3 expected=$4 sig=$5 id m; shift 5
    method_refs "$sender" "$sig" "$@"
    goal app method --app-id "$app" --from "$sender" --method "$sig" "${refs[@]}" "$@" \
        --fee "$((base_fee + 10000))" --out "$lab/hold-call"
    goal clerk send -f "$sender" -t "$app_address" -a "$amount" --fee "$base_fee" --out "$lab/rent"
    cat "$lab/rent" "$lab/hold-call" > "$lab/ungrouped"
    goal clerk group -i "$lab/ungrouped" -o "$lab/group"
    goal clerk split -i "$lab/group" -o "$lab/member.txn" >/dev/null
    for m in 0 1; do algokey pq sign -k "$key" -t "$lab/member-$m.txn" -o "$lab/sig-$m"; done
    cat "$lab/sig-0" "$lab/sig-1" > "$signed"
    if [[ $expected != accepted ]]; then
        if goal clerk rawsend -f "$signed" > "$lab/rejected" 2>&1; then echo 'Unexpectedly accepted a hold' >&2; exit 1; fi
        python3 "$root/tests/avm-refusal.py" "$lab/rejected" "$expected" "$app=$root/contract/approval.teal"
        return
    fi
    goal clerk rawsend -f "$signed" > "$lab/submission"
    id=$(awk '/^Raw transaction ID /{id=$4}END{print id}' "$lab/submission")
    api "/v2/transactions/pending/$id" > "$lab/confirmed.json"
    jq -e '."confirmed-round">0 and .txn.pqsig.sch=="ZjE="' "$lab/confirmed.json" >/dev/null
}
seat_hold() { local i=$1; shift; hold_group "${K[i]}" "${S[i]}" "$@"; }
# devMode seals one round per transaction. Zero-amount self-payments from a kmd
# account are built in parallel and sent in batches inside the 1,000-round window.
burner=$(goal account new | awk '{print $NF}')
fund "$burner" 3000000
burn_to() {
    local stop=$1 last n
    while last=$(last_round); ((last < stop)); do
        n=$((stop - last)); if ((n > 900)); then n=900; fi
        rm -rf "$lab/burn"; mkdir "$lab/burn"
        seq -w "$n" | xargs -P "$(nproc --ignore=1)" -I{} goal clerk send -f "$burner" -t "$burner" -a 0 -n "burn $last {}" \
            --firstvalid "$last" --lastvalid "$((last + 999))" -o "$lab/burn/{}" >/dev/null
        cat "$lab/burn"/* > "$lab/burn.txn"
        goal clerk sign -i "$lab/burn.txn" -o "$lab/burn.stxn" >/dev/null
        goal clerk rawsend -f "$lab/burn.stxn" >/dev/null
    done
}

# Leave the pause with the three-seat roster of members 8, 9 and 10.
seq=$(sequence)
seat_tx 8 'resume(uint64)void' --arg "$seq"
seat_tx 9 'resume(uint64)void' --arg "$seq"
# O2 "Reject counts as 0 for 3": one reject and two approvals pass with three seats.
t1=$(tgt 1)
seat_propose 8 "$t1"
seq=$(sequence)
seat_refused 'stale governance sequence' 8 "$rej" --arg "$((seq - 1))" --arg "$t1" --arg "$(mf "$t1")" --arg 0
seat_tx 8 "$rej" --arg "$seq" --arg "$t1" --arg "$(mf "$t1")" --arg 0
[[ $(event_hex 'Rejected(uint64,uint64,byte[32],byte[32],uint8)') == "$(word_hex "$seq")$(word_hex 0)$(arg_hex "$t1")$(arg_hex "$(mf "$t1")")00" ]]
# Rule 22 of the design: a seat's reject marks it active.
[[ $(seat_slot 0) == "2d$(ballot_hex "$approve" "$seq" "$t1" "$(mf "$t1")")" && $(seen_round 0) == "$(confirmed_round)" ]]
seat_tx 9 "$approve" --arg "$seq" --arg "$t1" --arg "$(mf "$t1")" --arg 0
[[ $(sequence) == "$seq" ]]
seat_tx 10 "$approve" --arg "$seq" --arg "$t1" --arg "$(mf "$t1")" --arg 0
[[ $(sequence) == $((seq + 1)) ]]
# T6 (B061): with one of the two needed approvals cast, check-in and attestation
# mark activity without touching the vote; the second approval still decides.
seq=$(sequence)
seat_tx 8 "$pol" --arg "$seq" $(policy growth 600)
slot=$(seat_slot 1)
seat_tx 9 'checkIn()void'
[[ $(event_hex 'CheckedIn(uint64)') == "$(word_hex 1)" ]]
[[ $(seen_round 1) == "$(confirmed_round)" && $(seat_slot 1) == "$slot" && $(sequence) == "$seq" ]]
slot=$(seat_slot 2)
seat_refused 'invalid verdict' 10 "$attest" --arg "$t1" --arg "$manifest_arg" --arg 0 --arg 4 --arg "$report"
# A concern also closes t1's early path for good; its new early record is paid by the caller.
paid_call "${K[10]}" "${S[10]}" "$early_rent" accepted "$attest" --arg "$t1" --arg "$manifest_arg" --arg 0 --arg 2 --arg "$report"
[[ $(event_hex 'Attested(address,uint64,byte[32],byte[32],uint8,byte[32])') == \
   "$(pk "${S[10]}")$(word_hex 0)$(arg_hex "$t1")$(arg_hex "$manifest_arg")02$(arg_hex "$report")" ]]
assert_event 'EarlyBlocked(byte[32])'
[[ $(seen_round 2) == "$(confirmed_round)" && $(seat_slot 2) == "$slot" && $(sequence) == "$seq" ]]
seat_tx 9 "$pol" --arg "$seq" $(policy growth 600)
[[ $(sequence) == $((seq + 1)) && $(growth) == 600 ]]
# Only current seats act; stale sequences are refused.
seq=$(sequence)
for call in 'checkIn()void' "$attest --arg $t1 --arg $manifest_arg --arg 0 --arg 0 --arg $report" "abstain(uint64)void --arg $seq" \
            "$rej --arg $seq --arg $t1 --arg $manifest_arg --arg 0" "$pol --arg $seq $(policy hold 1300)" "$auto --arg $seq --arg [] --arg 0"; do
    read -ra words <<< "$call"
    reject 'not a current admin' "$lab/validator.key" "$validator" method --method "${words[@]}"
done
hold_group "$lab/validator.key" "$validator" "$t1" 31700 'not a current admin'
seat_refused 'stale governance sequence' 8 'abstain(uint64)void' --arg "$((seq - 1))"
seat_refused 'stale governance sequence' 8 "$pol" --arg "$((seq - 1))" $(policy hold 1300)
# Each new selector refuses one argument more and one fewer.
for spec in 'abstain(uint64)void 2' "$rej 5" "$hold_abi 2" "$pol 7" 'checkIn()void 1' "$auto 4" "$attest 6" "$propose_abi 8" \
            'setLevel(uint64,uint64,byte[24],byte[],byte[],uint8,uint8,byte[32])void 9' 'bookAuto(byte[32],uint64,uint64,byte[24],byte[])void 6'; do
    n=${spec##* }
    for count in $((n - 1)) $((n + 1)); do
        if ((count == 0)); then continue; fi
        extra=(); for ((k=1; k<count; k++)); do extra+=(--app-arg int:1); done
        reject 'wrong argument count' "$lab/admin.key" "$admin" call --app-arg "b64:$(selector "${spec% *}")" "${extra[@]}"
    done
done
# Five seats: members 0-4. New addresses start without recorded activity.
seq=$(sequence)
five=$(roster_of 0 1 2 3 4)
seat_tx 8 "$gov" --arg "$seq" --arg "$five"
seat_tx 9 "$gov" --arg "$seq" --arg "$five"
[[ $(state_field c2VhdHM= uint) == 5 && $(global_hex 7365656e) == "$(printf '0%.0s' {1..176})" ]]

# T7 (B063): a majority sets up to five automated attesters. They attest as
# automated without recording seat activity, and can call nothing else.
pipe=$(generate "$lab/pipe.key")
fund "$pipe" 1000000
keys=("$pipe"); for k in 1 2 3 4 5; do keys+=("$(generate "$lab/spare-$k.key")"); done
seq=$(sequence)
seat_refused 'expected at most 5 automated attesters' 0 "$auto" --arg "$seq" --arg "$(jq -cn --args '$ARGS.positional' "${keys[@]}")" --arg 1
listed=$(jq -cn --args '$ARGS.positional' "${keys[@]:0:5}")
seat_tx 0 "$auto" --arg "$seq" --arg "$listed" --arg 1
[[ $(sequence) == "$seq" && -z $(global_hex "75$(word_hex 0)") ]]
seat_tx 1 "$auto" --arg "$seq" --arg "$listed" --arg 1
seat_tx 2 "$auto" --arg "$seq" --arg "$listed" --arg 1
[[ $(sequence) == $((seq + 1)) ]]
[[ $(event_hex 'AutoAttestersChanged(uint64,byte[32],uint64)') == \
   "$(word_hex "$seq")$({ unhex 0005; for k in 0 1 2 3 4; do unhex "$(pk "${keys[k]}")"; done; } | openssl dgst -sha256 -r | cut -c1-64)$(word_hex 1)" ]]
for k in 0 1 2 3 4; do [[ $(global_hex "75$(word_hex "$k")") == "$(pk "${keys[k]}")" ]]; done
# B078 "whenever a new release comes autoattest creates the manifest and kicks off
# voting": the pipeline key proposes the releases ta, tb and tc voted on below.
propose_each "$lab/pipe.key" "$pipe" "$(tgt 2)" "$(tgt 3)" "$(tgt 4)"
[[ $(event_hex "$proposed_event") == "$(proposed_hex "$pipe" 1 5.1.1 "$(mf "$(tgt 4)")" "$(tgt 4)")" ]]
# "allocate 5 slots": the key in every slot attests as automated and stamps nothing.
key_files=("$lab/pipe.key"); for k in 1 2 3 4; do key_files+=("$lab/spare-$k.key"); fund "${keys[k]}" 1000000; done
seen=$(global_hex 7365656e)
for k in 0 1 2 3 4; do
    # t1's early record is blocked by the concern above, so no verdict needs a deposit.
    method "${key_files[k]}" "${keys[k]}" "$attest" --arg "$t1" --arg "$(mf "$t1")" --arg 0 --arg "$((k % 4))" --arg "$report"
    [[ $(event_hex 'Attested(address,uint64,byte[32],byte[32],uint8,byte[32])') == \
       "$(pk "${keys[k]}")$(word_hex 1)$(arg_hex "$t1")$(arg_hex "$(mf "$t1")")0$((k % 4))$(arg_hex "$report")" ]]
done
[[ $(global_hex 7365656e) == "$seen" ]]
# "call attest but not other method": the pipeline key is refused on every other
# method in the ABI, so a new method fails here until it gets a case. Governor
# methods refuse it as a non-admin. Bookings are not role-gated: the key cannot
# use another account's delegation grants, this gate has no Reti registry, and it
# owns no booking to cancel. create runs only at creation; setup only on a gate without a format (B136).
seq=$(sequence)
zero24=$(head -c 24 /dev/zero | openssl base64 -A | jq -Rs .)
mapfile -t sigs < <(jq -r '.methods[] | "\(.name)(\(.args | map(.type) | join(",")))\(.returns.type)"' "$root/contract/Updater.arc56.json")
(( ${#sigs[@]} >= 21 ))
for sig in "${sigs[@]}"; do
    why='not a current admin'; args=()
    case ${sig%%(*} in
      create|attestRelease|resources) continue;;
      enableUpgradeDelay) why='three-day delay already enabled'; args=(--arg "$seq");;
      setup) why='gate already set up'; args=(--arg "$five" --arg "\"$creator\"" --arg 0 --arg "$delegation" --arg 900);;
      proposeRelease) continue;; # Allowed: the pipeline key proposed above.
      resume) continue;; # Refused below while paused; unpaused it refuses 'not paused' first.
      hold) hold_group "$lab/pipe.key" "$pipe" "$t1" 31700 "$why"; continue;;
      checkIn|pause) ;;
      withdrawVote|abstain) args=(--arg "$seq");;
      setPolicy) args=(--arg "$seq" --arg 1 --arg 2 --arg 1000 --arg 500 --arg 1300);;
      setAutoAttesters) args=(--arg "$seq" --arg "$five" --arg 1);;
      replaceAdmins) args=(--arg "$seq" --arg "$five");;
      rotateGuardian) args=(--arg "$seq" --arg "\"$creator\"");;
      removeRelease) args=(--arg "$seq" --arg "$t1");;
      setBootstrap) args=(--arg "$seq" --arg '"eA=="' --arg '"eQ=="' --arg "\"$(printf '%064d' 0 | openssl base64 -A)\"");;
      approveRelease|reject) args=(--arg "$seq" --arg "$t1" --arg "$(mf "$t1")" --arg 0);;
      bookNative) why='invalid delegation'
          args=(--arg "$target_arg" --arg "$(approval_arg "$target")" --arg "$(consent_arg)" --arg "$(($(last_round) + 5000))"
                --arg "$encoded_members" --arg "$(cat "$lab/ids-$validator")" --arg 0 --arg 0 --access --foreign-app "$delegation")
          while IFS= read -r id; do args+=(--box "$delegation,addr:$id"); done < "$lab/grants-$validator";;
      bookReti) why='no reti registry'
          args=(--arg "$target_arg" --arg "$(approval_arg "$target")" --arg "$(consent_arg)" --arg "$(($(last_round) + 5000))"
                --arg 1 --arg 1 --arg "$zero24" --arg "$t1" --arg 0 --arg 0 --box "b64:$(release_box "${target#b64:}")");;
      # The stale check reads the Réti permit r||1||1 first (absent here).
      cancelReti) why='no reti registry'; args=(--arg 1 --arg 1 --arg "$zero24" --arg "$t1" --box "b64:$(printf 'r\0\0\0\0\0\0\0\1\0\0\0\0\0\0\0\1' | openssl base64 -A)");;
      setLevel) why='invalid delegation'
          args=(--arg 0 --arg 0 --arg "$zero24" --arg "$encoded_members" --arg "$(cat "$lab/ids-$validator")" --arg 1 --arg 0 --arg "$t1"
                --access --foreign-app "$delegation")
          while IFS= read -r id; do args+=(--box "$delegation,addr:$id"); done < "$lab/grants-$validator";;
      bookAuto) why='no automatic level'
          args=(--arg "$target_arg" --arg 0 --arg 0 --arg "$zero24" --arg "$encoded_members" --box "b64:$(release_box "${target#b64:}")"
                --box "b64:$(unhex "6c$node_key" | openssl base64 -A)");;
      approveUpgrade) args=(--arg "$seq" --arg 0 --arg "$t1" --arg "$t1" --arg "$t1" --arg 0 --arg 0 --arg 0 --arg 1);;
      # No upgrade is pending; upgrade() as NoOp is refused by its route (tests/upgrades.sh).
      cancelUpgrade) why='no pending upgrade'; args=(--arg "$seq" --arg 0);;
      renounce) why='no approved upgrade';;
      upgrade) why='pushint 4 // UpdateApplication';;
      cancel) why='current booking owner required'
          args=(--arg "$encoded_members" --arg '""' --box "b64:$(unhex "$node_key" | openssl base64 -A)");;
      *) echo "No refusal case for the pipeline key on $sig" >&2; exit 1;;
    esac
    reject "$why" "$lab/pipe.key" "$pipe" method --method "$sig" "${args[@]}"
done
# A seat's pause marks it active (member 0 is the guardian); the pipeline key cannot resume.
seat_tx 1 'pause()void'
[[ $(seen_round 1) == "$(confirmed_round)" ]]
seq=$(sequence)
reject 'not a current admin' "$lab/pipe.key" "$pipe" method --method 'resume(uint64)void' --arg "$seq"
for i in 0 1 2; do seat_tx "$i" 'resume(uint64)void' --arg "$seq"; done
[[ $(sequence) == $((seq + 1)) ]]
# A seat cannot also occupy a vouch slot. Clearing the list removes all slots.
seq=$(sequence)
for i in 0 1; do seat_tx "$i" "$auto" --arg "$seq" --arg "$(roster_of 3)" --arg 1; done
seat_refused 'attester is an admin' 2 "$auto" --arg "$seq" --arg "$(roster_of 3)" --arg 1
for i in 0 1 2; do seat_tx "$i" "$auto" --arg "$seq" --arg '[]' --arg 0; done
for k in 0 1 2 3 4; do [[ -z $(global_hex "75$(word_hex "$k")") ]]; done
for k in 0 4; do
    reject 'not a current admin' "${key_files[k]}" "${keys[k]}" method --method "$attest" --arg "$t1" --arg "$manifest_arg" --arg 0 --arg 0 --arg "$report"
done
seat_tx 3 "$attest" --arg "$t1" --arg "$manifest_arg" --arg 0 --arg 1 --arg "$report"
[[ $(event_hex 'Attested(address,uint64,byte[32],byte[32],uint8,byte[32])') == \
   "$(pk "${S[3]}")$(word_hex 0)$(arg_hex "$t1")$(arg_hex "$manifest_arg")01$(arg_hex "$report")" ]]
[[ $(seen_round 3) == "$(confirmed_round)" ]]
# The same seat proposes as itself too: td, te, tf and tg below, automated = 0.
propose_each "${K[3]}" "${S[3]}" "$(tgt 5)" "$(tgt 6)" "$(tgt 7)" "$(tgt 8)"
[[ $(event_hex "$proposed_event") == "$(proposed_hex "${S[3]}" 0 5.1.1 "$(mf "$(tgt 8)")" "$(tgt 8)")" ]]

# O1 "abstain ... just marks activity during the vote": two approvals and two
# abstentions do not pass; an approval followed by an abstention still counts.
seq=$(sequence)
seat_tx 0 "$pol" --arg "$seq" $(policy growth 700)
seat_tx 1 "$pol" --arg "$seq" $(policy growth 700)
for i in 2 3 1; do
    slot=$(seat_slot "$i")
    seat_tx "$i" 'abstain(uint64)void' --arg "$seq"
    [[ $(event_hex 'Abstained(uint64,uint64)') == "$(word_hex "$seq")$(word_hex "$i")" ]]
    [[ $(seen_round "$i") == "$(confirmed_round)" && $(seat_slot "$i") == "$slot" && $(sequence) == "$seq" ]]
done
[[ $(growth) == 600 ]]
seat_tx 4 "$pol" --arg "$seq" $(policy growth 700)
[[ $(sequence) == $((seq + 1)) && $(growth) == 700 ]]

# O4 "HOLD that prevents the acceptance for 24hrs" at the default length, and
# O5 "until the HOLD is changed to a different vote": a hold on another release.
ta=$(tgt 2) tb=$(tgt 3) tc=$(tgt 4)
seq=$(sequence)
reject 'Txn.groupIndex > 0' "${K[4]}" "${S[4]}" method --method "$hold_abi" --arg "$ta"
seat_hold 4 "$ta" 16000 'missing permit storage deposit'
seat_hold 4 "$ta" $((31700 + early_rent)) accepted
round=$(confirmed_round); until=$(hold_until "$ta" "${S[4]}")
[[ $until == $((round + 30900)) && $(seen_round 4) == "$round" ]]
[[ $(event_hex 'Held(uint64,byte[32],uint64)') == "$(word_hex 4)$(arg_hex "$ta")$(word_hex "$until")" ]]
[[ $(hold_pointer "${S[4]}") == "$(arg_hex "$ta")$(word_hex "$until")" ]]
seat_refused 'release on hold' 0 "$approve" --arg "$seq" --arg "$ta" --arg "$(mf "$ta")" --arg 0
seat_hold 4 "$ta" 16000 'hold already used'
seat_hold 4 "$tb" $((31700 + early_rent)) accepted --box "b64:$(hold_ref "$ta")"
[[ $(event_hex 'HoldEnded(address,byte[32])') == "$(pk "${S[4]}")$(arg_hex "$ta")" ]]
assert_event 'Held(uint64,byte[32],uint64)'
[[ $(hold_until "$ta" "${S[4]}") -le $(last_round) && $(hold_pointer "${S[4]}") == "$(arg_hex "$tb")"* ]]
# Decision 7: no second hold on the same release, also after A -> B -> A.
seat_hold 4 "$ta" 16000 'hold already used' --box "b64:$(hold_ref "$tb")"
for i in 0 1 2; do seat_tx "$i" "$approve" --arg "$seq" --arg "$ta" --arg "$(mf "$ta")" --arg 0; done
[[ $(sequence) == $((seq + 1)) ]]
# O5: the holder withdraws.
seq=$(sequence)
seat_refused 'release on hold' 0 "$approve" --arg "$seq" --arg "$tb" --arg "$(mf "$tb")" --arg 0
seat_tx 4 'withdrawVote(uint64)void' --arg "$seq" --box "b64:$(hold_ref "$tb")"
assert_event 'HoldEnded(address,byte[32])'
[[ $(hold_until "$tb" "${S[4]}") -le $(last_round) && -z $(hold_pointer "${S[4]}") && $(seen_round 4) == "$(confirmed_round)" ]]
seat_hold 4 "$tb" 16000 'hold already used'
for i in 0 1 2; do seat_tx "$i" "$approve" --arg "$seq" --arg "$tb" --arg "$(mf "$tb")" --arg 0; done
[[ $(sequence) == $((seq + 1)) ]]
# O5: the holder rejects. O3 with five seats: one reject needs a fourth approval.
seq=$(sequence)
seat_hold 3 "$tc" $((31700 + early_rent)) accepted
seat_refused 'release on hold' 0 "$approve" --arg "$seq" --arg "$tc" --arg "$(mf "$tc")" --arg 0
seat_tx 3 "$rej" --arg "$seq" --arg "$tc" --arg "$(mf "$tc")" --arg 0
assert_event 'HoldEnded(address,byte[32])'; assert_event 'Rejected(uint64,uint64,byte[32],byte[32],uint8)'
ended3=$(confirmed_round)
[[ $(hold_until "$tc" "${S[3]}") == "$ended3" && -z $(hold_pointer "${S[3]}") ]]
for i in 0 1 2; do seat_tx "$i" "$approve" --arg "$seq" --arg "$tc" --arg "$(mf "$tc")" --arg 0; done
[[ $(sequence) == "$seq" ]]
seat_tx 4 "$approve" --arg "$seq" --arg "$tc" --arg "$(mf "$tc")" --arg 0
[[ $(sequence) == $((seq + 1)) ]]
# O5: the holder approves the held release, which passes at once. A hold
# replaces the seat's vote; a second entry on a table pays 16,000 microAlgos.
seq=$(sequence)
seat_tx 0 "$approve" --arg "$seq" --arg "$tc" --arg "$(mf "$tc")" --arg 0
seat_tx 1 "$approve" --arg "$seq" --arg "$tc" --arg "$(mf "$tc")" --arg 0
seat_tx 2 "$pol" --arg "$seq" $(policy growth 800)
[[ -n $(seat_slot 2) ]]
seat_hold 2 "$tc" 31700 'missing permit storage deposit'
seat_hold 2 "$tc" 16000 accepted
[[ -z $(seat_slot 2) && $(hold_until "$tc" "${S[2]}") == $(($(confirmed_round) + 30900)) ]]
seat_refused 'release on hold' 3 "$approve" --arg "$seq" --arg "$tc" --arg "$(mf "$tc")" --arg 0
seat_tx 2 "$approve" --arg "$seq" --arg "$tc" --arg "$(mf "$tc")" --arg 0
assert_event 'HoldEnded(address,byte[32])'; assert_event 'ReleaseApproved(uint64,byte[32],byte[32],uint8)'
[[ $(sequence) == $((seq + 1)) && -z $(hold_pointer "${S[2]}") ]]
# T9: the table keeps both ended entries in placement order, readable by one box GET.
ended2=$(confirmed_round)
[[ $(hold_table "$tc") == "$(pk "${S[3]}")$(word_hex "$ended3")$(pk "${S[2]}")$(word_hex "$ended2")" ]]
# Decision 7 when the seat's ended entry is not the first one in the table.
seat_hold 2 "$tc" 16000 'hold already used'
# A third holder on one table; its withdrawal ends its hold.
seat_hold 0 "$tc" 16000 accepted
[[ $(hold_table "$tc") == "$(pk "${S[3]}")$(word_hex "$ended3")$(pk "${S[2]}")$(word_hex "$ended2")$(pk "${S[0]}")$(word_hex $(($(confirmed_round) + 30900)))" ]]
seat_tx 0 'withdrawVote(uint64)void' --arg "$(sequence)" --box "b64:$(hold_ref "$tc")"
[[ $(hold_until "$tc" "${S[0]}") == "$(confirmed_round)" && -z $(hold_pointer "${S[0]}") ]]

# Decision 10: the holder's approve or reject of a DIFFERENT release ends its hold.
# hold_ended <target> <member>: HoldEnded for the held target in the last call,
# the member's entry ended in that round and its pointer gone.
hold_ended() {
    [[ $(event_hex 'HoldEnded(address,byte[32])') == "$(pk "${S[$2]}")$(arg_hex "$1")" ]]
    [[ $(hold_until "$1" "${S[$2]}") == "$(confirmed_round)" && -z $(hold_pointer "${S[$2]}") ]]
}
td=$(tgt 5) te=$(tgt 6) tf=$(tgt 7) tg=$(tgt 8)
seq=$(sequence)
seat_hold 1 "$td" $((31700 + early_rent)) accepted; until1=$(hold_until "$td" "${S[1]}")
seat_hold 4 "$tf" $((31700 + early_rent)) accepted; until4=$(hold_until "$tf" "${S[4]}")
# A refused approval reverts as a whole and keeps the caller's own hold.
seat_refused 'release on hold' 1 "$approve" --arg "$seq" --arg "$tf" --arg "$(mf "$tf")" --arg 0 --box "b64:$(hold_ref "$td")"
seat_refused 'stale governance sequence' 1 "$approve" --arg "$((seq - 1))" --arg "$te" --arg "$(mf "$te")" --arg 0 --box "b64:$(hold_ref "$td")"
[[ $(hold_until "$td" "${S[1]}") == "$until1" && $(hold_pointer "${S[1]}") == "$(arg_hex "$td")$(word_hex "$until1")" ]]
seat_refused 'release on hold' 0 "$approve" --arg "$seq" --arg "$td" --arg "$(mf "$td")" --arg 0
# Another seat's reject is not refused while the release is held, and does not end the hold.
seat_tx 0 "$rej" --arg "$seq" --arg "$tf" --arg "$(mf "$tf")" --arg 0
assert_event 'Rejected(uint64,uint64,byte[32],byte[32],uint8)'
[[ $(hold_until "$tf" "${S[4]}") == "$until4" && -n $(hold_pointer "${S[4]}") ]]
seat_refused 'release on hold' 2 "$approve" --arg "$seq" --arg "$tf" --arg "$(mf "$tf")" --arg 0
# The holder approves another release: its vote counts and its hold ends.
seat_tx 1 "$approve" --arg "$seq" --arg "$te" --arg "$(mf "$te")" --arg 0 --box "b64:$(hold_ref "$td")"
hold_ended "$td" 1
[[ $(seat_slot 1) == "$(ballot_hex "$approve" "$seq" "$te" "$(mf "$te")")" ]]
seat_tx 0 "$approve" --arg "$seq" --arg "$td" --arg "$(mf "$td")" --arg 0
# The holder rejects another release: its reject is recorded and its hold ends.
seat_tx 4 "$rej" --arg "$seq" --arg "$tg" --arg "$(mf "$tg")" --arg 0 --box "b64:$(hold_ref "$tf")"
hold_ended "$tf" 4
[[ $(event_hex 'Rejected(uint64,uint64,byte[32],byte[32],uint8)') == "$(word_hex "$seq")$(word_hex 4)$(arg_hex "$tg")$(arg_hex "$(mf "$tg")")00" ]]
[[ $(seat_slot 4) == "2d$(ballot_hex "$approve" "$seq" "$tg" "$(mf "$tg")")" ]]
seat_tx 2 "$approve" --arg "$seq" --arg "$tf" --arg "$(mf "$tf")" --arg 0
[[ $(sequence) == "$seq" ]]

# Decisions 5 and 13: the hold length is an admin-majority setting from 1,300 to 216,000 rounds.
seq=$(sequence)
seat_refused 'invalid hold length' 0 "$pol" --arg "$seq" $(policy hold 1299)
seat_refused 'invalid hold length' 0 "$pol" --arg "$seq" $(policy hold 216001)
seat_tx 1 "$pol" --arg "$seq" $(policy hold 216000)
seat_tx 0 "$pol" --arg "$seq" $(policy hold 1300)
[[ $(sequence) == "$seq" && $(holding) == 30900 ]]
seat_tx 1 "$pol" --arg "$seq" $(policy hold 1300)
seat_tx 2 "$pol" --arg "$seq" $(policy hold 1300)
[[ $(event_hex 'PolicyChanged(uint64,uint64,uint64,uint64,uint64,uint64)') == "$(word_hex "$seq")$(word_hex 15)$(word_hex 20)$(word_hex 10000)$(word_hex "$(growth)")$(word_hex 1300)" && $(holding) == 1300 ]]
# Member 2 holds an approved release that is removed below; this hold expires
# one round before member 1's and keeps its pointer until member 2's next release vote.
removed=$(tgt 63)
seat_hold 2 "$removed" $((31700 + early_rent)) accepted
until2=$(hold_until "$removed" "${S[2]}")

# O4 at 1,300 rounds, with decision 10 and the no-override rules (decision 4):
# member 1 holds the approved daemon release.
seat_hold 1 "$target_arg" 31700 accepted
until=$(hold_until "$target_arg" "${S[1]}")
[[ $until == $(($(confirmed_round) + 1300)) ]]
still_held() {
    [[ $(hold_until "$target_arg" "${S[1]}") == "$until" ]]
    seat_refused 'release on hold' 0 "$approve" --arg "$(sequence)" --arg "$target_arg" --arg "$manifest_arg" --arg 0
}
still_held
# Decision 3: the hold blocks release approval only; booking the approved release still works.
signed_booking "$parent" book accepted "$(approval_arg "$target")" "$(consent_arg)" "$(($(last_round) + 5000))"
poll 'Approved daemon already installed'
signed_booking "$parent" cancel accepted
# Decisions 10 and 11: abstain, check-in, attestation and policy votes keep the hold.
seq=$(sequence)
seat_tx 1 'abstain(uint64)void' --arg "$seq"; still_held
seat_tx 1 'checkIn()void'; still_held
seat_tx 1 "$attest" --arg "$target_arg" --arg "$manifest_arg" --arg 0 --arg 1 --arg "$report"; still_held
seat_tx 1 "$pol" --arg "$seq" $(policy growth 900); still_held
seat_tx 0 "$pol" --arg "$seq" $(policy growth 900)
seat_tx 2 "$pol" --arg "$seq" $(policy growth 900)
[[ $(sequence) == $((seq + 1)) && $(growth) == 900 ]]; still_held
# Decision 3: a majority removes a release while it is held. The calls reference
# its hold box, so only a hold check could refuse them.
seq=$(sequence)
for i in 0 1 2; do seat_tx "$i" "$remove" --arg "$seq" --arg "$removed" --box "b64:$(hold_ref "$removed")"; done
assert_event 'ReleaseRemoved(uint64,byte[32])'
[[ $(sequence) == $((seq + 1)) && $(state_field cmVsZWFzZXM= uint) == 63 && $(hold_until "$removed" "${S[2]}") == "$until2" ]]
((until2 > $(last_round))); still_held
seq=$(sequence)
for i in 0 1 2; do seat_tx "$i" "$pol" --arg "$seq" $(policy hold 1400); done
[[ $(holding) == 1400 ]]; still_held
# The guardian holds seat 0 here: its pause marks the seat active.
method "$lab/creator.key" "$creator" 'pause()void'
[[ $(seen_round 0) == "$(confirmed_round)" ]]
seq=$(sequence)
for i in 1 0 2; do seat_tx "$i" 'resume(uint64)void' --arg "$seq"; done
[[ $(sequence) == $((seq + 1)) ]]; still_held
# T8: a reorder keeps each address's last active round and the hold pointer.
declare -A stamp=()
for i in 3 4; do stamp[$i]=$(seen_round "$i"); done
seq=$(sequence)
for i in 0 1 2; do seat_tx "$i" "$gov" --arg "$seq" --arg "$(roster_of 4 3 2 1 0)"; stamp[$i]=$(confirmed_round); done
for i in 0 1 2 3 4; do [[ $(seen_round $((4 - i))) == "${stamp[$i]}" ]]; done
[[ -n $(hold_pointer "${S[1]}") ]]; still_held
# Evicting the holder deletes its pointer but not its hold; re-admission cannot renew it.
seq=$(sequence)
for i in 0 2 3; do seat_tx "$i" "$gov" --arg "$seq" --arg "$(roster_of 4 3 2 5 0)"; done
[[ -z $(hold_pointer "${S[1]}") ]]; still_held
seat_refused 'not a current admin' 1 'checkIn()void'
seq=$(sequence)
for i in 0 2 3; do seat_tx "$i" "$gov" --arg "$seq" --arg "$(roster_of 4 3 2 1 0)"; done
still_held
seat_hold 1 "$target_arg" 16000 'hold already used'
# The hold still refuses approval in its last round and allows it from round until.
start=$SECONDS
burn_to $((until - 2))
printf 'Burned to round %s in %s s\n' "$((until - 2))" "$((SECONDS - start))"
seq=$(sequence)
seat_refused 'release on hold' 0 "$approve" --arg "$seq" --arg "$target_arg" --arg "$manifest_arg" --arg 0
burn_to $((until - 1))
seat_tx 0 "$approve" --arg "$seq" --arg "$target_arg" --arg "$manifest_arg" --arg 0
[[ $(confirmed_round) == "$until" && -n $(hold_pointer "${S[2]}") ]]
# Member 2's expired hold: its next release vote deletes the pointer and ends nothing.
seat_tx 2 "$approve" --arg "$seq" --arg "$target_arg" --arg "$manifest_arg" --arg 0
[[ -z $(hold_pointer "${S[2]}") && -z $(event_hex 'HoldEnded(address,byte[32])' || :) && $(hold_until "$removed" "${S[2]}") == "$until2" ]]
seat_tx 3 "$approve" --arg "$seq" --arg "$target_arg" --arg "$manifest_arg" --arg 0
assert_event 'ReleaseApproved(uint64,byte[32],byte[32],uint8)'
[[ $(sequence) == $((seq + 1)) ]]
seat_hold 1 "$target_arg" 16000 'hold already used'
# A re-admitted holder has no pointer: its withdraw and its reject leave the hold
# running; its own approval of that release ends it (DECISIONS, approveRelease).
th=$(tgt pointerless)
seat_propose 0 "$th"
seat_hold 3 "$th" $((31700 + early_rent)) accepted
until3=$(hold_until "$th" "${S[3]}")
seq=$(sequence); for i in 0 1 2; do seat_tx "$i" "$gov" --arg "$seq" --arg "$(roster_of 4 5 2 1 0)"; done
seq=$(sequence); for i in 0 1 2; do seat_tx "$i" "$gov" --arg "$seq" --arg "$(roster_of 4 3 2 1 0)"; done
[[ -z $(hold_pointer "${S[3]}") ]]
seq=$(sequence)
seat_tx 3 'withdrawVote(uint64)void' --arg "$seq"
[[ -z $(event_hex 'HoldEnded(address,byte[32])' || :) && $(hold_until "$th" "${S[3]}") == "$until3" ]]
seat_tx 3 "$rej" --arg "$seq" --arg "$th" --arg "$(mf "$th")" --arg 0
[[ -z $(event_hex 'HoldEnded(address,byte[32])' || :) && $(hold_until "$th" "${S[3]}") == "$until3" ]]
seat_refused 'release on hold' 0 "$approve" --arg "$seq" --arg "$th" --arg "$(mf "$th")" --arg 0
seat_tx 3 "$approve" --arg "$seq" --arg "$th" --arg "$(mf "$th")" --arg 0
hold_ended "$th" 3
seat_tx 0 "$approve" --arg "$seq" --arg "$th" --arg "$(mf "$th")" --arg 0
seat_tx 1 "$approve" --arg "$seq" --arg "$th" --arg "$(mf "$th")" --arg 0
assert_event 'ReleaseApproved(uint64,byte[32],byte[32],uint8)'; [[ $(sequence) == $((seq + 1)) ]]

# O3 "-1 for 5 and more admins" at 5, 7, 9 and 11 seats, and decision 6: a
# reject counts only against the release ballot it names.
blocking=([5]=2 [7]=2 [9]=3 [11]=3)
for n in 5 7 9 11; do
    t=$(tgt "$((10 + n))")
    seat_propose 0 "$t"
    seq=$(sequence)
    seat_tx 0 "$rej" --arg "$seq" --arg "$t" --arg "$(mf "$t")" --arg 0
    for ((i=1; i<=n/2+1; i++)); do seat_tx "$i" "$approve" --arg "$seq" --arg "$t" --arg "$(mf "$t")" --arg 0; done
    [[ $(sequence) == "$seq" ]]
    seat_tx "$i" "$approve" --arg "$seq" --arg "$t" --arg "$(mf "$t")" --arg 0
    [[ $(sequence) == $((seq + 1)) ]]
    seq=$(sequence)
    b=${blocking[n]}
    for ((i=0; i<b; i++)); do seat_tx "$i" "$rej" --arg "$seq" --arg "$t" --arg "$(mf "$t")" --arg 0; done
    for ((; i<n; i++)); do seat_tx "$i" "$approve" --arg "$seq" --arg "$t" --arg "$(mf "$t")" --arg 0; done
    [[ $(sequence) == "$seq" ]]
    for ((i=b; i<=b+n/2; i++)); do seat_tx "$i" "$pol" --arg "$seq" $(policy growth "$((n * 10))"); done
    [[ $(sequence) == $((seq + 1)) && $(growth) == $((n * 10)) ]]
    if ((n == 5)); then
        # A reject on manifest M does not count against manifest M2.
        seq=$(sequence)
        seat_tx 0 "$rej" --arg "$seq" --arg "$t" --arg "$(mf "$t")" --arg 0
        f1_propose "${K[0]}" "${S[0]}" 5.1.1 "$(tgt m2)" "$t"
        for i in 1 2 3; do seat_tx "$i" "$approve" --arg "$seq" --arg "$t" --arg "$(tgt m2)" --arg 0; done
        [[ $(sequence) == $((seq + 1)) ]]
        # Two rejects do not hold back a resume at the same sequence.
        method "$lab/creator.key" "$creator" 'pause()void'
        seq=$(sequence)
        for i in 0 1; do seat_tx "$i" "$rej" --arg "$seq" --arg "$t" --arg "$(mf "$t")" --arg 0; done
        for i in 2 3 4; do seat_tx "$i" 'resume(uint64)void' --arg "$seq"; done
        [[ $(sequence) == $((seq + 1)) && $(($(state_field Y3ljbGU= uint) % 2)) == 0 ]]
    fi
    if ((n < 11)); then
        seq=$(sequence)
        for ((i=0; i<=n/2; i++)); do seat_tx "$i" "$gov" --arg "$seq" --arg "$(first $((n + 2)))"; done
        [[ $(state_field c2VhdHM= uint) == $((n + 2)) ]]
    fi
done
# T8: shrinking deletes the vote slots of the removed seats.
for n in 7 5; do
    previous=$(state_field c2VhdHM= uint)
    [[ -n $(seat_slot $((previous - 1))) ]]
    seq=$(sequence)
    for ((i=0; i<=previous/2; i++)); do seat_tx "$i" "$gov" --arg "$seq" --arg "$(first "$n")"; done
    for ((i=n; i<previous; i++)); do [[ -z $(seat_slot "$i") && -z $(global_hex "61$(word_hex "$i")") ]]; done
done
final_app_balance=$(app_balance)
printf 'Application account before/after: %s %s\n' "$initial_app_balance" "$final_app_balance"
jq -en --argjson before "$initial_app_balance" --argjson after "$final_app_balance" '$after.addr==$before.addr and $after.addr==null and $after.amount >= $before.amount' >/dev/null
echo 'Native F1, release proposals by seats and the pipeline key, all majority thresholds, reject, abstain, hold, check-in, attestation, automated attester, pause, consent, immutability and application account checks passed'
