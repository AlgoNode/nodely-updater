# Install NodeUp on Linux under WSL

> **Use this guide if** your validator runs inside a WSL2 Linux distribution on Windows.
> **Use another guide** for [native Windows FUNC](windows-func.md), [Ubuntu or Debian](ubuntu-debian.md) or [macOS](macos.md).

## Quick install (one line)

There is no one-line installer for WSL. Use the [manual installation](#manual-installation) below.

| Command | What it does under WSL |
|---|---|
| The Linux [install command](../../README.md#install-copy-and-paste) | Runs only in an Ubuntu or Debian distro with systemd. It installs the in-distro timer only, which runs only while the distro is running. It does not register the Windows tasks that keep the distro up. |
| The Windows install command | Not for WSL. It needs the native Windows **Algorand Node** FUNC service. |

The manual flow runs the Linux updater inside the distro and uses Windows Task Scheduler to wake the distro and keep it running:

```mermaid
flowchart LR
    TS["Windows Task Scheduler"] --> K["Keep running task<br/>at Windows startup"]
    TS --> U["Update task<br/>every five minutes"]
    K --> D["Distro and algod stay up"]
    U --> W["wsl-apply.sh in the distro"]
    W --> A["updater.sh apply"]
```

## What the installer does

There is no WSL installer. The registration script `examples\windows\register-wsl.ps1` does this:

1. Checks that it can run `wsl-apply.sh` and `/bin/sleep` in the distro.
2. Runs the updater's scheduler preflight in the distro. If the node has no grant yet, this runs the grant setup in your PowerShell window.
3. Registers the task **Nodely Algorand Updater - DISTRO**. Every five minutes it runs `wsl-apply.sh`, which waits up to two minutes for algod on a cold start, then runs `updater.sh apply`.
4. Registers and starts **Nodely Algorand Updater - DISTRO - Keep running**. It starts at Windows startup and keeps a WSL session open as the Linux user `nobody`, so the distro and the validator do not stop.

Both tasks run under the Windows account that registered them.

## Manual installation

WSL2 was tested only on December 4–5, before v0.5.0, with Ubuntu 24.04 (DEB), AlmaLinux 9 (RPM), a standalone archive and a Linux FUNC layout. No later release, v0.5.14 included, has been tested under WSL, and a full upgrade started from a cold Windows task is unverified ([test results](../TESTING.md#wsl2-on-the-windows-11-x64-host)). The steps below use a DEB node managed by `algorand.service` in a distro with systemd.

1. In the distro, do steps 1 to 7 of the [Ubuntu and Debian manual installation](ubuntu-debian.md#manual-installation). Stop after a clean preview. Skip the `dpkg-query` and APT steps if the node is not a DEB package.

2. If the NodeUp systemd timer is installed in the distro (for example by the Linux install command), remove it (Linux, in the distro):

   ```bash
   sudo /opt/nodely-updater/install-scheduler.sh --uninstall
   ```

3. Keep the validator's own service enabled at distro startup (Linux, in the distro):

   ```bash
   sudo systemctl enable algorand.service
   ```

4. On Windows, extract the same NodeUp release (see step 2 of the [Windows manual installation](windows-func.md#manual-installation)) and open Windows PowerShell **as Administrator, as the Windows account that owns the distro**. Go to the extracted release folder.

5. Find the exact distro name (Windows PowerShell, as Administrator):

   ```powershell
   wsl.exe --list --verbose
   ```

6. Register both tasks. Replace `Ubuntu` with your distro name. For a DEB node the Linux updater runs as `root` (Windows PowerShell, as Administrator):

   ```powershell
   $distro = 'Ubuntu'
   powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\examples\windows\register-wsl.ps1 -Distribution $distro -LinuxUser root `
     -Updater /opt/nodely-updater/updater.sh -Config /etc/nodely-updater/node.json `
     -LogFile /var/log/nodely-updater.log
   ```

   If the node has no grant yet, complete the prompts: choose the delegate, verify B in your signing wallet and type its address, enter the last round of the grant, type `yes`, and send the payment from A. A checkbox screen then sets Nodely telemetry, with or without a new grant: Space toggles, Enter on **Apply choices**.

### Standalone node without systemd

| Setting | Value |
|---|---|
| `configure` | `--controller goal` |
| `-LinuxUser` | the Linux account that owns the node data |
| State directory and `-LogFile` | paths that account can write |
| Node startup | the validator needs its own way to start when the distro starts cold |

More on WSL scheduling: [SCHEDULING.md](../SCHEDULING.md).

## Check that it runs

1. See both tasks (Windows PowerShell, as Administrator):

   ```powershell
   $distro = 'Ubuntu'   # your distro name from wsl.exe --list --verbose
   $name = "Nodely Algorand Updater - $distro"
   Get-ScheduledTask -TaskName $name,"$name - Keep running" | Select-Object TaskName,State
   Get-ScheduledTaskInfo -TaskName $name
   ```

2. Check that the distro is running, without waking it (Windows PowerShell, as Administrator):

   ```powershell
   wsl.exe --list --running
   ```

3. Read the last polls (Windows PowerShell, as Administrator):

   ```powershell
   wsl.exe -d $distro -u root -- tail -n 40 /var/log/nodely-updater.log
   ```

A healthy setup looks like this:

| Check | Healthy result |
|---|---|
| Keep-running task | `State` is `Running` |
| Update task | `NextRunTime` is set; `LastTaskResult` is `0` after the first poll |
| Distro | listed by `wsl.exe --list --running` |
| Log | `No currently authorized release`, `Approved daemon already installed`, or `Release cached; outside booking window` |

On a cold distro start the node needs time to sync before it can authorize an upgrade. Remote progress needs Nodely telemetry on a mainnet or testnet node with a valid telemetry GUID; the Linux log is always there ([telemetry](../USER-GUIDE.md#telemetry)).

## Change or remove the job

| Task | Command (Windows PowerShell, as Administrator, in the release folder) |
|---|---|
| Refresh both tasks | Repeat the registration command with `-Refresh` added |
| Register despite a package auto-install policy in the distro | Repeat the registration command with `-Force` added |
| Remove both tasks | `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\examples\windows\register-wsl.ps1 -Uninstall -Distribution $distro` |

In a new window, set `$distro` first. `-Uninstall` saves an XML copy of each task under `%LOCALAPPDATA%\Nodely Updater\Scheduler Backups`. Without the keep-running task, the distro and the validator can stop when the last WSL client exits. There is no full uninstall command: files in the distro stay, and the grant stays live until you [revoke it](../USER-GUIDE.md#renew-revoke-or-refund-a-grant).

## Next steps

- [Authorize upgrades (the grant)](../USER-GUIDE.md#authorize-upgrades-the-grant)
- [When a new release is approved (booking)](../USER-GUIDE.md#when-a-new-release-is-approved-booking)
- [Watch an upgrade](../USER-GUIDE.md#watch-an-upgrade)
- [Installer options](../REFERENCE.md#installer-options)
