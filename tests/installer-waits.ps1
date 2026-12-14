# B125: the Windows installer's node checks never wait without a bound. -Plan over ssh without a terminal, with
# standard input left open, hung at the setup question for over ten minutes. Every wait before the plan exits
# (setup questions, the WMI process query, local algod reads) ends on its own with a message naming what it waited for.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
$installer=Join-Path $root 'install-windows.ps1'
$text=Get-Content -LiteralPath $installer -Raw
$tokens=$null; $problems=$null
$ast=[Management.Automation.Language.Parser]::ParseFile($installer,[ref]$tokens,[ref]$problems)
$functions=@($ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] },$true) |
    ForEach-Object { $_.Extent.Text }) -join "`n"
function Get-Block([string]$From,[string]$To) {
    $start=$text.IndexOf($From); $end=$text.IndexOf($To,[Math]::Max($start,0))
    if ($start -lt 0 -or $end -lt 0) { throw "FAIL installer lacks the block from: $From" }
    return $text.Substring($start,$end-$start)
}
# From the plan to the first algod helper: the setup questions.
$questions=Get-Block '    Show-Plan' '    function Get-Algod'
$pwsh=(Get-Process -Id $PID).Path

# Run the question block in a child PowerShell whose standard input is a pipe this test never writes to or closes,
# as ssh without a terminal leaves it. Returns the exit state within $Seconds, or 'HUNG' (and stops the child).
function Invoke-OpenStdin([string]$Options,[int]$Seconds=30,[string]$Installer) {
    $dir=Join-Path ([IO.Path]::GetTempPath()) ('nodeup-b125-'+[guid]::NewGuid().ToString('N'))
    $null=[IO.Directory]::CreateDirectory($dir)
    try {
        $script=Join-Path $dir 'questions.ps1'
        $body="`$ErrorActionPreference='Stop'`n$functions`nfunction Show-Plan {}`n$Options`n$questions`n[Console]::Out.WriteLine('PASSED-QUESTIONS')`nexit 0`n"
        [IO.File]::WriteAllText($script,$body,(New-Object Text.UTF8Encoding($true)))
        $info=New-Object Diagnostics.ProcessStartInfo
        $info.FileName=$pwsh
        $info.Arguments="-NoProfile -ExecutionPolicy Bypass -File `"$script`""
        # The whole installer instead: Windows only, where it gets past its platform checks.
        if ($Installer) { $info.Arguments="-NoProfile -ExecutionPolicy Bypass -File `"$Installer`" $Options" }
        $info.UseShellExecute=$false
        $info.RedirectStandardInput=$true; $info.RedirectStandardOutput=$true; $info.RedirectStandardError=$true
        $child=[Diagnostics.Process]::Start($info)
        try {
            $out=$child.StandardOutput.ReadToEndAsync(); $err=$child.StandardError.ReadToEndAsync()
            if (!$child.WaitForExit($Seconds*1000)) { $child.Kill(); $null=$child.WaitForExit(10000); return 'HUNG' }
            $child.WaitForExit()
            return "exit=$($child.ExitCode) $($out.Result) $($err.Result)"
        } finally { if (!$child.HasExited) { $child.Kill() }; $child.Dispose() }
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force }
}
$run=Invoke-OpenStdin '$Plan=$true; $Yes=$false; $Custom=$false; $Telemetry=''on''; $Delegate=''ed25519''; $Expiry=''31536000r'''
if ($run -eq 'HUNG') { throw 'FAIL -Plan waited on standard input that never closes' }
if ($run -notmatch '^exit=0 PASSED-QUESTIONS') { throw "FAIL -Plan with open standard input: $run" }
$run=Invoke-OpenStdin '$Plan=$true; $Yes=$false; $Custom=$true; $Telemetry=''on''; $Delegate=''ed25519''; $Expiry=''31536000r'''
if ($run -eq 'HUNG') { throw 'FAIL -Plan -Custom waited on standard input that never closes' }
if ($run -notmatch '^exit=0 PASSED-QUESTIONS') { throw "FAIL -Plan -Custom with open standard input: $run" }
$run=Invoke-OpenStdin '$Plan=$false; $Yes=$false; $Custom=$false; $Telemetry=''on''; $Delegate=''ed25519''; $Expiry=''31536000r'''
if ($run -eq 'HUNG') { throw 'FAIL the installer waited on standard input that never closes for the setup question' }
if ($run -notmatch '^exit=1 ' -or $run -notmatch 'no interactive console to answer: Automated setup \[A\] or custom \[C\]\? \[A\]' -or $run -notmatch '-Yes') {
    throw "FAIL the setup question without a console did not stop with a clear message: $run"
}
# The whole installer with -Plan on Windows: it ends on its own (a plan, or a stop on a host without a FUNC node).
if ($env:OS -eq 'Windows_NT') {
    $run=Invoke-OpenStdin '-Plan' 120 $installer
    if ($run -eq 'HUNG') { throw 'FAIL install-windows.ps1 -Plan waited on standard input that never closes' }
    if ($run -match 'Automated setup') { throw "FAIL install-windows.ps1 -Plan asked the setup question: $run" }
}
Write-Output 'PASS with standard input open and no console, -Plan asks nothing and the setup question stops at once naming -Yes'

