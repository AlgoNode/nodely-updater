# Release tiers on private ledgers (2026-12-10 and 2026-12-11)

Early releases, binary-only releases and automatic upgrades by level for the next gate. Built and tested on
private ledgers only. Nothing is deployed: the testnet gate `781261064` runs the 0.5.2 program and has
none of this.

- Tools: Algorand 5.1.1 (`goal`, `algod`, `kmd`, `algokey`), Bun for the contract build, portable PowerShell 7 on
  Linux for the PowerShell suites. `tests/early-upgrade.sh` also uses the official 5.0.5 and 5.1.1
  `linux-amd64` archives.
- Contract build: `cd contract && bun install --frozen-lockfile && bun run build && python3 artifacts.py --check`.
- Docs and the user guide: [GOVERNANCE.md](../../docs/GOVERNANCE.md#release-tiers),
  [USER-GUIDE.md](../../docs/USER-GUIDE.md#release-tiers), [TESTING.md](../../docs/TESTING.md#release-tiers).

## Program and creation

| Item | Value |
|---|---|
| Gate approval program | 8,098 bytes + 4-byte clear program, of 8,192 at 3 extra pages: 90 bytes free |
| `approval-program` pin (SHA-256) | `4fa9918ab8788be5fbcf699533064d3b604a393ea5e5fbb1e69e0a9e95d3ddaa` |
| `clear-state-program` pin (SHA-256) | `ebf590a0e4e35bf753f533eb6e5a8d40f36b895fea7c7d489a3a0045c011de33` (unchanged) |
| Upgrade program hash (`contract/program-hash.sh contract/approval.teal`) | `4f791444c3b783c803b7f1d9bf607409de7c63ce0f3a82f041e2a0e964c1304e`, base64 `T3kURMO3g8gDt/HZv2B0Cd58Y84POoLwQeKg6WTBME4=` |
| Interface number | `format` 2 at creation. Clients know only 2; a gate reporting 1 stops with `unrecognized contract` |
| Global schema | 44 byte slices, 17 integers (new: `early`, `attesters`) |
| Gate creation minimum balance | 3,084,500 microAlgo (100,000 × 4 pages + 17 × 28,500 + 44 × 50,000) |
| Registry program | 1,915 + 4 bytes of 4,096 at 1 extra page (unchanged) |
| `upgrade()` | 464 of 700 opcodes, fee 1,000 |
| Sized upgrade to 3 pages, 18 integers, 44 byte slices | Sender minimum +3,013,000, creator minimum −2,984,500 |

- The gate refuses 4 extra pages at creation (`invalid schema`). 3 extra pages already give the 8,192 bytes that
  limit a program. A 4-extra-page draft was tried and dropped: on the private ledger every call to it failed with
  `read budget exceeded (768 > 0)`.
- A program above 8,192 bytes would need references worth 2,048 bytes each on every call that names the gate.
  NodeUp's clients add none: such an upgrade needs a client release first.

## Measured calls

Simulated with `goal clerk simulate --allow-empty-signatures` on the private ledger by `tests/tiers.sh` and
`tests/governor-limits.sh` (run of 2026-12-11, program above). Fees in microAlgo; "+ 1,000" is the deposit payment.

| Call | Opcodes (available) | Inner calls | Fee needed | Box references (all references) |
|---|---|---|---|---|
| `setLevel`, native, 1 account, new level record | 611 (1,400) | 1 | 2,000 + 1,000 | 5 (7) |
| `setLevel`, Réti node, new level record | 924 (2,800) | 3 | 4,000 + 1,000 | 6 (9) |
| `bookAuto`, native, 1 account, small validator | 1,489 (2,100) | 2 | 3,000 | 6 (8) |
| `bookAuto`, native, 1 account, 6% of online stake | 9,077 (9,800) | 13 | 14,000 | 6 (8) |
| `bookAuto`, native, 5 accounts | 2,359 (4,200) | 5 | 6,000 | 10 (16) |
| `bookAuto`, Réti node, one pool | 1,943 (2,800) | 3 | 4,000 | 7 (10) |
| Early `bookNative`, 1 account, small validator | 1,179 (2,100) | 2 | 3,000 + 1,000 | 6 |
| Early `bookNative`, 1 account, 6% | 10,464 (11,200) | 15 | 16,000 + 1,000 | 6 |
| Normal `bookNative`, 1 account, 6% | 10,348 (11,200) | 15 | 16,000 + 1,000 | 5 |
| Binary-only `proposeRelease`, 8 digests | 1,213 (1,400) | 1 | 2,000 + 1,000, deposit 416,900 | 9 through the access list |
| Deciding `approveRelease`, 11 seats, fullest tables | 3,344 (3,500) | 4 | 5,000 of the 20,000 sent | - |
| Deciding `approveUpgrade`, 11 seats | 1,276 (1,400) | 1 | 2,000 of the 20,000 sent | - |

`bookAuto` grew by 22 to 183 opcodes since the first measurement: it now logs `GateOpened` or `RetiGateOpened`
and checks the same-version rule.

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

Rent paid at `setLevel` is not set aside. A booking box written later for a key that already has a receipt is
paid from the gate account's balance (108,900 native with one account, 124,900 Réti). Operators monitor the
spendable balance ([Gate account reserve](../../docs/GOVERNANCE.md#gate-account-reserve)).

## Suites run on this tree

Each on-chain suite in its own PID namespace (`unshare --user --map-current-user --pid --fork --mount-proc`) on a
private ledger.

| Suite | Result |
|---|---|
| `tests/tiers.sh` | Passed in 761 s (2026-12-11, docs stage, code of commit `0c14666`), printing `Gate program: 8098 + 4 bytes of 8192 at 3 extra pages ..., 90 free`. Passed again after the last client fixes |
| `tests/governor-limits.sh` | Passed in 280 s (2026-12-11, docs stage) |
| `tests/early-upgrade.sh OLD NEW early` | Passed in 385 s after the last fixes (2026-12-11; 262 s and 335 s on `0c14666`, 501 s in the repair stage): 5.0.5 → 5.1.1 after one automated verdict and an early booking, `installed-release.json` correct, `state/official-channel-v1` absent |
| `tests/early-upgrade.sh OLD NEW blocked` | Passed in 899 s after the last fixes (2026-12-11; 637 s on `0c14666`): a poll that staged the release stopped with `authorization or installation changed during staging` when the concern landed; every later poll said `Booking skipped: the early release is closed (blocked).`; nothing installed |
| `tests/upgrades.sh` | Passed in 165 s (2026-12-11, repair stage), approving format 2 |
| `tests/bookings.sh`, `TEST_UNSIGNED_BOOKING=1 tests/delegation-registry.sh` (both clients) | Passed (2026-12-11, repair stage) |
| `tests/gates.sh`, `tests/windows-logic.ps1` (PowerShell 7), `tests/archive-signatures.sh`, `tests/key-rotation.sh` (without `--embedded`), `tests/install-linux.sh`, `tests/install-macos.sh` (Linux part), `python3 contract/artifacts.py --check` | Passed (2026-12-11, repair stage) |
| `tests/native-f1.sh`, `tests/delegation-registry.sh` (both modes), `tests/scheduled-ledger.sh proposals`, `tests/stake-drift.sh` | Passed in the client and contract stages (2026-12-10) |

## Final verification (2026-12-11)

| Where | Suites | Result |
|---|---|---|
| Linux, clean clone of `0c14666`, ledger suites in private PID namespaces | Every CI `ubuntu-24.04` step that needs no root: contract build and `artifacts.py --check`; both QR decoders; every line of `tests/check.sh`; `tests/delegation-registry.sh` in all CI modes (wizard, payset, fields and management, unsigned booking, booking lag, stake drift, grant renewal, long refund, off-host revoke); `tests/native-f1.sh` (280 s); `tests/governor-limits.sh` (345 s); `tests/upgrades.sh` (282 s); `tests/tiers.sh` (616 s); `tests/bookings.sh` (293 s); `tests/early-upgrade.sh` both modes | Passed. `tests/check.sh` as one command fails on this workstation only: other sessions' `algod` are visible on the host, and `/usr/bin` is not root-owned inside the namespace. Split in two (all but the `paths` case in the namespace, `failures.sh paths` on the host), both parts passed |
| Linux, `ubuntu:24.04` container with `rpm` 4.18.2 | `tests/key-rotation.sh --embedded` | Passed |
| Linux, after the last client fixes | `tests/gates.sh`, `tests/windows-logic.ps1` (PowerShell 7), `tests/tiers.sh`, `tests/archive-signatures.sh`, `tests/install-macos.sh` (Linux part), `tests/early-upgrade.sh` both modes, `tests/check.sh` in the same two parts | Passed |
| Windows 11 x64: Windows PowerShell 5.1.26100.9818 (Desktop), pl-PL, a real FUNC testnet node (algod 5.1.1), no NodeUp, no Docker, no `gpgv.exe` | `tests/windows-logic.ps1` from a folder under Program Files, as in CI | First run: 21 checks passed, then the new argument-refusal block failed in the test (5.1 raises a child's error output as an exception, and the message wraps). After the test fix: 27 of 27 passed, exit 0 |
| Same PC | `tests/install-windows.ps1` | Argument handling, read-only variables (30 scripts), closing lines and the Windows line of step "Binary-only releases" passed. The plan stopped with `the running node is not synced with an active participation key`: the node has no participation key registered on chain |
| Same PC | `tests/archive-signatures.ps1` | Not run: no `gpgv.exe` there. CI runs it on `windows-2022` with GnuPG for Windows |

- `tests/gates.sh` four times in parallel under heavy load: 4 of 4 passed (271-272 s). With the old fixture clock it failed (`stale ledger`): the per-decision clock fixed a real flake.
- `tests/early-upgrade.sh` was read line by line. Real: `updater.sh` configure, apply, releases and `booking-request --early`, the decision, the release checks, the GitHub record check, `gpgv` with the pinned keyring, the swap and the post-install check. Replaced by fixtures: the GitHub API request, every download (pre-seeded cache), Algorand's real signature (a throwaway key), the release pipeline, the five-minute job (a 20 s loop) and the PowerShell client. The real 5.1.1 GitHub record and Algorand's real `.sig` were checked separately with read-only requests: the record has the same shape as the fixture, and the signature verifies with `lib/algorand-keys.gpg`.

Every governance command printed in [GOVERNANCE.md](../../docs/GOVERNANCE.md) for the tiers (deploy, `setAutoAttesters`
with a threshold, a proposal with flags and masks, a binary-only proposal with its early-record deposit, a vouch,
reject, approval, hold with the early record, removal and the box decoders) was run as printed on a private
dev-mode ledger (2026-12-10). On 2026-12-11 the program size check, the gate account reserve check and the
upgrade steps 2 to 4 with format 2 ran as printed against the `tests/tiers.sh` gate. The `releases`,
`set-level` and `decline-release` commands of the user guide ran against the `tests/tiers.sh` gate; the signed
`set-level` group was accepted.

## Spec-check additions (2026-12-11)

Tests added after a check against the operator's words. Each one was proved: its guarded line was changed in a
scratch copy, the suite failed, and the copy was dropped.

| Gap | Test | Mutant | Result |
|---|---|---|---|
| Installer text | `tests/install-linux.sh`, `tests/install-macos.sh`: without `gpgv` the node refuses binary-only releases and early releases that Algorand signs | The old text (binary-only only) | Both failed: `the plan does not report the missing gpgv` |
| Réti early booking | `tests/tiers.sh`: the delegate's `bookReti` in mode 1 of a release with one automated vouch and no approval; mode 0 refused (`unknown release`); permit kind 1, binding zero and manifest | `bookReti` passes mode 0 to the approval check (TEAL) | Failed at the mode 1 booking |
| `setLevel` while paused | `tests/tiers.sh`: at cycle 1 a level is set (1), raised (3) and lowered (2) | A pause check at the start of `setLevel` (TEAL) | Failed |
| Client `set-level` while paused | `tests/tiers.sh`: `updater.sh set-level --level all` on the paused gate, signed and accepted | A pause check in `build_level_request` | Failed: `gate paused` |
| | `tests/windows-logic.ps1`: `set-level` and `decline-release` built at cycle 1 | A pause check in `New-UnsignedLevel` | Failed: `Gate paused` |
| `-Early` request bytes | `tests/windows-logic.ps1`: `New-UnsignedBooking -Early` from fixtures writes mode `01`, the all-zero approval ID and the `e` and `t` references, and verifies the vouched manifest | Mode 0 for `-Early` | Failed |
| Early install checks (Windows) | `tests/windows-logic.ps1`: `Invoke-Update` (`check` and `apply`) with a kind 1 decision refuses an entry with only a release-channel URL (`Early release needs the GitHub release record`); `last-poll.json` says `early` | `$gate.kind` replaced by 0 in `updater.ps1` | Failed: `Release channel could not verify digest`. No refactor was needed |
| Level 2 | `tests/gates.sh` and `tests/windows-logic.ps1`: `releases` at level 2 shows `yes` for flags 0, 1 and 3 and `no` for flags 2 | Case 2 of `level_covers` / `Test-LevelCovers` as `flags & 1`, and as always true | All 4 failed |
| | `tests/unsigned-booking.sh`: `set-level --level no-consensus` in both clients writes level byte `02` (argument 6) and the gate stores 2. `tests/windows-logic.ps1`: the same argument from fixtures | `no-consensus` mapped to 1 (Bash); the level byte capped at 1 (PowerShell) | Both failed |
| Signed level files | `tests/unsigned-booking.sh`: every level file signed with `algokey sign` (Ed25519), the Bash decline file among them. `TEST_DELEGATION_WIZARD=1 tests/delegation-registry.sh f1`: `updater.sh set-level` (68,500 deposit) and `decline-release` signed with `algokey pq sign` by the Falcon-1024 delegate, accepted, level record read back | The group step dropped from `write_unsigned_group` | Both failed (simulation, and the Falcon group refused by `algod`) |

- No contract or client defect was found. Both clients build `set-level` and `decline-release` on a paused gate,
  and the client files sign with `algokey` and `algokey pq` as the docs say.
- Final run on this tree, each ledger suite in its own PID namespace: `tests/tiers.sh` 396 s, `tests/gates.sh` 94 s,
  `tests/windows-logic.ps1` (PowerShell 7) 20 s, `TEST_UNSIGNED_BOOKING=1 tests/delegation-registry.sh` 54 s,
  `TEST_DELEGATION_WIZARD=1 tests/delegation-registry.sh f1` 59 s, `tests/install-linux.sh` and
  `tests/install-macos.sh` (Linux part): all passed. No new private network: each test reuses its suite's ledger.

## Mutation checks

- Contract: 15 single checks (step 1) and 17 (step 2) removed one at a time; each made `tests/tiers.sh` fail. After
  the review: the same-version rule (without the flags byte, without the cycle, `0x06` for `0x04`), the grant floor
  (31,000), the registry clear-program check and both gate-opened logs; each made `tests/tiers.sh` or
  `tests/bookings.sh` fail.
- Bash client: 17 of 18 single-line mutants made their suite fail. After the review, each repair's mutant failed
  too. The survivors drop the `NO_PUBKEY` status check and `BADSIG` from the refusal pattern; `gpgv`'s own exit
  code already covers both.
- PowerShell client: 17 of 17.
- Final verification: 5 client mutants against `tests/early-upgrade.sh` and 5 vacuity mutants against
  `tests/gates.sh`; 4 of each failed. The survivors (no GitHub record needed for an early install; the odd-cycle
  pause rule) fail after the last test fixes. Each of the last client fixes has a test that fails without it.

## Not run

- Under Windows PowerShell 5.1: the signature cases (no `gpgv.exe`), the installer plans (no registered
  participation key), the Docker data-directory case, `-LiveSources` and `-Archive`.
- Steps that need root (`tests/privileged-log.sh`, `tests/scheduler-lifecycle.sh`),
  `TEST_ROLLBACK_POLLS=1 tests/delegation-registry.sh` (user `systemd` timers), `tests/reboot-recovery.sh` (a
  guest VM), and any GitHub Actions run, including the changed CI jobs (GnuPG for Windows from Chocolatey, the
  parallel early-upgrade job, `tests/install-macos.sh` on `macos-15`).
- A real root run of the root-owned `gpgv` rule: inside a user namespace root's files show another owner, so
  the tests force the root check.
- Any public network: no transaction was sent to testnet or mainnet.
- A real algod install through a binary-only or automatic booking. Only the early path installed one
  (`tests/early-upgrade.sh`).
- A full `booking-request --binary-only` with a real signed release: it needs a GitHub release record and an
  Algorand-signed archive of a newer real version. The prompt and the refusals are tested; the success path is not.
- `tests/booked-upgrade.sh`: changed for the tiers, not run, and no CI step calls it.
- The macOS-only parts of `tests/install-macos.sh` (`otool`, the root-owned check on a real Mac).
- Contract mutants of the three newest contract cases (a manual booking past its expiry, the same level, the
  34,040-round grant).
- The release pipeline (automated vouch, the flags it sets, the booking pass that calls `bookAuto`): a separate
  change, not built.
- A client-written early booking for a Réti node: the contract call is tested, the client's Réti request in mode 1
  is not.
- Level files written by PowerShell and signed by a Falcon-1024 delegate: only the Bash files are signed with
  `algokey pq`.
