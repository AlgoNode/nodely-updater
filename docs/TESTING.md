# Validation

This file is mainly for contributors and reviewers. If you run a validator and want to install NodeUp, read the [README](../README.md) and the [user guide](USER-GUIDE.md).

## Status at a glance

- Current NodeUp version: 0.5.15. The mainnet gate 3814814814 is live.
- Booked upgrades 5.0.5 → 5.1.1 on **public testnet**: [macOS](../tests/results/macos-testnet-upgrade-2026-12-12.md) and [Windows FUNC](../tests/results/windows-testnet-upgrade-2026-12-12.md) passed; [Linux DEB](../tests/results/linux-installer-2026-12-12.md) upgraded with defects that later releases fixed.
- No node has been upgraded on mainnet yet. The other upgrades below ran on a **private test ledger**.
- The upgrade exercised everywhere is algod 5.0.5 → 5.1.1. Compatible rollback 5.0.5 → 5.0.4 works. Rollback 5.1.1 → 5.0.5 fails because 5.1.1 migrates the participation database. The updater then keeps its journal and the node stays stopped.

### Support and test matrix

How tested: **real host** = a physical or rented machine; **VM** = a KVM/QEMU guest; **WSL2** = a WSL2 distribution on a real Windows 11 PC; **container** = Docker; **CI** = GitHub Actions runners only.

