#!/bin/bash
# B086 "Impatient validators should be able to approve an upgrade of their node even if it is no yet attested by
# majority. Just as soon as autoattestation publishes a vote." End to end on a private two-node ledger in real
# time: an archive-layout 6% validator runs the official 5.0.5 archive; the pipeline's automated attester proposes
# 5.1.1 and publishes ONE "official" verdict, with no majority vote. The validator's delegate builds the early
# booking with updater.sh booking-request --early, signs it off the node and sends it, and the updater's polls
# (updater.sh apply, as the five-minute job runs it) install 5.1.1 in the booked window.
# With "blocked" as the third argument a seat's concern blocks the early record before the window opens, and the
# polls through the whole window install nothing.
#   bash tests/early-upgrade.sh node_stable_linux-amd64_5.0.5.tar.gz node_stable_linux-amd64_5.1.1.tar.gz [early|blocked]
# The archive's Algorand signature is made with a throwaway key that a copy of the NodeUp tree pins in place of
# Algorand's keys (tests/archive-signatures.sh checks the real keyring against Algorand's real signature), and the
# GitHub release record is a local fixture: nothing is fetched from a public network (a curl shim refuses it).
# Run it in a private PID namespace when other algod processes run on the host, for example
#   unshare --user --map-current-user --pid --fork --mount-proc bash tests/early-upgrade.sh OLD NEW
set -Eeuo pipefail
trap 'echo "Early upgrade test failed at line $LINENO" >&2' ERR
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
old=$(realpath "$1"); new=$(realpath "$2"); mode=${3:-early}
[[ $mode == early || $mode == blocked ]] || { echo 'Expected early or blocked' >&2; exit 2; }
echo "312ce90bc4b1f5ded20b005ea8173209c2740f4ea84cfe14f79c050a874bc8b1  $old" | sha256sum -c
echo "d4b1519ab3e7270591e5c0feccc573c23545b85e31208aa52874c5f3740ea2f5  $new" | sha256sum -c
lab=$(mktemp -d)
net=$lab/net
export ALGORAND_DATA=$net/Primary
cleanup() {
    "$lab/bin/goal" network stop -r "$net" >/dev/null 2>&1 || :
    rm -rf "$lab"
}
trap cleanup EXIT
started=$SECONDS
tar -xzf "$old" -C "$lab" bin
export PATH=$lab/bin:$PATH
# The validator A holds 6% of the online stake (a five-minute window of its own); Peer keeps consensus running.
jq '.Genesis.Wallets=[{Name:"A",Stake:6,Online:true},{Name:"Peer",Stake:94,Online:true}] | .Nodes[0].Wallets=[{Name:"A"}]' \
    "$root/tests/fixtures/upgrade-network.json" > "$lab/template"
goal network create -r "$net" -t "$lab/template" -n updaterqa >/dev/null
goal node start -d "$ALGORAND_DATA" >/dev/null
algocfg set -d "$ALGORAND_DATA" -p NetAddress -v "$(sed 's|^http://||' "$ALGORAND_DATA/algod-listen.net")"
mkdir "$lab/peer"; cp "$lab/bin/"{algod,goal} "$lab/peer/"
"$lab/peer/goal" node start -d "$net/Secondary" -p "$(cat "$ALGORAND_DATA/algod-listen.net")" >/dev/null
endpoint=$(cat "$ALGORAND_DATA/algod.net"); endpoint="127.0.0.1:${endpoint##*:}"
api() { curl -q --noproxy '*' -fsS -H "X-Algo-API-Token: $(cat "$ALGORAND_DATA/algod.token")" "http://$endpoint$1"; }
owner=$(jq -er '.alloc[]|select(.comment=="A")|.addr' "$ALGORAND_DATA/genesis.json")
admin=$(goal account new | awk '{print $NF}'); third=$(goal account new | awk '{print $NF}')
attester=$(goal account new | awk '{print $NF}'); delegate=$(goal account new | awk '{print $NF}')
for who in "$admin" "$attester" "$delegate"; do goal clerk send -f "$owner" -t "$who" -a 5000000 >/dev/null; done
source "$root/tests/private-grants.sh"
delegation=$(private_registry "$owner")
app=$(goal app method --create --from "$owner" --method 'create(address[],address,uint64,uint64,uint64)void' \
    --arg "$(jq -cn --args '$ARGS.positional' "$owner" "$admin" "$third")" --arg "\"$owner\"" --arg 0 --arg "$delegation" --arg 259200 \
    --foreign-app "$delegation" --approval-prog "$root/contract/approval.teal" --clear-prog "$root/contract/clear.teal" \
    --extra-pages 4 --box str:install.sh --global-ints 17 --global-byteslices 44 --local-ints 0 --local-byteslices 0 --fee 20000 | awk '/Created app with app index/{print $NF}')
