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

# No script assigns a read-only automatic variable or names a parameter after one: $HOME stopped the installer
# on hosts with gpg.exe.
$flags=[Management.Automation.ScopedItemOptions]::ReadOnly -bor [Management.Automation.ScopedItemOptions]::Constant
$fixed=@(Get-Variable | Where-Object { $_.Options -band $flags } | ForEach-Object { $_.Name })
if (!($fixed -contains 'HOME') -or !($fixed -contains 'PID')) { throw 'FAIL cannot list the read-only variables' }
function Get-AssignedVariable($Node) {
    while ($Node -is [Management.Automation.Language.AttributedExpressionAst]) { $Node=$Node.Child }
    if ($Node -is [Management.Automation.Language.VariableExpressionAst]) { $Node }
    elseif ($Node -is [Management.Automation.Language.ArrayLiteralAst]) { $Node.Elements | ForEach-Object { Get-AssignedVariable $_ } }
}
$scanned=0
foreach ($file in Get-ChildItem -LiteralPath $root -Recurse -Filter *.ps1) {
    $tokens=$null; $problems=$null
    $ast=[Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$tokens,[ref]$problems)
    if ($problems) { throw "FAIL $($file.Name) does not parse: $($problems[0].Message)" }
    $targets=@($ast.FindAll({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] },$true) | ForEach-Object { Get-AssignedVariable $_.Left })
    $targets+=@($ast.FindAll({ param($n) $n -is [Management.Automation.Language.ForEachStatementAst] },$true) | ForEach-Object { $_.Variable })
    $targets+=@($ast.FindAll({ param($n) $n -is [Management.Automation.Language.ParameterAst] },$true) | ForEach-Object { $_.Name })
    foreach ($target in $targets) {
        # $script:HOME names the same variable; $env:HOME is an environment entry and may be set.
        if (!$target.VariablePath.IsVariable) { continue }
        $name=($target.VariablePath.UserPath -split ':')[-1]
        if ($fixed -contains $name) {
            throw "FAIL $($file.Name):$($target.Extent.StartLineNumber) assigns the read-only variable `$$name"
        }
    }
    $scanned++
}
if ($scanned -lt 3) { throw 'FAIL found too few scripts to scan' }
Write-Output "PASS no script assigns a read-only variable ($scanned scripts)"

# The closing lines and the setup menu name only steps that exist.
$text=Get-Content -LiteralPath $installer -Raw
foreach ($stale in 'Approve the upgrade window in Pera','Fund the delegate with') {
    if ($text.Contains($stale)) { throw "FAIL installer still prints: $stale" }
}
foreach ($needed in 'already funded the delegate','booking-request','Pera Wallet cannot sign bookings','for about 11 bookings','blob/main/docs/USER-GUIDE.md#when-a-new-release-is-approved-booking') {
    if (!$text.Contains($needed)) { throw "FAIL closing lines lack: $needed" }
}
if ((Get-Content -LiteralPath (Join-Path $root 'lib/windows.ps1') -Raw).Contains('an updater token')) {
    throw 'FAIL the setup menu still asks for an updater token'
}
Write-Output 'PASS installer closing lines'

# The installer's "Binary-only releases" step says they are not available on Windows, before the plan exits.
$step=$text.IndexOf("Step 'Binary-only releases'")
$line=$text.IndexOf('Binary-only releases are not available on Windows: Windows builds carry no Algorand signature; this node waits for the public build')
if ($step -lt 0 -or $line -lt $step -or $line -gt $text.IndexOf('if ($Plan) {')) { throw 'FAIL installer lacks the Binary-only releases step before the plan' }
Write-Output 'PASS installer step "Binary-only releases" says they are not available on Windows'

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
# The gate must exist on the node's network with the expected creator before anything is downloaded.
$out=Invoke-Installer -Yes -Plan -AppId 1 -Creator ('A'*58) -Mirror 'https://mirror.invalid'
if ($LASTEXITCODE -eq 0) { throw 'FAIL installer accepted a gate absent from this network' }
if (!($out -match "does not exist on this node's network|was not created by the gate creator")) { throw ("FAIL wrong-network gate refused for another reason`n" + ($out -join "`n")) }
Write-Output 'PASS installer refuses a gate from another network before downloading'
if ($env:NODEUP_TEST_GATE) {
    $gateApp,$gateCreator=$env:NODEUP_TEST_GATE -split '\s+'
    $out=Invoke-Installer -Yes -Plan -AppId $gateApp -Creator $gateCreator -Mirror 'https://mirror.invalid'
    if ($LASTEXITCODE -ne 0 -or !($out -match "Gate app $gateApp found")) { throw ("FAIL gate $gateApp not confirmed`n" + ($out -join "`n")) }
    Write-Output "PASS installer confirms gate $gateApp on this network"
}
Write-Output 'PASS Windows installer scenarios'
