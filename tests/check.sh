#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
shellcheck -x updater.sh release.sh install-scheduler.sh examples/launchd/register.sh dry-upgrade.sh enable-nodely-telemery.sh
bash tests/telemetry.sh
bash tests/scheduler-tools.sh
bash tests/package-policy.sh
bash tests/deb-service-scope.sh
bash tests/failures.sh
bash tests/key-rotation.sh
bash tests/sources.sh
bash tests/discovery.sh
bash tests/configure.sh
bash tests/gates.sh
bash tests/enrollment-scope.sh
pwsh -NoProfile -File tests/windows-logic.ps1
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
for name in approval clear; do
    goal clerk compile -o "$tmp/$name" "contract/$name.teal"
    field=approval-program; [[ $name == approval ]] || field=clear-state-program
    jq -er --arg k "$field" '.[$k]' tests/fixtures/programs.json | base64 -d | cmp - "$tmp/$name"
done
