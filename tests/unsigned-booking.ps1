param([string]$Config,[string]$Target,[string]$OutputPath,[switch]$Priority)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. (Join-Path $root 'lib/windows.ps1')
. (Join-Path $root 'lib/delegation.ps1')
$cfg=Read-JsonFile $Config
$Action='booking-request'
$script:endpoint=$cfg.algod_url
$localClient=New-HttpClient $false
try { New-UnsignedBooking (Get-Decision) $Target 800 0 $OutputPath -Priority:$Priority }
finally { $localClient.Dispose() }
