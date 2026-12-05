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
function Get-RetiConsent($Tip,$Registry,$Cycle,[string]$PublicEndpoint) {
    $key='72'+'{0:x16}{1:x16}' -f [uint64]$cfg.reti_validator,[uint64]$cfg.reti_node
    $raw=Get-BookingBox $cfg.app_id $key $Tip $PublicEndpoint
    if (!$raw) { return }
    Assert-That ($raw.Length -eq 448) 'Malformed Reti consent'
    $record=Get-BookingBox $Registry ('76'+'{0:x16}' -f [uint64]$cfg.reti_validator) $Tip $PublicEndpoint
    if ($Tip.retry) { return }
    Assert-That ($record.Length -ge 464 -and $record.Substring(0,16) -ceq ('{0:x16}' -f [uint64]$cfg.reti_validator)) 'Invalid Reti registry record'
    $offset=$record.Length-384+48*($cfg.reti_node-1)
    if ($record.Substring($offset,48) -cne $raw.Substring(336,48) -or $record.Substring(16,64) -cne $raw.Substring(384,64)) { return }
    $expiry=[Convert]::ToUInt64($raw.Substring(192,16),16)
    if ($expiry -lt $Tip.round -or $Cycle%2 -or $Cycle -ne [Convert]::ToUInt64($raw.Substring(208,16),16)) { return }
    return @{owner="reti-$($cfg.reti_validator)-$($cfg.reti_node)-$($raw.Substring(384,64))-$($raw.Substring(336,48))";target=$raw.Substring(0,64);binding=$raw.Substring(64,128);expiry=$expiry;permit=$raw.Substring(224,112)}
}
function Test-BookingWindow($Gate,[long]$Now) {
    foreach ($w in $Gate.windows) {
        if ($Now -ge $w.start -and $Gate.time -ge $w.start -and
            (!$w.end -or ($Now -lt $w.end -and $Gate.time -lt $w.end))) { return $true }
    }
    return $false
}
