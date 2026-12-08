# Non-interactive enrollment through the shared PowerShell libraries against a
# private ledger. Any prompt is an error, so the automated path is proven.
param([string]$Config,[string]$LastRound,[string]$MnemonicOut)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. (Join-Path $root 'lib/windows.ps1')
. (Join-Path $root 'lib/delegation.ps1')
$cfg=Read-JsonFile $Config
$policy=Read-JsonFile (Join-Path $root 'release-sources.json')
$Action='scheduler-preflight'; $script:endpoint=$cfg.algod_url
$localClient=New-HttpClient $false
$terminal=$true
$enrollMode='ed25519'; $enrollAddress=''; $enrollExpiry=[uint64]$LastRound
$enrollAssumeYes=$true; $enrollMnemonicOut=$MnemonicOut
function Read-Host([string]$Prompt) { throw "Unexpected question: $Prompt" }
function Show-DelegationPayment($Request) {
    Assert-That (!$script:paid -and $Request.delegate) 'Duplicate or incorrect payment request'
    $null=Invoke-EnrollmentGoal @('clerk','send','-f',$Request.owner,'-t',$Request.escrow,'-a',"$($Request.amount)",'--noteb64=')
    $script:paid=$true
}
try {
    Start-DelegationEnrollment (Get-Decision) $Config
    Assert-That ((Get-Decision).enrolled.Count -eq 1) 'No live grant after enrollment'
    $words=@((Get-Content -LiteralPath $MnemonicOut -Raw).Trim() -split '\s+')
    Assert-That ($words.Count -eq 25) 'Mnemonic file does not hold 25 words'
    Write-Output 'PASS non-interactive PowerShell enrollment settled the grant and wrote 25 words'
} finally { $localClient.Dispose() }
