param([string]$Directory)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. (Join-Path $root 'lib/windows.ps1')
$cfg=@{data_dir=(Join-Path $Directory data-id);binary_dir=(Join-Path $Directory bin-id)}
foreach ($p in $cfg.Values) { $null=[IO.Directory]::CreateDirectory($p) }
$config=Join-Path $Directory id.json
Write-AtomicJson $config $cfg
$tx=@{native=2;config=(Get-Sha $config);installation=(Get-InstallationIdentity)}
foreach ($p in $cfg.Values) {
    [IO.Directory]::Move($p,"$p.original"); $null=[IO.Directory]::CreateDirectory($p)
    Assert-That (!(Test-PlanProfile $tx $config)) 'Replaced directory passed the recorded plan'
    [IO.Directory]::Delete($p); [IO.Directory]::Move("$p.original",$p)
    Assert-That (Test-PlanProfile $tx $config) 'Original installation identity changed'
}
# A live process can outlast the wrapper which returned Stopped.
$binary=Join-Path $cfg.binary_dir algod.exe
Copy-Item "$env:SystemRoot/System32/ping.exe" $binary
$child=Start-Process $binary -ArgumentList '-t','127.0.0.1' -WindowStyle Hidden -PassThru
try {
    Assert-StoppedBinaryDirectory $child.Id
    $second=Start-Process $binary -ArgumentList '-t','127.0.0.1' -WindowStyle Hidden -PassThru
    try {
        try { Assert-StoppedBinaryDirectory $child.Id; throw 'Shared binary accepted' }
        catch { if ($_.Exception.Message -notlike 'Previous daemon is still running*') { throw } }
    } finally { $second.Kill(); $second.WaitForExit(); $second.Dispose() }
    try { Assert-StoppedBinaryDirectory; throw 'Live process accepted' }
    catch { if ($_.Exception.Message -notlike 'Previous daemon is still running*') { throw } }
} finally { $child.Kill(); $child.WaitForExit(); $child.Dispose() }
# B123: a short-lived process from the selected directory (FUNC's `algod.exe -v`) exits within the bound.
$short=Start-Process $binary -ArgumentList '-n','3','127.0.0.1' -WindowStyle Hidden -PassThru
try { Assert-StoppedBinaryDirectory; Assert-That $short.HasExited 'Accepted a process that is still running' }
finally { if (!$short.HasExited) { $short.Kill() }; $short.WaitForExit(); $short.Dispose() }
Assert-StoppedBinaryDirectory
'PASS physical data and binary directory identity, lingering daemon refusal and short-lived process acceptance'
