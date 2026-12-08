# shellcheck shell=bash
# The validator and the consensus peer have separate data directories. After
# shutdown only the saved request and an independent test wallet are available.
source "$root/lib/delegation.sh"
grant=$(source "$root/tests/private-grants.sh"; delegation=$app; private_grant "$owner" "$delegate" "$scope")
granthex=$(delegation_key "$grant")
grant_delegate=$delegate
mkdir "$lab/recovery"
cp "$lab/grants/0-$owner-$scope-$delegate/intent.json" "$lab/recovery/grant.json"
book; goal clerk rawsend -f signed >/dev/null
# Sign another booking now. Submit it after revocation from the other node.
book; cp signed "$lab/recovery/delegate-booking"
goal kmd stop -d "$ALGORAND_DATA" >/dev/null
cp -R "$ALGORAND_DATA/kmd-v0.5" "$lab/wallet"
goal node stop -d "$ALGORAND_DATA" >/dev/null
mv "$ALGORAND_DATA" "$lab/unavailable"
export ALGORAND_DATA=$net/Peer
endpoint=$(cat "$ALGORAND_DATA/algod.net")
genesis=$(private_api /versions | jq -er .genesis_hash_b64)
printf 'X-Algo-API-Token: %s\n' "$(cat "$ALGORAND_DATA/algod.admin.token")" |
    curl -q --noproxy '*' -fsS --header @- "http://$endpoint/v2/participation" | jq -e --arg owner "$owner" 'all(.[]; .address!=$owner)' >/dev/null
(
    # This wallet represents Pera in the two-host procedure. Fund only the new
    # revocation request on the disposable ledger.
    request="$lab/recovery/revoke-$granthex.json"
    for ((attempt=0;attempt<120;attempt++)); do
        [[ ! -s $request ]] || break
        sleep 1
    done
    jq -e --arg owner "$owner" --arg g "$genesis" --arg grant "$granthex" \
        '.genesis==$g and .owner==$owner and .delegate==$owner and .kind==1 and .scope==$grant and .amount==131700' "$request" >/dev/null
    goal -k "$lab/wallet" clerk send -f "$owner" -t "$(jq -er .escrow "$request")" -a 131700 --noteb64 ''
) > "$lab/wallet.log" 2>&1 &
wallet=$!
# script(1) supplies the same terminal the owner uses at the alternate host.
printf 'yes\n' | timeout 150 script -qec "'$root/updater.sh' revoke-delegation --data-dir '$ALGORAND_DATA' '$lab/recovery/grant.json'" /dev/null > "$lab/console" ||
    { cat "$lab/console" >&2; exit 1; }
wait "$wallet"
grep -Fq "Revoked grant $grant." "$lab/console"
if goal clerk rawsend -f "$lab/recovery/delegate-booking" > "$lab/refusal" 2>&1; then exit 1; fi
grep -Eq 'logic eval error' "$lab/refusal" || { cat "$lab/refusal" >&2; exit 1; }
raw=$(private_api "/v2/applications/$app/box?name=b64:$(unhex "$granthex" | openssl base64 -A | jq -sRr @uri)" | jq -er .value)
[[ $(printf '%s' "$raw" | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n') == *00 ]]
goal -k "$lab/wallet" kmd stop >/dev/null
echo 'PASS alternate synchronized node revoked the grant with the validator shut down and refused the delegate booking'
