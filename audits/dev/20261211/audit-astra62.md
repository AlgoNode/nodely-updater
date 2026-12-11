# NodeUp smart contract audit

**11 December 2026 · Commit `1e7332d7000048706c8cfbab9555c3e2d3087502` · AVM 13**

The review identified **five Medium and four Low findings**. The first fixes should protect the shared calendar and make an existing automatic permit follow the delegate's current platform selection. One enrollment can consume multiple priority starts, and the ordinary calendar admits enrollments with zero online stake. Both affect other validators even when every grant and signature is genuine.

I found no Critical or High issue in the reviewed programs. Under their current code, the registry requires a proved owner payment to create a grant, and upgrading either application requires a timed decision by the gate majority. Those conclusions apply to the bytecode identified below. An authorized upgrade changes the code enforcing those guarantees.

## Findings

| ID | Severity | Affected behavior |
|---|---|---|
| M1 | Medium | A single enrollment can consume multiple priority starts in one hour |
| M2 | Medium | Accounts with zero online stake can reserve ordinary validator slots |
| M3 | Medium | Changing platform can leave an ineligible automatic permit active |
| M4 | Medium | Two public builds of one version defeat the automatic rebook limit |
| M5 | Medium | Overlapping native rosters can reserve the same voting stake more than once |
| L1 | Low | A corrected release version can leave automatic bookings blocked |
| L2 | Low | A repeated digest silently loses platform coverage |
| L3 | Low | Governance can configure an unreachable early-vouch threshold |
| L4 | Low | The three-day mainnet upgrade delay depends on deployment configuration |

Medium findings can interfere with other validators' scheduling or leave a permit outside the operator's selected policy. Low findings require a configuration or publication error, or have a narrower recovery cost. The findings below derive from source inspection unless a private-ledger observation is identified explicitly.

### M1. A single enrollment can consume multiple priority starts in one hour

