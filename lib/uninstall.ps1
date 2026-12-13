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

function Open-InstalledState {
    if (!(Test-Path -LiteralPath $stateDir)) { return }
    Assert-TrustedPath $stateDir
    $lockPath=Join-Path $stateDir 'lock'
    if (Test-Path -LiteralPath $lockPath) { Assert-TrustedPath $lockPath }
    $lock=[IO.File]::Open($lockPath,'OpenOrCreate','ReadWrite','None')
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
            # Printed after the folder moves below, with the path the definition ends up at.
            $saved=@(Remove-ManagedTask $taskName $backups)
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
