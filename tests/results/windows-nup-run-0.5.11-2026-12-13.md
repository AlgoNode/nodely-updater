# Windows FUNC field install through nup.run, NodeUp v0.5.11, 2026-12-13 (B053 rerun)

Times are Europe/Warsaw. Network: public testnet. Gate 781362887 (format 3), installer registry 781436871.
Previous run on this PC (v0.5.8): `tests/results/windows-nup-run-2026-12-13.md` (branch `results-b053-windows`).

Operator decision (verbatim): "Yes, rerun then spec check (Recommended)" — one-liner with -Yes, enrollment
without timed payments, then -Uninstall.

## Baseline (before anything changed, ~17:30)

- Windows 11, PowerShell 5.1.26100.10248, elevated OpenSSH.
- `Algorand Node` and `FUNC` running; algod PID 1700 (started 02:11); `goal node status`: testnet-v1.0,
  `Sync Time: 0.0s`, `Time since last block: 0.1s`, round 70184025.
- `goal account partkeyinfo`: empty. No kmd.exe. No `Nodely*` task. No `C:\Program Files\Nodely Updater`,
  `C:\ProgramData\Nodely Updater`, `C:\Program Files\GnuPG`; no `gpg.exe` on PATH; no `nodeup*` temp files.
- `C:\ProgramData\func\algorand`: 12 entries (11 from the earlier run plus `node.archive.log` from log
  rotation). `logging.config` SHA-256 `DD6FC3C9EB94C48CE95D002A89C6EB94A2B2E58D0A30417A282E6E14BCFD1F89`.

## Step 1. The literal command — PASS

- Page `https://nup.run/` Windows FUNC tab, copy-button text: 1961 bytes, SHA-256
  `81ff20c0385cdc73e079de5b3e1f94d5c66e44957e665f354e62426afebda924` (unchanged from the v0.5.8 run; the pin
  lives in the registry, not in the command).
- Signed tag `site-testnet-2026-12-13b` of AlgoNode/nup-run-site, commit 3d350b38: `git tag -v` gives a good
  signature from EdDSA key B13C12D9898E128C1136B022931AB1B112491E63. `networks/testnet.env`: `UPDATER_VERSION=0.5.11`,
  `INSTALLER_APP_ID=781436871`. `render.command('ps1', check.ps1)` from `bootstrap/render.py testnet` in a
  worktree of the tag is byte-identical to the page command.
- Registry box `install.ps1` on app 781436871 = `b87220234ea7b1671f2100b091009a9383ad29f4d6241105b02233e9e4d5b905`
  = SHA-256 of the served `https://nup.run/install.ps1`. The command reads the box with FUNC's `goal` and
  refuses on mismatch (`Unapproved installer`).
- The dispatcher pins `install-windows.ps1` `f2ce48f58312639b0de80b1c8436c91b118f69fdc387c1c251c3e7fef02fd4ef`
  = served file = `git show v0.5.11:install-windows.ps1`, and the archive
  `83688b25…88cc` (v0.5.11). Its allow-list now includes `Uninstall` and `Yes`.

## How it was run

- Run file on the PC (`powershell -NoProfile -ExecutionPolicy Bypass -File`, under `ssh -tt`): two lines
  `$env:NUP_GOAL='C:\ProgramData\func\bin\goal.exe'`, `$env:ALGORAND_DATA='C:\ProgramData\func\algorand'`, then the
  literal page command followed by ` -Yes` (or ` -Uninstall`).
- The installer output went to a 0600 local scratch file and was read only through a filter: QR block rows were dropped,
  and any line of lowercase words was redacted. Words were checked by derivation, never shown.
- The owner's payments were signed with algosdk as soon as the payment block appeared, with a normal validity window
  and no block inspection or timing.
- **ALGO cap:** the brief said at most 2 ALGO. The grant alone is 3,281,300 µA, so the coordinator raised the cap
  to 4 ALGO mid-run. 3.6 was drawn.
- Prerequisite as before: GnuPG 2.5.24 via `winget install GnuPG.GnuPG` (the page says "Install GnuPG"; the installer
  stops without `gpg.exe`).

