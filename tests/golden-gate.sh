#!/bin/bash
# The gate on a pre-minted app ID (B136) on a private ledger, with the minter of contract/minter (B133) as creator:
#   - a registry created with the placeholder's app ID binds only that application; another app is refused;
#   - nobody but the placeholder key can update the placeholder, and setup runs only right after that update in the
#     same group, from the same sender: alone, after another transaction or from another sender it is refused;
#   - a refused group (wrong sizes, a registry bound by creator, a transaction in between) leaves the placeholder;
#   - an update sent alone leaves an uninitialized gate that nobody can set up (the documented procedure prevents it);
#   - the adoption group sets the gate up as create would (format 5, registry bound, the update's sender pays
#     the sizes); setup twice, also after an approved upgrade() in the same group, is refused;
#   - the key's signed update taken out of the group is refused; a NodeUp client reads the adopted gate (creator: the
#     minter account) and its registry;
#   - the documented goal commands (docs/GOVERNANCE.md, Deploy the gate on a pre-minted app ID) build the group.
# Needs Algorand 5.1.1 goal, algod and kmd on PATH and the minter's Python packages (contract/minter/requirements.txt).
set -Eeuo pipefail
trap 'echo "Golden gate test failed at line $LINENO" >&2' ERR
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
gate_teal=$root/contract/approval.teal
registry_teal=$root/contract/delegation/approval.teal
lab=$(mktemp -d)
net=$lab/network
export ALGORAND_DATA=$net/Node
cleanup() {
    if [[ -d $ALGORAND_DATA ]]; then goal network stop -r "$net" >/dev/null 2>&1 || :; fi
    rm -rf -- "$lab"
}
trap cleanup EXIT; [[ -n ${KEEP_LAB:-} ]] && trap - EXIT
cat > "$lab/template.json" <<'JSON'
{"Genesis":{"LastPartKeyRound":1000,"Wallets":[{"Name":"Owner","Stake":40,"Online":true},{"Name":"Admin","Stake":30,"Online":true},
 {"Name":"Rest","Stake":30,"Online":true}]},
 "Nodes":[{"Name":"Node","Wallets":[{"Name":"Owner"},{"Name":"Admin"},{"Name":"Rest"}]}]}
JSON
goal network create --devMode -r "$net" -n golden -t "$lab/template.json" >/dev/null
algocfg set -d "$ALGORAND_DATA" -p EndpointAddress -v '127.0.0.1:0'
goal network start -r "$net" >/dev/null
endpoint=$(cat "$ALGORAND_DATA/algod.net")
[[ $endpoint =~ ^127\.0\.0\.1:[0-9]+$ ]]
ALGOD_TOKEN=$(cat "$ALGORAND_DATA/algod.token")
export ALGOD_URL=http://$endpoint ALGOD_TOKEN
api() { curl -q --noproxy '*' -fsS -H "X-Algo-API-Token: $ALGOD_TOKEN" "$ALGOD_URL$1"; }
wallet() { jq -er --arg w "$1" '.alloc[] | select(.comment==$w) | .addr' "$ALGORAND_DATA/genesis.json"; }
ownr=$(wallet Owner); admin=$(wallet Admin); rest=$(wallet Rest)
two=$(goal account new | awk '{print $NF}'); anyone=$(goal account new | awk '{print $NF}'); key=$(goal account new | awk '{print $NF}')
for account in "$two" "$anyone" "$key"; do goal clerk send -f "$ownr" -t "$account" -a 100000000 >/dev/null; done
roster=$(jq -cn --args '$ARGS.positional' "$admin" "$rest" "$two")
source "$root/tests/governance.sh"
source "$root/tests/private-grants.sh"
app=''
app_state() { api "/v2/applications/$app"; }
min_balance() { api "/v2/accounts/$1?exclude=all" | jq -er '."min-balance"'; }
timestamp() { api "/v2/blocks/$(last_round)?header-only=true&format=json" | jq -er .block.ts; }
set_offset() {
    curl -q --noproxy '*' -fsS -X POST -H "X-Algo-API-Token: $(cat "$ALGORAND_DATA/algod.admin.token")" "$ALGOD_URL/v2/devmode/blocks/offset/$1" >/dev/null
}
advance_to() { set_offset "$(($1 - $(timestamp)))"; goal clerk send -f "$ownr" -t "$ownr" -a 0 >/dev/null; set_offset 1; }
app_address() { goal app info --app-id "$1" | awk '/Application account:/{print $NF}'; }
program_sha() { api "/v2/applications/$1" | jq -er '.params."approval-program"' | openssl base64 -A -d | openssl dgst -sha256 -r | cut -c1-64; }
registry_gate() { api "/v2/applications/$1" | jq -er '[.params."global-state"[] | select(.key=="Z2F0ZQ==")][0].value.uint // 0'; }
# deny REASON COMMAND...: the command is refused by the gate's (or the registry's) assertion REASON.
deny() {
    local reason=$1; shift
    if "$@" > "$lab/deny" 2>&1; then echo "Unexpected acceptance: $*" >&2; return 1; fi
    python3 "$root/tests/avm-refusal.py" "$lab/deny" "$reason" "$app=$gate_teal" "$delegation=$registry_teal" "$plain=$registry_teal"
}
# refused COMMAND...: the command fails (a placeholder or the ledger refuses it; no assertion text to map).
refused() {
    if "$@" > "$lab/deny" 2>&1; then echo "Unexpected acceptance: $*" >&2; return 1; fi
    grep -qE 'rejected by logic|logic eval error|overspend|transaction rejected|incomplete group' "$lab/deny" || { cat "$lab/deny" >&2; return 1; }
}

