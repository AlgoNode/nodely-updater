# B119: a kmd that a NodeUp goal call starts is stopped when the call ends; an operator's kmd keeps running.
# The goal stand-in is a shell script, so this runs on Linux and macOS PowerShell only.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. (Join-Path $root 'lib/windows.ps1')
. (Join-Path $root 'lib/delegation.ps1')
$work=Join-Path ([IO.Path]::GetTempPath()) ('nodeup-kmd-'+[guid]::NewGuid().ToString('N'))
$cfg=@{data_dir=(Join-Path $work 'data');binary_dir=(Join-Path $work 'bin')}
$kmdDir=Join-Path $cfg.data_dir 'kmd-v0.5'
$pidFile=Join-Path $kmdDir 'kmd.pid'
$stops=Join-Path $work 'stops'
$null=[IO.Directory]::CreateDirectory($cfg.binary_dir)
$null=[IO.Directory]::CreateDirectory($cfg.data_dir)
$goal=Join-Path $cfg.binary_dir 'goal.exe'
# Like goal 5.x: app info starts kmd for the data directory unless one runs, and leaves it running on exit.
[IO.File]::WriteAllText($goal,@'
#!/bin/bash
data=$2; shift 2
kmd=$data/kmd-v0.5
case "$1 $2" in
    'app info')
        mkdir -p "$kmd"
        if ! { [[ -f $kmd/kmd.pid ]] && kill -0 "$(cat "$kmd/kmd.pid")" 2>/dev/null; }; then
            "${data%/data}/bin/kmd" 600 </dev/null >/dev/null 2>&1 &
            echo $! > "$kmd/kmd.pid"
        fi
        echo 'Application account:    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAY5HFKQ'
        [[ -z ${NODEUP_FAKE_GOAL_FAIL:-} ]];;
    'kmd stop')
        echo stop >> "${data%/data}/stops"
        kill "$(cat "$kmd/kmd.pid")" && rm -f "$kmd/kmd.pid"
        echo 'Successfully stopped kmd.';;
    *) exit 2;;
esac
'@)
& chmod 755 $goal
# A kmd stand-in: sleep under the name kmd.
$kmdCopy=Join-Path $cfg.binary_dir 'kmd'
[IO.File]::Copy((Get-Command sleep -CommandType Application | Select-Object -First 1).Source,$kmdCopy)
& chmod 755 $kmdCopy
$started=@()
function Get-StopCount { if ([IO.File]::Exists($stops)) { @([IO.File]::ReadAllLines($stops)).Count } else { 0 } }
try {
    # NodeUp started kmd: stopped after the call, and the call's output is unchanged.
    $address=Get-EnrollmentAppAddress 7
    Assert-That ($address -ceq 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAY5HFKQ') 'Goal output changed'
    Assert-That ((Get-StopCount) -eq 1 -and !(Test-NodeKmd)) 'kmd started by a NodeUp goal call is still running'
    # The same when the goal call fails: the original error stays.
    $env:NODEUP_FAKE_GOAL_FAIL='1'
    try { $null=Invoke-EnrollmentGoal @('app','info','--app-id','7'); throw 'Expected a goal failure' } catch {
        Assert-That ($_.Exception.Message -ceq 'goal failed during app info') "Unexpected failure: $($_.Exception.Message)"
    }
    Remove-Item Env:NODEUP_FAKE_GOAL_FAIL
    Assert-That ((Get-StopCount) -eq 2 -and !(Test-NodeKmd)) 'kmd left running after a failed goal call'
    # The operator's kmd was already running: NodeUp leaves it alone.
    $operator=Start-Process -FilePath $kmdCopy -ArgumentList 600 -PassThru
    $started+=$operator
    [IO.File]::WriteAllText($pidFile,"$($operator.Id)")
    $null=Get-EnrollmentAppAddress 7
    Assert-That ((Get-StopCount) -eq 2 -and !$operator.HasExited -and [IO.File]::ReadAllText($pidFile).Trim() -ceq "$($operator.Id)") 'Stopped the operator kmd'
    # A stale pid file of an exited kmd, or one whose ID now names another process, does not count as the operator's.
    $operator.Kill(); $operator.WaitForExit()
    $null=Get-EnrollmentAppAddress 7
    Assert-That ((Get-StopCount) -eq 3 -and !(Test-NodeKmd)) 'kmd left running after a stale pid file'
    [IO.File]::WriteAllText($pidFile,"$PID")
    Assert-That (!(Test-NodeKmd)) 'A reused process ID counted as kmd'
    [IO.File]::Delete($pidFile)
    'PASS goal calls stop the kmd they start and keep an operator kmd'
} finally {
    foreach ($process in $started) { if (!$process.HasExited) { $process.Kill() } }
    if ([IO.File]::Exists($pidFile)) { $left=Get-Process -Id ([int][IO.File]::ReadAllText($pidFile).Trim()) -ErrorAction Ignore; if ($left) { $left.Kill() } }
    Remove-Item -LiteralPath $work -Recurse -Force
}
