# The confirmed funding PAY at round 1000 is outside the accessible interval
# for a new settlement when the chain tip reaches 2001.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. (Join-Path $root 'lib/windows.ps1')
. (Join-Path $root 'lib/delegation.ps1')
$addr=(Read-JsonFile (Join-Path $PSScriptRoot 'fixtures/reti-enrollment-scope.json')).owner
$request=@{owner=$addr;escrow=$addr;start=1;expiry=2200;registry=5;kind=0;amount=7}
$reads=New-Object 'System.Collections.Generic.List[int]'
function Get-EnrollmentBox($App,$Key) { return '' }
function Get-AlgodJson($Route) {
    if ($Route -ceq '/v2/status') { return @{'last-round'=2001} }
    if ($Route -ceq "/v2/accounts/${addr}?exclude=all") { return @{address=$addr;amount=7;round=2001} }
    if ($Route -match '^/v2/blocks/([0-9]+)\?format=json$') {
        $r=[int]$matches[1]; $reads.Add($r)
        $block=@{rnd=$r;txns=@()}
        if ($r -eq 1000) { $block.txns=@(@{txn=@{type='pay';snd=$addr;rcv=$addr;amt=7}}) }
        return @{block=$block}
    }
    throw "Unexpected ledger read $Route"
}
function Submit-Enrollment { throw 'Attempted to settle an expired proof' }
try { Wait-Enrollment $request '.' ''; throw 'Accepted stale funding' }
catch { Assert-That ($_.Exception.Message -like '*no matching payment in the proof window*') $_.Exception.Message }
Assert-That ($reads.Count -eq 1001 -and $reads[0] -eq 1001 -and $reads[-1] -eq 2001) 'Scanned the wrong proof interval'
'PASS Windows funding one round too old cannot settle or trigger another payment'
