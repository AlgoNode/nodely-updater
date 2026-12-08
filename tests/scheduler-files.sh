#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/../lib/scheduler-files.sh"
die() { echo "$*" >&2; exit 1; }
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
printf 'interval=1\nconstant\nconstant\ntimeout=10\n' > "$d/base"
sed 's/interval=1/interval=3/' "$d/base" > "$d/live"
sed 's/timeout=10/timeout=100/' "$d/base" > "$d/new"
scheduler_stage "$d/live" "$d/base" "$d/new" "$d/output"
grep -Fxq interval=3 "$d/output"; grep -Fxq timeout=100 "$d/output"
sed 's/interval=1/interval=5/' "$d/base" > "$d/new"
if (scheduler_stage "$d/live" "$d/base" "$d/new" "$d/output") 2>"$d/error"; then exit 1; fi
grep -Fq 'conflicting scheduler edits' "$d/error"
scheduler_remove "$d/live" "$d/base"
grep -Fxq interval=3 "$d"/live.saved.*
echo 'PASS scheduler refresh preserves distinct edits, refuses overlaps, saves customized definitions on removal'

# Plist editors reformat the entire file. Compare the parsed dictionaries.
cat > "$d/inputs" <<'JSON'
{"Label":"qa","EnvironmentVariables":{"PATH":"/qa","HOME":"/operator"},"Nice":3}
{"Label":"qa","EnvironmentVariables":{"PATH":"/qa","HOME":"/old"},"KeepAlive":true}
{"Label":"qa","EnvironmentVariables":{"PATH":"/qa/bin","HOME":"/old"},"KeepAlive":true}
JSON
scheduler_merge_plist "$d/inputs" > "$d/result"
jq -e '.=={"Label":"qa","EnvironmentVariables":{"PATH":"/qa/bin","HOME":"/operator"},"Nice":3}' "$d/result" >/dev/null
printf '%s\n' '{"ProgramArguments":["a"]}' '{"ProgramArguments":["b"]}' '{"ProgramArguments":["c"]}' > "$d/inputs"
if scheduler_merge_plist "$d/inputs" > "$d/result" 2> "$d/error"; then exit 1; fi
grep -Fq 'conflicting launchd settings' "$d/error"
echo 'PASS launchd dictionary refresh preserves custom values and explicit deletions and refuses conflicting actions'
