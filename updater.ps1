#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory,Position=0)][ValidateSet('help','configure','check','apply','upgrade','rollback','version','telemetry','preview','select-node','booking-request','set-level','decline-release','releases','scheduler-preflight','scheduler-installed','enroll','revoke-delegation','refund-delegation')][string]$Action,
    [Parameter(Position=1)][string]$Config,
    [string]$DataDir,[string]$StateDir,[uint64]$AppId,[string]$Creator,[string]$GenesisHash,
    [string]$TargetDigest,[uint64]$ExpiryRound,[uint64]$Window,[switch]$Priority,[string]$OutputFile,
    [string]$Request,[switch]$Onboard,[switch]$Dry,[string]$Delegate,[switch]$AssumeYes,[string]$MnemonicOut,[string]$PublicName,[switch]$Off,[ValidateRange(1,86400)][int]$HealthTimeout=600,[string[]]$Mirror,[string]$Keyring,[string]$AlgodUrl,[string]$LogFile,[switch]$MainnetRecovery,[uint64]$RetiValidator,[uint64]$RetiNode,
    [switch]$Early,[string]$Manifest,[switch]$BinaryOnly,[string]$Level,[switch]$All,[switch]$Json
)
$ErrorActionPreference='Stop'
if ($Action -eq 'help') {
    @'
Usage: updater.ps1 configure -DataDir DIR -StateDir DIR -AppId ID -Creator ADDRESS -GenesisHash B64 -Mirror URL
          [-AlgodUrl URL] [-Keyring FILE] [-HealthTimeout SECONDS] [-MainnetRecovery] [-RetiValidator ID -RetiNode 1..8]
       updater.ps1 help|version|select-node
       updater.ps1 check|apply|upgrade|rollback node.json [-LogFile FILE]
       updater.ps1 preview [node.json]
       updater.ps1 apply|upgrade [node.json] -Dry
       updater.ps1 telemetry [node.json] [-PublicName NAME | -Off]
       updater.ps1 scheduler-preflight node.json [-Onboard]
       updater.ps1 enroll node.json -Delegate ed25519|falcon|ADDRESS -ExpiryRound ROUND [-AssumeYes] [-MnemonicOut FILE]
       updater.ps1 revoke-delegation|refund-delegation node.json -Request FILE
       updater.ps1 releases [node.json] [-All] [-Json]
       updater.ps1 booking-request [node.json] -TargetDigest SHA256 -ExpiryRound ROUND [-Window UNIX_HOUR | -Priority]
          [-Early [-Manifest SHA256] | -BinaryOnly] -OutputFile FILE
       updater.ps1 set-level [node.json] -Level manual|critical|no-consensus|all -OutputFile FILE
       updater.ps1 decline-release [node.json] -TargetDigest SHA256 -OutputFile FILE
'@
    return
}
$transcriptStarted=$false
$privileged=$env:OS -eq 'Windows_NT' -and ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($privileged) {
    $trustRoot=$PSScriptRoot
    # Authenticate the ACL checker before executing code from the selected installation.
    $trustText=[IO.File]::ReadAllText((Join-Path $trustRoot 'lib/windows-trust.ps1')).Replace("`r`n","`n")
    $sha=[Security.Cryptography.SHA256]::Create()
    try { $digest=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($trustText))).Replace('-','').ToLowerInvariant() } finally { $sha.Dispose() }
    if ($digest -cne '9175e0f02ec44a4204ae5235e42742111df5dedd9d4db2aecb0be11f3c64e543') { throw 'Unexpected privileged path checker' }
    . ([ScriptBlock]::Create($trustText))
    Assert-TrustedUpdater $PSCommandPath
    Assert-TrustedPath (Join-Path $trustRoot 'lib/algorand-keys.gpg')
}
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
# -NoTelemetry leaves the telemetry line out: the telemetry action prints the status after its change.
function Show-Layout([switch]$NoTelemetry) {
    $idValue=[IO.File]::ReadAllText((Join-Path $cfg.data_dir 'algod.pid')).Trim()
    Write-Result 0x2705 "PID $idValue owns the API listener at $script:endpoint"
    Write-Result 0x1F527 'Adapter     FUNC / Controller  Windows service (Algorand Node)'
    if (!$NoTelemetry) { Write-Result 0x1F4E1 "Telemetry   $(Get-NodelyTelemetry $cfg.data_dir)" }
}
function Show-Decision($Gate) {
    Write-Result 0x1F511 "$($Gate.keyCount) local participation key(s), $($Gate.matchingAccounts.Count) matching registered account(s)"
    foreach ($account in $Gate.matchingAccounts) { Write-Result 0x2022 $account }
    Write-Result 0x26D3 "App $($cfg.app_id) / round $($Gate.round) / installed $($Gate.version) ($($Gate.channel))"
    if ($Gate.target) {
        foreach ($receipt in ($Gate.receipts.TrimEnd() -split "`n")) { Write-Result 0x2705 "Consent     $(($receipt -split ' ')[0])" }
    }
    Show-Upgrades $Gate
}
# One line per pending contract upgrade decision read by the last decision, then the release tier lines.
function Show-Upgrades($Gate) {
    foreach ($line in @(Format-UpgradeLines $Gate.upgrades)) { Write-Result 0x23F3 $line }
    foreach ($line in @(Format-TierLines $Gate)) { Write-Result 0x1F3AB $line }
}
function Open-UpdateLock([string]$State) {
    foreach ($p in @($cfg.data_dir,$cfg.binary_dir)) {
        $dir=$p.TrimEnd('\')+'\'
        Assert-That (!(($state+'\').StartsWith($dir,[StringComparison]::OrdinalIgnoreCase)) -and !($dir.StartsWith($state+'\',[StringComparison]::OrdinalIgnoreCase))) 'State must be separate from the node installation'
    }
    $null=[IO.Directory]::CreateDirectory($state)
    Test-PrivateDirectory $state
    return [IO.File]::Open((Join-Path $State 'lock'),'OpenOrCreate','ReadWrite','None')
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
            data_dir=$dataPath;health_timeout=$HealthTimeout;state_dir=[IO.Path]::GetFullPath($StateDir)
            app_id=$AppId;creator=$Creator;genesis_hash=$GenesisHash;manifest_mirrors=$Mirror
            algod_url=$(if ($AlgodUrl) {$AlgodUrl} else {$defaultUrl});follow_algod_port=(!$AlgodUrl)
            token_file=(Join-Path $dataPath 'algod.admin.token')
        }
        if ($RetiValidator -or $RetiNode) { $cfg.reti_validator=$RetiValidator; $cfg.reti_node=$RetiNode }
        if ($MainnetRecovery) { $cfg.mainnet_recovery=$true }
        if ($Keyring) { $cfg.release_keyring=[IO.Path]::GetFullPath($Keyring); $cfg.require_signature=$true }
    } else { $cfg=Read-JsonFile $Config; Test-DockerDataDirectory $cfg.data_dir }
    if ($privileged -and $cfg.release_keyring -and [IO.File]::Exists($cfg.release_keyring)) { Assert-TrustedPath $cfg.release_keyring }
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
    if ($Action -in 'revoke-delegation','refund-delegation') {
        Assert-That ([IO.File]::Exists($Request)) 'Supply -Request with the saved public request file'
        Test-Layout
        . (Join-Path $PSScriptRoot 'lib/delegation.ps1')
        Invoke-DelegationManagement $Request
        return
    }
    if ($Action -eq 'booking-request') {
        Test-Layout
        . (Join-Path $PSScriptRoot 'lib/delegation.ps1')
        New-UnsignedBooking (Get-Decision) $TargetDigest $ExpiryRound $Window $OutputFile -Priority:$Priority -Early:$Early -Manifest $Manifest -BinaryOnly:$BinaryOnly
        return
    }
    if ($Action -in 'set-level','decline-release') {
        Test-Layout
        . (Join-Path $PSScriptRoot 'lib/delegation.ps1')
        New-UnsignedLevel (Get-Decision) $Level $TargetDigest $OutputFile
        return
    }
    if ($Action -eq 'releases') {
        Test-Layout
        # The local algod only: never the recovery endpoints.
        $cfg | Add-Member -Force -NotePropertyName mainnet_recovery -NotePropertyValue $false
        $g=Get-Decision
        $rows=Get-ReleaseRows $g "windows-$arch-func" $Config -All:$All
        if ($Json) { ConvertTo-Json -Depth 3 -InputObject $rows; return }
        Write-Output "Releases for windows-$arch-func at round $($g.round) (installed $($g.version))"
        if (!$rows.Count) { Write-Output 'No release proposals for this platform'; return }
        foreach ($r in $rows) {
            Write-Output "$($r.version)  $($r.digest)  flags $(Format-ReleaseFlags $r.flags)  $($r.state)  declined $($r.declined)  automatic $($r.automatic)  binary-only verifiable $($r.binary_only_verifiable)"
            Write-Output "  $($r.booking_request)"
        }
        return
    }
    if ($Action -eq 'scheduler-installed') {
        $state=$cfg.state_dir
        if (Get-UpdaterEventsNetwork) {
            Test-PrivateDirectory $state
            Test-Layout
            $reportBuild=Get-UpdaterBuild $PSScriptRoot
            $null=Send-UpgradeEvent Installed
        }
        return
    }
    if ($Action -eq 'scheduler-preflight') {
        Write-Step 0x1F9F0 'Checking scheduled tools for FUNC / Windows'
        Test-SchedulerTools $cfg -OfferInstall:$terminal
        Test-Layout
        if ($terminal) { Show-Layout }
        $gate=Get-Decision
        if (!$gate.enrolled.Count -and $Onboard -and $terminal) {
            . (Join-Path $PSScriptRoot 'lib/delegation.ps1')
            $lock=Open-UpdateLock $cfg.state_dir
            try {
                Assert-That (![IO.File]::Exists((Join-Path $cfg.state_dir transaction.json))) 'Apply must recover the interrupted transaction before enrollment'
                Start-DelegationEnrollment $gate $Config
            } finally { $lock.Dispose() }
            $gate=Get-Decision
        }
        Assert-That ($gate.enrolled.Count -gt 0) "No live delegation covers the selected node for gate $($cfg.app_id)"
        Write-Result 0x1F511 "Verified delegated authority for gate $($cfg.app_id) at round $($gate.round)"
        if ($Onboard -and $terminal) {
            $name=Read-OnboardingMenu (Get-NodelyTelemetry $cfg.data_dir) $cfg.data_dir
            if ($name -ne 'keep') {
                Test-Layout
                Set-NodelyTelemetry $cfg.data_dir $name
                Write-Result 0x1F4E1 'Telemetry settings take effect at the selected daemon''s next restart.'
            }
        }
        if ((Get-NodelyTelemetry $cfg.data_dir) -notlike 'Nodely enabled (*' -or !(Get-UpdaterEventsNetwork)) {
            [Console]::Error.WriteLine('Warning: Remote upgrade monitoring needs Nodely telemetry on a mainnet or testnet node. Check the local updater log for progress.')
        }
        Write-Result 0x2705 'Scheduler preflight passed (FUNC / Windows)'
        return
    }
    if ($Action -eq 'enroll') {
        Assert-That ($Config -and [IO.File]::Exists($Config)) 'Supply -Config with the node profile'
        Assert-That ($Delegate) 'Supply -Delegate ed25519|falcon|<address>'
        Assert-That ($ExpiryRound -gt 0) 'Supply -ExpiryRound'
        $enrollMode=''; $enrollAddress=''
        if ($Delegate -in 'ed25519','falcon') { $enrollMode=$Delegate }
        elseif ($Delegate -cmatch '\A[A-Z2-7]{58}\z') { $enrollAddress=$Delegate }
        else { throw 'Supply -Delegate ed25519|falcon|<address>' }
        $enrollExpiry=$ExpiryRound
        $enrollAssumeYes=[bool]$AssumeYes
        $enrollMnemonicOut=$MnemonicOut
        if ($enrollMnemonicOut) { Assert-That ([IO.Path]::IsPathRooted($enrollMnemonicOut)) 'MnemonicOut must be an absolute path' }
        Test-Layout
        if ($terminal) { Show-Layout }
        $gate=Get-Decision
        . (Join-Path $PSScriptRoot 'lib/delegation.ps1')
        $lock=Open-UpdateLock $cfg.state_dir
        try {
            Assert-That (![IO.File]::Exists((Join-Path $cfg.state_dir transaction.json))) 'Apply must recover the interrupted transaction before enrollment'
            Start-DelegationEnrollment $gate $Config
        } finally { $lock.Dispose() }
        $gate=Get-Decision
        Assert-That ($gate.enrolled.Count -gt 0) "No live delegation covers the selected node for gate $($cfg.app_id)"
        Write-Result 0x1F511 "Verified delegated authority for gate $($cfg.app_id) at round $($gate.round)"
        return
    }
    if ($Action -eq 'telemetry') {
        Test-Layout
        if ($terminal) { Show-Layout -NoTelemetry }
        $name=if ($Off) { 'off' } else { 'anon' }
        if ($PSBoundParameters.ContainsKey('PublicName') -or $PublicName) {
            $name=$PublicName -replace '^@',''
            Assert-That ($name -and $name -notmatch '^@|[:\x00-\x1f\x7f]' -and [Text.Encoding]::UTF8.GetByteCount($name) -le 254) 'Invalid public telemetry name'
            $name='@'+$name
        }
        Set-NodelyTelemetry $cfg.data_dir $name
        if ($Off) { Write-Result 0x1F4E1 'Telemetry disabled for the selected node. Effective on its next restart.'; return }
        Write-Result 0x1F4E1 "Telemetry   $(Get-NodelyTelemetry $cfg.data_dir). Effective at the selected node's next restart."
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
        elseif ($g.flags -band 4) { Write-Result 0x23F8 $BinaryOnlyRefusal }
        elseif (Test-DeclinedBooking $cfg.state_dir $g.target (Get-BookingDigest $g)) { Write-Result 0x23F8 'Operator rolled back this booking; waiting for fresh authorization' }
        else {
            # Preview never downloads a manifest. Check its version only from a verified cache entry.
            $digest=$g.binding.Substring(64)
            $cached=Join-Path (Join-Path $cfg.state_dir 'cache') $digest
            $nextVersion=''
            if ([IO.File]::Exists($cached)) {
                $file=Get-Item -LiteralPath $cached -Force
                if (!($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -and $file.Length -le 1MB -and (Get-Sha $cached) -ceq $digest) {
                    $item=(Read-JsonFile $cached).artifacts."windows-$arch-func"
                    Assert-That ($item.algod_sha256 -ceq $g.target -and $item.version -cmatch '\A[0-9]+\.[0-9]+\.[0-9]+\z') 'Cached manifest does not describe the approved target'
                    $nextVersion=$item.version
                }
            }
            Test-ReleaseProposal $g $nextVersion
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
    $heartbeatAfterLayout=$false
    $reportBuild=$null
    $reportTarget=''
    $pollTime=$null; $pollTarget=''; $pollUpgrades=@(); $pollBooking=''; $pollFlags=0; $pollPhase='layout'; $outcome='succeeded'
    $lock=Open-UpdateLock $state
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
        if ($Action -eq 'apply') {
            $pollTime=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
            try { $null=Write-PollStatus running } catch { }
        }
        if ($Action -eq 'apply' -and (Get-UpdaterEventsNetwork)) {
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
            $pollPhase='recovery'
            $recovered=Read-JsonFile $journal
            Resume-Transaction $recovered $healthTimeout
            $null=Send-RecoveredUpgrade $recovered $binary
            return
        }
        $cache=Join-Path $state cache; $null=[IO.Directory]::CreateDirectory($cache)
        Remove-StaleCache $cache
        Test-Layout
        if ($heartbeatAfterLayout) { Send-DueHeartbeat }
        if ($terminal) { Show-Layout } else { [Console]::Error.WriteLine(("Telemetry: "+(Get-NodelyTelemetry $cfg.data_dir))) }
        $pollPhase='authorization'
        $installation=Get-InstallationIdentity
        $gate=Get-Decision
        $pollTarget=$gate.target
        $pollUpgrades=@($gate.upgrades)
        if ($gate.target) { $pollBooking=@('normal','early','binary-only','automatic')[$gate.kind]; $pollFlags=$gate.flags }
        if ($terminal) { Show-Decision $gate } else { Show-Upgrades $gate }
        Send-UpgradePendingEvents $gate.upgrades
        if (!$gate.target) { Write-Result 0x23F8 'No currently authorized release'; return }
        $old=Get-Sha $binary
        if ($old -ceq $gate.target) { Write-Result 0x2705 'Approved daemon already installed'; return }
        # Windows never installs a binary-only release: it waits for the public build.
        if ($gate.flags -band 4) { Write-Result 0x23F8 $BinaryOnlyRefusal; return }
        $pollPhase='preparation'
        $bookingDigest=Get-BookingDigest $gate
        if (Test-DeclinedBooking $state $gate.target $bookingDigest) {
            Write-Result 0x23F8 'Operator rolled back this booking; waiting for fresh authorization'; return
        }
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
        Test-ReleaseProposal $gate $item.version
        $rules=Get-SourceRules $policy "windows-$arch-func" $item.version
        # An early release needs the GitHub release record, and on a signed platform the pinned Algorand keys.
        $checks=Get-ReleaseChecks $policy "windows-$arch-func" $item $gate.kind
        if ($checks.pinned) { Assert-PinnedReady $item $checks.pinned }
        Confirm-OfficialRelease $state $rules $item -GitHubOnly:$checks.github
        $archive=Get-VerifiedFile $cache $item.sha256 $item.urls 512MB $rules.cdn
        if ($checks.pinned) { Confirm-PinnedSignature $item $archive $cache $rules $checks.pinned }
        else { Confirm-ArchiveSignature $item $archive $cache $rules $cfg }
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
        if ($next -gt $now) { Start-Sleep -Seconds ($next-$now) }
        Test-Layout
        $fresh=Wait-StagedBooking $gate
        Test-Layout
        Assert-That ((Get-Sha $binary) -ceq $old -and $installation -ceq (Get-InstallationIdentity)) 'Authorization or installation changed during staging'
        if (!(Test-BookingWindow $fresh ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()))) { Write-Result 0x1F552 'Outside authorized start window'; return }
        $tx=@{native=2;boot=(Get-BootIdentity);installation=$installation;config=(Get-Sha $Config);profile_identity=(Get-ProfileIdentity $Config);booking=$bookingDigest;phase='stopping';names=$names;backup_hashes=$backupHashes;old=$old;previous=$gate.version;previous_channel=$gate.channel;channel=$channel;target=$gate.target;version=$item.version;round=$fresh.localRound}
        Write-Result 0x1F527 "Starting scheduled upgrade at decision round $($fresh.round) (ledger timestamp $($fresh.time))"
        $pollPhase='apply'
        Write-AtomicJson $journal $tx
        try {
            $oldId=[int]([IO.File]::ReadAllText((Join-Path $cfg.data_dir 'algod.pid')).Trim())
            $oldProcess=Get-Process -Id $oldId
            if (!(Test-BookingWindow $fresh ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()))) {
                Remove-Item -LiteralPath $journal
                Write-Result 0x1F552 'Outside authorized start window'; return
            }
            Write-Step 0x23F9 "Stopping PID $oldId via the FUNC service"
            Set-NodeService stop
            Assert-That ($oldProcess.WaitForExit(60000)) 'Previous daemon is still running'
            Assert-That ($installation -ceq (Get-InstallationIdentity)) 'Installation changed after stop'
            Assert-StoppedBinaryDirectory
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
        $outcome='failed'
        throw
    } finally {
        if ($pollTime) {
            try {
                $record=Write-PollStatus $outcome
                if ($outcome -eq 'failed' -and $reportBuild) {
                    $reportTarget=$record.target
                    $null=Send-UpgradeEvent Failed $record.reason
                }
            } catch { }
        }
        $lock.Dispose()
    }
}
try {
    if (($Priority -or $Early -or $Manifest -or $BinaryOnly) -and $Action -ne 'booking-request') { throw 'Use -Priority, -Early, -Manifest and -BinaryOnly with booking-request' }
    if ($Level -and $Action -ne 'set-level') { throw 'Use -Level with set-level' }
    # As in Bash: set-level takes only -Level and -OutputFile, decline-release only -TargetDigest and -OutputFile.
    if ($Action -in 'set-level','decline-release' -and ($PSBoundParameters.ContainsKey('ExpiryRound') -or $PSBoundParameters.ContainsKey('Window'))) { throw 'Use -ExpiryRound and -Window with booking-request' }
    if ($PSBoundParameters.ContainsKey('Window') -and $Action -ne 'booking-request') { throw 'Use -Window with booking-request' }
    if ($Action -eq 'set-level' -and $PSBoundParameters.ContainsKey('TargetDigest')) { throw 'Set-level takes only -Level and -OutputFile' }
    if (($All -or $Json) -and $Action -ne 'releases') { throw 'Use -All and -Json with releases' }
    if ($Action -eq 'upgrade') { $Action='apply' }
    if ($Dry) {
        if ($Action -ne 'apply') { throw 'Use -Dry with apply or upgrade' }
        $Action='preview'
    }
    if ($Action -eq 'version') { (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'lib/VERSION') -Raw).Trim(); return }
    if ($Action -in 'preview','telemetry' -and $LogFile) { throw 'LogFile is unavailable for this action' }
    if ($Off -and ($Action -ne 'telemetry' -or $PSBoundParameters.ContainsKey('PublicName'))) { throw 'Use -Off only with telemetry and without -PublicName' }
    if ($Action -ne 'configure' -and $PSBoundParameters.ContainsKey('HealthTimeout')) { throw 'Use -HealthTimeout with configure' }
    if ($PSBoundParameters.ContainsKey('PublicName') -and (!$PublicName -or $Action -ne 'telemetry')) { throw 'Supply a nonempty public name for telemetry setup' }
    $title=if ($Action -eq 'preview') { 'dry upgrade' } else { $Action }
    Write-Step 0x1F50E "NodeUp / $title"
    Write-Step 0x1F9F0 'Checking the Windows runtime'
    if ($env:OS -ne 'Windows_NT') { throw 'Use updater.sh on Unix' }
    $localClient=New-HttpClient $false; $downloadClient=New-HttpClient $true
    if ($Action -eq 'select-node' -or (!$Config -and $Action -in 'telemetry','preview','booking-request','set-level','decline-release','releases')) {
        . (Join-Path $PSScriptRoot 'lib/discovery.ps1')
        $Config=Select-NodeConfig
        if ($Action -eq 'select-node') { $Config; return }
    }
    if ($privileged -and $Config) { Assert-TrustedPath $Config }
    if ($LogFile) {
        if ($privileged) {
            Assert-TrustedPath ([IO.Path]::GetDirectoryName($LogFile))
            foreach ($path in $LogFile,"$LogFile.1") {
                if (Test-Path -LiteralPath $path) { Assert-TrustedPath $path }
            }
        }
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
