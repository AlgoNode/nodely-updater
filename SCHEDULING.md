# Installing the five-minute job

Interactive registration shows authorization and telemetry together. Each native account owner, or the Réti validator owner, grants the delegate authority for the selected node. The delegate signs a booking for each release. The Nodely telemetry checkbox starts at the selected node’s current setting. Enabling it sets an anonymous name. Leaving it alone preserves the current provider and name. Use the arrow keys or Tab to move, Space to toggle telemetry, and Enter on **Apply choices** or **Cancel**. Telemetry changes take effect at the daemon’s next restart. Updater events use the separate scoped token. Unattended registration uses the existing profile and settings.

Run one scheduler per installation. The interpreter, scripts, release whitelist, configuration, node manager and all their parent directories must be writable only by trusted administrators or the dedicated installation owner. A privileged scheduled job must use an administrator-owned copy of NodeKit. Use absolute paths throughout. Keep the local admin token inside the node data directory. Restrict its read access to the scheduled identity.

With an existing NodeUp configuration, omit its path at registration. Discovery lists local `algod` processes, data directories, and participation accounts. It selects the sole running node, or the sole node with a current online registration matching its local voting and selection keys. If multiple nodes remain plausible, choose a numbered profile. A stopped node is ineligible. An inaccessible or stale participation snapshot cannot break a tie. Byte-identical profile copies count once. Distinct profiles for the selected daemon require a choice. Registration saves the selected path for subsequent polls.

