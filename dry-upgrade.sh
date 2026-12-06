#!/bin/bash
# A dedicated entry point with no argument path to apply, rollback or logging.
set -eu
if [[ $# != 1 || $1 == -* ]]; then
    echo "Usage: dry-upgrade.sh /absolute/path/to/node.json" >&2
    exit 2
fi
root=$(cd -P -- "$(dirname -- "$0")" && pwd)
exec "$root/updater.sh" preview "$1"
