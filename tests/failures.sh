#!/bin/bash
# Inject transport and recovery faults into the same functions used by the hourly job.
set -euo pipefail
export LC_ALL=C
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/updater.sh"
source "$root/lib/install.sh"
source "$root/lib/sources.sh"
source "$root/lib/recovery.sh"
source "$root/lib/ledger.sh"
die() { echo "Stopped: $*" >&2; exit 1; }
log() { echo "$*"; }
hash_file() { openssl dgst -sha256 -binary < "$1" | od -An -v -tx1 | tr -d ' \n'; }
hex64() { [[ $1 =~ ^[0-9a-f]{64}$ ]]; }
if [[ $# == 0 ]]; then
    tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
    for positive in mirrors partial-resume cache-prune rollback brew-recovery deb-excluded service-lock archive paths; do bash "$0" "$positive" "$tmp"; done
    for negative in dns truncated unsafe changed after-activation expired unsigned-archive pacman deb-auto deb-wrong-case unsafe-path archive-link; do
        if bash "$0" "$negative" "$tmp" > "$tmp/result" 2>&1; then die "$negative unexpectedly passed"; fi
        case $negative in
            dns|truncated) expected="all mirrors failed verification or download";;
            unsafe) expected="invalid HTTPS mirrors";;
            changed) expected="pre-whitelist transaction or configuration changed; inspect journal";;
            after-activation) expected="incomplete installation; inspect package and journal";;
            unsigned-archive) expected="release signature required";;
            expired) expected="expired or invalid signing key";;
            pacman) expected="pacman owns $tmp/pacman/bin/algod (algorand); unsupported package manager";;
            deb-auto|deb-wrong-case) expected="exclude algorand in Unattended-Upgrade::Package-Blacklist before enabling gated updates";;
            unsafe-path) expected="symlink in privileged path: $tmp/unsafe-path/link";;
            archive-link) expected="non-regular archive member";;
        esac
        grep -Fxq "Stopped: $expected" "$tmp/result" || { cat "$tmp/result"; exit 1; }
    done
    for probe in stalled stale catching-up; do
        if bash "$0" "$probe" "$tmp" > "$tmp/result" 2>&1; then die "$probe unexpectedly passed"; fi
        grep -Fq 'https://g.nodely.io' "$tmp/result"
        case $probe in
            stalled) reason='last verified fresh round 51';;
            stale) reason='stale ledger';;
            catching-up) reason='node stalled or catching up';;
        esac
        grep -Fq "$reason" "$tmp/result"
        [[ -f $tmp/$probe/transaction.json ]]
    done
    for probe in restored-stall wrong-build; do
        if bash "$0" "$probe" "$tmp" > "$tmp/result" 2>&1; then die "$probe unexpectedly passed"; fi
        grep -Fq 'node health check failed' "$tmp/result"
        if grep -Fq 'https://g.nodely.io' "$tmp/result"; then die "unexpected NoA referral"; fi
    done
    bash "$0" advancing "$tmp" > "$tmp/result"
    grep -Fq 'Verified the installed daemon and advancing ledger' "$tmp/result"
    [[ ! -e $tmp/advancing/transaction.json ]]
    echo 'Shell failure scenarios passed'; exit 0
