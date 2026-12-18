#!/bin/bash
# Upgradable gate and delegation registry (B085) on an ephemeral dev-mode ledger
# with Ed25519 kmd accounts. Block time moves forward with the dev-mode timestamp
# offset, as in the price oracle's chain tests. The replacement programs are the
# pinned ones with a harmless marker, assembled by goal at test time.
set -Eeuo pipefail
trap 'echo "Upgrade test failed at line $LINENO" >&2' ERR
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
mkdir "$lab/bin"
for tool in algod goal kmd algocfg algokey; do cp "$(command -v "$tool")" "$lab/bin/$tool"; done
export PATH=$lab/bin:$PATH
cat > "$lab/template.json" <<'JSON'
{"Genesis":{"LastPartKeyRound":1000,"Wallets":[{"Name":"Validator","Stake":0.5,"Online":true},{"Name":"Other","Stake":99.5,"Online":true}]},"Nodes":[{"Name":"Node","Wallets":[{"Name":"Validator","ParticipationOnly":false}]}]}
JSON
goal network create --devMode -r "$net" -n upgrades -t "$lab/template.json" >/dev/null
algocfg set -d "$ALGORAND_DATA" -p EndpointAddress -v '127.0.0.1:0'
goal network start -r "$net" >/dev/null
endpoint=$(cat "$ALGORAND_DATA/algod.net")
[[ $endpoint =~ ^127\.0\.0\.1:[0-9]+$ ]]
api() {
    printf 'X-Algo-API-Token: %s\n' "$(cat "$ALGORAND_DATA/algod.token")" |
        curl -q --noproxy '*' -fsS --header @- "http://$endpoint$1"
}
devmode() {
    printf 'X-Algo-API-Token: %s\n' "$(cat "$ALGORAND_DATA/algod.admin.token")" |
        curl -q --noproxy '*' -fsS -X POST --header @- "http://$endpoint/v2/devmode/blocks/offset/$1" >/dev/null
}
parent=$(jq -er '.alloc[] | select(.comment=="Validator") | .addr' "$ALGORAND_DATA/genesis.json")
ticks=0
tick() { ticks=$((ticks + 1)); goal clerk send -f "$parent" -t "$parent" -a 0 --note "tick $ticks" >/dev/null; }
# Each block is one second after the previous one; jump lets seconds pass in one block.
devmode 1
jump() { devmode "$1"; tick; devmode 1; }
now() { api "/v2/blocks/$(api /v2/status | jq -er '."last-round"')?header-only=true&format=json" | jq -er .block.ts; }
# at T: the last block's time becomes T exactly, so the next transaction sees Global.latestTimestamp == T.
at() { local gap; gap=$(($1 - $(now))); ((gap >= 1)); devmode "$gap"; tick; devmode 1; [[ $(now) == "$1" ]]; }
source "$root/tests/private-grants.sh"

# Admins A0-A3 (A3 joins through replaceAdmins), the guardian, anyone N, a poor P, another creator O and the delegate.
A=(); for i in 0 1 2 3; do A+=("$(goal account new | awk '{print $NF}')"); done
guardian=$(goal account new | awk '{print $NF}'); guardian2=$(goal account new | awk '{print $NF}')
N=$(goal account new | awk '{print $NF}'); P=$(goal account new | awk '{print $NF}'); O=$(goal account new | awk '{print $NF}')
delegate=$(goal account new | awk '{print $NF}')
for who in "${A[@]}" "$guardian" "$N" "$O" "$delegate"; do goal clerk send -f "$parent" -t "$who" -a 10000000 >/dev/null; done
# P keeps 8,000 microAlgos above its minimum balance after a 2,000 fee.
goal clerk send -f "$parent" -t "$P" -a 110000 >/dev/null

# The gate under test waits one hour longer than the 15-minute floor, so a check that
# used the floor in place of the stored wait would show.
floor_s=900
ceiling_s=31536000
wait_s=$((floor_s + 3600))
window=2592000
create_abi='create(address[],address,uint64,uint64,uint64)void'
up_abi='approveUpgrade(uint64,uint64,byte[32],byte[32],byte[32],uint8,uint8,uint8,uint8)void'
cancel_abi='cancelUpgrade(uint64,uint64)void'
approved_event='UpgradeApproved(uint64,uint64,byte[32],byte[32],byte[32],uint8,uint8,uint8,uint8,uint64,uint64)'
upgraded_event='Upgraded(byte[32],byte[32],byte[32],uint8)'
gate_teal=$root/contract/approval.teal
registry_teal=$root/contract/delegation/approval.teal
delegation=$(private_registry "$parent")
registry_state() { api "/v2/applications/$delegation" | jq -r --arg k "$(printf '%s' "$1" | openssl base64 -A)" '.params."global-state"[] | select(.key==$k) | .value.uint'; }
roster=$(jq -cn --args '$ARGS.positional' "${A[0]}" "${A[1]}" "${A[2]}")
create_gate() {
    goal app method --create --from "$parent" --method "$create_abi" --arg "$roster" --arg "\"$guardian\"" --arg 0 \
        --arg "$delegation" --arg "$1" --foreign-app "$delegation" --approval-prog "$root/contract/approval.teal" \
        --clear-prog "$root/contract/clear.teal" --extra-pages 4 --box str:install.sh --global-byteslices 44 --global-ints 17 \
        --local-ints 0 --local-byteslices 0 --fee 20000
}
# An AVM refusal with the source assertion that refused.
deny() {
    local reason=$1 failed; shift
    if "$@" > "$lab/deny" 2>&1; then echo "Unexpected acceptance: $*" >&2; exit 1; fi
    failed=$(grep -o 'app=[0-9]*' "$lab/deny" | head -1 | cut -d= -f2)
    python3 "$root/tests/avm-refusal.py" "$lab/deny" "$reason" "${failed:-0}=$gate_teal" \
        ${app:+"$app=$gate_teal"} "$delegation=$registry_teal"
}
# A refusal outside an assertion, matched in algod's message.
refuse() {
    local pattern=$1; shift
    if "$@" > "$lab/deny" 2>&1; then echo "Unexpected acceptance: $*" >&2; exit 1; fi
    grep -Eq "$pattern" "$lab/deny" || { cat "$lab/deny" >&2; exit 1; }
}

