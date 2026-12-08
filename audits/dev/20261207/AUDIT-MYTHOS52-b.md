# Nodely Updater: code audit, second pass (v0.5.0)

Audit date: 2026-12-07 to 2026-12-08 (Europe/Warsaw). Audited commit: [`223fb72`](https://github.com/AlgoNode/nodely-updater/commit/223fb72a4e8fbd4a4bbef1a9bb3e804dce0e8004) on `main` (tag `v0.5.0`, in sync with `origin/main`). Auditor: Claude Mythos 5.2. The previous audit of commit `65f3462` is in [audits/dev/20261205/AUDIT-MYTHOS52.md](../20261205/AUDIT-MYTHOS52.md).

Line references below are to the audited commit. `file:line` means the file at `https://github.com/AlgoNode/nodely-updater/blob/223fb72a4e8fbd4a4bbef1a9bb3e804dce0e8004/<file>#L<line>`.

## Verdict

The authorization chain still fails closed, and it is now much better tested. I found no way for the contract, a delegate, a mirror or a manifest to make a node install anything other than a newer official stable release that the admin majority approved. Both high findings of the previous audit are fixed and covered by tests that run through the real timer.

The project has grown from 2,260 to about 13,000 tracked lines of code, tests and documents in three days (generated TEAL, recorded results and the licence not counted), and the new parts carry the risk:

1. **Native Windows has no integrity check on the updater's own files**, while the task runs as SYSTEM. The Unix side has this check. Installed outside Program Files, any local user can change the scripts or the release whitelist (M1).
2. **A booked five-minute window is easy to miss.** The updater wakes three seconds after the window opens and requires the newest block timestamp to be inside the window. Recorded runs show that timestamp trailing the clock by 3 to 5 seconds (M2).
3. **An operator rollback is undone by the next poll** when the node's booking has no end time, which is the case for every validator at or below 1% of stake (M3).
4. **Enrollment money can be locked for the whole life of the grant.** A payment that is not settled within about 47 minutes can only be refunded after the grant's expiry round, and that round has no upper limit (M4).

None of these installs unauthorized software. M1 is a local privilege escalation on a misplaced install; M2 and M3 cost availability; M4 costs the owner 3.28 ALGO per account for a long time.

Before the contract goes to mainnet under a new app ID, decide the five contract items in M4, M5 and L20. The programs are immutable, so these cannot be changed later without re-pinning every node.

## Scope and method

Read in full by me: `updater.sh`, every `lib/*.sh`, `lib/payment-qr.awk`, the four contract sources (`contract/updater.algo.ts`, `calendar.algo.ts`, `delegation/registry.algo.ts`, `delegation/proof.algo.ts`), `contract/delegation/escrow.teal`, `contract/artifacts.py`, `release-sources.json`, both pin files and the previous audit.

Read by two forks of the same model, each given one slice, with their key citations re-checked by me: (a) `updater.ps1`, all `lib/*.ps1`, `examples/windows/`, the PowerShell tests; (b) all `tests/`, both workflows, the four documents, `install-scheduler.sh`, `release.sh`, the scheduler examples and the telemetry code.

Run on this workstation (Linux, Bash 5.3.9, jq 1.8.1, shellcheck 0.11.0, goal and algod 5.1.0):

| Check | Result |
|---|---|
| shellcheck line from `tests/check.sh` (six entry scripts, `-x`) | Clean |
| Offline Bash suites from `tests/check.sh`: telemetry, scheduler-tools, package-policy, deb-service-scope, failures, key-rotation, sources, discovery, configure, gates, enrollment-scope | All pass (0.0 to 20.5 s each) |
| `bash tests/sources.sh --live` | Pass (2.3 s) |
| `bash tests/delegation-proof-window.sh` | Pass (2.5 s) |
| `bash tests/bookings.sh` (private ledger) | Pass (64 s). The PowerShell reader step and the Réti pool case did not run |
| `python3 tests/payment-qr.py` | Pass |
| `goal clerk compile` of the four committed TEAL programs | SHA-256 of all four equals `lib/contract-pins.json`, `lib/delegation-pins.json` and the registry hash embedded in `contract/updater.algo.ts:58-59` |
| Escrow template compiled with a dummy 112-byte parameter | 291 bytes; the bytes after the `pushbytes` operand equal `escrowBody` in `contract/delegation/registry.algo.ts:6` |
| `systemd-analyze verify` on the example service and timer | No output about these units |
| Scan of the Unix scripts for Bash 4 constructs and GNU-only tool flags | None found outside the `$os == Linux` branches |

Not run:

- **Anything PowerShell.** There is no `pwsh` on this machine. Every finding in the Windows code is from reading and is marked so.
- `tests/native-f1.sh`: the local `algokey` 5.1.0 has no `pq` subcommand.
- The Docker, VM, system-timer and macOS suites.
- A live measurement of mainnet block-timestamp lag for M2. The public endpoint needs the fleet API token and the vault lookup returned "No logins found". M2 rests on timings recorded in `tests/results/` instead.

## Status of the previous audit's findings

| ID | Finding (short) | Status | Evidence |
|---|---|---|---|
| H1 | `goal` node killed when the job exits | Fixed | `KillMode=process` written by `install-scheduler.sh:59`; runtime guard `lib/install.sh:207-229`; `AbandonProcessGroup` in the plist; `tests/goal-timer.sh` |
| H2 | All nodes poll in the same second | Fixed | Five-minute timer with a fixed 290 s host offset; `--splay` for launchd (`updater.sh:296-307`); random start in `register.ps1:40`; on-chain stake calendar |
| M1 | Homebrew failure leaves the node stopped | Fixed | `lib/recovery.sh:147`; formula re-check before the stop (`updater.sh:545`) |
| M2 | Never-registered keys count as authorization | Fixed | Local vote and selection keys must equal the account's on-chain registration (`lib/ledger.sh:73-85`, `lib/windows.ps1:453-470`) |
| M3 | Debian unattended upgrades bypass the gate | Fixed | `lib/install.sh:148-156`, `lib/package-policy.sh` |
| M4 | No way back, fixed health window, nobody told | Partly | `health_timeout` is configurable and `rollback` exists. Failure notification is still a manual step (M10), and rollback has a new problem (M3 below) |
| M5 | One asset host, unauthenticated API | Fixed | `delivery_base` is a list; daily canary in `sources.yml`; rate limits reported (`lib/sources.sh:63`) |
| M6 | macOS and Windows documented but untested | Partly | Host runs are recorded in `tests/results/`. README line 74 still says macOS acceptance is pending (M9) |
| M7 | Protocol implemented twice | Partly | Pins and gate vectors are shared. The code is still duplicated, about 1,950 PowerShell lines, and differs again (M1, L3, L6) |
| L1–L4, L6–L8, L11 | Path checks, diagnostics, downloads, space, release.sh, tool checks, PID check, licence and version | Fixed | `updater.sh:128-131`, `:105-124`, `lib/install.sh:255-286`, `updater.sh:533`, `release.sh`, `updater.sh:170-179`, `lib/recovery.sh:6-26`, `LICENSE`, signed tag |
| L5 | A signature in the manifest makes archive hosts need a keyring | Open | `lib/install.sh:392` is unchanged in effect |
| L9 | Hand-written tar reader on Windows | Kept, with a reason in a comment (`lib/windows.ps1:563-564`); leftovers are swept. Not run in CI |
| L10 | Loose negative tests, no CI | Partly | CI and `tests/check.sh` exist. Loose assertions remain (M8) |
| L12 | Three contract decisions | Fixed | The contract was rewritten: no local state, 64 release boxes, events on every action |

## What holds up

- **The authorization predicate.** App ID, creator and both program hashes are pinned locally. Everything is read inside one ledger round, bracketed by status reads (`lib/ledger.sh:87-135`), and read again before the stop. The staged and fresh consent rows must be byte-identical (`updater.sh:541-554`).
- **Grants are checked at every poll, not only at booking.** A revoked or expired grant closes the gate even though the permit box still exists (`lib/booking.sh:78-89`).
- **The contracts are immutable in fact.** The registry accepts only `NoOp` and refuses rekeys (`registry.algo.ts:11`). The gate has no update or delete method and checks its own schema at creation. `contract/artifacts.py` rejects any inner transaction that is not a budget top-up or one of the two pinned registry reads, and CI rebuilds the programs from source and compares them with the committed pins.
- **Payment proof.** `proof.algo.ts` rebuilds the canonical PAY encoding from six integers and the two addresses, so a payment with a note, a group, a close-out, a lease or a rekey has a different transaction ID and cannot be proven. Leaf and inner hashes use different prefixes. Each escrow is single-use because settlement creates a box named after it (`registry.algo.ts:46`).
- **The stake calendar arithmetic.** I checked `allocate` and `refund` by hand: an hour's total cannot exceed 100,000 millionths, a stale ring row reads as empty, and a refund cannot hit a recycled row, because a row is only reused once its hour is in the past and past windows are never refunded.
- **Source policy.** Unchanged in principle and still strict: exact URL match, one hand-followed redirect into the delivery base, content addressing with a re-hash before every use. The PowerShell copy is at least as strict on each predicate that was compared.
- **Portability.** No Bash 4 construct and no GNU-only flag on a shared path. The macOS branches use the BSD forms.
- **Secrets.** The algod token and the telemetry token reach curl on stdin, never on a command line, and a test asserts this (`tests/telemetry.sh:67`). Telemetry sends phase, tag, git hash and target digest only, with a 2 s limit, and cannot fail a poll.
- **No test hooks in production code.** A search for `_TEST_` in `updater.*`, `lib/`, `examples/` and the installer is empty. Faults are injected by overriding functions.

## Findings

| ID | Severity | Finding | Evidence |
|---|---|---|---|
| M1 | Medium | Windows: no integrity check on the updater's own files; the task runs as SYSTEM | By reading |
| M2 | Medium | A booked window is missed when the newest block predates its start | By reading, plus recorded timings |
| M3 | Medium | Rollback is undone by the next poll while a booking without an end is live | By reading |
| M4 | Medium | Enrollment payment can stay locked until the grant expires; expiry is unbounded | By reading (contract and client) |
| M5 | Medium | Validators at or below 1% are outside the stake calendar | Documented design; decide before mainnet |
| M6 | Medium | Delegates build booking transactions by hand | Documents |
| M7 | Medium | Windows: the Docker probe can abort every poll when Docker is installed but not running | By reading; needs a host test |
| M8 | Medium | Tests: most negative cases pass on any failure; many suites and both QR encoders are outside CI | Read and run |
| M9 | Medium | Documents contradict the code in two places and say nothing about removal | Read |
| M10 | Medium | Failure notification is not installed, and the installer cannot refresh a changed unit | Read |
| L1–L20 | Low | See the table below | |

### M1. Windows: no integrity check on the updater's own files

On Unix, a root run verifies owner, mode and absence of symlinks for the script directory, the whitelist, the pins, every `lib/*.sh`, the configuration, the binary directory and the keyring (`updater.sh:128-131`, `:315-318`, `:470-472`). On Windows the only ACL checks are the state directory (`updater.ps1:169`) and the telemetry token (`lib/upgrader-events.ps1:23`). `examples/windows/register.ps1:13-14` checks the configuration and its directory only when `-Config` is omitted, and never checks the directory that holds `updater.ps1`. The task it registers runs as SYSTEM with highest privileges (`register.ps1:42`).

A directory created under `C:\` inherits Modify for Authenticated Users. An operator who copies the updater to `C:\nodely-updater` therefore gives every local account the ability to edit `lib\windows.ps1` (code execution as SYSTEM every five minutes) or `release-sources.json` (the file the README's main promise rests on). With an explicit `-Config` in a writable directory, the log beside it is also written and rotated as SYSTEM.

SCHEDULING.md line 70 recommends Program Files. Nothing enforces it.

Suggested change: port `trusted_path` to PowerShell as "owner is SYSTEM, Administrators or TrustedInstaller, and no write access for anyone else, on the file and every parent". Apply it in `updater.ps1` to the script directory, `lib\`, the whitelist, the pins and the configuration, and in `register.ps1` to `-Updater` and `-Config` unconditionally. `Test-PrivateDirectory` already has most of the logic.

### M2. A booked window is missed when the newest block predates its start

For a node above 1%, the contract assigns a five-minute window. The poll that sees the window within the next 300 seconds stages the release and sleeps until three seconds after the start (`updater.sh:543`). It then reads the chain again and requires both the local clock and the timestamp of the newest block to be at or after the start (`updater.sh:558`, `lib/booking.sh:124-130`). If not, it logs "Outside authorized start window" and exits 0.

A block's timestamp is the proposer's clock when the block was assembled, so the newest confirmed block is always a few seconds old. The repository's own recorded runs show the gap: in `tests/results/`, the 17 "Starting scheduled upgrade" lines from healthy nodes carry a log time that is 3 s (4 runs), 4 s (5 runs) or 5 s (8 runs) later than the ledger timestamp on the same line. The updater wakes at start + 3 s and spends well under two seconds in `layout` on a simple host, so the newest block will often have been proposed just before the window opened.

A miss is not final at once. The next poll starts 300 seconds after the first one started and no longer needs to sleep. It succeeds if it reaches the check before the window closes, which means the first poll must have started more than one staging time before the window opened. When the first poll started in the last seconds before the window, both attempts fail. The reservation is then lost, the hour stays charged, and the delegate must book again ("After a missed window, submit fresh consent").

I did not reproduce this on a private ledger. All recorded runs with visible timestamps are jitter starts, not booked windows. The one recorded booked run (`tests/results/linux-booking-2026-12-05.md`, the 6% validator) began activation 29 seconds into its window, which is consistent with a first-attempt miss but does not prove one.

For validators at or below 1% the same check applies to the jitter start. A miss there only delays the upgrade by one poll.

Suggested change: after the sleep, repeat `decision` every two seconds until the ledger timestamp reaches the start, for at most 60 seconds, before giving up. Add a test that books a real window on a private ledger and asserts the first poll performs the upgrade. The PowerShell side has the same structure (`updater.ps1:269-272`).

### M3. Rollback is undone by the next poll

`rollback` restores the previous executables, verifies the old build and clears the journal (`lib/recovery.sh:45-99`). Nothing records that the operator rejected the target. A booking for a validator at or below 1% has no end time and stays valid until its expiry round, up to 60,000 rounds (about 46 hours) after booking. At the next five-minute poll the gate is still open, the installed daemon differs from the target and the target version is higher, so the updater installs the release again (`updater.sh:506-510`).

OPERATIONS.md line 166 tells the operator to close the gate and suspend the scheduler first. An operator who rolls back because the new build is failing will not always read that first, and "close the gate" needs the delegate, who is a different party.

The PowerShell side behaves the same (`updater.ps1:204-208`).

Suggested change: have `rollback` write the rejected binding to `state_dir/declined` and have `decision` treat that exact binding as closed. A new approval or a new booking has a different binding and clears it. Print one line saying so.

### M4. Enrollment payment can stay locked until the grant expires

Three rules combine:

- The registry verifies the payment against a block commitment that the AVM exposes for about 1,000 rounds. The client says so itself: a funded escrow without a matching payment in that window ends with "Keep the request for refund to … after round …" (`lib/delegation.sh:246`, `:265-267`).
- The escrow can only be refunded after its expiry round (`contract/delegation/escrow.teal:76-99`).
- That expiry is the same number as the grant's expiry (`registry.algo.ts:27-28`, `:56`). The operator types it as a raw round number, and the only check is that it lies in the future (`lib/delegation.sh:325-328`).

So if the owner pays and the enrollment terminal is closed, or the node falls behind, for more than about 47 minutes, the 3.2813 ALGO stays in the escrow until the grant would have expired. With a one-year grant that is a year. The same holds for a payment with a note, a payment from the wrong account that happens to match nothing, and an exchange withdrawal. A native node needs one payment per participating account, so the amount multiplies.

This is a contract-level design decision and the registry is immutable.

Suggested change, before a mainnet deployment: give the escrow its own short settlement deadline (for example 2,000 rounds) separate from the grant expiry carried in the request. Until then, in the client: cap the expiry the wizard accepts (for example one year of rounds), show the approximate calendar date next to the round, and print the lock-up consequence before the "yes" prompt.

### M5. Validators at or below 1% are outside the stake calendar

The hourly cap of 10% applies to reservations above 1% (`calendar.algo.ts:35-36`). A smaller node gets "now plus 0 to 299 seconds" (`updater.algo.ts:263-267`) and is not counted anywhere. OPERATIONS.md line 110 says this plainly.

On mainnet almost every validator is below 1%, and their combined stake is large. A delegate that serves many of them and books them in one batch after an approval restarts all of them within the same five to ten minutes. If the release fails to start, that stake is offline together. The previous audit's H2 concern therefore remains for the long tail, moved from the timer to the delegate's behaviour.

This is a deliberate choice, and the contract cannot see completion. It should still be a conscious decision before mainnet, because the alternative needs contract code.

Suggested change: either count small nodes in a second, coarser calendar bucket (for example at most 5% of stake per five minutes across all small bookings), or widen the small-node jitter from five minutes to an hour. Without a contract change, write a pacing rule for delegates into OPERATIONS.md (for example no more than 2% of online stake booked per ten minutes) and build it into the booking tool proposed in M6.

### M6. Delegates build booking transactions by hand

OPERATIONS.md lines 112-116 describe `bookNative` and `bookReti` in prose: sort the raw 32-byte keys, concatenate grant IDs in the same order, attach the registry, every grant box, the release box, the permit box, the receipt, all member accounts and the calendar, and put a payment of the exact storage increase in front. The working example is a test script. There is no command that produces the call.

Every booking for every node goes through this path. A wrong byte order or a missing box reference fails safely on chain, but a wrong target digest or requested hour does not fail, and the instructions are long enough that mistakes are likely.

Suggested change: add a read-only `updater.sh booking-request NODE.json` (and the PowerShell twin) that prints the members, grant IDs, current consent ID, approved targets for this platform, the storage deposit and a ready `goal app method` group, or an unsigned transaction file for the delegate's signer. The node already computes all of it for `preview`. This is the `status` action the previous audit asked for.

### M7. Windows: the Docker probe can abort every poll

`lib/windows.ps1:838` runs `docker … ps -aq 2>$null` under `$ErrorActionPreference='Stop'` (`updater.ps1:9`). In Windows PowerShell 5.1, redirecting the error stream of a native command turns each stderr line into an error record, and `Stop` makes the first one terminating. The exit-code check on the next line is then never reached. The function runs for every action.

The likely trigger is Docker Desktop installed with its engine stopped, which is the normal state for a SYSTEM task when nobody is logged on. Every poll would then exit 1. The node keeps running but never updates.

This is from reading and from the known 5.1 behaviour; no test covers the function. It needs one run on a Windows host with Docker installed and stopped.

The Bash twin has a smaller problem in the same place: it lists containers and then inspects them (`lib/install.sh:21-26`), and a container removed in between fails the poll with "cannot inspect local Docker mounts". `tests/results/node-discovery-2026-12-07.md` records this as a test flake.

Suggested change: in PowerShell, run the probe through `Start-Process` with redirected files or wrap it in a local `$ErrorActionPreference='Continue'`. In Bash, tolerate a failed `inspect` by re-listing once.

### M8. Tests

All suites that I could run pass. The weaknesses are in what a pass proves.

- **Negative cases that pass on any failure.** `tests/sources.sh` uses its `refuse` helper 17 times and checks the message in four. `tests/package-policy.sh`, `tests/deb-service-scope.sh`, four cases in `tests/gates.sh` and four in `tests/discovery.sh` check the exit status only. The contract refusals in `tests/native-f1.sh:110`, `tests/bookings.sh:55` and `tests/delegation-registry.sh:146` accept any `logic eval error`, so a wrong box reference passes as the intended refusal.
- **Suites outside CI.** `tests/check.sh` and the workflow run the offline suites and four private-ledger suites. They do not run `booked-upgrade.sh`, `private-chain.sh` and the interruption and timer suites they drive, `five-minute-timer.sh`, `scheduled-ledger`, the package, VM and macOS suites, or `reti-pool.sh`. Those are the tests that cover the stop, swap and recovery path. They need hosts, so a nightly job on the testbox is the realistic place.
- **Both QR encoders are untested in CI.** `tests/payment-qr.py` passes here but nothing calls it, and nothing tests `lib/payment-qr.ps1`. A wrong QR sends money to an address the registry will not accept, so the owner would have to wait for the refund in M4.
- **PowerShell.** The Windows job runs `windows-logic.ps1` under 5.1. `windows-delegation.ps1` and `delegated-reader.ps1` never run. The tar reader runs only with `-Archive`, which CI does not pass, and has no negative cases. No test covers the `swapping` recovery phase, `Test-PrivateDirectory` or the Docker probe.
- **No macOS job**, although the README states Bash 3.2 and BSD tools as supported.
- `tests/check.sh` stops at the `pwsh` line on a machine without PowerShell, so the TEAL comparison after it never runs there. `tests/failures.sh:39` checks its message outside the loop it belongs to.

Suggested change: make `refuse` take a required message pattern. Decode the contract error (the assert comment or program counter) in the three ledger suites. Add `payment-qr.py`, a PowerShell QR vector test and the two delegation scripts to CI. Add a `macos-latest` job for the offline suites. Run the host suites nightly on the testbox and commit only the summary.

### M9. Documents

- SCHEDULING.md line 3 says "Delegated authorization is disabled pending registry support." Delegation is the only path in the code, and lines 13-15 of the same file describe it.
- README line 74 says "Native macOS acceptance is pending." TESTING.md and `tests/results/macos-arm64-2026-12-06.md` record six combinations passed on a physical Mac.
- No document says how to remove the scheduler on any platform.
- The systemd `OnFailure` paragraph sits under "Native Windows FUNC" (SCHEDULING.md line 97).
- In the README, `## License` comes before `### Preview an upgrade` and `### Nodely telemetry`, so both render as parts of the licence section.
- OPERATIONS.md line 204 describes the telemetry ingress as HTTP Basic and lines 206 and 212 require a bearer token. The section "Authorize away from the node" describes a wizard that runs on the node.
- The product is called "Nodely Updater" and "NodeUp" in the same documents, and "gate", "booking" and "permit" name the same on-chain object.

### M10. Failure notification and unit refresh

`install-scheduler.sh` writes no `OnFailure=`. The alert unit is an optional manual step and uses `wall`. Windows has no equivalent, and the launchd job logs to a file that is never rotated. The README still asks the operator to "configure monitoring for consecutive nonzero exits". A node that sits in a retained journal with its daemon stopped is exactly the case that needs a push.

The installer also refuses when an installed unit differs from the template (`install-scheduler.sh:63`), with no option to replace it. The upgrade instructions do not mention units, so the first updater release that changes the template will fail at this line on every existing host.

Suggested change: install the alert unit and the `OnFailure=` line by default, with a hook script path the operator can point at their own notifier. Write a small status file after each poll (time, exit code, phase, target) so any monitoring system can read it. Add `--replace` to the installer and an `uninstall` action on all three platforms.

### Low findings

| ID | Finding | Suggested change |
|---|---|---|
| L1 | Windows: `register.ps1:41` omits `-AllowStartIfOnBatteries -DontStopIfGoingOnBatteries`, which `register-wsl.ps1` sets. A power event during an apply kills the task after the service was stopped, and no poll starts on battery. From reading. | Add both switches. |
| L2 | An interrupted file swap followed by a reboot is stuck when the service auto-starts: both sides refuse with "node restarted during interrupted swap" (`lib/recovery.sh:142`, `lib/windows.ps1:687`). The backups are intact. | Stop the service and restore the backup set, as `rollback` already does. |
| L3 | PowerShell reads the two mainnet recovery endpoints one after the other (`lib/windows.ps1:526-535`); Bash reads them in parallel. The second is often a round ahead, so recovery fails more often on Windows. Fails closed. | Run both in parallel jobs, or retry more than four times. |
| L4 | PowerShell never sets `ServicePointManager.SecurityProtocol`. On a Server 2016-era 5.1 the default can exclude TLS 1.2. The daily live check runs PowerShell 7 on Ubuntu and cannot notice. | Add TLS 1.2 at start. Run the live check on `windows-2022` under 5.1. |
| L5 | PowerShell reads a relative config path against the process directory and hashes it against the PowerShell location (`lib/windows.ps1:7`, `:28`). | Resolve the path once at entry, as `updater.sh:316` does. |
| L6 | PowerShell has no installation-identity pin in the journal (Bash: `updater.sh:551`, `lib/recovery.sh:138`), and its rollback does not wait for the daemon to exit before swapping (`lib/windows.ps1:676-683`). | Port both. |
| L7 | The journal and the rollback set are bound to the SHA-256 of the whole config (`lib/recovery.sh:54`, `:135`). Enrollment rewrites the config to store grant IDs (`lib/delegation.sh:361-365`). A renewal between an upgrade and a rollback makes `rollback` refuse. `scheduler-preflight` neither takes the state lock nor checks for a journal before enrolling. | Hash only the operational fields, or keep grant IDs in a sidecar file. Refuse enrollment while a journal exists. |
| L8 | For DEB and RPM, a signature by a key that is not in the operator's `--keyring` falls back to a key downloaded from the vendor HTTPS URL (`lib/sources.sh:148-163`). The configured keyring is therefore not a pin. | Fall back only when no keyring was configured, or add `pin_keyring: true`. |
| L9 | As root, the `--log-file` path is opened and rotated without `trusted_path` (`updater.sh:308-312`). | Check the log directory like the config. |
| L10 | Release-channel downloads go to `$tmp` under `TMPDIR` with no resume and are then moved into the cache (`lib/sources.sh:40-44`). On hosts with a tmpfs `/tmp` that is 200 to 400 MiB of memory. | Download to the cache as a `.part` file like `fetch` does. |
| L11 | `check` reports "ready to apply" before the staged daemon's version banner is compared (`updater.sh:535-540`). `apply` runs the staged `algod -v` as the updater identity, which is root on package and system-service hosts, where algod itself runs unprivileged. | Do the banner check before the `check` exit. Run it through `runuser` as the data owner when root. |
| L12 | After "Outside authorized start window" the staged files stay in `state_dir/work` until the next authorized release (`updater.sh:558`). | Remove the work directory on that exit. |
| L13 | Interactive enrollment sends each participation address to `api.nf.domains` on mainnet (`lib/delegation.sh:272-277`, `lib/delegation.ps1:255`). No document mentions it. The README does disclose the same for the recovery endpoints. | Document it, or make it opt-in. |
| L14 | `release-sources.json:4` uses `mainnet-api.4160.nodely.dev`. Our standard public name is `mainnet-api.4160.nodely.io`, and telemetry already uses `.nodely.io`. This file is installed on every node and is deliberately hard to change afterwards. | Switch to `.nodely.io` before wide distribution. |
| L15 | Scope rules that will surprise operators and are not written down in one place. Réti: every pool assigned to the node slot must have keys registered that this node holds, or enrollment stops with "incomplete or multiple Réti assignments" (`lib/delegation.sh:193`). Native: the scope is the hash of all matched accounts, so one account added, removed or with an expired key voids every grant, and each new grant costs 3.28 ALGO. | State both in OPERATIONS.md. Warn in `preview` when a local key expires before a grant does. |
| L16 | Revocation needs the saved request file, an interactive terminal and a synchronized local node (`updater.sh:426-430`, `lib/delegation.sh:393`). An owner who wants to cut off a delegate while the node is down cannot do it with this tool. | Document a `goal`-only procedure, or let `revoke-delegation` run against any synchronized node. |
| L17 | `health_timeout` accepts up to 86,400 s (`updater.sh:373`) while the job is limited to 45 minutes. `After=network-online.target` has no matching `Wants=`. One job per host: unit names and the launchd label are fixed. | Reject a timeout above the job limit at preflight. Add `Wants=`. Document the one-job limit or template the names. |
| L18 | `lib/write-telemetry.sh:10` uses a lock directory with no stale detection; after a kill it reports "busy" until removed by hand. `--noproxy '*'` on the telemetry call means proxy-only hosts never report. | Store the PID in the lock and clear a dead one. Document the proxy point. |
| L19 | Housekeeping. `lib/lora-qr.json` is referenced by nothing. The script name `enable-nodely-telemery.sh` is misspelt in six places. Test variables use both `NODELY_TEST_` and `NODEUP_TEST_`. Workflow actions are pinned by tag, not by commit. Jobs have no `timeout-minutes`. `tests/*.sh` are not linted. CI downloads the 201 MiB tarball on every run. `release.sh` exits 4 without a message on a bad `--extend` file and does not check that the Homebrew commit is on the official branch. | Remove, rename with a compatibility link, pin, add timeouts and a cache. |
| L20 | Contract, to decide before a production deployment. (a) The booking receipt box and the calendar box are paid from the application account, not by the booker; only the permit box needs a deposit (`updater.algo.ts:237-247`, `:262`). A booking above 1% fails when the account has no spare balance. (b) Deposits are never returned: `cancel` deletes the box and the freed balance stays in the application. (c) `cancel` and `cancelReti` need a live grant (`updater.algo.ts:327`, `:343`), so after a revocation nobody can clear the stale permit or release a future calendar reservation. (d) On networks other than mainnet the Réti registry ID is whatever the creator supplied, and the client reads that registry's box layout by fixed offsets (`lib/booking.sh:45-49`). | (a) Charge the receipt in the same deposit, or document the float the account must hold. (b) Say so in OPERATIONS.md. (c) Let the grant owner cancel, or let anyone cancel once the grant is dead. (d) Document the trust in the registry and add a layout check to the daily canary. |

## Suggested order of work

**Before more Windows hosts are scheduled**

1. M1: trusted-path check in `updater.ps1` and `register.ps1`.
2. M7: test the Docker probe on a host with Docker installed and stopped; fix as needed.
3. L1 and L4: battery switches and TLS 1.2.

**Before delegates book real windows**

4. M2: wait for the ledger to reach the window start; add a private-ledger test of a booked window.
5. M3: remember a rolled-back binding.
6. M6: the `booking-request` command.
7. M10: failure notification installed by default, and `--replace` in the installer.

**Before the contracts are deployed on mainnet (or before the next app ID)**

8. M4: separate settlement deadline, or at least the client-side cap and warning.
9. M5: decide whether small nodes are counted.
10. L20: receipt funding, cancellation by the owner.
11. L14: the recovery endpoint name in the shipped whitelist.

**Next**

12. M8: required message in every refusal test, QR tests and delegation scripts in CI, macOS job, nightly host suites.
13. M9: the two wrong sentences, removal instructions, README heading order.
14. L2, L7, L8, L10, L11, L13, L15, L16.

**Later**

15. L3, L5, L6, L9, L12, L17, L18, L19, and the still-open L5 of the previous audit.

## Further suggestions

- **One status record per poll.** A JSON file in the state directory with time, exit code, phase, target, booking window and the reason for a refusal. `preview`, monitoring and support would all read the same thing, and the exit-code-only signal of M10 goes away.
- **Shared vectors for more than gates.** `tests/fixtures/gates.json` works well. The same approach fits the permit parser, the booking-window check, the grant record check and the QR payload, where the two implementations are still compared only by reading.
- **Reduce the duplicated surface on Windows.** About 1,950 lines of PowerShell mirror the Bash logic, and every audit so far has found drift. Every predicate that can be a jq-style data check over a fixture should have one. The rest should have a line-level parity checklist in TESTING.md that is ticked on each change.
- **A grant overview for owners.** `preview` shows the delegate and the grant IDs. Add the expiry as a date, the number of bookings the fee reserve still covers, and the exact revoke command, so that an owner can see what they have delegated without reading boxes.

## Appendix: recorded ledger lag used in M2

Source: `tests/results/*.txt`, lines "Starting scheduled upgrade at decision round N (ledger timestamp T)". Lag is the UTC log time of the line minus T. The log time is taken a fraction of a second after the block was read, so the lag at the moment of the check is at most the value shown.

| Lag | Runs |
|---|---|
| 3 s | 4 |
| 4 s | 5 |
| 5 s | 8 |
| 101 s, 111 s | 2 (stalled-node recovery cases, not relevant) |

All are private networks on the testbox. Mainnet rounds are about as long, so the lag should be similar. It was not measured there.
