#!/bin/bash
set -euo pipefail
export LC_ALL=C
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/lib/ledger.sh"
source "$root/lib/sources.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
policy=$root/release-sources.json
action=preview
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
# Every decision reads the fixture's ledger clock afresh.
eval "$(declare -f decision | sed '1s/^decision /fixture_decision /')"
decision() { date +%s > "$fixture_dir/clock"; fixture_decision "$@"; }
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
        # The header is as old as the case says when the decision starts (one clock for both recovery endpoints),
        # so a long run under load never turns stale.
        /v2/blocks/*) jq -n --argjson r "$r" --argjson t "$(( $(cat "$fixture_dir/clock" 2>/dev/null || date +%s) - age ))" '{block:{rnd:$r,ts:$t}}';;
        /v2/applications/1)
            local programs=$fixture_programs
            if [[ $source == "${recovery_endpoints[1]}" && -f $fixture_dir/second-programs ]]; then programs=$fixture_dir/second-programs; fi
            jq --slurpfile p "$programs" '{id:1,params:($p[0]+{creator:"fixture","global-state":.approved})}' "$view";;
        /v2/applications/2) jq --slurpfile v "$root/tests/fixtures/gates.json" '
            {id:2,params:((.registry_programs // $v[0].upgrades.registry_programs) + {"global-state":(.registry // [])})}' "$view";;
        /v2/ledger/supply) jq -n --argjson r "$r" '{current_round:$r,"online-stake":1000000000}';;
        # The releases listing: boxes of a name prefix at a pinned round, in two pages.
        /v2/applications/1/boxes\?include=values\&limit=1000\&round=*\&prefix=b64:*)
            local prefix page=0
            if [[ $route == *'&next='* ]]; then page=1; fi
            [[ $source == local && $route == *"&round=$r&"* ]] || die 'box listing off the local node or round'
            prefix=$(jq -rn --arg p "${route#*prefix=b64:}" '$p|split("&")[0]|gsub("%2B";"+")|gsub("%2F";"/")|gsub("%3D";"=")')
            jq .boxes "$view" | format_boxes "$fixture_programs" | jq --arg p "$prefix" --argjson r "$r" --argjson page "$page" '
                ($p|@base64d|explode[0]) as $first |
                [.[]|select(.app==1 and ((.name|@base64d|explode[0])==$first))] as $listed |
                (($listed|length)+1)/2|floor as $half |
                {round:$r,boxes:($listed[($page*$half):(if $page==0 then $half else ($listed|length) end)]|map({name,value}))} +
                (if $page==0 and ($listed|length)>1 then {"next-token":"page two"} else {} end)';;
        /v2/applications/*/box*)
            local boxes=.boxes app_id=${route#/v2/applications/}
            app_id=${app_id%%/*}
            if [[ $source == "${recovery_endpoints[1]}" && ( $second_fault == expiry || $second_fault == revoked ) ]]; then
                boxes=".faultBoxes.$second_fault"
            fi
            local programs=$fixture_programs
            if [[ $source == "${recovery_endpoints[1]}" && -f $fixture_dir/second-programs ]]; then programs=$fixture_dir/second-programs; fi
            # A box is served at the source's round (box_shift: the ledger moved on since the decision).
            jq "$boxes" "$view" | format_boxes "$programs" | jq --arg route "$route" --argjson app "$app_id" --argjson r "$((r+${box_shift:-0}))" '
                [.[]|select(.app==$app)] |
                [.[]|select((.name|@uri) as $name|$route|endswith("b64:"+$name))] |
                if length==0 then {} else first|{round:$r,name,value} end';;
        /v2/participation) jq .keys "$view";;
        /v2/accounts/*)
            local addr=${route#/v2/accounts/} fault=''
            addr=${addr%%\?*}
            if [[ $source == "${recovery_endpoints[1]}" ]]; then fault=$second_fault; fi
            jq --argjson amount "$fixture_balance" --arg a "$addr" --arg f "$fault" --arg status "$account_status" --slurpfile suspended "$root/tests/fixtures/suspended-account.json" '
              {address:$a,round:10,amount:(.balance // $amount),status:(.accountStatus // $status),participation:
                (if .accounts[$a] then .registration else null end)} as $info |
              (if $status=="Offline" and .accounts[$a] then $info+$suspended[0] else $info end) |
              if $f=="future" then .round+=1 elif $f=="partial" then del(.address) else . end' "$view";;
        /v2/status) jq -n --argjson r "$r" --argjson stopped "$stalled" --argjson catchup "$catchup" '{"last-round":$r,"catchup-time":$catchup,"time-since-last-round":0,"stopped-at-unsupported-round":$stopped}';;
        *) die "unexpected route $route";;
    esac > "$out"
}
# A gate outside the legacy pins (format 2) stores the vectors' boxes in its own
# layouts: a kind byte at 112 in the permit, flags, version and platform mask after
# the release binding, and a flags byte and one platform mask per digest in the proposal.
format_boxes() {
    local code
    code=$(jq -er '."approval-program"' "$1" | openssl base64 -A -d | openssl dgst -sha256 -r | cut -d' ' -f1)
    if jq -e --arg d "$code" 'to_entries|any(.key!="approval-program" and .value==$d)' "$root/lib/contract-pins.json" >/dev/null; then cat; return; fi
    python3 -c '
import base64, json, sys
boxes = json.load(sys.stdin)
for box in boxes:
    if box.get("app") != 1 or box.get("layout") == "tiers":
        continue
    name, value = bytearray(base64.b64decode(box["name"])), bytearray(base64.b64decode(box["value"]))
    if box["role"] == "permit" and len(value) > 112:
        value[112:112] = b"\0"
    elif box["role"] == "release" and len(value) == 64:
        value += bytes(25) + (1).to_bytes(8, "big")
    elif box["role"] == "proposal":
        name += b"\0"
        value += b"".join((1 << i).to_bytes(8, "big") for i in range((len(value) - 24) // 32))
    box["name"], box["value"] = base64.b64encode(name).decode(), base64.b64encode(value).decode()
json.dump(boxes, sys.stdout)'
}
# The shared upgradable gate fixture defaults to format 2 and is bound to its registry.
follow_chain() {
    jq --slurpfile v "$root/tests/fixtures/gates.json" '$v[0].upgrades as $u |
      . as $view | .approved += ($u.state|.Zm9ybWF0.uint=($view.format // .Zm9ybWF0.uint)|to_entries|map({key,value})) | .registry = ($u.registry|to_entries|map({key,value}))'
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
legacy_proposal_name=$(jq -r '.base.boxes[]|select(.role=="proposal").name|@uri' "$root/tests/fixtures/gates.json")
# A format 2 gate reads the proposal of flags 0.
proposal_name=$(jq -r '.base.boxes[]|select(.role=="proposal").name' "$root/tests/fixtures/gates.json" |
    { openssl base64 -A -d; printf '\0'; } | openssl base64 -A | jq -sRr @uri)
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
        if [[ $(jq -r .programs <<< "$item") != programs.json ]] && grep -Fq -e "b64:$proposal_name" -e "b64:$legacy_proposal_name" "$tmp/requests"; then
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

# Release tiers: permit kinds 0-3, the 97-byte release record, early records and the level record
# (tests/fixtures/gates.json "tiers"). Each case is read through the local node and both recovery endpoints.
tier_case() {
    python3 - "$root/tests/fixtures/gates.json" "$1" <<'PYTIER'
import base64, json, sys
fixture = json.load(open(sys.argv[1]))
case, tiers = json.loads(sys.argv[2]), fixture["tiers"]
base = fixture["base"]
base.update({k: case[k] for k in ("format", "balance") if k in case})
b64 = lambda raw: base64.b64encode(raw).decode()
fill = lambda byte: bytes.fromhex(byte * 32)
manifest, target = bytes.fromhex(tiers["manifest"]), bytes(32)
word = lambda n: n.to_bytes(8, "big")
version = word(5) + word(1) + word(2)
permit = next(box for box in base["boxes"] if box["role"] == "permit")
legacy = base64.b64decode(fixture["proposals"]["permit"])
if "immediate" in case:
    start = 4102444799  # Last second of a UTC hour. Immediate permits span the boundary.
    legacy = legacy[:144] + word(start) + word(start + case["immediate"]) + word(1000000) + legacy[168:]
boxes = [box for box in base["boxes"] if box["role"] == "grant"]
def add(name, value):
    boxes.append({"app": 1, "layout": "tiers", "name": b64(name), "value": b64(value)})
release, early = case.get("release"), case.get("early")
flags = release["flags"] if release else (early or {}).get("flags", 0)
binding = (fill(case["binding_id"]) if "binding_id" in case else bytes(32)) + manifest if case["kind"] == 1 else fill("22") + manifest
key = base64.b64decode(permit["name"])
grant = next(box for box in base["boxes"] if box["role"] == "grant")
# no_permit: the validator has no booking box; extra_grant: a second live grant (same record) under another ID.
# window: [start, end] of the booking (an ended one, for example).
if "window" in case:
    legacy = legacy[:144] + case["window"][0].to_bytes(8, "big") + case["window"][1].to_bytes(8, "big") + legacy[160:]
# permit_cycle: the cycle stored in the permit (by default the gate's cycle 0).
if "permit_cycle" in case:
    legacy = legacy[:104] + word(case["permit_cycle"]) + legacy[112:]
# grant_expiry: the expiry round of the grant; grant_revoked: the grant is no longer active.
if "grant_expiry" in case or case.get("grant_revoked"):
    record = bytearray(base64.b64decode(grant["value"]))
    if "grant_expiry" in case:
        record[96:104] = word(case["grant_expiry"])
    if case.get("grant_revoked"):
        record[104] = 0
    grant = dict(grant, value=b64(bytes(record)))
    boxes = [grant if box["name"] == grant["name"] else box for box in boxes]
if not case.get("no_permit"):
    add(key, legacy[:32] + binding + legacy[96:112] + bytes([case["kind"]]) + legacy[112:])
if case.get("extra_grant"):
    boxes.append(dict(grant, name=b64(fill(case["extra_grant"]))))
if release:
    add(b"t" + target, fill(release.get("id", "22")) + fill(release.get("manifest", "11")) + bytes([release["flags"]]) + version + word(release.get("mask", 16)))
if early:
    add(b"e" + target, fill(early.get("manifest", "11")) + bytes([early.get("flags", 0), early["vouch"], early.get("marks", 0)]) + word(early.get("gen", 1)))
add(b"p" + manifest + bytes([case.get("proposal_flags", flags)]), version + target + word(16))
# level: {level, platform, declined, last_id, last_version [a,b,c], last_cycle}; null removes the level record.
level = case.get("level", {})
if level is not None:
    add(b"l" + key, bytes([level.get("level", 2), level.get("platform", 4)]) + (fill(level["declined"]) if "declined" in level else bytes(32)) +
        (fill(level["last_id"]) if "last_id" in level else bytes(32)) + b"".join(word(v) for v in level.get("last_version", [0, 0, 0])) +
        word(level.get("last_cycle", 0)) + bytes([level.get("history", 0)]) + base64.b64decode(grant["name"]))
# running: the early record of the installed build (digest fill), with its marks.
if case.get("running"):
    run = case["running"]
    add(b"e" + fill(run["digest"]), fill("11") + bytes([5, 1, run.get("marks", 3)]) + word(1))
state = {"ZWFybHk=": 1, "YXR0ZXN0ZXJz": 1}
state.update({{"early": "ZWFybHk=", "attesters": "YXR0ZXN0ZXJz"}[k]: v for k, v in case.get("globals", {}).items()})
base["approved"] = [entry for entry in base["approved"] if entry["key"] != "Y3ljbGU="] + \
    [{"key": "Y3ljbGU=", "value": {"type": 2, "uint": case.get("cycle", 0)}}] + \
    [{"key": k, "value": {"type": 2, "uint": v}} for k, v in state.items()]
base["boxes"] = boxes
print(json.dumps(base))
PYTIER
}
while IFS= read -r item; do
    name=$(jq -r .name <<< "$item")
    tier_case "$item" | follow_chain > "$tmp/case"
    for local_stalled in false true; do
        mainnet_recovery=$local_stalled
        set +e
        ( set -e; fixture_programs=$tmp/upgraded-programs.json
          decision; printf '%s %s %s %s\n' "${target:-none}" "${booking_kind:-none}" "$release_flags" "$(cut -c1-2 "$tmp/level")"
          if [[ -n $target ]]; then check_proposal 5.1.2; fi ) > "$tmp/result" 2> "$tmp/error"
        rc=$?
        set -e
        read -r got_target got_kind got_flags got_level < "$tmp/result" || :
        case $(jq -r .expect <<< "$item") in
            target) (( rc == 0 )) && [[ $got_target == "$(printf '%064d' 0)" && $got_kind == "$(jq -r .kind <<< "$item")" &&
                $got_flags == "$(jq -r '(.release // .early // {}).flags // 0' <<< "$item")" && $got_level == 02 ]] ||
                die "tier case $name refused: $(cat "$tmp/result" "$tmp/error")";;
            closed) (( rc == 0 )) && [[ $got_target == none ]] || die "tier case $name accepted: $(cat "$tmp/result" "$tmp/error")";;
            error) (( rc != 0 )) || die "tier case $name accepted";;
            *) exit 1;;
        esac
        message=$(jq -r '.message // ""' <<< "$item")
        [[ -z $message ]] || grep -Fq -- "$message" "$tmp/error" || die "tier case $name: expected '$message', got: $(cat "$tmp/error")"
        if [[ $(jq -r '.silent // false' <<< "$item") == true ]] && grep -Fq 'Booking skipped' "$tmp/error"; then die "tier case $name: $(cat "$tmp/error")"; fi
    done
done < <(jq -c '.tiers.cases[]' "$root/tests/fixtures/gates.json")
# Both recovery endpoints must agree on the early record and on the level record.
local_stalled=true; mainnet_recovery=true
tier_case '{"kind":1,"early":{"vouch":1}}' | follow_chain > "$tmp/case"
tier_case '{"kind":1,"early":{"vouch":3}}' | follow_chain > "$tmp/second-view"
if ( fixture_programs=$tmp/upgraded-programs.json; decision ) > "$tmp/result" 2>&1; then die 'accepted disagreement on the early record'; fi
grep -Fq 'mainnet recovery endpoints disagree on validator authorization at round 10' "$tmp/result" || die "early disagreement: $(cat "$tmp/result")"
tier_case '{"kind":1,"early":{"vouch":1}}' | follow_chain | python3 -c 'import json,sys; c=json.load(sys.stdin); c["boxes"]=[b for b in c["boxes"] if not b["name"].startswith("bG")]; print(json.dumps(c))' > "$tmp/second-view"
if ( fixture_programs=$tmp/upgraded-programs.json; decision ) > "$tmp/result" 2>&1; then die 'accepted disagreement on the level record'; fi
grep -Fq 'mainnet recovery endpoints disagree on the level record at round 10' "$tmp/result" || die "level disagreement: $(cat "$tmp/result")"
rm "$tmp/second-view"
local_stalled=false; mainnet_recovery=false
echo "Release tier checks passed: $(jq -r '[.tiers.cases[].name]|join(", ")' "$root/tests/fixtures/gates.json")"

# Status lines: booking kind and flags, the automatic level (void when its grants are not the configured ones),
# the installed binary-only build and hosts that cannot verify binary-only releases.
(
    source "$root/lib/preview.sh"; source "$root/lib/telemetry.sh"
    report_line() { printf '%s\n' "$2"; }
    fixture_programs=$tmp/upgraded-programs.json; config=$tmp/profile.json; state=$tmp/status-state; bin=$tmp/status-bin
    mkdir -p "$state" "$bin"; printf 'binary-only build' > "$bin/algod"
    grant=$(jq -r '.base.boxes[]|select(.role=="grant").name' "$root/tests/fixtures/gates.json" | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n')
    status_lines() { tier_case "$1" | follow_chain > "$tmp/case"; jq -n --arg g "$2" '{delegation_grants:[$g]}' > "$config"; decision; report_tiers; }
    status_lines '{"kind":1,"early":{"vouch":1}}' "$grant" > "$tmp/lines"
    grep -Fxq 'Booking     early (1 of 1 vouches) · flags none' "$tmp/lines" && grep -Fxq 'Automatic upgrades: no-consensus' "$tmp/lines" &&
        ! grep -q 'binary-only' "$tmp/lines" || die "early status: $(cat "$tmp/lines")"
    status_lines '{"kind":2,"release":{"flags":5}}' "$(printf '%064d' 7)" > "$tmp/lines"
    grep -Fxq 'Booking     binary-only, acknowledged · flags critical,binary-only' "$tmp/lines" &&
        grep -Fxq 'Automatic upgrades: level void: run set-level' "$tmp/lines" || die "binary-only status: $(cat "$tmp/lines")"
    jq -n --arg t "$(hash_file "$bin/algod")" '{target:$t,version:"5.1.2",manifest:"m",binary_only:true}' > "$state/installed-release.json"
    status_lines '{"kind":3,"release":{"flags":1}}' "$grant" > "$tmp/lines"
    grep -Fxq 'Booking     automatic · flags critical' "$tmp/lines" && grep -Fxq 'Installed build is binary-only' "$tmp/lines" || die "automatic status: $(cat "$tmp/lines")"
    # shellcheck disable=SC2329 # Called by pinned_verification_problem.
    pinned_keyring() { echo "$tmp/missing.gpg"; }
    status_lines '{"kind":0,"release":{"flags":0}}' "$grant" > "$tmp/lines"
    grep -Fxq 'Binary-only releases: not verifiable here (the pinned Algorand keyring is missing)' "$tmp/lines" || die "unverifiable status: $(cat "$tmp/lines")"
    # The level record and the declined binary are shown without any booking (never booked, or after a decline,
    # a lower level or a cancel deleted the permit).
    status_lines '{"kind":0,"no_permit":true,"release":{"flags":0},"level":{"level":1,"declined":"33"}}' "$grant" > "$tmp/lines"
    grep -Fxq 'Automatic upgrades: critical' "$tmp/lines" && grep -Fxq "Declined binary: $(printf '3%.0s' {1..64})" "$tmp/lines" &&
        ! grep -q '^Booking' "$tmp/lines" || die "status without a booking: $(cat "$tmp/lines")"
    status_lines '{"kind":0,"no_permit":true,"release":{"flags":0},"level":null}' "$grant" > "$tmp/lines"
    grep -Fxq 'Automatic upgrades: manual' "$tmp/lines" || die "status without level or booking: $(cat "$tmp/lines")"
    # A blocked early booking cannot install, yet it holds the automatic slot until its window ends.
    status_lines '{"kind":1,"early":{"vouch":1,"marks":1}}' "$grant" > "$tmp/lines" 2> "$tmp/error"
    grep -q '^Your early booking cannot install and holds the automatic slot until the window end .* UTC; book the approved release with booking-request or cancel it$' "$tmp/lines" &&
        grep -Fxq 'Booking skipped: the early release is closed (blocked).' "$tmp/error" || die "held booking status: $(cat "$tmp/lines" "$tmp/error")"
    # A booking skipped for a stake above its booked share, or whose named grant was revoked, cannot install yet
    # holds the automatic slot all the same (bookAuto: 'manual booking pending').
    (
        fixture_balance=200000000
        status_lines '{"kind":0,"release":{"flags":1},"level":{"level":1}}' "$grant" > "$tmp/lines" 2> "$tmp/error"
        grep -q '^Your normal booking cannot install and holds the automatic slot until the window end .* UTC; book the approved release with booking-request or cancel it$' "$tmp/lines" &&
            grep -Fq 'Booking skipped: current stake exceeds the authorized share' "$tmp/error" || die "stake-skipped held status: $(cat "$tmp/lines" "$tmp/error")"
    )
    action=apply; status_lines '{"kind":2,"release":{"flags":5},"grant_revoked":true,"level":{"level":1}}' "$grant" > "$tmp/lines"; action=preview
    grep -q '^Your binary-only booking cannot install and holds the automatic slot until the window end .* UTC; book the approved release with booking-request or cancel it$' "$tmp/lines" ||
        die "revoked-grant held status: $(cat "$tmp/lines")"
    # bookAuto's refusals for every release: a level set on another platform, and grants that expire within 34000 rounds.
    (
        platform=linux; arch=amd64; adapter=archive
        status_lines '{"kind":0,"no_permit":true,"release":{"flags":1},"grant_expiry":100000,"level":{"level":1}}' "$grant" > "$tmp/lines"
        grep -Fxq 'Automatic upgrades: critical' "$tmp/lines" && ! grep -q '^Automatic upgrades: \(level set\|refused\)' "$tmp/lines" ||
            die "level without refusals: $(cat "$tmp/lines")"
        status_lines '{"kind":0,"no_permit":true,"release":{"flags":1},"grant_expiry":34009,"level":{"level":1,"platform":5}}' "$grant" > "$tmp/lines"
        grep -Fxq "Automatic upgrades: level set for platform bit 5, not this host's bit 4; run set-level here" "$tmp/lines" &&
            grep -Fxq "Automatic upgrades: refused, the level's grants expire before round 34010; renew them and run set-level" "$tmp/lines" ||
            die "level refusals: $(cat "$tmp/lines")"
    )
    # In mainnet recovery the gate state comes from the endpoints: the vouch threshold and the level are shown.
    # Nothing from earlier local decisions may stand in for the endpoints' replies.
    local_stalled=true; mainnet_recovery=true; gate_format=""; rm -f "$tmp/app" "$tmp/gate-program"
    status_lines '{"kind":1,"early":{"vouch":1}}' "$grant" > "$tmp/lines" 2>/dev/null
    grep -Fxq 'Booking     early (1 of 1 vouches) · flags none' "$tmp/lines" && grep -Fxq 'Automatic upgrades: no-consensus' "$tmp/lines" ||
        die "recovery early status: $(cat "$tmp/lines")"
    local_stalled=false; mainnet_recovery=false
    # The poll status records the booking kind, the flags and the running binary-only build; telemetry sends none of them.
    action=apply; poll_time=1; poll_phase=authorization; poll_target=''; poll_booking=early; poll_flags=1
    write_poll_status succeeded
    jq -e '.booking=="early" and .flags==1 and .running_binary_only==true' "$state/last-poll.json" >/dev/null || die "poll status: $(cat "$state/last-poll.json")"
    ! declare -f post_upgrade_event report_upgrade_events report_due_heartbeat | grep -Eq 'binary|booking_kind|poll_booking|flags' ||
        die 'telemetry gained a release tier field'
)
echo 'Release tier status checks passed'

# Requests the delegate signs (set-level, decline-release, booking-request) use the configured grants, with or
# without a booking box; a scheduled poll (apply) checks the grants its booking names.
(
    grant=$(jq -r '.base.boxes[]|select(.role=="grant").name' "$root/tests/fixtures/gates.json" | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n')
    fixture_programs=$tmp/upgraded-programs.json; config=$tmp/request-profile.json
    other=$(printf '0a%.0s' {1..32})
    for action in set-level decline-release booking-request apply; do
        jq -n --arg g "$grant" '{delegation_grants:[$g]}' > "$config"
        tier_case '{"kind":0,"no_permit":true,"release":{"flags":0},"level":null}' | follow_chain > "$tmp/case"
        decision
        if [[ $action == apply ]]; then [[ ! -s $tmp/enrolled ]] || die 'a poll without a booking enrolled'
        else read -r _ _ summary < "$tmp/enrolled"; [[ ${summary:0:64} == "$grant" ]] || die "$action without a booking: '$(cat "$tmp/enrolled")'"; fi
        # A booking names the old grant; the profile names a renewed one.
        jq -n --arg g "$other" '{delegation_grants:[$g]}' > "$config"
        tier_case '{"kind":0,"release":{"flags":0},"extra_grant":"0a"}' | follow_chain > "$tmp/case"
        decision
        read -r _ _ summary < "$tmp/enrolled"
        if [[ $action == apply ]]; then want=$grant; else want=$other; fi
        [[ ${summary:0:64} == "$want" ]] || die "$action used grant ${summary:0:64}, not $want"
    done
)
echo 'Request grant checks passed'

# releases: every state of a proposal row for this platform (linux-amd64-archive, bit 4), read in two pages at
# the decision round, with the level record of a validator that has no booking.
(
    source "$root/lib/preview.sh"; source "$root/lib/releases.sh"
    fixture_programs=$tmp/upgraded-programs.json; config=$tmp/releases-profile.json
    platform=linux; arch=amd64; adapter=archive; releases_all=false; releases_json=true
    grant=$(jq -r '.base.boxes[]|select(.role=="grant").name' "$root/tests/fixtures/gates.json" | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n')
    # shellcheck disable=SC2329 # Called by pinned_verification_problem.
    pinned_keyring() { echo "$tmp/missing.gpg"; }
    listing() {
        tier_case "$1" | follow_chain | python3 -c '
import base64, json, sys
case = json.load(sys.stdin)
fill = lambda b: bytes.fromhex(b * 32)
version = lambda *v: b"".join(n.to_bytes(8, "big") for n in v)
mask = (16).to_bytes(8, "big")
def add(name, value):
    case["boxes"].append({"app": 1, "layout": "tiers", "name": base64.b64encode(name).decode(), "value": base64.b64encode(value).decode()})
def proposal(m, flags, ver, d):
    add(b"p" + fill(m) + bytes([flags]), version(*ver) + fill(d) + mask)
def release(d, m, flags, ver, id="cc"):
    add(b"t" + fill(d), fill(id) + fill(m) + bytes([flags]) + version(*ver) + mask)
def early(d, m, flags, vouch, marks):
    add(b"e" + fill(d), fill(m) + bytes([flags, vouch, marks]) + (1).to_bytes(8, "big"))
proposal("a1", 0, (5, 2, 0), "d1"); release("d1", "a1", 0, (5, 2, 0))
proposal("a2", 5, (5, 2, 1), "d2"); release("d2", "a2", 5, (5, 2, 1))
proposal("a3", 1, (5, 1, 1), "d3"); release("d3", "a3", 1, (5, 1, 1))
proposal("a4", 0, (5, 3, 0), "d4"); proposal("a5", 3, (5, 3, 0), "d4"); release("d4", "a5", 3, (5, 3, 0))
proposal("a6", 5, (5, 4, 0), "d5"); early("d5", "a6", 5, 0, 3)
proposal("a7", 0, (5, 4, 1), "d6"); early("d6", "a7", 0, 1, 1)
proposal("a8", 1, (5, 5, 0), "d7"); early("d7", "a8", 1, 1, 0)
proposal("a9", 0, (5, 0, 1), "d8")
proposal("b1", 2, (5, 6, 0), "d9"); release("d9", "b1", 2, (5, 6, 0))
print(json.dumps(case))' > "$tmp/case"
    }
    row() { jq -c --arg d "$(printf "$1%.0s" {1..32})" '[.[]|select(.digest==$d)]|first|[.state,.declined,.automatic,.binary_only_verifiable,.booking_request]' "$tmp/rows"; }
    jq -n --arg g "$grant" '{delegation_grants:[$g]}' > "$config"
    # The grants outlive the gate's floor of 34000 rounds unless a row checks that refusal.
    listing '{"kind":0,"no_permit":true,"release":{"flags":1},"grant_expiry":100000,"level":{"level":1,"declined":"d1","last_id":"22","last_version":[5,1,2]}}'
    : > "$tmp/requests"; decision; list_releases > "$tmp/rows"
    base="updater.sh booking-request $(printf '%q' "$config")"
    unverifiable='no (the pinned Algorand keyring is missing)'
    while IFS='|' read -r digest want; do
        [[ $(row "$digest") == "$want" ]] || die "releases row $digest: $(row "$digest"), want $want"
    done <<ROWS
00|["approved","no","booked","-","$base --target $(printf '%064d' 0) --expiry ROUND --out FILE"]
d1|["approved","yes","no","-","$base --target $(printf 'd1%.0s' {1..32}) --expiry ROUND --out FILE"]
d2|["approved","no","yes","$unverifiable","not bookable here: binary-only releases are not verifiable (the pinned Algorand keyring is missing)"]
d3|["approved","no","no (older than your last automatic booking)","-","$base --target $(printf 'd3%.0s' {1..32}) --expiry ROUND --out FILE"]
d5|["proposed (binary-only, waiting for the majority)","no","no","$unverifiable","-"]
d6|["blocked","no","no","-","-"]
d7|["early 1 of 1","no","no","-","not bookable here: early releases need gpgv and the pinned Algorand keyring (the pinned Algorand keyring is missing)"]
ROWS
    [[ $(jq 'length' "$tmp/rows") == 10 && $(jq -c '[.[]|select(.digest==("d8"*32))]|length' "$tmp/rows") == 0 ]] || die "releases rows: $(cat "$tmp/rows")"
    grep -q '&next=' "$tmp/requests" || die 'releases did not follow the next token'
    # Both bundles of d4 are listed; the approved one is the flags-3 bundle.
    [[ $(jq -c '[.[]|select(.digest==("d4"*32))|[.flags,.state]]' "$tmp/rows") == '[[3,"approved"],[0,"superseded (approved with flags critical,consensus)"]]' ]] ||
        die "superseded rows: $(jq -c '[.[]|select(.digest==("d4"*32))]' "$tmp/rows")"
    # With gpgv and the pinned keyring here, an open early release offers its request on this signed platform.
    (
        # shellcheck disable=SC2329 # Called by pinned_verification_problem.
        pinned_keyring() { echo "$root/lib/algorand-keys.gpg"; }
        decision; list_releases > "$tmp/rows"
        [[ $(row d7 | jq -r '.[4]') == "$base --target $(printf 'd7%.0s' {1..32}) --early --manifest $(printf 'a8%.0s' {1..32}) --expiry ROUND --out FILE" ]] ||
            die "early request row: $(row d7)"
    )
    # Another validator's booking pending, and a void level.
    listing '{"kind":0,"release":{"flags":1},"grant_expiry":100000,"level":{"level":1}}'
    decision; list_releases > "$tmp/rows"
    [[ $(row d2 | jq -r '.[2]') == 'no (your pending booking)' ]] || die "pending booking row: $(row d2)"
    # A booking that cannot install here still holds the automatic slot (bookAuto: 'manual booking pending'): one
    # skipped for a stake above its booked share, and one whose named grant was revoked.
    (
        fixture_balance=200000000
        decision 2> "$tmp/error"; list_releases > "$tmp/rows"
        grep -Fq 'Booking skipped: current stake exceeds the authorized share' "$tmp/error" && [[ -z $target ]] &&
            [[ $(row d2 | jq -r '.[2]') == 'no (your pending booking)' ]] || die "stake-skipped booking row: $(row d2) $(cat "$tmp/error")"
    )
    listing '{"kind":0,"release":{"flags":1},"grant_revoked":true,"level":{"level":1}}'
    action=apply; decision; action=releases; list_releases > "$tmp/rows"
    [[ -z $target && $(row d2 | jq -r '.[2]') == 'no (your pending booking)' ]] || die "revoked-grant booking row: $(row d2)"
    # bookAuto's other refusals: the same version again in the same cycle only for a release that is not
    # binary-only, a level set on another platform, and grants that expire within 34000 rounds.
    while IFS='|' read -r case digest want; do
        listing "$case"; decision; list_releases > "$tmp/rows"
        [[ $(row "$digest" | jq -r '.[2]') == "$want" ]] || die "automatic $case row $digest: $(row "$digest")"
    done <<CASES
{"kind":0,"no_permit":true,"release":{"flags":1},"grant_expiry":100000,"level":{"level":3,"last_id":"ee","last_version":[5,2,1]}}|d2|no (same version already booked this cycle)
{"kind":0,"no_permit":true,"cycle":2,"release":{"flags":1},"grant_expiry":100000,"level":{"level":3,"last_id":"ee","last_version":[5,2,1]}}|d2|yes
{"kind":0,"no_permit":true,"release":{"flags":1},"grant_expiry":100000,"level":{"level":3,"last_id":"ee","last_version":[5,2,0]}}|d1|yes
{"format":3,"kind":0,"no_permit":true,"release":{"flags":1},"grant_expiry":100000,"level":{"level":3,"last_id":"ee","last_version":[5,2,0]}}|d1|no (same version already booked this cycle)
{"format":3,"kind":0,"no_permit":true,"release":{"flags":1},"grant_expiry":100000,"level":{"level":3,"history":7,"last_id":"ee","last_version":[5,2,0]}}|d1|yes
{"format":3,"kind":3,"cycle":2,"release":{"flags":1},"grant_expiry":100000,"level":{"level":3,"history":4,"last_id":"22","last_version":[5,1,2]}}|d1|no (automatic booking pending)
{"format":3,"kind":3,"cycle":2,"release":{"flags":1},"grant_expiry":100000,"level":{"level":3,"history":4,"last_id":"22","last_version":[5,2,0]}}|d1|yes
{"kind":0,"no_permit":true,"release":{"flags":1},"grant_expiry":100000,"level":{"level":1,"platform":5}}|d2|no (level set for platform bit 5; run set-level here)
{"kind":0,"no_permit":true,"release":{"flags":1},"grant_expiry":34009,"level":{"level":1}}|d2|no (grants expire too soon)
{"kind":0,"no_permit":true,"release":{"flags":1},"grant_expiry":34010,"level":{"level":1}}|d2|yes
CASES
    # Level 2 (no-consensus): critical releases and every release without a consensus upgrade. Approved releases of
    # flags 0 (d1), 1 (d3) and 3 (d4) are booked automatically; flags 2 (d9, a consensus upgrade only) is not.
    listing '{"kind":0,"no_permit":true,"release":{"flags":1},"grant_expiry":100000,"level":{"level":2}}'
    decision; list_releases > "$tmp/rows"
    while IFS='|' read -r digest flags want; do
        got=$(jq -r --arg d "$(printf "$digest%.0s" {1..32})" --argjson f "$flags" '[.[]|select(.digest==$d and .flags==$f)]|first|.automatic' "$tmp/rows")
        [[ $got == "$want" ]] || die "level 2 row $digest flags $flags: $got, want $want"
    done <<LEVEL2
d1|0|yes
d3|1|yes
d9|2|no
d4|3|yes
LEVEL2
    jq -n '{delegation_grants:[("0a"*32)]}' > "$config"
    decision; list_releases > "$tmp/rows"
    [[ $(row d2 | jq -r '.[2]') == 'no (level void)' ]] || die "void level row: $(row d2)"
)
echo 'Releases list checks passed'

# Same version: an installed binary-only build may be replaced by the same version's majority-approved public
# build (normal or automatic booking), on archive and FUNC installations only.
(
    source "$root/lib/install.sh"
    state=$tmp/same; mkdir -p "$state"; old=$(printf 'a%.0s' {1..64})
    # shellcheck disable=SC2329 # A read after the decision would be at another round: the rule must not make one.
    box_read() { echo 'read a box after the decision' >&2; return 2; }
    while IFS='|' read -r name adapter receipt marks release_flags booking_kind expect; do
        rm -f "$state/installed-release.json"
        case $receipt in
            binary) jq -n --arg t "$old" '{target:$t,version:"5.1.2",manifest:"m",binary_only:true}' > "$state/installed-release.json";;
            public) jq -n --arg t "$old" '{target:$t,version:"5.1.2",manifest:"m",binary_only:false}' > "$state/installed-release.json";;
            other) jq -n '{target:("b"*64),version:"5.1.2",manifest:"m",binary_only:true}' > "$state/installed-release.json";;
            link) jq -n --arg t "$old" '{target:$t,binary_only:true}' > "$tmp/receipt"; ln -s "$tmp/receipt" "$state/installed-release.json";;
        esac
        printf '%s' "$(printf '1%.0s' {1..64})0001${marks}0000000000000001" > "$tmp/running-early"
        set +e
        ( set -e; same_version_replacement ) > "$tmp/result" 2>&1
        rc=$?
        set -e
        case $expect in
            allowed) (( rc == 0 )) || die "same-version case $name refused: $(cat "$tmp/result")";;
            refused) (( rc != 0 )) && [[ ! -s $tmp/result ]] || die "same-version case $name: $(cat "$tmp/result")";;
            package) (( rc != 0 )) && grep -Fxq 'same-version replacement needs a newer package version' "$tmp/result" || die "same-version case $name: $(cat "$tmp/result")";;
        esac
    done <<'CASES'
archive_public_build|archive|binary|03|1|0|allowed
func_automatic_public_build|func|binary|02|0|3|allowed
deb_package|deb|binary|03|1|0|package
rpm_package|rpm|binary|03|1|3|package
brew_package|brew|binary|03|0|0|package
no_receipt|archive|none|03|1|0|refused
receipt_of_public_build|archive|public|03|1|0|refused
receipt_of_another_daemon|archive|other|03|1|0|refused
linked_receipt|archive|link|03|1|0|refused
running_digest_not_marked|archive|binary|01|1|0|refused
new_release_binary_only|archive|binary|03|5|2|refused
early_booking|archive|binary|03|1|1|refused
acknowledged_kind|archive|binary|03|1|2|refused
binary_only_automatic|archive|binary|03|5|3|refused
binary_only_func_automatic|func|binary|02|4|3|refused
binary_only_normal|archive|binary|03|5|0|refused
CASES
)
# The early record of the running build is read by the decision inside its round bracket, from the local node
# or from both recovery endpoints, so a block that lands afterwards (or a stalled local node) changes nothing.
(
    source "$root/lib/install.sh"
    fixture_programs=$tmp/upgraded-programs.json; state=$tmp/same-ledger; mkdir -p "$state"; old=$(printf 'a%.0s' {1..64})
    jq -n --arg t "$old" '{target:$t,version:"5.1.2",manifest:"m",binary_only:true}' > "$state/installed-release.json"
    adapter=archive
    for local_stalled in false true; do
        mainnet_recovery=$local_stalled
        tier_case '{"kind":3,"release":{"flags":1},"running":{"digest":"aa","marks":3}}' | follow_chain > "$tmp/case"
        box_shift=0; decision; box_shift=1
        [[ $booking_kind == 3 ]] && same_version_replacement || die "same-version replacement refused after the ledger moved (stalled $local_stalled)"
        box_shift=0
        tier_case '{"kind":3,"release":{"flags":1},"running":{"digest":"aa","marks":1}}' | follow_chain > "$tmp/case"
        decision
        if same_version_replacement; then die "same-version replacement without the binary-only mark (stalled $local_stalled)"; fi
    done
    # Both recovery endpoints must agree on that record.
    tier_case '{"kind":3,"release":{"flags":1},"running":{"digest":"aa","marks":3}}' | follow_chain > "$tmp/case"
    tier_case '{"kind":3,"release":{"flags":1},"running":{"digest":"aa","marks":1}}' | follow_chain > "$tmp/second-view"
    if ( decision ) > "$tmp/result" 2>&1; then die 'accepted disagreement on the running early record'; fi
    grep -Fq "mainnet recovery endpoints disagree on the running build's early record at round 10" "$tmp/result" || die "running early disagreement: $(cat "$tmp/result")"
    rm "$tmp/second-view"
)
local_stalled=false; mainnet_recovery=false
echo 'Same-version replacement checks passed'

# One rule for the installation, booking-request and preview: which releases need the pinned Algorand signature
# and which need the GitHub release record. Local policy marks the signed platforms, so an early entry
# without .signature is not exempt.
(
    platform=linux; arch=amd64; adapter=archive
    item() { jq -n --argjson s "$1" --arg u "$2" '{version:"5.1.2",urls:[$u]} + (if $s then {signature:{sha256:("3"*64)}} else {} end)' > "$tmp/item"; }
    linux=https://github.com/algorand/go-algorand/releases/download/v5.1.2-stable/node_stable_linux-amd64_5.1.2.tar.gz
    while IFS='|' read -r flags kind signed url want_reason want_record; do
        item "$signed" "$url"; release_checks "$flags" "$kind"
        [[ $pinned_reason == "$want_reason" && $record_source == "$want_record" ]] ||
            die "release checks flags $flags kind $kind signed $signed: '$pinned_reason' '$record_source'"
    done <<CHECKS
5|2|true|$linux|binary-only release|
5|3|true|$linux|binary-only release|
5|0|true|$linux|binary-only release|
1|1|true|$linux|early release|github
0|1|false|$linux|early release|github
0|0|true|$linux||
3|3|false|$linux||
CHECKS
    # The darwin per-architecture fallback assets carry no signature; the universal archive does.
    platform=darwin; arch=arm64
    item false https://github.com/algorand/go-algorand/releases/download/v5.1.2-stable/node_stable_darwin-arm64_5.1.2.tar.gz; release_checks 0 1
    [[ -z $pinned_reason && $record_source == github ]] || die "darwin per-architecture early release: '$pinned_reason'"
    item false https://github.com/algorand/go-algorand/releases/download/v5.1.2-stable/node_stable_darwin-universal_5.1.2.tar.gz; release_checks 0 1
    [[ $pinned_reason == 'early release' ]] || die "darwin universal early release: '$pinned_reason'"
    # An early entry with its signature removed is refused before any download.
    platform=linux; arch=amd64
    item false "$linux"; release_checks 0 1
    if ( pinned_ready "$pinned_reason" ) > "$tmp/result" 2>&1; then die 'accepted an unsigned early entry on a signed platform'; fi
    grep -Fxq 'early release needs an Algorand signature' "$tmp/result" || die "unsigned early entry: $(cat "$tmp/result")"
    # Preview refuses it as well once the manifest is cached; without the manifest only gpgv and the keyring count.
    source "$root/lib/preview.sh"
    if ( preview_pinned_refusal cached ) > "$tmp/result" 2>&1; then die 'preview accepted an unsigned early entry on a signed platform'; fi
    grep -Fxq 'early release needs an Algorand signature' "$tmp/result" || die "preview of an unsigned early entry: $(cat "$tmp/result")"
    ( preview_pinned_refusal uncached ) > "$tmp/result" 2>&1 || die "preview without the manifest: $(cat "$tmp/result")"
    item true "$linux"; ( preview_pinned_refusal cached ) > "$tmp/result" 2>&1 || die "preview of a signed early entry: $(cat "$tmp/result")"
)
echo 'Release check rule passed'

# A stop inside verify_booking_release, which shadows tmp with its scratch subdirectory, still removes the whole
# temporary directory of the run (its account, app and box reads).
mkdir "$tmp/leak"
if TMPDIR=$tmp/leak bash -c 'set -euo pipefail
    eval "$(awk "/^cleanup\\(\\) \\{\$/,/^tmp=\\\$\\(mktemp -d\\)/" "$1/updater.sh")"
    source "$1/lib/booking-request.sh"
    die() { echo "Stopped: $*" >&2; exit 1; }
    state=$tmp/state; config=/dev/null; booking_target=x
    echo account > "$tmp/account"
    fetch() { die "manifest unavailable"; }
    verify_booking_release m 0 p' _ "$root" 2> "$tmp/result"; then die 'verify_booking_release did not stop'; fi
grep -Fxq 'Stopped: manifest unavailable' "$tmp/result" && [[ -z $(ls -A "$tmp/leak") ]] || die "a stopped booking-request left $(ls -A "$tmp/leak"): $(cat "$tmp/result")"
echo 'Temporary directory checks passed'

# A binary-only booking at a terminal prints the BINARY ONLY warning and goes on only after the typed word yes.
if command -v script >/dev/null; then
    for reply in yes no y ''; do
        printf '%s\n' "$reply" | script -qec "bash -c 'source \"$root/lib/booking-request.sh\"; die() { echo \"Stopped: \$*\"; exit 1; }; terminal=true; binary_only_acknowledgement && echo ACKNOWLEDGED'" /dev/null > "$tmp/ack" 2>&1 || :
        grep -Fq 'BINARY ONLY: the source code of this critical release is not public yet; Algorand-signed; approved by the admin majority' "$tmp/ack" &&
            grep -Fq 'Type yes to book it:' "$tmp/ack" || die "binary-only prompt for '$reply': $(cat "$tmp/ack")"
        if [[ $reply == yes ]]; then grep -Fq ACKNOWLEDGED "$tmp/ack" || die "yes did not proceed: $(cat "$tmp/ack")"
        else grep -Fq 'Stopped: booking cancelled' "$tmp/ack" && ! grep -Fq ACKNOWLEDGED "$tmp/ack" || die "'$reply' did not cancel: $(cat "$tmp/ack")"; fi
    done
    echo 'Binary-only acknowledgement checks passed'
fi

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
$off_host|2|2|2
$off_host|3|2|refused
$off_host|2|1|refused
$off_host|2|4|2
$off_host|2|5|2
$off_host|2|6|refused
$(jq -c '(.[]|select(.key=="Zm9ybWF0").value.uint)=2' <<< "$off_host")|2|2|refused
$(jq -c '(.[]|select(.key=="Z2F0ZQ==").value.uint)=0' <<< "$off_host")|2|2|refused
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
for operation in apply check scheduler-preflight enroll booking-request set-level decline-release; do
    if (action=$operation; decision) > "$tmp/refusal" 2>&1; then die "$operation accepted remote authority"; fi
    grep -Fq 'Authorization requires a synced local node' "$tmp/refusal"
done
if grep -q '^https:' "$tmp/requests"; then die 'authorization contacted public endpoint'; fi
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
# The 120-second rule at its edge: 121 seconds is stale, 100 is not.
local_age=121
if (decision) > "$tmp/result" 2>&1; then die 'accepted a header 121 seconds old'; fi
grep -Fq 'stale ledger' "$tmp/result"
local_age=100; decision; local_age=300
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