fi
scenario=$1; tmp=$2/$1; mkdir "$tmp"; cache=$tmp/cache; mkdir "$cache"
work=$tmp/work; journal=$tmp/transaction.json; data=$tmp/data; bin=$tmp/bin; config=$tmp/config
mkdir "$work" "$bin" "$data"; printf '%s\n' '{}' > "$config"
echo approved > "$tmp/source"; sum=$(hash_file "$tmp/source")
os=Linux; adapter=archive
case $scenario in
 stalled|stale|catching-up|restored-stall|wrong-build|advancing)
    cp "$tmp/source" "$bin/algod"
    jq -n --arg c "$(hash_file "$config")" --arg s "$sum" '{native:2,config:$c,old:$s,target:$s,version:"2.0.0",previous:"2.0.0",round:50}' > "$work/plan"
    phase starting; [[ $scenario != restored-stall ]] || phase stopping
    start_if_needed() { :; }
    layout() { :; }
    genesis=test; SECONDS=0
    sleep() { SECONDS=$((SECONDS+60)); }
    api() {
        local r=51 ts catchup=0 build=2
        [[ $scenario != advancing ]] || r=$((51+SECONDS))
        [[ $scenario != wrong-build ]] || build=3
        [[ $scenario != catching-up ]] || catchup=100
        ts=$(date +%s); [[ $scenario != stale ]] || ts=$((ts-300))
        case $1 in
            /versions) jq -n --argjson m "$build" '{genesis_hash_b64:"test",build:{major:$m,minor:0,build_number:0,channel:"stable"}}';;
            /v2/status) jq -n --argjson r "$r" --argjson c "$catchup" '{"last-round":$r,"catchup-time":$c,"time-since-last-round":0}';;
            /v2/blocks/*) jq -n --argjson r "$r" --argjson t "$ts" '{block:{rnd:$r,ts:$t}}';;
        esac > "$2"
    }
    recover;;
 paths) trusted_path /usr/bin;;
 unsafe-path) ln -s /usr/bin "$tmp/link"; trusted_path "$tmp/link";;
 archive|archive-link)
    mkdir -p "$tmp/release/bin"
    cp "$tmp/source" "$tmp/release/bin/algod"
    if [[ $scenario == archive ]]; then cp "$tmp/source" "$tmp/release/bin/goal"
    else ln -s algod "$tmp/release/bin/goal"; fi
    artifact=$tmp/node.tar.gz; target=$sum
    cp "$tmp/source" "$bin/algod"
    tar -czf "$artifact" -C "$tmp/release" bin
    stage_archive
    cmp "$work/files/algod" "$bin/algod"; cmp "$work/backup/algod" "$bin/algod"
    [[ $(cat "$work/names") == algod ]];;
 service-lock)
    controller=goal
    cat > "$bin/goal" <<'GOAL'
#!/bin/bash
[[ ! -e /proc/$$/fd/9 ]]
GOAL
    chmod 700 "$bin/goal"
    exec 9>"$tmp/lock"
    flock -n 9
    service_action start
    if flock -n "$tmp/lock" true; then die "parent lost lock"; fi
    exec 9>&-
    flock -n "$tmp/lock" true;;
 deb-auto|deb-excluded|deb-wrong-case)
    apt-config() {
        echo 'Unattended-Upgrade::Allowed-Origins:: "Algorand:stable";'
        if [[ $scenario == deb-wrong-case ]]; then echo 'Unattended-Upgrade::Package-Blacklist:: "^ALGORAND$";'; fi
        if [[ $scenario == deb-excluded ]]; then echo 'Unattended-Upgrade::Package-Blacklist:: "^algorand$";'; fi
    }
    check_debian_updates;;
 pacman)
    pacman() { echo algorand; }
    FUNC_DATA_DIR=$tmp discover "$bin" "$bin/algod";;
 partial-resume)
    printf app > "$cache/$sum.part"
    curl() {
        local out='' range=false head=false arg
        while (($#)); do
            arg=$1; shift
            case $arg in -o) out=$1; shift;; --head) head=true;; -C) [[ $1 == - ]]; range=true; shift;; esac
        done
        if [[ $head == true ]]; then printf '302 https://cdn.invalid/repo/asset?sig=yes'; return; fi
        [[ $range == true && $(cat "$out") == app ]] || return 1
        tail -c +4 "$tmp/source" >> "$out"; printf 206
    }
    echo '{"cdn":["https://cdn.invalid/repo/"]}' > "$tmp/paths"
    fetch "$sum" '["https://fixture/archive"]' 10240 asset
    cmp "$cache/$sum" "$tmp/source"
    [[ ! -e $cache/$sum.part ]];;
 cache-prune)
    touch "$cache/$sum" "$cache/$sum.part" "$cache/.download.old" "$cache/operator-file"
    touch -t 200101010101 "$cache/$sum.part" "$cache/.download.old" "$cache/operator-file"
    prune_cache
    [[ -f $cache/$sum && -f $cache/operator-file && ! -e $cache/.download.old && ! -e $cache/$sum.part ]];;
 mirrors|dns|truncated|unsafe)
    curl() {
        local out='' url=''
        while (($#)); do case "$1" in -o) out=$2; shift 2;; --) url=$2; shift 2;; *) shift;; esac; done
        case "$url" in */dns) return 6;; */partial) echo short > "$out"; return 18;; */bad) echo corrupt > "$out";; */good) cp "$tmp/source" "$out";; esac
        echo '200 '
    }
    urls='["https://fixture/dns","https://fixture/partial","https://fixture/bad","https://fixture/good"]'
    case $scenario in dns) urls='["https://fixture/dns"]';; truncated) urls='["https://fixture/partial"]';; unsafe) urls='["http://fixture/good"]';; esac
    echo corrupt > "$cache/$sum"
    fetch "$sum" "$urls" 10240
    cmp "$cache/$sum" "$tmp/source"
    fetch "$sum" '["https://fixture/dns"]' 10240
    ;;
 unsigned-archive)
    echo '{"require_signature":true}' > "$config"
    echo '{}' > "$tmp/item"
    prepare;;
 expired)
    mkdir -m700 "$tmp/gpg"; export GNUPGHOME=$tmp/gpg
    gpg --batch --pinentry-mode loopback --passphrase '' --faked-system-time 20200101T010000! --quick-gen-key fixture ed25519 sign 1d >/dev/null 2>&1
    artifact=$tmp/source
    gpg --batch --faked-system-time 20200101T010000! --detach-sign "$artifact" >/dev/null 2>&1
    ring=$tmp/keyring; gpg --export > "$ring"
    sig=$(hash_file "$artifact.sig"); cp "$artifact.sig" "$cache/$sig"
    jq -n --arg s "$sig" '{signature:{sha256:$s,urls:[]}}' > "$tmp/item"
    verify_sig;;
 brew-recovery|rollback|changed|after-activation)
    mkdir "$work/backup"; echo old > "$work/backup/algod"; echo new > "$bin/algod"; echo algod > "$work/names"
    wanted=$(hash_file "$work/backup/algod")
    jq -n --arg c "$(hash_file "$config")" --arg o "$wanted" '{native:2,config:$c,old:$o,previous:"1.0.0",target:("a"*64),version:"2.0.0",round:3}' > "$work/plan"
    phase swapping
    if [[ $scenario == rollback ]]; then echo "$$" > "$data/algod.pid"; fi
    if [[ $scenario == brew-recovery ]]; then
        adapter=brew
        cp "$work/backup/algod" "$bin/algod"
        phase package
    fi
    if [[ $scenario == changed ]]; then echo changed >> "$config"; fi
    if [[ $scenario == after-activation ]]; then phase starting; fi
    start_if_needed() { touch "$tmp/started"; }
    health() { [[ $(hash_file "$bin/algod") == "$1" && $2 == 1.0.0 ]]; }
    recover
    [[ -f $tmp/started && ! -e $journal && $(hash_file "$bin/algod") == "$wanted" ]];;
esac
