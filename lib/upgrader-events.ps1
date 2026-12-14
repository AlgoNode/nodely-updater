# Resolve the installed updater, even when the scheduler runs in a different directory.
function Get-UpdaterBuild([string]$Root) {
    try {
        $build=[IO.File]::ReadAllText((Join-Path $Root 'lib/BUILD')).Trim()
        if ($build.StartsWith('$Format:') -and (Test-Path -LiteralPath (Join-Path $Root '.git'))) {
            $git=Get-Command git -CommandType Application -ErrorAction Stop | Select-Object -First 1
            $preference=$ErrorActionPreference
            try {
                $ErrorActionPreference='Continue'
                $build=& $git.Source -C $Root log -1 '--format=%H %(describe:tags,match=v[0-9]*)' HEAD 2>$null
                $code=$LASTEXITCODE
            } finally { $ErrorActionPreference=$preference }
            if ($code -ne 0) { return }
        }
        if ($build -cmatch '\A([0-9a-f]{40}|[0-9a-f]{64})(?: ([A-Za-z0-9][A-Za-z0-9.+_-]{0,95}))? *\z') {
            $tag=if ($Matches[2]) { $Matches[2] } else { 'untagged' }
            return @{tag=$tag;git_hash=$Matches[1]}
        }
    } catch { return }
}

function Write-PollStatus([string]$Outcome) {
    $record=@{time=$pollTime;phase=$pollPhase;outcome=$Outcome}
    $digest=$pollTarget
    if ($journal -and [IO.File]::Exists($journal)) {
        $entry=Read-JsonFile $journal
        if ($entry.phase -cin 'starting','rollback-starting') { $record.phase='restart' }
        elseif ($entry.phase -cin 'stopping','rollback-stopping','swapping','rollback-swapping','package') { $record.phase='apply' }
        if (!$digest) { $digest=$entry.target }
    }
    if ($digest -cmatch '\A[0-9a-f]{64}\z') { $record.target=$digest }
    if ($Outcome -eq 'failed') { $record.reason=$record.phase }
    # Pending contract upgrades read by this poll: kind, approval program hash and ready time.
    $pending=@(foreach ($row in $pollUpgrades) {
        if (!$row) { continue }
        $kind,$program,$ready=$row -split "`t"
        $item=[ordered]@{kind=$kind;program=$program}
        if ($ready -cne 'never') { $item.ready=[uint64]$ready }
        $item
    })
    if ($pending.Count) { $record.pending_upgrades=$pending }
    # The booking kind and release flags of the first decision. Windows never installs a binary-only build.
    if ($pollBooking) { $record.booking=$pollBooking; $record.flags=$pollFlags }
    $record.running_binary_only=$false
    Write-AtomicJson (Join-Path $state 'last-poll.json') $record
    return $record
}

function Get-UpdaterEnvironment {
    $fields=@{os='windows';arch=$arch;subsystem='native';install_type='func'}
    $versionPattern='\Av?[0-9]+(\.[0-9]+){2,3}([+-][A-Za-z0-9.-]+)*\z'
    # A stopped daemon can still report a poll failure: no algod_version then, and no error record.
    try {
        if (Test-DaemonStarted) {
            Test-Layout
            $running=(Get-NodeBuild).version
            if ($running.Length -le 64 -and $running -cmatch $versionPattern) { $fields.algod_version=$running }
        }
    } catch { }
    $uninstall='Microsoft\Windows\CurrentVersion\Uninstall\{5A7F3586-4D20-473C-8D0D-851B2B6E20DE}_is1'
    # FUNC is a 32-bit installer: its key is in the WOW6432Node view. A missing key is expected and records no error.
    foreach ($branch in 'HKLM:\SOFTWARE\WOW6432Node','HKLM:\SOFTWARE') {
        try {
            $entry=Get-ItemProperty -LiteralPath "$branch\$uninstall" -ErrorAction Ignore
            if (!$entry) { continue }
            $installed=$entry.DisplayVersion
            if ($entry.DisplayName -eq 'FUNC' -or $entry.DisplayName -like 'FUNC version *') {
                if ($installed.Length -le 64 -and $installed -cmatch $versionPattern) {
                    $fields.func_version=$installed
                    break
                }
            }
        } catch { }
    }
    return $fields
}

# The updater events token is public, like algod's telemetry credentials: it ships in these scripts and the
# telemetry proxy accepts it only on the updater intake.
$UpdaterEventsToken='9e37afec7795d86bb516d3aa8e815a27113a0c293d74c733ad35f4974f51fa55'
$TestnetGenesisHash='SGO1GKSzyE7IEPItTxCByw9x8FmnrCDexi9/cOUJOiI='
# The intake path for this installation's network: mainnet and testnet report, other networks never do.
function Get-UpdaterEventsNetwork {
    if ($cfg.genesis_hash -ceq $policy.mainnet_recovery.genesis_hash) { return 'mainnet-v1.0' }
    if ($cfg.genesis_hash -ceq $TestnetGenesisHash) { return 'testnet-v1.0' }
    return ''
}

