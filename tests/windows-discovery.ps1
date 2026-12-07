# Native Windows path and chooser tests with isolated process and service fixtures.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. (Join-Path $root 'lib/windows.ps1')
. (Join-Path $root 'lib/discovery.ps1')
$lab=New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString()))
$oldProgramData=$env:ProgramData
$oldInput=[Console]::In
Push-Location $lab.FullName
try {
    $env:ProgramData=$lab.FullName
    $profiles=New-Item -ItemType Directory -Path 'Nodely Updater'
    $liveNodes=@()
    foreach ($number in 1,2) {
        $data=(New-Item -ItemType Directory -Path "data $number").FullName
        $bin=(New-Item -ItemType Directory -Path "bin $number").FullName
        [IO.File]::WriteAllText((Join-Path $data 'algod.pid'),"$number")
        [IO.File]::WriteAllText((Join-Path $data 'algod.admin.token'),'fixture')
        $liveNodes+=@{ProcessId=$number;ExecutablePath=(Join-Path $bin 'algod.exe');CommandLine="algod.exe -d `"$data`""}
        Write-AtomicJson (Join-Path $profiles.FullName "$number.json") @{adapter='func';controller='windows';app_id=1;data_dir=$data;binary_dir=$bin;token_file=(Join-Path $data 'algod.admin.token')}
    }
    function Get-CimInstance { $liveNodes | ForEach-Object { [pscustomobject]$_ } }
    function Get-ScheduledTask { }
    function Test-Layout { Assert-That ($cfg.data_dir -like "$($lab.FullName)*") 'Unexpected test data directory' }
    function Get-DiscoveryAccounts {
        $num=[int][IO.File]::ReadAllText((Join-Path $cfg.data_dir 'algod.pid'))
        return @{unknown=$num -eq $unreadable;active=$num -in $withKeys;accounts=@()}
    }
    function Choose([string]$Answer) {
        [Console]::SetIn((New-Object IO.StringReader($Answer)))
        Select-NodeConfig
    }
    function Need-Choice {
        try { Choose '' } catch { Assert-That ($_.Exception.Message -like '*Selection cancelled*') $_.Exception.Message; return }
        throw 'Expected an ambiguous selection'
    }
    $unreadable=0; $withKeys=@(2)
    $second=Join-Path $profiles.FullName '2.json'
    Assert-That ((Choose '') -eq $second) 'Sole active node not selected'
    $unreadable=1; Need-Choice; $unreadable=0
    $withKeys=@(1,2); Need-Choice
    Assert-That ((Choose '2') -eq $second) 'Manual choice failed'
    $withKeys=@(); Need-Choice
    $liveNodes=@($liveNodes[1])
    Assert-That ((Choose '') -eq $second) 'Sole running node not selected'
    Copy-Item $second (Join-Path $profiles.FullName 'other.json')
    Assert-That ((Choose '') -eq $second) 'Identical profiles prompted for a choice'
    $other=Join-Path $profiles.FullName 'other.json'
    $different=Read-JsonFile $other
    $different.app_id=2
    Write-AtomicJson $other $different
    Need-Choice
    Write-Output 'PASS Windows node selection, active, unknown, ambiguous, stopped and duplicate profiles'
} finally {
    [Console]::SetIn($oldInput)
    $env:ProgramData=$oldProgramData
    Pop-Location
    Remove-Item -Recurse -Force -LiteralPath $lab.FullName
}
