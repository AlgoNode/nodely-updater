# -Request set-level (with -Level) or decline-release writes the automatic level group instead of a booking.
param([string]$Config,[string]$Target,[string]$OutputPath,[switch]$Priority,[string]$Request='booking-request',[string]$Level)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. (Join-Path $root 'lib/windows.ps1')
. (Join-Path $root 'lib/delegation.ps1')
$cfg=Read-JsonFile $Config
$Action=$Request
$policy=Read-JsonFile (Join-Path $root 'release-sources.json'); $arch='amd64'
$script:endpoint=$cfg.algod_url
$localClient=New-HttpClient $false
try {
    if ($Action -eq 'booking-request') { New-UnsignedBooking (Get-Decision) $Target 8000 0 $OutputPath -Priority:$Priority }
    elseif ($Action -eq 'set-level') { New-UnsignedLevel (Get-Decision) $Level '' $OutputPath }
    else { New-UnsignedLevel (Get-Decision) '' $Target $OutputPath }
}
finally { $localClient.Dispose() }
