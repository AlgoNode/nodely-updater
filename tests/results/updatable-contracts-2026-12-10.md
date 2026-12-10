# Updatable contracts, 2026-12-10

Backlog row B085. Operator decision: both the registry and the gate must be updatable, as in the price oracle.

- Nothing was deployed. No transaction went to a public network.
- The testnet gate 781261064 and its registry 781261050 stay immutable. The upgradable programs are for the next gate.
- Every chain test below ran on a private network created with `goal network create`, with the Algorand 5.1.1 tools.

## Programs under test

| Program | Size | Pin (SHA-256) | Upgrade hash (`contract/program-hash.sh`) |
|---|---|---|---|
| Gate approval | 6,897 bytes | `approval-program` `f645f70e…` | `b3712446…` |
| Gate clear | 4 bytes | `clear-state-program` `ebf590a0…` | `a4a060e1…` |
| Registry approval | 1,915 bytes | `approval-program` `1b7df547…` | `9f3f00df…` |
| Registry clear | 4 bytes | `clear-state-program` `ebf590a0…` | `a4a060e1…` |

| Item | Gate | Registry |
|---|---|---|
| Extra pages | 3 | 1 |
| Program room | 8,192 bytes, 1,291 free | 4,096 bytes, 2,177 free |
| Global schema | 15 integers, 44 byte slices | 3 integers, 0 byte slices |
| Creator's minimum balance | 3,027,500 microAlgo | 285,500 microAlgo |

## Measured costs

| Call | Opcodes | Fee needed |
|---|---|---|
| `upgrade()` (gate) | 484 of 700, no inner transactions | 1,000 (minimum) |
| Registry upgrade | 399 of 700 | 1,000 (minimum) |
| Deciding `approveUpgrade`, 11 seats, fullest state | 1,030 with 1 budget call (1,400 available) | 2,000 of 20,000 |
| Deciding `approveRelease`, heaviest existing case | 3,201 with 4 budget calls (3,500 available) | 5,000 of 20,000 |

Sized upgrade, 3 extra pages, 16 integers, 44 byte slices:

| Account | Minimum balance before | After |
|---|---|---|
| Sender of the update | 100,000 | 3,056,000 |
| Creator | 6,726,000 | 3,798,500 (the creator also holds a second registry and gate in this run) |

A sender without that balance was refused with `below min`.

## Results

| Test | Where | Result |
|---|---|---|
| `tests/upgrades.sh` | Private dev-mode ledger | PASS, all cases (a) to (n), the bind-creator, wait-ceiling, minority, foreign-`upg1`, registry-epoch, renounce, input and boundary cases, and the NodeUp client runs. 166 s |
| `tests/governor-limits.sh` | Private ledger | PASS. Fullest state is 44 byte slices (41 plus `upg0`, `upg1`, `upg2`) and 15 integers. Measured numbers above. 173 s |
| Contract mutation check | Private dev-mode ledger | 11 of 11 single-check mutants made `tests/upgrades.sh` fail, and 12 of 12 more after the review fixes |
| `tests/gates.sh` with the 23 shared `upgrades` cases | Offline fixtures, local and recovery | PASS. 12 of 12 Bash mutants failed it, and 11 of 11 more after the review fixes |
| `tests/windows-logic.ps1` | PowerShell 7 in a Linux container | PASS. 16 of 16 PowerShell mutants failed it, and 6 of 6 more after the review fixes |
| `tests/scheduled-ledger.py` proposal cases | Offline, `updater.sh check` and `apply` | PASS. All three pending lines printed. Under `apply` with telemetry on: one `UpgradePending` event per decision, none on the second pass, `pending_upgrades` in `last-poll.json`. 2 of 2 Bash mutants failed it |
| `TEST_BOOKING_LAG=1 bash tests/delegation-registry.sh` | Private ledger, PowerShell 7 in a container for the PowerShell half | PASS. Without the `staged-program` line in `tests/booking-lag.sh` it fails with `gate program changed during this pass` |
| `tests/native-f1.sh`, `tests/bookings.sh`, `tests/delegation-registry.sh`, `tests/governor-limits.sh` | Private ledgers | PASS |
| Docs commands: [Deploy a gate](../../docs/GOVERNANCE.md#deploy-a-gate) with its `create` errors and registry check, [Upgrade step by step](../../docs/GOVERNANCE.md#upgrade-step-by-step) steps 2 to 8, the registry pc lookup | Private dev-mode ledger, typed as printed | PASS. Sized upgrade: sender +2,956,000, creator -2,927,500; a later `0 0 0` upgrade moved nothing. A proposal on an unfunded gate fails with `below min 100000` |
| Contract artifacts | `cd contract && python3 artifacts.py --check`, after the contract stage's `bun install --frozen-lockfile && bun run build` | PASS. The TEAL, ARC-56, pins and fixtures match the build output |

Found by `tests/upgrades.sh`:

- (n) A later call in the same group as `upgrade()` already runs the new program.
- (k) With non-zero sizes the sender of the update carries the minimum balance of the pages and global state from then on.

## Not run

- Anything on a public network: Algorand testnet or mainnet.
- Windows PowerShell 5.1. The PowerShell client ran under PowerShell 7 only.
- `tests/booked-upgrade.sh`: it needs the old release archive and a systemd user session.
- `tests/private-chain.sh`: it is driven by the installer and VM suites.
- `tests/windows-delegation.ps1` and the other PowerShell chain suites (`delegated-reader.ps1`, `enroll-windows.ps1`, `grant-renewal.ps1`, `unsigned-booking.ps1`, `install-windows.ps1`).
- The full `tests/check.sh`, which calls PowerShell.
- A PowerShell client against a gate after a real on-chain upgrade. The Bash client (`updater.sh check`) runs against the gate in `tests/upgrades.sh`.
- A rekey of an application account. No inner transaction of the gate sets `RekeyTo`, and every outer call refuses a rekey.
- No audit covers the upgradable programs.
