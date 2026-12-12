# Can NodeUp drop per-validator booking receipts?

12 December 2026 · Format 3 · Design research and private-ledger measurements

**Follow-up for the whole contract.** [Shared pages in the gate and registry](pages/README.md) eliminate dedicated per-user boxes while keeping exact records. The prototype saves 0.0245 ALGO on one native enrollment with four scheduled releases. Recurring fees rise, so the cost test depends on how long keys stay active. The four options below focus on the narrower receipt question.

**Yes for payment history. The booking protocol still needs individual state.** The gate can remove the `b || key` receipt and read the previous start and weight from the permit. A scheduled native validator with one account would then need two gate boxes while booked and one after cancellation. A separate registry grant and any automatic level remain.

For lifetime credit, **keep an empty permit after cancellation**. It gives the same first-deposit savings as the four alternatives below, fits in the current program budget and preserves credit across grant renewals. If the goal is to remove every dedicated record of prior payment at the gate, **use the grant flag** and explicitly accept repeat payments after some renewals.

## What counts as a first booking?

The current [booking code](../contract/updater.algo.ts#L802) charges once per [permit key](../contract/updater.algo.ts#L743). For native nodes this key represents the sorted list of participating accounts. For Réti it represents a validator ID and node number. A new native roster is a new key. A new delegate for the same roster keeps the key.

The first booking or [stored level](../contract/updater.algo.ts#L914) prepays permit and marker storage. The receipt persists even when [cancellation](../contract/updater.algo.ts#L848) removes the permit. Its 16-byte value duplicates the start and weight at byte offsets 145 and 161 of the full permit. All alternatives below use those exact values to return future capacity. An opened window stays charged.

A mistake may make a returning delegate pay again. **An unpaid key must never be treated as funded.** A positive in an ordinary Bloom filter means “possibly paid.” Inverting the result preserves the same ambiguity. For example, a 4 KiB, four-index Bloom filter gave about 0.072% false positives after insertion of 1,453 modeled keys, or about one mistaken waiver per 1,388 random new queries at that occupancy. The downside is the whole missing deposit, 0.1310 ALGO for one native account. Public inputs also make a random-query rate a poor security guarantee. See [Bloom Filters in Adversarial Environments](https://arxiv.org/abs/1412.8356).

## Four alternatives for payment history

| Option | Per-key payment storage | When can someone pay twice? | Applicability |
|---|---|---|---|
| 1. Forgetful set | Bounded shared cache | A different key evicts the entry | Any key, high repeat-payment rate at useful sizes |
| 2. Counting Bloom filter of unpaid keys | Shared counters plus authoritative enrollment | False positive for a paid key | Requires a known, maintained population |
| 3. Exact bitmap | One bit per stable numeric slot | Never while the slot and bit persist | Réti nodes, no equivalent native index today |
| 4. Paid flag in the registry grant | One bit in a byte already allocated | All credited grants change and no other funding evidence is used | Native and Réti, tested on private ledgers |

### 1. Forgetful set

Use a direct-mapped cache. Hash the domain-separated permit key, select a slot, then compare the **entire 32-byte digest** with its contents. Treat an empty slot as a miss, including the reserved all-zero value. A miss requires payment unless an existing permit or level independently proves funding. Record the digest only in the same successful transaction as that proof. A slot collision evicts an old entry. A false hit would require a full digest collision under this design. Short fingerprints would reintroduce mistaken waivers.

For `n` distinct keys inserted once into `s` uniformly selected slots, expected occupied slots are `s × (1 − (1 − 1/s)^n)`. The last column estimates a uniform sample of those original keys immediately after insertion, before any further writes. These are estimates for the cache alone.

| Payload | Slots | Shared MBR in ALGO | Keys retained out of 1,453 | Returning keys missed |
|---|---:|---:|---:|---:|
| 4 KiB | 128 | 1.6413 | 128 | 91.2% |
| 32 KiB | 1,024 | 13.1101 | 776 | 46.6% |
| 128 KiB | 4,096 | 52.4404 | 1,223 | 15.8% |

The first two rows assume one box with a one-byte name. The last uses four 32 KiB boxes. A 32 KiB box consumes 16 references worth of pooled I/O even for a single slot. Smaller shards can reduce the per-call budget. At 128 KiB the cache already costs more than the 32.3405 ALGO of exact receipts for the modeled population. Predictable eviction can impose repeat costs on others. A keeper must be able to use a prepaid level even after eviction.

### 2. Counting Bloom filter of unpaid keys

Initialize the filter with every eligible **unpaid** key. A positive means payment is required. After a successful first payment, remove that key. A false positive now charges a returning user.

Two requirements break this approach for NodeUp. A newly eligible key absent from the initial population would look paid. Also, removing a false positive could decrement counters belonging to other unpaid keys. The gate would need exact evidence of enrollment and of which entries may safely be removed, plus protection against counter overflow. Native rosters can appear at any time. The additional bookkeeping defeats the storage goal.

### 3. Exact bitmap for Réti

The gate already [validates node numbers 1 through 8](../contract/updater.algo.ts#L887). With positive validator IDs, assign bit `8 × (validatorId − 1) + (node − 1)`. One byte represents all eight node positions for one validator ID. A 256-byte box covers IDs 1–256 for 0.1053 ALGO. A 4 KiB box covers IDs 1–4,096 for 1.6413 ALGO. Both estimates assume a one-byte box name.

Validate the live assignment before setting a bit. Handle higher IDs with additional pages and include the actual page-name length in MBR. Never wrap an ID into an occupied page. Credit follows the node position through owner or pool changes, matching today's receipt key. The highest ID determines coverage. Native roster hashes have no dense index. Hashing them directly to bit positions would allow false waivers.

### 4. Paid flag in the registry grant

The [registry](../contract/delegation/registry.algo.ts#L39) already stores a 105-byte record per grant. In the prototype, byte 104 is `00` for revoked, `01` for active and unpaid, and `03` for active and prepaid. Time-based expiry is still checked separately. Settlement still costs 0.0573 ALGO in registry MBR per grant.

During the [existing grant lookup](../contract/updater.algo.ts#L712), the registry verifies the bound gate as caller, owner, scope, status and minimum expiry. It optionally sets the flag and returns the delegate, expiry and **previous** status. The gate validates a common delegate across the roster and enforces the group payment. A failed group rolls back all flag changes. The public two-argument lookup stays read-only. This avoids an additional [inner transaction](https://dev.algorand.co/concepts/smart-contracts/inner-txn/).

| Action | Prototype behavior |
|---|---|
| Manual booking | A full permit or any previously paid valid grant for this exact scope establishes funding. Otherwise charge. Mark the current grants. |
| Store or refresh a level | An existing level also establishes funding. Charge separately for a new level record. Mark the current grants. |
| Keeper booking | Revalidate the grants recorded in the level. No new marks or keeper deposit on a correctly prepaid level. |
| Cancel or clear a level with no declined digest | Leave payment flags unchanged. Preserve exact scheduling restrictions. |
| Renew some grants | A remaining paid grant in the same validated roster carries credit to its replacements. |
| Renew all grants | Replace a stored permit or refresh an existing level to carry credit forward. Without either, the new grants require another deposit. |
| Revoke | Clear the grant status. A revoked grant cannot authorize a booking. |

Manual booking does not read the level. With all-new grants and a level but no permit, refresh the level before booking manually to preserve credit. A keeper continues to use the old grant IDs until the delegate refreshes the level.

## Which boxes remain?

| Record | Lifetime | Native MBR in ALGO | Réti MBR in ALGO |
|---|---|---:|---:|
| Registry grant | Per issuance, retained after revocation | 0.0573 per member | 0.0573 per node |
| Full permit | Until cancellation or replacement, including after expiry | 0.1089 for one member, +0.0128 each extra | 0.1249 |
| Scheduling marker | Per scheduled member or Réti node, survives cancellation | 0.0221 each | 0.0161 |
| Level and automatic history | Optional per booking key | 0.0685 for one member, +0.0128 each extra | 0.0621 |

A native account can appear in several rosters and have several grants. The [marker](../contract/updater.algo.ts#L772) tracks its future reservation and most recent charged UTC hour across all of them. Putting this state in each grant would lose that shared limit. A new roster below 30,000 online ALGO can start immediately without creating a marker, although the deposit still covers later scheduling.

A further reduction would be to delete markers once there is no future reservation and no current-hour charge. This requires an explicit cleanup call or a safe cancellation path, plus reserves to recreate markers. A permit and level could share a physical box, but they have independent lifetimes. Cancellation must preserve automatic history. Neither change was included in these tests.

## Cost comparison

The exact control uses the permit box itself. Missing means never paid, zero-length means prepaid and idle, and full means booked. On first level setup create an empty permit, on booking resize it to the full length, and on cancellation resize it to zero. A zero-length box still incurs the base and name costs under [Algorand's MBR formula](https://dev.algorand.co/concepts/smart-contracts/storage/box/).

Amounts below are ALGO. Deposits exclude network fees. Gate balances exclude the shared calendar, registry and app base. Cancellation frees minimum balance for the gate without refunding the delegate.

| Cost | Current receipt | Empty permit | Grant flag |
|---|---:|---:|---:|
| Native first manual deposit, one account | 0.1535 | 0.1310 | 0.1310 |
| Native first stored level, including prepayment | 0.2220 | 0.1995 | 0.1995 |
| Native gate MBR after scheduled cancellation, no level | 0.0446 | 0.0378 | 0.0221 |
| Réti first manual deposit | 0.1571 | 0.1410 | 0.1410 |
| Réti first stored level, including prepayment | 0.2192 | 0.2031 | 0.2031 |
| Réti gate MBR after scheduled cancellation, no level | 0.0322 | 0.0254 | 0.0161 |

The grant flag frees 0.0157 ALGO more than an empty native permit after cancellation. One repeat deposit costs the delegate 0.1310 ALGO. The extra balance released and the extra payment affect different parties.

### Private-ledger measurements

I compared format 3 with temporary empty-permit and grant-flag builds on separate Algorand dev-mode ledgers using scenarios from [tests/tiers.sh](../tests/tiers.sh) and [tests/private-grants.sh](../tests/private-grants.sh). The first three numeric columns show AVM budget consumed in simulation. The last column gives the [minimum group fee](https://dev.algorand.co/concepts/transactions/fees/) inferred from the outer and inner transaction counts at a 1,000 microAlgo base fee. It includes a payment or resource call where used.

| Operation | Current | Empty permit | Grant flag | Fee in all three, ALGO |
|---|---:|---:|---:|---:|
| Native first setLevel | 540 | 533 | 587 | 0.003 |
| Native first manual, scheduled small | 1,089 | 1,073 | 1,136 | 0.004 |
| Native first manual, 6% stake | 8,159 | 8,144 | 8,206 | 0.014 |
| Native automatic, below scheduling floor | 750 | 737 | 783 | 0.002 |
| Native automatic, 6% stake | 8,191 | 8,178 | 8,224 | 0.013 |
| Native automatic, five members | 2,112 | 2,098 | 2,305 | 0.007 |
| Réti first setLevel | 837 | 830 | 884 | 0.005 |
| Réti automatic, one pool | 1,052 | 1,039 | 1,085 | 0.004 |

Both variants removed one box reference in each case. The five-member booking still needed a grouped resource call. The scheduled small voter held 0.5% of stake. The immediate case used an offline account. The 6% cases started within the first five minutes of a UTC hour. Calendar occupancy and timing can change budget purchases. The [manual CLI](../lib/booking-request.sh#L184) still sets 257 minimum fees, so these changes alone would leave its 0.257 ALGO app-call fee unchanged at the assumed base fee.

| Compiled approval plus clear | Current | Empty permit | Grant flag |
|---|---:|---:|---:|
| Gate, bytes | 8,183 | 8,162 | 8,190 |
| Headroom under 8,192 bytes | 9 | 30 | 2 |
| Registry, bytes | 1,876 | 1,876 | 2,010 |

The first grant implementation exceeded the gate budget. Fitting it required moving owner, scope and minimum-expiry comparisons into the registry. This makes the registry's upgrade path part of the review for those checks. Measurements used Puya TS 1.3.1, Puya 5.10.1 and a local algod reporting 5.1.0. No migration logic is included in these sizes.

**Behavior verified on the private ledgers**

- Direct calls could not set the paid flag. Cancellation, clearing the level and an insufficient deposit left an unpaid grant unchanged.
- Manual replacement using a new grant retained credit while a permit existed. A level refresh also carried credit to a new grant. A two-member roster retained credit through a one-member renewal.
- After cancellation and level deletion, renewing all grants required a second permit deposit. Revoking a paid grant blocked the keeper's first booking on a fresh level.
- A fresh scheduled native voter added 131,000 microAlgo of gate minimum balance and left 22,100 after cancellation, excluding the calendar. A new offline voter left no gate MBR after cancellation and level deletion. Its registry record remained.

## Security, privacy and migration

**Authorization stays exact.** A cache, counter, bitmap or grant flag can affect storage charges only. Keep the existing live owner, scope, delegate, expiry, calendar and release checks. In a production grant design, validate distinct, sorted native membership before any marking. The current [weight check](../contract/updater.algo.ts#L687) rejects duplicate accounts during booking. Level setup lacks that check. A repeated grant in one call must never count its own earlier write as proof of funding.

**There is little anonymity gain.** A forgetful set makes older payment history harder to enumerate from current state. A bitmap exposes which Réti positions paid. A grant flag links prepayment directly to a public owner and delegate. It can reflect level setup alone. Booking arguments, box references, registry records and [booking events](../contract/updater.algo.ts#L835) still reveal participation. Removing the receipt does not erase ledger history.

**Migration must preserve old credits.** An existing level with no permit and all grants at `01` would leave a keeper without recognized prepayment. Preserve dormant receipts until they can be converted, even if the old grants have expired. For the empty-permit design, teach readers to distinguish an absent box from a zero-length value. For the grant design, version both interfaces, update program pins and adapt the [Bash reader](../lib/booking.sh#L103), [PowerShell reader](../lib/booking.ps1#L116), enrollment and revocation tools, transaction builders and [keeper](../autoattest/tiers.py#L736) before emitting status `03`. Replace the [receipt-based reserve calculation](../docs/GOVERNANCE.md#gate-account-reserve) with accounting for prepaid commitments. Free MBR may still be needed to recreate a permit.

### Sizing assumptions

The population model uses the local 5 December 2026 mainnet stake snapshot at round 67,606,708. Grouping pools by Réti validator and node and treating each remaining account as a separate roster gives 1,398 native and 55 Réti keys. Actual NodeUp enrollment and lifetime roster churn may differ. The ordinary Bloom estimate used two chained SHA-512/256 digests, four double-hashed positions and 10 million random index-pair queries after inserting those keys. Only the current, empty-permit and grant-flag designs were exercised on private ledgers.
