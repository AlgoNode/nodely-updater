# Validation

The Linux acceptance scenario upgrades an official 5.0.5-stable installation to 5.1.1-stable on a private network. It deploys the gate and delegation registry, proves a funding payment from each of three participation accounts, and books the exact node through their delegate. The suite checks that an unauthorized publisher cannot approve a release, removal invalidates an existing booking, and a booking for a subset of accounts cannot authorize the full node. After upgrade, it checks the binary hash, genesis, participation keys, configuration, advancing rounds and the repeat poll.

The delegated onboarding record identifies the host, signing scheme, wallet interaction and node lifecycle covered by each run. [Delegated acceptance results](tests/results/delegated-onboarding-2026-12-07.md)

| Environment | Coverage |
|---|---|
| Ubuntu 24.04 x86-64 on testbox | Official tarball, standalone `goal` controller, three real participation accounts on a private ledger. |
| Debian 12 disposable container | DEB in Docker is now a refusal case. Real DEB upgrades run in a Debian guest. [Active and stopped co-installations](tests/results/linux-multi-install-2026-12-06.md) |
| Rocky Linux 9 disposable container | RPM in Docker is now a refusal case. Supported RPM upgrades run in full-system guests. |
| Ubuntu 24.04 KVM guest on testbox | NodeKit v1.7.1 controlling a real systemd service across an exact DEB update. The FUNC test recreates the upstream Linux service layout with a dedicated service identity and binary directory. |
| Windows 11 Home x64, Windows PowerShell 5.1 | Real FUNC 5.5.4 service, private ledger, on-chain authorizations, NTFS and Task Scheduler. The retest verified the published GalaxyPay stable builds with development-channel banners. See the native FUNC retest below. |
| macOS 27.2.1 on an Apple M6 Mac mini | Six NodeUp installation/controller combinations passed on the physical host. The upstream tarball installer and both upgrade paths also passed. The production system scheduler delivered polls 300 seconds apart. Sleep/wake and reboot during an interrupted upgrade remain open. [macOS results](tests/results/macos-arm64-2026-12-06.md) |
| WSL2 on the same Windows 11 PC | Ubuntu 24.04 and AlmaLinux 9 private-ledger upgrades, with Windows Task Scheduler starting stopped distributions. See the WSL2 results below. |

The network fixtures preseed the exact manifest, archive and package signatures in the content-addressed cache. The private ledger also approves a manifest containing an unlisted URL while the official package is cached. The poll must refuse it without restarting the node or creating a journal. The fixtures need HTTPS access to the official release API for the initial provenance check. The Linux service fixtures exercise the node lifecycle independently of the FUNC graphical UI.

Run `TEST_LONG_REFUND=1 bash tests/delegation-registry.sh` to fund an enrollment with a 50,000-round grant lifetime, miss the payment proof horizon and refund at the first permitted round. Run `TEST_OFFHOST_REVOKE=1 bash tests/delegation-registry.sh` for revocation from the second node of a private consensus network.

## December 8 recovery and scheduler results

| Test | Observed result |
|---|---|
| Payment QR and contract refusals | ZBar decoded the exact destination and amount from both encoders for four amounts. The booking, registry and native Falcon suites identify the rejecting AVM instruction using the compiler's source map. |
| Operator rollback | On a private AVM 13 ledger, the operator renewed a grant and restored a retained 5.1.1 fixture with a distinct executable digest. Two systemd timer activations kept the same digest and PID. A fresh booking allowed another attempt. Run `TEST_ROLLBACK_POLLS=1 bash tests/delegation-registry.sh` with a systemd user manager. |
| Reboot during an archive swap | A QEMU guest persisted the swapping journal and rebooted. On the second boot, the target daemon started before the updater. Recovery checked its identity, restored the old digest, observed ledger progress and cleared the journal. Run `bash tests/reboot-recovery.sh /path/to/guest-kernel` on Linux. |
| Windows 11, PowerShell 5.1 | A replaced NTFS directory and a lingering process in the binary directory each prevented restoration. A real Windows Docker CLI targeting an unavailable local engine reproduced the original terminating error and passed with the fix. |
| Scheduler refresh and removal | A real systemd timer with an isolated unit name retained an operator edit when adopting a legacy service. The new timeout was 11,100 seconds. Removal exported the edited service. On Windows, Task Scheduler retained the native task's trigger and priority and exported both WSL task definitions on removal. The WSL task test used a disposable distribution name and exercised scheduling only. |

On the hosted macOS 15 runner, the registrar installed a launch daemon without arguments. Refresh preserved the operator's `Nice` setting and applied the new log path. Uninstall removed the job and saved the customized plist. [macOS acceptance run](https://github.com/AlgoNode/nodely-updater/actions/runs/47999055582/job/147249423748)

## Local checks

