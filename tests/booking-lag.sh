# shellcheck shell=bash
# Used by delegation-registry.sh on an isolated dev-mode ledger. Its only
# locally held participation key is the 6% validator whose owner funded D.
original_pid=$(cat "$ALGORAND_DATA/algod.pid")
private_api /versions > "$lab/node-version"
block_time() {
    local r
    r=$(private_api /v2/status | jq -er '."last-round"')
    private_api "/v2/blocks/$r?format=json&header-only=true" | jq -er .block.ts
}
set_offset() {
    printf 'X-Algo-API-Token: %s\n' "$(cat "$ALGORAND_DATA/algod.admin.token")" |
        curl -q --noproxy '*' -fsS -X POST -H @- "http://$endpoint/v2/devmode/blocks/offset/$1" >/dev/null
}
next_block() { goal clerk send -f "$owner" -t "$owner" -a 1 >/dev/null; }
last_round() { private_api /v2/status | jq -er '."last-round"'; }
for outcome in opened expired revoked; do
    # The gate refuses a manual booking whose expiry may come before its window ends (2 s per round):
    # 2,000 rounds cover a window ending within 4,000 s, the next UTC hour included.
    booking_expiry=$(( $(last_round) + 2000 ))
    if [[ $outcome == expired ]]; then
        # The clock moves past the earlier booking's neighborhood to 10 s before a five-minute start, which
        # the empty calendar assigns: the window ends 310 s ahead, so 200 rounds outlive it (155 needed).
        # The rounds stay below the genesis participation keys' last round (1000).
        aligned=$(( ($(block_time) + 3600) / 300 * 300 + 290 ))
        set_offset "$((aligned - $(block_time)))"; next_block; set_offset 1
        [[ $(block_time) == "$aligned" ]]
        booking_expiry=$(( $(last_round) + 200 ))
    fi
    book
    goal clerk rawsend -f signed >/dev/null
    snapshot "staged-$outcome"
    read -r start end < <(cut -f5,6 "$lab/read-staged-$outcome/gates")
    ((end==start+300))
    if [[ $outcome == expired ]]; then
        # Blocks at the same timestamp bring the ledger to one round before the expiry: the jump below
        # reaches it, and the next block passes it, as on a network faster than the gate assumes.
        set_offset 0
        while (( $(last_round) < booking_expiry - 1 )); do next_block; done
        set_offset 1
    fi
    offset=$((start-1-$(block_time)))
    ((offset>0))
    set_offset "$offset"; next_block; set_offset 1
    [[ $(block_time) == "$((start-1))" ]]
    snapshot "lag-$outcome"
    # Advance only this private ledger when the client elects to wait.
    refresh_chain() {
        case $outcome in
            opened|expired) next_block;;
            revoked)
                make_request 1 "$owner" 900 "$granthex"
                fund
                group "$((round+1))" "$((round+20))" 10000 --box "addr:$grant"
                goal clerk rawsend -f signed >/dev/null;;
        esac
        snapshot "$outcome"
    }
    # Keep the transaction fixture's endpoint/app distinct from the reader's.
    # Run the mutation once and replay the two captured rounds on each client.
    refresh_chain
    (
        set -e
        tmp="$lab/poll-$outcome"; mkdir "$tmp"
        app=$gate; creator=$owner
        source "$root/lib/ledger.sh"
        die() { echo "$*" >&2; exit 1; }
        hash_file() { sha256sum "$1" | cut -d' ' -f1; }
        hex64() { [[ $1 =~ ^[0-9a-f]{64}$ ]]; }
        hex_b64() { printf '%s' "$1" | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n'; }
        date() { [[ $1 == +%s ]]; echo "$((start+3))"; }
        fixture="$lab/captures/lag-$outcome"
        api() {
            if [[ $1 == /versions ]]; then cp "$lab/node-version" "$2"; return; fi
            local name; name=$(printf '%s' "$1" | sha256sum | cut -d' ' -f1)
            cp "$fixture/$name.json" "$2"
        }
        sleep() {
            [[ $1 == 2 && $fixture == "$lab/captures/lag-$outcome" ]] || die 'unexpected retry'
            touch "$lab/wait-$outcome"; fixture="$lab/captures/$outcome"
        }
        decision; selected=$target; ticket=$binding; previous=$version
        [[ -n $selected && $ledger_time == "$((start-1))" ]]
        cut -f1-7 "$tmp/gates" > "$tmp/staged-consent"; cp "$tmp/gate-program" "$tmp/staged-program"
        wait_for_staged_booking
        booking_open "$(date +%s)" "$ledger_time" "$tmp/gates"
    ) > "$lab/result-$outcome" 2>&1 &
    client=$!
    rc=0; wait "$client" || rc=$?
    [[ -e $lab/wait-$outcome ]] || { cat "$lab/result-$outcome" >&2; exit 1; }
    if [[ $outcome == opened ]]; then [[ $rc == 0 ]]
    else [[ $rc != 0 ]]; grep -Fxq 'authorization or installation changed during staging' "$lab/result-$outcome"; fi
    pwsh -NoProfile -File "$root/tests/booking-lag.ps1" "$lab/captures" "$outcome" "$((start+3))"
    [[ $(cat "$ALGORAND_DATA/algod.pid") == "$original_pid" ]]
    kill -0 "$original_pid"
    echo "PASS Bash and PowerShell reserved booking $outcome after waiting, private algod PID $original_pid"
done
