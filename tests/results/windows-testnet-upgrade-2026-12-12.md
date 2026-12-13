# Windows testnet upgrade 5.0.5 to 5.1.1 (B056) - 2026-12-12

Host: the operator's Windows 11 test PC (Windows 11 Home, Windows PowerShell 5.1, elevated OpenSSH, 4 logical CPUs, 16 GB RAM).
NodeUp v0.5.10 (signed release, archive SHA-256 `ade232ce3b4644b42c539fe993321918fa923043579ba22d5269656c95288b60`).
Gate: testnet 781362887 (format 2). Manifest `dbd28cf52756a03c81f0f8c6efd9d07cce2c48e094d5da293a448d4523699c89` (windows-amd64-func).
Target daemon: GalaxyPay go-algo-win `v5.1.1-stable` `node.tar.gz` (`ceb4571a…1e3b`), `algod.exe` `fcfc845918d303e650d30d978e0ddd24248eba684af1681e53062f7f2d8ee69b`.
Times are UTC (Warsaw = UTC+1).

## Starting state

The brief described a private test ledger from an earlier run. The PC actually had the real FUNC app 5.5.4
(`C:\Program Files (x86)\FUNC`, services `FUNC` and `Algorand Node` → `NodeServiceV2.exe`), with a synced public
**testnet** node under `%ProgramData%\func\algorand` (round 70158030, 8.5 GB tracker DB, no participation keys) and
go-algo-win 5.1.1 (`algod.exe` = `fcfc8459…e69b`, `5.1.1.dev`) in `%ProgramData%\func\bin`. No Voi service, no
`node-update.json`, `algorand.json` or `voi*` under `func`. No NodeUp, no gpg.

Preserved: the service was stopped at 20:58:07, `func\algorand` moved to `C:\b056\orig-private` and `func\bin` moved to
`C:\b056\orig-bin` (same volume, ACLs kept).

## Node

- Archive: GalaxyPay go-algo-win `v5.0.5-stable` `node.tar.gz`, SHA-256
  `530b3b066b9284d92ed2e6fe67e8e9ac1e83966881bf349d7c918bbec78f0d44` = the GitHub asset digest (that release has no
  `.sha256` asset and no signature). Unpacked unmodified into `func\bin`; `algod -v` = `5.0.5.dev [HEAD] (commit #31186e99+)`,
  `algod.exe` `5a6632a798e343865102674c9413d912843997ba6b57d4ac1264390221fe1a9d`.
- Data: fresh `func\algorand` with the FUNC `config.json` (`<network>.algorand.network`, `0.0.0.0:8081`) and the testnet
  `genesis.json` (SHA-256 `4f2088fd…6229`, identical to go-algorand `installer/genesis/testnet/genesis.json`), ACE
  `NT SERVICE\Algorand Node:(OI)(CI)(M)` as on the original. Started only through `Start-Service 'Algorand Node'`
  (algod parent = `NodeServiceV2.exe`, path `C:\ProgramData\func\bin\algod.exe`).
- Fast catchup from the official catchpoint service: `70150000#QC4J5TDTPIJNWP4D3QROD2N3VUS7Y437GHTS3F3DWBXAAGTWHX3Q`,
  started 20:58:35.
- Catchup: accounts finished about 21:18; at 21:23 the relay download failed (`unable to download ledger : unexpected EOF`) and algod restarted the ledger download from zero in the same process. Accounts were done again at about 21:42; the KV stage ran at 140-220k KVs/min, limited by the serving relay (0.22 MB/s received, algod 0.5 cores, SATA SSD 42% busy). Microsoft Defender real-time scanning is on with no exclusions. A temporary exclusion for the test data folder was proposed and refused by this session's permission check, so none was added and Defender was not changed.
- GnuPG 2.5.19 installed with winget for the installer's signature step (the 0.5.10 installer stops without gpg.exe).

## Timeline