Run the complete offline Linux suite with `bash tests/check.sh` (includes PowerShell, TEAL compilation and the loopback configure fixture).

Run `TEST_BOOKING_LAG=1 bash tests/delegation-registry.sh` with Algorand 5.1.1 tools and PowerShell on PATH. The fixture reserves a five-minute window for a 6% validator and captures a block one second before its start. With the host clock three seconds inside the window, both clients wait and read the next private-ledger snapshot. They authorize the original booking when the block reaches the start and refuse a booking that expired or whose grant the owner revoked during the wait.

Run `TEST_STAKE_DRIFT=1 bash tests/delegation-registry.sh` to hold the validator balance fixed and vary online stake. Both clients must accept the permit at its recorded charge and skip it when online supply drops one microAlgo below the boundary. The companion `bash tests/bookings.sh` checks the default 5% reserve, partial reservations up to the 10% hourly cap, and majority changes that apply to future bookings.

`bash tests/install-macos.sh` checks the one-line installer's argument handling on every platform and, on macOS, plans both telemetry choices against the running node, verifying the detected adapter, delegate and expiry. Run it once per running installation (Homebrew and FUNC). `bash tests/install-linux.sh` does the same for Ubuntu/Debian: argument handling everywhere, then both telemetry choices against the running node, checking the adapter and controller. `tests/install-windows.ps1` checks the Windows installer's arguments everywhere and plans both telemetry choices on a host running FUNC. `tests/enroll-windows.ps1 -Config PROFILE -LastRound R -MnemonicOut FILE` drives the PowerShell non-interactive enrollment against a private ledger with the owner funding the escrow; any prompt fails the run. `TEST_AUTO_ENROLL=1 bash tests/delegation-registry.sh` drives the installer's non-interactive enrollment on a private ledger: a generated delegate, a fixed expiry, one owner payment and a stored live grant.

The configure fixture also runs the CLI in a pseudo-terminal. It checks the missing-`jq` refusal, the sequence of preflight messages, JSON and selected-path output, and plain scheduler logs. A dry apply must preserve the fixture PID and leave its state directory absent. On Windows, `tests/windows-logic.ps1` runs native PowerShell with `apply -Dry` against a profile with no daemon PID and verifies that the refusal creates no updater state.

```sh
bash tests/failures.sh
bash tests/sources.sh
pwsh -NoProfile -File tests/windows-logic.ps1
goal clerk compile -n contract/approval.teal
goal clerk compile -n contract/clear.teal
systemd-analyze verify examples/systemd/nodely-updater.service examples/systemd/nodely-updater.timer
```

The Bash failure suite covers partial transfers, DNS errors, mirror fallback, corrupted cache, insecure URLs, pacman ownership, lock inheritance, an interrupted file replacement and a configuration change during recovery. The expired-key case signs a blob with a short-lived disposable OpenPGP key in the past and uses the real local verifier. The PowerShell suite checks bounded downloads, HTTPS policy, cached content, journal writes, and expired and revoked gates. Pass `-Archive PATH` to include the GalaxyPay 5.1.1 archive check.

Run `bash tests/sources.sh --live` to verify a real Algorand release record and follow the repository-scoped download redirect for its DEB signature. Run `pwsh -NoProfile -File tests/windows-logic.ps1 -LiveSources` to verify the GalaxyPay release record, download the official Windows archive and check its daemon digest. The offline checks cover other repositories, wrong versions, mismatched hashes, signatures and disallowed redirects.

## Five-minute scheduling on Linux

The Linux records include measured intervals and start windows, per-controller binary swaps, interrupt and resume tests, and scenario coverage. [Full testbox matrix](tests/results/linux-full-2026-12-05.md) · [Initial booking runs](tests/results/linux-booking-2026-12-05.md)

Run the following on a disposable Linux host with `goal`, `kmd`, `algod`, `algocfg`, `algokey`, Python 3, and a systemd user manager. The fixtures generate their own accounts and private ledgers. The signed setup calls belong to the test harness. The scheduled updater uses read-only algod requests.

```sh
bash tests/check.sh
bash tests/native-f1.sh
NODEUP_TEST_RETI_POOL=1 bash tests/bookings.sh
bash tests/five-minute-timer.sh
bash tests/booked-upgrade.sh /path/to/node_stable_linux-amd64_5.0.5.tar.gz /path/to/node_stable_linux-amd64_5.1.1.tar.gz
```

Add `small` as the third argument to `booked-upgrade.sh` to exercise a 0.6% validator. The optional `NODEUP_TEST_RETI_POOL=1` case funds an application account with 2% of the private network stake, registers its real participation keys, advances a protocol lookback and checks the owner consent through the production updater.