# An application of another creator: "bind" makes it call bind on the registry;
# "set" stores an upg1 decision beside renounced=0 and epoch=0, as a gate would.
cat > "$lab/foreign.teal" <<'TEAL'
#pragma version 10
txn ApplicationID
bz create
txna ApplicationArgs 0
pushbytes "bind"
==
bnz bind
pushbytes "upg1"
txna ApplicationArgs 1
app_global_put
pushint 1
return
bind:
itxn_begin
pushint 6
itxn_field TypeEnum
txna Applications 1
itxn_field ApplicationID
pushbytes "bind"
itxn_field ApplicationArgs
pushint 0
itxn_field Fee
itxn_submit
pushint 1
return
create:
pushbytes "renounced"
pushint 0
app_global_put
pushbytes "epoch"
pushint 0
app_global_put
pushint 1
TEAL
printf '#pragma version 10\npushint 1\n' > "$lab/accept.teal"
foreign=$(goal app create --creator "$O" --approval-prog "$lab/foreign.teal" --clear-prog "$lab/accept.teal" \
    --global-ints 2 --global-byteslices 1 --local-ints 0 --local-byteslices 0 | awk '/Created app with app index/{print $NF}')
[[ $foreign =~ ^[1-9][0-9]*$ ]]

# (l) The registry starts unbound; the gate's creation binds it once.
[[ $(registry_state gate) == 0 && $(registry_state format) == 1 && $(registry_state 'done') == 0 ]]
app=''
deny 'bind is called by a gate of the same creator' goal app call --app-id "$foreign" --from "$N" --app-arg str:bind \
    --foreign-app "$delegation" --fee 2000
deny 'upgrade wait below 15 minutes' create_gate $((floor_s - 1))
deny 'upgrade wait above 1 year' create_gate $((ceiling_s + 1))
[[ $(registry_state gate) == 0 ]]
# The longest wait is accepted (on a registry of its own).
own=$delegation; delegation=$(private_registry "$parent")
longest=$(create_gate "$ceiling_s" | awk '/Created app with app index/{print $NF}')
[[ $longest =~ ^[1-9][0-9]*$ && $(registry_state gate) == "$longest" ]]
delegation=$own
app=$(create_gate "$wait_s" | awk '/Created app with app index/{print $NF}')
[[ $app =~ ^[1-9][0-9]*$ ]]
app_address=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
goal clerk send -f "$parent" -t "$app_address" -a 3000000 >/dev/null
app_state() { api "/v2/applications/$app"; }
source "$root/tests/governance.sh"
[[ $(registry_state gate) == "$app" ]]
[[ $(state_field Zm9ybWF0 uint) == 5 && $(state_field d2FpdA== uint) == "$wait_s" ]]
[[ $(state_field ZXBvY2g= uint) == 0 && $(state_field cmVub3VuY2Vk uint) == 0 ]]
app_state | jq -e '.params."global-state-schema" == {"num-byte-slice":44,"num-uint":17} and .params."extra-program-pages" == 4' >/dev/null
api "/v2/applications/$delegation" | jq -e '(.params."global-state-schema" | ."num-uint" == 3 and (."num-byte-slice" // 0) == 0) and .params."extra-program-pages" == 1' >/dev/null
second=$app; app=''
deny 'registry already bound' create_gate "$wait_s"
app=$second
deny 'bind is called by a gate' goal app call --app-id "$delegation" --from "$N" --app-arg str:bind
[[ $(registry_state gate) == "$app" ]]
echo "PASS the gate's creation binds its registry once: a wait below 15 minutes or above 1 year, a second gate on the bound registry, a direct bind and a bind from another creator's application are refused"

# A real NodeUp client (updater.sh check) reads this gate. The client's clock
# follows the dev-mode ledger clock through a date shim.
mkdir "$lab/shim"
real_date=$(command -v date)
# shellcheck disable=SC2016 # The shim's own variables expand when it runs.
printf '#!/bin/bash\nif [[ $# == 1 && $1 == +%%s ]]; then cat %q; else exec %q "$@"; fi\n' "$lab/clock" "$real_date" > "$lab/shim/date"
chmod 755 "$lab/shim/date"
genesis=$(api /versions | jq -er .genesis_hash_b64)
tick; now > "$lab/clock"
PATH=$lab/shim:$PATH "$root/updater.sh" configure --controller goal --data-dir "$ALGORAND_DATA" --state-dir "$lab/state" \
    --app-id "$app" --creator "$parent" --genesis-hash "$genesis" --mirror https://fixture.invalid > "$lab/node.json"
client() {
    tick; now > "$lab/clock"
    client_rc=0
    PATH=$lab/shim:$PATH "$root/updater.sh" check "$lab/node.json" > "$lab/client" 2>&1 || client_rc=$?
}
# Proceeds: the gate's authorization is read in full. With the approved release
# booked for this node, the run then goes on to the (unreachable) manifest mirror.
client_proceeds() {
    client
    if grep -Fq 'unrecognized' "$lab/client" || { ((client_rc != 0)) &&
        ! grep -Fq 'Stopped: all mirrors failed verification or download' "$lab/client"; }; then cat "$lab/client" >&2; return 1; fi
    for line in "$@"; do grep -Fq -- "$line" "$lab/client" || { cat "$lab/client" >&2; return 1; }; done
}
client_stops() {
    client
    if ((client_rc == 0)) || ! grep -Fq -- "$1" "$lab/client"; then cat "$lab/client" >&2; return 1; fi
}
client_proceeds
echo "PASS a NodeUp client run reads the new gate (format 5, no pending decision)"

