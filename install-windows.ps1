# NodeUp one-line installer for native Windows FUNC.
#
#   & ([scriptblock]::Create((irm https://raw.githubusercontent.com/AlgoNode/nodely-updater/main/install-windows.ps1))) `
#       -AppId APP_ID -Creator CREATOR_ADDRESS -Mirror HTTPS_MANIFEST_MIRROR
#
# Run from an elevated, native 64-bit Windows PowerShell 5.1 or newer session.
# It refuses before downloading unless a running, synchronized FUNC node holds
# an active participation key registered for its account. One prompt offers the
# automated setup or a custom one; the only other pause is the owner funding the
# delegation escrow from Pera Wallet.
#requires -Version 5.1
[CmdletBinding()]
param(
    [string]$AppId,[string]$Creator,[string]$Mirror,[string]$Token,[string]$PublicName,
    [ValidateSet('on','off')][string]$Telemetry='on',
    [string]$Delegate='ed25519',[string]$Expiry='1y',[string]$Version,
    [string]$ReleaseBase='https://github.com/AlgoNode/nodely-updater/releases/latest/download',
    [switch]$Yes,[switch]$Custom,[switch]$Plan
)
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$fingerprint='B13C12D9898E128C1136B022931AB1B112491E63'
$oneYearRounds=31536000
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

function Write-Line([string]$Icon,[string]$Message) {
    $encoding=[Console]::OutputEncoding
    try {
        if ($encoding.CodePage -ne 65001) { [Console]::OutputEncoding=New-Object Text.UTF8Encoding($false) }
        [Console]::Error.WriteLine(('{0}  {1}' -f $Icon,$Message))
    } finally { if ($encoding.CodePage -ne 65001) { [Console]::OutputEncoding=$encoding } }
}
function Step([string]$Message) { Write-Line '' ''; Write-Line ([char]::ConvertFromUtf32(0x1F527)) $Message }
function Stop-With([string]$Message) { Write-Line ([char]::ConvertFromUtf32(0x1F6D1)) "Stopped: $Message"; exit 1 }
function Show-Plan {
    Write-Line ([char]::ConvertFromUtf32(0x1F4CB)) 'NodeUp - Windows FUNC setup'
    $steps=@(
        'Check the PowerShell, tar and hash tools',
        'Locate the running validator and prove it is synced with an active participation key',
        'Download NodeUp from GitHub and verify the signed release archive',
        'Replace any previous installation and write the node profile',
        'Enable Nodely telemetry for remote upgrade monitoring',
        'Create the upgrade delegate wallet and print its words and QR for Pera Wallet',
        'Print the payment QR and wait while your validator owner wallet funds the grant',
        'Register the five-minute scheduled task as SYSTEM and confirm the scheduler',
        'Remove the download and the scratch directory'
    )
    for ($i=0;$i -lt $steps.Count;$i++) { [Console]::Error.WriteLine(('{0,3}  {1}' -f ($i+1),$steps[$i])) }
}

if ($Delegate -notin 'ed25519','falcon' -and $Delegate -cnotmatch '\A[A-Z2-7]{58}\z') {
    Stop-With 'Delegate must be ed25519, falcon or an Algorand address'
}
if ($Expiry -notin '90d','1y','2y' -and $Expiry -cnotmatch '\A[1-9][0-9]{0,14}\z') {
    Stop-With 'Expiry must be a round or 90d, 1y or 2y'
}
if ($env:OS -ne 'Windows_NT') { Stop-With 'this installer is for Windows' }
$principal=[Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Stop-With 'run from an elevated PowerShell session'
}
if ($PSVersionTable.PSVersion.Major -lt 5 -or ($PSVersionTable.PSVersion.Major -eq 5 -and $PSVersionTable.PSVersion.Minor -lt 1)) {
    Stop-With 'Windows PowerShell 5.1 or newer is required'
}

Show-Plan
if (!$Yes) {
    $answer=Read-Host 'Automated setup [A] or custom [C]? [A]'
    if ($answer -match '^[cC]') { $Custom=$true }
}
if ($Custom) {
    $answer=Read-Host 'Enable Nodely telemetry? [Y/n]'
    if ($answer -match '^[nN]') { $Telemetry='off' }
    $answer=Read-Host 'Delegate wallet: [1] Ed25519 (Pera Algo25)  [2] Falcon-1024'
    if ($answer -eq '2') { $Delegate='falcon' } else { $Delegate='ed25519' }
    $answer=Read-Host 'Delegated authority for [1] 90 days  [2] 1 year  [3] 2 years'
    if ($answer -eq '1') { $Expiry='90d' } elseif ($answer -eq '3') { $Expiry='2y' } else { $Expiry='1y' }
}