The booking suite uses twenty small validators to check four-minute spacing, the shared ordinary and priority ceiling, the last partial hour of the rolling horizon, and governance changes to both quotas and the strict stake threshold. It also covers first available and requested hours, capacity shared across releases, native multi-account delegation, the Réti registry ABI and pool assignments, cancellation, close/clear behavior and reuse of a calendar row. With `pwsh` on PATH it also runs the native FUNC registry decoder against the private ledger. The two timer tests use the shipped five-minute calendar and host-specific delay. The booked upgrade fixture provisions separate binaries for the 6% validator and its peer, verifies both official archives, checks the old PID through slot opening, and checks the start time, new executable digest and follow-up poll.

### Reproduce the extended Linux tests

On the disposable scheduling host, set `old` and `new` to absolute paths to the official 5.0.5 and 5.1.1 Linux amd64 archives. Each booking run creates a private ledger. Allow the Réti pool to complete its voting-balance lookback. To model a validator with a warm official cache, set `NODEUP_TEST_RELEASE_RECORD` to a previously downloaded official v5.1.1 release record.

```sh
bash tests/scheduler-identity.sh
NODEUP_TEST_ARCHIVE="$new" bash tests/scheduled-ledger.sh
for mode in small booked reti; do bash tests/booked-upgrade.sh "$old" "$new" "$mode" || exit 1; done
for change in cancel pause withdraw replace overrun missed future long-run; do
    NODEUP_TEST_TRANSITION=$change bash tests/booked-upgrade.sh "$old" "$new" || exit 1
done
for change in recovery diverge rotate expire cohost; do
    NODEUP_TEST_TRANSITION=$change bash tests/booked-upgrade.sh "$old" "$new" small || exit 1
done
```

For system service tests, create one fresh Debian or Rocky Linux KVM/QEMU guest per installation. Place the checkout under a root-owned path such as `/opt/nodeup`, remove group and other write permissions and create `/run/nodeup-qa-guest`. Expose the release archives, packages, detached signatures, vendor keyrings and private network template from the package procedure below through a guest-accessible fixture server. Serve the published NodeKit v1.7.1 executable as `nodekit` on amd64 or `nodekit-arm64` on arm64. Use each official upstream package filename. In each guest, run the row for its installation and controller. A Debian NodeKit guest uses the following command.

```sh
export NODEUP_FIXTURE_ORIGIN=http://10.0.2.2:8787
bash /opt/nodeup/tests/linux-guest.sh deb-nodekit
```

For CPU-emulated ARM64 guests, the ordinary run uses the same release, controller and freshness checks. For the slower-round diagnostic, the fixture server can supply a private template with a `Consensus` object containing the full upstream parameters keyed by the genesis protocol. The 65-second run set `DynamicFilterTimeout=false`, `AgreementFilterTimeoutPeriod0=65000000000`, `AgreementDeadlineTimeoutPeriod0=72000000000` and `MaxTimestampIncrement=3600`. Set `NODEUP_TEST_ROUND_WAIT_SECONDS=180` for the harness’s round-progress assertions. Keep the shipped updater and five-minute timer settings.

The supported rows are `archive-goal`, `archive-systemd`, `func-systemd`, and `deb-` or `rpm-` with `goal`, `systemd` or `nodekit`. The real system timer calls the installed updater. The fixture checks the installed daemon, local rounds, participation keys, configuration and repeat poll.

- In a fresh DEB or RPM systemd guest, set `NODEUP_TEST_PACKAGE_INTERRUPTION=1` to kill a scheduled install after the package manager writes its target. Set `NODEUP_TEST_REVOKE_AFTER_STOP=1` to have the independent peer submit the publisher votes while the validator is stopped. In a separate guest, set `NODEUP_TEST_STOP_BEFORE_PACKAGE=1` with `NODEUP_TEST_PACKAGE_INTERRUPTION=1` to kill the worker before the write, corrupt one old package file, verify refusal, restore that file and observe the next timer.
- For compatible amd64 archive or FUNC rollback, also supply the 5.0.4 official archive and set `NODELY_TEST_ROLLBACK=1`. Set `NODEUP_TEST_ARCHIVE_CRASH=1` to interrupt both the upgrade and the rollback after the first binary rename. Run `tests/guest-layout.sh` after the FUNC rollback to exercise owner, port, permission and dedicated-service checks.
- For guest suspend, run `booked-upgrade.sh` as a user with `NODEUP_TEST_TRANSITION=suspend` and `NODEUP_TEST_SLEEP_MARKER` set to a guest file. The file records the start, end, PID and unit. Suspend the guest before the start, check the QEMU monitor for the suspended state, then send `system_wakeup` after the end. Inspect the guest timer journal and the kernel’s suspend entry and exit.
- For reboot, set `NODEUP_TEST_KEEP_TIMER=1` and run the archive systemd row with a guest service start hook that pauses once when the journal reaches `starting`. Persist the independent peer’s start configuration, reboot the guest and verify a different boot ID, the target digest, local ledger progress and journal removal on the persistent timer.

