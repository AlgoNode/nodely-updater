# shellcheck shell=bash
recovery_fixture() {
    mkdir -p "$lab/client" "$lab/interpose"
    cp -R "$root/lib" "$root/updater.sh" "$lab/client/"
    jq --arg g "$genesis" '.mainnet_recovery.genesis_hash=$g' "$root/release-sources.json" > "$lab/client/release-sources.json"
    updater=$lab/client/updater.sh; node_args+=(--mainnet-recovery)
    mapfile -t hosts < <(jq -r '.mainnet_recovery.algod_urls[]|sub("^https://";"")' "$root/release-sources.json")
    openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=nodeup-test' \
        -addext "subjectAltName=DNS:${hosts[0]},DNS:${hosts[1]}" -keyout "$lab/key.pem" -out "$lab/cert.pem" 2>/dev/null
    python3 "$root/tests/fixtures/algod-relay.py" "$lab" "$ALGORAND_DATA" primary & relays+=("$!")
    python3 "$root/tests/fixtures/algod-relay.py" "$lab" "$net/Secondary" secondary & relays+=("$!")
    for _ in {1..100}; do [[ ! -s $lab/primary.port || ! -s $lab/secondary.port ]] || break; sleep .1; done
    printf '%s\n' "${hosts[@]}" > "$lab/providers"
    cat "$ALGORAND_DATA/algod.pid" > "$lab/original-pid"
    # The diverge scenario loses local sync only after staging starts.
    if [[ $transition == diverge ]]; then touch "$lab/start-synced"; fi
    cat > "$lab/interpose/curl" <<'SH'
#!/bin/bash
set -eu
dir=${0%/interpose/curl}
mapfile -t hosts < "$dir/providers"
args=("$@"); out=''
for ((i=0;i<${#args[@]};i++)); do
    case ${args[i]} in
      -o) out=${args[i+1]} ;;
      "https://${hosts[0]}/"*) exec /usr/bin/curl --noproxy '*' --cacert "$dir/cert.pem" --connect-to "${hosts[0]}:443:127.0.0.1:$(cat "$dir/primary.port")" "${args[@]}";;
      "https://${hosts[1]}/"*) exec /usr/bin/curl --noproxy '*' --cacert "$dir/cert.pem" --connect-to "${hosts[1]}:443:127.0.0.1:$(cat "$dir/secondary.port")" "${args[@]}";;
      http://127.0.0.1:*/v2/status)
        if [[ -n $out && ( ! -e $dir/start-synced || -e $dir/diverge ) ]] && kill -0 "$(cat "$dir/original-pid")" 2>/dev/null; then
            /usr/bin/curl "${args[@]}"
            jq '."stopped-at-unsupported-round"=true' "$out" > "$out.changed"; mv "$out.changed" "$out"
            exit
        fi;;
    esac
done
exec /usr/bin/curl "${args[@]}"
SH
    chmod 755 "$lab/interpose/curl"
}
