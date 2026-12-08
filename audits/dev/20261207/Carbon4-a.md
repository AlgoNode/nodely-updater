# Nodely Updater (NodeUp) Security & Architecture Audit — `v0.5.0` (+ working tree)

- **Audit date:** 2026-12-08 (Europe/Warsaw)
- **Auditor:** Gemini 4 Carbon
- **Baseline commit:** `223fb72a4e8fbd4a4bbef1a9bb3e804dce0e8004` (`HEAD -> main`, tag `v0.5.0`)
- **Working-tree delta audited:** Uncommitted telemetry `uuid` (`GUID`) correlation changes across `OPERATIONS.md`, `lib/telemetry.sh`, `lib/upgrader-events.ps1`, `lib/windows.ps1`, `tests/configure.sh`, `tests/telemetry.sh`, and `tests/upgrader-events.ps1`

---

## 1. Executive Summary

NodeUp's core remote-authorization invariant **holds**: neither the on-chain governance roster, a compromised delegate, a manifest mirror, nor an RPC recovery endpoint can direct a validator host to download from an unlisted origin or install an unapproved, older, or non-stable binary. All on-chain reads are pinned by application ID, creator, and SHA-256 bytecode hashes, bracketed inside a single ledger round, and repeated immediately before stopping `algod`. Artifact provenance is independently corroborated against local repository rules (`release-sources.json`) and content-addressed SHA-256 digests re-verified before execution.

The primary risks reside in **host-side privilege boundaries on Windows**, **stake-calendar and window-opening timing assumptions**, **grant lifecycle / renewal workflows**, **local multi-user Denial-of-Service vectors**, **immutable smart-contract edge cases**, and **code-vs-documentation divergence**:

1. **H1 — Local privilege escalation on Windows (`SYSTEM` scheduled task without script/config/log ACL checks):** Unlike Unix (`trusted_path`), native Windows executes `updater.ps1` every five minutes as `NT AUTHORITY\SYSTEM` without verifying ownership, write ACLs, or parent reparse points on its own scripts, `release-sources.json`, `contract-pins.json`, `node.json` (when `-Config` is passed), or `-LogFile`. Installing outside `C:\Program Files` (e.g., `C:\nodely-updater`) grants `Authenticated Users` write access to files executed as `SYSTEM`.
2. **H2 — Booked 5-minute upgrade windows (>1% stake) are fragile against normal mainnet stake churn and block-timestamp lag:**
   - On-chain `allocate()` grants at most **0.1% relative stake headroom** (`weight + ceil(weight / 1000)`), measured at AVM's 320-round balance lookback. At poll/activation time (up to 24h later), the client compares live `.amount / current_online_stake` against `permit_weight`. If *other* mainnet validators totaling >0.1% of online stake (~1.5M ALGO on a 1.5B-staked network) go offline between booking and activation, `total / supply` exceeds `permit_weight` and the client silently ignores or aborts the booked window.
   - PowerShell already implements `Wait-StagedBooking` (`lib/booking.ps1:96-108`) to wait up to 60s for the newest block timestamp to reach `permit_start`, **but Bash (`updater.sh:542-557`) was never updated to match**: it sleeps to `start + 3s`, checks once, and exits `"Outside authorized start window"` whenever the latest block lags wall-clock by >3s.
3. **M1 — Grant renewal and delegate rotation fail when saved `.delegation-*.json` request files are retained as documented:** Enrollment derives a fixed filename `$config.delegation-<sha256(scope || owner_key)>.json` (independent of `delegate`, `expiry`, or `nonce`) and `OPERATIONS.md` instructs operators to keep it beside `node.json`. After a grant expires or is revoked (e.g., to rotate a compromised delegate), re-running `install-scheduler.sh` or `scheduler-preflight --onboard` auto-resumes the stale file without prompting and aborts.
4. **M2 — Unprivileged local Upgrade DoS (and multi-homed false refusals) via TCP port and process-name checks:** Both `verify_api_listener` (Unix) and `Get-NetTCPConnection` (Windows) require `algod` to own *every* listening socket on `$port` across all local IPs/interfaces rather than `$host:$port`. Any local user binding `[::1]:8080` or `127.0.0.2:8080` (or a LAN service on `<LAN_IP>:8080`) blocks all polls. Similarly, any local process setting `/proc/<pid>/comm` to `algod` aborts `check_installation_scope`.
5. **M3 — Immutable contract decisions needed before mainnet deployment:** Unsettled enrollment payments outside the ~1,000-round (~47-minute) block-commitment window stay locked in the escrow until the grant's unbounded `expiry` round; `cancel` / `cancelReti` require a live grant, making future calendar reservations un-cancellable and permit MBR unrecoverable after revocation or membership changes; `'b'` receipt boxes are paid by the application account and never pruned after normal upgrades; and `<= 1%` validators have no aggregate calendar cap.
6. **M4 — Passing `--keyring` disables vendor key-rotation fallback (contradicting `OPERATIONS.md`), while optional manifest signatures break default Windows FUNC and archive installs.**

---

## 2. Scope & Verification Performed

### Files Reviewed in Full
- **Smart contracts & build verification:** `contract/updater.algo.ts`, `contract/calendar.algo.ts`, `contract/delegation/registry.algo.ts`, `contract/delegation/proof.algo.ts`, `contract/delegation/escrow.teal`, `contract/artifacts.py`, `lib/contract-pins.json`, `lib/delegation-pins.json`.
- **Unix updater & libraries:** `updater.sh`, `dry-upgrade.sh`, `enable-nodely-telemery.sh`, `install-scheduler.sh`, `release.sh`, `release-sources.json`, `lib/booking.sh`, `lib/delegation.sh`, `lib/discovery.sh`, `lib/install.sh`, `lib/ledger.sh`, `lib/package-policy.sh`, `lib/payment-qr.awk`, `lib/preview.sh`, `lib/recovery.sh`, `lib/sources.sh`, `lib/telemetry.sh`, `lib/terminal.sh`, `lib/write-telemetry.sh`.
- **Windows PowerShell updater & libraries:** `updater.ps1`, `lib/windows.ps1`, `lib/booking.ps1`, `lib/delegation.ps1`, `lib/discovery.ps1`, `lib/payment-qr.ps1`, `lib/upgrader-events.ps1`.
- **Scheduler examples, CI workflows, tests & documentation:** `examples/systemd/*`, `examples/launchd/*`, `examples/windows/*`, `.github/workflows/check.yml`, `.github/workflows/sources.yml`, `tests/check.sh`, `tests/key-rotation.sh`, `tests/bookings.sh`, `tests/payment-qr.py`, `tests/windows-logic.ps1`, `README.md`, `OPERATIONS.md`, `SCHEDULING.md`, `SCENARIOS.md`, `TESTING.md`.

### Local Verification Results (Linux x86_64, Bash, `jq` 1.8.1, `shellcheck`, `puya-ts` 1.3.1 / `puya` 5.10.1, `goal` 5.1.0)

