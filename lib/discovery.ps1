# Native Windows supports the dedicated FUNC service. Other live algod PIDs
# stay visible as unknown and cannot establish a unique active-key match.
function Get-DiscoveryAccounts {
    for ($i=0;$i -lt 3;$i++) {
        $probe=Get-RoundStatus
        $keys=@()
        foreach ($entry in @(Get-AlgodJson '/v2/participation')) { foreach ($key in @($entry)) { $keys+=$key } }
        $eligible=Get-InRangeParticipation $keys $probe.round
        $summary=@(); $active=$false; $retry=$false
        foreach ($addr in @($keys | ForEach-Object {$_.address} | Sort-Object -Unique)) {
            $info=Get-AlgodJson "/v2/accounts/${addr}?exclude=all"
            if ((Get-UInt $info.round) -ne $probe.round) { $retry=$true; break }
            Assert-That ($info.address -ceq $addr -and $info.status -cin 'Online','Offline','Not Participating') 'Invalid ledger account'
            $p=$info.participation; $state='inactive'
            if ($info.status -ceq 'Online') { Assert-That ($null -ne $p) 'Missing online registration' }
            if ($info.status -ceq 'Online' -and (Get-UInt $p.'vote-first-valid') -le $probe.round -and (Get-UInt $p.'vote-last-valid') -ge $probe.round) {
                foreach ($field in 'vote-participation-key','selection-participation-key') {
                    Assert-That ($p.$field -cmatch '\A[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=\z' -and $p.$field -cne ('A'*43+'=')) 'Invalid registration'
                }
                foreach ($key in $eligible[$addr]) {
                    if ($key.'vote-participation-key' -ceq $p.'vote-participation-key' -and $key.'selection-participation-key' -ceq $p.'selection-participation-key') {
                        $state='active'; $active=$true; break
                    }
                }
            }
            $summary+="$addr $state"
        }
        if ($retry -or (Get-UInt (Get-AlgodJson '/v2/status').'last-round') -ne $probe.round) { continue }
        return @{ accounts=$summary; active=$active; unknown=[bool]($probe.problem -and $keys.Count) }
    }
    throw 'Participation information changed during inspection'
}

