# Run as the Windows user who owns the WSL distribution.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9._-]*$')][string]$Distribution,
    [Parameter(Mandatory)][ValidatePattern('^[a-z_][a-z0-9_-]*$')][string]$LinuxUser,
    [Parameter(Mandatory)][string]$Updater,
    [string]$Config,
    [Parameter(Mandatory)][string]$LogFile,
    [switch]$Force
)
$ErrorActionPreference='Stop'
$wsl=Join-Path $env:SystemRoot 'System32\wsl.exe'
if (!$Config) {
    $Config=& $wsl --distribution $Distribution --user $LinuxUser --exec /bin/bash $Updater select-node
    if ($LASTEXITCODE -ne 0 -or $Config -isnot [string]) { throw 'Linux node selection failed' }
}
foreach ($path in $Updater,$Config,$LogFile) {
    if (!$path.StartsWith('/') -or $path -match '["\\\x00-\x1f]') { throw 'Supply absolute Linux file paths' }
}
$wrapper=$Updater.Substring(0,$Updater.LastIndexOf('/')+1)+'examples/windows/wsl-apply.sh'
& $wsl --distribution $Distribution --user $LinuxUser --exec /bin/bash -n $wrapper
if ($LASTEXITCODE -ne 0) { throw "Cannot run /bin/bash or read $wrapper in WSL distribution $Distribution as $LinuxUser" }
& $wsl --distribution $Distribution --user nobody --exec /bin/sleep 0
if ($LASTEXITCODE -ne 0) { throw 'WSL keep-running task requires /bin/sleep for user nobody' }
foreach ($name in 'Register-ScheduledTask','Unregister-ScheduledTask','Start-ScheduledTask') {
    $null=Get-Command $name -ErrorAction Stop
}
$preflight=@('--distribution',$Distribution,'--user',$LinuxUser,'--exec','/bin/bash',$Updater,'scheduler-preflight','--onboard',$Config)
if ($Force) { $preflight+='--force' }
& $wsl @preflight
if ($LASTEXITCODE -ne 0) { throw 'Linux scheduler preflight refused registration' }
$name="Nodely Algorand Updater - $Distribution"
$keep="$name - Keep running"
# A foreground WSL client keeps the distro and its validator alive between polls.
$hold=New-ScheduledTaskAction -Execute $wsl -Argument "--distribution $Distribution --user nobody --exec /bin/sleep infinity"
$apply=New-ScheduledTaskAction -Execute $wsl -Argument ('--distribution {0} --user {1} --exec /bin/bash "{2}" "{3}" "{4}" "{5}"' -f $Distribution,$LinuxUser,$wrapper,$Updater,$Config,$LogFile)
$owner=[Security.Principal.WindowsIdentity]::GetCurrent().Name
$principal=New-ScheduledTaskPrincipal -UserId $owner -LogonType S4U
$pollTrigger=New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes((Get-Random -Minimum 1 -Maximum 6)) -RepetitionInterval (New-TimeSpan -Minutes 5)
$holdSettings=New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
$applySettings=New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 45) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
if ((Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) -or (Get-ScheduledTask -TaskName $keep -ErrorAction SilentlyContinue)) {
    throw "A scheduled task already exists for $Distribution"
}
Register-ScheduledTask -TaskName $keep -Action $hold -Trigger @((New-ScheduledTaskTrigger -AtStartup),$pollTrigger) -Principal $principal -Settings $holdSettings | Out-Null
try {
    Register-ScheduledTask -TaskName $name -Action $apply -Trigger $pollTrigger -Principal $principal -Settings $applySettings | Out-Null
} catch {
    Unregister-ScheduledTask -TaskName $keep -Confirm:$false
    throw
}
Start-ScheduledTask -TaskName $keep
