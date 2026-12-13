# B123: the FUNC app runs `algod.exe -v` about once a minute. Such a process, gone by the time it is inspected or
# exiting during the check, must not fail the stopped-daemon check; a lasting one is still refused. Mocked processes.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. (Join-Path $root 'lib/windows.ps1')
$base=Join-Path ([IO.Path]::GetTempPath()) 'nodeup-b123-fixture'
$cfg=@{binary_dir=(Join-Path $base 'bin')}
$selectedPath=Join-Path $cfg.binary_dir 'algod.exe'
$otherPath=Join-Path (Join-Path $base 'other') 'algod.exe'
$started=[DateTime]'2026-12-13T10:00:00'
function Get-DirectoryIdentity($Path) { return [IO.Path]::GetFullPath($Path) }
function Start-Sleep { [Threading.Thread]::Sleep(5); $script:sleeps++ }
# Life: how many re-reads by ProcessId still see the process (-1: never exits). Reused: PID now names a newer process.
function Get-CimInstance {
    [CmdletBinding()] param([Parameter(Position=0)]$ClassName,$Filter)
    if ($Filter -match 'ProcessId=([0-9]+)') {
        $p=$script:procs | Where-Object { $_.ProcessId -eq [int]$Matches[1] }
        if (!$p) { return }
        if ($p.Reused) { return [pscustomobject]@{ProcessId=$p.ProcessId;ExecutablePath=$p.Path;CreationDate=$started.AddMinutes(1);CommandLine='algod.exe -v'} }
        if ($p.Life -eq 0) { return }
        if ($p.Life -gt 0) { $p.Life-- }
        return [pscustomobject]@{ProcessId=$p.ProcessId;ExecutablePath=$p.Later;CreationDate=$started;CommandLine='algod.exe -v'}
    }
    foreach ($p in $script:procs) { [pscustomobject]@{ProcessId=$p.ProcessId;ExecutablePath=$p.Path;CreationDate=$started;CommandLine='algod.exe -v'} }
}
function Proc($Id,$Path,$Later,[int]$Life=-1,[switch]$Reused) { @{ProcessId=$Id;Path=$Path;Later=$Later;Life=$Life;Reused=$Reused} }
function Expect-Refusal([scriptblock]$Block,[string]$Pattern,[string]$Case) {
    try { & $Block } catch { Assert-That ($_.Exception.Message -like $Pattern) "${Case}: $($_.Exception.Message)"; return }
    throw "${Case}: accepted"
}
# Accepted: `algod.exe -v` from the selected directory exits while the check waits.
$script:sleeps=0; $script:procs=@(Proc 7 $selectedPath $selectedPath 2)
Assert-StoppedBinaryDirectory
Assert-That ($script:sleeps -eq 3) "Short-lived process: unexpected waits $($script:sleeps)"
# Accepted: the enumerated process already exited, so Windows gave no ExecutablePath.
$script:sleeps=0; $script:procs=@(Proc 8 $null $null 0)
Assert-StoppedBinaryDirectory
# Accepted: the process exited and its PID now names a newer, unrelated process.
$script:procs=@(Proc 9 $null $selectedPath -Reused)
Assert-StoppedBinaryDirectory
# Accepted at once: a daemon of another installation and the allowed daemon itself.
$script:sleeps=0; $script:procs=@((Proc 10 $otherPath $otherPath),(Proc 11 $selectedPath $selectedPath))
Assert-StoppedBinaryDirectory 11
Assert-That ($script:sleeps -eq 0) 'Waited for a verified process of another installation'
# Refused as before once the bound ends: every fixture runs `algod.exe -v`, and the command line exempts nothing.
$script:procs=@(Proc 12 $selectedPath $selectedPath)
Expect-Refusal { Assert-StoppedBinaryDirectory -TransientMilliseconds 200 } 'Previous daemon is still running*' 'Lasting daemon'
$script:procs=@(Proc 13 $null $null)
Expect-Refusal { Assert-StoppedBinaryDirectory -TransientMilliseconds 200 } 'Cannot verify a running algod process' 'Unverifiable process'
# A path that appears later is checked like any other.
$script:procs=@(Proc 14 $null $selectedPath)
Expect-Refusal { Assert-StoppedBinaryDirectory -TransientMilliseconds 200 } 'Previous daemon is still running*' 'Late path'
# A second daemon on the allowed daemon's binary is refused.
$script:procs=@((Proc 15 $otherPath $otherPath),(Proc 16 $selectedPath $selectedPath))
Expect-Refusal { Assert-StoppedBinaryDirectory 15 -TransientMilliseconds 200 } 'Previous daemon is still running*' 'Shared binary'
'PASS transient algod processes pass the stopped-daemon check; lasting ones are refused'
