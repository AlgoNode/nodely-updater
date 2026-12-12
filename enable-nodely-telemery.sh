#!/bin/bash
# Keep the original spelling working for installed scripts.
set -eu
exec "$(dirname -- "$0")/enable-nodely-telemetry.sh" "$@"