# Local algod reads. The token stays on the machine and the API is loopback only.
function Get-Algod([string]$Route) {
    $headers=@{'X-Algo-API-Token'=$script:algodToken}
    Invoke-RestMethod -Uri "http://127.0.0.1:$($script:algodPort)$Route" -Headers $headers -TimeoutSec 12
}
function Find-Node {
    $proc=Get-CimInstance Win32_Process -Filter "Name='algod.exe'" | Select-Object -First 1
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
function Test-Synced {
    $status=Get-Algod '/v2/status'
    if (!($status.'last-round' -gt 0) -or $status.'catchup-time' -ne 0 -or
        $status.'time-since-last-round' -ge 120000000000 -or $status.'stopped-at-unsupported-round') { return $false }
    $script:nodeRound=[uint64]$status.'last-round'
    $block=Get-Algod "/v2/blocks/$($script:nodeRound)?format=json&header-only=true"
    $now=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $blockTime=0.0
    if (![double]::TryParse([string]$block.block.ts,[ref]$blockTime)) { return $false }
    if ($blockTime -gt ($now+30) -or $blockTime -lt ($now-120)) { return $false }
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

Step 'Checking PowerShell, tar and hash tools'
foreach ($tool in 'tar.exe','powershell.exe') {
    if (!(Get-Command $tool -ErrorAction SilentlyContinue)) { Stop-With "$tool is missing from PATH" }
}
if (!(Get-Service -Name 'Algorand Node' -ErrorAction SilentlyContinue)) {
    Stop-With 'the Algorand Node service is missing: install FUNC and start the node first'
}

Step 'Finding the running validator'
if (!(Find-Node)) { Stop-With 'no running algod.exe: start the Algorand Node service and wait for it to sync' }
if (!(Test-Synced)) { Stop-With 'the running node is not synced with an active participation key: wait for catchup to finish and rerun' }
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

$expiryRound=switch ($Expiry) {
    '90d' { [uint64]$script:nodeRound+7776000 }
    '1y' { [uint64]$script:nodeRound+$oneYearRounds }
    '2y' { [uint64]$script:nodeRound+$oneYearRounds*2 }
    default { [uint64]$Expiry }
}
# FUNC binaries live beside the node data directory.
$binaryDir=Join-Path (Split-Path $script:nodeData -Parent) 'bin'
Write-Line ([char]::ConvertFromUtf32(0x1F9E9)) "Adapter FUNC / Controller Windows service (Algorand Node)"

# Binary-only releases (critical releases whose source code is published later) need Algorand's signature,
# and no Algorand-signed Windows build exists.
Step 'Binary-only releases'
Write-Line ([char]::ConvertFromUtf32(0x26A0)) 'Binary-only releases are not available on Windows: Windows builds carry no Algorand signature; this node waits for the public build'

if ($Plan) {
    Write-Line ([char]::ConvertFromUtf32(0x1F9ED)) "Plan only: FUNC / service, telemetry $Telemetry, delegate $Delegate, expiry $expiryRound"
    exit 0
}
if (!$AppId -or $AppId -notmatch '\A[1-9][0-9]*\z') { Stop-With 'supply -AppId from the deployment operator' }
if ($Creator -cnotmatch '\A[A-Z2-7]{58}\z') { Stop-With 'supply -Creator from the deployment operator' }
if ($Mirror -cnotmatch '\Ahttps://[^\s#@]+\z') { Stop-With 'supply -Mirror as an HTTPS URL' }

$tmp=Join-Path ([IO.Path]::GetTempPath()) ('nodeup-install-'+[Guid]::NewGuid().ToString('N'))
$null=[IO.Directory]::CreateDirectory($tmp)
try {
    Step 'Downloading and verifying the NodeUp release'
    $sumsResponse=(Invoke-WebRequest -UseBasicParsing "$ReleaseBase/SHA256SUMS").Content
    if ($sumsResponse -is [byte[]]) { $sumsText=[Text.Encoding]::ASCII.GetString($sumsResponse) } else { $sumsText=[string]$sumsResponse }
    $line=($sumsText -split "`n" | Where-Object { $_ -match '^\s*[0-9a-f]{64}\s+nodely-updater-[0-9]+\.[0-9]+\.[0-9]+\.tar\.gz\s*$' } | Select-Object -First 1)
    if (!$line) { Stop-With 'no NodeUp archive in SHA256SUMS' }
    $parts=$line.Trim() -split '\s+'
    $expected=$parts[0].ToLowerInvariant(); $archive=$parts[1]
    $releaseVersion=($archive -replace '^nodely-updater-','') -replace '\.tar\.gz$',''
    if ($Version -and $Version -ne $releaseVersion) { Stop-With "latest release is $releaseVersion, not $Version" }
    $archivePath=Join-Path $tmp $archive
    Invoke-WebRequest -UseBasicParsing "$ReleaseBase/$archive" -OutFile $archivePath
    $actual=(Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $expected) { Stop-With 'release archive digest mismatch' }
    $ascPath=Join-Path $tmp 'SHA256SUMS.asc'
    $signature=$true
    try { Invoke-WebRequest -UseBasicParsing "$ReleaseBase/SHA256SUMS.asc" -OutFile $ascPath } catch { $signature=$false }
    [IO.File]::WriteAllText((Join-Path $tmp 'SHA256SUMS'),$sumsText)
    $gpg=Get-Command gpg.exe -ErrorAction SilentlyContinue
    if ($signature -and $gpg) {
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
            & $gpg.Source --homedir $gnupgHome --batch --quiet --no-autostart --import $keyPath 2>$null
            $imported=$LASTEXITCODE
            & $gpg.Source --homedir $gnupgHome --batch --no-autostart --verify $ascPath (Join-Path $tmp 'SHA256SUMS') 2>$null
            $verified=$LASTEXITCODE
        } finally { $ErrorActionPreference=$preference }
        if ($imported -ne 0) { Stop-With 'could not import the NodeUp release key' }
        if ($verified -ne 0) { Stop-With 'release signature does not verify against the NodeUp release key' }
        Write-Line ([char]::ConvertFromUtf32(0x1F50F)) "Signature verified for $fingerprint"
    } elseif ($signature) {
        Write-Line ([char]::ConvertFromUtf32(0x26A0)) 'gpg.exe is unavailable: verified the archive digest only'
    } else {
        Write-Line ([char]::ConvertFromUtf32(0x26A0)) 'no SHA256SUMS.asc at this mirror: verified the archive digest only'
    }
    Write-Line ([char]::ConvertFromUtf32(0x2705)) "NodeUp $releaseVersion downloaded and verified"

    Step 'Installing NodeUp scripts'
    $extract=Join-Path $tmp 'extract'; $null=[IO.Directory]::CreateDirectory($extract)
    & tar.exe -xzf $archivePath -C $extract
    if ($LASTEXITCODE -ne 0) { Stop-With 'could not unpack the release archive' }
    $source=Join-Path $extract "nodely-updater-$releaseVersion"
    if (!(Test-Path -LiteralPath (Join-Path $source 'updater.ps1'))) { Stop-With 'release archive is incomplete' }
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

    if ($Telemetry -eq 'on') {
        Step 'Enabling Nodely telemetry'
        if ($PublicName) {
            & $powershell -NoProfile -ExecutionPolicy Bypass -File $updater telemetry $config -PublicName $PublicName
        } else {
            & $powershell -NoProfile -ExecutionPolicy Bypass -File $updater telemetry $config
        }
        if ($LASTEXITCODE -ne 0) { Stop-With 'telemetry setup was refused' }
        Write-Line ([char]::ConvertFromUtf32(0x1F4C8)) 'Upgrade events report to Nodely with the built-in updater token (mainnet and testnet)'
        if ($Token) { Write-Line ([char]::ConvertFromUtf32(0x2139)) '-Token is no longer used: the updater ships its own events token' }
    } else {
        Write-Line ([char]::ConvertFromUtf32(0x1F4E1)) 'Nodely telemetry left disabled'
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
        Write-Line ([char]::ConvertFromUtf32(0x1F9E0)) 'Delegate recovery words (import them into Pera Wallet now):'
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
    Write-Line '' "  Telemetry      $Telemetry"
    if ($delegateAddress) { Write-Line '' "  Delegate       $delegateAddress" }
    if (Test-Path -LiteralPath $mnemonicOut) { Write-Line '' "  Delegate words $mnemonicOut" }
    Write-Line '' ''
    Write-Line '' 'Next:'
    if (Test-Path -LiteralPath $mnemonicOut) {
        Write-Line '' "  - Keep the delegate words safe. A copy is in $mnemonicOut;"
        Write-Line '' '    delete it once your own copy is safe.'
    }
    Write-Line '' '  - The grant payment already funded the delegate for about 11 bookings.'
    Write-Line '' '  - When a release is approved, book it for this node: "updater.ps1 booking-request" writes the'
    Write-Line '' '    booking file for the delegate to sign. Pera Wallet cannot sign bookings. Steps:'
    Write-Line '' '    https://github.com/AlgoNode/nodely-updater/blob/main/docs/USER-GUIDE.md#when-a-new-release-is-approved-booking'
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
