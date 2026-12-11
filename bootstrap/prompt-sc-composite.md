# Build the Algorand NodeUp Smart Contracts

Implement the complete on-chain system of **NodeUp** from scratch in a fresh directory: two stateful Algorand applications (**Gate** and **DelegationRegistry**), one parameterized one-time **GrantEscrow** LogicSig template, build/hash tooling, comprehensive tests against a real private Algorand ledger, and technical documentation.

This document is the complete specification. You are working autonomously without interactive Q&A:
- Where this specification states a number, bound, role constraint, or invariant, treat it as a hard requirement.
- Where a mechanism, method signature, or compact binary layout is left open, choose a clean design that fits the bytecode and AVM resource budgets, record your rationale in `DECISIONS.md`, and keep moving.
- Do **not** search for, inspect, or copy any existing NodeUp or `nodely-updater` implementation. Reading official documentation and source code of Algorand (`go-algorand`), the AVM, PuyaTs / Algorand TypeScript, `algosdk`, AlgoKit, and the Réti Staking Pool Registry is allowed and encouraged—verify AVM 13 opcodes and block-header semantics directly rather than trusting memory.

---

## 1. System Context & Architecture

NodeUp coordinates `algod` software updates across Algorand validator nodes without introducing a central push authority:
- A lightweight host script on each validator node (out of scope) polls its local `algod` REST API every 5 minutes using only read-only queries (`curl` + `jq` from Bash or PowerShell—no indexer, no transaction submission, no event-log scanning).
- A node starts an `algod` upgrade **only** when on-chain state proves all three conditions **right now**:
  1. **Governance approval** (or an active automated-attester early path) authorizes that exact `algod` binary digest and release manifest digest.
  2. **Validator authorization**: the node's owner wallet(s) hold live grants in `DelegationRegistry` naming the delegate that booked (or configured automatic updates for) this exact node identity.
  3. **Calendar window**: the node has an active, unexpired booking from the current pause generation whose assigned UTC start window is open right now.

### Deliverables in Scope

| Component | Role | Max Compiled Size (Approval + Clear) |
|---|---|---|
| **Gate** | Stateful application holding the governor roster, release proposals & approvals, holds, attester early path, pause/resume switch, shared upgrade calendar, node bookings, automatic update levels, and timelocked contract-upgrade governance. | **8,192 bytes** (`extraProgramPages = 3`) |
| **DelegationRegistry** | Stateful application storing owner-to-delegate authorization records ("grants") verified via on-chain block transaction inclusion proofs, bound exclusively to one Gate. | **4,096 bytes** (`extraProgramPages <= 1`) |
| **GrantEscrow** | Parameterized one-time LogicSig address `D` that turns a single plain, ungrouped ALGO payment from a phone wallet (e.g., Pera QR code) into a settled grant or revocation in `DelegationRegistry`. | Standard AVM LogicSig limits (`<= 1,000` bytes) |

**Strictly out of scope:** host-side updater scripts, OS installers, release manifest hosting, attester bots, and UIs. Deliver **only** these three on-chain programs (plus a tiny Réti mock registry used strictly inside tests) because validators pin and audit every deployed program hash.

---

## 2. Toolchain, Environment & Build Order

