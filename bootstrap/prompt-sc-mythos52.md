# Build the NodeUp smart contracts

Build the on-chain part of NodeUp from an empty directory: two Algorand applications and one LogicSig, with their tests, compiled artifacts and documents. The node-side software is out of scope and nothing of it exists where you work. This brief is the whole specification.

It is a long task. You will not be able to ask questions while you work, so where the brief leaves something open, decide, write the decision down and go on. Where the brief gives a number or a rule, it is a requirement. Where it gives a rule without a mechanism, the mechanism, the method names and the storage layouts are yours to design.

Do not look for or copy an existing NodeUp or nodely-updater implementation. Documentation and source code of Algorand, the AVM, the compiler and Réti are fine to read, and you should read them rather than trust memory.

## What NodeUp is

NodeUp keeps `algod` up to date on Algorand validator nodes. A small script on each node runs every five minutes. It reads the chain through the node's own `algod` and installs a new `algod` build only when both of these are true:

1. A majority of community admins approved that exact build on-chain.
2. The validator's own delegate booked that build for that node, for a start window the chain assigned.

The on-chain part is the only place where these two facts live. It consists of:

| Piece | What it is for |
|---|---|
| Gate | One application. Holds the admin seats, release proposals and approvals, the pause switch, the upgrade calendar, every node's booking and automatic level, and the rules for upgrading the contracts. |
| Delegation registry | One application. Records which delegate may book for which validator account ("grants"). |
| Escrow | A LogicSig with a one-time address. It turns one ordinary payment from a phone wallet into a grant in the registry. |

Exactly these three. Validators and their nodes pin and review the program hashes, so every extra application is one more thing to trust.

The people who rely on it:

- Validators run real stake. A bad or badly timed upgrade takes stake offline, and too much stake restarting at once can stall the network. They want upstream fixes fast, but they do not want any single party to be able to push software onto their node.
- The validator's funds sit in an owner wallet on a phone (Pera). That key never goes on the node and can only sign ordinary payments shown as a QR code: an address and an amount. No application calls, no notes, no groups.
- Admins are a small community group. Some keys will be lost or stolen over the years, and the rules must hold when that happens.

A build is named by two SHA-256 digests: the digest of the `algod` binary for one platform (the "target") and the digest of a release manifest, a file published off-chain that lists the official download files. The chain stores only digests and numbers. It never stores a download location.

## Roles

| Role | How many | Can | Must never be able to |
|---|---|---|---|
| Admin seat | 3, 5, 7, 9 or 11 | Vote on every majority decision. Alone: pause, propose a release, reject a release, hold a release, attest, abstain, check in, withdraw its own vote | Approve or resume alone. Book or cancel for a validator, except the automatic booking anyone can make. Change or delete a proposal. End another seat's hold |
| Guardian | 1 | Pause, alone | Resume, vote, propose, approve, stop or delay a contract upgrade |
| Automated attester | 0 to 5 | Publish a verdict on a release and propose a release. Its verdicts can open a release early (below) | Vote, reject, hold, pause. Propose a binary-only release. Reopen what an admin closed |
| Owner wallet (A) | One per participating account | Grant a delegate with one plain payment, revoke it with another. Cancel its own node's booking | Need to sign anything but a plain payment for granting and revoking |
| Delegate (B) | One per node | Book and cancel for the node it holds live grants for. Set the node's automatic level or decline one build | Book without a live grant, book an unapproved build outside the early path, move A's funds |
| Anyone | - | Carry out a contract upgrade the majority approved, once its wait is over. Send the automatic booking of a validator whose level covers an approved release. Submit a grant settlement | Choose anything in those actions: not the program, the time, the release, the window, the expiry or the delegate |
| Creator | 1 | Choose the first admins, the guardian, the two registry IDs and the upgrade wait when the gate is created | Anything afterwards |

The guardian or an attester address may also hold a seat. It then acts as the seat.

## What must always hold

These are the promises made to validators. Every one needs a test that tries to break it.

