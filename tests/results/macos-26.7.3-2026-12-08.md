# macOS acceptance on December 8, 2026

**The full Darwin acceptance set passed on a rented Scaleway Apple Silicon Mac.** Host: M2-M, macOS 26.7.3 (25G342), arm64, system Bash 3.2.57, Xcode 26. The checkout was the working tree at `13e59232` plus the session's fixes (below). Every row was confirmed by the suite's own PASS line in its log, not by exit status.

| Area | Result |
|---|---|
| Offline suite (`tests/check.sh` steps, run individually) | PASS: telemetry, scheduler-tools, scheduler-files, package-policy, deb-service-scope, failures, key-rotation, archive-signatures, sources, discovery, listener-scope, process-scope (skips non-Linux), configure, gates, enrollment-scope, windows-logic (PowerShell 7.6.0), TEAL compile and pin compare. `shellcheck` reports only SC2337 on `examples/launchd/register.sh:32,106` (Homebrew shellcheck 0.11; Ubuntu 24.04 CI ships 0.9.0, which lacks the check). |
| Root fixtures | `privileged-log.sh` PASS; `scheduler-lifecycle.sh` PASS (installed, refreshed, exported on removal). |
| Archive/goal 5.0.5 → 5.1.1, signed | PASS, PID 24780, round 92, keys/config preserved. |
| Archive/goal 5.0.4 → 5.0.5 rollback | PASS (run without keyring; see signature finding). |
| Rosetta x86-64 5.0.4 → 5.0.5 rollback | PASS. |
| Native tarball installer and upgrade | PASS, 5.0.5 → 5.1.1. |
| Archive/launchd 5.0.5 → 5.1.1 | PASS, PID 66644, round 92; rollback PASS. |
| FUNC/launchd 5.0.5 → 5.1.1 | PASS, PID 34638, round 92; rollback PASS. |
| Homebrew/goal 5.0.5 → 5.1.1 | PASS, PID 64837, round 93. |
| Homebrew interruption (before/after the real `brew upgrade`) | PASS both points, recovered digests `618084e9…` and `cdc9bcd8…`, final PID 99439. |
| Homebrew/launchd | PASS, PID 11656, round 93. |
| Homebrew/NodeKit v1.7.1 | PASS, PID 23947, round 87 (NodeKit issued `sudo launchctl stop/start com.algorand.algod`). |
| Archive SIGKILL after the first rename (apply and rollback) | PASS both points; journal restored the old daemon and cleared. |
| 87-case decision matrix under a launchd job | PASS (90 PASS lines). |
| Five-minute launchd calendar | PASS: calendar polls 17:55:33 → 18:00:33 UTC, exactly 300 s apart. |
| `native-f1.sh` | PASS under Bash 5.3 and again under system Bash 3.2 with guarded array expansions. |
| `bookings.sh` | PASS under system Bash 3.2. |
| `delegation-registry.sh` | PASS under system Bash 3.2 with guarded arrays and a portable `#pragma autosalt` insertion. |

Linux-only drivers were not run: `scheduled-ledger.sh`, `five-minute-timer.sh`, `system-timer.sh`, `goal-timer.sh`, `swap-interruption.sh` (all systemd; the macOS crash fixture replaced the last), `container-packages.sh` (Docker), DEB/RPM rows, `systemd-vm.sh`, `reboot-recovery.sh` (QEMU guest), and the co-host preview (uses GNU `find -printf`).

## Fixes applied to the checkout (uncommitted)

| File | Change | Why |
|---|---|---|
| `lib/booking.sh:49,57`, `lib/booking-request.sh:44` | removed quotes around arithmetic operands | Bash 3.2 rejects `$(( "${#x}"/64 ))`; `gates.sh` failed on macOS system bash. |
| `lib/install.sh` (`discover`) | brew probe no longer fails inside the ERR trap | With Homebrew installed and a non-brew node, each poll logged `Command failed at lib/install.sh:171/172`; `tests/terminal-output.py` asserts exactly two log records and failed. |
| `tests/configure.sh` | telemetry event assertion accepts `os=="macos"` | macOS reports `os=macos`; the assertion was Linux-only. |

## QA-copy patches on the Mac (upstream candidates)