## Results

| Step | What | Result |
|---|---|---|
| 1 | Literal command, registry-verified bootstrap | PASS |
| 2 | Fresh owner, participation key, keyreg online | PASS |
| 3 | `-Yes`, telemetry on, enrollment without timing (B120) | PASS (enrollment in one go) |
| 3a | Scheduled task, one poll with no errors | PASS for the task and poll 3 (clean). Poll 1 exited 0 with caught errors. Poll 2 FAIL, exit 1 (new defect 1) |
| 3b | dw2 Installed + Heartbeat | PASS (plus an unwanted `Failed`/`layout` row from defect 1) |
| 4a | Revoke the grant (B120 on revoke) | PASS, in one go |
| 4b | `-Uninstall` through the one-liner (B121) | PASS. The page does not document the form (defect 3); REFERENCE.md documents `.\check.ps1 -Uninstall` |
| 4c | No kmd.exe left (B119) | PASS for the updater. The bootstrap's own `goal` call leaves a kmd for its 180 s timeout (new defect 2) |
| 4d | Log free of B117 noise | PASS for the B117 strings on idle polls. The swap-wait half of B117 was not exercised (no upgrade ran). Polls 1 and 2 have other caught-error noise (defect 1) |
| 5 | Restore | PASS |

### 2. Owner and participation key

- Owner `ZMKW5J454PPFQAUA6JIDBRVRMPJBFA3T6BS5PV5VTGEERB2UPDIZW7NRF4`, funded 3.6 ALGO from the treasury
  (`PSZXSC7F…`, round 70184110).
- `goal account addpartkey` with FUNC's goal, rounds 70184113–70384113, dilution 448, 20.7 s. ID `3WM6TGJM…EWQ`.
- Keyreg online `PUF7D4LS…`, round 70184124; account `Online`.

### 3. `-Yes`, telemetry on (17:33:47 to 17:35:22)

- No A/C question. The plan was printed, then the steps ran straight through.
- The installer:
  - found validator PID 1700 at `C:\ProgramData\func\algorand`;
  - found gate 781362887;
  - verified the signature `B13C12D9…1E63` and `NodeUp 0.5.11 downloaded and verified`;
  - wrote the profile, with `1 local participation key(s), 1 matching registered account(s)`;
  - enabled telemetry: `Nodely enabled (anonymous name, instance configuration). Effective at the selected node's next restart.`
- Delegate `JEH44QDXHQYF2B2QHR65Z3ODSYQB3DHUI6MH6R7MLCDFY4JFQASUF46IZY`, expiry 101720146. Payment block: destination
  `AH5FC4LVMLC2YPQSDGXBB6LGPV4FPNV573RAIVGLB74JEWULHZPJOUT6OU`, 3,281,300 µA, last settlement round 70185357. These
  match the saved `node.json.delegation-7a0c0048….json` (owner, delegate, escrow, amount; start 70184157, version 2).
- **Payment:** sent by the owner about 6 s after the block appeared (17:34:41). `ACVZWKHH…` confirmed in round 70184165.
- **Enrollment (B120 check):** the 3 grant transactions committed in round 70184167, then `Verified delegated
  authority for gate 781362887 at round 70184167`. No error, no retry, no refund.
  - `Wait-Enrollment` starts its block cursor at the request's `start` (70184157), so the scan window
    70184157–70184167 contains round **70184163**, an app 600011887 empty-global-key block, the
    trigger that broke 0.5.8 (more empty-key rounds: 70184155 and 70184170). So the fixed parser was exercised on live
    data, not just missed it.
- Then `Scheduler preflight passed (FUNC / Windows)`, task `Ready`, and `Task Nodely Algorand Updater is registered
  (SYSTEM, every five minutes)`.
- Summary: `Telemetry      on`, `Delegate       JEH44…`, `Delegate words C:\ProgramData\Nodely Updater\delegate.mnemonic`.
- **Words and QR** (checked by counts, never printed):
  - `delegate.mnemonic` holds 25 words, which derive the printed delegate.
  - The capture has 46 QR rows (recovery + payment).
  - The phrase is printed twice (enroll block and summary). Each copy differs from the file by one extra character at
    the pty line wrap. This is the same ssh pseudo-terminal artifact as in the 0.5.8 run, not checked on a physical console.