1. The gate account and the registry account never send ALGO or assets and never rekey. Inner transactions are only zero-payment application calls with fee 0, so even fees never come from their balances.
2. Nobody can delete either application. Opt-in, close-out, delete and any update other than the approved upgrade are refused. So is a call with a rekey or with the wrong number of arguments.
3. An approval alone upgrades no node. Without a booking for that node there is nothing for the node to act on.
4. Only the delegate named by the live grants of a node can book for it by hand, set its level or decline a build. At an automatic level anyone may send the booking, but chooses nothing in it.
5. Only a payment that A itself sent can create or revoke A's grant. A payment to the escrow from any other account creates nothing.
6. No single key decides a release. One seat can slow a release down (reject, hold, pause) but cannot approve one.
7. A pause, a re-approval, an admin change or an expired grant makes older signed transactions useless: a booking or vote prepared before the change does not apply after it.
8. The stored state is enough for a node to decide. A node reads application state and boxes through `algod` REST with `curl` and `jq` from Bash or PowerShell. It has no indexer and does not read logs. Keep every record a node reads at fixed offsets with fixed-width fields.

## Requirements

### Seats and voting

- The seat list holds 3 to 11 addresses, an odd number, all different, none zero.
- Decisions are made by ballots. A seat has one ballot at a time; a new vote replaces it, also when it is about something else. A ballot covers the method, the governance sequence number and the exact arguments. Ballots count together only when they are identical.
- A decision passes when more than half of the seats hold the same ballot. The vote that completes the majority carries the decision out in the same transaction.
- The sequence number goes up by one whenever a decision is carried out and on every pause. Every vote quotes the current number, and a vote with another number fails. This retires all pending ballots at once.
- Arguments are validated before a ballot is stored, so a ballot for an impossible decision cannot sit in state.
- A seat can withdraw its ballot, abstain (recorded, no effect on the count) and check in (proves the key is alive).
- The gate keeps the last round in which each seat signed an accepted call as a seat. It is readable from state.
- Majority decisions: approve a release, remove a release, replace the whole admin list (the count may change), rotate the guardian, set the calendar policy, set the hold length, set the automated attesters and the early threshold, resume after a pause, approve or cancel a contract upgrade, give up upgrades.
- Replacing the admin list keeps the last-active record of addresses that stay. Like every decision it retires all ballots.

### Release proposals

- A seat or an automated attester proposes a release: the version (major, minor, patch), the manifest digest, 1 to 8 target digests, a flags byte and one 64-bit platform mask per target.
- Flags: bit 0 critical, bit 1 carries a consensus upgrade, bit 2 binary-only. Other bits must be zero.
- Bit `i` of a platform mask means platform number `i` of a list kept off-chain. Each mask is non-zero and the masks of one proposal do not overlap.
- A proposal is written once and never changed or deleted. The same manifest can be proposed once per flags value, which is how wrong flags are corrected: a second proposal, never an edit.
- A binary-only release is a critical fix that upstream publishes as signed binaries while its source code is delayed. Nobody can rebuild and check it. It needs the critical flag, and only a seat can propose it.
- The proposer pays the storage of the proposal.

### Approve, reject, hold, remove

- The majority approves one target at a time, naming the target, the manifest and the flags. Only a target listed in the proposal with that manifest and those flags can be approved.
- The approved release record holds the ID of the approving transaction, the manifest digest, the flags, the version and that target's platform mask. At most 64 releases are approved at a time. Approving an already approved target again replaces its record, with a new approval ID.
- Reject is a vote against one approval (same target, manifest and flags). It replaces the seat's ballot and never decides anything. With 5 or more seats each reject raises the approvals needed by one: the approval passes when approvals are more than half the seats plus the rejects. With 3 seats a reject only takes back that seat's own approval. Rejects count against release approval only; every other decision keeps the plain majority, so a majority can always replace a blocking minority.
- Hold: any seat can stop every other address from approving one target, for the hold length in force when the hold was placed. Default 30,900 rounds (about a day); the majority can set 1,300 to 216,000 rounds, for later holds only.
  - One hold per address per target, ever. At most 32 holds per target. A seat has one running hold at a time.
  - Only the holder can end a running hold early, and does so by its next vote about releases: approve, reject, withdraw or another hold. No majority, guardian or setting can end or shorten it. A removed seat's hold runs to its end.
  - Placing a hold deletes the seat's current ballot. Approvals stored before the hold stay and count once it ends.
  - A hold blocks new approvals only. Rejects, removal, an approval already in place and bookings against it are not affected.
  - The holder pays the storage its hold adds.
- The majority can remove an approved release.

### Attestations and the early path

