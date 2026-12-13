# shellcheck shell=bash
# Real gate, daemon and timer. Supply an ABI-compatible retained executable
# with a distinct hash so restoration also works on the newer private ledger.
source "$root/lib/install.sh"
os=Linux; adapter=archive; state=$lab/state; config=$lab/node.json; data=$ALGORAND_DATA
"$root/updater.sh" configure --controller goal --data-dir "$data" --state-dir "$state" --creator "$owner" --app-id "$gate" --genesis-hash "$genesis" --mirror https://fixture.invalid > "$config"
"$root/updater.sh" apply "$config" | grep -F 'already installed'
saved=$state/previous
mkdir -p "$saved/backup"
cp "$bin/algod" "$saved/backup/algod"; printf 'QA retained build\n' >> "$saved/backup/algod"
old=$(sha256sum "$saved/backup/algod" | cut -d' ' -f1); current=$(sha256sum "$bin/algod" | cut -d' ' -f1)
printf 'algod\n' > "$saved/names"; printf '%s  algod\n' "$old" > "$saved/backup-digests"
receipt=$(cut -f1-7 "$lab/read-booked/gates" | sha256sum | cut -d' ' -f1)
jq -n --arg id "$(installation_id)" --arg profile "$(profile_identity "$config")" --arg config "$(sha256sum "$config" | cut -d' ' -f1)" \
    --arg booking "$receipt" --arg target "$current" --arg old "$old" '{native:2,installation:$id,config:$config,profile_identity:$profile,booking:$booking,target:$target,old:$old,previous:"5.1.1",version:"5.1.1",round:1}' > "$saved/plan"
# Add a second real live grant to the selected profile, while the gate keeps
# the first grant in the booked permit.
private_goal_dir=$bin; delegation=$app
renewed=$(source "$root/tests/private-grants.sh"; private_grant "$owner" "$grant_delegate" "$scope")
jq --arg id "$(delegation_key "$renewed")" '.delegation_grants=[$id]' "$config" > "$lab/renewed"; mv "$lab/renewed" "$config"
# Dev-mode consensus advances on demand. Wait for the daemon to return after
# rollback before producing the two new blocks required by its health check.
(
    for _ in {1..100}; do
        if goal clerk send -f "$owner" -t "$owner" -a 1 >/dev/null 2>&1; then :; fi
        sleep 1
        [[ ! -e $state/declined/$current ]] || exit 0
    done
) & producer=$!
if ! "$root/updater.sh" rollback "$config" > "$lab/restored" 2>&1; then cat "$lab/restored"; kill "$producer" || :; exit 1; fi
wait "$producer"
grep -F 'Previous installation restored' "$lab/restored"
pid=$(cat "$data/algod.pid"); [[ $(cat "$state/declined/$current") == "$receipt" ]]
for poll_number in 1 2; do
    unit="nodeup-rollback-${lab##*.}-$poll_number"
    poll_output=$lab/timer-$poll_number.log
    systemd-run --user --quiet --on-active=1s --timer-property=AccuracySec=100ms --property=KillMode=process \
        --property="StandardOutput=append:$poll_output" --property=StandardError=inherit --unit="$unit" "$root/updater.sh" apply "$config"
    for _ in {1..60}; do
        if [[ -f $poll_output ]] && grep -Fq 'Operator rolled back this booking' "$poll_output"; then break; fi
        sleep 1
    done
    grep -F 'Operator rolled back this booking' "$poll_output"
    [[ $(cat "$data/algod.pid") == "$pid" && $(sha256sum "$bin/algod" | cut -d' ' -f1) == "$old" && ! -e $state/transaction.json ]]
done
"$root/updater.sh" preview "$config" | grep -F 'Operator rolled back this booking'
endpoint=$(cat "$data/algod.net")
booking_expiry=8001
book
goal clerk rawsend -f signed >/dev/null
"$root/updater.sh" preview "$config" | grep -F 'Planned actions'
echo "PASS two systemd timer activations retained PID $pid and restored digest $old; fresh authorization permits retry"