## Reproduce Docker package-installation refusals

From a checkout with `gh`, Docker, GnuPG and network access, create a new scratch directory. The scripts mount the fixtures read-only and use separate disposable containers.

```sh
fixtures=$(mktemp -d)
mkdir "$fixtures/src"
git archive HEAD | tar -x -C "$fixtures/src"
for version in 5.0.5 5.1.1; do
  gh release download "v${version}-stable" -R algorand/go-algorand -D "$fixtures" \
    -p "algorand_stable_linux-amd64_${version}.deb*" -p "algorand-${version}-1.x86_64.rpm*"
done
cp tests/fixtures/upgrade-network.json "$fixtures/template.json"
curl -fsSL https://releases.algorand.com/key.pub -o "$fixtures/release.asc"
curl -fsSL https://releases.algorand.com/rpm/rpm_algorand.pub -o "$fixtures/rpm.asc"
gpg --show-keys --with-fingerprint "$fixtures/release.asc" "$fixtures/rpm.asc"
```

Compare primary fingerprints with your independent trust records before continuing. For the tested releases they were `611DE94A396F01359C72AF56EDACD29DA10A4EA6` for the developers' key and `1393C1B569ED363091FDBB6622999ED991A8BA41` for RPM.

```sh
gpg --dearmor -o "$fixtures/release.gpg" "$fixtures/release.asc"
gpg --dearmor -o "$fixtures/rpm.gpg" "$fixtures/rpm.asc"
docker run --rm -v "$fixtures:/fixtures:ro" debian:bookworm-slim sh /fixtures/src/tests/container-packages.sh deb
docker run --rm -v "$fixtures:/fixtures:ro" rockylinux/rockylinux:9-minimal sh /fixtures/src/tests/container-packages.sh rpm
```

With a standalone Linux archive fixture and a user systemd manager, set `NODELY_TEST_GOAL_TIMER=1` when running `tests/private-chain.sh`. The real example timer and service perform the authorized upgrade. The test checks the same daemon PID and advancing rounds 30 seconds after the job exits, then checks the next poll. Verified locally on systemd 259 with the official 5.0.5 and 5.1.1 archives.

The compatible-patch rollback run used 5.0.4 → 5.0.5 with `NODELY_TEST_RELEASE_VERSION=5.0.5 NODELY_TEST_GOAL_TIMER=1 NODELY_TEST_ROLLBACK=1`. The timer upgraded the node, the validator canceled its gate, and explicit rollback restored the previous digest and an advancing ledger. The 5.1.1 → 5.0.5 return encountered an incompatible participation database and retained its recovery journal.

The systemd runner is `tests/systemd-vm.sh`. Use a fresh disposable Ubuntu KVM guest with the same fixtures at `/fixtures`, both official node tarballs and the NodeKit v1.7.1 Linux amd64 executable named `nodekit`. Create `/run/nodely-disposable-vm` inside that guest and run the script as root. It creates private ledgers and replaces the guest's Algorand service definition. Destroy the guest after the run.

## Native host acceptance

### Windows 11 x64 results, 2026-12-04

This run used one Windows 11 Home x64 PC, build 26300, with Windows PowerShell 5.1. W1 covered native FUNC. W2–W10 covered WSL2. The evidence file includes selected console output, the daemon hashes and final ledger round for each completed upgrade, and hashes of the tested source files. [Run evidence](tests/results/windows-x64-2026-12-04.txt)

The test ran the GalaxyPay 5.0.5 daemon under the published FUNC `NodeServiceV2.exe` wrapper as `NT SERVICE\Algorand Node`. Its private ledger held three participation accounts. The creator deployed the repository contract and approved the SHA-256 of the official 5.1.1 daemon and its test manifest. A validator's gate call confirmed at round 44 of that private ledger (TXID `ZVMYLBMT5IC4A74G3BLFCONH2Y4GYBUCYVVD5G2VRFYZMEYSSKUA`).

