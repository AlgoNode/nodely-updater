# QR Code Model 2, version 5-L, byte mode, mask 0. Return rows with quiet zone.
function Get-PaymentQr([string]$Uri) {
    if ($Uri -cnotmatch '\Aperawallet://[A-Z2-7]{58}\?amount=[1-9][0-9]*\z' -or $Uri.Length -gt 106) { throw 'Invalid Pera payment URI' }
    $data=New-Object 'System.Collections.Generic.List[byte]'
    # Byte mode indicator and 8-bit length. Byte payload starts on a half-byte.
    $data.Add([byte](64 -bor ($Uri.Length -shr 4)))
    $carry=($Uri.Length -band 15) -shl 4
    foreach ($b in [Text.Encoding]::ASCII.GetBytes($Uri)) {
        $data.Add([byte]($carry -bor ($b -shr 4)))
        $carry=($b -band 15) -shl 4
    }
    $data.Add([byte]$carry)
    for ($i=0;$data.Count -lt 108;$i++) { if ($i%2) { $data.Add(17) } else { $data.Add(236) } }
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
    $gen=New-Object int[] 27
    $ecc=New-Object int[] 27
    $gen[0]=1
    for ($i=0;$i -lt 26;$i++) {
        for ($j=$i+1;$j -gt 0;$j--) { $gen[$j]=$gen[$j] -bxor (Multiply-QrByte $gen[($j-1)] $exp[$i]) }
    }
    foreach ($b in $data) {
        $lead=$b -bxor $ecc[0]
        for ($j=0;$j -lt 26;$j++) { $ecc[$j]=$ecc[($j+1)] -bxor (Multiply-QrByte $lead $gen[($j+1)]) }
    }
    for ($j=0;$j -lt 26;$j++) { $data.Add([byte]$ecc[$j]) }
    $size=37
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
    Set-QrFinder 33 3
    Set-QrFinder 3 33
    for ($dy=-2;$dy -le 2;$dy++) {
        for ($dx=-2;$dx -le 2;$dx++) {
            $grid[(30+$dx),(30+$dy)]=[int]([Math]::Max([Math]::Abs($dx),[Math]::Abs($dy)) -ne 1)
        }
    }
    function Get-FormatBit([int]$I) { return (0x77c4 -shr $I) -band 1 }
    for ($i=0;$i -lt 6;$i++) { $grid[8,$i]=Get-FormatBit $i }
    $grid[8,7]=Get-FormatBit 6; $grid[8,8]=Get-FormatBit 7; $grid[7,8]=Get-FormatBit 8
    for ($i=9;$i -lt 15;$i++) { $grid[(14-$i),8]=Get-FormatBit $i }
    for ($i=0;$i -lt 8;$i++) { $grid[(36-$i),8]=Get-FormatBit $i }
    for ($i=8;$i -lt 15;$i++) { $grid[8,(22+$i)]=Get-FormatBit $i }
    $grid[8,29]=1
    $up=$true; $pos=0
    for ($right=36;$right -gt 0;$right-=2) {
        if ($right -eq 6) { $right-- }
        for ($i=0;$i -lt 37;$i++) {
            $y=if ($up) { 36-$i } else { $i }
            for ($j=0;$j -lt 2;$j++) {
                $x=$right-$j
                if ($grid[$x,$y] -ge 0) { continue }
                $bit=0
                if ($pos -lt 8*$data.Count) { $bit=($data[($pos -shr 3)] -shr (7-$pos%8)) -band 1 }
                $grid[$x,$y]=$bit -bxor [int](($x+$y)%2 -eq 0)
                $pos++
            }
        }
        $up=!$up
    }
    for ($y=-4;$y -lt 41;$y++) {
        if ($y -lt 0 -or $y -ge 37) { '0'*45; continue }
        $line='0000'
        for ($x=0;$x -lt 37;$x++) { $line+=[string]$grid[$x,$y] }
        $line+'0000'
    }
}