# The minter (B133) and its placeholders. The key is the only account that may update a placeholder.
dir=$root/contract/minter
goal clerk compile -o "$lab/minter.bin" "$dir/minter.teal" >/dev/null
goal clerk compile -o "$lab/clear.bin" "$dir/clear.teal" >/dev/null
MINTER_MNEMONIC=$(goal account export -a "$ownr" | sed -n 's/.*"\(.*\)".*/\1/p'); export MINTER_MNEMONIC
mint=(python3 "$dir/mint.py")
minter_app=$("${mint[@]}" deploy --approval "$lab/minter.bin" --clear "$lab/clear.bin" | awk '{print $2}')
minter=$(app_address "$minter_app")
"${mint[@]}" fund --app "$minter_app" --amount 10000000 >/dev/null
counter() { api "/v2/blocks/$(last_round)?header-only=true&format=json" | jq -er '.block.tc'; }
placeholder() {
    local target; target=$(( $(counter) + 10 ))
    sed -e "s/@TARGET@/$target/g" -e "s/@KEY@/$key/g" "$dir/placeholder.teal.in" > "$lab/p$target.teal"
    goal clerk compile -o "$lab/p$target.bin" "$lab/p$target.teal" >/dev/null
    "${mint[@]}" once --app "$minter_app" --target "$target" --approval "$lab/p$target.bin" --clear "$lab/clear.bin" >/dev/null
    [[ $(api "/v2/applications/$target" | jq -er .params.creator) == "$minter" ]]
    printf '%s\n' "$target"
}
golden=$(placeholder)
placeholder_sha=$(program_sha "$golden")
echo "PASS the minter put a placeholder on $golden"

