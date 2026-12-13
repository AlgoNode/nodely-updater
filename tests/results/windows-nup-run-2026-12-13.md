# Windows FUNC field install through nup.run, 2026-12-13 (B053)

Times are Europe/Warsaw. Network: public testnet.

## Setup

- **Host:** the operator's Windows 11 PC, PowerShell 5.1.26100, elevated OpenSSH session.
- **FUNC:** the real FUNC app 5.5.4, used in place. Services `FUNC` and `Algorand Node`; data in
  `C:\ProgramData\func\algorand`; go-algo-win 5.1.1; node synced on testnet.
- **Site:** nup.run testnet. Installer registry app 781436871, gate app 781362887.
- **Signed tag:** `site-testnet-2026-12-13`, commit 5f3aaff. `git tag -v` gives a good signature from
  EdDSA key B13C12D9898E128C1136B022931AB1B112491E63, the release key pinned in the installer.
- **Release:** the dispatcher installs NodeUp v0.5.8. Archive SHA-256 `ad6c1b03…c80f`.
  `install-windows.ps1` SHA-256 `687793107ef7…1fd1`.

### The literal command

- **Source:** the Windows FUNC copy-button command, taken from `curl https://nup.run/`.
- **Size and hash:** 1961 bytes, SHA-256 `81ff20c0385cdc73e079de5b3e1f94d5c66e44957e665f354e62426afebda924`.
- **Cross-check:** byte-identical to `command('ps1', check.ps1)` from `python3 bootstrap/render.py testnet`,
  run in a scratch checkout of the signed tag.

The command starts:

```powershell
& { $ErrorActionPreference='Stop'; $goal=if ($env:NUP_GOAL) { $env:NUP_GOAL } else { 'goal.exe' }; if ($env:NUP_REST -eq '1') { … } else { $s=& $goal node status; … $box=& $goal app box info --app-id 781436871 -n str:install.ps1; … }; … Invoke-WebRequest -UseBasicParsing 'https://nup.run/install.ps1' -OutFile $file; if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $pin) { throw 'Unapproved installer' }; & ([scriptblock]::Create([IO.File]::ReadAllText($file))) @args; } finally { Remove-Item -LiteralPath $file -Force }; }
```

### How it was run

Each run is a `.ps1` file run with `powershell -File` under `ssh -tt`. The file holds:

```powershell
$env:NUP_GOAL='C:\ProgramData\func\bin\goal.exe'
$env:ALGORAND_DATA='C:\ProgramData\func\algorand'
<the literal command> [-Plan | -Uninstall]
```

- **Answers:** typed into the pseudo-terminal: `A`, or `C` / `n` / `1` / `2`.
- **Payments:** the owner signed them with algosdk. The amount and destination came from the installer's
  payment block, which matched the saved `node.json.delegation-*.json`. The note was empty.
- **Prerequisite:** GnuPG 2.5.24 (`winget install GnuPG.GnuPG`) was installed before scenario 3. The
  installer stops without `gpg.exe` and does not install it.

## Results

| # | Scenario | Result |
|---|---|---|
| 1 | Refusal without a participation key (`-Plan`) | PASS. The message is misleading (defect 4). |
| 2 | Fresh owner: fund, participation key, keyreg online | PASS |
| 3 | Telemetry off, custom (C) | Attempt 1 FAIL (defect 1, payment locked in escrow). Attempt 2 PASS, payment timed around defect 1. |
| 3b | `-Uninstall` through the one-liner | FAIL (defect 2). The task was removed with `register.ps1 -Uninstall`. |
| 4 | Telemetry on, automated (A) | PASS, payment timed around defect 1. dw2 has Installed and a scheduled Heartbeat. |
| 5 | Revoke grants, uninstall | Both grants revoked (PASS). There is no uninstall command; NodeUp was removed by hand. |

### 1. Refusal

No participation key existed on the node. The run was `… -Plan`, answer `A`. The numbered plan and the
A/C question were shown, then:

```
🔧  Checking PowerShell, tar and hash tools
🔧  Finding the running validator
🛑  Stopped: the running node is not synced with an active participation key: wait for catchup to finish and rerun
NodeUp installer stopped (exit 1)
```

### 2. Owner and participation key

- **Owner:** `JVPLQT25FJV5FLVQUJBILIGSTZLSK7VPK6BG64ME4ZP6HBOD7AQKAQRYRY`, funded with 6 ALGO from the
  treasury (round 70165355).
- **Participation key:** `goal account addpartkey` with FUNC's `goal.exe`, rounds 70165358–70365358,
  dilution 448, generated in 25 s. Participation ID `QSP3VYQMOKDP4NMGOFVKJ3IWHX4FJ52CUTKXRLTWKGQ6FTLCACVA`.
