# Prompt: NodeUp smart contracts from scratch

Model test prompt: build only the on-chain part of NodeUp (the gate contract, the delegation registry and the grant
escrow), with no access to our implementation.

## How to run the test

- Start in an empty directory that has no NodeUp checkout, and give the model no access to this repo. With the
  existing `contract/` or `docs/` in reach, the run becomes a copy job.
- Paste everything below the line as the first message. Answer its questions only from this file. If the file does
  not settle a question, note it as a gap in this prompt.
- Compare the result with our `contract/` on: program size, the requirements met (its own checklist, re-checked),
  the test coverage and the soundness of the security argument. Do not compare method names or storage layouts:
  the prompt leaves those to the model on purpose.
- The run needs bun and the Algorand 5.1.1 tools (`goal`, `algod`, `algokey`) installed. Our baseline compiler is
  puya-ts 1.3.1; the compiler version changes the byte count you compare.

---

You are building the smart contracts of **NodeUp**, an updater for Algorand validator nodes. A shell-script client
on each node (not your job) polls the chain every five minutes. It installs a new `algod` only when the contracts
say three things: a majority of community admins approved that exact build, the validator's own delegate booked it
for that node, and the node's start window is open. Your job is the on-chain part only. Write the contracts, their
tests on a private ledger and a short design document.

## Scope

In scope:

1. **Gate**: an Algorand application holding governance, release approvals, bookings, the upgrade calendar and the
   contract-upgrade procedure.
2. **Delegation registry**: an application that records which delegate account a validator's owner wallet has
   authorized.
3. **Grant escrow**: a LogicSig template through which the owner wallet authorizes or revokes a delegate with one
   plain payment.
4. Tests on a private ledger, plus build, size and hash tooling for the programs.

Out of scope: the node client, installers, the scheduler, release manifests and their tooling, telemetry and any
UI. Where the client matters, the "What a node reads" section below gives what it needs from the chain.

## Environment

- Algorand TypeScript compiled with puya-ts (`@algorandfoundation/algorand-typescript` and
  `@algorandfoundation/puya-ts`, pinned to exact versions; 1.3.1 is the baseline), targeting AVM 13. Hand-written TEAL is acceptable for
  the escrow LogicSig.
- Bun for all JS tooling (`bun install`, `bun run`, `bun test`). No npm, pnpm, yarn, vitest or jest.
- Algorand 5.1.1 tools (`goal`, `algod`, `algokey`) on `PATH`, for a private dev-mode ledger. Dev mode can move
  block time forward, so multi-day waits can be tested in seconds.
- Use maintained libraries (algosdk, AlgoKit utils) for clients and tests. Do not hand-write msgpack, ABI encoding
  or transaction signing in the tests.
- Put scratch files in the project directory. Never use `/tmp`.

## Parties

| Party | Count | Notes |
|---|---|---|
| Admin seat | 3, 5, 7, 9 or 11 (odd) | One account per seat. Votes on everything a majority decides |
| Guardian | 1 | Can only pause. May also hold a seat |
| Automated attester | 0 to 5 slots | Keys named by a majority. Can only publish verdicts and propose releases |
| Creator | 1 | Sets the first admins, the guardian, the registries and the upgrade wait at creation, and nothing after that |
| Validator owner wallet (A) | One per participation account | Holds the stake. Its key never touches the node. It signs only plain payments for NodeUp, never an application call |
| Delegate (B) | One per grant | A low-value account on or near the node. Books upgrades for the node. Can be a Falcon-1024 account |
| Anyone | Any account | Can carry out an approved contract upgrade after its wait, and can trigger the automatic bookings described below |

A node is either:

- **native**: a set of 1 or more participation accounts on one host. For automatic bookings, up to 5 accounts.
- **Réti pool node**: a slot 1 to 8 of a validator in the Réti staking-pool registry, holding up to 3 pools. The
  gate reads the owner and the node's pool assignment from the Réti registry application. On mainnet that registry
  must be application `2714516089`; refuse any other value there at creation. A gate may also run with Réti
  disabled.

## Requirements

### Governance

