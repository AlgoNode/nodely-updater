# Install NodeUp for native Windows FUNC

> **Use this guide if** your validator is a FUNC node running as the Windows service **Algorand Node**.
> **Use another guide** for [Linux inside WSL](wsl.md), [Ubuntu or Debian](ubuntu-debian.md) or [macOS](macos.md).

## Quick install (one line)

### Before you run it

- Your node is running, synchronized, and has an active participation key registered on chain.
- Your node is on Algorand **mainnet**. The [verified command](../../README.md#install-copy-and-paste) reads the install script from mainnet gate 3814814814 and installs NodeUp v0.5.14. For testnet use the [manual installation](#manual-installation) with the testnet values.
- You have Pera Wallet with your owner wallet (A). You pay about 3.28 ALGO from it during the install, once for each participation account the node runs ([what it costs](../USER-GUIDE.md#what-it-costs)).
- FUNC node updates are set to manual or notify. No **Voi Node** service shares the FUNC installation.
- You open **Windows PowerShell as Administrator** (version 5.1 or newer). The install shows secret words and QR codes and waits for your payment.

### Run it

Your own synced node reads the script the admins voted into the gate. Install GnuPG first. The first two lines are the usual FUNC paths; change them if yours differ. If the command finds no script it runs nothing.

1. Check the node without installing NodeUp (Windows PowerShell, as Administrator):

   ```powershell
   $env:NUP_GOAL = "$env:ProgramData\func\bin\goal.exe"
   $env:ALGORAND_DATA = "$env:ProgramData\func\algorand"
   $env:NUP_OPTIONS = '-Plan'
   iex (-join ((& $env:NUP_GOAL app box info --app-id 3814814814 -n str:install.ps1) -match '^Value: str:' -replace '^Value: str:'))
   ```

2. Install (Windows PowerShell, as Administrator):

   ```powershell
   $env:NUP_OPTIONS = ''
   iex (-join ((& $env:NUP_GOAL app box info --app-id 3814814814 -n str:install.ps1) -match '^Value: str:' -replace '^Value: str:'))
   ```

3. Answer `A` (automated) or `C` (custom) at the first question. Follow the screen until it prints `NodeUp 0.5.14 is installed.`

On a node of another network the installer stops with `this installer targets another network` and does not install NodeUp.

### Common options

Put the options in `NUP_OPTIONS`, then run the same command. Clear it afterwards.

```powershell
$env:NUP_OPTIONS = '-Telemetry off -Expiry 63072000r'
iex (-join ((& $env:NUP_GOAL app box info --app-id 3814814814 -n str:install.ps1) -match '^Value: str:' -replace '^Value: str:'))
$env:NUP_OPTIONS = ''
```

| Option | Effect |
|---|---|
| `-Plan` | Checks the node and prints the plan. Changes nothing and asks nothing. |
| `-Yes` | Skips the setup questions. You still need the console for the words, the QR codes and the payment. Without a console (ssh without a terminal, piped input) the installer stops at the first question unless you add `-Yes`. |
| `-Custom` | Asks three questions: telemetry, delegate key type, authority length. |
| `-Telemetry off` | Does not turn on Nodely telemetry. It does not turn off telemetry that is already on. |
| `-PublicName NAME` | Shows the node as `@NAME` in Nodely telemetry instead of `anon`. |
| `-Delegate falcon` | Creates a Falcon-1024 delegate instead of Ed25519. `-Delegate ADDRESS` uses an account you already have. |
| `-Expiry 7776000r`, `31536000r`, `63072000r` or a round | Last round of the grant. Default `31536000r`. |
| Release and gate options | The script in the gate fixes the version, archive SHA-256, download URL, gate, creator and mirror. |

Presets ending in `r` add that many rounds to the current round. Calendar duration depends on block time. A bare number is an absolute round.

All options: [installer options](../REFERENCE.md#installer-options).

## What the installer does

1. Checks for an elevated Windows PowerShell 5.1 or newer, shows its plan and asks `Automated setup [A] or custom [C]?`.
2. Checks for `tar.exe`, `powershell.exe` and the **Algorand Node** service.
3. Finds the running `algod.exe` and checks that it is synced and has an active participation key registered on chain. It uses the first `algod.exe` it finds; the data directory comes from its `-d` argument, else `%ProgramData%\func\algorand`.
4. Checks that the gate exists on this node's network. `-Plan` stops after this step.
5. Downloads NodeUp and requires the pinned archive SHA-256 and a valid signature over the matching checksum list.
6. Replaces `C:\Program Files\Nodely Updater` with the new scripts, owned by Administrators.
7. Creates `%ProgramData%\Nodely Updater`, readable only by SYSTEM and Administrators, and writes the profile `node.json` there. State goes to its `state` folder.
8. Turns on Nodely telemetry, unless you chose off. `algod` reads it only when it starts, so when this run turned it on the installer asks `Restart the node now so Nodely telemetry starts? A restart pauses participation for about a minute. [y/N]`. Yes restarts the Algorand Node service and waits until the node is synced again. No, or `-Yes`, leaves the node running: telemetry starts at its next restart, and the step and the summary say so. When telemetry was already on with the same settings, the step says `Nodely telemetry is already on: no restart needed` and asks nothing. No question with `-Plan` either.
9. Creates the delegate (B). It shows B's 25 words and a QR code for Pera, and saves the words to `%ProgramData%\Nodely Updater\delegate.mnemonic`.
10. Shows the payment from your owner wallet (A) to a one-time escrow (D) as a QR code. You send it in Pera with an empty note. The installer waits, then settles the grant.
11. Registers the scheduled task **Nodely Algorand Updater**. It runs as SYSTEM every five minutes.
12. Prints a summary and removes its temporary folder.

```mermaid
sequenceDiagram
    participant You
    participant I as Installer
    participant P as Pera Wallet
    participant C as Algorand
    I->>You: 25 words and QR for delegate B
    You->>P: Import B
    I->>You: Payment QR from owner A to escrow D
    You->>P: Send PAY from A, empty note
    P->>C: PAY A to D
    I->>C: Finds the payment and settles the grant
    C-->>I: Grant live, rest of D goes to B
    I->>I: Registers the five-minute task
```

Files the installer leaves:

| File | Why |
|---|---|
| `%ProgramData%\Nodely Updater\delegate.mnemonic` | B's 25 words. Anyone who can read them can sign as B. NodeUp never reads or deletes this file: delete it yourself once your own copy is safe. |
| `%ProgramData%\Nodely Updater\node.json.delegation-*.json` | The public grant request. You need it to [revoke or refund the grant](../USER-GUIDE.md#renew-revoke-or-refund-a-grant). |

The summary ends with what to do next: keep B's words safe, and book each approved release ([booking](../USER-GUIDE.md#when-a-new-release-is-approved-booking)). In 0.5.6 and older it ends instead with `Fund the delegate with a few ALGO` and `Approve the upgrade window in Pera`. Neither applies:

- Settlement already sends 3.208 ALGO to B, enough for about 11 bookings.
- Booking a release is a command-line flow, not a Pera screen.

Send the payment before the `Last settlement round` the installer prints, about 1,200 rounds after the request starts. If you miss it, wait until that round has passed and [refund the escrow](../USER-GUIDE.md#renew-revoke-or-refund-a-grant).

## Manual installation

This assumes a dedicated FUNC installation with a synchronized **Algorand Node** service and FUNC updates set to manual or notify. Run every step in one elevated Windows PowerShell window.

1. Check the service (Windows PowerShell, as Administrator):

   ```powershell
   $ErrorActionPreference = 'Stop'
   Get-Service -Name 'Algorand Node'
   ```

2. Download the NodeUp release and compare its SHA-256 with the line in `SHA256SUMS` (Windows PowerShell, as Administrator). Use GnuPG to check `SHA256SUMS.asc` with the [NodeUp release key](../REFERENCE.md#signing-keys).

   ```powershell
   $v = '0.5.14'
   $base = "https://github.com/AlgoNode/nodely-updater/releases/download/v$v"
   Set-Location (New-Item -ItemType Directory -Force -Path (Join-Path $env:TEMP 'nodeup-release'))
   Invoke-WebRequest -UseBasicParsing "$base/nodely-updater-$v.tar.gz" -OutFile "nodely-updater-$v.tar.gz"
   Invoke-WebRequest -UseBasicParsing "$base/SHA256SUMS" -OutFile SHA256SUMS
   Invoke-WebRequest -UseBasicParsing "$base/SHA256SUMS.asc" -OutFile SHA256SUMS.asc
   (Get-FileHash "nodely-updater-$v.tar.gz" -Algorithm SHA256).Hash.ToLower()
   Get-Content SHA256SUMS
   tar.exe -xzf "nodely-updater-$v.tar.gz"
   Set-Location "nodely-updater-$v"
   ```

3. Create the folders and copy the scripts (Windows PowerShell, as Administrator). These commands are for a fresh installation; if the folders already exist, use the install command to reinstall. The script folder inherits the protected Program Files permissions. The profile folder is limited to SYSTEM and Administrators.

   ```powershell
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

4. Set the gate values. These are the mainnet values the install command uses (Windows PowerShell, as Administrator):

   ```powershell
   $appId = 3814814814
   $creator = 'BYWHDDCKY5QTP3ZAKF4LIHICZXOP5LR6FBLDUJ4NQG6BQZZYITWVGSEKVA'
   $genesisHash = 'wGHE2Pwdvd7S12BL5FaOP20EGYesN73ktiC1qzkkit8='
   $mirror = 'https://nup.run/m'
   ```

   On testnet use `$appId = 781362887`, `$creator = 'COOP4HTKFJZCEZBDXCTCQBVIGOQXLBPNMBASVT3MYUCSDRZVYRVHFR6P2E'`, `$genesisHash = 'SGO1GKSzyE7IEPItTxCByw9x8FmnrCDexi9/cOUJOiI='` instead. The mirror stays the same.

5. Write and check the profile (Windows PowerShell, as Administrator). Keep the node's admin token in its data directory. Preview must show your node and your accounts.

   ```powershell
   $config = Join-Path $cfgDir 'node.json'
   $updater = Join-Path $scripts 'updater.ps1'
   $dataDir = Join-Path $env:ProgramData 'func\algorand'
   $json = & powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $updater configure -DataDir $dataDir `
     -StateDir "$cfgDir\state" -AppId $appId -Creator $creator -GenesisHash $genesisHash -Mirror $mirror
   if ($LASTEXITCODE) { throw 'Configuration failed' }
   $json | Set-Content -Encoding UTF8 -LiteralPath $config
   & powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $updater preview $config
   if ($LASTEXITCODE) { throw 'Preview failed' }
   ```

   For a relocated FUNC installation, set `$env:FUNC_DATA_DIR` to its physical root before `configure`, and pass the actual node directory as `-DataDir`.

6. Register the task (Windows PowerShell, as Administrator). If the node has no grant yet, follow the prompts: choose the delegate, back up B and verify its address, enter the last round of the grant, type `yes`, and send the payment from A. Registration checks tools with the machine PATH, as the SYSTEM job will.

   ```powershell
   $register = Join-Path $scripts 'examples\windows\register.ps1'
   & powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $register -Updater $updater -Config $config -RemoteSigned
   ```

   `-ExecutionPolicy RemoteSigned` lets this window run the scripts under the default policy. The `-RemoteSigned` switch at the end does the same for the SYSTEM task; the installer always uses it.

More on the task settings and relocated installations: [SCHEDULING.md](../SCHEDULING.md).

## Check that it runs

1. See the task's last and next run (Windows PowerShell, as Administrator):

   ```powershell
   Get-ScheduledTaskInfo -TaskName 'Nodely Algorand Updater' | Select-Object LastRunTime,LastTaskResult,NextRunTime
   ```

2. Read the last polls. The log appears after the first poll (Windows PowerShell, as Administrator):

   ```powershell
   Get-Content -LiteralPath "$env:ProgramData\Nodely Updater\updater.log" -Tail 40
   ```

3. Read the result of the last poll (Windows PowerShell, as Administrator):

   ```powershell
   Get-Content -LiteralPath "$env:ProgramData\Nodely Updater\state\last-poll.json"
   ```

A healthy node looks like this:

| Check | Healthy result |
|---|---|
| Task | `NextRunTime` is set; `LastTaskResult` is `0` (`267011` means it has not run yet) |
| Log | `No currently authorized release`, `Approved daemon already installed`, or `Release cached; outside booking window` |
| `last-poll.json` | `"outcome": "succeeded"` |

Remote progress needs Nodely telemetry on a mainnet or testnet node with a valid telemetry GUID. Without it you see progress only in `updater.log`. See [telemetry](../USER-GUIDE.md#telemetry).

## Change or remove the job

| Task | Command (Windows PowerShell, as Administrator) |
|---|---|
| Reinstall or update NodeUp | Run the [install command](#run-it) again. It replaces `C:\Program Files\Nodely Updater`. |
| Refresh the task after a script or profile change | `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\examples\windows\register.ps1' -Config "$env:ProgramData\Nodely Updater\node.json" -Refresh` (retains the registered policy) |
| Remove the task | `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\examples\windows\register.ps1' -Uninstall` |

The install command with `$env:NUP_OPTIONS='-Uninstall'` [removes the job and archives the installation](../REFERENCE.md#uninstall-nodeup). Revoke the grant first if you want to end it.

On the scheduler helper, `-Uninstall` removes only the task and saves an XML copy of it under `C:\Program Files\Nodely Updater\scheduler-backups`. Scripts, profile, state and log stay.

Removing the task does not end the grant: [revoke it](../USER-GUIDE.md#renew-revoke-or-refund-a-grant) separately.

## Next steps

- [Authorize upgrades (the grant)](../USER-GUIDE.md#authorize-upgrades-the-grant)
- [When a new release is approved (booking)](../USER-GUIDE.md#when-a-new-release-is-approved-booking)
- [Watch an upgrade](../USER-GUIDE.md#watch-an-upgrade)
- [Installer options](../REFERENCE.md#installer-options)