- **Keyreg online:** confirmed at round 70165372 (`WME5A7LJ…`). The account showed `Online` with the
  matching vote and selection keys.

### 3. Telemetry off, custom

The plan printed the nine numbered steps, then the four prompts:

```
Automated setup [A] or custom [C]? [A]: C
Enable Nodely telemetry? [Y/n]: n
Delegate wallet: [1] Ed25519 (Pera Algo25)  [2] Falcon-1024: 1
Delegated authority for [1] 90 days  [2] 1 year  [3] 2 years: 2
```

The installer then:

- found the validator and its active participation key,
- found gate 781362887,
- verified the release signature (`B13C12D9…1E63`),
- installed the scripts and wrote the profile,
- printed `Nodely telemetry left disabled`.

**Attempt 1 (FAIL)**

- **Before payment:** the delegate words and a recovery QR were printed. Delegate
  `BIPIRKYU…GF7GWY`, escrow `RD7Z6TKO…YRC74A`, 3,281,300 µA, settlement deadline round 70166615.
- **Payment:** the owner paid at round 70165450 (`G4RERLDH…`).
- **Stop:**

  ```
  🛑  Stopped: Cannot process argument because the value of argument "name" is not valid. Change the value of the "name" argument and run the operation again.
  🛑  Stopped: delegation enrollment was refused
  ```

- **Cause:** block 70165450 holds an app call from testnet app 600011887 whose global-state delta
  has the key `""`. That app does this every 7 to 9 rounds (seen: 70165418, …426, …434, …442, …450,
  …826, …835, …842, …850).
- **Proof on the PC:** `ConvertFrom-Json` on the local algod's block 70165449 is OK; on block
  70165450 it fails with exactly this error.
- **Funds:** the payment stayed in the escrow. From the code: a rerun before the deadline resumes the
  request and fails the same way. After the deadline the installer demands a refund first. The refund is in
  Cleanup.

**Attempt 2 (PASS)**

- **Fresh state:** both `Nodely Updater` folders were moved aside, standing in for the missing
  uninstall.
- **Owner top-up:** 2 ALGO.
- **Same answers.** Delegate `7PNRRVKGS7533WF6JU3XGSVRIZG7MWJAPSIUGP3RBEPRTI26J3HJ664BSE`, escrow
  `IXKXUPAG…SWMDJKY`.
- **Payment timing:** the payment was valid only in rounds 70165685–70165687 and confirmed in
  70165686. Neither that block nor the one before has an empty key.
- **Result:** `Verified delegated authority for gate 781362887`, `Delegated authority is live for this
  node`, `Scheduler preflight passed`, `Task Nodely Algorand Updater is registered (SYSTEM, every five
  minutes)`.
- **Summary:** included `Telemetry      off` and `Delegate words C:\ProgramData\Nodely Updater\delegate.mnemonic`.
- **Words and QR** (checked by counts, never printed):
  - The 25 saved words derive the printed delegate address.
  - The phrase is printed twice: in the enroll block and in the installer summary. Each copy
    carries one extra character where the line wraps. This is an artifact of the ssh pseudo-terminal
    capture and was not checked on a physical console.
  - 46 QR rows: the recovery QR and the payment QR.
- **logging.config:** SHA-256 `DD6FC3C9…1F89` before and after, unchanged. Telemetry stays off, and the
  summary says so.
- **Task:** SYSTEM, highest run level, every PT5M, running
  `updater.ps1 apply … -LogFile …\updater.log`.
- **First poll:** 03:40:38, result 0. `updater.log`: `Automatic upgrades: manual`,
  `No currently authorized release`.

### 3b. `-Uninstall`

The literal command with ` -Uninstall` failed twice, once after each telemetry-off attempt:
`NamedParameterNotFound,nodeup-install-….ps1` (defect 2). Nothing changed.

The task was then removed with the documented
`examples\windows\register.ps1 -Uninstall`, which printed `Saved scheduler definition …` and exited 0.
Both folders were moved aside so that scenario 4 would start fresh.

### 4. Telemetry on, automated

- **Answer:** `A`.
- **Telemetry:** `Enabling Nodely telemetry`, then
  `Nodely telemetry configured for the selected node. Effective on its next restart.`
- **Words, QR and payment block:** printed. Delegate
  `PL3HDXH6ULIGEZRF5HEYMURVE35OCD337ZVUMTXOVLFH4LIRPMX7ZYGW7M`, escrow `22QJYPCB…D6D4GE`.
- **Payment:** confirmed in round 70165861, two rounds after the empty-key block 70165858.
- **Result:** grant live, task registered.
- **Summary:** `Telemetry      on`.
- **Words:** derive the printed delegate; the phrase is printed twice; 46 QR rows.
- **logging.config:** `Enable=True`, `URI=https://tel.4160.nodely.io`, `Name=anon`. The GUID is kept
  (`446d1a62-…`).
