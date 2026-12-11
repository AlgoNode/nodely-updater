param([string]$Directory,[string]$Signer,[string]$Other)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. (Join-Path $root 'lib/windows.ps1')
$rules=Get-SourceRules (Read-JsonFile (Join-Path $root 'release-sources.json')) windows-amd64-func 5.1.1
# Without a directory (the Windows runner): only the defaults a real install uses (lib/algorand-keys.gpg and
# release-sources.json algorand_keys.release), against Algorand's official 5.1.1 signature.
function Test-PinnedDefaults([string]$Cache) {
    $policy=Read-JsonFile (Join-Path $root 'release-sources.json')
    $official=Join-Path $root 'tests/fixtures/algorand-signatures/hashes_stable_linux_amd64_5.1.1'
    $officialSig=Get-Sha "$official.sig"
    Copy-Item -LiteralPath "$official.sig" -Destination (Join-Path $Cache $officialSig) -Force
    $entry=[pscustomobject]@{signature=[pscustomobject]@{sha256=$officialSig;urls=@('https://releases.algorand.com/x.sig')}}
    Confirm-PinnedSignature $entry $official $Cache $rules 'Early release'
    $other=Join-Path $Cache 'other-bytes'; [IO.File]::WriteAllText($other,'other bytes')
    try { Confirm-PinnedSignature $entry $other $Cache $rules 'Early release' } catch {
        if ($_.Exception.Message -cne 'Early release: signature not verified by the pinned Algorand keys') { throw }
        'PASS PowerShell default pinned keyring and fingerprints verify the official 5.1.1 signature and refuse other bytes'
        return
    }
    throw 'Accepted the official signature over other bytes'
}
if (!$Directory) {
    $cache=Join-Path ([IO.Path]::GetTempPath()) ('nodeup-sig-'+[guid]::NewGuid()); New-Item -Type Directory -Path $cache | Out-Null
    try { Test-PinnedDefaults $cache } finally { Remove-Item -LiteralPath $cache -Recurse -Force }
    exit 0
}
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
# An early release whose Windows entry is signed: Algorand's signature under the pinned keys only (the keyring
# and fingerprints pinned in the tree), never the profile's keyring or a fetched key.
$item=Read-JsonFile (Join-Path $Directory signed)
Confirm-OfficialRelease $Directory $rules $item -GitHubOnly
$archive=Get-VerifiedFile $cache $item.sha256 $item.urls 512MB $rules.cdn
function Receive-Artifact { throw 'network request' }
function Test-Pinned([string]$Ring,[string]$Fingerprint,$Entry=$item) {
    Confirm-PinnedSignature $Entry $archive $cache $rules 'Early release' $Ring @($Fingerprint)
}
function Assert-Refused([scriptblock]$Block,[string]$Message) {
    try { & $Block } catch { if ($_.Exception.Message -cne $Message) { throw }; return }
    throw "Accepted: $Message"
}
Test-Pinned (Join-Path $Directory 'signer.gpg') $Signer
$both=Join-Path $Directory 'pinned-both.gpg'
[IO.File]::WriteAllBytes($both,[byte[]]([IO.File]::ReadAllBytes((Join-Path $Directory 'signer.gpg'))+[IO.File]::ReadAllBytes((Join-Path $Directory 'other.gpg'))))
Assert-Refused { Test-Pinned $both $Other } 'Early release: signature not verified by the pinned Algorand keys'
Assert-Refused { Test-Pinned (Join-Path $Directory 'other.gpg') $Other } 'Early release: signature not verified by the pinned Algorand keys'
Assert-Refused { Test-Pinned (Join-Path $Directory 'signer.gpg') $Signer (Read-JsonFile (Join-Path $Directory unsigned)) } 'Early release needs an Algorand signature'
Assert-Refused { Test-Pinned (Join-Path $Directory 'missing.gpg') $Signer } 'Early release needs gpgv and the pinned Algorand keyring (the pinned Algorand keyring is missing)'
# Git for Windows' MSYS gpgv (beside msys-2.0.dll) cannot read a keyring at a Windows path: refused by name, before
# any download, with the advice to install GnuPG for Windows.
$msys=Join-Path $Directory 'msys-usr-bin'; $null=[IO.Directory]::CreateDirectory($msys)
$null=New-Item -ItemType SymbolicLink -Path (Join-Path $msys 'gpgv.exe') -Target (Get-Command gpgv.exe -CommandType Application | Select-Object -First 1).Source
[IO.File]::WriteAllBytes((Join-Path $msys 'msys-2.0.dll'),[byte[]]@())
$savedPath=$env:PATH; $env:PATH=$msys+[IO.Path]::PathSeparator+$env:PATH
try {
    Assert-Refused { Test-Pinned (Join-Path $Directory 'signer.gpg') $Signer } "Early release needs gpgv and the pinned Algorand keyring ($MsysGpgvProblem ($(Join-Path $msys 'gpgv.exe')))"
} finally { $env:PATH=$savedPath }
Test-PinnedDefaults $cache
'PASS PowerShell early releases: the pinned key verifies; another key in the pinned ring, an unknown signer, a missing signature or keyring, and the MSYS gpgv of Git for Windows are refused without fetching a key'