# The adoption group, as documented: the key's update with the gate's sizes, then setup from the key.
setup_sig='setup(address[],address,uint64,uint64,uint64)void'
sizes=(--extra-pages 4 --global-ints 17 --global-byteslices 44)
update_tx() { # update_tx APP SENDER OUT [extra goal args]
    local id=$1 from=$2 file=$3; shift 3
    goal app update --app-id "$id" --from "$from" --approval-prog "$gate_teal" --clear-prog "$root/contract/clear.teal" \
        --box str:install.sh --fee 2000 -o "$file" "$@" >/dev/null
}
setup_tx() { # setup_tx APP SENDER REGISTRY OUT [admins]
    goal app method --app-id "$1" --from "$2" --method "$setup_sig" --arg "${5:-$roster}" --arg "\"$admin\"" --arg 0 \
        --arg "$3" --arg 900 --foreign-app "$3" --box str:install.sh --fee 20000 -o "$4" >/dev/null
}
send_group() { # send_group FILE...: group, sign and send as one atomic group
    cat "$@" > "$lab/group.tx"; rm -f "$lab/group.stx.rej"
    goal clerk group -i "$lab/group.tx" -o "$lab/group.gtx" >/dev/null
    goal clerk sign -i "$lab/group.gtx" -o "$lab/group.stx" >/dev/null
    goal clerk rawsend -f "$lab/group.stx"
}
intact() { [[ $(program_sha "$golden") == "$placeholder_sha" ]] && [[ $(api "/v2/applications/$golden" | jq -r '.params."global-state" // [] | length') == 0 ]]; }

# Registries: one named for the golden ID at creation (any creator), one of the old kind (no argument).
named_registry() {
    local id
    id=$(goal app create --creator "$1" --approval-prog "$registry_teal" --clear-prog "$root/contract/delegation/clear.teal" \
        --global-ints 3 --global-byteslices 0 --local-ints 0 --local-byteslices 0 --extra-pages 1 --app-arg "int:$2" |
        awk '/Created app with app index/{print $NF}')
    [[ $id =~ ^[1-9][0-9]*$ ]]
    goal clerk send -f "$1" -t "$(app_address "$id")" -a 100000 >/dev/null
    printf '%s\n' "$id"
}
delegation=$(named_registry "$ownr" "$golden")
plain=$(private_registry "$ownr")
[[ $(registry_gate "$delegation") == "$golden" && $(registry_gate "$plain") == 0 ]]
refused goal app create --creator "$ownr" --approval-prog "$registry_teal" --clear-prog "$root/contract/delegation/clear.teal" \
    --global-ints 3 --global-byteslices 0 --local-ints 0 --local-byteslices 0 --extra-pages 1 --app-arg "int:$golden" --app-arg int:1
echo "PASS a registry created with the golden ID names it; two arguments are refused"

# Bind by another application: a foreign app (another creator) and a gate created by the registry's creator.
cat > "$lab/binder.teal" <<'TEAL'
#pragma version 13
txn ApplicationID
bz done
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
done:
pushint 1
TEAL
printf '#pragma version 13\npushint 1\n' > "$lab/accept.teal"
binder=$(goal app create --creator "$anyone" --approval-prog "$lab/binder.teal" --clear-prog "$lab/accept.teal" \
    --global-ints 0 --global-byteslices 0 --local-ints 0 --local-byteslices 0 | awk '/Created app with app index/{print $NF}')
deny 'registry already bound' goal app call --app-id "$binder" --from "$anyone" --foreign-app "$delegation" --fee 2000
own_binder=$(goal app create --creator "$ownr" --approval-prog "$lab/binder.teal" --clear-prog "$lab/accept.teal" \
    --global-ints 0 --global-byteslices 0 --local-ints 0 --local-byteslices 0 | awk '/Created app with app index/{print $NF}')
deny 'registry already bound' goal app call --app-id "$own_binder" --from "$ownr" --foreign-app "$delegation" --fee 2000
deny 'registry already bound' goal app method --create --from "$ownr" --method 'create(address[],address,uint64,uint64,uint64)void' \
    --arg "$roster" --arg "\"$admin\"" --arg 0 --arg "$delegation" --arg 900 --foreign-app "$delegation" \
    --approval-prog "$gate_teal" --clear-prog "$root/contract/clear.teal" "${sizes[@]}" --local-ints 0 --local-byteslices 0 \
    --fee 20000 --box str:install.sh
[[ $(registry_gate "$delegation") == "$golden" ]]
echo "PASS the named registry refuses bind from any other application"

