# Interactive enrollment only. Node polling never submits a transaction.
. (Join-Path $PSScriptRoot 'payment-qr.ps1')

# Whether a kmd process runs for the node's data directory (goal app info and app call start one on demand).
function Test-NodeKmd {
    $kmdId=0
    $pidFile=Join-Path (Join-Path $cfg.data_dir 'kmd-v0.5') 'kmd.pid'
    if (![IO.File]::Exists($pidFile) -or ![int]::TryParse([IO.File]::ReadAllText($pidFile).Trim(),[ref]$kmdId)) { return $false }
    # A pid file left by an exited kmd may name a reused process ID.
    $process=Get-Process -Id $kmdId -ErrorAction Ignore
    return [bool]($process -and $process.ProcessName -eq 'kmd')
}
# A kmd that a goal call started is stopped when the call ends, so it holds no file in the data directory after
# NodeUp exits. A kmd that was already running is the operator's and stays.
function Invoke-EnrollmentGoal([string[]]$Arguments) {
    $goal=Join-Path $cfg.binary_dir 'goal.exe'
    $kmdRunning=Test-NodeKmd
    try {
        & $goal -d $cfg.data_dir @Arguments
        if ($LASTEXITCODE -ne 0) { throw "goal failed during $($Arguments[0]) $($Arguments[1])" }
    } finally {
        if (!$kmdRunning -and (Test-NodeKmd)) {
            $preference=$ErrorActionPreference
            try {
                $ErrorActionPreference='Continue'
                $null=& $goal -d $cfg.data_dir kmd stop 2>&1
            } catch { } finally { $ErrorActionPreference=$preference }
        }
    }
}
function Get-EnrollmentAddress([string]$Hex,[string]$Work) {
    Assert-That ($Hex -cmatch '\A[0-9a-f]{64}\z') 'Invalid raw account'
    # Ask the installed goal to display a checksummed address from a public
    # SignedTxn encoding. This inspection-only record never enters a group.
    $path=Join-Path $Work 'inspect.txn'
    [IO.File]::WriteAllBytes($path,(ConvertFrom-Hex ('81a374786e82a3736e64c420'+$Hex+'a474797065a3706179')))
    $lines=@(Invoke-EnrollmentGoal @('clerk','inspect',$path))
    $address=(ConvertFrom-Json ($lines[1..($lines.Count-1)] -join "`n")).txn.snd
    Assert-That ($address -cmatch '\A[A-Z2-7]{58}\z' -and (Get-AddressHex $address) -ceq $Hex) 'Could not encode account'
    return $address
}
function Test-EnrollmentAddress([string]$Address,[string]$Work) {
    Assert-That ($Address -cmatch '\A[A-Z2-7]{58}\z') 'Invalid Algorand address'
    $hex=Get-AddressHex $Address
    Assert-That ($hex -cne ('0'*64) -and (Get-EnrollmentAddress $hex $Work) -ceq $Address) 'Invalid address checksum'
}
function Get-EnrollmentAppAddress([uint64]$Id) {
    $line=@(Invoke-EnrollmentGoal @('app','info','--app-id',"$Id") | Where-Object { $_ -match '^Application account:\s+[A-Z2-7]{58}\s*$' })
    Assert-That ($line.Count -eq 1) 'Could not identify application account'
    return ($line[0] -split ':',2)[1].Trim()
}
function Get-EnrollmentDigest([string]$Hex) {
    return Get-ProgramDigest ([Convert]::ToBase64String((ConvertFrom-Hex $Hex)))
}
function Get-EnrollmentBox([uint64]$App,[string]$Hex) {
    $encoded=[Convert]::ToBase64String((ConvertFrom-Hex $Hex))
    $box=Get-AlgodJson "/v2/applications/$App/box?name=b64:$([uri]::EscapeDataString($encoded))" -Optional
    if (!$box) { return '' }
    Assert-That ($box.name -ceq $encoded -and $box.value -is [string]) 'Unexpected registry box'
    return ConvertTo-Hex ([Convert]::FromBase64String($box.value))
}
# The grant request version a registry program takes, or 0 when the program is not recognized.
# Pinned programs need the pinned clear program. An upgraded registry is followed like its gate:
# it must be bound to the profile's gate and report an interface number this client knows.
function Get-RegistryVersion($Info,$Pins) {
    $code=''; $clear=''
    if ($Info.params.'approval-program' -is [string]) { $code=Get-ProgramDigest $Info.params.'approval-program' }
    if ($Info.params.'clear-state-program' -is [string]) { $clear=Get-ProgramDigest $Info.params.'clear-state-program' }
    if ($clear -and $clear -ceq $Pins.'clear-state-program') {
        if ($code -ceq $Pins.'approval-program' -or $code -ceq $Pins.'immutable-approval-program' -or $code -ceq $Pins.'v0.5.8-approval-program') { return 2 }
        if ($code -ceq $Pins.'v0.5.0-approval-program') { return 1 }
    }
    $bound=Get-GlobalUInt $Info.params.'global-state' 'Z2F0ZQ=='
    $format=Get-GlobalUInt $Info.params.'global-state' 'Zm9ybWF0'
    if ($cfg.app_id -and $null -ne $bound -and $bound -eq $cfg.app_id -and $null -ne $format -and $KnownRegistryFormats -contains $format) { return 2 }
    return 0
}
function Get-SettlementDeadline($Request) {
    if ($Request.version -eq 2) {
        $deadline=Get-UInt $Request.settle_by
        $first=Get-UInt $Request.start
        Assert-That ($first -gt 0 -and $deadline -gt $first -and
            $deadline -eq [Math]::Min([long]$Request.expiry,[long]$first+1200)) 'Invalid settlement deadline'
        return $deadline
    }
    Assert-That ($null -eq $Request.settle_by) 'Unexpected legacy settlement deadline'
    return Get-UInt $Request.expiry
}
function Get-EscrowProgram($Request,[string]$Work) {
    $scope=$Request.scope
    $nonce=$Request.nonce
    Assert-That ($scope -cmatch '\A[0-9a-f]{64}\z' -and $nonce -cmatch '\A[0-9a-f]{64}\z' -and $Request.kind -in 0,1) 'Invalid delegation scope or nonce'
    $registry=Get-UInt $Request.registry
    $expiry=Get-UInt $Request.expiry
    Assert-That ($registry -gt 0 -and $expiry -gt 0 -and ($Request.kind -eq 0 -or $Request.owner -ceq $Request.delegate)) 'Invalid delegation terms'
    $requestHex=('{0:x2}' -f [int]$Request.kind)+$scope+$nonce
    Assert-That ($Request.version -in 1,2) 'Unknown request version'
    $deadline=Get-SettlementDeadline $Request
    if ($Request.version -eq 2) { $requestHex+=('{0:x16}' -f $expiry) }
    $network=ConvertTo-Hex ([Convert]::FromBase64String($Request.genesis))
    Assert-That ($network.Length -eq 64) 'Invalid genesis hash'
    $params=(Get-AddressHex $Request.owner)+(Get-AddressHex $Request.delegate)+('{0:x16}{1:x16}' -f $registry,$deadline)+(Get-EnrollmentDigest ($network+$requestHex))
    $template=[IO.File]::ReadAllText((Join-Path $PSScriptRoot '../contract/delegation/escrow.teal'))
    $program=$template.Replace('TMPL_GRANT',$params)
    $source=Join-Path $Work 'escrow.teal'
    $plain=Join-Path $Work 'plain.teal'
    $binary=Join-Path $Work 'escrow.bin'
    $unsalted=Join-Path $Work 'plain.bin'
    [IO.File]::WriteAllText($source,$program,[Text.Encoding]::ASCII)
    [IO.File]::WriteAllText($plain,$program.Replace('#pragma version 13',"#pragma version 13`n#pragma autosalt false"),[Text.Encoding]::ASCII)
    $compiled=Invoke-EnrollmentGoal @('clerk','compile',$source,'-o',$binary)
    $null=Invoke-EnrollmentGoal @('clerk','compile',$plain,'-o',$unsalted)
    if ((Get-Sha $binary) -cne (Get-Sha $unsalted)) { return }
    Assert-That ($compiled -cmatch ': ([A-Z2-7]{58})(?: \(salted: [A-Z2-7]{58}\))?$') 'Unexpected goal compiler result'
    $d=([regex]::Match($compiled,': ([A-Z2-7]{58})(?: \(salted: [A-Z2-7]{58}\))?$')).Groups[1].Value
    return @{escrow=$d;params=$params;request=$requestHex;source=$source}
}
function New-EnrollmentRequest($Terms,[string]$Path,[string]$Work) {
    Test-EnrollmentAddress $Terms.owner $Work
    Test-EnrollmentAddress $Terms.delegate $Work
    if (![IO.File]::Exists($Path)) {
        if ($Terms.version -eq 2) { $Terms.settle_by=[Math]::Min([long]$Terms.expiry,[long]$Terms.start+1200) }
        $generator=[Security.Cryptography.RandomNumberGenerator]::Create()
        try {
            for ($n=0;$n -lt 128;$n++) {
                $nonce=New-Object byte[] 32
                $generator.GetBytes($nonce)
                $Terms.nonce=ConvertTo-Hex $nonce
                $assembly=Get-EscrowProgram $Terms $Work
                if (!$assembly) { continue }
                $Terms.escrow=$assembly.escrow
                $temp=Join-Path ([IO.Path]::GetDirectoryName($Path)) ([Guid]::NewGuid().ToString('N'))
                try {
                    [IO.File]::WriteAllText($temp,($Terms | ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
                    try { [IO.File]::Move($temp,$Path) }
                    catch [IO.IOException] { if (![IO.File]::Exists($Path)) { throw } }
                } finally { [IO.File]::Delete($temp) }
                break
            }
        } finally { $generator.Dispose() }
    }
    $saved=Read-JsonFile $Path
    foreach ($key in 'version','kind','scope','owner','delegate','genesis','registry','expiry','amount','min_fee') {
        Assert-That ([string]$saved.$key -ceq [string]$Terms.$key) "Saved request has different $key"
    }
    Assert-That ((Get-UInt $saved.start) -gt 0) 'Invalid first payment round'
    $program=Get-EscrowProgram $saved $Work
    Assert-That ($program -and $saved.escrow -ceq $program.escrow) 'Could not reproduce saved escrow'
    return $saved
}
function Test-FundingPayment($Tx,$Request) {
    if (!$Tx -or $Tx.type -cne 'pay' -or $Tx.snd -cne $Request.owner -or $Tx.rcv -cne $Request.escrow -or $Tx.amt -ne $Request.amount) { return $false }
    foreach ($p in $Tx.PSObject.Properties.Name) { if ($p -cnotin 'type','snd','rcv','amt','fee','fv','lv') { return $false } }
    return $true
}
function Submit-Enrollment($Request,[string]$Work,$Block,[int]$Index,[string]$Txid,[uint64]$Tip,[string]$AppAddress) {
    $round=Get-UInt $Block.rnd
    $first=$Tip+1
    $last=[Math]::Min([long]($first+12),[Math]::Min([long]($round+1001),[long](Get-SettlementDeadline $Request)))
    Assert-That ($round -lt $first -and $first -le $last) 'Payment proof or grant has expired'
    $entry=$Block.txns[$Index]
    $tx=$entry.txn
    Assert-That (Test-FundingPayment $tx $Request) 'Invalid funding payment'
    Assert-That ($Txid -cmatch '\A[A-Z2-7]{52}\z') 'Invalid funding TXID'
    $proof=Get-AlgodJson "/v2/blocks/$round/transactions/$Txid/proof?hashtype=sha512_256"
    Assert-That ($proof.idx -eq $Index -and $proof.hashtype -ceq 'sha512_256' -and $proof.stibhash.Length -eq 44) 'Unexpected transaction proof'
    $program=Get-EscrowProgram $Request $Work
    Assert-That ($program -and $program.escrow -ceq $Request.escrow) 'Cannot reproduce escrow'
    $fields=('{0:x16}{1:x16}{2:x16}{3:x16}{4:x16}{5:x16}' -f $round,[uint64]$Index,[uint64]$tx.amt,[uint64]$tx.fee,[uint64]$tx.fv,[uint64]$tx.lv)
    $gen=if ($entry.hgi) { ConvertTo-Hex ([Text.Encoding]::ASCII.GetBytes($Block.gen)) } else { '' }
    $branch=(ConvertTo-Hex ([Convert]::FromBase64String($proof.stibhash)))+(ConvertTo-Hex ([Convert]::FromBase64String($proof.proof)))
    $argsList=@('--app-arg','str:settle')
    foreach ($field in $program.params,$fields,$gen,$branch,$program.request) { $argsList+=@('--app-arg',('b64:'+ [Convert]::ToBase64String((ConvertFrom-Hex $field)))) }
    $storage=if ($Request.kind) { 15700 } else { 57300 }
    $valid=@('--firstvalid',"$first",'--lastvalid',"$last")
    $d=$Request.escrow; $fee=$Request.min_fee
    $deposit=Join-Path $Work 'deposit'; $call=Join-Path $Work 'call'; $close=Join-Path $Work 'close'
    $null=Invoke-EnrollmentGoal (@('clerk','send','-f',$d,'-t',$AppAddress,'-a',"$storage",'--fee',"$fee",'--out',$deposit)+$valid)
    $null=Invoke-EnrollmentGoal (@('clerk','send','-f',$d,'-t',$Request.delegate,'-a','0','--close-to',$Request.delegate,'--fee',"$fee",'--out',$close)+$valid)
    $extra=@()
    if ($Request.kind) { $extra=@('--box',('b64:'+ [Convert]::ToBase64String((ConvertFrom-Hex $Request.scope)))) }
    $null=Invoke-EnrollmentGoal (@('app','call','--from',$d,'--app-id',"$($Request.registry)",'--fee',"$($fee*14)",'--out',$call,'--box',"addr:$d")+$valid+$argsList+$extra)
    $ungrouped=Join-Path $Work 'ungrouped'; $group=Join-Path $Work 'group'; $signed=Join-Path $Work 'signed'
    [IO.File]::WriteAllBytes($ungrouped,([IO.File]::ReadAllBytes($deposit)+[IO.File]::ReadAllBytes($call)+[IO.File]::ReadAllBytes($close)))
    $null=Invoke-EnrollmentGoal @('clerk','group','-i',$ungrouped,'-o',$group)
    $null=Invoke-EnrollmentGoal @('clerk','sign','-i',$group,'-o',$signed,'--program',$program.source)
    Invoke-EnrollmentGoal @('clerk','rawsend','-f',$signed) | Out-Host
}
function Wait-Enrollment($Request,[string]$Work,[string]$AppAddress) {
    $cursor=Get-UInt $Request.start
    $deadline=Get-SettlementDeadline $Request
    while ($true) {
        $tip=Get-UInt (Get-AlgodJson '/v2/status').'last-round'
        $record=Get-EnrollmentBox $Request.registry (Get-AddressHex $Request.escrow)
        if ($record) {
            if ($Request.kind -eq 1 -and $record -ceq '00') { return }
            Assert-That ($Request.kind -eq 0 -and $record.Length -eq 210 -and $record.EndsWith('01') -and $tip -le $Request.expiry) 'Delegation is consumed, revoked or expired'
            return
        }
        Assert-That ($tip -lt $deadline) "Settlement window ended. Refund to $($Request.owner) after round $deadline using the saved request."
        if ($cursor+1000 -lt $tip) { $cursor=$tip-1000 }
        $account=Get-AlgodJson "/v2/accounts/$($Request.escrow)?exclude=all"
        Assert-That ($account.address -ceq $Request.escrow) 'Unexpected escrow account'
        $balance=Get-UInt $account.amount
        $balanceRound=Get-UInt $account.round
        if ($balance -eq 0 -and $cursor -le $balanceRound) { $cursor=$balanceRound+1 }
        while ($cursor -le $tip) {
            $block=(Get-AlgodJson "/v2/blocks/${cursor}?format=json").block
            Assert-That ((Get-UInt $block.rnd) -eq $cursor) 'Unexpected funding block'
            $found=$false
            for ($i=0;$i -lt $block.txns.Count;$i++) {
                if (Test-FundingPayment $block.txns[$i].txn $Request) {
                    $ids=Get-AlgodJson "/v2/blocks/$cursor/txids"
                    Submit-Enrollment $Request $Work $block $i $ids.blockTxids[$i] $tip $AppAddress
                    $found=$true; break
                }
            }
            if ($found) { break }
            $cursor++
        }
        if ($balance -gt 0 -and $cursor -gt $tip -and $balanceRound -le $tip) {
            throw "Funded escrow has no matching payment in the proof window. Keep the request for refund to $($Request.owner) after round $deadline."
        }
        Start-Sleep -Seconds 2
    }
}
function Get-EnrollmentPoolNumber([uint64]$Pool,[uint64]$Validator,[uint64]$Reti) {
    try {
        $info=Get-AlgodJson "/v2/applications/$Pool"
        $metadata=Get-StateMap $info.params.'global-state'
        $creator=$metadata['Y3JlYXRvckFwcA==']
        $validatorId=$metadata['dmFsaWRhdG9ySWQ=']
        $number=$metadata['cG9vbElk']
        if ($info.id -eq $Pool -and $creator.type -eq 2 -and $creator.uint -eq $Reti -and
            $validatorId.type -eq 2 -and $validatorId.uint -eq $Validator -and $number.type -eq 2) {
            $value=Get-UInt $number.uint
            if ($value -gt 0) { return $value }
        }
    } catch { Write-Verbose "Could not read the display number for pool app $Pool" }
}
function Get-EnrollmentScope($Gate,[uint64]$Reti,[string]$Work) {
    $members=@($Gate.matchingAccounts | ForEach-Object { Get-AddressHex $_ })
    Assert-That ($members.Count -gt 0) 'No local participation key matches an active registration'
    [Array]::Sort($members,[StringComparer]::Ordinal)
    $memberHash=Get-ScopeHash $members
    $result=@{validator=0; node=0; subjects=@(); slots=''; scope=''}
    $addresses=@{}
    if ($Reti -gt 0) {
        if ($cfg.reti_validator) { $low=$high=Get-UInt $cfg.reti_validator }
        else {
            $state=Get-StateMap (Get-AlgodJson "/v2/applications/$Reti").params.'global-state'
            $total=$state['bnVtVg==']
            Assert-That ($total.type -eq 2) 'Could not resolve Reti validators'
            $low=1; $high=Get-UInt $total.uint
        }
        for ($v=$low;$v -le $high;$v++) {
            $record=Get-EnrollmentBox $Reti ('76'+('{0:x16}' -f [uint64]$v))
            Assert-That ($record.Length -ge 464 -and $record.Substring(0,16) -ceq ('{0:x16}' -f [uint64]$v)) 'Invalid Reti validator record'
            for ($n=1;$n -le 8;$n++) {
                $slots=$record.Substring($record.Length-384+48*($n-1),48)
                $seen=0; $count=0
                for ($i=0;$i -lt 3;$i++) {
                    $pool=[Convert]::ToUInt64($slots.Substring(16*$i,16),16)
                    if (!$pool) { continue }
                    $count++
                    if (!$addresses.ContainsKey($pool)) { $addresses[$pool]=Get-EnrollmentAppAddress $pool }
                    if ($Gate.matchingAccounts -ccontains $addresses[$pool]) {
                        $seen++
                        $ordinal=Get-EnrollmentPoolNumber $pool $v $Reti
                        if ($ordinal) { $ordinal="$ordinal " }
                        Write-Host "Reti validator $v / node $n / pool ${ordinal}(app $pool) / $($addresses[$pool])"
                    }
                }
                if (!$seen) { continue }
                Assert-That (!$result.validator -and $seen -eq $count -and $seen -eq $members.Count) 'Local accounts span incomplete or multiple Reti assignments'
                $result.validator=$v; $result.node=$n; $result.slots=$slots
                $ownerHex=$record.Substring(16,64)
                Assert-That ($ownerHex -cne ('0'*64)) 'Reti validator has no owner'
                $result.subjects=@(Get-EnrollmentAddress $ownerHex $Work)
            }
        }
    }
    if ($cfg.reti_validator) {
        Assert-That ($result.validator -eq $cfg.reti_validator -and $result.node -eq $cfg.reti_node) 'Configured Reti assignment does not match the running node'
    }
    if ($result.validator) {
        $binding='72'+('{0:x16}{1:x16}' -f [uint64]$result.validator,[uint64]$result.node)+$result.slots+$memberHash
    } else {
        $binding='6e'+$memberHash
        $result.subjects=@(foreach ($member in $members) { Get-EnrollmentAddress $member $Work })
    }
    $result.scope=Get-EnrollmentDigest ('4e6f646555702f7631'+('{0:x16}' -f [uint64]$cfg.app_id)+$binding)
    return $result
}
function Show-EnrollmentQr([string[]]$Rows) {
    $width=$Rows[0].Length
    $fg=[Console]::ForegroundColor; $bg=[Console]::BackgroundColor
    try {
        [Console]::ForegroundColor='Black'; [Console]::BackgroundColor='White'
        $glyphs=@(' ',[char]0x2584,[char]0x2580,[char]0x2588)
        for ($y=0;$y -lt $rows.Count;$y+=2) {
            $bottom=if ($y+1 -lt $rows.Count) { $rows[$y+1] } else { '0'*$width }
            $line=for ($x=0;$x -lt $width;$x++) { $glyphs[2*[int]($rows[$y][$x] -eq '1')+[int]($bottom[$x] -eq '1')] }
            [Console]::WriteLine((-join $line))
        }
    } finally { [Console]::ForegroundColor=$fg; [Console]::BackgroundColor=$bg }
}
function Invoke-DelegateKeygen([string]$Tool,[string[]]$Arguments) {
    # PowerShell 5.1 can turn native diagnostics into terminating errors under Stop.
    $preference=$ErrorActionPreference
    try {
        $ErrorActionPreference='Continue'
        $lines=@(& $Tool @Arguments 2>$null)
        $code=$LASTEXITCODE
    } finally { $ErrorActionPreference=$preference }
    Assert-That ($code -eq 0) 'Account generation failed. Falcon-1024 requires algokey with pq support'
    return $lines
}
function Read-DelegateAddress([string]$Work) {
    if ($enrollAddress) {
        Test-EnrollmentAddress $enrollAddress $Work
        return $enrollAddress
    }
    if ($enrollMode) {
        $choice=if ($enrollMode -ceq 'falcon') { '1' } else { '2' }
    } else {
        Write-Host "Choose the wallet that will approve upgrades (B)`n1. New post-quantum Falcon-1024 address`n2. New classic Ed25519 address`n3. Existing account address"
        $choice=Read-Host 'Choose 1, 2 or 3'
        if ($choice -ceq '3') {
            $address=Read-Host 'Enter the wallet address that will approve upgrades (B)'
            Test-EnrollmentAddress $address $Work
            return $address
        }
    }
    Assert-That ($choice -in '1','2') 'Choose 1, 2 or 3'
    Assert-That ($terminal -and !$LogFile -and ![Console]::IsOutputRedirected) 'Key generation requires a private interactive terminal'
    $keyTool=Join-Path $cfg.binary_dir 'algokey.exe'
    Assert-That ([IO.File]::Exists($keyTool)) 'The selected installation needs algokey.exe to generate an account'
    if ($privileged) { Assert-TrustedPath $keyTool }
    if ($choice -ceq '1') {
        $screen='Import Quantum account'; $prefix='Address: '
        $discard=if ($env:OS -eq 'Windows_NT') { 'NUL' } else { '/dev/null' }
        $keyArgs=@('pq','generate','--scheme','f1','--keyfile',$discard)
    } else {
        $screen='Recover an account > Algo25 (25 words)'; $prefix='Public key: '; $keyArgs=@('generate')
    }
    $lines=@(Invoke-DelegateKeygen $keyTool $keyArgs)
    foreach ($line in $lines) {
        if ($line.StartsWith($prefix)) { $address=$line.Substring($prefix.Length) }
        if ($line.StartsWith('Private key mnemonic: ')) { $phrase=$line.Substring('Private key mnemonic: '.Length) }
    }
    Assert-That ($phrase -cmatch '\A[a-z]{1,8}( [a-z]{1,8}){24}\z') 'Invalid recovery phrase from algokey'
    Test-EnrollmentAddress $address $Work
    [Console]::WriteLine("Private recovery phrase for B. Anyone with these words or this QR can sign as B.`n$phrase")
    [Console]::WriteLine("For optional Pera recovery choose $screen, then Scan QR Code. Never enter words on a website.")
    Show-EnrollmentQr @(Get-PaymentQr $phrase -Recovery)
    if ($enrollMnemonicOut) { Set-Content -LiteralPath $enrollMnemonicOut -Value $phrase -Encoding ascii }
    if (!$enrollAssumeYes) {
        $response=Read-Host "Delegate (B) $address. Save the words and enter the address shown by your wallet to confirm the backup"
        Assert-That ($response -ceq $address) 'Imported address does not match B. Enrollment cancelled'
    } else {
        [Console]::WriteLine("Delegate (B) $address. Verify your backup against this address before funding the grant.")
    }
    return $address
}
function Show-DelegationPayment($Request) {
    Write-Host "Required Pera sender and refund address (A)`n$($Request.owner)"
    $deadline=Get-SettlementDeadline $Request
    Write-Host "Last settlement round: $deadline. First refund round: $($deadline+1)."
    $rows=@(Get-PaymentQr "perawallet://$($Request.escrow)?amount=$($Request.amount)")
    Show-EnrollmentQr $rows
    Write-Host "Destination (D)  $($Request.escrow)`nAmount           $($Request.amount) microAlgos`nSelect A in Pera and leave the note empty."
}
function Get-EnrollmentNfd([string]$Address,[string]$Genesis,[string]$Mainnet) {
    if ($Genesis -cne $Mainnet -or $Address -cnotmatch '\A[A-Z2-7]{58}\z') { return }
    try {
        $names=Invoke-RestMethod -Uri "https://api.nf.domains/nfd/lookup?address=$Address&view=tiny" -TimeoutSec 3 -MaximumRedirection 0
        $name=$names.PSObject.Properties[$Address].Value.name
        if ($name -is [string] -and $name -cmatch '\A[a-z0-9.-]{1,253}\.algo\z') { return $name }
    } catch { Write-Verbose 'NFD lookup unavailable' }
}
function Start-DelegationEnrollment($Gate,[string]$ConfigPath) {
    Assert-That (!$Gate.public) 'Delegation enrollment requires a synchronized local node'
    $configPath=[IO.Path]::GetFullPath($ConfigPath)
    Assert-That ([IO.File]::Exists((Join-Path $cfg.binary_dir 'goal.exe'))) 'The selected installation needs AVM 13 goal.exe'
    $work=Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid().ToString('N'))
    $null=[IO.Directory]::CreateDirectory($work)
    try {
        $appInfo=Get-AlgodJson "/v2/applications/$($cfg.app_id)"
        $pins=Read-JsonFile (Join-Path $PSScriptRoot 'contract-pins.json')
        $gateProgram=$null
        if ($appInfo.id -eq $cfg.app_id -and $appInfo.params.creator -ceq $cfg.creator) {
            try { $gateProgram=Get-GateProgram $appInfo.params $pins } catch { $gateProgram=$null }
        }
        Assert-That ($null -ne $gateProgram) 'Unrecognized upgrade gate'
        $globals=Get-StateMap $appInfo.params.'global-state'
        $registry=Get-UInt $globals['ZGVsZWdhdGlvbg=='].uint
        $reti=Get-UInt $globals['cmVnaXN0cnk='].uint
        $pins=Read-JsonFile (Join-Path $PSScriptRoot 'delegation-pins.json')
        $registryInfo=Get-AlgodJson "/v2/applications/$registry"
        Assert-That ($registryInfo.id -eq $registry) 'Unrecognized delegation registry'
        $format=Get-RegistryVersion $registryInfo $pins
        Assert-That ($format -gt 0) 'Unrecognized delegation registry'
        $appAddress=Get-EnrollmentAppAddress $registry
        Write-Host "Participation keys on $($cfg.data_dir) at round $($Gate.round)"
        $keys=@()
        foreach ($entry in @(Get-AlgodJson '/v2/participation')) { foreach ($k in @($entry)) { $keys+=$k } }
        foreach ($k in $keys) {
            $name=Get-EnrollmentNfd $k.address $cfg.genesis_hash $policy.mainnet_recovery.genesis_hash
            $registered=$Gate.matchingRegistrations[$k.address]
            $candidate=Get-InRangeParticipation @($k) $Gate.round
            $match='unmatched or expired'
            if ($registered -and $candidate.ContainsKey($k.address) -and
                $k.key.'vote-participation-key' -ceq $registered.'vote-participation-key' -and
                $k.key.'selection-participation-key' -ceq $registered.'selection-participation-key') { $match='matched' }
            Write-Host "$($k.address)  $($k.key.'vote-first-valid')-$($k.key.'vote-last-valid')  $match  $name"
        }
        $scope=Get-EnrollmentScope $Gate $reti $work
        $params=Get-AlgodJson '/v2/transactions/params'
        $fee=Get-UInt $params.'min-fee'
        Assert-That ($params.'genesis-hash' -ceq $cfg.genesis_hash -and $fee -gt 0 -and $fee -le 1000000) 'Unexpected network or fee'
        $amount=157300+(16+12*259)*$fee
        $requests=@(); $anchor=$null; $pending=$null; $unfinished=$null; $stale=$false
        foreach ($owner in $scope.subjects) {
            $path="$configPath.delegation-$(Get-EnrollmentDigest ($scope.scope+(Get-AddressHex $owner))).json"
            $entry=@{path=$path;owner=$owner;status='new'}
            if (Test-Path -LiteralPath $path) {
                $item=Get-Item -LiteralPath $path -Force
                Assert-That (!$item.PSIsContainer -and !($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) 'Invalid saved request file'
                $saved=Read-JsonFile $path; $entry.saved=$saved
                Assert-That ($saved.kind -eq 0 -and $saved.owner -ceq $owner -and $saved.scope -ceq $scope.scope -and
                    $saved.genesis -ceq $cfg.genesis_hash -and $saved.registry -eq $registry) 'Saved request does not match this owner and scope'
                $program=Get-EscrowProgram $saved $work
                Assert-That ($program -and $program.escrow -ceq $saved.escrow) 'Could not reproduce saved escrow'
                $id=Get-AddressHex $saved.escrow
                $record=Get-EnrollmentBox $registry $id
                if ($record) {
                    Assert-That ($record.Length -eq 210 -and $record.Substring(208) -cmatch '^0[01]$') 'Invalid saved grant record'
                    if ($record.EndsWith('00') -or $Gate.round -gt (Get-UInt $saved.expiry)) { $entry.status='ended' }
                    else {
                        $entry.status='live'; if (!$anchor) { $anchor=$entry }
                        if (!$unfinished -and $cfg.delegation_grants -cnotcontains $id) { $unfinished=$entry }
                    }
                } elseif ($Gate.round -ge (Get-SettlementDeadline $saved)) {
                    $account=Get-AlgodJson "/v2/accounts/$($saved.escrow)?exclude=all"
                    Assert-That ($account.address -ceq $saved.escrow -and (Get-UInt $account.amount) -eq 0) "Settlement ended. Refund the funded escrow using $path before starting a new request"
                    $entry.status='ended'
                } else { $entry.status='pending'; if (!$pending) { $pending=$entry } }
                if ($entry.status -eq 'ended') { $stale=$true }
            }
            $requests+=$entry
        }
        $resume=if ($pending) { $pending } elseif ($unfinished) { $unfinished } elseif (!$stale) { $anchor }
        Write-Host "If B's keys are lost, each owner (A) can revoke its grant using the saved public request and authorize a new B. Only A needs to sign."
        if ($resume) {
            $delegate=$resume.saved.delegate; $expiry=Get-UInt $resume.saved.expiry
            foreach ($entry in $requests) {
                if ($entry.status -eq 'pending') {
                    Assert-That ($entry.saved.delegate -ceq $delegate -and $entry.saved.expiry -eq $expiry) "Pending request has different delegate or expiry: $($entry.path)"
                }
            }
            Write-Host "Resuming the saved public request $($resume.path)"
        } else {
            $delegate=Read-DelegateAddress $work
            if ($enrollExpiry) {
                $expiry=[uint64]$enrollExpiry
            } else {
                $expiry=Read-Host "Last round of delegated authority (current round $($Gate.round))"
                Assert-That ($expiry -cmatch '\A[1-9][0-9]{0,14}\z') 'Invalid expiry round'
                $expiry=[uint64]$expiry
            }
        }
        Assert-That ($expiry -gt $Gate.round) 'Delegation expiry must be in the future'
        Write-Host "Gate $($cfg.app_id) / registry $registry / scope $($scope.scope)`nDelegate (B) $delegate / expiry $expiry`nRequired senders and refund destinations (A)"
        $scope.subjects | ForEach-Object { Write-Host $_ }
        if ($enrollAssumeYes) { Write-Host "Amount per grant $amount microAlgos." }
        else { Assert-That ((Read-Host "Amount per grant $amount microAlgos. Type yes to continue") -ceq 'yes') 'Enrollment cancelled' }
        $ids=@()
        foreach ($entry in $requests) {
            $owner=$entry.owner; $path=$entry.path
            if ($entry.status -eq 'ended' -or ($entry.status -eq 'live' -and
                    ($entry.saved.delegate -cne $delegate -or $entry.saved.expiry -ne $expiry))) {
                $backup="$path.$($entry.saved.escrow).saved"
                [IO.File]::Move($path,$backup)
                Write-Host "Previous request preserved at $backup"
                if ($entry.status -eq 'live') { Write-Host 'This previous grant stays valid until expiry or owner revocation.' }
            }
            $terms=@{version=$format;kind=0;scope=$scope.scope;owner=$owner;delegate=$delegate;genesis=$cfg.genesis_hash;registry=$registry;expiry=$expiry;amount=$amount;min_fee=$fee;start=$Gate.round}
            $req=New-EnrollmentRequest $terms $path $work
            $id=Get-AddressHex $req.escrow
            if (!(Get-EnrollmentBox $registry $id)) {
                if ($scope.validator) {
                    $roles=Get-EnrollmentBox $reti ('76'+('{0:x16}' -f [uint64]$scope.validator))
                    Assert-That ($roles.Length -ge 464 -and $roles.Substring(16,64) -ceq (Get-AddressHex $owner) -and
                        $roles.Substring($roles.Length-384+48*($scope.node-1),48) -ceq $scope.slots) 'Reti owner or pool assignment changed'
                }
                $account=Get-AlgodJson "/v2/accounts/$($req.escrow)?exclude=all"
                Assert-That ($account.address -ceq $req.escrow) 'Unexpected escrow account'
                if ((Get-UInt $account.amount) -eq 0) {
                    Assert-That ((Get-SyncedRound)+1 -lt (Get-SettlementDeadline $req)) 'Insufficient rounds to fund and settle. Preserve the request and start a fresh enrollment.'
                    Write-Host "Saved $path. Fund this request once."
                    Show-DelegationPayment $req
                } else { Write-Host 'Escrow already funded. Checking the confirmed payment.' }
            }
            Wait-Enrollment $req $work $appAddress
            $ids+=$id
        }
        Add-Member -InputObject $cfg -NotePropertyName delegation_grants -NotePropertyValue $ids -Force
        if ($scope.validator) {
            Add-Member -InputObject $cfg -NotePropertyName reti_validator -NotePropertyValue $scope.validator -Force
            Add-Member -InputObject $cfg -NotePropertyName reti_node -NotePropertyValue $scope.node -Force
        }
        $retained=Join-Path (Join-Path $cfg.state_dir previous) installed.json
        if ([IO.File]::Exists($retained)) {
            $plan=Read-JsonFile $retained
            if (!$plan.profile_identity -and (Test-PlanProfile $plan $configPath)) {
                Add-Member -InputObject $plan -NotePropertyName profile_identity -NotePropertyValue (Get-ProfileIdentity $configPath) -Force
                Write-AtomicJson $retained $plan
            }
        }
        Write-AtomicJson $configPath $cfg
    } finally { [IO.Directory]::Delete($work,$true) }
}
function Invoke-DelegationManagement([string]$Path) {
    $path=[IO.Path]::GetFullPath($Path)
    $req=Read-JsonFile $path
    $work=Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid().ToString('N'))
    $null=[IO.Directory]::CreateDirectory($work)
    try {
        $round=Get-SyncedRound
        $terms=Get-AlgodJson '/v2/transactions/params'
        $fee=Get-UInt $terms.'min-fee'
        Assert-That ($req.version -in 1,2 -and $req.genesis -ceq $cfg.genesis_hash -and $req.genesis -ceq $terms.'genesis-hash' -and
            $fee -gt 0 -and $fee -le 1000000) 'Unexpected request version, network or fee'
        Test-EnrollmentAddress $req.owner $work
        Test-EnrollmentAddress $req.delegate $work
        $program=Get-EscrowProgram $req $work
        Assert-That ($program -and $req.escrow -ceq $program.escrow) 'Cannot reconstruct saved escrow'
        $expiry=Get-UInt $req.expiry
        if ($Action -eq 'refund-delegation') {
            $deadline=Get-SettlementDeadline $req
            Assert-That ($round -ge $deadline) "Escrow refundable after round $deadline"
            $account=Get-AlgodJson "/v2/accounts/$($req.escrow)?exclude=all"
            Assert-That ($account.address -ceq $req.escrow) 'Unexpected escrow account'
            if ((Get-UInt $account.amount) -eq 0) { Write-Host "Escrow $($req.escrow) has zero balance."; return }
            Write-Host "Closing $($req.escrow) to original sender $($req.owner) at a fee of $fee microAlgos."
            $null=Invoke-EnrollmentGoal @('clerk','send','-f',$req.escrow,'-t',$req.owner,'-a','0','--close-to',$req.owner,'--fee',"$fee",
                '--firstvalid',"$($round+1)",'--lastvalid',"$($round+13)",'--out',"$work/refund")
            $null=Invoke-EnrollmentGoal @('clerk','sign','-i',"$work/refund",'-o',"$work/signed",'--program',$program.source)
            Invoke-EnrollmentGoal @('clerk','rawsend','-f',"$work/signed") | Out-Host
            return
        }
        Assert-That ($terminal -and $req.kind -eq 0) 'Revocation requires an interactive terminal and a grant request'
        $registry=Get-UInt $req.registry
        $pins=Read-JsonFile (Join-Path $PSScriptRoot 'delegation-pins.json')
        $info=Get-AlgodJson "/v2/applications/$registry"
        Assert-That ($info.id -eq $registry) 'Unrecognized registry'
        $format=Get-RegistryVersion $info $pins
        Assert-That ($format -gt 0) 'Unrecognized registry'
        $id=Get-AddressHex $req.escrow
        $record=Get-EnrollmentBox $registry $id
        $prefix=(Get-AddressHex $req.owner)+(Get-AddressHex $req.delegate)+$req.scope+('{0:x16}' -f $expiry)
        Assert-That ($record.Length -eq 210 -and $record.StartsWith($prefix,[StringComparison]::Ordinal)) 'Grant does not match request'
        if ($record.EndsWith('00') -or $round -ge $expiry) { Write-Host 'Delegated authority has ended.'; return }
        Assert-That ($record.EndsWith('01')) 'Invalid grant status'
        $amount=115700+16*$fee
        $saved=Join-Path ([IO.Path]::GetDirectoryName($path)) "revoke-$id.json"
        if (Test-Path -LiteralPath $saved) {
            $item=Get-Item -LiteralPath $saved -Force
            Assert-That (!$item.PSIsContainer -and !($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) 'Invalid saved revocation request'
            $prior=Read-JsonFile $saved
            Assert-That ($prior.kind -eq 1 -and $prior.owner -ceq $req.owner -and $prior.delegate -ceq $req.owner -and
                $prior.scope -ceq $id -and $prior.genesis -ceq $req.genesis -and $prior.registry -eq $registry) 'Saved revocation request does not match this grant'
            $priorProgram=Get-EscrowProgram $prior $work
            Assert-That ($priorProgram -and $priorProgram.escrow -ceq $prior.escrow) 'Could not reproduce saved revocation escrow'
            if (!(Get-EnrollmentBox $registry (Get-AddressHex $prior.escrow))) {
                $priorDeadline=Get-SettlementDeadline $prior
                $priorAccount=Get-AlgodJson "/v2/accounts/$($prior.escrow)?exclude=all"
                Assert-That ($priorAccount.address -ceq $prior.escrow) 'Unexpected revocation escrow account'
                $priorBalance=Get-UInt $priorAccount.amount
                if ($round -ge $priorDeadline -or ($priorBalance -eq 0 -and ($round+1 -ge $priorDeadline -or [string]$prior.min_fee -cne [string]$fee))) {
                    $backup="$saved.$($prior.escrow).saved"
                    Assert-That (!(Test-Path -LiteralPath $backup)) "Saved request archive already exists: $backup"
                    [IO.File]::Move($saved,$backup)
                    Write-Host "Previous request preserved at $backup"
                    if ($priorBalance -gt 0) { Write-Host "Settlement ended for $($prior.escrow); refund it using $backup" }
                }
            }
        }
        Assert-That ((Read-Host "Revoke grant $($req.escrow) from $($req.owner) to $($req.delegate) for $amount microAlgos. Type yes to continue") -ceq 'yes') 'Revocation cancelled'
        $revoke=New-EnrollmentRequest @{version=$format;kind=1;owner=$req.owner;delegate=$req.owner;scope=$id;genesis=$req.genesis;
            registry=$registry;expiry=$expiry;min_fee=$fee;amount=$amount;start=$round} $saved $work
        $account=Get-AlgodJson "/v2/accounts/$($revoke.escrow)?exclude=all"
        Assert-That ($account.address -ceq $revoke.escrow) 'Unexpected revocation escrow account'
        Write-Host "Saved revocation request $saved"
        if ((Get-UInt $account.amount) -eq 0) {
            Assert-That ((Get-SyncedRound)+1 -lt (Get-SettlementDeadline $revoke)) 'Insufficient rounds to fund and settle. Preserve the revocation request.'
            Show-DelegationPayment $revoke
        }
        Wait-Enrollment $revoke $work (Get-EnrollmentAppAddress $registry)
        Write-Host "Revoked grant $($req.escrow)."
    } finally { [IO.Directory]::Delete($work,$true) }
}

# Unsigned transaction groups for the delegate to sign off the node: bookings (mode 0 normal, 1 early) and
# the automatic level (set-level, decline-release).
function Get-GoalBytes([string]$Hex) { return 'b64:'+[Convert]::ToBase64String((ConvertFrom-Hex $Hex)) }
function Get-AbiBytes([string]$Hex) { return Get-GoalBytes (('{0:x4}' -f [int]($Hex.Length/2))+$Hex) }
# The validator's delegate, grants and the references shared by every request, the network fee and the rent of a
# new permit: a format gate's permit with its receipt b||key is paid while the receipt is absent.
function Add-RequestContext($Ctx,$Gate,[string]$Work,[uint64]$Until) {
    $terms=$Gate.bookingTerms
    # The receipt is read first, before any goal process runs, while the decision round is still current
    # (New-UnsignedBooking has read it already, before its own reads and the release verification).
    $receipt=[string]$Ctx.receipt
    if ($Gate.tiers -and !$Ctx.ContainsKey('receipt')) {
        $receipt=Get-BookingBox $cfg.app_id ('62'+$terms.key) $Gate ''
        Assert-That (!$Gate.retry) 'Ledger moved during preparation, retry'
    }
    $parts=$Gate.enrolled[0] -split ' '
    $Ctx.terms=$terms; $Ctx.delegate=Get-EnrollmentAddress $parts[1] $Work; $Ctx.grants=''
    $Ctx.refs=@('--access','--foreign-app',"$($terms.registry)")
    foreach ($account in $Gate.matchingAccounts) { "Participation account $account"; $Ctx.refs+=@('--app-account',$account) }
    $summary=$parts[2]
    for ($i=0;$i -lt $summary.Length;$i+=274) {
        $id=$summary.Substring($i,64); $record=$summary.Substring($i+64,210)
        Assert-That (!$Until -or $Until -le [Convert]::ToUInt64($record.Substring(192,16),16)) 'Booking would outlive a delegation grant'
        "Owner $(Get-EnrollmentAddress $record.Substring(0,64) $Work), grant $(Get-EnrollmentAddress $id $Work)"
        $Ctx.grants+=$id; $Ctx.refs+=@('--box',"$($terms.registry),$(Get-GoalBytes $id)")
    }
    if ($cfg.reti_validator) {
        $bytes=288
        $Ctx.refs+=@('--foreign-app',"$($terms.reti)",'--box',"$($terms.reti),$(Get-GoalBytes ('76'+('{0:x16}' -f [uint64]$cfg.reti_validator)))")
        "Reti validator $($cfg.reti_validator), node $($cfg.reti_node), pool slots $($terms.slots)"
    } else { $bytes=200+$Ctx.grants.Length/2 }
    foreach ($key in $terms.key,('62'+$terms.key)) { $Ctx.refs+=@('--box',(Get-GoalBytes $key)) }
    $Ctx.refs+=@('--box','str:calendar')
    $Ctx.permitRent=0
    if ($Gate.tiers) {
        if (!$receipt) { $Ctx.permitRent=5000+400*($terms.key.Length+$bytes+1+1+$Gate.receiptBytes) }
    } elseif (!$terms.exists) { $Ctx.permitRent=2500+400*($terms.key.Length/2+$bytes) }
    $Ctx.markerRefs=@()
    if ($Gate.accountMarkers) {
        $markerRent=16100
        if ($cfg.reti_validator) {
            $Ctx.refs+=@('--box',(Get-GoalBytes ('6d'+$terms.key)))
        } else {
            $markerRent=22100*($terms.members.Length/64)
            for ($i=0;$i -lt $terms.members.Length;$i+=64) {
                $Ctx.markerRefs+=@('--box',(Get-GoalBytes ('6d'+$terms.members.Substring($i,64))))
            }
            if ($terms.members.Length -le 3*64) { $Ctx.refs+=$Ctx.markerRefs; $Ctx.markerRefs=@() }
        }
        if ($Ctx.permitRent) { $Ctx.permitRent+=$markerRent }
    }
    $network=Get-AlgodJson '/v2/transactions/params'
    $Ctx.fee=Get-UInt $network.'min-fee'
    Assert-That ($network.'genesis-hash' -ceq $cfg.genesis_hash -and $Ctx.fee -gt 0 -and $Ctx.fee -le 1000000) 'Invalid network fee'
    $Ctx.escrow=Get-EnrollmentAppAddress $cfg.app_id
}
# Scratch space beside the output file; the caller deletes it.
function New-RequestWork([string]$Output) {
    Assert-That ([IO.Path]::IsPathRooted($Output) -and !(Test-Path -LiteralPath $Output)) 'Supply a new absolute output path'
    $parent=[IO.Path]::GetDirectoryName($Output)
    if ($privileged) {
        try { Assert-TrustedPath $parent }
        catch { throw "Choose a protected folder for -OutputFile, such as the installed profile folder under $env:ProgramData\Nodely Updater. $($_.Exception.Message)" }
    }
    $work=Join-Path $parent ('.nodeup-booking-'+[guid]::NewGuid().ToString('N'))
    $null=[IO.Directory]::CreateDirectory($work)
    return $work
}
# Write [resources +] [deposit payment +] application call as one unsigned group.
function Write-UnsignedGroup($Ctx,[string]$Selector,$Values,[uint64]$Deposit,[uint64]$CallFee,[string]$Output,[string]$Work) {
    $call=@('app','call','--from',$Ctx.delegate,'--app-id',"$($cfg.app_id)",'--app-arg',$Selector)
    foreach ($v in $Values) { $call+=@('--app-arg',$v) }
    $null=Invoke-EnrollmentGoal ($call+$Ctx.refs+@('--fee',"$CallFee",'--out',"$Work/book"))
    $group="$Work/book"
    [byte[]]$prefix=@()
    if ($Ctx.markerRefs.Count) {
        # resources()void supplies the extra boxes before any deposit.
        $null=Invoke-EnrollmentGoal (@('app','call','--from',$Ctx.delegate,'--app-id',"$($cfg.app_id)",'--app-arg','b64:ZPDX0g==','--access')+$Ctx.markerRefs+@('--fee',"$($Ctx.fee)",'--out',"$Work/markers"))
        $prefix=[IO.File]::ReadAllBytes("$Work/markers")
        "Additional box references in a resources call, fee $($Ctx.fee) microAlgos"
    }
    if ($Deposit) {
        $null=Invoke-EnrollmentGoal @('clerk','send','-f',$Ctx.delegate,'-t',$Ctx.escrow,'-a',"$Deposit",'--fee',"$($Ctx.fee)",'--out',"$Work/rent")
        $prefix+=[IO.File]::ReadAllBytes("$Work/rent")
    }
    if ($prefix.Length) {
        [IO.File]::WriteAllBytes("$Work/members",($prefix+[IO.File]::ReadAllBytes("$Work/book")))
        $group="$Work/group"
        $null=Invoke-EnrollmentGoal @('clerk','group','-i',"$Work/members",'-o',$group)
    }
    [IO.File]::Move($group,$Output)
    "Unsigned transaction file $Output"
}
# The early release a booking names, verified for this platform as an installation would verify it, before a
# calendar slot is spent: manifest entry, newer version, proposal, whitelist, the GitHub release record and the
# pinned Algorand signature of a signed entry. Files in the updater's cache are reused after their hash check;
# everything else is fetched into the scratch directory.
function Confirm-BookingRelease($Gate,[string]$Target,[string]$Manifest,[string]$Proposal,[string]$Work) {
    $scratch=Join-Path $Work 'verify'; $cache=Join-Path $scratch 'cache'; $records=Join-Path $scratch 'official-records-v1'
    $null=[IO.Directory]::CreateDirectory($cache); $null=[IO.Directory]::CreateDirectory($records)
    $saved=Join-Path $cfg.state_dir 'cache'
    function Copy-Saved([string]$From,[string]$To) { try { if ([IO.File]::Exists($From)) { Copy-Item -LiteralPath $From -Destination $To } } catch { } }
    try { foreach ($f in Get-ChildItem -LiteralPath (Join-Path $cfg.state_dir 'official-records-v1') -Filter *.json -File) { Copy-Saved $f.FullName $records } } catch { }
    Copy-Saved (Join-Path $saved $Manifest) $cache
    $urls=@($cfg.manifest_mirrors | ForEach-Object {$_.TrimEnd('/')+'/'+$Manifest+'.json'})
    $document=Read-JsonFile (Get-VerifiedFile $cache $Manifest $urls 1MB)
    $platform="windows-$arch-func"
    $item=$document.artifacts.$platform
    Assert-That ($document.schema -eq 1 -and $item.algod_sha256 -ceq $Target -and $item.channel -ceq 'stable' -and $item.version -match '^\d+\.\d+\.\d+$' -and [version]$item.version -gt [version]$Gate.version) 'Platform, digest or version mismatch'
    Test-ReleaseProposal @{proposal=$Proposal;target=$Target} $item.version
    $rules=Get-SourceRules $policy $platform $item.version
    $checks=Get-ReleaseChecks $policy $platform $item 1
    if ($checks.pinned) { Assert-PinnedReady $item $checks.pinned }
    Confirm-OfficialRelease $scratch $rules $item -GitHubOnly:$checks.github
    if ($checks.pinned) {
        foreach ($name in $item.sha256,$item.signature.sha256) { Copy-Saved (Join-Path $saved $name) $cache }
        $archive=Get-VerifiedFile $cache $item.sha256 $item.urls 512MB $rules.cdn
        Confirm-PinnedSignature $item $archive $cache $rules 'Early release'
    }
    "Verified early release $($item.version) for $platform"
}
function New-UnsignedBooking($Gate,[string]$Target,[uint64]$Until,[uint64]$Hour,[string]$Output,[switch]$Priority,[switch]$Early,[string]$Manifest,[switch]$BinaryOnly) {
    Assert-That ($Target -cmatch '\A[0-9a-f]{64}\z' -and $Hour%3600 -eq 0) 'Supply a digest and aligned UTC hour'
    Assert-That ([IO.Path]::IsPathRooted($Output) -and !(Test-Path -LiteralPath $Output)) 'Supply a new absolute output path'
    Assert-That (!($Early -and $BinaryOnly)) 'Choose -Early or -BinaryOnly'
    Assert-That (!$Manifest -or ($Early -and $Manifest -cmatch '\A[0-9a-f]{64}\z')) '-Manifest takes the SHA-256 of an early release manifest and needs -Early'
    # Windows never installs a binary-only release, so it never books one.
    Assert-That (!$BinaryOnly) $BinaryOnlyRefusal
    Assert-That (!$Gate.public -and $Gate.enrolled.Count -eq 1) 'Booking requires a synchronized local node and live grants for every member'
    $terms=$Gate.bookingTerms
    Assert-That ($Until -gt $Gate.round -and $Until -le $Gate.round+60000 -and $terms.cycle%2 -eq 0) 'Gate paused or booking expiry outside the next 60000 rounds'
    $mode=0
    if ($Early) {
        # Early (mode 1): no majority approval yet, an open early record and the approval argument zero.
        Assert-That $Gate.tiers 'This gate has no early releases'
        $mode=1
    }
    if ($Gate.gateFormat -ge 3 -and !$Priority -and !$Hour -and $terminal) {
        do {
            $mark=if ($Priority) { 'x' } else { ' ' }
            [Console]::Error.Write("`r[$mark] Priority upgrade (small validators, current UTC hour). Space toggles, Enter confirms, Q cancels. ")
            $key=[Console]::ReadKey($true).Key
            if ($key -eq 'Spacebar') { $Priority=!$Priority }
            if ($key -eq 'Q') { throw 'Booking cancelled' }
        } until ($key -eq 'Enter')
        [Console]::Error.WriteLine()
    }
    if ($Priority) {
        Assert-That ($Gate.gateFormat -ge 3 -and !$Hour) 'Priority requires a gate with a small-validator calendar and no requested hour'
        $Hour=1
        Write-Output 'Priority upgrade requested in the current UTC hour. A full hour rejects the request.'
    }
    # The gate refuses a manual booking whose expiry round comes before its window ends, counting a round as
    # 2 seconds. A requested hour ends by the next UTC hour; the earliest window is chosen on-chain.
    if ($Hour -ge 3600) {
        $minimum=[uint64]$Gate.round+[uint64][Math]::Floor(([double]$Hour+3600-[double]$Gate.time+1)/2)
        Assert-That ($Until -ge $minimum) "Booking expiry ends before the requested window; use at least round $minimum"
    }
    $work=New-RequestWork $Output
    try {
        # Every read checked against the decision round (the receipt here, then 74, 65 and 70) comes before the
        # release verification and its downloads, as in Bash; Add-RequestContext then reuses the receipt. A read
        # answered at a newer round repeats the decision and every read at the new round, up to five attempts.
        for ($attempt=1; ; $attempt++) {
            if ($attempt -gt 1) {
                Assert-That ($attempt -le 5) 'Release changed during booking preparation, retry'
                [Console]::Error.WriteLine("Ledger advanced during booking preparation; reading again at a new round (attempt $attempt of 5)")
                $Gate=Get-Decision
                Assert-That (!$Gate.public -and $Gate.enrolled.Count -eq 1) 'Booking requires a synchronized local node and live grants for every member'
                $terms=$Gate.bookingTerms
                Assert-That ($Until -gt $Gate.round -and $Until -le $Gate.round+60000 -and $terms.cycle%2 -eq 0) 'Gate paused or booking expiry outside the next 60000 rounds'
            }
            $ctx=@{}
            if ($Gate.tiers) {
                $ctx.receipt=Get-BookingBox $cfg.app_id ('62'+$terms.key) $Gate ''
                if ($Gate.retry) { continue }
            }
            $release=Get-BookingBox $cfg.app_id ('74'+$Target) $Gate ''
            if ($Gate.retry) { continue }
            $refs=@('--box',(Get-GoalBytes ('74'+$Target)))
            if ($Early) {
                Assert-That (!$release) 'Release approved, book it without -Early'
                $record=Get-BookingBox $cfg.app_id ('65'+$Target) $Gate ''
                if ($Gate.retry) { continue }
                Assert-That ($record.Length -eq 86 -and (Test-EarlyOpen $Gate $record)) 'Release not open early'
                Assert-That (!$Manifest -or $Manifest -ceq $record.Substring(0,64)) 'The attesters vouched for another manifest'
                $proposal=Get-BookingBox $cfg.app_id ('70'+$record.Substring(0,66)) $Gate ''
                if ($Gate.retry) { continue }
                $approval='0'*64
                $refs+=@('--box',(Get-GoalBytes ('65'+$Target)))
            } else {
                $size=128; if ($Gate.tiers) { $size=194 }
                Assert-That ($release.Length -eq $size) 'Target has no current release approval'
                if ($Gate.tiers) { Assert-That (!([Convert]::ToByte($release.Substring(128,2),16) -band 4)) $BinaryOnlyRefusal }
                $approval=$release.Substring(0,64)
            }
            break
        }
        if ($Early) { Confirm-BookingRelease $Gate $Target $record.Substring(0,64) $proposal $work }
        Add-RequestContext $ctx $Gate $work $Until
        $ctx.refs+=$refs
        Write-Output "Gate $($cfg.app_id), delegate $($ctx.delegate), SHA-256 $Target, expiry round $Until, requested window $Hour (0 = earliest, 1 = priority), booking mode $mode (0 normal, 1 early, 2 binary-only)"
        $values=@((Get-GoalBytes $Target),(Get-GoalBytes $approval),("b64:"+$terms.consent),"int:$Until")
        if ($cfg.reti_validator) {
            $selector='b64:JO/XaQ=='
            $values+=@("int:$($cfg.reti_validator)","int:$($cfg.reti_node)",(Get-GoalBytes $terms.slots),(Get-GoalBytes $ctx.grants))
        } else {
            $selector='b64:Su4REw=='
            $values+=@((Get-AbiBytes $terms.members),(Get-AbiBytes $ctx.grants))
        }
        $values+="int:$Hour"
        # A format gate takes the booking mode (uint8) and stores it as the permit's kind byte.
        if ($Gate.tiers) {
            $selector=if ($cfg.reti_validator) { 'b64:TN6cxQ==' } else { 'b64:AZpNGA==' }
            $values+=Get-GoalBytes ('{0:x2}' -f $mode)
        }
        "Permit deposit $($ctx.permitRent) microAlgos to $($ctx.escrow), application call fee $(257*$ctx.fee) microAlgos"
        Write-UnsignedGroup $ctx $selector $values $ctx.permitRent (257*$ctx.fee) $Output $work
    } finally { [IO.Directory]::Delete($work,$true) }
}
# setLevel for set-level and decline-release: the level, this platform's bit and the declined binary. A new level
# record is paid with this group, and so are the permit and its receipt while the key has no receipt. The grants
# are the configured ones (Get-DelegatedConsent). Lowering to manual keeps a declined binary, so a later raise
# still refuses it; the level record is deleted only at level manual with nothing declined.
function New-UnsignedLevel($Gate,[string]$Level,[string]$Target,[string]$Output) {
    $decline=$Action -eq 'decline-release'
    if ($decline) { Assert-That ($Target -cmatch '\A[0-9a-f]{64}\z') 'Supply -TargetDigest SHA256' }
    else {
        $number=[Array]::IndexOf($AutomaticLevels,$Level)
        Assert-That ($number -ge 0) 'Supply -Level manual|critical|no-consensus|all'
        Assert-That (!$Target) 'Set-level takes only -Level and -OutputFile'
    }
    Assert-That $Gate.tiers 'This gate has no automatic upgrades'
    Assert-That (!$Gate.public -and $Gate.enrolled.Count -eq 1) 'Booking requires a synchronized local node and live grants for every member'
    $work=New-RequestWork $Output
    try {
        # The receipt and the level record are read at the decision round before any goal process runs (the
        # addresses Add-RequestContext encodes), as New-UnsignedBooking reads its boxes; a block that passes
        # during those runs does not refuse the request.
        $ctx=@{}
        $lkey='6c'+$Gate.bookingTerms.key
        $ctx.receipt=Get-BookingBox $cfg.app_id ('62'+$Gate.bookingTerms.key) $Gate ''
        $current=Get-BookingBox $cfg.app_id $lkey $Gate ''
        Assert-That (!$Gate.retry) 'Level record changed during preparation, retry'
        Add-RequestContext $ctx $Gate $work 0
        $bit=$policy.platform_index."windows-$arch-func"
        Assert-That (($bit -is [int] -or $bit -is [long]) -and $bit -ge 0 -and $bit -lt 64) 'This platform has no automatic upgrade index in the local whitelist'
        $zero='0'*64
        if ($decline) {
            Assert-That ([bool]$current) 'No automatic level: run set-level first'
            $number=[Convert]::ToByte($current.Substring(0,2),16); $declined=$Target
        } else {
            $declined=$zero; if ($current) { $declined=$current.Substring(4,64) }
        }
        $deposit=0; $levelRent=0
        if (!$current -and !($number -eq 0 -and $declined -ceq $zero)) { $levelRent=2500+400*($lkey.Length/2+99+$ctx.grants.Length/2); $deposit=$levelRent+$ctx.permitRent }
        if ($cfg.reti_validator) {
            $values=@("int:$($cfg.reti_validator)","int:$($cfg.reti_node)",(Get-GoalBytes $ctx.terms.slots),(Get-AbiBytes ''),(Get-AbiBytes $ctx.grants))
        } else {
            $values=@('int:0','int:0',(Get-GoalBytes ('0'*48)),(Get-AbiBytes $ctx.terms.members),(Get-AbiBytes $ctx.grants))
            if ($ctx.terms.members.Length -gt 5*64) { [Console]::Error.WriteLine('Automatic bookings cover nodes with up to 5 participation accounts; this node has more.') }
        }
        $values+=@((Get-GoalBytes ('{0:x2}' -f $number)),(Get-GoalBytes ('{0:x2}' -f $bit)),(Get-GoalBytes $declined))
        $ctx.refs+=@('--box',(Get-GoalBytes $lkey))
        "Gate $($cfg.app_id), delegate $($ctx.delegate), automatic level $number ($($AutomaticLevels[$number])), platform windows-$arch-func (bit $bit), declined $declined"
        # What this call changes besides the level.
        if ($current -and $number -eq 0 -and $declined -ceq $zero) {
            'This deletes the level record and automatic booking history. Restoring a level requires a new level deposit.'
        } elseif ($current -and $current.Substring(4,64) -cne $zero -and $current.Substring(4,64) -cne $declined) {
            "Replaces the earlier declined binary $($current.Substring(4,64)); that binary becomes automatically bookable again"
        } elseif (!$decline -and $declined -cne $zero) { "Keeps the declined binary $declined; it is never booked automatically" }
        $moved=$Gate.accountMarkers -and $current -and $bit -ne [Convert]::ToByte($current.Substring(2,2),16)
        if ($moved) { 'Changing platform resets automatic booking history' }
        $permit=[string]$ctx.terms.permit
        if ($permit.Length -gt 226 -and $permit.Substring(224,2) -ceq '03' -and
            ($moved -or ($current -and $number -lt [Convert]::ToByte($current.Substring(0,2),16)) -or $number -eq 0 -or $declined -ceq $permit.Substring(0,64))) {
            "This deletes your pending automatic booking of $($permit.Substring(0,64))"
        }
        if ($number -ge 1) {
            [Console]::Error.WriteLine("Levels critical and above also book critical binary-only releases; this host cannot verify them ($BinaryOnlyProblem) and will refuse them, holding the calendar slot until the window ends")
        }
        if (!$deposit) { "Deposit 0 microAlgos to $($ctx.escrow), application call fee $(20*$ctx.fee) microAlgos" }
        elseif ($ctx.permitRent) { "Deposit $deposit microAlgos to $($ctx.escrow) (level record $levelRent, permit and receipt $($ctx.permitRent)), application call fee $(20*$ctx.fee) microAlgos" }
        else { "Deposit $deposit microAlgos to $($ctx.escrow) (level record $levelRent), application call fee $(20*$ctx.fee) microAlgos" }
        Write-UnsignedGroup $ctx 'b64:EoTwpA==' $values $deposit (20*$ctx.fee) $Output $work
    } finally { [IO.Directory]::Delete($work,$true) }
}