| Step | Time (UTC) | Round | Result |
|---|---|---|---|
| Service stopped, original data and bin moved aside | 20:58:07 | - | done |
| algod 5.0.5 started by the FUNC service, fast catchup started | 20:58:35 | 70150000 (catchpoint) | in progress |
| Owner funded 6 ALGO from the treasury | 20:59 | 70158152 | PASS |
| Participation key generated on the node (rounds 70158000-70258000, dilution 317) | 20:59:35 | - | PASS |
| Key registered online (keyreg from owner, fee 0.001) | 20:59:45 | 70158164 | PASS, account Online |
| Node synced to the tip (catchup ~3 h 20 min incl. one relay EOF restart) | ~00:20 (12-13) | 70162620 | done |
| Installer run 1: `ssh -tt` with stdin `/dev/null` | 00:21:45 | - | exited within 1 s, rc 0, no output, nothing installed (session closed by the closed stdin; not an installer defect) |
| Installer run 2: `ssh -tt` with an open stdin, `install-windows.ps1 … -Telemetry on -Yes` (release copy) | 00:22:08 | 70162660 | signature verified (gpg), key matched, delegate B `NRZY2WAT…ZZ22U` created, grant request 3,281,300 µA, escrow `XRWPFBX6…3FKU` |
| Grant payment owner to escrow, empty note | 00:23:21 | 70162670 | PASS, tx `634NFPWV…MESQ`; settlement txs committed round 70162673 |
| `Verified delegated authority`, task registered (SYSTEM, every five minutes), `NodeUp 0.5.10 is installed.`, telemetry on | 00:26:23 | 70162680 | PASS |
| `releases`: 5.1.1 `fcfc8459…e69b` approved for windows-amd64-func, installed 5.0.5 | 00:26 | 70162745 | PASS |
| First scheduled poll (SYSTEM): `No currently authorized release`, last-poll `succeeded` / `authorization`, task result 0 | 00:27:26 | - | PASS |
| `booking-request` (earliest window, expiry 70165816): deposit 131,400 µA to the gate address + app call fee 257,000 µA, both from B | 00:30:09 | fv 70162820 | PASS, group matches the guide |
| Booking signed as B (installer-saved words, py-algorand-sdk) and submitted | 00:30:25 | 70162827 | PASS, tx `RDTXSCUTQC3JRGF3QEAOG2FYD353CZMKRCDDRMPNX6TXT32S3JWQ` |
| `preview`: Booking waiting, target `fcfc8459…e69b` | 00:30 | 70162832 | PASS |
| Booked window read from the gate permit box | - | - | 01:00:00-01:05:00 UTC, weight 1010000 (small validator) |
| Polls 00:32:27-00:52:27: `Release cached; outside booking window`, last-poll `succeeded` / `preparation` / target `fcfc8459…` | 00:32-00:52 | - | PASS |
| Task run 00:57:22 stages, dw2 `Started` 00:57:34; `Starting scheduled upgrade at decision round 70163484 (ledger timestamp 1797123602 = 01:00:02)` | 01:00:02 | 70163484 | PASS, inside the window |
| Service stopped; the nine FUNC executables replaced 01:00:11-01:01:40 (about 10 s per file); algod restarted 01:01:47 by the FUNC service wrapper | 01:00-01:01:47 | - | PASS, about 1 min 45 s without algod |
| `Verified the installed daemon and advancing ledger (5.1.1)`, dw2 `Succeeded` | 01:01:57 | - | PASS, task result 0, no `transaction.json` |
| Installed `algod.exe` sha256 `fcfc845918d303e650d30d978e0ddd24248eba684af1681e53062f7f2d8ee69b` = approved digest; `algod -v` 5.1.1.dev [rel/stable] #0cb826e3 | 01:03 | 70163575 | PASS |
| Next poll: `Approved daemon already installed`, last-poll `succeeded` / `authorization` | 01:02:27 | - | PASS |
| Rounds keep advancing (70163575 → 70163649, 1.3 s since last block), service Running; the poll after that: `No currently authorized release` (booking spent) | 01:07:33 | 70163649 | PASS |
| Pause | - | - | NOT RUN: gate-wide on the shared testnet gate |
| `revoke-delegation` (typed `yes`), revocation request saved, 131,700 µA paid from the owner with an empty note (tx `JTAXB4GQ…QJXA`), `Revoked grant XRWPFBX6…3FKU`, rc 0 | 01:08-01:09 | 70163669 | PASS |
| Owner keyreg offline; delegate (2.8186) and owner (2.683) closed to the treasury | 01:09 | 70163675-70163679 | done |
| `install-windows.ps1 -Uninstall -Version 0.5.10 -ArchiveSha256 …`: release verified, task removed, scripts and profile archived as `*.removed-<id>`, rc 0 | 01:09 | - | PASS; archived folders (holding the words file) then deleted |

