param([string]$Directory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../examples/windows/managed-task.ps1')
$name='NodeUp disposable QA '+[guid]::NewGuid().ToString()
$action=New-ScheduledTaskAction -Execute "$env:SystemRoot/System32/cmd.exe" -Argument '/d /c exit 0'
$trigger=New-ScheduledTaskTrigger -Once -At (Get-Date).AddDays(2)
$settings=New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 45) -Priority 7
try {
    Register-ScheduledTask -TaskName $name -Action $action -Trigger $trigger -Settings $settings -User SYSTEM | Out-Null
    $before=Get-ScheduledTask -TaskName $name
    Update-ManagedTask $name $action (New-TimeSpan -Hours 2)
    $after=Get-ScheduledTask -TaskName $name
    if ([Xml.XmlConvert]::ToTimeSpan($after.Settings.ExecutionTimeLimit).TotalHours -ne 2 -or $after.Settings.Priority -ne 7 -or
        $after.Triggers[0].StartBoundary -ne $before.Triggers[0].StartBoundary) { throw 'Refresh discarded operator settings' }
    Remove-ManagedTask $name $Directory
    if ((Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) -or !(Get-ChildItem -LiteralPath $Directory -Filter "$name*.xml")) { throw 'Task uninstall or backup failed' }
    'PASS native scheduler refresh retained trigger and priority, extended timeout and removed only the test task'
} finally {
    if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) { Unregister-ScheduledTask -TaskName $name -Confirm:$false }
}

# WSL registration uses two tasks. Exercise the actual task identities and
# removal entry point without launching a validator or a distribution.
$distro='NodeUpQA-'+[guid]::NewGuid().ToString('N')
$poll="Nodely Algorand Updater - $distro"
$hold="$poll - Keep running"
$wsl=Join-Path $env:SystemRoot 'System32\wsl.exe'
$owner=[Security.Principal.WindowsIdentity]::GetCurrent().Name
$principal=New-ScheduledTaskPrincipal -UserId $owner -LogonType S4U
$applyAction=New-ScheduledTaskAction -Execute $wsl -Argument "--distribution $distro --user qa --exec /bin/bash /qa/examples/windows/wsl-apply.sh /qa/updater.sh /qa/node.json /qa/poll.log"
$holdAction=New-ScheduledTaskAction -Execute $wsl -Argument "--distribution $distro --user nobody --exec /bin/sleep infinity"
$backupRoot=$env:LOCALAPPDATA
try {
    $env:LOCALAPPDATA=$Directory
    Register-ScheduledTask -TaskName $poll -Action $applyAction -Trigger $trigger -Settings $settings -Principal $principal | Out-Null
    $keepSettings=New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero)
    Register-ScheduledTask -TaskName $hold -Action $holdAction -Trigger $trigger -Settings $keepSettings -Principal $principal | Out-Null
    Update-ManagedTask $hold $holdAction ([TimeSpan]::Zero)
    Update-ManagedTask $poll $applyAction (New-TimeSpan -Hours 2)
    $refreshed=Get-ScheduledTask -TaskName $poll
    if ($refreshed.Settings.Priority -ne 7 -or [Xml.XmlConvert]::ToTimeSpan($refreshed.Settings.ExecutionTimeLimit).TotalHours -ne 2) { throw 'WSL settings changed during refresh' }
    & (Join-Path $PSScriptRoot '../examples/windows/register-wsl.ps1') -Distribution $distro -Uninstall
    $exports=Get-ChildItem -LiteralPath (Join-Path $Directory 'Nodely Updater/Scheduler Backups') -Filter "*$distro*.xml"
    if (@($exports).Count -ne 2 -or (Get-ScheduledTask -TaskName $poll,$hold -ErrorAction SilentlyContinue)) { throw 'WSL removal did not export and remove both tasks' }
    'PASS WSL poll and keep-running tasks refreshed and both definitions exported on removal'
} finally {
    $env:LOCALAPPDATA=$backupRoot
    foreach ($taskName in $poll,$hold) {
        if (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue) { Unregister-ScheduledTask -TaskName $taskName -Confirm:$false }
    }
}
