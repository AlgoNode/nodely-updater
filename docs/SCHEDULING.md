# The five-minute job

NodeUp runs one poll every five minutes. Each poll checks the gate and, when a booked release is due, installs it.

**The one-line installers register this job for you.** Read this page only if you register, refresh or remove the job by hand, or want to know how it works. For the normal setup, start at the [README](../README.md).

## Summary

| Platform | Job name | Helper script | Runs as | Log |
|---|---|---|---|---|
| Linux (DEB, RPM, archive, Linux FUNC) and WSL with systemd | `nodely-updater.timer` + `nodely-updater.service` | `/opt/nodely-updater/install-scheduler.sh` | root; the data directory owner for an archive node with the `goal` controller | systemd journal: `journalctl -u nodely-updater.service` |
| WSL driven from Windows | `Nodely Algorand Updater - <distro>` and `Nodely Algorand Updater - <distro> - Keep running` | `examples\windows\register-wsl.ps1` (run on Windows) | the Windows account that owns the distro; inside WSL the Linux user you name | the `-LogFile` path inside the distro, for example `/var/log/nodely-updater.log` |
| macOS | LaunchDaemon `org.nodely.updater` | `/opt/nodely-updater/examples/launchd/register.sh` | root; the node owner for Homebrew, or for an archive node with the `goal` controller | `/var/log/nodely-updater.log` for root or `~/nodely-updater.log` for the node owner |
| Native Windows FUNC | task `Nodely Algorand Updater` | `C:\Program Files\Nodely Updater\examples\windows\register.ps1` | SYSTEM | `C:\ProgramData\Nodely Updater\updater.log` (the folder of the profile) |