| Case | Observed result |
|---|---|
| Approved 5.0.5 → 5.1.1 upgrade | **Failed before shutdown.** The GitHub archive digests matched, but the live API reported `5.0.5.dev` and the target executable printed `5.1.1.dev`. Both `check` and `apply` refused the release. The original process retained PID 9616 and no installation journal was created. The 5.0.4 archive also reported `dev`. The native FUNC retest below supersedes this initial result. |
| Real contract and host refusals | Closed gate, non-creator approval, invalid expiry, release removal and reapproval, validator cancellation, conflicts, two agreeing validators, and an expired gate behaved as expected. Refusals also covered incorrect PID and listener, pinned-port mismatch, shared/adopted FUNC markers, automatic update mode, permissive state ACLs and concurrent apply. |
| Native filesystem and recovery | A locked executable retained its original contents and replacement succeeded after unlock. A seeded starting journal survived health-check failure against the real daemon. Recovery and rollback logic passed with fixtures. |
| Windows scheduler | The shipped task exited 1 before opening the log. A diagnostic task confirmed `SYSTEM` had effective execution policy `Restricted` and received a `PSSecurityException`. A temporary task with process-scoped `RemoteSigned` completed a closed-gate poll as `SYSTEM`, rotated its log and exited 0. No machine-wide execution policy change was required for this comparison. |
| Public recovery | Both live endpoints returned the same mainnet block hash at round 67,576,078, the same sample application approval-program digest and an absent sample gate. The PowerShell recovery decision also reached same-round agreement at 67,577,000 using simulated stalled-local responses, sample app 552635992 and its program digests, and a sample account with no gate. Fixtures separately exercised active authorization, provider failures and disagreements, local key eligibility and inclusive gate expiry. |
| Relocated data | A physical copy of the private ledger under a different path without spaces passed service startup, `configure` and closed-gate `apply`. Starting the real FUNC wrapper with a space-containing path to the same private data left the service stopped with no daemon child. Restoring the default path restarted the service and the ledger advanced from round 294 to 295. |
| Host restart with an outstanding journal | After a physical Windows restart, the updater read the seeded journal and restarted the stopped native FUNC service. The build health check failed as expected and the journal’s SHA-256 stayed the same. |

Additional native checks passed on this host.

| Check | Observed result |
|---|---|
| Release cache and mirror faults | The cached official release record worked offline. An incorrect digest and an unlisted URL were refused with the cache populated. With an injected primary-mirror outage, the second mirror supplied the expected bytes. Corrupt cached and downloaded bytes failed verification. The archive reader also refused a malformed archive. |
| FUNC settings and binary identity | Both `notify` and `manual` reached the closed-gate result. `auto`, the adopted-node marker `algorand.json`, and the shared-node marker `voi.data` each stopped the check. With a second copy of `algod.exe` under a custom `FUNC_DATA_DIR`, the wrapper still launched the original executable and `configure` rejected the mismatch. |
| Authorization boundaries | The private contract rejected expiry arguments 0 and 90000. A gate expiring at round 260 was closed at 261. In PowerShell fixtures, a gate stayed open at the expiry round and closed one round later. No local keys, a future or expired voting range, and an expired effective participation range each produced an empty target. Enabling public recovery on the private genesis was refused. |
| Scheduler settings | The registered task exposed `SYSTEM`, `IgnoreNew` and `StartWhenAvailable`. A separate state-lock test rejected concurrent `apply`. The two scheduler executions and their exit codes are recorded above. |

### Native FUNC retest and package signing keys

On the same Windows 11 PC, the dedicated FUNC service started GalaxyPay 5.0.4 on a fresh private ledger. After on-chain authorization, `check` verified 5.0.5 and `apply` installed it. The daemon reached round 76. The next poll kept PID 9284. After the validator canceled the gate, rollback restored the original 5.0.4 executable and the ledger reached round 86. A new authorization installed 5.0.5 again and the ledger reached round 120. Task Scheduler then ran the authorized 5.0.5 → 5.1.1 upgrade as SYSTEM with process-scoped RemoteSigned. The worker exited 0, the private ledger reached round 274, and a subsequent poll preserved PID 7340. The test harness timed out at six minutes during the binary swap. Monitoring the original worker through exit confirmed completion.

After gate cancellation, a 5.1.1 → 5.0.5 rollback restored the exact 5.0.5 executable. The service stopped because 5.1.1 had migrated the participation registry to schema 2 and 5.0.5 supports only schema 1. The updater retained the rollback journal in `rollback-starting`.

The key-rotation regression uses real OpenPGP signatures and a simulated publisher response. It covers operator-authorized key rotation, refusal of a missing keyring or a different signer, vendor-key rotation with no pin, and offline verification. Run `bash tests/key-rotation.sh --embedded` with `rpmbuild` and `rpmsign` to exercise a signed RPM against isolated RPM databases. A separate live test on the same PC used Cygwin package tools and fetched Algorand’s published keys over HTTPS. Both official 5.1.1 package signatures verified from a cold key cache. The RPM embedded signature initially reported `NOKEY` and verified after importing its signer into a disposable RPM database. An RPM transaction preflight also passed with fixture dependency records and the Cygwin OS check disabled. The empty-database preflight separately rejected the unmet Linux dependencies. To repeat the live RPM signature checks, run `bash tests/key-rotation.sh --rpm PACKAGE SIGNATURE` with the published files. The test uses a disposable database. [Key rotation test](tests/key-rotation.sh) · [Run evidence](tests/results/windows-x64-2026-12-04.txt)

### WSL2 on the Windows 11 x64 host