- **First scheduled poll:** 03:49:52 as SYSTEM, result 0.

dw2, `algonode.telemetry_4160_upgrader`, network `testnet-v1.0`, filtered to this node's GUID. No rows
existed before the run.

| ts (UTC) | phase | tag | git_hash | os | arch | subsystem | install_type | algod | func |
|---|---|---|---|---|---|---|---|---|---|
| 2026-12-13 02:48:12.913 | Installed | v0.5.8 | 1f9bd042bd37… | windows | amd64 | native | func | 5.1.1 | 5.5.4 |
| 2026-12-13 02:50:01.322 | Heartbeat | v0.5.8 | 1f9bd042bd37… | windows | amd64 | native | func | 5.1.1 | 5.5.4 |

The Heartbeat came from the task run at 03:49:52. No manual `apply` was run.

### 5. Revoke and uninstall

Revocation used `updater.ps1 revoke-delegation <node.json> -Request <request>`. It needs a terminal,
so it ran under `ssh -tt`, with `yes` typed at the prompt.

| Grant | Revocation escrow | Payment (131,700 µA) | Confirmed in round | Result |
|---|---|---|---|---|
| Scenario 4 (`22QJYPCB…`) | `G6573FQN…` | timed | 70165949 | `Revoked grant 22QJYPCB…`, exit 0 |
| Scenario 3 (`IXKXUPAG…`), from the kept request | `V3OTNLDV…` | timed | 70165981 | `Revoked grant IXKXUPAG…`, exit 0 |

NodeUp 0.5.8 has no uninstall command. It was removed by hand: `register.ps1 -Uninstall`, then the
scripts and profile folders. 0.5.8 creates no `*.removed-*` folders; see Cleanup.

## ALGO

All payments were signed by the owner unless noted.

| Movement | ALGO |
|---|---|
| Treasury → owner (initial) | 6.000 |
| Treasury → owner (top-up) | 2.000 |
| **Drawn from the treasury** | **8.000** |
| Grant payments: 3 × 3.2813 | 9.844 |
| Delegate 3 closed to owner, by the delegate | +3.207 |
| Delegate 4 closed to treasury, by the delegate | 3.207 |
| Revocation payments: 2 × 0.1317 | 0.263 |

Each delegate close delivered 3.207 ALGO after the fee. See Cleanup for the attempt-1 refund and
the final close of the owner to the treasury.

## Cleanup

**Funds**

- **Attempt-1 escrow refund:** after its settlement deadline,
  `updater.ps1 refund-delegation <node.json> -Request <kept attempt-1 request>` closed
  `RD7Z6TKO…` to the owner (`UPMOZXCC…`, round 70166637, exit 0). Escrow balance 0.
- **Owner:** keyreg offline (round 70166002), then closed to the treasury
  `COOP4HTK…FR6P2E` (`VJ3OSYB3…`, round 70166645). It returned 4.572 ALGO.
- **Delegates:**
  - Delegate 1 was never funded: balance 0.
  - Delegate 3 was closed to the owner before scenario 4.
  - Delegate 4 was closed to the treasury.
  - All four of my accounts end at balance 0.
- **Net:** the indexer shows 8.002 ALGO out of the treasury to my accounts, fees included, and 7.779
  back. The 0.223 ALGO difference went to the registry box deposits of the two grants and two
  revocations, and to fees.
- **Treasury balance:** it also fell for an unrelated reason. In the same rounds the treasury paid
  8.022 ALGO to other recipients (another session), which explains the rest of the drop.

**Participation key**

`QSP3VY…` was deleted with `goal account deletepartkey`. `partkeyinfo` is now empty, as before the
test.

**NodeUp**

- Task `Nodely Algorand Updater` removed.
- Removed: `C:\Program Files\Nodely Updater` and `C:\ProgramData\Nodely Updater`, plus the
  `.attempt1` and `.scenario3` copies moved aside. These held the profiles, saved requests and
  delegate mnemonic files.
- No `*.removed-*` folders and no `nodeup-*` temp files remain.

**GnuPG**

- I installed it; the installer adds no tools of its own.
- Removed with `"C:\Program Files\GnuPG\gnupg-uninstall.exe" /S`. That left
  `share\gnupg\pkgversioninfo.txt` behind, so the empty `C:\Program Files\GnuPG` folder was deleted
  too.
- `gpg.exe` is no longer on PATH.
- `%APPDATA%\gnupg` and `%LOCALAPPDATA%\gnupg` predate this session and were left in place.

**kmd**

