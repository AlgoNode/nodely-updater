# Keep the operator's trigger, principal and settings when refreshing a task.
$managedTaskDescription='Managed by Nodely Algorand Updater'
function Update-ManagedTask([string]$Name,$Action,[TimeSpan]$Limit) {
    $task=Get-ScheduledTask -TaskName $Name -TaskPath '\' -ErrorAction Stop
    if ($task.Actions.Count -ne 1 -or $task.Actions[0].Execute -ne $Action.Execute -or $task.Actions[0].Arguments -cne $Action.Arguments) {
        throw "Existing action differs from the selected installation: $Name"
    }
    if ($task.Description -and $task.Description -ne $managedTaskDescription) { throw "Unmanaged scheduled task: $Name" }
    $task.Description=$managedTaskDescription
    # Preserve a longer or unlimited operator timeout. Older 45-minute tasks
    # grow when their configured health check requires it.
    $current=[Xml.XmlConvert]::ToTimeSpan($task.Settings.ExecutionTimeLimit)
    if ($current -gt [TimeSpan]::Zero -and $Limit -gt $current) {
        $task.Settings.ExecutionTimeLimit=[Xml.XmlConvert]::ToString($Limit)
    }
    Set-ScheduledTask -InputObject $task | Out-Null
}
# -StopRunning only from a caller that holds the updater lock: a running poll then has not taken it and is stopped.
function Remove-ManagedTask([string]$Name,[string]$BackupDir,[switch]$StopRunning) {
    $task=Get-ScheduledTask -TaskName $Name -TaskPath '\' -ErrorAction SilentlyContinue
    if (!$task) { return }
    if ($task.Description -cne $managedTaskDescription) { throw "Unmanaged scheduled task: $Name" }
    if ($task.State -eq 'Running' -and !$Name.EndsWith(' - Keep running')) {
        if (!$StopRunning) { throw "Retry after the current apply finishes: $Name" }
        Stop-ScheduledTask -TaskName $Name -TaskPath '\'
        $deadline=[DateTime]::UtcNow.AddSeconds(60)
        while ((Get-ScheduledTask -TaskName $Name -TaskPath '\' -ErrorAction Stop).State -eq 'Running') {
            if ([DateTime]::UtcNow -gt $deadline) { throw "Scheduled task did not stop, retry the uninstall: $Name" }
            Start-Sleep -Seconds 1
        }
    }
    $null=[IO.Directory]::CreateDirectory($BackupDir)
    $snapshot=Join-Path $BackupDir ($Name+'-'+[guid]::NewGuid().ToString('N')+'.xml')
    $xml=Export-ScheduledTask -TaskName $Name -TaskPath '\'
    $f=[IO.File]::Open($snapshot,'CreateNew','Write','None')
    try { $bytes=[Text.Encoding]::Unicode.GetBytes($xml); $f.Write($bytes,0,$bytes.Length); $f.Flush($true) } finally { $f.Dispose() }
    Unregister-ScheduledTask -TaskName $Name -TaskPath '\' -Confirm:$false
    "Saved scheduler definition $snapshot"
}
