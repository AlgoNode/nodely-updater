# Release tiers on private ledgers (2026-12-10 and 2026-12-11)

Early releases, binary-only releases and automatic upgrades by level for the next gate. Built and tested on
private dev-mode ledgers only. Nothing is deployed: the testnet gate `781261064` runs the 0.5.2 program and has
none of this.

- Tools: Algorand 5.1.1 (`goal`, `algod`, `kmd`, `algokey`), Bun for the contract build, portable PowerShell 7 on
  Linux for the PowerShell suites.
- Contract build: `cd contract && bun install --frozen-lockfile && bun run build && python3 artifacts.py --check`.
- Docs and the user guide: [GOVERNANCE.md](../../docs/GOVERNANCE.md#release-tiers),
  [USER-GUIDE.md](../../docs/USER-GUIDE.md#release-tiers), [TESTING.md](../../docs/TESTING.md#release-tiers).

## Program and creation

| Item | Value |
|---|---|
| Gate approval program | 8,145 bytes + 4-byte clear program, of 8,192 at 3 extra pages: 43 bytes free |
| Global schema | 44 byte slices, 17 integers (new: `early`, `attesters`) |
| Gate creation minimum balance | 3,084,500 microAlgo (100,000 × 4 pages + 17 × 28,500 + 44 × 50,000) |
| Registry program | 1,915 + 4 bytes of 4,096 at 1 extra page (unchanged) |
| `upgrade()` | 464 of 700 opcodes, fee 1,000 |
| Sized upgrade to 3 pages, 18 integers, 44 byte slices | Sender minimum +3,013,000, creator minimum −2,984,500 |

A 4-extra-page draft was tried and dropped: on the private ledger every call to it failed with
`read budget exceeded (768 > 0)`.

## Measured calls

Simulated with `goal clerk simulate --allow-empty-signatures` on the private ledger by `tests/tiers.sh` and
`tests/governor-limits.sh` (run of 2026-12-11). Fees in microAlgo; "+ 1,000" is the deposit payment.

| Call | Opcodes (available) | Inner calls | Fee needed | Box references (all references) |
|---|---|---|---|---|
| `setLevel`, native, 1 account, new level record | 611 (1,400) | 1 | 2,000 + 1,000 | 5 (7) |
| `setLevel`, Réti node, new level record | 924 (2,800) | 3 | 4,000 + 1,000 | 6 (9) |
| `bookAuto`, native, 1 account, small validator | 1,373 (2,100) | 2 | 3,000 | 6 (8) |
| `bookAuto`, native, 1 account, 6% of online stake | 9,055 (9,800) | 13 | 14,000 | 6 (8) |
| `bookAuto`, native, 5 accounts | 2,176 (4,200) | 5 | 6,000 | 10 (16) |
| `bookAuto`, Réti node, one pool | 1,760 (2,800) | 3 | 4,000 | 7 (10) |
| Early `bookNative`, 1 account, small validator | 1,179 (2,100) | 2 | 3,000 + 1,000 | 6 |
| Early `bookNative`, 1 account, 6% | 10,448 (11,200) | 15 | 16,000 + 1,000 | 6 |
| Normal `bookNative`, 1 account, 6% | 10,332 (11,200) | 15 | 16,000 + 1,000 | 5 |
| Binary-only `proposeRelease`, 8 digests | 1,213 (1,400) | 1 | 2,000 + 1,000, deposit 416,900 | 9 through the access list |
| Deciding `approveRelease`, 11 seats, fullest tables | 3,344 (3,500) | 4 | 5,000 of the 20,000 sent | - |
| Deciding `approveUpgrade`, 11 seats | 1,276 (1,400) | 1 | 2,000 of the 20,000 sent | - |


## Box rent (microAlgo)

| Box | Size (name + value bytes) | Rent | Paid by |
|---|---|---|---|
| Release `t` + digest | 33 + 97 | 54,500 | Gate funder |
| Proposal `p` + manifest + flags | 34 + 24 + 40n | 41,700 / 57,700 / 89,700 / 153,700 for 1 / 2 / 4 / 8 digests | Proposer |
| Early record `e` + digest | 33 + 43 | 32,900 | Its creator; the gate account for a `removeRelease` |
| Booking + receipt, native, 1 account | 33 + 233, 34 + 16 | 131,400 | Delegate, once per node |
| Booking + receipt, Réti | 17 + 289, 18 + 16 | 141,000 | Delegate, once per node |
| Level record, native, 1 account | 34 + 131 | 68,500 | Delegate at the first `setLevel` |
| Level record, Réti | 18 + 131 | 62,100 | Delegate |
| Hold table, first hold / later | | 31,700 / 16,000, + 32,900 when the early record is new | Holding seat |

## Suites run on this tree

Each in its own PID namespace (`unshare --user --map-current-user --pid --fork --mount-proc`) on a private ledger.

| Suite | Result |
|---|---|
| `tests/tiers.sh` | Passed in 454 s (2026-12-11) |
| `tests/upgrades.sh` | Passed in 211 s (2026-12-11) |
| `tests/governor-limits.sh` | Passed in 271 s (2026-12-11) |
| `tests/gates.sh`, `tests/bookings.sh`, `tests/native-f1.sh`, `tests/delegation-registry.sh` (both modes), `tests/archive-signatures.sh`, `tests/install-linux.sh`, `tests/install-macos.sh`, `tests/scheduled-ledger.sh proposals`, `tests/unsigned-booking.sh`, `tests/stake-drift.sh`, `tests/windows-logic.ps1` (PowerShell 7), `python3 contract/artifacts.py --check` | Passed in the client and contract stages (2026-12-10). One `tests/gates.sh` run under 11 parallel jobs stopped on its own 120 s freshness check; alone it passed in 89 s |

Every governance command printed in [GOVERNANCE.md](../../docs/GOVERNANCE.md) for the tiers (deploy, `setAutoAttesters`
with a threshold, a proposal with flags and masks, a binary-only proposal with its early-record deposit, a vouch,
reject, approval, hold with the early record, removal and the box decoders) was run as printed on a private
dev-mode ledger. The `releases`, `set-level` and `decline-release` commands of the user guide ran against the
`tests/tiers.sh` gate; the signed `set-level` group was accepted.

## Mutation checks

- Contract: 15 single checks (step 1) and 17 (step 2) removed one at a time; each made `tests/tiers.sh` fail.
- Bash client: 17 of 18 single-line mutants made their suite fail. The survivor drops the `NO_PUBKEY` status
  check, which `gpgv`'s own exit code already covers.
- PowerShell client: 17 of 17.

## Not run

- Windows PowerShell 5.1. All PowerShell runs used portable PowerShell 7 on Linux. The Windows-only suites
  (`install-windows.ps1` scenarios, `tests/windows-delegation.ps1`, `tests/enroll-windows.ps1`) were not run.
- Any public network: no transaction was sent to testnet or mainnet.
- A real algod install through an early, binary-only or automatic booking.
- A full `booking-request --early` or `--binary-only` on a ledger: both fetch the manifest from a mirror and need a
  GitHub release record of a newer real version. On the test gate they stop at the manifest download.
- The release pipeline (automated vouch, the flags it sets, the booking pass that calls `bookAuto`): a separate
  change, not built.