size() { api "/v2/applications/$1" | jq -er ".params.\"$2\"" | openssl base64 -A -d | wc -c; }
gate_size=$(size "$app" approval-program); gate_clear=$(size "$app" clear-state-program)
registry_size=$(size "$delegation" approval-program); registry_clear=$(size "$delegation" clear-state-program)
echo "Gate program: $gate_size + $gate_clear bytes of $((5 * 2048)) at 4 extra pages, $((5 * 2048 - gate_size - gate_clear)) free"
echo "Registry program: $registry_size + $registry_clear bytes of $((2 * 2048)) at 1 extra page, $((2 * 2048 - registry_size - registry_clear)) free"

# Replacement programs: the pinned TEAL with a marker after the pragmas.
# Gate approval markers are logged, so a call shows which program ran.
marked() {
    local source=$1 marker=$2 effect=$3 name=$4
    awk -v m="$marker" -v e="$effect" '!done && !/^#pragma/{print "    pushbytes \"" m "\""; print "    " e; done=1}{print}' "$source" > "$lab/$name.teal"
    goal clerk compile -o "$lab/$name.bin" "$lab/$name.teal" > "$lab/compile.out" 2>&1 || { cat "$lab/compile.out" >&2; return 1; }
}
# The gate has almost no room left within 3 pages, so its replacements keep the size:
# the marker takes the first byte of the CheckedIn selector, and checkIn's first log starts with it.
gate_marked() {
    local marker=$1 name=$2 hex
    hex=$(printf '%s\0\0\0' "$marker" | od -An -v -tx1 | tr -d ' \n')
    grep -c '^    pushbytes 0xb5afbb8f // method "CheckedIn(uint64)"$' "$root/contract/approval.teal" | grep -qx 1
    sed "s|^    pushbytes 0xb5afbb8f // method \"CheckedIn(uint64)\"\$|    pushbytes 0x$hex|" "$root/contract/approval.teal" > "$lab/$name.teal"
    goal clerk compile -o "$lab/$name.bin" "$lab/$name.teal" > "$lab/compile.out" 2>&1 || { cat "$lab/compile.out" >&2; return 1; }
    [[ $(wc -c < "$lab/$name.bin") == $(wc -c < "$lab/A.bin") ]]
}
goal clerk compile -o "$lab/A.bin" "$root/contract/approval.teal" > "$lab/compile.out" 2>&1 || { cat "$lab/compile.out" >&2; exit 1; }
for name in B B2 C D E F G H; do
    marker=$name; [[ $name == B2 ]] && marker=b
    gate_marked "$marker" "$name"
done
# The clear program returns 2 instead of 1: same size, another hash.
sed 's/^    pushint 1$/    pushint 2/' "$root/contract/clear.teal" > "$lab/Cb.teal"
goal clerk compile -o "$lab/Cb.bin" "$lab/Cb.teal" > "$lab/compile.out" 2>&1 || { cat "$lab/compile.out" >&2; exit 1; }
if cmp -s "$lab/Cb.teal" "$root/contract/clear.teal"; then exit 1; fi
marked "$root/contract/delegation/approval.teal" 'NodeUp registry R' pop R
marked "$root/contract/delegation/approval.teal" 'NodeUp registry R2' pop R2
marked "$root/contract/delegation/approval.teal" 'NodeUp registry R3' pop R3
marked "$root/contract/delegation/clear.teal" 'NodeUp registry clear' pop Rc
hash_b64() { "$root/contract/program-hash.sh" "$1" | sed -n 2p; }
hash_hex() { "$root/contract/program-hash.sh" "$1" | sed -n 1p; }
hash_arg() { hash_b64 "$1" | jq -R .; }
# program-hash.sh gives the same value for the TEAL and for its assembled bytes.
[[ $(hash_b64 "$lab/B.teal") == "$(hash_b64 "$lab/B.bin")" ]]
(($(wc -c < "$lab/B.bin") > 4096))
commit=$(printf 'source commit' | openssl dgst -sha256 -binary | openssl base64 -A | jq -Rs .)
zero=$(head -c 32 /dev/zero | openssl base64 -A | jq -Rs .)
original_clear=$root/contract/clear.teal