[[ $app =~ ^[1-9][0-9]*$ ]]
app_state() { api "/v2/applications/$app"; }
escrow=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
goal clerk send -f "$owner" -t "$escrow" -a 3000000 >/dev/null
source "$root/tests/governance.sh"
call() {
    local sender=$1 sig=$2; shift 2
    method_refs "$sender" "$sig" "$@"
    goal app method --app-id "$app" --from "$sender" --method "$sig" "${refs[@]}" --fee 20000 "$@" >/dev/null
}
box_hex() { { api "/v2/applications/$app/box?name=b64:$(jq -rn --arg n "$1" '$n|@uri')" 2>/dev/null || :; } | jq -r '.value // empty' | b64hex; }
# The seats (owner and admin of three) name the pipeline's automated attester, early threshold 1.
s=$(sequence)
for seat in "$owner" "$admin"; do call "$seat" "$auto_abi" --arg "$s" --arg "$(jq -cn --arg a "$attester" '[$a]')" --arg 1; done
[[ $(state_field ZWFybHk= uint) == 1 ]]

# A NodeUp tree whose pinned Algorand keyring is a throwaway release key; the 5.1.1 archive carries its signature.
tree=$lab/nodeup; mkdir -p "$tree/contract/delegation"
cp -R "$root/updater.sh" "$root/dry-upgrade.sh" "$root/lib" "$tree/"
cp "$root/contract/delegation/escrow.teal" "$tree/contract/delegation/"
export GNUPGHOME=$lab/gnupg; mkdir -m 700 "$GNUPGHOME"
gpg --quiet --batch --pinentry-mode loopback --passphrase '' --quick-gen-key 'Release <release@example.invalid>' ed25519 sign 0
fingerprint=$(gpg --with-colons --list-keys release@example.invalid | awk -F: '$1=="fpr"{print $10; exit}')
gpg --export release@example.invalid > "$tree/lib/algorand-keys.gpg"
jq --arg f "$fingerprint" '.algorand_keys.release=[$f]' "$root/release-sources.json" > "$tree/release-sources.json"
cp "$new" "$lab/node_stable_linux-amd64_5.1.1.tar.gz"
gpg --batch --yes -u release@example.invalid --output "$lab/node_stable_linux-amd64_5.1.1.tar.gz.sig" --detach-sign "$lab/node_stable_linux-amd64_5.1.1.tar.gz"
updater=$tree/updater.sh
# No request leaves this host: curl reaches only the local algod.
mkdir "$lab/shim"
cat > "$lab/shim/curl" <<'SH'
#!/bin/bash
for arg in "$@"; do case $arg in http://127.0.0.1:*) exec /usr/bin/curl "$@";; https://*|http://*) echo "public network request refused: $arg" >&2; exit 7;; esac; done
exec /usr/bin/curl "$@"
SH
chmod 755 "$lab/shim/curl"
run_path=$lab/shim:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

genesis=$(api /versions | jq -er .genesis_hash_b64)
jq -n --arg d "$ALGORAND_DATA" --arg b "$lab/bin" --arg pd "$net/Secondary" --arg pb "$lab/peer" \
    '[{data_dir:$d,binary_dir:$b},{data_dir:$pd,binary_dir:$pb}]' > "$lab/inventory.json"
PATH=$run_path "$updater" configure --controller goal --data-dir "$ALGORAND_DATA" --state-dir "$lab/state" --creator "$owner" \
    --app-id "$app" --genesis-hash "$genesis" --mirror https://fixture.invalid --installation-inventory "$lab/inventory.json" > "$lab/config"
base=https://github.com/algorand/go-algorand/releases/download/v5.1.1-stable/node_stable_linux-amd64_5.1.1.tar.gz
# A release channel URL comes first: an early install must still take only the GitHub release record (no channel
# shortcut), so it never tries the channel and never makes a channel marker.
channel_url=$(jq -er '.release_channel' "$root/release-sources.json")/stable/node_stable_linux-amd64_5.1.1.tar.gz
# The pipeline's manifest, as release.sh writes it (release.sh itself would fetch the real GitHub record).
mkdir "$lab/algod-new"; tar -xzf "$new" -C "$lab/algod-new" bin/algod
algod_sum=$(sha256sum < "$lab/algod-new/bin/algod" | cut -d' ' -f1)
jq -n --arg t "$algod_sum" --arg sum "$(sha256sum < "$new" | cut -d' ' -f1)" --arg u "$base" --arg c "$channel_url" \
    --arg sig "$(sha256sum < "$lab/node_stable_linux-amd64_5.1.1.tar.gz.sig" | cut -d' ' -f1)" \
    '{schema:1,artifacts:{"linux-amd64-archive":{version:"5.1.1",channel:"stable",algod_sha256:$t,sha256:$sum,urls:[$c,$u],
      signature:{sha256:$sig,urls:[($u+".sig")]}}}}' > "$lab/manifest.json"
