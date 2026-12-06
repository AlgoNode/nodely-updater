#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/lib/install.sh"
source "$root/lib/telemetry.sh"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
data=$t/node; mkdir "$data"; os=$(uname -s); pid=$$
echo '{"Enable":false,"URI":"https://other.invalid","Password":"old-provider-token","GUID":"existing","MinLogLevel":3}' > "$data/logging.config"
[[ $(telemetry_status) == disabled* ]]
bash "$root/lib/write-telemetry.sh" "$data" anon "$(directory_id "$data")"
grep -q 'Nodely enabled (anonymous name)' <<< "$(telemetry_status)"
jq -e '.GUID=="existing" and .MinLogLevel==3 and (has("Password")|not)' "$data/logging.config" >/dev/null
bash "$root/lib/write-telemetry.sh" "$data" @MyNode "$(directory_id "$data")"
grep -q 'Nodely enabled (public name)' <<< "$(telemetry_status)"
mv "$data/logging.config" "$t/neighbor"; ln -s "$t/neighbor" "$data/logging.config"
if bash "$root/lib/write-telemetry.sh" "$data" anon "$(directory_id "$data")"; then exit 1; fi
jq -e '.Name=="@MyNode"' "$t/neighbor" >/dev/null
echo 'PASS anonymous and public telemetry, GUID and config preservation, unrelated endpoint credentials removed, linked sibling refused'
