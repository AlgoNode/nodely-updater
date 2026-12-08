# Install NodeUp on Ubuntu or Debian under WSL

This configuration runs the Linux updater inside WSL and uses Windows Task Scheduler to wake the distro and keep it running. The example assumes an Algorand DEB package managed by `algorand.service` in a systemd-enabled distro.

## Prepare the Linux installation

In the distro, complete **Prepare the host** and **Generate and check the profile** in the [Ubuntu and Debian guide](ubuntu-debian.md). Stop after a successful preview. The Windows task below provides the five-minute schedule. If you already installed the NodeUp systemd timer, remove it with `sudo /opt/nodely-updater/install-scheduler.sh --uninstall` before registering the Windows task. Keep the validator’s own service enabled at distro startup.

If your distro uses a standalone archive started by `goal`, use `--controller goal` when generating the profile, run the updater as the Linux data owner, and choose state and log paths writable by that user. The validator needs its own startup mechanism for a cold distro launch.

## Register from Windows

Open elevated Windows PowerShell **as the Windows account that owns the distro**. From the same trusted NodeUp release extracted on Windows, run the following. Substitute the exact distro name shown by the first command. Root is the Linux updater identity for the DEB example.

```powershell
wsl.exe --list --verbose
$distro = 'Ubuntu'
.\examples\windows\register-wsl.ps1 -Distribution $distro -LinuxUser root `
  -Updater /opt/nodely-updater/updater.sh -Config /etc/nodely-updater/node.json `
  -LogFile /var/log/nodely-updater.log
```

Registration runs preflight in the distro. Complete any delegation prompts. It registers the update task and starts a second task that keeps a foreground WSL session open.

## Verify the schedule

```powershell
$name = "Nodely Algorand Updater - $distro"
Get-ScheduledTask -TaskName $name,"$name - Keep running" | Select-Object TaskName,State
Get-ScheduledTaskInfo -TaskName $name
wsl.exe --list --running
wsl.exe -d $distro -u root -- tail -n 40 /var/log/nodely-updater.log
```

After the first scheduled poll, check the last run time and the Linux log. To refresh, repeat registration with `-Refresh`. To remove both tasks, use `.\examples\windows\register-wsl.ps1 -Uninstall -Distribution $distro`. Removing the keep-running task can allow the distro and validator to stop when the last client exits.

**Remote monitoring.** Without Nodely telemetry, you cannot monitor upgrade progress through Nodely. Provision the scoped updater token inside the distro’s private state directory before registration and enable Nodely telemetry for the selected algod with a valid GUID. The Linux log remains available. [Telemetry setup](../../OPERATIONS.md#upgrader-events-at-the-telemetry-proxy)
