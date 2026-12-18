#!/bin/bash
# Renders the on-chain bootstrap scripts (gate boxes install.sh and install.ps1) for one network and one signed
# NodeUp release, and prints the setBootstrap vote. Every admin renders the same bytes and votes on them.
#   contract/render-bootstrap.sh NETWORK VERSION LOCAL_SHA256 [OUTDIR]
# NETWORK names contract/bootstrap/NETWORK.env (gate ID, creator, manifest mirror). VERSION is the NodeUp release
# the scripts install: its SHA256SUMS must carry a good signature from the release key embedded in
# install-linux.sh, and gives the archive SHA-256 the scripts pin. LOCAL_SHA256 is the SHA-256 of nup-local.html
# from the signed nup.run site tag (its SHA256SUMS), for box nup-local.html.
# Writes OUTDIR/install.sh, OUTDIR/install.ps1 and OUTDIR/nup-local.html (default: bootstrap-NETWORK-VERSION),
# each without a trailing newline: exactly the box values.
# Downloads SHA256SUMS and SHA256SUMS.asc into ~/.cache/nodeup/vVERSION unless RENDER_RELEASE_DIR holds them.
# Tests only: RENDER_RELEASE_KEY (armored public key) and RENDER_RELEASE_FINGERPRINT replace the release key.
set -euo pipefail
export LC_ALL=C
root=$(cd "$(dirname "$0")/.." && pwd)
die() { echo "render-bootstrap: $*" >&2; exit 1; }
[[ $# == 3 || $# == 4 ]] || die 'usage: render-bootstrap.sh NETWORK VERSION LOCAL_SHA256 [OUTDIR]'
network=$1 version=$2 local_sha=$3 out=${4:-bootstrap-$1-$2}
[[ $network =~ ^[a-z][a-z0-9-]*$ && -f $root/contract/bootstrap/$network.env ]] || die "no contract/bootstrap/$network.env"
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die 'VERSION is MAJOR.MINOR.PATCH'
[[ $local_sha =~ ^[0-9a-f]{64}$ ]] || die 'LOCAL_SHA256 is 64 lowercase hex digits'
GATE='' CREATOR='' MIRROR=''
# shellcheck source=/dev/null
source "$root/contract/bootstrap/$network.env"
[[ $GATE =~ ^[1-9][0-9]{0,19}$ && $CREATOR =~ ^[A-Z2-7]{58}$ && $MIRROR =~ ^https://[a-z0-9./-]+$ ]] ||
    die "contract/bootstrap/$network.env has a malformed value"
releases=https://github.com/AlgoNode/nodely-updater/releases/download
archive=nodely-updater-$version.tar.gz
dir=${RENDER_RELEASE_DIR:-$HOME/.cache/nodeup/v$version}
mkdir -p "$dir"
for f in SHA256SUMS SHA256SUMS.asc; do
    [[ -s $dir/$f ]] || curl -qfsSL --proto '=https' -o "$dir/$f" "$releases/v$version/$f" || die "cannot download $f"
done
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
fingerprint=B13C12D9898E128C1136B022931AB1B112491E63
if [[ -n ${RENDER_RELEASE_KEY:-} ]]; then
    fingerprint=${RENDER_RELEASE_FINGERPRINT:?}
    echo "render-bootstrap: TEST KEY $fingerprint replaces the release key" >&2
    cp "$RENDER_RELEASE_KEY" "$work/key.asc"
else
    # The key the installers trust, embedded in install-linux.sh.
    sed -n '/^-----BEGIN PGP PUBLIC KEY BLOCK-----$/,/^-----END PGP PUBLIC KEY BLOCK-----$/p' "$root/install-linux.sh" > "$work/key.asc"
fi
gpg --no-options --batch --quiet --homedir "$work" --dearmor < "$work/key.asc" > "$work/key.gpg" 2>/dev/null || die 'unreadable release key'
gpgv --status-fd 1 --keyring "$work/key.gpg" "$dir/SHA256SUMS.asc" "$dir/SHA256SUMS" 2>/dev/null |
    awk -v f="$fingerprint" '$2=="VALIDSIG" && $NF==f { ok=1 } END { exit !ok }' || die "v$version SHA256SUMS lacks a good signature from $fingerprint"
sha=$(awk -v n="$archive" '$2==n { print $1; count++ } END { exit count!=1 }' "$dir/SHA256SUMS") || die "SHA256SUMS lists $archive not exactly once"
[[ $sha =~ ^[0-9a-f]{64}$ ]] || die 'malformed archive digest'
mkdir -p "$out"
for ext in sh ps1; do
    value=$(sed -e "s|@VERSION@|$version|g" -e "s|@SHA@|$sha|g" -e "s|@RELEASES@|$releases|g" -e "s|@GATE@|$GATE|g" \
        -e "s|@CREATOR@|$CREATOR|g" -e "s|@MIRROR@|$MIRROR|g" "$root/contract/bootstrap/install.$ext.in")
    # goal prints a value as "Value: str:..." only when every byte is printable ASCII; the gate takes 1 to 1,000 bytes.
    [[ $value != *$'\n'* && ! $value =~ [^\ -~] ]] || die "install.$ext is not one line of printable ASCII"
    ((${#value} >= 1 && ${#value} <= 1000)) || die "install.$ext is ${#value} bytes, above 1,000"
    [[ $value != *@[A-Z]*@* ]] || die "install.$ext has an unfilled placeholder"
    printf '%s' "$value" > "$out/install.$ext"
done
printf '%s' "$local_sha" > "$out/nup-local.html"
b64() { openssl base64 -A < "$1" | jq -Rs .; }
for f in install.sh install.ps1 nup-local.html; do
    printf '%-15s %5d bytes  sha256 %s\n' "$f" "$(wc -c < "$out/$f")" "$(openssl dgst -sha256 -r < "$out/$f" | cut -c1-64)"
done
cat <<EOF

NodeUp v$version, archive sha256 $sha, $network gate $GATE.
Fund the gate account for the box rent first: 2,500 + 400 x (name + value) microAlgo per box.
Vote (SEQ: the gate's current sequence, docs/GOVERNANCE.md, Voting):
goal app method --app-id $GATE --from ADMIN --method 'setBootstrap(uint64,byte[],byte[],byte[])void' --arg SEQ \\
    --arg $(b64 "$out/install.sh") \\
    --arg $(b64 "$out/install.ps1") \\
    --arg $(b64 "$out/nup-local.html") \\
    --box str:install.sh --box str:install.ps1 --box str:nup-local.html
EOF
