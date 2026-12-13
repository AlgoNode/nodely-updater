# Exercise the production sender at its HTTP boundary without a network call.
$ErrorActionPreference='Stop'
. (Join-Path (Split-Path $PSScriptRoot) 'lib/windows.ps1')
. (Join-Path (Split-Path $PSScriptRoot) 'lib/upgrader-events.ps1')
Add-Type -AssemblyName System.Net.Http
$state=Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$null=[IO.Directory]::CreateDirectory($state)
try {
    $null=[IO.Directory]::CreateDirectory((Join-Path $state 'lib'))
    $buildFile=Join-Path $state 'lib/BUILD'
    [IO.File]::WriteAllText($buildFile,'$Format:%H$')
    if (Get-UpdaterBuild $state) { throw 'Attributed an unversioned file copy to Git' }
    [IO.File]::WriteAllText($buildFile,('a'*40)+' v1.2.3')
    $reportBuild=Get-UpdaterBuild $state
    if ($reportBuild.tag -cne 'v1.2.3' -or $reportBuild.git_hash -cne ('a'*40)) { throw 'Invalid archive identity' }
    $mainnetGenesis='wGHE2Pwdvd7S12BL5FaOP20EGYesN73ktiC1qzkkit8='
    $policy=@{mainnet_recovery=@{genesis_hash=$mainnetGenesis}}
    $binDir=Join-Path $state 'bin'
    $cfg=@{data_dir=$state;genesis_hash=$mainnetGenesis;binary_dir=$binDir;algod_url='http://127.0.0.1:8080'}
    $daemonPidFile=Join-Path $state 'algod.pid'
    [IO.File]::WriteAllText($daemonPidFile,"$PID")
    [IO.File]::WriteAllText((Join-Path $state 'algod.net'),'127.0.0.1:8080')
    $arch='arm64'
    # B122: this test process stands in for the selected algod.exe, which owns the API listener. The full layout check
    # refuses, as on a FUNC host while FUNC.exe runs a short-lived "algod -v" (B123): the version label must not
    # depend on it, so every event below still carries algod_version (field Heartbeat 0.5.11 had it empty).
    $daemonPath=Join-Path $binDir 'algod.exe'
    function Get-Process {
        [CmdletBinding()] param([int]$Id)
        if ($Id -eq $PID) { [pscustomobject]@{Id=$PID;Path=$daemonPath} }
    }
    function Get-NetTCPConnection {
        [CmdletBinding()] param([string]$State,[int]$LocalPort)
        if ($LocalPort -eq 8080) { [pscustomobject]@{LocalAddress='127.0.0.1';OwningProcess=$PID} }
    }
    function Test-Layout { throw 'Previous daemon is still running in the selected binary directory' }
    function Get-NodeBuild { if ($stopped) { throw 'stopped' }; return @{version='5.1.1'} }
    # As on a real host, the 32-bit FUNC installer's key exists only in the WOW6432Node view.
    function Get-ItemProperty {
        [CmdletBinding()] param([string]$LiteralPath)
        if ($LiteralPath -notlike '*5A7F3586*') { throw 'unexpected FUNC key' }
        if ($LiteralPath -notlike 'HKLM:\SOFTWARE\WOW6432Node\*') { Write-Error "Cannot find path '$LiteralPath' because it does not exist."; return }
        return @{DisplayName='FUNC';DisplayVersion='5.5.4'}
    }
    $reportTarget='f'*64
    $path=Join-Path $state 'updater-events.token'
    function Test-PrivateDirectory($Path) { if ($deny) { throw 'untrusted' } }
    $settings=Join-Path $state 'logging.config'
    $uuid='a5b382aa-f797-42bB-bc8a-000000000123'
    $logging=@{Enable=$true;URI='https://tel.4160.nodely.io';GUID=$uuid}
    Write-AtomicJson $settings $logging
    $seen=[Collections.Generic.List[string]]::new()
    $localClient=New-Object PSObject
    $localClient | Add-Member ScriptMethod SendAsync {
        param($request,$completion,$cancel)
        if ($request.Headers.Authorization.Parameter -cne $expectToken -or $request.RequestUri.AbsoluteUri -cne $expectUri) { throw 'Unexpected request' }
        $seen.Add($request.Content.ReadAsStringAsync().GetAwaiter().GetResult())
        return [Threading.Tasks.Task]::FromResult([Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]$status))
    }
    $status=202; $deny=$false
    $expectUri='https://tel.4160.nodely.io/v1/mainnet-v1.0/upgrader'
    # The built-in public token reports; a leftover token file from older releases is ignored.
    $expectToken=$UpdaterEventsToken
    if (!(Send-UpgradeEvent Intent)) { throw 'Built-in token not used' }
    $seen.Clear()
    [IO.File]::WriteAllText($path,'e'*64)
    foreach ($phase in 'Intent','Started','Succeeded') { if (!(Send-UpgradeEvent $phase)) { throw "Missing $phase" } }
    if (!(Send-UpgradeEvent Failed apply)) { throw 'Missing failure event' }
    if (!(Send-UpgradeEvent Installed)) { throw 'Missing installation event' }
    if (($seen[4]|ConvertFrom-Json).target) { throw 'Unexpected installation target' }
    foreach ($json in $seen) {
        $body=$json | ConvertFrom-Json
        if ($body.os -cne 'windows' -or $body.subsystem -cne 'native' -or $body.arch -cne 'arm64' -or $body.install_type -cne 'func' -or $body.algod_version -cne '5.1.1' -or $body.func_version -cne '5.5.4' -or $body.nodekit_version) { throw 'Incorrect installation data' }
        if ($body.uuid -cne $uuid -or $body.tag -cne 'v1.2.3' -or $body.git_hash -cne ('a'*40)) { throw 'Missing event identity' }
    }
    $event=$seen[3] | ConvertFrom-Json
    if ($event.code -cne 'apply' -or $event.target -cne $reportTarget -or $event.phase -cne 'Failed') { throw 'Incorrect payload' }
    $status=429; if (Send-UpgradeEvent Intent) { throw 'Rate limit treated as delivery' }
    $status=202; $logging.Enable=$false; Write-AtomicJson $settings $logging
    if (Send-UpgradeEvent Intent) { throw 'Ignored telemetry settings' }
    if ($seen.Count -ne 6) { throw 'Unexpected request count' }
    # Testnet reports on its own path; any other network never reports.
    $logging.Enable=$true; Write-AtomicJson $settings $logging; Remove-Item -LiteralPath $path
    $expectToken=$UpdaterEventsToken; $expectUri='https://tel.4160.nodely.io/v1/testnet-v1.0/upgrader'
    $cfg.genesis_hash=$TestnetGenesisHash
    if (!(Send-UpgradeEvent Intent)) { throw 'Testnet event not sent' }
    $cfg.genesis_hash=('A'*43)+'='
    if (Send-UpgradeEvent Intent) { throw 'Private network reported' }
    if ($seen.Count -ne 7) { throw 'Unexpected network request count' }
    $cfg.genesis_hash=$mainnetGenesis; $expectUri='https://tel.4160.nodely.io/v1/mainnet-v1.0/upgrader'
    $seen.Clear(); $logging.Enable=$true
    foreach ($invalid in $null,'invalid','00000000-0000-0000-0000-000000000000') {
        $logging.GUID=$invalid; Write-AtomicJson $settings $logging
        if (Send-UpgradeEvent Heartbeat) { throw 'Invalid telemetry UUID accepted' }
    }
    foreach ($invalid in $null,'broken',123,'00000000-0000-0000-0000-000000000000') {
        $logging.GUID=$invalid
        if ($null -eq $invalid) { $logging.Remove('GUID') }
        Write-AtomicJson $settings $logging
        if ((Get-NodelyTelemetry $state) -notlike '*invalid GUID*') { throw 'Missing invalid GUID diagnosis' }
        Set-NodelyTelemetry $state anon
        $repaired=(Read-JsonFile $settings).GUID
        Set-NodelyTelemetry $state anon
        if ((Read-JsonFile $settings).GUID -cne $repaired -or !(Send-UpgradeEvent Heartbeat) -or
            ($seen[$seen.Count-1]|ConvertFrom-Json).uuid -cne $repaired) { throw 'Repair did not produce a stable heartbeat identity' }
    }
    $seen.Clear()
    $logging.GUID=$uuid; Write-AtomicJson $settings $logging
    $reportTarget=''
    $marker=Join-Path $state 'last-reported-heartbeat'
    $status=429; Send-DueHeartbeat
    if ($seen.Count -ne 1 -or [IO.File]::Exists($marker)) { throw 'Failed first heartbeat recorded' }
    $status=202; Send-DueHeartbeat; Send-DueHeartbeat
    $receipt=[long](Read-JsonFile $marker)
    if ($seen.Count -ne 2 -or $receipt -le 0) { throw 'First accepted heartbeat not remembered' }
    Write-AtomicJson $marker ($receipt-86300)
    Send-DueHeartbeat
    if ($seen.Count -ne 2) { throw 'Early heartbeat' }
    Write-AtomicJson $marker ($receipt-86400)
    Send-DueHeartbeat
    if ($seen.Count -ne 3) { throw 'Daily heartbeat missing' }
    $late=$receipt-4*86400
    Write-AtomicJson $marker $late
    $status=503; Send-DueHeartbeat
    if ((Read-JsonFile $marker) -ne $late) { throw 'Failed catch-up advanced receipt' }
    $status=202; Send-DueHeartbeat; Send-DueHeartbeat
    if ($seen.Count -ne 5) { throw 'Missed heartbeat retry or duplicate catch-up' }
    [IO.File]::WriteAllText($marker,'damaged'); Send-DueHeartbeat
    Write-AtomicJson $marker ($receipt+86400); Send-DueHeartbeat
    if ($seen.Count -ne 7) { throw 'Invalid or future timestamp suppressed the heartbeat' }
    foreach ($json in $seen) {
        $event=$json | ConvertFrom-Json
        if ($event.uuid -cne $uuid -or $event.phase -cne 'Heartbeat' -or $event.git_hash -cne ('a'*40) -or $event.tag -cne 'v1.2.3' -or
            (($event.PSObject.Properties.Name | Sort-Object) -join ',') -cne 'algod_version,arch,func_version,git_hash,install_type,os,phase,subsystem,tag,uuid') { throw 'Unexpected heartbeat payload' }
    }
    $seen.Clear()
    # B117: after a failed swap algod.pid names the exited daemon; the failure event reads no version and records no error.
    $stopped=$true
    [IO.File]::WriteAllText($daemonPidFile,'2147483646')
    $Error.Clear()
    $environment=Get-UpdaterEnvironment
    if ($environment.algod_version -or $environment.func_version -cne '5.5.4' -or $Error.Count) { throw "Stopped daemon environment: $(@($Error) -join '; ')" }
    [IO.File]::WriteAllText($daemonPidFile,"$PID")
    $pollTime=1800000000; $pollPhase='authorization'; $pollTarget=''
    $journal=Join-Path $state transaction.json
    $record=Write-PollStatus failed
    if ($record.reason -cne 'authorization' -or $record.ContainsKey('target') -or !(Send-UpgradeEvent Failed $record.reason)) { throw 'Pre-target failure missing' }
    $early=$seen[0] | ConvertFrom-Json
    if ($early.algod_version -or $early.func_version -cne '5.5.4' -or $early.uuid -cne $uuid -or $early.phase -cne 'Failed' -or $early.code -cne 'authorization' -or $early.target) { throw 'Unexpected early failure payload' }
    Write-AtomicJson $journal @{phase='starting';target=('f'*64)}
    $record=Write-PollStatus failed
    if ($record.reason -cne 'restart' -or $record.target -cne ('f'*64)) { throw 'Failed restart missing target or reason' }
    # B115: recovery that finishes an upgrade reports Succeeded for the journal's target; a restored old build does not.
    $seen.Clear(); $stopped=$false
    $daemon=Join-Path $state 'algod.exe'; [IO.File]::WriteAllText($daemon,'upgraded daemon')
    $installed=Get-Sha $daemon
    if (!(Send-RecoveredUpgrade @{phase='starting';target=$installed} $daemon)) { throw 'Finished recovery not reported' }
    if (Send-RecoveredUpgrade @{phase='stopping';target=('f'*64)} $daemon) { throw 'Restored old build reported as Succeeded' }
    $event=$seen[0] | ConvertFrom-Json
    if ($seen.Count -ne 1 -or $event.phase -cne 'Succeeded' -or $event.target -cne $installed) { throw 'Unexpected recovery event' }
    $source=[IO.File]::ReadAllText((Join-Path (Split-Path $PSScriptRoot) 'updater.ps1'))
    if (!$source.Contains('Resume-Transaction $recovered $healthTimeout') -or !$source.Contains('$null=Send-RecoveredUpgrade $recovered $binary')) { throw 'Recovery path does not report Succeeded' }
    # B117: a running node's environment, read on every SYSTEM poll, records no error (the transcript logs caught ones).
    $Error.Clear()
    $environment=Get-UpdaterEnvironment
    if ($environment.func_version -cne '5.5.4' -or $environment.algod_version -cne '5.1.1') { throw 'FUNC version not read from the 32-bit view' }
    if ($Error.Count) { throw "Environment lookup recorded errors: $($Error[0])" }
    # B122: the version comes from the selected daemon's own listener; another executable or listener owner gives none.
    $daemonPath=Join-Path $state 'other\algod.exe'
    if ((Get-UpdaterEnvironment).algod_version) { throw 'Version read from a daemon outside the selected binary directory' }
    $daemonPath=Join-Path $binDir 'algod.exe'
    [IO.File]::WriteAllText((Join-Path $state 'algod.net'),'127.0.0.1:9090')
    if ((Get-UpdaterEnvironment).algod_version) { throw 'Version read from a port the daemon does not own' }
    'PASS Windows updater event sender'
} finally { Remove-Item -Recurse -Force -LiteralPath $state }
