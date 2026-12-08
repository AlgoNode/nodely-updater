param([string]$Directory)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. (Join-Path $root 'lib/windows.ps1')
$rules=Get-SourceRules (Read-JsonFile (Join-Path $root 'release-sources.json')) windows-amd64-func 5.1.1
$cache=Join-Path $Directory cache
function Test-Archive {
    Confirm-OfficialRelease $Directory $rules $item
    $archive=Get-VerifiedFile $cache $item.sha256 $item.urls 512MB $rules.cdn
    Confirm-ArchiveSignature $item $archive $cache $rules $cfg
}
foreach ($enforce in $false,$true) {
    foreach ($manifest in 'signed','unsigned') {
        $item=Read-JsonFile (Join-Path $Directory $manifest)
        foreach ($trust in 'none','signer','other') {
            $ring=if ($trust -ne 'none') { Join-Path $Directory "$trust.gpg" }
            $cfg=@{require_signature=$enforce;release_keyring=$ring}
            $expected=(!$enforce -and !$ring) -or ($manifest -eq 'signed' -and $trust -eq 'signer')
            try { Test-Archive } catch {
                if ($expected -or $_.Exception.Message -notmatch 'Signature and trusted keyring required|Release signature invalid') { throw }
                continue
            }
            Assert-That $expected "Unexpected acceptance for $manifest / $trust / $enforce"
        }
    }
}
$cfg=@{}
foreach ($case in 'origin','digest') {
    $item=Read-JsonFile (Join-Path $Directory signed)
    if ($case -eq 'origin') { $item.signature.urls=@('https://wrong.invalid/file.sig') }
    else { $item.sha256='0'*64 }
    try { Test-Archive } catch {
        if ($_.Exception.Message -notmatch 'outside the local release whitelist|official repository release record') { throw }
        continue
    }
    throw "Accepted an incorrect $case"
}