# Nobody else updates the placeholder, and setup is refused before the update (the placeholder runs).
update_tx "$golden" "$anyone" "$lab/u-anyone.tx" "${sizes[@]}"
setup_tx "$golden" "$anyone" "$delegation" "$lab/s-anyone.tx"
refused send_group "$lab/u-anyone.tx" "$lab/s-anyone.tx"
refused goal app method --app-id "$golden" --from "$anyone" --method "$setup_sig" --arg "$roster" --arg "\"$admin\"" --arg 0 \
    --arg "$delegation" --arg 900 --foreign-app "$delegation" --box str:install.sh --fee 20000
intact
echo "PASS only the key updates the placeholder; setup before the update is refused"

# Refused groups leave the placeholder as it was. app is the gate program's ID for refusal mapping.
app=$golden
update_tx "$golden" "$key" "$lab/u.tx" "${sizes[@]}"
setup_tx "$golden" "$anyone" "$delegation" "$lab/s-anyone.tx"
deny 'setup must follow the update' send_group "$lab/u.tx" "$lab/s-anyone.tx"
intact
goal clerk send -f "$key" -t "$key" -a 0 -o "$lab/between.tx" >/dev/null
setup_tx "$golden" "$key" "$delegation" "$lab/s.tx"
refused send_group "$lab/u.tx" "$lab/between.tx" "$lab/s.tx"
intact
update_tx "$golden" "$key" "$lab/u-wide.tx" --extra-pages 4 --global-ints 18 --global-byteslices 44
deny 'invalid schema' send_group "$lab/u-wide.tx" "$lab/s.tx"
intact
update_tx "$golden" "$key" "$lab/u-pages.tx" --extra-pages 5 --global-ints 17 --global-byteslices 44
deny 'invalid schema' send_group "$lab/u-pages.tx" "$lab/s.tx"
intact
setup_tx "$golden" "$key" "$plain" "$lab/s-plain.tx"
deny 'bind is called by a gate of the same creator' send_group "$lab/u.tx" "$lab/s-plain.tx"
intact
setup_tx "$golden" "$key" "$delegation" "$lab/s-two.tx" "$(jq -cn --args '$ARGS.positional' "$admin" "$rest")"
deny 'expected 3 to 11 odd seats' send_group "$lab/u.tx" "$lab/s-two.tx"
intact
echo "PASS refused groups (another sender, a transaction in between, wrong sizes, a creator-bound registry, bad roster) keep the placeholder"

# An update sent alone (another placeholder): the gate stays uninitialized and nobody can set it up.
lone=$(placeholder)
lone_registry=$(named_registry "$ownr" "$lone")
update_tx "$lone" "$key" "$lab/u-lone.tx" "${sizes[@]}"
goal clerk sign -i "$lab/u-lone.tx" -o "$lab/u-lone.stx" >/dev/null
goal clerk rawsend -f "$lab/u-lone.stx" >/dev/null
app=$lone
for sender in "$key" "$anyone"; do
    deny 'setup must follow the update' goal app method --app-id "$lone" --from "$sender" --method "$setup_sig" --arg "$roster" \
        --arg "\"$admin\"" --arg 0 --arg "$lone_registry" --arg 900 --foreign-app "$lone_registry" --box str:install.sh --fee 20000
done
# Another application's update right before setup does not count.
other=$(goal app create --creator "$anyone" --approval-prog "$lab/accept.teal" --clear-prog "$lab/accept.teal" \
    --global-ints 0 --global-byteslices 0 --local-ints 0 --local-byteslices 0 | awk '/Created app with app index/{print $NF}')
goal app update --app-id "$other" --from "$anyone" --approval-prog "$lab/accept.teal" --clear-prog "$lab/accept.teal" -o "$lab/u-other.tx" >/dev/null
setup_tx "$lone" "$anyone" "$lone_registry" "$lab/s-lone.tx"
deny 'setup must follow the update' send_group "$lab/u-other.tx" "$lab/s-lone.tx"
# Nor does a NoOp call of the gate itself (resources() accepts anyone).
goal app method --app-id "$lone" --from "$anyone" --method 'resources()void' --box str:install.sh --fee 1000 -o "$lab/noop.tx" >/dev/null
deny 'setup must follow the update' send_group "$lab/noop.tx" "$lab/s-lone.tx"
# Neither the bare update nor upgrade() of the uninitialized gate is accepted.
refused goal app update --app-id "$lone" --from "$key" --approval-prog "$gate_teal" --clear-prog "$root/contract/clear.teal" --box str:install.sh --fee 2000
refused goal app method --app-id "$lone" --from "$anyone" --method 'upgrade()void' --on-completion UpdateApplication \
    --approval-prog "$gate_teal" --clear-prog "$root/contract/clear.teal" --box str:install.sh --fee 2000
