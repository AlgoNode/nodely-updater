# NodeUp reference

These tables cover NodeUp 0.5.8 and the changes in this checkout. The PowerShell `help` command, direct telemetry disable options, `configure` health timeout options and named schedulers require scripts newer than 0.5.8. For tasks, read the [user guide](USER-GUIDE.md). For admins, the guardian and release publishers, read [governance](GOVERNANCE.md).

Paths in the examples are the ones the one-line installers create:

| Item | Linux and macOS | Windows FUNC |
|---|---|---|
| Scripts | `/opt/nodely-updater` | `C:\Program Files\Nodely Updater` |
| Profile | `/etc/nodely-updater/node.json` | `%ProgramData%\Nodely Updater\node.json` |
| State directory | `/var/lib/nodely-updater` | `%ProgramData%\Nodely Updater\state` |

## Commands

Run `updater.sh` on Linux, macOS and WSL. Run `updater.ps1` in 64-bit Windows PowerShell 5.1 or newer. Where `node.json` is optional, NodeUp finds the profile of the running node and asks you to choose when more than one matches.

| Unix | Windows | What it does | Changes the node? |
|---|---|---|---|
| `updater.sh help` | `updater.ps1 help` | Prints usage | No |
| `updater.sh version` | `updater.ps1 version` | Prints the NodeUp version (`0.5.8`) | No |
| `updater.sh configure ...` | `updater.ps1 configure ...` | Checks the running node and prints a profile on standard output. See [Profile (node.json)](#profile-nodejson) | No |
| `updater.sh select-node` | `updater.ps1 select-node` | Lists running nodes and matching profiles, prints the chosen profile path | No |
| `updater.sh preview [node.json]` (also `apply --dry`, `upgrade --dry`, `--dry`) | `updater.ps1 preview [Config]` (also `apply -Dry`, `upgrade -Dry`) | Dry upgrade report. Same as `dry-upgrade.sh` | No |
| `updater.sh check node.json [--log-file LOG]` | `updater.ps1 check Config [-LogFile LOG]` | Downloads and verifies the approved release, ignores the booking window, prints `Verified X.Y.Z; ready to apply` | No. Writes the state directory |
| `updater.sh apply node.json [--splay SECONDS] [--log-file LOG]` | `updater.ps1 apply Config [-LogFile LOG]` | One poll. This is what the scheduled job runs. `upgrade` is an alias | Yes, inside a booked window |
| `updater.sh rollback node.json [--log-file LOG]` | `updater.ps1 rollback Config [-LogFile LOG]` | Restores the previous executables (archive and FUNC only) and declines that booking | Yes |
| `updater.sh telemetry [node.json] [--public-name NAME \| --off]` | `updater.ps1 telemetry [Config] [-PublicName NAME \| -Off]` | Enables Nodely telemetry as `anon` or `@NAME`, or disables telemetry for this node. Takes effect at the next algod restart | Yes, `logging.config` |
| `updater.sh enroll node.json --delegate ed25519\|falcon\|ADDRESS --expiry ROUND [--assume-yes] [--mnemonic-out FILE]` | `updater.ps1 enroll Config -Delegate ... -ExpiryRound N [-AssumeYes] [-MnemonicOut FILE]` | Creates the grant: delegate key, escrow (D) and the owner's payment request. Needs an interactive terminal and a synchronized node | Chain, plus the profile (`delegation_grants`) and the saved grant request next to it |
| `updater.sh booking-request [node.json] --target SHA256 --expiry ROUND [--window UNIX_HOUR \| --priority] [--early [--manifest SHA256] \| --binary-only] --out FILE` | `updater.ps1 booking-request [Config] -TargetDigest SHA256 -ExpiryRound N [-Window UNIX_HOUR \| -Priority] [-Early [-Manifest SHA256] \| -BinaryOnly] -OutputFile FILE` | Writes an unsigned booking for the delegate (B) to sign. `--early` and `--binary-only` require gate format 2 or 3 ([Release tiers](USER-GUIDE.md#release-tiers)). Windows refuses `-BinaryOnly` | No. Writes one file |
| `updater.sh set-level [node.json] --level manual\|critical\|no-consensus\|all --out FILE` | `updater.ps1 set-level [Config] -Level manual\|critical\|no-consensus\|all -OutputFile FILE` (also 0-3) | Writes an unsigned `setLevel` group for B: the automatic upgrade level. Requires gate format 2 or 3 | No. Writes one file |
| `updater.sh decline-release [node.json] --target SHA256 --out FILE` | `updater.ps1 decline-release [Config] -TargetDigest SHA256 -OutputFile FILE` | Writes an unsigned `setLevel` call for B that keeps the level and declines one binary. Requires gate format 2 or 3 | No. Writes one file |
| `updater.sh releases [node.json] [--all] [--json]` | `updater.ps1 releases [Config] [-All] [-Json]` | Lists this platform's release proposals from the local node: version, digest, flags, state, and the booking command. Without `--all`, only versions newer than the installed one. Requires gate format 2 or 3 | No |
| `updater.sh revoke-delegation node.json request.json` | `updater.ps1 revoke-delegation Config -Request FILE` | Revokes a grant. Needs an interactive terminal | Chain only |
| `updater.sh refund-delegation node.json request.json` | `updater.ps1 refund-delegation Config -Request FILE` | Refunds a grant payment after its settlement window | Chain only |
| `updater.sh revoke-delegation\|refund-delegation --data-dir PEER_DATA request.json` | none | Same, from another host with an AVM 13 `goal` and node | Chain only |
| `updater.sh scheduler-preflight [--onboard] node.json [--force]` | `updater.ps1 scheduler-preflight Config [-Onboard]` | Checks tools, layout, package update policy and the grant. `--onboard` adds enrollment and the telemetry choice | Only with `--onboard` |
| `updater.sh restart-node node.json` | - | Internal. The installer's consented restart: stops and starts the node through its controller while holding the update lock, then waits for a new daemon with advancing rounds | No |
| `updater.sh scheduler-installed node.json` | `updater.ps1 scheduler-installed Config` | Internal. Sends the `Installed` event after scheduler registration | No |

- Unix paths for `node.json`, `--log-file` and `--out` must be absolute.
- `--splay` accepts 1 to 3600 seconds. `--log-file` rotates the log to `LOG.1` at 1 MiB.
- `UNIX_HOUR` is a Unix time in seconds on a whole UTC hour (a multiple of 3600). 0 asks for the earliest start.

Helper scripts:

| Script | Usage | What it does |
|---|---|---|
| `dry-upgrade.sh` | `dry-upgrade.sh [node.json]` | Runs `updater.sh preview`. On Git Bash, MSYS or Cygwin it runs `updater.ps1 preview` |
| `enable-nodely-telemetry.sh` | `enable-nodely-telemetry.sh [node.json] [--public-name NAME]` | Runs `updater.sh telemetry`, or `updater.ps1 telemetry` on Windows shells. The original 0.5.8 spelling `enable-nodely-telemery.sh` still works |
| `install-scheduler.sh` | `install-scheduler.sh [--refresh] [node.json] [--force]` or `install-scheduler.sh --uninstall` | Installs, refreshes or removes the Linux systemd timer. Run as root |
| `examples/launchd/register.sh` | `register.sh [--refresh] [prepared.plist] [--force]` or `register.sh --uninstall` | Installs, refreshes or removes the macOS LaunchDaemon. Run as root |
| `examples/windows/register.ps1` | `register.ps1 [-Updater PATH] [-Config PATH] [-Refresh] [-Uninstall] [-RemoteSigned]` | Installs, refreshes or removes the Windows task. Run elevated |
| `examples/windows/register-wsl.ps1` | `register-wsl.ps1 -Distribution NAME -LinuxUser USER -Updater PATH -LogFile PATH [-Config PATH] [-Refresh] [-Uninstall] [-Force]` | Installs, refreshes or removes the two WSL tasks. Run as the Windows user that owns the distro |
| `release.sh` | see [Prepare and publish a release](GOVERNANCE.md#prepare-and-publish-a-release) | Builds a release manifest. Used by publishers, not on nodes |
| `release-version.sh` | `release-version.sh VERSION --set SET --files DIR --output DIR [--keyring ABSOLUTE_PATH] [--tap DIR] [--download]` | Builds the whole manifest of one version and set (`algorand` or `func-windows`) by running `release.sh` per platform key in byte order. Prints the `manifest`, `algod`, `digests` and `deposit` proposal values and writes `<digest>.proposal.json`. Gives its `release.sh` runs one new private state directory in `NODEUP_RELEASE_STATE`, internal: never set or reuse it by hand. See [One command per version](GOVERNANCE.md#one-command-per-version) |

`--force` only turns a package auto-update conflict into a warning at registration. `apply` still refuses that conflict.

## Installer options

The nup.run one-liners already pass the testnet gate (app `781362887`), its creator, the mirror `https://nup.run/m`, `--version 0.5.8` and a release base pinned to v0.5.8. The verified dispatcher pins these values and the archive digest.

From gate format 5 the install scripts can come from the gate itself, boxes `install.sh` and `install.ps1` ([README](../README.md#next-the-install-script-from-the-gate), [Set the bootstrap scripts](GOVERNANCE.md#set-the-bootstrap-scripts)). They pin the same values. On Unix the script passes your options first and its pinned values after them, so the pinned gate and release win.

| Command | Where options go |
|---|---|
| `goal app box info --app-id 781362887 -n str:install.sh \| sed -n 's/^Value: str://p' \| sudo bash` | `... \| sudo bash -s -- --plan` |
| `iex (-join ((& $env:NUP_GOAL app box info --app-id 781362887 -n str:install.ps1) -match '^Value: str:' -replace '^Value: str:'))` | `$env:NUP_OPTIONS='-Plan'` first, split on spaces. `-AppId`, `-Creator`, `-Mirror`, `-Version`, `-ReleaseBase` and `-ArchiveSha256` are pinned: naming one again fails |

| Unix | Windows | Default | Effect |
|---|---|---|---|
| `--plan` | `-Plan` | off | Checks the node and prints the plan. Installs nothing: if `jq` or `curl` is missing it stops with `--plan installs nothing`. A missing `gpgv` is only named. In 0.5.6 and older it installs them with APT or Homebrew. Add `--yes` to skip the setup prompt. Windows `-Plan` asks nothing |
| `--yes`, `-y` | `-Yes` | off | Automated setup without the first prompt |
| `--uninstall` | `-Uninstall` | off | [Remove a standard one-line installation](#uninstall-nodeup). Available after 0.5.8 |
| `--nodekit PATH` | none | off | Linux DEB with `algorand.service`. Supply the absolute path of a root-owned NodeKit executable |
| `--custom` | `-Custom` | off | Asks about telemetry, delegate type and expiry |
| `--telemetry on\|off` | `-Telemetry on\|off` | `on` | `off` skips enabling Nodely telemetry. It does not turn off telemetry that is already on |
| `--public-name NAME` | `-PublicName NAME` | `anon` | Telemetry name `@NAME`, up to 254 characters |
| `--delegate ed25519\|falcon\|ADDRESS` | `-Delegate ...` | `ed25519` | New Ed25519 key (25 words for Pera), new Falcon-1024 key, or an existing delegate address |
| `--expiry ROUND\|7776000r\|31536000r\|63072000r` | `-Expiry ...` | `31536000r` | Last round of the grant. See the preset table below |
| `--app-id ID` | `-AppId ID` | nup.run: `781362887` | Gate application ID |
| `--creator ADDRESS` | `-Creator ADDRESS` | nup.run: testnet gate creator | Gate creator address |
| `--mirror HTTPS_URL` | `-Mirror HTTPS_URL` | nup.run: `https://nup.run/m` | Manifest mirror written to the profile |
| `--version X.Y.Z` | `-Version X.Y.Z` | nup.run: `0.5.8` | Refuses any other NodeUp release |
| `--archive-sha256 HEX` | `-ArchiveSha256 HEX` | Required | Lowercase archive SHA-256 baked into the approved dispatcher |
| `--release-base URL` | `-ReleaseBase URL` | nup.run: GitHub v0.5.8 release | Where to download NodeUp. Unix installers accept HTTPS only (plain HTTP only for `127.0.0.1` or `localhost`). The Windows installer does not check the scheme: use HTTPS there too |
| `--token HEX` | `-Token HEX` | none | Ignored. Kept for older command lines |
| `-h`, `--help` | none | | Prints usage |

An `r` suffix means rounds added to the current round. A bare number is an absolute end round. Calendar duration depends on block time. The round labels replace the time labels after 0.5.8. For compatibility across versions use an absolute round.

| Preset | Rounds added |
|---|---|
| `7776000r` | 7,776,000 |
| `31536000r` | 31,536,000 |
| `63072000r` | 63,072,000 |

How to pass options through the protected one-liner ([README](../README.md#install-copy-and-paste)) or its `check.sh` / `check.ps1` files:

| Platform | Command |
|---|---|
| Linux and macOS, files | `bash ./check.sh --plan` |
| Windows FUNC, files | `.\check.ps1 -Plan` |
| Linux and macOS, one-liner | Add a space and the options after its last word `nodeup` |
| Windows FUNC, one-liner | Add a space and the options after its closing `}` |

The dispatcher pins the gate and release parameters.

### Uninstall NodeUp

For standard one-line installations, use a verified installer newer than 0.5.8. To end delegate authority, [revoke the grant](USER-GUIDE.md#renew-revoke-or-refund-a-grant) **before** uninstalling. The grant stays valid on chain until revoked or expired.

| Platform | Preview | Remove |
|---|---|---|
| Linux and macOS | `bash ./check.sh --uninstall --plan` | `bash ./check.sh --uninstall` |
| Windows FUNC (Administrator) | `.\check.ps1 -Uninstall -Plan` | `.\check.ps1 -Uninstall` |

Preview prints the intended changes. Removal downloads the signed release to run its removal helpers, so keep GnuPG installed. If `transaction.json` exists, use the installed updater's `apply` to complete recovery first.

Removal works straight after an install:

- It first takes the updater lock that every poll holds while it applies an upgrade.
- If a poll holds the lock, removal prints `A scheduled poll holds the updater lock: waiting up to 15 min for it to finish`. It goes on when the poll ends, or stops after 15 minutes so you can retry. It never interrupts an upgrade.
- With the lock held, a poll the scheduler still shows as running has not started any work: it is in its start-up delay, such as the first poll right after an install. Removal stops that poll and removes the job.

The installer removes the managed job and renames the script, profile and state directories in place, appending `.removed-…` and printing the backup paths. Windows stores a task XML backup with the archived profile. Keep backups private, especially `delegate.mnemonic` and saved requests needed for refunds or revocation. Verify your independent backups before deleting anything. Removing NodeUp leaves the node, its data and [telemetry settings](USER-GUIDE.md#telemetry) alone.

To remove GnuPG from Windows after NodeUp, run its own uninstaller in an elevated PowerShell: `& "C:\Program Files\GnuPG\gnupg-uninstall.exe" /S`. `winget uninstall --id GnuPG.GnuPG` reports success but leaves GnuPG installed.

On Linux, removing the NodeUp APT exclusion can let unattended upgrades update Algorand again. Other policy lines stay. On macOS, the installer removes the standard launchctl sudoers rule and leaves customized rules for review. The log and prepared plist remain on disk.

## Profile (node.json)

`updater.sh configure` and `updater.ps1 configure` generate the profile. Required flags: data directory, state directory, app ID, creator, genesis hash and at least one mirror. Save the output with mode 0600 as the account that runs the scheduled job.

| Key | Meaning | Default or rule | Unix flag | Windows flag |
|---|---|---|---|---|
| `data_dir` | Data directory of the running node | Absolute. Must hold a live `algod.pid` | `--data-dir` | `-DataDir` |
| `state_dir` | Private NodeUp state | Absolute, mode 0700, outside the data and binary directories | `--state-dir` | `-StateDir` |
| `binary_dir` | Directory of the running `algod` | Detected. Homebrew uses the formula's `opt` path | `--binary-dir` | derived from `FUNC_DATA_DIR` or `%ProgramData%\func` |
| `adapter` | Installation type: `func`, `archive`, `deb`, `rpm`, `brew` | Detected, rechecked every poll | none | `func` |
| `controller` | How NodeUp stops and starts the node: `goal`, `systemd`, `launchd`, `nodekit`, `windows` | Detected for FUNC and for DEB/RPM under systemd. Otherwise required | `--controller` or `--nodekit` | `windows` |
| `nodekit` | NodeKit executable | Only with DEB, RPM or Homebrew | `--nodekit PATH` | none |
| `app_id` | Gate application ID | Positive integer | `--app-id` | `-AppId` |
| `creator` | Gate creator address | 58 characters | `--creator` | `-Creator` |
| `genesis_hash` | Network genesis hash | 44-character base64 | `--genesis-hash` | `-GenesisHash` |
| `manifest_mirrors` | HTTPS manifest mirrors | 1 to 8 URLs | `--mirror` (repeat) | `-Mirror url1,url2` |
| `algod_url` | Local node API | `http://127.0.0.1:PORT` from `algod.net`. Numeric loopback only | `--algod-url` | `-AlgodUrl` |
| `follow_algod_port` | Follow port changes in `algod.net` | `true`. `false` when you give `--algod-url` | via `--algod-url` | via `-AlgodUrl` |
| `token_file` | Admin API token | Always `DATA_DIR/algod.admin.token` | none | none |
| `unit` | systemd unit | `algorand.service` | `--unit` | none |
| `label` | launchd label | `func.algorand`. Required for non-FUNC launchd nodes | `--label` | none |
| `installation_inventory` | List of all installations on the host | Absent. See [Advanced setups](USER-GUIDE.md#advanced-setups) | `--installation-inventory FILE` | none |
| `release_keyring` | Keyring for detached signatures | Absent. See [Signing keys](#signing-keys) | `--keyring PATH` | `-Keyring PATH` |
| `require_signature` | Always demand a detached signature | `true` when a keyring is given | via `--keyring` | via `-Keyring` |
| `mainnet_recovery` | Allow diagnostic reads from two public endpoints in `preview` and `configure` while the local node is out of sync | `false` | `--mainnet-recovery` | `-MainnetRecovery` |
| `reti_validator`, `reti_node` | Réti pool validator ID and node slot 1 to 8 | Absent. Give both or neither | `--reti-validator`, `--reti-node` | `-RetiValidator`, `-RetiNode` |
| `delegation_grants` | Grant IDs recorded by enrollment | Written by `enroll` and `scheduler-preflight --onboard`. Do not edit | none | none |
| `health_timeout` | Seconds to wait for a healthy node after an upgrade | 600, range 1 to 86400 | `--health-timeout` | `-HealthTimeout` |

## State directory

The state directory must be owned by the account that runs the job and have mode 0700. On Windows only SYSTEM, Administrators and the current user may have access. On first use it must be empty, apart from a preseeded `cache/` directory and the `lock`, `native.lock` or `updater-events.token` files.

| Path | Meaning | Safe to delete? |
|---|---|---|
| `nodely-state-v1` | Format marker | No |
| `lock` (Linux, Windows), `native.lock` (macOS) | One poll at a time | Not needed. Recreated |
| `transaction.json` | Journal of an upgrade or rollback in progress | No. Run `apply` to finish recovery |
| `work/` | Staging area. Removed at the end of a run | Not while `transaction.json` exists |
| `previous/` | Executables kept for `rollback` after an archive or FUNC upgrade | Yes, but you lose the rollback |
| `declined/SHA256` | Receipt of an operator rollback. The same booking is skipped | Only to allow that booking again |
| `cache/SHA256` | Verified manifests and release files. Pruned after 30 days unused | Yes, when no poll runs |
| `official-records-v1/` | Saved GitHub release records that prove a release is official | Yes. Needs network to rebuild |
| `official-channel-v1/` | Receipts of direct downloads from the Algorand release channel | Yes. Needs network to rebuild |
| `vendor-keys/` | Cached Algorand package signing keys (Unix) | Yes. Fetched again |
| `last-poll.json` | Result of the last `apply`: `time`, `outcome`, `phase`, `reason`, `target`, `pending_upgrades` while a contract upgrade is pending, and on gate formats 2 and 3 `booking` (`normal`, `early`, `binary-only` or `automatic`) and `flags` when a booking was decided, and `running_binary_only` | Yes. Rewritten next poll |
| `installed-release.json` | Linux and macOS, gate formats 2 and 3, the last release NodeUp installed (`target`, `version`, `manifest`, `binary_only`). Lets a public build replace a binary-only build of the same version | Yes, but then a binary-only build is kept until the next version |
| `last-reported-heartbeat` | Time of the last accepted heartbeat | Yes. Sends a heartbeat next poll |
| `last-reported-intent` | Approval already reported as `Intent` | Yes. Reports it again |
| `last-reported-upgrades` | Pending contract upgrades already reported as `UpgradePending` | Yes. Reports them again |
| `updater-events.token` | Left by older releases. Ignored | Yes |

Files next to the profile:

| File | Meaning |
|---|---|
| `delegate.mnemonic` | Delegate (B) recovery words, when the installer created the key. Nothing deletes it |
| `node.json.delegation-DIGEST.json` | Saved grant request. Keep it: revoke and refund need it |
| `revoke-KEY.json` | Revoke request written next to the grant request |
| `updater.log`, `updater.log.1` | Windows scheduled log |

## Scheduler jobs and logs

For additional jobs use `--instance NAME` or `-Instance NAME` with the [manual scheduler helpers](SCHEDULING.md#named-schedulers).

Every job runs one poll every five minutes with a fixed per-host delay, so nodes do not all poll at the same second. Manual registration and refresh details are in [SCHEDULING.md](SCHEDULING.md).

| | Linux systemd | macOS launchd | Windows FUNC | WSL |
|---|---|---|---|---|
| Job | `nodely-updater.timer` and `nodely-updater.service` | `org.nodely.updater` | task `Nodely Algorand Updater` | tasks `Nodely Algorand Updater - DISTRO` and `... - Keep running` |
| Schedule | `*:0/5`, catches up missed runs | minutes 0, 5, ... 55 and at load | every 5 minutes | every 5 minutes, plus keep-running at startup |
| Per-host delay | 0 to 290 s, fixed per host | 0 to 289 s (`--splay 290`) | 1 to 290 s, picked at registration | 1 to 290 s, picked at registration |
| Timeout | max(2700 s, `health_timeout` + 2100 s) | none | max(2700 s, `health_timeout` + 2100 s) | same as Windows |
| Runs as | root; the data directory owner for standalone archive nodes with the `goal` controller | root for FUNC; the node owner for Homebrew and standalone nodes | SYSTEM | the Windows owner of the distro, then `-LinuxUser` |
| Log | `sudo journalctl -u nodely-updater.service -n 40` | `sudo tail -n 40 /var/log/nodely-updater.log` | `Get-Content "$env:ProgramData\Nodely Updater\updater.log" -Tail 40` | the `-LogFile` path inside the distro |
| Status | `systemctl list-timers nodely-updater.timer` | `sudo launchctl print system/org.nodely.updater` | `Get-ScheduledTaskInfo -TaskName 'Nodely Algorand Updater'` | `Get-ScheduledTaskInfo -TaskName 'Nodely Algorand Updater - DISTRO'`, and the same for `'... - Keep running'` |
| Refresh | `sudo /opt/nodely-updater/install-scheduler.sh --refresh` | `sudo /opt/nodely-updater/examples/launchd/register.sh --refresh '/Library/Application Support/Nodely Updater/prepared.plist'` | `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\examples\windows\register.ps1' -Refresh -RemoteSigned` | `register-wsl.ps1 ... -Refresh` |
| Remove | `sudo /opt/nodely-updater/install-scheduler.sh --uninstall` | `sudo /opt/nodely-updater/examples/launchd/register.sh --uninstall` | `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\examples\windows\register.ps1' -Uninstall` | `register-wsl.ps1 -Uninstall -Distribution DISTRO` |

- Removing the job leaves the scripts, profile, state and logs in place. For complete removal see [Uninstall NodeUp](#uninstall-nodeup).
- These helpers refuse while a poll is running. Retry after it finishes. [Uninstall NodeUp](#uninstall-nodeup) waits for the poll instead.
- Linux and macOS save job files you edited. Windows saves the task definition under `scheduler-backups` (WSL: `%LOCALAPPDATA%\Nodely Updater\Scheduler Backups`).
- macOS one-liner installs keep their prepared plist at the path in the Refresh row. Refreshing without it rebuilds the job from the template and can change the job account and `PATH`.
- Windows refresh preserves the task’s `RemoteSigned` policy automatically.
- Log files written with `--log-file` or `-LogFile` rotate to `LOG.1` at 1 MiB. New macOS templates use `--log-file`. For non-root jobs check `~/nodely-updater.log` as the scheduled user.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Success or nothing to do: no approved release, already installed, release cached outside the booking window, booking declined after a rollback |
| 1 | Refusal, failure or a bad option value. The log shows `Stopped: <reason>` |
| 2 | Unknown command or wrong number of arguments (Unix scripts print usage) |
| 130 | Interrupted with Ctrl-C (Unix) |
| 143 | Terminated (Unix) |
| other | An unexpected command failure (Unix). The log shows `Command failed at FILE:LINE` |

Installers stop with exit code 1 and the line `Stopped: <reason>`.

On unattended nodes, alert on:

- several consecutive polls that exit with a nonzero code;
- a `last-poll.json` `time` older than about 15 minutes (no poll ran);
- `outcome` `running` with an old `time` while `transaction.json` exists (an interrupted upgrade).

## Supported installations

| OS | Installation | How NodeUp updates it | Controller | One-liner | Tested |
|---|---|---|---|---|---|
| Ubuntu, Debian | DEB package `algorand` | Verifies the signed DEB and the daemon inside it, simulates APT, installs with dpkg | systemd, NodeKit, `goal` | Yes, systemd or NodeKit | VM, WSL: [linux-full](../tests/results/linux-full-2026-12-05.md) |
| Fedora, RHEL family | RPM package | Verifies the detached and embedded signatures and the daemon digest, runs an RPM test transaction, upgrades | systemd, NodeKit, `goal` | No | VM, WSL: [linux-full](../tests/results/linux-full-2026-12-05.md) |
| Linux | Standalone archive or Algorand `update.sh` layout | Replaces the existing executables from the approved archive | `goal`, systemd | Yes | Real host, VM, WSL: [linux-booking](../tests/results/linux-booking-2026-12-05.md), [native-installer](../tests/results/native-installer-2026-12-06.md) |
| Linux | FUNC (`/usr/share/func/bin`) | Replaces executables, controls `algorand.service` | systemd | Yes, not yet tested | VM, WSL: [linux-full](../tests/results/linux-full-2026-12-05.md) |
| macOS | Standalone archive or `update.sh` layout | Replaces the existing executables | `goal`, launchd | Yes | Real Apple Silicon: [macos-arm64](../tests/results/macos-arm64-2026-12-06.md), [macos-26.7.3](../tests/results/macos-26.7.3-2026-12-08.md) |
| macOS | FUNC (`/usr/local/share/func/bin`) | Replaces executables, controls `func.algorand` | launchd | Yes | Real Apple Silicon: [macos-installer](../tests/results/macos-installer-2026-12-09.md) |
| macOS | Homebrew, Foundation tap | Pins source tarball, formula and tap commit, then `brew upgrade` | launchd, NodeKit, `goal` | Yes | Real Apple Silicon: [macos-installer](../tests/results/macos-installer-2026-12-09.md) |
| Windows x64 | FUNC, `Algorand Node` service, GalaxyPay build | Replaces executables, controls the service | Windows service | Yes | Real Windows 11: [windows-installer](../tests/results/windows-installer-2026-12-09.md), [TESTING.md](TESTING.md) |
| Windows WSL2 | DEB, RPM, archive or Linux FUNC layout in a distro | As on Linux | Task Scheduler wakes the distro | No | 2026-12-04/05, before v0.5.0: [TESTING.md](TESTING.md) |

- NodeKit is used only to stop and start the node. NodeUp never runs `nodekit upgrade`, and upgrading `algod` does not upgrade NodeKit.
- Windows FUNC builds that report `dev` are accepted only when the daemon's SHA-256 equals the one in the published stable archive or in NodeUp's own install record.
- The only real-network run so far (testnet, 2026-12-09) installed NodeUp and a grant, with no node upgrade: [testnet](../tests/results/testnet-2026-12-09.md).
- Every node upgrade in the test record ran on a private test ledger. Intel Macs were tested only under Rosetta. ARM64 Linux was tested only under emulation.

Refused or unsupported:

| Setup | What happens |
|---|---|
| Docker or other containers, or a data directory mounted into one | Refused: `unsupported install method: Docker/container` |
| Arch or other pacman-owned `algod` | Refused: `unsupported package manager` |
| FUNC with automatic updates on | Refused until you set FUNC updates to manual or notify |
| Adopted FUNC or FUNC shared with Voi | Refused. Use the original manager or separate binaries |
| Windows on ARM64 | Refused: no whitelist entry for `windows-arm64-func` |
| 32-bit PowerShell | Refused: `Use native 64-bit PowerShell` |
| Linux one-liner on a non-Debian distro or without systemd 247+ | Refused. Use the manual guide for RPM hosts |
| Source builds, shared multi-service prefixes | Not supported |
| Node of another network than the one-liner's gate | Refused before any change: `this installer targets another network` |

### Required host tools

| Platform | Tools |
|---|---|
| Linux, macOS | Bash 3.2+, `jq` 1.6+, `curl` 7.55+, `openssl`, `tar`, `gzip` |
| Linux only | `flock` |
| macOS only | `shlock`, `lsof`, `/usr/bin/shasum` with SHA-512/256 (part of macOS) |
| DEB, RPM, or any signature check | `gpgv` or `gpgv2`. DEB and RPM also need `gpg`. A check with the profile's own keyring (`--keyring`, `require_signature`) takes any executable one, also in a root job |
| Binary-only releases, and early releases on a platform Algorand signs (gate formats 2 and 3) | `gpgv` or `gpgv2`. A job that runs as root uses only a root-owned one: the file and every folder above it owned by root and not writable by others; on macOS also every library it loads outside `/usr/lib` and `/System` (otherwise `missing root-owned gpgv or gpgv2`) |
| Grant enrollment | The node's own AVM 13 `goal`, and `contract/delegation/escrow.teal` next to the scripts |
| Windows | 64-bit Windows PowerShell 5.1+, `tar.exe`. `gpgv.exe` only when signatures are required: a native build such as GnuPG for Windows. The MSYS `gpgv.exe` of Git for Windows is refused (`gpgv.exe is the MSYS build from Git for Windows, ...`): it cannot read a keyring at a Windows path |

- Interactive setup offers to install missing `jq`, `curl`, `gpg` and `gpgv` through APT, DNF or an existing Homebrew. On Windows it offers GnuPG through WinGet.
- Step "Binary-only releases" (Linux, macOS): it accepts `gpgv` or `gpgv2`, offers `gpgv` (APT), `gnupg2` (DNF) or `gnupg` (Homebrew), and checks again after the install. If the tool is still missing: `gpgv is still missing after installing PACKAGE: this node will refuse binary-only releases and early releases that Algorand signs`. macOS FUNC: a `gpgv` that is not root-owned is left out of the root job's PATH, with a warning to install the GnuPG for macOS package.
- macOS takes SHA-512/256 from `/usr/bin/shasum -a 512256`. The installer no longer installs Homebrew `openssl@3`.
- If any other tool is missing, no offer is made and the run stops. Scheduled runs and dry runs never install packages.
- NodeUp ships no binaries and needs no Python.

## Release sources

`release-sources.json` sits next to the scripts on your node. It lists every place a release file may come from. The gate cannot change it.

| Platform key | Repository | Allowed file names |
|---|---|---|
| `linux-amd64-deb`, `linux-arm64-deb` | `algorand/go-algorand` | `algorand_stable_linux-ARCH_VERSION.deb` |
| `linux-amd64-rpm`, `linux-arm64-rpm` | `algorand/go-algorand` | `algorand-VERSION-1.x86_64.rpm`, `algorand-VERSION-1.aarch64.rpm` |
| `linux-ARCH-archive`, `linux-ARCH-func` | `algorand/go-algorand` | `node_stable_linux-ARCH_VERSION.tar.gz` |
| `darwin-ARCH-archive`, `darwin-ARCH-func` | `algorand/go-algorand` | `node_stable_darwin-universal_VERSION.tar.gz` or `node_stable_darwin-ARCH_VERSION.tar.gz` |
| `darwin-ARCH-brew` | `algorand/go-algorand` | `node_stable_darwin-universal_VERSION.tar.gz` |
| `windows-amd64-func` | `GalaxyPay/go-algo-win` | `node.tar.gz` |

| Origin | Rule |
|---|---|
| GitHub asset | `https://github.com/REPO/releases/download/vVERSION-stable/FILE`, signature at `FILE.sig` |
| GitHub redirect | One hop to `release-assets.githubusercontent.com` under the repository's numeric ID |
| GitHub release record | `api.github.com` record for tag `vVERSION-stable`: not draft, not prerelease, asset digest equal to the manifest |
| Algorand release channel | `https://releases.algorand.com/channel/...` with an allowed file name. No redirects. Hash checked on download |
| Package signing keys | `https://releases.algorand.com/key.pub` (DEB), `https://releases.algorand.com/rpm/rpm_algorand.pub` (RPM) |
| Homebrew tap | `algorandfoundation/homebrew-node`, branch `main`, `Formula/algorand.rb` |
| Mainnet recovery endpoints | `https://mainnet-api.4160.nodely.dev`, `https://algorand.drpc.org` (only with `mainnet_recovery`). Nodely's `.dev` route allows anonymous reads. Its `.io` counterpart requires a token. |
| Manifest mirrors | From your profile, not from this file. Trust comes from the on-chain manifest hash |

| The gate can | The gate cannot |
|---|---|
| Approve one exact `algod` SHA-256 and one manifest hash | Add a repository, host, redirect target or file name |
| Choose among whitelisted URLs inside the manifest | Point a node at a fork, even with the right hash |
| Set the version and package version in the manifest. Current program: the version is also on-chain in the release proposal, and the two must match | Approve a prerelease, a draft, a non-stable build or a downgrade |
| Current program: approve only an `algod` SHA-256 listed in the manifest's proposal | Change or delete a proposal |
| Pause new installations | Change recovery endpoints, key URLs, the pinned Algorand keys or the Homebrew tap |

The right column holds for every program, including one installed by a [contract upgrade](GOVERNANCE.md#upgrade-the-contracts), because the node checks it against its own files. The one exception is "Change or delete a proposal": only the current program forbids it.

Gate formats 2 and 3 use these additional keys in the same file.

| Key | Meaning |
|---|---|
| `platform_index` | The bit of each platform key in the on-chain platform masks: `linux-amd64-deb` 0, `linux-arm64-deb` 1, `linux-amd64-rpm` 2, `linux-arm64-rpm` 3, `linux-amd64-archive` 4, `linux-arm64-archive` 5, `linux-amd64-func` 6, `linux-arm64-func` 7, `darwin-amd64-archive` 8, `darwin-arm64-archive` 9, `darwin-amd64-func` 10, `darwin-arm64-func` 11, `darwin-amd64-brew` 12, `darwin-arm64-brew` 13, `windows-amd64-func` 14. `set-level` stores the bit of this node |
| `algorand_keys` | Pinned Algorand primary fingerprints, see [Pinned Algorand keys](#pinned-algorand-keys) |

To change the whitelist, install a new NodeUp release. Each node trusts the upstream maintainers, GitHub's release records, and the administrator who protects the local file.

## Verification steps

Each poll runs these checks in order. The node keeps running until the stop step. Rows marked "before stop" run again right before the node is stopped.

| # | Stage | Check | Repeated | On failure |
|---|---|---|---|---|
| 1 | Start | Script files root-owned when run as root, tools present, profile valid, no container, platform key in the whitelist | No | Exit 1 |
| 2 | Lock | State directory private, one poll at a time | No | Exit 1 `another poll is running` |
| 3 | Recovery | An unfinished journal is recovered and the run ends | No | Exit 1 if recovery fails |
| 4 | Layout | `algod.pid`, executable, data lock, API port and service match the profile. No other unknown `algod`. Installation owner unchanged. No package auto-update or FUNC auto-update for algorand | Before stop, twice | Exit 1 |
| 5 | Decision | Network and build, node synced, gate ID and creator, the gate program ([Contract programs](#contract-programs)), on an upgradable gate a gate `format` NodeUp knows (2 or 3 in this checkout) and its registry bound to this gate with a registry `format` NodeUp knows (1), gate open, local keys match on-chain registration, live grant from each owner, booking for this node. Pending contract upgrades are read and reported | Before stop. The gate's and the registry's programs and formats must not change between the first read and the re-reads (`gate program changed during this pass; the next pass starts fresh`) | Exit 1, or exit 0 `No currently authorized release` |
| 6 | No-op | Approved daemon already installed, or this booking declined after a rollback | No | Exit 0 |
| 7 | Manifest | Downloaded from your mirrors, SHA-256 equals the on-chain manifest hash, at most 1 MiB | No | Exit 1 |
| 8 | Release rules | Entry for this platform, daemon hash equals the approved hash, channel `stable`, version strictly newer | No | Exit 1 `release mismatch or downgrade` |
| 8a | Proposal | Gate on the format path only (the `approval-program` pin or an upgraded program with a known `format`): box `p` + manifest hash + flags byte read under the same round rules as the other gate reads; value 24 + 40n bytes with n from 1 to 8; the booked daemon hash is in its list; its `major.minor.patch` equals the version of this platform's entry. Older pinned programs: skipped | The box is read with step 5, so again before stop | Exit 1 `release proposal mismatch` |
| 8b | Release tier | On gate formats 2 and 3, booking kind 0 (normal) needs flags without binary-only; kind 2 (acknowledged) needs binary-only; kind 3 (automatic) takes either. Kind 1 (early): the early record is still open, or the majority approved the same manifest without binary-only. Binary-only on Windows: refused. An unfinished manual booking in this cycle holds the automatic slot even if the node skips it. On format 3, an unfinished automatic booking holds the slot across cycles, except when the public build replaces a binary-only build of the same version. A booking whose window has ended is dropped without a message | With step 5 | Exit 0 with a `Booking skipped: ...` line, or exit 1 |
| 8c | Same version | A release of the running version installs only when `installed-release.json` names the running build as binary-only, the gate marked it binary-only, the new flags are not binary-only, the booking is normal or automatic, and the install is archive or FUNC | No | Exit 1 `release mismatch or downgrade`, or `same-version replacement needs a newer package version` on DEB, RPM and Homebrew |
| 9a | Pinned signature | Binary-only releases, and early releases on a platform Algorand signs (repository marked `signed` in the whitelist, asset not in `unsigned_assets`) or whose manifest entry has a signature: `gpgv` with [lib/algorand-keys.gpg](../lib/algorand-keys.gpg) only, before any byte is staged. Early releases also need the GitHub release record; the Algorand release channel shortcut is not used | No | Exit 1 (see [Pinned Algorand keys](#pinned-algorand-keys)) |
| 9 | Source | Every URL in the local whitelist. Official GitHub record or direct channel download confirms the hash | No | Exit 1 |
| 10 | Download | Artifact at most 512 MiB, SHA-256 equals the manifest | No | Each listed URL is tried in turn. Exit 1 `all mirrors failed verification or download` only when all fail. A partial download is kept and resumed next poll |
| 11 | Window | Next booked start more than 300 s away: keep the file in cache | Before stop | Exit 0 `Release cached; outside booking window` |
| 12 | Prepare | Free space, signature as in [Signing keys](#signing-keys), package or archive contents. `check` ends here | No | Exit 1 |
| 13 | Final | Staged build reports `X.Y.Z.stable`, installed hash still the old one, booking unchanged, window open on local clock and ledger time | — | Exit 1, or exit 0 `Outside authorized start window` |
| 14 | Stop | Journal written, service stopped within 60 s | — | Old build restarted |
| 15 | Install | Files swapped or package installed, installed hash equals the approved hash | — | Archive and FUNC: old executables restored and restarted. DEB, RPM, Homebrew: old build restarted only if the package manager left it intact. Otherwise exit 1 (for example `incomplete installation; inspect package and journal`), journal kept, node stopped |
| 16 | Health | See the health table below | — | Journal kept, no automatic downgrade |

- DEB: the package's maintainer script starts `algorand.service` itself. When that unit is the profile's controller (systemd `algorand.service`, or NodeKit), the start step waits up to 60 s for the unit's main process to write `algod.pid` and hold the data lock, then adopts it instead of starting the node again. Any other process running the configured `algod` still stops the run (`another algod is running` or `another process shares algod`).
- Step 8a works the same on Linux, macOS and Windows. Both previews check that the proposal lists the booked digest. If a verified manifest is cached, they also compare its version to the proposal. A mismatch stops the preview with `release proposal mismatch`.
- Testnet gate 781362887 uses proposals. The older gate 781261064 runs the `v0.5.2-approval-program` pin and skips step 8a. Proposals: [Propose a release](GOVERNANCE.md#propose-a-release).
- In mainnet recovery mode both public endpoints must also agree on the gate program and on the pending upgrades (`mainnet recovery endpoints disagree on the gate program at round N`, `... on pending upgrades at round N`). For gate formats 2 and 3 they must also agree on the early record (reported as `... on validator authorization at round N`) and the level record (`... on the level record at round N`; Windows: `Mainnet recovery endpoints disagree on the level record at round N`).

### Contract programs

[lib/contract-pins.json](../lib/contract-pins.json) holds the SHA-256 of each gate program NodeUp knows. A pin no longer means "this exact program forever". It now picks one of two paths:

```mermaid
flowchart TD
    A["Read the gate: ID and creator match the profile?"] -- no --> X["Stop: unexpected application"]
    A -- yes --> L{"Approval SHA-256 is a legacy pin?"}
    L -- yes --> C{"Clear program equals clear-state-program?"}
    C -- no --> U["Stop: unrecognized contract"]
    C -- yes --> O["Legacy rules: no proposals, no upgrades"]
    L -- "no (current pin or any other)" --> F{"Known gate format (2 to 5 in this checkout)?"}
    F -- no --> U
    F -- yes --> R{"Registry gate equals this gate?"}
    R -- no --> B["Stop: delegation registry is bound to another gate"]
    R -- yes --> G{"Registry format is a number NodeUp knows (1)?"}
    G -- no --> V["Stop: unrecognized delegation registry program"]
    G -- yes --> N["Current rules: calendar, proposals, pending upgrades shown"]
```

| Pin in `lib/contract-pins.json` | Program | Path |
|---|---|---|
| `v0.5.0-approval-program`, `v0.5.1-approval-program` | Immutable, no calendar | Legacy. Clear program must match `clear-state-program` |
| `fixed-reserve-calendar-approval-program`, `v0.5.2-approval-program` | Immutable, with calendar. Testnet gate 781261064 runs v0.5.2 | Legacy, calendar on. Clear program must match |
| `approval-program` | Upgradable, format 5 in this checkout | Format path |
| no pin | What an executed upgrade installed | Format path |
| `clear-state-program` | The 4-byte clear program | Compared on the legacy path only |

- NodeUp 0.5.8 accepts gate format 2. This checkout accepts 2, 3, 4 and 5. Testnet gate 781362887 launched with format 2. See [Interface number](GOVERNANCE.md#interface-number).
- The trust anchor on the format path is the application ID and creator in your profile, not the program bytes. The gate's own upgrade process decides the program, and NodeUp follows it while `format` is a number it knows.
- An unknown or missing `format` stops the poll with `unrecognized contract` before any other state is read. The daemon is not touched.
- NodeUp does not recompute the SHA-512/256 program hashes. The pending-upgrade lines print the hash stored on-chain.

[lib/delegation-pins.json](../lib/delegation-pins.json) does the same for the registry during grant and revocation:

| Pin | Accepted when |
|---|---|
| `approval-program` (this checkout), `v0.5.8-approval-program` (testnet registry 781362885 at launch), `immutable-approval-program` (testnet registry 781261050) | Clear program matches `clear-state-program` |
| `v0.5.0-approval-program` | Clear program matches (version 1 requests) |
| no pin | The registry's `format` is 1 and its `gate` equals the profile's gate. Off-host (`revoke-delegation --data-dir`, no profile): its `gate` is an application whose `delegation` names this registry and whose `format` is 2 to 5 in this checkout |

Otherwise enrollment and revocation stop with `unrecognized delegation registry program`.

```mermaid
flowchart TD
    A["Poll starts"] --> B{"Journal left over?"}
    B -- yes --> R["Recover it, end run"]
    B -- no --> C{"Layout and decision OK?"}
    C -- no --> X["Exit 1, node untouched"]
    C -- "no release or already installed" --> Z["Exit 0"]
    C -- yes --> D["Download and hash-check release"]
    D -- fails --> X
    D --> E{"Booked start within 300 s?"}
    E -- no --> Y["Keep in cache, exit 0"]
    E -- yes --> P["Check signature and package contents"]
    P -- fails --> X
    P --> F["Recheck everything"]
    F -- changed --> X
    F -- "window closed" --> Z
    F --> G["Stop, install, start"]
    G --> H{"Healthy in time?"}
    H -- yes --> S["Upgrade verified"]
    H -- no --> J["Journal kept, exit 1"]
```

Version rules:

| Rule | Unix | Windows |
|---|---|---|
| Manifest version | `X.Y.Z`, strictly higher than the running build | Same |
| Channel | Manifest and running node `stable` | Running node `stable`, or `dev` with a verified hash |
| GitHub tag | `vX.Y.Z-stable`, not draft, not prerelease | Same |
| Release proposal (current program only) | Lists the approved daemon hash, and its version equals the manifest version | Same |
| Same version (gate formats 2 and 3) | Only a public build replacing a binary-only build, archive and FUNC installs ([step 8c](#verification-steps)) | Never: Windows never installs binary-only builds |
| Staged daemon reports | `X.Y.Z.stable` | `X.Y.Z.stable` or `X.Y.Z.dev` |
| DEB | Package version higher, installed with `--refuse-downgrade` | n/a |

Health check after an upgrade:

| Item | Value |
|---|---|
| Source | The local node only |
| Probe | Every 2 s |
| Pass | Expected build and network, node synced, one fresh round above the pre-upgrade round, then a higher one, installed hash unchanged |
| Timeout | `health_timeout`, default 600 s |
| On timeout | `Could not confirm post-upgrade sync ... Journal retained.`, with a link to https://g.nodely.io, when the node started but did not sync. `node health check failed; journal retained` when the expected build never answered |

Other time limits:

| Wait | Limit |
|---|---|
| Sleep until a booked start | Up to 300 s |
| Re-read the chain while staged | Up to 60 s |
| Service stop | 60 s |
| Download | 3600 s total. Linux and macOS also: 12 s to connect, abort below 1024 B/s for 90 s |
| GitHub release record | 30 s |

For every scenario and its outcome, see [SCENARIOS.md](SCENARIOS.md).

## Signing keys

Every mode checks the release origin, the manifest hash and the file hash. Detached signatures depend on the installation type and the profile.

| Installation | Detached signature | Keys used |
|---|---|---|
| DEB | Always required | Your keyring if `release_keyring` is set. Otherwise a cached Algorand key, fetched from `key.pub` when the signer is unknown |
| RPM | Always required, plus the embedded RPM signature | Detached: as DEB with `rpm_algorand.pub`. Embedded: your keyring in a temporary RPM database, or a system-trusted or fetched Algorand key. If the system RPM database does not already trust the signer, `apply` imports that key (from your keyring or the fetched Algorand key) with `rpmkeys --import` before the stop |
| Archive, Homebrew, Linux and macOS FUNC | Only when `release_keyring` or `require_signature` is set | Your keyring only. No fetched key |
| Windows FUNC | Not available: GalaxyPay publishes no detached signature. Leave `release_keyring` and `require_signature` unset, or every upgrade stops with `Signature and trusted keyring required` | None. The approved hash and the GitHub release record are the checks |

- Expired, revoked or bad signatures stop the poll: `expired or invalid signing key` (Linux and macOS detached signature), `RPM signature invalid` (embedded RPM signature), `Release signature invalid` (Windows).
- `configure --keyring` sets both `release_keyring` and `require_signature`. A keyring pins the allowed signers. When the vendor rotates its key, verify the new fingerprint yourself and replace the keyring file.
- Algorand primary key fingerprints seen in testing: `611DE94A396F01359C72AF56EDACD29DA10A4EA6` (developers' key) and `1393C1B569ED363091FDBB6622999ED991A8BA41` (RPM). Compare with your own trusted records.
- Binary-only and signed early releases use only the pinned keys below, never your keyring or a fetched key.

### Pinned Algorand keys

With gate formats 2 and 3, NodeUp uses these keys for binary-only releases on Linux and macOS, and for early releases on a platform Algorand signs or whose manifest entry has a signature.

- [release-sources.json](../release-sources.json) marks the `algorand` repository `signed: true` and lists `unsigned_assets` (the per-architecture macOS archives). An early release of a signed asset needs the signature even when the manifest leaves it out.
- Windows FUNC (GalaxyPay) stays unsigned: early releases there need only the GitHub release record.
- `check`, `apply`, the preview and `booking-request` use the same rule.

| Item | Value |
|---|---|
| Keyring | [lib/algorand-keys.gpg](../lib/algorand-keys.gpg), 3,679 bytes, SHA-256 `dedeb30f702d5f1ac89a19db80c3ebcc86659c772ce02a3a5c0778e16b926b27`. Root-owned like the scripts (trusted-path check) |
| Release key | `611DE94A396F01359C72AF56EDACD29DA10A4EA6` (dev@algorand.com), signing subkey `A2696A69562A3F158F5DD446F1C9063D88DB5791`. Signs `.deb`, `.tar.gz` and the hashes files |
| RPM key | `1393C1B569ED363091FDBB6622999ED991A8BA41` (rpm@algorand.com). Signs `.rpm` |
| Pins | `algorand_keys` in [release-sources.json](../release-sources.json): `release` and `rpm` primary fingerprints |
| Check | `gpgv --status-fd 1 --keyring lib/algorand-keys.gpg FILE.sig FILE`, with `gpgv` or `gpgv2`. Exactly one `VALIDSIG` whose primary fingerprint is pinned (the RPM key for `.rpm`, the release key otherwise), and no `BADSIG`, `ERRSIG`, `EXPSIG`, `EXPKEYSIG`, `REVKEYSIG` or `NO_PUBKEY` |
| RPM packages | On the pinned path only the `rpm` fingerprints are tried and imported into a scratch RPM database, exported with `export-minimal` |
| Root jobs | Only a root-owned `gpgv`: the resolved file and every folder above it owned by root and not writable by others; on macOS also every library from `otool -L` outside `/usr/lib` and `/System`. NodeUp runs the resolved file, not the link. Homebrew's `gpgv` fails this. Checks with the profile's own keyring are not affected |
| Never | Fetches a key. Uses `release_keyring` from the profile |
| Unsigned builds | Windows (GalaxyPay) and the per-architecture macOS archives have no Algorand signature. Binary-only releases there: Windows refuses; macOS needs the `darwin-universal` archive |

How the keys were checked: each fingerprint was confirmed from at least two independent sources (Algorand's key URLs over TLS, a public key server, the Algorand developer portal and NodeKit for the release key; the RPM key URL, this repository's earlier records and go-algorand's signing scripts for the RPM key). Every signed file of release 5.1.1 was read for its issuer, and the ring verified the real 5.1.1 hashes signature. Evidence: [tests/results/algorand-keys-2026-12-10.md](../tests/results/algorand-keys-2026-12-10.md).

| Refusal | Meaning |
|---|---|
| `binary-only release needs an Algorand signature` | The manifest entry has no signature |
| `binary-only release needs gpgv and the pinned Algorand keyring (gpgv is missing; ...)` | Install `gpgv` (Debian, Ubuntu), `gnupg2` (Fedora) or `gnupg` (Homebrew). The installer step "Binary-only releases" offers it |
| `binary-only release needs gpgv and the pinned Algorand keyring (the pinned Algorand keyring is missing)` | `lib/algorand-keys.gpg` is gone. Reinstall NodeUp |
| `binary-only release: signature not verified by the pinned Algorand keys`, `early release: signature not verified by the pinned Algorand keys` | Bad, expired or revoked signature, or another signer |
| `binary-only release needs gpgv and the pinned Algorand keyring (gpgv is not root-owned; a root job uses only a root-owned gpgv and libraries, such as the GnuPG for macOS package)` | A root job (macOS FUNC) found only a `gpgv` that is not root-owned. Install the GnuPG for macOS package |
| `missing root-owned gpgv or gpgv2` | Same, at the signature check itself |
| `early release needs gpgv and the pinned Algorand keyring (...)` | An early release on a signed platform, on a host without `gpgv` or the ring |
| `early release needs an Algorand signature` | An early release on a signed platform whose manifest entry has no signature |
| `early release needs the GitHub release record` | Early installs need GitHub's release record of this version |

### NodeUp release key

| Item | Value |
|---|---|
| User ID | `security@nodely.io` |
| Fingerprint | `B13C 12D9 898E 128C 1136 B022 931A B1B1 1249 1E63` |
| Type, expiry | ed25519, expires 2028-01-12 |
| Release files | `nodely-updater-X.Y.Z.tar.gz`, `SHA256SUMS`, `SHA256SUMS.asc` at `https://github.com/AlgoNode/nodely-updater/releases/download/vX.Y.Z/` |
| Public key | Embedded in `install-linux.sh`, `install-macos.sh` and `install-windows.ps1`. The fingerprint is also shown on https://nup.run |

The installers require GnuPG. They verify the signature on `SHA256SUMS` using an isolated keyring and match the named archive against the approved SHA-256. See the [installer approval guide](../contract/installer/README.md).

To verify a release yourself:

1. Download the release files and the installer of the same tag into one directory, then save the key from the installer as a keyring (Linux shown; on macOS use `shasum -a 256 -c` in step 4).

   ```sh
   base=https://github.com/AlgoNode/nodely-updater/releases/download/vX.Y.Z
   for f in nodely-updater-X.Y.Z.tar.gz SHA256SUMS SHA256SUMS.asc; do curl -fsSLO "$base/$f"; done
   curl -fsSLO https://raw.githubusercontent.com/AlgoNode/nodely-updater/vX.Y.Z/install-linux.sh
   sed -n '/BEGIN PGP PUBLIC KEY BLOCK/,/END PGP PUBLIC KEY BLOCK/p' install-linux.sh > updater-release.asc
   gpg --show-keys --with-fingerprint updater-release.asc
   gpg --dearmor -o updater-release.gpg updater-release.asc
   ```

2. Check that the fingerprint matches `B13C 12D9 898E 128C 1136 B022 931A B1B1 1249 1E63` from a second source.
3. Verify the checksum list.

   ```sh
   gpgv --keyring "$PWD/updater-release.gpg" SHA256SUMS.asc SHA256SUMS
   ```

4. Verify the archive.

   ```sh
   sha256sum -c SHA256SUMS
   ```

5. For a Git checkout, import the key once with `gpg --import updater-release.asc`. Then run `git verify-tag vX.Y.Z` and check that the signer fingerprint is `B13C 12D9 898E 128C 1136 B022 931A B1B1 1249 1E63`.

To replace NodeUp by hand, see [Update or remove NodeUp](USER-GUIDE.md#update-or-remove-nodeup). Cutting and signing a release is in [Publish a NodeUp release](GOVERNANCE.md#publish-a-nodeup-release).

## Telemetry events

NodeUp reports upgrade progress only when the node's algod telemetry points at Nodely (`https://tel.4160.nodely.io`) with a valid GUID, on mainnet or testnet. NodeUp sends its built-in bearer token. Each edge limits requests per source IP to one per second with a burst of 16. See [Telemetry](USER-GUIDE.md#telemetry) to turn it on.

| Network | Endpoint |
|---|---|
| Mainnet | `https://tel.4160.nodely.io/v1/mainnet-v1.0/upgrader` |
| Testnet | `https://tel.4160.nodely.io/v1/testnet-v1.0/upgrader` |
| Any other | Never reports |

| Phase | When |
|---|---|
| `Installed` | Once, after a new scheduler registration. Not on refresh or removal |
| `Heartbeat` | On an `apply` when the last accepted heartbeat is 24 hours old or missing |
| `Intent` | A new approved release is found, once per approval |
| `Started` | The release file is downloaded and hash-checked, and the booked start is within 300 s. Signature and content checks follow. If the window closes before the stop, no further event is sent |
| `Succeeded` | The health check passed. Also sent by a later poll whose recovery finishes the upgrade, after that pass's `Failed`. Recovery that restores the old build, and a rollback, send nothing |
| `Failed` | An `apply` ended with an error. `code` is `layout`, `authorization`, `recovery`, `preparation`, `apply` or `restart` |
| `UpgradePending` | An `apply` reads a pending contract upgrade it has not reported yet. Only an HTTP 202 marks a decision as reported in `state/last-reported-upgrades`. Older receivers reject this phase and NodeUp retries while it remains pending |

| Field | Value |
|---|---|
| `uuid` | The node's telemetry GUID, the same one algod telemetry uses |
| `phase` | One of the phases above |
| `tag`, `git_hash` | NodeUp release tag and full commit hash |
| `target` | Approved `algod` SHA-256, on upgrade events. On `UpgradePending`: the approved program hash (64 zeros for giving up upgrades) |
| `code` | Failure stage, on `Failed`. On `UpgradePending`: `gate`, `registry` or `renounce` |
| `os`, `arch`, `subsystem` | `linux`, `macos` or `windows`; `amd64` or `arm64`; `native` or `wsl` |
| `install_type` | `deb`, `rpm`, `archive`, `update-script`, `homebrew`, `func` or `nodekit` |
| `algod_version`, `nodekit_version`, `func_version` | When they can be read locally |

- Sending is best effort: 2 s timeout, only HTTP 202 counts, a failure never blocks an upgrade.
- Missed days produce one heartbeat, not several. A failed heartbeat is retried on the next poll.
- `preview`, `check` and `rollback` send nothing.
- A copy without a release archive or Git history has no build identity and sends nothing. The log says `Updater telemetry pending`.
- Upgrade events read `logging.config` on each send, so a change applies from the next poll. algod's own telemetry changes at its next restart.

Never sent by NodeUp: the telemetry name, account addresses, participation keys, the API token, recovery words, file paths, host names, error text and URLs.
