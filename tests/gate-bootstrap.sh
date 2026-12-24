#!/bin/bash
# Gate format 5 (B132) on a disposable dev-mode network: the format 4 -> 5 upgrade and the bootstrap boxes.
#   - tests/fixtures/format4-approval.json is the format 4 program of 162293a with one byte changed (3 -> 7 pages).
#   - A format 4 gate refuses an 8-page upgrade, then upgrades to this program at 4 extra pages.
#   - setBootstrap: argument checks, a minority writes nothing, a stale sequence is refused, the deciding vote
#     needs the gate's rent, then writes install.sh, install.ps1 and nup-local.html; a new vote replaces them.
#   - The documented Unix command runs the box script with --plan; a value goal prints as b64: runs nothing.
#   - contract/render-bootstrap.sh renders printable one-line scripts from a signed SHA256SUMS (test key).
#   - goal's output for install.ps1 matches tests/fixtures/goal-box-install.ps1.txt, which
#     tests/bootstrap-command.ps1 feeds to the documented Windows command.
# Every case runs and reports PASS or FAIL; the suite fails when any case fails.
set -Eeuo pipefail
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
gate_teal=$root/contract/approval.teal
lab=$(mktemp -d)
net=$lab/network
export ALGORAND_DATA=$net/Node
trap 'goal network stop -r "$net" >/dev/null 2>&1 || :; rm -rf "$lab"' EXIT
mkdir "$lab/bin"
for tool in algod goal kmd algocfg algokey; do cp "$(command -v "$tool")" "$lab/bin/$tool"; done
export PATH=$lab/bin:$PATH
cat > "$lab/template" <<'JSON'
{"Genesis":{"LastPartKeyRound":1000,"Wallets":[{"Name":"Admin","Stake":50,"Online":true},{"Name":"Rest","Stake":50,"Online":true}]},"Nodes":[{"Name":"Node","Wallets":[{"Name":"Admin"},{"Name":"Rest"}]}]}
JSON
goal network create --devMode -r "$net" -n bootstrap -t "$lab/template" >/dev/null
algocfg set -d "$ALGORAND_DATA" -p EndpointAddress -v '127.0.0.1:0'
goal network start -r "$net" >/dev/null
endpoint=$(cat "$ALGORAND_DATA/algod.net")
[[ $endpoint =~ ^127\.0\.0\.1:[0-9]+$ ]]
api() { curl -q --noproxy '*' -fsS -H "X-Algo-API-Token: $(cat "$ALGORAND_DATA/algod.token")" "http://$endpoint$1"; }
addr() { jq -er --arg n "$1" '.alloc[]|select(.comment==$n)|.addr' "$ALGORAND_DATA/genesis.json"; }
admin=$(addr Admin); rest=$(addr Rest)
two=$(goal account new | awk '{print $NF}'); anyone=$(goal account new | awk '{print $NF}')
for account in "$two" "$anyone"; do goal clerk send -f "$admin" -t "$account" -a 100000000 >/dev/null; done
source "$root/tests/governance.sh"
source "$root/tests/private-grants.sh"
roster=$(jq -cn --args '$ARGS.positional' "$admin" "$rest" "$two")
app=''
app_state() { api "/v2/applications/$app"; }
balance() { api "/v2/accounts/$1?exclude=all" | jq -er '.amount'; }
min_balance() { api "/v2/accounts/$1?exclude=all" | jq -er '."min-balance"'; }
timestamp() { api "/v2/blocks/$(last_round)?header-only=true&format=json" | jq -er .block.ts; }
set_offset() {
    curl -q --noproxy '*' -fsS -X POST -H "X-Algo-API-Token: $(cat "$ALGORAND_DATA/algod.admin.token")" "http://$endpoint/v2/devmode/blocks/offset/$1" >/dev/null
}
advance_to() { set_offset "$(($1 - $(timestamp)))"; goal clerk send -f "$admin" -t "$admin" -a 0 >/dev/null; set_offset 1; }
call() { local sender=$1 sig=$2; shift 2; goal app method --from "$sender" --app-id "$app" --method "$sig" --fee 4000 "$@" > "$lab/result"; }
deny() {
    local reason=$1; shift
    if "$@" > "$lab/deny" 2>&1; then echo "Unexpected acceptance: $*" >&2; return 1; fi
    python3 "$root/tests/avm-refusal.py" "$lab/deny" "$reason" "$app=$gate_teal" "$delegation=$root/contract/delegation/approval.teal"
}
assert_event_last() {
    local id
    id=$(grep -oE 'Transaction [A-Z2-7]{52} committed' "$lab/result" | tail -1 | cut -d' ' -f2)
    api "/v2/transactions/pending/$id" > "$lab/confirmed.json"
    [[ $(event_hex "$1") == "$2" ]]
}
sha_hex() { openssl dgst -sha256 -r | cut -c1-64; }
b64_json() { printf '%s' "$1" | openssl base64 -A | jq -Rs .; }
box_value() { api "/v2/applications/$app/box?name=str:$1" 2>/dev/null | jq -r '.value // empty' | openssl base64 -A -d; }
fixture_teal() {
    local fixture=$root/tests/fixtures/$1-approval.json
    jq -er '."approval-program"' "$fixture" | openssl base64 -A -d > "$lab/$1.bin"
    [[ $(sha_hex < "$lab/$1.bin") == "$(jq -er .sha256 "$fixture")" ]]
    goal clerk compile -D "$lab/$1.bin" -o "$lab/$1.teal" >/dev/null
}
bootstrap_abi='setBootstrap(uint64,byte[],byte[],byte[])void'
boxes=(--box str:install.sh --box str:install.ps1 --box str:nup-local.html)
# vote <sender> <sh> <ps1> <hash> [sequence]
vote() { call "$1" "$bootstrap_abi" --arg "${5:-$(sequence)}" --arg "$(b64_json "$2")" --arg "$(b64_json "$3")" --arg "$(b64_json "$4")" "${boxes[@]}"; }
rent() { echo $((2500 + 400 * (${#1} + $2))); }
failed=0
# BOOTSTRAP_CASE=<function> runs only that case after the upgrade.
run_case() {
    local name=$1; shift
    [[ -z ${BOOTSTRAP_CASE:-} || $1 == "$BOOTSTRAP_CASE" ]] || return 0
    set +e
    ( set -Eeuo pipefail; "$@" ) > "$lab/case.log" 2>&1
    local rc=$?
    set -e
    if ((rc == 0)); then echo "PASS $name"; else echo "FAIL $name"; sed 's/^/    /' "$lab/case.log" | tail -8; failed=$((failed + 1)); fi
}

# The setup steps below stop the suite on failure; the cases after them share the upgraded gate.
# The fixture is the reviewed format 4 program (sha256 pinned at 162293a) with only the page bound raised.
fixture_provenance() {
    fixture_teal format4
    python3 - "$lab/format4.bin" <<'PY'
import hashlib, sys
program = bytearray(open(sys.argv[1], "rb").read())
reviewed = "75667288d3af5851f70783a76cf9e9db7ccb5423036772f302773ed39ff5e6ca"
assert program[2234:2236] == b"\x81\x07", program[2234:2236].hex()  # pushint 7
program[2235] = 3
assert hashlib.sha256(program).hexdigest() == reviewed
PY
}

# A format 4 gate (the fixture) refuses 8 extra pages and upgrades to this program at 4.
format4_to_5() {
    local seq sender_min
    fixture_teal format4
    delegation=$(v0513_registry "$admin")
    app=$(goal app method --create --from "$admin" --method 'create(address[],address,uint64,uint64,uint64)void' \
        --arg "$roster" --arg "\"$admin\"" --arg 0 --arg "$delegation" --arg 900 --foreign-app "$delegation" \
        --approval-prog "$lab/format4.teal" --clear-prog "$root/contract/clear.teal" --extra-pages 3 --global-byteslices 44 \
        --global-ints 17 --local-ints 0 --local-byteslices 0 --fee 20000 | awk '/Created app with app index/{print $NF}')
    [[ $(state_field Zm9ybWF0 uint) == 4 ]]
    up() {
        call "$1" 'approveUpgrade(uint64,uint64,byte[32],byte[32],byte[32],uint8,uint8,uint8,uint8)void' --arg "$seq" --arg 0 \
            --arg "$("$root/contract/program-hash.sh" "$gate_teal" | sed -n 2p | jq -R .)" \
            --arg "$("$root/contract/program-hash.sh" "$root/contract/clear.teal" | sed -n 2p | jq -R .)" \
            --arg "$(printf 'source commit' | openssl dgst -sha256 -binary | openssl base64 -A | jq -Rs .)" --arg "$2" --arg 17 --arg 44 --arg 5
    }
    seq=$(sequence)
    gate_teal=$lab/format4.teal deny 'ops:pushint 7;<=' up "$admin" 8
    up "$admin" 4; up "$rest" 4
    advance_to $(($(timestamp) + 901))
    sender_min=$(min_balance "$anyone")
    goal app method --app-id "$app" --from "$anyone" --method 'upgrade()void' --on-completion UpdateApplication \
        --approval-prog "$gate_teal" --clear-prog "$root/contract/clear.teal" --extra-pages 4 --global-ints 17 --global-byteslices 44 --box str:install.sh \
        --fee 2000 >/dev/null
    [[ $(state_field Zm9ybWF0 uint) == 5 ]]
    app_state | jq -e '.params."extra-program-pages" == 4 and .params."global-state-schema" == {"num-byte-slice":44,"num-uint":17}' >/dev/null
    # The sender of the update carries the sizes: 100,000 per page, 28,500 per integer, 50,000 per byte slice.
    (( $(min_balance "$anyone") == sender_min + 4 * 100000 + 17 * 28500 + 44 * 50000 ))
    echo "Format 5 program: $(app_state | jq -er '.params."approval-program"' | openssl base64 -A -d | wc -c) bytes at 4 extra pages"
}

# Unix and Windows stubs: one printable line each, the installer gate args replaced by a marker file.
# shellcheck disable=SC2016 # Expanded by the stub when it runs.
stub_sh='set -eu; main(){ printf "%s\n" "uid=$(id -u)" "$@" > "$NUP_TEST_OUT"; }; main "$@"'
stub_ps1="& { Set-Content -LiteralPath \$env:NUP_TEST_OUT -Value 'bootstrap ran' }"
hash1=$(printf 'nup-local one' | sha_hex); hash2=$(printf 'nup-local two' | sha_hex)

arguments() {
    local long; long=$(printf '%1001s' '' | tr ' ' x)
    deny 'invalid bootstrap script' vote "$admin" '' "$stub_ps1" "$hash1"
    deny 'invalid bootstrap script' vote "$admin" "$long" "$stub_ps1" "$hash1"
    deny 'invalid bootstrap script' vote "$admin" "$stub_sh" '' "$hash1"
    deny 'invalid bootstrap script' vote "$admin" "$stub_sh" "$long" "$hash1"
    deny 'invalid local app hash' vote "$admin" "$stub_sh" "$stub_ps1" "${hash1:1}"
    deny 'stale governance sequence' vote "$admin" "$stub_sh" "$stub_ps1" "$hash1" "$(($(sequence) + 1))"
    deny 'not a current admin' vote "$anyone" "$stub_sh" "$stub_ps1" "$hash1"
}

# One vote of three writes nothing; the deciding vote needs the box rent in the gate account.
decide() {
    local seq escrow need ballot_hex
    seq=$(sequence)
    escrow=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
    vote "$admin" "$stub_sh" "$stub_ps1" "$hash1"
    (( $(balance "$escrow") == 0 ))
    [[ -z $(box_value install.sh) && -z $(box_value install.ps1) && -z $(box_value nup-local.html) && $(sequence) == "$seq" ]]
    # The gate holds only its minimum balance plus 0.1 ALGO: below the rent of the three boxes.
    need=$(( $(rent install.sh ${#stub_sh}) + $(rent install.ps1 ${#stub_ps1}) + $(rent nup-local.html 64) ))
    (( need > 100000 ))
    goal clerk send -f "$admin" -t "$escrow" -a 200000 >/dev/null
    if vote "$rest" "$stub_sh" "$stub_ps1" "$hash1" > "$lab/deny" 2>&1; then echo 'decided without the rent' >&2; return 1; fi
    grep -q 'below min' "$lab/deny"
    goal clerk send -f "$admin" -t "$escrow" -a "$need" >/dev/null
    vote "$rest" "$stub_sh" "$stub_ps1" "$hash1"
    [[ $(box_value install.sh) == "$stub_sh" && $(box_value install.ps1) == "$stub_ps1" && $(box_value nup-local.html) == "$hash1" ]]
    [[ $(sequence) == $((seq + 1)) ]]
    assert_event_last 'BootstrapChanged(uint64,byte[32],byte[32],byte[64])' \
        "$(word_hex "$seq")$(printf '%s' "$stub_sh" | sha_hex)$(printf '%s' "$stub_ps1" | sha_hex)$(printf '%s' "$hash1" | od -An -v -tx1 | tr -d ' \n')"
    # Both votes carry the same ballot: sha256(selector | sequence | sha256(sh) | sha256(ps1) | hash).
    ballot_hex=$( { printf '%s' "$bootstrap_abi" | openssl dgst -sha512-256 -binary | head -c 4; unhex "$(word_hex "$seq")";
        printf '%s' "$stub_sh" | openssl dgst -sha256 -binary; printf '%s' "$stub_ps1" | openssl dgst -sha256 -binary; printf '%s' "$hash1"; } | sha_hex)
    [[ $(seat_slot 0) == "$ballot_hex" && $(seat_slot 1) == "$ballot_hex" ]]
    # The gate still covers its minimum balance after paying the rent.
    (( $(balance "$escrow") >= $(min_balance "$escrow") ))
}

# A later decision with other lengths replaces all three boxes.
replace() {
    local short='set -eu; main(){ :; }; main "$@"' escrow
    escrow=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
    goal clerk send -f "$admin" -t "$escrow" -a 1000000 >/dev/null
    vote "$admin" "$short" "$stub_ps1 " "$hash2"
    vote "$two" "$short" "$stub_ps1 " "$hash2"
    [[ $(box_value install.sh) == "$short" && $(box_value install.ps1) == "$stub_ps1 " && $(box_value nup-local.html) == "$hash2" ]]
    vote "$admin" "$stub_sh" "$stub_ps1" "$hash1"
    vote "$rest" "$stub_sh" "$stub_ps1" "$hash1"
    [[ $(box_value install.sh) == "$stub_sh" ]]
}

# The documented commands (README.md, docs/install), with this gate's ID.
unix_command() { printf "goal app box info --app-id %s -n str:install.sh | sed -n 's/^Value: str://p' | sudo bash" "$1"; }
windows_command() { printf "iex (-join ((& \$env:NUP_GOAL app box info --app-id %s -n str:install.ps1) -match '^Value: str:' -replace '^Value: str:'))" "$1"; }
documented() {
    grep -qF "$(unix_command 3814814814)" "$root/README.md"
    grep -qF "$(windows_command 3814814814)" "$root/README.md"
    # The guide's table escapes the pipes.
    grep -qF "$(unix_command 3814814814 | sed 's/|/\\|/g')" "$root/docs/USER-GUIDE.md"
    grep -qF "$(windows_command 3814814814)" "$root/docs/USER-GUIDE.md"
}

# The exact Unix command runs the box script with the options after "bash -s --"; sudo is a pass-through here.
unix_runs() {
    rm -f "$NUP_TEST_OUT"
    bash -c "$(unix_command "$app") -s -- --plan --yes"
    [[ $(cat "$NUP_TEST_OUT") == "uid=$(id -u)"$'\n'"--plan"$'\n'"--yes" ]]
    rm -f "$NUP_TEST_OUT"
    bash -c "$(unix_command "$app")"
    [[ $(cat "$NUP_TEST_OUT") == "uid=$(id -u)" ]]
    goal app box info --app-id "$app" -n str:install.sh | grep -qxF "Value: str:$stub_sh"
}

# A value with a byte goal does not print as str: (a newline) makes the command run nothing.
nonprintable_runs_nothing() {
    local escrow seq
    escrow=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
    goal clerk send -f "$admin" -t "$escrow" -a 1000000 >/dev/null
    vote "$admin" "$stub_sh"$'\n'"true" "$stub_ps1" "$hash1"
    vote "$rest" "$stub_sh"$'\n'"true" "$stub_ps1" "$hash1"
    goal app box info --app-id "$app" -n str:install.sh | grep -q '^Value: b64:'
    rm -f "$NUP_TEST_OUT"
    bash -c "$(unix_command "$app")"
    [[ ! -e $NUP_TEST_OUT ]]
    vote "$admin" "$stub_sh" "$stub_ps1" "$hash1"
    vote "$rest" "$stub_sh" "$stub_ps1" "$hash1"
}

# goal's output for the Windows stub, as recorded for tests/bootstrap-command.ps1 (app ID replaced by GATE).
windows_fixture() {
    goal app box info --app-id "$app" -n str:install.ps1 > "$lab/ps1-box.txt"
    diff <(sed "s/\b$app\b/GATE/g" "$lab/ps1-box.txt") "$root/tests/fixtures/goal-box-install.ps1.txt"
    grep -qxF "Value: str:$stub_ps1" "$lab/ps1-box.txt"
}

# render-bootstrap.sh: a signed SHA256SUMS gives printable one-line scripts that fit the gate; a bad signature is refused.
renders() {
    local gpg=$lab/gnupg release=$lab/release fpr sha
    mkdir -m 700 "$gpg" "$release"
    gpg --batch --homedir "$gpg" --quiet --passphrase '' --quick-gen-key 'NodeUp test release <test@invalid>' ed25519 sign never
    fpr=$(gpg --batch --homedir "$gpg" --with-colons --list-keys | awk -F: '/^fpr/{print $10; exit}')
    gpg --batch --homedir "$gpg" --armor --export "$fpr" > "$lab/test-key.asc"
    sha=$(printf 'archive' | sha_hex)
    printf '%s  nodely-updater-9.8.7.tar.gz\n%s  other.txt\n' "$sha" "$hash1" > "$release/SHA256SUMS"
    gpg --batch --homedir "$gpg" --armor --detach-sign -o "$release/SHA256SUMS.asc" "$release/SHA256SUMS"
    RENDER_RELEASE_DIR=$release RENDER_RELEASE_KEY=$lab/test-key.asc RENDER_RELEASE_FINGERPRINT=$fpr \
        "$root/contract/render-bootstrap.sh" testnet 9.8.7 "$hash2" "$lab/rendered" > "$lab/render.out"
    for f in install.sh install.ps1; do
        (( $(wc -c < "$lab/rendered/$f") <= 1000 ))
        if LC_ALL=C grep -q '[^ -~]' "$lab/rendered/$f"; then return 1; fi
        (( $(wc -l < "$lab/rendered/$f") == 0 ))
        grep -qF "$sha" "$lab/rendered/$f"
        grep -qF -- '781362887' "$lab/rendered/$f"
        # shellcheck disable=SC2016 # The literal script text.
        grep -qF 'https://github.com/AlgoNode/nodely-updater/releases/download/v$v' "$lab/rendered/$f"
    done
    [[ $(cat "$lab/rendered/nup-local.html") == "$hash2" ]]
    bash -n "$lab/rendered/install.sh"
    grep -qF "setBootstrap(uint64,byte[],byte[],byte[])void" "$lab/render.out"
    # The rendered scripts fit one vote and are stored as rendered.
    local escrow; escrow=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
    goal clerk send -f "$admin" -t "$escrow" -a 2000000 >/dev/null
    vote "$admin" "$(cat "$lab/rendered/install.sh")" "$(cat "$lab/rendered/install.ps1")" "$hash2"
    vote "$rest" "$(cat "$lab/rendered/install.sh")" "$(cat "$lab/rendered/install.ps1")" "$hash2"
    goal app box info --app-id "$app" -n str:install.sh | grep -qxF "Value: str:$(cat "$lab/rendered/install.sh")"
    goal app box info --app-id "$app" -n str:install.ps1 | grep -qxF "Value: str:$(cat "$lab/rendered/install.ps1")"
    # A signature by another key, and a tampered list, are refused.
    printf '%s  nodely-updater-9.8.7.tar.gz\n' "$hash1" > "$release/SHA256SUMS"
    if RENDER_RELEASE_DIR=$release RENDER_RELEASE_KEY=$lab/test-key.asc RENDER_RELEASE_FINGERPRINT=$fpr \
        "$root/contract/render-bootstrap.sh" testnet 9.8.7 "$hash2" "$lab/bad" 2> "$lab/render.err"; then return 1; fi
    grep -q 'lacks a good signature' "$lab/render.err"
    if RENDER_RELEASE_DIR=$release "$root/contract/render-bootstrap.sh" testnet 9.8.7 "$hash2" "$lab/bad" 2> "$lab/render.err"; then return 1; fi
    grep -q 'lacks a good signature' "$lab/render.err"
}

# The rendered install.sh itself, voted in and run through the documented command against a stand-in release:
# it downloads the pinned archive over https only, checks its SHA-256, and runs install-linux.sh with the user's
# options first and the pinned gate, creator, mirror, version, release base and digest last (the later value wins).
# A downloaded archive with another digest runs nothing.
rendered_installs() {
    local gpg=$lab/gnupg2 release=$lab/release2 src=$lab/src2 fake=$lab/fake fpr sha escrow tarball releases
    mkdir -m 700 "$gpg" "$release"
    mkdir -p "$src/nodely-updater-9.8.8" "$fake"
    # shellcheck disable=SC2016 # Written for the stand-in installer.
    printf '#!/bin/bash\nprintf "%%s\\n" "$@" > "$NUP_TEST_OUT"\n' > "$src/nodely-updater-9.8.8/install-linux.sh"
    tarball=$lab/nodely-updater-9.8.8.tar.gz
    tar -czf "$tarball" -C "$src" nodely-updater-9.8.8
    printf 'not the archive\n' > "$lab/tampered.tar.gz"
    sha=$(sha_hex < "$tarball")
    gpg --batch --homedir "$gpg" --quiet --passphrase '' --quick-gen-key 'NodeUp test release <test@invalid>' ed25519 sign never
    fpr=$(gpg --batch --homedir "$gpg" --with-colons --list-keys | awk -F: '/^fpr/{print $10; exit}')
    gpg --batch --homedir "$gpg" --armor --export "$fpr" > "$lab/test-key2.asc"
    printf '%s  nodely-updater-9.8.8.tar.gz\n' "$sha" > "$release/SHA256SUMS"
    gpg --batch --homedir "$gpg" --armor --detach-sign -o "$release/SHA256SUMS.asc" "$release/SHA256SUMS"
    RENDER_RELEASE_DIR=$release RENDER_RELEASE_KEY=$lab/test-key2.asc RENDER_RELEASE_FINGERPRINT=$fpr \
        "$root/contract/render-bootstrap.sh" testnet 9.8.8 "$hash1" "$lab/rendered2" > /dev/null
    escrow=$(goal app info --app-id "$app" | awk '/Application account:/{print $NF}')
    goal clerk send -f "$admin" -t "$escrow" -a 2000000 >/dev/null
    vote "$admin" "$(cat "$lab/rendered2/install.sh")" "$(cat "$lab/rendered2/install.ps1")" "$hash1"
    vote "$rest" "$(cat "$lab/rendered2/install.sh")" "$(cat "$lab/rendered2/install.ps1")" "$hash1"
    # Stand-ins: curl serves the archive (or FAKE_ARCHIVE) and logs its arguments; id reports root.
    cat > "$fake/curl" <<STUB
#!/bin/bash
printf '%s\n' "\$*" >> "$lab/curl.log"
while (( \$# > 1 )); do [[ \$1 == -o ]] && out=\$2; shift; done
cp "\${FAKE_ARCHIVE:-$tarball}" "\$out"
STUB
    printf '#!/bin/sh\nif [ "$1" = -u ]; then echo 0; else exec /usr/bin/id "$@"; fi\n' > "$fake/id"
    chmod +x "$fake/curl" "$fake/id"
    rm -f "$NUP_TEST_OUT" "$lab/curl.log"
    PATH=$fake:$PATH bash -c "$(unix_command "$app") -s -- --plan --app-id 1"
    releases=https://github.com/AlgoNode/nodely-updater/releases/download/v9.8.8
    [[ $(cat "$lab/curl.log") == "-qfsSL --proto =https --tlsv1.2 -o "*"/nodely-updater-9.8.8.tar.gz $releases/nodely-updater-9.8.8.tar.gz" ]]
    # shellcheck source=/dev/null
    source "$root/contract/bootstrap/testnet.env"
    [[ $(cat "$NUP_TEST_OUT") == "$(printf '%s\n' --plan --app-id 1 --app-id "$GATE" --creator "$CREATOR" --mirror "$MIRROR" \
        --version 9.8.8 --release-base "$releases" --archive-sha256 "$sha")" ]]
    rm -f "$NUP_TEST_OUT"
    if FAKE_ARCHIVE=$lab/tampered.tar.gz PATH=$fake:$PATH bash -c "$(unix_command "$app")" 2> "$lab/tamper.err"; then return 1; fi
    grep -q 'digest mismatch' "$lab/tamper.err"
    [[ ! -e $NUP_TEST_OUT ]]
}

# A program above 8,192 bytes charges its excess to the box budget of every group that runs it: a call with no box
# reference is refused before the program runs; one reference (any name; the box need not exist) covers it.
reference_rule() {
    if goal app method --from "$admin" --app-id "$app" --method 'checkIn()void' --fee 2000 > "$lab/deny" 2>&1; then return 1; fi
    grep -q 'read budget exceeded (363 > 0)' "$lab/deny"
    goal app method --from "$admin" --app-id "$app" --method 'checkIn()void' --box str:install.sh --fee 2000 > "$lab/result"
    # The gate as a foreign application only (here the registry's upgrade call) is charged too; with a reference
    # the registry's own check refuses it (no approved upgrade).
    registry_up() {
        goal app update --app-id "$delegation" --from "$anyone" --approval-prog "$root/contract/delegation/approval.teal" \
            --clear-prog "$root/contract/delegation/clear.teal" --app-arg str:upgrade --foreign-app "$app" --fee 2000 "$@"
    }
    if registry_up > "$lab/deny" 2>&1; then return 1; fi
    grep -q 'read budget exceeded (363 > 0)' "$lab/deny"
    if registry_up --box "$app,str:install.sh" > "$lab/deny" 2>&1; then return 1; fi
    if grep -q 'budget exceeded' "$lab/deny"; then cat "$lab/deny" >&2; return 1; fi
    grep -q 'logic eval error' "$lab/deny"
}

fixture_provenance
echo 'PASS the format 4 fixture is the format 4 program of 162293a with only the upgrade page bound raised from 3 to 7'
format4_to_5
echo 'PASS a format 4 gate refuses an 8-page upgrade and upgrades to format 5 at 4 extra pages; the sender carries the sizes'
# A pass-through sudo for the documented Unix command; the stub script writes NUP_TEST_OUT.
printf '#!/bin/sh\nexec "$@"\n' > "$lab/bin/sudo"; chmod +x "$lab/bin/sudo"
export NUP_TEST_OUT=$lab/ran
run_case 'a call of the 8,551-byte gate with no box reference is refused (read budget exceeded); one box reference covers it; a registry call naming the gate is charged the same' reference_rule
run_case 'setBootstrap refuses empty or over-1,000-byte scripts, a hash that is not 64 bytes, a stale sequence and a non-admin' arguments
run_case 'one vote of three writes nothing; the deciding vote is refused without the rent, then writes the three boxes and logs BootstrapChanged' decide
run_case 'a later decision with other lengths replaces all three boxes' replace
run_case 'README.md and the user guide carry the exact Unix and Windows commands' documented
run_case 'the documented Unix command runs the box script as root with the options after bash -s --' unix_runs
run_case 'a box value with a newline prints as b64: and the Unix command runs nothing' nonprintable_runs_nothing
run_case 'goal box info output for install.ps1 matches the fixture the Windows command test reads' windows_fixture
run_case 'render-bootstrap.sh renders printable one-line scripts under 1,000 bytes from a signed SHA256SUMS and refuses a bad signature' renders
run_case 'the rendered install.sh, run by the documented command, downloads the pinned archive over https, checks its digest and passes the pinned gate arguments after the user options; another archive runs nothing' rendered_installs
((failed == 0)) || { echo "$failed gate bootstrap case(s) failed" >&2; exit 1; }
echo "PASS $HOSTNAME: gate format 5 and the on-chain bootstrap"
