# NodeUp Smart Contract Security Audit Report (`carbon4`)

- **Date**: 2026-12-11
- **Target Repository**: `nodeup` (`HEAD` commit `3dc9a49` — *Fix audited gate scheduling and governance issues (B095)*, plus working-tree `contract/installer/` and `autoattest/tiers.py`)
- **Target Runtime**: Algorand Virtual Machine (AVM) v13 (`Updater`, `DelegationRegistry`), TEAL v10 (`escrow.teal`, `InstallerRegistry`)
- **Compiler Toolchain Verified**: `@algorandfoundation/algorand-typescript` `1.3.1`, `@algorandfoundation/puya-ts` `1.3.1`, `puya` `5.10.1`, `go-algorand` `goal`

---

## 1. Executive Summary & Scope

This report presents an independent security audit of the NodeUp Algorand smart contract suite and its off-chain transaction-building and verification boundaries. NodeUp coordinates consensus-safe, stake-paced `algod` upgrades across native and Réti-pooled Algorand validators without keeping signing authority for validator owner keys on the node host.

### 1.1 Audited Components

| Layer | Files Audited | Lines | Purpose |
|---|---|---:|---|
| **Gate & Scheduling (`Updater` format 3)** | `contract/updater.algo.ts`, `contract/calendar.algo.ts`, `contract/upgrade.algo.ts`, `contract/approval.teal`, `contract/clear.teal`, `contract/Updater.arc56.json` | 1,248 TS / 7,664 TEAL | Admin M-of-N governance, release proposals/holds/early attestations, 24h stake-weighted & small-node calendar, per-member start markers, automatic upgrade levels, timelocked upgrades |
| **Delegation (`DelegationRegistry` & `escrow.teal`)** | `contract/delegation/registry.algo.ts`, `contract/delegation/proof.algo.ts`, `contract/delegation/escrow.teal`, `contract/delegation/approval.teal`, `contract/delegation/clear.teal` | 153 TS / 99 + 1,579 TEAL | Keyless contract-account (`D`) enrollment & revocation settled via canonical MessagePack payment reconstruction and block-header SHA-512/256 Merkle inclusion proofs |
| **Installer Hash Pinning (`InstallerRegistry`)** | `contract/installer/approval.teal`, `contract/installer/clear.teal`, `contract/installer/request.sh`, `contract/installer/README.md` | 47 TEAL / 17 Bash | Immutable creator-multisig-gated box registry pinning `install.sh` and `install.ps1` SHA-256 hex digests atomically |
| **Build & Static Verification** | `contract/artifacts.py`, `contract/program-hash.sh`, `contract/package.json`, `lib/contract-pins.json`, `lib/delegation-pins.json` | 210 | Inner-transaction shape verifier, perfect-hash arity verifier, ARC-56 hand-logged event injector, SHA-256 & SHA-512/256 page-hash pinning |
| **Off-Chain Contract Clients** | `lib/ledger.sh`, `lib/delegation.sh`, `lib/delegation.ps1`, `lib/booking.sh`, `lib/booking.ps1`, `lib/booking-request.sh`, `lib/releases.sh`, `lib/windows.ps1`, `autoattest/autoattest.sh`, `autoattest/tiers.py` | ~4,600 | Box state readers, round-consistent gate polling, enrollment/revocation/refund CLI flows, unsigned group builders, automated attester & `bookAuto` keeper |

### 1.2 Reproducible Build & Program Budget Verification

All TypeScript and TEAL contracts were compiled clean from source and verified byte-for-byte against the committed TEAL and `lib/*-pins.json` digests:

| Contract | Compiler / Flags | Approval Size | Clear Size | Combined / Limit | Headroom | SHA-256 (`approval` / `clear`) | Upgrade Page Hash (`SHA-512/256`) |
|---|---|---:|---:|---:|---:|---|---|
| `Updater` (Gate) | `puya-ts 1.3.1 --optimization-level 2 --target-avm-version 13` | 8,158 B | 4 B | **8,162 / 8,192 B** (3 extra pages) | **30 B** | `c31f6eea...2e501d86` / `ebf590a0...c011de33` | `6cc4fde1...315e8ece` / `a4a060e1...48c0f17d9` |
| `DelegationRegistry` | `puya-ts 1.3.1 --target-avm-version 13` | 1,915 B | 4 B | **1,919 / 4,096 B** (1 extra page) | **2,177 B** | `1b7df547...31aa19fa` / `ebf590a0...c011de33` | `9f3f00df...4e5dce424` / `a4a060e1...48c0f17d9` |
| `InstallerRegistry` | `goal clerk compile` (TEAL v10) | 85 B | 3 B | **88 / 2,048 B** (0 extra pages) | **1,960 B** | `ea1df466...ab372bd4d` / `7718636f...45a403cd4` | N/A (immutable) |

> **Critical Engineering Constraint (`Updater` 30-Byte Ceiling)**: `Updater` sits 30 bytes below the AVM maximum 8,192-byte (`MaxExtraProgramPages = 3`) program limit. Every remediation recommended for `Updater` in this report was compiled with `puya-ts --optimization-level 2` to verify its exact byte impact and ensure deployability within 8,192 bytes.

### 1.3 Architectural Strengths

- **Zero Outbound Value Transfers from Gate**: `Updater` never emits payment or asset-transfer inner transactions (`artifacts.py:8-78` enforces that all inner transactions are `TypeEnum == 6` zero-fee `appl` calls restricted to opcode-budget `0x068101` self-deletes, `DelegationRegistry.bind`, `DelegationRegistry.grant`, and two read-only Réti registry getters). Even full contract compromise of `Updater` logic prior to an upgrade cannot drain validator stake, which never leaves validator participation accounts.
- **Dust-Donation Immunity in Keyless Settlement**: `DelegationRegistry.settle` validates the historical owner payment amount via block-header Merkle proof (`provePayment`) rather than checking `Account(d).balance`, and `escrow.teal` closes all remaining funds (`CloseRemainderTo == b`) rather than asserting an exact balance—preventing third-party 1-microAlgo dust transfers to `D` from grieving settlement.
- **Epoch-Bound Timelocked Upgradability**: Any admin roster change (`replaceAdmins`), guardian rotation (`rotateGuardian`), or delay hardening (`enableUpgradeDelay`) increments `epoch`, automatically invalidating pending `upg0`/`upg1`/`upg2` upgrade decisions approved under earlier keys or shorter delays.
- **Perfect-Hash Arity Guard**: `Updater.approvalProgram()` checks `Txn.numAppArgs` in O(1) (~25 opcodes) via `btoi(selector) % 6003 % 41` before ABI dispatch, verified exhaustively against `Updater.arc56.json` by `artifacts.py:check_arity_table`.