- A seat or an automated attester can publish a verdict on a target: reproduced, tested, concern or official, with a 32-byte report digest. Verdicts are events for people to read.
- The majority names up to five automated attester addresses and an early threshold from 0 to their number. Default at creation: no attesters, threshold 1.
- Early path: when automated attesters have vouched for a proposed target (any verdict but concern), and the vouches of the current attester set reach the threshold, a delegate may book that target by hand before any admin vote. Threshold 0 switches the early path off.
- The early path is closed for good for a target by any of these, and after that only the majority's approval makes the target bookable:
  - a concern verdict from any one seat or automated attester,
  - a hold on it, also after the hold has ended,
  - its removal by the majority,
  - a binary-only proposal that lists it,
  - two automated attesters vouching for it with different manifests or flags.
- A binary-only release never has an early path.
- Every new decision about the attesters or the threshold voids all earlier vouches.
- Whoever creates the early record of a target pays its storage, except when a removal creates it.
- A node must be able to read whether a target is open early right now, and why not.

### Pause and resume

- The guardian or any single seat pauses the gate. Only a majority resumes it.
- While paused, every new booking fails. Cancels and votes still work. A pause cannot be repeated while paused, so the majority can replace a seat or the guardian that misuses it before it resumes.
- Release approvals and grants survive a pause. Every booking made before it stops counting: a booking records the pause generation it was made in, and nodes ignore older ones.
- Every booking by hand quotes the ID of the transaction that created the gate or last resumed it. A booking signed before a pause therefore fails after the resume.

### Grants: the delegation registry and the escrow

A grant says: owner A lets delegate B act for one scope until an expiry round. The scope is a 32-byte value the gate derives, so a grant is bound to one gate and one node identity (below) and is useless anywhere else.

- A creates a grant with one plain payment of a fixed amount to a one-time escrow address D. Nobody holds a key for D. D's address commits to A, B, the registry, a last settlement round and a digest of the request (grant or revoke, scope, a random nonce, the expiry, and the network's genesis hash).
- Settlement turns the payment into a grant record. Anyone can submit it; D's own balance pays its fees, bounded to a few minimum fees. Settlement must happen by the last settlement round, which is at most 1,200 rounds after the payment and not after the grant's expiry.
- The registry must convince itself that the payment into D came from A, with exactly the fixed amount, and was a plain payment: no rekey, no close, no note, no lease, no group. See "Where it is hard".
- The fixed amount covers the registry's storage for the record and the settlement fees. All the rest goes to B as its fee budget, sized for about 11 bookings at the worst-case fee (a Falcon-signed booking that uses the full inner-call allowance for opcode budget). The amount depends only on the network's minimum fee and minimum balance, so the installer can print one QR code.
- Each escrow works once. A second settlement of the same escrow fails.
- If nobody settles in time, the escrow can only be closed back to A, and only after the last settlement round.
- A revokes a grant with a second plain payment to a second one-time escrow. Settlement clears the grant's live flag and returns what is left to A. Only a payment from the grant's owner can revoke it. The record stays.
- The gate asks the registry about one grant by its ID and gets owner, delegate, scope, expiry and the live flag. An expired or revoked grant counts as no grant.
- The registry serves one gate. The gate binds it during the gate's creation, once, and only a gate created by the registry's own creator can bind it.

### Nodes and bookings

A node is one of two kinds:

| Kind | Identity | Whose grants | Whose stake |
|---|---|---|---|
| Native | The sorted list of its participating accounts (no duplicates) | One grant from each account, all with the same scope and the same delegate | The online stake of those accounts |
| Réti | A Réti validator ID and a node slot 1 to 8, with the up to three pool application IDs assigned to that slot | One grant from the validator's owner | The online stake of the pool application accounts |

- The scope of a native node binds the gate and the exact member list. The scope of a Réti node binds the gate, the validator, the slot and its pool IDs. If the members or the pool assignment change, the old grants no longer fit.
- Réti data comes from the Réti registry application named at creation, through inner calls to `getValidatorOwnerAndManager(uint64)(address,address)` and `getNodePoolAssignments(uint64)((uint64[3])[8])`. A booking quotes the pool IDs it expects and fails if the registry says otherwise. ID 0 at creation switches Réti off. On mainnet (genesis hash `wGHE2Pwdvd7S12BL5FaOP20EGYesN73ktiC1qzkkit8=`) the gate accepts only Réti registry `2714516089`. For tests, write a small stand-in registry with those two methods.
- A node has at most one booking. A new booking for the node replaces the old one and gives its unstarted window back to the calendar.
- A booking by hand is sent by the delegate and names: the target, the approval ID it relies on (so it fails after a re-approval or removal), the resume ID (see pause), an expiry round after now and at most 60,000 rounds ahead, the hour it wants (or "first free", or "priority" for a small validator) and a mode:

