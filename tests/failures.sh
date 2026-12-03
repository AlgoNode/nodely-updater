#!/bin/bash
# Inject transport and recovery faults into the same functions used by the hourly job.
set -euo pipefail
export LC_ALL=C
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/lib/install.sh"
source "$root/lib/sources.sh"
source "$root/lib/recovery.sh"
die() { echo "Stopped: $*" >&2; exit 1; }
log() { echo "$*"; }
hash_file() { openssl dgst -sha256 -binary < "$1" | od -An -v -tx1 | tr -d ' \n'; }
hex64() { [[ $1 =~ ^[0-9a-f]{64}$ ]]; }
if [[ $# == 0 ]]; then
    tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
    for positive in mirrors rollback service-lock; do bash "$0" "$positive" "$tmp"; done
    for negative in dns truncated unsafe changed after-activation expired pacman; do
        if bash "$0" "$negative" "$tmp" > "$tmp/result" 2>&1; then die "$negative unexpectedly passed"; fi
        grep -Eq 'Stopped:|expired|BAD signature' "$tmp/result" || { cat "$tmp/result"; exit 1; }
    done
    echo 'Shell failure scenarios passed'; exit 0
fi
scenario=$1; tmp=$2/$1; mkdir "$tmp"; cache=$tmp/cache; mkdir "$cache"
work=$tmp/work; journal=$tmp/transaction.json; data=$tmp/data; bin=$tmp/bin; config=$tmp/config
mkdir "$work" "$bin" "$data"; printf '%s\n' '{}' > "$config"
echo approved > "$tmp/source"; sum=$(hash_file "$tmp/source")
os=Linux; adapter=archive
case $scenario in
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
 pacman)
    pacman() { echo algorand; }
    FUNC_DATA_DIR=$tmp discover "$bin" "$bin/algod";;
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
 expired)
    mkdir -m700 "$tmp/gpg"; export GNUPGHOME=$tmp/gpg
    gpg --batch --pinentry-mode loopback --passphrase '' --faked-system-time 20200101T010000! --quick-gen-key fixture ed25519 sign 1d >/dev/null 2>&1
    artifact=$tmp/source
    gpg --batch --faked-system-time 20200101T010000! --detach-sign "$artifact" >/dev/null 2>&1
    ring=$tmp/keyring; gpg --export > "$ring"
    sig=$(hash_file "$artifact.sig"); cp "$artifact.sig" "$cache/$sig"
    jq -n --arg s "$sig" '{signature:{sha256:$s,urls:[]}}' > "$tmp/item"
    verify_sig;;
 rollback|changed|after-activation)
    mkdir "$work/backup"; echo old > "$work/backup/algod"; echo new > "$bin/algod"; echo algod > "$work/names"
    wanted=$(hash_file "$work/backup/algod")
    jq -n --arg c "$(hash_file "$config")" --arg o "$wanted" '{native:2,config:$c,old:$o,previous:"1.0.0",target:("a"*64),version:"2.0.0",round:3}' > "$work/plan"
    phase swapping
    if [[ $scenario == changed ]]; then echo changed >> "$config"; fi
    if [[ $scenario == after-activation ]]; then phase starting; fi
    start_if_needed() { :; }
    health() { [[ $(hash_file "$bin/algod") == "$1" && $2 == 1.0.0 ]]; }
    recover
    [[ ! -e $journal && $(hash_file "$bin/algod") == "$wanted" ]];;
esac
