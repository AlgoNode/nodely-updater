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
& (Join-Path $PSScriptRoot 'installer-native.ps1')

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
foreach ($needed in 'already funded the delegate','booking-request','See the signing instructions at','for about 11 bookings','blob/main/docs/USER-GUIDE.md#when-a-new-release-is-approved-booking') {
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

# Use the installer's actual argument checks and arithmetic without a live node.
if ($text -match 'releases/latest|raw.githubusercontent.com/.*/main/') { throw 'FAIL floating release' }
$expiryChecks=[scriptblock]::Create($text.Substring($text.IndexOf('if ($Expiry -cnotin'),$text.IndexOf('if ($env:OS')-$text.IndexOf('if ($Expiry -cnotin')))
$expiryCalc=[scriptblock]::Create($text.Substring($text.IndexOf('$expiryRound=if'),$text.IndexOf('# FUNC binaries')-$text.IndexOf('$expiryRound=if')))
& {
    function Stop-With($message) { throw $message }
    $script:nodeRound=1000
    foreach ($preset in 7776000,31536000,63072000) {
        $Expiry="${preset}r"; . $expiryChecks; . $expiryCalc
        if ($expiryRound -ne (1000+$preset)) { throw "FAIL $Expiry" }
    }
    $Expiry='64000000'; . $expiryChecks; . $expiryCalc
    if ($expiryRound -ne 64000000) { throw 'FAIL absolute round' }
    foreach ($Expiry in '90d','1y','2y','42r','0') {
        $rejected=$false
        try { . $expiryChecks } catch { $rejected=$true }
        if (!$rejected) { throw "FAIL accepted expiry $Expiry" }
    }
}
Write-Output 'PASS Windows expiry arguments and round counts'

# B111 "Report the real state": -Telemetry off never disables algod telemetry, so on a node whose logging.config
# already has Enable true the plan line, the telemetry step and the closing summary say telemetry is on.
$tokens=$null; $problems=$null
$installerAst=[Management.Automation.Language.Parser]::ParseFile($installer,[ref]$tokens,[ref]$problems)
$stateFunction=$installerAst.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-TelemetryState' },$true)
if (!$stateFunction) { throw 'FAIL installer lacks Get-TelemetryState' }
& {
    . ([ScriptBlock]::Create($stateFunction.Extent.Text))
    $node=Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
    $null=[IO.Directory]::CreateDirectory($node)
    try {
        $settings=Join-Path $node 'logging.config'
        [IO.File]::WriteAllText($settings,'{"Enable":true,"URI":"https://tel.example"}')
        if ((Get-TelemetryState 'off' $node) -cne 'on (already enabled on this node)') { throw 'FAIL -Telemetry off on a node with algod telemetry on' }
        if ((Get-TelemetryState 'on' $node) -cne 'on') { throw 'FAIL -Telemetry on' }
        [IO.File]::WriteAllText($settings,'{"Enable":false}')
        if ((Get-TelemetryState 'off' $node) -cne 'off') { throw 'FAIL -Telemetry off on a node with algod telemetry off' }
        [IO.File]::WriteAllText($settings,'{"Enable":"true"}')
        if ((Get-TelemetryState 'off' $node) -cne 'off') { throw 'FAIL a non-boolean Enable taken for on' }
        [IO.File]::WriteAllText($settings,'not json')
        if ((Get-TelemetryState 'off' $node) -cne 'off') { throw 'FAIL an unreadable logging.config taken for on' }
        [IO.File]::Delete($settings)
        if ((Get-TelemetryState 'off' $node) -cne 'off') { throw 'FAIL -Telemetry off on a node without logging.config' }
        if ((Get-TelemetryState 'off' '') -cne 'off') { throw 'FAIL -Telemetry off before the node is known' }
    } finally { Remove-Item -LiteralPath $node -Recurse -Force }
}
foreach ($needed in '"  Telemetry      $(Get-TelemetryState $Telemetry $script:nodeData)"','"Plan only: FUNC / service, telemetry $(Get-TelemetryState $Telemetry $script:nodeData), delegate',
    "Nodely telemetry not enabled by NodeUp; algod telemetry is already on in this node's configuration") {
    if (!$text.Contains($needed)) { throw "FAIL installer lacks: $needed" }
}
Write-Output 'PASS installer reports the real telemetry state: off + algod on says on (already enabled), off + off says off, on says on'

# Temporary installation with no access to the host task scheduler.
& {
    $source=$root
    . (Join-Path $source 'lib/uninstall.ps1')
    $tempRoot=Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
    $cfgDir=Join-Path $tempRoot 'config'
    $scripts=Join-Path $tempRoot 'scripts'
    $config=Join-Path $cfgDir 'node.json'
    $stateDir=Join-Path $cfgDir 'state'
    $logFile=Join-Path $cfgDir 'updater.log'
    $powershell='powershell.exe'
    $task=@{TaskName='Nodely Algorand Updater';Description=$managedTaskDescription;State='Ready'
        Actions=@(@{Execute=$powershell; Arguments=('-ExecutionPolicy RemoteSigned -NoProfile -NonInteractive -File "{0}" apply "{1}" -LogFile "{2}"' -f (Join-Path $scripts 'updater.ps1'),$config,$logFile)})}
    $removed=Join-Path $tempRoot 'removed'
    function Get-ScheduledTask { if (!(Test-Path -LiteralPath $removed)) { $task } }
    function Unregister-ScheduledTask { [IO.File]::WriteAllText($removed,'removed') }
    function Export-ScheduledTask { '<test/>' }
    function Write-Line {}
    function Assert-TrustedPath($path) { if (!$path.StartsWith($tempRoot)) { throw "Unexpected path $path" } }
    try {
        $null=[IO.Directory]::CreateDirectory($stateDir)
        $null=[IO.Directory]::CreateDirectory($scripts)
        [IO.File]::WriteAllText($config,(@{state_dir=$stateDir;app_id=1}|ConvertTo-Json))
        [IO.File]::WriteAllText((Join-Path $cfgDir 'delegate.mnemonic'),'fixture')
        $other=Join-Path $cfgDir 'other.json'
        [IO.File]::Copy($config,$other)
        try { Remove-NodeUpInstallation; throw 'FAIL moved a second profile' } catch {
            if ($_ -notmatch 'Multiple profiles') { throw }
        }
        [IO.File]::Delete($other)
        $journal=Join-Path $stateDir 'transaction.json'
        [IO.File]::WriteAllText($journal,'{}')
        try { Remove-NodeUpInstallation; throw 'FAIL removed with journal' } catch {
            if ($_ -notmatch 'Interrupted transaction') { throw }
        }
        [IO.File]::Delete($journal)
        $busy=[IO.File]::Open((Join-Path $stateDir 'lock'),'OpenOrCreate','ReadWrite','None')
        try { Remove-NodeUpInstallation; throw 'FAIL removed despite lock' } catch [IO.IOException] {
            # Expected exclusive lock refusal.
        } finally { $busy.Dispose() }
        if (Test-Path -LiteralPath $removed) { throw 'FAIL removed task before checks' }
        $printed=@(Remove-NodeUpInstallation)
        # B118: the printed scheduler definition is where it is after the configuration folder moved.
        $definitions=@($printed | Where-Object { "$_".StartsWith('Saved scheduler definition ') } | ForEach-Object { "$_".Substring(27) })
        if ($definitions.Count -ne 1 -or !$definitions[0].StartsWith("$cfgDir.removed-") -or !(Test-Path -LiteralPath $definitions[0] -PathType Leaf)) {
            throw "FAIL uninstall printed a scheduler definition path that does not exist: $printed"
        }
        if (!(Test-Path -LiteralPath $removed) -or (Test-Path -LiteralPath $cfgDir) -or (Test-Path -LiteralPath $scripts) -or
            !(Test-Path -Path "$cfgDir.removed-*/delegate.mnemonic") -or !(Test-Path -Path "$cfgDir.removed-*/scheduler-backups/*.xml")) {
            throw 'FAIL uninstall did not preserve recovery material and remove the active installation'
        }
    } finally { Remove-Item -LiteralPath $tempRoot -Recurse -Force }
}
Write-Output 'PASS Windows uninstall blocks recovery and busy state and archives private files and task'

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
    # -Telemetry off leaves algod telemetry that the node already has on (B111).
    $planned=if ($telemetry -eq 'on') { 'telemetry on,' } else { 'telemetry (off|on \(already enabled on this node\)),' }
    if (!($out -match $planned)) { throw "FAIL telemetry $telemetry not planned" }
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