| Verification Step | Result |
|---|---|
| `cd contract && bun run build && python3 artifacts.py --check` | **Pass** — Rebuilt all TEAL/bytecode/ARC-56 outputs; inner-transaction AST guard and committed pins match byte-for-byte. |
| `goal clerk compile` on all 4 committed `.teal` programs | **Pass** — SHA-256 digests match `lib/contract-pins.json`, `lib/delegation-pins.json`, and hardcoded registry hashes in `contract/updater.algo.ts:58-59`. |
| `escrow.teal` assembly with `#pragma autosalt false` & 112-byte parameter | **Pass** — 291 bytes (`0d8070` prefix + 112-byte literal + `escrowBody` matching `contract/delegation/registry.algo.ts:6`). |
| `shellcheck -x` across 8 shell scripts (`updater.sh`, `dry-upgrade.sh`, `enable-nodely-telemery.sh`, `install-scheduler.sh`, `examples/launchd/register.sh`, `examples/windows/wsl-apply.sh`, `release.sh`, `lib/write-telemetry.sh`) | **Pass** — Zero warnings. |
| 12 offline Bash test suites (`telemetry`, `scheduler-tools`, `package-policy`, `deb-service-scope`, `failures`, `key-rotation`, `sources`, `discovery`, `configure`, `gates`, `enrollment-scope`, `delegation-proof-window`) | **Pass** — All assertions pass, including uncommitted `uuid` telemetry tests. |
| `python3 tests/payment-qr.py` (ZBar round-trip decode) | **Pass** — All 3 Pera URI payloads decode identically. |
| `systemd-analyze verify examples/systemd/nodely-updater.{service,timer}` | **Pass** — No errors or warnings on unit files. |
| PowerShell runtime execution (`pwsh`) | **Not run locally** (`pwsh` absent on audit host); all `.ps1` findings verified by static trace against Windows PowerShell 5.1 / .NET Framework semantics. |

---

## 3. What Holds Up Well

- **Immutable contract & inner-transaction discipline:** `Updater` has no `UpdateApplication` or `DeleteApplication` path, checks arity before ABI decoding (`contract/updater.algo.ts:30-43`), rejects `RekeyTo`, pins `DelegationRegistry` approval/clear hashes at creation, and pins the mainnet Réti registry ID (`2714516089`). `DelegationRegistry` permits only `OnComplete == NoOp` and `RekeyTo == ZeroAddress`. `contract/artifacts.py` statically verifies every `itxn_begin..itxn_submit` block in the generated TEAL.
- **Canonical historical payment proof:** `contract/delegation/proof.algo.ts` reconstructs canonical MessagePack `pay` bytes from validated integer/address primitives (`amt`, `fee`, `fv`, optional fixstr `gen`, `gh`, `lv`, `rcv`, `snd`, `type`), preventing note/group/lease/rekey/close-out malleability, and verifies domain-separated (`TX`, `TL`, `MA`) SHA-512/256 Merkle branches against `blkSha512_256TxnCommitment(round)`. Single-use consumption is enforced via `op.Box.create(d, size)` (`registry.algo.ts:46`).
- **Stake calendar ring-buffer safety:** `contract/calendar.algo.ts` uses 25 rows (`112` bytes each) tagged by `hour = unix_ts / 3600`, keeping partial start/end hours across a 24-hour horizon distinct (`100 % 25 != 124 % 25`). Stale ring slots read as `0` in `used()`, and `refund()` only executes when `start > Global.latestTimestamp`, preventing subtraction from recycled rows.
- **Round-consistent reads & pre-shutdown re-verification:** Ledger reads are bracketed by `/v2/status` round checks, grants are re-verified live on every poll (not just at booking time), and the post-staging check enforces byte-for-byte identity of consent receipts before stopping the service (`updater.sh:550-553`, `lib/booking.ps1:99-102`).
- **Credential & secret handling:** Local `algod` and telemetry tokens are passed via stdin (`curl --header @-`) or in-memory `HttpRequestMessage` headers with proxies and redirects disabled, never exposed in `argv`.

---

## 4. Detailed Findings & Recommendations

### Summary Table

| ID | Severity | Component | Title |
|---|---|---|---|
| **H1** | High | `updater.ps1`, `register.ps1` | Windows `SYSTEM` task lacks trusted-path / ACL checks on scripts, whitelist, config, and log |
| **H2** | High | `calendar.algo.ts`, `booking.sh`, `updater.sh` | Booked >1% windows fail on >0.1% network stake drops and block-timestamp lag in Bash |
| **M1** | Medium | `lib/delegation.sh`, `lib/delegation.ps1`, `lib/booking.*` | Retained `.delegation-*.json` files break grant renewal and delegate rotation after expiry/revocation |
| **M2** | Medium | `lib/install.sh`, `lib/windows.ps1` | Unprivileged local DoS (and multi-homed false refusals) in TCP listener and `comm` checks |
| **M3** | Medium | `contract/*` | Pre-mainnet immutable contract issues: unbounded escrow lock-up, orphaned reservations/MBR, small-node burst |
| **M4** | Medium | `lib/sources.sh`, `lib/install.sh`, `updater.ps1` | `--keyring` disables vendor key rotation (contradicting docs); manifest `.signature` breaks unsigned installs |
| **M5** | Medium | `lib/recovery.sh`, `lib/windows.ps1` | Operator `rollback` is undone on the next 5-minute poll while an open-ended booking remains valid |
| **M6** | Medium | `lib/telemetry.sh`, `lib/write-telemetry.sh`, `lib/windows.ps1` | Uncommitted telemetry `uuid` changes leave all-zero/malformed `GUID`s unrepaired and un-normalized |
| **M7** | Medium | `install-scheduler.sh`, `examples/launchd/*`, `examples/windows/*` | Scheduler registration gaps: `~/.config` rejection, macOS non-root `/var/log` failure, no `--replace`/`uninstall`, manual alerts |
| **M8** | Medium | `lib/windows.ps1`, `updater.ps1` | PowerShell 5.1 hazards: `docker.exe 2>$null` under `Stop`, TLS 1.2 default, unlocked `Start-Transcript`, relative `$Config` |
| **M9** | Medium | `OPERATIONS.md`, `tests/*`, `.github/workflows/*` | Missing booking-transaction builder for delegates and test/CI verification blind spots |
| **L1–L11** | Low | Various | Domain pin (`.nodely.dev`), `--log-file` race/symlinks, config-hash rollback invalidation, swap-reboot wedge, PS parity, WSL IPv6, etc. |

---

### H1. Windows `SYSTEM` Task Lacks Trusted-Path / ACL Enforcement on Scripts, Whitelist, Config, and Log

