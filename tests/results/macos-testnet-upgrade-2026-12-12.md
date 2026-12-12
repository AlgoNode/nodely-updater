# macOS testnet upgrade 5.0.5 to 5.1.1 (B056) - 2026-12-12

Host: rented Apple silicon Mac (M2, macOS 26.7.3), cleaned before the run. NodeUp v0.5.10 (signed release, main `d493300`).
Gate: testnet 781362887 (format 2). Manifest `a5356787b01c22c8ff67c84913a1770e69831a02da43bb2911dc556bf4430027`.
Target daemon (darwin-arm64-archive, universal 5.1.1 `algod`): `cdc9bcd836c2f29b75ba7e304a698ffa56a949adc9f7351d379e3a5e249ea9d0`.
Times are UTC (Warsaw = UTC+1).

## Node

- Archive: official `node_stable_darwin-universal_5.0.5.tar.gz` from go-algorand `v5.0.5-stable`, SHA-256
  `4de5a6a6bbc3166472b918eda9e557ef52eed85f4520c30364eaafc82acb496f`. The `node_stable_darwin-arm64_5.0.5.tar.gz`
  asset is byte-identical (same GitHub asset digest). The SHA-256 matches the release's `hashes_stable_darwin_universal_5.0.5`
  file, the GitHub asset digest and the pin in `tests/macos-archive.sh`.
- Signature: NOT verifiable. The `.sig` and `hashes_….asc` were made 2026-10-26 by subkey `F321C257B7CC77F631EE89C3007CB592A5D131FE`
  (issuer dev@algorand.com). Neither `lib/algorand-keys.gpg` (only revision in git), `https://releases.algorand.com/key.pub`
  (primary `611DE94A…`, signing subkey `A2696A69…` created 2026-10-31), keys.openpgp.org nor keyserver.ubuntu.com carry it:
  `gpg: Can't check signature: No public key`.
- Layout: standalone archive, `bin/` and testnet `data/` owned by the login user; system LaunchDaemon (custom label)
  executing `bin/algod -d data` directly with `UserName` set to that user (installer adapter `archive`, controller `launchd`).
- Fast catchup from the official catchpoint service: `70150000#QC4J5TDTPIJNWP4D3QROD2N3VUS7Y437GHTS3F3DWBXAAGTWHX3Q`,
  started 18:11:50.

## Timeline

| Step | Time (UTC) | Round | Result |
|---|---|---|---|
| algod 5.0.5 LaunchDaemon started | 18:11 | - | running, genesis testnet-v1.0 |
| Fast catchup started | 18:11:50 | 70150000 (catchpoint) | in progress |
| Owner funded 5 ALGO from the treasury | 18:13 | 70154476 | PASS |
| Participation key generated on the node (rounds 70154000-70260000, dilution 326) | 18:13 | - | PASS |
| Key registered online (keyreg from owner, fee 0.001) | 18:14:02 | 70154497 | PASS, account Online |
| Catchpoint accounts done (2,251,425) | 18:18 | - | |
| Catchpoint KVs done and verified (18,137,307) | 18:56 | - | disk-bound (SQLite fsync), CPU 75% idle |
| Node synced to the tip | 18:59:36 | 70155503 | catchup 48 min total |
| Installer run 1 (no TTY, over ssh) | 18:59:54 | 70155508 | FAIL at enrollment, see Findings 1 |
| Installer run 2 (pseudo-terminal) | 19:00 | 70155526 | grant request, escrow 3.2813 ALGO |
| Grant payment owner to escrow, empty note | 19:00:52 | 70155532 | PASS |
| `Delegated authority is live`, job installed, `NodeUp 0.5.10 is installed.` | 19:01:02 | 70155525 (header) | PASS; adapter archive, controller launchd, job runs as node owner |
| Delegate B balance after settlement | 19:01 | - | 3.208 ALGO, as documented |
| dw2 `Installed` event | 19:01:02.125645 | - | PASS, see Telemetry |
| `releases`: 5.1.1 `cdc9bcd8…a9d0` approved for darwin-arm64-archive | 19:01 | 70155543 | PASS |
| booking-request (earliest window), group = deposit 0.1314 to gate + app call fee 0.257, both from B | 19:01 | fv 70155546 | PASS |
| Booking signed as B (installer-created Ed25519 words) and submitted | 19:01:41 | 70155550 | PASS, tx `SNJQ2J5VCWKH6TMFTYL5TEVCWNI346G5HXZGAYC4A3J6E4LNXRAA` |
| `apply --dry`: booking waiting, window 20:00:00-20:05:00 UTC | 19:01:47 | 70155552 | PASS |
| First scheduled poll (RunAtLoad) | 19:01:49-19:04:56 | - | FAIL as installed: `last exit code = 2`, no log file (Findings 2) |
| Host-side fix: deleted the stray 9th job argument from the live LaunchDaemon plist and the managed `base.plist`, bootout + bootstrap (originals backed up) | 19:07:31 | - | deviation, not installer code |
| Poll after host-side fix | 19:11:26 | - | exit 0, `Release cached; outside booking window`, last-poll `succeeded` / `preparation` / target `cdc9bcd8…a9d0` |

