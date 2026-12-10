# Linux five-minute scheduling acceptance, 2026-12-05

The test host was `testbox`, Ubuntu 24.04.5 LTS on x86-64. The user and system timers used the shipped five-minute calendar, fixed per-host delay of up to 290 seconds, one-second accuracy and persistence. All upgrade authorizations, keys and node restarts belonged to disposable private networks. The sleep and reboot affected guests on the host. Cleanup removed the test container, guest disks and temporary testbox directory. [Reproduction](../../docs/TESTING.md#reproduce-the-extended-linux-tests) · [Selected test output](linux-full-2026-12-05.txt)

## Installation results

All nine x86-64 installation/controller combinations completed an authorized 5.0.5 → 5.1.1 upgrade and passed local health. The RPM finding below affects recovery of the previous package after an interruption. The ARM64 column reports full-system CPU emulation on this x86-64 host. Two of nine emulated combinations completed a verified upgrade under slower private consensus. The other seven retained 5.0.5 and had no transaction journal.

The archive fixtures unpacked the official tarball directly and used NodeUp for the upgrade. A follow-up on December 6 installed through Algorand’s `update.sh` and exercised both upgrade paths. [Native installer results](native-installer-2026-12-06.md)

| Installation | Controller | x86-64 result | ARM64 emulation |
|---|---|---|---|
| Archive | goal | ✓ 0.6% and 6% bookings, both verified | Refused a stale tip on the scheduled attempt |
| Archive | systemd | ✓ Round 210, repeat poll kept PID 8240 | Refused a stale tip on the scheduled attempt |
| FUNC | systemd | ✓ Round 271, PID 8819. Also passed as service user `func-node` at round 117, PID 28810 | Refused a stale tip during configure |
| DEB | goal | ✓ Round 259, repeat poll kept PID 8613 | Refused an inconsistent snapshot before install |
| DEB | systemd | ✓ Round 212, repeat poll kept PID 8366 | Refused a stale tip during configure |
| DEB | NodeKit | ✓ Round 236, repeat poll kept PID 8438 | Refused a stale tip during configure |
| RPM | goal | ✓ Round 284, repeat poll kept PID 22001 | ✓ With a 65-second private consensus timeout, advanced through rounds 149–150 and retained PID 23318 |
| RPM | systemd | ✓ Round 285, repeat poll kept PID 22119 | Refused a stale tip before shutdown |
| RPM | NodeKit | ✓ Round 212, repeat poll kept PID 22078 | ✓ With a 65-second private consensus timeout, advanced through rounds 183–184 and retained PID 21003 |

ARM64 used official aarch64 binaries on Debian 12 and Rocky 9 QEMU guests. An early trace showed four attempts spanning multiple consensus rounds. Diagnostic private networks used 18- or 65-second consensus timeouts while the production systemd calendar stayed at five minutes. Some trials refused stale block timestamps even with fresh process status. The host had no physical ARM CPU. HTTP 403 responses during fixture preparation were recorded separately from updater refusals. For the two successful emulated RPM runs, updating the test observer while it was executing interrupted its assertions. The systemd service journals and a fresh observer independently verified the scheduled swaps, target digest, three registered key pairs, advancing rounds and subsequent no-op.

## Five-minute scheduling and recovery

| Exercise | Result and observations |
|---|---|
| Calendar cadence | Two read-only activations exactly 300 seconds apart with the same daemon PID. In eight separate service guests, installation began 69–294 seconds after 21:15 UTC. These times include the poll’s preflight work. |
| Small and booked native owners | The 0.6% upgrade began 153 seconds after its signed earliest start. The 6% booking was 21:25–21:30 UTC, started at 21:25:50 and passed local health at 21:26:28. |
| Changes before stop | Cancellation, pause, release withdrawal, replacement consent, cancellation by one of two co-hosted owners, round expiry, voting-key rotation, staging overrun and RPC hash divergence each preserved the original PID and binary with no journal. |
| Overlap | A second apply refused the lock. A separate service invocation held the lock across two calendar intervals and a subsequent natural poll reevaluated the expired booking. |
| Unprivileged goal service | The default cleanup mode refused the upgrade. The shipped drop-in let the ordinary-user timer upgrade the daemon. The new PID survived service exit and the ledger continued advancing for another 30 seconds. |
| S3 suspend | The guest slept through 21:30–21:35 UTC. Its first post-wake poll refused the stale local ledger. At 21:44:14 a subsequent activation read the recovered ledger and skipped the expired grant. PID 5097 survived. |
| Reboot during installation | A guest reboot interrupted the recorded starting phase. With the timer installed and enabled, a fresh boot recovered the target and verified local ledger progress at 21:24:56 UTC. The first test harness had removed its temporary units on shutdown. The repeat retained the units and original journal across reboot. |
| Registered Réti pool | The independent peer kept consensus running while the pool upgraded. One natural service activation swapped 5.0.5 to 5.1.1 at round 441 and passed local health. Its test did not establish the final no-op. On a second network with only the pool key, an HTTP 403 blocked a natural poll. A manual retry inside the same booking used the cached record and passed the follow-up no-op. A third network started with a warm record. Its natural poll began the upgrade at 22:29:22, inside the 22:25–22:30 booking. Health passed at 22:30:02. The 22:30:05 poll observed expiry. An independent observer confirmed round 522, the unchanged pool key ID and the new PID. The original follow-up assertion required an open grant and exited 1. The corrected test accepts and verifies the expired-grant no-op. |
| Stalled recovery | A transport fixture reported unsupported consensus for the old PID. Independent TLS endpoints read the two real private peers. Both decisions agreed before shutdown. The new daemon passed health locally and the repeat poll was a no-op. An independent public GET check found Nodely and dRPC returning the same genesis, round 67,611,693 block hash and sample app 552635992 programs. |
| Contract and signing | A clean Bun 1.4.3 build reproduced the tracked TEAL, bytecode, client pins and ARC-56. Signed AVM transactions exercised native Falcon-1024, each supported majority, the 64-release limit and stake-calendar rollover. |
| Decision and staging faults | Ubuntu and Debian each ran 87 separate CLI invocations in a natural timer activation, including 46 shared local/two-RPC gate cases, wrong or changed identity, release mismatches, and low space at staging and install. The low-space fixture controls the reported free blocks. The install-space case staged an official archive. |
| Package interruption | An APT hold, an unconfigured package in the real dpkg database, an injected extra change in the APT simulation and a real conflicting RPM each stopped before shutdown. Killing the worker after writing its package left a journal. With an unconfigured DEB or mismatched RPM database, apply refused. In a separate DEB run, the publisher withdrew approval on the independent peer after shutdown. After package database repair, the next timer verified 5.1.1, cleared the journal and the subsequent poll observed the withdrawal. DEB maintainer scripts started the daemon during installation, so the stopped-daemon refusal test explicitly stopped it before retry. |
| Interruption before a package write | DEB and RPM both rejected a damaged packaged executable, kept the daemon down and retained the journal. After restoration, a natural poll verified 5.0.5 and cleared the journal. The official RPM post-install changes ownership under `/var/lib/algorand`. On that untouched baseline, `rpm -V algorand` reported eight ownership differences and recovery refused. The passing old-RPM test also required repairing that metadata in the disposable guest. |
| Interrupted archive replacement | Killed the updater after replacing the first executable on both upgrade and rollback. Recovery retained the journal when a daemon had been restarted outside the updater. After the operator stopped it, the next timer restored the old file set and verified advancing rounds. |
| Operator rollback | Archive and FUNC both restored 5.0.4 after a 5.0.4 → 5.0.5 swap. Returning from 5.1.1 to 5.0.5 restored the old executable but failed local health because participation schema 2 was incompatible. Both retained the rollback journal. All six package/controller combinations refused explicit rollback. |
| Linux package installations without a service manager | The separate DEB and RPM container runs completed the same real upgrade under goal. The minimal Debian container also verified that Python was absent. |

Initial guest checkouts extracted with group-write permission tripped the updater’s path-ownership guard. The installation runs used root-owned checkouts with those permissions corrected.

The minimal Debian user service exposed a scheduler bug. On a host without a session D-Bus the updater could not verify the safe goal service. The fix checks the user manager’s properties for the calling cgroup’s unit and verifies the invocation ID and `KillMode=process`. A control-group unit and an invocation-ID mismatch both still refused. [Fix and regression](../../tests/scheduler-identity.sh)

In one long-running private ledger the genesis wallets had 100% of the supply online. After rewards entered the voting-stake lookback, the reported online stake reached 10,000,059,995,885,258 microAlgos. This exceeded the client’s mainnet bound and repeatedly produced the same generic snapshot refusal. After leaving 1% offline in the genesis template, the same dedicated FUNC service and its three participation keys passed a natural scheduled upgrade and follow-up check.

The historical 5.0.5 ARM64 DEB signature used a retired signing subkey that the current vendor certificate no longer contained. The packager refused it with that certificate. The 5.1.1 DEB and RPM target signatures verified. The 5.0.5 guest baseline packages were checked against their independently recorded release hashes.

## Decision matrix coverage

Row numbers below count data rows in the canonical matrix from the top. Each entry identifies the test level that supports the result. A timer batch runs the production CLI for each vector within one activation. Private-ledger cases submit signed transactions on a real private chain. Install cases replace official release binaries and check process identity and local health. [Canonical decision matrix](../../docs/SCENARIOS.md#decision-table)

| Matrix rows | Decision being exercised | Evidence in this run |
|---|---|---|
| 1–2 | Missed poll and overlapping jobs | Guest suspend, timer disabled until slot expiry, second CLI poll while staging, and long-running service. |
| 3, 58 | Windows Task Scheduler/WSL and native Windows FUNC build provenance | Windows-specific. [Windows acceptance](windows-x64-2026-12-05.txt) |
| 4–5 | Unsafe or unsupported host, invalid recovery configuration | Scheduled unsupported controller, real FUNC permissions and pinned network, configure and failure regressions. |
| 6, 70 | Journal takes precedence, including a read-only check on an interrupted install | DEB and RPM interrupted after package writes. Both rejected `check`. |
| 7–9 | Local process, service, token, discovered or pinned port and install ownership | Dedicated FUNC fixture, including an independently owned listening socket and a stopped daemon. |
| 10–17 | Sync selection, RPC agreement and identity, round bracketing, local inventory and pinned app | Scheduled local/two-RPC cases, private two-peer recovery swap and staged block-hash disagreement. Local genesis and contract pin mismatches ran through `apply`. |
| 18–27 | Registered, suspended, missing, expired, changed, duplicate and boundary participation keys | All 23 shared gate vectors ran through the scheduled CLI against both local and paired RPC reads. Separate suspended-account case with retained registration. |
| 28 | Identical registered key on multiple hosts | Independent fixture runs used the same public key pair. The suite did not copy a live validator’s private voting key to another host. |
| 29–34 | Majority, pause generation, replay, direct and rekeyed Falcon-1024 consent | Native F1 private-ledger suite exercised each majority threshold. Real pause during staging and two-RPC cycle-disagreement checks. |
| 35–44 | Opt-in, expiry, confirmation, withdrawal, reapproval, malformed or conflicting grants | Private-ledger refusal/reapproval before installs, F1 close-out, AVM expiry rejections and the shared local/two-RPC gate vectors. |
| 45–46 | Configure, already-installed and read-only no-ops | Live closed-gate setup and post-upgrade no-op on each installation, with stable PID. |
| 47–50 | Stake thresholds, delegation, membership, live stake and capacity | AVM suite covered exact 1% and 10%, oversized bookings, the 24-hour limit and multiple co-hosted accounts. Live signed 0.6% and 6% archive swaps. Scheduled stake-growth refusal. |
| 51–52 | Réti ownership, manager, validator/node assignment and local pool inventory | Real registered application account and private registry implementing the required ABI. Owner-transfer and assignment negatives in the booking suite. |
| 53–55 | Future, outside and missed windows | Two-hour future booking cached; overrun, missed slot and guest suspend preserved the original daemon. |
| 56–57 | Stable release manifest, platform, channel, digest and downgrade | Official install paths plus scheduled missing-platform, same-version, downgrade, channel and digest refusals. |
| 59–61 | Delivery, cache integrity, source and redirects | Cached official packages, refusal of an authorized manifest with an extra origin, live upstream provenance and mirror/partial-resume regressions. |
| 62–64 | Package key rotation, invalid signatures and optional archive signing | Real vendor signatures and an initially empty RPM key database, generated signer rotation, revoked and expired key regressions, and official unsigned archive installs. |
| 65–66 | Preflight before stop and successful dry run | Signed DEB/RPM package preflight, real APT hold and RPM conflict, archive member tests and a dry run before each guest swap. Homebrew is macOS-specific. |
| 67–68 | Authority or effective booking changes during staging | Confirmed cancellation, single-admin pause, release withdrawal, replacement consent, expiry of the start window and one disagreeing RPC. Signed registration rotation, grant expiry and cancellation by only one co-host were also exercised during staging. |
| 69, 76 | Verified install and local health | Actual scheduled binary/package replacements required fresh advancing rounds, expected build and digest. |
| 71–72 | Interrupted swap or package installation | Fault-injected archive replacement, original restoration, real package-write interruption and database consistency checks. |
| 73–75 | Authorization after shutdown, starting journal, reboot and inconsistent installed state | Guest reboot and package/backup mismatch tests. See individual recovery observations above. |
| 77 | Start failure, stale or non-advancing local ledger | Deliberately incompatible rollback in both archive and FUNC guests. Separate post-install health regression for stale, catching-up and wrong-build probes. |
| 78–81 | Explicit rollback, incompatible database, retained backup, interrupted rollback | Real compatible and incompatible release pairs, package rollback refusals, corrupted and missing backup and interruption cases. |
