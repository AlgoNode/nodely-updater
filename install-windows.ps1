# NodeUp one-line installer for native Windows FUNC.
#
#   Run from a verified dispatcher. See contract/installer/README.md.
#
# Run from an elevated, native 64-bit Windows PowerShell 5.1 or newer session.
# It refuses before downloading unless a running, synchronized FUNC node holds
# an active participation key registered for its account. One prompt offers the
# automated setup or a custom one; the other pauses are the owner funding the
# delegation escrow from Pera Wallet and, when this run turns Nodely telemetry on,
# a question whether to restart the node now (default no; never with -Yes).
#requires -Version 5.1
[CmdletBinding()]
param(
    [string]$AppId,[string]$Creator,[string]$Mirror,[string]$Token,[string]$PublicName,
    [ValidateSet('on','off')][string]$Telemetry='on',
    [string]$Delegate='ed25519',[string]$Expiry='31536000r',[string]$Version,[string]$ArchiveSha256,
    [string]$ReleaseBase,
    [switch]$Yes,[switch]$Custom,[switch]$Plan,[switch]$Uninstall
)
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$fingerprint='B13C12D9898E128C1136B022931AB1B112491E63'
$powershell=if ($env:SystemRoot) { Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe' } else { 'powershell.exe' }
$programFiles=if ($env:ProgramFiles) { $env:ProgramFiles } else { [IO.Path]::GetTempPath() }
$programData=if ($env:ProgramData) { $env:ProgramData } else { [IO.Path]::GetTempPath() }
$scripts=Join-Path $programFiles 'Nodely Updater'
$cfgDir=Join-Path $programData 'Nodely Updater'
$stateDir=Join-Path $cfgDir 'state'
$config=Join-Path $cfgDir 'node.json'
$logFile=Join-Path $cfgDir 'updater.log'
$systemAcl='*S-1-5-18:(OI)(CI)F'
$adminAcl='*S-1-5-32-544:(OI)(CI)F'
# Bounds on the node checks: each local algod read, and the WMI process query.
$script:algodTimeout=12
$script:wmiTimeout=30

function Write-Line([string]$Icon,[string]$Message) {
    $encoding=[Console]::OutputEncoding
    try {
        if ($encoding.CodePage -ne 65001) { [Console]::OutputEncoding=New-Object Text.UTF8Encoding($false) }
        [Console]::Error.WriteLine(('{0}  {1}' -f $Icon,$Message))
    } finally { if ($encoding.CodePage -ne 65001) { [Console]::OutputEncoding=$encoding } }
}
function Step([string]$Message) { Write-Line '' ''; Write-Line ([char]::ConvertFromUtf32(0x1F527)) $Message }
function Stop-With([string]$Message) { Write-Line ([char]::ConvertFromUtf32(0x1F6D1)) "Stopped: $Message"; exit 1 }
# The telemetry this node ends up with: -Telemetry off never turns off algod's own telemetry, so a node whose
# logging.config already has Enable true keeps it on.
function Get-TelemetryState([string]$Choice,[string]$DataDir) {
    if ($Choice -eq 'on') { return 'on' }
    $enable=(Read-AlgodLogging $DataDir).Enable
    if ($enable -is [bool] -and $enable) { return 'on (already enabled on this node)' }
    return 'off'
}
# algod's logging.config in the node's data directory, or $null when it is missing or unreadable.
function Read-AlgodLogging([string]$DataDir) {
    if (!$DataDir) { return $null }
    $file=Join-Path $DataDir 'logging.config'
    try { if ([IO.File]::Exists($file)) { return (ConvertFrom-Json ([IO.File]::ReadAllText($file))) } } catch { }
    return $null
}
# Whether logging.config sends algod's telemetry to Nodely.
function Test-NodelyTelemetryOn([string]$DataDir) {
    $settings=Read-AlgodLogging $DataDir
    return ($settings.Enable -is [bool] -and $settings.Enable -and ([string]$settings.URI).TrimEnd('/') -ceq 'https://tel.4160.nodely.io')
}
# Whether a person can answer at this console. Over ssh without a terminal, or with input piped in, standard input is
# redirected and may never close: a question there would wait forever, so the installer never reads it.
function Test-ConsoleInput { return ![Console]::IsInputRedirected }
# One setup question; stops instead of waiting on input nobody can type.
function Read-Answer([string]$Prompt) {
    if (!(Test-ConsoleInput)) {
        Stop-With "no interactive console to answer: $Prompt Run it in an elevated PowerShell window, or add -Yes and choose with -Telemetry, -Delegate and -Expiry"
    }
    return Read-Host $Prompt
}
function Show-Plan {
    Write-Line ([char]::ConvertFromUtf32(0x1F4CB)) 'NodeUp - Windows FUNC setup'
    $steps=@(
        'Check the PowerShell, tar and hash tools',
        'Locate the running validator and prove it is synced with an active participation key',
        'Download NodeUp from GitHub and verify the signed release archive',
        'Replace any previous installation and write the node profile',
        $(if ($Telemetry -eq 'on') { 'Enable Nodely telemetry for remote upgrade monitoring' }
          else { "Do not enable Nodely telemetry (-Telemetry off); telemetry already on in algod's configuration stays on" }),
        'Create the upgrade delegate wallet and show its private recovery words and QR',
        'Print the payment QR and wait while your validator owner wallet funds the grant',
        'Register the five-minute scheduled task as SYSTEM and confirm the scheduler',
        'Remove the download and the scratch directory'
    )
    for ($i=0;$i -lt $steps.Count;$i++) { [Console]::Error.WriteLine(('{0,3}  {1}' -f ($i+1),$steps[$i])) }
}

if ($Delegate -notin 'ed25519','falcon' -and $Delegate -cnotmatch '\A[A-Z2-7]{58}\z') {
    Stop-With 'Delegate must be ed25519, falcon or an Algorand address'
}
if ($Expiry -cnotin '7776000r','31536000r','63072000r' -and $Expiry -cnotmatch '\A[1-9][0-9]{0,14}\z') {
    Stop-With 'Expiry must be a round or 7776000r, 31536000r or 63072000r'
}
if ($env:OS -ne 'Windows_NT') { Stop-With 'this installer is for Windows' }
$principal=[Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Stop-With 'run from an elevated PowerShell session'
}
if ($PSVersionTable.PSVersion.Major -lt 5 -or ($PSVersionTable.PSVersion.Major -eq 5 -and $PSVersionTable.PSVersion.Minor -lt 1)) {
    Stop-With 'Windows PowerShell 5.1 or newer is required'
}

if (!$Plan -and ($Version -cnotmatch '\A[0-9]+\.[0-9]+\.[0-9]+\z' -or $ArchiveSha256 -cnotmatch '\A[0-9a-f]{64}\z')) {
    Stop-With 'installation requires -Version and -ArchiveSha256 from an approved dispatcher'
}
if (!$ReleaseBase) { $ReleaseBase="https://github.com/AlgoNode/nodely-updater/releases/download/v$Version" }
if ($Uninstall) {
    Write-Line '' 'Remove the managed task and archive scripts, profile and state in place.'
    Write-Line '' 'Grant and node telemetry stay active. Revoke first to end delegated authority. Keep the saved words and requests private.'
    if ($Plan.IsPresent) { exit 0 }
} else {
    Show-Plan
    # -Plan asks nothing: it prints the plan for the options given and exits.
    if (!$Yes -and !$Plan) {
        $answer=Read-Answer 'Automated setup [A] or custom [C]? [A]'
        if ($answer -match '^[cC]') { $Custom=$true }
    }
    if ($Custom -and !$Plan) {
        $answer=Read-Answer 'Enable Nodely telemetry? [Y/n]'
        if ($answer -match '^[nN]') { $Telemetry='off' }
        $answer=Read-Answer 'Delegate wallet: [1] Ed25519 (Pera Algo25)  [2] Falcon-1024'
        if ($answer -eq '2') { $Delegate='falcon' } else { $Delegate='ed25519' }
        $answer=Read-Answer 'Grant length in rounds [1] 7,776,000  [2] 31,536,000  [3] 63,072,000'
        if ($answer -eq '1') { $Expiry='7776000r' } elseif ($answer -eq '3') { $Expiry='63072000r' } else { $Expiry='31536000r' }
    }

    # Local algod reads. The token stays on the machine and the API is loopback only. Each read is bounded.
    function Get-Algod([string]$Route) {
        $headers=@{'X-Algo-API-Token'=$script:algodToken}
        $uri="http://127.0.0.1:$($script:algodPort)$Route"
        $started=[DateTime]::UtcNow
        try { Invoke-RestMethod -Uri $uri -Headers $headers -TimeoutSec $script:algodTimeout }
        catch {
            # Windows PowerShell and PowerShell 7 raise different exception types for the same timeout.
            if (([DateTime]::UtcNow-$started).TotalSeconds -ge $script:algodTimeout-1) {
                throw "algod at 127.0.0.1:$($script:algodPort) did not answer $Route within $($script:algodTimeout) s"
            }
            throw
        }
    }
    function Find-Node {
        try {
            $proc=Get-CimInstance Win32_Process -Filter "Name='algod.exe'" -OperationTimeoutSec $script:wmiTimeout -ErrorAction Stop |
                Select-Object -First 1
        } catch {
            throw "Windows Management (WMI) could not list the algod.exe processes (bounded at $($script:wmiTimeout) s): $($_.Exception.Message)"
        }
        if (!$proc) { return $false }
        $dataDir=''
        if ($proc.CommandLine -match '(?:^|\s)-d(?:\s+|=)(?:"([^"]+)"|(\S+))') { $dataDir=($matches[1]+$matches[2]).TrimEnd('\') }
        if (!$dataDir) { $dataDir=Join-Path (Join-Path $env:ProgramData 'func') 'algorand' }
        if (!(Test-Path -LiteralPath (Join-Path $dataDir 'algod.net'))) { return $false }
        $tokenFile=Join-Path $dataDir 'algod.admin.token'
        if (!(Test-Path -LiteralPath $tokenFile)) { $tokenFile=Join-Path $dataDir 'algod.token' }
        if (!(Test-Path -LiteralPath $tokenFile)) { return $false }
        $script:algodToken=(Get-Content -LiteralPath $tokenFile -Raw).Trim()
        $script:algodPort=((Get-Content -LiteralPath (Join-Path $dataDir 'algod.net') -Raw).Trim() -split ':')[-1]
        $script:nodePid=[int]$proc.ProcessId
        $script:nodeData=$dataDir
        $script:nodeBin=Join-Path (Split-Path $dataDir -Parent) 'bin'
        return $true
    }
    # '' for a synced node with an active participation key registered on chain, 'catchup' while it is not synced
    # and 'partkey' for a synced node without such a key.
    function Get-NodeProblem {
        $status=Get-Algod '/v2/status'
        if (!($status.'last-round' -gt 0) -or $status.'catchup-time' -ne 0 -or
            $status.'time-since-last-round' -ge 120000000000 -or $status.'stopped-at-unsupported-round') { return 'catchup' }
        $script:nodeRound=[uint64]$status.'last-round'
        $block=Get-Algod "/v2/blocks/$($script:nodeRound)?format=json&header-only=true"
        $now=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $blockTime=0.0
        if (![double]::TryParse([string]$block.block.ts,[ref]$blockTime)) { return 'catchup' }
        if ($blockTime -gt ($now+30) -or $blockTime -lt ($now-120)) { return 'catchup' }
        if (Test-RegisteredKey) { return '' }
        return 'partkey'
    }
    function Test-RegisteredKey {
        $keys=@()
        foreach ($entry in @(Get-Algod '/v2/participation')) { foreach ($key in @($entry)) { $keys+=$key } }
        $inRange=@($keys | Where-Object {
            $_.key.'vote-first-valid' -le $script:nodeRound -and $_.key.'vote-last-valid' -ge $script:nodeRound })
        if (!$inRange.Count) { return $false }
        foreach ($key in $inRange) {
            try { $account=Get-Algod "/v2/accounts/$($key.address)?exclude=all" } catch { continue }
            $registration=$account.participation
            if (!$registration) { continue }
            if ($registration.'vote-first-valid' -gt $script:nodeRound -or $registration.'vote-last-valid' -lt $script:nodeRound) { continue }
            $voteKey=$registration.'vote-participation-key'; $selectionKey=$registration.'selection-participation-key'
            if (!$voteKey -or !$selectionKey -or !$key.key.'vote-participation-key' -or !$key.key.'selection-participation-key') { continue }
            if ($voteKey -ceq $key.key.'vote-participation-key' -and $selectionKey -ceq $key.key.'selection-participation-key') {
                $script:nodeAccount=$key.address
                return $true
            }
        }
        return $false
    }

    # algod reads logging.config only when it starts. When this run has just turned Nodely telemetry on for a
    # running node, ask before restarting it (default no); -Yes never restarts. Returns the summary's note.
    function Confirm-TelemetryRestart([bool]$WasOn) {
        if ($WasOn -or !(Test-NodelyTelemetryOn $script:nodeData)) { return '' }
        if (!$Yes -and (Test-ConsoleInput) -and (Get-Process -Id $script:nodePid -ErrorAction SilentlyContinue)) {
            $reply=Read-Host 'Restart the node now so Nodely telemetry starts? A restart pauses participation for about a minute. [y/N]'
            if ($reply -match '^[yY]') { Restart-AlgorandNode; return '' }
        }
        $later="Nodely telemetry starts at the node's next restart"
        Write-Line ([char]::ConvertFromUtf32(0x23F3)) "${later}: algod reads its telemetry settings only when it starts"
        return $later
    }
    # Restart the Algorand Node service while holding the state lock, so no scheduled poll runs meanwhile, and wait
    # up to ten minutes for a new algod that passes the first check again: synced with its participation key.
    function Restart-AlgorandNode {
        Write-Line ([char]::ConvertFromUtf32(0x1F504)) 'Restarting the Algorand Node service'
        $previous=$script:nodePid
        $lock=Open-InstalledState
        try {
            $service=Get-Service -Name 'Algorand Node'
            if ($service.Status -ne 'Stopped') { $service.Stop(); $service.WaitForStatus('Stopped',[timespan]::FromSeconds(60)) }
            $service.Start(); $service.WaitForStatus('Running',[timespan]::FromSeconds(60))
            $deadline=[DateTime]::UtcNow.AddMinutes(10)
            while ($true) {
                try { if ((Find-Node) -and $script:nodePid -ne $previous -and (Get-NodeProblem) -eq '') { break } } catch { }
                if ([DateTime]::UtcNow -gt $deadline) {
                    Stop-With 'the node did not come back synced within ten minutes of the restart: check the Algorand Node service, then rerun'
                }
                Start-Sleep -Seconds 5
            }
        } finally { if ($lock) { $lock.Dispose() } }
        Write-Line ([char]::ConvertFromUtf32(0x2705)) "Node restarted: algod PID $($script:nodePid) is synced at round $($script:nodeRound); Nodely telemetry is on"
    }

    Step 'Checking PowerShell, tar and hash tools'
    foreach ($tool in 'tar.exe','powershell.exe') {
        if (!(Get-Command $tool -ErrorAction SilentlyContinue)) { Stop-With "$tool is missing from PATH" }
    }
    if (!(Get-Service -Name 'Algorand Node' -ErrorAction SilentlyContinue)) {
        Stop-With 'the Algorand Node service is missing: install FUNC and start the node first'
    }

    Step 'Finding the running validator'
    try { $found=Find-Node; $problem=if ($found) { Get-NodeProblem } else { '' } } catch { Stop-With "$($_.Exception.Message)" }
    if (!$found) { Stop-With 'no running algod.exe: start the Algorand Node service and wait for it to sync' }
    switch ($problem) {
        'catchup' { Stop-With 'the running node is not synced: wait for catchup to finish and rerun' }
        'partkey' { Stop-With 'the running node is synced but has no active participation key registered on chain: generate a participation key on this node, register it on chain by taking the account online with it, then rerun' }
    }
    Write-Line ([char]::ConvertFromUtf32(0x2705)) "Running validator PID $($script:nodePid) at $($script:nodeData)"
    Write-Line ([char]::ConvertFromUtf32(0x1F511)) "Active participation key registered on chain at round $($script:nodeRound)"
    # Before anything is downloaded or replaced: the gate must exist on this node's network with the expected creator,
    # so a one-liner for another network stops here and leaves any installation untouched.
    if ($AppId) {
        if ($AppId -notmatch '\A[1-9][0-9]*\z') { Stop-With 'supply -AppId from the deployment operator' }
        if ($Creator -cnotmatch '\A[A-Z2-7]{58}\z') { Stop-With 'supply -Creator from the deployment operator' }
        $gate=$null
        try { $gate=Get-Algod "/v2/applications/$AppId" } catch { $gate=$null }
        if (!$gate -or !$gate.params -or [string]$gate.params.creator -eq '') { Stop-With "gate app $AppId does not exist on this node's network: this installer targets another network" }
        if ([string]$gate.params.creator -cne $Creator) { Stop-With "app $AppId on this node's network was not created by the gate creator: this installer targets another network" }
        Write-Line ([char]::ConvertFromUtf32(0x1F6A6)) "Gate app $AppId found on this node's network"
    }

    $expiryRound=if ($Expiry.EndsWith('r')) {
        [uint64]$script:nodeRound+[uint64]$Expiry.TrimEnd('r')
    } else { [uint64]$Expiry }
    # FUNC binaries live beside the node data directory.
    $binaryDir=Join-Path (Split-Path $script:nodeData -Parent) 'bin'
    Write-Line ([char]::ConvertFromUtf32(0x1F9E9)) "Adapter FUNC / Controller Windows service (Algorand Node)"

    # Binary-only releases (critical releases whose source code is published later) need Algorand's signature,
    # and no Algorand-signed Windows build exists.
    Step 'Binary-only releases'
    Write-Line ([char]::ConvertFromUtf32(0x26A0)) 'Binary-only releases are not available on Windows: Windows builds carry no Algorand signature; this node waits for the public build'

    if ($Plan) {
        Write-Line ([char]::ConvertFromUtf32(0x1F9ED)) "Plan only: FUNC / service, telemetry $(Get-TelemetryState $Telemetry $script:nodeData), delegate $Delegate, expiry $expiryRound"
        exit 0
    }
    if (!$AppId -or $AppId -notmatch '\A[1-9][0-9]*\z') { Stop-With 'supply -AppId from the deployment operator' }
    if ($Creator -cnotmatch '\A[A-Z2-7]{58}\z') { Stop-With 'supply -Creator from the deployment operator' }
    if ($Mirror -cnotmatch '\Ahttps://[^\s#@]+\z') { Stop-With 'supply -Mirror as an HTTPS URL' }
}

$tmp=Join-Path ([IO.Path]::GetTempPath()) ('nodeup-install-'+[Guid]::NewGuid().ToString('N'))
$null=[IO.Directory]::CreateDirectory($tmp)
try {
    Step 'Downloading and verifying the NodeUp release'
    $gpg=Get-Command gpg.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (!$gpg) { Stop-With 'install GnuPG to verify the NodeUp release signature' }
    $releaseVersion=$Version
    $archive="nodely-updater-$Version.tar.gz"
    $archivePath=Join-Path $tmp $archive
    $ascPath=Join-Path $tmp 'SHA256SUMS.asc'
    $sumsPath=Join-Path $tmp 'SHA256SUMS'
    Invoke-WebRequest -UseBasicParsing "$ReleaseBase/SHA256SUMS" -OutFile $sumsPath
    Invoke-WebRequest -UseBasicParsing "$ReleaseBase/SHA256SUMS.asc" -OutFile $ascPath
    # $HOME is a read-only automatic variable: a variable of that name cannot be assigned.
    $gnupgHome=Join-Path $tmp 'gnupg'; $null=[IO.Directory]::CreateDirectory($gnupgHome)
    $key=@'
-----BEGIN PGP PUBLIC KEY BLOCK-----

mDMEZ4QSzBYJKwYBBAHaRw8BAQdAnY+fRUmskzSTHJD40KuC8ib+DeSvtrCyh8xX
JndS4Vy0KFBhd2XFgiBQaWVyxZtjaW9uZWsgPHNlY3VyaXR5QG5vZGVseS5pbz6I
mQQTFgoAQRYhBLE8EtmJjhKMETawIpMasbESSR5jBQJnhBLMAhsDBQkFo5qABQsJ
CAcCAiICBhUKCQgLAgQWAgMBAh4HAheAAAoJEJMasbESSR5jAZIA/0OZc1fZTO8S
kAL+Ao9Ju2lGdY7nFQDTHx75w/CFlgpgAQDnB9DU92S1l4tNO39xceUq3qp/Ywxm
5zgIXc9/roQ5Bbg4BGeEEswSCisGAQQBl1UBBQEBB0CeCoLpZcpgsezqhNrwSmxg
lt6mwmnAXyKPiG/kZs/SYAMBCAeIfgQYFgoAJhYhBLE8EtmJjhKMETawIpMasbES
SR5jBQJnhBLMAhsMBQkFo5qAAAoJEJMasbESSR5jHeYBANxUhi6QevxUv2TDxXE7
5/awmpuj12BXxSZrxX8UCoroAP94HAt0qgfPpL2CgzhmlNQ3fOuN1nH6If5cO9ER
/fTzCA==
=n1zm
-----END PGP PUBLIC KEY BLOCK-----
'@
    # The key goes to gpg as a file: once the console input code page is UTF-8, which gpg itself sets,
    # Windows PowerShell 5.1 puts a byte-order mark in front of anything piped to a program.
    $keyPath=Join-Path $tmp 'release-key.asc'; [IO.File]::WriteAllText($keyPath,$key,[Text.Encoding]::ASCII)
    # Windows PowerShell 5.1 turns gpg's stderr, written even for a good signature, into a terminating error.
    $preference=$ErrorActionPreference
    try {
        $ErrorActionPreference='Continue'
        & $gpg.Source --no-options --homedir $gnupgHome --batch --quiet --no-autostart --import $keyPath 2>$null
        $imported=$LASTEXITCODE
        & $gpg.Source --no-options --homedir $gnupgHome --batch --no-autostart --verify $ascPath (Join-Path $tmp 'SHA256SUMS') 2>$null
        $verified=$LASTEXITCODE
    } finally { $ErrorActionPreference=$preference }
    if ($imported -ne 0) { Stop-With 'could not import the NodeUp release key' }
    if ($verified -ne 0) { Stop-With 'release signature does not verify against the NodeUp release key' }
    Write-Line ([char]::ConvertFromUtf32(0x1F50F)) "Signature verified for $fingerprint"
    $entries=@([IO.File]::ReadAllLines($sumsPath) | Where-Object { ($_ -split '\s+')[1] -ceq $archive })
    if ($entries.Count -ne 1 -or $entries[0] -cne "$ArchiveSha256  $archive") {
        Stop-With 'signed archive checksum does not match the pinned release'
    }
    Invoke-WebRequest -UseBasicParsing "$ReleaseBase/$archive" -OutFile $archivePath
    if ((Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash -ne $ArchiveSha256) {
        Stop-With 'release archive digest mismatch'
    }
    Write-Line ([char]::ConvertFromUtf32(0x2705)) "NodeUp $releaseVersion downloaded and verified"

    Step 'Extracting NodeUp scripts'
    $extract=Join-Path $tmp 'extract'; $null=[IO.Directory]::CreateDirectory($extract)
    & tar.exe -xzf $archivePath -C $extract
    if ($LASTEXITCODE -ne 0) { Stop-With 'could not unpack the release archive' }
    $source=Join-Path $extract "nodely-updater-$releaseVersion"
    if (!(Test-Path -LiteralPath (Join-Path $source 'updater.ps1'))) { Stop-With 'release archive is incomplete' }
    . (Join-Path $source 'lib/uninstall.ps1')
    if ($Uninstall) {
        Assert-InstalledTarget
        Remove-NodeUpInstallation
        exit 0
    }
    Assert-InstalledTarget $script:nodeData
    $installedLock=Open-InstalledState
    try {
        if (Test-Path -LiteralPath $scripts) {
            Write-Line ([char]::ConvertFromUtf32(0x1F9F9)) "Replacing the previous installation at $scripts"
            Remove-Item -LiteralPath $scripts -Recurse -Force
        }
        $null=[IO.Directory]::CreateDirectory($scripts)
        foreach ($item in 'updater.ps1','release-sources.json','lib','examples','contract') {
            $from=Join-Path $source $item
            if (Test-Path -LiteralPath $from) { Copy-Item -LiteralPath $from -Destination $scripts -Recurse -Force }
        }
        & icacls $scripts /setowner '*S-1-5-32-544' /T | Out-Null
        if ($LASTEXITCODE -ne 0) { Stop-With 'could not set the script owner' }
        $updater=Join-Path $scripts 'updater.ps1'
        if (-not (Select-String -LiteralPath $updater -Pattern "'enroll'" -Quiet)) {
            Stop-With "release $releaseVersion predates the one-line installer; publish a newer release or pass -ReleaseBase"
        }
        Write-Line ([char]::ConvertFromUtf32(0x2705)) "Scripts installed under $scripts"
    } finally { if ($installedLock) { $installedLock.Dispose() } }

    Step 'Writing the node profile'
    $params=Get-Algod '/v2/transactions/params'
    $genesis=$params.'genesis-hash'
    if (!$genesis -or $genesis -cnotmatch '\A[A-Za-z0-9+/]{43}=\z') { Stop-With 'cannot read the network genesis hash from the local node' }
    $null=[IO.Directory]::CreateDirectory($cfgDir)
    & icacls $cfgDir /inheritance:r /grant:r $systemAcl $adminAcl | Out-Null
    if ($LASTEXITCODE -ne 0) { Stop-With 'could not protect the profile directory' }
    $profileJson=(& $powershell -NoProfile -ExecutionPolicy Bypass -File $updater configure -DataDir $script:nodeData -StateDir $stateDir `
        -AppId $AppId -Creator $Creator -GenesisHash $genesis -Mirror $Mirror)
    if ($LASTEXITCODE -ne 0 -or !$profileJson) { Stop-With 'configuration was refused' }
    [IO.File]::WriteAllText($config,($profileJson -join "`n"),(New-Object Text.UTF8Encoding($false)))
    $null=[IO.Directory]::CreateDirectory($stateDir)
    Write-Line ([char]::ConvertFromUtf32(0x2705)) "Profile written to $config"

    $telemetryRestart=''
    if ($Telemetry -eq 'on') {
        Step 'Enabling Nodely telemetry'
        $telemetryWasOn=Test-NodelyTelemetryOn $script:nodeData
        if ($PublicName) {
            & $powershell -NoProfile -ExecutionPolicy Bypass -File $updater telemetry $config -PublicName $PublicName
        } else {
            & $powershell -NoProfile -ExecutionPolicy Bypass -File $updater telemetry $config
        }
        if ($LASTEXITCODE -ne 0) { Stop-With 'telemetry setup was refused' }
        Write-Line ([char]::ConvertFromUtf32(0x1F4C8)) 'Upgrade events report to Nodely with the built-in updater token (mainnet and testnet)'
        if ($Token) { Write-Line ([char]::ConvertFromUtf32(0x2139)) '-Token is no longer used: the updater ships its own events token' }
        $telemetryRestart=Confirm-TelemetryRestart $telemetryWasOn
    } else {
        if ((Get-TelemetryState $Telemetry $script:nodeData) -ne 'off') {
            Write-Line ([char]::ConvertFromUtf32(0x1F4E1)) "Nodely telemetry not enabled by NodeUp; algod telemetry is already on in this node's configuration"
        } else { Write-Line ([char]::ConvertFromUtf32(0x1F4E1)) 'Nodely telemetry left disabled' }
    }

    Step 'Creating the upgrade delegate'
    Write-Line ([char]::ConvertFromUtf32(0x1F5DD)) "Delegated authority ends at round $expiryRound"
    $mnemonicOut=Join-Path $cfgDir 'delegate.mnemonic'
    if ($Delegate -cmatch '\A[A-Z2-7]{58}\z') {
        & $powershell -NoProfile -ExecutionPolicy Bypass -File $updater enroll $config -Delegate $Delegate -ExpiryRound $expiryRound -AssumeYes
    } else {
        & $powershell -NoProfile -ExecutionPolicy Bypass -File $updater enroll $config -Delegate $Delegate -ExpiryRound $expiryRound -AssumeYes -MnemonicOut $mnemonicOut
    }
    if ($LASTEXITCODE -ne 0) { Stop-With 'delegation enrollment was refused' }
    if (Test-Path -LiteralPath $mnemonicOut) {
        Write-Line ([char]::ConvertFromUtf32(0x1F9E0)) 'Delegate recovery words (store securely):'
        (Get-Content -LiteralPath $mnemonicOut -Raw).Trim() -split '\s+' | Out-Null
        [Console]::Error.WriteLine('    '+(Get-Content -LiteralPath $mnemonicOut -Raw).Trim())
    }
    $request=Get-ChildItem -LiteralPath $cfgDir -Filter 'node.json.delegation-*.json' -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    $delegateAddress=if ($request) { (Get-Content -LiteralPath $request.FullName -Raw | ConvertFrom-Json).delegate } else { '' }
    Write-Line ([char]::ConvertFromUtf32(0x2705)) 'Delegated authority is live for this node'

    Step 'Registering the five-minute scheduled task'
    $register=Join-Path $scripts 'examples\windows\register.ps1'
    $registerArgs=@('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$register,'-Updater',$updater,'-Config',$config,'-RemoteSigned')
    if (Get-ScheduledTask -TaskName 'Nodely Algorand Updater' -ErrorAction SilentlyContinue) { $registerArgs+='-Refresh' }
    & $powershell @registerArgs
    if ($LASTEXITCODE -ne 0) { Stop-With 'scheduler registration was refused' }
    $task=Get-ScheduledTask -TaskName 'Nodely Algorand Updater' -ErrorAction SilentlyContinue
    if (!$task) { Stop-With 'the scheduled task is not registered' }
    Write-Line ([char]::ConvertFromUtf32(0x2705)) 'Task Nodely Algorand Updater is registered (SYSTEM, every five minutes)'

    Write-Line '' ''
    Write-Line '' "NodeUp $releaseVersion is installed."
    Write-Line '' "  Scripts        $scripts"
    Write-Line '' "  Profile        $config"
    Write-Line '' "  State          $stateDir"
    Write-Line '' "  Task           Nodely Algorand Updater (SYSTEM, every five minutes)"
    Write-Line '' "  Log            $logFile"
    Write-Line '' "  Telemetry      $(Get-TelemetryState $Telemetry $script:nodeData)"
    if ($telemetryRestart) { Write-Line '' "                 $telemetryRestart" }
    if ($delegateAddress) { Write-Line '' "  Delegate       $delegateAddress" }
    if (Test-Path -LiteralPath $mnemonicOut) {
        Write-Line '' "  Delegate words $mnemonicOut"
        Write-Line '' '  Keep a private backup. Delete this file after verifying your backup.'
    }
    Write-Line '' ''
    Write-Line '' 'Next:'
    if (Test-Path -LiteralPath $mnemonicOut) {
        Write-Line '' "  - Keep the delegate words safe. A copy is in $mnemonicOut;"
        Write-Line '' '    delete it once your own copy is safe.'
    }
    Write-Line '' '  - The grant payment already funded the delegate for about 11 bookings.'
    Write-Line '' '  - When a release is approved, book it for this node: "updater.ps1 booking-request" writes the'
    Write-Line '' '    booking file for the delegate to sign. See the signing instructions at'
    Write-Line '' '    https://github.com/AlgoNode/nodely-updater/blob/main/docs/USER-GUIDE.md#when-a-new-release-is-approved-booking'
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