WSL 3.0.5 ran disposable Ubuntu 24.04 and AlmaLinux 9 distributions on the same PC. For each passing upgrade below, the updater checked a validator’s authorization on a private ledger, installed the official 5.1.1 release over 5.0.5, verified the daemon and advancing rounds on the original genesis, and accepted the next poll as already installed.

| Installation | Controller | Observed result |
|---|---|---|
| W2 Ubuntu DEB / W3 AlmaLinux RPM | NodeKit v1.7.1 with systemd | Both upgraded. The final status showed rounds 50 and 47 respectively. |
| W4 Ubuntu DEB / W5 AlmaLinux RPM | Direct systemd control | Both upgraded. Ubuntu used the explicitly configured `algorand@qa.service` instance and reached round 51. AlmaLinux used `algorand.service` and reached round 48. |
| W6 Ubuntu DEB / W7 AlmaLinux RPM | `goal` with systemd disabled | Both upgraded. The package transaction ran as root and the service account owned the node. The final status showed rounds 52 and 46 respectively. |
| W8 Ubuntu archive | `goal` as the ordinary Linux data owner, with systemd disabled | The authorized upgrade reached round 54. |
| W9 Ubuntu archive | Direct systemd control with the shipped timer and service templates | An overdue persistent hourly timer ran the approved upgrade and reached round 49. The test backdated the timer stamp, removed jitter and pointed the service at the private installation. |
| W10 dedicated Linux FUNC layout on AlmaLinux | `algorand.service` under a dedicated service identity | The official Linux tools in `/usr/share/func/bin` upgraded and reached round 53. This fixture recreated the Linux service layout. The FUNC GUI was outside its scope. |

Windows Task Scheduler ran as the account that registered the distributions. For both NodeKit installations and the ordinary-user archive, the first invocation on a stopped distribution exited 1 before the daemon had a PID. A second invocation after an eight-second delay exited 0 and logged that the approved daemon was already installed.

The standalone and systemd archive nodes both answered immediately after their scheduled polls. With the Windows clients closed, neither distribution appeared in `wsl.exe --list --running` 65 seconds later. With a foreground Windows WSL client kept open on AlmaLinux, the same daemon PID survived and the ledger advanced from round 53 to 76 over 65 seconds.

The WSL recovery decision returned an empty gate after both public sources agreed at round 67,576,988. The test simulated a stalled local node and used sample application 552635992, its program digests and the zero address. Other polls stopped after exhausting the consistent-round retries or receiving HTTP 400 for a block header. A final run with the other upgrade tests finished also exhausted the four retries. Both providers served the previously failed header in a later request. No public transaction was submitted.

A separate AlmaLinux archive test upgraded 5.0.4 to 5.0.5. After the validator canceled the gate, explicit rollback restored the exact 5.0.4 daemon digest and the private ledger reached round 54. In a separate Ubuntu run, a real APT hold blocked an authorized update before shutdown. The daemon kept its PID and digest, and the updater created no journal. Removing the hold allowed the same authorization to upgrade the node. The WSL gate and failure suites also passed.

Before the host reboot the first WSL import returned `HCS_E_SERVICE_NOT_AVAILABLE`. After the reboot both distributions imported. The first W3 setup lacked the RPM dependency `dnf-automatic`, and a retry encountered its existing scratch directory. The completed W3 result above used the corrected setup. In the foreground-client test the first poll refused a stale ledger. A later poll succeeded after startup. A separate read-only RPC comparison confirmed that both providers returned the same historical block hash at round 67,576,918 and the same sample application creator and programs.

### Coverage limits of the December 4 run

| Planned check | Evidence available from this run |
|---|---|
| Per-installation lifecycle | W2–W10 have the original and installed daemon digest, final genesis hash and round, health verification and subsequent no-op. Each private-chain run also refused a cached artifact with an unlisted URL and conflicting validator gates. A cold scheduled poll encountered an already-upgraded node. A full WSL upgrade initiated from a cold Windows task remains unverified. The logs do not establish, for every row, zero network downloads on a closed gate, a before/after comparison of all keys and configuration, or the same PID across the no-op. |
| Native FUNC upgrade, recovery and relocation | The retest verified native activation, same-PID no-op and a compatible operator rollback. A complete upgrade under a relocated FUNC root with spaces remains unverified. |
| Authorization and release faults | The shared vectors covered active, expired, revoked, conflicting, malformed and unregistered-key cases. The RPC fixtures also covered provider outage, wrong network, moving rounds, block hash and gate disagreement, and incomplete account state. A live mainnet gate authorizing an upgrade, independent comparisons for every proposed account/target/binding mutation, duplicate keys for one account, and revocation during staging have no individual host result. Testing an expired effective key range did not exercise an actual suspended mainnet account. |
| Package and archive faults | The run verified signed DEB and RPM upgrades, a real APT hold, an archive rollback, and the Bash fault suite, including simulated pacman ownership and interrupted archive replacement. Forced APT dependency changes, failed RPM upgrade preflight, interrupted live package transactions, and a live rollback of the dedicated Linux FUNC layout have no individual host result. Wrong architecture, downgrade and optional archive/FUNC signature enforcement also have no individual Windows-host result. |
| Service and scheduler fault injection | Wrong daemon executable, listener and pinned port were exercised. An isolated wrong-service-parent injection, a port change during a native upgrade, and interruption of every live stop/swap/start phase remain unverified. The in-distro timer ran W9 with systemd controlling the daemon. A WSL in-distro timer running the `goal` controller, a forced overlap between two scheduled invocations, physical sleep/resume, and Windows missed-trigger catch-up after sleep remain unverified. |
| Platform scope | x64 native FUNC and x64 WSL2 only. The Linux FUNC case recreated its service layout. Adopted and shared FUNC markers were refusal tests. An upgrade of an actually adopted installation through its original manager remains unverified. ARM64 and the Linux FUNC GUI were outside this run. |

