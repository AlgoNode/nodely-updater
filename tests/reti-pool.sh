# shellcheck shell=bash
# Sourced only inside tests/bookings.sh's disposable devmode network.
assign "$tiny" "$registry"
# The genesis checks already covered exactly 1% and 10%. Fees and deposits
# take effect in the agreement balances during this long lookback. Transfer
# 1,000 ALGO between those accounts to keep both inside the weighted band
# for the later cancellation and threshold-change checks.
goal clerk send -f "$ten" -t "$one" -a 1000000000 >/dev/null
goal clerk send -f "$rest" -t "$pool" -a 200000000000000 >/dev/null
goal account addpartkey -a "$pool" --roundFirstValid 1 --roundLastValid 3000 >/dev/null
inventory() { curl -q --noproxy '*' -fsS -H "X-Algo-API-Token: $(cat "$ALGORAND_DATA/algod.admin.token")" "http://$endpoint/v2/participation"; }
k=$(inventory | jq -ce --arg p "$pool" '.[]|select(.address==$p)|.key')
args=()
for f in vote-participation-key selection-participation-key state-proof-key; do args+=(--app-arg "b64:$(jq -er --arg f "$f" '.[$f]' <<< "$k")"); done
for f in vote-first-valid vote-last-valid vote-key-dilution; do args+=(--app-arg "int:$(jq -er --arg f "$f" '.[$f]' <<< "$k")"); done
goal app call --from "$tiny" --app-id "$registry" --app-arg str:online "${args[@]}" --fee 3000 >/dev/null
last=$(api /v2/status | jq -r '."last-round"')
lookback=$((last+322)); i=0
while ((last<lookback)); do
    ((++i))
    goal clerk send -f "$tiny" -t "$tiny" -a 0 --note "advance-$i" --no-wait >/dev/null
    last=$(api /v2/status | jq -r '."last-round"')
done
# The fixture's only local participation key now belongs to the pool account.
while IFS= read -r part; do goal account deletepartkey --partkeyid "$part" >/dev/null; done < <(inventory | jq -r --arg p "$pool" '.[]|select(.address!=$p)|.id')
nodehash=$(openssl dgst -sha256 -binary "$(command -v algod)" | openssl base64 -A)
targ="\"$nodehash\""
propose_release "$tiny" 5.1.1 "$targ" "$targ"
for addr in "$tiny" "$medium"; do call "$addr" "$approve_abi" --arg 3 --arg "$targ" --arg "$targ" --arg 0; done
approval=$(approval_arg "$nodehash")
reti_grant=$(private_grant "$tiny" "$delegate" "$reti_scope")
reti "$delegate" 1
raw=$(api "/v2/applications/$app/box?name=b64:$(printf '%s' "$rkey" | jq -sRr @uri)" | jq -er .value)
read -r rstart rend rweight < <(python3 -c 'import struct,sys,base64;print(*struct.unpack(">QQQ",base64.b64decode(sys.argv[1])[145:169]))' "$raw")
((rweight>=21000 && rweight<=21002 && rend==rstart+300))
genesis=$(api /versions | jq -er .genesis_hash_b64)
"$root/updater.sh" configure --controller goal --data-dir "$ALGORAND_DATA" --state-dir "$lab/reti-updater" \
   --creator "$tiny" --app-id "$app" --genesis-hash "$genesis" --reti-validator 1 --reti-node 1 --mirror https://fixture.invalid > "$lab/reti.json"
"$root/updater.sh" check "$lab/reti.json" | grep -F 'Approved daemon already installed'
assign "$two" "$registry"
"$root/updater.sh" check "$lab/reti.json" | grep -F 'No currently authorized release'
# Restore the release selected by the native rollover cases.
targ=$first_target; approval=$first_approval
echo "PASS $HOSTNAME: registered 2% pool, protocol lookback, owner-booked window, actual local participation and owner-transfer refusal"
