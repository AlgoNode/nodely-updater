# The documented Windows bootstrap command (B132) against goal output recorded on a private ledger by
# tests/gate-bootstrap.sh (tests/fixtures/goal-box-install.ps1.txt). NUP_GOAL is a stand-in that prints the
# recording and logs its arguments; the box value writes NUP_TEST_OUT. Runs on Windows PowerShell 5.1 and 7.
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$work=Join-Path ([IO.Path]::GetTempPath()) ('nodeup-bootstrap-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
try {
    $fixture=Join-Path $root 'tests\fixtures\goal-box-install.ps1.txt'
    Set-Content -LiteralPath (Join-Path $work 'goal.cmd') -Encoding ASCII -Value "@echo %*> `"$work\args.txt`"`r`n@type `"$fixture`""
    $env:NUP_GOAL=Join-Path $work 'goal.cmd'
    $env:NUP_TEST_OUT=Join-Path $work 'ran.txt'
    # The command exactly as README.md shows it for the testnet gate.
    $readme=Get-Content -LiteralPath (Join-Path $root 'README.md') -Raw
    $documented="iex (-join ((& `$env:NUP_GOAL app box info --app-id 781362887 -n str:install.ps1) -match '^Value: str:' -replace '^Value: str:'))"
    if (-not $readme.Contains($documented)) { throw 'README.md lacks the Windows bootstrap command' }
    Invoke-Expression $documented
    if (-not (Test-Path -LiteralPath $env:NUP_TEST_OUT)) { throw 'the box script did not run' }
    if ((Get-Content -LiteralPath $env:NUP_TEST_OUT -Raw).Trim() -ne 'bootstrap ran') { throw 'unexpected box script output' }
    if ((Get-Content -LiteralPath (Join-Path $work 'args.txt') -Raw).Trim() -ne 'app box info --app-id 781362887 -n str:install.ps1') { throw 'goal got other arguments' }
    # A value goal prints as b64: (not one printable line) runs nothing.
    Set-Content -LiteralPath (Join-Path $work 'b64.txt') -Value @('Name:  str:install.ps1','Value: b64:SGVsbG8K')
    Set-Content -LiteralPath $env:NUP_GOAL -Encoding ASCII -Value "@type `"$work\b64.txt`""
    Remove-Item -LiteralPath $env:NUP_TEST_OUT
    # Nothing matches: -join gives iex an empty command, which it refuses; nothing runs.
    # (Without -join, iex gets goal's matching lines as an array, which Windows PowerShell 5.1 refuses to bind.)
    try { Invoke-Expression $documented } catch { Write-Output "b64: value refused: $($_.Exception.Message)" }
    if (Test-Path -LiteralPath $env:NUP_TEST_OUT) { throw 'a b64: value ran' }
    Write-Output "PASS the documented Windows bootstrap command runs the install.ps1 box value from goal and nothing for a b64: value (PowerShell $($PSVersionTable.PSVersion))"

    # The install.ps1 template itself, filled as contract/render-bootstrap.sh fills it, against a stand-in release:
    # it downloads the pinned archive, checks its SHA-256 and runs install-windows.ps1 with the pinned gate
    # arguments and $env:NUP_OPTIONS; naming a pinned option again fails; another archive runs nothing.
    $src=Join-Path $work 'src'
    $pkg=Join-Path $src 'nodely-updater-9.8.8'
    New-Item -ItemType Directory -Path $pkg | Out-Null
    Set-Content -LiteralPath (Join-Path $pkg 'install-windows.ps1') -Encoding ASCII -Value @(
        'param([string]$AppId,[string]$Creator,[string]$Mirror,[string]$Version,[string]$ReleaseBase,[string]$ArchiveSha256,[switch]$Plan)',
        'Set-Content -LiteralPath $env:NUP_TEST_OUT -Value "$AppId|$Creator|$Mirror|$Version|$ReleaseBase|$ArchiveSha256|$Plan"')
    $archive=Join-Path $work 'nodely-updater-9.8.8.tar.gz'
    & tar.exe -czf $archive -C $src 'nodely-updater-9.8.8'
    if ($LASTEXITCODE) { throw 'tar.exe could not build the stand-in archive' }
    $sha=(Get-FileHash -LiteralPath $archive).Hash.ToLowerInvariant()
    $pins=@{}
    foreach ($line in Get-Content -LiteralPath (Join-Path $root 'contract\bootstrap\testnet.env')) { if ($line -match '^([A-Z]+)=(.+)$') { $pins[$Matches[1]]=$Matches[2] } }
    $releases='https://github.com/AlgoNode/nodely-updater/releases/download'
    $script=(Get-Content -LiteralPath (Join-Path $root 'contract\bootstrap\install.ps1.in') -Raw).Trim()
    foreach ($k in @{VERSION='9.8.8';SHA=$sha;RELEASES=$releases;GATE=$pins.GATE;CREATOR=$pins.CREATOR;MIRROR=$pins.MIRROR}.GetEnumerator()) {
        $script=$script.Replace("@$($k.Key)@",$k.Value)
    }
    $env:FAKE_ARCHIVE=$archive
    $env:FAKE_LOG=Join-Path $work 'download.txt'
    function global:Get-StandInRelease([switch]$UseBasicParsing,[string]$Uri,[string]$OutFile) {
        Add-Content -LiteralPath $env:FAKE_LOG -Value $Uri
        Copy-Item -LiteralPath $env:FAKE_ARCHIVE -Destination $OutFile
    }
    # iwr is an AllScope alias in Windows PowerShell 5.1: keep that option while pointing it at the stand-in.
    Set-Alias -Name iwr -Value Get-StandInRelease -Scope Global -Option AllScope -Force
    try {
        $env:NUP_OPTIONS='-Plan'
        Remove-Item -LiteralPath $env:NUP_TEST_OUT -ErrorAction SilentlyContinue
        Invoke-Expression $script
        $want="$($pins.GATE)|$($pins.CREATOR)|$($pins.MIRROR)|9.8.8|$releases/v9.8.8|$sha|True"
        if ((Get-Content -LiteralPath $env:NUP_TEST_OUT -Raw).Trim() -ne $want) { throw "installer got $(Get-Content -LiteralPath $env:NUP_TEST_OUT -Raw), want $want" }
        if ((Get-Content -LiteralPath $env:FAKE_LOG -Raw).Trim() -ne "$releases/v9.8.8/nodely-updater-9.8.8.tar.gz") { throw 'downloaded another URL' }
        # A pinned option named again in NUP_OPTIONS is refused by the installer's parameter binding.
        $env:NUP_OPTIONS='-AppId 1'
        Remove-Item -LiteralPath $env:NUP_TEST_OUT
        $refused=$false
        try { Invoke-Expression $script } catch { $refused=$_.Exception.Message -like '*installer exit*' }
        if (-not $refused -or (Test-Path -LiteralPath $env:NUP_TEST_OUT)) { throw 'a second -AppId was accepted' }
        # Another archive than the pinned digest runs nothing.
        Remove-Item Env:\NUP_OPTIONS
        Set-Content -LiteralPath (Join-Path $work 'other.tar.gz') -Value 'not the archive'
        $env:FAKE_ARCHIVE=Join-Path $work 'other.tar.gz'
        $refused=$false
        try { Invoke-Expression $script } catch { $refused=$_.Exception.Message -like '*digest mismatch*' }
        if (-not $refused -or (Test-Path -LiteralPath $env:NUP_TEST_OUT)) { throw 'another archive ran' }
    } finally {
        Remove-Item alias:\iwr -Force -ErrorAction SilentlyContinue
        Remove-Item Env:\NUP_OPTIONS,Env:\FAKE_ARCHIVE,Env:\FAKE_LOG -ErrorAction SilentlyContinue
    }
    Write-Output "PASS the install.ps1 template downloads the pinned archive, checks its digest, passes the pinned gate arguments and NUP_OPTIONS; a repeated pinned option and another archive run nothing (PowerShell $($PSVersionTable.PSVersion))"
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item Env:\NUP_GOAL,Env:\NUP_TEST_OUT -ErrorAction SilentlyContinue
}