For the files each job uses, see [Scheduler jobs and logs](REFERENCE.md#scheduler-jobs-and-logs).

How every helper registers a job:

```mermaid
flowchart TD
    A["Run the helper"] --> B{"Profile given?"}
    B -- no --> C["select-node picks the profile"]
    B -- yes --> D
    C --> D["Preflight"]
    D --> E{"Live grant for this node?"}
    E -- "no, in a terminal" --> F["Enrollment: owner pays, grant settles"]
    E -- yes --> T{"In a terminal?"}
    T -- yes --> G["Telemetry choice"]
    T -- no --> H
    F --> G
    E -- "no, unattended" --> X["Stop. No job registered"]
    G --> H["Write and start the job"]
    H --> I["First install only: send an Installed event"]
```

## Rules for every platform

**One scheduler per installation**

- Run exactly one scheduler for each NodeUp installation. For example, do not run both the systemd timer and the Windows tasks for one WSL node.
- Two polls never run at once. A second poll on the same state directory stops with `another poll is running`.
- The installers manage one standard job. For multiple nodes, configure each by hand and use [named schedulers](#named-schedulers).

**File ownership**

- The interpreter, the scripts, `release-sources.json`, `lib/contract-pins.json`, the profile, the node manager and all their parent folders must be writable only by trusted administrators or the dedicated installation owner.
- When the job runs as root, every privileged path must be owned by root and must not be a symbolic link or writable by group or others. Otherwise the run stops with `untrusted privileged path owner` or `writable privileged path`.
- When the job runs as the node owner (archive node with `goal`), the profile must be owned by that account and have mode `0600`.
- A privileged job must use an administrator-owned copy of NodeKit.
- Use absolute paths everywhere.
- Keep the node's local admin token inside the node data directory. Only the job account needs to read it.
- The state directory is private: owned by the job account, mode `0700`, and outside the node's data and binary folders. See [State directory](REFERENCE.md#state-directory).

**Finding the profile**

When you leave out the profile path, the helper runs `select-node` and uses the profile it picks.

| Where it looks | Linux and macOS | Native Windows |
|---|---|---|
| Profile folders | `/etc/nodely-updater/`, `~/.config/nodely-updater/` (or `$XDG_CONFIG_HOME/nodely-updater/`) | `%ProgramData%\Nodely Updater\` |
| Other folders | the updater folder, the current folder, and for each running node its data folder, the parent of the data folder and its binary folder | the updater folder, the current folder, and for each running node its binary folder, data folder and the parent of the data folder |
| Existing job | the profile in an installed systemd service or launchd job | the profile in the `Nodely Algorand Updater` task |
| File patterns | `*.json`, `nodes/*.json`, `*/node.json` | `*.json`, `*\node.json`, `nodes\*.json` (FUNC profiles only) |

- It picks the only running node. If several run, it picks the only node whose accounts are online with the local voting and selection keys.
- A stopped node is never picked. A node whose participation data is stale or unreadable cannot break a tie.
- Identical copies of one profile count once. Two different profiles for the same node need your choice from a numbered list.
- Without a terminal, a choice it cannot make stops. Linux and macOS print `selection required; run interactively or supply the configuration explicitly`, Windows prints `Selection cancelled or invalid`. Pass the profile path instead.
- To see the selection without registering anything, run `updater.sh select-node` (Linux, macOS) or `updater.ps1 select-node` (Windows).
- If the node has no profile yet, create one with `configure`, using the data folder that `select-node` shows. See [Profile (node.json)](REFERENCE.md#profile-nodejson).
- The helper saves the chosen path in the job. Later polls use that path.

**Preflight**

Before it registers anything, each helper runs `scheduler-preflight` with the job's own `PATH`. On Linux, macOS and WSL it runs as the job account. On native Windows it runs in your elevated session, with the machine `PATH` that SYSTEM uses.

- It checks every tool the poll will use for this installation and controller, including package signature checks and key rotation for DEB and RPM.
- A missing tool stops registration and names the tool. `--force` does not change this.
- On Windows it checks the machine `PATH` in native Windows PowerShell, including `gpgv.exe` when the profile has a signing keyring or requires signatures.
- On WSL, `register-wsl.ps1` also checks its startup wrapper and that user `nobody` can run `/bin/sleep`.
- It checks the node layout and the automatic package update policy (see each platform below).

To repeat the checks without registering a job:

Linux and macOS

```sh
sudo /opt/nodely-updater/updater.sh scheduler-preflight /etc/nodely-updater/node.json
```

Native Windows (elevated Windows PowerShell)

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\updater.ps1' scheduler-preflight 'C:\ProgramData\Nodely Updater\node.json'
```

**What registration verifies on chain**

- The gate runs a program NodeUp knows: a legacy program pinned in `lib/contract-pins.json` with the pinned clear program, or an upgradable program whose `format` NodeUp knows, with its registry bound to this gate. See [contract programs](REFERENCE.md#contract-programs).
- A live grant covers the selected node:
  - Native node: every account whose local keys match its current on-chain registration has a grant to the same delegate (B), covering the full set of accounts.
  - Réti node: the current Réti validator owner has granted the delegate (B) authority over this node and its pools. The pool manager can be the delegate.
- A grant does not install anything by itself. The delegate (B) must still book each release. See [When a new release is approved (booking)](USER-GUIDE.md#when-a-new-release-is-approved-booking).
- Scheduler preflight and each new upgrade require a synced local node, even with mainnet recovery enabled.
- Without a live grant, registration stops with `no live delegation covers the selected node for gate <app>`.

**Enrollment (getting a grant during registration)**

If no grant exists and you run the helper in a terminal, it starts enrollment. The full flow is in [Authorize upgrades (the grant)](USER-GUIDE.md#authorize-upgrades-the-grant). In short:

1. The node must be synced. Enrollment uses the node's own AVM 13 `goal`.
2. Check the accounts it lists. Choose the delegate (B) or let it create one (back up B and verify its address), enter the last round of the grant, then type `yes` to accept the amount. When it resumes a saved request, it shows the saved B and expiry instead.
3. In Pera Wallet, pick the owner wallet (A) it names and scan the QR. It is one ordinary payment of the exact amount shown. Leave the note empty.
4. The escrow (D), a one-time program account, settles the grant on chain.

- The public request file stays next to the profile, named `<profile>.delegation-<hash>.json`. If you stop halfway, run the helper again and it resumes from that file.
- To enroll without registering a job, use the `enroll` command. See [Commands](REFERENCE.md#commands).
- Scheduled polls never send transactions. Only enrollment, booking and the revoke or refund commands do.

**Telemetry choice**

In a terminal, the helper then shows one checkbox: `Nodely telemetry (anonymous when newly enabled)`.

| Key | Action |
|---|---|
| Arrows or Tab | move |
| Space | tick or untick |
| Enter on **Apply choices** | save |
| Enter on **Cancel**, or `q` | stop registration |

- The box starts at the node's current setting.
- Ticking it turns on Nodely telemetry with an anonymous name. Leaving it unchanged keeps the current provider and name. Unticking it turns telemetry off.
- The change takes effect when the node next restarts.
- Upgrade events use a public token built into NodeUp. There is no token to set up.
- Without Nodely telemetry, preflight warns that remote upgrade monitoring is off. The local log still works. See [Telemetry](USER-GUIDE.md#telemetry).

Unattended registration (no terminal) keeps the existing profile, grant and telemetry setting. It never starts enrollment.

## Named schedulers

Use these options with the manual registration helpers after 0.5.8. Omit the instance name for the existing default job. Give each node a separate profile, data directory, binaries, state directory and log. On Linux and macOS, supply a [complete installation inventory](USER-GUIDE.md#advanced-setups).

Choose a name of 1–32 lowercase letters, digits or hyphens, starting with a letter. Keep the same name when refreshing and removing the job. For example, to manage `blue` alongside the default job, choose the row for your platform.

| Platform | Register | Refresh or remove |
|---|---|---|
| Linux | `sudo /opt/nodely-updater/install-scheduler.sh --instance blue /etc/nodely-updater/blue.json` | `sudo /opt/nodely-updater/install-scheduler.sh --instance blue --refresh` or replace `--refresh` with `--uninstall` |
| macOS | `sudo /opt/nodely-updater/examples/launchd/register.sh --instance blue --config /etc/nodely-updater/blue.json` | Use `--instance blue --refresh` or `--instance blue --uninstall`. A prepared plist needs the label `org.nodely.updater-blue` and its own log |
| Windows FUNC | Add `-Instance blue -Config PATH` to the registration command | Add `-Refresh` to the original command, or run the same helper with `-Instance blue -Uninstall` |
| Windows scheduler for WSL | Add `-Instance blue -Config PATH` to the registration command and choose a distinct `-LogFile` | Add `-Refresh` to the original command, or run the helper with `-Distribution DISTRO -Instance blue -Uninstall` |

Linux creates `nodely-updater-blue.timer` and `nodely-updater-blue.service`. macOS creates `org.nodely.updater-blue`. Windows adds ` (blue)` to the task name and WSL gives each instance its own keep-running task. Naming a Windows scheduler leaves the native FUNC service requirement unchanged. Do not schedule the same validator twice. Remove any named schedulers sharing the standard installation before using the one-line installer to replace or remove its scripts.

## Linux and WSL with systemd

Use this for DEB, RPM, archive and Linux FUNC nodes, and for a WSL distro where systemd runs. You need root, a running systemd and systemd 247 or newer (for `FixedRandomDelay`).

| Setting | Value |
|---|---|
| Units | `/etc/systemd/system/nodely-updater.service`, `/etc/systemd/system/nodely-updater.timer` |
| Schedule | every five minutes, plus a fixed delay of up to 290 seconds that is stable for each host |
| Missed runs | a run missed while the host was off starts after boot (`Persistent=true`) |
| Time limit | 45 minutes, or the profile's `health_timeout` plus 35 minutes if that is longer |
| `goal` controller | adds `KillMode=process`, so the node started by `goal` keeps running after the job ends |
| Saved copy for refresh | `/var/lib/nodely-updater-scheduler/` |

### Register

1. Put the scripts, including `examples/systemd/`, in `/opt/nodely-updater` and a checked profile in `/etc/nodely-updater/node.json`, all owned by root. See [Install NodeUp on Ubuntu or Debian](install/ubuntu-debian.md).

2. Register the job in an interactive terminal (Linux):

   ```sh
   sudo /opt/nodely-updater/install-scheduler.sh /etc/nodely-updater/node.json
   ```

   Leave out the profile path to let `select-node` choose it.

3. Check the timer and the last polls (Linux):

   ```sh
   systemctl list-timers --all nodely-updater.timer
   sudo journalctl -u nodely-updater.service -n 40
   ```

Who runs the job:

| Node | Controller | Job account |
|---|---|---|
| DEB, RPM, Linux FUNC | systemd | root |
| Archive | systemd | root |
| Archive | `goal` | the owner of the data directory |

For an official package owned by the `algorand` service account with the `goal` controller, the job runs as root. It uses `runuser` to run `goal` as `algorand`, and root for the package install.

### Automatic package updates

Registration reads the distro's automatic update setup:

- APT: the effective periodic unattended-upgrade policy and whether `algorand` is excluded.
- DNF: the standard automatic update timers and their apply setting.

| Situation | Result |
|---|---|
| Download-only timer | allowed. It does not install algod |
| A job that can install `algorand`, or its scope is unclear | registration refuses |
| Same, with `--force` | registers with the warning `Forced scheduler registration: <reason>. Apply will still refuse this conflict.` |
| Package transaction running | registration and polls refuse |

- `--force` (or `-Force` for `register-wsl.ps1`) only affects registration. Each poll still refuses the conflict.
- Your own scripts or a manual package command can still run after preflight. Remove such overlaps before you turn on the timer.

### Refresh, remove, force

| Task | Command (Linux) | What happens |
|---|---|---|
| Refresh after you update the scripts or change `health_timeout` | `sudo /opt/nodely-updater/install-scheduler.sh --refresh` | Rebuilds the units for the saved profile. Your edits to the units are merged in. A conflict stops before either file is replaced. Drop-ins stay in place. Restarts the timer |
| Adopt an older standard install | `sudo /opt/nodely-updater/install-scheduler.sh --refresh /etc/nodely-updater/node.json` | Takes over units that run this updater and profile |
| Remove the job | `sudo /opt/nodely-updater/install-scheduler.sh --uninstall` | Stops the timer and deletes both units. Units you changed are saved next to the original as `<unit>.saved.XXXXXXXX` |
| Register despite an automatic update conflict | `sudo /opt/nodely-updater/install-scheduler.sh /etc/nodely-updater/node.json --force` | See the table above |

- `--uninstall` takes no other arguments. A running poll keeps its timer enabled. Retry once the poll finishes.
- Removing the job leaves the scripts, the profile and the state directory in place. See [Update or remove NodeUp](USER-GUIDE.md#update-or-remove-nodeup).
- A new install over different, unmanaged units stops with `existing nodely-updater.service differs; use --refresh for a previous standard installation`.
- If you write your own unit for the `goal` controller, add `KillMode=process`. The poll refuses to run without it. `examples/systemd/goal-controller.conf` is a drop-in with that line.

### WSL with the in-distro timer

- The in-distro timer runs only while the distro runs. Windows stops a distro when its last client exits.
- To keep the distro up and wake it on schedule, use the Windows tasks in the next section instead. Use one or the other, not both.
- Remove an existing timer before you register the Windows tasks (WSL):

  ```sh
  sudo /opt/nodely-updater/install-scheduler.sh --uninstall
  ```

- Without systemd in the distro, set `--controller goal` in the profile for a standalone node whose own startup is already set up.
- [Microsoft WSL systemd documentation](https://learn.microsoft.com/windows/wsl/systemd)

### WSL with Windows Task Scheduler

`register-wsl.ps1` creates two tasks under the Windows account that owns the distro:

| Task | What it does | Triggers |
|---|---|---|
| `Nodely Algorand Updater - <distro>` | runs `examples/windows/wsl-apply.sh` inside the distro, which runs `updater.sh apply` | every five minutes, first run 1 to 290 seconds after registration |
| `Nodely Algorand Updater - <distro> - Keep running` | keeps a WSL client open as Linux user `nobody` (`/bin/sleep infinity`), so the distro and the validator stay up | at Windows startup and on the poll schedule; started right after registration |

- Both tasks run whether or not you are logged on, start late if a run was missed, ignore a second start while one runs, and may run on battery.
- The poll task restarts up to three times, one minute apart. Its time limit is the same as for systemd.

1. In the distro, finish the Linux install and stop after a successful preview. See [Install NodeUp on Ubuntu or Debian under WSL](install/wsl.md).

2. Find the exact distro name (Windows PowerShell):

   ```powershell
   wsl.exe --list --verbose
   ```

3. Open Windows PowerShell as Administrator, as the Windows account that owns the distro. From the NodeUp release folder, register both tasks (Windows PowerShell, as Administrator):

   ```powershell
   .\examples\windows\register-wsl.ps1 -Distribution Ubuntu -LinuxUser root `
     -Updater /opt/nodely-updater/updater.sh -Config /etc/nodely-updater/node.json `
     -LogFile /var/log/nodely-updater.log
   ```

   Preflight and enrollment run inside the distro. Leave out `-Config` to let `select-node` choose the profile. `examples/windows/wsl-apply.sh` must sit under the Linux updater folder.

4. Check the tasks and the log (Windows PowerShell):

   ```powershell
   $name = 'Nodely Algorand Updater - Ubuntu'
   Get-ScheduledTask -TaskName $name,"$name - Keep running" | Select-Object TaskName,State
   Get-ScheduledTaskInfo -TaskName $name
   wsl.exe --list --running
   wsl.exe -d Ubuntu -u root -- tail -n 40 /var/log/nodely-updater.log
   ```

   `wsl.exe --list --running` shows the distro state without waking it.

Choose the Linux user:

| Node in the distro | `-LinuxUser` |
|---|---|
| Official package owned by the `algorand` account | `root` |
| Standalone archive | the Linux user that owns the node, with a state folder and log it can write |

What `wsl-apply.sh` does on a cold start:

- It waits up to two minutes for the node's process, port and local `/health` answer.
- If an interrupted upgrade left a journal (`transaction.json` in the state directory), it starts `apply` at once, so recovery can restart a stopped node.
- All grant, booking and sync checks still run in the updater. A node that just started must catch up before a poll can upgrade it.
- The log written with `--log-file` rotates at 1 MiB to `<log>.1`.

| Task | Command (Windows PowerShell) | What happens |
|---|---|---|
| Refresh | the original command plus `-Refresh` | Keeps your triggers, account and settings. Raises a time limit that is too short. Stops if the task runs a different installation |
| Remove | `.\examples\windows\register-wsl.ps1 -Uninstall -Distribution Ubuntu` | Removes both tasks. Each is first exported as XML to `%LOCALAPPDATA%\Nodely Updater\Scheduler Backups`, and the path is printed |
| Register despite an automatic update conflict | the original command plus `-Force` | Passes `--force` to the Linux preflight |

- A second registration for the same distro stops with `A scheduled task already exists for <distro>`. Use `-Refresh`.
- Remove stops with `Retry after the current apply finishes` while a poll runs. Both tasks stay registered. Run it again when the poll ends.
- After removal nothing keeps the distro running. Provide another way if the validator must stay up between your sessions.

To build the poll task by hand instead, create a task under the Windows account that registered the distro:

| Field | Value |
|---|---|
| Trigger | repeat every five minutes indefinitely, starting at a random offset within five minutes |
| Settings | "Run task as soon as possible after a scheduled start is missed"; "Run whether user is logged on or not" if right for that account |
| Program | `C:\Windows\System32\wsl.exe` |
| Arguments | `--distribution Ubuntu --user root --exec /bin/bash /opt/nodely-updater/examples/windows/wsl-apply.sh /opt/nodely-updater/updater.sh /etc/nodely-updater/node.json /var/log/nodely-updater.log` |

Quote paths with spaces. You also need a way to keep the distro running, as the keep-running task does.

Tested: on a Windows 11 host, WSL nodes kept the same process after a scheduled no-op poll and 70 seconds without interactive clients. See [the Windows results](../tests/results/windows-x64-2026-12-05.txt) and [Validation](TESTING.md).

## macOS launchd

| Setting | Value |
|---|---|
| Job | system LaunchDaemon `org.nodely.updater`, file `/Library/LaunchDaemons/org.nodely.updater.plist` |
| Template | [`examples/launchd/org.nodely.updater.plist`](../examples/launchd/org.nodely.updater.plist) |
| Schedule | at load and at minutes 0, 5, 10 ... 55. The poll then waits a stable delay of up to 290 seconds for this host and profile (`--splay 290`) |
| Missed runs | launchd runs missed calendar triggers once after wake |
| `AbandonProcessGroup` | on. Keep it on with the `goal` controller, so launchd leaves the restarted node running |
| Log | `/var/log/nodely-updater.log` for root, `~/nodely-updater.log` for the node owner |
| Saved copy for refresh | `/Library/Application Support/Nodely Updater/scheduler/base.plist` |

### Register

1. Put the scripts in `/opt/nodely-updater` and a checked profile in `/etc/nodely-updater/node.json`. See [Install NodeUp on macOS](install/macos.md).

2. Register the job in an interactive terminal (macOS):

   ```sh
   sudo /opt/nodely-updater/examples/launchd/register.sh
   ```

   The helper builds the job from the template and the profile `select-node` picks. If a job for that profile is already installed, it reuses it.

3. Check the job and the log (macOS):

   ```sh
   sudo launchctl print system/org.nodely.updater
   sudo tail -n 40 /var/log/nodely-updater.log
   ```

Who runs the job:

| Node | Job account | What the helper sets |
|---|---|---|
| FUNC and other root-run nodes | root | system Bash, root-owned scripts and tools, `PATH=/usr/bin:/bin:/usr/sbin:/sbin` plus the folder of `jq` if needed |
| Homebrew | the Homebrew and node owner | `UserName`, `HOME` of that account, the Homebrew `bin` folder in `PATH` |
| Archive with the `goal` controller | the node data owner | `UserName` and `HOME` of that account |

- Use a system LaunchDaemon. In testing, a user LaunchAgent started over SSH never fired on its schedule. The system LaunchDaemon ran two polls exactly 300 seconds apart. See [the macOS results](../tests/results/macos-arm64-2026-12-06.md).
- Keep user-owned Homebrew folders out of the `PATH` of a root job.
- Apple Silicon Homebrew usually lives in `/opt/homebrew`, Intel Homebrew in `/usr/local`. A Homebrew prefix the helper cannot detect stops with `use a prepared plist for a custom Homebrew PATH`.
- When the job runs as a non-root account, give it a log file and a private state folder it can write.
- The current template passes `--log-file`. NodeUp rotates the log to `.1` at 1 MiB. Root jobs use `/var/log/nodely-updater.log`. For non-root jobs look in the scheduled account’s home directory for `nodely-updater.log`. A named job adds its instance before the extension, for example `nodely-updater-blue.log`.

### Permissions for a non-root job

| Controller | What the job account needs |
|---|---|
| `launchd` | passwordless sudo for exactly `/bin/launchctl bootout system/LABEL` and `/bin/launchctl bootstrap system /Library/LaunchDaemons/LABEL.plist`, with your node's real label |
| NodeKit | NodeKit service commands that run without a prompt as that account |
| `goal` | nothing extra |

- Limit sudo to these launchctl commands. The macOS one-line installer writes such a rule to `/etc/sudoers.d/nodely-updater`.

### Custom job file

For custom settings, prepare your own plist and pass it to the helper.

1. Copy the template to a root-owned path, for example `/Library/Application Support/Nodely Updater/prepared.plist`.
2. Replace the fourth `ProgramArguments` string (`/etc/nodely-updater/node.json`, the one after `apply`; PlistBuddy index 3) with the absolute profile path. Set `UserName`, `EnvironmentVariables.HOME`, `EnvironmentVariables.PATH` and the path after `--log-file` (index 7) for the job account. The log directory must be writable by that account. Change array entries with `/usr/libexec/PlistBuddy -c 'Set :ProgramArguments:7 PATH'`: on macOS 26 `plutil -replace ProgramArguments.7` inserts a ninth argument, and the job then exits with its usage text on every run. The job keeps exactly eight arguments.
3. Register it (macOS):

   ```sh
   sudo /opt/nodely-updater/examples/launchd/register.sh '/Library/Application Support/Nodely Updater/prepared.plist'
   ```

The helper checks the label, the updater path, the `apply` action, the profile and the job account before it loads the file.

### Refresh, remove, force

| Task | Command (macOS) | What happens |
|---|---|---|
| Refresh with the current template | `sudo /opt/nodely-updater/examples/launchd/register.sh --refresh` | Merges your plist edits key by key. A conflicting key stops the refresh |
| Refresh with a prepared plist | `sudo /opt/nodely-updater/examples/launchd/register.sh --refresh /absolute/path/prepared.plist` | Same, using your file |
| Remove the job | `sudo /opt/nodely-updater/examples/launchd/register.sh --uninstall` | Unloads and deletes the job. A changed plist is saved next to its old path |
| Register despite an automatic update conflict | `sudo /opt/nodely-updater/examples/launchd/register.sh --force` | Registers with a warning. Each poll still refuses the conflict |

- Refresh and remove stop while a poll runs (`retry after the current apply finishes`). Run them again later.
- A Homebrew autoupdate job that upgrades packages blocks registration. One that only updates package lists passes.
- Removing the job leaves the scripts, profile, state, log and sudo rule in place.
- [Apple guide to scheduled jobs](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/ScheduledJobs.html)

## Native Windows FUNC

| Setting | Value |
|---|---|
| Task | `Nodely Algorand Updater`, account SYSTEM, highest privileges |
| Schedule | every five minutes. The first run is 1 to 290 seconds after registration, chosen once |
| Missed runs | start when available |
| Overlap | a second start while one runs is ignored |
| Time limit | 45 minutes, or the profile's `health_timeout` plus 35 minutes if that is longer |
| Command | `powershell.exe -NoProfile -NonInteractive -File "<updater.ps1>" apply "<profile>" -LogFile "<profile folder>\updater.log"` |
| Log | `updater.log` next to the profile, rotated at 1 MB to `updater.log.1` |

### Files and permissions

- Use the system Windows PowerShell 5.1, 64-bit.
- Put `updater.ps1`, `release-sources.json`, `lib\`, `examples\` and `contract\delegation\escrow.teal` in `C:\Program Files\Nodely Updater`, keeping the folder structure.
- Put the profile in a new, dedicated folder, `C:\ProgramData\Nodely Updater`, with access only for SYSTEM and Administrators. Use a new subfolder such as `C:\ProgramData\Nodely Updater\state` for `-StateDir`.
- Registration and every elevated run check the owner and write access of the scripts, libraries, pins, policy and profile, and of all their parent folders. Read access for others is allowed.
- Every such path must be a local NTFS path, owned by SYSTEM, Administrators or TrustedInstaller, and must not be a reparse point.
- [Install NodeUp for native Windows FUNC](install/windows-func.md) has the commands that copy the files, protect the folders and write the profile.

### Register

1. Check the profile (elevated Windows PowerShell):

   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\updater.ps1' check 'C:\ProgramData\Nodely Updater\node.json'
   if ($LASTEXITCODE -ne 0) { throw 'Updater check failed' }
   ```

2. Register the task (elevated Windows PowerShell):

   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\examples\windows\register.ps1' -Updater 'C:\Program Files\Nodely Updater\updater.ps1' -Config 'C:\ProgramData\Nodely Updater\node.json'
   ```

   Leave out `-Config` to let `select-node` choose the profile. `-Updater` defaults to the path above.

3. Check the task and, after the first poll, the log (Windows PowerShell):

   ```powershell
   Get-ScheduledTaskInfo -TaskName 'Nodely Algorand Updater'
   Get-Content -LiteralPath 'C:\ProgramData\Nodely Updater\updater.log' -Tail 40
   ```

Before the first live upgrade:

- Check that SYSTEM can read the node's admin token, read the NodeUp files and stop and start the FUNC service.
- Try the first live upgrade on a test node.

### Execution policy

- If the effective PowerShell execution policy for SYSTEM is `Restricted`, add `-RemoteSigned` to `register.ps1`. The task then runs with `-ExecutionPolicy RemoteSigned` for the locally installed scripts.
- The one-line installer registers with `-RemoteSigned`.
- A domain Group Policy overrides this setting.

### Moved FUNC installations

1. Set `$env:FUNC_DATA_DIR` to the real FUNC root before you run `configure`.
2. Pass the real node folder to `-DataDir`.

- FUNC 5.5.4 starts `algod.exe` from `%ProgramData%\func\bin`. When the whole installation has moved, that default root can be an NTFS junction to the real root. Protect both paths from untrusted writers.
- If the data path contains spaces, check that the running node's command line has a quoted `-d` argument.
- The updater checks the running executable, the service parent and the API listener before it accepts the layout. Tested in [the Windows results](../tests/results/windows-x64-2026-12-05.txt).

### Refresh and remove

| Task | Command (elevated Windows PowerShell) | What happens |
|---|---|---|
| Refresh | the original `register.ps1` command plus `-Refresh` | Keeps your triggers, account and settings. Raises a time limit that is too short. Stops with `Existing action differs from the selected installation` if the task runs a different command |
| Remove | `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\examples\windows\register.ps1' -Uninstall` | Exports the task as XML to `C:\Program Files\Nodely Updater\scheduler-backups\`, prints the path, then deletes the task |

- Refresh retains the existing task’s process-scoped `RemoteSigned` policy when you omit `-RemoteSigned`.
- Add `-Updater <path to updater.ps1>` to `-Uninstall` if NodeUp is not in `C:\Program Files\Nodely Updater`.
- Remove stops while a poll runs (`Retry after the current apply finishes`). It also refuses a task it did not create (`Unmanaged scheduled task`).
- `register.ps1` has no force option. A FUNC node must have its own automatic updates set to manual or notify.
- Removing the task leaves the scripts, profile, state and log in place.

## Failure notifications

This applies to systemd only (Linux, and WSL with the in-distro timer). No helper installs it.

1. Copy the alert unit (Linux):

   ```sh
   sudo install -m 644 /opt/nodely-updater/examples/systemd/nodely-updater-alert@.service /etc/systemd/system/
   ```

2. Open a drop-in for the updater service (Linux):

   ```sh
   sudo systemctl edit nodely-updater.service
   ```

   Enter these lines and save:

   ```ini
   [Unit]
   OnFailure=nodely-updater-alert@%n.service
   ```

3. Reload systemd (Linux):

   ```sh
   sudo systemctl daemon-reload
   ```

- The example unit runs `wall`, which only reaches operators who are logged in. On an unattended host, replace its `ExecStart=` with your own monitored notification command.
- Drop-ins survive `install-scheduler.sh --refresh`.
- Do not lower the service's `TimeoutStartSec`. It must stay longer than the profile's health check plus download and install time.

