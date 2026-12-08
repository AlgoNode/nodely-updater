# Install NodeUp for native Windows FUNC

## One-line installer

The installer handles a host that already runs a synchronized FUNC node with an active participation key. Run it from an elevated, native 64-bit Windows PowerShell 5.1 or newer session. It shows every step, offers the automated setup or a custom one, refuses unless the running node is synced with an active key registered for its account, verifies the signed release, replaces an earlier installation, writes the profile under `%ProgramData%\Nodely Updater`, enables Nodely telemetry, creates the upgrade delegate with its words and QR for Pera Wallet, prints the owner's payment QR and waits for the grant, registers the five-minute task as SYSTEM and removes its scratch directory.

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/AlgoNode/nodely-updater/main/install-windows.ps1))) `
    -AppId "$APP_ID" -Creator "$CREATOR" -Mirror "$MANIFEST_BASE_URL" -Token "$UPDATER_TOKEN"
```

The gate identity comes from the deployment operator. Without `-Token`, remote upgrade monitoring stays unavailable and `updater.log` is the only progress record. Useful options: `-Telemetry off`, `-Delegate falcon`, `-Expiry 90d|1y|2y`, `-PublicName NAME`, `-Version X.Y.Z`, `-ReleaseBase URL` (mirror), `-Plan` (checks the node and prints the plan without changing anything), and `-Yes` (automated setup without prompting). The installer needs a NodeUp release that includes the `enroll` action; older releases are refused with a message.

The delegate signs bookings later, so fund it with a few ALGO after importing it into Pera Wallet. The owner wallet approves the first payment and every upgrade window.

## Install the scripts and prepare the profile This guide assumes a dedicated FUNC installation with a synchronized **Algorand Node** service and FUNC updates set to manual or notify. A relocated installation needs its physical root in `$env:FUNC_DATA_DIR` during configuration and its actual node directory in `-DataDir`.

## Install the scripts and prepare the profile

Start in the root of a verified, extracted NodeUp release. The following commands are for a fresh installation. The script directory inherits the protected Program Files ACL. The profile and state directory use an ACL restricted to SYSTEM and Administrators.

```powershell
$ErrorActionPreference = 'Stop'
Get-Service -Name 'Algorand Node'
$scripts = Join-Path $env:ProgramFiles 'Nodely Updater'
$cfgDir = Join-Path $env:ProgramData 'Nodely Updater'
New-Item -ItemType Directory -Path $scripts,$cfgDir | Out-Null
icacls $cfgDir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F'
if ($LASTEXITCODE) { throw 'Could not protect the profile directory' }
Copy-Item -Path updater.ps1,release-sources.json,lib,examples,contract -Destination $scripts -Recurse
icacls $scripts /setowner '*S-1-5-32-544' /T | Out-Null
if ($LASTEXITCODE) { throw 'Could not set the script owner' }
icacls $cfgDir /setowner '*S-1-5-32-544'
if ($LASTEXITCODE) { throw 'Could not set the profile directory owner' }
```

Set `$appId`, `$creator`, `$genesisHash`, and `$mirror` to your deployment operator’s gate application ID, creator address, base64 network genesis hash, and HTTPS manifest mirror. Keep the node’s admin token in its data directory.

```powershell
$config = Join-Path $cfgDir 'node.json'
$updater = Join-Path $scripts 'updater.ps1'
$dataDir = Join-Path $env:ProgramData 'func\algorand'
$json = & powershell.exe -NoProfile -File $updater configure -DataDir $dataDir `
  -StateDir "$cfgDir\state" -AppId $appId -Creator $creator -GenesisHash $genesisHash -Mirror $mirror
if ($LASTEXITCODE) { throw 'Configuration failed' }
$json | Set-Content -Encoding UTF8 -LiteralPath $config
& powershell.exe -NoProfile -File $updater preview $config
if ($LASTEXITCODE) { throw 'Preview failed' }
```

## Register and verify

Check the node and accounts in preview, then register interactively. Complete wallet enrollment if requested. Registration checks prerequisites using the machine PATH. The scheduled job runs as SYSTEM.

```powershell
$register = Join-Path $scripts 'examples\windows\register.ps1'
& $register -Updater $updater -Config $config
Get-ScheduledTaskInfo -TaskName 'Nodely Algorand Updater'
Get-Content -LiteralPath "$cfgDir\updater.log" -Tail 40
```

The log appears after the first poll. Check the last run result and next trigger time. If SYSTEM requires RemoteSigned for locally provisioned scripts, use the registration helper’s `-RemoteSigned` option in accordance with your machine policy. To update the job, repeat registration with `-Refresh`. To remove it, run `& $register -Uninstall -Updater $updater`.

**Remote monitoring.** Without Nodely telemetry, you cannot monitor this node’s upgrade progress through Nodely. Mainnet reporting needs a valid algod telemetry GUID and the scoped updater token in the protected state directory. Provision the token before registration to receive the installation event. Local progress is available in `updater.log`. [Telemetry setup](../../OPERATIONS.md#upgrader-events-at-the-telemetry-proxy)
