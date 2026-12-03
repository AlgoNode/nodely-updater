# Installing the hourly job

Run one scheduler per installation. The interpreter, scripts, configuration, node manager and all their parent directories must be writable only by trusted administrators or the dedicated installation owner. A privileged scheduled job must use an administrator-owned copy of NodeKit. Use absolute paths throughout. Keep the local admin token inside the node data directory. Restrict its read access to the scheduled identity.

## Linux and WSL with systemd

For a packaged or FUNC service, provision the files as root. The following commands assume /opt and /etc already contain the scripts and validated configuration from the quick start.

```sh
sudo install -m 644 examples/systemd/nodely-updater.service /etc/systemd/system/
sudo install -m 644 examples/systemd/nodely-updater.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now nodely-updater.timer
systemctl list-timers nodely-updater.timer
journalctl -u nodely-updater.service -n 40
```

For a standalone archive owned by a non-root user, set `User=` in the service to its owner. Give that account a dedicated state directory, mode 0700, outside the binary and data trees. For an Algorand template service pass its actual unit name to `configure.py --controller systemd --unit algorand@NAME.service`. Multiple running nodes sharing a binary directory require coordinated maintenance.

WSL uses the Linux adapter inside the distro. An in-distro timer runs when WSL is running. To wake a stopped distro, use Windows Task Scheduler under **the Windows account that registered that distro**. Create a trigger repeating every hour indefinitely, with “Run task as soon as possible after a scheduled start is missed”. Choose “Run whether user is logged on or not” if appropriate for that account. Use this action for a packaged systemd node, quoting paths with spaces.

```text
Program     C:\Windows\System32\wsl.exe
Arguments   --distribution Ubuntu --user root --exec /usr/bin/python3 -EsB /opt/nodely-updater/updater.py apply /etc/nodely-updater/node.json --log-file /var/log/nodely-updater.log
```

Use the installed distribution name from `wsl.exe --list --quiet`. For a standalone node, substitute its Linux user. If systemd is disabled, select `--controller goal` for a standalone daemon with its normal startup already configured. For an official Linux package owned by the algorand service account, schedule the updater as root. It uses `runuser` for `goal` service control and root for the exact package transaction. On a cold WSL start the local node needs time to sync before it can authorize upgrades. Use the Windows trigger or the in-distro timer as your regular scheduler. [Microsoft WSL systemd documentation](https://learn.microsoft.com/windows/wsl/systemd)

## macOS launchd

Use [the launchd template](examples/launchd/org.nodely.updater.plist). Set the interpreter to the actual absolute path for the host. Apple Silicon Homebrew commonly uses `/opt/homebrew`; Intel Homebrew commonly uses `/usr/local`.

For FUNC use a root-owned interpreter and root-owned modules, such as a protected system-wide Python installation. Keep user-owned Homebrew directories out of a root job's PATH. Use a system LaunchDaemon. For Homebrew packages add its bin directory to PATH, select its Python interpreter, and run the LaunchDaemon with `UserName` set to the Homebrew owner, set `HOME` to that account's actual home, and give it writable log and private state paths. Verify NodeKit's service commands can run noninteractively as that account. Scope any sudo permission to its specific launchctl service operations.

```sh
plutil -lint org.nodely.updater.plist
sudo install -o root -g wheel -m 644 org.nodely.updater.plist /Library/LaunchDaemons/
sudo launchctl bootstrap system /Library/LaunchDaemons/org.nodely.updater.plist
sudo launchctl print system/org.nodely.updater
```

The example runs at load and on the hour. launchd coalesces missed calendar triggers on wake. Check the configured log for the result. Provision the log file with the scheduled user's ownership and enable local log rotation. Native macOS service activation remains a host-acceptance item. [Apple scheduling guide](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/ScheduledJobs.html)

## Native Windows FUNC

Use machine-wide Python 3.9+ with SSL support. Put the scripts in a protected machine directory such as `C:\Program Files\Nodely Updater`. Create a **new dedicated** configuration directory from an elevated PowerShell. Use NTFS for staging. The following ACL grants SYSTEM and local Administrators control and protects child files by inheritance.

```powershell
$cfgDir = 'C:\ProgramData\Nodely Updater'
New-Item -ItemType Directory -Path $cfgDir -ErrorAction Stop
icacls $cfgDir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F'
icacls $cfgDir /setowner '*S-1-5-32-544'
```

Use a new child directory such as `$cfgDir\state` for `--state-dir`. In an elevated shell generate the configuration, check the command's exit status and save the JSON as UTF-8. Replace the values below with the deployment's values.

```powershell
$python = 'C:\Program Files\Python313\python.exe'
$scripts = 'C:\Program Files\Nodely Updater'
$config = Join-Path $cfgDir 'node.json'
$json = & $python "$scripts\configure.py" --data-dir "$env:ProgramData\func\algorand" --state-dir "$cfgDir\state" --app-id $appId --creator $creator --genesis-hash $genesisHash --mirror $mirror
if ($LASTEXITCODE -ne 0) { throw 'Configuration check failed' }
$json | Set-Content -Encoding UTF8 -LiteralPath $config
& $python "$scripts\updater.py" check $config
if ($LASTEXITCODE -ne 0) { throw 'Updater check failed' }
.\examples\windows\register.ps1 -Python $python -Updater "$scripts\updater.py" -Config $config
Get-ScheduledTaskInfo -TaskName 'Nodely Algorand Updater'
```

The task uses SYSTEM, starts when a missed trigger becomes available and ignores overlapping invocations. It writes a rotating log beside its configuration. Verify the SYSTEM identity can read the local token, access the approved files and control the FUNC service. Test the first live update on a canary. Native Windows service and ACL behavior remain host-acceptance items.
