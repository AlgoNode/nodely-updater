# shellcheck shell=bash
# Other and Idle move online supply while the selected validator keeps its balance.
block_time() {
    local current
    current=$(api /v2/status | jq -er '."last-round"')
    api "/v2/blocks/$current?header-only=true&format=json" | jq -er .block.ts
}
set_offset() {
    printf 'X-Algo-API-Token: %s\n' "$(cat "$ALGORAND_DATA/algod.admin.token")" |
        curl -q --noproxy '*' -fsS -X POST -H @- "http://$endpoint/v2/devmode/blocks/offset/$1" >/dev/null
}
booking_hour=$((($(block_time)/3600+2)*3600))
book; goal clerk rawsend -f signed >/dev/null
snapshot drift-booked
read -r window_start window_end < <(cut -f5,6 "$lab/read-drift-booked/gates")
weight=$(api "/v2/applications/$gate/box?name=b64:$(unhex "$nodekey" | openssl base64 -A | jq -sRr @uri)" |
    python3 -c 'import json,sys,base64; print(int.from_bytes(base64.b64decode(json.load(sys.stdin)["value"])[161:169],"big"))')
selected=$(balance "$owner")
boundary=$(python3 -c 'import sys; n,w=map(int,sys.argv[1:]); print((n*1000000+w-1)//w)' "$selected" "$weight")
supply() { api /v2/ledger/supply | jq -er --arg field "$1" '.[$field]'; }
move=$(($(supply online-money)-boundary-1000))
((move>0))
goal clerk send -f "$other" -t "$idle" -a "$move" --fee 1000 >/dev/null
[[ $(supply online-money) == "$boundary" ]]
# The next two transfers reduce the online amount by exactly one microAlgo.
goal clerk send -f "$other" -t "$idle" -a 1 --fee 1000 >/dev/null
goal clerk send -f "$idle" -t "$other" -a 1000 --fee 1000 >/dev/null
[[ $(supply online-money) == "$((boundary-1))" ]]
# Supply follows the consensus agreement lookback. Only Idle pays to advance.
at=false; over=false
for ((tick=0;tick<650;tick++)); do
    observed=$(supply online-stake)
    phase=''
    if [[ $observed == "$boundary" && $at == false ]]; then phase=drift-at; at=true
    elif [[ $observed == "$((boundary-1))" && $over == false ]]; then phase=drift-over; over=true; fi
    if [[ -n $phase ]]; then
        [[ $(balance "$owner") == "$selected" ]]
        snapshot "$phase" 2>"$lab/$phase.reason"
        ts=$(jq -er .timestamp "$lab/captures/$phase/config.json")
        ((ts>=window_start && ts<window_end))
        if [[ $phase == drift-at ]]; then booking_open "$ts" "$ts" "$lab/read-$phase/gates"
        elif booking_open "$ts" "$ts" "$lab/read-$phase/gates"; then exit 1; fi
        if [[ $phase == drift-over ]]; then grep -Fq 'Booking skipped: current stake exceeds' "$lab/$phase.reason"; fi
    fi
    if [[ $at == true && $over == true ]]; then break; fi
    tip=$(api /v2/status | jq -er '."last-round"')
    if ((tick==290)); then set_offset "$((window_start-$(block_time)))"; fi
    goal clerk send -f "$idle" -t "$idle" -a 0 --note "balance-lookback-$tick" --no-wait >/dev/null
    until (( $(api /v2/status | jq -er '."last-round"')>tip )); do sleep 0.02; done
    if ((tick==290)); then set_offset 1; fi
done
[[ $at == true && $over == true ]]
pwsh -NoLogo -NoProfile -File "$root/tests/delegated-reader.ps1" "$lab/captures" -StakeDrift 2>"$lab/ps-drift.reason"
grep -Fq 'Booking skipped: current stake exceeds' "$lab/ps-drift.reason"
echo "PASS both clients accept at online supply $boundary and refuse at $((boundary-1)), validator balance fixed at $selected and charge $weight millionths"