- A decision passes when more than half of the seats cast byte-identical votes. A vote covers the decision type,
  the current governance sequence number and the exact arguments.
- Every vote quotes the current sequence. A stale sequence is refused. The sequence goes up by one when a decision
  executes and on every pause. Both retire every pending ballot.
- Each seat holds one live vote. A new vote replaces its previous one, even on another decision. A seat can
  withdraw its own vote.
- The vote that reaches the majority executes the decision in the same transaction. A vote below the majority is
  stored and logged.
- Majority decisions: approve or remove a release, replace the admin list (including the seat count), rotate the
  guardian, set the calendar policy, set the hold length, set the automated attesters and the early threshold,
  resume after a pause, and approve or cancel a contract upgrade or the permanent end of upgrades.
- Any single seat, alone: pause, propose a release, reject a release, hold a release, abstain, check in, attest.
- **Reject**: a vote against one release approval (same binary, manifest and flags). With 5 or more seats each
  reject raises the approvals needed by one. With 3 seats rejects count zero. Rejects affect release approval only.
- **Hold**: one seat blocks new approvals of one binary by everyone else, for a hold length L (default 30,900
  rounds; the majority sets 1,300 to 216,000, and a new L applies to later holds only).
  - Each address can hold a given binary once, ever.
  - A seat holds one binary at a time.
  - A binary takes at most 32 holds in total.
  - Only the holder can end a running hold early. No majority, guardian, pause or admin change can end or shorten
    it, and an admin removed while holding keeps the hold until it expires.
  - Placing a hold deletes the seat's current vote.
  - A hold does not block rejects, removals, bookings of an already-approved release or other decisions.
  - The holder ends its running hold with its own vote about releases: an approval of any release, a reject, a
    withdrawal, or a hold on another binary. Its approval of the held binary counts at once. Abstain, check-in,
    attest, propose, pause and votes on other decisions leave the hold running.
  - The holder pays the storage the hold needs.
- **Abstain and check-in** only record that the seat's key is live. Every call a seat signs as a seat records the
  seat's last active round, readable on-chain.
- Pause stops all new bookings. A pause cannot be repeated while the gate is paused. A pause does not stop a
  contract upgrade.
