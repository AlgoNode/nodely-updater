# B110: a block between the decision and a box read must not fail a booking request. Every value comes from one
# round, so New-UnsignedBooking repeats the decision and all reads at the new round, at most five times.
# Offline: the decision, algod and the transaction writer are stubs; the box reads and round checks are real.
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../lib/windows.ps1')
. (Join-Path $PSScriptRoot '../lib/delegation.ps1')
$cfg=[pscustomobject]@{app_id=7;reti_validator=$null}
$terminal=$false
$target='ab'*32
$key='11'*32
# The ledger: Get-Decision reads round $ledger. A box read listed in $moves (1 = the first read of the run) sees a
# new block first, so it answers at a newer round than the decision's.
function Get-Decision {
    $script:decisions++
    return @{round=$script:ledger;public=$false;enrolled=@('fixture');tiers=$true;gateFormat=2;retry=$false
        bookingTerms=@{cycle=2;key=$key;consent='Y29uc2VudA==';members='22'*32}}
}
function Get-AlgodJson([string]$Route,[switch]$Optional,[string]$PublicEndpoint) {
    Assert-That ($Optional -and $Route -like '/v2/applications/7/box?name=b64:*') "Unexpected route $Route"
    $script:boxCalls++
    if ($script:moves -eq 'all' -or $script:boxCalls -in $script:moves) { $script:ledger++ }
    $name=[uri]::UnescapeDataString($Route.Substring($Route.IndexOf('b64:')+4))
    $hex=ConvertTo-Hex ([Convert]::FromBase64String($name))
    # The receipt b||key exists; the release record has an approval, a manifest, flags 0 and the rest of a format record.
    $value=switch ($hex.Substring(0,2)) { '62' { 'cd'*56 } '74' { 'ee'*64+'00'+'ff'*32 } default { throw "Unexpected box $hex" } }
    return [pscustomobject]@{round=[long]$script:ledger;name=$name;value=[Convert]::ToBase64String((ConvertFrom-Hex $value))}
}
function New-RequestWork([string]$Output) { return [IO.Directory]::CreateDirectory((Join-Path $scratch ([guid]::NewGuid()))).FullName }
function Add-RequestContext($Ctx,$Gate,[string]$Work,[uint64]$Until) {
    Assert-That $Ctx.ContainsKey('receipt') 'The receipt is read in the snapshot'
    $Ctx.delegate='fixture'; $Ctx.grants='33'*32; $Ctx.refs=@(); $Ctx.permitRent=0; $Ctx.fee=1000; $Ctx.escrow='fixture'; $Ctx.terms=$Gate.bookingTerms
}
function Write-UnsignedGroup { "Unsigned group at round $($Gate.round)" }
$scratch=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) "nodeup-race-$PID")).FullName
function Invoke-Race($Moves) {
    $script:moves=$Moves; $script:ledger=100; $script:decisions=0; $script:boxCalls=0
    $out=Join-Path $scratch "out-$([guid]::NewGuid())"
    $lines=@(New-UnsignedBooking (Get-Decision) $target 900 0 $out 2>$null)
    return @{lines=$lines;decisions=$script:decisions}
}
try {
    foreach ($moves in @(1),@(2)) {
        $r=Invoke-Race $moves
        Assert-That ($r.lines -contains 'Unsigned group at round 101' -and $r.decisions -eq 2) "Expected one retry for a block before read $moves"
    }
    'PASS a block before the receipt or the release read: one new decision and the request at the new round'
    $r=Invoke-Race @()
    Assert-That ($r.lines -contains 'Unsigned group at round 100' -and $r.decisions -eq 1) 'Expected no retry on a quiet ledger'
    'PASS a quiet ledger: one decision, no retry'
    $refused=$false
    try { $null=Invoke-Race 'all' } catch {
        Assert-That ($_.Exception.Message -ceq 'Release changed during booking preparation, retry') "Unexpected refusal: $($_.Exception.Message)"
        $refused=$true
    }
    Assert-That ($refused -and $script:decisions -eq 5) 'Expected five decisions, then the refusal'
    'PASS a ledger that moves at every read: five attempts, then the same refusal'
} finally { [IO.Directory]::Delete($scratch,$true) }
