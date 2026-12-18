#!/bin/bash
# Governor limits on an ephemeral dev-mode ledger with Ed25519 kmd accounts: a full
# hold table, the heaviest calls at eleven seats and the largest global state.
set -Eeuo pipefail
trap 'echo "Governor limits test failed at line $LINENO" >&2' ERR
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
started=$SECONDS
# The updater checks that one daemon owns its binary. Each private network
# gets a separate inode even when multiple acceptance jobs share the host.
mkdir "$lab/bin"
for tool in algod goal kmd algocfg algokey; do cp "$(command -v "$tool")" "$lab/bin/$tool"; done
export PATH=$lab/bin:$PATH
cat > "$lab/template.json" <<'JSON'
{"Genesis":{"LastPartKeyRound":1000,"Wallets":[{"Name":"Validator","Stake":0.5,"Online":true},{"Name":"Other","Stake":99.5,"Online":true}]},"Nodes":[{"Name":"Node","Wallets":[{"Name":"Validator","ParticipationOnly":false}]}]}
JSON
goal network create --devMode -r "$net" -n limits -t "$lab/template.json" >/dev/null
algocfg set -d "$ALGORAND_DATA" -p EndpointAddress -v '127.0.0.1:0'
goal network start -r "$net" >/dev/null
endpoint=$(cat "$ALGORAND_DATA/algod.net")
[[ $endpoint =~ ^127\.0\.0\.1:[0-9]+$ ]]
api() {
    printf 'X-Algo-API-Token: %s\n' "$(cat "$ALGORAND_DATA/algod.token")" |
        curl -q --noproxy '*' -fsS --header @- "http://$endpoint$1"
}
parent=$(jq -er '.alloc[] | select(.comment=="Validator") | .addr' "$ALGORAND_DATA/genesis.json")
source "$root/tests/private-grants.sh"
delegation=$(private_registry "$parent")

