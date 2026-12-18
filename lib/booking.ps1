function ConvertFrom-Hex([string]$Hex) {
    $out=New-Object byte[] ($Hex.Length/2)
    for ($i=0; $i -lt $out.Length; $i++) { $out[$i]=[Convert]::ToByte($Hex.Substring(2*$i,2),16) }
    return ,$out
}
function Get-AddressHex([string]$Address) {
    $alphabet='ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'
    $raw=New-Object byte[] 32
    $v=0; $bits=0; $n=0
    foreach ($c in $Address.ToCharArray()) {
        $digit=$alphabet.IndexOf($c)
        Assert-That ($digit -ge 0) 'Invalid participation address'
        $v=$v*32+$digit; $bits+=5
        if ($bits -ge 8) {
            $bits-=8; $raw[$n]=$v -shr $bits
            $v=$v -band ((1 -shl $bits)-1); $n++
            if ($n -eq 32) { break }
        }
    }
    return ConvertTo-Hex $raw
}
function Get-ScopeHash([string[]]$Members) {
    [Array]::Sort($Members,[StringComparer]::Ordinal)
    return Get-ProgramDigest ([Convert]::ToBase64String((ConvertFrom-Hex ($Members -join ''))))
}
function Get-BookingBox($App,[string]$Key,$Tip,[string]$PublicEndpoint) {
    $name=[Convert]::ToBase64String((ConvertFrom-Hex $Key))
    $box=Get-AlgodJson "/v2/applications/$App/box?name=b64:$([uri]::EscapeDataString($name))" -Optional -PublicEndpoint $PublicEndpoint
    if (!$box) { return '' }
    Assert-That ($box.name -ceq $name) 'Unexpected booking box'
    if ((Get-UInt $box.round) -ne $Tip.round) { $Tip.retry=$true; return '' }
    return ConvertTo-Hex ([Convert]::FromBase64String($box.value))
}
# As in held_permit, format 3 keeps unfinished automatic reservations across
# resumes. Manual reservations block automation in their own cycle. The gate from
# this source lets anyone cancel a stale one (GOVERNANCE.md, Stale bookings); the
# node signs nothing, so it only reports the reservation until someone does.
function Set-HeldPermit($Tip,[string]$Raw,$Cycle) {
    $kind=[Convert]::ToByte($Raw.Substring(224,2),16); $expiry=[Convert]::ToUInt64($Raw.Substring(192,16),16)
    $end=[Convert]::ToUInt64($Raw.Substring(306,16),16)
    if ($end -gt $Tip.time -and $expiry -ge $Tip.round -and
        (($kind -eq 3 -and $Tip.accountMarkers) -or ($kind -ne 3 -and [Convert]::ToUInt64($Raw.Substring(208,16),16) -eq $Cycle))) {
        $Tip.held=@{kind=$kind;end=$end;expiry=$expiry}
    }
}
# The grants of the level record as bookAuto checks them (each owner's grant live for this scope, one delegate):
# their earliest expiry round, or 0 when one does not check out. As level_grants_until in booking.sh.
function Get-LevelGrantsUntil($Tip,$Registry,[string[]]$Subjects,[string]$Scope,[string]$PublicEndpoint) {
    $grants=$Tip.level.Substring(198)
    if ($grants.Length -ne 64*$Subjects.Count) { return [uint64]0 }
    $until=$null; $delegate=''
    for ($i=0;$i -lt $Subjects.Count;$i++) {
        $record=Get-BookingBox $Registry $grants.Substring(64*$i,64) $Tip $PublicEndpoint
        if ($Tip.retry) { return [uint64]0 }
        if ($record.Length -ne 210 -or $record.Substring(0,64) -cne $Subjects[$i] -or $record.Substring(128,64) -cne $Scope -or
            $record.Substring(208) -cne '01' -or $record.Substring(192,4) -cne '0000' -or ($delegate -and $record.Substring(64,64) -cne $delegate)) { return [uint64]0 }
        $delegate=$record.Substring(64,64); $expires=[Convert]::ToUInt64($record.Substring(192,16),16)
        if ($null -eq $until -or $expires -lt $until) { $until=$expires }
    }
    return [uint64]$until
}
function Get-DelegatedConsent($Tip,$Globals,$Cycle,[string[]]$Members,$Registry,[string]$PublicEndpoint) {
    [Array]::Sort($Members,[StringComparer]::Ordinal)
    $memberHash=Get-ScopeHash $Members
    $subjects=$Members
    $suffix=''
    $slots=''
    # A gate on the format path stores the booking kind at byte 112 (hex 224); later fields move by one byte.
    $moved=0
    if ($Tip.tiers) { $moved=2 }
    if ($cfg.reti_validator) {
        $reti=$Globals['cmVnaXN0cnk=']
        Assert-That ($reti.type -eq 2 -and (Get-UInt $reti.uint) -gt 0) 'Invalid Reti registry'
        $key='72'+('{0:x16}{1:x16}' -f [uint64]$cfg.reti_validator,[uint64]$cfg.reti_node)
        $roles=Get-BookingBox $reti.uint ('76'+('{0:x16}' -f [uint64]$cfg.reti_validator)) $Tip $PublicEndpoint
        if ($Tip.retry) { return }
        Assert-That ($roles.Length -ge 464 -and $roles.Substring(0,16) -ceq ('{0:x16}' -f [uint64]$cfg.reti_validator)) 'Invalid Reti registry record'
        $slots=$roles.Substring($roles.Length-384+48*($cfg.reti_node-1),48)
        $subjects=@($roles.Substring(16,64))
        $suffix=$slots+$memberHash
        $expected=576+$moved
        $offset=448+$moved
    } else {
        $key='6e'+$memberHash
        $expected=400+$moved+64*$Members.Count
        $offset=336+$moved
    }
    $scope=Get-ProgramDigest ([Convert]::ToBase64String((ConvertFrom-Hex ('4e6f646555702f7631'+('{0:x16}' -f [uint64]$cfg.app_id)+$key+$suffix))))
    $raw=Get-BookingBox $cfg.app_id $key $Tip $PublicEndpoint
    # The level record l||key holds the delegate's automatic level; status shows it.
    if ($Tip.tiers) { $Tip.level=Get-BookingBox $cfg.app_id ('6c'+$key) $Tip $PublicEndpoint }
    if ($Tip.retry) { return }
    if ($Tip.tiers) {
        if ($raw.Length -eq $expected) { Set-HeldPermit $Tip $raw $Cycle }
        if ($Tip.level) { $Tip.levelUntil=Get-LevelGrantsUntil $Tip $Registry $subjects $scope $PublicEndpoint; if ($Tip.retry) { return } }
    }
    $requests='booking-request','set-level','decline-release'
    if ($Action -in $requests) {
        $Tip.bookingTerms=@{key=$key;slots=$slots;members=($Members -join '');registry=$Registry;reti=$Globals['cmVnaXN0cnk='].uint
            exists=[bool]$raw;permit=[string]$raw;cycle=$Cycle;consent=$Globals['Y29uc2VudA=='].bytes}
    }
    if ($Action -in @('scheduler-preflight','enroll')+$requests -and $cfg.delegation_grants.Count) { $raw='' }
    $delegate=''
    if ($raw) {
        Assert-That ($raw.Length -eq $expected) 'Malformed delegated permit'
        if ($slots -and ($slots -cne $raw.Substring(336+$moved,48) -or $subjects[0] -cne $raw.Substring(384+$moved,64))) { return }
        $delegate=$raw.Substring($offset,64)
        $ids=$raw.Substring($offset+64)
    } else {
        if ($Action -notin @('scheduler-preflight','enroll')+$requests) { return }
        $ids=($cfg.delegation_grants -join '')
        if ($ids.Length -ne 64*$subjects.Count -or $ids -cnotmatch '\A[0-9a-f]+\z') { return }
    }
    $summary=''
    for ($i=0;$i -lt $subjects.Count;$i++) {
        $id=$ids.Substring(64*$i,64)
        $record=Get-BookingBox $Registry $id $Tip $PublicEndpoint
        if ($record.Length -ne 210 -or $record.Substring(0,64) -cne $subjects[$i] -or
            $record.Substring(128,64) -cne $scope -or $record.Substring(208) -cne '01' -or
            [Convert]::ToUInt64($record.Substring(192,16),16) -lt $Tip.round) { return }
        if (!$delegate) { $delegate=$record.Substring(64,64) }
        if ($delegate -cne $record.Substring(64,64)) { return }
        $summary+=$id+$record
    }
    $Tip.enrolled=@("$key $delegate $summary")
    if (!$raw) { return }
    if ($Cycle -ne [Convert]::ToUInt64($raw.Substring(208,16),16)) { return }
    # The kind byte: 0 normal, 1 early, 2 binary-only with acknowledgement, 3 automatic.
    $kind=0
    if ($moved) { $kind=[Convert]::ToByte($raw.Substring(224,2),16); Assert-That ($kind -le 3) 'Malformed booking' }
    $expiry=[Convert]::ToUInt64($raw.Substring(192,16),16)
    if ($expiry -lt $Tip.round -or $Cycle%2) { return }
    return @{owner="$key-$delegate-$summary";target=$raw.Substring(0,64);binding=$raw.Substring(64,128);expiry=$expiry;permit=$raw.Substring(224+$moved,112);kind=$kind}
}
function Test-BookingWindow($Gate,[long]$Now,[long]$LedgerTime=$Gate.time) {
    foreach ($w in $Gate.windows) {
        if ($Now -ge $w.start -and $LedgerTime -ge $w.start -and
            (!$w.end -or ($Now -lt $w.end -and $LedgerTime -lt $w.end))) { return $true }
    }
    return $false
}
function Wait-StagedBooking($Staged) {
    $timer=[Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $fresh=Get-Decision
        # The program and interface seen at the pass's first decision must hold until the stop.
        Assert-That ($fresh.program -ceq $Staged.program) 'Gate program changed during this pass; the next pass starts fresh'
        Assert-That ($fresh.binding -ceq $Staged.binding -and $fresh.target -ceq $Staged.target -and
            $fresh.version -ceq $Staged.version -and $fresh.channel -ceq $Staged.channel) 'Authorization or installation changed during staging'
        Assert-That ($fresh.receipts -ceq $Staged.receipts) 'Booking changed during staging'
        $now=([DateTimeOffset](Get-Date)).ToUnixTimeSeconds()
        if ((Test-BookingWindow $fresh $now) -or $fresh.time -ge $now -or $timer.Elapsed.TotalSeconds -ge 60 -or
            !(Test-BookingWindow $fresh $now $now)) { return $fresh }
        Start-Sleep -Seconds 2
    }
}
