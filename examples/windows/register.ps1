# Run from an elevated PowerShell. Use a machine-wide Python installation protected by Administrator ACLs.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Python,
    [string]$Updater = 'C:\Program Files\Nodely Updater\updater.py',
    [string]$Config = 'C:\ProgramData\Nodely Updater\node.json'
)
$ErrorActionPreference = 'Stop'
foreach ($file in @($Python, $Updater, $Config)) {
    if (-not [IO.Path]::IsPathRooted($file) -or -not (Test-Path -LiteralPath $file -PathType Leaf)) {
        throw "Expected an existing absolute file path: $file"
    }
}
$action = New-ScheduledTaskAction -Execute $Python -Argument ('-EsB "{0}" apply "{1}" --log-file "{2}"' -f $Updater,$Config,(Join-Path (Split-Path $Config) 'updater.log'))
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Hours 1)
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 45)
Register-ScheduledTask -TaskName 'Nodely Algorand Updater' -Action $action -Trigger $trigger -Settings $settings -User 'SYSTEM' -RunLevel Highest
