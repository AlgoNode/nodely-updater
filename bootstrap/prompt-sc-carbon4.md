# Build the On-Chain Smart Contracts Layer for an Algorand Validator Node Updater (NodeUp)

Design, implement, verify, test on real private Algorand ledgers, and document the **smart contracts subsystem** of **NodeUp** — a community-governed, validator-consented automated updater for `algod` validator nodes on Algorand.

## 1. Scope Boundary

Build **only the smart contracts layer** and its supporting compilation, static verification, private-ledger test harness, and on-chain protocol specification:

- **In scope:**
  - The **Gate** application (`Updater`): multi-admin release governance, release proposals, blocking-minority rejects, single-admin holds, automated attesters & early-upgrade vouches, emergency pause/resume, dual 24-hour stake-paced upgrade calendar, manual & automatic release-tier bookings (for both native Algorand nodes and Réti staking pool nodes), owner-safe cancellations, and timelocked contract upgradeability with permanent renunciation.
  - The **Delegation Registry** application (`DelegationRegistry`) and deterministic **One-Time Escrow LogicSig** template (`escrow.teal`): plain-`PAY` grant creation, plain-`PAY` grant revocation, on-chain cryptographic proof of historical `PAY` inclusion, and short-deadline refunds.
  - Reproducible build tooling, ARC-56 ABI specification output, paged program-hash helper CLI, and a post-compile static TEAL/bytecode audit script.
  - End-to-end test suites running against real disposable local **AVM 13** private networks (`algod`, `goal`, `kmd`, `algocfg`, `algokey`), including post-quantum **Falcon-1024** signing, exact AVM refusal-assertion verification, worst-case opcode/MBR measurements, and single-check mutation testing.
  - Protocol and read-only client integration documentation (`docs/`).
- **Out of scope:**
  - Do **not** build the host-side OS updater daemons (`updater.sh` / `updater.ps1`), OS schedulers (`systemd`, `launchd`, Windows Task Scheduler), package-manager/installer adapters (`APT`, `RPM`, `Homebrew`, `FUNC`, tarball swappers), or GitHub/mirror downloaders.

---

## 2. System Context & Non-Negotiable Security Invariants

Off-chain validator hosts run an unprivileged or system-scheduled **read-only** polling job every 5 minutes against their local synced `algod`. They hold **no hot wallet keys** required for routine polling, never accept download URLs from on-chain state (each host enforces a local upstream repository whitelist), and verify every on-chain invariant inside a single bracketed ledger round—and again immediately before stopping `algod`.

Your smart contracts must uphold these invariants on every code path:

1. **Hashes & Metadata Only — Zero URLs:** On-chain state never stores URLs, domain names, IP addresses, or mirror locations. It commits only to SHA-256 binary/manifest digests, semantic versions (`major.minor.patch`), release classification flags, and 64-bit platform masks.
2. **Two-Party Authorization (Community Majority + Validator Delegate):** Admin approval of a release **never** upgrades a node by itself. Each validator's authorized low-value **delegate (`B`)** must explicitly book a release window for that node, or explicitly set an automatic upgrade tier covering that class of majority-approved release.
3. **Plain-`PAY` Cold/Mobile Owner UX:** A validator's stake owner wallet (`A`, e.g., in Pera Wallet on a phone) stays completely off the node and **never signs an application call** to authorize or revoke `B`. One ordinary standalone `PAY` transaction (no note, no group, no lease, no rekey, no close-out) creates a grant; one ordinary standalone `PAY` transaction revokes it.
4. **Zero Custodial Drainage & Strict AVM Hygiene:**
   - Every outer call on both applications must reject non-zero `RekeyTo`, unexpected `OnCompletion` actions (`DeleteApplication`, `OptIn`, `CloseOut`, `ClearState` abuse, or unauthorized `UpdateApplication`), and wrong argument counts before ABI dispatch.
   - Neither application can ever be deleted.
   - The Gate contract never sends ALGO or ASAs and never rekeys. Storage deposits sent to it stay in its application account to back box minimum balance requirements (MBR).
5. **Post-Quantum Compatibility:** Admins, the guardian, and validator delegates must work seamlessly whether backed by standard **Ed25519** keys or post-quantum **Falcon-1024** keys (`algokey pq`, including multi-transaction groups and higher outer transaction sizes/fees).

---

## 3. Target Stack & Hard AVM Budgets

- **Target VM & Compiler:** Algorand **AVM 13** using `@algorandfoundation/algorand-typescript` and `@algorandfoundation/puya-ts` (driven via `bun`), plus `#pragma version 13` TEAL for the stateless one-time escrow LogicSig template.
- **Hard Compiled Program Size Limits:**
  - **Gate (`Updater`):** `3` extra program pages — `approval.bin + clear.bin <= 8,192 bytes` total. (On Algorand, exceeding 8,192 bytes forces every caller or foreign-app referrer to supply extra program-read box/app references; stay strictly at `3` extra pages and reject any other schema at creation.)
  - **Delegation Registry (`DelegationRegistry`):** `1` extra program page — `approval.bin + clear.bin <= 4,096 bytes` total.
  - **Global State Schema:** At most `64` total global keys (`globalUints + globalByteSlices <= 64`), `0` local state keys on both contracts. Enforce exact expected schema and extra-page counts on creation.