# At a console the questions are still asked; -Yes and -Plan ask nothing.
function Invoke-Questions([bool]$FixturePlan,[bool]$FixtureYes,[bool]$FixtureCustom,[bool]$FixtureConsole) {
    & {
        . ([ScriptBlock]::Create($functions))
        $asked=[Collections.Generic.List[string]]::new()
        function Show-Plan {}
        function Stop-With([string]$Message) { throw "STOP $Message" }
        function Test-ConsoleInput { $FixtureConsole }
        function Read-Host([string]$Prompt) { $asked.Add($Prompt); return '' }
        $Plan=[switch]$FixturePlan; $Yes=[switch]$FixtureYes; $Custom=[switch]$FixtureCustom
        $Telemetry='on'; $Delegate='ed25519'; $Expiry='31536000r'
        try { . ([ScriptBlock]::Create($questions)); @{asked=@($asked);stop=''} } catch { @{asked=@($asked);stop=$_.Exception.Message} }
    }
}
$r=Invoke-Questions $false $false $false $true
if ($r.asked.Count -ne 1 -or $r.stop) { throw "FAIL an interactive install did not ask the setup question once: $($r.asked) $($r.stop)" }
$r=Invoke-Questions $false $false $true $true
if ($r.asked.Count -ne 4 -or $r.stop) { throw "FAIL an interactive custom install did not ask four questions: $($r.asked) $($r.stop)" }
foreach ($case in @(@($true,$false,$false),@($true,$false,$true),@($false,$true,$false))) {
    foreach ($console in $true,$false) {
        $r=Invoke-Questions $case[0] $case[1] $case[2] $console
        if ($r.asked.Count -or $r.stop) { throw "FAIL Plan=$($case[0]) Yes=$($case[1]) Custom=$($case[2]) console=$console asked: $($r.asked) $($r.stop)" }
    }
}
Write-Output 'PASS at a console the setup questions are asked; -Plan and -Yes ask nothing'

# The WMI process query carries a bound and a failure names WMI.
& {
    . ([ScriptBlock]::Create($functions))
    $script:wmiTimeout=30
    $seen=[Collections.Generic.List[string]]::new()
    function Get-CimInstance { [CmdletBinding()] param([Parameter(Position=0)][string]$ClassName,[string]$Filter,[uint32]$OperationTimeoutSec)
        $seen.Add("$ClassName|$Filter|$OperationTimeoutSec"); throw 'WMI is not answering' }
    $message=''
    try { $null=Find-Node } catch { $message=$_.Exception.Message }
    if ($seen.Count -ne 1 -or $seen[0] -cne "Win32_Process|Name='algod.exe'|30") { throw "FAIL the WMI process query has no 30 s bound: $seen" }
    if ($message -notmatch 'Windows Management \(WMI\) could not list the algod\.exe processes \(bounded at 30 s\): WMI is not answering') {
        throw "FAIL a WMI failure does not name WMI: $message"
    }
}
# The node check turns any of these failures into one stop line.
& {
    . ([ScriptBlock]::Create($functions))
    function Stop-With([string]$Message) { throw "STOP $Message" }
    function Write-Line {}
    function Find-Node { throw 'Windows Management (WMI) could not list the algod.exe processes (bounded at 30 s): x' }
    $message=''
    try { . ([ScriptBlock]::Create((Get-Block '    try { $found=Find-Node' '    Write-Line ([char]::ConvertFromUtf32(0x2705)) "Running validator PID'))) } catch { $message=$_.Exception.Message }
    if ($message -cne 'STOP Windows Management (WMI) could not list the algod.exe processes (bounded at 30 s): x') { throw "FAIL the node check does not stop on a WMI failure: $message" }
}
Write-Output 'PASS the WMI process query is bounded at 30 s and a failure stops naming WMI'

# A local algod that accepts the connection and never answers: the read ends within its bound, naming the route.
& {
    . ([ScriptBlock]::Create($functions))
    $listener=New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback,0)
    $listener.Start()
    try {
        $script:algodPort=$listener.LocalEndpoint.Port; $script:algodToken='t'; $script:algodTimeout=3
        $clock=[Diagnostics.Stopwatch]::StartNew(); $message=''
        try { $null=Get-Algod '/v2/status' } catch { $message=$_.Exception.Message }
        $clock.Stop()
        if ($clock.Elapsed.TotalSeconds -gt 15) { throw "FAIL the algod read took $([int]$clock.Elapsed.TotalSeconds) s with a 3 s bound" }
        if ($message -cne "algod at 127.0.0.1:$($script:algodPort) did not answer /v2/status within 3 s") { throw "FAIL a silent algod gave: $message" }
    } finally { $listener.Stop() }
}
Write-Output 'PASS a local algod that never answers stops the read within its bound, naming the route'