## Results

All times UTC. Picked up by the parent session after the hand-back.

| Step | Time | Round | Result |
|---|---|---|---|
| Scheduled poll inside the booked window: `Starting scheduled upgrade at decision round 70156843` | 20:00:07 | 70156843 | PASS |
| Swap: `Verified the installed daemon and advancing ledger` | 20:00:17 | - | PASS, 10 s from start to verified |
| Installed `algod` sha256 `cdc9bcd836c2f29b75ba7e304a698ffa56a949adc9f7351d379e3a5e249ea9d0` = approved darwin-arm64 digest; `algod -v` 5.1.1.stable (commit #0cb826e3) | 20:00:31 | 70156854 | PASS |
| Rounds advance after the swap (time since last block 0.2 s; 70156854 → 70157070 at the next poll) | 20:00-20:08 | - | PASS |
| Next poll: `No currently authorized release` (the booking was spent by the swap; documented idle result) and the node left on 5.1.1 | 20:08:41 | - | PASS |
| dw2: `Heartbeat` 19:11:11, `Intent` 19:11:13, `Started` 19:58:43 (algod 5.0.5), `Succeeded` 20:00:17 (algod 5.1.1), uuid b36fe100-… | - | - | PASS |
| Pause | - | - | NOT RUN: the only pause is gate-wide on the shared testnet gate; resuming needs a majority vote and would void other hosts' bookings |
| `revoke-delegation`: confirmation typed, revocation request saved, 0.1317 ALGO paid from the owner with an empty note, `Revoked grant A6CWC3RN…` | 20:11-20:12 | 70157122 | PASS |
| Owner keyreg offline; owner and delegate closed to the treasury | 20:12 | 70157140-70157144 | done |
| `install-macos.sh --uninstall --yes` (v0.5.10): release verified, job removed, profile/state/scripts archived | 20:13:54 | - | PASS |

Noise in the job log during these passes (no effect on the result): `Command failed at /opt/nodely-updater/lib/install.sh:135` twice during the swap and `Command failed at /opt/nodely-updater/lib/ledger.sh:197` on the next poll. Both are guarded failures inside `$(...)` that the inherited ERR trap logs anyway (backlog B114).

## Final state

The Mac is clean: the archived NodeUp folders, the `org.b056.algod` LaunchDaemon, the node and its data, the test folder and the job logs are removed, and Homebrew has no formulae or casks. The server is kept.
Testnet ALGO: 5.001 from the treasury; everything left in the owner and delegate accounts was closed back to it. The grant's registry lock (0.0573) and fees are spent.

## Findings

1. Enrollment needs a terminal. Over a non-interactive ssh, `--yes` stops with `delegation enrollment requires a synchronized local node and an interactive terminal` (`lib/delegation.sh:385`).
   This is documented behaviour (docs/install/macos.md: "`--yes` ... You still need a terminal"), not a defect. A pseudo-terminal (`ssh -tt` + `script -q`) worked.
2. DEFECT: the macOS job installed for a non-root account (archive or Homebrew adapter) never runs.
   On macOS 26.7.3, `plutil -replace ProgramArguments.7 -string X` on an array inserts at index 7 instead of replacing it.
   As a result, `install-macos.sh` `register_job` writes 9 arguments: `... --log-file /Users/<user>/nodely-updater.log /var/log/nodely-updater.log`.
   `updater.sh` then sees `$# == 4` after the splay. It skips the log redirection and exits 2 with usage to /dev/null (`last exit code = 2`, no log file, no last-poll.json).
   `examples/launchd/register.sh` uses the same `plutil -replace ProgramArguments.7` in its template branch, so root jobs built there are probably affected too (not run).
   Minimal reproduction on the Mac:
   ```
   cp /opt/nodely-updater/examples/launchd/org.nodely.updater.plist t.plist
   plutil -replace ProgramArguments.7 -string /Users/x/log t.plist
   plutil -extract ProgramArguments json -o - t.plist   # 9 entries, /var/log/nodely-updater.log still last
   sudo -u USER /bin/bash /opt/nodely-updater/updater.sh apply /etc/nodely-updater/node.json --log-file /tmp/a /var/log/nodely-updater.log; echo $?   # 2, usage
   ```
   Workaround used (host only): `PlistBuddy -c 'Delete :ProgramArguments:8'` on the live plist and on the managed base.plist, then launchctl bootout and bootstrap. Originals are backed up on the Mac under ~/b056/orig.
   Possible fix: `plutil -replace ProgramArguments -json` with the whole array built by jq, or `PlistBuddy Set :ProgramArguments:7`.
3. Not verifiable: the 5.0.5 archive signature. The subkey F321C257… is not public (see Node).