- **Dynamic Opcode Budget Management:** Heavy paths (24-hour calendar search with cross-hour proximity scoring, 11-seat ballot/roster sweeps, SHA-512/256 Merkle payment proofs, multi-account `VoterParams` + inner grant queries) exceed the 700-opcode base AVM budget. Dynamically top up opcode budget via zero-fee inner transactions funded by caller fee pooling, while staying within AVM's 16-reference / access-list transaction limits.

---

## 4. Functional & Protocol Specification

### 4.1 Delegation Registry & Plain-`PAY` Stateless Escrow

#### One-Time Escrow (`D`) & Request Binding
- Enrollment derives a deterministic one-time stateless LogicSig program `D` embedding fixed-width parameters:
  - `owner` (`A`, 32 bytes),
  - `delegate` (`B`, 32 bytes; for revocation `B == A`),
  - `registryAppId` (uint64),
  - `settleBy` round (uint64 — a **short settlement deadline**, e.g. at most `1,200` rounds after the funding payment round and `<= grantExpiry`),
  - `requestDigest = sha256(genesisHash || request)` (32 bytes), where `request` encodes:
    - `kind` (`0` = grant, `1` = revoke),
    - `scope` (32-byte gate-bound node scope hash for grants; the original 32-byte grant ID / escrow address `D_orig` for revocations),
    - `nonce` (32 random bytes),
    - `grantExpiry` round (uint64).