manifest_sum=$(sha256sum < "$lab/manifest.json" | cut -d' ' -f1)
mkdir "$lab/catalog"; cp "$lab/manifest.json" "$lab/catalog/$manifest_sum.json"
for what in algod manifest; do
    val=$manifest_sum; [[ $what != algod ]] || val=$algod_sum
    echo "$what $val b64:$(unhex "$val" | openssl base64 -A)"
done > "$lab/args"
# The dedicated state starts through a first poll of the closed gate; then the warm cache: manifest, archive and
# signature by digest, and the GitHub release record of v5.1.1-stable.
PATH=$run_path "$updater" apply "$lab/config" | grep -F 'No currently authorized release'
mkdir -p "$lab/state/cache" "$lab/state/official-records-v1"
for f in "$lab"/catalog/*.json "$lab/node_stable_linux-amd64_5.1.1.tar.gz" "$lab/node_stable_linux-amd64_5.1.1.tar.gz.sig"; do
    cp "$f" "$lab/state/cache/$(sha256sum "$f" | cut -d' ' -f1)"
done
jq -n --arg u "$base" --arg a "$(sha256sum < "$new" | cut -d' ' -f1)" --arg s "$(sha256sum < "$lab/node_stable_linux-amd64_5.1.1.tar.gz.sig" | cut -d' ' -f1)" \
    '{tag_name:"v5.1.1-stable",draft:false,prerelease:false,assets:[{state:"uploaded",browser_download_url:$u,digest:("sha256:"+$a)},
      {state:"uploaded",browser_download_url:($u+".sig"),digest:("sha256:"+$s)}]}' > "$lab/state/official-records-v1/191266671-v5.1.1-stable.json"
t=$(awk '/^algod /{print $3}' "$lab/args"); m=$(awk '/^manifest /{print $3}' "$lab/args")
target_hex=$(plain_b64 "$t" | b64hex); manifest_hex=$(plain_b64 "$m" | b64hex)

# The pipeline's attester proposes 5.1.1 for this platform and publishes one "official" verdict (3). No seat votes.
platform_bit=$(jq -er '.platform_index["linux-amd64-archive"]' "$root/release-sources.json")
propose_masks=$(word_hex $((1 << platform_bit))) propose_release "$attester" 5.1.1 "$m" "$t"
method_refs "$attester" "$attest_abi" --arg "\"${t#b64:}\"" --arg "\"${m#b64:}\"" --arg 0 --arg 3
goal app method --app-id "$app" --from "$attester" --method "$attest_abi" --arg "\"${t#b64:}\"" --arg "\"${m#b64:}\"" --arg 0 --arg 3 \
    --arg "\"$(head -c 32 /dev/zero | tr '\0' 'r' | openssl base64 -A)\"" "${refs[@]}" --fee 20000 --out "$lab/vouch-call" >/dev/null
goal clerk send -f "$attester" -t "$escrow" -a "$early_rent" --out "$lab/vouch-pay" >/dev/null
cat "$lab/vouch-pay" "$lab/vouch-call" > "$lab/vouch.txn"
goal clerk group -i "$lab/vouch.txn" -o "$lab/vouch.grp" >/dev/null
goal clerk sign -i "$lab/vouch.grp" -o "$lab/vouch.stxn" >/dev/null
goal clerk rawsend -f "$lab/vouch.stxn" >/dev/null
early=$(box_hex "$(early_box "$(plain_b64 "$t")")")
[[ ${early:0:64} == "$manifest_hex" && ${early:66:4} == 0100 && -z $(box_hex "$(release_box "$(plain_b64 "$t")")") ]]
echo "One automated official verdict: early record open (1 of 1 vouches), no release record (no majority vote)"

# The delegate's grant is configured; the early booking is built off the node, signed and sent.
prepare_native "$owner"
jq --arg g "$grants_hex" '.delegation_grants=[$g]' "$lab/config" > "$lab/config.tmp" && mv "$lab/config.tmp" "$lab/config"
PATH=$run_path "$updater" releases "$lab/config" > "$lab/releases"
grep -F -- "--early --manifest $manifest_hex" "$lab/releases"
# The window is the next free five minutes after the latest block's time, which runs behind this host's clock: wait
# until both are in the same five minutes, with a minute left so a concern can land first.
block_time() { api "/v2/blocks/$(api /v2/status | jq -er '."last-round"')" | jq -er .block.ts; }
while now=$(date +%s); latest=$(block_time) || exit 1; (( latest / 300 != now / 300 || 300 - now % 300 < 75 )); do sleep 5; done
expiry=$(( $(api /v2/status | jq -er '."last-round"') + 5000 ))
PATH=$run_path "$updater" booking-request "$lab/config" --target "$target_hex" --early --manifest "$manifest_hex" --expiry "$expiry" \
    --out "$lab/early.txn" > "$lab/request" 2>&1 || { cat "$lab/request" >&2; exit 1; }
cat "$lab/request"
grep -Eq 'BINARY ONLY|Command failed|Broken pipe' "$lab/request" && exit 1
goal clerk sign -i "$lab/early.txn" -o "$lab/early.stxn" >/dev/null
goal clerk rawsend -f "$lab/early.stxn" > "$lab/booked"
grep -F 'committed in round' "$lab/booked"
permit=$(box_hex "$(unhex "$node_key" | openssl base64 -A)")
[[ ${permit:224:2} == 01 ]]
start=$((16#${permit:290:16})); end=$((16#${permit:306:16}))
((end == start + 300 && start > $(date +%s)))
echo "Early booking (kind 1) window $start-$end, now $(date +%s)"
original_digest=$(sha256sum "$lab/bin/algod" | cut -d' ' -f1); pid=$(cat "$ALGORAND_DATA/algod.pid")

if [[ $mode == blocked ]]; then
    # A poll that starts before the concern reads the open early booking, stages the release and sleeps until the
    # window; the concern lands while it waits, so the decision it re-reads before the stop must refuse.
    PATH=$run_path "$updater" apply "$lab/config" > "$lab/first-poll" 2>&1 &
    first_poll=$!
    for _ in $(seq 60); do grep -Fq 'Booking     early (1 of 1 vouches)' "$lab/first-poll" && break; sleep 1; done
    grep -Fq 'Booking     early (1 of 1 vouches)' "$lab/first-poll" || { cat "$lab/first-poll" >&2; exit 1; }
    # A seat's concern (verdict 2) blocks the early record before the window opens.
    call "$owner" "$attest_abi" --arg "\"${t#b64:}\"" --arg "\"${m#b64:}\"" --arg 0 --arg 2 --arg "\"$(head -c 32 /dev/zero | tr '\0' 'c' | openssl base64 -A)\""
    early=$(box_hex "$(early_box "$(plain_b64 "$t")")")
    (( (16#${early:68:2} & 1) == 1 && $(date +%s) < start ))
    wait "$first_poll" || :
    cat "$lab/first-poll"
    if grep -Fq 'Starting scheduled upgrade' "$lab/first-poll"; then exit 1; fi
fi
: > "$lab/polls"
while (( $(date +%s) < end + 120 )); do
    PATH=$run_path "$updater" apply "$lab/config" >> "$lab/polls" 2>&1 || echo "poll exited $?" >> "$lab/polls"
    if grep -Fq 'Verified the installed daemon and advancing ledger' "$lab/polls"; then break; fi
    sleep 20
done
cat "$lab/polls"
if [[ $mode == early ]]; then
    grep -Fq 'Verified the installed daemon and advancing ledger' "$lab/polls"
    [[ $(sha256sum "$lab/bin/algod" | cut -d' ' -f1) == "$(awk '/^algod /{print $2}' "$lab/args")" && $(cat "$ALGORAND_DATA/algod.pid") != "$pid" ]]
    jq -e --arg t "$algod_sum" --arg m "$manifest_sum" '.target==$t and .version=="5.1.1" and .manifest==$m and .binary_only==false' \
        "$lab/state/installed-release.json" >/dev/null
    [[ ! -e $lab/state/transaction.json && ! -e $lab/state/official-channel-v1 ]]
    "$lab/bin/algod" -v | grep -F '5.1.1'
    echo "PASS (B086, end to end) \"approve an upgrade of their node even if it is no yet attested by majority. Just as soon as autoattestation publishes a vote\": one automated official verdict, no majority vote; booking-request --early built the booking, the delegate signed it off the node, and the updater installed 5.1.1 over 5.0.5 in the booked window through the GitHub release record only ($((SECONDS - started)) s)"
else
    grep -Fq 'Booking skipped: the early release is closed (blocked).' "$lab/polls"
    if grep -Fq "Starting scheduled upgrade" "$lab/polls"; then exit 1; fi
    [[ $(sha256sum "$lab/bin/algod" | cut -d' ' -f1) == "$original_digest" && $(cat "$ALGORAND_DATA/algod.pid") == "$pid" ]]
    echo "PASS (B086, end to end) a seat's concern before the window blocks the early record: a poll that read the open early booking before the concern re-reads the decision and does not install, and the polls through the whole booked window install nothing and say 'Booking skipped: the early release is closed (blocked).' ($((SECONDS - started)) s)"
fi