| Platform and installation | How tested | Date | Result |
|---|---|---|---|
| Ubuntu/Debian DEB, x86-64: systemd, NodeKit v1.7.1, `goal` | VM; WSL2 | 2026-12-05; WSL2 12-04/05 | Passed. [Linux matrix](../tests/results/linux-full-2026-12-05.md) |
| RHEL-family RPM (tested on Rocky Linux 9 and AlmaLinux 9; Fedora not tested), x86-64: systemd, NodeKit, `goal` | VM; WSL2 | 2026-12-05; WSL2 12-04/05 | Passed. No one-line installer for RPM hosts. [Linux matrix](../tests/results/linux-full-2026-12-05.md) |
| Linux standalone archive, x86-64: `goal`, systemd | Real host (Ubuntu 24.04); VM; WSL2 | 2026-12-05 and 2026-12-12 | [Archive with goal in KVM](../tests/results/private-chain-2026-12-12.md) passed on December 12. Earlier tests included 0.6% and 6% bookings. [Linux bookings](../tests/results/linux-booking-2026-12-05.md) |
| Algorand native installer (`update.sh`), Linux amd64 and macOS arm64 | Real host | 2026-12-06 | Passed. [Native installer](../tests/results/native-installer-2026-12-06.md) |
| Linux FUNC layout (`/usr/share/func`), systemd | VM (recreated layout); WSL2 with the real FUNC 5.5.4 manager | 2026-12-05 | Passed. The one-line installer on a Linux FUNC host is not tested. [Linux matrix](../tests/results/linux-full-2026-12-05.md) |
| Two installations on one Linux host | VM (Debian 12) | 2026-12-06 | Passed. [Linux multi-install](../tests/results/linux-multi-install-2026-12-06.md) |
| Linux ARM64 (all combinations) | VM with CPU emulation only | 2026-12-05 | 2 of 9 upgraded under slow private consensus. 7 refused a stale tip or inconsistent snapshot, retained 5.0.5 and had no transaction journal. [Linux matrix](../tests/results/linux-full-2026-12-05.md) |
| Docker / container | Container | 2026-12-06 | Refused by design. On 2026-12-05, separate DEB and RPM container runs completed the upgrade under `goal`; the refusals are recorded from 2026-12-06. [Docker refusals](#reproduce-docker-package-installation-refusals) |
| macOS Apple Silicon: archive (`goal`, launchd), FUNC, Homebrew (`goal`, launchd, NodeKit) | Real host (two Macs) | 2026-12-06, 12-08 | Passed. [macOS acceptance](#macos-acceptance) |
| macOS Intel (x86-64) | Rosetta on Apple Silicon only | 2026-12-06, 12-08 | Passed under Rosetta. No physical Intel Mac. |
| macOS one-line installer (Homebrew, FUNC) | Real host, private ledger | 2026-12-09 | Passed with NodeUp 0.5.3 after two installer defects found by the run were fixed in the same session (release-guard SIGPIPE, missing LibreSSL `sha512-256`). The FUNC layout was a `/usr/local/share/func` root with the Homebrew binaries. [macOS installer run](../tests/results/macos-installer-2026-12-09.md) |
| Windows 11 native FUNC 5.5.4, x64, default and relocated root | Real host | 2026-12-04, 12-05 | Passed after the December 5 retest. [Native host acceptance](#native-host-acceptance) |
| Windows one-line installer on FUNC, x64 | Real host, private ledger | 2026-12-09 | Passed on a hand-built FUNC layout: no Algorand installation was present, so the GalaxyPay go-algo-win 5.1.1 package was unpacked to `%ProgramData%\func`. gpg was absent, so the release signature was skipped and only the digest was checked. Three installer defects found by the run were fixed in the same session. [Windows installer run](../tests/results/windows-installer-2026-12-09.md). On 2026-12-10 the download-and-verify step alone ran with GnuPG 2.5.19: 0.5.6 stopped there, the fixed installer accepted the good signature and refused an altered checksum list. [Signature check](../tests/results/windows-signature-2026-12-10.md) |
| Windows Server | CI only (`windows-2022`) | Every pull request and push to `main` | PowerShell logic suite and installer arguments |
| Windows 11 x64, Windows PowerShell 5.1, next-gate clients | Real host, no NodeUp installed | 2026-12-11 | `tests/windows-logic.ps1` passed (27 checks). `tests/install-windows.ps1`: argument checks passed, the plan stopped (no registered participation key). Signature cases not run (no `gpgv.exe`). [Final verification](#final-verification-2026-12-11) |
| WSL2: Ubuntu DEB, AlmaLinux RPM, archive, Linux FUNC layout | WSL2 | 2026-12-04, 12-05 only | Passed then. Not retested since v0.5.0. [WSL2 results](#wsl2-on-the-windows-11-x64-host) |
| Linux one-line installer on a real testnet node (Ubuntu 26.04) | Real host, Algorand testnet | 2026-12-09 | NodeUp 0.5.3 install and grant passed twice. No node upgrade. [Testnet run](../tests/results/testnet-2026-12-09.md) |

Continuous integration runs once on every pull request and on every push to `main` or a release tag: offline suites, private ledgers and a QEMU reboot test on five `ubuntu-24.04` runners in parallel (matrix groups `checks`, `ledger-refund`, `ledger-tiers`, `ledger-bookings`, `ledger-upgrades`; `tests/ci-offline-groups.py` checks that every step runs in exactly one), the two early-upgrade runs on two more `ubuntu-24.04` runners in parallel, the macOS installer checks and the launchd lifecycle on `macos-15`, and the PowerShell logic suite, the installer checks and the signature check with GnuPG for Windows on `windows-2022`. A pull request that changes only `*.md`, `docs/`, `tests/results/` or the one-liner fixtures runs just the docs job (`tests/docs-one-liners.sh`, `tests/docs-output-paths.sh`, `tests/install-linux.sh`, which checks the guide section the installers link to); pushes to `main` always run everything. A daily job checks the live release sources. [Workflows](../.github/workflows/)

### Not tested yet

- Any install or upgrade on mainnet. The gate is deployed, 5.1.2 is approved, and nobody has booked it yet (checked 2026-12-24).
- The install command that reads the script from the mainnet gate, on a real validator.
- A contract upgrade of the mainnet gate. See [Contract upgrades](#contract-upgrades).
- Release tiers (early, binary-only, automatic) on a public network. On private ledgers only the early path installed a real `algod` ([tests/early-upgrade.sh](#release-tiers)); no binary-only or automatic booking installed one. See [Release tiers](#release-tiers).
- Run `bash tests/autoattest.sh ledger` for a version-specific critical flag, automated vouch, idempotent retry and withdrawal concern.
- Run `TEST_KEEPER=1 bash tests/tiers.sh` to exercise the separate keeper key, fee cap, simulation, verification and repeat pass.
- Run `bash tests/installer-app.sh` for multisig creation, rotation and the actual goal box output.
- Run `bash tests/minter.sh` for the [app-ID minter](../contract/minter/README.md): a placeholder lands on targets 2 to 256 past the counter (including the probe on the target), targets out of reach are refused with nothing committed, only the owner mints, and only the placeholder key updates (and grows) the placeholder; nobody deletes it.
- Run `bash tests/installer-release.sh /path/to/signed/release` on a directory holding the archive, checksum file and detached signature. PowerShell coverage runs when pwsh is available.
- Under Windows PowerShell 5.1: the installer plans (no registered participation key on the test PC), the signature cases (no `gpgv.exe` there), the Docker data-directory case, and every PowerShell chain suite. Only `tests/windows-logic.ps1` passed under 5.1 ([final verification](#final-verification-2026-12-11)).
- A one-line installer run with NodeUp 0.5.6. The recorded installer runs used 0.5.3 (macOS, testnet); the Windows record does not state the version.
- Real ARM64 Linux hardware.
- A physical Intel Mac.
- Windows on ARM64. No Windows ARM64 release source is listed.
- Sleep and wake: the Windows test failed (the PC needed a power cycle); macOS is open. Catch-up after a successful resume is unverified.
- Reboot during an interrupted upgrade on macOS.
- WSL2 with any release since v0.5.0.
- The one-line installer on a Linux FUNC host.
- A full Windows installation with `gpg.exe` installed. Only the download-and-verify step was run that way.
- Scanning the payment QR code with Pera Wallet on a phone.
- A real suspended mainnet account (fixture only).
- An upgrade of an adopted FUNC installation through its original manager.
- The Linux FUNC graphical interface (out of scope).

## Test environments

Run the commands on this page from the repository root.

The Linux acceptance scenario upgrades an official 5.0.5-stable installation to 5.1.1-stable on a private network.

- It deploys the gate and delegation registry, proves a funding payment from each of three participation accounts, and books the exact node through their delegate.
- It checks that an unauthorized publisher cannot approve a release, that removal invalidates an existing booking, and that a booking for a subset of accounts cannot authorize the full node.
- After the upgrade, it checks the binary hash, genesis, participation keys, configuration, advancing rounds and the repeat poll.

The delegated onboarding record identifies the host, signing scheme, wallet interaction and node lifecycle covered by each run. [Delegated acceptance results](../tests/results/delegated-onboarding-2026-12-07.md) · [Delegated reader results](../tests/results/delegated-readers-2026-12-07.txt)

| Environment | Coverage | Limits and notes | Record |
|---|---|---|---|
| Ubuntu 24.04 x86-64 on a dedicated host | Official tarball, standalone `goal` controller, three real participation accounts on a private ledger. | | |
| Debian 12 disposable container | DEB in Docker is now a refusal case. | Real DEB upgrades run in a Debian guest. | [Active and stopped co-installations](../tests/results/linux-multi-install-2026-12-06.md) |
| Rocky Linux 9 disposable container | RPM in Docker is now a refusal case. | Supported RPM upgrades run in full-system guests. | |
| Ubuntu 24.04 KVM guest | <ul><li>NodeKit v1.7.1 controlling a real systemd service across an exact DEB update.</li><li>The FUNC test recreates the upstream Linux service layout with a dedicated service identity and binary directory.</li></ul> | | |
| Windows 11 Home x64, Windows PowerShell 5.1 | <ul><li>Real FUNC 5.5.4 service, private ledger, on-chain authorizations, NTFS and Task Scheduler.</li><li>The retest verified the published GalaxyPay stable builds with development-channel banners.</li></ul> | | [Native FUNC retest below](#native-func-retest-and-package-signing-keys) |
| macOS 27.2.1 on an Apple M6 Mac mini (December 6) and macOS 26.7.3 on a rented Apple M2 Mac (December 8) | <ul><li>Six NodeUp installation/controller combinations passed on both physical hosts.</li><li>The upstream tarball installer and both upgrade paths also passed.</li><li>The production system scheduler delivered polls 300 seconds apart.</li></ul> | <ul><li>Sleep/wake and reboot during an interrupted upgrade remain open.</li><li>On macOS 26.7.3 (December 8), a launchd job with `UserName` set never runs unless its log file is writable by that user; this affects the shipped plist for Homebrew and archive/goal installations (finding 1 in the December 8 record).</li></ul> | [December 6 results](../tests/results/macos-arm64-2026-12-06.md) · [December 8 results](../tests/results/macos-26.7.3-2026-12-08.md) |
| WSL2 on the same Windows 11 PC, December 4–5 only | Ubuntu 24.04 and AlmaLinux 9 private-ledger upgrades, with Windows Task Scheduler starting stopped distributions. | WSL was uninstalled from that PC at the end of the December 5 run ([December 5 results](../tests/results/windows-x64-2026-12-05.txt)). No later release has been tested under WSL. | [WSL2 results below](#wsl2-on-the-windows-11-x64-host) |

Network fixtures:

- The network fixtures preseed the exact manifest, archive and package signatures in the content-addressed cache.
- The private ledger also approves a manifest containing an unlisted URL while the official package is cached. The poll must refuse it without restarting the node or creating a journal.
- The fixtures need HTTPS access to the official release API for the initial provenance check.
- The Linux service fixtures exercise the node lifecycle independently of the FUNC graphical UI.

Optional delegation registry runs:

| Command | What it does |
|---|---|
| `TEST_LONG_REFUND=1 bash tests/delegation-registry.sh` | Funds an enrollment with a 50,000-round grant lifetime, misses the payment proof horizon and refunds at the first permitted round. |
| `TEST_OFFHOST_REVOKE=1 bash tests/delegation-registry.sh` | Revocation from the second node of a private consensus network. |

## December 8 recovery and scheduler results

| Test | Setup | Observed result | Reproduce |
|---|---|---|---|
| Payment QR and contract refusals | | <ul><li>ZBar decoded the exact destination and amount from both encoders for four amounts.</li><li>The booking, registry and native Falcon suites identify the rejecting AVM instruction using the compiler's source map.</li></ul> | |
| Operator rollback | Private AVM 13 ledger | <ul><li>The operator renewed a grant and restored a retained 5.1.1 fixture with a distinct executable digest.</li><li>Two systemd timer activations kept the same digest and PID.</li><li>A fresh booking allowed another attempt.</li></ul> | `TEST_ROLLBACK_POLLS=1 bash tests/delegation-registry.sh` with a systemd user manager |
| Reboot during an archive swap | QEMU guest | Recovery checked the daemon's identity, restored the old digest, observed ledger progress and cleared the journal. Sequence below the table. | `bash tests/reboot-recovery.sh /path/to/guest-kernel` on Linux |
| Windows 11, PowerShell 5.1 | | <ul><li>A replaced NTFS directory and a lingering process in the binary directory each prevented restoration.</li><li>A real Windows Docker CLI targeting an unavailable local engine reproduced the original terminating error and passed with the fix.</li></ul> | |
| Scheduler refresh and removal | Real systemd timer with an isolated unit name | <ul><li>It retained an operator edit when adopting a legacy service.</li><li>The new timeout was 11,100 seconds.</li><li>Removal exported the edited service.</li></ul> | |
| Scheduler refresh and removal | Windows Task Scheduler | <ul><li>Task Scheduler retained the native task's trigger and priority.</li><li>It exported both WSL task definitions on removal.</li><li>The WSL task test used a disposable distribution name and exercised scheduling only.</li></ul> | |
| Scheduler refresh and removal | Hosted macOS 15 runner | <ul><li>The registrar installed a launch daemon without arguments.</li><li>Refresh preserved the operator's `Nice` setting and applied the new log path.</li><li>Uninstall removed the job and saved the customized plist.</li></ul> | [macOS acceptance run](https://github.com/AlgoNode/nodely-updater/actions/runs/47999055582/job/147249423748) |

Reboot during an archive swap, as observed in the QEMU guest:

```mermaid
flowchart LR
    A["Swapping journal persisted"] --> B["Guest rebooted"]
    B --> C["Second boot: target daemon started before the updater"]
    C --> D["Recovery checked its identity"]
    D --> E["Restored the old digest"]
    E --> F["Observed ledger progress"]
    F --> G["Cleared the journal"]
```

## Local checks

Run the complete offline Linux suite with `bash tests/check.sh` (includes PowerShell, TEAL compilation and the loopback configure fixture).

- It needs a host with no other running `algod`, and a root-owned `/usr/bin` (the `paths` case of `tests/failures.sh`). Inside a user namespace `/usr/bin` shows another owner: run `bash tests/failures.sh paths "$(mktemp -d)"` on the host instead.

**Booking lag:** run `TEST_BOOKING_LAG=1 bash tests/delegation-registry.sh` with Algorand 5.1.1 tools and PowerShell on PATH.

- The fixture reserves a five-minute window for a 6% validator and captures a block one second before its start.
- With the host clock three seconds inside the window, both clients wait and read the next private-ledger snapshot.
- They authorize the original booking when the block reaches the start.
- They refuse a booking that expired or whose grant the owner revoked during the wait.

**Stake drift:** run `TEST_STAKE_DRIFT=1 bash tests/delegation-registry.sh` to hold the validator balance fixed and vary online stake.

- Both clients must accept the permit at its recorded charge.
- Both must skip it when online supply drops one microAlgo below the boundary.
- The companion `bash tests/bookings.sh` checks the default 5% reserve, partial reservations up to the 10% hourly cap, and majority changes that apply to future bookings.
- `bash tests/stale-bookings.sh` checks [stale bookings](GOVERNANCE.md#stale-bookings): a third party cancels a booking after `removeRelease`, a reapproval, a pause (native and Réti) or the end of its window, and is refused while it is live. A manual booking that expires before its window ends is refused. Each cancel returns the permit and receipt rent to the payer, not to a later booker or the caller, and the gate stays above its minimum balance. One `setPolicy` majority vote sets the whole policy. A format 3 gate (`tests/fixtures/format3-approval.json`) refuses a 4-page upgrade; after upgrades to format 4 (`tests/fixtures/format4-approval.json`, 3 pages) and then this program (4 pages), a cancel deletes an old 16-byte receipt with a 0 payment to the caller, and the next booking pays the format 4 deposit. With a full release table the deciding vote for a new digest is refused. `NODEUP_GATE_APPROVAL=<approval.teal>` runs every case against another gate program and reports each case (add `TEST_RECEIPT_BYTES=16` for a format 3 program); against the format 3 program before B070 all cases fail except the live-booking refusal and the release-table case.
- `bash tests/golden-gate.sh` checks the gate on a [pre-minted app ID](GOVERNANCE.md#deploy-the-gate-on-a-pre-minted-app-id) (B136), with a placeholder from the [app-ID minter](../contract/minter/README.md) as the target. A registry created with the placeholder's ID names it and refuses `bind` from any other application (another creator's app, an app of its own creator, an ordinary `create`); two creation arguments are refused. Nobody but the key updates the placeholder, and `setup` sent to the placeholder is refused. In the key's group, `setup` from another sender, a transaction between the update and `setup`, sizes other than 4 extra pages / 17 / 44, a registry of the ordinary kind and a two-seat roster are refused, and the placeholder stays unchanged. An update sent alone leaves a gate that nobody can set up (also after another app's update or a NoOp call of the gate) and that refuses a bare update and `upgrade()`. The key's signed update taken out of its signed group is refused (`incomplete group`). The adoption group sets the gate up as `create` would (format 5, registry bound, creator still the minter account); the key pays the 3,084,500 microAlgo of the sizes and the minter account nothing. A NodeUp client (`updater.sh configure` and `check`) reads the adopted gate and its registry with the minter account as `--creator` and refuses another creator (`unexpected application`). `setup` twice is refused, also right after an approved `upgrade()` in the same group, which then runs alone. The blocks of GOVERNANCE.md marked `# docs-test` adopt a third placeholder. Mutation check: each of the format, app ID, completion type and sender checks of `setup` and the registry's named-gate check, removed alone, makes the test fail. Needs the minter's Python packages (`pip install --require-hashes -r contract/minter/requirements.txt`).
- `bash tests/gate-bootstrap.sh` checks gate format 5 and the [bootstrap boxes](GOVERNANCE.md#set-the-bootstrap-scripts) (B132). The format 4 fixture differs from the format 4 program of 162293a in one byte. A format 4 gate refuses an 8-page upgrade and upgrades to format 5 at 4 extra pages. A call with no box reference is refused (`read budget exceeded`), also a registry call naming the gate. `setBootstrap` refuses bad lengths, a stale sequence and a non-admin; one vote of three writes nothing; the deciding vote needs the box rent, writes `install.sh`, `install.ps1` and `nup-local.html` and logs `BootstrapChanged`; a later decision replaces them. The documented Unix command runs the box script with `--plan`; a `b64:` value runs nothing. The rendered `install.sh`, voted in and run by that command against a stand-in release, downloads the pinned archive over https only, checks its SHA-256 and passes the pinned gate arguments after the user's; another archive runs nothing. `contract/render-bootstrap.sh` renders scripts under 1,000 bytes from a signed `SHA256SUMS` (test key) and refuses a bad signature. It records goal's output for `tests/bootstrap-command.ps1`, which runs the documented Windows command in the CI Windows job (PowerShell 5.1 and 7). It also fills `contract/bootstrap/install.ps1.in` and runs it against a stand-in release: pinned arguments and `NUP_OPTIONS` reach the installer, a repeated pinned option and another archive run nothing.

**Installer and enrollment tests:**

| Command | What it checks |
|---|---|
| `bash tests/install-macos.sh` | <ul><li>The one-line installer's argument handling on every platform.</li><li>The closing lines name only steps that exist.</li><li>On macOS, `--plan` with `jq` hidden stops and installs nothing. The installer never copies `jq`.</li><li>On macOS, plans both telemetry choices against the running node, verifying the detected adapter, delegate and expiry.</li><li>Run it once per running installation (Homebrew and FUNC).</li><li>Also: a root job gets only root-owned folders on its PATH, and only a `jq` and `gpgv` that are root-owned with their libraries. `register.sh` refuses any other PATH. CI runs it on `macos-15`.</li></ul> |
| `bash tests/install-linux.sh` | <ul><li>The same for Ubuntu/Debian: argument handling and the closing lines everywhere.</li><li>With `jq` hidden, `--plan` stops without calling APT, and a run without `--plan` does call it (a stub records the call).</li><li>Both telemetry choices against the running node, checking the adapter and controller.</li></ul> |
| `tests/install-windows.ps1` | <ul><li>The Windows installer's arguments and closing lines everywhere.</li><li>No PowerShell script in the repository assigns a read-only automatic variable such as `$HOME`, or names a parameter after one.</li><li>Plans both telemetry choices on a host running FUNC.</li><li>Runs `tests/installer-waits.ps1` (B125): with standard input open and no console, `-Plan` asks nothing and the setup question stops at once; the WMI process query is bounded at 30 s; a local algod that never answers ends the read within its bound, naming the route.</li></ul> |
| `tests/enroll-windows.ps1 -Config PROFILE -LastRound R -MnemonicOut FILE` | Drives the PowerShell non-interactive enrollment against a private ledger with the owner funding the escrow. Any prompt fails the run. |
| `TEST_AUTO_ENROLL=1 bash tests/delegation-registry.sh` | Drives the installer's non-interactive enrollment on a private ledger: a generated delegate, a fixed expiry, one owner payment and a stored live grant. |

**Configure fixture:**

- It also runs the CLI in a pseudo-terminal.
- It checks the missing-`jq` refusal, the sequence of preflight messages, JSON and selected-path output, and plain scheduler logs.
- A dry apply must preserve the fixture PID and leave its state directory absent.
- On Windows, `tests/windows-logic.ps1` runs native PowerShell with `apply -Dry` against a profile with no daemon PID and verifies that the refusal creates no updater state.

```sh
bash tests/failures.sh
bash tests/sources.sh
bash tests/release-version.sh
bash tests/autoattest.sh
pwsh -NoProfile -File tests/windows-logic.ps1
goal clerk compile -n contract/approval.teal
goal clerk compile -n contract/clear.teal
systemd-analyze verify examples/systemd/nodely-updater.service examples/systemd/nodely-updater.timer
```

**Bash failure suite** covers:

- partial transfers, DNS errors, mirror fallback and corrupted cache;
- insecure URLs, pacman ownership and lock inheritance;
- an interrupted file replacement and a configuration change during recovery;
- the expired-key case, which signs a blob with a short-lived disposable OpenPGP key in the past and uses the real local verifier.

**Release manifest builder** (`bash tests/release-version.sh`, offline, about 45 s):

- Fixture DEB, RPM and tarballs signed with a disposable key; an exported `curl` answers the release record and downloads, as in `tests/sources.sh`; an exported `rpm` answers package queries.
- Keys in byte order; two builds (other file order, fresh work directory) and the manual `release.sh --extend` chain give the same digest.
- Refusals: missing file (with its URL), DEB or RPM without `.sig`, archive `.sig` without `--keyring`, unknown set, Homebrew tap with another origin, a dirty formula (also hidden by `skip-worktree`, in `release-version.sh` and `release.sh`), a commit outside the official `main` (also with a hand-set `origin/main`), a formula for another version, URL or sha256, one entry of many with another version, 9 digests (8 accepted).
- Homebrew: the official branch is a local bare repository named in a policy copy; a later tap commit that does not touch the formula gives the same manifest, and `tap_commit` is the commit that changed the formula.
- `-brew` keys skipped without `--tap`; the summary lines and `proposal.json`; release-record calls per set: 1 without `--download`, 2 with it.
- `--download` resumes a partial file and never rewrites a complete one; a complete or resumed file that differs from the record's SHA-256 (a `node.tar.gz` of another version) is refused.
- `NODEUP_RELEASE_STATE`: refused when missing, a link, or group or world writable. Unset, `release.sh` prints the same bytes as the recorded output of the script before the change (`tests/fixtures/release-version/`, fixed tarball).
- A failed build prints the collected `release.sh` diagnostics.
- Real 5.1.1 run: [release-version-2026-12-10](../tests/results/release-version-2026-12-10.md).

**Docs one-liners** (`bash tests/docs-one-liners.sh`, offline, under 1 s, run by `tests/check.sh`):

- Scans README.md, docs/**/*.md, contract/installer/README.md and autoattest/README.md for unverified download-and-run commands: a download piped to a shell (also through `sudo` or `env`) or to `iex`, `iex` or a scriptblock built from a download, a shell reading a process or command substitution of a download, and any other mention of the nup.run dispatcher URLs. Line continuations and table-escaped pipes count. The exact patterns are in the script.
- The install commands are the ones in `tests/fixtures/install-command.{sh,ps1}.txt`, which read the script from mainnet gate 3814814814. README.md must show both, and any docs command that runs a script from another app ID is refused.
- A self-test refuses the bad forms, including an install command with another gate ID, and accepts a download piped to `jq` and `Invoke-WebRequest -OutFile`.
- On the docs before B096 (`050dd81^`) it reports 30 lines.

**Autoattest service** ([autoattest/README.md](../autoattest/README.md)):

| Command | Time | What it checks |
|---|---|---|
| `bash tests/autoattest.sh` | about 8 s, offline | <ul><li>An exported `curl` answers GitHub, the mirror and algod; a fake builder (`AUTOATTEST_BUILDER`, tests only) writes the manifest.</li><li>Missing or invalid configuration names each variable and calls nothing. A plain HTTP mirror needs the test switch and loopback. A key file readable by group or others is refused.</li><li>Latest release: drafts, prereleases and other tag shapes ignored; the highest `vX.Y.Z-stable` wins.</li><li>The stored ETag is sent; HTTP 304 builds nothing. HTTP 403 and 429 skip the set without failing the pass, but leave the last success unchanged, so `health` fails. `AUTOATTEST_SETS` takes commas.</li><li>A version lower than one already done is refused.</li><li>Homebrew: waits while the tap names another version, builds with `--tap` once it names this one, and without it after `AUTOATTEST_BREW_WAIT`.</li><li>A mirror that does not serve the exact bytes stops the set before the gate is read.</li><li>A different proposal already on the gate is reported and not recorded; the next pass fails again without building. A failed build records nothing.</li><li>A deb version other than the tag, or an `algorand` entry without a signature, stops the set before publishing.</li><li>`AUTOATTEST_PUBLISH_CMD` gets the manifest path as its only argument; when it fails, nothing is checked or recorded.</li><li>The algod token never appears in the log. When the service shells are killed during a build, the builder does not keep the state lock.</li><li>A second instance on the same state directory exits. `loop` goes on after a failed pass; `health` fails after three intervals.</li></ul> |
| `bash tests/autoattest.sh ledger` | about 20 s, private ledger | <ul><li>The gate from `contract/approval.teal` with three seats; two of them make a fresh `algokey` key the automated attester.</li><li>The service gets a read-only folder with only `algod.net` and `algod.token`, and runs with `ALGORAND_DATA` removed.</li><li>Unfunded attester: refused before signing or sending.</li><li>A send that never confirms, and a send that fails, are not recorded; the next pass logs `pending` and neither builds nor sends until the last valid round passes.</li><li>Funded: one pass proposes 5.1.1 as automated = 1; the box and the `ReleaseProposed` event equal the expected bytes; the attester paid the deposit and two 1,000 fees; neither the algod token nor the attester mnemonic is in the log.</li><li>A second pass sends nothing. A seat's earlier proposal of the same manifest with other digests is reported and not recorded.</li><li>Two of three seats approve a digest from the automated proposal.</li><li>A send that reached the chain but was not recorded: the next pass, whose build would give another manifest, records the sent one without building or paying again.</li></ul> |
| `bash tests/autoattest.sh container IMAGE` | about 2 min | One real pass in the image on a private ledger. Needs `AUTOATTEST_RUN_VERSION`, `AUTOATTEST_RUN_FILES`, `AUTOATTEST_RUN_KEYRING`, `AUTOATTEST_RUN_TAP`. Record: [autoattest-2026-12-10](../tests/results/autoattest-2026-12-10.md). |
| `bash tests/publish-s3.sh` | under 1 s, offline | <ul><li>A stubbed `curl` checks `autoattest/publish-s3.sh`: object name `<sha256>.json`, signed request, `If-None-Match: *`, credentials on standard input only.</li><li>An existing object is accepted only with the same bytes.</li><li>Refusals: HTTP errors, missing or invalid configuration, config injection, a file over 1 MiB.</li><li>Run by hand once against a real R2 bucket with a bucket-scoped token: stored, already stored, other bytes refused; test objects deleted.</li></ul> |

Mutation check: single changes to `autoattest.sh`, one at a time in scratch copies, each make the suite fail. Offline: no draft filter, no `If-None-Match`, no mirror comparison, no lower-version refusal, no lock, no Homebrew wait, no key file mode check, commas not split, rate limit counted as success, no known-conflict check, lock open in the builder, no package version check, no signature check, publish command failure ignored, algod token logged. Ledger: no balance check, record before confirmation, no pending record, no pending wait, no `ALGORAND_DATA` for `goal`. Not covered: the box read-back after a confirmed send (a confirmed send always writes the expected box on a private ledger).

**PowerShell suite** checks bounded downloads, HTTPS policy, cached content, journal writes, and expired and revoked gates. Pass `-Archive PATH` to include the GalaxyPay 5.1.1 archive check.

**Live source checks:**

| Command | What it verifies |
|---|---|
| `bash tests/sources.sh --live` | A real Algorand release record. Follows the repository-scoped download redirect for its DEB signature. |
| `pwsh -NoProfile -File tests/windows-logic.ps1 -LiveSources` | The GalaxyPay release record. Downloads the official Windows archive and checks its daemon digest. |

The offline checks cover other repositories, wrong versions, mismatched hashes, signatures and disallowed redirects.

## Five-minute scheduling on Linux

The Linux records include measured intervals and start windows, per-controller binary swaps, interrupt and resume tests, and scenario coverage. [Full Linux matrix](../tests/results/linux-full-2026-12-05.md) · [Initial booking runs](../tests/results/linux-booking-2026-12-05.md)

Host requirements:

- A disposable Linux host with `goal`, `kmd`, `algod`, `algocfg`, `algokey`, Python 3, and a systemd user manager.
- The fixtures generate their own accounts and private ledgers.
- The signed setup calls belong to the test harness. The scheduled updater uses read-only algod requests.

```sh
bash tests/check.sh
bash tests/native-f1.sh
NODEUP_TEST_RETI_POOL=1 bash tests/bookings.sh
bash tests/stale-bookings.sh
bash tests/five-minute-timer.sh
bash tests/booked-upgrade.sh /path/to/node_stable_linux-amd64_5.0.5.tar.gz /path/to/node_stable_linux-amd64_5.1.1.tar.gz
```

Options:

- Add `small` as the third argument to `booked-upgrade.sh` to exercise a 0.6% validator.
- The optional `NODEUP_TEST_RETI_POOL=1` case funds an application account with 2% of the private network stake, registers its real participation keys, advances a protocol lookback and checks the owner consent through the production updater.

Format 3 booking tests cover overlapping native rosters, cancellation and replacement across UTC hours, and immediate bookings with no calendar charge. Both clients use shared cases just below and exactly at 30,000 online ALGO.

The booking suite uses twenty small validators to check

- four-minute spacing, the shared ordinary and priority ceiling, and the last partial hour of the rolling horizon;
- governance changes to both quotas and the strict stake threshold;
- first available and requested hours, and capacity shared across releases;
- native multi-account delegation, the Réti registry ABI and pool assignments;
- cancellation, close/clear behavior and reuse of a calendar row;
- with `pwsh` on PATH, the native FUNC registry decoder against the private ledger.

The two timer tests use the shipped five-minute calendar and host-specific delay.

The booked upgrade fixture:

- provisions separate binaries for the 6% validator and its peer;
- verifies both official archives;
- checks the old PID through slot opening;
- checks the start time, new executable digest and follow-up poll.

### Reproduce the extended Linux tests

1. Use the disposable scheduling host.
2. Set `old` and `new` to absolute paths to the official 5.0.5 and 5.1.1 Linux amd64 archives.
3. To model a validator with a warm official cache, set `NODEUP_TEST_RELEASE_RECORD` to a previously downloaded official v5.1.1 release record.
4. Run the commands below. Each booking run creates a private ledger. Allow the Réti pool to complete its voting-balance lookback.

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

System service tests:

1. Create one fresh Debian or Rocky Linux KVM/QEMU guest per installation.
2. Place the checkout under a root-owned path such as `/opt/nodeup` and remove group and other write permissions.
3. Create `/run/nodeup-qa-guest`.
4. Expose the release archives, packages, detached signatures, vendor keyrings and private network template from the package procedure below through a guest-accessible fixture server.
5. Serve the published NodeKit v1.7.1 executable as `nodekit` on amd64 or `nodekit-arm64` on arm64. Use each official upstream package filename.
6. In each guest, run the row for its installation and controller. A Debian NodeKit guest uses the following command.

```sh
export NODEUP_FIXTURE_ORIGIN=http://10.0.2.2:8787
bash /opt/nodeup/tests/linux-guest.sh deb-nodekit
```

CPU-emulated ARM64 guests:

- The ordinary run uses the same release, controller and freshness checks.
- For the slower-round diagnostic, the fixture server can supply a private template with a `Consensus` object containing the full upstream parameters keyed by the genesis protocol.
- Set `NODEUP_TEST_ROUND_WAIT_SECONDS=180` for the harness’s round-progress assertions.
- Keep the shipped updater and five-minute timer settings.

The 65-second run set:

| Parameter | Value |
|---|---|
| `DynamicFilterTimeout` | `false` |
| `AgreementFilterTimeoutPeriod0` | `65000000000` |
| `AgreementDeadlineTimeoutPeriod0` | `72000000000` |
| `MaxTimestampIncrement` | `3600` |

Supported rows and checks:

- The supported rows are `archive-goal`, `archive-systemd`, `func-systemd`, and `deb-` or `rpm-` with `goal`, `systemd` or `nodekit`.
- The real system timer calls the installed updater.
- The fixture checks the installed daemon, local rounds, participation keys, configuration and repeat poll.

Fault cases:

- **Package interruption**, in a fresh DEB or RPM systemd guest:
  - Set `NODEUP_TEST_PACKAGE_INTERRUPTION=1` to kill a scheduled install after the package manager writes its target.
  - Set `NODEUP_TEST_REVOKE_AFTER_STOP=1` to have the independent peer submit the publisher votes while the validator is stopped.
  - In a separate guest, set `NODEUP_TEST_STOP_BEFORE_PACKAGE=1` with `NODEUP_TEST_PACKAGE_INTERRUPTION=1`. This kills the worker before the write, corrupts one old package file, verifies refusal, restores that file and observes the next timer.
- **Compatible amd64 archive or FUNC rollback:**
  - Also supply the 5.0.4 official archive and set `NODELY_TEST_ROLLBACK=1`.
  - Set `NODEUP_TEST_ARCHIVE_CRASH=1` to interrupt both the upgrade and the rollback after the first binary rename.
  - Run `tests/guest-layout.sh` after the FUNC rollback to exercise owner, port, permission and dedicated-service checks.
- **Guest suspend:**
  1. Run `booked-upgrade.sh` as a user with `NODEUP_TEST_TRANSITION=suspend` and `NODEUP_TEST_SLEEP_MARKER` set to a guest file. The file records the start, end, PID and unit.
  2. Suspend the guest before the start and check the QEMU monitor for the suspended state.
  3. Send `system_wakeup` after the end.
  4. Inspect the guest timer journal and the kernel’s suspend entry and exit.
- **Reboot:**
  1. Set `NODEUP_TEST_KEEP_TIMER=1` and run the archive systemd row with a guest service start hook that pauses once when the journal reaches `starting`.
  2. Persist the independent peer’s start configuration and reboot the guest.
  3. Verify a different boot ID, the target digest, local ledger progress and journal removal on the persistent timer.

## Reproduce Docker package-installation refusals

- Requirements: a checkout with `gh`, Docker, GnuPG and network access.
- Create a new scratch directory.
- The scripts mount the fixtures read-only and use separate disposable containers.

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

Compare primary fingerprints with your independent trust records before continuing. For the tested releases they were:

| Key | Primary fingerprint |
|---|---|
| Developers' key | `611DE94A396F01359C72AF56EDACD29DA10A4EA6` |
| RPM | `1393C1B569ED363091FDBB6622999ED991A8BA41` |

```sh
gpg --dearmor -o "$fixtures/release.gpg" "$fixtures/release.asc"
gpg --dearmor -o "$fixtures/rpm.gpg" "$fixtures/rpm.asc"
docker run --rm -v "$fixtures:/fixtures:ro" debian:bookworm-slim sh /fixtures/src/tests/container-packages.sh deb
docker run --rm -v "$fixtures:/fixtures:ro" rockylinux/rockylinux:9-minimal sh /fixtures/src/tests/container-packages.sh rpm
```

**Timer upgrade with `goal`** (standalone Linux archive fixture and a user systemd manager):

- Set `NODELY_TEST_GOAL_TIMER=1` when running `tests/private-chain.sh`.
- The real example timer and service perform the authorized upgrade.
- The test checks the same daemon PID and advancing rounds 30 seconds after the job exits, then checks the next poll.
- Verified locally on systemd 259 with the official 5.0.5 and 5.1.1 archives.

**Compatible-patch rollback:**

- The run used 5.0.4 → 5.0.5 with `NODELY_TEST_RELEASE_VERSION=5.0.5 NODELY_TEST_GOAL_TIMER=1 NODELY_TEST_ROLLBACK=1`.
- The timer upgraded the node, the validator canceled its gate, and explicit rollback restored the previous digest and an advancing ledger.
- The 5.1.1 → 5.0.5 return encountered an incompatible participation database and retained its recovery journal.

**systemd runner** `tests/systemd-vm.sh`:

1. Use a fresh disposable Ubuntu KVM guest with the same fixtures at `/fixtures`, both official node tarballs and the NodeKit v1.7.1 Linux amd64 executable named `nodekit`.
2. Create `/run/nodely-disposable-vm` inside that guest.
3. Run the script as root. It creates private ledgers and replaces the guest's Algorand service definition.
4. Destroy the guest after the run.

## macOS acceptance

| Date | Host | What ran | Record |
|---|---|---|---|
| 2026-12-06 | Apple M6 Mac mini, macOS 27.2.1, arm64 | Six installation/controller combinations, upstream tarball installer, compatible and incompatible rollback, Rosetta x86-64 run, launchd cadence | [macOS December 6](../tests/results/macos-arm64-2026-12-06.md) |
| 2026-12-08 | Rented Apple M2 Mac, macOS 26.7.3, arm64 | Full Darwin acceptance set: offline suite, all six combinations, Homebrew interruption, rollbacks, Rosetta x86-64 rollback | [macOS December 8](../tests/results/macos-26.7.3-2026-12-08.md) |
| 2026-12-09 | Same rented M2 Mac | One-line installer on Homebrew and FUNC layouts, telemetry on and off, private ledger | [macOS installer run](../tests/results/macos-installer-2026-12-09.md) |

## One-line installer runs

| Date | Host | Network | What ran | Record |
|---|---|---|---|---|
| 2026-12-09 | Ubuntu 26.04 | Algorand testnet, gate 781362887 | Linux installer twice (telemetry on and off): NodeUp 0.5.3 install, delegate created, owner payment, grant settled, timer active. No node upgrade. | [Testnet run](../tests/results/testnet-2026-12-09.md) |
| 2026-12-09 | Rented Apple M2 Mac, macOS 26.7.3 | Private ledger | macOS installer, NodeUp 0.5.3, Homebrew and FUNC layouts (FUNC: `/usr/local/share/func` root with the Homebrew binaries); two installer defects fixed in the same session | [macOS installer run](../tests/results/macos-installer-2026-12-09.md) |
| 2026-12-09 | Windows 11 Home, PowerShell 5.1 | Private ledger | Windows installer on FUNC, default and relocated roots, telemetry on and off; hand-built FUNC layout; signature skipped (no gpg); three installer defects fixed in the same session | [Windows installer run](../tests/results/windows-installer-2026-12-09.md) |
| 2026-12-10 | Windows 11 Home, PowerShell 5.1, GnuPG 2.5.19 | None (release download only) | The installer's download-and-verify step with `gpg.exe` present: 0.5.6 stops, the fixed installer verifies the signature and refuses an altered checksum list | [Signature check](../tests/results/windows-signature-2026-12-10.md) |

## Native host acceptance

This section covers the Windows 11 PC: native FUNC and WSL2.

### Windows 11 x64 results, 2026-12-04

Host and setup:

- One Windows 11 Home x64 PC, build 26300, with Windows PowerShell 5.1.
- W1 covered native FUNC. W2–W10 covered WSL2.
- The GalaxyPay 5.0.5 daemon ran under the published FUNC `NodeServiceV2.exe` wrapper as `NT SERVICE\Algorand Node`.
- Its private ledger held three participation accounts.
- The creator deployed the repository contract and approved the SHA-256 of the official 5.1.1 daemon and its test manifest.
- A validator's gate call confirmed at round 44 of that private ledger (TXID `ZVMYLBMT5IC4A74G3BLFCONH2Y4GYBUCYVVD5G2VRFYZMEYSSKUA`).
- The evidence file includes selected console output, the daemon hashes and final ledger round for each completed upgrade, and hashes of the tested source files. [Run evidence](../tests/results/windows-x64-2026-12-04.txt)

| Case | Observed result |
|---|---|
| Approved 5.0.5 → 5.1.1 upgrade | **Failed before shutdown.**<ul><li>The GitHub archive digests matched, but the live API reported `5.0.5.dev` and the target executable printed `5.1.1.dev`.</li><li>Both `check` and `apply` refused the release.</li><li>The original process retained PID 9616 and no installation journal was created.</li><li>The 5.0.4 archive also reported `dev`.</li><li>The native FUNC retest below supersedes this initial result.</li></ul> |
| Real contract and host refusals | <ul><li>Closed gate, non-creator approval, invalid expiry, release removal and reapproval, validator cancellation, conflicts, two agreeing validators, and an expired gate behaved as expected.</li><li>Refusals also covered incorrect PID and listener, pinned-port mismatch, shared/adopted FUNC markers, automatic update mode, permissive state ACLs and concurrent apply.</li></ul> |
| Native filesystem and recovery | <ul><li>A locked executable retained its original contents and replacement succeeded after unlock.</li><li>A seeded starting journal survived health-check failure against the real daemon.</li><li>Recovery and rollback logic passed with fixtures.</li></ul> |
| Windows scheduler | <ul><li>The shipped task exited 1 before opening the log.</li><li>A diagnostic task confirmed `SYSTEM` had effective execution policy `Restricted` and received a `PSSecurityException`.</li><li>A temporary task with process-scoped `RemoteSigned` completed a closed-gate poll as `SYSTEM`, rotated its log and exited 0.</li><li>No machine-wide execution policy change was required for this comparison.</li></ul> |
| Public recovery | <ul><li>Both live endpoints returned the same mainnet block hash at round 67,576,078, the same sample application approval-program digest and an absent sample gate.</li><li>The PowerShell recovery decision also reached same-round agreement at 67,577,000 using simulated stalled-local responses, sample app 552635992 and its program digests, and a sample account with no gate.</li><li>Fixtures separately exercised active authorization, provider failures and disagreements, local key eligibility and inclusive gate expiry.</li></ul> |
| Relocated data | <ul><li>A physical copy of the private ledger under a different path without spaces passed service startup, `configure` and closed-gate `apply`.</li><li>Starting the real FUNC wrapper with a space-containing path to the same private data left the service stopped with no daemon child.</li><li>Restoring the default path restarted the service and the ledger advanced from round 294 to 295.</li></ul> |
| Host restart with an outstanding journal | <ul><li>After a physical Windows restart, the updater read the seeded journal and restarted the stopped native FUNC service.</li><li>The build health check failed as expected and the journal’s SHA-256 stayed the same.</li></ul> |

Additional native checks passed on this host.

| Check | Observed result |
|---|---|
| Release cache and mirror faults | <ul><li>The cached official release record worked offline.</li><li>An incorrect digest and an unlisted URL were refused with the cache populated.</li><li>With an injected primary-mirror outage, the second mirror supplied the expected bytes.</li><li>Corrupt cached and downloaded bytes failed verification.</li><li>The archive reader also refused a malformed archive.</li></ul> |
| FUNC settings and binary identity | <ul><li>Both `notify` and `manual` reached the closed-gate result.</li><li>`auto`, the adopted-node marker `algorand.json`, and the shared-node marker `voi.data` each stopped the check.</li><li>With a second copy of `algod.exe` under a custom `FUNC_DATA_DIR`, the wrapper still launched the original executable and `configure` rejected the mismatch.</li></ul> |
| Authorization boundaries | <ul><li>The private contract rejected expiry arguments 0 and 90000.</li><li>A gate expiring at round 260 was closed at 261.</li><li>In PowerShell fixtures, a gate stayed open at the expiry round and closed one round later.</li><li>No local keys, a future or expired voting range, and an expired effective participation range each produced an empty target.</li><li>Enabling public recovery on the private genesis was refused.</li></ul> |
| Scheduler settings | <ul><li>The registered task exposed `SYSTEM`, `IgnoreNew` and `StartWhenAvailable`.</li><li>A separate state-lock test rejected concurrent `apply`.</li><li>The two scheduler executions and their exit codes are recorded above.</li></ul> |

### Native FUNC retest and package signing keys

On the same Windows 11 PC, the dedicated FUNC service started GalaxyPay 5.0.4 on a fresh private ledger.

```mermaid
flowchart LR
    A["5.0.4 on a fresh private ledger"] -->|"authorization, apply"| B["5.0.5, round 76"]
    B -->|"gate canceled, rollback"| C["5.0.4, round 86"]
    C -->|"new authorization"| D["5.0.5, round 120"]
    D -->|"Task Scheduler as SYSTEM"| E["5.1.1, round 274"]
    E -->|"gate canceled, rollback"| F["5.0.5 restored, service stopped, journal kept"]
```

| Step | Action | Observed result |
|---|---|---|
| 1 | On-chain authorization; `check` verified 5.0.5 and `apply` installed it. | The daemon reached round 76. The next poll kept PID 9284. |
| 2 | The validator canceled the gate; rollback. | Rollback restored the original 5.0.4 executable and the ledger reached round 86. |
| 3 | A new authorization. | 5.0.5 installed again and the ledger reached round 120. |
| 4 | Task Scheduler ran the authorized 5.0.5 → 5.1.1 upgrade as SYSTEM with process-scoped RemoteSigned. | <ul><li>The worker exited 0, the private ledger reached round 274, and a subsequent poll preserved PID 7340.</li><li>The test harness timed out at six minutes during the binary swap.</li><li>Monitoring the original worker through exit confirmed completion.</li></ul> |
| 5 | Gate cancellation; 5.1.1 → 5.0.5 rollback. | <ul><li>Rollback restored the exact 5.0.5 executable.</li><li>The service stopped because 5.1.1 had migrated the participation registry to schema 2 and 5.0.5 supports only schema 1.</li><li>The updater retained the rollback journal in `rollback-starting`.</li></ul> |

Key-rotation regression:

- It uses real OpenPGP signatures and a simulated publisher response.
- It covers operator-authorized key rotation, refusal of a missing keyring or a different signer, vendor-key rotation with no pin, and offline verification.
- Run `bash tests/key-rotation.sh --embedded` with `rpmbuild` and `rpmsign` to exercise a signed RPM against isolated RPM databases.

Live signature test on the same PC:

- It used Cygwin package tools and fetched Algorand’s published keys over HTTPS.
- Both official 5.1.1 package signatures verified from a cold key cache.
- The RPM embedded signature initially reported `NOKEY` and verified after importing its signer into a disposable RPM database.
- An RPM transaction preflight also passed with fixture dependency records and the Cygwin OS check disabled.
- The empty-database preflight separately rejected the unmet Linux dependencies.
- To repeat the live RPM signature checks, run `bash tests/key-rotation.sh --rpm PACKAGE SIGNATURE` with the published files. The test uses a disposable database.

[Key rotation test](../tests/key-rotation.sh) · [Run evidence](../tests/results/windows-x64-2026-12-04.txt)

### WSL2 on the Windows 11 x64 host

- WSL 3.0.5 ran disposable Ubuntu 24.04 and AlmaLinux 9 distributions on the same PC.
- For each passing upgrade below, the updater checked a validator’s authorization on a private ledger and installed the official 5.1.1 release over 5.0.5.
- It then verified the daemon and advancing rounds on the original genesis, and accepted the next poll as already installed.

| Installation | Controller | Observed result |
|---|---|---|
| W2 Ubuntu DEB / W3 AlmaLinux RPM | NodeKit v1.7.1 with systemd | Both upgraded. The final status showed rounds 50 and 47 respectively. |
| W4 Ubuntu DEB / W5 AlmaLinux RPM | Direct systemd control | Both upgraded. Ubuntu used the explicitly configured `algorand@qa.service` instance and reached round 51. AlmaLinux used `algorand.service` and reached round 48. |
| W6 Ubuntu DEB / W7 AlmaLinux RPM | `goal` with systemd disabled | Both upgraded. The package transaction ran as root and the service account owned the node. The final status showed rounds 52 and 46 respectively. |
| W8 Ubuntu archive | `goal` as the ordinary Linux data owner, with systemd disabled | The authorized upgrade reached round 54. |
| W9 Ubuntu archive | Direct systemd control with the shipped timer and service templates | An overdue persistent hourly timer ran the approved upgrade and reached round 49. The test backdated the timer stamp, removed jitter and pointed the service at the private installation. |
| W10 dedicated Linux FUNC layout on AlmaLinux | `algorand.service` under a dedicated service identity | The official Linux tools in `/usr/share/func/bin` upgraded and reached round 53. This fixture recreated the Linux service layout. The FUNC GUI was outside its scope. |

**Task Scheduler and stopped distributions:**

- Windows Task Scheduler ran as the account that registered the distributions.
- For both NodeKit installations and the ordinary-user archive, the first invocation on a stopped distribution exited 1 before the daemon had a PID.
- A second invocation after an eight-second delay exited 0 and logged that the approved daemon was already installed.

**Distribution lifetime after polls:**

- The standalone and systemd archive nodes both answered immediately after their scheduled polls.
- With the Windows clients closed, neither distribution appeared in `wsl.exe --list --running` 65 seconds later.
- With a foreground Windows WSL client kept open on AlmaLinux, the same daemon PID survived and the ledger advanced from round 53 to 76 over 65 seconds.

**Public recovery from WSL:**

- The WSL recovery decision returned an empty gate after both public sources agreed at round 67,576,988.
- The test simulated a stalled local node and used sample application 552635992, its program digests and the zero address.
- Other polls stopped after exhausting the consistent-round retries or receiving HTTP 400 for a block header.
- A final run with the other upgrade tests finished also exhausted the four retries.
- Both providers served the previously failed header in a later request.
- No public transaction was submitted.

**Rollback, APT hold and suites:**

- A separate AlmaLinux archive test upgraded 5.0.4 to 5.0.5. After the validator canceled the gate, explicit rollback restored the exact 5.0.4 daemon digest and the private ledger reached round 54.
- In a separate Ubuntu run, a real APT hold blocked an authorized update before shutdown. The daemon kept its PID and digest, and the updater created no journal.
- Removing the hold allowed the same authorization to upgrade the node.
- The WSL gate and failure suites also passed.

**Setup problems and retries:**

- Before the host reboot the first WSL import returned `HCS_E_SERVICE_NOT_AVAILABLE`. After the reboot both distributions imported.
- The first W3 setup lacked the RPM dependency `dnf-automatic`, and a retry encountered its existing scratch directory. The completed W3 result above used the corrected setup.
- In the foreground-client test the first poll refused a stale ledger. A later poll succeeded after startup.
- A separate read-only RPC comparison confirmed that both providers returned the same historical block hash at round 67,576,918 and the same sample application creator and programs.

### Coverage limits of the December 4 run

| Planned check | Evidence available from this run | Not established by this run |
|---|---|---|
| Per-installation lifecycle | <ul><li>W2–W10 have the original and installed daemon digest, final genesis hash and round, health verification and subsequent no-op.</li><li>Each private-chain run also refused a cached artifact with an unlisted URL and conflicting validator gates.</li><li>A cold scheduled poll encountered an already-upgraded node.</li></ul> | <ul><li>A full WSL upgrade initiated from a cold Windows task remains unverified.</li><li>The logs do not establish, for every row, zero network downloads on a closed gate, a before/after comparison of all keys and configuration, or the same PID across the no-op.</li></ul> |
| Native FUNC upgrade, recovery and relocation | The retest verified native activation, same-PID no-op and a compatible operator rollback. | A complete upgrade under a relocated FUNC root with spaces remains unverified. |
| Authorization and release faults | <ul><li>The shared vectors covered active, expired, revoked, conflicting, malformed and unregistered-key cases.</li><li>The RPC fixtures also covered provider outage, wrong network, moving rounds, block hash and gate disagreement, and incomplete account state.</li></ul> | <ul><li>No individual host result: a live mainnet gate authorizing an upgrade, independent comparisons for every proposed account/target/binding mutation, duplicate keys for one account, and revocation during staging.</li><li>Testing an expired effective key range did not exercise an actual suspended mainnet account.</li></ul> |
| Package and archive faults | The run verified signed DEB and RPM upgrades, a real APT hold, an archive rollback, and the Bash fault suite, including simulated pacman ownership and interrupted archive replacement. | <ul><li>No individual host result: forced APT dependency changes, failed RPM upgrade preflight, interrupted live package transactions, and a live rollback of the dedicated Linux FUNC layout.</li><li>No individual Windows-host result: wrong architecture, downgrade and optional archive/FUNC signature enforcement.</li></ul> |
| Service and scheduler fault injection | <ul><li>Wrong daemon executable, listener and pinned port were exercised.</li><li>The in-distro timer ran W9 with systemd controlling the daemon.</li></ul> | <ul><li>Unverified: an isolated wrong-service-parent injection, a port change during a native upgrade, and interruption of every live stop/swap/start phase.</li><li>Unverified: a WSL in-distro timer running the `goal` controller, a forced overlap between two scheduled invocations, physical sleep/resume, and Windows missed-trigger catch-up after sleep.</li></ul> |
| Platform scope | <ul><li>x64 native FUNC and x64 WSL2 only.</li><li>The Linux FUNC case recreated its service layout.</li><li>Adopted and shared FUNC markers were refusal tests.</li></ul> | <ul><li>An upgrade of an actually adopted installation through its original manager remains unverified.</li><li>ARM64 and the Linux FUNC GUI were outside this run.</li></ul> |

The PowerShell, Bash decision and Bash failure suites passed. Their individual assertions and expected refusals are in the test sources. [PowerShell suite](../tests/windows-logic.ps1) · [Shared gate cases](../tests/fixtures/gates.json) · [Bash decision suite](../tests/gates.sh) · [Bash failure suite](../tests/failures.sh)

Cleanup:

- It removed the native test services and ledgers, scheduled tasks, all four disposable WSL distributions, the WSL installation and the Windows test directory.
- Both Windows optional features reported disabled and requested a restart to finish.
- The recorded run ended before a second restart.

### Windows 11 retest on December 5

The native FUNC 5.5.4 wrapper ran a private node from a relocated installation with spaces in its path. [Native run evidence](../tests/results/windows-x64-2026-12-05.txt)

| Situation | Observed result |
|---|---|
| Validator gate closed | `configure`, `check` and `apply` made zero release calls and preserved PID 5596. |
| Gate open, dry run | The dry run kept that PID through rounds 32–96. |
| Applying the upgrade | The PID changed to 8832. The participation keys and configuration were preserved and the journal was cleared. |
| Next poll | Kept PID 8832. |
| Rollback after cancellation | Restored the original 5.0.4 digest and reached round 214 on the same genesis. |
| Same executable launched outside the service wrapper | Failed the parent-process check. |

#### Installation results on the supplied Windows 11 x64 PC

- The lifecycle column covers closed-gate behavior, an authorized dry run, the exact installed digest, and a second poll with the same daemon PID.
- Each passing run also compared the genesis, participation keys and configuration.
- The host sleep test is tracked separately below.
- [December 5 console evidence](../tests/results/windows-x64-2026-12-05.txt)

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

**Ordinary-user Ubuntu systemd timer with the `goal` controller** (separate test):

- It refused the default service cleanup mode.
- With the shipped `KillMode=process` drop-in, the upgrade succeeded and the new PID continued producing blocks 30 seconds after the job exited.
- [Timer test](../tests/goal-timer.sh)

**Results:**

- All ten installation lifecycles passed.
- **The physical sleep/wake test failed.** The PC required a power cycle.
- Windows recorded an unexpected shutdown during the sleep transition, and both the wake timer and the hourly updater showed zero runs at inspection.
- Catch-up after a successful resume remains unverified.
- The original power plan and wake-timer settings were restored.
- Reboot with a pending journal was exercised on December 4. [December 4 console evidence](../tests/results/windows-x64-2026-12-04.txt)

#### Fault and recovery coverage

| Planned area | Windows x64 host evidence |
|---|---|
| Validator authorization | <ul><li>Native and WSL private-ledger runs exercised creator-only approval, absent opt-in, cancellation, release removal, reapproval and validator conflicts.</li><li>Shared decision vectors exercised local key eligibility, duplicate keys and two agreeing validators at the expiry boundary.</li><li>Each implementation also rejected an on-chain cancellation during staging while the old daemon continued running.</li></ul> |
| Optional mainnet recovery | <ul><li>Native and WSL fixtures exercised a healthy local node, recovery disabled, catchup, stale and unsupported rounds, local-only key inventory, missing or inconsistent provider responses, and a protocol-suspended account with retained voting keys.</li><li>The suspension fixture required both an eligible local key and a gate.</li><li>Native post-install health and WSL health checks required local progress.</li><li>Live mainnet checks used public reads of sample application 552635992 and an account with an absent gate.</li><li>PowerShell observed agreement at round 67,583,891 and Bash at 67,583,857.</li></ul> |
| Release and package verification | <ul><li>Native and WSL checks covered an unlisted origin or redirect, transfer interruption, mirror failure, bad bytes, stale cache and cached verification offline.</li><li>Both package formats verified real signed releases.</li><li>Key-rotation tests exercised an initially missing signer, offline reuse and rejection of an unrelated signer.</li><li>Wrong architecture, downgrade and required-signature refusals kept the native FUNC and WSL archive daemons running.</li></ul> |
| Native FUNC service and files | <ul><li>The tests rejected a wrong service parent, executable or listener, a pinned-port mismatch, permissive state ACLs and concurrent updates.</li><li>Automatic discovery followed a real port change.</li><li>A locked file, three interrupted journal phases, explicit compatible rollback and an incompatible rollback with a retained journal were exercised.</li></ul> |
| WSL installation ownership and recovery | <ul><li>The real FUNC adoption record identified the existing DEB installation.</li><li>The dedicated FUNC adapter refused adopted and shared Voi markers and automatic updates.</li><li>A fixture exercised pacman ownership.</li><li>Package tests covered an APT hold, an unexpected dependency change, RPM transaction failure, interrupted installation, recovery from an unpacked DEB, and refusal to restart until the RPM database matched the installed binary.</li><li>Both the ordinary-user archive and the manager-created Linux FUNC service recovered from partial file replacement and completed explicit rollbacks.</li></ul> |

The suspension fixture models the consensus transition to `Offline`, with incentive eligibility cleared and voting keys retained. [Algorand staking protocol](https://dev.algorand.co/concepts/protocol/staking-rewards/) · [Suspended account fixture](../tests/fixtures/suspended-account.json)

Console evidence distinguishes real service, package and ledger operations from injected errors and simulated RPC responses. [December 5 results](../tests/results/windows-x64-2026-12-05.txt) · [December 4 results](../tests/results/windows-x64-2026-12-04.txt)

## Other result records

| Date | Area | Record |
|---|---|---|
| 2026-12-06 | Algorand native installer (`update.sh`) on Linux amd64 and macOS arm64 | [Native installer](../tests/results/native-installer-2026-12-06.md) |
| 2026-12-06 | Two Algorand installations on one Linux host | [Linux multi-install](../tests/results/linux-multi-install-2026-12-06.md) |
| 2026-12-07 | Scheduler node selection on Linux, macOS and Windows | [Node discovery](../tests/results/node-discovery-2026-12-07.md) |
| 2026-12-07 | Scheduler dependency preflight on Linux, macOS and Windows | [Scheduler tools](../tests/results/scheduler-tools-2026-12-07.md) |
| 2026-12-07 | Delegated enrollment on private ledgers | [Delegated onboarding](../tests/results/delegated-onboarding-2026-12-07.md) |
| 2026-12-07 | Delegated authorization readers, Ed25519 and Falcon-1024 | [Delegated readers](../tests/results/delegated-readers-2026-12-07.txt) |
| 2026-12-10 | Release proposals on private ledgers | [Release proposals](../tests/results/release-proposals-2026-12-10.md) |
| 2026-12-10 | Upgradable gate and registry, follow-the-chain clients | [Updatable contracts](../tests/results/updatable-contracts-2026-12-10.md) |
| 2026-12-10 | Pinned Algorand keys for binary-only releases | [Algorand keys](../tests/results/algorand-keys-2026-12-10.md) |
| 2026-12-10 | One-command release manifests for 5.1.1 (`release-version.sh`) | [Release manifests](../tests/results/release-version-2026-12-10.md) |
| 2026-12-10 | Autoattest service: one pass in its image proposes both 5.1.1 sets on a private ledger | [Autoattest](../tests/results/autoattest-2026-12-10.md) |
| 2026-12-11 | Release tiers on private ledgers | [Release tiers](../tests/results/release-tiers-2026-12-10.md) |

## Contract and decision tests

### Native Falcon-1024 contract transactions

Run `bash tests/native-f1.sh` with the Algorand 5.1.1 tools on `PATH`. It needs `algokey pq`, which earlier releases lack. [Integration test](../tests/native-f1.sh)

Its ephemeral development ledger confirms:

- top-level native F1 signatures;
- registered and rekeyed validators;
- every supported majority threshold;
- guardian rotation, withdrawal of a release, pause and fresh consent;
- refusal of delete, opt-in and update calls (`txn OnCompletion ! assert`), and of `upgrade()` by the automated attester key;
- the funded application account’s spending authority after the governance operations.

The same test covers the governor methods, signed with F1 keys:

- Abstain: with 5 seats, two abstentions leave the sequence unchanged and stamp the abstainers' last active round. A seat that approved and then abstained still counts.
- Reject: with 3 seats a reject does not count. At 5, 7, 9 and 11 seats one reject raises the approvals needed by one, and 2, 2, 3 and 3 rejects block a release. A reject of one manifest does not count against another, and rejects do not hold back other decisions.
- Hold length: it reads 30,900 after creation and a majority lowers it to 1,300. 1,299 and 216,001 are refused.
- Hold: another seat's approval is refused with `release on hold` through the last held round and accepted from the end round. A pre-signed file of self-payments advances the development ledger.
- Ending a hold: separate runs end it early by the holder's approval, reject, withdrawal and hold on another release, and by its approval or reject of a different release. Each checks the end round in the hold table, the `HoldEnded` event and the removed pointer. A refused approval leaves the caller's own hold running, and an expired pointer is removed by the seat's next release vote.
- Holds that keep running: abstain, check-in, attestation and votes on other decisions leave a hold running. No majority, guardian pause, admin change or eviction ends it. Another seat's reject is accepted during a hold and does not end it. A held, approved release can still be removed. A readmitted holder's withdrawal and reject leave its old hold running; its own approval of that release ends it.
- `hold already used`: a second hold on the same digest is refused after expiry, after a vote ended it, after holding another release in between, after eviction and readmission, and when the seat's entry is not the first in the table.
- Check-in and attestation leave votes and the sequence unchanged, and the test decodes every `Attested` field.
- Last active round: reject, withdrawal and a seat's pause stamp it, also when the pausing seat is the guardian; a guardian without a seat stamps nothing.
- Automated attesters: the key in each of the five slots attests with automated = 1 and stamps nothing. The pipeline key is refused on every method listed in the contract's ARC-56 interface except `attestRelease` and `proposeRelease`. A seat that is also in a slot attests with automated = 0 and is stamped.
- Refusals also cover stale sequences, wrong argument counts, wrong hold deposits, `invalid verdict`, six automated attesters and the previous schema.

Release proposals (current program only; the older testnet gate 781261064 runs the 0.5.2 program and has none). They are tested only on private test ledgers:

- Contract: a seat proposes with automated = 0 and an automated attester with automated = 1; any other address gets `not a current admin`. No digests, nine digests, or a length that is not a multiple of 32 bytes get `expected 1 to 8 digests`, a second proposal of the same manifest gets `manifest already proposed`, a deposit (2,500 + 400 × (58 + 40n) microAlgo, 41,700 for one digest) that is one microAlgo short, one over, or paid by another account gets `missing permit storage deposit`, and a call with no payment before it fails the `Txn.groupIndex > 0` assert. The box value and every `ReleaseProposed` field are decoded.
- Approval: `approveRelease` of a digest that the manifest's proposal does not list, or of a manifest without a proposal, gets `release not proposed`. One vote still approves one digest and raises the sequence.
- Node check, Bash and PowerShell alike (`tests/gates.sh`, `tests/windows-logic.ps1`; healthy and stalled ledgers): on a gate running the current program, a missing or malformed proposal, a proposal without the booked digest, or a version that differs from the manifest entry fails with `release proposal mismatch`. Two recovery endpoints that disagree on the proposal are refused. On the 0.5.2 program the proposal box is not read.
- Node entry points (`tests/scheduled-ledger.sh proposals` for `updater.sh check`, the systemd suite for `apply`, and `Invoke-Update` from `updater.ps1` in `tests/windows-logic.ps1`): a manifest that says 5.1.3 under a 5.1.2 proposal stops with `release proposal mismatch` and leaves the daemon, work folder and journal untouched; with 5.1.2 the run passes that check.
- Real upgrade (`tests/booked-upgrade.sh`, Linux amd64, private two-node network): 5.1.1 is proposed on-chain, read back, approved and booked, and the five-minute timer upgrades 5.0.5 to 5.1.1. Result: [release-proposals-2026-12-10.md](../tests/results/release-proposals-2026-12-10.md).
- On 2026-12-12 both preview commands refused a missing proposal, an unlisted target and a verified cached manifest with a different version.

`bash tests/governor-limits.sh` covers the limits the F1 suite does not reach, with Ed25519 accounts on a private ledger. It fills one release's hold table to 32 entries through admin-list changes, expects `hold table full` for the 33rd, and runs the heaviest governor calls at the documented fee of 20,000 with 11 seats. It also checks that the fullest reachable state fits the schema, and that malformed arguments to the new methods are refused. [Limits test](../tests/governor-limits.sh)

The [December 12 build checks](../tests/results/contract-provenance-2026-12-12.md) compare v0.5.8, the audited revisions and the working tree, and include private-ledger governor limits.

`tests/check.sh` checks that `tests/fixtures/v052-programs.json` matches the `v0.5.2-approval-program` pin. `tests/gates.sh` and `tests/windows-logic.ps1` run the client decision on that previous program, to confirm that current clients still accept its gates.

### Contract upgrades

`bash tests/upgrades.sh` runs on a private dev-mode ledger with Ed25519 accounts and the Algorand 5.1.1 tools. It moves block time forward with the dev-mode timestamp offset, so a multi-day wait and a 30-day window take seconds. The gate under test waits 15 minutes and 1 hour, so a check that used the 15-minute floor in place of the stored wait would show. It runs in CI right after `tests/governor-limits.sh`, in about 140 to 170 s (`tests/governor-limits.sh` about 175 to 215 s). [Upgrade test](../tests/upgrades.sh)

| Case | What it proves |
|---|---|
| Creation | A wait below 15 minutes or above 1 year is refused, 1 year is accepted. The gate's creation binds its registry. A second gate on the same registry, a direct `bind` and a `bind` from an application of another creator are refused |
| Three-day delay | Majority only, one-way, invalidates decisions for the gate and registry, and applies to subsequent decisions |
| NodeUp client | A real `updater.sh check` (its clock follows the ledger through a `date` shim) reads the new gate, shows a pending gate and registry upgrade and proceeds, proceeds after executed upgrades to a format 3 gate and format 1 registry, stops with `unrecognized contract` after an upgrade to format 4 and with `unrecognized delegation registry program` after a registry upgrade to `format` 2 |
| Every decision | One admin's vote (a minority) changes neither the stored decision nor the sequence |
| Before any upgrade | Delete, opt-in, close-out, a bare update, an update through another method, and `upgrade()` as delete or NoOp are refused |
| (a) | An approved upgrade is refused at once, after the 15-minute floor, and 1 s before its ready time |
| (b), (c) | After the wait, another approval or clear program, or other sizes, are refused |
| (m) | The guardian cannot cancel, and the upgrade runs while the gate is paused, at exactly its ready time |
| (d) | Anyone carries out the upgrade. ID, address, global state, release, proposal and permit boxes stay. A booking with the grant from before works. `program-hash.sh` gives the hash the contract accepts |
| (e) | The same decision cannot run twice |
| (j) | After an upgrade, the same refusals hold |
| (n) | A later call in the same group as `upgrade()` already runs the new program |
| (f) | `replaceAdmins` and `rotateGuardian` void a pending upgrade |
| (g) | `cancelUpgrade` deletes it. Cancelling nothing is refused. `approveUpgrade` refuses format 0, more than 64 global entries and a target above 2 |
| (k) | An upgrade with new sizes works for a funded sender, who then carries the minimum balance, and fails with `below min` otherwise. It runs at the last second of its 30-day window |
| (l) | A ready `upg1` in another application does not upgrade the registry. A registry decision approved before a key change is refused. A registry upgrade approved by the gate's majority waits, refuses wrong programs, sizes and a replay, and keeps the grant |
| (h) | An upgrade not carried out within 30 days of its ready time is refused, from the first second after the window |
| (i) | `renounce()` needs its own ready decision: ready gate and registry decisions and a cancelled renounce decision do not renounce. After `renounce`, every upgrade path is refused for good |

- Mutation check: each of 11 single checks removed from the contracts (ready time, approval hash, clear hash, sizes, epoch, 30-day window, deleting `upg0`, renounced, registry replay, registry already bound, the bare non-NoOp assert) makes the test fail. So do 12 more: the `bind` creator check, the 1-year ceiling, a decision on any vote, the floor in place of the stored wait (twice), the registry's epoch check, the registry reading the decision from the sender's foreign application, format 0, `renounce()` on `upg0`, the 64-entry cap, `>` for `>=` at the ready time and `<` for `<=` at the window's end.
- `bash tests/governor-limits.sh` also checks that the fullest state fits the new schema (44 byte slices with all three `upgN` keys, 17 integers), and measures `approveUpgrade` with 11 seats.
- Clients: `tests/gates.sh` and `tests/windows-logic.ps1` run the shared `upgrades` cases of [tests/fixtures/gates.json](../tests/fixtures/gates.json) on healthy and stalled ledgers: known and unknown `format`, legacy pins, registry binding, each pending line, voided, lapsed and given-up decisions, recovery disagreements, a program change during staging, the registry pin table and `UpgradePending` telemetry, a registry with an unknown or missing `format`, a registry program change during staging, ready times after the year 9999 (`unix time N` in both clients), off-host revocation through the registry's own gate, no event on `check`, and a failed delivery sent again. `tests/scheduled-ledger.sh proposals` and `Invoke-Update` in `tests/windows-logic.ps1` also run `apply` with telemetry on: one `UpgradePending` event per decision, none on the next pass, and `pending_upgrades` in `last-poll.json`. 12 Bash and 16 PowerShell single-line mutants each made their suite fail, and 13 Bash and 6 PowerShell more for these cases.
- On 2026-12-12, `tests/upgrades.sh` ran PowerShell 7 on Linux against the live private ledger after the gate program changed. The preview read the booked target. The test substitutes the Windows service layout and clock, and uses the real local algod API and authorization checks. It skips this step if `pwsh` is unavailable.
- The local tproxy handler accepted valid `UpgradePending` requests for all three decisions and rejected nine malformed cases. This was an in-process test without production delivery.
- Not tested: rekeying the application account, `tests/booked-upgrade.sh`, `tests/windows-delegation.ps1` and the other PowerShell chain suites with the new programs, and anything on a public network.

To reproduce the pinned programs and ARC-56, build the Algorand TypeScript with `cd contract && bun install --frozen-lockfile && bun run build && python3 artifacts.py --check`.

### Release tiers

[Results and numbers](../tests/results/release-tiers-2026-12-10.md).

| Suite | How it runs | What it proves |
|---|---|---|
| [tests/tiers.sh](../tests/tiers.sh) | Private dev-mode ledger, Ed25519 accounts, Algorand 5.1.1 tools. Build the contract first: without `contract/out` it stops at once (exit 2, `Build the contract first ...`). CI builds the contract, then runs it in the `ledger-tiers` group | The contract rules: table below, and client checks against the live gate |
| [tests/early-upgrade.sh](../tests/early-upgrade.sh) | Private two-node ledger in real time, the official 5.0.5 and 5.1.1 `linux-amd64` archives. Modes `early` and `blocked`. CI downloads both archives, checks their SHA-256 and runs the two modes on two runners in parallel | A real `algod` upgrade through an early booking, with no majority vote, and a blocked one that installs nothing |

`tests/tiers.sh`:

| Area | What it proves |
|---|---|
| Creation | Exactly 4 extra pages and 44 byte slices / 17 integers; 5 extra pages refused (`invalid schema`), 3 too few; `early` 0, `attesters` 0; refused registries (`unrecognized delegation registry`): registry 0, the pinned approval with another clear program, another approval program. Prints the program size (8,551 + 4 of 10,240, 1,685 free) |
| Governance | Eight governance calls with short integer arguments emit full-width ARC-56 event fields. Upgrade votes accept 7 extra pages and reject 8 for both targets. Reapproval, removal and pause preserve a future reservation until cancellation. A Réti cancellation logs the caller. |
| Proposals | Flags above 7, wrong mask lengths, duplicate digests, a zero mask and overlapping masks are refused; binary-only needs critical and a seat; the box and event carry flags and masks; one proposal per manifest and flags |
| Attesters | Zero, duplicate and admin keys refused. Replacing admins also checks for overlap. The governor-limit fixture exercises the final attester and eighth digest with eleven seats |
| Early path | One automated "official" vouch opens a release for an early booking with no majority vote, for a native node and a Réti node (`bookReti` mode 1: permit kind 1, binding zero and manifest; mode 0 of the same release refused with `unknown release`). The threshold counts vouches; `early` 0 closes the path; a new attester set voids earlier vouches. A concern, a hold, a removal, a binary-only proposal and disagreeing attesters each block the binary for good; only the majority approval makes it bookable again, and the approval never clears the block |
| No cap | Two 6% validators both book early in consecutive hours. An 11% node gets the calendar's own refusal, early or normal |
| Flags | A seat's corrected bundle (flags 3) is approved and the release box carries flags 3 |
| Binary-only | Never early. A normal booking needs mode 2 after approval. One call marks 8 binaries |
| Levels | `setLevel` only by the grants' delegate, with exact payments; the full matrix of levels 0-3 against flags 0, 1, 2, 3 and 5; platform masks; declining; lowering deletes the automatic booking, raising keeps it; a platform change cancels automatic consent and resets history, otherwise the same level keeps the booking and the level record byte for byte, with no rent moved; while the gate is paused a level is set, raised and lowered |
| `bookAuto` | A third account books without a storage payment, including a grouped call for five accounts; the booking names the grants' delegate; `GateOpened` (native and Réti) before `AutoBooked`; no re-roll; at most 3 rebooks per approval and cycle, none after a cancel or decline; refusals while paused, for a revoked grant and for grants expiring within 34,000 rounds (20,000 and 33,500 tried; 34,040 booked); a manual booking past its expiry with its window ahead no longer blocks; 5-account nodes and Réti pools |
| Same version | Binary-only build then public build of 7.0.4: the public build is booked in the same cycle (counter 0), the binary-only build after the public one is refused; after a cancel neither is booked again in that cycle; after a pause and resume the binary-only build is booked again (counter 0); a re-roll in the new cycle is refused and the 3-rebook rule holds |
| History | Reapproval or switching public builds cannot reset retries. The delegate can reset after an overstated version |
| Money | The gate's only payment is the rent refund of a non-automatic cancel, of the receipt's amount to the receipt's payer, with no close-to or rekey; no path charges the booking rent twice; a cancel with a level record refunds nothing |
| Client runs | A real `updater.sh check` accepts an early booking, skips it after a concern, accepts it again after the majority approves the same manifest, refuses a binary-only booking without acknowledgement, accepts the keeper's automatic booking; `updater.sh releases` lists approved, early, blocked and binary-only rows, and `automatic booked`; `updater.sh set-level` on a paused gate writes a group the gate accepts |

`tests/early-upgrade.sh OLD NEW [early|blocked]`:

| Mode | Steps | Proves |
|---|---|---|
| `early` | A 6% validator runs 5.0.5 (archive layout). The pipeline's automated attester proposes 5.1.1 and publishes one "official" verdict. The manifest lists an unreachable Algorand release-channel URL first. The delegate writes the booking with `updater.sh booking-request --early`, signs it off the node and sends it. `updater.sh apply` polls as the five-minute job does | Permit kind 1; `Starting scheduled upgrade`; the daemon is 5.1.1 and the ledger advances; `installed-release.json` names the target, version and manifest with `binary_only` false; the GitHub record was used, never the release-channel shortcut (`state/official-channel-v1` absent). Passed in 385 s on 2026-12-11 |
| `blocked` | The same, but an `apply` poll first stages the release (`Booking     early (1 of 1 vouches)`) and sleeps until the window. A seat's concern lands while it sleeps | That poll stops with `authorization or installation changed during staging` and never prints `Starting scheduled upgrade`. Every later poll says `Booking skipped: the early release is closed (blocked).` Nothing installs; `algod` and its PID stay. Passed in 899 s on 2026-12-11 |

- The archive carries an Algorand-style signature made with a throwaway key that a copy of the tree pins. The real keyring is checked against Algorand's real 5.1.1 signature by `tests/archive-signatures.sh`.
- The GitHub release record is a local fixture. A `curl` shim refuses every public URL.
- Run it in a private PID namespace when other `algod` processes run on the host:

  ```sh
  unshare --user --map-current-user --pid --fork --mount-proc bash tests/early-upgrade.sh node_stable_linux-amd64_5.0.5.tar.gz node_stable_linux-amd64_5.1.1.tar.gz early
  ```

Other suites changed for the tiers:

- `tests/gates.sh` and `tests/windows-logic.ps1`: 27 tier cases of [tests/fixtures/gates.json](../tests/fixtures/gates.json) (every booking kind, open and closed early records, binary-only marks, paused gates, an unknown kind, bookings whose window ended, silent in both clients), each with the local node and both recovery endpoints, plus endpoint disagreement on the early record, the running build's early record and the level record. Also:
  - the gate interface: formats 2 and 3 accepted, a format-1 gate (`pre_tiers_format_1`) refused with `unrecognized contract`;
  - request grants: `set-level` and `decline-release` with no booking, with a booking naming an old grant, and `apply` keeping the booking's grant;
  - the release check rule shared by `check`, `apply`, the preview and `booking-request`, including an unsigned early entry on a signed platform (`early release needs an Algorand signature`);
  - status lines (level without a booking, `manual`, `level void`, `Declined binary`, a held slot) and the `releases` states and `automatic` values, with a two-page box listing;
  - the held slot in both clients also for a booking skipped for stake above its share and for a revoked grant (`no (your pending booking)` and the status line);
  - level 2 (`no-consensus`) in `releases`, in both clients: approved releases of flags 0, 1 and 3 show `automatic yes`, flags 2 shows `no`;
  - `bookAuto`'s other refusals as `releases` shows them, in both clients: the same binary-only version in the same cycle (`no (same version already booked this cycle)`; cycle 0 no, cycle 2 yes, a public build yes), a level set for platform bit 5, and grants expiring at round 34,009 (`no (grants expire too soon)` and the status line) against 34,010 (`yes`);
  - an early row on a signed platform without the pinned keyring (`not bookable here: early releases need gpgv and the pinned Algorand keyring (...)`), and with a real keyring the booking command;
  - the preview with a cached manifest refuses an unsigned early entry (`early release needs an Algorand signature`);
  - the paused tier cases use pause cycle 1, so only the odd-cycle rule closes them;
  - `Temporary directory checks`: a run that stops inside a function leaves no temporary files;
  - 16 same-version cases (Bash), including binary-only rows for automatic, FUNC and normal bookings;
  - the `BINARY ONLY` prompt under a terminal: `yes` books; `no`, `y` and an empty answer cancel;
  - Windows: binary-only refused before download in `check` and `apply`; an early booking (kind 1) in `check` and `apply` refuses a manifest entry whose only URL is on the release channel (`Early release needs the GitHub release record`); `booking-request -Early` writes mode `01`, the all-zero approval ID and the early record reference, and checks the vouched manifest; `set-level -Level no-consensus` writes level `02`; `set-level` and `decline-release` are built on a paused gate; the argument refusals of `set-level` and `decline-release`; the receipt and the level record read before the release check, with the round advancing during the `goal` calls; the MSYS `gpgv.exe` of Git for Windows refused by name.
- `tests/archive-signatures.sh` (and its PowerShell half, which also runs alone): the pinned ring verifies the real 5.1.1 hashes signature; refused without fetching a key: another key in the ring, an attacker key that the profile ring trusts, an unknown signer, two `VALIDSIG`s, `BADSIG`, an expired key, an expired signing subkey, a revoked key, a missing signature or keyring; a user-owned `gpgv` copy refused in a root job on the pinned path but accepted for the profile keyring, the root-owned system `gpgv` accepted, a link resolved to `/usr/bin/gpgv`; early installs need the GitHub release record.
- `tests/unsigned-booking.sh`: the first `set-level` before any booking pays 68,500 + 153,500 with the `(level record L, permit and receipt P)` label, the next booking pays nothing; `decline-release`, a second decline (`Replaces the earlier declined binary`), a lowering to manual, a raise and a change to `no-consensus` (level byte `02` in both clients' files and on-chain), written by Bash and by PowerShell, signed off the node with `algokey sign` (Ed25519) and accepted on a private ledger.
- `TEST_DELEGATION_WIZARD=1 tests/delegation-registry.sh f1`: the `set-level` and `decline-release` files `updater.sh` writes, signed member by member with `algokey pq sign` by the Falcon-1024 delegate, are accepted; the level record reads level 1, then the declined binary.
- `tests/install-linux.sh`, `tests/install-macos.sh`: the installer step "Binary-only releases": without `gpgv` the node refuses binary-only releases and early releases that Algorand signs; `gpgv` found or offered, a `gpgv2`-only host, `gnupg2` with DNF, an install that provides nothing; on macOS no Homebrew `openssl@3`; `tests/install-macos.sh` also loads the updater as a root job with a `gpgv` that is not root-owned and expects `gpgv is not root-owned; ...`. `install-windows.ps1`: the Windows line, checked by the logic suite only.
- `tests/key-rotation.sh --embedded`: the pinned RPM path imports only the pinned RPM key. CI, and once in an `ubuntu:24.04` container with `rpm` 4.18.2 (2026-12-11).
- `tests/native-f1.sh`, `tests/governor-limits.sh`, `tests/upgrades.sh` (upgrades approved with format 3, one-character marker programs), `tests/bookings.sh` (manual bookings log the same events as before), `tests/stake-drift.sh`: moved to the new layouts and signatures.
- Mutation checks: 15 + 17 single checks removed from the contract each made `tests/tiers.sh` fail; after the review, the same-version rule (3 mutants), the grant floor, the clear-program check and both gate-opened logs too. Client mutants of the repairs (request grants, the running build's early record, recovery status, the release check rule, same-version rows, the held slot, signature refusals) each made their suite fail. One survives: removing `BADSIG` from the refusal pattern, because `gpgv`'s own exit code already refuses that case. In the final verification, 4 of 5 client mutants run against `tests/early-upgrade.sh` and 4 of 5 `tests/gates.sh` vacuity mutants failed at once; the two survivors (no GitHub record needed, the odd-cycle rule) failed after the fixes above. Spec check: each new test failed against its mutant (16 of 16, [results](../tests/results/release-tiers-2026-12-10.md#spec-check-additions-2026-12-11)).

Not tested:

- Any of it on a public network.
- A real `algod` install through a binary-only or automatic booking. Only the early path installed one.
- A full `booking-request --binary-only` with a real signed release: it needs a GitHub release record and a signed archive of a newer real version. The prompt and the refusals are tested; the success path is not.
- Under Windows PowerShell 5.1: the installer plans, the signature cases and the Docker data-directory case ([final verification](#final-verification-2026-12-11)).
- The changed CI jobs on hosted runners: GnuPG for Windows from Chocolatey, the parallel early-upgrade job, `tests/install-macos.sh` on `macos-15`.
- The macOS-only parts of `tests/install-macos.sh` (`otool` and the root-owned check on a real Mac).
- A real root run of the root-owned `gpgv` rule on Linux: inside a user namespace root's files show another owner, so the tests force the root check instead.
- `tests/booked-upgrade.sh`: changed for the tiers, not run, and no CI step calls it.
- The `set-level` warning about binary-only releases: no test of its own; the rule behind it is tested.
- A client-written early booking for a Réti node (`booking-request --early` on a Réti profile): the contract call is tested, the client's Réti request in mode 1 is not.
- Level files written by PowerShell and signed by a Falcon-1024 delegate: only the Bash files are signed with `algokey pq`.
- Contract mutants of the last three contract cases (a manual booking past its expiry, the same level, the 34,040-round grant).
- A validator near 9.3% of online stake in `tests/tiers.sh`.
- The release pipeline and any `bookAuto` sender other than the test's keeper account.

#### Final verification (2026-12-11)

Run on the code of commit `0c14666`, then again for the suites the last client fixes touched.

| Where | Suites | Result |
|---|---|---|
| Linux workstation, clean clone of `0c14666`, each ledger suite in a private PID namespace | Every step of the CI `ubuntu-24.04` job that needs no root: contract build and `artifacts.py --check`, both QR decoders, every line of `tests/check.sh`, `tests/delegation-registry.sh` in all its CI modes, `tests/native-f1.sh`, `tests/governor-limits.sh`, `tests/upgrades.sh`, `tests/tiers.sh`, `tests/bookings.sh` | Passed. `tests/check.sh` as one command cannot pass on that workstation: other sessions' `algod` processes are visible on the host, and inside the namespace `/usr/bin` is not owned by root. Run in two parts (all of it in the namespace without the `paths` case, then `failures.sh paths` on the host), both passed |
| Same, both modes | `tests/early-upgrade.sh` with the real 5.0.5 and 5.1.1 archives | Passed (`early` 262 s, `blocked` 637 s) |
| Same | `tests/key-rotation.sh --embedded` in an `ubuntu:24.04` container with `rpm` | Passed |
| Linux workstation, after the last client fixes | `tests/gates.sh`, `tests/windows-logic.ps1` (PowerShell 7), `tests/tiers.sh`, `tests/archive-signatures.sh`, `tests/install-macos.sh` (Linux part), `tests/early-upgrade.sh` both modes, `tests/check.sh` in the same two parts | Passed (`early` 385 s, `blocked` 899 s) |
| Windows 11 x64 PC: Windows PowerShell 5.1.26100.9818 (Desktop), culture pl-PL, a real FUNC testnet node (algod 5.1.1), no NodeUp, no Docker, no `gpgv.exe` | `tests/windows-logic.ps1`, from a folder under Program Files as in CI | First run: 21 checks passed, then the new argument-refusal block failed in the test itself (5.1 turns a child's error output into an exception, and the message wraps). After the test fix: all 27 checks passed, `PowerShell logic checks passed`, exit 0 |
| Same PC | `tests/install-windows.ps1` | Argument handling, read-only variables (30 scripts), closing lines and the Windows line of step "Binary-only releases" passed. The plan then stopped: `the running node is not synced with an active participation key` (the node has no participation key registered on chain). Plan scenarios not run |
| Same PC | `tests/archive-signatures.ps1` | Not run: no `gpgv.exe` on the PC. CI covers it on `windows-2022` with GnuPG for Windows |

Not run in the final verification:

- Steps that need root: `tests/privileged-log.sh`, `tests/scheduler-lifecycle.sh`.
- `TEST_ROLLBACK_POLLS=1 tests/delegation-registry.sh` (user `systemd` timers) and `tests/reboot-recovery.sh` (a guest VM).
- The `macos-15` and `windows-2022` jobs, and any GitHub Actions run.
- Under Windows PowerShell 5.1: the signature cases, the installer plans, the Docker data-directory case, `-LiveSources` and `-Archive`.

### Participation-key registration scenarios

The shared gate cases run through the Bash and PowerShell decision functions in two ledger states:

- a healthy local ledger;
- a diagnostic preview on a node stalled at round 5 with both RPCs serving round 10. Separate tests check that state-changing commands refuse before contacting either provider.

They cover:

- rotated and unregistered keys, and cleared registration;
- split vote and selection keys;
- inclusive validity boundaries;
- a key that expired between the local and public rounds.

Additional recovery cases exercise protocol suspension and two providers returning different registrations even when both pairs exist locally.

The repository test suite and the fixture suite on Windows 11 with Windows PowerShell 5.1 passed on December 5. [Scenario matrix](SCENARIOS.md) · [Shared cases](../tests/fixtures/gates.json)

## Acceptance procedure for a new host

For each supplied macOS, Windows or WSL host:

1. Record the installed controller, service identity, data directory, executable and architecture.
2. Use a disposable network or canary node.
3. Confirm a closed gate, a verified dry run, a successful exact upgrade and a subsequent no-op.
4. Exercise a revoked gate, a blocked primary mirror, interrupted service startup, a machine reboot with an outstanding journal, and a missed five-minute poll.
5. On macOS, include Homebrew tap drift and the FUNC system launch daemon.
6. On Windows, include locked executables, the FUNC service wrapper, protected ACLs, Task Scheduler's SYSTEM identity, and a stopped WSL distro.