- Ensure template substitution cannot trigger variable-length push encoding shifts (e.g., verify deterministic assembled bytecode length matching `#pragma autosalt false` so the Registry can reconstruct `D`'s exact program bytes on-chain and verify `Txn.sender == sha512_256("Program" || program)`).

#### Historical Standalone `PAY` Inclusion Proof
- Owner `A` funds `D` with one standalone `PAY` transaction on-chain.
- During settlement (`Global.round <= settleBy`), `DelegationRegistry` verifies on-chain that `A` itself sent that exact standalone `PAY` to `D` in an earlier block `round`:
  - Reconstruct canonical Algorand MessagePack `pay` bytes solely from validated scalar/address primitives (`amt`, `fee`, `fv`, optional `gen`, `gh = Global.genesisHash`, `lv`, `rcv = D`, `snd = A`, `type = "pay"` with `fv <= round <= lv`), guaranteeing the proven transaction carried **no note, group, lease, rekey, or close-out**.
  - Verify a domain-separated SHA-512/256 Merkle inclusion branch (`"TX"` transaction hash, `"TL"` leaf hash paired with its 32-byte block apply-data sibling, and `"MA"` internal branch nodes) against `op.Block.blkSha512_256TxnCommitment(round)`.

#### Settlement, Single-Use Replay Protection, Funding Quote & Short-Window Refund
- **Settlement group (3 transactions, all sent/signed by `D`, `RekeyTo == ZeroAddress`):**
  1. `Payment` from `D` to `DelegationRegistry` app address of exact new box MBR (`2,500 + 400 * (32 + boxSize)` microAlgos), no `CloseRemainderTo`.
  2. `ApplicationCall` (`NoOp`) to `DelegationRegistry` (`"settle"`) verifying proof, parameters, group shape, and capping total group fees (`txn0.fee + txn1.fee + txn2.fee <= 16 * Global.minTxnFee`).
  3. Zero-amount `Payment` from `D` with `CloseRemainderTo = B` (on grant, sweeping `B`'s fee budget) or `CloseRemainderTo = A` (on revoke, returning unused balance to `A`).
- **Exact `PAY` Quote:**
  - For **grants**: `Global.minBalance + grantBoxMBR + 16 * Global.minTxnFee + delegateReserve`, where `delegateReserve = 12 * (3 + 256) * Global.minTxnFee` (funding ~12 Falcon-1024 outer calls with full 256 inner-transaction budget allowance). Creates a 105-byte box at key `D`: `owner (32) || delegate (32) || scope (32) || grantExpiry (8) || active=1 (1)`.
  - For **revocations**: `A == B`, exact amount `Global.minBalance + tombstoneBoxMBR + 16 * Global.minTxnFee`. Creates a 1-byte tombstone box at `D_revoke` (so `D_revoke` cannot be replayed), verifies the target grant box exists with `grant.owner == A` and `grant.active == 1`, and updates `grant.active = 0` in place (never deleting the original grant box, so `D_orig` can never be re-settled).
  - Creating the box at `D` enforces **strict single-use consumption** of every escrow.
- **Unsettled Refund Path (Decoupled from Grant Expiry):**
  - If `A`'s payment misses AVM's block-commitment lookback window (~1,000 rounds), or has a wrong amount/sender/note, `D` must **not** lock `A`'s ALGO until `grantExpiry` (which may be 1–2 years out).
  - Once `Txn.firstValid > settleBy`, `D` permits a standalone (`GroupSize == 1`) zero-amount `Payment` with `Fee <= Global.minTxnFee`, `RekeyTo == ZeroAddress`, and `CloseRemainderTo == A`.
- **Grant Verification Query (`"grant"`):**
  - Callable via inner transaction by the Gate: given a 32-byte grant ID `D`, asserts the grant box exists, `active == 1`, and `grantExpiry >= Global.round`, and logs ABI return prefix `0x151f7c75` followed by the 105-byte grant record.

#### Node Scopes (Native Multi-Account & Réti Staking Pools)
Scope hashes must be domain-separated by protocol version and Gate application ID (`sha256("NodeUp/v1" || uint64_be(gateAppId) || descriptor)`):
- **Native Validator Node:**
  - Identified by `1..N` participating accounts on the host, passed as concatenated 32-byte public keys strictly sorted in unsigned byte order (`members`, rejecting empty, unsorted, or duplicate keys).
  - Permit key: `'n' || sha256(members)`. Scope commits to this permit key.
  - Requires one live grant per account in `members` (same order), all naming the **same** delegate `B` and expiring at or after the required round.
- **Réti Staking Pool Node:**
  - Identified by `(validatorId > 0, nodeSlot in 1..8)` and `expected` (`byte[24]`, the 3 assigned pool app IDs as big-endian `uint64`s, `0` for unused slots).
  - On MainNet (`Global.genesisHash == base64("wGHE2Pwdvd7S12BL5FaOP20EGYesN73ktiC1qzkkit8=")`), `Gate.create` must require `retiRegistry == 2714516089`. On other networks, `0` disables Réti calls.
  - Gate queries the Réti Validator Registry via inner calls to:
    - `getValidatorOwnerAndManager(uint64)(address,address)` -> extracts the live 32-byte `owner`.
    - `getNodePoolAssignments(uint64)((uint64[3])[8])` -> verifies `nodeSlot`'s 24-byte slice equals `expected`.
  - Derives each non-zero pool's Algorand application address (`sha512_256("appID" || uint64_be(poolAppId))`), sorts them in ascending unsigned byte order (`poolMembers`), sets permit key `'r' || uint64_be(validatorId) || uint64_be(nodeSlot)`, and verifies a live grant from `owner` for `scope(permitKey || expected || sha256(poolMembers))`.

---

### 4.2 Governance, Release Proposals, Rejects, Holds & Attestations

#### Roles & Activity Tracking
- **Admin Seats (Governors):** Odd seat count of `3, 5, 7, 9, or 11` distinct, non-zero addresses.
  - Stored by seat index (`0 .. seats-1`), along with a packed `seen` byte array recording each seat's last active round (`0` initially).
  - Every accepted call a seat signs *as a seat* (votes, `reject`, `abstain`, `hold`, `withdrawVote`, `checkIn`, `attestRelease`, `proposeRelease`, and `pause`) updates its `seen` round.
  - `replaceAdmins(sequence, newAdmins)` replaces the entire roster (and may change seat count among `3, 5, 7, 9, 11`), carrying over `seen` timestamps for retained addresses to their new seat indices, clearing excess seat/vote keys, deleting the active-hold pointer of evicted addresses (while leaving their running hold entry active in the hold box until natural expiry), and incrementing `epoch`.
- **Guardian:** 1 non-zero address, rotatable via majority `rotateGuardian(sequence, newGuardian)` (which also increments `epoch`). May pause alone; has no voting or veto power unless it also holds a seat.
- **Automated Attesters:** `0..5` slots configured via majority `setAutoAttesters(sequence, keys, earlyThreshold)` (`keys.length <= 5`, `earlyThreshold <= keys.length`). Increments `attesters` generation counter (voiding older-generation vouches). Automated attesters can call **only** `proposeRelease` (non-binary-only) and `attestRelease`. If an address holds both an admin seat and an attester slot, it always acts as the admin seat (`automated = 0`).

#### Sequence-Bound Majority Voting
- Monotonic `sequence` (starts at `1`). Every vote quotes `sequence` (`stale governance sequence` otherwise) and stores `ballot = sha256(selector || uint64_be(sequence) || canonicalPayload)` in that seat's single ballot slot (replacing any prior ballot by that seat).
- `withdrawVote(sequence)` deletes the caller's ballot (and ends their running hold early, if any) without advancing `sequence`.
- `abstain(sequence)` and `checkIn()` stamp seat activity and emit events without modifying ballots or holds.
- Below threshold: stores ballot and emits `Vote`. At threshold: executes the action atomically in the same transaction and increments `sequence` (retiring all concurrent pending ballots).

#### Release Proposals (`proposeRelease`)
- Signature: `(major, minor, patch, manifest: byte[32], digests: bytes, flags: uint8, masks: bytes)`.
- Callable by any admin seat or automated attester, preceded in the transaction group by an exact caller-to-Gate `Payment` covering new box MBR.
- `digests`: `1..8` concatenated 32-byte `algod` SHA-256 digests (`32..256` bytes, multiple of 32).
- `masks`: `1..8` concatenated 8-byte big-endian platform bitmasks (same count/order as `digests`); every mask must be non-zero and pairwise disjoint (`(acc & mask) == 0`).
- `flags` (`0..7`):
  - Bit `0` (`1`): `critical`
  - Bit `1` (`2`): `consensus` (protocol upgrade)
  - Bit `2` (`4`): `binary-only` (closed-source signed hotfix prior to source publication). **Rule:** `binary-only` requires `critical` (`bit 0` set, so flags `4` and `6` are invalid) **and** must be called by an admin seat (never an automated attester). It also immediately marks every listed digest's early record as `blocked | binaryOnly` (charging early-record MBR in the deposit for any digest without an early record yet).
- Written once to box `'p' || manifest || flags` (`manifest already proposed` if present) and never modified or deleted. Emits `ReleaseProposed`.

#### Release Approval (`approveRelease` & `removeRelease`), Rejects & Holds
- **`approveRelease(sequence, target, manifest, flags)`:**
  - First verifies `target` is listed in proposal `'p' || manifest || flags` (`release not proposed` otherwise).
  - Ends the caller's own running hold (if any), then refuses with `release on hold` if any *other* address has an unexpired hold (`until > Global.round`) in hold box `'H' || target`.
  - **Quorum rule with Rejects:** With `seats >= 5`, each seat currently holding a matching reject ballot (`'-' || ballot`) raises the required approvals by `1` (`approvals > seats / 2 + rejects`). With `seats == 3`, rejects count `0` toward the threshold (only replacing that seat's vote). Every non-approval governance method uses plain majority (`approvals > seats / 2`).
  - On quorum: enforces at most `64` active release boxes `'t' || target` (re-approving an existing `target` updates it in place without taking a new slot) and writes `approvalTxId (32) || manifest (32) || flags (1) || major (8) || minor (8) || patch (8) || targetPlatformMask (8)` (97 bytes, funded from Gate account reserve). Emits `ReleaseApproved`.
- **`removeRelease(sequence, target)`:**
  - Plain majority vote; requires `'t' || target` exists; deletes `'t' || target`, decrements `releases`, and permanently marks `target`'s early record `blocked` (Gate account absorbs new early-record MBR if none existed). Emits `ReleaseRemoved`.
- **`reject(sequence, target, manifest, flags)`:**
  - Admin seat only; ends caller's running hold (if any); writes `'-' || approveBallot` into caller's ballot slot; emits `Rejected`. Accepted even while `target` is on hold.
- **`hold(target)` & `setHoldRounds(sequence, rounds)`:**
  - `holdRounds` defaults to `30,900` (~24h) and is majority-configurable in `[1_300, 216_000]` (~1h to ~7d) for future holds.
  - `hold(target)` (admin seat only, with exact preceding MBR deposit payment):
    - Ends caller's previous active hold (at most one active hold per seat at a time).
    - Scans `'H' || target` (40-byte entries: `holderAddress (32) || untilRound (8)`, max `32` entries = `1,280` bytes, never deleted). Refuses with `hold already used` if `Txn.sender` ever held `target` before—even if expired, ended early, or across roster eviction/readmission.
    - Appends `(Txn.sender, Global.round + holdRounds)`, permanently marks `target`'s early record `blocked` (adding new early-record MBR to required deposit when absent), records active-hold pointer `'h' || Txn.sender`, deletes caller's current ballot, and emits `Held`.
    - No majority vote, guardian, pause, or policy change can cancel or shorten a running hold. Only the holder ends it early via `approveRelease`, `reject`, `withdrawVote`, or another `hold` (emitting `HoldEnded`).

#### Attestations & Early Path (`attestRelease`)
- Signature: `(target, manifest, flags, verdict: uint8, report: byte[32])` with `verdict` in `0..3` (`0` = reproduced, `1` = tested, `2` = concern, `3` = official). Emits `Attested`.
- Verdict `2` (`concern`) from **any** seat or automated attester permanently marks `'e' || target` as `blocked` (caller pays early-record MBR if `'e' || target` did not exist).
- Verdicts `0, 1, 3`:
  - From an admin seat: event + activity stamp only.
  - From an automated attester slot `0..4`: verifies `target` is in proposal `'p' || manifest || flags` and `flags` lacks `binary-only`. Updates early box `'e' || target` (`manifest (32) || flags (1) || vouchBits (1) || marks (1) || generation (8)`, 43 bytes; first vouch pays 32,900 microAlgo MBR):
    - If `marks != 0`, keeps blocked state unchanged.
    - If `'e' || target` already exists with *different* `(manifest, flags)`, attester disagreement permanently marks it `blocked`!
    - If `generation != this.attesters`, resets `vouchBits` to `1 << slot` under the current generation; otherwise ORs `1 << slot` and emits `EarlyVouched`.

---

### 4.3 Emergency Pause & Majority Resume

- `cycle` starts at `0` (even = active, odd = paused); `consent` starts at `Gate.create`'s `Txn.txId`.
- **`pause()`:** Callable by `guardian` or any single admin seat when `cycle` is even (`already paused` if odd). Advances `cycle += 1` and `sequence += 1` (retiring all pending ballots), emits `Paused`.
- **`resume(sequence)`:** Plain majority vote when `cycle` is odd (`not paused` if even). Advances `cycle += 1`, sets `consent = Txn.txId`, increments `sequence`, emits `Resumed`.
- While paused, all new manual and automatic bookings fail (`paused`), while `cancel`, `cancelReti`, `setLevel`, governance votes, and matured `upgrade()` / `renounce()` calls continue to work.

---

### 4.4 Dual 24-Hour Stake-Paced Upgrade Calendar

All bookings share a single 3,200-byte box `"calendar"` (`25` hourly ring-buffer rows × `128` bytes, created lazily on first booking from the Gate's balance) covering the current UTC hour (`now / 3600`) and the next `24` UTC hours without wrapping collisions or manual garbage collection. Each row is tagged by `hour = unixTimestamp / 3600`; stale ring rows from >24h ago have an older `hour` tag and read as empty (`0`) until overwritten.

#### Stake Calculation
- Sum `op.VoterParams.voterBalance(account)` over **online** accounts only in the node's member set (`total`), against `supply = op.onlineStake()` (`supply > 0 && total <= supply`).
- Compare unrounded share strictly against `smallThreshold` (default `10,000` millionths = `1%`, configurable `1..100,000` via `setSmallPolicy`):
  - `total * 1,000,000 < supply * smallThreshold` (128-bit / `BigUint` arithmetic) -> **Small-validator calendar** (note: exact `1%` is **not** small).
  - Otherwise compute `weight = ceil(total * 1,000,000 / supply)` using 128-bit `mulw` / `divmodw` -> **Stake-weighted calendar**. Refuse if `weight == 0 || weight > 100,000` (`node exceeds hourly capacity`, i.e., `> 10%` of online stake on one node).

#### Small-Validator Calendar (`< threshold`)
- Configurable via `setSmallPolicy(sequence, ordinary, maximum, threshold)` (`1 <= ordinary <= 60`, `maximum >= ordinary`, defaults `ordinary = 15`, `maximum = 20`, `threshold = 10,000`).
- **Priority (`requested == 1`):** Starts immediately (`start = now`) in `currentHour` if `hourCount < maximum` (`requested hour full` otherwise). Window ends at `min(start + 300, (hour + 1) * 3600)`.
- **Ordinary (`requested == 0` for earliest, or aligned UTC hour `requested % 3600 == 0` in `[currentHour + 1, currentHour + 24]`):**
  - Searches from `currentHour + 1` (or checks only the requested hour, refusing with `requested hour full` rather than moving silently) while `hourCount < ordinary`.
  - Tracks occupied minutes in a 64-bit bitmask per hour and selects the first unoccupied minute (`candidate <= now + 86,400`) in **binary-subdivision order** (0, 1/2, 1/4, 3/4, 1/8, 3/8, 5/8, 7/8, ... of `ordinary` mapped across the 60-minute hour, e.g. `0, 28, 12, 44, 4, 20, 36, 52, ...` at `ordinary = 15`) so sparse bookings spread across the entire hour and previously booked minutes retain valid bit positions across policy updates.
  - Window is `[start, min(start + 300, (hour + 1) * 3600))`.

#### Stake-Weighted Calendar (`threshold .. 10%`)
- Refuses `requested == 1` (`priority requires a small validator`).
- Valid 5-minute buckets are `[first, last]` where `first = now / 300 + 1` and `last = (now + 86,400) / 300`. Explicit `requested` must be a 3600-aligned UTC timestamp within `[first / 12, last / 12]`.
- An hour has capacity when `hourTotal + weight <= 100,000` (`10%` of online stake).
- **Growth cushion:** Configurable `growthReserveBps` (default `500` = `5%`, range `0..10,000` via `setGrowthReserve`). Reserves `charge = min(100,000 - hourTotal, weight + ceil(weight * growthReserveBps / 10,000))` so reward accrual or minor network stake drops before activation do not invalidate the node's window.
- **Cross-hour de-clustering:** Within the chosen hour (`12` five-minute buckets), picks the valid bucket `b` in `[first, last]` minimizing triangular proximity overlap across `+-8` buckets (`+-40` minutes) **across UTC hour boundaries**:
  `score(b) = 9 * used(b) + sum_{d=1..8} (9 - d) * (used(b - d) + used(b + d))`
  (ties pick the earliest bucket). Window is `[b * 300, b * 300 + 300)`.

#### Pre-Start Refunds
- Replacing or cancelling a booking whose `start > Global.latestTimestamp` atomically returns its count & minute bit (small calendar) or `charge` from both the hour total and 5-minute bucket (stake-weighted calendar). Once `start <= Global.latestTimestamp`, the charge stays permanently in that hour.

---

### 4.5 Manual Bookings, Release Tiers, Automatic Levels & Owner-Safe Cancellation

#### One-Time Per-Node Permit & Receipt MBR Pattern
- Each validator node has a permit box `key` (`'n' || sha256(members)` or `'r' || validatorId || nodeSlot`) and a 16-byte receipt box `'b' || key` (`start (8) || weight (8)`).
- On a node's very first booking (or very first `setLevel`), no receipt box `'b' || key` exists yet: the caller must include an exact preceding `Payment` covering the combined MBR of **both** `key` and `'b' || key`.
- When a booking is later replaced, `'b' || key` already exists (no deposit required, previous unstarted reservation refunded first). When a booking is cancelled, `key` is deleted and `'b' || key` is **kept** (overwritten with 16 zero bytes) so future bookings or automatic bookings for that node never require another deposit!

#### Manual Bookings (`bookNative` & `bookReti`)
- Callable by authorized delegate `B` when active (`cycle % 2 == 0`), `until` in `(Global.round, Global.round + 60,000]` and `<=` every grant's expiry, and `consent == this.consent`.
- `mode` (`0..2`):
  - `0` (**normal**): `'t' || target` exists, matches `approvalId`, and lacks `binary-only` flag.
  - `1` (**early**): `'t' || target` does **not** exist yet (`release approved, book it without early`), `approvalId` is 32 zero bytes, `this.early > 0`, and `'e' || target` exists with `marks == 0`, `generation == this.attesters`, and `popcount(vouchBits) >= this.early`.
  - `2` (**binary-only acknowledged**): `'t' || target` exists, matches `approvalId`, and **has** the `binary-only` flag (`binary-only release needs acknowledgement` if mode `0`, `release is not binary-only` if mode `2` on non-binary-only).
- Writes permit box committing to `target`, `approvalId` (zero for early), `manifest`, `until`, `cycle`, `kind = mode`, `sha256(members)`, `start`, `end`, `weight`, and node/delegate/grant tail, and logs `GateOpened(delegate, target, until, cycle)` (native) or `RetiGateOpened(validator, node, target, until)` (Réti).

#### Automatic Upgrades by Level (`setLevel` & `bookAuto`)
- **`setLevel(validator, node, expected, members, grants, level, platform, declined)`:**
  - Callable by delegate `B` (even while paused; no prior booking required) with `level` in `0..3`, `platform` in `0..63`, and `declined` (`byte[32]`, zero for none):
    - `0` (`manual`): takes nothing automatically.
    - `1` (`critical`): covers approved flags with `critical` (`1, 3, 5, 7`).
    - `2` (`no-consensus`): covers `critical` OR releases without `consensus` (`0, 1, 3, 5, 7`, i.e., excludes non-critical consensus flag `2`).
    - `3` (`all`): covers every approved flag value.
  - If an automatic booking (`kind == 3`) is currently active on `key`, setting `level == 0`, lowering `level` below the stored level, or setting `declined == bookedTarget` immediately cancels that automatic booking (refunding future calendar capacity; manual bookings `kind in 0..2` are untouched).
  - Emits `LevelSet`. If `level == 0` and `declined == 0`, deletes `'l' || key` and returns. Otherwise writes `'l' || key` (charging exact MBR for `'l' || key` if new, plus permit+receipt MBR and writing an empty `'b' || key` receipt if the node has never booked before), preserving `lastAutoBooking` tracking (`lastApprovalId, lastVersion, lastCycle, rebookCount`) across level edits.
- **`bookAuto(target, validator, node, expected, members)`:**
  - Callable by **any account** with **no deposit payment** when unpaused (`cycle % 2 == 0`).
  - Checks in order:
    1. `'t' || target` is majority-approved (never takes the early path).
    2. `'l' || key` exists, `level` covers `release.flags`, `target != declined`, and `(release.platformMask >> platform) & 1 == 1`.
    3. **Anti-reroll & same-version rules:**
       - Same `(approvalId, version, cycle)` as `lastAutoBooking`: allowed **only** as a rebook after the existing `kind == 3` permit's window/expiry has finished (`end <= latestTimestamp || until < round`), up to at most `3` rebooks (`tries <= 3`). If the delegate cancelled, declined, or replaced it, same-approval rebooking in the same cycle is refused (`already booked or older`).
       - Different `(approvalId, version, cycle)`: allowed only when advancing to a strictly higher `version`, OR the same `version` in a later `cycle` (after a pause/resume), OR in the same `cycle` for a non-`binary-only` release (enabling the one-way transition from a `binary-only` hotfix to its public-source build while refusing same-cycle `binary-only` re-booking). Also refuses with `manual booking pending` if an unfinished manual permit (`kind != 3`) of the current `cycle` is present.
    4. Every grant stored in `'l' || key` is live in `DelegationRegistry`, all name one `delegate`, and the earliest grant expiry is at least `34,000` rounds ahead (`grant expires too soon`).
  - Caller chooses **nothing**: books `requested = 0` (earliest free window, never priority), `until = min(earliestGrantExpiry, Global.round + 60,000)`, `kind = 3`, and records the **grants' `delegate`** (not `Txn.sender`!) in the permit and `GateOpened` / `RetiGateOpened` event, followed by `AutoBooked(key, target)`.

#### Owner-Safe Cancellation (`cancel` & `cancelReti`)
- Works whether the Gate is active or paused.
- Must allow cancellation **both**:
  1. By the delegate `B` presenting live grants, **and**
  2. Directly by a **validator owner `A`** — even after grants have been revoked or expired — so an owner cutting off a compromised delegate can immediately clear a queued upgrade and return unstarted calendar capacity:
     - Native (`cancel(members, grants)`): when `grants` is empty, succeeds if a permit box `'n' || sha256(members)` exists and `Txn.sender` is one of the 32-byte member accounts in `members`.
     - Réti (`cancelReti(validator, node, expected, grant)`): when `Txn.sender` equals the current live `retiOwner(validator)`, verifies the existing Réti permit matches `(expected, grant)` and cancels without needing a live grant.

---

### 4.6 Timelocked Contract Upgradeability & Permanent Renunciation

Deploying a new Gate or Registry application ID would force every validator to pay and scan new grants. Both contracts therefore support transparent, timelocked upgrades governed by the Gate's admin majority—plus irreversible renunciation:

1. **Same-Creator 1-to-1 Binding:**
   - `DelegationRegistry` is created first (`gate = 0, format = 1, done = 0`).
   - `Gate.create` takes `wait` (`900 <= wait <= 31_536_000` seconds, i.e., 15 minutes to 1 year; fixed forever at creation) and `delegationRegistry`, verifies `delegationRegistry != 0` and its `appApprovalProgram` / `appClearStateProgram` match the compiled Registry bytecode hashes, initializes `format = 2, epoch = 0, renounced = 0`, and submits an inner `"bind"` call.
   - `Registry.bind` requires `Global.callerApplicationId != 0`, `appCreator(callerAppId) == Global.creatorAddress`, and `this.gate == 0`, setting `this.gate = callerAppId` once for good.
2. **Paged Program Hash:**
   - Programs are committed via the SHA-512/256 of the concatenated SHA-512/256 digests of each 4,096-byte page of the compiled bytecode (matching `Txn.approvalProgramPages(i)` / `Txn.clearStateProgramPages(i)` on-chain). Provide a standalone `contract/program-hash.sh` utility that computes hex + base64 upgrade hashes from `.bin` or `.teal` files.
3. **Approving & Cancelling Decisions (`approveUpgrade` & `cancelUpgrade`):**
   - `approveUpgrade(sequence, target, approvalHash, clearHash, sourceCommit, extraPages, globalUints, globalByteSlices, format)`:
     - Refuses if `renounced != 0`.
     - `target`: `0` = Gate (`upg0`), `1` = Registry (`upg1`), `2` = Renounce all upgrades (`upg2`).
     - Target `2` requires hashes, sizes, and `format` all zero (`renounce takes no program`). Targets `0` and `1` require `format != 0` and `globalUints + globalByteSlices <= 64` (`0, 0, 0` keeps current schema/page sizes on update).
     - Plain majority vote (holds and rejects do not apply); stores the 116-byte record `decision (100) || readyTime (8, Global.latestTimestamp + wait) || epoch (8)` under `upg0` / `upg1` / `upg2` (overwriting any prior pending decision for that target and restarting the wait), emitting `UpgradeApproved`.
   - `cancelUpgrade(sequence, target)`: plain majority vote deleting a pending `upg{0,1,2}` record and emitting `UpgradeCancelled`.
4. **Execution Guards (`upgrade` & `renounce`):**
   - Anyone can execute once matured—even while paused (no guardian or minority veto):
     - `renounced == 0` (`upgrades were given up`),
     - Decision exists (`no approved upgrade`),
     - `decision.epoch == gate.epoch` (`approved before the keys changed` — rotating admins or guardian voids pending upgrades!),
     - `Global.latestTimestamp >= readyTime` (`still waiting`),
     - `Global.latestTimestamp <= readyTime + 2_592_000` (`lapsed` after 30 days).
   - **Gate (`upgrade()`, `UpdateApplication`):** verifies paged approval hash, paged clear hash, and exact `(extraProgramPages, globalNumUint, globalNumByteSlice)` fields on the `UpdateApplication` transaction; updates `this.format = decision.format`, deletes `upg0`, and logs `Upgraded(approvalHash, clearHash, sourceCommit, format)`.
   - **Registry (`UpdateApplication` with arg `"upgrade"` and Gate in foreign apps):** reads `renounced`, `epoch`, and `upg1` from `this.gate`, enforces the same readiness + bytecode/size checks, verifies `readyTime != this.done` (`upgrade already executed` to block replay since `upg1` stays on the Gate), sets `this.done = readyTime` and `this.format = decision.format`, and logs `Upgraded`.
   - **Renounce (`renounce()`, `NoOp` on Gate):** checks `upg2` readiness, sets `renounced = 1`, deletes `upg0`, `upg1`, and `upg2`, and emits `Renounced(latestTimestamp)`. Permanently disables all future Gate and Registry upgrades.

---

## 5. Required Deliverables

Organize your repository cleanly with:

1. **`contract/`**
   - Modular Algorand TypeScript sources (`updater.algo.ts`, `calendar.algo.ts`, `upgrade.algo.ts`, `delegation/registry.algo.ts`, `delegation/proof.algo.ts`) and `delegation/escrow.teal`.
   - `package.json` with reproducible `bun` build scripts targeting AVM 13 (`--target-avm-version 13`).
   - Committed compiled outputs (`approval.teal`, `clear.teal`, `Updater.arc56.json`, `delegation/approval.teal`, `delegation/clear.teal`) and SHA-256 pin files (`contract-pins.json`, `delegation-pins.json`).
   - `program-hash.sh`: computes the 4,096-byte paged SHA-512/256 upgrade commitment hash of a `.teal` or `.bin` file.
   - `artifacts.py` (with `--check` mode): verifies deterministic compiler outputs, checks program byte sizes against the `8,192`-byte and `4,096`-byte ceilings, ensures any hand-logged ARC-28 events are present in `Updater.arc56.json`, and **statically parses the generated TEAL** to assert every `itxn_begin .. itxn_submit` sequence is strictly an expected opcode-budget top-up, delegation `bind`/`grant` call, or pinned Réti registry read selector (zero unexpected inner transactions).
2. **`tests/`**
   - An AVM refusal-mapping helper (using compiled TEAL source maps / ARC-56 PC info) so negative on-chain tests assert the **exact contract assertion message or refusal line**, never passing on an accidental `logic eval error` (such as a missing box reference).
   - Executable private-ledger suites spinning up ephemeral local AVM 13 networks (`goal network create --devMode` and multi-transaction block consensus networks):
     - **Delegation & Escrow suite:** standalone `PAY` Merkle proofs (including blocks containing multiple sibling transactions), Ed25519 and **Falcon-1024** (`algokey pq`) delegates, rejections of notes/leases/rekeys/wrong amounts/wrong senders, single-use replay prevention, unsettled refund before vs. after `settleBy`, revocation, multi-account native scope, and Réti mock-registry 3-pool scope.
     - **Governance & Worst-Case Limits suite:** `3, 5, 7, 9, 11` odd seat quorums, blocking-minority `reject` thresholds (`5..11` seats vs `3` seats), per-address permanent hold history up to a full 32-hold table, roster eviction/readmission hold behavior, `proposeRelease` (`1..8` digests, disjoint masks, `binary-only` seat/critical restrictions), `pause`/`resume` consent rotation, and `goal clerk simulate` opcode-budget + MBR measurements at maximum load (11 seats, 64 approved releases, 32 holds, 44+ global slices).
     - **Calendar & Release Tiers suite:** `< 1%` small-validator binary-subdivision minute ordering + priority quota + `1%` exact boundary, `1%..10%` stake-weighted 10% hourly cap + 5% growth cushion + cross-hour 40-minute proximity de-clustering, `> 10%` refusal, pre-start vs. post-start cancellation refunds, owner-direct cancellation after grant revocation (native and Réti), early vouches & all permanent early-path brakes (`concern`, `hold`, `removeRelease`, `binary-only` proposal, attester manifest/flag disagreement, attester generation bump), `setLevel` (including while paused) and permissionless `bookAuto` (flag coverage matrix across levels `0..3`, platform bitmask, declined digest, 3-rebook ceiling, same-version `binary-only -> public` transition, pending manual booking protection).
     - **Timelocked Upgradeability suite:** Gate & Registry upgrades, foreign-creator `bind` rejection, `wait` floor/ceiling checks, dev-mode block-timestamp jumps (`before ready`, `exact ready`, `30d + 1s lapse`), `replaceAdmins` / `rotateGuardian` `epoch` invalidation, non-zero schema MBR transfer vs. `0,0,0` size preservation, Registry `done` replay protection, same-group post-upgrade execution, and irreversible `renounce()`.
3. **`docs/`**
   - Complete protocol specification for off-chain implementers and auditors: roles & trust boundaries, exact global state keys, every box name and byte-level binary layout, exact microAlgo MBR & fee formulas, ABI method & ARC-28 event tables, deployment & upgrade runbooks, and the single-round consistent read verification checklist that read-only validator polling clients must implement.

---

## 6. Verification Bar (Definition of Done)

Do not stop at writing code or mock tests:

1. Build both contracts with `bun` and pass `python3 contract/artifacts.py --check` and `goal clerk compile` on all generated TEAL programs, printing the exact compiled byte sizes and remaining headroom under the `8,192`-byte (Gate) and `4,096`-byte (Registry) limits.
2. Execute every private-ledger test suite end to end against a real local `algod` AVM 13 network until all tests pass cleanly.
3. Perform **mutation verification**: temporarily mutate at least 15 distinct critical security guards one at a time in scratch copies (e.g., reject threshold math, hold permanent-per-address check, early-path disagreement block, `bookAuto` same-version binary-only direction and grant-expiry floor, pre-start vs. post-start calendar refund guard, `epoch` check on upgrades, Registry `done` replay guard, Merkle payment fields, `settleBy` refund bound) and verify that your test suites catch and fail every single mutant before restoring the clean verified tree.
