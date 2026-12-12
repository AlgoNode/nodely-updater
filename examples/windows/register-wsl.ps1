# Run as the Windows user who owns the WSL distribution.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9._-]*$')][string]$Distribution,
    [ValidatePattern('^[a-z_][a-z0-9_-]*$')][string]$LinuxUser,
    [string]$Updater,
    [string]$Config,
    [string]$LogFile,
    [ValidateScript({ $_ -cmatch '\A[a-z][a-z0-9-]{0,31}\z' })][string]$Instance,
    [switch]$Refresh,[switch]$Uninstall,[switch]$Force
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'managed-task.ps1')
$name="Nodely Algorand Updater - $Distribution"
if ($Instance) { $name+=" ($Instance)" }
$keep="$name - Keep running"
if ($Uninstall) {
    if ($Refresh) { throw 'Choose refresh or uninstall' }
    $backups=Join-Path $env:LOCALAPPDATA 'Nodely Updater/Scheduler Backups'
    Remove-ManagedTask $name $backups
    Remove-ManagedTask $keep $backups
    return
}
if (!$LinuxUser -or !$Updater -or !$LogFile) { throw 'Supply LinuxUser, Updater and LogFile' }
$wsl=Join-Path $env:SystemRoot 'System32\wsl.exe'
if ($Instance -and !$Config) { throw 'Supply -Config for a named instance' }
if (!$Config) {
    $Config=& $wsl --distribution $Distribution --user $LinuxUser --exec /bin/bash $Updater select-node
    if ($LASTEXITCODE -ne 0 -or $Config -isnot [string]) { throw 'Linux node selection failed' }
}
foreach ($path in $Updater,$Config,$LogFile) {
    if (!$path.StartsWith('/') -or $path -match '["\\\x00-\x1f]') { throw 'Supply absolute Linux file paths' }
}
foreach ($task in Get-ScheduledTask -TaskName "Nodely Algorand Updater - $Distribution*" -TaskPath '\' -ErrorAction SilentlyContinue) {
    if ($task.TaskName -eq $name -or $task.TaskName -eq $keep) { continue }
    if ($task.Actions.Arguments -cmatch ('^--distribution '+[regex]::Escape($Distribution)+' .* "' + [regex]::Escape($Config) + '" ')) {
        throw 'Profile already scheduled under another instance'
    }
}
$wrapper=$Updater.Substring(0,$Updater.LastIndexOf('/')+1)+'examples/windows/wsl-apply.sh'
& $wsl --distribution $Distribution --user $LinuxUser --exec /bin/bash -n $wrapper
if ($LASTEXITCODE -ne 0) { throw "Cannot run /bin/bash or read $wrapper in WSL distribution $Distribution as $LinuxUser" }
& $wsl --distribution $Distribution --user nobody --exec /bin/sleep 0
if ($LASTEXITCODE -ne 0) { throw 'WSL keep-running task requires /bin/sleep for user nobody' }
foreach ($command in 'Register-ScheduledTask','Unregister-ScheduledTask','Start-ScheduledTask') {
    $null=Get-Command $command -ErrorAction Stop
}
$preflight=@('--distribution',$Distribution,'--user',$LinuxUser,'--exec','/bin/bash',$Updater,'scheduler-preflight','--onboard',$Config)
if ($Force) { $preflight+='--force' }
& $wsl @preflight
if ($LASTEXITCODE -ne 0) { throw 'Linux scheduler preflight refused registration' }
# A foreground WSL client keeps the distro and its validator alive between polls.
$hold=New-ScheduledTaskAction -Execute $wsl -Argument "--distribution $Distribution --user nobody --exec /bin/sleep infinity"
$apply=New-ScheduledTaskAction -Execute $wsl -Argument ('--distribution {0} --user {1} --exec /bin/bash "{2}" "{3}" "{4}" "{5}"' -f $Distribution,$LinuxUser,$wrapper,$Updater,$Config,$LogFile)
$owner=[Security.Principal.WindowsIdentity]::GetCurrent().Name
$principal=New-ScheduledTaskPrincipal -UserId $owner -LogonType S4U
$pollTrigger=New-ScheduledTaskTrigger -Once -At (Get-Date).AddSeconds((Get-Random -Minimum 1 -Maximum 291)) -RepetitionInterval (New-TimeSpan -Minutes 5)
$holdSettings=New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
$health=& $wsl --distribution $Distribution --user $LinuxUser --exec jq -er '.health_timeout//600' $Config
if ($LASTEXITCODE -ne 0 -or "$health" -notmatch '^[1-9][0-9]{0,4}$' -or [int]$health -gt 86400) { throw 'Invalid configured health timeout' }
$limit=New-TimeSpan -Seconds ([Math]::Max(2700,2100+[int]$health))
if ($Refresh) {
    Update-ManagedTask $keep $hold ([TimeSpan]::Zero)
    Update-ManagedTask $name $apply $limit
    return
}
$applySettings=New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit $limit -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
if ((Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) -or (Get-ScheduledTask -TaskName $keep -ErrorAction SilentlyContinue)) {
    throw "A scheduled task already exists for $Distribution"
}
Register-ScheduledTask -Description $managedTaskDescription -TaskName $keep -Action $hold -Trigger @((New-ScheduledTaskTrigger -AtStartup),$pollTrigger) -Principal $principal -Settings $holdSettings | Out-Null
try {
    Register-ScheduledTask -Description $managedTaskDescription -TaskName $name -Action $apply -Trigger $pollTrigger -Principal $principal -Settings $applySettings | Out-Null
} catch {
    Unregister-ScheduledTask -TaskName $keep -Confirm:$false
    throw
}
Start-ScheduledTask -TaskName $keep
try { & $wsl --distribution $Distribution --user $LinuxUser --exec /bin/bash $Updater scheduler-installed $Config } catch { }
exit 0
