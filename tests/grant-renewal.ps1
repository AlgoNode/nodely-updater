# Native enrollment logic against the private ledger supplied by grant-renewal.sh.
param([string]$Config,[string]$DelegateAddress,[string]$LastRound)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. (Join-Path $root 'lib/windows.ps1')
. (Join-Path $root 'lib/delegation.ps1')
$cfg=Read-JsonFile $Config
$policy=Read-JsonFile (Join-Path $root 'release-sources.json')
$Action='scheduler-preflight'; $script:endpoint=$cfg.algod_url
$localClient=New-HttpClient $false
function Read-Host([string]$Prompt) {
    if ($Prompt -eq 'Choose 1, 2 or 3') { return '3' }
    if ($Prompt -like '*wallet address*') { return $DelegateAddress }
    if ($Prompt -like 'Last round*') { return $LastRound }
    if ($Prompt -like '*Type yes*') { return 'yes' }
    throw "Unexpected question: $Prompt"
}
function Show-DelegationPayment($Request) {
    Assert-That (!$script:paid -and $Request.delegate -ceq $DelegateAddress) 'Duplicate or incorrect payment request'
    $null=Invoke-EnrollmentGoal @('clerk','send','-f',$Request.owner,'-t',$Request.escrow,'-a',"$($Request.amount)",'--noteb64=')
    $script:paid=$true
    throw 'Test interrupted after owner funded escrow'
}
try {
    try { Start-DelegationEnrollment (Get-Decision) $Config; throw 'Expected interruption' }
    catch { if ($_.Exception.Message -cne 'Test interrupted after owner funded escrow') { throw } }
    Start-DelegationEnrollment (Get-Decision) $Config
    Assert-That ((Get-Decision).enrolled.Count -eq 1) 'No live grant after resuming funded request'
} finally { $localClient.Dispose() }