| Mode | Allowed when |
|---|---|
| Normal | The target is approved and not binary-only |
| Early | The target is not approved and its early path is open right now. An approved target must be booked without early |
| Binary-only acknowledged | The target is approved and binary-only. A binary-only release cannot be booked as normal, and a normal release cannot be booked with the acknowledgement |

- The booking record is what the node acts on. It must let a node read: target, approval ID, manifest digest, expiry round, pause generation, the kind (normal, early, binary-only acknowledged, automatic), a commitment to the member list, the window start and end, the stake share that was booked, the delegate and the grant IDs.
- Cancel: the delegate with live grants can cancel its node's booking. So can any one member account of a native node, and the owner of a Réti validator, directly and without a grant, so an owner who revoked can still withdraw the node. A cancel before the window starts gives the window back.
- The first booking of a node (or its first automatic level, whichever comes first) pays the storage of the node's booking record once. Later bookings of the same node pay no storage, also after a cancel.

### The calendar

The calendar limits how much stake starts upgrading at the same time. It covers the current UTC hour and the next 24 hours, and it limits starts, not outages: the chain gets no signal when an upgrade ends.

A node's weight is the online stake of its accounts divided by the total online stake, in millionths, rounded up. Offline accounts count zero. Read both from consensus state on-chain; the caller does not supply them.

| Node's share of online stake | Calendar | Rule |
|---|---|---|
| Below the small threshold (default 1%; exactly 1% is not small; compare the unrounded share) | Small calendar | A count of starts per UTC hour |
| From the threshold to 10% | Stake-weighted calendar | At most 10% of online stake per UTC hour |
| Above 10% in one node | None | Refused |

Small calendar:

- `ordinary` starts per hour (default 15, range 1 to 60) sit on evenly spaced minutes. They are handed out in bisection order, so a few bookings also spread over the hour: with 15, the order is minute 0, 28, 12, 44, 4, 20, 36, 52, 8, 16, 24, 32, 40, 48, 56. A minute that is taken keeps its place when the policy changes.
- An ordinary booking starts in the next full hour at the earliest. "First free" rolls on to the next hour with room. A requested hour that is full fails; a request never moves silently.
- A priority booking starts now, in the current hour, while the hour has fewer than `maximum` starts in total (default 20, at least `ordinary`). Only small validators can ask for priority.
- A small window closes after five minutes or at the end of its UTC hour, whichever comes first.

Stake-weighted calendar:

- Windows are five minutes long and aligned to five minutes. The first candidate is the next aligned window; the last is 24 hours ahead.
- The node is charged its weight plus a growth reserve (default 500 basis points of the weight, range 0 to 10,000, rounded up), because stake grows between booking and start. The node must fit into the hour at its bare weight; the reserve is then cut to what is free. Example: a 6% node normally books 6.30%; in an hour with 6.10% free it books 6.10%.
- Within the hour the gate picks the window with the least booked stake nearby: the window itself and up to 40 minutes on each side, across hour boundaries, closer windows weighing more. Ties take the earliest window.
- "First free" takes the first hour with room. A requested hour that is full fails.

Both:

- A cancel or a replacement before the start gives the reservation back in the same transaction. From the start on, the hour keeps the charge, because a node may already have stopped.
- Policy changes apply to new bookings only. Existing starts stay counted.
- Worked example to test against: 100 native validators with 0.5% each book the same release at the default policy. They fill six hours with 15 starts each and a seventh with 10.

### Automatic levels

A delegate can set a level for its node once. After that anyone can send the booking for each approved release the level covers, in one call without a payment, so a validator gets fixes without signing anything per release.

| Level | Name | Covers releases flagged |
|---|---|---|
| 0 | manual | nothing |
| 1 | critical | critical, including binary-only |
| 2 | no-consensus | critical, or without a consensus upgrade |
| 3 | all | everything |

