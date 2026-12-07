# Exercise the PowerShell wizard's owner and assignment checks before payment.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. (Join-Path $root 'lib/windows.ps1')
. (Join-Path $root 'lib/delegation.ps1')
$fixture=Read-JsonFile (Join-Path $PSScriptRoot 'fixtures/reti-enrollment-scope.json')
$cfg=@{app_id=9}
$gate=@{matchingAccounts=@($fixture.pool101,$fixture.pool100)}
$ownerHex=Get-AddressHex $fixture.owner
$managerHex=Get-AddressHex $fixture.manager
$slots='000000000000006400000000000000650000000000000000'
$assignment=('0'*48)+$slots+('0'*288)
$prefix='0000000000000001'
$roles=$prefix+$ownerHex+$managerHex+$assignment
function Get-EnrollmentBox($App,$Key) {
    Assert-That ($App -eq 10 -and $Key -ceq ('76'+$prefix)) 'Unexpected box'
    return $roles
}
function Get-AlgodJson($Route) {
    if ($Route -ceq '/v2/applications/10') {
        return @{params=@{'global-state'=@(@{key='bnVtVg==';value=@{type=2;uint=1}})}}
    }
    throw 'Pool display metadata unavailable'
}
function Get-EnrollmentAppAddress($Id) { return $fixture."pool$Id" }
function Get-EnrollmentAddress($Hex,$Work) {
    Assert-That ($Hex -ceq (Get-AddressHex $fixture.owner)) 'Expected current owner'
    return $fixture.owner
}
function Test-Refusal($Reason) {
    try { $null=Get-EnrollmentScope $gate 10 '.' }
    catch { Assert-That ($_.Exception.Message -like "*$Reason*") $_.Exception.Message; return }
    throw "Accepted an invalid assignment ($Reason)"
}
$result=Get-EnrollmentScope $gate 10 '.'
Assert-That ($result.scope -ceq $fixture.scope -and $result.subjects.Count -eq 1 -and $result.subjects[0] -ceq $fixture.owner -and $result.validator -eq 1 -and $result.node -eq 2) 'Wrong owner or scope'
$roles=$prefix+('0'*64)+$managerHex+$assignment
Test-Refusal 'no owner'
$roles=$prefix+$ownerHex+$managerHex+$slots+$slots+('0'*288)
Test-Refusal 'multiple Reti assignments'
$roles=$prefix+$ownerHex+$managerHex+$assignment
$gate.matchingAccounts=@($fixture.pool100)
Test-Refusal 'incomplete'
$roles=''
Test-Refusal 'Invalid Reti validator record'
'PASS Reti enrollment selects the owner of the exact pool set and refuses unresolved or ambiguous assignments'
$addr=$fixture.pool100
function Invoke-RestMethod($Uri,$TimeoutSec,$MaximumRedirection) {
    $script:lookedUp=$true
    if (!$response) { throw 'NFD unavailable' }
    return $response
}
$response=[pscustomobject]@{$addr=@{name='validator.algo'}}
Assert-That ((Get-EnrollmentNfd $addr mainnet mainnet) -ceq 'validator.algo') 'Missing valid NFD label'
$response=[pscustomobject]@{$addr=@{name="invalid.algo`n"}}
Assert-That ($null -eq (Get-EnrollmentNfd $addr mainnet mainnet)) 'Displayed malformed NFD label'
$script:lookedUp=$false
$response=$null
Assert-That ($null -eq (Get-EnrollmentNfd $addr private mainnet) -and !$script:lookedUp) 'Queried NFD for a private network'
Assert-That ($null -eq (Get-EnrollmentNfd $addr mainnet mainnet) -and $script:lookedUp) 'Unavailable NFD service interrupted enrollment'
'PASS NFD display validates the label, skips private networks and tolerates an unavailable service'
