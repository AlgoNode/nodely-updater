# Native PowerShell and goal.exe, isolated ledger, no service or scheduled task.
param([Parameter(Mandatory)][string]$BinaryDir)
$ErrorActionPreference='Stop'
$root=(Resolve-Path (Join-Path $PSScriptRoot '..')).Path
. "$root/lib/windows.ps1"
. "$root/lib/delegation.ps1"
$policy=Read-JsonFile "$root/release-sources.json"
$work=Join-Path ([IO.Path]::GetTempPath()) ('nodeup-grant-'+[guid]::NewGuid().ToString('N'))
$null=[IO.Directory]::CreateDirectory($work)
$net=Join-Path $work 'network'
$env:ALGORAND_DATA=Join-Path $net 'Node'
$cfg=[pscustomobject]@{state_dir=(Join-Path $work 'state');data_dir=$env:ALGORAND_DATA;binary_dir=(Resolve-Path $BinaryDir).Path;token_file=(Join-Path $env:ALGORAND_DATA 'algod.admin.token')}
$goal=Join-Path $cfg.binary_dir 'goal.exe'
$env:PATH=$cfg.binary_dir+';'+$env:PATH
$localClient=New-HttpClient $false
try {
    $legacy=Read-JsonFile "$root/tests/fixtures/v050-delegation-request.json"
    $assembly=Get-EscrowProgram $legacy $work
    Assert-That ($assembly.escrow -ceq $legacy.escrow -and (Get-SettlementDeadline $legacy) -eq 50000) 'Legacy escrow or refund round changed'
    $template='{"Genesis":{"LastPartKeyRound":1000,"Wallets":[{"Name":"Validator","Stake":0.5,"Online":true},{"Name":"Other","Stake":99.5,"Online":true}]},"Nodes":[{"Name":"Node","Wallets":[{"Name":"Validator","ParticipationOnly":false}]}]}'
    [IO.File]::WriteAllText("$work/template",$template,[Text.Encoding]::ASCII)
    & $goal network create --devMode -r $net -n delegationqa -t "$work/template"
    Assert-That ($LASTEXITCODE -eq 0) 'Could not create private network'
    & "$BinaryDir/algocfg.exe" set -d $env:ALGORAND_DATA -p EndpointAddress -v '127.0.0.1:0'
    Assert-That ($LASTEXITCODE -eq 0) 'Could not set private listener'
    & $goal network start -r $net
    Assert-That ($LASTEXITCODE -eq 0) 'Could not start private node'
    $listen=[IO.File]::ReadAllText("$env:ALGORAND_DATA/algod.net").Trim()
    Assert-That ($listen -cmatch '^127\.0\.0\.1:[0-9]+$') 'Expected private loopback endpoint'
    $script:endpoint='http://'+$listen
    $genesis=Read-JsonFile "$env:ALGORAND_DATA/genesis.json"
    Assert-That ($genesis.network -ceq 'delegationqa') 'Unexpected private genesis'
    $owner=($genesis.alloc | Where-Object { $_.comment -ceq 'Validator' }).addr
    $accounts=@(foreach ($i in 1..3) { ((Invoke-EnrollmentGoal @('account','new')) -split ' ')[-1] })
    $delegateAddress=$accounts[2]
    function New-TestApp([string[]]$Arguments) {
        $output=@(Invoke-EnrollmentGoal (@('app','create','--creator',$owner)+$Arguments))
        $id=($output | Where-Object { $_ -match 'Created app with app index' }) -split ' '
        Assert-That ($id[-1] -cmatch '^[1-9][0-9]*$') 'Missing application ID'
        return [uint64]$id[-1]
    }
    $registry=New-TestApp @('--approval-prog',"$root/contract/delegation/approval.teal",'--clear-prog',"$root/contract/delegation/clear.teal",'--global-ints','3','--global-byteslices','0','--local-ints','0','--local-byteslices','0','--extra-pages','1')
    $null=Invoke-EnrollmentGoal @('clerk','send','-f',$owner,'-t',(Get-EnrollmentAppAddress $registry),'-a','100000')
    $roster='0003'+(Get-AddressHex $owner)+(Get-AddressHex $accounts[0])+(Get-AddressHex $accounts[1])
    $gate=New-TestApp @('--approval-prog',"$root/contract/approval.teal",'--clear-prog',"$root/contract/clear.teal",'--global-ints','17','--global-byteslices','44','--local-ints','0','--local-byteslices','0','--extra-pages','4','--box','str:install.sh','--foreign-app',"$registry",'--app-arg','b64:Jd3UeA==','--app-arg',('b64:'+ [Convert]::ToBase64String((ConvertFrom-Hex $roster))),'--app-arg',"addr:$owner",'--app-arg','int:0','--app-arg',"int:$registry",'--app-arg','int:259200','--fee','10000')
    Add-Member -InputObject $cfg -NotePropertyName app_id -NotePropertyValue $gate
    Add-Member -InputObject $cfg -NotePropertyName creator -NotePropertyValue $owner
    Add-Member -InputObject $cfg -NotePropertyName genesis_hash -NotePropertyValue (Get-AlgodJson '/versions').genesis_hash_b64
    Write-AtomicJson "$work/profile.json" $cfg
    $Action='scheduler-preflight'
    $tip=Get-Decision
    function Read-Host([string]$Prompt) {
        if ($Prompt -eq 'Choose 1, 2 or 3') { return '3' }
        if ($Prompt -like '*wallet address*') { return $delegateAddress }
        if ($Prompt -like 'Last round*') { return '900' }
        if ($Prompt -like '*Type yes*') { return 'yes' }
        throw "Unexpected question: $Prompt"
    }
    $render=(Get-Command Show-DelegationPayment).ScriptBlock
    Copy-Item "$work/profile.json" "$work/wrong-wallet.json"
    function Show-DelegationPayment($Request) {
        $script:wrongRequest=$Request
        throw 'test interrupt before payment'
    }
    try { Start-DelegationEnrollment $tip "$work/wrong-wallet.json"; throw 'Expected interruption' }
    catch { if ($_.Exception.Message -cne 'test interrupt before payment') { throw } }
    $wrongSender=$accounts[0]
    $null=Invoke-EnrollmentGoal @('clerk','send','-f',$owner,'-t',$wrongSender,'-a',"$($wrongRequest.amount + 200000)")
    $null=Invoke-EnrollmentGoal @('clerk','send','-f',$wrongSender,'-t',$wrongRequest.escrow,'-a',"$($wrongRequest.amount)",'--noteb64=')
    function Show-DelegationPayment($Request) { throw 'Displayed a second payment QR' }
    $before=Get-FileHash "$work/wrong-wallet.json"
    try { Start-DelegationEnrollment $tip "$work/wrong-wallet.json"; throw 'Accepted a different sender' }
    catch { if ($_.Exception.Message -notlike '*no matching payment in the proof window*') { throw } }
    Assert-That ((Get-FileHash "$work/wrong-wallet.json").Hash -ceq $before.Hash) 'Wrong-wallet payment changed the profile'
    'PASS Windows wrong-wallet funding refused without a second QR or a profile change'
    $script:interrupted=$false
    function Show-DelegationPayment($Request) {
        Assert-That ($Request.owner -ceq $owner -and $Request.delegate -ceq $delegateAddress) 'Wrong funding identities'
        & $render $Request
        if (!$script:interrupted) { $script:interrupted=$true; $script:expectedD=$Request.escrow; throw 'test interrupt before payment' }
        Assert-That ($Request.escrow -ceq $script:expectedD) 'Resume changed the destination'
        # --note is an ordinary empty note. Use a raw unsigned payment to avoid
        # PowerShell 5.1 dropping empty arguments in native command invocations.
        $null=Invoke-EnrollmentGoal @('clerk','send','-f',$owner,'-t',$Request.escrow,'-a',"$($Request.amount)",'--noteb64=')
    }
    try { Start-DelegationEnrollment $tip "$work/profile.json"; throw 'Expected interruption' }
    catch { if ($_.Exception.Message -cne 'test interrupt before payment') { throw } }
    Start-DelegationEnrollment $tip "$work/profile.json"
    $cfg=Read-JsonFile "$work/profile.json"
    $tip=Get-Decision
    Assert-That ($tip.enrolled.Count -eq 1 -and $cfg.delegation_grants.Count -eq 1) 'No live grant after settlement'
    'PASS Windows private-ledger interrupted enrollment, wallet PAY, D-funded settlement and preflight'
    $grantFile=@(Get-ChildItem -LiteralPath $work -Filter 'profile.json.delegation-*.json')[0].FullName
    $grant=Read-JsonFile $grantFile
    $terminal=$true
    $Action='revoke-delegation'
    $grantId=Get-AddressHex $grant.escrow
    $priorFile=Join-Path $work "revoke-$grantId.json"
    $round=Get-SyncedRound
    $expired=New-EnrollmentRequest @{version=2;kind=1;owner=$owner;delegate=$owner;scope=$grantId;genesis=$grant.genesis;
        registry=$registry;expiry=$round;min_fee=1000;amount=131700;start=($round-2)} $priorFile $work
    $priorHash=Get-Sha $priorFile
    $null=Invoke-EnrollmentGoal @('clerk','send','-f',$owner,'-t',$expired.escrow,'-a','131700','--noteb64=')
    function Show-DelegationPayment($Request) {
        Assert-That ($Request.kind -eq 1 -and $Request.owner -ceq $owner -and $Request.delegate -ceq $owner -and
            $Request.escrow -cne $grant.escrow -and $Request.amount -eq 131700) 'Unexpected revocation payment'
        $null=Invoke-EnrollmentGoal @('clerk','send','-f',$owner,'-t',$Request.escrow,'-a',"$($Request.amount)",'--noteb64=')
    }
    Invoke-DelegationManagement $grantFile
    Assert-That ((Get-Sha "$priorFile.$($expired.escrow).saved") -ceq $priorHash -and
        (Read-JsonFile $priorFile).escrow -cne $expired.escrow) 'Expired revocation was lost or reused'
    Assert-That ((Get-EnrollmentBox $registry (Get-AddressHex $grant.escrow)).EndsWith('00')) 'Revocation did not invalidate grant'
    Invoke-DelegationManagement $grantFile
    $round=Get-SyncedRound
    $refundFile="$work/refund.json"
    $refund=New-EnrollmentRequest @{version=2;kind=0;owner=$owner;delegate=$delegateAddress;scope=$grant.scope;genesis=$grant.genesis;
            registry=$registry;expiry=($round+2);min_fee=1000;amount=3281300;start=$round} $refundFile $work
    $null=Invoke-EnrollmentGoal @('clerk','send','-f',$owner,'-t',$refund.escrow,'-a','3281300','--noteb64=')
    $Action='refund-delegation'
    try { Invoke-DelegationManagement $refundFile; throw 'Early refund accepted' }
    catch { if ($_.Exception.Message -notlike 'Escrow refundable after round *') { throw } }
    $null=Invoke-EnrollmentGoal @('clerk','send','-f',$owner,'-t',$owner,'-a','1')
    $before=Get-UInt (Get-AlgodJson "/v2/accounts/${owner}?exclude=all").amount
    Invoke-DelegationManagement $refundFile
    $after=Get-UInt (Get-AlgodJson "/v2/accounts/${owner}?exclude=all").amount
    Assert-That ($after-$before -eq 3280300) 'Refund did not close balance to original sender minus one fee'
    Invoke-DelegationManagement $refundFile
    'PASS Windows wallet revocation, early refund refusal, permissionless refund and repeat calls'

} finally {
    $localClient.Dispose()
    if ([IO.Directory]::Exists($net)) { & $goal network stop -r $net }
    if ([IO.Directory]::Exists($work)) { [IO.Directory]::Delete($work,$true) }
}
