#!/bin/bash
# Exercise the exact fetch functions against a local copy of a signed NodeUp release.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cache=${1:?usage: installer-release.sh PATH_TO_SIGNED_RELEASE_DIRECTORY}
lab=$(mktemp -d)
trap 'rm -rf "$lab"' EXIT
cp "$cache"/{SHA256SUMS,SHA256SUMS.asc,nodely-updater-*.tar.gz} "$lab/"
archive=$(basename "$lab"/nodely-updater-*.tar.gz)
pinned_version=${archive#nodely-updater-}; pinned_version=${pinned_version%.tar.gz}
archive_sha256=$(sha256sum "$lab/$archive" | cut -d' ' -f1)
export release_proto='=file' release_base=file://$lab
export release_fingerprint="fixture"
step() { :; }
say() { :; }
die() { echo "$*" >&2; exit 1; }
check() {
    local tmp
    tmp=$(mktemp -d "$lab/tmp.XXXXXX")
    if [[ $platform == windows ]]; then
        TMP_RELEASE=$tmp RELEASE=$lab PIN=$archive_sha256 VERSION_PIN=$pinned_version pwsh -NoProfile -File "$lab/test.ps1"
    else
        fetch_release
    fi
}
reject() { if (check) > "$lab/fail" 2>&1; then die "$platform accepted $1"; fi; }
for platform in linux macos windows; do
    if [[ $platform == windows ]]; then
        command -v pwsh >/dev/null || continue
        ln -s "$(command -v gpg)" "$lab/gpg.exe"
        export PATH=$lab:$PATH
        cat > "$lab/test.ps1" <<'PS'
$ErrorActionPreference='Stop'
function Stop-With($msg) { throw $msg }
function Write-Line {}
function Invoke-WebRequest([switch]$UseBasicParsing,[string]$Uri,[string]$OutFile) {
    Copy-Item -LiteralPath $Uri -Destination $OutFile
}
$tmp=$env:TMP_RELEASE
$Version=$env:VERSION_PIN
$ArchiveSha256=$env:PIN
$ReleaseBase=$env:RELEASE
PS
        # shellcheck disable=SC2016
        sed -n '/^    \$gpg=Get-Command gpg.exe/,/^    Write-Line .*downloaded and verified/p' "$root/install-windows.ps1" >> "$lab/test.ps1"
    else
        # shellcheck disable=SC1090
        source <(sed -n '/^fetch_release() {/,/^}/p' "$root/install-$platform.sh")
    fi
    check
    archive_sha256=$(printf '%064d' 0) reject "wrong pin"
    mv "$lab/SHA256SUMS.asc" "$lab/sig"
    reject "missing signature"
    mv "$lab/sig" "$lab/SHA256SUMS.asc"
    echo tampered >> "$lab/SHA256SUMS"
    reject "modified sums"
    cp "$cache/SHA256SUMS" "$lab/"
    echo tampered >> "$lab/$archive"
    reject "modified archive"
    cp "$cache/$archive" "$lab/"
    echo "PASS $platform signed archive, pin, missing signature, tampered sums and archive"
done
