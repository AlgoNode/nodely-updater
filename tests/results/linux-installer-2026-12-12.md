# Linux one-line installer and testnet 5.0.5 → 5.1.1 upgrade, 2026-12-12

Times are UTC (Warsaw = UTC+1).

## Setup

- Two KVM guests on a test host (4 vCPU, 8 GiB, 100 GiB disk each, user-mode network). These are VMs, not
  physical hosts.
  - **Debian 13 (trixie)** genericcloud image. Official Algorand APT package `algorand` 5.0.5 under
    `algorand.service`, pinned with `/etc/apt/preferences.d/algorand.pref` (`Pin: version 5.0.5`, priority 1001).
    Daemon SHA-256 before the upgrade `37a5c1d2…952e`.
  - **Ubuntu 24.04.5** cloud image. GalaxyPay FUNC 5.5.4 `func_5.5.4_linux-amd64.deb` (SHA-256
    `bbcc02de…a661`, matches the release `.sha256`). The node was created through the FUNC API
    (`POST /algorand`), which installed algod 5.1.1 into `/usr/share/func/bin` and wrote
    `/lib/systemd/system/algorand.service` (`ExecStart=/usr/share/func/bin/algod -d /usr/share/func/algorand`,
    user `func-node`).
- Network: Algorand testnet. Both guests used fast catchup to catchpoint `70150000#QC4J5TDT…HX3Q`
  (official catchpoint service). About 35 minutes to a synced node.