- The level record also holds the node's platform number (0 to 63) and at most one declined target. Only the delegate named by all live grants of the node can write it. No booking is needed first.
- An automatic booking needs all of these: the gate is not paused; the target is approved (never the early path); the level covers the approved flags; the target is not the declined one; the approved platform mask has the node's platform bit; every grant in the level record is live and all name one delegate; the earliest grant expiry is at least 34,000 rounds away.
- The caller chooses nothing. The window is the calendar's first free one, never priority. The expiry is the earliest grant expiry, capped at 60,000 rounds ahead. The booking names the delegate from the registry's answer, never the caller, so the node treats it like the delegate's own.
- It never overrides the delegate: while a booking by hand from the current pause generation has not ended and has not expired, the automatic booking is refused. The delegate's own booking replaces an automatic one at any time.
- It cannot be replayed to wear a node down or move it backwards. A new automatic booking needs a higher version than the node's last automatic booking, or the same version in a later pause generation. Within one generation the only same-version move is from a binary-only build to its public build, never back.
- An automatic booking whose window ended or whose expiry passed can be sent again for the same approval at most 3 times per pause generation, since the chain cannot see whether the node upgraded. One that the validator cancelled, declined or lowered away is not sent again in that generation.
- Level 0, a lower level or declining the booked target deletes a pending automatic booking at once and gives its window back. A booking by hand is never touched. Level 0 with no declined target removes the level record.
- A native node with up to 5 accounts must be bookable automatically in a single call.

### Upgrading the contracts

The programs of the gate and the registry can be replaced, but only in the open.

- The majority approves an exact decision for one of three targets: the gate, the registry, or giving up upgrades for good. A program decision names a hash of the new approval program, a hash of the new clear program, a 32-byte source reference (stored and logged, not checked), the new program and global state sizes, and a new interface number.
- The deciding vote starts a wait. The wait is fixed at creation, from 900 seconds to 31,536,000 seconds. After the wait and for 30 days, anyone can send the update. It passes only with exactly the approved programs and sizes. A new approval for the same target replaces the pending one and starts the wait again.
- There is no veto and a pause does not stop an upgrade. Only the majority can cancel a pending decision.
- Replacing the admins or rotating the guardian voids every decision approved before it.
- The program that is running validates its own replacement. The registry reads the decision from its gate's state, and a registry decision can be carried out only once.
- Giving up upgrades uses the same wait and is final.
- Application IDs, addresses, state, boxes, grants and bookings stay through an upgrade.
- A pending decision is public state a node can read during the wait: target, hashes, ready time.
- Each application keeps an interface number that nodes check. An upgrade sets the approved number, so a node that does not know the new layout stops instead of guessing.
- Define the program hash so the contract can compute it from the update transaction and a shell user can compute it from a compiled file, and ship that shell tool.

### Who pays

- Whoever causes storage pays its exact minimum balance in a payment right before the call: proposals, holds, early records, a node's booking record, a level record. The amount is exact to the microAlgo.
- The gate's funder pays what belongs to everyone: approved release records and the calendar.
- Nothing is ever refunded, because the gate never pays out.
- Opcode budget beyond the base comes only from extra fees the caller puts into the group.

### Events

Emit an ARC-28 event for every accepted change of state, with enough fields to follow governance, bookings and upgrades from logs alone. Nodes do not depend on them.

## Platform and tools

- Algorand TypeScript compiled with PuyaTs (`@algorandfoundation/algorand-typescript`, `@algorandfoundation/puya-ts`), AVM version 13. The escrow may be plain TEAL. The gate exposes an ARC-4 interface with an ARC-56 description.
- Bun for installing, building and running tests. No npm, pnpm, yarn or Node test runners.
- Test clients use the official SDK (`algosdk`, AlgoKit utils). Do not hand-write transaction encoding or ABI encoding off-chain.
- The gate, approval and clear program together, must fit in 8,192 bytes and is created with exactly 3 extra pages. The registry must fit in 4,096 bytes. A reference implementation of this whole brief fits the gate in 8,097 bytes, so it can be done, but not without care.
- Admins and delegates may be Falcon-1024 accounts, whose groups carry extra transactions. Apart from "the payment right before the call", do not assume a group size or a position for their calls.
- Builds are reproducible: the same source gives the same bytes. The registry needs the escrow's bytes and the gate needs the registry's program hash, so the build order is escrow, registry, gate.
- Check opcode availability, limits and compiler behaviour against the versions you install. Several things here depend on recent AVM features.

## Where it is hard