call() {
    local sender=$1 sig=$2 id; shift 2
    method_refs "$sender" "$sig" "$@"
    goal app method --app-id "$app" --box str:install.sh --from "$sender" --method "$sig" "${refs[@]}" --fee 20000 "$@" > "$lab/out" || return 1
    id=$(grep -oE 'Transaction [A-Z2-7]{52} committed' "$lab/out" | tail -1 | awk '{print $2}')
    api "/v2/transactions/pending/$id" > "$lab/confirmed.json"
}
# A0 and A1 are a majority of every roster used here.
decide() {
    local sig=$1 s; shift
    s=$(sequence)
    call "${A[0]}" "$sig" --arg "$s" "$@"
    call "${A[1]}" "$sig" --arg "$s" "$@"
    [[ $(sequence) == $((s + 1)) ]]
}
# approve <target> <approval.teal|zero> <clear.teal|zero> <pages> <uints> <slices> <format>
# One admin's vote (a minority) changes neither the decision nor the sequence.
approve() {
    local target=$1 a=$zero c=$zero source=$commit s before
    if [[ $2 != zero ]]; then a=$(hash_arg "$2"); c=$(hash_arg "$3"); else source=$zero; fi
    local args=(--arg "$target" --arg "$a" --arg "$c" --arg "$source" --arg "$4" --arg "$5" --arg "$6" --arg "$7")
    s=$(sequence); before=$(pending_hex "$target")
    call "${A[0]}" "$up_abi" --arg "$s" "${args[@]}"
    [[ $(sequence) == "$s" && $(pending_hex "$target") == "$before" ]]
    call "${A[1]}" "$up_abi" --arg "$s" "${args[@]}"
    [[ $(sequence) == $((s + 1)) && $(pending_hex "$target") != "$before" ]]
    assert_event "$approved_event"
}
# Global.latestTimestamp: the time of the block before the confirmed one.
confirmed_ts() { api "/v2/blocks/$(($(confirmed_round) - 1))?header-only=true&format=json" | jq -er .block.ts; }
pending_hex() { global_hex "$(printf 'upg%s' "$1" | od -An -v -tx1 | tr -d ' \n')"; }
upgrade() {
    local sender=$1 a=$2 c=$3 id; shift 3
    goal app method --app-id "$app" --box str:install.sh --from "$sender" --method 'upgrade()void' --on-completion UpdateApplication \
        --approval-prog "$a" --clear-prog "$c" --fee 2000 "$@" > "$lab/out" || return 1
    id=$(grep -oE 'Transaction [A-Z2-7]{52} committed' "$lab/out" | tail -1 | awk '{print $2}')
    api "/v2/transactions/pending/$id" > "$lab/confirmed.json"
}
registry_upgrade() {
    local sender=$1 a=$2 c=$3 id; shift 3
    goal app update --app-id "$delegation" --from "$sender" --approval-prog "$a" --clear-prog "$c" --app-arg str:upgrade \
        --foreign-app "$app" --box "$app,str:install.sh" --fee 2000 "$@" > "$lab/out" 2>&1 || { cat "$lab/out"; return 1; }
    id=$(grep -oE 'Transaction [A-Z2-7]{52} committed' "$lab/out" | tail -1 | awk '{print $2}')
    api "/v2/transactions/pending/$id" > "$lab/confirmed.json"
}
program_b64() { api "/v2/applications/$1" | jq -er ".params.\"$2\""; }
same_program() { [[ $(program_b64 "$1" "$2") == "$(openssl base64 -A < "$3")" ]]; }
# Global state without the keys an upgrade changes, and every box with its value.
snapshot() {
    app_state | jq -cS '[.params."global-state"[] | select(.key != "Zm9ybWF0" and .key != "dXBnMA==")] | sort_by(.key)'
    api "/v2/applications/$app/boxes" | jq -r '.boxes[].name' | LC_ALL=C sort | while IFS= read -r name; do
        printf '%s ' "$name"; api "/v2/applications/$app/box?name=b64:$(jq -rn --arg n "$name" '$n|@uri')" | jq -er .value
    done
}

