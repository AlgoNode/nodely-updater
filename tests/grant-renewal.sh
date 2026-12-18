# Called by delegation-registry.sh with a booked-capable private node.
[[ ! -e $lab/delegate.key ]] || { echo 'Run the renewal fixture with Ed25519 wallet accounts' >&2; exit 1; }
source "$root/lib/delegation.sh"
bin=$lab/bin; data=$ALGORAND_DATA
ln -s goal "$bin/goal.exe"
genesis=$(jq -er '."genesis-hash"' network.json)
enroll() {
    if [[ $client == bash ]]; then
        python3 "$root/tests/delegated-onboarding.py" "$root" "$profile" "$owner" "$grant_delegate" "$1" prepay
    else pwsh -NoProfile -File "$root/tests/grant-renewal.ps1" "$profile" "$grant_delegate" "$1"; fi
    granthex=$(jq -er '.delegation_grants|select(length==1)|.[0]' "$profile")
    grant=$(delegation_address "$granthex")
}
for client in bash powershell; do
    profile="$lab/$client.json"
    "$root/updater.sh" configure --controller goal --data-dir "$data" --state-dir "$lab/state-$client" --creator "$owner" \
        --genesis-hash "$genesis" --app-id "$gate" --mirror https://fixture.invalid > "$profile"
    grant_delegate=$(goal account new | awk '{print $NF}')
    tip=$(api /v2/status | jq -er '."last-round"')
    expires=$((tip+7))
    enroll "$expires"
    path=$(echo "$profile".delegation-*.json)
    cp "$path" "$lab/before"
    first=$grant
    while (( $(api /v2/status | jq -er '."last-round"') <= expires )); do goal clerk send -f "$owner" -t "$owner" -a 1 >/dev/null; done
    # Grants outlive the default booking expiry (8,000), which the next-hour window needs.
    enroll 9000
    cmp "$path.$first.saved" "$lab/before"
    [[ $first != "$grant" ]]
    book; goal clerk rawsend -f signed >/dev/null
    old=$grant; old_delegate=$grant_delegate; old_hex=$granthex; cp "$path" "$lab/before"
    make_request 1 "$owner" 900 "$granthex"
    fund; group "$((round+1))" "$((round+20))" 10000 --box "addr:$grant"
    goal clerk rawsend -f signed >/dev/null
    grant_delegate=$(goal account new | awk '{print $NF}')
    enroll 9001
    cmp "$path.$old.saved" "$lab/before"
    book; goal clerk rawsend -f signed >/dev/null
    grant=$old; granthex=$old_hex; grant_delegate=$old_delegate
    book; refuse 'replaced delegate booking with revoked grant' 'record.length === 105'
    echo "PASS $client renewal after expiry, rotation after revocation, original request preservation, funded resume and new delegate booking"
done
