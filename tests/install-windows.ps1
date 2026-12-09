# Exercise the Windows one-line installer. Argument handling and the platform
# refusal run everywhere; the plan scenarios need a running, synchronized node.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
$installer=Join-Path $root 'install-windows.ps1'

$failed=$false
try { & $installer -Telemetry 'maybe' -Yes | Out-Null } catch { $failed=$true }
if (!$failed) { throw 'FAIL installer accepted an invalid telemetry choice' }
& $installer -Yes -Delegate 'not-an-address' 2>$null | Out-Null
if ($LASTEXITCODE -eq 0) { throw 'FAIL installer accepted an invalid delegate' }
Write-Output 'PASS installer argument handling'

if ($env:OS -ne 'Windows_NT') {
    & $installer -Yes -Plan 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) { throw 'FAIL installer ran on a non-Windows host' }
    Write-Output 'PASS installer refuses non-Windows hosts; Windows scenarios skipped'
    exit 0
}

# The installer writes its messages straight to the console's error stream, which an in-process
# redirect cannot capture: run each plan in a child process of the same PowerShell.
$shell=(Get-Process -Id $PID).Path
function Invoke-Installer { $ErrorActionPreference='Continue'; & $shell -NoProfile -ExecutionPolicy Bypass -File $installer @args 2>&1 | ForEach-Object { "$_" } }
$service=Get-Service -Name 'Algorand Node' -ErrorAction SilentlyContinue
if (!$service -or $service.Status -ne 'Running') {
    Write-Output 'SKIP no running Algorand Node service; start FUNC and rerun for the adapter scenarios'
    exit 0
}
$out=Invoke-Installer -Yes -Plan
if ($LASTEXITCODE -ne 0) {
    throw ("FAIL plan failed`n" + ($out -join "`n"))
}
if (!($out -match 'Plan only: FUNC')) { throw 'FAIL no FUNC adapter detected' }
foreach ($telemetry in 'on','off') {
    $out=Invoke-Installer -Yes -Plan -Telemetry $telemetry
    if ($LASTEXITCODE -ne 0) { throw ("FAIL plan with telemetry $telemetry`n" + ($out -join "`n")) }
    if (!($out -match 'Plan only: FUNC')) { throw 'FAIL no adapter detected' }
    if (!($out -match "telemetry $telemetry")) { throw "FAIL telemetry $telemetry not planned" }
    if (!($out -match 'delegate ')) { throw 'FAIL delegate choice not planned' }
    if (!($out -match 'expiry \d+')) { throw 'FAIL expiry round not planned' }
    Write-Output "PASS installer plan with telemetry $telemetry"
}
Write-Output 'PASS Windows installer scenarios'
