# Run from an elevated Windows PowerShell.
[CmdletBinding()]
param(
    [string]$Updater = 'C:\Program Files\Nodely Updater\updater.ps1',
    [string]$Config,
    [switch]$RemoteSigned
)
$ErrorActionPreference = 'Stop'
if (!$Config) {
    $Config=& $Updater select-node
    if (!$? -or $Config -isnot [string]) { throw 'Node selection failed' }
    . (Join-Path (Split-Path $Updater) 'lib/windows.ps1')
    Test-PrivateDirectory (Split-Path $Config)
    Test-PrivateDirectory $Config
}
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
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 45)
Register-ScheduledTask -TaskName 'Nodely Algorand Updater' -Action $action -Trigger $trigger -Settings $settings -User 'SYSTEM' -RunLevel Highest
