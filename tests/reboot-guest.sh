#!/bin/bash
# Init process used exclusively by tests/reboot-recovery.sh.
set -Eeuo pipefail
[[ $$ == 1 ]] || exit 2
trap 'echo "Reboot acceptance error at $LINENO"; sync; poweroff -f' ERR
export PATH=/bin:/persist/bin
mount -t proc proc /proc; mount -t sysfs sys /sys; mount -t devtmpfs dev /dev
mount /dev/vda /persist; ifconfig lo 127.0.0.1 up
cd /persist
bin=/persist/bin; data=/persist/data; state=/persist/state; root=/opt/nodeup; config=/persist/node.json
work=$state/work; journal=$state/transaction.json; os=Linux; adapter=archive
export ALGORAND_DATA=$data
owner=$(jq -er '.alloc[]|select(.comment=="QA")|.addr' "$data/genesis.json")
source "$root/lib/install.sh"; source "$root/lib/recovery.sh"
hash_file() { openssl dgst -sha256 -r "$1" | cut -d' ' -f1; }
die() { echo "$*" >&2; return 1; }
if [[ ! -e $journal ]]; then
    chown -R 0:0 /persist; chmod 755 /persist; chmod 700 "$data"
    goal node start >/dev/null
    genesis=$(goal node status | awk '/Genesis hash:/{print $NF}')
    goal clerk send -f "$owner" -t "$owner" -a 1 >/dev/null
    # Recovery uses the local daemon and durable transaction, without reopening an approval.
    jq -n --arg d "$data" --arg b "$bin" --arg s "$state" --arg g "$genesis" --arg a "$owner" \
      '{adapter:"archive",controller:"goal",data_dir:$d,binary_dir:$b,state_dir:$s,creator:$a,app_id:1,genesis_hash:$g,
        token_file:($d+"/algod.admin.token"),algod_url:"http://127.0.0.1:1234",follow_algod_port:true,manifest_mirrors:["https://fixture.invalid"],health_timeout:90}' > "$config"
    goal node stop; goal kmd stop || :
    mkdir -p "$work/backup" "$work/files"; chmod 700 "$state"; echo '{"format":1}' > "$state/nodely-state-v1"
    echo algod > "$work/names"; cp -p "$bin/algod" "$work/backup/algod"; cp -p "$bin/algod" "$work/files/algod"
    printf 'QA alternate build\n' >> "$work/files/algod"
    old=$(hash_file "$bin/algod"); target=$(hash_file "$work/files/algod")
    echo "$old  algod" > "$work/backup-digests"
    jq -n --arg c "$(hash_file "$config")" --arg d "$(installation_id)" --arg boot "$(boot_identity)" --arg old "$old" --arg target "$target" \
      '{native:2,installation:$d,boot:$boot,config:$c,old:$old,target:$target,version:"5.1.1",previous:"5.1.1",round:1}' > "$work/plan"
    phase swapping; swap_files files; echo "Persisted swapping journal at boot $(boot_identity)"; sync; reboot -f
else
    [[ $(jq -er .boot "$journal") != "$(boot_identity)" && $(hash_file "$bin/algod") == "$(jq -er .target "$journal")" ]]
    old=$(jq -er .old "$journal"); goal node start
    (for i in {1..100}; do goal clerk send -f "$owner" -t "$owner" -a 1 --note "advance-$i" >/dev/null 2>&1 || :; sleep 1; done) &
    "$root/updater.sh" apply "$config"
    [[ ! -e $journal && $(hash_file "$bin/algod") == "$old" ]]
    echo "PASS reboot restored the previous real daemon, boot $(boot_identity), PID $(cat "$data/algod.pid")"
    sync; poweroff -f
fi
