# Exercise the production sender at its HTTP boundary without a network call.
$ErrorActionPreference='Stop'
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
    $cfg=@{data_dir=$state}
    $reportTarget='f'*64
    $path=Join-Path $state 'updater-events.token'
    function Test-PrivateDirectory($Path) { if ($deny) { throw 'untrusted' } }
    function Get-NodelyTelemetry($Directory) { return $mode }
    $mode='Nodely enabled (anonymous name, instance configuration)'
    $seen=[Collections.Generic.List[string]]::new()
    $localClient=New-Object PSObject
    $localClient | Add-Member ScriptMethod SendAsync {
        param($request,$completion,$cancel)
        if ($request.Headers.Authorization.Parameter -cne ('e'*64) -or $request.RequestUri.AbsoluteUri -cne 'https://tel.4160.nodely.io/v1/mainnet-v1.0/upgrader') { throw 'Unexpected request' }
        $seen.Add($request.Content.ReadAsStringAsync().GetAwaiter().GetResult())
        return [Threading.Tasks.Task]::FromResult([Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]$status))
    }
    $status=202; $deny=$false
    if (Send-UpgradeEvent Intent) { throw 'Missing opt-in accepted' }
    [IO.File]::WriteAllText($path,'e'*64)
    foreach ($phase in 'Intent','Started','Succeeded') { if (!(Send-UpgradeEvent $phase)) { throw "Missing $phase" } }
    if (!(Send-UpgradeEvent Failed apply)) { throw 'Missing failure event' }
    foreach ($json in $seen) {
        $body=$json | ConvertFrom-Json
        if ($body.tag -cne 'v1.2.3' -or $body.git_hash -cne ('a'*40)) { throw 'Missing event identity' }
    }
    $event=$seen[3] | ConvertFrom-Json
    if ($event.code -cne 'apply' -or $event.target -cne $reportTarget -or $event.phase -cne 'Failed') { throw 'Incorrect payload' }
    $status=429; if (Send-UpgradeEvent Intent) { throw 'Rate limit treated as delivery' }
    $status=202; $deny=$true; if (Send-UpgradeEvent Intent) { throw 'Insecure token accepted' }
    $deny=$false; $mode='disabled'; if (Send-UpgradeEvent Intent) { throw 'Ignored telemetry settings' }
    if ($seen.Count -ne 5) { throw 'Unexpected request count' }
    'PASS Windows updater event sender'
} finally { Remove-Item -Recurse -Force -LiteralPath $state }