function Get-NodeDataPath([string]$Path) {
    Assert-That ($Path -match '^[A-Za-z]:[\\/]' -and $Path -notmatch '[\x00-\x1f]') 'Expected absolute local data path'
    $full=[IO.Path]::GetFullPath($Path).TrimEnd('\')
    $default=Join-Path $env:ProgramData 'func'
    if ($full.StartsWith($default+'\',[StringComparison]::OrdinalIgnoreCase)) {
        $item=Get-Item -LiteralPath $default -Force -ErrorAction SilentlyContinue
        if ($item.LinkType -eq 'Junction' -and @($item.Target).Count -eq 1) {
            return (Join-Path $item.Target[0] $full.Substring($default.Length+1))
        }
    }
    return $full
}

function Select-NodeConfig {
    $live=@(Get-CimInstance Win32_Process -Filter "Name='algod.exe'")
    $folders=@((Join-Path $env:ProgramData 'Nodely Updater'),(Split-Path $PSScriptRoot),(Get-Location).Path)
    $nodes=@{}
    [Console]::Error.WriteLine('Local Algorand nodes')
    foreach ($proc in $live) {
        $idValue=[int]$proc.ProcessId
        $node=@{unknown=$true; active=$false; data=$null; accounts=@()}
        $nodes[$idValue]=$node
        try {
            Assert-That ($proc.CommandLine -match '(?:^|\s)-d(?:\s+|=)(?:"([^"]+)"|(\S+))') 'Unknown data directory'
            $data=Get-NodeDataPath ($Matches[1]+$Matches[2])
            $bin=Split-Path $proc.ExecutablePath
            $folders+=@($bin,$data,(Split-Path $data))
            $token=Join-Path $data 'algod.admin.token'
            $cfg=@{binary_dir=$bin;data_dir=$data;algod_url='http://127.0.0.1:1';follow_algod_port=$true;token_file=$token}
            Assert-That ([int][IO.File]::ReadAllText((Join-Path $data 'algod.pid')) -eq $idValue) 'PID mismatch'
            Test-Layout
            $node.data=$data
            Assert-That (!((Get-Item -LiteralPath $token).Attributes -band [IO.FileAttributes]::ReparsePoint)) 'Unknown token file'
            $info=Get-DiscoveryAccounts
            foreach ($key in 'unknown','active','accounts') { $node[$key]=$info[$key] }
        } catch { $node.unknown=$true }
        [Console]::Error.WriteLine("  RUNNING PID $idValue  $($node.data)")
        foreach ($account in $node.accounts) { [Console]::Error.WriteLine("    $account") }
        if ($node.unknown) { [Console]::Error.WriteLine('    Current participation could not be verified') }
        elseif (!$node.accounts.Count) { [Console]::Error.WriteLine('    No local participation accounts') }
    }
    $paths=@(foreach ($dir in $folders | Sort-Object -Unique) {
        foreach ($pattern in '*.json','*\node.json','nodes\*.json') {
            Get-ChildItem -Path (Join-Path ([WildcardPattern]::Escape($dir)) $pattern) -File -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName
        }
    })
    $task=Get-ScheduledTask -TaskName 'Nodely Algorand Updater*' -TaskPath '\' -ErrorAction SilentlyContinue |
        Where-Object { $_.TaskName -cmatch '^Nodely Algorand Updater( \([a-z][a-z0-9-]{0,31}\))?$' }
    foreach ($entry in $task.Actions) {
        if ($entry.Arguments -match '(?i)-File\s+"[^"]+updater\.ps1"\s+apply\s+"([A-Za-z]:[^"]+)"') { $paths+=$Matches[1] }
    }
    $preferred=$null
    if ($live.Count -eq 1) { $preferred=$live[0].ProcessId }
    elseif (!@($nodes.Values | Where-Object { $_.unknown }).Count) {
        $active=@($nodes.Keys | Where-Object {$nodes[$_].active})
        if ($active.Count -eq 1) { $preferred=$active[0] }
    }
    $choices=@(); $seenProfiles=@{}
    foreach ($file in $paths | Sort-Object -Unique) {
        try {
            $item=Get-Item -LiteralPath $file
            if ($item.Length -gt 1MB -or $item.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($privileged) { Assert-TrustedPath $file }
            $cfg=Read-JsonFile $file
            if ($cfg.adapter -cne 'func' -or $cfg.controller -cne 'windows' -or !$cfg.app_id) { continue }
        } catch { continue }
        try {
            $data=Get-NodeDataPath $cfg.data_dir
            $idValue=[int][IO.File]::ReadAllText((Join-Path $data 'algod.pid'))
            Assert-That ($nodes.ContainsKey($idValue) -and $nodes[$idValue].data -eq $data) 'Unknown daemon'
            Test-Layout
            Assert-That ($cfg.token_file -eq (Join-Path $cfg.data_dir 'algod.admin.token')) 'Unknown token file'
        } catch {
            [Console]::Error.WriteLine("  No verified running match: $file")
            continue
        }
        if ($null -ne $preferred -and $preferred -ne $idValue) {
            [Console]::Error.WriteLine("  PID $idValue  $file (another node has active keys)")
            continue
        }
        $digest=Get-Sha $file
        if ($seenProfiles.ContainsKey($digest)) {
            [Console]::Error.WriteLine("  $file duplicates $($seenProfiles[$digest])")
            continue
        }
        $seenProfiles[$digest]=$file
        $choices+=$file
        [Console]::Error.WriteLine("  [$($choices.Count)] PID $idValue  $file")
    }
    Assert-That ($choices.Count -gt 0) 'No matching NodeUp configuration for the running node selection. Save a configured FUNC profile under ProgramData\Nodely Updater.'
    if ($null -ne $preferred -and $choices.Count -eq 1) {
        [Console]::Error.WriteLine("Selected PID $preferred / $($choices[0])")
        return $choices[0]
    }
    [Console]::Error.Write('Choose a configuration number (Enter to cancel): ')
    $number=[Console]::ReadLine()
    Assert-That ($number -match '^[1-9][0-9]{0,6}$' -and [int]$number -le $choices.Count) 'Selection cancelled or invalid'
    return $choices[([int]$number)-1]
}
