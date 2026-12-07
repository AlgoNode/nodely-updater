#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory,Position=0)][ValidateSet('configure','check','apply','upgrade','rollback','version','telemetry','preview','select-node','scheduler-preflight')][string]$Action,
    [Parameter(Position=1)][string]$Config,
    [string]$DataDir,[string]$StateDir,[uint64]$AppId,[string]$Creator,[string]$GenesisHash,
    [switch]$Onboard,[switch]$Dry,[string]$PublicName,[string[]]$Mirror,[string]$Keyring,[string]$AlgodUrl,[string]$LogFile,[switch]$MainnetRecovery,[uint64]$RetiValidator,[uint64]$RetiNode
)
$ErrorActionPreference='Stop'
$transcriptStarted=$false
. (Join-Path $PSScriptRoot 'lib/windows.ps1')
. (Join-Path $PSScriptRoot 'lib/upgrader-events.ps1')
$terminal = !$LogFile -and ![Console]::IsErrorRedirected -and ![Console]::IsInputRedirected -and
    (![Console]::IsOutputRedirected -or $Action -in 'configure','select-node') -and
    ([Environment]::GetCommandLineArgs() -notcontains '-NonInteractive')
function Write-Step([int]$Icon, [string]$Message) {
    if (!$terminal) { return }
    # Windows PowerShell 5.1 otherwise encodes emoji as question marks on OEM consoles.
    $encoding=[Console]::OutputEncoding
    try {
        if ($encoding.CodePage -ne 65001) { [Console]::OutputEncoding=New-Object Text.UTF8Encoding($false) }
        [Console]::Error.WriteLine(('{0}  {1}' -f [char]::ConvertFromUtf32($Icon),$Message))
    } finally {
        if ($encoding.CodePage -ne 65001) { [Console]::OutputEncoding=$encoding }
    }
}
function Write-Result([int]$Icon, [string]$Message) {
    if ($terminal) { Write-Step $Icon $Message } else { Write-Output $Message }
}
function Show-Layout {
    $idValue=[IO.File]::ReadAllText((Join-Path $cfg.data_dir 'algod.pid')).Trim()
    Write-Result 0x2705 "PID $idValue owns the API listener at $script:endpoint"
    Write-Result 0x1F527 'Adapter     FUNC / Controller  Windows service (Algorand Node)'
    Write-Result 0x1F4E1 "Telemetry   $(Get-NodelyTelemetry $cfg.data_dir)"
}
function Show-Decision($Gate) {
    Write-Result 0x1F511 "$($Gate.keyCount) local participation key(s), $($Gate.matchingAccounts.Count) matching registered account(s)"
    foreach ($account in $Gate.matchingAccounts) { Write-Result 0x2022 $account }
    Write-Result 0x26D3 "App $($cfg.app_id) / round $($Gate.round) / installed $($Gate.version) ($($Gate.channel))"
    if ($Gate.target) {
        foreach ($receipt in ($Gate.receipts.TrimEnd() -split "`n")) { Write-Result 0x2705 "Consent     $(($receipt -split ' ')[0])" }
    }
}
function Show-OptInWizard($Gate) {
    if (!$terminal -or !$Gate.matchingAccounts.Count) { return }
    foreach ($addr in $Gate.matchingAccounts) { Write-Step 0x1F511 "Eligible sender: $addr" }
    Write-Step 0x1F4DD "Choose Application Call (appl), app $($cfg.app_id), On Completion = Opt In. Leave application arguments empty."
    $wizard=(Read-JsonFile (Join-Path $PSScriptRoot 'lib/lora-qr.json')).($cfg.genesis_hash)
    if (!$wizard) { return }
    Write-Step 0x1F517 "Open the wizard, choose the sender above, review and sign: $($wizard.url)"
    $glyphs=@(' ',[char]0x2584,[char]0x2580,[char]0x2588)
    for ($y=0; $y -lt $wizard.modules.Count; $y+=2) {
        $top=$wizard.modules[$y]
        $bottom=if ($y+1 -lt $wizard.modules.Count) { $wizard.modules[$y+1] } else { '0'*$top.Length }
        $line=for ($x=0; $x -lt $top.Length; $x++) {
            $glyphs[(2*[int]($top[$x] -eq '1')+[int]($bottom[$x] -eq '1'))]
        }
        Write-Host (-join $line) -ForegroundColor Black -BackgroundColor White
    }
}
function Invoke-Update {
    if ($Action -eq 'configure') {
        Assert-That ($DataDir -and $StateDir -and $AppId -and $Creator -and $GenesisHash -and $Mirror) 'Supply DataDir, StateDir, AppId, Creator, GenesisHash and Mirror'
        $rootDir=if ($env:FUNC_DATA_DIR) { $env:FUNC_DATA_DIR } else { Join-Path $env:ProgramData 'func' }
        $dataPath=[IO.Path]::GetFullPath($DataDir)
        Test-DockerDataDirectory $dataPath
        $net=[IO.File]::ReadAllText((Join-Path $dataPath 'algod.net')).Trim()
        Assert-That ($net -match ':([0-9]{1,5})$') 'Invalid algod.net'
        $defaultUrl="http://127.0.0.1:$($Matches[1])"
        $cfg=[ordered]@{
            adapter='func';controller='windows';binary_dir=(Join-Path $rootDir 'bin')
            data_dir=$dataPath;state_dir=[IO.Path]::GetFullPath($StateDir)
            app_id=$AppId;creator=$Creator;genesis_hash=$GenesisHash;manifest_mirrors=$Mirror
            algod_url=$(if ($AlgodUrl) {$AlgodUrl} else {$defaultUrl});follow_algod_port=(!$AlgodUrl)
            token_file=(Join-Path $dataPath 'algod.admin.token')
        }
        if ($RetiValidator -or $RetiNode) { $cfg.reti_validator=$RetiValidator; $cfg.reti_node=$RetiNode }
        if ($MainnetRecovery) { $cfg.mainnet_recovery=$true }
        if ($Keyring) { $cfg.release_keyring=[IO.Path]::GetFullPath($Keyring); $cfg.require_signature=$true }
    } else { $cfg=Read-JsonFile $Config; Test-DockerDataDirectory $cfg.data_dir }
    Assert-That ($cfg.adapter -notin 'docker','container') 'unsupported install method: Docker/container'
    Assert-That ($cfg.adapter -ceq 'func' -and $cfg.controller -ceq 'windows' -and $cfg.creator -cmatch '^[A-Z2-7]{58}$' -and (Get-UInt $cfg.app_id) -gt 0 -and [Convert]::FromBase64String($cfg.genesis_hash).Length -eq 32) 'Invalid deployment configuration'
    if ($null -ne $cfg.reti_validator -or $null -ne $cfg.reti_node) { Assert-That ((Get-UInt $cfg.reti_validator) -gt 0 -and (Get-UInt $cfg.reti_node) -in (1..8)) 'Invalid Reti node' }
    $healthTimeout=600
    if ($null -ne $cfg.health_timeout) {
        $healthTimeout=Get-UInt $cfg.health_timeout
        Assert-That ($healthTimeout -ge 1 -and $healthTimeout -le 86400) 'health_timeout must be 1 to 86400 seconds'
    }
    foreach ($p in @($cfg.binary_dir,$cfg.data_dir,$cfg.state_dir,$cfg.token_file)) {
        Assert-That ($p -match '^[A-Z]:[\\/]' -and [IO.Path]::GetFullPath($p).TrimEnd('\') -eq $p.TrimEnd('\')) 'Use normalized absolute local paths'
    }
    Assert-That (@($cfg.manifest_mirrors).Count -in (1..8)) 'Supply one to eight mirrors'
    foreach ($url in $cfg.manifest_mirrors) { Test-DownloadUrl $url }
    $arch=switch ($env:PROCESSOR_ARCHITECTURE) { 'AMD64' {'amd64'} 'ARM64' {'arm64'} default {throw 'Use native 64-bit PowerShell'} }
    $policy=Read-JsonFile (Join-Path $PSScriptRoot 'release-sources.json')
    Assert-That ($policy.schema -eq 1 -and $policy.platforms."windows-$arch-func") 'Missing local release whitelist for this installation'
    if ($null -ne $cfg.PSObject.Properties['mainnet_recovery'] -or ($cfg -is [Collections.IDictionary] -and $cfg.Contains('mainnet_recovery'))) {
        Assert-That ($cfg.mainnet_recovery -is [bool]) 'mainnet_recovery must be a boolean'
    }
    if ($cfg.mainnet_recovery) {
        $urls=$policy.mainnet_recovery.algod_urls
        Assert-That ($policy.mainnet_recovery.genesis_hash -ceq $cfg.genesis_hash -and $urls -is [array] -and $urls.Count -eq 2 -and $urls[0] -ne $urls[1]) 'Missing matching mainnet recovery endpoints in the local whitelist'
        foreach ($url in $urls) {
            Assert-That ($url -is [string] -and $url -cmatch '\Ahttps://[a-zA-Z0-9.-]+[a-zA-Z0-9]\z') 'Invalid recovery endpoint in the local whitelist'
        }
    }
    if ($terminal -or $Action -eq 'preview') {
        if ($Config) { Write-Result 0x1F4C4 "Config      $Config" }
        Write-Result 0x1F4C2 "Data        $($cfg.data_dir)"
        Write-Result 0x2699 "Executable  $(Join-Path $cfg.binary_dir algod.exe)"
    }
    if ($Action -eq 'scheduler-preflight') {
        Write-Step 0x1F9F0 'Checking scheduled tools for FUNC / Windows'
        Test-SchedulerTools $cfg -OfferInstall:$terminal
        Test-Layout
        if ($terminal) { Show-Layout }
        if ($Onboard -and $terminal) {
            Write-Step 0x1F511 'Upgrade authorization'
            [Console]::Error.WriteLine("1. Direct (native account or Reti validator owner)`n2. Delegated account (registry support pending)")
            if ((Read-MenuChoice 2) -eq 2) { throw 'Delegation registry support is pending; scheduler setup stopped' }
        }
        if (!$cfg.reti_validator) {
            $gate=Get-Decision
            if (!$gate.enrolled.Count) { Show-OptInWizard $gate }
            Assert-That ($gate.enrolled.Count -gt 0) "No matching participation account is opted in to app $($cfg.app_id)"
            foreach ($account in $gate.enrolled) { Write-Result 0x1F511 "Opted in to app $($cfg.app_id) at round $($gate.round): $account" }
        }
        if ($Onboard -and $terminal) {
            Write-Step 0x1F4E1 ("Algod telemetry for this node: "+(Get-NodelyTelemetry $cfg.data_dir))
            [Console]::Error.WriteLine("1. Keep current settings`n2. Enable anonymous Nodely telemetry`n3. Disable algod telemetry for this node")
            $choice=Read-MenuChoice 3
            if ($choice -ne 1) {
                Test-Layout
                $name=if ($choice -eq 2) { 'anon' } else { 'off' }
                Set-NodelyTelemetry $cfg.data_dir $name
                Write-Result 0x1F4E1 'Telemetry settings take effect at the selected daemon''s next restart.'
            }
        }
        Write-Result 0x2705 'Scheduler preflight passed (FUNC / Windows)'
        return
    }
    if ($Action -eq 'telemetry') {
        Test-Layout
        if ($terminal) { Show-Layout }
        $name='anon'
        if ($PSBoundParameters.ContainsKey('PublicName') -or $PublicName) {
            $name=$PublicName -replace '^@',''
            Assert-That ($name -and $name -notmatch '^@|[:\x00-\x1f\x7f]' -and [Text.Encoding]::UTF8.GetByteCount($name) -le 254) 'Invalid public telemetry name'
            $name='@'+$name
        }
        Set-NodelyTelemetry $cfg.data_dir $name
        Write-Result 0x1F4E1 'Nodely telemetry configured for the selected node. Effective on its next restart.'
        return
    }
    if ($Action -eq 'preview') {
        Test-Layout
        Assert-That (!(Test-Path -LiteralPath (Join-Path $cfg.state_dir transaction.json))) 'Interrupted transaction'
        Show-Layout
        $g=Get-Decision
        Show-Decision $g
        if (!$g.target) { Write-Result 0x23F8 'No currently authorized release. Leave the node running.' }
        elseif ((Get-Sha (Join-Path $cfg.binary_dir algod.exe)) -eq $g.target) { Write-Result 0x2705 'Approved daemon already installed.' }
        else {
            Write-Result 0x1F4E6 "Target SHA-256  $($g.target)"
            $window=if (Test-BookingWindow $g ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())) { 'open' } else { 'waiting' }
            Write-Result 0x1F552 "Booking     $window"
            Write-Result 0x1F4DD 'Planned actions: verify the release, recheck consent and booking, stop the selected FUNC service, replace approved binaries, restart and verify fresh rounds.'
        }
        return
    }
    if ($Action -eq 'configure') {
        Test-Layout
        if ($terminal) { Show-Layout } else { [Console]::Error.WriteLine(('Telemetry: '+(Get-NodelyTelemetry $cfg.data_dir))) }
        $gate=Get-Decision
        if ($terminal) { Show-Decision $gate }
        $cfg | ConvertTo-Json -Depth 6
        return
    }
    $state=$cfg.state_dir.TrimEnd('\')
    foreach ($p in @($cfg.data_dir,$cfg.binary_dir)) {
        $dir=$p.TrimEnd('\')+'\'
        Assert-That (!(($state+'\').StartsWith($dir,[StringComparison]::OrdinalIgnoreCase)) -and !($dir.StartsWith($state+'\',[StringComparison]::OrdinalIgnoreCase))) 'State must be separate from the node installation'
    }
    $null=[IO.Directory]::CreateDirectory($state)
    Test-PrivateDirectory $state
    $heartbeatAfterLayout=$false
    $reportBuild=$null
    $reportTarget=''
    $reportFailure='preparation'
    $lock=[IO.File]::Open((Join-Path $state 'lock'),'OpenOrCreate','ReadWrite','None')
    try {
        foreach ($f in Get-ChildItem -LiteralPath $cfg.binary_dir -Filter 'nodely-*.part*' -File -Force) {
            if ($f.Name -cmatch '\Anodely-[0-9a-f]{32}\.part(?:\.bak)?\z') { [IO.File]::Delete($f.FullName) }
        }
        $marker=Join-Path $state 'nodely-state-v1'
        if (!(Test-Path -LiteralPath $marker)) {
            foreach ($f in Get-ChildItem -Force -LiteralPath $state) { Assert-That ($f.Name -in 'cache','lock','updater-events.token') 'Select an empty dedicated state directory' }
            Write-AtomicJson $marker @{format=1}
        }
        Assert-That ((Read-JsonFile $marker).format -eq 1) 'Unrecognized state'
        if ($Action -eq 'apply' -and $cfg.genesis_hash -ceq $policy.mainnet_recovery.genesis_hash -and
            [IO.File]::Exists((Join-Path $state 'updater-events.token'))) {
            $reportBuild=Get-UpdaterBuild $PSScriptRoot
            if (!$reportBuild) { Write-Result 0x2139 'Updater telemetry pending: install a git archive or use a NodeUp checkout with Git available' }
            elseif ([IO.File]::Exists((Join-Path $cfg.data_dir 'logging.config'))) { Send-DueHeartbeat }
            else { $heartbeatAfterLayout=$true }
        }
        $work=Join-Path $state work; $journal=Join-Path $state transaction.json; $binary=Join-Path $cfg.binary_dir algod.exe
        if ($Action -eq 'rollback') { Write-Step 0x23EA 'Checking the recorded installation for rollback'; Start-OperatorRollback; return }
        if (Test-Path -LiteralPath $journal) {
            Assert-That ($Action -eq 'apply') 'Interrupted transaction; use apply for recovery'
            Write-Step 0x1F527 'Recovering the interrupted transaction'
            Resume-Transaction (Read-JsonFile $journal) $healthTimeout; return
        }
        $cache=Join-Path $state cache; $null=[IO.Directory]::CreateDirectory($cache)
        Remove-StaleCache $cache
        Test-Layout
        if ($heartbeatAfterLayout) { Send-DueHeartbeat }
        if ($terminal) { Show-Layout } else { [Console]::Error.WriteLine(("Telemetry: "+(Get-NodelyTelemetry $cfg.data_dir))) }
        $gate=Get-Decision
        if ($terminal) { Show-Decision $gate }
        if (!$gate.target) { Write-Result 0x23F8 'No currently authorized release'; return }
        $old=Get-Sha $binary
        if ($old -ceq $gate.target) { Write-Result 0x2705 'Approved daemon already installed'; return }
        if ($reportBuild) {
            $reportTarget=$gate.target
            try {
                $markerPath=Join-Path $state 'last-reported-intent'
                if (![IO.File]::Exists($markerPath) -or [IO.File]::ReadAllText($markerPath) -cne $gate.binding) {
                    if (Send-UpgradeEvent Intent) { [IO.File]::WriteAllText($markerPath,$gate.binding) }
                }
            } catch { } # Telemetry bookkeeping is optional.
        }
        Write-Step 0x1F4E6 "Verifying the approved release for windows-$arch-func"
        $digest=$gate.binding.Substring(64)
        $urls=@($cfg.manifest_mirrors | ForEach-Object {$_.TrimEnd('/')+'/'+$digest+'.json'})
        $manifest=Read-JsonFile (Get-VerifiedFile $cache $digest $urls 1MB)
        $item=$manifest.artifacts."windows-$arch-func"
        Assert-That ($manifest.schema -eq 1 -and $item.algod_sha256 -ceq $gate.target -and $item.channel -ceq 'stable' -and $item.version -match '^\d+\.\d+\.\d+$' -and [version]$item.version -gt [version]$gate.version) 'Platform, digest or version mismatch'
        $rules=Get-SourceRules $policy "windows-$arch-func" $item.version
        Confirm-OfficialRelease $state $rules $item
        $archive=Get-VerifiedFile $cache $item.sha256 $item.urls 512MB $rules.cdn
        if ($item.signature -or $cfg.require_signature) {
            Assert-That ($item.signature -and [IO.File]::Exists($cfg.release_keyring)) 'Signature and trusted keyring required'
            $sig=Get-VerifiedFile $cache $item.signature.sha256 $item.signature.urls 1MB $rules.cdn
            $status=& gpgv.exe --status-fd 1 --keyring $cfg.release_keyring $sig $archive
            Assert-That ($LASTEXITCODE -eq 0 -and ($status -match '^\[GNUPG:\] VALIDSIG ') -and !($status -match '^\[GNUPG:\] (EXPKEYSIG|EXPSIG|REVKEYSIG|KEYEXPIRED|SIGEXPIRED|BADSIG|ERRSIG) ')) 'Release signature invalid'
        }
        if ($Action -eq 'apply') {
            $now=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
            $next=@($gate.windows | Where-Object { !$_.end -or $_.end -gt $now } | ForEach-Object {$_.start} | Sort-Object)[0]
            if (!$next -or $next -gt $now+300) { Write-Result 0x1F552 'Release cached; outside booking window'; return }
        }
        if ($reportTarget) { $null=Send-UpgradeEvent Started }
        if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
        $stage=Join-Path $work files; $backup=Join-Path $work backup
        $null=[IO.Directory]::CreateDirectory($stage); $null=[IO.Directory]::CreateDirectory($backup)
        $size=(Get-Item -LiteralPath $archive).Length
        foreach ($p in $state,$cfg.binary_dir) {
            $drive=New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($p))
            Assert-That ($drive.AvailableFreeSpace -gt 6*$size+128MB) 'Insufficient free space'
        }
        Confirm-InstalledFuncBuild $gate $old "windows-$arch-func" (Join-Path $work current)
        Expand-NodeTools $archive $stage
        $candidate=Join-Path $stage algod.exe
        Assert-That ((Get-Sha $candidate) -ceq $gate.target) 'Archive daemon digest mismatch'
        # The archive has passed the stable release record and validator digest checks.
        $banner=@(& $candidate -v)
        $buildToken=if ($banner.Count -ge 2) { ($banner[1] -split ' ')[0] }
        Assert-That ($LASTEXITCODE -eq 0 -and $buildToken -cin ($item.version+'.stable'),($item.version+'.dev')) 'Unexpected staged daemon build'
        $channel=$buildToken.Split('.')[-1]
        $backupHashes=@{}
        $names=@(foreach ($f in Get-ChildItem -LiteralPath $stage -File) {
            $dest=Join-Path $cfg.binary_dir $f.Name
            if ([IO.File]::Exists($dest)) {
                Assert-That (!((Get-Item -LiteralPath $dest).Attributes -band [IO.FileAttributes]::ReparsePoint)) 'Unexpected binary reparse point'
                Copy-Durable $dest (Join-Path $backup $f.Name)
                $backupHashes[$f.Name]=Get-Sha (Join-Path $backup $f.Name)
                $f.Name
            }
        })
        if ($Action -eq 'check') { Remove-Item -LiteralPath $work -Recurse -Force; Write-Result 0x2705 "Verified $($item.version); ready to apply"; return }
        $now=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        if ($next -gt $now) { Start-Sleep -Seconds ($next-$now+3) }
        Test-Layout; $fresh=Get-Decision
        Assert-That ($fresh.binding -ceq $gate.binding -and $fresh.target -ceq $gate.target -and $fresh.version -ceq $gate.version -and $fresh.channel -ceq $gate.channel -and (Get-Sha $binary) -ceq $old) 'Authorization or installation changed during staging'
        Assert-That ($fresh.receipts -ceq $gate.receipts) 'Booking changed during staging'
        if (!(Test-BookingWindow $fresh ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()))) { Write-Result 0x1F552 'Outside authorized start window'; return }
        $tx=@{native=2;config=(Get-Sha $Config);phase='stopping';names=$names;backup_hashes=$backupHashes;old=$old;previous=$gate.version;previous_channel=$gate.channel;channel=$channel;target=$gate.target;version=$item.version;round=$fresh.localRound}
        Write-Result 0x1F527 "Starting scheduled upgrade at decision round $($fresh.round) (ledger timestamp $($fresh.time))"
        $reportFailure='apply'
        Write-AtomicJson $journal $tx
        try {
            $oldId=[int]([IO.File]::ReadAllText((Join-Path $cfg.data_dir 'algod.pid')).Trim())
            $oldProcess=Get-Process -Id $oldId
            Write-Step 0x23F9 "Stopping PID $oldId via the FUNC service"
            Set-NodeService stop
            Assert-That ($oldProcess.WaitForExit(60000)) 'Previous daemon is still running'
            $tx.phase='swapping'; Write-AtomicJson $journal $tx
            Write-Step 0x1F4E6 "Installing verified $($item.version) via FUNC"
            Install-FileSet $stage $names
            Assert-That ((Get-Sha $binary) -ceq $tx.target) 'Installed daemon mismatch'
            $tx.phase='starting'; Write-AtomicJson $journal $tx
        } catch { $failure=$_; Resume-Transaction (Read-JsonFile $journal) $healthTimeout; throw $failure }
        Write-Step 0x25B6 'Starting the selected node and checking for advancing rounds'
        Resume-Transaction $tx $healthTimeout
        if ($reportTarget) { $null=Send-UpgradeEvent Succeeded }
    } catch {
        if ($reportTarget) { $null=Send-UpgradeEvent Failed $reportFailure }
        throw
    } finally { $lock.Dispose() }
}
try {
    if ($Action -eq 'upgrade') { $Action='apply' }
    if ($Dry) {
        if ($Action -ne 'apply') { throw 'Use -Dry with apply or upgrade' }
        $Action='preview'
    }
    if ($Action -eq 'version') { (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'lib/VERSION') -Raw).Trim(); return }
    if ($Action -in 'preview','telemetry' -and $LogFile) { throw 'LogFile is unavailable for this action' }
    if ($PSBoundParameters.ContainsKey('PublicName') -and (!$PublicName -or $Action -ne 'telemetry')) { throw 'Supply a nonempty public name for telemetry setup' }
    $title=if ($Action -eq 'preview') { 'dry upgrade' } else { $Action }
    Write-Step 0x1F50E "NodeUp / $title"
    Write-Step 0x1F9F0 'Checking the Windows runtime'
    if ($env:OS -ne 'Windows_NT') { throw 'Use updater.sh on Unix' }
    $localClient=New-HttpClient $false; $downloadClient=New-HttpClient $true
    if ($Action -eq 'select-node' -or (!$Config -and $Action -in 'telemetry','preview')) {
        . (Join-Path $PSScriptRoot 'lib/discovery.ps1')
        $Config=Select-NodeConfig
        if ($Action -eq 'select-node') { $Config; return }
    }
    if ($LogFile) {
        if ([IO.File]::Exists($LogFile) -and (Get-Item -LiteralPath $LogFile).Length -gt 1MB) { Move-Item -Force -LiteralPath $LogFile -Destination "$LogFile.1" }
        $null=Start-Transcript -Append -Path $LogFile
        $transcriptStarted=$true
    }
    Invoke-Update
} catch {
    if ($terminal) { Write-Step 0x1F6D1 ("Stopped: "+$_.Exception.Message) }
    else { Write-Error -Message ("Stopped: "+$_.Exception.Message) -ErrorAction Continue }
    exit 1
}
finally {
    if ($localClient) { $localClient.Dispose() }; if ($downloadClient) { $downloadClient.Dispose() }
    if ($transcriptStarted) { Stop-Transcript -ErrorAction SilentlyContinue | Out-Null }
}