---

## 2. Summary of Findings

| ID | Severity | Component | Title |
|---|---|---|---|
| **C4-01** | **High** | `DelegationRegistry` (`proof.algo.ts`, `registry.algo.ts`, `escrow.teal`) & `lib/delegation.{sh,ps1}` | `DelegationRegistry.settle` Revocation Opcode Budget Exhaustion Permanently Bricks Funded Revocation Escrows at Common MainNet Block Sizes (`65–128` Txns), Compounded by Off-Chain `revoke-delegation` Stale-Request Lockout |
| **C4-02** | **Medium** | `Updater` (`updater.algo.ts`, `calendar.algo.ts`) & `autoattest/tiers.py` | Stake-Weighted `allocate()` Ignores Same-Hour `markStarts` Lockout (`charged`), Causing `bookAuto` and Default (`requested = 0`) Manual Bookings to Revert for Up to 55 Minutes After Any Opened Same-Hour Window |
| **C4-03** | **Medium** | `Updater` (`updater.algo.ts`) & `autoattest/tiers.py` | `attestRelease` Evaluates Manifest/Flags Disagreement Before Attester Generation, Allowing Lapsed-Generation Vouches to Permanently Block a Binary's Early Path |
| **C4-04** | **Medium** | `Updater` (`updater.algo.ts`, `calendar.algo.ts`) | Permissionless `bookAuto` Calendar Capacity Exhaustion After `pause`/`resume` Cycles or Across Historical Releases in the 64-Slot Release Table |
| **C4-05** | **Low** | `Updater` (`updater.algo.ts`, `approval.teal`) | `validateEncoding: 'unsafe-disabled'` Emits Malformed / Non-ARC-28-Compliant Event Logs When Minimal Integer Encodings Are Supplied |
| **C4-06** | **Low** | `Updater` (`updater.algo.ts`, `calendar.algo.ts`) | Pooled Gate Application Account Reserve Can Deplete Prepaid Validator `setLevel` Permit & Marker Deposits If Base Reserve Is Underfunded |
| **C4-07** | **Informational** | `Updater` (`updater.algo.ts`, `upgrade.algo.ts`) | `approveUpgrade` Does Not Bound `pages <= 3` On-Chain Before Advancing Governance Sequence |
| **C4-08** | **Informational** | `InstallerRegistry` (`installer/approval.teal`, `request.sh`) | `InstallerRegistry` Ties Authority Permanently to Static `CreatorAddress` and Defers Lowercase Hex Charset Validation to Clients |
| **C4-09** | **Informational** | `Updater` (`updater.algo.ts`) | Fresh `setLevel` Zero-Initialized History Byte Rejects Hypothetical `0.0.0` Binary-Only `bookAuto` in Cycle 0 |

---

## 3. Detailed Findings

---

### [C4-01] [High] `DelegationRegistry.settle` Revocation Opcode Budget Exhaustion Permanently Bricks Funded Revocation Escrows at Common MainNet Block Sizes (`65–128` Txns), Compounded by Off-Chain `revoke-delegation` Stale-Request Lockout

- **Locations**:
  - `contract/delegation/proof.algo.ts:39-45` (`provePayment`)
  - `contract/delegation/registry.algo.ts:63-80` (`DelegationRegistry.settle`)
  - `contract/delegation/escrow.teal:13-16`
  - `contract/delegation/approval.teal:1064-1370`
  - `lib/delegation.sh:565-582` (`manage_delegation`)
  - `lib/delegation.ps1:536-547` (`Invoke-DelegationManagement`)

#### Description & Root Cause

To settle an enrollment (`kind == 0`) or revocation (`kind == 1`), `escrow.teal` enforces an exact 3-transaction atomic group (`global GroupSize == 3`) where `gtxn 0` is a storage-deposit `pay`, `gtxn 1` is the `DelegationRegistry.settle` `appl` call, and `gtxn 2` is a `CloseRemainderTo` `pay`:

```teal
// contract/delegation/escrow.teal:13-16
global GroupSize
pushint 3
==
assert
```

Because `pay` transactions contribute **0** AVM application opcode budget, the entire settlement group starts with a fixed base budget of **700 opcodes** (from `gtxn 1` alone) and relies strictly on `budget(minimum)` inner transactions inside `DelegationRegistry.settle` to replenish budget. Furthermore, no external caller can append a dummy `appl` transaction to pool extra opcodes because `escrow.teal` rejects any `GroupSize != 3`.

Inside `provePayment` (`contract/delegation/proof.algo.ts:39-45`), the Merkle inclusion loop calls `budget(200)` at the start of each internal tree level `i = 1 .. L - 1` (where `L = branch.length / 32`, i.e., `1` `stibhash` + `L - 1` sibling hashes):

```ts
// contract/delegation/proof.algo.ts:39-45
for (const i of urange(1, branch.length / 32)) {
  budget(200)
  const sibling = op.extract(branch, i * 32, 32)
  const pair = (leaf & 1) === 0 ? current.concat(sibling) : sibling.concat(current)
  current = Bytes(op.sha512_256(Bytes('MA').concat(pair)))
  leaf = leaf >> 1
}
```

`budget(200)` (`calendar.algo.ts:4-8`) tops up **only when `Global.opcodeBudget < 210`**, meaning `budget(200)` returns without topping up whenever `Global.opcodeBudget >= 210` (leaving as few as `209` opcodes after `retsub`). However, there is **no `budget(...)` call after the Merkle loop** in `provePayment` or in `DelegationRegistry.settle`.

Tracing the exact compiled AVM v13 opcode cost in `contract/delegation/approval.teal` (`L1074..1370`) after the final `callsub budget` on iteration `i = L - 1`:

1. **Remainder of final Merkle iteration `i = L - 1`** (`approval.teal:1075-1117`, including `sha512_256` at cost `45`): **`71–73` opcodes** (`71` when `(leaf & 1) == 0`, `73` when `(leaf & 1) == 1`).
2. **Loop exit & `blk_txn_ commitments` root check** (`approval.teal:1067-1071, 1119-1127`): **`11` opcodes**.
3. **Post-proof settlement checks & `box_create(d, size)`** (`approval.teal:1130-1248` — `amount >= storage + fees`, `gtxn[0]` deposit validation, `gtxn[2]` close-out validation, `box_create`): **`89` opcodes**.
4. **Branch-specific storage & event emission**:
   - **Enrollment (`revoke == 0`, `approval.teal:1333-1370`)**: **`28` opcodes** -> Post-`budget(200)` tail = `73 + 11 + 89 + 28` = **`201` opcodes** (`<= 209`, surviving by an 8-opcode margin).
   - **Revocation (`revoke == 1`, `approval.teal:1249-1331`)**: **`64` opcodes** (inflated by reading/validating the 105-byte `grant` box, overwriting byte 104, and Puya's 22-opcode bounds-checked `substring3` expansion for `grant.slice(0, 32)` on `registry.algo.ts:78`) -> Post-`budget(200)` tail = `71..73 + 11 + 89 + 64` = **`235–237` opcodes** (`> 209`)!

Whenever `Global.opcodeBudget` entering the final `budget(200)` call lies in the window **`[210, 236]`**, `budget(200)` does **not** trigger an inner transaction, and `DelegationRegistry.settle` aborts inside the `if (revoke)` branch with **`dynamic cost budget exceeded`**.

Computing the exact pre-loop and per-iteration costs for standard MainNet/TestNet revocations (`genesisID` present such as `"mainnet-v1.0"`, `round > 65,536` [4-byte uint32 MessagePack `fv`/`lv`], `fee = 1,000` [2-byte uint16], `amount = 131,700` [4-byte uint32], empty note):
- Pre-loop cost up to `i = 1`: **`409` opcodes** (leaving `700 - 409 = 291` opcodes entering `i = 1`).
- Each Merkle iteration costs **`78` opcodes** for an even bit (`(leaf & 1) == 0`) or **`80` opcodes** for an odd bit (`(leaf & 1) == 1`).
- For **`L = 8`** (`treedepth = 7`, blocks containing **65 to 128 transactions**—a routine MainNet block size):
  - Iteration `i = 1`: `291 >= 210` (no top-up), consumes `78..80` -> `211..213`.
  - Iteration `i = 2`: if `i = 1` was even (`213 >= 210`), no top-up -> `133..135`; iteration `i = 3` tops up (`+689`) to `822..824`.
  - Iterations `i = 3, 4, 5, 6` consume `4 * (78..80) = 312..320` opcodes (plus iteration `2..6` depending on bit 0): for **half of all leaf positions** in a 65–128 transaction block (specifically whenever the number of even bits across levels `1..6` produces budget `210..236` at `i = 7`, e.g., `idx = 0` or any index with `0..3` even bits after a `i = 2` top-up: `213 + 689 - 5 * 78 - 301 = 211..219`), `Global.opcodeBudget` entering `i = 7` is **`211..219 >= 210`** (no top-up), leaving **`-18` to `-26` opcodes** at the end of `settle`!
  - The same failure window recurs at **`L = 16`** (`treedepth = 15`, 16,385–32,768 transactions).
  - Note why existing tests missed this: `tests/delegation-registry.sh:516-535` funds revocations in a 1-transaction dev-mode block (`L = 1`, `0` Merkle iterations), and `TEST_DELEGATION_PAYSET` (`delegation-registry.sh:442`) tests multi-transaction blocks only for `kind == 0` (enrollment), never `kind == 1` (revocation).

#### Off-Chain Compounding Defect (`lib/delegation.sh` & `lib/delegation.ps1`)

1. **1-Hour Emergency Revocation Lockout**: `manage_delegation` (`lib/delegation.sh:565-581`) and `Invoke-DelegationManagement` (`lib/delegation.ps1:536-546`) write the revocation request to the deterministic filename `revoke-<grant_key>.json`. Once the owner sends `131,700` microAlgos to that revocation escrow `D` and the funding payment lands in an affected block/leaf, `D` has a non-zero balance (`amount > 0`) and **cannot be settled by anyone** (because `escrow.teal` pins `GroupSize == 3`) and **cannot be refunded** until `FirstValid > settle_by` (`start + 1,200` rounds, ~55–60 minutes). Re-running `revoke-delegation` simply resumes watching the same bricked `revoke-<grant_key>.json`.
2. **Permanent Post-Expiry CLI Lockout**: Even *after* `settle_by` passes, unlike `enroll_delegation` (`lib/delegation.sh:482`, which archives expired enrollment files to `enrollment-<round>.json`), `prepare_delegation` / `New-EnrollmentRequest` **reuses `revoke-<grant_key>.json` verbatim whenever the file already exists**. Re-running `revoke-delegation` after `settle_by` permanently aborts with `insufficient rounds to fund and settle` or `settlement window ended` until the operator manually deletes or moves `revoke-<grant_key>.json`.

#### Impact

- An owner attempting emergency revocation of a compromised delegate key `B`—or attempting to exit delegation during the minimum 15-minute (`900s`) contract `upgrade` timelock window—can have their funded revocation escrow permanently bricked for the full ~1-hour `settle_by` window, leaving `B`'s grant active on-chain during the critical response window.
- Subsequent `revoke-delegation` CLI invocations remain permanently wedged on the stale `revoke-<grant_key>.json` file even after the window expires.

#### Remediation

1. **On-Chain (`contract/delegation/proof.algo.ts` & `registry.algo.ts`)**: `DelegationRegistry` has **2,177 bytes of free program space** (`1,919 / 4,096` bytes). Raise the loop threshold in `proof.algo.ts:40` from `budget(200)` to `budget(260)` (or add `budget(180)` immediately after the `for` loop in `provePayment`), and replace `grant.slice(0, 32)` on `registry.algo.ts:78` with `op.extract(grant, 0, 32)` (saving 19 opcodes):
   ```ts
   // contract/delegation/proof.algo.ts:39-46
   for (const i of urange(1, branch.length / 32)) {
     budget(260)
     const sibling = op.extract(branch, i * 32, 32)
     const pair = (leaf & 1) === 0 ? current.concat(sibling) : sibling.concat(current)
     current = Bytes(op.sha512_256(Bytes('MA').concat(pair)))
     leaf = leaf >> 1
   }
   budget(180)
   ```
   *(Note: Because `DelegationRegistry` is upgradable via `Updater` target `1` -> `DelegationRegistry.upgrade()`, this fix can be rolled out to deployed registries without changing the registry App ID or invalidating existing grants.)*
2. **Off-Chain (`lib/delegation.sh` & `lib/delegation.ps1`)**: In `manage_delegation` / `Invoke-DelegationManagement`, if an existing `revoke-<key>.json` has passed `settle_by` (or if its `watch_delegation` settlement simulation fails), archive it to `revoke-<key>-<start>.json` (warning the user to run `refund-delegation` on the archived file if funded) and generate a fresh revocation request with a new `start` round so emergency revocation can succeed immediately.

---

### [C4-02] [Medium] Stake-Weighted `allocate()` Ignores Same-Hour `markStarts` Lockout (`charged`), Causing `bookAuto` and Default (`requested = 0`) Manual Bookings to Revert for Up to 55 Minutes After Any Opened Same-Hour Window

- **Locations**:
  - `contract/calendar.algo.ts:40-91` (`allocate`)
  - `contract/updater.algo.ts:761-779` (`markStarts`), `803-810` (`book`), `979` (`bookAuto`)
  - `autoattest/tiers.py:669, 747-752` (`keeper`)

#### Description & Root Cause

Commit `3dc9a49` (`format = 3`) introduced per-member/per-node start markers (`m||account` for native validators, `m||permitKey` for Réti nodes) in `Updater.markStarts` to prevent subset-churn or cancel-rebook double-charging within the same UTC hour:

```ts
// contract/updater.algo.ts:770-777
if (exists) {
  const prior = op.extractUint64(old, 0)
  charged = op.extractUint64(old, 8)
  if (prior > Global.latestTimestamp) assert(prior === previous, 'member already booked')
  else if (prior !== 0) charged = prior / 3600
}
assert(start === 0 || start / 3600 > charged, 'member already charged this hour')
```

Once a scheduled window `prior` opens (`prior <= Global.latestTimestamp`), `charged` becomes `prior / 3600` (the UTC hour index `H`), and `markStarts` rejects any new booking whose `start / 3600 <= H`.

For **small validators** (`30,000 ALGO <= stake < 1%`), `allocateSmall` (`calendar.algo.ts:99`) begins searching at `let hour: uint64 = current + 1` when `requested === 0`, which naturally satisfies `start / 3600 >= H + 1 > charged`.

However, for **stake-weighted validators** (`1% <= stake <= 10%` of online stake—the primary high-stake validators governed by the 10% hourly stake cap), `allocate(weight, requested, growthReserveBps)` (`calendar.algo.ts:44-46`) begins searching at the **current UTC hour `H`** whenever `now` is in the first 55 minutes of the hour (`xx:00:00 .. xx:54:59` UTC):

```ts
// contract/calendar.algo.ts:43-46
const now = Global.latestTimestamp
const first: uint64 = now / 300 + 1
const last: uint64 = (now + 86400) / 300
let hour: uint64 = first / 12 // Equals current hour H for xx:00:00 .. xx:54:59!
```

Because `allocate` has no knowledge of the validator's `charged` hour in `m||...`, whenever `requested === 0` (*"first free window"*) and hour `H` still has free stake capacity (`total + weight <= 100,000`, e.g., a 2% validator leaves 7.9% free in hour `H`), `allocate` **always selects a 5-minute bucket inside the current hour `H`** (`start / 3600 == H`), writes the reservation into `calendar`, and returns `[start, charge]`. Immediately afterward on `updater.algo.ts:810`, `this.markStarts(...)` asserts `start / 3600 > charged` (`H > H`) and **reverts the entire transaction with `'member already charged this hour'`**.

#### Concrete Failure Scenarios (All Stake-Weighted Validators `>= 1%` Stake)

1. **`bookAuto` Has No `requested` Parameter (Complete 55-Minute Automation Blackout)**: `bookAuto` (`updater.algo.ts:979`) hardcodes `requested = 0`. Neither `autoattest/tiers.py` nor any other keeper can pass `requested = (H + 1) * 3600`. Consequently, if a stake-weighted validator's window opens at `H:00:00` (ending `H:05:00`), then for the remaining **50 minutes** until `H:55:00` UTC:
   - Automatic rebooking of a missed 5-minute window (`tries = 1..3`, `updater.algo.ts:959-965`) **always reverts**.
   - Same-cycle transition from an embargoed binary-only release to its newly disclosed public build (`GOVERNANCE.md:661`) **always reverts**.
   - Re-booking after admins approve a flag-corrected bundle (`GOVERNANCE.md:544`) or an urgent hotfix release **always reverts**.
   - In `autoattest/tiers.py:748-752`, `keeper()` simulates `bookAuto`, sees `'member already charged this hour'`, logs `keeper simulation declined`, and skips the validator.
2. **Default Manual Bookings (`updater.sh booking-request` without `--hour`)**: Manual bookings default to `requested = 0` (*"first available"*). Any stake-weighted delegate replacing an opened early booking (e.g., after an attester concern blocks the early release) or rebooking after a missed early-hour slot receives `'member already charged this hour'` unless they manually calculate and pass `--hour $(( (now/3600 + 1) * 3600 ))`.

#### Remediation (Respecting the 30-Byte `Updater` Program Budget)

When `requested === 0`, `allocate` must start at `max(first / 12, maxCharged + 1)` across the validator's marker boxes rather than selecting hour `<= maxCharged` and failing in `markStarts`:
- Pre-read the maximum `charged` hour (`last`) across `m||...` before calling `allocate`, and set `let hour: uint64 = first / 12 > last ? first / 12 : last + 1` when `requested === 0` (leaving explicit `requested != 0` requests for hour `H` to fail with `'member already charged this hour'` as intended).
- **Program Size Verification**: Compiling this two-phase `markStarts` + `allocate(..., last)` change under `puya-ts --optimization-level 2` adds **`+58` bytes** (`8,220` bytes vs the `8,192`-byte ceiling, `28` bytes over the current `30`-byte free headroom). To stay comfortably within `8,192` bytes, move one fixed-layout `emit(...)` call (such as `AutoBooked` or `GateCancelled`, which saves ~45–65 bytes of ARC-4 dynamic/tuple framing) into the existing `HAND_LOGGED` table in `contract/artifacts.py:101-105` alongside `Upgraded`, `GateOpened`, and `RetiGateOpened`.

---

### [C4-03] [Medium] `attestRelease` Evaluates Manifest/Flags Disagreement Before Attester Generation, Allowing Lapsed-Generation Vouches to Permanently Block a Binary's Early Path

- **Locations**:
  - `contract/updater.algo.ts:66, 424-438` (`attestRelease`)
  - `autoattest/tiers.py:517` (`vote`)

#### Description & Root Cause

Both the contract specification and governance documentation state that rotating the automated attester set via `setAutoAttesters` increments `this.attesters.value` (the attester generation) so that all prior vouches lapse and start fresh:
- `contract/updater.algo.ts:66`: `// Advances with every new set of automated attesters; older vouches lapse.`
- `docs/GOVERNANCE.md:592, 604`: *"A vouch of a newer generation clears the older bits and starts over."* / *"setAutoAttesters: New generation: every earlier vouch stops counting."*

However, in `Updater.attestRelease` (`contract/updater.algo.ts:428-436`), the contract checks whether `record[0..33]` (`manifest || flags`) disagrees with the incoming vouch **before** checking whether `record` belongs to the current `generation`:

```ts
// contract/updater.algo.ts:428-436
if (exists) {
  if (op.getByte(record, 34) !== 0) return
  // Attesters that disagree on the manifest or flags close the early path.
  if (!op.extract(record, 0, 33).equals(manifest.concat(flags.bytes))) {
    this.markEarly(target, blocked)
    return
  }
  if (op.extractUint64(record, 35) === generation) vouch = op.getByte(record, 33)
} else this.deposit(earlyRent)
```

In addition, `autoattest/tiers.py:517` mirrors this omission off-chain:
```python
# autoattest/tiers.py:517
if any(e and (e[34] or e[:33] != pkey[1:]) for e in records.values()):
    print("early path closed or conflicting", version)
    return
```

#### Impact

1. **Compromised or Misconfigured Attester Survives Rotation**: If a faulty or compromised automated attester in generation `g` vouches for a valid daemon binary `target` under an incorrect `(manifest, flags)` pair (for example, proposing/vouching with wrong `flags = 2` instead of `flags = 0` or `1`, or pairing `target` with an unreachable/malformed manifest) and the admin majority rotates the attester out via `setAutoAttesters` (advancing generation to `g + 1`), `record[0..33]` still holds generation `g`'s stale `manifest || flags`.
2. **Permanent Early-Path Brick**: In generation `g + 1`, `autoattest/tiers.py` refuses to vouch (`early path closed or conflicting`), and any direct `attestRelease` call by a generation `g + 1` attester for the corrected `(manifest, flags)` hits line 432 (`this.markEarly(target, blocked)`), **permanently closing `target`'s early release path for good** (`marks = 1`).

#### Remediation (Verified `+0` Bytes in `Updater`)

1. **On-Chain (`contract/updater.algo.ts:428-436`)**: Nest the `manifest || flags` disagreement check inside `if (op.extractUint64(record, 35) === generation)` so a newer generation overwrites stale `manifest || flags` and resets `vouch = 0` cleanly:
   ```ts
   if (exists) {
     if (op.getByte(record, 34) !== 0) return
     if (op.extractUint64(record, 35) === generation) {
       if (!op.extract(record, 0, 33).equals(manifest.concat(flags.bytes))) {
         this.markEarly(target, blocked)
         return
       }
       vouch = op.getByte(record, 33)
     }
   } else this.deposit(earlyRent)
   ```
   **Verified Byte Impact**: Compiling this exact change with `puya-ts --optimization-level 2` produces **`8,162 / 8,192` bytes (`+0` byte delta, 30 bytes free)**.
2. **Off-Chain (`autoattest/tiers.py:517`)**: Only treat `e[:33] != pkey[1:]` as conflicting when `number(e[35:]) == generation`:
   ```python
   if any(e and (e[34] or (number(e[35:]) == generation and e[:33] != pkey[1:])) for e in records.values()):
   ```

---

### [C4-04] [Medium] Permissionless `bookAuto` Calendar Capacity Exhaustion After `pause`/`resume` Cycles or Across Historical Releases in the 64-Slot Release Table

- **Locations**:
  - `contract/updater.algo.ts:921-923` (`setLevel`), `941-982` (`bookAuto`)
  - `contract/calendar.algo.ts:40-146` (`allocate`, `allocateSmall`)

#### Description & Root Cause

`Updater.bookAuto` is intentionally permissionless and requires **zero storage deposit** from the caller (permit, receipt, and marker rents were prepaid by the validator's delegate during `setLevel`). To prevent callers from repeatedly booking the same validator to exhaust the shared 24-hour calendar (`10%` online stake per hour; `15` small validators per hour), `bookAuto` enforces an ordering check against the validator's `l||key` level record (`updater.algo.ts:959-974`):

```ts
// contract/updater.algo.ts:969-973
assert(op.extract(record, 34, 32).equals(op.bzero(32)) ||
  BigUint(op.extract(record, 66, 32).concat(byte(flags & 4))) <
  BigUint(op.extract(booking, 32, 32).concat(byte(history & 4))), 'already booked or older')
assert(!booked || op.getByte(permit, 112) === 3 || op.extractUint64(permit, 104) !== this.cycle.value || this.finished(permit),
  'manual booking pending')
```

While commit `3dc9a49` closed same-version public-build ping-ponging (via `history & 4`) and same-hour cancel/rebook amplification (via `markStarts`), the contract has **no on-chain knowledge of a validator's currently installed `algod` version** and retains up to **64 approved release boxes (`t||target`)** simultaneously. Two structural calendar-stuffing surfaces remain open to any unprivileged account paying only minimum transaction fees (~3,000–15,000 microAlgos per call):

1. **Post-`pause`/`resume` Network-Wide Calendar Stuffing**:
   - Whenever the gate is paused and resumed, `this.cycle.value` advances by `+2` (`new_cycle = old_cycle + 2`).
   - Every auto-upgrading validator on the network (`level >= 1`) whose `l||key` record reflects the already-installed current release `V_curr` from `old_cycle` immediately satisfies `BigUint(V_curr || old_cycle || (flags & 4)) < BigUint(V_curr || new_cycle || (history & 4))`, even when `V_curr` was installed weeks earlier and no new release has been approved yet (or right before a post-incident release is approved).
   - Any unprivileged account can call `bookAuto(V_curr, ...)` for **every** auto-level validator on the network (locking 100% of auto-enrolled stake into the calendar), and once each 5-minute window opens (`start <= Global.latestTimestamp`, making the hourly charge non-refundable in `refund()`), rebook each validator **3 additional times** (`tries = 1, 2, 3`) across subsequent UTC hours—burning **4 validator-hours of calendar capacity per auto-enrolled validator** on a release those nodes already run (nodes simply log `Approved daemon already installed` and skip it, while the on-chain calendar hours remain full).
2. **Historical Release Stepping on Newly Enrolled or Platform-Switched Validators**:
   - `setLevel` initializes `last = op.bzero(65)` on first enrollment and resets `last = op.bzero(65)` whenever a validator changes `platform` (`updater.algo.ts:921-923`).
   - If historical releases `v_1 < v_2 < ... < v_k` remain in the 64-slot `t||target` table (note `GOVERNANCE.md` reserves `removeRelease` for bad builds because `removeRelease` emits `EarlyBlocked` and permanently closes `target`'s early path), any stranger can call `bookAuto(v_1)` on a newly enrolled validator that already runs `v_k`. Once `v_1`'s window opens in hour `H` (1 second into `start_1 <= Global.latestTimestamp`—notice line 972 `op.getByte(permit, 112) === 3` short-circuits `this.finished(permit)` when advancing to a different approval!), the caller can step through `v_1` rebooks and `v_2 .. v_k` across successive UTC hours (`start / 3600 > charged`), locking up to `4 * k` hours of phantom stake charges.

#### Impact

During the exact operational moment when calendar availability matters most—immediately after an emergency `pause` and `resume`—an unprivileged actor can cheaply saturate up to 4x the entire auto-enrolled validator stake across the 24-hour calendar using an already-installed release, causing legitimate manual and automatic bookings of the incoming fix to fail with `'calendar full'` or `'requested hour full'`.

#### Remediation

1. **Operational Governance Mitigation (Zero Contract Bytes)**:
   - Document in `docs/GOVERNANCE.md` that before executing `resume` after an emergency `pause` (if a replacement release is being prepared), admins should either approve the new release *before* or immediately upon resuming so the honest keeper (`autoattest/tiers.py`, which sorts newest critical/version first at lines 721–724) books the newest version first, and periodically prune superseded old versions from the 64-slot release table via `removeRelease` (since superseded old versions never need an early release path again).
2. **On-Chain Mitigation (Future Format Upgrade)**:
   - Allow `setLevel` to accept a minimum version floor (e.g., the validator's currently installed `major.minor.patch`, initializing `record[66..90]` to `minVersion` instead of `0.0.0`), preventing `bookAuto` from ever booking historical releases older than the version already running on the host when `setLevel` was signed.
   - Require `this.finished(permit)` on `updater.algo.ts:972` even when `op.getByte(permit, 112) === 3` (unless moving from binary-only to public build of the same version) so an opened automatic window must at least finish its 5-minute window before being overwritten.

---

### [C4-05] [Low] `validateEncoding: 'unsafe-disabled'` Emits Malformed / Non-ARC-28-Compliant Event Logs When Minimal Integer Encodings Are Supplied

- **Locations**:
  - `contract/updater.algo.ts:32-36, 214-252, 322-330, 508-518, 542-550, 578-587`
  - `contract/approval.teal:1375-1384, 1665-1673, 1869-1878, 2902-2911, 3228-3239, 3279-3290, 3323-3332, 3425-3442`

#### Description & Root Cause

To fit `Updater` within 3 extra program pages, 14 ABI methods use `@abimethod({ validateEncoding: 'unsafe-disabled' })` (`updater.algo.ts:32-36`), instructing Puya to omit canonical ARC-4 argument length assertions and decode `uint64` arguments with `btoi` (which accepts 0- to 8-byte big-endian slices).

Inside `majority(sequence, payload)`, `Updater` explicitly re-encodes integer arguments via `op.itob(...)` (`op.itob(sequence)`, `op.itob(ordinary)`, `op.itob(basisPoints)`, `op.itob(rounds)`, `op.itob(target)`), so non-8-byte integer arguments (e.g., 1-byte `0x05` instead of 8-byte `0x0000000000000005`) are accepted as valid votes and tally identically with canonical 8-byte votes.

However, when compiling `emit(...)` in **8 governance methods**—`setSmallPolicy`, `setGrowthReserve`, `withdrawVote`, `abstain`, `setHoldRounds`, `removeRelease`, `enableUpgradeDelay`, and `cancelUpgrade`—Puya's code generator assumes ARC-4 validation already verified `len(txna ApplicationArgs k) == 8` and **concatenates the raw unpadded `txna ApplicationArgs k` byte slice directly into the `log` payload** instead of `itob(val)`. For example, in `enableUpgradeDelay` (`contract/approval.teal:1618-1673`):

```teal
main_enableUpgradeDelay_route@23:
    txna ApplicationArgs 1       // raw bytes (0..8 bytes!)
    dup
    btoi                         // canonical uint64 for majority()
    ...
    pushbytes 0x76b180ea         // method "UpgradeDelayEnabled(uint64)"
    swap                         // swaps with raw unpadded txna ApplicationArgs 1!
    concat
    log                          // emits 4 + len(arg1) bytes instead of 12 bytes!
```

*(By contrast, `Vote` inside `majority()` and `Resumed` in `resume()` compute `itob` on internal `uint64` values and always emit valid fixed-length ARC-28 logs. Similarly, dynamic `byte[]` parameters in `bookNative`, `setLevel`, `bookAuto`, and `cancel` execute `extract 2 0` without checking the 2-byte big-endian ARC-4 length header, though downstream `sha256` / length / `delegateOf` checks still authenticate the extracted payload bytes.)*

#### Impact

An admin seat (or custom governance script/SDK submitting minimal byte encodings) casting a deciding vote on any of the 8 affected methods—or any single call to `withdrawVote` or `abstain`—causes the contract to succeed and mutate state while emitting a truncated, non-ARC-28-compliant event log that fails strict ARC-28/ARC-56 ABI event decoders and off-chain audit indexers.

#### Remediation

- Standard `goal app method` calls always ABI-encode `uint64` arguments to 8 bytes, so standard operator workflows are unaffected.
- In a future upgrade where byte budget permits (or by converting those 8 events to `log(selector.concat(op.itob(sequence))...)` via `HAND_LOGGED` in `artifacts.py`), serialize `op.itob(...)` canonical 8-byte integers rather than raw `ApplicationArgs` slices. Off-chain indexers parsing these 8 events should defensively tolerate or reject `< expected` payload lengths.

---

### [C4-06] [Low] Pooled Gate Application Account Reserve Can Deplete Prepaid Validator `setLevel` Permit & Marker Deposits If Base Reserve Is Underfunded

- **Locations**:
  - `contract/updater.algo.ts:497-503` (`approveRelease`), `513-515` (`removeRelease`), `740-744` (`permitRent`), `787-791` (`book`), `924-932` (`setLevel`)
  - `contract/calendar.algo.ts:53, 107` (`op.Box.create(key, rows * rowSize)`)

#### Description & Root Cause

When a validator delegate enrolls in automatic upgrades via `setLevel` prior to making any manual booking (`!paid`, i.e., `b||key` does not exist yet), `setLevel` collects both `level_rent` (for `l||key`) and `permitRent` (for `key`, `b||key`, and `m||...` markers), creating `l||key` and `b||key` immediately while leaving the prepaid MBR for `key` and `m||...` (`108,900 + 54,900 * N` microAlgos for native; `134,500` microAlgos for Réti) **unallocated inside the Gate's single pooled `CurrentApplicationAddress` balance** until the validator's first booking (`updater.algo.ts:927-932`). Similarly, `cancelBooking` deletes `key` (`op.Box.delete(key)`), releasing `key`'s MBR back into the pooled Gate balance for future bookings.

At the same time, three governance/scheduling operations allocate boxes funded directly from the Gate's pooled `CurrentApplicationAddress` balance without a caller deposit:
1. `calendar` box creation on the first scheduled booking (`2500 + 400 * (8 + 3200)` = **`1,285,700` microAlgos**).
2. Up to 64 `t||target` release boxes created by `approveRelease` (`64 * (2500 + 400 * (33 + 97))` = **`3,488,000` microAlgos**).
3. *(Note: `removeRelease` deletes a `54,500`-microAlgo `t||target` box before `markEarly` creates at most a `32,900`-microAlgo `e||target` box, yielding a net `-21,600` microAlgo MBR decrease—so `removeRelease` alone cannot increase peak MBR beyond the 64-release ceiling unless `e||target` boxes accumulate across multiple approve/remove cycles!)*

Wait—observe item (3) carefully: **`e||target` early boxes (`32,900` microAlgos each) are NEVER deleted** (`GOVERNANCE.md:579`). Every `approveRelease` -> `removeRelease` cycle on a *new* binary that had no prior attester/hold/proposal-paid `e||target` box leaves behind a permanent **app-funded** `32,900`-microAlgo `e||target` box! Across `K` historical removals of un-vouched releases, app-funded `e||target` boxes permanently consume `32,900 * K` microAlgos from the Gate's free reserve!

#### Impact

If the Gate application account's unencumbered base balance falls below the app-funded MBR demand (`100,000` base + `1,285,700` `calendar` + `3,488,000` active releases + `32,900 * K` app-funded `removeRelease` early records = **`4,873,700 + 32,900 * K` microAlgos**), `approveRelease`, `removeRelease`, or `calendar` creation silently borrows from validators' prepaid `setLevel` / cancelled-permit deposits. Later, when `bookAuto` (or an unpaid manual booking) attempts to recreate `key` and `m||...` for the last validators, the AVM rejects `box_put` due to insufficient application account minimum balance.

#### Remediation

- Fund the Gate application account at deployment with at least **10 ALGO (`10,000,000` microAlgos)**—covering `4,873,700` microAlgos of peak `calendar` + 64 `t||target` boxes plus buffer for >150 historical app-funded `removeRelease` early blocks—and monitor `amount - min-balance >= 5,000,000` microAlgos in operational health checks (e.g., inside `autoattest` health/keeper passes).

---

### [C4-07] [Informational] `approveUpgrade` Does Not Bound `pages <= 3` On-Chain Before Advancing Governance Sequence

- **Location**: `contract/updater.algo.ts:560-576` (`approveUpgrade`)

#### Description & Impact

In `approveUpgrade`, when `target` is `0` (Gate) or `1` (DelegationRegistry), lines 568–569 validate `format.asUint64() !== 0` and `uints.asUint64() + slices.asUint64() <= 64`, relying on the AVM consensus protocol (`MaxExtraProgramPages = 3`) to bound `pages` (`// The protocol bounds the pages`). If the admin majority mistakenly votes for `pages > 3`, `approveUpgrade` succeeds, increments `sequence`, and writes an unexecutable `upg0`/`upg1` record that cannot be applied once `wait` elapses and must be cleared with another majority vote (`cancelUpgrade` or a replacement `approveUpgrade`).

#### Remediation

Verify `EXTRA_PAGES <= 3` (`0..3`) in off-chain admin upgrade scripts / checklists (`docs/GOVERNANCE.md`), or add `assert(pages.asUint64() <= 3)` if byte budget opens in a future Gate version.

---

### [C4-08] [Informational] `InstallerRegistry` Ties Authority Permanently to Static `CreatorAddress` and Defers Lowercase Hex Charset Validation to Clients

- **Locations**:
  - `contract/installer/approval.teal:14-17, 37-45`
  - `contract/installer/request.sh:12-15`
  - `contract/installer/README.md:3, 17, 27`

#### Description & Impact

The immutable TEAL v10 installer hash registry (`contract/installer/approval.teal`) is clean, minimal (85 bytes approval, 3 bytes clear), and properly blocks all non-`NoOp` `OnCompletion` actions (`UpdateApplication`, `DeleteApplication`, `OptIn`, `CloseOut`) as well as `RekeyTo != ZeroAddress`. Two design properties merit explicit operational awareness:
1. **Static `CreatorAddress` Multisig vs. `Updater` Roster Rotation**: Authorization checks `txn Sender == global CreatorAddress`, and `README.md:3` mandates keeping the creator multisig unrekeyed. Consequently, rotating admin seats on `Updater` (`replaceAdmins`) does **not** rotate authority over `InstallerRegistry`; rotating installer signers requires deploying a new `InstallerRegistry` application and updating the pinned App ID in a signed site release.
2. **Length-Only On-Chain Digest Check**: `pin` checks `len == 64` without validating `[0-9a-f]{64}` on-chain (`// Clients require a lowercase hex digest. Malformed values stop installation.`). `request.sh:13` enforces `^[a-f0-9]{64}$` when generating `approval.txn`; signers must always verify both 64-byte lowercase hex arguments via `goal clerk inspect` before co-signing, as an uppercase or non-hex 64-byte string would cause bootstrap verifiers to fail closed until re-approved.
3. **Exact MBR Verification**: Account base (`100,000`) + `"install.sh"` (`2500 + 400 * (10 + 64) = 32,100`) + `"install.ps1"` (`2500 + 400 * (11 + 64) = 32,500`) = **`164,600` microAlgos** (`<= 165,000` documented minimum in `README.md:17`).

---

### [C4-09] [Informational] Fresh `setLevel` Zero-Initialized History Byte Rejects Hypothetical `0.0.0` Binary-Only `bookAuto` in Cycle 0

- **Location**: `contract/updater.algo.ts:921, 969-971`

#### Description

A newly created `l||key` box initializes `last` (bytes `34..99`) to 65 zero bytes (`approvalId = 0`, `version = 0.0.0`, `cycle = 0`, `history = 0`). On the very first `bookAuto`, line 969 short-circuits via `op.extract(record, 34, 32).equals(op.bzero(32))` (`approvalId == 0`), allowing any initial release (including `0.0.0` binary-only in cycle 0!). Only if a hypothetical `t||target` had `TxID == 0` (impossible on Algorand) or after a platform-kept state with non-zero `approvalId` at `0.0.0` would `0.0.0` collide. Because production Algorand daemon versions are `>= 4.x / 5.x`, this boundary is purely informational and completely benign.

---

## 4. Subsystem & Invariant Verification Matrix

Every core security invariant across the contract suite was independently checked against AVM v13 semantics:

| Subsystem / Invariant | Verification Result | Notes & Proof Summary |
|---|---|---|
| **Global State Schema Bound (`Updater`: `44` byte slices, `17` uints)** | **Verified Sound** | Simultaneous maximum byte slices: `3` fixed (`guardian`, `consent`, `seen`) + `11` (`a` seats) + `11` (`v` ballots) + `11` (`h` hold pointers; `setRoster` deletes `h\|\|old` for removed seats and shrinks `a_i`/`v_i`) + `5` (`u` auto-attesters) + `3` (`upg0`, `upg1`, `upg2`) = **`44` byte slices**. Simultaneous uints = **`17`** (`ordinary`, `hourLimit`, `threshold`, `growthBps`, `seats`, `sequence`, `cycle`, `releases`, `delegation`, `registry`, `holdRounds`, `format`, `wait`, `epoch`, `renounced`, `early`, `attesters`). Cannot overflow schema under any sequence of roster growths/shrinks. |
| **Box MBR Exactness (`Updater`, `DelegationRegistry`, `InstallerRegistry`)** | **Verified Exact** | Every caller-paid deposit formula matches AVM `2500 + 400 * (len(name) + len(value))` to the exact microAlgo: `earlyRent` (`e\|\|32B`, 43B val) = `32,900`; `hold` (`H\|\|32B`, 40B val) = `31,700` (+`16,000` per 40B resize, capped at 32 entries = 1,280B); `proposeRelease` (`p\|\|33B`, `24 + 40*M` val) = `2500 + 400*(58 + 40*M)`; `permitRent` = `key` + `b\|\|key` + `N * 22,100` (`m\|\|32B`, 16B val) for native or `16,100` (`m\|\|17B`, 16B val) for Réti; `setLevel` (`l\|\|key`, `99 + 32*N` val) = `2500 + 400*(len(lkey) + 99 + 32*N)`; `DelegationRegistry` grant (`32B`, 105B val) = `57,300`, revocation (`32B`, 9B val) = `18,900`. |
| **Governance Ballot Domain Separation & Reject Veto Math** | **Verified Sound** | Ballots hash `selector(4) \|\| itob(sequence)(8) \|\| canonical_payload` with SHA-256 (`32` bytes), while `reject` stores `'-' \|\| sha256(approveRelease_selector \|\| itob(sequence) \|\| target \|\| manifest \|\| flags)` (`33` bytes—impossible to collide with any 32-byte positive ballot). When `seats < 5` (`seats == 3`), `rejects` is zeroed so 1 seat cannot deadlock a 3-seat board; for `seats >= 5`, passing requires `votes > floor(seats / 2) + rejects`. `pause()` advances both `cycle` and `sequence`, invalidating in-flight votes. |
| **Admin / Auto-Attester Role Disjointness (`checkAttesters`)** | **Verified Sound** | `checkAttesters()` runs on both `setAutoAttesters` and `replaceAdmins`, enforcing non-zero addresses, pairwise uniqueness across `u0..u4`, and strict disjointness from `a0..a_{seats-1}`, guaranteeing every configured `early <= keys.length` threshold is mathematically reachable. |
| **Calendar 25-Row Circular Buffer & Small-Node Pigeonhole Proof** | **Verified Sound** | 24h horizon spans at most 25 distinct UTC hours (`current .. current + 24`), which never alias modulo `25` (`(H + 24) % 25 != H % 25`). Stake arithmetic (`mulw(amount, 1_000_000)` / `divmodw(..., supply)`) cannot overflow 128 bits and rounds individual reservations up (`remainder > 0 ? +1 : 0`). In `allocateSmall`, for every `1 <= ordinary <= 60`, each interval `[s/ordinary, (s+1)/ordinary)` has width `1/ordinary > 1/2^k` (for `ordinary <= 2^k < 2*ordinary`) and thus contains a dyadic `part/divisions`, visiting all `ordinary` distinct minutes `floor(60 * s / ordinary)`. Since `popcount(mask) == count < ordinary`, at least one candidate minute is always unbooked in `mask` across arbitrary mid-hour `setSmallPolicy` changes. |
| **Delegation Canonical MessagePack & Block Merkle Proof (`provePayment`)** | **Verified Sound** | `integer()` enforces minimal canonical Algorand MessagePack integer widths (`<128` fixint, `<256` `0xcc`, `<65536` `0xcd`, `<2^32` `0xce`, `>=2^32` `0xcf`), strict lexicographic field order (`amt`, `fee`, `fv`, `gen`, `gh`, `lv`, `note`, `rcv`, `snd`, `type`), absence of `rekey`/`close`, `len(note) <= 32` (`fixstr` `0xa0..0xbf` or omitted), `SHA-512/256("TX" \|\| txn)` + `SHA-512/256("STIB" \|\| txid \|\| stibhash)` leaf hashing, `"MA"` internal node domain prefix, `leaf >> (L-1) == 0` out-of-range index rejection, and `round` within `[Global.round - 1000, Global.round)` via `op.Block.blkTxnCommitments(round)`. |
| **Escrow LogicSig (`escrow.teal`) & `escrowBody` Reconstruction** | **Verified Sound** | Compiled `escrow.teal` matches `0x0d8070 \|\| params(112) \|\| escrowBody` byte-for-byte. Every dangerous transaction header field is constrained on both paths (`RekeyTo == ZeroAddress`, `Lease == ZeroBytes`, `FirstValid`/`LastValid` bounds, `Fee` caps `<= 16 * minTxnFee` on settlement and `== minTxnFee` on expiry refund, exact `ApplicationID == registry` and `ApplicationArgs(0) == settle` selector + `ApplicationArgs(1) == params`, `CloseRemainderTo == b` on settle and `CloseRemainderTo == a` with `FirstValid > expiry` on refund). Single-use box creation (`box_create(d, size)`) permanently blocks replay if `D` is ever re-funded. |
| **Updater <-> DelegationRegistry Single-Gate Binding & Scope Isolation** | **Verified Sound** | `Updater.create` rejects `delegation == 0`, verifies `DelegationRegistry` approval SHA-256 and clear bytecode on-chain, and atomically calls `bind` (`itxn`), locking `DelegationRegistry.gate` once (`assert(this.gate.value === 0)`). Scopes hash `"NodeUp/v1" \|\| itob(gateAppId) \|\| validatorKey...`, preventing cross-gate, cross-roster, or cross-Réti-pool grant replay. |
| **Off-Chain Pinning, Round Consistency & Signature Hardening** | **Verified Sound** | `lib/ledger.sh` and `lib/windows.ps1` verify Gate and DelegationRegistry program hashes against `contract-pins.json` / `delegation-pins.json`, bracket multi-REST reads with `/v2/status` round equality checks (`retry`), enforce strict `30,000` online ALGO and `growthBps` stake drift checks at activation, verify pinned Algorand GPG keyrings (checking non-user-writable ACLs on Windows and `--no-options` isolated `gpg`/`gpgv` homedirs), and never store owner or delegate private keys on the validator node. |
