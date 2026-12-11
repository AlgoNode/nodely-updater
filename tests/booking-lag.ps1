param([string]$Snapshots,[string]$Outcome,[long]$HostTime)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../lib/windows.ps1')
$pins=Read-JsonFile (Join-Path $PSScriptRoot '../lib/contract-pins.json')
$fixture=Join-Path $Snapshots "lag-$Outcome"
function Get-Date { return [DateTimeOffset]::FromUnixTimeSeconds($HostTime) }
function Get-AlgodJson([string]$Route,[switch]$Optional,[string]$PublicEndpoint) {
    $name=Get-ProgramDigest ([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Route)))
    $json=[IO.File]::ReadAllText((Join-Path $fixture "$name.json"))
    $data=(ConvertFrom-Json ('{"data":'+$json+'}')).data
    # The capture stores an absent box (404) as {}; the production reader returns nothing for it.
    if ($Optional -and $Route.Contains('/box?') -and !@($data.PSObject.Properties).Count) { return $null }
    return ,$data
}
function Get-Decision {
    $cfg=Read-JsonFile (Join-Path $fixture 'config.json')
    $tip=@{round=$cfg.round;time=$cfg.timestamp}
    $snapshot=Get-GateSnapshot $tip $pins (Get-AlgodJson '/v2/participation')
    Assert-That ($null -ne $snapshot) 'Unstable capture'
    return $tip
}
function Start-Sleep([int]$Seconds) {
    Assert-That ($Seconds -eq 2 -and !$script:waited) 'Unexpected retry'
    $script:waited=$true
    $script:fixture=Join-Path $Snapshots $Outcome
}
$staged=Get-Decision
Assert-That ($staged.target -and $staged.time -eq $HostTime-4) 'Expected a booked window and a lagging block'
try {
    $fresh=Wait-StagedBooking $staged
    Assert-That ($Outcome -eq 'opened' -and (Test-BookingWindow $fresh $HostTime)) 'Unexpected start decision'
} catch {
    if ($Outcome -eq 'opened' -or $_.Exception.Message -cne 'Authorization or installation changed during staging') { throw }
}
Assert-That $waited 'Client skipped the wait'
