#!/bin/bash
# Isolate the systemd registrar and all host paths, including the saved baselines.
set -euo pipefail
root=$(cd -P -- "$(dirname -- "$0")/.." && pwd)
lab=$(mktemp -d)
trap 'rm -rf -- "$lab"' EXIT
mkdir "$lab/bin" "$lab/lib" "$lab/live" "$lab/examples" "$lab/default" "$lab/blue"
cp -R "$root/examples/systemd" "$lab/examples/"
cp "$root/lib/scheduler-files.sh" "$lab/lib/"
cat > "$lab/updater.sh" <<'STUB'
if [[ ${BASH_SOURCE[0]} != "$0" ]]; then
    trusted_path() { [[ $1 == "$lab"* ]]; }
    require_tools() { :; }
    return
fi
case $1 in
    scheduler-installed|scheduler-preflight) :;;
    *) exit 2;;
esac
STUB
chmod +x "$lab/updater.sh"
cat > "$lab/lib/terminal.sh" <<'STUB'
use_terminal() { :; }
terminal_line() { :; }
terminal_error() { echo "$*" >&2; exit 1; }
STUB
cat > "$lab/bin/systemctl" <<'STUB'
#!/bin/bash
echo "$*" >> "$lab/calls"
case $1 in --version) echo 'systemd 252';; show) echo inactive;; esac
STUB
chmod +x "$lab/bin/systemctl"
export lab PATH="$lab/bin:$PATH"
# shellcheck disable=SC2016
sed -e '/^\[\[ \$EUID == 0 /d' -e "s|/etc/systemd/system|$lab/live|g" \
    -e "s|/var/lib/nodely-updater-scheduler|$lab/managed|g" "$root/install-scheduler.sh" > "$lab/install-scheduler.sh"
register() { bash "$lab/install-scheduler.sh" "$@"; }
for name in default blue; do echo '{"adapter":"deb","controller":"systemd"}' > "$lab/$name/node.json"; done
register "$lab/default/node.json"
cp "$lab/live/nodely-updater.service" "$lab/original"
if register --instance blue "$lab/default/node.json" 2>"$lab/error"; then exit 1; fi
grep -Fq 'already scheduled' "$lab/error"
register --instance blue "$lab/blue/node.json"
grep -Fq "$lab/blue/node.json" "$lab/live/nodely-updater-blue.service"
grep -Fq 'enable --now nodely-updater-blue.timer' "$lab/calls"
if register --instance blue --refresh "$lab/default/node.json" 2>"$lab/error"; then exit 1; fi
if register --instance '../default' --uninstall 2>"$lab/error"; then exit 1; fi
register --refresh --instance blue
register --instance blue --uninstall
[[ ! -e $lab/live/nodely-updater-blue.timer && ! -e $lab/live/nodely-updater-blue.service && ! -e $lab/managed-blue ]]
cmp "$lab/original" "$lab/live/nodely-updater.service"
register --refresh
register --uninstall
[[ ! -e $lab/live/nodely-updater.timer && ! -e $lab/live/nodely-updater.service && ! -e $lab/managed ]]
echo 'PASS isolated scheduler instance registration, collision checks, refresh and removal'
