# Release proposals, 2026-12-10

Program under test: the gate with `proposeRelease` (approval program 5,974 bytes, pin `eb046f56…`).
No public network was used. The testnet gate still runs the 0.5.2 program.

| Test | Where | Result |
|---|---|---|
| `tests/governor-limits.sh` | Private ledger, Algorand 5.1.1 tools | PASS. Seat and automated attester propose; version and digests read back from the box; refusals for a non-member, a repeated manifest, 0 and 9 digests, a partial digest, a wrong or foreign deposit; `approveRelease` outside a proposal is refused with `release not proposed`. |
| Same script, largest case | Private ledger | PASS. 11 seats, two full 32-entry hold tables, 8-digest proposal: the deciding `approveRelease` used 3,195 of 3,500 opcodes at fee 20,000. |
| `tests/native-f1.sh`, `tests/bookings.sh`, `tests/delegation-registry.sh` | Private ledger | PASS. Every approval goes through a proposal. |
| `tests/gates.sh` | Offline fixtures | PASS. 12 proposal cases on healthy and stalled ledgers, plus two recovery endpoints that disagree on the proposal. |
| `tests/scheduled-ledger.sh proposals` | Offline, `updater.sh check` | PASS. Manifest 5.1.3 under a 5.1.2 proposal stops with `release proposal mismatch`; the daemon is unchanged. |
| `tests/windows-logic.ps1` | pwsh 7 container and Windows 11, Windows PowerShell 5.1.26100 | PASS on both, including `Invoke-Update` with the same two versions. |
| `tests/booked-upgrade.sh … booked` | Linux amd64 host, private two-node network, systemd user timer | PASS. 5.1.1 proposed, read back, approved and booked; the timer upgraded 5.0.5 to 5.1.1 (8 min 21 s). |

Not run:

- `tests/private-chain.sh` after its change. It needs a guest VM.
- The preview paths with a bad proposal.
- The optional Réti pool case of `tests/bookings.sh` fails with `could not read a consistent ledger round`.
  It fails the same way on the commit before this change.
