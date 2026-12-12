# macOS one-line installer retest, 2026-12-12

Host: rented Apple silicon Mac (M2), macOS 26.7.3, system Bash 3.2, Homebrew algod 5.1.1.
Release under test: signed GitHub release **v0.5.9** (tag on 57fd9f2), archive SHA-256
`e5412cd1893894bd4e98826431e6de092ec8d1a54aaf94010aefaf06177f450b`. Each run started the installer from the
release archive with `--version 0.5.9 --archive-sha256 …`. Every run downloaded the release from GitHub and
verified the signature (fingerprint B13C…1E63) and the pinned digest.

Ledger: a fresh private `goal network` (one online validator wallet, LastPartKeyRound 500000) with the programs
of this release. The deployment was delegation registry 1001 (3 global ints, 1 extra page), Réti stub 1003 and a
format-3 gate 1005. The gate was created with `create(address[],address,uint64,uint64,uint64)`, a 259200 s upgrade
wait, 3 extra pages and a 17/44 schema. The owner wallet funded each delegate escrow with an empty note.

## Full installations

| Scenario | Adapter | Result |
|---|---|---|
| Homebrew node, telemetry on (`--yes`) | brew / goal, job as the Homebrew user | PASS: rc 0, delegate live, 25 words, job running, algod telemetry `Enable: true`, grant ends at tip + 31,536,000 |
| Homebrew node, telemetry off (`--yes`), algod telemetry off before | brew / goal | PASS: rc 0, "Nodely telemetry left disabled", algod telemetry stays `Enable: false` |
| Homebrew node, **interactive custom** (no `--yes`, real tty via expect: C, n, 1, 1) | brew / goal | PASS: the answers were applied: telemetry left disabled despite the Y default, Ed25519 delegate, grant ends at round 7,778,058 = tip + 7,776,000 |
| FUNC layout, telemetry on (`--yes`) | func / launchd (`func.algorand`), job as root | PASS: rc 0, delegate live, 25 words, job running, algod telemetry `Enable: true` |
| FUNC layout, telemetry off (`--yes`), algod telemetry off before | func / launchd | PASS: rc 0, telemetry stays off |
| FUNC layout, **interactive automated** (no `--yes`: A) | func / launchd | PASS: automated defaults, telemetry enabled, one-year grant |
| No running algod (FUNC daemon booted out) | none | PASS: "Stopped: no running algod" before anything was downloaded or changed |

Plan mode (`tests/install-macos.sh` with `NODEUP_TEST_GATE="1005 <owner>"`), run on each node: all PASS on Homebrew
(`NODEUP_TEST_ADAPTER=brew`) and on FUNC (`=func`). This includes "installer confirms gate 1005 on this network",
"refuses a gate from another network" and, on FUNC, "plan leaves the root job PATH alone".

The FUNC layout was `/usr/local/share/func` (bin + `algorand` data) under a `func.algorand` LaunchDaemon. A real
FUNC app install (`/opt/func`, FUNC build of 2026-11-26) was present on the host and was removed with its own
`uninstall.sh --purge` at the end. The node data in the layout was the private ledger, not a FUNC-created mainnet
or testnet node.

## Defects found and fixed (PR #9)

`--uninstall` in the v0.5.9 macOS installer failed on this Homebrew Mac in two ways:

1. It fetched the release before looking for Homebrew. Under sudo, `/opt/homebrew/bin` is not on PATH, so it
   stopped with "install GnuPG to verify the NodeUp release signature".
2. Once gpg was found, `register.sh --uninstall` ran from the unpacked release. The tree kept the archive's
   umask-0002 group-write bits, and the privileged-path check refused it
   (`writable privileged path: …/lib/scheduler-files.sh`). The Linux installer unpacks the same way.

The fix calls `find_brew` before the uninstall fetch and runs `chmod -R go-w` on the unpacked release in both
installers. Regression tests are in the offline part of `tests/install-macos.sh`, and both fail on v0.5.9. On the
Mac, the fixed installer removed three installations in turn (the 12-09 one, the Homebrew one and the FUNC one)
with a plain sudo PATH.

## Behaviour notes

- Replacing an installation whose profile names another node data directory stops with "existing profile belongs
  to another node or state directory". Switching from FUNC to Homebrew, or back, needs `--uninstall` first.
- `--uninstall` stops with "retry after the current apply finishes" while the five-minute job is polling.
- `--telemetry off` leaves an already enabled algod telemetry on. The closing summary then says "Telemetry off",
  although the node still reports to Nodely. The off runs above started from a disabled node.
- The telemetry step prints the status before it changes it ("Telemetry disabled · instance configuration") right
  after "Enabling Nodely telemetry". The algod configuration afterwards shows `Enable: true`.

## Cleanup

NodeUp (job, sudoers rule, profile, state, scripts, logs), the FUNC app and layout, the private ledger, all test
files and every Homebrew formula and tap the tests installed were removed. Homebrew itself was kept, empty, and the
host was kept for the macOS upgrade test.