On Unix, save profiles in `/etc/nodely-updater/` or `~/.config/nodely-updater/` (also honors `XDG_CONFIG_HOME`). On native Windows use `%ProgramData%\Nodely Updater\`. Discovery also checks the working directory, the updater directory and directories next to the running node. If the node lacks a deployment profile, generate one with `configure` using the displayed data directory and your deployment details. An explicit configuration path still works for custom locations. On Unix, `updater.sh select-node` shows the selection without registering a job.

Registration checks the tools the scheduled updater will use for the selected installation and controller, including package signature verification and key rotation for DEB/RPM. A missing executable stops registration and names the tool, even with `--force`. The systemd and launchd helpers check the job’s PATH as its configured user. Windows FUNC checks the machine PATH in native Windows PowerShell, including `gpgv.exe` when a signing keyring is configured or a signature is required. WSL also checks its startup wrapper and keep-running command. To repeat the runtime checks manually, use `updater.sh scheduler-preflight /absolute/path/to/node.json` or `updater.ps1 scheduler-preflight C:\path\to\node.json`.

Scheduler registration verifies the pinned upgrade gate and a live, node-scoped grant. On native nodes, every parent whose local keys match its current on-chain registration must grant the same delegate authority over the complete set. For Réti, the current validator owner authorizes the selected node and its assigned pools. A manager can act as delegate with that grant. Each release still requires its own booking. In optional recovery mode, both configured RPCs must agree on enrollment.

Interactive enrollment uses a synchronized local node and its AVM 13 `goal`. Review the selected accounts, the delegate address and expiry. Confirm the amount, then select the displayed sender in Pera and scan the QR for the exact payment. Leave the note empty. Keep the public request file beside the profile. A repeated installation can resume it after interruption. The node’s signer is the constrained escrow LogicSig during settlement. Five-minute scheduled runs remain read-only. [Funding, expiry and refund](OPERATIONS.md#authorize-away-from-the-node)

## Linux and WSL with systemd

For a packaged or FUNC service, provision the files as root. The following commands assume /opt and /etc already contain the scripts and validated configuration from the quick start.

```sh
sudo /opt/nodely-updater/install-scheduler.sh
systemctl list-timers nodely-updater.timer
journalctl -u nodely-updater.service -n 40
```

The timer assigns a stable delay of up to 290 seconds per host. Use systemd 247 or newer for `FixedRandomDelay`.

Install the checkout's `examples/systemd` directory alongside the installer. It selects the archive owner for a standalone archive and installs `KillMode=process` for goal. Run `sudo /opt/nodely-updater/install-scheduler.sh --refresh` after updating the scripts or changing the profile's health timeout. The installer stores its baseline under `/var/lib/nodely-updater-scheduler`, merges nonoverlapping unit edits and reports a conflict before replacing either file. Systemd drop-ins remain in place. To adopt a matching older standard install, use `--refresh /absolute/path/to/node.json`. To remove the timer and service, use `--uninstall`. Modified units are saved alongside their original paths. The generated job allows at least 45 minutes and extends its timeout to accommodate the configured health check plus 35 minutes for setup and installation. A private state directory, mode 0700, must be outside the installation. Use one system timer per configured installation. The standard installer owns the single name `nodely-updater.timer`.

Registration checks the effective APT periodic policy and package exclusion, or the standard DNF automatic timers and apply settings. An active install policy or uncertain package scope refuses registration. To register despite that policy, append `--force` (WSL registration accepts `-Force`). This option applies only to registration. A running package transaction still refuses installation, and subsequent polls still refuse an unresolved conflict. A download-only timer does not install algod. Independently scheduled custom scripts and a manual package command can still run after a preflight snapshot. Remove those overlaps before enabling the timer.


WSL uses the Linux adapter inside the distro. An in-distro timer runs when WSL is running. To wake a stopped distro, use Windows Task Scheduler under **the Windows account that registered that distro**. Choose a random offset within the five-minute interval for this installation and create a trigger repeating every five minutes indefinitely, with “Run task as soon as possible after a scheduled start is missed”. Choose “Run whether user is logged on or not” if appropriate for that account. Use this action for a packaged systemd node, quoting paths with spaces.

```text
Program     C:\Windows\System32\wsl.exe
Arguments   --distribution Ubuntu --user root --exec /bin/bash /opt/nodely-updater/examples/windows/wsl-apply.sh /opt/nodely-updater/updater.sh /etc/nodely-updater/node.json /var/log/nodely-updater.log
```

Install `examples/windows/wsl-apply.sh` with the Linux updater. On a cold start this wrapper waits up to two minutes for the configured daemon and its local HTTP listener. It hands control to `apply` immediately when a transaction journal exists, so recovery can restart a stopped daemon. All authorization and sync checks run inside the updater.

Use the installed distribution name from `wsl.exe --list --quiet`. For a standalone node, substitute its Linux user. If systemd is disabled, select `--controller goal` for a standalone daemon with its normal startup already configured. For an official Linux package owned by the algorand service account, schedule the updater as root. It uses `runuser` for `goal` service control and root for the exact package transaction. On a cold WSL start the local node needs time to sync before it can authorize upgrades. Use the Windows trigger or the in-distro timer as your regular scheduler. [Microsoft WSL systemd documentation](https://learn.microsoft.com/windows/wsl/systemd)

For continuous participation, use the registration script from an elevated PowerShell session under the Windows account that owns the distro. Keep the Linux helper in `examples/windows/wsl-apply.sh` under the updater’s installation root.

```powershell
.\examples\windows\register-wsl.ps1 -Distribution Ubuntu -LinuxUser root -Updater /opt/nodely-updater/updater.sh -LogFile /var/log/nodely-updater.log
```

The script registers a five-minute update task and a second task that keeps a foreground WSL client open as the Linux user `nobody`. The latter starts at registration and Windows startup. Use `wsl.exe --list --running` from Windows to check the distro without waking it. On the Windows 11 acceptance host the standalone validator kept its PID and advanced 27 rounds after its scheduled no-op and 70 seconds without interactive clients. [Windows acceptance results](tests/results/windows-x64-2026-12-05.txt)

## macOS launchd

Use [the launchd template](examples/launchd/org.nodely.updater.plist). Apple Silicon Homebrew commonly uses `/opt/homebrew`; Intel Homebrew commonly uses `/usr/local`.

For FUNC use the system Bash and root-owned scripts and utilities. Ensure jq is available on the configured PATH. Keep user-owned Homebrew directories out of a root job's PATH. Use a system LaunchDaemon. For Homebrew packages add its bin directory to PATH, and run the LaunchDaemon with `UserName` set to the Homebrew owner, set `HOME` to that account's actual home, and give it writable log and private state paths. With the launchd controller, grant that account passwordless sudo for `/bin/launchctl bootout system/LABEL` and `/bin/launchctl bootstrap system /Library/LaunchDaemons/LABEL.plist`, using the actual node service label. With NodeKit, verify its service commands can run noninteractively as that account. Scope any sudo permission to its specific launchctl service operations.

```sh
sudo /opt/nodely-updater/examples/launchd/register.sh
sudo launchctl print system/org.nodely.updater
```

Use `register.sh --refresh` to merge the current template with local plist edits, or supply an updated prepared plist after `--refresh`. Use `register.sh --uninstall` to unload and remove a managed job. A customized definition is saved beside its former path. The helper creates the job from the template and selected profile, or reuses the installed job if it targets that profile. To supply custom execution settings, pass an absolute path to a prepared root-owned plist. The helper checks the updater, configuration and execution account. A Homebrew autoupdate job configured to upgrade packages blocks registration. A metadata-only update job passes. Use `--force` to register despite an overlapping automatic upgrade. The runtime conflict check remains active.

Keep `AbandonProcessGroup` enabled when using the `goal` controller so launchd leaves the restarted daemon running. The example triggers at load and every five minutes. The updater waits a stable host-specific interval of up to 290 seconds before polling. launchd coalesces missed calendar triggers on wake. Check the configured log for the result. Provision the log file with the scheduled user's ownership and enable local log rotation. The physical Mac acceptance run observed two consecutive system LaunchDaemon polls 300 seconds apart. [Host results](tests/results/macos-arm64-2026-12-06.md) [Apple scheduling guide](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/ScheduledJobs.html)

## Native Windows FUNC

Use the system Windows PowerShell 5.1 and copy `updater.ps1`, `release-sources.json`, the `lib` directory and `contract/delegation/escrow.teal` (preserving the directory structure) into a protected machine directory such as `C:\Program Files\Nodely Updater`. Elevated execution and registration check the owner and effective write permissions of scripts, libraries, pins, policy and the selected profile, including their parent directories. Read access is allowed. Use a standard local NTFS path owned by SYSTEM, Administrators or TrustedInstaller. Create a **new dedicated** configuration directory from an elevated PowerShell. Use NTFS for staging. The following ACL grants SYSTEM and local Administrators control and protects child files by inheritance.

```powershell
$cfgDir = 'C:\ProgramData\Nodely Updater'
New-Item -ItemType Directory -Path $cfgDir -ErrorAction Stop
icacls $cfgDir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F'
icacls $cfgDir /setowner '*S-1-5-32-544'
```

Use a new child directory such as `$cfgDir\state` for `-StateDir`. In an elevated shell generate the configuration, check the command's exit status and save the JSON as UTF-8. Replace the values below with the deployment's values.

```powershell
$scripts = 'C:\Program Files\Nodely Updater'
$config = Join-Path $cfgDir 'node.json'
$json = & powershell.exe -NoProfile -File "$scripts\updater.ps1" configure -DataDir "$env:ProgramData\func\algorand" -StateDir "$cfgDir\state" -AppId $appId -Creator $creator -GenesisHash $genesisHash -Mirror $mirror
if ($LASTEXITCODE -ne 0) { throw 'Configuration check failed' }
$json | Set-Content -Encoding UTF8 -LiteralPath $config
& powershell.exe -NoProfile -File "$scripts\updater.ps1" check $config
if ($LASTEXITCODE -ne 0) { throw 'Updater check failed' }
.\examples\windows\register.ps1 -Updater "$scripts\updater.ps1"
Get-ScheduledTaskInfo -TaskName 'Nodely Algorand Updater'
```

For a relocated Windows FUNC installation, set `$env:FUNC_DATA_DIR` to the physical root before running `configure` and pass the actual node directory to `-DataDir`. FUNC 5.5.4 launches `algod.exe` through `%ProgramData%\func\bin`. When the whole installation has moved, that default root can be an NTFS directory junction pointing to the physical root. Protect both paths from untrusted writers. If the data path contains spaces, check the running daemon’s command line for a quoted `-d` argument. The updater verifies the running executable, service parent and API listener before accepting the layout. [Windows run evidence](tests/results/windows-x64-2026-12-05.txt)

The task uses SYSTEM, starts when a missed trigger becomes available and ignores overlapping invocations. It writes a rotating log beside its configuration. Verify the SYSTEM identity can read the local token, access the approved files and control the FUNC service. Test the first live update on a canary. If SYSTEM’s effective PowerShell execution policy is Restricted, pass `-RemoteSigned` to `register.ps1` for locally provisioned scripts. This selects RemoteSigned for the task process. Domain Group Policy takes precedence.

For a local failure notification, install `examples/systemd/nodely-updater-alert@.service` alongside the updater service and add `OnFailure=nodely-updater-alert@%n.service` in its `[Unit]` section. Reload systemd. The example uses `wall` to notify logged-in operators. Substitute your monitored notification command for unattended hosts. Keep the service start timeout longer than your configured health window plus staging time.

Use `-Refresh` with the original Windows or WSL registration arguments to retain the selected task's triggers, principal and settings and extend an insufficient execution timeout. An action that points to a different installation requires separate review. Use `register.ps1 -Uninstall -Updater <installed-updater.ps1>` for FUNC, or `register-wsl.ps1 -Uninstall -Distribution Ubuntu` for WSL. Both export the registered XML before removal and print its saved path. WSL removal includes the keep-running task. Provide another WSL lifetime mechanism if the validator should stay up between interactive sessions.
