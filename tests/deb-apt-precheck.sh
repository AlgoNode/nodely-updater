#!/bin/bash
# B116: the DEB pre-check simulates installing the signed local package. When the node's APT lists
# carry the same version from releases.algorand.com, APT plans the repo copy, and --no-download made
# the simulation refuse (exit 100) on every stock Debian node. Runs the exact line from lib/install.sh
# in a Debian container with the Algorand repo and 5.0.5 installed. Needs docker and the network.
set -Eeuo pipefail
root=$(cd -P -- "$(dirname -- "$0")/.." && pwd)
line=$(grep -o 'apt-get --simulate [^>]*' "$root/lib/install.sh")
[[ $(wc -l <<< "$line") == 1 ]] || { echo 'FAIL expected one APT simulation line in lib/install.sh'; exit 1; }
docker run --rm -m 2g -e LINE="$line" debian:trixie bash -c '
set -e; export DEBIAN_FRONTEND=noninteractive
apt-get update -qq >/dev/null; apt-get install -y -qq --no-install-recommends curl gnupg ca-certificates >/dev/null
curl -fsSL https://releases.algorand.com/key.pub | gpg --dearmor -o /usr/share/keyrings/algorand.gpg
echo "deb [signed-by=/usr/share/keyrings/algorand.gpg] https://releases.algorand.com/deb/ stable main" > /etc/apt/sources.list.d/algorand.list
apt-get update -qq >/dev/null
apt-get install -y -qq --no-install-recommends algorand=5.0.5 >/dev/null 2>&1
mkdir /w && cd /w && apt-get download -qq algorand=5.1.1 2>/dev/null
pkg=$(ls /w/algorand_5.1.1_*.deb); rm -f /var/cache/apt/archives/algorand_*.deb
eval "$LINE \"\$pkg\"" > /w/apt 2>&1 || { echo "FAIL the DEB pre-check refused a stock node:"; cat /w/apt; exit 1; }
changes=$(awk "/^(Inst|Remv|Conf) /{print \$2}" /w/apt | sort -u)
[[ $changes == algorand ]] || { echo "FAIL the simulation changes more than algorand:"; cat /w/apt; exit 1; }
! ls /var/cache/apt/archives/algorand_*.deb >/dev/null 2>&1 || { echo "FAIL the simulation downloaded a package"; exit 1; }
'
echo 'PASS DEB pre-check: a stock node with the Algorand repo simulates the local 5.1.1 package'