## Telemetry (dw2 `algonode.telemetry_4160_upgrader`, network `testnet-v1.0`, this node's GUID `90e0da4a-…`)

| ts (UTC) | phase | os / arch / subsystem / type | algod | FUNC | tag | target |
|---|---|---|---|---|---|---|
| 00:24:00.560 | Installed | windows / amd64 / native / func | 5.0.5 | 5.5.4 | v0.5.10 | - |
| 00:27:31.579 | Heartbeat | same | 5.0.5 | 5.5.4 | v0.5.10 | - |
| 00:32:34.627 | Intent | same | 5.0.5 | 5.5.4 | v0.5.10 | `fcfc845918d3…` |
| 00:57:34.140 | Started | same | 5.0.5 | 5.5.4 | v0.5.10 | `fcfc845918d3…` |
| 01:01:57.890 | Succeeded | same | 5.1.1 | 5.5.4 | v0.5.10 | `fcfc845918d3…` |

PASS. No failure codes.

## Final state

- NodeUp removed: no task, no `Nodely Updater` folders in Program Files or ProgramData, no `nodeup-*` temp folders.
- `Algorand Node` stopped at 01:10:07; test data and the test `bin` deleted; the original `func\bin` (5.1.1, `algod.exe` `fcfc8459…`) and
  `func\algorand` (synced testnet node, original `logging.config` with telemetry off and its own GUID, no participation keys) moved
  back; ACL `NT SERVICE\Algorand Node:(OI)(CI)(M)` intact. Service and FUNC Running; the node caught up within 2 minutes (round
  70163818 at 01:14, 0.1 s since last block).
- GnuPG removed (see Findings 3). Defender unchanged: no exclusion was added, `ExclusionPath` empty.
- `C:\b056` deleted. The local scratch folder is deleted.
- Testnet ALGO: 6.000 from the treasury, 5.4996 returned (closes of 2.8176 from the delegate and 2.682 from the owner). Spent 0.5004:
  registry lock 0.0573, settlement and revocation fees, the booking deposit 0.1314 (gate) and fee 0.257, the revocation's net 0.0317, keyreg and close fees.

## Findings

1. No NodeUp defect in the tested path. The booked FUNC upgrade 5.0.5 → 5.1.1 ran from the SYSTEM task inside its window and verified.
2. Log noise (no effect): every SYSTEM poll logs `TerminatingError(Get-ItemProperty) … Uninstall\{5A7F3586-4D20-473C-8D0D-851B2B6E20DE}_is1 … does not exist`
   (FUNC is a 32-bit install, its uninstall key lives under `WOW6432Node`; the FUNC version still reached telemetry as 5.5.4), and the swap logs
   `TerminatingError(Get-Process) … process identifier 6992` and `Stalled or catching up` from guarded waits. These are caught errors that
   the transcript records anyway, the Windows counterpart of B114.
3. Host tooling: `winget uninstall --id GnuPG.GnuPG` reported `Successfully uninstalled` twice but left GnuPG installed (directory, PATH entry,
   uninstall key). `gnupg-uninstall.exe /S` removed it. The 2026-12-10 note's removal step should name the direct uninstaller.
4. `-Uninstall` prints `Saved scheduler definition C:\ProgramData\Nodely Updater\scheduler-backups\…xml` after it has already moved that folder;
   the file is in `C:\ProgramData\Nodely Updater.removed-<id>\scheduler-backups\`. Cosmetic: the printed path no longer exists.
5. `revoke-delegation` left a `kmd.exe` (`-d …\kmd-v0.5 -t 180`, started 01:08:09 by a goal call during the revocation) still running at 01:10,
   past its 180 s idle timeout; it held `kmd-err.log` open and blocked deleting the data folder until it was stopped. Not checked whether
   kmd's timeout counts from the last request or whether NodeUp's goal calls kept it busy.
6. Operator-side: the installer prints the delegate's 25 recovery words to the terminal; a wrapped fragment of that line got past this run's
   output filter into the session transcript. The delegate was a single-use testnet key, revoked and closed to the treasury.
7. Catchup took about 3 h 20 min (vs 48 min on the Mac): one relay download failed mid-way and the KV stage was limited by the relay (0.22 MB/s).
