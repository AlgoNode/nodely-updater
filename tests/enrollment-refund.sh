# shellcheck shell=bash
# On a disposable dev-mode network, leave a second escrow unsettled until
# after algod's proof horizon. The first grant must retain its long lifetime.
work="$lab/long-refund"
mkdir "$work"
request="$work/request.json"
tip=$(api /v2/status | jq -er '."last-round"')
d=$(prepare_delegation "$work" "$request" "$owner" "$delegate" "$app" "$grant_expiry" "$scope" 0 "$genesis" "$tip" 1000)
deadline=$(jq -er .settle_by "$request")
((deadline==tip+1200 && deadline<grant_expiry))
show_delegation_qr "$request" 2> "$work/display"
grep -Fq "Last settlement round: $deadline. First refund round: $((deadline+1))." "$work/display"
goal clerk send -f "$owner" -t "$d" -a 3281300 --noteb64 '' >/dev/null
funded=$(api /v2/status | jq -er '."last-round"')
# Submit one transaction per round. --no-wait avoids a full CLI confirmation
# delay, and reading status brackets every iteration at a real ledger round.
tick=0
while :; do
    tip=$(api /v2/status | jq -er '."last-round"')
    ((tip<deadline)) || break
    tick=$((tick+1))
    goal clerk send -f "$owner" -t "$owner" -a 0 --note "advance-$tick" --no-wait >/dev/null
    until (( $(api /v2/status | jq -er '."last-round"')>tip )); do sleep 0.02; done
done
((tip==deadline && tip-funded>1000))
goal clerk send -f "$d" -t "$owner" -a 0 --close-to "$owner" --fee 1000 --firstvalid "$deadline" --lastvalid "$((deadline+12))" --out "$work/early"
goal clerk sign -i "$work/early" -o signed --program "$work/escrow.teal"
refuse 'refund with FirstValid equal to the last settlement round' 'txn FirstValid load 0 extract 72 8 btoi > assert'
escrow_before=$(balance "$d")
before=$(balance "$owner")
(
    tmp=$work; round=$tip; action=refund-delegation; terminal=false
    endpoint="http://$endpoint"; tokenfile=$ALGORAND_DATA/algod.admin.token
    source "$root/lib/ledger.sh"
    die() { echo "$*" >&2; exit 1; }
    manage_delegation "$request"
) | tee "$work/submitted"
id=$(awk '/^Raw transaction ID / {print $4}' "$work/submitted")
api "/v2/transactions/pending/$id" > "$work/confirmed"
# The sender and refund recipient may accrue consensus rewards at this height.
# The committed closing amount is the value paid specifically by the escrow.
closed=$(jq -er --arg owner "$owner" --arg d "$d" --argjson confirmed "$((deadline+1))" '
    select(."confirmed-round"==$confirmed and .txn.txn.snd==$d and .txn.txn.close==$owner and .txn.txn.fee==1000)
    | ."closing-amount"' "$work/confirmed")
after=$(balance "$owner"); remaining=$(balance "$d")
printf 'Owner balance %s -> %s, escrow %s -> %s, committed close %s\n' "$before" "$after" "$escrow_before" "$remaining" "$closed"
(( remaining==0 && closed>=3281300-1000 && closed>=escrow_before-1000 && after-before>=closed ))

[[ $(api /v2/status | jq -er '."last-round"') == "$((deadline+1))" ]]
[[ $(grant_record) == "$active_record" ]]
[[ $(printf '%s' "$active_record" | openssl base64 -A -d | od -An -v -tx1 -j96 -N8 | tr -d ' \n') == "$(word_hex "$grant_expiry")" ]]
echo "PASS grant valid through $grant_expiry, second payment at $funded missed proof horizon, entire unsettled balance less one fee refunded in round $((deadline+1))"