# Three rosters of eleven: A0-A10, A11-A21 and A22-A32. Five unfunded automated attester keys.
A=(); U=()
for ((i=0; i<33; i++)); do A+=("$(goal account new | awk '{print $NF}')"); done
for ((i=0; i<5; i++)); do U+=("$(goal account new | awk '{print $NF}')"); done
# One round per group of 16 payments.
mkdir "$lab/fund"
for ((i=0; i<33; i++)); do goal clerk send -f "$parent" -t "${A[i]}" -a 3000000 -o "$lab/fund/$(printf %02d "$i")" >/dev/null; done
payments=("$lab"/fund/*)
for ((i=0; i<${#payments[@]}; i+=16)); do
    cat "${payments[@]:i:16}" > "$lab/fund.txn"
    goal clerk group -i "$lab/fund.txn" -o "$lab/fund-$i.grp"
done
cat "$lab"/fund-*.grp > "$lab/fund.txn"
goal clerk sign -i "$lab/fund.txn" -o "$lab/fund.stxn" >/dev/null
goal clerk rawsend -f "$lab/fund.stxn" >/dev/null
[[ $(api "/v2/accounts/${A[32]}?exclude=all" | jq -er .amount) -ge 3000000 ]]

roster_of() { local i list=(); for i; do list+=("${A[i]}"); done; jq -cn --args '$ARGS.positional' "${list[@]}"; }
app=$(goal app method --create --from "$parent" --method 'create(address[],address,uint64,uint64,uint64)void' \
    --arg "$(roster_of {0..10})" --arg "\"$parent\"" --arg 0 --arg "$delegation" --arg 259200 --foreign-app "$delegation" \
    --approval-prog "$root/contract/approval.teal" --clear-prog "$root/contract/clear.teal" --extra-pages 4 --box str:install.sh \
    --global-byteslices 44 --global-ints 17 --local-ints 0 --local-byteslices 0 --fee 20000 | awk '/Created app with app index/{print $NF}')
app_address=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
goal clerk send -f "$parent" -t "$app_address" -a 2000000 >/dev/null
app_state() { api "/v2/applications/$app"; }
source "$root/tests/governance.sh"
pk() { address_hex <<< "$1"; }
tgt() { printf '%s' "$1" | openssl dgst -sha256 -binary | openssl base64 -A | jq -Rs .; }
hold_abi='hold(byte[32])void'
rej=$reject_abi
# Distinct policy votes (growth reserve i, other values at their defaults) fill the ballots.
gr='setPolicy(uint64,uint64,uint64,uint64,uint64,uint64)void'
auto=$auto_abi
attest=$attest_abi
gov_abi='replaceAdmins(uint64,address[])void'
manifest=$(tgt manifest)
T=$(tgt T); P=$(tgt P); Q=$(tgt Q); W=$(tgt W); X=$(tgt X)
deny() {
    local reason=$1; shift
    if "$@" > "$lab/deny" 2>&1; then echo "Unexpected acceptance: $*" >&2; exit 1; fi
    python3 "$root/tests/avm-refusal.py" "$lab/deny" "$reason" "$app=$root/contract/approval.teal"
}
# Documented references plus the hold box that the caller's live pointer names.
pointer_ref() {
    local pointer box
    pointer=$(hold_pointer "${A[$1]}")
    if [[ -z $pointer ]]; then return; fi
    box=b64:$(unhex "48${pointer:0:64}" | openssl base64 -A)
    if [[ " ${refs[*]} " != *" $box "* ]]; then refs+=(--box "$box"); fi
}
# Every call pays the documented 20,000 fee and keeps algod's confirmed transaction.
gov() {
    local i=$1 sig=$2 id; shift 2
    method_refs "${A[i]}" "$sig" "$@"
    case $sig in approveRelease*|reject\(*|withdrawVote*) pointer_ref "$i";; esac
    goal app method --app-id "$app" --from "${A[i]}" --method "$sig" "${refs[@]}" --fee 20000 "$@" > "$lab/out" || return 1
    id=$(grep -oE 'Transaction [A-Z2-7]{52} committed' "$lab/out" | tail -1 | awk '{print $2}')
    api "/v2/transactions/pending/$id" > "$lab/confirmed.json"
}
# Six of eleven seats pass; the sixth call decides.
pass() {
    local first=$1 sig=$2 s i; shift 2
    s=$(sequence)
    for ((i=first; i<first+6; i++)); do gov "$i" "$sig" --arg "$s" "$@"; done
    [[ $(sequence) == $((s + 1)) ]]
}
# "consumed added inner" opcode budget of a call simulated against the current
# ledger; the contract raises its budget with zero-fee inner calls paid by the fee.
budget() {
    local i=$1 sig=$2; shift 2
    method_refs "${A[i]}" "$sig" "$@"; pointer_ref "$i"
    goal app method --app-id "$app" --from "${A[i]}" --method "$sig" "${refs[@]}" --fee 20000 "$@" --out "$lab/simulate.txn" >/dev/null
    goal clerk simulate --allow-empty-signatures -t "$lab/simulate.txn" > "$lab/simulate.json"
    jq -er '."txn-groups"[0] | select(."failure-message" == null) |
        "\(."app-budget-consumed") \(."app-budget-added") \(."txn-results"[0]."txn-result"."inner-txns" // [] | length)"' "$lab/simulate.json"
}
# A [pay, hold] group. With a reason, the group must be refused with it.
hold_group() {
    local i=$1 held=$2 amount=$3 reason=${4:-} id
    method_refs "${A[i]}" "$hold_abi" --arg "$held"; pointer_ref "$i"
    goal app method --app-id "$app" --from "${A[i]}" --method "$hold_abi" --arg "$held" "${refs[@]}" --fee 20000 --out "$lab/hold-call" >/dev/null
    goal clerk send -f "${A[i]}" -t "$app_address" -a "$amount" --out "$lab/rent" >/dev/null
    cat "$lab/rent" "$lab/hold-call" > "$lab/ungrouped"
    goal clerk group -i "$lab/ungrouped" -o "$lab/group" >/dev/null
    goal clerk sign -i "$lab/group" -o "$lab/signed" >/dev/null
    if [[ -n $reason ]]; then deny "$reason" goal clerk rawsend -f "$lab/signed"; return; fi
    goal clerk rawsend -f "$lab/signed" > "$lab/out"
    id=$(awk '/^Raw transaction ID /{id=$4}END{print id}' "$lab/out")
    api "/v2/transactions/pending/$id" > "$lab/confirmed.json"
}
# Principal without devMode rewards, and the minimum balance, of the app account.
app_funds() { api "/v2/accounts/$app_address?exclude=all" | jq -er '"\(.amount - .rewards) \(."min-balance")"'; }
# A hold that must succeed: the rent arrives exactly and is locked exactly, and the entry runs 30,900 rounds.
paid_hold() {
    local i=$1 held=$2 amount=$3 funds before_min after after_min previous
    previous=$(hold_pointer "${A[i]}")
    read -r funds before_min <<< "$(app_funds)"
    hold_group "$i" "$held" "$amount"
    read -r after after_min <<< "$(app_funds)"
    ((after - funds == amount && after_min - before_min == amount))
    assert_event 'Held(uint64,byte[32],uint64)'
    [[ $(hold_until "$held" "${A[i]}") == $(($(confirmed_round) + 30900)) ]]
    if [[ -n $previous ]]; then
        assert_event 'HoldEnded(address,byte[32])'
        [[ $(hold_until "$(unhex "${previous:0:64}" | openssl base64 -A | jq -Rs .)" "${A[i]}") == "$(confirmed_round)" ]]
    fi
}
# Global keys by kind: uints, and byte slices by first letter (named: consent, guardian, seen).
census() {
    app_state | python3 -c 'import base64, collections, json, sys
state = json.load(sys.stdin)["params"]["global-state"]
kinds = collections.Counter(chr(base64.b64decode(s["key"])[0]) if s["value"]["type"] == 1 else "uint" for s in state)
print(" ".join(f"{k}={kinds[k]}" for k in sorted(kinds)))'
}
app_state | jq -e '.params."global-state-schema" == {"num-byte-slice":44,"num-uint":17}' >/dev/null
[[ $(census) == 'a=11 c=1 g=1 s=1 uint=17' ]]

# (a) One release's hold table T filled by 32 distinct addresses through roster churn.
# Each holder first holds T, then P: the P hold ends its T entry through the live
# pointer, so T ends full with no live entry and P full with live entries.
read -r free0 min0 <<< "$(app_funds)"
# The first hold of a release also pays for its early record.
hold_group 0 "$T" $((31699 + early_rent)) 'missing permit storage deposit'
fill() {
    local i amount
    for i; do
        amount=16000; if ((i == 0)); then amount=$((31700 + early_rent)); fi
        paid_hold "$i" "$T" "$amount"
        paid_hold "$i" "$P" "$amount"
        if ((i == 0)); then hold_group 1 "$T" 31700 'missing permit storage deposit'; fi
    done
}
fill {0..10}
pass 0 "$gov_abi" --arg "$(roster_of {11..21})"
fill {11..21}
pass 11 "$gov_abi" --arg "$(roster_of {22..32})"
# (b) The 32nd hold on P runs with a live pointer to the full T: 32 entries scanned
# to end the old hold, 31 scanned and one appended at fee 20,000.
fill {22..31}
for held in "$T" "$P"; do
    table=$(hold_table "$held")
    ((${#table} == 2 * 1280))
    for ((k=0; k<32; k++)); do [[ ${table:k*80:64} == "$(pk "${A[k]}")" ]]; done
done
hold_group 32 "$T" 16000 'hold table full'
hold_group 32 "$P" 16000 'hold table full'
read -r free min <<< "$(app_funds)"
((free - min == free0 - min0 && min - min0 == 2 * (31700 + early_rent + 31 * 16000)))
echo "PASS 32 distinct holders through two roster changes fill a hold table; the 33rd is refused; each deposit is exact and only covers its rent"

# (b) Heaviest calls at eleven seats, each ending a live hold on the full table P.
# T is the last of the eight digests in its manifest's proposal: the deciding
# approval scans the longest proposal next to both full hold tables.
eight=(); for k in 1 2 3 4 5 6 7; do eight+=("$(tgt "digest $k")"); done; eight+=("$T")
propose_release "${A[32]}" 5.1.1 "$manifest" "${eight[@]}"
assert_event "$proposed_event"
s=$(sequence)
gov 22 "$rej" --arg "$s" --arg "$X" --arg "$manifest" --arg 0
assert_event 'HoldEnded(address,byte[32])'
[[ -z $(hold_pointer "${A[22]}") && $(hold_until "$P" "${A[22]}") == "$(confirmed_round)" ]]
gov 23 'withdrawVote(uint64)void' --arg "$s"
assert_event 'HoldEnded(address,byte[32])'
[[ -z $(hold_pointer "${A[23]}") && $(hold_until "$P" "${A[23]}") == "$(confirmed_round)" ]]
# Approvals of T scan its 32 ended entries and the caller's 32-entry P table. The sixth decides.
for i in {24..29}; do
    if ((i == 29)); then
        simulated=$(budget "$i" "$approve_abi" --arg "$s" --arg "$T" --arg "$manifest" --arg 0)
        read -r consumed added inner <<< "$simulated"
        echo "Deciding approveRelease: $consumed opcodes with $inner budget calls ($added available); fee needed $((1000 * (inner + 1))) of 20000"
        ((consumed < added && 1000 * (inner + 1) <= 20000))
    fi
    gov "$i" "$approve_abi" --arg "$s" --arg "$T" --arg "$manifest" --arg 0
    assert_event 'HoldEnded(address,byte[32])'
    [[ -z $(hold_pointer "${A[i]}") && $(hold_until "$P" "${A[i]}") == "$(confirmed_round)" ]]
done
assert_event 'ReleaseApproved(uint64,byte[32],byte[32],uint8)'
[[ $(sequence) == $((s + 1)) ]]
approval_arg "$(jq -r . <<< "$T")" >/dev/null
echo "PASS with 11 seats, 32-entry tables and an 8-digest proposal, reject, withdrawVote and the deciding approveRelease end a hold at fee 20000"

# (c) Fullest global state: 11 'a', 11 'h', 5 'u' and 11 'v' slots.
for i in {22..29} 32; do
    amount=16000; if ((i == 22)); then amount=$((31700 + early_rent)); fi
    paid_hold "$i" "$Q" "$amount"
done
pass 22 "$auto" --arg "$(jq -cn --args '$ARGS.positional' "${U[@]}")" --arg 1
for i in {0..4}; do [[ $(global_hex "75$(word_hex "$i")") == "$(pk "${U[i]}")" ]]; done
s=$(sequence)
for i in {22..32}; do gov "$i" "$gr" --arg "$s" --arg 15 --arg 20 --arg 10000 --arg "$i" --arg 30900; done
[[ $(sequence) == "$s" && $(state_field Z3Jvd3RoQnBz uint) == 500 ]]
full='a=11 c=1 g=1 h=11 s=1 u=5 uint=17 v=11'
[[ $(census) == "$full" ]]
gov 32 'checkIn()void'
[[ $(census) == "$full" ]]
# Three pending upgrade decisions (upg0, upg1, upg2) take the last three byte slices.
# The deciding approveUpgrade is measured at eleven seats in the fullest state.
up='approveUpgrade(uint64,uint64,byte[32],byte[32],byte[32],uint8,uint8,uint8,uint8)void'
zero=$(head -c 32 /dev/zero | openssl base64 -A | jq -Rs .)
s=$(sequence)
for i in {22..27}; do
    if ((i == 27)); then
        read -r consumed added inner <<< "$(budget "$i" "$up" --arg "$s" --arg 0 --arg "$T" --arg "$P" --arg "$Q" --arg 3 --arg 15 --arg 44 --arg 2)"
        echo "Deciding approveUpgrade: $consumed opcodes with $inner budget calls ($added available); fee needed $((1000 * (inner + 1))) of 20000"
        ((consumed < added && 1000 * (inner + 1) <= 20000))
    fi
    gov "$i" "$up" --arg "$s" --arg 0 --arg "$T" --arg "$P" --arg "$Q" --arg 3 --arg 15 --arg 44 --arg 2
done
assert_event 'UpgradeApproved(uint64,uint64,byte[32],byte[32],byte[32],uint8,uint8,uint8,uint8,uint64,uint64)'
pass 22 "$up" --arg 1 --arg "$T" --arg "$P" --arg "$Q" --arg 1 --arg 3 --arg 0 --arg 2
pass 22 "$up" --arg 2 --arg "$zero" --arg "$zero" --arg "$zero" --arg 0 --arg 0 --arg 0 --arg 0
[[ $(census) == "${full/u=5/u=8}" ]]
app_state | jq -e '[.params."global-state"[] | select(.value.type == 1)] | length == 44' >/dev/null
for t in 0 1 2; do pass 22 'cancelUpgrade(uint64,uint64)void' --arg "$t"; assert_event 'UpgradeCancelled(uint64,uint64)'; done
[[ $(census) == "$full" ]]
s=$(sequence)

# (d) Malformed arguments for the new methods.
selector() { printf '%s' "$1" | openssl dgst -sha512-256 -binary | head -c 4 | openssl base64 -A; }
zeros() { head -c "$1" /dev/zero | openssl base64 -A; }
raw() {
    local sig=$1 args=() a; shift
    for a in "$(selector "$sig")" "$@"; do args+=(--app-arg "b64:$a"); done
    goal app call --app-id "$app" --from "${A[32]}" "${args[@]}" "${budget_ref[@]}" --fee 20000
}
bytes32='invalid number of bytes for arc4.static_array<arc4.uint8, 32>'
word=$(unhex "$(word_hex "$s")" | openssl base64 -A)
deny "$bytes32" raw "$hold_abi" "$(zeros 31)"
deny "$bytes32" raw "$hold_abi" "$(zeros 33)"
# reject checks its own field lengths. Match the precise source assertions.
deny 'target.length === 32' raw "$rej" "$word" "$(zeros 31)" "$(zeros 32)" AA==
deny 'manifest.length === 32' raw "$rej" "$word" "$(zeros 32)" "$(zeros 31)" AA==
deny 'flags.bytes.length === 1' raw "$rej" "$word" "$(zeros 32)" "$(zeros 32)" AAA=
deny "$bytes32" raw "$attest" "$(zeros 32)" "$(zeros 32)" AA== AQ== "$(zeros 33)"
deny 'invalid number of bytes for arc4.uint8' raw "$attest" "$(zeros 32)" "$(zeros 32)" AA== AAE= "$(zeros 32)"
deny 'invalid number of bytes for arc4.uint8' raw "$attest" "$(zeros 32)" "$(zeros 32)" AAA= AQ== "$(zeros 32)"
deny 'invalid verdict' gov 32 "$attest" --arg "$T" --arg "$manifest" --arg 0 --arg 4 --arg "$manifest"
deny 'invalid verdict' gov 32 "$attest" --arg "$T" --arg "$manifest" --arg 0 --arg 255 --arg "$manifest"
keys=$(for a in "${U[@]}"; do pk "$a"; done | tr -d '\n')
array='invalid number of bytes for arc4.dynamic_array<arc4.static_array<arc4.uint8, 32>>'
deny "$array" raw "$auto" "$word" "$(unhex "0006$keys" | openssl base64 -A)" "$word"
deny "$array" raw "$auto" "$word" "$(unhex "0001${keys:0:128}" | openssl base64 -A)" "$word"
deny 'expected at most 5 automated attesters' gov 32 "$auto" --arg "$s" --arg "$(jq -cn --args '$ARGS.positional' "${U[@]}" "${A[0]}")" --arg 0
[[ $(census) == "$full" && $(sequence) == "$s" ]]
echo "PASS the fullest global state is 44 byte slices (41 plus three pending upgrades) and 17 uints, and malformed arguments are refused"

# (e) Release proposals (B078): "The version should be on chain to avoid any human errors."
# Seats A22-A32 and automated attesters U0-U4 are current; A0 and the guardian are neither.
for k in 0 1 4; do goal clerk send -f "$parent" -t "${U[k]}" -a 1000000 >/dev/null; done
# A proposal group signed by kmd that must be refused with the reason.
propose_denied() { local reason=$1; shift; propose_group "$@"; propose_sign; deny "$reason" goal clerk rawsend -f "$lab/propose.stxn"; }
M1=$(tgt 'manifest one'); M2=$(tgt 'manifest two'); M3=$(tgt 'manifest three'); M9=$(tgt 'manifest never proposed')
D1=$(tgt 'daemon one'); D2=$(tgt 'daemon two'); D3=$(tgt 'daemon three'); D9=$(tgt 'daemon unlisted')
s=$(sequence)
# Longest roster and final attester slot. Check the pipeline fee and
# the longest lookup for the first vouch, including the early box deposit.
large=$(tgt 'large manifest')
last=$(tgt 'last binary')
propose_fee=4000 propose_release "${U[4]}" 5.2.0 "$large" "${eight[@]:0:7}" "$last"
args=(--arg "$last" --arg "$large" --arg 0 --arg 0 --arg "$large")
method_refs "${U[4]}" "$attest" "${args[@]}"
goal app method --app-id "$app" --from "${U[4]}" --method "$attest" "${refs[@]}" --fee 2000 "${args[@]}" --out "$lab/vouch-call" >/dev/null
goal clerk send -f "${U[4]}" -t "$app_address" -a "$early_rent" --out "$lab/vouch-pay" >/dev/null
cat "$lab/vouch-pay" "$lab/vouch-call" > "$lab/vouch.txn"
goal clerk group -i "$lab/vouch.txn" -o "$lab/vouch.grp" >/dev/null
goal clerk sign -i "$lab/vouch.grp" -o "$lab/vouch.stxn" >/dev/null
goal clerk rawsend -f "$lab/vouch.stxn" >/dev/null
echo "PASS the fifth automated attester proposes eight digests and vouches for the last with eleven governors"

# (1) The automated attester proposes as automated = 1, paying exactly the box rent.
read -r free0 min0 <<< "$(app_funds)"
propose_release "${U[0]}" 5.2.0 "$M1" "$D1" "$D2"
[[ $(event_hex "$proposed_event") == "$(proposed_hex "${U[0]}" 1 5.2.0 "$M1" "$D1" "$D2")" ]]
read -r free min <<< "$(app_funds)"
((free - free0 == 2500 + 400 * (58 + 64 + 16) && min - min0 == 2500 + 400 * (58 + 64 + 16)))
# (3) The box is itob(major) || itob(minor) || itob(patch) || digests || masks; the version reads back.
[[ $(proposal_hex "$M1") == "$(word_hex 5)$(word_hex 2)$(word_hex 0)$(arg_hex "$D1")$(arg_hex "$D2")$(word_hex 1)$(word_hex 2)" ]]
[[ $(proposal_version "$M1") == 5.2.0 ]]
echo "PASS an automated attester proposes 5.2.0 with automated = 1; the box holds the version and digests and reads back as 5.2.0"
# A seat proposes as automated = 0.
propose_release "${A[22]}" 5.1.2 "$M2" "$D3"
[[ $(event_hex "$proposed_event") == "$(proposed_hex "${A[22]}" 0 5.1.2 "$M2" "$D3")" ]]
[[ $(proposal_version "$M2") == 5.1.2 && $(proposal_hex "$M2") == "$(word_hex 5)$(word_hex 1)$(word_hex 2)$(arg_hex "$D3")$(word_hex 1)" ]]
echo "PASS a seat proposes 5.1.2 with automated = 0"
# (2) A former seat and the guardian are neither seats nor attesters.
for who in "${A[0]}" "$parent"; do propose_denied 'not a current admin' "$who" 5.3.0 "$M3" "$(digests_b64 "$D1")"; done
# (4) A manifest is proposed once, by anyone.
propose_denied 'manifest already proposed' "${A[23]}" 5.2.0 "$M1" "$(digests_b64 "$D9")"
propose_denied 'manifest already proposed' "${U[1]}" 5.9.9 "$M2" "$(digests_b64 "$D3")"
[[ $(proposal_version "$M1") == 5.2.0 && $(proposal_version "$M2") == 5.1.2 ]]
echo "PASS non-admins are refused and a second proposal of the same manifest is refused"
# (5) 1 to 8 whole digests: none, nine, and 33 or 257 bytes are refused (8 passed in (b)).
nine=("${eight[@]}" "$D9")
for list in '' "$(digests_b64 "${nine[@]}")" "$(head -c 33 /dev/zero | openssl base64 -A)" "$(head -c 257 /dev/zero | openssl base64 -A)"; do
    propose_denied 'expected 1 to 8 digests' "${A[23]}" 5.3.0 "$M3" "$list"
done
# (6) The deposit: one microAlgo short or over, no payment, or paid by another account.
deposit=$(proposal_deposit 32)
propose_pay=$((deposit - 1)) propose_denied 'missing permit storage deposit' "${A[23]}" 5.3.0 "$M3" "$(digests_b64 "$D1")"
propose_pay=$((deposit + 1)) propose_denied 'missing permit storage deposit' "${A[23]}" 5.3.0 "$M3" "$(digests_b64 "$D1")"
propose_pay=none propose_denied 'Txn.groupIndex > 0' "${A[23]}" 5.3.0 "$M3" "$(digests_b64 "$D1")"
propose_payer=${A[24]} propose_denied 'missing permit storage deposit' "${A[23]}" 5.3.0 "$M3" "$(digests_b64 "$D1")"
[[ -z $(proposal_hex "$M3") ]]
echo "PASS 0 digests, 9 digests, partial digests and every wrong deposit are refused and leave no proposal"
# (7) "approval is possible only for a binary listed in a proposal".
gov_denied() { local reason=$1; shift; deny "$reason" gov "$@"; }
gov_denied 'release not proposed' 30 "$approve_abi" --arg "$s" --arg "$D9" --arg "$M9" --arg 0
gov_denied 'release not proposed' 30 "$approve_abi" --arg "$s" --arg "$D9" --arg "$M1" --arg 0
gov_denied 'release not proposed' 30 "$approve_abi" --arg "$s" --arg "$D1" --arg "$M2" --arg 0
gov 30 "$approve_abi" --arg "$s" --arg "$D2" --arg "$M1" --arg 0
# The vote ends A30's live hold on P (decision 10), so one pointer fewer below.
assert_event 'HoldEnded(address,byte[32])'
ballot=$({ printf '%s' "$approve_abi" | openssl dgst -sha512-256 -binary | head -c 4; unhex "$(word_hex "$s")"
    for a in "$D2" "$M1"; do plain_b64 "$a" | openssl base64 -A -d; done; printf '\0'; } | openssl dgst -sha256 -r | cut -c1-64)
[[ $(seat_slot 8) == "$ballot" ]]
echo "PASS no bare hash: approveRelease of a digest with no proposal, or not listed in its manifest's proposal, is refused with 'release not proposed'; a listed digest is approved"
# (8) proposeRelease takes exactly seven arguments.
deny 'wrong argument count' raw "$propose_abi" "$word" "$word" "$word" "$(zeros 32)" "$(zeros 34)" AA==
deny 'wrong argument count' raw "$propose_abi" "$word" "$word" "$word" "$(zeros 32)" "$(zeros 34)" AA== "$(zeros 10)" AA==
# (9) The automated attester proposes and attests but still casts no vote of any kind.
as_attester() {
    local sig=$1; shift
    method_refs "${U[0]}" "$sig" "$@"
    goal app method --app-id "$app" --from "${U[0]}" --method "$sig" "${refs[@]}" --fee 20000 "$@"
}
deny 'not a current admin' as_attester "$approve_abi" --arg "$s" --arg "$D1" --arg "$M1" --arg 0
deny 'not a current admin' as_attester "$rej" --arg "$s" --arg "$D1" --arg "$M1" --arg 0
deny 'not a current admin' as_attester 'abstain(uint64)void' --arg "$s"
deny 'not a current admin' as_attester 'withdrawVote(uint64)void' --arg "$s"
deny 'not a current admin' as_attester 'checkIn()void'
deny 'not a current admin' as_attester "$gr" --arg "$s" --arg 15 --arg 20 --arg 10000 --arg 100 --arg 30900
[[ $(census) == "${full/h=11/h=10}" && $(sequence) == "$s" ]]
echo "PASS proposeRelease refuses a wrong argument count; the automated attester cannot approve its own proposal or cast any other vote"

# (b) replaceAdmins from the fullest state to eleven different addresses: the deciding vote at fee 20000.
pass 22 "$gov_abi" --arg "$(roster_of {0..10})"
assert_event 'RosterChanged(uint64,byte[32])'
for i in {0..10}; do [[ $(global_hex "61$(word_hex "$i")") == "$(pk "${A[i]}")" ]]; done
[[ $(census) == 'a=11 c=1 g=1 s=1 u=5 uint=17 v=11' ]]
# The new roster fills the state again to exactly the same size.
for i in {0..10}; do
    amount=16000; if ((i == 0)); then amount=$((31700 + early_rent)); fi
    paid_hold "$i" "$W" "$amount"
done
s=$(sequence)
for i in {0..10}; do gov "$i" "$gr" --arg "$s" --arg 15 --arg 20 --arg 10000 --arg "$i" --arg 30900; done
[[ $(census) == "$full" ]]
echo "PASS replaceAdmins 11 -> 11 different addresses from the fullest state; the state refills to exactly 41 byte slices"
echo "Governor limits passed in $((SECONDS - started)) s"
