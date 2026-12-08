# Run from an elevated Windows PowerShell.
[CmdletBinding()]
param(
    [string]$Updater = 'C:\Program Files\Nodely Updater\updater.ps1',
    [string]$Config,
    [switch]$Refresh,[switch]$Uninstall,
    [switch]$RemoteSigned
)
$ErrorActionPreference = 'Stop'
$trustRoot=[IO.Path]::GetDirectoryName($Updater)
# Authenticate the ACL checker before executing code from the selected installation.
$trustText=[IO.File]::ReadAllText((Join-Path $trustRoot 'lib/windows-trust.ps1')).Replace("`r`n","`n")
$sha=[Security.Cryptography.SHA256]::Create()
try { $digest=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($trustText))).Replace('-','').ToLowerInvariant() } finally { $sha.Dispose() }
if ($digest -cne '9175e0f02ec44a4204ae5235e42742111df5dedd9d4db2aecb0be11f3c64e543') { throw 'Unexpected privileged path checker' }
. ([ScriptBlock]::Create($trustText))
$helper=Join-Path $PSScriptRoot 'managed-task.ps1'
Assert-TrustedPath $helper
. $helper
$name='Nodely Algorand Updater'
if ($Uninstall) {
    if ($Refresh) { throw 'Choose refresh or uninstall' }
    $backups=Join-Path $trustRoot 'scheduler-backups'
    Assert-TrustedPath $trustRoot
    if ([IO.Directory]::Exists($backups)) { Assert-TrustedPath $backups }
    Remove-ManagedTask $name $backups
    return
}
Assert-TrustedUpdater $Updater
if (!$Config) {
    $Config=& $Updater select-node
    if (!$? -or $Config -isnot [string]) { throw 'Node selection failed' }
}
Assert-TrustedPath $Config
foreach ($file in @($Updater, $Config)) {
    if (-not [IO.Path]::IsPathRooted($file) -or -not (Test-Path -LiteralPath $file -PathType Leaf)) {
        throw "Expected an existing absolute file path: $file"
    }
}
$shell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$policyArg = if ($RemoteSigned) { '-ExecutionPolicy RemoteSigned ' } else { '' }
# SYSTEM gets machine tools and modules. A verifier available only to the
# interactive administrator cannot satisfy the scheduled job's dependency.
$previousPath=$env:Path
$previousModules=$env:PSModulePath
try {
    $env:Path=[Environment]::GetEnvironmentVariable('Path','Machine')
    $env:PSModulePath=(Join-Path (Split-Path $shell) 'Modules')+';'+(Join-Path $env:ProgramFiles 'WindowsPowerShell\Modules')
    $options=@('-NoProfile')
    if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected -or [Console]::IsErrorRedirected -or ([Environment]::GetCommandLineArgs() -contains '-NonInteractive')) { $options+='-NonInteractive' }
    if ($RemoteSigned) { $options+=@('-ExecutionPolicy','RemoteSigned') }
    & $shell @options -File $Updater scheduler-preflight $Config -Onboard
    if ($LASTEXITCODE -ne 0) { throw 'Windows scheduler preflight failed. See the error above.' }
} finally {
    $env:Path=$previousPath
    $env:PSModulePath=$previousModules
}
$action = New-ScheduledTaskAction -Execute $shell -Argument ($policyArg + ('-NoProfile -NonInteractive -File "{0}" apply "{1}" -LogFile "{2}"' -f $Updater,$Config,(Join-Path (Split-Path $Config) 'updater.log')))
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddSeconds((Get-Random -Minimum 0 -Maximum 290) + 1) -RepetitionInterval (New-TimeSpan -Minutes 5)
$health=(Get-Content -LiteralPath $Config -Raw | ConvertFrom-Json).health_timeout
$limit=New-TimeSpan -Seconds ([Math]::Max(2700,2100+[int]$health))
if ($Refresh) { Update-ManagedTask $name $action $limit; return }
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit $limit
Register-ScheduledTask -Description $managedTaskDescription -TaskName $name -Action $action -Trigger $trigger -Settings $settings -User 'SYSTEM' -RunLevel Highest
# Reporting is best effort after Task Scheduler has accepted the registration.
try { & $shell @options -File $Updater scheduler-installed $Config } catch { }
exit 0