- Accounts: one participation account per guest, funded with 9 testnet ALGO from the testnet treasury. A
  participation key valid for rounds 70154000–71200000 was made with `goal account addpartkey` on the guest and
  registered online with a keyreg signed off the guest with py-algorand-sdk (not through the guest's kmd).
- Installer under test: `install-linux.sh` from the signed GitHub release **v0.5.10**. Archive SHA-256
  `ade232ce…8b60`. `SHA256SUMS.asc` verified with fingerprint B13C12D9898E128C1136B022931AB1B112491E63.
  `install-linux.sh` is identical to the tagged commit d493300 (SHA-256 `a0a322b8…959d`). It was run as root in a
  pseudo-terminal (`script`) with the operator's command, without `--yes`, answering `A` (automated) to the one
  question:

  ```
  bash install-linux.sh --app-id 781362887 --creator COOP4HTKFJZCEZBDXCTCQBVIGOQXLBPNMBASVT3MYUCSDRZVYRVHFR6P2E \
    --mirror https://nup.run/m --version 0.5.10 --archive-sha256 ade232ce…8b60 --telemetry off|on
  ```

- The owner payment (Pera step) was sent from the participation account (A) with py-algorand-sdk: exact amount,
  empty note, while the installer waited.
- Each guest ran telemetry **off** first, from a disabled `logging.config`. The grant was then revoked
  (`updater.sh revoke-delegation`), the old delegate closed back to the treasury, and the installer ran again with
  telemetry **on**. That way each run created its own delegate, words and QR. The Debian guest stayed installed
  for the upgrade test.

## B052 results

| Scenario | Result | Evidence |
|---|---|---|
| Debian 13, DEB adapter, telemetry off | PASS | `Adapter deb · controller systemd (algorand.service) · job runs as root`; `Signature verified for B13C…1E63`; `algod excluded from unattended upgrades`, `/etc/apt/apt.conf.d/99-nodely-updater` = `Unattended-Upgrade::Package-Blacklist { "^algorand$"; };`; `Nodely telemetry left disabled`, `logging.config` `Enable:false`; recovery words line and 2 QR blocks (recovery + payment, 54 QR lines); `delegate.mnemonic` 25 words, mode 600; escrow paid 3,281,300 µA in round 70155419, settled in round 70155421, `Delegated authority is live for this node`; `Timer nodely-updater.timer is active`; `NodeUp 0.5.10 is installed.`, summary `Telemetry off`. Service runs without `User=` (root). First poll 19:03:09: `No currently authorized release`, `last-poll.json` `succeeded` / `authorization`. Exit status: see the note below. |
| Debian 13, DEB adapter, telemetry on | PASS | Same adapter line; `/etc/apt/apt.conf.d/99-nodely-updater is current`; `Nodely enabled (anonymous name) · instance configuration`, `logging.config` `Enable:true, Name:anon`; new delegate `ICXMHB67…FZFM`, words and 2 QR blocks, 25 words; grant settled in round 70155670 (previous request kept as `….saved`); timer active; `INSTALLER_RC=0`, summary `Telemetry on`. |
| Ubuntu 24.04, FUNC adapter, telemetry off | PASS | `Adapter func · controller systemd (algorand.service) · job runs as root`; profile `adapter func`, `data_dir /usr/share/func/algorand`, `unit algorand.service`; no APT policy file (correct, FUNC is not a package node); `Nodely telemetry left disabled`, `Enable:false`; words, 2 QR blocks, 25 words; grant settled in round 70155496; timer active; summary `Telemetry off`. First poll 19:03:11 `No currently authorized release`, `succeeded`. Exit status: see the note below. |
| Ubuntu 24.04, FUNC adapter, telemetry on | PASS | Same adapter line; `Nodely enabled (anonymous name)`, `Enable:true, Name:anon`; new delegate `ZK5AT5R4…WCYA`, words, 2 QR blocks, 25 words; grant settled in round 70155672; timer active; `INSTALLER_RC=0`. |
| Refusal: Debian guest, `algorand.service` stopped | PASS | `🛑 Stopped: no running algod: start the node and wait for it to sync, then rerun this installer`, rc 1, after the gpgv check and before any download: no `Downloading` line, `/opt/nodely-updater` and `/etc/nodely-updater` absent afterwards. |

The off runs printed the full summary (`NodeUp 0.5.10 is installed.`, the last step). Their exit status was not
captured: the test harness closed the pseudo-terminal's input after the run and `script` reported 143 for the
already finished command. The on runs logged the exit status inside the terminal: `INSTALLER_RC=0`.

Revocations of the first grants: `Revoke grant … for 131700 microAlgos`, the owner payment in round 70155607 (DEB)
and 70155609 (FUNC), then `Revoked grant MQWR27TU…RGMM.` and `Revoked grant 4GAP4MWO…OYXQ.`, `REVOKE_RC=0`.

### nup.run dispatcher (`curl -fsSL https://nup.run/install.sh | sudo bash -s -- --plan`)

The dispatcher still pins NodeUp 0.5.8. Both guests: rc 0, nothing installed.

- Debian: `Running validator PID 1647 at /var/lib/algorand`, `Active participation key registered on chain at round
  70155333`, `Adapter deb · controller systemd (algorand.service) · job runs as root`, `Gate app 781362887 found on
  this node's network`, `Plan only: deb / systemd, telemetry on, delegate ed25519, expiry 101691333`.
- Ubuntu FUNC: `Running validator PID 2618 at /usr/share/func/algorand`, `Adapter func · controller systemd
  (algorand.service) · job runs as root`, `Gate app 781362887 found`, `Plan only: func / systemd, telemetry on,
  delegate ed25519, expiry 101691461`.

### FUNC layout check (finding, not a pass)

A fresh FUNC 5.5.4 install with one Algorand node left none of the files the updater refuses: no `algorand.json`,
no `voi` or `voi.data`, no `node-update.json` in `/usr/share/func` (FUNC's default node-update mode is `notify`
when the file is absent). FUNC did write `health-algorand.json`, `health-voi.json`, `auth.json` and
`sessions.json`, which the updater ignores. Adopting an existing node in FUNC or running a Voi node was not tested,
so the refusal paths in `lib/install.sh` were not exercised by real FUNC.

FUNC cannot create a testnet node itself. Its `Templates/algorand.tar` holds the mainnet genesis and a
`config.json` with `"DNSBootstrapID": "<network>.algonode.org"` and `"EndpointAddress": "0.0.0.0:8081"`. For this
test the FUNC node was switched to testnet by hand: `genesis.json` replaced with FUNC's own
`/usr/share/func/genesis/testnet/genesis.json`, `mainnet-v1.0` removed and `DNSBootstrapID` dropped (testnet has no
`testnet.algonode.org` SRV record, so the node found no peers). The FUNC API stays on `0.0.0.0:8081`
(`algod.net` = `[::]:8081`); NodeUp accepted it (`PID 2618 holds the data lock and owns http://127.0.0.1:8081`).

## B060 telemetry (dw2)

`algonode.telemetry_4160_upgrader WHERE network = 'testnet-v1.0'`, filtered by the two guests' `logging.config`
GUIDs:

| ts (UTC) | phase | uuid | install_type | algod | func |
|---|---|---|---|---|---|
| 2026-12-12 19:07:11.940 | Installed | f028ae07-1f96-4755-b760-67771bd52b69 | deb | 5.0.5 | |
| 2026-12-12 19:07:17.257 | Installed | 765a5d12-8217-43fd-a360-dfcf9bdea53b | func | 5.1.1 | 5.5.4 |
| 2026-12-12 19:08:03.573 | Heartbeat | f028ae07-1f96-4755-b760-67771bd52b69 | deb | 5.0.5 | |
| 2026-12-12 19:08:06.534 | Heartbeat | 765a5d12-8217-43fd-a360-dfcf9bdea53b | func | 5.1.1 | 5.5.4 |

No rows for either GUID while telemetry was off (18:55–19:07).

## B056 Linux: real 5.0.5 → 5.1.1 upgrade through gate 781362887 (Debian guest, DEB adapter)

The Debian guest ran the official `algorand` 5.0.5 package (`/usr/bin/algod` `37a5c1d2…952e`), with NodeUp 0.5.10 installed by
the telemetry-on run above (delegate `ICXMHB67…FZFM`). The APT pin (`algorand.pref`, 5.0.5 at priority 1001) does not
block the updater's own check: `apt-get --simulate --no-download --no-remove --no-install-recommends install
./algorand_5.1.1_amd64.deb` gives `Inst algorand [5.0.5] (5.1.1 …, local-deb)`.

| Step | Time (UTC) | Result |
|---|---|---|
| `updater.sh releases` | 19:08 | `5.1.1  9b45c6d6…c7c6  flags none  approved` for linux-amd64-deb |
| `booking-request --target 9b45c6d6… --expiry 70160700 --out /var/tmp/booking.txn` | 19:08 | Refused: `Stopped: writable privileged path: /var/tmp` (see defects) |
| Same with `--out /root/b052/booking.txn` | 19:08 | Two-member group: permit deposit 131,400 µA to the gate account and a booking call (fee 257,000 µA), window 0 (earliest), mode 0 |
| Signed as B (py-algorand-sdk, words read from `delegate.mnemonic` on the guest, never printed), simulated (no failure), sent with `goal clerk rawsend` on the guest | 19:08:58 | `committed in round 70155711` (txids `MZVHZ425…`, `RXCSHHVN…`) |
| Preview `apply --dry` | 19:09 | `Booking waiting  2026-12-12 20:28:00 UTC → 2026-12-12 20:33:00 UTC` |
| Polls 19:13 to 20:18 | every 5 min | `Release cached; outside booking window` |
| Poll 20:23:03 | 20:23:05 | Downloaded the package and verified the Algorand signature (`Good signature from "Algorand developers"`), then waited for the window |
| Swap | 20:28:06 | `Starting scheduled upgrade at decision round 70157463`, `algorand.service` stopped, `Unpacking algorand (5.1.1) over (5.0.5)` |
| Same run | 20:28:08 | The package's postinst started `algorand.service` itself. The run then stopped with `Stopped: another algod is running; supply a complete installation inventory` and exit 1 (defect below) |
| Next poll (the 20:28:03 tick, held back while the 20:23 run was active) | 20:28:08 → 20:28:14 | Journal recovery: `Verified the installed daemon and advancing ledger`, `last-poll.json` `succeeded` / phase `recovery` |
| Installed daemon | 20:28:31 | `/usr/bin/algod` SHA-256 **9b45c6d67f995f6815323939776ee3a04e405fd8bc205fb4750422611058c7c6**, `dpkg-query` `algorand 5.1.1`, `installed-release.json` target 9b45c6d6…, version 5.1.1, manifest `a5356787…0027`, `binary_only:false` |
| Rounds after the swap | 20:28:59–20:29:19 | 70157483 → 70157486 → 70157490; participation key still registered (`yes … 70154000 71200000`) |
| Next poll | 20:33:03 | `No currently authorized release` (the window closed at 20:33:00), algod PID 45394 unchanged, no transaction journal, `succeeded` / `authorization`, same daemon hash |

Telemetry for the Debian guest's GUID (dw2, `network='testnet-v1.0'`):

| ts (UTC) | phase | algod | target | code |
|---|---|---|---|---|
| 19:13:04.334 | Intent | 5.0.5 | 9b45c6d6 | |
| 20:23:04.555 | Started | 5.0.5 | 9b45c6d6 | |
| 20:28:08.924 | Failed | | 9b45c6d6 | restart |

No `Succeeded` row followed: the run that recovered did not report success.

Verdict: the node was upgraded inside the booked window to the approved digest and kept advancing, and the next
poll changed nothing. The scheduled apply itself **failed** and the next poll's recovery finished the job, so the
upgrade is recorded as **PASS with defect**, not a clean pass.

### Pause and revoke

- **Pause: NOT RUN.** The only pause is gate-wide (`pause()void` by the guardian or one admin). It would cancel
  every booking on shared gate 781362887, including the Windows session's 5.1.1 booking, and a resume needs a
  2-of-3 vote the operator has not approved. The guardian `pause()` call was simulated (no failure, gate at
  cycle 0, sequence 5) and never sent. The gate was left active.
- **Revoke:** `updater.sh revoke-delegation` on both guests, with the owner payment of 131,700 µA in round
  70157666 (DEB) and 70157668 (FUNC). Results: `Revoked grant E42ZL3MR…YXWY.` and `Revoked grant JFQTCGZX…W7UM.`,
  `REVOKE_RC=0`. Preview on the Debian guest after the revocation: `installed 5.1.1 (stable)`, `No currently
  authorized release. Action: leave the node running.`

## Testnet ALGO

From the treasury: 18.000 ALGO (9 to each participation account). Returned by closing both delegates of each guest
and both participation accounts after keyreg offline: 17.173 ALGO. **Net spent: about 0.83 ALGO**. That covers 4
grants (0.0573 locked in the registry and 0.016 fees each), 4 revocations (0.0317 net each), one booking (0.257 fee
+ 0.1314 permit deposit + 0.001) and transaction fees. All test accounts are closed and none is online.

## Defects

1. **DEB upgrade: the package postinst restarts algod, and the scheduled apply then fails.** v0.5.10
   `updater.sh` (`install_prepared`, then `recover` → `start_if_needed`, `lib/recovery.sh:41`). The Debian
   `algorand` package's postinst runs `deb-systemd-invoke start algorand.service`, so algod runs again within
   about 2 s of `dpkg --install`. `start_if_needed` sees no running daemon yet (`algod.pid` not rewritten) and
   calls `check_binary_users ''`. That finds the new PID and dies in `check_installation_scope`
   (`lib/install.sh:115`) with `another algod is running; supply a complete installation inventory`. Effects:
   - the apply exits 1;
   - telemetry sends `Failed` with code `restart`;
   - the next poll's journal recovery verifies the daemon and finishes;
   - no `Succeeded` event is ever sent.

   Reproduction: a Debian 13 node with the official `algorand` 5.0.5 under `algorand.service` and NodeUp 0.5.10
   from the one-liner. Book 5.1.1 (`9b45c6d6…`) and let the timer run in the window. The journal at 20:28:08
   shows `Started algorand.service` from the postinst, then `Stopped: another algod is running`. This is a race,
   so a slower postinst may pass. The private-ledger rehearsal used the archive adapter and did not cover it.
2. **The documented booking path is refused.** USER-GUIDE (d493300, lines 269, 300, 304, 484, 527, 568, 616)
   tells Linux users to write and copy files in `/var/tmp`. `sudo /opt/nodely-updater/updater.sh booking-request
   /etc/nodely-updater/node.json --target 9b45c6d6… --expiry 70160700 --out /var/tmp/booking.txn` stops with
   `Stopped: writable privileged path: /var/tmp`. A root-only directory works. `goal clerk rawsend -f
   /var/tmp/booking.signed` works.
3. **Telemetry gap after recovery.** dw2 has no `Succeeded` or recovery row after the `Failed` row, so remote
   monitoring shows a failed upgrade on a node that runs the target build. Same run as defect 1.

FUNC-side notes, not NodeUp defects: FUNC 5.5.4 cannot create a testnet node (mainnet genesis and
`<network>.algonode.org` bootstrap in its template). The FUNC refusal files were never present (see above).

## Deviations from the plan

- Participation keys were registered with a keyreg signed off the guest (py-algorand-sdk), not from the guest's
  kmd. The escrow payments that stand in for the Pera step were sent the same way.
- The exit status of the two telemetry-off runs was not captured (the harness closed the terminal input after
  the run). Both printed the final summary.
- The "off then on" pairs used a revocation between runs, so every run made a fresh delegate. The
  `--telemetry off` run on a node whose telemetry was already on was not tested.
- The apt pin was a preferences file, not `apt-mark hold`, which the updater refuses (`algorand is held`).
- No Pera phone scan and no QR decode: QR presence was counted from the terminal output (2 blocks per install,
  1 per revocation).

## Cleanup

Both guests were shut down and their disks and scratch directory deleted on the test host. The qemu packages
(`qemu-system-x86`, `qemu-utils`, `cloud-image-utils`, `genisoimage`) stay installed there. All test accounts were
taken offline and closed back to the treasury. The gate was not changed.

## B115 rerun with the fix (test overlay)

Run 2026-12-12 22:00 to 2026-12-13 00:16 UTC: a real booked 5.0.5 → 5.1.1 upgrade on testnet through gate 781362887,
with the B115 fix from branch `b112-b115-fixes` (5235ca8) placed over the signed 0.5.10 install.

### Setup

- One fresh KVM guest on a test host: Debian 13.8 genericcloud, 4 vCPU, 8 GiB, 100 GiB disk, user-mode network.
- Official APT repo `releases.algorand.com/deb stable`, `algorand` 5.0.5 (`/usr/bin/algod` `37a5c1d2…952e`) under
  `algorand.service` (`User=algorand`). Pinned with `/etc/apt/preferences.d/algorand.pref` (`Pin: version 5.0.5`,
  priority 1001), not `apt-mark hold`.
- Switched to testnet (`genesis/testnet/genesis.json`), fast catchup to `70150000#QC4J5TDT…HX3Q` (about 40 min).
- Participation account `JCJ4EQNW…CMDE` funded with 6 testnet ALGO from the treasury. The partkey (rounds
  70158900–71200000) was made with `goal account addpartkey` on the guest and registered online with a keyreg signed
  off the guest (round 70158963).
- NodeUp installed exactly as before: signed v0.5.10 `install-linux.sh` (`a0a322b8…959d`, same as d493300), run as
  root in a pty with `--app-id 781362887 --creator COOP4HTK…6P2E --mirror https://nup.run/m --version 0.5.10
  --archive-sha256 ade232ce…8b60 --telemetry on`, answering `A`. Results:
  - `Signature verified for B13C12D9898E128C1136B022931AB1B112491E63`
  - `Adapter deb / Controller systemd (algorand.service)`
  - delegate `NIFNCQ6F…SGUQ`
  - escrow `KPWKUB6S…H6MU4` paid 3,281,300 µA from A with an empty note (round 70159793)
  - grant settled in round 70159796
  - `Timer nodely-updater.timer is active`, `NodeUp 0.5.10 is installed.`, `INSTALLER_RC=0`
  - telemetry GUID `ee303489-2c73-4446-9e94-0fd6e954c6b9`

### Test overlay

The fix is unreleased, and the installer accepts only releases signed with the pinned NodeUp key. Nothing was signed.
These branch files were copied over `/opt/nodely-updater` with `install -o root -g root -m <original mode>`, then
`mv`, while `nodely-updater.service` was inactive:

- `lib/install.sh`, `lib/ledger.sh`, `lib/recovery.sh`, `lib/scheduler-files.sh` and `lib/telemetry.sh` (root:root
  644)
- `updater.sh` (755)

`lib/upgrader-events.ps1` was skipped (Windows only). Each file passed `bash -n`. Their SHA-256 matched the branch
after the overlay (22:13), before each window's poll (22:57, 23:56) and after the swap (00:11).

- Branch `updater.sh` also carries the B111 one-line change (`report_layout no-telemetry`). 0.5.10's `lib/preview.sh`
  ignores that argument.
- The updater did not refuse the overlay. It has no self-hash check.
- The dry preview still loaded the profile: `No currently authorized release. Action: leave the node running.`,
  rc 0.
- `releases` listed `5.1.1  9b45c6d6…c7c6  flags none  approved` for linux-amd64-deb.
- Telemetry still reports git hash `d4933004…` (the release build), not the branch.

### Window 1: FAIL on a new DEB defect (the B115 path was not reached)

| Step | Time (UTC) | Result |
|---|---|---|
| `booking-request --target 9b45c6d6… --expiry 70165000 --out /root/b115/booking.txn` (root-only dir) | 22:14 | Permit deposit 131,400 µA + booking call (fee 257,000 µA), window 0 |
| Signed as B off the guest (py-algorand-sdk), simulated (no failure), `goal clerk rawsend` | 22:14:25 | committed in round 70159817 |
| Preview | 22:14 | `Booking waiting`, `2026-12-12 23:00:00 UTC → 2026-12-12 23:05:00 UTC` |
| Polls 22:19 to 22:54 | every 5 min | `Release cached; outside booking window` |
| Poll 22:59 | 22:59:04 | Algorand signature `Good signature`, then `E: Unable to fetch some archives, maybe run apt-get update or try with --fix-missing?`, `Command failed at /opt/nodely-updater/lib/install.sh:473`, exit 100 |
| Poll 23:04 | 23:04:04 | Same failure, exit 100 |
| Poll 23:09 | 23:09:01 | `No currently authorized release` (window closed). Node still 5.0.5, `37a5c1d2…`, no transaction journal |

Cause (reproduced by hand on the guest):

- `prepare` runs `apt-get --simulate --no-download --no-remove --no-install-recommends install
  /var/lib/nodely-updater/work/algorand.deb` (`lib/install.sh:473`).
- The official repo's index lists the same `algorand` 5.1.1, so APT takes the package from the repo
  (`Inst algorand [5.0.5] (5.1.1 Algorand:stable, local-deb [amd64])`).
- With `-o Debug::pkgAcquire=1` it plans `Fetching
  https://releases.algorand.com/deb/pool/main/a/algorand/algorand_stable_linux-amd64_5.1.1.deb to
  /var/cache/apt/archives/partial/algorand_5.1.1_amd64.deb`, and `--no-download` refuses.
- The same command without `--no-download` succeeds, and so does `--no-download` with
  `/var/cache/apt/archives/algorand_5.1.1_amd64.deb` present.

So any DEB node whose APT lists carry the target version, and whose APT cache lacks the archive, fails every scheduled
apply in preparation. That is the standard install from the official repo. The `Command failed` lines here are a real
unguarded failure, not the B114 false report. The earlier run on this page passed this step. Its guest probably had the
archive cached, but that guest is gone, so this is unverified.

### Window 2: B115 fix verified, with the 5.1.1 archive pre-cached

Deviation from a stock node: APT's own cache was seeded with `apt-get install --download-only algorand=5.1.1`. The
pin still held 5.0.5 (`Installed: 5.0.5`, `Candidate: 5.0.5`), and the cached file matched the updater's work copy
(`229e86c0…1650`). The hand-run simulate then printed `Inst`/`Conf algorand … (5.1.1 Algorand:stable, local-deb)`.
Nothing else changed: no NodeUp edit, no `apt-get update`, no pin change.

| Step | Time (UTC) | Result |
|---|---|---|
| Second booking (`--expiry 70166122`, `--out /root/b115/booking2.txn`) | 23:13:30 | Booking call only (permit deposit 0, fee 257,000 µA), simulated, committed in round 70161126 |
| Preview | 23:13 | `2026-12-13 00:00:00 UTC → 2026-12-13 00:05:00 UTC` |
| Polls 23:19 to 23:54 | every 5 min | `Release cached; outside booking window` |
| Poll 23:59 (bash PID 40227) | 23:59:02 | `Good signature from "Algorand developers"`, then waited for the window |
| Swap, same run | 00:00:04 | `Starting scheduled upgrade at decision round 70162155 (ledger timestamp 1797120000)`, `Stopped algorand.service`, `Unpacking algorand (5.1.1) over (5.0.5)` |
| Same run | 00:00:08 | The postinst started the unit: system journal `Started algorand.service`, `MainPID=42514`, `ExecMainStartTimestamp … 00:00:08` |
| Same run | 00:00:09 | `Adopted PID 42514, started by the package's maintainer script` |
| Same run | 00:00:16 | `Verified the installed daemon and advancing ledger`, `nodely-updater.service: Deactivated successfully` (exit 0) |
| Installed daemon | 00:11 | `/usr/bin/algod` SHA-256 **9b45c6d67f995f6815323939776ee3a04e405fd8bc205fb4750422611058c7c6**, `dpkg-query` `algorand 5.1.1`; `installed-release.json` target 9b45c6d6…, version 5.1.1, manifest `a5356787…0027`, `binary_only:false`; algod PID 42514 unchanged |
| Rounds | 00:11 | 70162409 → 70162411 → 70162413; partkey still installed (70158900–71200000) |
| Poll 00:04 | 00:04:01 | `Approved daemon already installed`, exit 0 |
| Poll 00:09 | 00:09:01 | `No currently authorized release`, exit 0, `last-poll.json` `succeeded` / `authorization` |

There was no `another algod is running` in the job log (count 0).

The same run logged two false `Command failed` lines:

```
2026-12-13T00:00:09Z Command failed at /opt/nodely-updater/lib/recovery.sh:164
2026-12-13T00:00:11Z Command failed at /opt/nodely-updater/lib/recovery.sh:164
```

Line 164 is the strict probe subshell in `health()` (`( set -e; layout; read_build; … read_synced_round … ) >
"$tmp/healthy"`). Its expected failures while the restarted daemon comes up are retried, but the inherited ERR trap
logs them. This is the B114 class in a spot the B114 fix did not cover, and it predates this branch (`health()` is
unchanged). The run still succeeded.

Telemetry (dw2 `algonode.telemetry_4160_upgrader`, `network='testnet-v1.0'`, uuid `ee303489-…c6b9`):

| ts (UTC) | phase | algod | target | code |
|---|---|---|---|---|
| 2026-12-12 22:13:35.808 | Installed | 5.0.5 | | |
| 2026-12-12 22:19:00.798 | Heartbeat | 5.0.5 | | |
| 2026-12-12 22:19:01.776 | Intent | 5.0.5 | 9b45c6d6 | |
| 2026-12-12 22:59:01.807 | Started | 5.0.5 | 9b45c6d6 | |
| 2026-12-12 22:59:04.881 | Failed | 5.0.5 | 9b45c6d6 | preparation |
| 2026-12-12 23:04:02.235 | Started | 5.0.5 | 9b45c6d6 | |
| 2026-12-12 23:04:04.433 | Failed | 5.0.5 | 9b45c6d6 | preparation |
| 2026-12-12 23:59:02.030 | Started | 5.0.5 | 9b45c6d6 | |
| 2026-12-13 00:00:16.614 | Succeeded | 5.1.1 | 9b45c6d6 | |

The two `Failed` rows belong to window 1 (the APT defect). Window 2 shows `Started` then `Succeeded` and no `Failed`.

Verdict:

- B115 fix verified, with the 5.1.1 archive pre-cached. The scheduled run itself adopted the package-started daemon,
  completed the swap with exit 0 and reported `Succeeded`.
- The booked upgrade as a whole is **FAIL** on a stock node from the official APT repo: window 1 failed on the new
  `--no-download` defect above.

### Revoke and pause

- **Pause: not sent.**
- **Revoke:** `updater.sh revoke-delegation /etc/nodely-updater/node.json …delegation-036977f0….json`, answering
  `yes`. The owner paid 131,700 µA to `XJL2VZOC…ZFII` with an empty note (round 70162467), and the revocation was
  committed in round 70162469: `Revoked grant KPWKUB6SRB4PE65DUZI6POJNDST2YS324SQ3VWTEI6ZTRMVGZPWEWH6MU4.`,
  `REVOKE_RC=0`.
- Preview after the revocation: `installed 5.1.1 (stable)`, `No currently authorized release. Action: leave the
  node running.`
- The first try without `yes` stopped with `Stopped: revocation cancelled`, rc 1, as designed.

### Testnet ALGO

- From the treasury: 6.000 ALGO, plus 0.001 fee.
- Returned: 5.2416 ALGO. The delegate closed with 2.5596 and A closed with 2.6820, after keyreg offline (round
  70162483).
- **Net spent: about 0.76 ALGO**:
  - grant: 0.0733
  - two bookings: 0.3904 + 0.257
  - revocation: 0.1327
  - keyreg and close fees
- All accounts are closed (0 balance) and offline.

### Cleanup

The guest was stopped, and its disk and scratch directory were deleted on the test host. The local scratch,
including the account state and the copied delegate words, was deleted. Nothing was committed.

### Defects from this rerun

1. **DEB apply fails in preparation when the APT lists carry the target version** (new, blocks DEB upgrades from the
   official repo). Location: `lib/install.sh:473`, `apt-get --simulate --no-download … install "$pkg"`. Effects:
   - APT resolves the local deb to the repo origin and needs a download, so `--no-download` exits 100;
   - every poll in the window fails, telemetry `Failed`/`preparation`;
   - the booking lapses.

   Reproduction: Debian 13, official `algorand` repo configured and updated, 5.0.5 pinned, no
   `algorand_5.1.1_amd64.deb` in `/var/cache/apt/archives`. Book 5.1.1.
2. **False `Command failed at lib/recovery.sh:164`** during the post-swap health retries (B114 class, pre-existing).

## B116 stock-node rerun

Run 2026-12-13 00:25 to 02:15 UTC: one booked 5.0.5 → 5.1.1 upgrade on testnet through gate 781362887, on a stock
DEB node, with branch `b112-b115-fixes` at 777285e (`Record the B115 DEB rerun on testnet`) placed over the signed
0.5.10 install. Result: **PASS**.

### Setup (stock node, nothing hand-seeded)

- One fresh KVM guest on a test host: Debian 13.8 genericcloud (image checked against Debian's `SHA512SUMS`), 4 vCPU,
  8 GiB, 100 GiB disk, user-mode network.
- Official APT repo as documented by Algorand: key `releases.algorand.com/key.pub`, source
  `deb [arch=amd64] https://releases.algorand.com/deb/ stable main`, then `apt-get update`. `apt-cache policy` listed
  5.1.1 at 500 and 5.0.5 pinned at 1001 (`/etc/apt/preferences.d/algorand.pref`). `apt-get install algorand`
  installed 5.0.5 (`/usr/bin/algod` `37a5c1d2…952e`) under `algorand.service` (`User=algorand`).
- No `apt-get install --download-only`, nothing copied into `/var/cache/apt/archives`, no `apt-get` run after the
  install other than `--simulate` by the updater itself.
- Switched to testnet, fast catchup to `70160000#H2LYJEVG…6XSQ` (about 55 min).
- Participation account `SAE4QXJT…7DLI` funded with 6 testnet ALGO. Partkey (rounds 70163400–71200000) made with
  `goal account addpartkey` on the guest, registered online with a keyreg signed off the guest (round 70163472).
- NodeUp installed from the signed v0.5.10 release: `SHA256SUMS.asc` good signature from
  B13C12D9898E128C1136B022931AB1B112491E63, archive `ade232ce…8b60`, `install-linux.sh` `a0a322b8…959d` (same as
  d493300). Run as root in a pty with `--app-id 781362887 --creator COOP4HTK…6P2E --mirror https://nup.run/m
  --version 0.5.10 --archive-sha256 ade232ce…8b60 --telemetry on`, answering `A`. The installer output was kept in a
  root-only file on the guest and read only through an allow-list filter, so the delegate words never left the guest
  except as a 600 file for signing.
  - `Signature verified for B13C12D9898E128C1136B022931AB1B112491E63`
  - `Adapter deb · controller systemd (algorand.service) · job runs as root`
  - delegate `SUX3NID5…GTINU`, escrow `VUKRO7M6…GS77A` paid 3,281,300 µA from A with an empty note (round
    70163490), grant settled in round 70163493
  - `Delegated authority is live for this node`, `Timer nodely-updater.timer is active`, `NodeUp 0.5.10 is
    installed.`, `Telemetry on`, `INSTALLER_RC=0`
  - telemetry GUID `f9089f88-b74b-4e94-b98e-0299357cc1c4`

### Test overlay

Copied over `/opt/nodely-updater` at 01:01 with `install -o root -g root -m <original mode>` then `mv`, while
`nodely-updater.service` was inactive. Each file passed `bash -n`:

| File | Mode | SHA-256 (branch 777285e) |
|---|---|---|
| `lib/install.sh` | 644 | `a08974b712521ec5e51eb70c21b088bd6b15f0000287314924a5ebc6a0f90903` |
| `lib/ledger.sh` | 644 | `7b5dabdab5e044838e98b36564e8de473e8367158ecffac42abe9ddfca96a0b7` |
| `lib/recovery.sh` | 644 | `eaf56d81da6ed4c1f001797110cc454ab3a9c2cbee7a6e69a1be28179978152a` |
| `lib/scheduler-files.sh` | 644 | `479a10c340c0bf918ada712ebf8b7067c3f79c423735a9ec0a4c7d2f14813b56` |
| `lib/telemetry.sh` | 644 | `90be40220f37ba4cca67aeca4a33096e95d9e796859146e40f6d89f0ca815b75` |
| `updater.sh` | 755 | `be9e5975fe323af2c7d03566b084b152abe74c9fe2729672108a485a6cdf16b7` |

The hashes matched after the overlay, at 01:56 (before the window) and at 02:12 (after the swap). Not overlaid, as in
the B115 rerun: `lib/booking-request.sh` (B110), `lib/preview.sh` and `install-linux.sh` (B111), which are already
on main, and the Windows files. `releases` listed `5.1.1  9b45c6d6…c7c6  flags none  approved` for linux-amd64-deb.

### APT cache before the window

At 01:01 and again at 01:56: `/var/cache/apt/archives` held only `algorand_5.0.5_amd64.deb` (from the install) and
the gnupg/jq packages; `partial/` was empty; `apt-cache policy algorand` `Installed: 5.0.5`, `Candidate: 5.0.5`.
After the swap (02:12) the cache still held no `algorand_5.1.1` file.

### The booked window

| Step | Time (UTC) | Result |
|---|---|---|
| `booking-request --target 9b45c6d6… --expiry 70169000 --out /root/b116/booking.txn` | 01:01 | Permit deposit 131,400 µA + booking call (fee 257,000 µA), window 0 |
| Signed as B off the guest, simulated (no failure), `goal clerk rawsend` on the guest | 01:01:40 | committed in round 70163519 |
| Preview | 01:01 | `Booking waiting`, `2026-12-13 02:00:00 UTC → 2026-12-13 02:05:00 UTC` |
| Polls 01:05 to 01:50 | every 5 min | `Release cached; outside booking window` |
| Poll 01:55:45 (bash PID 25576) | 01:55:48 | `gpgv: Good signature from "Algorand developers <dev@algorand.com>"`, then waited for the window |
| Swap, same run | 02:00:07 | `Starting scheduled upgrade at decision round 70164811 (ledger timestamp 1797127201)`, `Stopped algorand.service`, `Unpacking algorand (5.1.1) over (5.0.5) ...` |
| Same run | 02:00:10 | postinst: system journal `Started algorand.service`, `MainPID=28235` |
| Same run | 02:00:11 | `Adopted PID 28235, started by the package's maintainer script` |
| Same run | 02:00:18 | `Verified the installed daemon and advancing ledger`, `nodely-updater.service: Deactivated successfully` (exit 0) |
| Poll 02:00:45 | 02:00:47 | `Approved daemon already installed`, exit 0 |
| Poll 02:05:45 | 02:05:46 | `No currently authorized release`, exit 0 |
| Poll 02:10:45 | 02:10:46 | `No currently authorized release`, exit 0; `last-poll.json` `succeeded` / `authorization` |

The job log was:

```
2026-12-13T01:55:48Z gpgv: Good signature from "Algorand developers <dev@algorand.com>"
2026-12-13T02:00:07Z Starting scheduled upgrade at decision round 70164811 (ledger timestamp 1797127201)
2026-12-13T02:00:07Z Unpacking algorand (5.1.1) over (5.0.5) ...
2026-12-13T02:00:09Z Setting up algorand (5.1.1) ...
2026-12-13T02:00:11Z Adopted PID 28235, started by the package's maintainer script
2026-12-13T02:00:18Z Verified the installed daemon and advancing ledger
2026-12-13T02:00:18Z nodely-updater.service: Deactivated successfully.
```

Whole `nodely-updater.service` journal since the install: `another algod is running` 0, `Unable to fetch` 0,
`Command failed` 0. The postinst also printed `algorand@* is a disabled or a static unit not running, not starting
it.` (the package's own template-unit check, harmless).

After the swap (02:12): `/usr/bin/algod` SHA-256 **9b45c6d67f995f6815323939776ee3a04e405fd8bc205fb4750422611058c7c6**,
`dpkg-query` `algorand 5.1.1`, `installed-release.json` target 9b45c6d6…, version 5.1.1, manifest
`a5356787…0027`, `binary_only:false`; rounds 70165079 → 70165081 → 70165082; algod PID 28235 unchanged; partkey
still installed (70163400–71200000).

Telemetry (dw2 `algonode.telemetry_4160_upgrader`, uuid `f9089f88-…c1c4`, all `deb`, `testnet-v1.0`):

| ts (UTC) | phase | algod | target | code |
|---|---|---|---|---|
| 2026-12-13 01:00:35.940 | Installed | 5.0.5 | | |
| 2026-12-13 01:05:46.243 | Heartbeat | 5.0.5 | | |
| 2026-12-13 01:05:47.310 | Intent | 5.0.5 | 9b45c6d6 | |
| 2026-12-13 01:55:47.509 | Started | 5.0.5 | 9b45c6d6 | |
| 2026-12-13 02:00:18.642 | Succeeded | 5.1.1 | 9b45c6d6 | |

No `Failed` row.

Verdict: **PASS**. On a stock node with the official repo listing 5.1.1 and no 5.1.1 archive in APT's cache, the
scheduled run in the one booked window prepared without `--no-download` (B116), adopted the package-started daemon
(B115), finished the swap with exit 0 and reported `Succeeded`, with no false `Command failed` line (B114).

### Revoke and pause

- **Pause: not sent.**
- **Revoke:** `updater.sh revoke-delegation /etc/nodely-updater/node.json …delegation-b6366b66….json`, answering
  `yes`. The owner paid 131,700 µA to `NEMC6NIL…F6FEY` with an empty note (round 70165093); revocation committed in
  round 70165095: `Revoked grant VUKRO7M6SGJMJXS4DL3566YYZOWOI3FNFDPY2BQI646ZT4VCYEBGLGS77A.`, `REVOKE_RC=0`.
- Preview after the revocation: `No currently authorized release. Action: leave the node running.`

### Testnet ALGO

- From the treasury: 6.000 ALGO, plus 0.001 fee.
- Returned: 5.4996 ALGO. A went offline (keyreg, round 70165102); the delegate closed with 2.8186 (round 70165104)
  and A with 2.6830 (round 70165106), less 0.001 fee each.
- **Net spent: about 0.50 ALGO** (grant, one booking, revocation, keyreg and close fees).
- Both accounts are closed (0 balance) and offline.

### Cleanup

The guest was stopped and its disk and scratch directory deleted on the test host. The local scratch, including the
account state, the API token copy and the copied delegate words, was deleted. Nothing was committed.