# Release, proposal and permit before any upgrade.
target=$(printf 'upgrade test release' | openssl dgst -sha256 -binary | openssl base64 -A)
targ="\"$target\""
propose_release "${A[0]}" 5.1.1 "$targ" "$targ"
s=$(sequence)
for i in 0 1; do call "${A[i]}" "$approve_abi" --arg "$s" --arg "$targ" --arg "$targ" --arg 0; done
approval=$(approval_arg "$target"); consent=$(consent_arg)
escrow=$app_address
book_members 0 "$parent"
grant_dir=$(ls -d "$lab"/grants/*)
permit_box=$(unhex "$node_key" | openssl base64 -A)
api "/v2/applications/$app/box?name=b64:$(jq -rn --arg n "$permit_box" '$n|@uri')" | jq -e '.value | length > 0' >/dev/null
echo "PASS a release, its proposal and a booked permit exist before any upgrade"

# (j) Every OnCompletion other than NoOp is refused, except upgrade() as an update.
checkin_selector=$(printf 'checkIn()void' | openssl dgst -sha512-256 -binary | head -c 4 | openssl base64 -A)
upgrade_selector=$(printf 'upgrade()void' | openssl dgst -sha512-256 -binary | head -c 4 | openssl base64 -A)
lifecycle_refusals() {
    local bare='txn OnCompletion ! assert' route='pushint 4 // UpdateApplication'
    deny "$bare" goal app delete --app-id "$app" --box str:install.sh --from "$N"
    deny "$bare" goal app optin --app-id "$app" --box str:install.sh --from "$N"
    deny "$bare" goal app closeout --app-id "$app" --box str:install.sh --from "$N"
    deny "$bare" goal app update --app-id "$app" --box str:install.sh --from "$N" --approval-prog "$lab/B.teal" --clear-prog "$lab/Cb.teal"
    deny "$bare" goal app update --app-id "$app" --box str:install.sh --from "$N" --approval-prog "$lab/B.teal" --clear-prog "$lab/Cb.teal" --app-arg "b64:$checkin_selector"
    deny "$bare" goal app method --app-id "$app" --box str:install.sh --from "${A[0]}" --method 'checkIn()void' --on-completion DeleteApplication
    deny "$bare" goal app method --app-id "$app" --box str:install.sh --from "${A[0]}" --method 'checkIn()void' --on-completion OptIn
    deny "$bare" goal app method --app-id "$app" --box str:install.sh --from "${A[0]}" --method 'checkIn()void' --on-completion CloseOut
    deny "$route" goal app method --app-id "$app" --box str:install.sh --from "$N" --method 'upgrade()void' --on-completion DeleteApplication
    deny "$route" goal app method --app-id "$app" --box str:install.sh --from "$N" --method 'upgrade()void'
    deny 'wrong argument count' goal app update --app-id "$app" --box str:install.sh --from "$N" --approval-prog "$lab/B.teal" --clear-prog "$lab/Cb.teal" \
        --app-arg "b64:$upgrade_selector" --app-arg str:x
    refuse 'not (currently )?opted in' goal app clear --app-id "$app" --box str:install.sh --from "$N"
}
lifecycle_refusals
echo "PASS before an upgrade: delete, opt-in, close-out, a bare update, an update through checkIn and upgrade() as delete or NoOp are refused"

# (a) The deciding vote stores the decision with ready = block time + the stored wait.
# B keeps format 5, so clients follow the gate through it.
approve 0 "$lab/B.teal" "$lab/Cb.teal" 0 0 0 5
ready=$(($(confirmed_ts) + wait_s))
fields=$(event_hex "$approved_event")
expected=$(word_hex "$(($(sequence) - 1))")$(word_hex 0)$(hash_hex "$lab/B.teal")$(hash_hex "$lab/Cb.teal")$(arg_hex "$commit")00000005$(word_hex "$ready")$(word_hex 0)
[[ $fields == "$expected" ]]
[[ $(pending_hex 0) == "${expected:32}" ]]
deny 'still waiting' upgrade "$N" "$lab/B.teal" "$lab/Cb.teal"
client_proceeds "gate upgrade pending: program $(hash_hex "$lab/B.teal")"
echo "PASS a NodeUp client run shows the pending gate upgrade and proceeds"
jump $((floor_s + 60))
(($(now) < ready))
deny 'still waiting' upgrade "$N" "$lab/B.teal" "$lab/Cb.teal"
at $((ready - 1))
deny 'still waiting' upgrade "$N" "$lab/B.teal" "$lab/Cb.teal"
echo "PASS (a) an approved upgrade waits the stored wait: refused at once, after the 15-minute floor and 1 s before its ready time"

# (m) The guardian pauses; it cannot cancel, and the pause does not hold the upgrade.
call "$guardian" 'pause()void'
(($(state_field Y3ljbGU= uint) % 2 == 1))
deny 'not a current admin' call "$guardian" "$cancel_abi" --arg "$(sequence)" --arg 0
[[ -n $(pending_hex 0) ]]
# The pause's block has the ready time: what follows runs with latestTimestamp == ready.
[[ $(now) == "$ready" ]]

# (b) Only the approved programs, (c) only the approved sizes.
deny 'not the approved approval program' upgrade "$N" "$lab/B2.teal" "$lab/Cb.teal"
deny 'not the approved clear program' upgrade "$N" "$lab/B.teal" "$original_clear"
deny 'not the approved approval program' upgrade "$N" "$root/contract/approval.teal" "$lab/Cb.teal"
echo "PASS (b) after the wait, an approval or clear program other than the approved one is refused"
deny 'not the approved sizes' upgrade "$N" "$lab/B.teal" "$lab/Cb.teal" --extra-pages 4 --global-ints 17 --global-byteslices 44
deny 'not the approved sizes' upgrade "$N" "$lab/B.teal" "$lab/Cb.teal" --extra-pages 4 --global-ints 18 --global-byteslices 44
echo "PASS (c) sizes other than the approved ones (here: unchanged) are refused"

# Opcode use and fee of upgrade(), simulated before it runs. The program bytes above 8,192 (363 for format 5 since B136)
# add the consensus per-byte surcharge (0.0001 x minimum fee per byte, rounded up): 1,000 is refused, 1,037 is enough.
excess=$(( $(wc -c < "$lab/B.bin") + $(wc -c < "$lab/Cb.bin") - 8192 ))
need=$(( 1000 + (excess + 9) / 10 ))
((excess == 363 && need == 1037))
simulate_upgrade() {
    goal app method --app-id "$app" --box str:install.sh --from "$N" --method 'upgrade()void' --on-completion UpdateApplication \
        --approval-prog "$lab/B.teal" --clear-prog "$lab/Cb.teal" --fee "$1" --out "$lab/simulate.txn" >/dev/null
    goal clerk simulate --allow-empty-signatures -t "$lab/simulate.txn" > "$lab/simulate.json"
}
simulate_upgrade 1000
jq -er --arg m "less than $((need / 1000)).$(printf %03d $((need % 1000)))mA" '."txn-groups"[0]."failure-message" | contains($m)' "$lab/simulate.json" >/dev/null
simulate_upgrade "$need"
read -r consumed inner < <(jq -er '."txn-groups"[0] | select(."failure-message" == null) |
    "\(."app-budget-consumed") \(."txn-results"[0]."txn-result"."inner-txns" // [] | length)"' "$lab/simulate.json")
echo "upgrade(): $consumed opcodes of 700, $inner inner transactions; fee needed $need (minimum plus the size surcharge; 1000 refused)"
((consumed < 700 && inner == 0))

# (d) Anyone executes the upgrade while paused; everything but the program and format stays.
before=$(snapshot)
address_before=$app_address
upgrade "$N" "$lab/B.teal" "$lab/Cb.teal"
[[ $(confirmed_ts) == "$ready" ]]
[[ $(event_hex "$upgraded_event") == "$(hash_hex "$lab/B.teal")$(hash_hex "$lab/Cb.teal")$(arg_hex "$commit")05" ]]
same_program "$app" approval-program "$lab/B.bin"
# program-hash.sh over the bytes algod now serves gives the hash the contract accepted.
program_b64 "$app" approval-program | openssl base64 -A -d > "$lab/onchain.bin"
[[ $(hash_hex "$lab/onchain.bin") == "$(event_hex "$upgraded_event" | cut -c1-64)" ]]
same_program "$app" clear-state-program "$lab/Cb.bin"
[[ $(goal app info --app-id "$app" | awk '/Application account:/{print $NF}') == "$address_before" ]]
[[ $(state_field Zm9ybWF0 uint) == 5 && -z $(pending_hex 0) ]]
[[ $(snapshot) == "$before" ]]
gate_teal=$lab/B.teal
echo "PASS (m) the guardian could neither cancel nor block the pending upgrade: it ran while paused"
call "${A[0]}" 'checkIn()void'
[[ $(jq -r '.logs[0]' "$lab/confirmed.json" | openssl base64 -A -d | head -c 1) == B ]]
decide 'resume(uint64)void'
consent=$(consent_arg)
book_members 0 "$parent"
[[ $(ls -d "$lab"/grants/*) == "$grant_dir" ]]
echo "PASS (d) a non-admin ran the upgrade to a different program at its exact ready time (program-hash.sh matches the contract's hash); the ID, address, global state, release, proposal and permit boxes survive, format stays 5 and a booking with the earlier grant works"
client_proceeds
if command -v pwsh >/dev/null; then
    mkdir "$lab/func"
    ln -s "$lab/bin/algod" "$lab/func/algod.exe"
    jq --arg bin "$lab/func" '.adapter="func" | .controller="windows" | .binary_dir=$bin' "$lab/node.json" > "$lab/func.json"
    pwsh -NoLogo -NoProfile -File "$root/tests/upgrade-client.ps1" "$lab/func.json" "$(cat "$lab/clock")" > "$lab/preview"
    grep -Fq "Target SHA-256  $(arg_hex "$targ")" "$lab/preview" || { cat "$lab/preview" >&2; exit 1; }
    echo 'PASS PowerShell preview reads the booked target from the upgraded gate'
else
    echo 'SKIP PowerShell preview on the upgraded gate (pwsh unavailable)'
fi
echo "PASS a NodeUp client run follows the gate after an executed upgrade to a different program with format 5"

# (e) A decision runs once.
deny 'no approved upgrade' upgrade "$N" "$lab/B.teal" "$lab/Cb.teal"
echo "PASS (e) a second execution of the same decision is refused"
lifecycle_refusals
echo "PASS (j) after an upgrade: the same lifecycle calls are still refused"

# (n) A later call in the same group as the update runs the new program.
approve 0 "$lab/C.teal" "$lab/Cb.teal" 0 0 0 6
jump $((wait_s + 10))
goal app method --app-id "$app" --box str:install.sh --from "$N" --method 'upgrade()void' --on-completion UpdateApplication \
    --approval-prog "$lab/C.teal" --clear-prog "$lab/Cb.teal" --fee 2000 --out "$lab/g-update" >/dev/null
goal app method --app-id "$app" --box str:install.sh --from "${A[0]}" --method 'checkIn()void' --fee 2000 --out "$lab/g-checkin" >/dev/null
cat "$lab/g-update" "$lab/g-checkin" > "$lab/g.txn"
goal clerk group -i "$lab/g.txn" -o "$lab/g.grp" >/dev/null
goal clerk sign -i "$lab/g.grp" -o "$lab/g.stxn" >/dev/null
goal clerk rawsend -f "$lab/g.stxn" > "$lab/g.out"
last=$(awk '/^Raw transaction ID /{id=$4}END{print id}' "$lab/g.out")
api "/v2/transactions/pending/$last" > "$lab/confirmed.json"
[[ $(jq -r '.logs[0]' "$lab/confirmed.json" | openssl base64 -A -d | head -c 1) == C ]]
same_program "$app" approval-program "$lab/C.bin"
gate_teal=$lab/C.teal
echo "PASS (n) in a group [upgrade(), checkIn()] the later checkIn already runs the NEW program (its first log is C's marker)"
client_stops 'unrecognized contract'
echo "PASS a NodeUp client run stops with 'unrecognized contract' after an upgrade to format 6"

# (f) replaceAdmins and rotateGuardian each void a pending upgrade.
approve 0 "$lab/D.teal" "$lab/Cb.teal" 0 0 0 4
decide 'replaceAdmins(uint64,address[])void' --arg "$(jq -cn --args '$ARGS.positional' "${A[0]}" "${A[1]}" "${A[3]}")"
[[ $(state_field ZXBvY2g= uint) == 1 ]]
jump $((wait_s + 10))
deny 'approved before the keys changed' upgrade "$N" "$lab/D.teal" "$lab/Cb.teal"
approve 0 "$lab/D.teal" "$lab/Cb.teal" 0 0 0 4
decide 'rotateGuardian(uint64,address)void' --arg "\"$guardian2\""
[[ $(state_field ZXBvY2g= uint) == 2 ]]
jump $((wait_s + 10))
deny 'approved before the keys changed' upgrade "$N" "$lab/D.teal" "$lab/Cb.teal"
echo "PASS (f) replaceAdmins and rotateGuardian each advance the epoch and void the pending upgrade"

# (g) cancelUpgrade removes the decision at once.
approve 0 "$lab/E.teal" "$lab/Cb.teal" 0 0 0 5
decide "$cancel_abi" --arg 0
assert_event 'UpgradeCancelled(uint64,uint64)'
[[ -z $(pending_hex 0) ]]
jump $((wait_s + 10))
deny 'no approved upgrade' upgrade "$N" "$lab/E.teal" "$lab/Cb.teal"
deny 'no pending upgrade' call "${A[0]}" "$cancel_abi" --arg "$(sequence)" --arg 0
echo "PASS (g) cancelUpgrade deletes the pending upgrade; a cancel of nothing is refused"
e_hash=$(hash_arg "$lab/E.teal"); cb_hash=$(hash_arg "$lab/Cb.teal")
for target in 0 1; do
    deny 'invalid upgrade sizes' call "${A[0]}" "$up_abi" --arg "$(sequence)" --arg "$target" --arg "$e_hash" --arg "$cb_hash" --arg "$commit" --arg 0 --arg 0 --arg 0 --arg 0
    deny 'invalid upgrade sizes' call "${A[0]}" "$up_abi" --arg "$(sequence)" --arg "$target" --arg "$e_hash" --arg "$cb_hash" --arg "$commit" --arg 0 --arg 40 --arg 25 --arg 1
done
deny 'invalid upgrade target' call "${A[0]}" "$up_abi" --arg "$(sequence)" --arg 3 --arg "$e_hash" --arg "$cb_hash" --arg "$commit" --arg 0 --arg 0 --arg 0 --arg 1
deny 'invalid upgrade target' call "${A[0]}" "$cancel_abi" --arg "$(sequence)" --arg 3
echo "PASS approveUpgrade refuses format 0, more than 64 global entries and a target above 2"

# (k) A sized upgrade: one more global uint. The sender sponsors the sizes.
approve 0 "$lab/F.teal" "$lab/Cb.teal" 4 18 44 5
ready=$(($(confirmed_ts) + wait_s))
# The last second of the 30-day window still accepts.
at $((ready + window))
deny 'not the approved sizes' upgrade "$N" "$lab/F.teal" "$lab/Cb.teal"
refuse 'below min' upgrade "$P" "$lab/F.teal" "$lab/Cb.teal" --extra-pages 4 --global-ints 18 --global-byteslices 44
min_of() { api "/v2/accounts/$1?exclude=all" | jq -er '."min-balance"'; }
n_min=$(min_of "$N"); creator_min=$(min_of "$parent")
upgrade "$N" "$lab/F.teal" "$lab/Cb.teal" --extra-pages 4 --global-ints 18 --global-byteslices 44
[[ $(confirmed_ts) == $((ready + window)) ]]
app_state | jq -e '.params."global-state-schema" == {"num-byte-slice":44,"num-uint":18} and .params."extra-program-pages" == 4' >/dev/null
[[ $(state_field Zm9ybWF0 uint) == 5 ]]
gate_teal=$lab/F.teal
echo "Sized upgrade: sender minimum balance $n_min -> $(min_of "$N"), creator $creator_min -> $(min_of "$parent")"
echo "PASS (k) a sized upgrade (18 global uints) works when the sender is funded and fails with 'below min' when not, at the last second of its window"
client_proceeds
echo "PASS a NodeUp client run follows the gate again after an upgrade back to format 5"

# (l) The registry: approved by the gate's majority, waits, runs once, keeps grants.
# Only its own gate's decision counts: another application holding a ready upg1 does not.
record=$(hash_hex "$lab/R.teal")$(hash_hex "$lab/Rc.teal")$(arg_hex "$commit")00000002$(word_hex "$(now)")$(word_hex 0)
goal app call --app-id "$foreign" --from "$N" --app-arg str:set --app-arg "b64:$(unhex "$record" | openssl base64 -A)" >/dev/null
refuse 'unavailable App|logic eval error' goal app update --app-id "$delegation" --from "$N" --approval-prog "$lab/R.teal" \
    --clear-prog "$lab/Rc.teal" --app-arg str:upgrade --foreign-app "$foreign" --fee 2000
deny 'no approved upgrade' goal app update --app-id "$delegation" --from "$N" --approval-prog "$lab/R.teal" \
    --clear-prog "$lab/Rc.teal" --app-arg str:upgrade --foreign-app "$foreign" --foreign-app "$app" --box "$app,str:install.sh" --fee 2000
[[ $(registry_state format) == 1 && $(registry_state 'done') == 0 ]]
echo "PASS a ready upg1 in another application does not upgrade the registry"
# A key change voids a pending registry decision too.
approve 1 "$lab/R.teal" "$lab/Rc.teal" 0 0 0 2
decide 'rotateGuardian(uint64,address)void' --arg "\"$guardian\""
[[ $(state_field ZXBvY2g= uint) == 3 ]]
jump $((wait_s + 10))
deny 'approved before the keys changed' registry_upgrade "$N" "$lab/R.teal" "$lab/Rc.teal"
echo "PASS a registry decision approved before a key change is refused"
approve 1 "$lab/R.teal" "$lab/Rc.teal" 0 0 0 2
registry_ready=$(($(confirmed_ts) + wait_s))
[[ $(pending_hex 1) == "$(hash_hex "$lab/R.teal")$(hash_hex "$lab/Rc.teal")$(arg_hex "$commit")00000002$(word_hex "$registry_ready")$(word_hex 3)" ]]
client_proceeds "registry upgrade pending: program $(hash_hex "$lab/R.teal")"
deny 'still waiting' registry_upgrade "$N" "$lab/R.teal" "$lab/Rc.teal"
jump $((wait_s + 10))
deny 'not the approved approval program' registry_upgrade "$N" "$lab/R2.teal" "$lab/Rc.teal"
deny 'not the approved clear program' registry_upgrade "$N" "$lab/R.teal" "$root/contract/delegation/clear.teal"
deny 'not the approved sizes' registry_upgrade "$N" "$lab/R.teal" "$lab/Rc.teal" --extra-pages 1 --global-ints 4 --global-byteslices 0
deny 'not an upgrade' goal app update --app-id "$delegation" --from "$N" --approval-prog "$lab/R.teal" --clear-prog "$lab/Rc.teal" --foreign-app "$app" --box "$app,str:install.sh"
deny 'not an upgrade' goal app update --app-id "$delegation" --from "$N" --approval-prog "$lab/R.teal" --clear-prog "$lab/Rc.teal" --foreign-app "$app" --box "$app,str:install.sh" --app-arg str:grant
for action in delete optin closeout; do deny 'OnCompleteAction.NoOp' goal app "$action" --app-id "$delegation" --from "$N"; done
goal app update --app-id "$delegation" --from "$N" --approval-prog "$lab/R.teal" --clear-prog "$lab/Rc.teal" --app-arg str:upgrade \
    --foreign-app "$app" --box "$app,str:install.sh" --fee 1000 --out "$lab/simulate.txn" >/dev/null
goal clerk simulate --allow-empty-signatures -t "$lab/simulate.txn" > "$lab/simulate.json"
jq -r '."txn-groups"[0]."failure-message" // empty' "$lab/simulate.json" >&2
echo "Registry upgrade: $(jq -er '."txn-groups"[0] | select(."failure-message" == null) | ."app-budget-consumed"' "$lab/simulate.json") opcodes of 700; fee needed 1000 (minimum)"
registry_upgrade "$N" "$lab/R.teal" "$lab/Rc.teal"
[[ $(event_hex "$upgraded_event") == "$(hash_hex "$lab/R.teal")$(hash_hex "$lab/Rc.teal")$(arg_hex "$commit")02" ]]
same_program "$delegation" approval-program "$lab/R.bin"
same_program "$delegation" clear-state-program "$lab/Rc.bin"
[[ $(registry_state format) == 2 && $(registry_state 'done') == "$registry_ready" && $(registry_state gate) == "$app" ]]
registry_teal=$lab/R.teal
deny 'upgrade already executed' registry_upgrade "$N" "$lab/R.teal" "$lab/Rc.teal"
book_members 0 "$parent"
[[ $(ls -d "$lab"/grants/*) == "$grant_dir" ]]
echo "PASS (l) a registry upgrade approved by the gate's majority runs after the wait and not before, a wrong program, wrong sizes and a replay are refused, and the grant from before still books"
client_stops 'unrecognized delegation registry program'
echo "PASS a NodeUp client run stops on a registry upgraded to format 2"

# (h) The 30-day window lapses.
approve 0 "$lab/G.teal" "$lab/Cb.teal" 0 0 0 7
ready=$(($(confirmed_ts) + wait_s))
at $((ready + window + 1))
deny 'lapsed' upgrade "$N" "$lab/G.teal" "$lab/Cb.teal"
echo "PASS (h) an upgrade not executed within 30 days of its ready time is refused, from the first second after the window"

# (i) Renounce for good; it also stops registry upgrades.
approve 0 "$lab/H.teal" "$lab/Cb.teal" 0 0 0 8
approve 1 "$lab/R3.teal" "$lab/Rc.teal" 0 0 0 3
deny 'renounce takes no program' call "${A[0]}" "$up_abi" --arg "$(sequence)" --arg 2 --arg "$(hash_arg "$lab/H.teal")" --arg "$zero" --arg "$zero" --arg 0 --arg 0 --arg 0 --arg 0
# Only the renounce decision (upg2) renounces: ready gate and registry decisions do not.
jump $((wait_s + 10))
deny 'no approved upgrade' call "$N" 'renounce()void'
# A cancelled renounce decision does not renounce either.
approve 2 zero zero 0 0 0 0
decide "$cancel_abi" --arg 2
jump $((wait_s + 10))
deny 'no approved upgrade' call "$N" 'renounce()void'
# A majority hardens the short deployment wait once. Earlier decisions for
# both applications become stale, including those already ready to execute.
delay='enableUpgradeDelay(uint64)void'
s=$(sequence)
deny 'not a current admin' call "$N" "$delay" --arg "$s"
call "${A[0]}" "$delay" --arg "$s"
[[ $(state_field d2FpdA== uint) == "$wait_s" ]]
call "${A[1]}" "$delay" --arg "$s"
assert_event 'UpgradeDelayEnabled(uint64)'
wait_s=259200
[[ $(state_field d2FpdA== uint) == "$wait_s" ]]
deny 'three-day delay already enabled' call "${A[0]}" "$delay" --arg "$(sequence)"
deny 'approved before the keys changed' upgrade "$N" "$lab/H.teal" "$lab/Cb.teal"
deny 'approved before the keys changed' registry_upgrade "$N" "$lab/R3.teal" "$lab/Rc.teal"
echo 'PASS only a majority can enable the permanent three-day wait, invalidating prior gate and registry decisions'
echo "PASS renounce() needs its own ready decision: ready gate and registry decisions and a cancelled renounce decision are refused"
approve 2 zero zero 0 0 0 0
[[ $(pending_hex 2 | cut -c201-216) == "$(word_hex $(($(confirmed_ts) + 259200)))" ]]
deny 'still waiting' call "$N" 'renounce()void'
jump $((wait_s + 10))
call "$N" 'renounce()void'
assert_event 'Renounced(uint64)'
[[ $(state_field cmVub3VuY2Vk uint) == 1 && -z $(pending_hex 0) && -z $(pending_hex 1) && -z $(pending_hex 2) ]]
deny 'upgrades were given up' upgrade "$N" "$lab/H.teal" "$lab/Cb.teal"
deny 'upgrades were given up' registry_upgrade "$N" "$lab/R3.teal" "$lab/Rc.teal"
deny 'upgrades were given up' call "${A[0]}" "$up_abi" --arg "$(sequence)" --arg 0 --arg "$(hash_arg "$lab/H.teal")" --arg "$(hash_arg "$lab/Cb.teal")" --arg "$commit" --arg 0 --arg 0 --arg 0 --arg 8
deny 'upgrades were given up' call "$N" 'renounce()void'
lifecycle_refusals
echo "PASS (i) after renounce: approveUpgrade, upgrade() and the registry upgrade are refused for good"
echo "Upgrade tests passed in $((SECONDS - started)) s"