- Resume issues a new **consent** value (for example, the resume transaction's ID). Every booking must quote the
  current consent. Bookings from before a pause stop counting.

### Releases

- **Proposal**: one seat or automated attester puts one release manifest on-chain: the manifest's SHA-256, the
  version (major, minor, patch), 1 to 8 `algod` binary SHA-256 digests with a non-zero, non-overlapping 64-bit
  platform mask each, and a flags byte. The proposer pays its storage.
  - A proposal is written once and is never changed or deleted.
  - The same manifest can be proposed again with other flags.
- **Flags**: bit 0 critical, bit 1 consensus upgrade, bit 2 binary-only release (source code delayed). Every other
  bit must be 0. Binary-only requires the critical bit, and only a seat can propose it, never an automated
  attester.
- **Approval**: a release approval names the binary, the manifest and the flags. Only a binary listed in that
  manifest's proposal with those flags can be approved. At most 64 approved releases at a time. The approved record
  carries what a node needs (see below). Approving a binary again under other flags or another manifest replaces
  its record and gives it a new approval identity.
- **Attestation**: a seat or automated attester publishes a verdict on a release: 0 reproduced, 1 tested,
  2 concern, 3 official upstream file. It also publishes a report hash.
- **Early path**: a release that is not yet approved opens for manual early booking once the number of vouches from
  the current set of automated attesters reaches the early threshold. A vouch is an automated verdict of 0, 1 or 3.
  The threshold is 1 at creation; 0 turns the path off.
  - These close the early path of that binary for good: a concern from anyone, a hold, a removal, a binary-only
    proposal of it, or two attesters vouching for different manifests or flags.
  - After that, only the majority's approval makes the binary bookable.
  - A new attester set voids every earlier vouch.
  - Automatic bookings never use the early path.
  - The early threshold cannot exceed the number of attester slots in use.
  - A key that holds both a seat and an attester slot acts as the seat: its verdict is not a vouch.

### Delegation

- The owner wallet A grants a delegate B with one plain payment (no note, lease, rekey or group) to a one-time
  escrow address. The escrow is derived from A, B, the registry, a settlement deadline and the hash of a request.
  The request holds the kind, the scope, a nonce and the grant expiry.
- Anyone can then settle the grant. The registry verifies that A's payment really happened, with an inclusion
  proof against the block's transaction commitment (the AVM can read it), and records
  `(A, B, scope, expiry, live)`.
- The owner's payment is an exact amount. It covers the registry's storage deposit and the settlement fees, which
  are capped. On a grant, the rest closes to B as B's fee budget. On a revocation, the rest returns to A.
- Each escrow settles once. An unsettled escrow can only be refunded to A, after its deadline.
- Revocation works the same way: a second payment to a separate escrow clears the grant's live flag.
- The scope binds a grant to one gate and one node: the native account set, or the Réti validator, slot and pool
  set. A grant for one node or gate must not work for another.
- The gate's creation checks that the registry is the expected program.
- The gate asks the registry about a grant at booking time. The registry must answer so that the gate can check
  owner, scope, expiry and liveness.
- The registry is bound to exactly one gate, once, by that gate's creation. Only a gate created by the registry's
  own creator can bind it.

### Bookings

- A delegate books one approved release for its node. The gate does not compare versions on manual bookings; the
  node refuses anything not newer than what it runs. Every account of a native node must have a live grant
  naming that same delegate. The booking:
  - quotes the release's current approval identity and the current consent;
  - sets an expiry at most 60,000 rounds ahead, and no later than the grants allow;
  - can ask for a start hour;
  - replaces the node's previous booking and returns its unstarted calendar reservation.
- Booking modes: normal, early (only through the early path), and binary-only with an explicit acknowledgement. A
  normal booking of a binary-only release is refused.
- **Cancel**: the delegate, or any owner account of the booked native node (even after revocation), can cancel. A
  Réti booking can be cancelled by the current Réti owner or the delegate. A cancel returns an unstarted
  reservation.
- **Automatic levels**: the delegate stores a level for the node:
  - levels: 0 manual, 1 critical, 2 critical or no consensus upgrade, 3 all;
  - with it, the node's platform bit and at most one declined binary;
  - level 0, a lower level or declining the booked binary deletes the current automatic booking.
- **Automatic booking**: anyone can then book, at no cost to the caller, any approved release the level covers on
  the node's platform. The caller chooses nothing: the window is the first free one, the expiry comes from the
  grants, and the delegate named is the grants' delegate. Its rules:
  - the earliest grant expiry must be at least 34,000 rounds away;
  - it never displaces a pending manual booking of the current cycle;
  - it moves only forward: a higher version, the same version in a later pause cycle, or the same version in the
    same cycle only to a build that is not binary-only (for example, from a binary-only build to its public build,
    or from one public build to another; document the second as a known limitation);
  - a finished automatic booking of the same approval and cycle can be rebooked at most 3 times;
  - a cancelled or declined automatic booking of an approval is never rebooked in the same cycle.
- Whoever creates storage pays exactly for it, in a payment grouped right before the call. Bookings, holds,
  proposals, early records and level records are all paid this way. A node that already paid for its booking
  storage never pays it again.

### Upgrade calendar

- Starts are spread over the current UTC hour and the next 24 hours, in five-minute windows.
- A node's weight is its online stake share in millionths, rounded up. Offline accounts count zero.
- **Small validators**, below a threshold (default 1%; exactly 1% is not small): each UTC hour has `ordinary` start
  minutes (default 15), spread evenly. A booking takes one from the next full hour. A priority booking starts now,
  in the current hour, while the hour has fewer than `maximum` starts (default 20). A small window closes after five
  minutes or at the next UTC hour, whichever comes first.
- **Stake-weighted calendar**, for everyone else: an hour holds at most 10% of online stake. A node above 10% is
  refused. A booking is charged its share plus a growth reserve (default 500 basis points), capped at the hour's
  free capacity. Within the hour, the gate picks the five-minute window with the least booked stake nearby.
- A requested hour that is full fails; it never moves silently. Reservations return on cancel or rebook only before
  their start.
- Majority-set ranges: `ordinary` 1 to 60, `maximum` ≥ `ordinary`, threshold 1 to 100,000 millionths, growth
  reserve 0 to 10,000 basis points.

### Contract upgrades

- The majority approves the exact new programs of the gate or of the registry:
  - program hashes over the compiled pages;
  - the new global schema sizes and extra pages;
  - a source reference;
  - a new interface number, which nodes check.
- An approved upgrade runs only after a wait fixed at creation: at least 15 minutes and at most 1 year. A mainnet
  gate uses at least 3 days; that is a deployment rule, so document how to check it.
- After the wait, anyone can carry out the upgrade within 30 days. Only the exact approved programs and sizes are
  accepted. The same decision cannot run twice.
- Nothing cancels a pending upgrade except a majority vote. The guardian cannot, and a pause does not.
- Replacing the admins or rotating the guardian voids every upgrade approved before it.
- The majority can give up upgrades for good, with the same wait.
- An upgrade keeps the application ID, address, state, boxes, grants and bookings.
- Pending upgrades are public state, so nodes can warn their operators during the wait.

### Fixed in the program (no majority can change these, short of an upgrade)

- Nobody can delete the gate or the registry. Opt-in, close-out, delete and any update other than the approved
  upgrade are refused.
- The gate never sends ALGO, never transfers assets and never rekeys. It may use zero-fee inner application calls,
  for example to read the registries or to raise the opcode budget.
- The gate stores hashes only, never download locations.
- No transaction may rekey the sender through a gate call.

## Hard constraint: program size

- Approval plus clear program of the gate must fit in **8,192 bytes** (3 extra pages).
- Above that, every group that calls the gate, or lists it as a foreign app, needs extra box references. Every
  client and every caller would pay for it.
- Our implementation fits with under 100 bytes free. Expect size to be the hardest part. Report the exact size, and
  any trade-off you made for size, with the reason it is safe.
- State totals are your choice, within the AVM's limits.

## What a node reads (the client's interface)

Design the state so that a node can decide, with plain algod reads (global state, boxes, logs) and no transaction
of its own:

- whether the gate is paused, the current consent and the pause cycle;
- for an approved binary: its approval identity, the manifest digest, the flags, the version and the platform mask;
- the proposal of a manifest, to check the version and the binary list;
- its own booking: the binary, the approval identity, the mode, the window start and end, the expiry, the cycle,
  the delegate, the booked stake and the account set (or Réti pools) it was booked for;
- the early-path state of a binary;
- its automatic level record;
- the pending upgrades (programs, ready time) and the interface numbers of the gate and of the registry;
- the identity of the gate: its creator and pinned program hashes.

Emit ARC-28 events for every state change that matters to admins or nodes. Publish an ARC-56 spec of the gate.

## Deliverables

1. Contract sources: gate, registry and escrow, and the build script. The build is reproducible: pinned versions
   and a check that the committed compiled programs match a fresh build.
2. A size report (approval and clear bytes, bytes free) and a program-hash tool for upgrade approvals.
3. Tests on a private dev-mode ledger covering every requirement above, refusals included: stale sequences, holds
   across admin changes, the 32-hold limit, the 64-release limit, each early-path closer, the forward-only and
   3-rebook rules of automatic bookings, calendar caps, upgrade wait, 30-day window, replay, epoch voiding and
   renounce, and the registry's proof and single-use checks.
4. Mutation evidence for the safety checks: remove each one, show that a test fails, then restore it.
5. `DESIGN.md`: state layout, the cost of every paid storage item in microAlgo, the fee each call needs, the threat
   model (what a malicious majority, a malicious single admin, a malicious attester, a malicious delegate and anyone
   else can and cannot do), and a requirement-by-requirement checklist that states met, partly met or not met for
   each, with a link to its test.

Work until every requirement is met or listed as not met with its reason. Ask only about decisions this prompt does
not settle.
