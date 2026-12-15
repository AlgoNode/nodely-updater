# Loaded from the verified release, never from the installation being removed.
. (Join-Path $source 'lib/windows-trust.ps1')
. (Join-Path $source 'examples/windows/managed-task.ps1')

function Assert-InstalledTarget([string]$NodeData) {
    if ($NodeData -and (Test-Path -LiteralPath $config)) {
        Assert-TrustedPath $config
        $old=Get-Content -LiteralPath $config -Raw | ConvertFrom-Json
        if ($old.data_dir -ne $NodeData -or $old.state_dir -ne $stateDir) {
            throw 'Existing profile belongs to another node or state directory, use a separate manual installation'
        }
    }
    foreach ($task in Get-ScheduledTask -TaskPath '\' -ErrorAction Stop) {
        if ($task.TaskName -notlike 'Nodely Algorand Updater (*)') { continue }
        foreach ($action in $task.Actions) {
            if ($action.Arguments -match [regex]::Escape("$scripts\") -or $action.Arguments -match [regex]::Escape("$cfgDir\")) {
                throw "Another scheduler uses this installation: $($task.TaskName)"
            }
        }
    }
}

# A poll holds the updater lock while it applies an upgrade, and can wait up to five minutes for a booking window first.
# Wait for it with a progress line, up to $installedLockWaitSeconds; never take over a held lock.
$installedLockWaitSeconds=900
$installedLockRetrySeconds=2
function Wait-InstalledLock([string]$Path) {
    $start=[DateTime]::UtcNow; $noted=$false; $nextNote=60
    $limit=if ($installedLockWaitSeconds % 60) { "$installedLockWaitSeconds s" } else { "$($installedLockWaitSeconds/60) min" }
    while ($true) {
        try { return [IO.File]::Open($Path,'OpenOrCreate','ReadWrite','None') } catch [IO.IOException] {
            $elapsed=([DateTime]::UtcNow-$start).TotalSeconds
            if ($elapsed -ge $installedLockWaitSeconds) {
                throw "A scheduled poll still holds the updater lock after ${limit}: retry after the current apply finishes"
            }
            if (!$noted) {
                Write-Line ([char]::ConvertFromUtf32(0x23F3)) "A scheduled poll holds the updater lock: waiting up to $limit for it to finish"
                $noted=$true
            } elseif ($elapsed -ge $nextNote) {
                Write-Line ([char]::ConvertFromUtf32(0x23F3)) "Still waiting for the scheduled poll ($([int][Math]::Floor($elapsed/60)) min)"
                $nextNote+=60
            }
            Start-Sleep -Seconds $installedLockRetrySeconds
        }
    }
}

function Open-InstalledState {
    if (!(Test-Path -LiteralPath $stateDir)) { return }
    Assert-TrustedPath $stateDir
    $lockPath=Join-Path $stateDir 'lock'
    if (Test-Path -LiteralPath $lockPath) { Assert-TrustedPath $lockPath }
    $lock=Wait-InstalledLock $lockPath
    try {
        foreach ($name in 'transaction.json','transaction.json.new') {
            if (Test-Path -LiteralPath (Join-Path $stateDir $name)) {
                throw 'Interrupted transaction, run apply to recover before replacing or removing NodeUp'
            }
        }
        return $lock
    } catch { $lock.Dispose(); throw }
}

function Remove-NodeUpInstallation {
    foreach ($path in $cfgDir,$config,$stateDir) { Assert-TrustedPath $path }
    $profileData=Get-Content -LiteralPath $config -Raw | ConvertFrom-Json
    if ($profileData.state_dir -ne $stateDir -or !($profileData.app_id -gt 0)) {
        throw 'Nonstandard profile or state directory, remove manually'
    }
    foreach ($pattern in '*.json','*\node.json','nodes\*.json') {
        $pathPattern=Join-Path ([WildcardPattern]::Escape($cfgDir)) $pattern
        foreach ($file in Get-ChildItem -Path $pathPattern -File -ErrorAction SilentlyContinue) {
            if ($file.FullName -eq $config) { continue }
            Assert-TrustedPath $file.FullName
            if ((Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json).state_dir) {
                throw 'Multiple profiles, remove manually'
            }
        }
    }
    if (Test-Path -LiteralPath $scripts) {
        Assert-TrustedPath $scripts
        Assert-TrustedPath (Join-Path $scripts 'updater.ps1')
    }
    $lock=Open-InstalledState
    $saved=@()
    try {
        $taskName='Nodely Algorand Updater'
        $tasks=@(Get-ScheduledTask -TaskPath '\' -ErrorAction Stop | Where-Object { $_.TaskName -eq $taskName })
        if ($tasks.Count) {
            $expected='-NoProfile -NonInteractive -File "{0}" apply "{1}" -LogFile "{2}"' -f (Join-Path $scripts 'updater.ps1'),$config,$logFile
            $actions=$tasks[0].Actions
            if ($actions.Count -ne 1 -or $actions[0].Execute -ne $powershell -or
                $actions[0].Arguments -notin $expected,("-ExecutionPolicy RemoteSigned "+$expected)) {
                throw 'Scheduled task belongs to another installation'
            }
            $backups=Join-Path $cfgDir 'scheduler-backups'
            if (Test-Path -LiteralPath $backups) { Assert-TrustedPath $backups }
            # A poll takes the updater lock before it changes anything. With the lock held here, a task the scheduler
            # still reports as running has not reached it, so stopping it cannot interrupt an apply. Without a state
            # directory there is no lock, and a running task is still refused.
            # Printed after the folder moves below, with the path the definition ends up at.
            $saved=@(Remove-ManagedTask $taskName $backups -StopRunning:($null -ne $lock))
            if (Get-ScheduledTask -TaskPath '\' -ErrorAction Stop | Where-Object { $_.TaskName -eq $taskName }) {
                throw 'Scheduled task still registered'
            }
        }
    } finally { $lock.Dispose() }
    $suffix='.removed-'+[guid]::NewGuid().ToString('N')
    $moved=$false
    try {
        foreach ($path in $cfgDir,$scripts) {
            if (Test-Path -LiteralPath $path) {
                [IO.Directory]::Move($path,$path+$suffix)
                if ($path -eq $cfgDir) { $moved=$true }
                Write-Line '' "Saved $path$suffix"
            }
        }
    } finally {
        $prefix='Saved scheduler definition '+$cfgDir+[IO.Path]::DirectorySeparatorChar
        foreach ($line in $saved) {
            if ($moved -and $line.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) {
                $line='Saved scheduler definition '+$cfgDir+$suffix+$line.Substring($prefix.Length-1)
            }
            $line
        }
    }
}
