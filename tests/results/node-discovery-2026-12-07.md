# Scheduler node selection on December 7, 2026

| Environment | Exercise | Result |
|---|---|---|
| Linux, two real algod processes on a private network | One daemon held four registered online accounts and the other had no keys. The test stopped the validator and repeated selection with the observer still running. | Selected the validator first, then the observer. Both calls used closed stdin. |
| Physical Apple Silicon Mac mini, algod 5.1.1 | Same private network test using the system Bash and native process, lock and listener checks. The empty participation response from the observer was JSON `null`. | Selected the validator first, then the observer. |
| Linux, two loopback fixture daemons | Exercised zero, one and two active nodes, an offline account, expiry, an unreadable token, a missing profile, duplicate files, differing profiles, a stopped sibling and a numbered selection. | Unique cases selected automatically. Ties required input. A missing winning profile refused selection. |
| Linux entry points | Ran the dry upgrade and named telemetry setup without paths using a generated profile. | The preview identified the expected PID. Telemetry was written to that node's data directory. Its PID stayed unchanged. |
| Windows 11, Windows PowerShell | Real filesystem profiles with simulated FUNC process, service and participation checks. Exercised one running process, one active process, unreadable participation, tied processes, numbered selection and duplicate profiles. Separate ledger fixtures exercised online, offline and stale registrations. | The selector and PowerShell logic suite passed. |
| macOS LaunchDaemon registration | Ran the registrar with an isolated template and stubbed installation and launchctl commands. | The generated plist pinned the selected configuration in the `apply` arguments and retained the 290-second splay. |

The private-network test is reproducible with `bash tests/private-network-discovery.sh` on an isolated host with matching `goal` and `algod` in PATH. Linux fixture coverage runs in `bash tests/check.sh`. The Windows chooser fixtures run from `tests/windows-logic.ps1` on Windows.

One Linux suite run stopped during the Docker mount preflight when unrelated containers disappeared between enumeration and inspection. The updater refused the operation. The affected test passed on retry.