- **Language & Compiler:** Algorand TypeScript compiled with PuyaTs (`@algorandfoundation/algorand-typescript` and `@algorandfoundation/puya-ts`, pinned to exact versions, `1.3.1+` baseline) targeting **AVM 13**. Hand-written TEAL is recommended for `GrantEscrow`.
- **Runtime & Package Manager:** **Bun** exclusively (`bun install`, `bun run`, `bun test`). Do not use npm, pnpm, yarn, jest, vitest, or Node test runners.
- **Client & Test Libraries:** Use maintained official SDKs (`algosdk`, `@algorandfoundation/algokit-utils`). Do not hand-roll ABI encoding, msgpack transaction serialization, or cryptographic signing in test harnesses (computing deterministic test inputs for on-chain proof verification using `algosdk` helpers and `algod`'s proof endpoints is expected).
- **Private Ledger:** Run tests against a real private `go-algorand` (`5.1.1+`) network (`algod`, `goal`, `algokey` on `PATH`, e.g., private dev-mode / local network—not merely an in-memory AVM simulator). Real `algod` execution is required to validate AVM 13 consensus stake queries, block transaction commitments, LogicSig validation, opcode budgets, and reference limits. Use dev-mode block timestamp offsets and fast rounds so multi-day upgrade waits, 24-hour calendar horizons, and 30,900-round holds execute in seconds.
- **Deterministic Build Order:**
  1. `GrantEscrow` LogicSig template
  2. `DelegationRegistry` (embeds/verifies `GrantEscrow` template bytes)
  3. `Gate` (verifies `DelegationRegistry`'s initial compiled program hashes at creation)
  Builds must be reproducible: compiling from a clean checkout must yield byte-identical TEAL and bytecode matching committed artifacts.
- **Workspace Hygiene:** Initialize with `git init` and commit incrementally. Store all temporary files and private-ledger data directories inside the project workspace (gitignored)—never write to `/tmp` and never connect or broadcast to TestNet or MainNet.

---

## 3. Roles & Non-Negotiable Safety Invariants

### Actors

| Actor | Cardinality | Permitted Actions | Prohibited Actions |
|---|---|---|---|
| **Creator** | 1 | Deploy `DelegationRegistry` and `Gate`; set initial seats, guardian, registry IDs, and upgrade delay at Gate creation. | Any administrative, governance, upgrade, or booking privilege after Gate creation. |
| **Governor / Admin Seat** | 3, 5, 7, 9, or 11 (odd) | Cast 1 replaceable ballot on any majority decision. Unilaterally: `pause`, `proposeRelease`, `rejectRelease`, `holdRelease`, `attest`, `abstain`, `checkIn`, `withdrawVote`. | Approve a release, remove a release, resume, change policy, or upgrade contracts alone; cancel another seat's hold; edit/delete a proposal; book/cancel for a validator (except permissionless `bookAuto`). |
| **Guardian** | 1 | Unilaterally `pause`. (May also hold a seat; acts as a seat on seat methods.) | Resume, vote, propose, hold, attest, or block/cancel/delay an approved contract upgrade. |
| **Automated Attester** | 0 to 5 | Propose non-binary-only releases; publish attestations whose vouches can open manual early booking. (If an address holds both a seat and an attester slot, it acts **as a seat**, and its attestation does not count as an automated vouch.) | Propose binary-only releases; vote, reject, hold, or pause; reopen an early path once closed. |
| **Owner Wallet (`A`)** | 1 per participating account (or 1 Réti validator owner) | Authorize or revoke a delegate `B` via one standalone, plain ALGO payment to a one-time `GrantEscrow` address `D`. Directly cancel its own node's active booking without a grant. | Never required to sign an application call, transaction group, note, lease, or rekey to grant or revoke. |
| **Delegate (`B`)** | 1 per node | Manually book, replace, or cancel bookings for a node whose live grants all name `B`; configure the node's automatic update level, platform bit, and up to 1 declined binary. (May be a Falcon-1024 post-quantum account.) | Book without live grants covering the entire node scope; book an unapproved binary unless its early path is open; move `A`'s funds. |
| **Anyone** | Any account | Settle a funded `GrantEscrow` before its deadline; refund an expired `GrantEscrow` back to `A`; trigger `bookAuto` for a node with an eligible automatic level; execute a matured contract upgrade within its 30-day window. | Choose any parameter in `bookAuto` or upgrade execution (cannot pick delegate, window, expiry, binary arbitrarily, or alter upgrade bytecode/schemas). |

### Global Safety Invariants (Every One Must Be Directly Attacked in Tests)

1. **Zero Value Outflow from Apps:** Neither `Gate` nor `DelegationRegistry` ever sends ALGO or ASAs, closes out, or rekeys. All inner transactions are zero-payment `appl` calls with `Fee = 0` (to `DelegationRegistry`, Réti Registry, or opcode-budget helper calls), paid strictly via caller fee pooling.
2. **Lifecycle & Call Lockdown:** Both applications reject `DeleteApplication`, `OptIn`, `CloseOut`, and any `UpdateApplication` except a verified, matured governance upgrade decision. `localNumUint = 0` and `localNumByteSlice = 0` on both apps. Every call with `RekeyTo != ZeroAddress` or an invalid argument count/shape is rejected.
3. **Dual Consent Required:** Governance approval alone updates zero nodes. Without a valid node booking matching current consent and live grants, a node does nothing.
4. **Strict Proof of Owner Payment:** Only a real, standalone, plain payment sent by `A` itself (no group, note, lease, close, or rekey) of the exact required microAlgo amount to `D` can create or revoke `A`'s grant. Third-party funding of `D`—before or after settlement—can never forge, replay, or re-settle a grant or revocation.
5. **No Single-Key Capture:** One compromised governor seat can slow down a release (hold, reject, pause) but can never approve a release, resume, alter policy, or upgrade code alone.
6. **Stale Transaction Invalidity:** A pause, release re-approval, roster/guardian rotation, or grant revocation/expiry renders previously prepared votes, bookings, or upgrade approvals unusable.
7. **Falcon-1024 Group Agnosticism:** Governors and delegates may use Falcon-1024 accounts/lsigs that add auxiliary transactions to a group. Gate calls must **never** assume a fixed `Global.groupSize` or fixed `Txn.groupIndex`—only require that when a storage MBR deposit is needed, transaction `Txn.groupIndex - 1` is an exact `pay` to the Gate's application address (with `RekeyTo == ZeroAddress` and `CloseRemainderTo == ZeroAddress`).
8. **Fixed-Width Read-Only Observability:** Nodes read global state and boxes directly via `algod` REST (`curl` + `jq`) without an indexer or event-log parsing. Every box and state value a node inspects must use deterministic keys and **fixed-offset, fixed-width binary fields**.

---

## 4. Detailed Functional Specification

### 4.1 Creation & One-Time Registry Binding

1. Deploy `DelegationRegistry` first. It records its `creator` and starts unbound (`gateAppId = 0`), with `interfaceVersion = 1`.
2. Deploy `Gate` with:
   - `seats`: odd count `N` in `{3, 5, 7, 9, 11}`, all distinct, none `ZeroAddress`.
   - `guardian`: non-zero address.
   - `delegationRegistryId`: existing app ID. During creation, `Gate` verifies `DelegationRegistry`'s current approval and clear program hashes match expected compiled digests (or reads/verifies its state & creator) and makes an inner call to `DelegationRegistry.bindGate()`. `DelegationRegistry` accepts `bindGate` **at most once**, and only from a `Gate` application whose `AppParamsGet.AppCreator` equals `DelegationRegistry`'s creator.
   - `retiRegistryId`: `0` disables Réti support. If `Global.genesisHash` equals Algorand MainNet (`wGHE2Pwdvd7S12BL5FaOP20EGYesN73ktiC1qzkkit8=`), `Gate` creation **must** enforce `retiRegistryId == 2714516089` and `upgradeDelay >= 259_200` (3 days).
   - `upgradeDelay`: immutable wait duration in seconds, `900 <= upgradeDelay <= 31_536_000` (15 minutes to 365 days).
   - Initial state defaults:
     - `interfaceVersion = 1`, `paused = false`, `pauseGeneration = 1` (or `0`, monotonic), `consent = Txn.tx_id` (the 32-byte creation transaction ID), `governanceSeq = 1`, `adminEpoch = 1`, `attesterEpoch = 1`, `upgradesRenounced = false`.
     - `holdLength = 30_900` rounds.
     - `attesters = []` (0 active), `earlyThreshold = 1` (early path inactive while `attesterCount == 0`).
     - Calendar policy: `smallThresholdPpm = 10_000` (1.0%), `ordinaryStarts = 15`, `maxStarts = 20`, `growthReserveBps = 500` (5.0%).

### 4.2 Governance Seats, Ballots, Sequence & Activity

- **Governance Sequence (`governanceSeq`):** Every vote call must supply the current `governanceSeq`; mismatches fail. `governanceSeq` increments by `1` whenever any majority decision executes **and** whenever `pause` is called, atomically retiring all pending ballots.
- **Ballots:** Each seat holds at most one active ballot at a time, bound to `(actionTag, governanceSeq, canonicalArgsHash)`. Casting any new vote (even on another action or target) overwrites that seat's previous ballot. Arguments must be fully validated **before** recording a ballot so invalid proposals/configs can never sit as pending ballots.
- **Execution:** Ordinary majority threshold is `M = floor(N / 2) + 1`. When a seat's vote brings identical ballots for that exact `(actionTag, governanceSeq, canonicalArgsHash)` to the required threshold, the decision executes immediately in that same transaction and increments `governanceSeq`. If below threshold, the ballot is stored and an ARC-28 vote event is emitted.
- **Majority Decisions:**
  1. `approveRelease(target, manifest, flags)` (subject to reject threshold adjustment & holds below)
  2. `removeRelease(target)`
  3. `replaceRoster(newSeats[])` (`3..11` odd, distinct, non-zero; preserves `lastActiveRound` for retained addresses; increments `adminEpoch`, voiding pending contract upgrades)
  4. `rotateGuardian(newGuardian)` (non-zero; increments `adminEpoch`, voiding pending contract upgrades)
  5. `setCalendarPolicy(smallThresholdPpm, ordinaryStarts, maxStarts, growthReserveBps)` (`1 <= smallThresholdPpm <= 100_000`, `1 <= ordinaryStarts <= 60`, `ordinaryStarts <= maxStarts <= 120` (or `>= ordinaryStarts` within bitmap/counter bounds, document upper bound), `0 <= growthReserveBps <= 10_000`; preserves existing reservations)
  6. `setHoldLength(rounds)` (`1_300 <= rounds <= 216_000`; applies to future holds only)
  7. `setAttesters(addrs[], earlyThreshold)` (`0..5` distinct non-zero addresses, `0 <= earlyThreshold <= addrs.length`; increments `attesterEpoch`, voiding all prior vouches)
  8. `resume()` (only valid while `paused == true`; sets `paused = false`, `consent = Txn.tx_id`, increments `governanceSeq`)
  9. `approveUpgrade(...)` / `cancelUpgrade(targetApp)` / `approveRenounceUpgrades()`
- **Seat Activity & Unilateral Seat Calls:**
  - Every accepted call signed by a seat acting in its capacity as a seat updates that seat's readable `lastActiveRound = Global.round`.
  - `withdrawVote()`: deletes caller seat's active ballot (and ends caller's running hold if any; see Holds).
  - `abstain()` and `checkIn()`: prove key liveness (`lastActiveRound` updated + event emitted). Leave any running hold untouched and do not add to vote counts (`abstain` clears or leaves no counting ballot; keep consistent with hold rules below).

### 4.3 Release Proposals, Approvals, Rejects & Holds

- **Release Proposals (`proposeRelease`):**
  - Callable by any seat or active automated attester, preceded by exact MBR payment for the proposal box.
  - Keyed by `(manifestDigest: bytes32, flags: uint8)`. Write-once: never modified or deleted (wrong flags are fixed by submitting a new proposal with the same `manifestDigest` and different `flags`).
  - Stores: `version` (`major: uint16/uint32`, `minor: uint16/uint32`, `patch: uint16/uint32`), `flags` (`uint8`), and `1..8` targets each pairing `(targetDigest: bytes32, platformMask: uint64)`.
  - Validation:
    - `flags` uses only bits `0..2`: bit `0` (`1`) = critical, bit `1` (`2`) = consensus upgrade, bit `2` (`4`) = binary-only. Bits `3..7` must be `0` (`flags <= 7`).
    - If binary-only (`(flags & 4) != 0`), critical **must** also be set (`(flags & 1) != 0`), and the caller **must** be a governor seat (never an automated attester). Proposing a binary-only manifest permanently closes the early path for every `targetDigest` in that proposal (note: if any listed target needs an early-state closure record created, include its exact MBR in the proposer's deposit or mark closure cleanly).
    - `1 <= targetCount <= 8`, all `targetDigest` values within the proposal distinct, every `platformMask != 0`, and all `platformMask` values pairwise disjoint (`(mask_i & mask_j) == 0`).
    - Never store URLs or download locations.
- **Release Approvals (`approveRelease`) & Rejects (`rejectRelease`):**
  - Approves a single `(targetDigest, manifestDigest, flags)` triple that exists in the proposal `(manifestDigest, flags)` and currently has **no active hold** on `targetDigest`.
  - `rejectRelease(targetDigest, manifestDigest, flags)` is a unilateral seat ballot replacing that seat's current ballot (requires current `governanceSeq`, never executes a decision).
    - When `N >= 5` (`5, 7, 9, 11`), each active matching reject ballot for `(targetDigest, manifestDigest, flags)` increases the approvals needed by `1`: required approvals = `floor(N / 2) + 1 + matchingRejects`.
    - When `N == 3`, rejects do not raise the threshold above `2` (they only replace any prior ballot from that rejecting seat).
    - Rejects affect **only** `approveRelease`, never `removeRelease` or any other governance decision.
  - Up to **64** active approved releases at any time (funded from Gate's base balance, not caller box rent).
    - Keyed by `targetDigest`. Re-approving an already-approved `targetDigest` (under same or different manifest/flags) overwrites its record in place (counting as 1 of the 64 slots) and assigns a fresh `approvalId = Txn.tx_id` (the 32-byte transaction ID of the deciding vote). Approving a 65th distinct `targetDigest` fails until one is removed.
    - Stored approval fields: `approvalId` (`bytes32`), `manifestDigest` (`bytes32`), `version` (`major, minor, patch`), `flags` (`uint8`), `platformMask` (`uint64`).
  - `removeRelease(targetDigest)`: majority decision deleting an active approval and permanently closing `targetDigest`'s early path (if creating the early-closure record for `targetDigest` for the first time, Gate's own balance absorbs it so the final voter needs no payment tx).
- **Holds (`holdRelease`):**
  - Any single seat can place a hold on `targetDigest`, paying exact storage MBR for the hold entry.
  - Expires at `expiryRound = Global.round + currentHoldLength`. Future changes to `holdLength` do not alter existing holds.
  - Limits:
    1. At most **1 hold per `(address, targetDigest)` ever** (permanent per-target history).
    2. At most **32 total holds per `targetDigest`** ever.
    3. At most **1 currently active (unexpired, unended) hold per seat** across all targets.
  - Effects of placing a hold:
    - Clears the caller seat's current ballot.
    - Permanently closes `targetDigest`'s early path.
    - Blocks any new `approveRelease` vote or execution on `targetDigest` while any hold on `targetDigest` remains active. Existing approval ballots placed before the hold remain stored (while `governanceSeq` has not changed) and count again once all holds on `targetDigest` expire or end.
    - Does **not** block `rejectRelease`, `removeRelease`, bookings against an already-approved release, or non-release governance votes.
  - Persistence & early termination:
    - Holds survive pause/resume, policy edits, and roster replacement (a removed seat's running hold remains active until its `expiryRound`). No majority, guardian, or setting can cancel or shorten another seat's hold.
    - **Only the holder** can end its running hold early, and does so automatically upon casting its next release-ballot action: `approveRelease` (on any target—including the held target itself, which immediately counts!), `rejectRelease`, `withdrawVote`, or placing a `holdRelease` on a different target. (`abstain`, `checkIn`, `attest`, `proposeRelease`, `pause`, and votes on non-release governance methods leave the running hold active.)

### 4.4 Attestations & the Early Path

- `attest(targetDigest, manifestDigest, flags, verdict, reportDigest)`:
  - Callable by any governor seat or active automated attester for a target listed in existing proposal `(manifestDigest, flags)`.
  - `verdict`: `0` = reproduced, `1` = tested, `2` = concern, `3` = official; `reportDigest`: `bytes32`.
  - Emits an ARC-28 attestation event recording caller, whether acting as seat or automated attester, target, manifest, flags, verdict, and report digest. (Dual-role address acts **as a seat**.)
  - Whoever causes a target's early-path box/record to be allocated first pays its exact storage MBR right before the call (except `removeRelease`, which uses Gate's balance if needed).
- **Automated Vouches & Early Open Condition:**
  - If the caller is an active automated attester (and **not** a governor seat), the proposal is **not** binary-only, the target's early path is not permanently closed, and `verdict` is `0`, `1`, or `3`:
    - If another automated attester in the current `attesterEpoch` has already vouched for `targetDigest` under a **different** `(manifestDigest, flags)`, `targetDigest`'s early path becomes **permanently closed** (`conflict`).
    - Otherwise, record this attester's vouch in the current `attesterEpoch` bitmask (duplicate vouches from the same attester for the same `(target, manifest, flags)` are idempotent).
  - `targetDigest` is **open for manual early booking right now** iff all hold:
    1. `targetDigest` is not currently approved,
    2. `targetDigest`'s early path is not permanently closed,
    3. `earlyThreshold > 0`,
    4. `popcount(vouches in current attesterEpoch) >= earlyThreshold`.
- **Permanent Early-Path Closers for `targetDigest`** (irreversible; thereafter only majority `approveRelease` makes `targetDigest` bookable, and record a readable closure reason bitmask/code):
  1. Verdict `2` (`concern`) from any seat or active automated attester,
  2. Any `holdRelease` placed on `targetDigest` (stays closed even after the hold ends),
  3. Majority `removeRelease(targetDigest)`,
  4. Any binary-only proposal listing `targetDigest`,
  5. Conflicting automated vouches (two attesters in the same `attesterEpoch` vouching for `targetDigest` with different `manifestDigest` or `flags`).

### 4.5 Pause & Resume

- `pause()`: callable unilaterally by any seat or the guardian when `paused == false` (refused if already `paused == true`, preventing repeat-pause spam while governance replaces a compromised key).
  - Sets `paused = true`, increments `governanceSeq` (retiring all pending ballots), and increments `pauseGeneration`.
- While `paused == true`: all manual bookings and `bookAuto` calls fail. Booking cancellations, governance votes, proposals, holds, attestations, and execution of matured contract upgrades remain available.
- `resume()`: majority decision setting `paused = false`, `consent = Txn.tx_id`, and incrementing `governanceSeq`.
- All bookings store the `pauseGeneration` in which they were created; bookings from an older `pauseGeneration` are dead (ignored by nodes and freely overwritten). Pre-signed manual bookings fail after a pause/resume cycle because `consent` changed.

### 4.6 Wallet Delegation: `DelegationRegistry` & `GrantEscrow`

Owner wallet `A` authorizes or revokes delegate `B` using **only** a standalone, plain ALGO payment to a request-specific LogicSig address `D`:

1. **Escrow Parameterization:**
   - `D`'s compiled LogicSig program commits to:
     - `owner` (`A`), `delegate` (`B` on grant; `A` or `ZeroAddress` on revoke), `registryAppId`, `settlementDeadlineRound`, and a 32-byte commitment over `(requestKind: grant | revoke, scope or grantId, nonce, grantExpiryRound, genesisHash)`.
   - Constraints: `settlementDeadlineRound` must be within the AVM block-commitment lookback window (`<= 1,000`–`1,200` rounds after payment) and, for grants, `settlementDeadlineRound <= grantExpiryRound`.
2. **On-Chain Block Inclusion Proof Verification (in `DelegationRegistry`):**
   - Anyone submits the atomic settlement group while `Global.round <= settlementDeadlineRound` and `payRound < Global.round` (within AVM `block BlkTxnCommit` availability).
   - `DelegationRegistry` reconstructs the canonical signed-payment leaf for `A`'s payment transaction and verifies its Merkle inclusion proof against the ledger's `block[payRound].txn_commit` (`Global.genesisHash` pinned; check `go-algorand` 5.1.1's exact `TxnCommit` SHA-512/256 leaf/STIB & branch hashing rules against `algod`'s `getTransactionProof` endpoint!).
   - The reconstructed payment **must** establish on-chain that:
     - `type == "pay"`, `snd == A`, `rcv == D`, `amt == exactRequiredPaymentAmount`, `gh == Global.genesisHash` (support canonical payments both **with** and **without** the optional `gen` genesis-ID string),
     - **No** `rekey`, **no** `close` (`CloseRemainderTo`), **no** `note`, **no** `lx` (lease), and **no** `grp` (must be an ungrouped standalone payment).
3. **Exact Funding Formula & Settlement Group from `D`:**
   - **Grant settlement atomic group** (strictly verified by both `D` and `DelegationRegistry`, no rekeys anywhere):
     1. `Pay` from `D` -> `DelegationRegistry` app address: exact box MBR for the new grant record.
     2. `ApplicationCall` to `DelegationRegistry` (`settleGrant`) carrying the proof parameters.
     3. `Pay` from `D` -> `B` with `Amount = 0`, `CloseRemainderTo = B` (sweeping `B`'s pre-sized fee budget).
     - `exactGrantPayment` = `grantBoxMBR + maxSettlementFees + delegateFeeBudget`, where `delegateFeeBudget` depends **only** on network `minFee` and `minBalance` constants and is sized to cover ~11 worst-case Falcon-1024 bookings with full inner-call opcode pooling. Document the exact formula in `COSTS.md`.
   - **Revoke settlement atomic group:**
     - Owner `A` pays `exactRevokePayment` to a fresh revoke `GrantEscrow` `D_rev` committing to `grantId`.
     - Settlement verifies `A == grant.owner`, clears `grant.live = false` (keeping the grant box readable so nodes/history see `live == false`), and closes `D_rev`'s remaining balance back to `A` (`CloseRemainderTo = A`).
   - **Strict Single-Use & Anti-Replay:**
     - Every escrow `D` can settle **at most once**, even if an attacker re-funds `D` after `D` closes out and replays `A`'s historical payment proof. (For example: derive `grantId` deterministically from `D` so a second `settleGrant` collides on the existing grant box, and require `grant.live == true` on `settleRevoke`—or record a revocation nullifier—so re-funding `D_rev` can never settle twice.)
   - **Post-Deadline Refund Path:**
     - Once `Global.round > settlementDeadlineRound`, `D` permits **only** a single ungrouped `pay` transaction from `D` with `Amount = 0` (or full sweep), `Receiver = A`, `CloseRemainderTo = A`, `RekeyTo = ZeroAddress`, `Lease = zero`, and bounded fee (`<= cappedRefundFee`).
4. **Gate Query Interface:**
   - `Gate` queries `DelegationRegistry` by `grantId` via zero-fee inner call and receives `(owner, delegate, scope, expiryRound, live)`. A grant is usable iff `live == true` and `expiryRound > Global.round`.

### 4.7 Node Identities, Scopes & Bookings

#### Node Kinds & Scopes

| Kind | Node Identity | Scope Binding (`bytes32`) | Required Live Grants | Online Stake Source |
|---|---|---|---|---|
| **Native** | Strictly ascending, duplicate-free list of participating account addresses (`1..K` accounts; support at least `K <= 5` in a single `bookAuto` call) | Domain-separated SHA-256 / SHA-512/256 over `("native", gateAppId, sortedMembers[])` | 1 live grant per member account, **all** matching `scope` and **all** naming the **same** `delegate` `B` | Sum of online voter balances of `sortedMembers[]` (offline = `0`) |
| **Réti** | `(validatorId: uint64, slot: uint8 in 1..8)` with caller-quoted `expectedPools: uint64[3]` | Domain-separated hash over `("reti", gateAppId, validatorId, slot, poolIds[3])` | 1 live grant from the validator's current `owner` matching `scope` (manager & pool accounts **cannot** substitute for `owner`) | Sum of online voter balances of the non-zero pool application accounts (`sha512_256("appID" \|\| itob(poolId))`) |

- **Réti Registry Reads:** When `retiRegistryId != 0`, `Gate` invokes two zero-fee read calls on `retiRegistryId`:
  - `getValidatorOwnerAndManager(uint64)(address,address)` -> extracts current `owner`.
  - `getNodePoolAssignments(uint64)((uint64[3])[8])` -> reads the `uint64[3]` pool IDs at `slot - 1`, verifies they match `expectedPools` (and are not all zero). If pools or owner later change in Réti, old scopes/grants no longer match.

#### Booking Storage (Pay-Once Receipt Rule)

- Each node identity (`native` member-set key or `réti` `(validatorId, slot)` key) has at most **one** booking record box at a time.
- The **first** time a node creates its booking box (either via its first manual booking or when its delegate enables an automatic level `level > 0`, whichever happens first), the caller includes an exact MBR payment right before the call.
- **Pay-once guarantee:** Keep the node's fixed-width booking box allocated across replacements and cancellations (marking status/kind inactive rather than deleting and re-charging), so subsequent bookings, replacements, automatic bookings, and bookings after a cancellation require **0 storage deposit**.

#### Manual Bookings (`book`)

- Signed by `delegate` `B` (verified against live grants for all required node owners). Requires `paused == false` and `quotedConsent == currentConsent`.
- `expiryRound`: must satisfy `Global.round < expiryRound <= min(Global.round + 60_000, minGrantExpiry)`.
- **Booking Modes:**
  1. `Normal`: `targetDigest` is currently approved, `(approval.flags & 4) == 0` (not binary-only), and `quotedApprovalId == approval.approvalId`.
  2. `Early`: `targetDigest` is **not** currently approved (`quotedApprovalId == zero`), and `targetDigest` is open on the early path right now. (Refuse `Early` mode if `targetDigest` is already approved.)
  3. `BinaryOnlyAck`: `targetDigest` is currently approved, `(approval.flags & 4) != 0` (binary-only), and `quotedApprovalId == approval.approvalId`. (Refuse `Normal` mode on binary-only releases and refuse `BinaryOnlyAck` on non-binary-only releases.)
- Manual bookings do **not** enforce version ordering on-chain.
- Calendar preference: `"firstFree"`, `"explicitHour(utcHour)"`, or `"priority"` (`"priority"` allowed **only** for small nodes below `smallThresholdPpm`).
- Replaces any existing booking on that node; if the replaced booking was from the current/active calendar and `Global.latestTimestamp < oldWindowStart`, atomically returns `oldReservedCapacity` / slot to the calendar.
- **Stored Fixed-Width Booking Fields (readable via `curl` + `jq`):**
  `active/kind` (inactive, manual-normal, manual-early, manual-binary-ack, auto), `targetDigest`, `approvalId` (zero for early), `manifestDigest`, `expiryRound`, `pauseGeneration`, `membershipCommitment` (commits to exact native accounts or Réti `(validatorId, slot, poolIds[3])`), `windowStart`, `windowEnd`, `bookedStakePpm`, `delegate`, and `grantIds` (fixed array/commitment allowing read-only grant verification).

#### Cancellation (`cancelBooking`)

- Permitted even while `paused == true`.
- Authorized callers:
  1. The `delegate` `B` holding currently live grants for the node, **or**
  2. **Directly without any grant** (so an owner who revoked can still pull the emergency brake): any single member account in a native node's member list, or the current `owner` of the Réti validator read live from `retiRegistryId`.
- If `Global.latestTimestamp < windowStart`, atomically returns the booking's reserved slot/stake to the calendar. Once `Global.latestTimestamp >= windowStart`, the calendar retains the charge.
- Marks the booking cancelled/inactive (preserving the prepaid booking box). If the cancelled booking was an **automatic** booking from the current `pauseGeneration`, records that its `approvalId` is suppressed for `bookAuto` for the remainder of `pauseGeneration`.

### 4.8 Automatic Levels & Permissionless `bookAuto`

- **Setting Level (`setAutoLevel`):**
  - Callable by `delegate` `B` holding live grants for the node.
  - Configures: `level` (`0..3`), `platformBit` (`0..63`), `declinedTarget` (`bytes32`, zero if none), and the node's `grantIds`.
    - `0` (`manual`): covers nothing
    - `1` (`critical`): covers `(flags & 1) != 0` (including binary-only)
    - `2` (`no-consensus`): covers `(flags & 1) != 0 || (flags & 2) == 0`
    - `3` (`all`): covers all approved releases
  - **Storage deposits:** If `level > 0` and the node's booking box does not yet exist, `B` prepays **both** the level box MBR (if new) and the node booking box MBR so `bookAuto` never charges its caller.
  - **Immediate cancellation side-effects:** If the node currently has an active/pending **automatic** booking in the current `pauseGeneration`, and `B` sets `level == 0`, lowers `level` (`newLevel < oldLevel`), or sets `declinedTarget == bookedTarget`, immediately cancel that automatic booking (returning its calendar reservation if `now < windowStart` and suppressing rebooking of that `approvalId` in the current `pauseGeneration`). Never disturb a manual booking! If `level == 0` and `declinedTarget == zero`, clear/remove the level record.
- **Permissionless Execution (`bookAuto`):**
  - Callable by **anyone** with **0 payment** (caller pays only tx fees). The caller chooses **no** booking parameters (passes only the node identity and `targetDigest` + required foreign/box references).
  - Must verify all of:
    1. `paused == false`, `level > 0`.
    2. `targetDigest` is currently **approved** (never early path), `level` covers `approval.flags`, `targetDigest != declinedTarget`, and `(approval.platformMask & (1 << platformBit)) != 0`.
    3. Every grant for the node (up to 5 native accounts in one call, or current Réti owner matching current Réti slot pools) is live in `DelegationRegistry`, matches `scope`, names one common `delegate` `B`, and satisfies `minGrantExpiry >= Global.round + 34_000`.
    4. **Manual booking protection:** Refuse if the node has a manual booking from `currentPauseGen` that is still active (`Global.latestTimestamp < windowEnd && Global.round < expiryRound`).
    5. **No unfinished reroll:** Refuse if the node already has an unfinished automatic booking from `currentPauseGen` (`Global.latestTimestamp < windowEnd && Global.round < expiryRound`) for the same approval.
    6. **Forward-only version & bounded rebook rules:** Compare `approval.version` `(major, minor, patch)` against the node's last automatic booking `(lastAutoVersion, lastAutoPauseGen, lastAutoApprovalId, lastAutoWasBinaryOnly)`:
       - **Higher version** (`approval.version > lastAutoVersion`): allowed (resets rebook counter to `0`).
       - **Later pause generation** (`currentPauseGen > lastAutoPauseGen`, and not cancelled/suppressed in `currentPauseGen`): allowed even at `approval.version == lastAutoVersion` (or higher; never lower than `lastAutoVersion` if you enforce global monotonic version, or allow `>=` across generations—specifically: `mythos` rule: higher version, OR same version in a later pause generation).
       - **Same-version transition in the same pause generation** (`approval.version == lastAutoVersion && approval.approvalId != lastAutoApprovalId && currentPauseGen == lastAutoPauseGen`): allowed **strictly** when transitioning from a binary-only build (`lastAutoWasBinaryOnly == true`) to a public non-binary-only build (`(approval.flags & 4) == 0`), never the reverse and never public-to-public!
       - **Rebooking the same approval in the same pause generation** (`approval.approvalId == lastAutoApprovalId && currentPauseGen == lastAutoPauseGen`): allowed **only** after the prior automatic booking has finished (`Global.latestTimestamp >= windowEnd || Global.round >= expiryRound`), only if it was **not** cancelled, declined, or lowered away in `currentPauseGen`, and **at most 3 rebooks** (`rebookCount < 3`, i.e., 1 initial automatic booking + up to 3 rebooks).
  - Assigns calendar `"firstFree"` (never priority), `expiryRound = min(minGrantExpiry, Global.round + 60_000)`, and records `delegate = B` (from the grants, never `Txn.sender`).

### 4.9 The Shared Upgrade Calendar

- **Time & Stake:**
  - UTC clock from `now = Global.latestTimestamp`; `curHour = now / 3600`.
  - Read online voter balance per node account and `totalOnlineStake` directly from AVM consensus state (`AcctParamsGet` / `VoterParamsGet` / `OnlineStake`). Offline accounts contribute `0`.
  - **Wide arithmetic threshold check:** Compare unrounded share using 128-bit arithmetic:
    - Small validator iff `nodeStake * 1_000_000 < smallThresholdPpm * totalOnlineStake` (**exact 1% at default `10_000` ppm is NOT small**).
    - Node weight in millionths (ppm): `weightPpm = ceil(nodeStake * 1_000_000 / totalOnlineStake)`.
    - If `nodeStake * 1_000_000 > 100_000 * totalOnlineStake` (above 10% of online stake): **refuse reservation**.
- **Bounded Calendar Storage (25-Hour Horizon Trap):**
  - Bookings search at most 24 hours ahead (`[now, now + 86_400]`), funded by Gate's base balance.
  - Because `now` is typically mid-hour, `[now, now + 86_400]` touches **25 distinct UTC hour indices** (`curHour` through `curHour + 24`: remaining buckets of `curHour`, full hours `curHour + 1 .. curHour + 23`, and early buckets `< (now % 3600)` of `curHour + 24`). Use bounded ring-buffer storage with `>= 26` (e.g., `26` or `32`) slots tagged with their `utcHourIndex` so `curHour` and `curHour + 24` never alias! Lazily zero stale slots when `slot.utcHourIndex != targetHour`.
- **Small Calendar (`share < smallThreshold`):**
  - **Ordinary booking:** Earliest candidate hour is `curHour + 1` (next full UTC hour), scanning up to `curHour + 24`. An hour has room while `hourStartCount < ordinaryStarts` (default `15`).
  - **Bisection minute order:** Each hour has `ordinaryStarts` evenly spaced start minutes `m(k) = floor(k * 60 / ordinaryStarts)` for `k = 0 .. ordinaryStarts - 1`, handed out in breadth-first interval-bisection order:
    1. First take `k = 0` (`minute 0`).
    2. Then bisect remaining intervals `[lo, hi]` via a FIFO queue initialized with `[1, ordinaryStarts - 1]`: pop `[lo, hi]`, pick `mid = floor((lo + hi) / 2)`, push `[lo, mid - 1]` (if non-empty) then `[mid + 1, hi]` (if non-empty).
    - *Verification check:* For `ordinaryStarts = 15`, this yields exact minute sequence: `0, 28, 12, 44, 4, 20, 36, 52, 8, 16, 24, 32, 40, 48, 56`.
    - Track occupied minutes in a 60-bit bitmap per hour so already-booked minutes stay occupied across policy changes and freed minutes return cleanly on pre-start cancellation.
  - **Priority booking (small nodes only):** Starts immediately (`windowStart = now`) in `curHour` if `curHourStartCount < maxStarts` (default `20`), incrementing `curHourStartCount` (ordinary and priority starts share the hourly counter). Fails if `curHourStartCount >= maxStarts`.
  - **Small window duration:** `windowEnd = min(windowStart + 300, (windowHour + 1) * 3600)` (5 minutes, clipped at the UTC hour boundary).
- **Stake-Weighted Calendar (`smallThreshold <= share <= 10%`):**
  - Hourly stake cap: `100_000` ppm (`10%`) per UTC hour.
  - Windows are 5-minute aligned buckets (`300`s, 12 buckets per UTC hour). Earliest candidate bucket is the next aligned 5-minute boundary strictly after `now` (`(now / 300 + 1) * 300`), and the latest starts at or before `now + 86_400`.
  - **Growth reserve & capping:**
    - Bare `weightPpm` **must** fit in the candidate hour: `hourReservedPpm + weightPpm <= 100_000`.
    - Ideal charge = `weightPpm + ceil(weightPpm * growthReserveBps / 10_000)`.
    - Actual charge = `min(idealCharge, 100_000 - hourReservedPpm)`. *(Worked check: at 500 bps default, a 6.00% (`60_000` ppm) node charges `63_000` ppm (6.30%) when room permits, or `61_000` ppm (6.10%) in an hour with `61_000` ppm remaining, and is refused if `< 60_000` ppm remains.)*
  - **Least-crowded nearby bucket selection:**
    - Within the selected UTC hour, evaluate every valid candidate 5-minute bucket in that hour (for `curHour`, buckets `> now`; for `curHour + 24`, buckets `<= now + 86_400`).
    - Score each candidate bucket by the distance-weighted sum of already-reserved stake across `[-8, +8]` buckets (the bucket itself plus up to 8 buckets = 40 minutes before and after, crossing into `hour - 1` and `hour + 1`), weighting closer buckets strictly more than farther buckets (e.g., weight `(9 - |offset|)` for `offset in -8..+8`). Pick the bucket with the lowest score; break ties by earliest bucket.
- **Explicit Hour vs First Free & Refunds (Both Calendars):**
  - `"firstFree"` picks the earliest UTC hour in range with capacity. `"explicitHour(h)"` checks **only** UTC hour `h` (must have at least one valid future candidate window in the 24h horizon and capacity) and fails if full—never rolls into `h + 1`.
  - Cancelling or replacing a booking while `now < windowStart` subtracts its exact `bookedStakePpm` (from both the hour and its 5-minute bucket) or clears its small-calendar minute & decrements `hourStartCount`. Once `now >= windowStart`, no capacity is returned.

### 4.10 Timelocked Contract Upgrades & Irrevocable Renunciation

- Majority can approve a pending upgrade decision for one of three targets (`Gate`, `DelegationRegistry`, or `RenounceUpgrades` permanently for both apps), or `cancelUpgrade(target)`.
- **Page-wise Program Hash Formula (AVM Stack-Safe):**
  - Because AVM byte slices are capped at 4,096 bytes per stack element and `Gate` spans up to 2 pages (8,192 bytes), define the hash of any compiled program as:
    `ProgramHash = SHA-512/256( SHA-512/256(page_0) || SHA-512/256(page_1) || ... || SHA-512/256(page_{P-1}) )`
    where `page_i` matches the AVM `UpdateApplication` transaction's `ApprovalProgramPages[i]` / `ClearStateProgramPages[i]` (4,096-byte chunks, final chunk `<= 4,096` bytes). Ship a CLI helper script that computes this exact digest from compiled `.bin` bytecode files.
- **Decision Payload (Publicly Readable State):**
  - `approvalProgramHash` (`bytes32`), `clearProgramHash` (`bytes32`), `sourceRef` (`bytes32`, stored & emitted), `globalNumUint`, `globalNumByteSlice`, `localNumUint` (`0`), `localNumByteSlice` (`0`), `extraProgramPages`, `newInterfaceVersion` (`uint64`), `adminEpoch`, `decisionId` (monotonic unique ID), `readyAt = Global.latestTimestamp + upgradeDelay`, `expiresAt = readyAt + 2_592_000` (30 days).
  - Approving a new decision for the same target overwrites the pending one and restarts `upgradeDelay`.
- **Voiding & Unstoppability:**
  - `replaceRoster` or `rotateGuardian` increments `adminEpoch`, immediately voiding all unexecuted decisions from earlier epochs.
  - `pause` does **not** block or delay executing a matured decision, and the guardian cannot veto or cancel it. Only a majority `cancelUpgrade` (or roster/guardian change) cancels it.
- **Execution (`[readyAt, expiresAt]`):**
  - Anyone submits `UpdateApplication` (or `executeRenounce`) once `readyAt <= Global.latestTimestamp <= expiresAt` (fails if `upgradesRenounced == true`, `decision.adminEpoch != currentAdminEpoch`, too early, or expired).
  - **Self-validation & single execution:**
    - `Gate` verifies its own `UpdateApplication` transaction's program page hashes, schema counts, and `extraProgramPages` match the pending `Gate` decision, updates `interfaceVersion = newInterfaceVersion`, and clears/consumes the decision so it can **never run twice**.
    - `DelegationRegistry` reads `Gate`'s state directly (`AppGlobalGetEx` / box read on its bound `gateAppId`) to verify `upgradesRenounced == false`, active `adminEpoch`, time window `[readyAt, expiresAt]`, exact program page hashes & schema/page counts, and checks `decisionId > lastExecutedDecisionId` in `DelegationRegistry`'s own global state before recording `lastExecutedDecisionId = decisionId` and updating its `interfaceVersion`—preventing replay even before `Gate`'s record is cleared.
  - `executeRenounce`: once matured, sets `upgradesRenounced = true` permanently on `Gate` (which `DelegationRegistry` also checks), locking both contracts against all future upgrades forever.
  - All app IDs, app addresses, global state, boxes, grants, and bookings survive upgrades intact.

### 4.11 Storage Payments & ARC-28 Events

- **Exact MBR Deposits:** Proposals, holds, first-time early records (except via `removeRelease`), first-time node booking boxes, and automatic level boxes must be funded to the **exact microAlgo** (`2500 + 400 * (keyLen + valLen)`) via a `pay` transaction at `Txn.groupIndex - 1` to `Gate`. Overpayments and underpayments are rejected. Nothing is ever refunded because `Gate` never sends ALGO.
- **Shared State Funded by Gate:** Approved release records (up to 64), calendar ring-buffer storage, and `removeRelease` early-closure markers are paid out of `Gate`'s base balance (document the required initial `Gate` funding reserve in `COSTS.md`).
- **ARC-28 Events & ARC-56 Spec:** Emit structured ARC-28 events for every accepted state mutation (governance votes/decisions, holds, proposals, attestations/early closures, pause/resume, bookings, cancellations, level changes, upgrades/renunciation; and grant/revoke settlements in `DelegationRegistry`). Output `Gate`'s complete ARC-56 JSON specification.

---

## 5. Engineering Strategy & Known Pitfalls

1. **Bytecode Budget (`<= 8,192` bytes for Gate, `<= 4,096` bytes for DelegationRegistry):**
   - Expect `Gate`'s 8,192-byte ceiling to be the tightest constraint (a full reference build lands around ~8,050–8,100 bytes).
   - Measure compiled approval + clear byte count **after every feature** from day one.
   - Keep `DelegationRegistry`'s external/inner methods compact (raw application arguments or ultra-minimal ABI dispatch, clearly documented in `INTERFACE.md`) to save hundreds of bytes of ABI router/tuple encoding in **both** `DelegationRegistry` and `Gate`!
   - Factor repeated checks in `Gate` (group deposit check, seat auth + `lastActiveRound` update, grant verification loop, calendar refund helper, fixed-width byte slicing) into shared internal subroutines, and use concise assertion/error codes rather than long ASCII revert strings.
2. **AVM Consensus & Block Proof Verification Early:**
   - Prototype and test `DelegationRegistry`'s block `TxnCommit` Merkle inclusion proof against a real running `algod` (`5.1.1+`) **first** before building the rest of the stack. Inspect `algod`'s block header `TxnCommit` and `getTransactionProof` output on your private network, and remember that newly `keyreg`-online accounts on a private network take consensus activation rounds (or genesis online allocation) before `voter_balance` / `online_stake` report non-zero stake!
3. **Opcode & Foreign Reference Budgets:**
   - Design box layouts so worst-case calls—(a) an 11-seat deciding release vote checking 32 holds, (b) a stake-weighted 24-hour calendar scan across 288 five-minute buckets, and (c) a 5-account native `bookAuto` querying 5 grants in `DelegationRegistry`—stay comfortably within AVM box/account/app reference limits and pooled opcode budgets. Pack calendar hour/bucket data into a single fixed-size box (or compact set of boxes) so scanning 24 hours touches 1–2 box references, not 25!

---

## 6. Verification, Adversarial Review & Deliverables

### Required Real-Ledger Test Suite

Provide a single command (`bun test` or `bun run test:ledger`) that boots/connects to the private `go-algorand` ledger, deploys the fixtures, runs the entire test suite, and tears down cleanly. Assert **both** transaction acceptance/rejection and resulting on-chain state/boxes across:

1. **End-to-End Flows:**
   - Full Native flow: owner `A` sends plain payment to `D` -> settlement creates grant & funds `B` -> governors propose & approve build -> `B` books window -> read-only query helper (`curl`/`jq` logic or exact box parser) validates permit is usable right now.
   - Full Réti flow (using a minimal 2-method mock Réti registry app): owner grant -> booking against slot `1..8` & 3 pool accounts -> read-only permit resolution -> pool assignment or owner changes in Réti -> read-only check & next booking detect invalidation.
2. **Governance, Rejects & Holds:**
   - Rosters of `3, 5, 7, 9, 11` seats; ballot replacement across different methods; withdrawal; abstain/check-in `lastActiveRound` updates; stale `governanceSeq` rejection.
   - 3-seat roster with 1 reject (2 approvals still pass) vs 5-seat roster with 1 reject (requires 4 approvals) and 2 rejects (impossible until changed); plain majority unaffected on `removeRelease` and `replaceRoster`.
   - Hold round-exact expiry; 1-per-address-per-target ever; 1-running-hold-per-seat; 32-hold cap per target; early release by holder's own release vote/withdraw/new-hold (and **not** by abstain/check-in/attest/non-release vote); changed `holdLength` affecting only new holds; removed seat's hold running to expiry.
3. **Proposals, Attestations & Early Path:**
   - Disjoint/non-zero platform masks; `1..8` targets; write-once immutability; re-proposing same manifest with corrected flags; binary-only rules (requires critical bit + governor seat, rejected from attester); 64-approval cap & in-place re-approval issuing new `approvalId`.
   - Early path opening at threshold, threshold `0` disabled, duplicate vouches idempotent, dual-role seat+attester not counting as automated vouch, `attesterEpoch` reset on config change, and **every** permanent closer (concern verdict, hold even after expiry, majority removal, binary-only proposal, conflicting attester vouches).
4. **Pause & Consent:**
   - Pause by single seat and by guardian; repeat pause refused; bookings blocked while paused; cancels and votes work while paused; old `pauseGeneration` bookings invalidated; pre-signed booking with pre-pause `consent` rejected after `resume`.
5. **Escrow & Proof Hardening:**
   - Payments with and without optional `gen` field; wrong sender, wrong amount, grouped payment, payment with `note`, `lease`, `close`, or `rekey` all rejected; replay of already-settled grant escrow (including **re-funding `D` after close-out**) rejected; late settlement rejected; refund to `A` rejected before deadline, rejected to wrong receiver, accepted after deadline; revocation by owner vs attempted revocation by non-owner; replay of re-funded revocation escrow rejected.
6. **Bookings, Calendar & Automatic Levels:**
   - All 3 manual modes (`Normal`, `Early`, `BinaryOnlyAck`) against every release state; stale `approvalId`; `60,000`-round and grant-expiry bounds; unsorted or duplicate native member list rejected; multi-account native node where 1 grant is expired, revoked, wrong scope, or wrong delegate; all cancel paths (delegate, native member after revocation, Réti owner without grant; before vs at/after `windowStart`).
   - Calendar boundaries: exact bisection minute order (`0, 28, 12, 44...`), **100-validator worked test** (`100` small validators at `0.5%` stake each fill 6 hours of 15 starts + 7th hour with 10 starts), priority starts up to `maxStarts = 20`, window clipping at UTC hour boundary, **exact 1% stake** routed to stake-weighted calendar, `6.00%` node with `500` bps growth reserve booking `6.30%` normally and `6.10%` into an hour with `6.10%` left, full `10%` hour rejection, `>10%` single node rejection, cross-hour nearby stake bucket selection, explicit hour failure vs first-free rollover, 24-hour horizon (including partial 25th UTC hour non-aliasing).
   - `bookAuto`: all levels `0..3` vs all valid flag combinations, platform bit check, declined target, `34,000`-round grant remaining check, 5-account native node in 1 call, active manual booking protection, forward-only version checks, binary-only -> public same-version upgrade allowed (and reverse/public->public same-version in same cycle rejected), 3-rebook limit after window/expiry ends, suppression after cancel/decline/level-lowering.
7. **Contract Upgrades & Renunciation:**
   - Timelock too early, within 30-day window, after 30-day expiry; wrong program hash, wrong schema/extra pages; voided by `replaceRoster` and `rotateGuardian`; unaffected by `pause`; cancelled by majority; real live `UpdateApplication` of **both** `Gate` and `DelegationRegistry` to v2 test programs preserving existing state, grants, and bookings; second replay execution of the same upgrade decision rejected on both apps; permanent `RenounceUpgrades` blocking future upgrades on both apps.
8. **Adversarial Audit & Mutation Verification:**
   - After tests pass, perform a structured attacker review (outsider, rogue single seat, rogue guardian, rogue attester, rogue delegate, griefing/calendar-exhaustion attacker). Fix any flaw discovered and add regression tests.
   - Perform **mutation checks** on critical security guards (proof sender/plain-payment fields, single-use escrow, sequence check, hold check, pause/consent check, grant scope check, upgrade hash/replay check): temporarily weaken each guard, confirm a test fails, and restore the source cleanly.

### Required Artifacts & Documentation

Commit everything cleanly to the local git repository:
- Contract sources (`Gate`, `DelegationRegistry`, `GrantEscrow`), reproducible build script, program-hash CLI tool, and compiled `.teal`, `.bin`, and `Gate.arc56.json` artifacts with SHA-256 and page-hash digests.
- `INTERFACE.md`: All Gate ARC-4 methods and DelegationRegistry raw/ABI calls with argument & refusal rules, global state keys, exact fixed-width box byte layouts with offsets, ARC-28 events, and concrete `curl` + `jq` commands demonstrating every read-only check a node runs to verify a permit is valid **right now** (including after pause, re-approval, grant revocation, or Réti pool/owner change).
- `COSTS.md`: Exact microAlgo MBR formulas for every record, initial Gate funding calculation, exact grant & revoke escrow payment formulas, and measured on-chain costs (opcodes, inner calls, box/account/app references, minimum pooled fees) for the heaviest calls.
- `SECURITY.md`: Per-role capability & compromise analysis, adversarial review findings, mutation-testing log, and accepted design boundaries.
- `DECISIONS.md`: Every architectural choice where this prompt left freedom, bytecode-size optimizations (reporting exact approval + clear sizes and free bytes remaining out of `8,192` and `4,096`), and a complete **Requirement-to-Test Traceability Matrix** (`Met` / `Partly Met` / `Not Met` linked to specific test cases).

Conclude with a concise summary report stating the exact one-line build-and-test command, test pass counts on the real private ledger, exact compiled byte sizes and free headroom, worst-case opcode/fee measurements, and any limitations or open notes for maintainers.