The PowerShell, Bash decision and Bash failure suites passed. Their individual assertions and expected refusals are in the test sources. [PowerShell suite](tests/windows-logic.ps1) · [Shared gate cases](tests/fixtures/gates.json) · [Bash decision suite](tests/gates.sh) · [Bash failure suite](tests/failures.sh)

Cleanup removed the native test services and ledgers, scheduled tasks, all four disposable WSL distributions, the WSL installation and the Windows test directory. Both Windows optional features reported disabled and requested a restart to finish. The recorded run ended before a second restart.

### Windows 11 retest on December 5

The native FUNC 5.5.4 wrapper ran a private node from a relocated installation with spaces in its path. With the validator gate closed, configure, check and apply made zero release calls and preserved PID 5596. With the gate open, the dry run kept that PID through rounds 32–96. Applying the upgrade changed the PID to 8832, preserved the participation keys and configuration, and cleared the journal. The next poll kept PID 8832. After cancellation, rollback restored the original 5.0.4 digest and reached round 214 on the same genesis. Launching the same executable outside the service wrapper failed the parent-process check. [Native run evidence](tests/results/windows-x64-2026-12-05.txt)

#### Installation results on the supplied Windows 11 x64 PC

The lifecycle column covers closed-gate behavior, an authorized dry run, the exact installed digest, and a second poll with the same daemon PID. Each passing run also compared the genesis, participation keys and configuration. The host sleep test is tracked separately below. [December 5 console evidence](tests/results/windows-x64-2026-12-05.txt)

| ID | Installation and controller | December 5 lifecycle | Additional evidence |
|---|---|---|---|
| W1 | Native Windows FUNC 5.5.4 service | ✓ Default and relocated roots | Manual and notify modes, compatible rollback, three interrupted phases, SYSTEM task overlap and log rotation. |
| W2 | Ubuntu DEB with NodeKit | ✓ Warm and cold | Windows Task Scheduler woke the stopped distro and upgraded a FUNC-adopted installation through NodeKit and dpkg. A second cold run refused a stale ledger and succeeded once local blocks were fresh. |
| W3 | AlmaLinux RPM with NodeKit | ✓ Warm and cold | Verified the signed RPM and installed version. The scheduled no-op kept the same daemon PID after a cold upgrade. |
| W4 | Ubuntu DEB with a named systemd unit | ✓ | APT refused an extra package removal. Recovery retained the journal for an unpacked DEB and completed after configuration. |
| W5 | AlmaLinux RPM with systemd | ✓ | Dependency refusal kept the old PID. A subsequent apply recovered an interrupted installation. |
| W6 | Ubuntu DEB with `goal`, without systemd | ✓ | Root installed the package and controlled the daemon as `algorand`. |
| W7 | AlmaLinux RPM with `goal`, without systemd | ✓ | Verified the new RPM version and daemon digest. |
| W8 | Ubuntu archive with owner-run `goal`, without systemd | ✓ Cold | The scheduled poll refused a 1,549-second-old tip. It succeeded after the local chain became fresh. The upgraded process also survived 70 seconds without interactive clients. |
| W9 | Ubuntu archive with systemd | ✓ | The persistent in-distro timer installed the approved archive and its service exited 0. |
| W10 | Dedicated Linux FUNC with systemd in WSL | ✓ | FUNC 5.5.4 created the Ubuntu unit and ran the daemon as `func-node`. An AlmaLinux service-layout run also passed. |

A separate ordinary-user Ubuntu systemd timer exercised the `goal` controller. It refused the default service cleanup mode. With the shipped `KillMode=process` drop-in, the upgrade succeeded and the new PID continued producing blocks 30 seconds after the job exited. [Timer test](tests/goal-timer.sh)