[[ $(api "/v2/applications/$lone" | jq -r '.params."global-state" // [] | length') == 0 && $(registry_gate "$lone_registry") == "$lone" ]]
echo "PASS an update sent alone leaves a gate nobody can set up: the update and setup must be one group"

# Whoever sees the signed group cannot send the key's update alone: a grouped transaction needs its whole group.
app=$golden
cat "$lab/u.tx" "$lab/s.tx" > "$lab/watched.tx"
goal clerk group -i "$lab/watched.tx" -o "$lab/watched.gtx" >/dev/null
goal clerk sign -i "$lab/watched.gtx" -o "$lab/watched.stx" >/dev/null
goal clerk split -i "$lab/watched.stx" -o "$lab/part.stx" >/dev/null
refused goal clerk rawsend -f "$lab/part-0.stx"
intact
echo "PASS the key's signed update taken out of its group is refused; the placeholder stays"

# The adoption. The update's sender pays the new sizes; the creator (the minter account) pays nothing more.
key_min=$(min_balance "$key"); minter_min=$(min_balance "$minter")
send_group "$lab/u.tx" "$lab/s.tx" >/dev/null
[[ $(api "/v2/applications/$golden" | jq -er .params.creator) == "$minter" ]]
[[ $(program_sha "$golden") == "$(jq -er '."approval-program"' "$root/lib/contract-pins.json")" ]]
app_state | jq -e '.params."extra-program-pages" == 4 and .params."global-state-schema" == {"num-byte-slice":44,"num-uint":17}' >/dev/null
[[ $(state_field Zm9ybWF0 uint) == 5 && $(state_field ZGVsZWdhdGlvbg== uint) == "$delegation" ]]
[[ $(state_field d2FpdA== uint) == 900 && $(state_field c2VhdHM= uint) == 3 && $(sequence) == 1 ]]
[[ $(registry_gate "$delegation") == "$golden" ]]
(( $(min_balance "$key") == key_min + 4 * 100000 + 17 * 28500 + 44 * 50000 ))
(( $(min_balance "$minter") == minter_min ))
echo "PASS the adoption group sets up the gate on $golden (format 5, registry bound, the key paid $((4 * 100000 + 17 * 28500 + 44 * 50000)) microAlgo)"

# Setup twice is refused: alone, and right after an approved upgrade() in the same group.
deny 'gate already set up' goal app method --app-id "$golden" --from "$key" --method "$setup_sig" --arg "$roster" \
    --arg "\"$admin\"" --arg 0 --arg "$delegation" --arg 900 --foreign-app "$delegation" --box str:install.sh --fee 20000
goal clerk send -f "$ownr" -t "$(app_address "$golden")" -a 10000000 >/dev/null
# A NodeUp client reads the adopted gate with the minter account as the published creator, and refuses another creator.
genesis=$(api /versions | jq -er .genesis_hash_b64)
client() {
    client_rc=0
    "$root/updater.sh" configure --controller goal --data-dir "$ALGORAND_DATA" --state-dir "$lab/state" --app-id "$golden" \
        --creator "$1" --genesis-hash "$genesis" --mirror https://fixture.invalid > "$lab/node.json" 2> "$lab/client" || { client_rc=$?; return 0; }
    "$root/updater.sh" check "$lab/node.json" > "$lab/client" 2>&1 || client_rc=$?
}
client "$minter"
if grep -Eq 'unrecognized|unexpected|bound to another gate' "$lab/client" || { ((client_rc != 0)) &&
    ! grep -Fq 'Stopped: all mirrors failed verification or download' "$lab/client"; }; then cat "$lab/client" >&2; false; fi