- `logging.config` was rewritten: `Enable=true`, `Name=anon`, `URI=https://tel.4160.nodely.io`, GUID kept
  `446d1a62-…`. The node was not restarted.
- **Session end:** the installer finished at about 17:35:22. The ssh session stayed open until 17:37:56, when a
  `kmd.exe` (started 17:33:50, `kmd -d …\kmd-v0.5 -t 180`) exited on its own (defect 2).

### 3a. Task and polls

- Task `Nodely Algorand Updater`: SYSTEM, RunLevel Highest, PT5M, action `powershell.exe -ExecutionPolicy RemoteSigned
  -NoProfile -NonInteractive -File "C:\Program Files\Nodely Updater\updater.ps1" apply "…\node.json" -LogFile "…\updater.log"`.
- **Poll 1, 17:36:14:** result 0, `Automatic upgrades: manual`, `No currently authorized release`. The transcript also
  has 3 caught `TerminatingError(): "Previous daemon is still running in the selected binary directory"`.
- **Poll 2, 17:41:15:** **result 1**. Four `TerminatingError(): "Cannot verify a running algod process"`, then
  `Stopped: Cannot verify a running algod process`.
- **Poll 3, 17:46:15:** result 0, a clean transcript (only the three status lines).
- **None of the B117 strings** in the log: no `Get-ItemProperty` / WOW6432Node error, no `Cannot find a process`, no
  `Stalled or catching up`.
- **Likely cause of polls 1–2** (inferred, not caught in the act). A 230 s watch (150 ms sampling) saw `FUNC.exe`
  (`C:\Program Files (x86)\FUNC\FUNC.exe`, PID 4232) start `"C:\ProgramData\func\bin\algod" -v` twice, at 17:45:23
  and 17:46:23, both at second :23. The cadence is probably about 60 s, but only two were seen, and a short process
  can slip between samples. The polls ran about :17–:23.
  - "Previous daemon is still running in the selected binary directory" fits a second algod.exe in the bin directory.
  - "Cannot verify a running algod process" fits one exiting with no ExecutablePath.
  - Poll 3, at the same alignment, was clean, so not every poll is hit. See defect 1.

### 3b. dw2 (`algonode.telemetry_4160_upgrader`, uuid `446d1a62-4abf-409e-b005-dcb76296aa00`)

| ts (UTC) | Warsaw | phase | tag | git_hash | code | os/arch | subsystem | install_type | algod | func |
|---|---|---|---|---|---|---|---|---|---|---|
| 16:35:18.04 | 17:35:18 | Installed | v0.5.11 | 086319b8726e | | windows/amd64 | native | func | 5.1.1 | 5.5.4 |
| 16:36:21.30 | 17:36:21 | Heartbeat | v0.5.11 | 086319b8726e | | windows/amd64 | native | func | *(empty)* | 5.5.4 |
| 16:41:23.54 | 17:41:23 | Failed | v0.5.11 | 086319b8726e | layout | windows/amd64 | native | func | 5.1.1 | 5.5.4 |

The Heartbeat came from the task's own poll (no manual `apply`). The `Failed`/`layout` row is defect 1.

### 4a. Revoke

- `updater.ps1 revoke-delegation node.json -Request node.json.delegation-7a0c….json` under `ssh -tt`, with `yes` typed.
- Prompt: `Revoke grant AH5FC4LV… from ZMKW5J45… to JEH44QDX… for 131700 microAlgos`.
- Revocation escrow `BUTRXE6LUU7OD47XY3RWQTW2V5V63EFO4D3JS2AVO6RZRZYQJHM4HEH6DY`, 131,700 µA. The owner paid
  immediately (`3Z3PQXYU…`, round 70184479).
- 3 transactions committed in round **70184482**, itself an empty-key round (other empty-key rounds nearby: 70184466,
  70184474). Then `Revoked grant AH5FC4LV…`, exit 0.
