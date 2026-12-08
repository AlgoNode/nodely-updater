# QR Code Model 2, versions 5-L and 9-L, byte mode, mask 0. Return rows with quiet zone.
function Get-PaymentQr([string]$Uri,[switch]$Recovery) {
    if ($Recovery) {
        if ($Uri -cnotmatch '\A[a-z]{1,8}( [a-z]{1,8}){24}\z') { throw 'Invalid recovery phrase' }
        $size=53; $blockCount=2; $blockLength=116; $parity=30
    } else {
        if ($Uri -cnotmatch '\Aperawallet://[A-Z2-7]{58}\?amount=[1-9][0-9]*\z' -or $Uri.Length -gt 106) { throw 'Invalid Pera payment URI' }
        $size=37; $blockCount=1; $blockLength=108; $parity=26
    }
    $data=New-Object 'System.Collections.Generic.List[byte]'
    # Byte mode indicator and 8-bit length. Byte payload starts on a half-byte.
    $data.Add([byte](64 -bor ($Uri.Length -shr 4)))
    $carry=($Uri.Length -band 15) -shl 4
    foreach ($b in [Text.Encoding]::ASCII.GetBytes($Uri)) {
        $data.Add([byte]($carry -bor ($b -shr 4)))
        $carry=($b -band 15) -shl 4
    }
    $data.Add([byte]$carry)
    for ($i=0;$data.Count -lt $blockCount*$blockLength;$i++) { if ($i%2) { $data.Add(17) } else { $data.Add(236) } }
    $exp=New-Object int[] 255
    $log=New-Object int[] 256
    $v=1
    for ($i=0;$i -lt 255;$i++) {
        $exp[$i]=$v; $log[$v]=$i; $v=$v -shl 1
        if ($v -ge 256) { $v=$v -bxor 285 }
    }
    function Multiply-QrByte([int]$A,[int]$B) {
        if (!$A -or !$B) { return 0 }
        return $exp[($log[$A]+$log[$B])%255]
    }
    $gen=New-Object int[] ($parity+1)
    $gen[0]=1
    for ($i=0;$i -lt $parity;$i++) {
        for ($j=$i+1;$j -gt 0;$j--) { $gen[$j]=$gen[$j] -bxor (Multiply-QrByte $gen[($j-1)] $exp[$i]) }
    }
    $stream=New-Object byte[] ($blockCount*($blockLength+$parity))
    for ($block=0;$block -lt $blockCount;$block++) {
        $ecc=New-Object int[] ($parity+1)
        for ($i=0;$i -lt $blockLength;$i++) {
            $b=$data[$block*$blockLength+$i]
            $stream[$i*$blockCount+$block]=$b
            $lead=$b -bxor $ecc[0]
            for ($j=0;$j -lt $parity;$j++) { $ecc[$j]=$ecc[($j+1)] -bxor (Multiply-QrByte $lead $gen[($j+1)]) }
        }
        for ($j=0;$j -lt $parity;$j++) { $stream[($blockLength+$j)*$blockCount+$block]=$ecc[$j] }
    }
    $grid=New-Object 'int[,]' $size,$size
    for ($i=0;$i -lt $size;$i++) {
        for ($j=0;$j -lt $size;$j++) { $grid[$i,$j]=-1 }
    }
    for ($i=0;$i -lt $size;$i++) { $grid[6,$i]=$grid[$i,6]=[int]($i%2 -eq 0) }
    function Set-QrFinder([int]$Cx,[int]$Cy) {
        for ($dy=-4;$dy -le 4;$dy++) {
            for ($dx=-4;$dx -le 4;$dx++) {
                $x=$Cx+$dx; $y=$Cy+$dy
                if ($x -ge 0 -and $x -lt $size -and $y -ge 0 -and $y -lt $size) {
                    $d=[Math]::Max([Math]::Abs($dx),[Math]::Abs($dy))
                    $grid[$x,$y]=[int]($d -ne 2 -and $d -ne 4)
                }
            }
        }
    }
    Set-QrFinder 3 3
    Set-QrFinder ($size-4) 3
    Set-QrFinder 3 ($size-4)
    $centers=if ($Recovery) { 6,26,46 } else { 6,30 }
    foreach ($cy in $centers) { foreach ($cx in $centers) {
        if (($cx -eq 6 -and $cy -in 6,($size-7)) -or ($cy -eq 6 -and $cx -eq $size-7)) { continue }
        for ($dy=-2;$dy -le 2;$dy++) { for ($dx=-2;$dx -le 2;$dx++) {
            $grid[($cx+$dx),($cy+$dy)]=[int]([Math]::Max([Math]::Abs($dx),[Math]::Abs($dy)) -ne 1)
        } }
    } }
    if ($Recovery) { for ($i=0;$i -lt 18;$i++) {
        $x=$size-11+$i%3; $y=[Math]::Floor($i/3)
        $grid[$x,$y]=$grid[$y,$x]=(0x9a99 -shr $i) -band 1
    } }
    function Get-FormatBit([int]$I) { return (0x77c4 -shr $I) -band 1 }
    for ($i=0;$i -lt 6;$i++) { $grid[8,$i]=Get-FormatBit $i }
    $grid[8,7]=Get-FormatBit 6; $grid[8,8]=Get-FormatBit 7; $grid[7,8]=Get-FormatBit 8
    for ($i=9;$i -lt 15;$i++) { $grid[(14-$i),8]=Get-FormatBit $i }
    for ($i=0;$i -lt 8;$i++) { $grid[($size-1-$i),8]=Get-FormatBit $i }
    for ($i=8;$i -lt 15;$i++) { $grid[8,($size-15+$i)]=Get-FormatBit $i }
    $grid[8,($size-8)]=1
    $up=$true; $pos=0
    for ($right=$size-1;$right -gt 0;$right-=2) {
        if ($right -eq 6) { $right-- }
        for ($i=0;$i -lt $size;$i++) {
            $y=if ($up) { $size-1-$i } else { $i }
            for ($j=0;$j -lt 2;$j++) {
                $x=$right-$j
                if ($grid[$x,$y] -ge 0) { continue }
                $bit=0
                if ($pos -lt 8*$stream.Length) { $bit=($stream[($pos -shr 3)] -shr (7-$pos%8)) -band 1 }
                $grid[$x,$y]=$bit -bxor [int](($x+$y)%2 -eq 0)
                $pos++
            }
        }
        $up=!$up
    }
    for ($y=-4;$y -lt $size+4;$y++) {
        if ($y -lt 0 -or $y -ge $size) { '0'*($size+8); continue }
        $line='0000'
        for ($x=0;$x -lt $size;$x++) { $line+=[string]$grid[$x,$y] }
        $line+'0000'
    }
}