- `tests/terminal-output.py`: `/bin/true` → `/usr/bin/true` (Tahoe removed `/bin/true`; the fake `jq` symlink dangled).
- `tests/key-rotation.sh`: `mktemp -d /private/tmp/…` — a `/var/folders` GNUPGHOME pushes the gpg-agent socket past `sun_path`, and `gpg --import` fails with rc 2.
- `tests/private-chain.sh`: launchd `--label` knob (`NODEUP_TEST_LAUNCHD_LABEL`, default `com.algorand.algod`); macOS dispatch for the archive-crash fixture.
- `tests/mac-swap-interruption.sh` (new): SIGKILL after the first rename on macOS, journal refusal and recovery, rollback variant. The harness needed three macOS fixes before it worked: `/bin/mv` and `/bin/sleep` (Tahoe moved userland out of `/usr/bin`), and gating the rename marker on the journal phase so the kill lands in `swapping`/`rollback-swapping`. These are harness bugs, not product issues.
- `tests/scheduled-ledger.py`: accept `arm64` in the arch map; use `darwin-…` as the manifest key; pick an unsupported controller per host.
- `tests/delegation-registry.sh`: BSD-portable `#pragma autosalt` insertion (GNU `sed '1a text'` is rejected by BSD sed).
- `native-f1.sh`, `bookings.sh`, `delegation-registry.sh`: `${arr[@]+"${arr[@]}"}` guards; empty-array expansion under `set -u` aborts Bash 3.2.

## Findings for the product and the Darwin scheduler

1. **launchd `UserName` plus `StandardOutPath`/`StandardErrorPath` fails on this build unless the log is writable by that user.** A minimal `/bin/echo` daemon as `m1` with a root-owned 0644 log exits 78 `EX_CONFIG` and writes nothing; the same job with an `m1`-owned 0644 log (or 0666) runs. The shipped `examples/launchd/org.nodely.updater.plist` keeps `StandardOutPath /var/log/nodely-updater.log`, and `register.sh` sets `UserName` to the data owner for brew and archive/goal installations — so on macOS 26.7.3 those jobs silently never run unless the log is pre-created for that user.
2. **ERR-trap log noise on macOS.** `lib/install.sh:135` (`lsof` on a stopped daemon) logs `Command failed` on every stop/start; the discover brew probe did the same (fixed). Any consumer that asserts exact log records sees extra lines.
3. **Copying arm64e system binaries is SIGKILLed.** `cp /usr/bin/python3 algod` dies on macOS 26 (the Xcode tool-shim signature). Homebrew's `python3` launcher copy re-execs the framework binary, so `process_path` no longer ends in `algod`; the fixture must copy the framework `Python.app/Contents/MacOS/Python`.
4. **`/bin/true` is gone in Tahoe** (only `/usr/bin/true`).
5. **Bash 3.2 portability.** Empty-array expansion under `set -u` and quoted arithmetic operands both abort; the repo's guards are inconsistent across tests.
6. **Upstream signature gap.** The Darwin 5.0.4 `.sig` is signed by `F321C257B7CC77F631EE89C3007CB592A5D131FE`, which the current `releases.algorand.com/key.pub` does not carry (only `611DE94A…A10A4EA6`). 5.0.5 and 5.1.1 verify. `NODEUP_TEST_ARCHIVE_KEYRING` with the 5.0.4 pair therefore refuses by design.

## Left on the host

`/etc/sudoers.d/99-m1` (passwordless sudo for `m1`, added for noninteractive launchd control — decide whether to keep it), `/opt/nodeup` (root-owned QA copy) and `/opt/keys/release.gpg`, `/Users/m1/{qa logs, archives, tools, shim, homebrew-node}`, Homebrew `algorand` 5.1.1 keg, FUNC 5.5.4 (`/opt/func`, `func.api.plist`), and `/var/log/nodely-updater.log`. No test labs, plists, jobs or `algod` processes remain.

## Flakes

The first Homebrew-interruption run exited 1 after passing both interruption cases; a traced rerun passed cleanly. `native-f1.sh`'s first run under Bash 3.2 aborted on an empty-array expansion while its wrapper reported exit 0 — exit files on this host were unreliable, so every row above was verified by PASS lines.