- Who paid the escrow. A balance in D proves nothing about its sender; anyone can fund an address. The AVM lets a contract read the transaction commitment of recent blocks, so a proof that one exact payment is in a block is possible. The proof must admit only the plain payment described above and nothing that merely looks like it.
- Size. Everything above goes into one 8,192-byte program. Plan the size budget before you write the second feature, and measure after every one.
- Opcode budget. The calendar search for a large validator and a deciding vote with 11 seats and full hold tables are the expensive calls. They must complete with pooled budget, and you must know their cost.
- References. A call can touch only so many boxes, accounts and applications. Design the records so the common calls fit, and say what the limits are.
- Time. The calendar depends on block time, UTC hour boundaries and a 24-hour horizon, and holds, grants and upgrade waits run for thousands of rounds or days. Tests have to cover these without waiting for them.
- Stake. Tests need validators at about 0.5%, exactly at the threshold, at 6% and above 10% of online stake, read from real consensus state.

## Tests

Run the tests against a real private Algorand network built from a current stable go-algorand (`goal network create` or AlgoKit LocalNet), not only against an emulator: the stake readings, block commitments, LogicSig rules and resource limits have to be the real ones. If you cannot get a real network running, say so at the top of your report and list what stayed untested on a real ledger.

Cover at least:

- Voting for 3, 5, 7, 9 and 11 seats, with rejects, replaced ballots, withdrawals and stale sequence numbers.
- Holds: timing to the round, once per address, the limit of 32, ending by the holder's own votes, a changed hold length, a removed holder.
- Proposals: every validation, write-once, the binary-only rules, wrong flags corrected by a second proposal.
- The early path: every way to open it and every way to close it, the attester set changing in between, and bookings in each state.
- Pause and resume: old bookings stop counting, old signed bookings fail.
- Grants: a real payment and settlement; then a payment from the wrong sender, the wrong amount, with a note, in a group, with a close or a rekey; a second settlement; a late settlement; the refund path before and after its round and to the wrong receiver; revocation, and revocation by someone else.
- Bookings: every mode against every state of the release, a stale approval ID, expiry bounds, an unsorted or repeated member list, one grant of several expired or naming another delegate, a changed Réti assignment, every cancel path.
- The calendar: the minute order above, the threshold boundary, priority, a full hour, the 10% cap, the growth reserve example, giving back before and not after the start, the 24-hour horizon, the 100-validator example.
- Automatic levels: each level against each flags value, the platform bit, a declined target, the version rule in every direction, the limit of 3, a pending booking by hand, each way the delegate removes an automatic booking.
- Upgrades: every step from vote to execution, a wrong program, wrong sizes, too early, too late, after an admin change, cancelled, a real upgrade to a second test program with state, grants and bookings intact, a registry upgrade and its second attempt, giving up upgrades.
- Each promise in "What must always hold", attacked directly.
- Measured cost of the expensive calls: opcodes used, inner calls, fee needed, references.

Keep a table that maps each requirement in this brief to the tests that cover it.

When the tests pass, review your own contracts as an attacker would: an outsider, one stolen seat, a stolen delegate key, a stolen attester key, a hostile majority, someone who only wants to waste other people's deposits or calendar room. Fix what you find and add a test for each fix. If you can hand this review to a fresh reviewer who has not seen your reasoning, do that.

## What to deliver

- Source of the gate, the registry and the escrow, and the build script.
- Compiled programs and the ARC-56 file, committed, with their sizes and SHA-256 digests.
- The tests and one command that starts the network and runs them all.
- `INTERFACE.md`: every method with arguments and refusals, every state key, every box with its byte layout, every event, and how a node reads a grant, a booking, an early record and a pending upgrade with `curl` and `jq`.
- `COSTS.md`: every deposit with its formula, the minimum balances at creation, the grant and revoke amounts, and the measured calls.
- `SECURITY.md`: what each key can and cannot do, alone and stolen; the risks you know and accepted; what the review found.
- `DECISIONS.md`: every choice you made where the brief was open, with the reason, and every place where you think the brief is wrong or contradicts itself.

## How to work

- Start with `git init` and commit as each part works. Push nowhere, and send nothing to a public network: no testnet, no mainnet.
- Keep temporary files inside the project directory.
- Keep a short progress file as you go, so the work can be picked up after a break in context.
- Build in an order that keeps something testable at every step, and keep the size and cost measurements current instead of leaving them to the end.
- A requirement you could not meet is a result. Leave it visible; do not weaken a test or a rule to make the run look complete.

## Final report

End with a short report:

- What is built and passes on a real network, and the command that shows it.
- What is not done, not tested or tested only partly, and why.
- Program sizes, the free bytes left, and the measured cost of the expensive calls.
- The decisions and doubts a maintainer should read first.