A priority reservation starts at the current ledger timestamp and increments the shared small-validator count. The gate correctly retains the charge once a window opens, since the validator might already have acted. However, the receipt tracks only the latest reservation, and the gate admits another immediate start for the same key in the same hour. Cancellation also clears the receipt while retaining the charge. One delegate with a valid small-node grant and a bookable release can therefore exhaust the remaining priority capacity. Existing permits remain valid. [Booking and cancellation](../../../contract/updater.algo.ts#L722) · [Priority allocation](../../../contract/calendar.algo.ts#L102) · [Opened-window accounting](../../../contract/calendar.algo.ts#L142)

**Fix.** Keep the last charged priority hour per permit key across cancellation and replacement. Preserve the charge for an opened window. Verify that a second request from that key leaves the hour's count unchanged, another eligible key can still book, and the first key becomes eligible in the next hour.

### M2. Accounts with zero online stake can reserve ordinary validator slots

The weight calculation accepts a positive network supply and a member total of zero. It classifies that total below the small-validator threshold. The ordinary calendar then charges the enrollment one of its default 15 starts for the hour. A grant proves control of an account and its scope. It establishes no participation requirement. Enough separately funded enrollments can displace legitimate bookings without contributing voting stake. The existing private-ledger tier test demonstrates the admission condition in its normal flow. It creates a fresh funded account without registering participation and successfully writes an automatic permit for it. [Weight calculation](../../../contract/updater.algo.ts#L638) · [Stake arithmetic](../../../contract/calendar.algo.ts#L27) · [Test account](../../../tests/tiers.sh#L557) · [Confirmed booking](../../../tests/tiers.sh#L609) · [AVM voter balance semantics](https://dev.algorand.co/reference/algorand-teal/opcodes/#voter_params_get)

**Fix.** Require positive aggregate online stake for the shared validator calendar. If offline nodes need upgrades, give them a separate scheduling allowance. Cover an all-offline roster and a mixed roster with a positive total. A positive floor alone still permits fragmentation among small online accounts.

### M3. Changing platform can leave an ineligible automatic permit active

`bookAuto` checks the release's platform mask before writing a permit. A later `setLevel` cancels that permit for a lower level, level zero, or a matching declined digest. Changing only the platform keeps the permit and its window, even when the new platform bit is absent from the approved release. The ledger can consequently present an automatic permit that the current settings would refuse to create. The Bash reader checks the permit's approval binding and flags without repeating the level's platform-mask check. Host artifact checks may independently prevent installation. The stale authorization and reservation already exist on-chain. [Policy update](../../../contract/updater.algo.ts#L825) · [Booking eligibility](../../../contract/updater.algo.ts#L865) · [Reader decision](../../../lib/booking.sh#L209)

**Fix.** Cancel an existing automatic permit on a platform change, or retain it only after confirming that its release covers the new platform. Follow the existing refund rule for future windows. Cover a platform-only edit with the level, decline, and grants held constant.

### M4. Two public builds of one version defeat the automatic rebook limit

An unchanged approval ID can be rebooked only after its window finishes, up to three times. For a different approval ID at the same version and cycle, the comparison checks only the incoming flags. Any public build passes this part of the comparison. If two public builds remain approved and eligible for the same platform and level, a permissionless caller can replace an unfinished automatic permit in either direction. Each change resets the counter. This can move a validator's window or defeat a cancellation for one approval. Governance documentation acknowledges the case and advises removing the superseded build. The separate approval and removal decisions leave an interval in which both are live. [Replacement and counter update](../../../contract/updater.algo.ts#L873) · [Documented same-version cases](../../../docs/GOVERNANCE.md#L729)

**Fix.** Record the prior build class and allow the same-version exception only for the intended binary-only to public transition. Alternatively, have governance explicitly designate a successor and retire its predecessor atomically. Cover two eligible public approvals alongside the legitimate binary-only transition.

### M5. Overlapping native rosters can reserve the same voting stake more than once

The gate rejects duplicate addresses *within* a native roster. Its capacity receipt, however, belongs to the hash of the *entire* roster. Two distinct rosters with a common member have independent receipts. When both have valid grants for their respective scopes, each can hold a future reservation that counts that member's full balance. Even an ordinary membership migration can leave both charges outstanding. For weighted nodes this can deny space to other validators despite the actual stake being available to restart only once. The hourly arithmetic still conservatively caps the charges it records. [Membership and stake](../../../contract/updater.algo.ts#L638) · [Native identity and grant scope](../../../contract/updater.algo.ts#L692) · [Receipt ownership](../../../contract/updater.algo.ts#L722)

**Fix.** Track active reservations at the participation-account level, or enforce a single current native membership for each account and provide an atomic migration that releases its superseded future reservation. Preserve charges for starts that have already opened. Verify that disjoint rosters can book independently and that moving a member between rosters cannot charge its stake twice for the same window.

### L1. A corrected release version can leave automatic bookings blocked

The permissionless booking path persists the version from the approved proposal in the node's level record. It does so before a host verifies the manifest or installs anything. If governance approves a proposal that overstates the version, a booking can advance that node's recorded version even though the client subsequently rejects the manifest. Removing the bad approval and approving corrected metadata leaves the earlier version in the level record. Lower, correct versions can remain ineligible for each affected node until its delegate resets the record. This requires an erroneous majority approval. [Proposal metadata copied on approval](../../../contract/updater.algo.ts#L476) · [Version comparison and persistence](../../../contract/updater.algo.ts#L873) · [Delegate reset behavior](../../../docs/GOVERNANCE.md#L689)

**Fix.** Provide a delegate-authorized reset of booking history that preserves enrollment settings, or document the existing reset as part of the wrong-version recovery procedure. Verify correction of an overstated version after a permit has already been issued.

### L2. A repeated digest silently loses platform coverage

Proposals enforce disjoint, nonzero platform masks but permit the same daemon digest in multiple positions. Approval uses the first matching position and copies only that mask into the release record. A proposal can therefore list two platforms for identical bytes while only the first platform can obtain an automatic permit. Proposals are immutable for a given manifest and flags, which complicates correction. [Proposal validation](../../../contract/updater.algo.ts#L442) · [Digest lookup](../../../contract/updater.algo.ts#L380) · [Mask copied to approval](../../../contract/updater.algo.ts#L488)

**Fix.** Reject duplicate digests at proposal time and require one combined mask per digest. Cover both a repeated digest with disjoint masks and a single digest carrying their union.

### L3. Governance can configure an unreachable early-vouch threshold

`setAutoAttesters` bounds the threshold by the number of array entries. Duplicate addresses reach only their first slot, a zero address supplies no usable key, and a governor who also holds an automated slot always acts as a governor. The configured threshold can exceed the number of distinct keys capable of setting vouch bits. This fails closed for early booking, while majority-approved releases remain available. A later roster change can also introduce a seat overlap. [Configuration and slot lookup](../../../contract/updater.algo.ts#L355) · [Seat-only verdict handling](../../../contract/updater.algo.ts#L405) · [Documented overlap](../../../docs/GOVERNANCE.md#L322)

**Fix.** Validate the threshold against distinct nonzero, effective automated signers. Apply the same invariant when changing the governor roster, or make the resulting loss of quorum explicit before the deciding vote.

### L4. The three-day mainnet upgrade delay depends on deployment configuration

The gate accepts waits from 900 seconds to one year. Its mainnet branch pins the Réti registry ID, while the same 900-second floor applies to the wait. Consequently, the audited bytecode permits a mainnet gate with only 15 minutes' notice for an approved upgrade to either application. This requires a short wait at creation. A transaction sender cannot shorten an already configured three-day wait. The deployment guide explicitly identifies the three-day value as an operator check. [Creation checks](../../../contract/updater.algo.ts#L113) · [Delay constants](../../../contract/upgrade.algo.ts#L10) · [Deployment policy](../../../docs/GOVERNANCE.md#L843)

**Fix.** Enforce 259,200 seconds in the existing mainnet-genesis branch and retain the shorter floor for development networks. Deployment verification should also read back the actual `wait` before enrolling validators.

## Trust boundaries and coverage

- **Governance and upgrades.** I traced vote replacement, rejection, holds, pause and resume, and both update routes. The majority ballot commits to the selector, sequence and payload. The current programs check the decision epoch, time window, page hashes and global sizing fields on execution. The source reference is a governance assertion. Rebuilding the referenced source supplies the independent check that it produced the approved bytes. [Voting](../../../contract/updater.algo.ts#L209) · [Upgrade checks](../../../contract/upgrade.algo.ts#L29) · [Bound registry update](../../../contract/delegation/registry.algo.ts#L90)
- **Delegation and escrow.** The registry reconstructs the canonical owner payment and verifies its inclusion against the block commitment. Settlement binds the sender to the reconstructed escrow, checks the group, fees and deposit, and consumes the escrow ID in a box. The immutable LogicSig constrains the refund beneficiary and the settlement group's shape. Its settlement branch relies on the current registry for the deadline, fee ceiling and exact deposit. An approved registry replacement therefore changes the protection of outstanding escrow balances. [Payment proof](../../../contract/delegation/proof.algo.ts#L15) · [Settlement](../../../contract/delegation/registry.algo.ts#L46) · [Escrow branches](../../../contract/delegation/escrow.teal#L9) · [AVM block field](https://dev.algorand.co/reference/algorand-teal/opcodes/#block)
- **Calendar and funding.** The weighted and small-node calendars have independent hourly limits. A 10% limit on weighted starts provides no aggregate 10% bound across both calendars. Permit rent prepaid through `setLevel` also shares the application account's available balance with other boxes. A paid receipt can outlive the funds needed to recreate the permit, so an otherwise eligible booking can fail if the gate is underfunded. [Calendar](../../../contract/calendar.algo.ts#L37) · [Receipt and prepayment](../../../contract/updater.algo.ts#L841) · [Reserve accounting](../../../docs/GOVERNANCE.md#L1650) · [Algorand box funding](https://dev.algorand.co/concepts/smart-contracts/storage/box/)

## Build and verification

I rebuilt the contracts in an isolated copy of the audited commit with Bun 1.4.3, the locally installed Puya-TS 1.3.1 dependencies, and Puya 5.10.1. `bun run build` and `python3 artifacts.py --check` passed. Independent assembly with `goal clerk compile` matched all four compiler binaries byte for byte. An unsalted 112-byte substitution into the escrow template produced the exact 291-byte program reconstructed by the registry.

| Compiled program | Bytes | SHA-256 |
|---|---:|---|
| Updater approval | 8,097 | `c3d069c937bd0ad8794caf8c87740d4be77c39bdd2aff31739721ae4ff745655` |
| DelegationRegistry approval | 1,915 | `1b7df5474a43baa1621da1b7dd564be6119d7fc5ab27686ed7ff5a7b31aa19fa` |
| Clear program, identical for both apps | 4 | `ebf590a0e4e35bf753f533eb6e5a8d40f36b895fea7c7d489a3a0045c011de33` |

The gate has **91 bytes** of headroom under its current 8,192-byte combined allocation. Recheck program size, box resources, and opcode budgets when implementing the fixes.

All four repository suites below exited successfully against disposable private ledgers. The local `algod -v` reported 5.1.0. CI specifies 5.1.1.

| Command run | Evidence obtained |
|---|---|
| `bash tests/tiers.sh` | Early and binary-only eligibility, native and Réti automatic bookings, permit contents, platform checks on creation, rebooking, and Bash reader decisions. Passed in 371 seconds. |
| `bash tests/governor-limits.sh` | Eleven seats, 32-entry hold tables, state at the declared schema limits, proposal admission, and roster replacement. Passed in 199 seconds. |
| `bash tests/upgrades.sh` | Gate and registry upgrades, program and size commitments, time and epoch bounds, replay refusal, and renunciation. Passed in 152 seconds. |
| `bash tests/delegation-registry.sh ed25519` | Historical payment proof, grant creation and revocation, expired escrow refund, Réti owner transfer, and pool reassignment. Passed. |

**Scope limits.** This audit covers the current contract sources, generated programs, escrow template, and relevant booking-reader checks at the cited commit. It did not verify a public deployment, earlier pinned program versions, the external Réti implementation, host installers, or the release supply chain. Only the four ledger suites listed above were run. The fixes and their proposed regression checks remain unimplemented.