- **Locations:** `updater.ps1:63, 78, 169, 321-325`; `lib/windows.ps1:30-40`; `examples/windows/register.ps1:9-20, 39-42`.
- **Problem:** `register.ps1:42` registers the five-minute scheduled task as `SYSTEM` with `-RunLevel Highest`. On Unix, root runs enforce `trusted_path` (root ownership, no group/other write without sticky bit, no symlinks on every path component) across `$root`, `release-sources.json`, `contract-pins.json`, `updater.sh`, `lib/*.sh`, `$config`, `$bin`, `$nodekit`, and `$ring` (`updater.sh:128-131, 317, 470`). On Windows:
  1. `updater.ps1` checks `Test-PrivateDirectory` **only** on `$state` (`updater.ps1:169`) and `updater-events.token` (`lib/upgrader-events.ps1:23`). It never checks ACLs or parent directory reparse points on `$PSScriptRoot`, `lib\*.ps1`, `release-sources.json`, `lib\contract-pins.json`, `$Config`, `$cfg.binary_dir`, or `$cfg.release_keyring`.
  2. `register.ps1:13-14` calls `Test-PrivateDirectory` on `$Config` **only** when `-Config` is omitted, and never checks `-Updater` or its parent directories.
  3. `updater.ps1:321-325` rotates (`Move-Item -Force -LiteralPath $LogFile -Destination "$LogFile.1"`) and appends (`Start-Transcript -Append -Path $LogFile`) as `SYSTEM` without checking reparse points or directory ACLs.
  4. On Windows, any custom folder created at a drive root (e.g., `C:\nodely-updater`) inherits `Modify` (`(OI)(CI)(M)`) for `BUILTIN\Users` / `Authenticated Users`. Any local non-admin account can then modify `lib\windows.ps1` (arbitrary `SYSTEM` code execution within 5 minutes) or `release-sources.json` (bypassing the repository whitelist).
- **Recommendation:**
  - Introduce `Test-TrustedPath` in `lib/windows.ps1` verifying that the target and **every ancestor directory up to the volume root** have no `ReparsePoint` (except the explicitly validated `%ProgramData%\func` junction where applicable), are owned by `SYSTEM` (`S-1-5-18`), `Administrators` (`S-1-5-32-544`), or `TrustedInstaller` (`S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464`), and grant no write/modify/take-ownership/change-permissions rights to any other principal.
  - Call `Test-TrustedPath` unconditionally in `updater.ps1` (when running elevated / as `SYSTEM`) on `$PSScriptRoot`, all `lib\*.ps1`, `release-sources.json`, `lib\contract-pins.json`, `lib\delegation-pins.json`, `$Config`, `$cfg.binary_dir`, `$cfg.release_keyring`, and `(Split-Path $LogFile)`, as well as unconditionally in `register.ps1` for both `-Updater` and `-Config`.

---

### H2. Booked Five-Minute Windows (>1% Stake) Fail on Normal Mainnet Stake Churn and Block-Timestamp Lag