All ten installation lifecycles passed. **The physical sleep/wake test failed.** The PC required a power cycle. Windows recorded an unexpected shutdown during the sleep transition, and both the wake timer and the hourly updater showed zero runs at inspection. Catch-up after a successful resume remains unverified. The original power plan and wake-timer settings were restored. Reboot with a pending journal was exercised on December 4. [December 4 console evidence](tests/results/windows-x64-2026-12-04.txt)

#### Fault and recovery coverage

| Planned area | Windows x64 host evidence |
|---|---|
| Validator authorization | Native and WSL private-ledger runs exercised creator-only approval, absent opt-in, cancellation, release removal, reapproval and validator conflicts. Shared decision vectors exercised local key eligibility, duplicate keys and two agreeing validators at the expiry boundary. Each implementation also rejected an on-chain cancellation during staging while the old daemon continued running. |
| Optional mainnet recovery | Native and WSL fixtures exercised a healthy local node, recovery disabled, catchup, stale and unsupported rounds, local-only key inventory, missing or inconsistent provider responses, and a protocol-suspended account with retained voting keys. The suspension fixture required both an eligible local key and a gate. Native post-install health and WSL health checks required local progress. Live mainnet checks used public reads of sample application 552635992 and an account with an absent gate. PowerShell observed agreement at round 67,583,891 and Bash at 67,583,857. |
| Release and package verification | Native and WSL checks covered an unlisted origin or redirect, transfer interruption, mirror failure, bad bytes, stale cache and cached verification offline. Both package formats verified real signed releases. Key-rotation tests exercised an initially missing signer, offline reuse and rejection of an unrelated signer. Wrong architecture, downgrade and required-signature refusals kept the native FUNC and WSL archive daemons running. |
| Native FUNC service and files | The tests rejected a wrong service parent, executable or listener, a pinned-port mismatch, permissive state ACLs and concurrent updates. Automatic discovery followed a real port change. A locked file, three interrupted journal phases, explicit compatible rollback and an incompatible rollback with a retained journal were exercised. |
| WSL installation ownership and recovery | The real FUNC adoption record identified the existing DEB installation. The dedicated FUNC adapter refused adopted and shared Voi markers and automatic updates. A fixture exercised pacman ownership. Package tests covered an APT hold, an unexpected dependency change, RPM transaction failure, interrupted installation, recovery from an unpacked DEB, and refusal to restart until the RPM database matched the installed binary. Both the ordinary-user archive and the manager-created Linux FUNC service recovered from partial file replacement and completed explicit rollbacks. |

The suspension fixture models the consensus transition to `Offline`, with incentive eligibility cleared and voting keys retained. [Algorand staking protocol](https://dev.algorand.co/concepts/protocol/staking-rewards/) · [Suspended account fixture](tests/fixtures/suspended-account.json)

Console evidence distinguishes real service, package and ledger operations from injected errors and simulated RPC responses. [December 5 results](tests/results/windows-x64-2026-12-05.txt) · [December 4 results](tests/results/windows-x64-2026-12-04.txt)

### Native Falcon-1024 contract transactions

Run `bash tests/native-f1.sh` with the Algorand 5.1.1 tools on `PATH`. Its ephemeral development ledger confirms top-level native F1 signatures, registered and rekeyed validators, every supported majority threshold, guardian rotation, withdrawal of a release, pause and fresh consent, and immutability. It checks the funded application account’s spending authority after the governance operations. Build the Algorand TypeScript with `cd contract && bun install --frozen-lockfile && bun run build && python3 artifacts.py --check` to reproduce the pinned programs and ARC-56. [Integration test](tests/native-f1.sh)

### Participation-key registration scenarios

The shared gate cases run through the Bash and PowerShell decision functions using both a healthy local ledger and a node stalled at round 5 with both RPCs serving round 10. They cover rotated and unregistered keys, cleared registration, split vote and selection keys, inclusive validity boundaries, and a key that expired between the local and public rounds. Additional recovery cases exercise protocol suspension and two providers returning different registrations even when both pairs exist locally. The repository test suite and the fixture suite on Windows 11 with Windows PowerShell 5.1 passed on December 5. [Scenario matrix](SCENARIOS.md) · [Shared cases](tests/fixtures/gates.json)

### Acceptance procedure

For each supplied macOS, Windows or WSL host, record the installed controller, service identity, data directory, executable and architecture. Use a disposable network or canary node. Confirm a closed gate, a verified dry run, a successful exact upgrade and a subsequent no-op. Then exercise a revoked gate, a blocked primary mirror, interrupted service startup, a machine reboot with an outstanding journal, and a missed five-minute poll. On macOS include Homebrew tap drift and the FUNC system launch daemon. On Windows include locked executables, the FUNC service wrapper, protected ACLs, Task Scheduler's SYSTEM identity, and a stopped WSL distro.
