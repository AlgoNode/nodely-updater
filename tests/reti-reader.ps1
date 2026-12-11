# Exercise the read-only PowerShell decoder against the private registry fixture.
param([string]$Endpoint,[string]$TokenFile,[uint64]$App,[uint64]$Registry,[uint64]$Round,[int]$Expected,[uint64]$Delegation,[string]$PoolKey)
$ErrorActionPreference='Stop'
. (Join-Path (Split-Path $PSScriptRoot) 'lib/windows.ps1')
Assert-That ($Endpoint -match '^127\.0\.0\.1:[0-9]+$') 'Private loopback fixture required'
$script:endpoint='http://'+$Endpoint
$cfg=@{app_id=$App;reti_node=1;reti_validator=1;token_file=$TokenFile}
$localClient=New-HttpClient $false
try {
    # The gate under test is on the format path: its permits carry the booking kind byte.
    $tip=@{round=$Round;tiers=$true}
    $globals=@{'cmVnaXN0cnk='=@{type=2;uint=$Registry}}
    $permit=Get-DelegatedConsent $tip $globals 0 @($PoolKey) $Delegation
    Assert-That (!$tip.retry -and ([bool]$permit -eq [bool]$Expected)) 'Unexpected registry consent'
    if ($Expected) {
        Assert-That ($permit.owner -cmatch '^72[0-9a-f]{32}-[a-f0-9]{64}-[a-f0-9]{274}$' -and $permit.permit.Length -eq 112) 'Invalid registry witness'
    }
} finally { $localClient.Dispose() }
