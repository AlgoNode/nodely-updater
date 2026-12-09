#!/bin/bash
# Build the nup.run static site for one network from a tagged release.
#   site/build.sh NETWORK OUTDIR [TAG]
# NETWORK names site/networks/NETWORK.env. TAG defaults to v$(cat lib/VERSION); the installers are taken from
# that tag, never from the working tree, so the site serves exactly the signed release's scripts.
# Manifests in site/m/ must be named <sha256 of their bytes>.json.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# -ge 2 ]] || { echo "usage: site/build.sh NETWORK OUTDIR [TAG]" >&2; exit 2; }
name=$1 out=$2 tag=${3:-v$(cat lib/VERSION)}
env=site/networks/$name.env
[[ -f $env ]] || { echo "no $env" >&2; exit 1; }
# shellcheck source=/dev/null
source "$env"
git rev-parse -q --verify "refs/tags/$tag" >/dev/null || { echo "tag $tag does not exist" >&2; exit 1; }
version=${tag#v}
[[ $(git show "$tag:lib/VERSION") == "$version" ]] || { echo "$tag does not carry lib/VERSION $version" >&2; exit 1; }
for v in NETWORK NETWORK_LABEL APP_ID CREATOR MIRROR SITE; do [[ -n ${!v:-} ]] || { echo "$env lacks $v" >&2; exit 1; }; done
[[ $APP_ID =~ ^[0-9]+$ && $CREATOR =~ ^[A-Z2-7]{58}$ && $MIRROR == https://* && $SITE == https://* ]] ||
    { echo "$env has a malformed value" >&2; exit 1; }

rm -rf "$out"; mkdir -p "$out/m"
fill() {
    sed -e "s|@SITE@|$SITE|g" -e "s|@NETWORK@|$NETWORK|g" -e "s|@NETWORK_LABEL@|$NETWORK_LABEL|g" \
        -e "s|@APP_ID@|$APP_ID|g" -e "s|@CREATOR@|$CREATOR|g" -e "s|@MIRROR@|$MIRROR|g" -e "s|@VERSION@|$version|g" \
        -e "s|@SHA_MACOS@|$SHA_MACOS|g" -e "s|@SHA_LINUX@|$SHA_LINUX|g" -e "s|@SHA_WINDOWS@|$SHA_WINDOWS|g" "$1"
}
for f in install-macos.sh install-linux.sh install-windows.ps1; do git show "$tag:$f" > "$out/$f"; done
SHA_MACOS=$(sha256sum "$out/install-macos.sh" | cut -d' ' -f1)
SHA_LINUX=$(sha256sum "$out/install-linux.sh" | cut -d' ' -f1)
SHA_WINDOWS=$(sha256sum "$out/install-windows.ps1" | cut -d' ' -f1)
fill site/install.sh.in > "$out/install.sh"
fill site/install.ps1.in > "$out/install.ps1"
cp site/site.css site/site.js site/404.html site/_headers site/nodely.svg "$out/"
cp -r site/fonts "$out/fonts"
shopt -s nullglob
for m in site/m/*.json; do
    name=$(basename "$m" .json)
    [[ $(sha256sum "$m" | cut -d' ' -f1) == "$name" ]] || { echo "$m is not named by its sha256" >&2; exit 1; }
    cp "$m" "$out/m/"
done
# The page's ticker shows the digests of the scripts and manifests it serves, repeated to fill a wide screen.
ticker=$(cd "$out" && find . -type f \( -name 'install*' -o -path './m/*' \) -printf '%P\n' | LC_ALL=C sort | xargs sha256sum |
    awk '{printf "<span><b>%s</b>%s</span>", $2, $1}')
ticker=$ticker$ticker
fill site/index.html.in | awk -v t="$ticker" '{gsub(/@TICKER@/, t); print}' > "$out/index.html"
if grep -l '@[A-Z_]*@' "$out/index.html" "$out/install.sh" "$out/install.ps1"; then echo 'unfilled placeholder' >&2; exit 1; fi
sums=$(cd "$out" && find . -type f ! -name _headers -printf '%P\n' | LC_ALL=C sort | xargs sha256sum)
printf '%s\n' "$sums" > "$out/SHA256SUMS"
echo "built $name site from $tag in $out"
