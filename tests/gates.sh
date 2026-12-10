#!/bin/bash
set -euo pipefail
export LC_ALL=C
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/lib/ledger.sh"
source "$root/lib/sources.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
policy=$root/release-sources.json
die() { echo "$*" >&2; exit 1; }
(
    source "$root/lib/delegation.sh"
    api() { cp "$root/tests/fixtures/reti-pool-display.json" "$2"; }
    [[ $(delegation_pool_number 100 2 10 "$tmp/pool") == 3 ]]
    for input in '101 2 10' '100 1 10' '100 2 11'; do
        read -r pool validator registry <<< "$input"
        if delegation_pool_number "$pool" "$validator" "$registry" "$tmp/pool"; then exit 1; fi
    done
    api() { return 1; }
    if delegation_pool_number 100 2 10 "$tmp/pool"; then exit 1; fi
    exit 0
)
source_paths windows-amd64-func 5.1.1
while IFS= read -r item; do
    echo "$item" > "$tmp/item"
    if ( check_source_urls "$tmp/item" ) 2>/dev/null; then result=true; else result=false; fi
    [[ $result == "$(jq -r .allowed "$tmp/item")" ]]
done < <(jq -c '.[]' "$root/tests/fixtures/source-urls.json")
hash_file() { openssl dgst -sha256 -r "$1" | cut -d' ' -f1; }
hex64() { [[ $1 =~ ^[0-9a-f]{64}$ ]]; }
hex_b64() { printf '%s' "$1" | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n'; }
app=1; creator=fixture
genesis=fixture-genesis
recovery_endpoints=(https://first.example https://second.example)
first_offline=false; second_fault=; local_catchup=0; account_status=Online
local_stalled=false; public_stalled=false; local_age=0; remote_genesis=$genesis
api() { fixture_api local "$@"; }
public_api() { fixture_api "$recovery_endpoint" "$@"; }
fixture_dir=$tmp
fixture_programs=$root/tests/fixtures/v051-programs.json
fixture_balance=500000
fixture_ts=$(date +%s)
fixture_api() {
    local source=$1 route=$2 out=$3 r=10 stalled=$local_stalled age=$local_age network=$genesis
    echo "$source $route" >> "$fixture_dir/requests"
    if [[ $source != local ]]; then
        [[ $route != /v2/participation ]] || die 'participation requested remotely'
        stalled=$public_stalled; age=0; network=$remote_genesis
    elif [[ $stalled == true ]]; then r=5; fi
    local hash catchup=0
    if [[ $source == local ]]; then catchup=$local_catchup; fi
    if [[ $source == "${recovery_endpoints[0]}" && $first_offline == true ]]; then die 'first endpoint unavailable'; fi
    hash=$(printf 'A%.0s' {1..52})
    if [[ $source == "${recovery_endpoints[1]}" ]]; then
        case $second_fault in
            offline) die 'second endpoint unavailable';;
            hash) hash=${hash/A/B};;
            round) r=11;;
        esac
    fi
    local view="$fixture_dir/case"
    if [[ $source == "${recovery_endpoints[1]}" && -f $fixture_dir/second-view ]]; then view="$fixture_dir/second-view"; fi
    case $route in
        /v2/blocks/*/hash) jq -n --arg hash "$hash" '{blockHash:$hash}';;
        /versions) jq -n --arg g "$network" '{genesis_hash_b64:$g,build:{major:5,minor:0,build_number:5,channel:"stable"}}';;
        /v2/blocks/*) jq -n --argjson r "$r" --argjson t "$(($fixture_ts-age))" '{block:{rnd:$r,ts:$t}}';;
        /v2/applications/1)
            local programs=$fixture_programs
            if [[ $source == "${recovery_endpoints[1]}" && -f $fixture_dir/second-programs ]]; then programs=$fixture_dir/second-programs; fi
            jq --slurpfile p "$programs" '{id:1,params:($p[0]+{creator:"fixture","global-state":.approved})}' "$view";;
        /v2/applications/2) jq --slurpfile v "$root/tests/fixtures/gates.json" '
            {id:2,params:((.registry_programs // $v[0].upgrades.registry_programs) + {"global-state":(.registry // [])})}' "$view";;
        /v2/ledger/supply) jq -n --argjson r "$r" '{current_round:$r,"online-stake":1000000000}';;
        /v2/applications/*/box*)
            local boxes=.boxes app_id=${route#/v2/applications/}
            app_id=${app_id%%/*}
            if [[ $source == "${recovery_endpoints[1]}" && ( $second_fault == expiry || $second_fault == revoked ) ]]; then
                boxes=".faultBoxes.$second_fault"
            fi
            jq --arg route "$route" --argjson app "$app_id" "$boxes"' |
                [.[]|select(.app==$app)] |
                [.[]|select((.name|@uri) as $name|$route|endswith("b64:"+$name))] |
                if length==0 then {} else first|{round:10,name,value} end' "$view";;
        /v2/participation) jq .keys "$view";;
        /v2/accounts/*)
            local addr=${route#/v2/accounts/} fault=''
            addr=${addr%%\?*}
            if [[ $source == "${recovery_endpoints[1]}" ]]; then fault=$second_fault; fi
            jq --argjson amount "$fixture_balance" --arg a "$addr" --arg f "$fault" --arg status "$account_status" --slurpfile suspended "$root/tests/fixtures/suspended-account.json" '
              {address:$a,round:10,amount:$amount,status:(.accountStatus // $status),participation:
                (if .accounts[$a] then .registration else null end)} as $info |
              (if $status=="Offline" and .accounts[$a] then $info+$suspended[0] else $info end) |
              if $f=="future" then .round+=1 elif $f=="partial" then del(.address) else . end' "$view";;
        /v2/status) jq -n --argjson r "$r" --argjson stopped "$stalled" --argjson catchup "$catchup" '{"last-round":$r,"catchup-time":$catchup,"time-since-last-round":0,"stopped-at-unsupported-round":$stopped}';;
        *) die "unexpected route $route";;
    esac > "$out"
}
# The current program is upgradable: it reports interface 1 and is bound to its registry.
follow_chain() {
    jq --slurpfile v "$root/tests/fixtures/gates.json" '$v[0].upgrades as $u |
      .approved += ($u.state|to_entries|map({key,value})) | .registry = ($u.registry|to_entries|map({key,value}))'
}
while IFS= read -r item; do
    echo "$item" > "$tmp/case"
    # Preserve errexit inside decision (conditional functions suppress it in Bash).
    for local_stalled in false true; do
        mainnet_recovery=$local_stalled
        set +e
        ( set -e; decision; echo "$target" ) > "$tmp/result" 2> "$tmp/error"
        rc=$?
        if (( rc != 0 )) && [[ $(jq -r .expect "$tmp/case") != error ]]; then cat "$tmp/error" >&2; fi
        set -e
        case $(jq -r .expect "$tmp/case") in
            target) [[ $rc == 0 && $(cat "$tmp/result") == "$(printf '%064d' 0)" ]];;
            closed) [[ $rc == 0 && -z $(cat "$tmp/result") ]];;
            error) [[ $rc != 0 ]]; grep -Fiq "$(jq -er .error "$tmp/case")" "$tmp/error";;
            *) exit 1;;
        esac
    done
    local_stalled=false
done < <(jq -c '.base as $b | .cases[] | $b+.' "$root/tests/fixtures/gates.json")
echo 'Shared gate vectors passed'

# Check the strict activation threshold at single-microAlgo precision, for the current and the live v0.5.2 program.
for programs in programs v052-programs; do (
    fixture_programs=$root/tests/fixtures/$programs.json
    python3 - "$root/tests/fixtures/gates.json" "$fixture_ts" > "$tmp/case" <<'PYCASE'
import base64, json, struct, sys
with open(sys.argv[1]) as source:
    case = json.load(source)["base"]
start = (int(sys.argv[2]) // 3600 + 1) * 3600
box = next(box for box in case["boxes"] if box["role"] == "permit")
data = bytearray(base64.b64decode(box["value"]))
data[144:168] = struct.pack(">QQQ", start, start + 300, 1000500)
box["value"] = base64.b64encode(data).decode()
print(json.dumps(case))
PYCASE
    follow_chain < "$tmp/case" > "$tmp/case.next" && mv "$tmp/case.next" "$tmp/case"
    fixture_balance=499999
    decision
    [[ $target == "$(printf '%064d' 0)" ]]
    fixture_balance=500000
    decision 2>"$tmp/error"
    [[ -z $target ]]
    grep -Fq 'reaches or exceeds the small-validator threshold' "$tmp/error"
); done

# The current program installs only a binary listed in the proposal for the manifest version.
proposal_name=$(jq -r '.base.boxes[]|select(.role=="proposal").name|@uri' "$root/tests/fixtures/gates.json")
while IFS= read -r item; do
    jq --argjson c "$item" '.proposals.permit as $permit | .base | (.boxes[]|select(.role=="permit")).value=$permit |
      if ($c|has("proposal")|not) then . elif $c.proposal==null then .boxes|=map(select(.role!="proposal"))
      else (.boxes[]|select(.role=="proposal")).value=$c.proposal end' "$root/tests/fixtures/gates.json" | follow_chain > "$tmp/case"
    for local_stalled in false true; do
        mainnet_recovery=$local_stalled; : > "$tmp/requests"
        set +e
        ( set -e; fixture_programs=$root/tests/fixtures/$(jq -r .programs <<< "$item")
          decision; [[ $target == "$(printf '%064d' 0)" ]]; check_proposal "$(jq -r .version <<< "$item")" ) > "$tmp/result" 2> "$tmp/error"
        rc=$?
        set -e
        case $(jq -r .expect <<< "$item") in
            pass) (( rc == 0 )) || die "rejected proposal case $(jq -r .name <<< "$item"): $(cat "$tmp/error")";;
            error) if (( rc == 0 )) || ! grep -Fxq "$(jq -er .error <<< "$item")" "$tmp/error"; then
                die "accepted proposal case $(jq -r .name <<< "$item")"; fi;;
            *) exit 1;;
        esac
        if [[ $(jq -r .programs <<< "$item") != programs.json ]] && grep -Fq "b64:$proposal_name" "$tmp/requests"; then
            die "older program read a proposal box"
        fi
    done
    # Both recovery endpoints must agree on the proposal.
    if [[ $(jq -r .name <<< "$item") == listed ]]; then
        jq --slurpfile v "$root/tests/fixtures/gates.json" '(.boxes[]|select(.role=="proposal")).value=
          ($v[0].proposals.cases[]|select(.name=="listed_after_other_binary").proposal)' "$tmp/case" > "$tmp/second-view"
        local_stalled=true; mainnet_recovery=true
        if ( fixture_programs=$root/tests/fixtures/programs.json; decision ) > "$tmp/result" 2>&1; then die 'accepted disagreement on the proposal'; fi
        grep -Fq 'disagree on validator authorization' "$tmp/result" || die "proposal disagreement: $(cat "$tmp/result")"
        rm "$tmp/second-view"
    fi
done < <(jq -c '.proposals.cases[]' "$root/tests/fixtures/gates.json")
local_stalled=false; mainnet_recovery=false
echo 'Release proposal checks passed'

# Follow the chain: a gate outside the legacy pins is read by its interface
# number ("format"), and its pending upgrade decisions are reported.
jq '.upgrades.programs' "$root/tests/fixtures/gates.json" > "$tmp/upgraded-programs.json"
jq '.upgrades.changed_programs' "$root/tests/fixtures/gates.json" > "$tmp/changed-programs.json"
upgrade_case() {
    jq --argjson c "$1" '
      def patch($set): reduce ($set|to_entries[]) as $e (.;
        map(select(.key!=$e.key)) + (if $e.value==null then [] else [{key:$e.key,value:$e.value}] end));
      .upgrades as $u | .proposals.permit as $permit | .base |
      (.boxes[]|select(.role=="permit")).value=$permit |
      .approved |= patch($u.state + ($c.state // {})) |
      .registry = ([] | patch($u.registry + ($c.registry // {})))' "$root/tests/fixtures/gates.json"
}
upgrade_programs() {
    local name
    name=$(jq -r '.programs // ""' <<< "$1")
    if [[ -n $name ]]; then printf '%s\n' "$root/tests/fixtures/$name"; else printf '%s\n' "$tmp/upgraded-programs.json"; fi
}
while IFS= read -r item; do
    name=$(jq -r .name <<< "$item")
    upgrade_case "$item" > "$tmp/case"
    jq -r '.lines[]?' <<< "$item" > "$tmp/expected-lines"
    for local_stalled in false true; do
        mainnet_recovery=$local_stalled; : > "$tmp/requests"; rm -f "$tmp/modes"
        set +e
        ( set -e; fixture_programs=$(upgrade_programs "$item")
          decision; [[ $target == "$(printf '%064d' 0)" ]]; check_proposal
          if [[ $local_stalled == false ]]; then printf '%s %s\n' "$count_calendar" "$proposals" > "$tmp/modes"; fi
          upgrade_lines > "$tmp/lines" ) > "$tmp/result" 2> "$tmp/error"
        rc=$?
        set -e
        case $(jq -r .expect <<< "$item") in
            pass)
                (( rc == 0 )) || die "rejected upgrade case $name: $(cat "$tmp/error")"
                cmp -s "$tmp/expected-lines" "$tmp/lines" || die "upgrade case $name printed: $(cat "$tmp/lines")"
                if [[ $local_stalled == false ]]; then
                    [[ $(cat "$tmp/modes") == "$(jq -r '"\(.calendar) \(.proposals)"' <<< "$item")" ]] || die "upgrade case $name modes: $(cat "$tmp/modes")"
                fi
                if [[ $(jq -r .proposals <<< "$item") == true ]]; then
                    grep -Fq "b64:$proposal_name" "$tmp/requests" || die "upgrade case $name skipped the proposal box"
                    grep -Eq ' /v2/applications/2$' "$tmp/requests" || die "upgrade case $name skipped the registry binding"
                elif grep -Eq ' /v2/applications/2$' "$tmp/requests"; then die "legacy case $name read the registry"; fi;;
            error)
                if (( rc == 0 )) || ! grep -Fq "$(jq -er .error <<< "$item")" "$tmp/error"; then
                    die "accepted upgrade case $name: $(cat "$tmp/error")"
                fi
                # An unknown interface stops before any other gate or account state is read.
                if [[ $(jq -er .error <<< "$item") == 'unrecognized contract' ]] &&
                    grep -Eq '/v2/accounts/|/box|/v2/applications/2$' "$tmp/requests"; then
                    die "upgrade case $name read state after an unknown interface"
                fi;;
            *) exit 1;;
        esac
    done
done < <(jq -c '.upgrades.cases[]' "$root/tests/fixtures/gates.json")
local_stalled=false; mainnet_recovery=false

# Both recovery endpoints must report the same program and the same pending decisions.
upgrade_case '{"name":"agree"}' > "$tmp/case"
local_stalled=true; mainnet_recovery=true
cp "$tmp/changed-programs.json" "$tmp/second-programs"
if ( fixture_programs=$tmp/upgraded-programs.json; decision ) > "$tmp/result" 2>&1; then die 'accepted disagreement on the gate program'; fi
grep -Fq 'mainnet recovery endpoints disagree on the gate program at round 10' "$tmp/result" || die "program disagreement: $(cat "$tmp/result")"
rm "$tmp/second-programs"
upgrade_case "$(jq -c '.upgrades.cases[]|select(.name=="pending_gate")' "$root/tests/fixtures/gates.json")" > "$tmp/second-view"
if ( fixture_programs=$tmp/upgraded-programs.json; decision ) > "$tmp/result" 2>&1; then die 'accepted disagreement on pending upgrades'; fi
grep -Fq 'mainnet recovery endpoints disagree on pending upgrades at round 10' "$tmp/result" || die "pending disagreement: $(cat "$tmp/result")"
rm "$tmp/second-view"
local_stalled=false; mainnet_recovery=false

# The program seen at the first decision must hold for every staging re-read.
(
    fixture_programs=$tmp/upgraded-programs.json
    decision
    selected=$target; ticket=$binding; previous=$version
    cut -f1-7 "$tmp/gates" > "$tmp/staged-consent"; cp "$tmp/gate-program" "$tmp/staged-program"
    wait_for_staged_booking
    # A registry upgrade between the first decision and the stop also ends the pass.
    cp "$tmp/case" "$tmp/case.staged"
    jq --slurpfile v "$root/tests/fixtures/gates.json" '.registry_programs=$v[0].upgrades.changed_registry_programs' "$tmp/case.staged" > "$tmp/case"
    if ( wait_for_staged_booking ) > "$tmp/result" 2>&1; then die 'accepted a registry program change during staging'; fi
    grep -Fxq 'gate program changed during this pass; the next pass starts fresh' "$tmp/result" || die "registry staging change: $(cat "$tmp/result")"
    cp "$tmp/case.staged" "$tmp/case"
    wait_for_staged_booking
    fixture_programs=$tmp/changed-programs.json
    if ( wait_for_staged_booking ) > "$tmp/result" 2>&1; then die 'accepted a program change during staging'; fi
    grep -Fxq 'gate program changed during this pass; the next pass starts fresh' "$tmp/result" || die "staging change: $(cat "$tmp/result")"
)
echo 'Follow-the-chain gate checks passed'

# Enrollment and revocation accept pinned registries, or an upgraded registry
# bound to the profile's gate with a known interface number.
(
    source "$root/lib/delegation.sh"
    mkdir -p "$tmp/pins/lib" "$tmp/enroll"
    for program in pinned immutable v050 upgraded clear other-clear; do printf '%s registry' "$program" > "$tmp/pins/$program"; done
    jq -n --arg a "$(hash_file "$tmp/pins/pinned")" --arg i "$(hash_file "$tmp/pins/immutable")" --arg o "$(hash_file "$tmp/pins/v050")" \
        --arg c "$(hash_file "$tmp/pins/clear")" \
        '{"approval-program":$a,"immutable-approval-program":$i,"v0.5.0-approval-program":$o,"clear-state-program":$c}' > "$tmp/pins/lib/delegation-pins.json"
    root=$tmp/pins
    # shellcheck disable=SC2329 # Called by delegation_registry.
    api() { if [[ $1 == /v2/applications/2 ]]; then cp "$tmp/registry-response" "$2"; else cp "$tmp/gate-response" "$2"; fi; }
    gate_response() {
        jq -n --argjson d "$1" --argjson f "$2" '{id:7,params:{"global-state":[{key:"ZGVsZWdhdGlvbg==",value:{type:2,uint:$d}},
            {key:"Zm9ybWF0",value:{type:2,uint:$f}}]}}' > "$tmp/gate-response"
    }
    registry_case() {
        jq -n --arg a "$(openssl base64 -A < "$tmp/pins/$1")" --arg c "$(openssl base64 -A < "$tmp/pins/$2")" --argjson g "$3" '
          {id:2,params:{"approval-program":$a,"clear-state-program":$c,"global-state":$g}}' > "$tmp/registry-response"
    }
    bound='[{"key":"Z2F0ZQ==","value":{"type":2,"uint":1}},{"key":"Zm9ybWF0","value":{"type":2,"uint":1}},{"key":"ZG9uZQ==","value":{"type":2,"uint":0}}]'
    app=1
    while IFS='|' read -r approval clear_program state expect; do
        registry_case "$approval" "$clear_program" "$state"
        set +e
        ( set -e; delegation_registry 2 "$tmp/enroll"; echo "$delegation_request_version" ) > "$tmp/result" 2>&1
        rc=$?
        set -e
        if [[ $expect == refused ]]; then
            (( rc != 0 )) && grep -Fxq 'unrecognized delegation registry program' "$tmp/result" || die "accepted registry $approval $state"
        else
            (( rc == 0 )) && [[ $(cat "$tmp/result") == "$expect" ]] || die "registry $approval $state: $(cat "$tmp/result")"
        fi
    done <<REGISTRIES
pinned|clear|[]|2
immutable|clear|[]|2
v050|clear|[]|1
v050|other-clear|[]|refused
pinned|other-clear|[]|refused
upgraded|other-clear|$bound|2
upgraded|clear|$(jq -c '(.[]|select(.key=="Z2F0ZQ==").value.uint)=7' <<< "$bound")|refused
upgraded|clear|$(jq -c '(.[]|select(.key=="Zm9ybWF0").value.uint)=2' <<< "$bound")|refused
upgraded|clear|$(jq -c 'map(select(.key!="Zm9ybWF0"))' <<< "$bound")|refused
upgraded|clear|$(jq -c 'map(select(.key!="Z2F0ZQ=="))' <<< "$bound")|refused
REGISTRIES
    # Off-host (no profile gate) an upgraded registry is followed through its own
    # gate when the binding holds both ways and both formats are known.
    unset app
    off_host=$(jq -c '(.[]|select(.key=="Z2F0ZQ==").value.uint)=7' <<< "$bound")
    while IFS='|' read -r state delegation gate_format expect; do
        registry_case upgraded clear "$state"; gate_response "$delegation" "$gate_format"
        set +e
        ( set -e; delegation_registry 2 "$tmp/enroll"; echo "$delegation_request_version" ) > "$tmp/result" 2>&1
        rc=$?
        set -e
        if [[ $expect == refused ]]; then
            (( rc != 0 )) && grep -Fxq 'unrecognized delegation registry program' "$tmp/result" || die "off-host accepted $state $delegation $gate_format"
        else
            (( rc == 0 )) && [[ $(cat "$tmp/result") == "$expect" ]] || die "off-host $state $delegation $gate_format: $(cat "$tmp/result")"
        fi
    done <<OFFHOST
$off_host|2|1|2
$off_host|3|1|refused
$off_host|2|2|refused
$(jq -c '(.[]|select(.key=="Zm9ybWF0").value.uint)=2' <<< "$off_host")|2|1|refused
$(jq -c '(.[]|select(.key=="Z2F0ZQ==").value.uint)=0' <<< "$off_host")|2|1|refused
OFFHOST
    exit 0
)
echo 'Delegation registry program checks passed'

# Pending decisions reach the poll status and one telemetry event each.
(
    source "$root/lib/telemetry.sh"
    state=$tmp/telemetry-state; mkdir -m 700 "$state"
    action=apply; report_git_hash=fixture; poll_time=1; poll_phase=authorization; poll_target=''
    # shellcheck disable=SC2329 # Called by report_upgrade_events.
    updater_events_network() { echo testnet-v1.0; }
    # shellcheck disable=SC2329 # Called by report_upgrade_events.
    telemetry_source() { telemetry_scope=instance; telemetry_file=$tmp/logging.config; }
    # shellcheck disable=SC2329 # Called by report_upgrade_events.
    post_upgrade_event() {
        [[ $2 != "${failing_kind:-}" ]] || return 1
        printf '%s %s %s\n' "$1" "$2" "$report_target" >> "$tmp/events"
    }
    gate_hash=$(printf '1%.0s' {1..64}); registry_hash=$(printf '2%.0s' {1..64}); zero_hash=$(printf '%064d' 0)
    : > "$tmp/events"
    printf 'gate\t%s\t4102444800\nrenounce\t%s\t4102444800\n' "$gate_hash" "$zero_hash" > "$tmp/upgrades"
    report_upgrade_events; report_upgrade_events
    [[ $(wc -l < "$tmp/events") -eq 2 ]] && grep -Fxq "UpgradePending gate $gate_hash" "$tmp/events" &&
        grep -Fxq "UpgradePending renounce $zero_hash" "$tmp/events" || die "pending upgrade events: $(cat "$tmp/events")"
    # A delivery that fails is not marked, so the next poll sends it again.
    printf 'registry\t%s\t4102444800\n' "$registry_hash" >> "$tmp/upgrades"
    failing_kind=registry; report_upgrade_events; failing_kind=''
    [[ $(wc -l < "$tmp/events") -eq 2 ]] && ! grep -Fq "registry $registry_hash" "$state/last-reported-upgrades" ||
        die "failed delivery marked: $(cat "$state/last-reported-upgrades")"
    report_upgrade_events
    [[ $(wc -l < "$tmp/events") -eq 3 ]] && grep -Fxq "UpgradePending registry $registry_hash" "$tmp/events" || die "new decision event: $(cat "$tmp/events")"
    # check never reports.
    action=check; printf 'gate\t%s\t4102444800\n' "$(printf '3%.0s' {1..64})" > "$tmp/check-upgrades"
    cp "$tmp/upgrades" "$tmp/apply-upgrades"; cp "$tmp/check-upgrades" "$tmp/upgrades"
    report_upgrade_events; action=apply; cp "$tmp/apply-upgrades" "$tmp/upgrades"
    [[ $(wc -l < "$tmp/events") -eq 3 ]] || die "check reported a pending upgrade: $(cat "$tmp/events")"
    # The poll status lists the first decision's list, kept as poll-upgrades.
    cp "$tmp/upgrades" "$tmp/poll-upgrades"; : > "$tmp/upgrades"
    write_poll_status succeeded
    jq -e --arg g "$gate_hash" --arg r "$registry_hash" --arg z "$zero_hash" '.pending_upgrades==[
        {kind:"gate",program:$g,ready:4102444800},{kind:"renounce",program:$z,ready:4102444800},
        {kind:"registry",program:$r,ready:4102444800}]' "$state/last-poll.json" >/dev/null || die "poll status: $(cat "$state/last-poll.json")"
    : > "$tmp/poll-upgrades"; write_poll_status succeeded
    jq -e 'has("pending_upgrades")|not' "$state/last-poll.json" >/dev/null || die 'poll status kept old upgrades'
)
rm -f "$tmp/upgrades" "$tmp/poll-upgrades"
echo 'Pending upgrade reporting checks passed'

jq '.base' "$root/tests/fixtures/gates.json" > "$tmp/case"
: > "$tmp/requests"
mainnet_recovery=true; decision
if grep -q '^https:' "$tmp/requests"; then die 'healthy node used public endpoint'; fi
local_catchup=100; account_status=Offline
decision
[[ $target == "$(printf '%064d' 0)" ]]
for origin in "${recovery_endpoints[@]}"; do grep -Fq "$origin /v2/accounts/" "$tmp/requests"; done
# Retained voting metadata on a suspended account cannot supply local keys or a missing gate.
for missing in accounts keys; do
    jq --arg field "$missing" '.base | if $field=="keys" then .keys=[] else .accounts={} end' "$root/tests/fixtures/gates.json" > "$tmp/case"
    decision
    [[ -z $target ]]
done
jq '.base' "$root/tests/fixtures/gates.json" > "$tmp/case"
# Both snapshots must be in flight before either provider releases its response.
# This reproduces a common round that closes before serial reads could finish.
(
    # shellcheck disable=SC2329 # Called by both snapshot workers in decision.
    public_api() {
        local mine=first peer=second i
        if [[ $1 == /versions ]]; then
            if [[ $recovery_endpoint == "${recovery_endpoints[1]}" ]]; then mine=second; peer=first; fi
            : > "$fixture_dir/$mine-started"
            for ((i=0;i<100;i++)); do
                [[ ! -f $fixture_dir/$peer-started ]] || break
                sleep 0.1
            done
            [[ -f $fixture_dir/$peer-started ]] || die 'missed common provider window'
        fi
        fixture_api "$recovery_endpoint" "$@"
    }
    decision
    [[ $target == "$(printf '%064d' 0)" ]]
)
first_offline=true
if (decision) > "$tmp/result" 2>&1; then die 'accepted unavailable first endpoint'; fi
grep -Fq 'first endpoint unavailable' "$tmp/result"
first_offline=false; local_catchup=0; account_status=Online
local_stalled=true
: > "$tmp/requests"; decision
[[ $local_round == 5 && $round == 10 && $version == 5.0.5 && $target == "$(printf '%064d' 0)" ]]
for origin in "${recovery_endpoints[@]}"; do
    grep -Fxq "$origin /v2/applications/1" "$tmp/requests"
    grep -Fq "$origin /v2/accounts/" "$tmp/requests"
done
for second_fault in offline round hash expiry revoked future partial; do
    if (decision) > "$tmp/result" 2>&1; then die "accepted second endpoint fault: $second_fault"; fi
    case $second_fault in
        offline) grep -Fq 'unavailable' "$tmp/result";;
        partial) grep -Fq 'invalid ledger participation' "$tmp/result";;
        round|future) grep -Fq 'consistent ledger round' "$tmp/result";;
        *) grep -Fq 'endpoints disagree' "$tmp/result";;
    esac
done
second_fault=
for change in account target binding registration cycle; do
    jq '.base | .keys += [(.keys[0] | .address=("B"*58)), (.keys[0] | .key."vote-participation-key"=.key."selection-participation-key")]' "$root/tests/fixtures/gates.json" > "$tmp/case"
    jq --arg change "$change" '
      .keys[0].address as $a | .keys[1].address as $b |
      if $change=="account" then .accounts[$b]=.accounts[$a] | del(.accounts[$a])
      elif $change=="cycle" then (.approved[]|select(.key=="Y3ljbGU=").value.uint)=2
      elif $change=="registration" then .registration."vote-participation-key"=.registration."selection-participation-key"
      else .boxes=.faultBoxes[$change] end' "$tmp/case" > "$tmp/second-view"
    if (decision) > "$tmp/result" 2>&1; then die "accepted disagreement on $change"; fi
    reason=authorization
    if [[ $change == registration || $change == account ]]; then reason=registration; fi
    if [[ $change == cycle ]]; then grep -Fq 'disagree on the governance cycle' "$tmp/result"
    else grep -Fq "disagree on validator $reason" "$tmp/result"; fi
done
rm "$tmp/second-view"
grep -Fxq 'local /v2/participation' "$tmp/requests"
if grep -Eq '^local /v2/(applications|accounts)/' "$tmp/requests"; then die 'mixed ledger sources'; fi
jq '.base + (.cases[]|select(.name=="revoked"))' "$root/tests/fixtures/gates.json" > "$tmp/case"
decision
[[ -z $target ]]
local_stalled=false; local_age=300
decision
mainnet_recovery=false; : > "$tmp/requests"
if (decision) > "$tmp/result" 2>&1; then die 'recovery enabled by default'; fi
grep -Fq 'stale ledger' "$tmp/result"
if grep -q '^https:' "$tmp/requests"; then die 'public request with recovery disabled'; fi
mainnet_recovery=true; public_stalled=true
if (decision) > "$tmp/result" 2>&1; then die 'public stalled ledger accepted'; fi
grep -Fq 'public recovery ledger is stale or behind the node' "$tmp/result"
public_stalled=false; remote_genesis=other
if (decision) > "$tmp/result" 2>&1; then die 'public genesis mismatch accepted'; fi
grep -Fq 'unexpected public network' "$tmp/result"
: > "$tmp/requests"
if (read_synced_round) > "$tmp/result" 2>&1; then die 'post-install health used public ledger'; fi
grep -Fq 'stale ledger' "$tmp/result"
if grep -q '^https:' "$tmp/requests"; then die 'public request during health check'; fi

# Exercise the real transport without making a network request.
(
    source "$root/lib/ledger.sh"
    curl() {
        [[ " $* " == *" --proto =https "* && ${!#} == "$recovery_endpoint/v2/status" ]] || return 1
        for arg; do case $arg in --header|-H|--location|-L) return 1;; esac; done
        printf 200
    }
    for recovery_endpoint in "${recovery_endpoints[@]}"; do public_api /v2/status "$tmp/test-response"; done
)
echo 'Mainnet recovery ledger checks passed'


# Check both clocks against one receipt. Past and future authorizations for the
# same release cannot be joined into a wider effective window.
printf 't\tb\ta\t90\t300\t600\tr\n' > "$tmp/windows"
booking_open 300 300 "$tmp/windows"
booking_open 599 599 "$tmp/windows"
for clocks in '299 300' '300 299' '600 599' '599 600'; do
    read -r wall header <<< "$clocks"
    if booking_open "$wall" "$header" "$tmp/windows"; then die "accepted out-of-window clocks $clocks"; fi
done
printf 't\tb\ta\t90\t900\t1200\tr\n' >> "$tmp/windows"
if booking_open 950 550 "$tmp/windows"; then die 'combined two separate booking windows'; fi
echo 'Booking clock boundary checks passed'
