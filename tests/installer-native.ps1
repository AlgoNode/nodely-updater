# Exercise the PowerShell 5.1 native-command paths offline. The fixture
# emits diagnostic stderr on both success and failure.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
. (Join-Path $root 'lib/delegation.ps1')
. (Join-Path $root 'lib/upgrader-events.ps1')
. (Join-Path $root 'lib/windows.ps1')
$policy=Read-JsonFile (Join-Path $root 'release-sources.json')
$valid=Get-SourceRules $policy 'windows-amd64-func' '5.1.1'
Assert-That ($valid.cdn[0].Contains("/$($valid.id)/")) 'Missing delivery repository ID'
foreach ($invalid in 'https://cdn.invalid/','https://cdn.invalid/{id}/../','https://cdn.invalid/?other=/{id}/') {
    $policy.delivery_base=@('https://cdn.invalid/{id}/',$invalid)
    try { Get-SourceRules $policy 'windows-amd64-func' '5.1.1'; throw 'accepted invalid delivery prefix' }
    catch { if ($_.Exception.Message -notmatch 'delivery URL') { throw } }
}
$lab=Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$previousPath=$env:PATH
try {
    $null=[IO.Directory]::CreateDirectory((Join-Path $lab 'lib'))
    $null=[IO.Directory]::CreateDirectory((Join-Path $lab '.git'))
    [IO.File]::WriteAllText((Join-Path $lab 'lib/BUILD'),'$Format:fixture$')
    $hash='a'*40
    if ($env:OS -eq 'Windows_NT') {
        $probe=Join-Path $lab 'git.cmd'
        $lines=@('@echo off','echo diagnostic 1>&2','if "%1"=="pq" exit /b 3',"echo $hash v1.2.3",'exit /b 0')
        [IO.File]::WriteAllLines($probe,$lines,[Text.Encoding]::ASCII)
    } else {
        $probe=Join-Path $lab 'git'
        $lines=@('#!/bin/sh','echo diagnostic >&2','if [ "$1" = pq ]; then exit 3; fi',"echo $hash v1.2.3")
        [IO.File]::WriteAllLines($probe,$lines,[Text.Encoding]::ASCII)
        & chmod +x $probe
    }
    $env:PATH=$lab+[IO.Path]::PathSeparator+$previousPath
    $build=Get-UpdaterBuild $lab
    Assert-That ($build.git_hash -eq $hash -and $build.tag -eq 'v1.2.3') 'git diagnostics lost usable build metadata'
    Assert-That ((Invoke-DelegateKeygen $probe @('generate')) -eq "$hash v1.2.3") 'algokey diagnostics lost usable output'
    try { Invoke-DelegateKeygen $probe @('pq','generate'); throw 'accepted failed key generation' } catch {
        if ($_.Exception.Message -notmatch 'Falcon-1024 requires algokey with pq support') { throw }
    }
    Assert-That ($ErrorActionPreference -eq 'Stop') 'Native probe changed caller error policy'
    $privileged=$true
    function Assert-TrustedPath($Path) { throw 'untrusted output path' }
    try { New-RequestWork (Join-Path $lab 'booking.txn'); throw 'accepted an untrusted parent' } catch {
        if ($_.Exception.Message -notmatch 'protected folder for -OutputFile.*untrusted output path') { throw }
    }
    # Remove a named WSL task pair through the real entry point, using
    # isolated task stubs and a private scheduler backup directory.
    $previousLocal=$env:LOCALAPPDATA
    try {
        $env:LOCALAPPDATA=$lab
        $poll='Nodely Algorand Updater - Ubuntu (blue)'
        $keep="$poll - Keep running"
        $removed=New-Object 'Collections.Generic.List[string]'
        function Get-ScheduledTask($TaskName) {
            if ($TaskName -notin $poll,$keep) { throw "Unexpected task $TaskName" }
            @{Description='Managed by Nodely Algorand Updater';State='Ready'}
        }
        function Unregister-ScheduledTask($TaskName) { $removed.Add($TaskName) }
        function Export-ScheduledTask { '<test/>' }
        $registrar=Join-Path $root 'examples/windows/register-wsl.ps1'
        & $registrar -Distribution Ubuntu -Instance blue -Uninstall | Out-Null
        Assert-That ($removed.Count -eq 2 -and $removed.Contains($poll) -and $removed.Contains($keep)) 'Named WSL task removal affected another task'
        try { & $registrar -Distribution Ubuntu -Instance '../blue' -Uninstall; throw 'Invalid instance accepted' } catch [System.Management.Automation.ParameterBindingException] {}
    } finally { $env:LOCALAPPDATA=$previousLocal }
    Write-Output 'PASS named WSL scheduler validation and isolated removal'
    Write-Output 'PASS native diagnostics, Falcon key generation refusal and output path guidance'
} finally {
    $env:PATH=$previousPath
    Remove-Item -LiteralPath $lab -Recurse -Force
}
exit 0