client "$ownr"
if ((client_rc == 0)) || ! grep -Fq 'unexpected application' "$lab/client"; then cat "$lab/client" >&2; false; fi
echo "PASS a NodeUp client reads the adopted gate and its registry with the minter account as creator; another creator is refused"
up() {
    goal app method --app-id "$golden" --from "$1" --method 'approveUpgrade(uint64,uint64,byte[32],byte[32],byte[32],uint8,uint8,uint8,uint8)void' \
        --arg "$seq" --arg 0 --arg "$("$root/contract/program-hash.sh" "$gate_teal" | sed -n 2p | jq -R .)" \
        --arg "$("$root/contract/program-hash.sh" "$root/contract/clear.teal" | sed -n 2p | jq -R .)" \
        --arg "$(printf 'source commit' | openssl dgst -sha256 -binary | openssl base64 -A | jq -Rs .)" --arg 0 --arg 0 --arg 0 --arg 5 \
        --box str:install.sh --fee 4000 >/dev/null
}
seq=$(sequence); up "$admin"; up "$rest"
advance_to $(($(timestamp) + 901))
goal app method --app-id "$golden" --from "$anyone" --method 'upgrade()void' --on-completion UpdateApplication \
    --approval-prog "$gate_teal" --clear-prog "$root/contract/clear.teal" --box str:install.sh --fee 2000 -o "$lab/upgrade.tx" >/dev/null
setup_tx "$golden" "$anyone" "$delegation" "$lab/s-again.tx" "$(jq -cn --args '$ARGS.positional' "$anyone" "$key" "$ownr")"
deny 'gate already set up' send_group "$lab/upgrade.tx" "$lab/s-again.tx"
[[ $(state_field c2VhdHM= uint) == 3 && $(state_field ZGVsZWdhdGlvbg== uint) == "$delegation" ]]
# The approved upgrade itself still runs, alone: governance works on the adopted gate.
goal clerk sign -i "$lab/upgrade.tx" -o "$lab/upgrade.stx" >/dev/null
goal clerk rawsend -f "$lab/upgrade.stx" >/dev/null
[[ $(state_field Zm9ybWF0 uint) == 5 ]]
echo "PASS setup twice is refused, also after an approved upgrade() in the same group; the adopted gate's governance runs"

# The documented commands: docs/GOVERNANCE.md "Deploy the gate on a pre-minted app ID" on a third placeholder.
docs=$(placeholder)
python3 - "$root/docs/GOVERNANCE.md" > "$lab/doc.sh" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
section = text.split("## Deploy the gate on a pre-minted app ID", 1)[1].split("\n## ", 1)[0]
blocks = re.findall(r"```sh\n(.*?)```", section, re.S)
print("\n".join(b for b in blocks if "# docs-test" in b))
PY
grep -q 'goal clerk rawsend' "$lab/doc.sh"
(
    set -Eeuo pipefail
    cd "$root"
    work=$lab/doc; mkdir "$work"; cd "$work"
    ln -s "$root/contract" contract; ln -s "$root/lib" lib
    # shellcheck disable=SC2034 # Read by the sourced documentation commands.
    APP_ID=$docs KEY=$key FUNDER=$ownr ADMINS=$roster GUARDIAN=$admin RETI_REGISTRY=0 WAIT=900
    # shellcheck source=/dev/null
    source "$lab/doc.sh"
    [[ $(registry_gate "$DELEGATION_REGISTRY") == "$docs" ]]
) > "$lab/doc.log" 2>&1 || { cat "$lab/doc.log" >&2; false; }
app=$docs
[[ $(state_field Zm9ybWF0 uint) == 5 && $(program_sha "$docs") == "$(jq -er '."approval-program"' "$root/lib/contract-pins.json")" ]]
echo "PASS the documented commands adopt the gate on $docs"
echo "PASS golden gate on a private ledger"