Six kmd.exe processes appeared:

- one from my `goal account addpartkey`, which exited by itself;
- five from runs that reached a `goal clerk` call: two installs, two revocations and the refund.

I stopped those five; none remain. My baseline `goal account list` created
`C:\ProgramData\func\algorand\kmd-v0.5`, which held no wallet. I removed it, so the data folder
holds its original 11 entries.

**FUNC node**

- `logging.config` was restored byte for byte from the copy taken before the test. SHA-256
  `DD6FC3C9…1F89`; telemetry off.
- `Algorand Node` and `FUNC` are running. The node was never restarted.
- `goal node status`: testnet-v1.0, `Sync Time: 0.0s`, `Time since last block: 0.8s`.
- The FUNC data and binaries were not moved or changed.

## Defects

1. **Windows enrollment and revocation break on public testnet (blocker).**
   - **Where:** `Wait-Enrollment` reads every block from the cursor through `Get-AlgodJson`
     (`ConvertFrom-Json`, [windows.ps1:404](../../lib/windows.ps1)).
   - **Trigger:** Windows PowerShell 5.1 cannot parse a JSON object with an empty-string key.
     Testnet app 600011887 writes such a key roughly every 8 rounds.
   - **Impact:** if the owner's payment lands in such a block, or the poll lags across one, enrollment
     stops after the money has moved. The payment then sits in the escrow until the settlement deadline,
     about 1,200 rounds, and only `refund-delegation` recovers it (observed). A Pera user cannot time a payment, so
     about 1 in 8 enrollments fails.
   - **From reading the code, not observed:** a rerun before the deadline fails the same way, and
     revocations use the same `Wait-Enrollment` scan, so they are exposed too.
   - **Status:** main still uses the same parser.
2. **`-Uninstall` is refused.**
   - **Where:** the dispatcher (`install.ps1`) allow-lists `-Uninstall` and forwards it. The served
     `install-windows.ps1` (v0.5.8) has no such parameter, so PowerShell rejects it with
     `NamedParameterNotFound`.
   - **Status:** `-Uninstall` first appears in `install-windows.ps1` at v0.5.9. The served file is a
     site-patched v0.5.8 copy (SHA-256 `687793…`; tag v0.5.8 is `aff6c72e…`). So the site serves an
     installer older than its dispatcher.
   - **Effect:** 0.5.8 has no uninstall at all; `register.ps1 -Uninstall` removes only the task.
3. **A stray kmd.exe is left behind.** Every installer and revocation run left a `kmd.exe` started by
   `goal`. This happened in every run that reached a `goal clerk` call: two installs, two
   revocations and the refund. It is attached to the console and kept the ssh session open after the
   installer had finished. It was stopped by hand each time.
4. **Misleading refusal text.** On a synced node with no participation key, the stop says
   "wait for catchup to finish and rerun".
5. **`-Token` is documented but rejected (from reading the code, not run).** The page's options table
   lists `-Token HEX` as "Ignored; kept for older one-liners", but the dispatcher's allow-list rejects
   it (`unsupported option Token`).
6. **Progress noise and slower downloads.** The page command leaves `$ProgressPreference` at its
   default. Windows PowerShell 5.1 prints about 20 `Writing web request` progress lines and slows the
   downloads.
7. **Telemetry takes effect only after a restart.** It is written to `logging.config` but takes effect
   at algod's next restart, and the installer does not restart the node. The upgrader events to dw2
   work without the restart.

## Deviations from the brief

- **Where the installer output went:** a 0600 local scratch file, read only through allow-list filters
  and by counts; it was not kept on the PC. Key generation refuses unless stdout is an interactive
  console (`Key generation requires a private interactive terminal`), so a file redirect on the PC
  would have stopped enrollment.
- **Uninstall:** moving the folders aside between scenarios stood in for the missing uninstall.
- **Payment timing:** grant and revocation payments were timed to avoid defect 1. This is not what a
  Pera user can do.
- **Signing:** payments were signed with algosdk, not Pera.

## Gaps against the operator's words

- **Not one line on FUNC:** the page command needs `NUP_GOAL` and `ALGORAND_DATA` set, and GnuPG
  installed first. The bare command without these was not run.
- **Untested options:** `-Yes` was not exercised. `-Plan` still asks the A/C question.
- **Telemetry:** "enable telemetry" writes `logging.config` but takes effect only at the next node
  restart. Only the upgrader events to dw2 were verified.
- **QR:** counted, not decoded or scanned with Pera.
- **Refusals:** only the no-key case was tested. The not-running and not-synced refusals were not.
- **Payments:** scenarios 3 and 4 passed only with timed payments signed by algosdk, not Pera.
- **Uninstall:** the served version has none (defect 2).