- The ssh session closed at once (17:49:09). No kmd.exe was left: the B119 fix holds for revoke.

### 4b. `-Uninstall` (literal command + ` -Uninstall`, 17:49:20)

- Output:
  - `Remove the managed task and archive scripts, profile and state in place.`
  - `Grant and node telemetry stay active. Revoke first to end delegated authority. Keep the saved words and requests private.`
  - Signature verified, `NodeUp 0.5.11 downloaded and verified`.
  - `Saved C:\ProgramData\Nodely Updater.removed-ab84a04b…`
  - `Saved C:\Program Files\Nodely Updater.removed-ab84a04b…`
  - `Saved scheduler definition …removed-ab84a04b…\scheduler-backups\Nodely Algorand Updater-8616067e….xml`
  - exit 0.
- After the run:
  - the task is gone;
  - `Program Files\Nodely Updater` and `ProgramData\Nodely Updater` are gone;
  - `.removed-…` (ProgramData) holds `scheduler-backups`, `state`, `delegate.mnemonic`, `node.json`, the grant
    request, `revoke-01fa5171….json` and `updater.log`;
  - `.removed-…` (Program Files) holds `contract`, `examples`, `lib`, `release-sources.json` and `updater.ps1`;
  - no `nodeup*` temp files remain.
- It needs `gpg.exe`: it downloads and verifies the release before removing anything.
- The session again stayed open until 17:52:26. A `kmd.exe` had started at 17:49:22, 2 s after the command, which is
  before the installer reached any goal call, so the bootstrap's `goal` started it (defect 2).

### 5. Restore

- **Funds**
  - Delegate `JEH44…` closed to the treasury: `H4547ROV…`, round 70184571, 3,207,000 µA delivered.
  - Owner: keyreg offline `FIUMXKNE…` (round 70184573), then closed to the treasury `PDWF3AZ2…` (round 70184575),
    282,000 µA delivered.
  - Grant escrow and revocation escrow balances are 0. Every account of this run ends at 0.
- **Participation key** `3WM6TGJM…` deleted; `partkeyinfo` is empty.
- **NodeUp:** both `.removed-ab84a04b…` archives deleted (they held the delegate words and requests). No task, no
  folders.
- **kmd:** `C:\ProgramData\func\algorand\kmd-v0.5` (created by this run's goal calls, holding `sqlite_wallets`,
  logs, lock, token) removed. No kmd.exe running.
- **logging.config** restored from the pre-run copy: SHA-256 `DD6FC3C9…1F89`, telemetry off as before.
- **GnuPG:** `gnupg-uninstall.exe /S` run. It left `share\gnupg\pkgversioninfo.txt` again, so the empty
  `C:\Program Files\GnuPG` was deleted. `winget list` no longer shows it and no GnuPG is on the machine PATH.
  `%APPDATA%\gnupg` was not touched.
- **PC temp:** all run files deleted from `%TEMP%`.
- **Node:** `Algorand Node` and `FUNC` running, algod PID 1700 (never restarted). `goal node status`: testnet-v1.0,
  round 70184593, `Sync Time: 0.0s`, `Time since last block: 1.0s`. The data directory is back to the 12 baseline entries.

## ALGO (treasury COOP4HTK…FR6P2E)