# Effective Nodely telemetry on a mainnet or testnet node opts it into best-effort reporting.
function Send-UpgradeEvent([string]$Phase, [string]$Code) {
    try {
        $network=Get-UpdaterEventsNetwork
        if (!$network) { return $false }
        $token=$UpdaterEventsToken
        $nodeGuid=$null
        if ((Get-NodelyTelemetry $cfg.data_dir ([ref]$nodeGuid)) -notlike 'Nodely enabled (*') { return $false }
        if (!(Test-TelemetryGuid $nodeGuid)) { return $false }
        if ($token -cnotmatch '\A[a-f0-9]{64}\z') { return $false }
        if (!$reportBuild) { return $false }
        $payload=@{uuid=$nodeGuid;phase=$Phase;tag=$reportBuild.tag;git_hash=$reportBuild.git_hash}
        if ($Phase -eq 'Failed' -and !$reportTarget) {
            if ($Code -cnotin 'layout','authorization','recovery','preparation','restart','apply') { return $false }
        } elseif ($Phase -notin 'Heartbeat','Installed') {
            if ($reportTarget -cnotmatch '\A[a-f0-9]{64}\z') { return $false }
            $payload.target=$reportTarget
        }
        if ($Code) { $payload.code=$Code }
        $payload+=Get-UpdaterEnvironment
        $request=[Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Post,"https://tel.4160.nodely.io/v1/$network/upgrader")
        try {
            $request.Headers.Authorization=[Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer',$token)
            $request.Content=[Net.Http.StringContent]::new(($payload | ConvertTo-Json -Compress),[Text.Encoding]::UTF8,'application/json')
            $timeout=[Threading.CancellationTokenSource]::new(2000)
            try {
                # The local client has proxies and redirects disabled. The auth header belongs only to this request.
                $reply=$localClient.SendAsync($request,[Net.Http.HttpCompletionOption]::ResponseHeadersRead,$timeout.Token).GetAwaiter().GetResult()
                try { return [int]$reply.StatusCode -eq 202 } finally { $reply.Dispose() }
            } finally { $timeout.Dispose() }
        } finally { $request.Dispose() }
    } catch { return $false }
}

# A later poll's recovery that finishes an upgrade reports Succeeded for the journal's target.
# Restoring the old build or a rollback leaves another daemon installed and reports nothing.
function Send-RecoveredUpgrade($Tx, [string]$Binary) {
    try {
        $target=[string]$Tx.target
        if ($target -cnotmatch '\A[a-f0-9]{64}\z' -or (Get-Sha $Binary) -cne $target) { return $false }
        $reportTarget=$target
        return Send-UpgradeEvent Succeeded
    } catch { return $false }
}

# Only the locked apply path calls this. Keep a failed heartbeat due for the next poll.
function Send-DueHeartbeat {
    try {
        $path=Join-Path $state 'last-reported-heartbeat'
        $now=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        if ([IO.File]::Exists($path)) {
            $entry=Get-Item -LiteralPath $path
            if ($entry.Length -le 16 -and !($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $saved=[IO.File]::ReadAllText($path).TrimEnd([char[]]"`r`n")
                if ($saved -cmatch '\A[1-9][0-9]{0,11}\z') {
                    $age=$now-[long]$saved
                    if ($age -ge 0 -and $age -lt 86400) { return }
                }
            }
        }
        if (Send-UpgradeEvent Heartbeat) { Write-AtomicJson $path ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) }
    } catch { } # Optional delivery must never block an update or recovery.
}

# Send one UpgradePending event per newly seen pending contract upgrade decision. The marker
# keeps only the decisions still pending, so each is reported once. Only the locked apply path
# calls this; delivery is optional and never stops a poll.
function Send-UpgradePendingEvents($Rows) {
    try {
        if ($Action -ne 'apply' -or !$reportBuild -or !(Get-UpdaterEventsNetwork)) { return }
        if ((Get-NodelyTelemetry $cfg.data_dir) -notlike 'Nodely enabled (*') { return }
        $path=Join-Path $state 'last-reported-upgrades'
        $known=@()
        if ([IO.File]::Exists($path)) {
            $entry=Get-Item -LiteralPath $path
            if ($entry.Length -le 4096 -and !($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $known=@((Read-JsonFile $path).reported | Where-Object { $_ -is [string] })
            }
        }
        $reported=@()
        foreach ($row in $Rows) {
            if (!$row) { continue }
            $kind,$program,$ready=$row -split "`t"
            $line="$kind $program $ready"
            if ($known -ccontains $line) { $reported+=$line; continue }
            $reportTarget=$program
            if (Send-UpgradeEvent UpgradePending $kind) { $reported+=$line }
        }
        Write-AtomicJson $path @{reported=$reported}
    } catch { } # Telemetry bookkeeping is optional.
}
