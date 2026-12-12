# Private upgrade checks, 2026-12-12

## Linux archive upgrade

An Ubuntu 24.04.5 x86-64 KVM guest ran `tests/private-chain.sh` with the `goal` controller, a separate consensus peer and three online validator accounts from `tests/fixtures/upgrade-network.json`. The guest used the setup from `tests/linux-guest.sh archive-goal` with `NODELY_TEST_SYSTEM_TIMER=0` for direct apply. The test did not exercise a systemd timer or a public network.

| Official archive | SHA-256 |
|---|---|
| `node_stable_linux-amd64_5.0.5.tar.gz` | `312ce90bc4b1f5ded20b005ea8173209c2740f4ea84cfe14f79c050a874bc8b1` |
| `node_stable_linux-amd64_5.1.1.tar.gz` | `d4b1519ab3e7270591e5c0feccc573c23545b85e31208aa52874c5f3740ea2f5` |

| Check | Result |
|---|---|
| Closed gate | Rounds 13–15, PID 6561, zero external requests |
| Proposals | Version 5.1.1 read back. The contract refused a validator outside the admin roster at the expected assertion. The client refused an unlisted origin before stopping the node. |
| Calendar | Removal and reapproval left the previous booking unusable. A subset could not book a member of the future reservation. Cancellation closed the gate before a fresh priority booking. |
| Dry run | Verified 5.1.1, rounds 74–76, same PID |
| Apply | Decision at round 78, daemon restarted and ledger advancing by round 92. PID 21927, expected daemon hash, genesis, participation keys and configuration preserved. |
| Second apply | Already installed, same PID, no transaction journal. The guest reported `PASS archive-goal` and exited successfully. |

## Release proposal previews

`tests/scheduled-ledger.sh proposals` and `tests/windows-logic.ps1` exercised Bash and PowerShell 7 previews. Both refused a missing proposal, a proposal that omitted the target, and a cached 5.1.3 manifest under a 5.1.2 proposal. A matching 5.1.2 manifest reached the planned actions. Previews only compare versions when a verified manifest is available locally.

## Réti pool and calendar

`NODEUP_TEST_RETI_POOL=1 bash tests/bookings.sh` passed on a disposable ledger with reduced test-only wallet derivation costs. A 2% pool completed the 322-round lookback, booked a window and matched the local participation key. After a change of owner the client refused the old booking. The subsequent calendar tests passed through the hourly limit changes and 25-hour rollover.

The fixture limits the rewards pool so that its all-online genesis accounts stay within the network supply bound. After checking the exact 1% and 10% boundaries, the test moves 1,000 ALGO from the larger account to the smaller one. This keeps both in the weighted band when fees and deposits enter the voting balances.

## Upgraded gate and telemetry

In a separate dev-mode run, `tests/upgrades.sh` changed the gate program on chain. PowerShell 7 on Linux ran the preview and displayed the expected booked SHA-256 from the local node. The harness adapts the Windows service layout, paths and clock. It exercises the real algod API and client decision logic. The full suite passed in 436 seconds with the default wallet settings.

The local tproxy HTTP test accepted `gate`, `registry` and `renounce` pending events with HTTP 202. Nine invalid requests returned 400 and produced no sink records. Production delivery was outside this run.
