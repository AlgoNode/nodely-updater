# Linux five-minute upgrade acceptance, 2026-12-05

Host `testbox`, Ubuntu 24.04.5 LTS, x86-64, systemd 255. Tests used disposable private Algorand networks, separate installations for the scheduled validator and its peer, and unprivileged user units. The acceptance timers used the shipped calendar, stable randomized delay and one-second accuracy. Times below are UTC.

| Test | Result | Observation |
|---|---|---|
| Closed gate, actual timer | Pass | Consecutive polls at 20:12:38 and 20:17:38, exactly 300 seconds apart. Fixture PID 518782 survived. |
| 0.6% native validator, official Linux archives | Pass | Signed earliest start 20:26:30. The timer began activation at 20:32:30, round 152. The replacement 5.1.1 daemon started at 20:32:32. Health verified at 20:33:03. A follow-up poll found the approved digest installed. |
| 6% native validator, official Linux archives | Pass | The owner received 20:30:00–20:35:00. The timer began activation at 20:30:29, round 113. The replacement 5.1.1 daemon started at 20:30:30. Health verified at 20:31:24. A follow-up poll found the approved digest installed. |
| Three co-hosted native validators, 0.6% combined | Pass | Before the reward allowance change, the timer upgraded 5.0.5 to 5.1.1, preserving all three participation keys and the configuration. PID changed from 617881 to 653498, reached round 154 and survived the follow-up poll. The closed gate had made zero external requests. |
| Hourly and rolling calendar | Pass | A 6% and a 2% request in the same UTC hour started at least 45 minutes apart. A 5% request for another release was refused in that hour. First available, explicit requests, future cancellation, replacement, clear-state, consumed capacity and 25-hour ring reuse were exercised. |
| Thresholds and native co-hosting | Pass | Exactly 1% used the small path. Exactly 10% filled an hour and a larger node was refused. A 6.5% group required its second member's explicit delegation. |
| Réti validator | Pass | A private registry fixture supplied the upstream owner and pool assignment ABI. The contract rejected the manager and wrong node. A real application account registered participation keys and acquired 2% voting stake after the lookback. The updater recognized its booking, then closed the gate after an owner transfer. An assignment change separately invalidated the grant. |
| Governance and F1 | Pass | Real Falcon-1024 envelopes, all supported majority thresholds, pause/resume, reapproval, cancellation, immutable programs and unchanged application spending authority. Approval 64 succeeded and 65 was rejected. |
| Bash and PowerShell regression | Pass | Shared gate vectors, two-source recovery agreement, mismatches and time boundaries ran on Linux. ShellCheck and independent TEAL assembly passed. |

The large-node run reproduced a refusal when rewards pushed the account above its original reservation. The final contract charges a balance-growth allowance against hourly capacity. An early two-node fixture also lost its peer when its relay selected a new port after restart. The final fixture pins the private relay address across the swap.

The final approval bytecode has SHA-256 `d8fdb3aa9d0c034755f5547412e1d889b084c8bd6d16d5a01be9a3b075e738c1`. Archive SHA-256 values were `312ce90bc4b1f5ded20b005ea8173209c2740f4ea84cfe14f79c050a874bc8b1` for 5.0.5 and `d4b1519ab3e7270591e5c0feccc573c23545b85e31208aa52874c5f3740ea2f5` for 5.1.1. [Reproduction commands](../../docs/TESTING.md#five-minute-scheduling-on-linux)