| Movement | µA |
|---|---|
| Treasury → owner | 3,600,000 |
| Owner → grant escrow | 3,281,300 |
| Owner → revocation escrow | 131,700 |
| Revocation escrow → owner (settlement close, round 70184482) | +100,000 |
| Owner fees (keyreg online, grant payment, revocation payment, keyreg offline, close) | 5,000 |
| Treasury fee for the funding payment | 1,000 |
| Delegate → treasury (close) | 3,207,000 |
| Owner → treasury (close) | 282,000 |
| **Drawn / returned / net** | **3,600,000 / 3,489,000 / 111,000** (112,000 with the treasury's own fee) |

Owner check: 3,600,000 − 3,281,300 − 131,700 + 100,000 − 5,000 = 282,000, the amount closed. The net went to
the registry (grant box deposit; the revocation box and markers) and to fees.

## Defects (none filed)

1. **Idle SYSTEM polls fail when FUNC checks its version (new, P2).**
   - **Trigger:** `FUNC.exe` starts `C:\ProgramData\func\bin\algod -v` every 60 s.
   - **Where:** `Test-Layout` → `Assert-StoppedBinaryDirectory $daemonId` (lib/windows.ps1:92–99, called at :595)
     treats every algod.exe except the daemon as a conflict.
   - **Effect when the poll overlaps the version check:**
     - `Previous daemon is still running in the selected binary directory`: caught and retried, so poll 1 still
       succeeded;
     - `Cannot verify a running algod process` (the exiting process has no ExecutablePath): poll 2 exited 1 and sent a
       dw2 `Failed`, code `layout`.
   - **Scope:** the check is unchanged since v0.5.8 (same code at v0.5.8, v0.5.10, v0.5.11). Earlier runs probably
     had task start seconds that did not line up with FUNC's tick. Here 2 of 3 polls were hit (one fatal); the
     exposure rate was not measured.
   - **Risk:** spurious Failed telemetry. A poll at a booked start window could fail and skip the upgrade.
   - **Fix idea:** ignore algod.exe processes whose command line is `-v` (no `-d`), or that have exited, or retry
     after a short wait.
2. **The bootstrap's `goal` call leaves kmd.exe for 180 s (new, P3).**
   - **What:** the page command runs FUNC's `goal node status` and `goal app box info`. A `kmd -d …\algorand\kmd-v0.5
     -t 180` started 2–3 s into both runs (17:33:50, 17:49:22), before the installer reached any goal call.
   - **Which call:** by elimination, `app box info`. A later `goal node status` alone during restore left no kmd.
   - **Effect:** the kmd stays attached to the console until its timeout. That held both ssh sessions open about
     2.5–3 min after the installer ended (17:35:22 → 17:37:56; uninstall → 17:52:26).
   - **Not this defect:** the `kmd-v0.5` folder in the FUNC data directory was first created by my own
     `goal account addpartkey` at 17:32.
   - **B119 itself is fixed:** the updater's own revoke left none, and this kmd did exit at its timeout.
3. **The page does not document `-Uninstall` (P3).** 0.5.11 and the dispatcher accept it, but the Options table
   lists only `-Plan`, `-Yes`, `-Telemetry`, `-Delegate`, `-Expiry` and `-Token`. The word "uninstall" is nowhere on
   the page.
4. **`-Token` is still listed as "Ignored; kept for older one-liners"** while the dispatcher allow-list rejects it
   (`unsupported option Token`). Carried over from the 0.5.8 run's defect 5; from the code, not run.
5. **One `Writing web request` progress line remains (P3, part of B122).** It comes from the page command's own
   `Invoke-WebRequest`, which does not set `$ProgressPreference`. The installer itself is now silent.
6. **The dw2 Heartbeat has an empty `algod_version`** while Installed and Failed carry 5.1.1 (P3). Poll 3 sent no
   new Heartbeat, so it is unknown whether this is tied to poll 1's caught errors. No rows after the uninstall
   (re-queried at the end).
7. **Still open from B122:** telemetry is effective only at the node's next restart; the installer says so and does
   not restart.

## Gaps against the operator's words (for the spec check)

- **Not bare one line on FUNC:** the command still needs `NUP_GOAL` and `ALGORAND_DATA` set and GnuPG installed first.
- **Payments:** signed by algosdk, not Pera, but untimed (sent on sight), so this is what an owner would do.
- **Words and QR:** checked by derivation and counts; the QR was not scanned with Pera.
- **Telemetry:** "enable telemetry" changes algod only at restart. The upgrader events reach dw2 now.
- **Defect 1:** "no errors" holds for poll 3 only. Polls 1 and 2 hit defect 1.
- **`-Uninstall` form:** the page documents appending `-Plan` but not `-Uninstall`. REFERENCE.md (v0.5.11, "Uninstall
  NodeUp") documents `.\check.ps1 -Uninstall` from the local bootstrap. The run used the page command + ` -Uninstall`,
  the same append form as `-Plan`.