- **Locations:** `contract/updater.algo.ts:207-210`; `contract/calendar.algo.ts:56-58`; `lib/booking.sh:105-116, 124-130`; `lib/windows.ps1:483-496`; `updater.sh:541-557` vs. `lib/booking.ps1:96-108`.
- **Problem:** Validators above 1% online stake reserve a strict 5-minute `[start, start + 300)` window and consume irreversible capacity in the 10% hourly calendar once `start` passes. Two independent issues cause legitimate bookings to miss their window:
  1. **0.1% relative stake allowance vs. network `online-stake` fluctuations and 320-round AVM lookback:**
     - On-chain `Updater.weight()` sums `op.VoterParams.voterBalance` divided by `op.onlineStake()` (both evaluated by AVM at the protocol's 320-round balance lookback), and `allocate()` adds at most **0.1% relative headroom** (`withGrowth = weight + (weight + 999) / 1000`, e.g., `50,000 -> 50,050` millionths, or even `0` headroom when `100000 - total < withGrowth`).
     - At poll and pre-stop time (up to 24 hours later), both clients fetch live `/v2/accounts/$acct` `.amount` and live `/v2/ledger/supply` `online-stake`, rejecting the permit if `total / supply > permit_weight / 1,000,000` (`lib/booking.sh:116`, `lib/windows.ps1:495`).
     - If **unrelated validators totaling >0.1% of mainnet online stake** (~1.5M ALGO on a 1.5B ALGO staked network) go offline or rotate keys during the hours between booking and the reserved window, `supply` drops by >0.1%, raising the validator's live share above `permit_weight` even though the validator's own balance barely changed. Likewise, if the validator went online or received stake within 320 rounds before `bookNative`, live `.amount` already exceeds lookback `VoterBalance`. In both cases `verify_bookings` silently skips the booking (`No currently authorized release`) or aborts after staging (`authorization or installation changed during staging`).
  2. **Bash lacks `Wait-StagedBooking` (present in PowerShell):**
     - On Windows, `updater.ps1:268-270` sleeps until `$next` and calls `Wait-StagedBooking` (`lib/booking.ps1:96-108`), polling `Get-Decision` every 2s for up to 60s until the latest confirmed block timestamp `$fresh.time` reaches `$w.start`.
     - On Unix, `updater.sh:542-557` sleeps until `next - now + 3`, calls `decision` **once**, and immediately exits 0 (`"Outside authorized start window"`) if `ledger_time < start`. Because an Algorand block's timestamp reflects proposal time, `ledger_time` routinely trails host UTC by 3–5 seconds (13 of 17 healthy runs in `tests/results/` had 4–5s lag). If staging began near the start of the window, the next 5-minute poll arrives after `start + 300`, forfeiting the booking.
- **Recommendation:**
  - **Client + Contract stake check:** Before mainnet contract deployment, increase `withGrowth` in `contract/calendar.algo.ts:56` (e.g., 2%–5% relative cushion, `weight + (weight + 49) / 50`) or allow the client's `verify_bookings` check to apply a modest denominator tolerance (e.g., `1%–2%` relative slack on `permit_weight`, capped at `100,000` millionths) and log an explicit warning whenever a permit exists on-chain but is skipped due to stake growth.
  - **Port `Wait-StagedBooking` to Bash:** After `sleep $((next - now))` in `updater.sh:542`, loop `decision` every 2 seconds (up to 60 seconds) while `now >= start && now < end && ledger_time < start`, matching `lib/booking.ps1:96-108`. Add an automated test in `tests/bookings.sh` / `booked-upgrade.sh` asserting single-poll activation at a booked 5-minute boundary.

---

### M1. Retained `.delegation-*.json` Request Files Break Grant Renewal and Delegate Rotation

- **Locations:** `lib/delegation.sh:78-80, 240, 314-357`; `lib/delegation.ps1:90-92, 143, 294-330`; `lib/booking.sh:62-77`; `lib/booking.ps1:59-70`.
- **Problem:**
  1. `enroll_delegation` / `Start-DelegationEnrollment` stores each request at `$config.delegation-<sha256(scope || owner_key)>.json` — a path derived solely from `config`, `scope`, and `owner`, with no `nonce`, `delegate`, or `expiry` component. `OPERATIONS.md:81,85` tells operators to keep this file beside `node.json` (it is required later for `revoke-delegation`).
  2. When a grant **expires** or is **revoked** (for instance, immediately after revoking a compromised delegate `B1`), running `install-scheduler.sh` or `scheduler-preflight --onboard` to enroll a new grant checks `if [[ -e $metadata ]]` (`lib/delegation.sh:317`, `lib/delegation.ps1:295`). Because the old file is still present:
     - It does **not** prompt for a new delegate `B2` or new expiry round; it silently reloads the expired/revoked `delegate` and `expiry` (`"Resuming the saved public request ..."`).
     - If `old_expiry <= round_start`, it immediately aborts with `delegation expiry must be in the future` (`lib/delegation.sh:328`).
     - If `round_start < old_expiry` (early revocation), it skips funding (`existing` box is non-empty `...00`) and aborts in `watch_delegation` / `Wait-Enrollment` with `delegation is consumed, revoked or expired` (`lib/delegation.sh:240`, `lib/delegation.ps1:143`).
  3. On multi-account native nodes, line 314/294 checks `-e` only for the **first** participating account before prompting; if account 1's file was removed while account 2's old file remains, `prepare_delegation` fails `jq -e` parameter matching (`lib/delegation.sh:78-80`) with a generic `"cannot prepare or resume request"` error.
  4. Separately, `lib/booking.sh:62-64` and `lib/booking.ps1:59` discard any live on-chain permit (`state=''` / `$raw=''`) during `scheduler-preflight` whenever `node.json` has a non-empty `delegation_grants` array. If an operator or co-admin settled a new grant and booked on-chain without rewriting `node.json`, `updater.sh apply` succeeds while `updater.sh scheduler-preflight` fails.
- **Recommendation:**
  - Before auto-resuming `$metadata` in `enroll_delegation` / `Start-DelegationEnrollment`, inspect its on-chain escrow box and expiry: if the saved request is already settled and active (`status == 01 && expiry > round`), reuse it; if it is **expired** (`expiry <= round`) or **revoked** (`status == 00`), archive/rename it to `$metadata.archived-<round>` (preserving it for audit/refund) and prompt fresh for all subjects.
  - In `delegated_candidate` / `Get-DelegatedConsent` during `scheduler-preflight`, fall back to checking `$state` / `$raw` (the live on-chain permit) if `configured delegation_grants` are no longer live.

---

### M2. Unprivileged Local Upgrade DoS & Multi-Homed False Refusal in API Listener and Process Discovery Checks

- **Locations:** `lib/install.sh:84-99, 449-463`; `lib/windows.ps1:368-369`.
- **Problem:**
  1. **Interface-agnostic TCP port check:**
     - Linux (`lib/install.sh:453-457`) matches `substr($2, length($2)-3) == port` across `/proc/net/tcp` and `/proc/net/tcp6` and requires `$pid` (`algod`) to own **every** matching inode.
     - macOS (`lib/install.sh:460-461`) runs `lsof -nP -iTCP:"$port" -sTCP:LISTEN -Fp` across all interfaces and requires output `== "p$pid"`.
     - Windows (`lib/windows.ps1:368-369`) runs `Get-NetTCPConnection -State Listen -LocalPort $port` across all local addresses and requires `$owners.Count -eq 1`.
     - Because `algod` binds `127.0.0.1:8080` by default (not `[::1]:8080`, `127.0.0.2:8080`, or LAN IPs), **any unprivileged local user** on Linux, macOS, or Windows can bind `[::1]:<port>` or `127.0.0.2:<port>` and cause every 5-minute poll to fail with `API port ownership mismatch` / `Unexpected API listener`. Likewise, any host running an unrelated service on `<LAN_IP>:8080` (since `8080` is `algod`'s default port) fails `configure`, `check`, and `apply`.
  2. **Unprivileged `/proc/<pid>/comm` spoofing (`lib/install.sh:85-98`):** `check_installation_scope` scans `ps -A -o pid=,stat=,comm=` for `algod`. Any unprivileged local process renamed to `algod` (via `exec -a`, binary name, or `prctl(PR_SET_NAME)`) triggers `"another algod is running"` (when `installation_inventory` is unset) or `"cannot identify neighboring algod PID"` / `"unidentified or shared algod PID"` (when `installation_inventory` is set).
- **Recommendation:**
  - Filter listener checks to sockets that can actually receive traffic for `$host:$port`: match `$host` (`0100007F` for `127.0.0.1` in `/proc/net/tcp`, `00000000000000000000000001000000` for `[::1]` in `/proc/net/tcp6`) plus wildcard listeners (`00000000` / `[::]`). Verify `$pid` owns the exact-address listener (or wildcard listener when no exact-address listener exists). Apply the equivalent `-LocalAddress` filter in `lsof` (`-i4TCP@127.0.0.1:$port` + wildcard check) and `Get-NetTCPConnection`.
  - In `check_installation_scope`, ignore processes owned by unprivileged UIDs that neither hold an `algod.lock` file nor map `$bin/algod` (or a declared inventory binary), while keeping the strict `check_binary_users` inode check on `$bin/algod`.

---

### M3. Pre-Mainnet Immutable Smart-Contract Design Issues

- **Locations:** `contract/delegation/registry.algo.ts:27-28, 46-57`; `contract/delegation/escrow.teal:76-99`; `contract/updater.algo.ts:237-267, 322-347`; `contract/calendar.algo.ts:35-36`.
- **Problem:** Because both `Updater` and `DelegationRegistry` are immutable once deployed, four contract behaviors cannot be patched without deploying new app IDs, updating pins, and re-enrolling every validator:
  1. **Unbounded escrow lock-up after missed 47-minute proof window:** `provePayment` relies on `op.Block.blkSha512_256TxnCommitment(round)`, which AVM exposes for ~1,000 rounds (~47 minutes). However, `escrow.teal:77-82` gates `refund:` on `txn FirstValid > expiry`, where `expiry` is the **grant's** expiry round (`registry.algo.ts:27-28, 56`), with no maximum bound in the contract or enrollment CLI. If an enrollment terminal closes, the local node loses sync for >47 minutes after payment, or the user accidentally includes a payment note or funds from the wrong wallet, **3.2813 ALGO per account is locked until the grant itself expires** (e.g., 1+ years).
  2. **Orphaned future calendar reservations and trapped permit MBR:** `cancel` and `cancelReti` call `nativeGrants(..., Global.round)` / `requireGrant(..., Global.round)` (`updater.algo.ts:327, 343`), requiring an **active, unrevoked grant** from `Txn.sender` matching current node membership / Réti owner & pools. Once an owner revokes a grant (for example, to stop a compromised delegate who booked a future 9%-stake slot), or once Réti ownership/pools or native account membership changes, **nobody can cancel the future reservation in the 10% hourly stake calendar or delete the stale permit/receipt boxes**.
  3. **Permit deposit vs. advertised 12-Falcon-approval reserve & permanent `'b'` receipt boxes:**
     - `DelegationRegistry` (`registry.algo.ts:54-55`) funds delegate `B` with `minBalance (100,000) + reserve (3,108,000)` plus unused settlement fees (`<= 13,000`). However, `B`'s first booking must also pay the **permit box MBR deposit** (`108,500 + 12,800*(k-1)` microAlgos for `k` native accounts; `124,500` microAlgos for Réti), and every `cancel` deletes the permit box without returning MBR to `B`, forcing another deposit on the next booking. A fresh `B` funded solely by one grant cannot pay both the permit deposit and 12 full-budget Falcon calls (or ~25 `cancel`/re-book cycles).
     - Conversely, `'b'` receipt boxes (`22,500` microAlgos native, `16,100` microAlgos Réti) for >1% nodes are paid out of the `Updater` **application account** (`updater.algo.ts:262`), not `B`'s deposit, and are **never deleted** when an upgrade completes normally.
  4. **Validators `<= 1%` stake bypass the stake calendar:** `updater.algo.ts:263-267` assigns `Global.latestTimestamp + (hash % 300)` without recording any stake in `calendar.algo.ts`. On mainnet, the long tail of `<= 1%` validators holds substantial aggregate stake; a single delegate batch-booking many sub-1% nodes restarts all of them within 5–10 minutes.
- **Recommendation:**
  - **Escrow deadline:** Split `settlementExpiry` (e.g., `start + 2000` rounds, ~90 minutes) from `grantExpiry` in the 112-byte escrow parameter block (or encode `settlementExpiry` in `escrow.teal` and `grantExpiry` inside `request`), so unsettled payments become refundable within ~90 minutes while settled grants live until `grantExpiry`. Also add a client-side upper bound, human-readable estimated date, and lock-up warning before the `yes` prompt.
  - **Cancellation & box lifecycle:** Allow `cancel` / `cancelReti` by the validator owner (or permissionlessly once the referenced grant is revoked/expired or `permit.until < Global.round`), include the `'b'` receipt box MBR in `writePermit`'s deposit calculation (or document an explicit >=5–10 ALGO float requirement on `Updater`), and consider updating existing boxes on cancel (zeroing target) rather than deleting/re-charging MBR.
  - **Sub-1% pacing:** Either track sub-1% bookings in a rolling 5-minute aggregate bucket (e.g., max 2%–3% per 5-minute bucket) or enforce delegate batch-pacing in `OPERATIONS.md` and the booking CLI tool (see M9).

---

### M4. Configured `--keyring` Disables Key Rotation (Contradicting `OPERATIONS.md`), and Optional Manifest Signatures Break Default Archive/FUNC Installs

- **Locations:** `lib/sources.sh:145-168`; `lib/install.sh:379-398`; `updater.ps1:227-232`; `README.md:39`; `OPERATIONS.md:134-138`.
- **Problem:**
  1. **`--keyring` vs. `OPERATIONS.md:134` contradiction:** `OPERATIONS.md:134` states: *"The updater first tries the configured release keyring, then its private vendor-key cache. If the signer is missing, it fetches the key from the package-specific HTTPS URL in the installed `release-sources.json`..."* However, in `lib/sources.sh:148-153`:
     ```bash
     if [[ -n $ring ]]; then
         [[ $ring == /* && -f $ring && -r $ring ]] || die "trusted release keyring required"
         check_detached_key "$verifier" "$ring" "$signature" "$artifact" || die "release signature not verified by configured keyring"
         verified_ring=$ring
         return 0
     fi
     ```
     And identically in `lib/install.sh:380-383` (`stage_rpm_signer "$pkg" "$ring" || die ...`). Because `README.md:39`'s quick-start command passes `--keyring /etc/nodely-updater/algorand-release.gpg`, every DEB/RPM host configured per the README pins that static file and **will fail unattended upgrades whenever Algorand rotates its package signing key**, never reaching `vendor-keys` or `fetch_vendor_key`.
  2. **Optional manifest `.signature` breaks unsigned archive / Windows FUNC hosts:** `lib/install.sh:398` (`jq -e '.signature!=null' "$tmp/item"`) and `updater.ps1:227-228` (`if ($item.signature -or $cfg.require_signature)`) enforce detached signature verification whenever the manifest contains a `signature` object — **even when `require_signature` is false and no `release_keyring` or `gpgv` is installed** (which is the standard documented setup for Windows FUNC in `SCHEDULING.md:84` and Unix archive/Homebrew installs). If a release publisher ever includes a `.sig` in `release.sh` for Windows FUNC or archive tarballs, every existing host configured without `--keyring` will refuse the upgrade.
- **Recommendation:**
  - Decide explicitly whether `--keyring` is a **strict pin** (update `OPERATIONS.md:134` and remove `--keyring` from the DEB quick-start in `README.md:39` when automatic vendor key rotation is desired, or add `"pin_keyring": true/false`) or an **initial seed keyring** (on `check_detached_key` return code `2` [`NO_PUBKEY`] for DEB/RPM, fall through to `vendor-keys` and `$key_url` unless `pin_keyring` is set).
  - For non-package adapters (`archive`, `func`, `brew`) where `signing_keys` has no automatic vendor URL, verify `.signature` when `require_signature == true` **or** `release_keyring` is configured; if neither is configured, do not fail solely because the shared manifest includes an optional `.signature` metadata block (or require `gpgv` + keyring at `configure` time if signatures are intended to become mandatory).

---

### M5. Operator `rollback` Is Immediately Re-Upgraded on the Next Five-Minute Poll

- **Locations:** `lib/recovery.sh:45-99`; `lib/windows.ps1:649-663`; `updater.sh:507-519`; `updater.ps1:206-224`.
- **Problem:** Executing `updater.sh rollback` or `updater.ps1 rollback` restores the previous binary set from `state/previous`, verifies advancing rounds, and deletes `transaction.json`. It records no local rejection state. For any validator at or below 1% stake (`permit_end == 0`), the on-chain booking remains open until `until` (up to 60,000 rounds / ~46 hours). Within 5 minutes, the scheduled job runs `apply`, sees the open gate and `newver > oldver`, and **re-installs the exact release the operator just rolled back**. While `OPERATIONS.md:166` advises closing the gate and suspending the scheduler first, closing the gate requires the external delegate `B`, and during an incident an operator running `rollback` expects the rollback to stick.
- **Recommendation:**
  - On successful `rollback`, write the rejected `target` (or `binding`) to `state_dir/declined-release` and log a clear notice. In `apply` (after `decision`), if the active authorization matches `state_dir/declined-release`, log `"Skipping operator-declined release <target>; rebook/reapprove or remove state_dir/declined-release to allow"` and exit `0`. Automatically clear `declined-release` when a different `binding` / `target` is authorized.

---

### M6. Uncommitted Working-Tree Telemetry `uuid` Changes Do Not Repair Invalid/Zero `GUID`s or Normalize Case

- **Locations:** `lib/telemetry.sh:76-82`; `lib/write-telemetry.sh:14-20`; `lib/upgrader-events.ps1:24-31`; `lib/windows.ps1:739-765, 826`; `OPERATIONS.md:204, 210`.
- **Problem:** In the uncommitted working-tree diff adding `uuid` (`logging.config` `.GUID`) to upgrader telemetry payloads:
  1. `post_upgrade_event` (`lib/telemetry.sh:78-79`) and `Send-UpgradeEvent` (`lib/upgrader-events.ps1:26-27`) silently reject (`return 1` / `return $false`) any `logging.config` whose `.GUID` is missing, malformed, or `"00000000-0000-0000-0000-000000000000"`.
  2. However, when the operator runs `enable-nodely-telemery.sh` or `updater.ps1 telemetry`, `lib/write-telemetry.sh:20` checks `if (.GUID//"")==""` and `lib/windows.ps1:826` checks `if (!$v.GUID)`. Because `"00000000-0000-0000-0000-000000000000"` (or any malformed non-empty string) is non-empty and truthy in PowerShell, **running the telemetry helper fails to repair an all-zero or malformed `GUID`**, leaving updater heartbeats and lifecycle events permanently and silently disabled with no warning in `telemetry_status` / `Get-NodelyTelemetry`!
  3. Neither Bash nor PowerShell lowercases `uuid` (`ascii_downcase` / `.ToLowerInvariant()`) before sending (indeed `tests/upgrader-events.ps1:21` tests mixed-case `42bB`), risking downstream join mismatches if the receiver compares UUID strings case-sensitively against `algod`.
  4. `OPERATIONS.md:204` still reads *"The current ingress checks HTTP Basic authentication"* directly above lines 206–212 specifying `Authorization: Bearer <64-hex>`.
- **Recommendation:**
  - Update `lib/write-telemetry.sh:20` and `lib/windows.ps1:826` to regenerate `.GUID` whenever `.GUID` is not a valid non-zero UUID matching the exact regex enforced by `post_upgrade_event` / `Send-UpgradeEvent`, and surface `"invalid GUID"` in `telemetry_status` / `Get-NodelyTelemetry`.
  - Normalize `uuid` with `ascii_downcase` / `.ToLowerInvariant()` (or confirm tproxy canonicalizes UUID case on ingest), and update `OPERATIONS.md:204` to clarify historical `algod` Basic auth vs. the `/upgrader` Bearer token endpoint.

---

### M7. Scheduler Registration & Operational Lifecycle Gaps (systemd, launchd, Windows)

- **Locations:** `SCHEDULING.md:9, 66, 97`; `lib/discovery.sh:25, 130`; `install-scheduler.sh:31, 55-64`; `examples/launchd/register.sh:21, 27, 44-76`; `examples/launchd/org.nodely.updater.plist:31-32`; `examples/windows/register.ps1:42`.
- **Problem:**
  1. **`~/.config/nodely-updater` fails under root scheduler installers:** `SCHEDULING.md:9` advises saving profiles in `/etc/nodely-updater/` or `~/.config/nodely-updater/`. However, `install-scheduler.sh` and `examples/launchd/register.sh` require `EUID == 0`, where `select_node` (`lib/discovery.sh:130`) and line 31/27 call `trusted_path "$config"` (`owner == 0`). Profiles saved in a non-root archive or Homebrew user's `~/.config/nodely-updater/` are silently skipped by `select-node` and rejected if passed explicitly.
  2. **macOS `launchd` non-root log creation failure & missing `plutil` check:** When `$adapter == brew` or non-root `archive`+`goal`, `examples/launchd/register.sh:50` sets `UserName` to the non-root user while leaving `StandardOutPath` and `StandardErrorPath` at `/var/log/nodely-updater.log` (`org.nodely.updater.plist:31-32`). `register.sh` neither creates nor `chown`s `/var/log/nodely-updater.log` (and `/var/log` is `root:wheel 0755`), nor configures `newsyslog` rotation. In addition, `register.sh:21` checks `require_tools` without `plutil`, which is invoked at lines 38, 40, 50, 51, and 65.
  3. **No unit/task update path (`--replace`), no uninstall path, and manual-only failure alerts:** `install-scheduler.sh:63` and `examples/launchd/register.sh:75` die if an existing unit/plist differs, with no `--replace` option; `examples/windows/register.ps1:42` calls `Register-ScheduledTask` without `-Force`. Any future NodeUp release modifying unit templates will fail upgrade installation on every host. No platform provides an `uninstall` command or removal documentation, and `OnFailure=` alerting is not installed by default (leaving a node stuck in a retained journal with `algod` stopped silent unless external log monitoring was wired manually).
- **Recommendation:**
  - Clarify in `SCHEDULING.md:9` that system schedulers require root-owned profiles in `/etc/nodely-updater/` even when managing a user-owned archive/Homebrew installation (or allow `owner == data_uid` when the scheduled `User=`/`UserName` is that same non-root UID).
  - In `examples/launchd/register.sh`, add `plutil` to `require_tools`, pre-create `/var/log/nodely-updater.log` with mode `0600` owned by `$user` (or place the log inside a dedicated directory / pass `--log-file` so `updater.sh`'s 1 MiB rotator handles rotation).
  - Add `--replace` / `-Force` and `--uninstall` / `-Uninstall` across `install-scheduler.sh`, `examples/launchd/register.sh`, `examples/windows/register.ps1`, and `register-wsl.ps1`. Write an atomic `state_dir/last-poll.json` status summary (`timestamp`, `action`, `result`, `phase`, `target`, `error`) on every run and wire an optional `OnFailure=` hook by default on systemd.

---

### M8. Windows PowerShell 5.1 Runtime Hazards (`docker.exe`, TLS 1.2, `Start-Transcript`, Relative `$Config`)

- **Locations:** `lib/windows.ps1:7, 28, 44-50, 833-842`; `lib/delegation.ps1:255`; `updater.ps1:9, 63, 174, 274, 321-325`.
- **Problem:**
  1. **`docker.exe ... 2>$null` under `$ErrorActionPreference = 'Stop'` (`lib/windows.ps1:839`):** In Windows PowerShell 5.1 (unlike PowerShell 7.2+), redirecting stderr of a native executable (`2>$null`) produces `ErrorRecord` objects in the error pipeline; when `$ErrorActionPreference` is `'Stop'` (`updater.ps1:9`), the first stderr line written by `docker.exe` when the Docker Desktop engine is stopped throws a terminating `NativeCommandError` before `if ($LASTEXITCODE -ne 0)` is reached, aborting every poll on any host where Docker Desktop is installed not running. (On Unix, `lib/install.sh:21-26` also fails the poll if any ephemeral container disappears between `docker ps -aq` and `docker inspect`.)
  2. **Missing TLS 1.2 enforcement:** Neither `updater.ps1` nor `lib/windows.ps1` sets `[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12`, which affects `Invoke-RestMethod` (`lib/delegation.ps1:255`) and unhardened Windows Server 2016 / early .NET 4.x PowerShell 5.1 environments.
  3. **Unlocked log rotation before `$lock` (`updater.ps1:321-325` vs. `174`):** `Move-Item -Force -LiteralPath $LogFile -Destination "$LogFile.1"` and `Start-Transcript -Append -Path $LogFile` execute *before* `$lock = [IO.File]::Open((Join-Path $state 'lock'), ...)` at line 174. An overlapping manual `apply` or task invocation collides on the open transcript handle.
  4. **Inconsistent relative `$Config` resolution (`lib/windows.ps1:7, 28`):** `[IO.File]::ReadAllText($Config)` resolves relative paths against `[Environment]::CurrentDirectory`, whereas `Get-FileHash -LiteralPath $Config` (`Get-Sha`) resolves against PowerShell's session `$PWD`, which differ whenever `Set-Location` was used in the caller session.
- **Recommendation:**
  - Wrap `docker.exe` calls in `& { $ErrorActionPreference = 'Continue'; & $docker ... 2>$null }` (or `Start-Process`), and on Unix ignore or retry once if `docker inspect` fails due to a vanished container ID.
  - Enable `Tls12` (and `Tls13` when defined) at the top of `updater.ps1`.
  - Normalize `$Config = [IO.Path]::GetFullPath((Resolve-Path -LiteralPath $Config).ProviderPath)` once at entry, and defer log rotation until after the state lock is acquired (or write structured append logs instead of `Start-Transcript`).

---

### M9. Missing Delegate Booking Builder & Test / CI Coverage Blind Spots

- **Locations:** `OPERATIONS.md:112-117`; `tests/check.sh:16-22`; `tests/windows-logic.ps1:5`; `tests/sources.sh`; `tests/failures.sh:36-39`; `.github/workflows/check.yml`; `.github/workflows/sources.yml`.
- **Problem:**
  1. **Manual transaction construction for bookings:** Delegates must manually sort raw 32-byte public keys, align grant IDs, compute box names and exact byte-size MBR deposits, and pass all foreign apps, accounts, and boxes to `goal app method` (`OPERATIONS.md:112-117`). There is no read-only NodeUp subcommand to emit the node's exact booking parameters or unsigned transaction group.
  2. **Test & CI blind spots:**
     - `tests/check.sh:16` invokes `pwsh` unconditionally *before* lines 17–22 (`goal clerk compile` pin check), causing `check.sh` to abort before TEAL verification on Linux hosts without `pwsh`.
     - `tests/payment-qr.py` is never called by `tests/check.sh` or CI, and **`lib/payment-qr.ps1` has zero test coverage** anywhere in the repository (a QR encoding regression sends owner funds to an unprovable address, triggering M3's lock-up).
     - `tests/windows-logic.ps1:5` AST-parses 6 `.ps1` files, omitting `lib/delegation.ps1`, `lib/upgrader-events.ps1`, and `lib/payment-qr.ps1`.
     - `.github/workflows/check.yml` runs no macOS job (despite Bash 3.2 + BSD tooling claims), does not run `windows-delegation.ps1`, `delegated-reader.ps1`, or `-Archive` tar extraction on Windows, and `.github/workflows/sources.yml` runs `-LiveSources` under `pwsh` 7 on Ubuntu rather than Windows PowerShell 5.1.
     - Several negative tests accept *any* failure rather than asserting the intended refusal reason: `tests/failures.sh:36-39` runs `grep -q 'HTTPS mirrors'` **outside** its `for bad in ...` loop (checking only the final loop iteration!), `tests/sources.sh` `refuse()` rarely checks error messages, and `tests/bookings.sh:55` / `tests/native-f1.sh:110` match generic `logic eval error`.
- **Recommendation:**
  - Add a read-only `updater.sh booking-info <node.json>` (and PowerShell equivalent) outputting JSON / ready-to-run `goal` arguments (sorted `members`, `grants`, `consent`, current `cycle`, MBR deposit amount, and box references).
  - Add `lib/delegation.ps1`, `lib/upgrader-events.ps1`, and `lib/payment-qr.ps1` to `Parser::ParseFile` in `tests/windows-logic.ps1`; add cross-implementation QR matrix equality vectors comparing `payment-qr.awk` and `payment-qr.ps1`; run `payment-qr.py` (when `libzbar` is present) and `goal clerk compile` independently of `pwsh` in `tests/check.sh`; fix the loop scope at `tests/failures.sh:39`; require an expected message substring in `refuse()`/`deny()`; and add a `macos-latest` CI job plus Windows 5.1 delegation/QR tests.

---

### Low-Severity Findings (L1–L11)

| ID | Location | Finding | Recommendation |
|---|---|---|---|
| **L1** | `release-sources.json:4` | Ships `https://mainnet-api.4160.nodely.dev` instead of Nodely's standard production `.nodely.io` domain (`https://mainnet-api.4160.nodely.io`), while telemetry uses `tel.4160.nodely.io`. Because `release-sources.json` is locally pinned on every host, changing it later requires fleet-wide admin action. | Switch to `https://mainnet-api.4160.nodely.io` before broad distribution. |
| **L2** | `updater.sh:296-313` | `--log-file` is rotated (`mv -f "$logfile" "$logfile.1"`) and opened (`exec >> "$logfile"`) as `EUID` **before** acquiring `flock` and without `-L` symlink checks on `$logfile` / `$logfile.1` or directory ownership validation (note Ubuntu `/var/log` is `0775` `root:syslog`). Also, passing `--log-file` before `--splay` fails positional parsing. | Parse `--splay` and `--log-file` in a loop regardless of order; reject symlinks on `$logfile` and `$logfile.1`, verify parent directory is owned by `root`/`$EUID` (allowing `root:adm`/`root:syslog` only on `/var/log` with `O_NOFOLLOW` or dedicated `/var/log/nodely-updater/`), and rotate under lock. |
| **L3** | `lib/delegation.sh:360-365`, `lib/recovery.sh:54, 134`, `lib/windows.ps1:657, 665` | `enroll_delegation` rewrites `node.json` (`delegation_grants`, `reti_*`) without acquiring the state lock or checking for `transaction.json`. Because journals and `state/previous/plan` pin `sha256(config)` over the *entire* file, renewing a grant invalidates any retained rollback backup (`rollback configuration changed`). | Refuse enrollment when `transaction.json` exists, acquire the state lock if `state_dir` exists, and hash only operational config fields (`del(.delegation_grants)`) for journal/rollback binding. |
| **L4** | `lib/recovery.sh:141-144`, `lib/windows.ps1:687-691` | If power is lost mid-`swapping` and the OS auto-starts `algod` on boot before the updater timer fires, recovery permanently refuses with `"node restarted during interrupted swap; inspect journal"`, even though verified backups exist in `work/backup`. | Stop the service cleanly, verify no binary users remain, restore `work/backup`, transition to `stopping`, and run normal health verification. |
| **L5** | `lib/windows.ps1:526-550, 676`, `updater.ps1:274`, `examples/windows/register.ps1:41` | Windows parity gaps: (a) recovery queries the two mainnet RPCs sequentially rather than in parallel, increasing round-skew failures; (b) `transaction.json` omits an `installation_id` volume/file-ID pin; (c) `rollback-stopping` omits `$proc.WaitForExit(60000)` after `Set-NodeService stop`; (d) `register.ps1:41` omits `-AllowStartIfOnBatteries -DontStopIfGoingOnBatteries` (set in `register-wsl.ps1:41`). | Query both RPCs concurrently via `SendAsync` tasks, record directory object IDs in `transaction.json`, wait for `algod.exe` process exit during rollback stop, and add both battery flags to `register.ps1`. |
| **L6** | `examples/windows/wsl-apply.sh:19` | Hardcodes `http://127.0.0.1:$port/health`, whereas `updater.sh:331` and `lib/discovery.sh:58` support IPv6 loopback (`[::1]:$port`). An IPv6-only loopback daemon causes a 120-second timeout on every 5-minute WSL poll. | Derive `127.0.0.1` vs `[::1]` from `algod.net` (or `algod_url` in `$config`), matching `lib/discovery.sh:58`. |
| **L7** | `updater.sh:534-539, 557`, `updater.ps1:273` | On Unix, `check` exits `"ready to apply"` *before* checking the staged `algod -v` version banner (`updater.sh:534` vs. `updater.ps1:252-266` which checks it before `check` returns), and `apply` executes the staged `algod -v` as `root` on system installs. Also, exiting at `"Outside authorized start window"` leaves `state_dir/work` populated on disk. | Move the banner check above the `check` exit (running via `runuser -u nobody` or data owner when `EUID == 0`), and clean up `$work` when exiting outside the start window. |
| **L8** | `lib/sources.sh:40-44` | Direct `release_channel` downloads write to `$tmp/channel-download` (often RAM-backed `tmpfs` `/tmp`, ~200–400 MiB) without HTTP Range resume before moving into `$state/cache`, unlike `fetch()` and PowerShell's `Get-RepositoryBlob`. | Stream directly to `$state/cache/$digest.part` (or `$state/official-channel-v1/*.part`) on persistent storage. |
| **L9** | `lib/write-telemetry.sh:9-11`, `lib/telemetry.sh:83`, `lib/upgrader-events.ps1:43` | `.nodeup-telemetry.lock` has no stale-PID recovery (an interrupted run leaves telemetry setup permanently `"busy"`), and `--noproxy '*'` / `$localClient` (`UseProxy = $false`) on `tel.4160.nodely.io` silently drops telemetry on proxy-only hosts without documentation. | Write `$$` into the lock and clear dead locks, or use `flock` on Linux; document direct-egress requirement (or use proxy-aware client for external HTTPS telemetry). |
| **L10** | `lib/delegation.sh:274, 393`, `updater.sh:372, 426`, `examples/systemd/nodely-updater.service:9` | Operational & privacy sharp edges: (a) mainnet enrollment sends validator addresses to `https://api.nf.domains` without disclosure in docs; (b) `revoke-delegation` requires the local `algod` to be up and synced, preventing revocation from a dead host; (c) `health_timeout` allows up to `86400`s while systemd (`TimeoutStartSec=45min`) and Windows (`ExecutionTimeLimit 45m`) kill the worker at `2700`s. | Disclose or add `--no-nfd` for `api.nf.domains`; allow `revoke-delegation` / `refund-delegation` to accept `--algod-url` against any trusted synced node; cap `health_timeout` at `<= 2100`s (or validate against service timeout in `scheduler-preflight`). |
| **L11** | `README.md`, `SCHEDULING.md`, `contract/updater.algo.ts:33`, `.github/workflows/*`, repo root | Documentation & hygiene: `SCHEDULING.md:3` states *"Delegated authorization is disabled pending registry support"* (contradicting lines 13–15 and the codebase); `SCHEDULING.md:97` places systemd `OnFailure=` instructions under `## Native Windows FUNC`; `README.md:74` says *"Native macOS acceptance is pending"* (contradicting `TESTING.md:14`); `README.md:92` nests `### Preview an upgrade` and `### Nodely telemetry` under `## License`; `enable-nodely-telemery.sh` is misspelled; `lib/lora-qr.json` is unused; `updater.algo.ts:33` comment says `create` instead of `cancel`; GitHub Actions lack `timeout-minutes`, SHA pinning, and Algorand tarball caching. | Fix doc contradictions and heading hierarchy; add `enable-nodely-telemetry.sh` with a compatibility symlink/wrapper; remove `lib/lora-qr.json`; pin workflow actions by commit SHA, add `timeout-minutes`, and cache the verified 5.1.1 tools archive. |

---

## 5. Recommended Remediation Roadmap

### Phase 1 — Before Mainnet Contract Deployment (Immutable Bytecode & Shipped Whitelist)
1. **Separate escrow settlement deadline from grant expiry (M3a)** so unsettled/mis-sent payments are refundable after ~2,000 rounds instead of locking 3.28 ALGO for the life of the grant.
2. **Allow owner or post-revocation/post-expiry cancellation and charge `'b'` receipt MBR in booking deposits (M3b, M3c)** so revoked delegates cannot leave un-cancellable stake reservations or orphan MBR.
3. **Increase large-node stake growth tolerance (H2a)** from `0.1%` relative (`weight / 1000`) to `2%–5%` relative (or add client denominator tolerance) so routine mainnet `online-stake` fluctuations do not invalidate 24-hour bookings; decide whether sub-1% bookings should have a rolling 5-minute calendar cap (M3d).
4. **Update `release-sources.json:4` (L1)** from `mainnet-api.4160.nodely.dev` to `mainnet-api.4160.nodely.io`.

### Phase 2 — High-Priority Host Security & Availability Fixes
5. **Enforce `Test-TrustedPath` on Windows (`updater.ps1` and `register.ps1`) (H1)** and harden PowerShell 5.1 runtime behavior (`docker.exe` stderr under `Stop`, `Tls12`, post-lock log rotation, `$Config` path normalization, battery settings) (**M8, L5**).
6. **Port `Wait-StagedBooking` to Bash (`updater.sh`) (H2b)** and persist operator-declined targets across polls on `rollback` (**M5**).
7. **Fix grant renewal / delegate rotation when `.delegation-*.json` exists (M1)** and scope TCP listener / process checks to `$host:$port` (**M2**).
8. **Align `--keyring` rotation and optional `.signature` behavior between code and `OPERATIONS.md` (M4)**, and fix invalid/all-zero `.GUID` repair in the uncommitted telemetry changes (**M6**).

### Phase 3 — Tooling, Scheduler Lifecycle & CI Hardening
9. **Add `booking-info` / unsigned booking builder for delegates (M9a)** and `--replace` / `--uninstall` + `last-poll.json` status output across systemd, launchd, and Windows schedulers (**M7**).
10. **Close CI and test assertion gaps (M9b)**: decouple `goal clerk compile` from `pwsh` in `tests/check.sh`, add cross-platform QR tests covering `lib/payment-qr.ps1` and `tests/payment-qr.py`, parse all `.ps1` files, fix `tests/failures.sh:39`, add a `macos-latest` workflow job, and clean up documentation & repo hygiene (**L2–L11**).
