# Run Windows PowerShell against the same immutable ledger snapshots as Bash.
param([Parameter(Mandatory)][string]$Snapshots)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../lib/windows.ps1')
$pins=Read-JsonFile (Join-Path $PSScriptRoot '../lib/contract-pins.json')
function Get-AlgodJson([string]$Route,[switch]$Optional,[string]$PublicEndpoint) {
    $name=Get-ProgramDigest ([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Route)))
    $path=Join-Path $fixture "$name.json"
    if (!(Test-Path -LiteralPath $path)) { throw "Uncaptured route $Route" }
    $json=[IO.File]::ReadAllText($path)
    return ,(ConvertFrom-Json ('{"data":'+$json+'}')).data
}
foreach ($phase in 'booked','revoked') {
    $fixture=Join-Path $Snapshots $phase
    $cfg=Read-JsonFile (Join-Path $fixture 'config.json')
    foreach ($Action in 'check','scheduler-preflight') {
        foreach ($public in '','https://fixture.invalid') {
            $tip=@{round=$cfg.round;time=$cfg.timestamp}
            $keys=Get-AlgodJson '/v2/participation'
            $snapshot=Get-GateSnapshot $tip $pins $keys $public
            Assert-That ($null -ne $snapshot) 'Unstable capture'
            Assert-That ([bool]$tip.target -eq ($phase -eq 'booked')) "Unexpected $phase authorization"
            Assert-That ([bool]$tip.enrolled.Count -eq ($phase -eq 'booked')) "Unexpected $phase enrollment"
            Write-Output "PASS $phase $Action public=$([bool]$public)"
        }
    }
}
