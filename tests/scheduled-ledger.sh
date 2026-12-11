#!/bin/bash
# Without arguments, a systemd user timer runs the whole suite through updater.sh apply.
# With "proposals", the release proposal cases run through updater.sh check without systemd.
set -Eeuo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
mode=${1:-suite}
[[ $mode == suite || $mode == proposals ]] || exit 2
lab=$(mktemp -d)
if [[ $mode == suite ]]; then dir=${XDG_RUNTIME_DIR:?}/systemd/user; fi
name=nodeup-ledger-${lab##*.}
cleanup() {
    if [[ $mode == suite ]]; then
        systemctl --user stop "$name.timer" "$name.service" >/dev/null 2>&1 || :
        rm -f "$dir/$name.timer" "$dir/$name.service" "$dir/$name.service.d/goal.conf"
        rmdir "$dir/$name.service.d" 2>/dev/null || :
        systemctl --user daemon-reload
    fi
    if [[ -n ${server:-} ]]; then kill "$server" 2>/dev/null || :; fi
    rm -rf "$lab"
}
trap cleanup EXIT
mkdir -p "$lab/bin" "$lab/data"
cp "$(command -v python3)" "$lab/bin/algod"
mapfile -t hosts < <(jq -r '.mainnet_recovery.algod_urls[]|sub("^https://";"")' "$root/release-sources.json")
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=nodeup-test' -addext "subjectAltName=DNS:${hosts[0]},DNS:${hosts[1]}" -keyout "$lab/key.pem" -out "$lab/cert.pem" 2>/dev/null
echo fixture > "$lab/data/algod.admin.token"
"$lab/bin/algod" "$root/tests/scheduled-ledger.py" serve "$lab" & server=$!
for _ in {1..100}; do [[ ! -s $lab/data/algod.net ]] || break; sleep .1; done
cat > "$lab/bin/curl" <<SH
#!/bin/bash
for arg in "\$@"; do case \$arg in
  https://tel.4160.nodely.io/*)
    # Updater events stay on this host: record the body and answer 202.
    body=''; previous=''
    for value in "\$@"; do [[ \$previous != --data ]] || body=\$value; previous=\$value; done
    printf '%s\\n' "\$body" >> "$lab/telemetry-posts"; printf 202; exit 0;;
  https://${hosts[0]}/*) exec /usr/bin/curl --noproxy '*' --cacert "$lab/cert.pem" --connect-to "${hosts[0]}:443:127.0.0.1:$(cat "$lab/first.port")" "\$@";;
  https://${hosts[1]}/*) exec /usr/bin/curl --noproxy '*' --cacert "$lab/cert.pem" --connect-to "${hosts[1]}:443:127.0.0.1:$(cat "$lab/second.port")" "\$@";;
esac; done
exec /usr/bin/curl "\$@"
SH
chmod 755 "$lab/bin/curl"
if [[ -n ${NODEUP_TEST_ARCHIVE:-} ]]; then
    artifact=$(realpath "$NODEUP_TEST_ARCHIVE")
    case $(uname -m) in x86_64) arch=amd64;; aarch64) arch=arm64;; *) exit 2;; esac
    url=https://github.com/algorand/go-algorand/releases/download/v5.1.1-stable/${artifact##*/}
    "$root/release.sh" "$artifact" --version 5.1.1 --platform "linux-$arch-archive" --url "$url" --output "$lab/catalog"
    printf '%s\n' "$artifact" > "$lab/artifact-path"
    cat > "$lab/bin/df" <<'SH'
#!/bin/bash
set -eu
dir=${0%/bin/df}
case "$(jq -r .fault "$dir/case"):${!#}" in
  "staging-space:$dir/state/work"|"install-space:$dir/bin") printf '%s\n' 'fixture 100 99 1 99% /';;
  *) exec /usr/bin/df "$@";;
esac
SH
    chmod 755 "$lab/bin/df"
fi
jq -n --slurpfile cases "$root/tests/fixtures/gates.json" --argjson ts "$(date +%s)" '{vector:$cases[0].base,fault:"",time:$ts,stalled:false}' > "$lab/case"
"$root/updater.sh" configure --controller goal --data-dir "$lab/data" --state-dir "$lab/state" --creator "$(printf 'A%.0s' {1..58})" --app-id 1 --genesis-hash "$(jq -r .mainnet_recovery.genesis_hash "$root/release-sources.json")" --mirror https://fixture.invalid > "$lab/base.json"
if [[ $mode == proposals ]]; then PATH=$lab/bin:$PATH python3 "$root/tests/scheduled-ledger.py" proposals "$lab"; exit 0; fi
mkdir -p "$dir/$name.service.d"
sed -e "s|^ExecStart=.*|ExecStart=/usr/bin/python3 $root/tests/scheduled-ledger.py suite $lab|" -e "s|^Environment=PATH=|Environment=PATH=$lab/bin:|" "$root/examples/systemd/nodely-updater.service" > "$dir/$name.service"
cp "$root/examples/systemd/goal-controller.conf" "$dir/$name.service.d/goal.conf"
cp "$root/examples/systemd/nodely-updater.timer" "$dir/$name.timer"
systemctl --user daemon-reload; systemctl --user start "$name.timer"
for _ in {1..900}; do
    journalctl --user -u "$name.service" -o cat --no-pager > "$lab/log"
    if grep -Fq 'SCHEDULED LEDGER SUITE PASSED' "$lab/log"; then cat "$lab/log"; exit 0; fi
    if systemctl --user is-failed --quiet "$name.service"; then cat "$lab/log"; exit 1; fi
    sleep 1
done
cat "$lab/log"; exit 1
