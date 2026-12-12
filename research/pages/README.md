# Removing dedicated user boxes from NodeUp

12 December 2026 · AVM 13 · Private-ledger prototype

**Accept for the modeled 12 bookings per key. Defer production adoption until the actual booking mix is known.** Exact shared pages in the gate and delegation registry pass the average cost test when it includes the first storage payment, network fees and an allowance for setup. If the test covers transaction fees alone, the prototype fails. The eight measured operations averaged 0.0070 ALGO in minimum group fees against 0.0065 today.

A native validator with one account pays **0.0285 ALGO less up front**. Each of four consecutive scheduled releases cost 0.001 more in minimum fees. Net saving for that sequence was **0.0245 ALGO** before allocating shared setup. No production contract, client or deployment was changed.

## What replaces a user box?

A box holds a sorted range of full identifiers and fixed-width records. Each table grows as users join. The number of records still grows with the number of users. Shared boxes remove the need to create a dedicated box for each key, even for delegation grants and revocations.

* A permit row proves that storage was paid for. A missing row requires the first payment. Cancellation zeroes the body and keeps the key. A live row carries the old start and weight needed to return future capacity. The native roster digest doubles as the row key, saving 32 bytes. A new roster still pays separately.
* Account markers remain independent of native rosters so changing a roster cannot erase an opened hour. Réti uses a validator and node pair. Cleared levels keep their storage with a disabled flag, so re-enabling one skips a second level deposit. This changes current billing.
* Grants retain the escrow identifier, parties, scope, expiry and active flag. Revocations disable the grant and record the consumed revocation escrow. A cached or approximate membership answer never authorizes a booking or waives a deposit.

[Page operations](pages.algo.ts) and the [gate and registry changes](contract.patch) implement this layout. A box name is the table tag and inclusive lower bound. Its value starts with the exclusive upper bound, with zero meaning infinity. The first page starts at zero.

| Table | Identifier bytes | Bytes per row including identifier | Max page bytes |
|---|---:|---:|---:|
| Native permit, roster size n | 32 | 201 + 32n | 2,048 for n = 1, otherwise 4,096 |
| Réti permit | 16 | 305 | 2,048 |
| Native level | 32 | 131 + 32n | 4,096 |
| Réti level | 16 | 147 | 4,096 |
| Native / Réti marker | 32 / 16 | 48 / 32 | 2,048 |
| Grant / consumed revocation | 32 | 137 / 33 | 4,096 |

The caller can list page names, choose the largest lower bound at or below the key, then supply that box and a slot hint. The contract checks both bounds and the exact identifier. A bad slot triggers a binary search. A missing non-root page or a stale range fails. The client must refresh the route and rebuild the group. Insertion into a full page splits at the old median in the same transaction. The new box must be absent and supplied in the access list.

The prototype encodes hints in the transaction note, 32 bytes of right-padded lower bound and one byte for the slot. Positions 0 and 1 address the permit and level. Positions 2 + 2i and 3 + 2i address grant and marker i. The gate forwards the grant hint to the registry. Settlement uses positions 0 and 1 for the escrow and any grant being revoked. Empty notes select root pages.

**Privacy is unchanged at best.** Anyone can read page contents, pivot keys, transaction notes and booking history. Sharing a box offers no anonymity. Exact keys avoid Bloom filter errors. Shared writes add contention and a potential denial of service through stale client routes. Bounded pages limit search work, but the worst-case opcode and I/O budgets need further testing.

## Measured costs

[Private-ledger results](measurements.txt) include AVM budget consumed and inner transaction counts. Numbers below are inferred minimum group fees in ALGO, including deposit payments and resource transactions where applicable. The harness used generous fee caps. Actual wallet charges depend on fee selection. The calculation uses the [Algorand minimum transaction fee](https://dev.algorand.co/concepts/transactions/fees/) of 0.001 ALGO under normal conditions.

| Operation | Current AVM cost | Shared AVM cost | Current fee | Shared fee |
|---|---:|---:|---:|---:|
| Native first level | 540 | 1,046 | 0.003 | 0.003 |
| Native automatic below floor | 750 | 1,321 | 0.002 | 0.003 |
| Native first manual, small | 1,089 | 1,583 | 0.004 | 0.004 |
| Native first manual, weighted | 8,159 | 8,829 | 0.014 | 0.015 |
| Native automatic, weighted | 8,191 | 9,021 | 0.013 | 0.014 |
| Five members, automatic | 2,112 | 5,031 | 0.007 | 0.008 |
| Réti first level | 837 | 1,310 | 0.005 | 0.005 |
| Réti automatic, one pool | 1,052 | 1,593 | 0.004 | 0.004 |

The eight rows have equal weight for this comparison. They are test cases, not observed traffic frequencies. The five-member group shared root pages. Members on different pages can require more references.

A separate run enrolled one native account with 0.5% of the private ledger's stake and booked four successive releases. Each booking went from two inner transactions to three. Using the first-level fee above, the total fell from **0.2370 to 0.2125 ALGO** including the deposit and four bookings. Common grant costs cancel out. We also verified cancellation and rebooking without another deposit, a median split on the ninth permit with all nine keys preserved, rejection of a stale route, a successful non-root booking and refusal of a revoked grant. The split test supplied two extra empty I/O references beyond the named boxes reported in the log.

## Average cost and break-even

| First storage payment in ALGO | Current | Shared |
|---|---:|---:|
| One native account, manual | 0.1535 | 0.1250 |
| One native account, automatic including level | 0.2220 | 0.1935 |
| Réti, manual | 0.1571 | 0.1430 |
| Réti, automatic including level | 0.2192 | 0.2051 |

Each additional native member adds 0.0349 ALGO for the permit and markers, plus 0.0128 for a level. The prototype adds another 0.001 per roster from 26 members up. Grant and revocation deposits stay at 0.0573 and 0.0157 ALGO.

The [cost model](cost.py) uses the [5 December stake snapshot](../noboxes.md) as a sizing scenario, with 1,398 one-account native keys and 55 Réti keys, one grant per key. Twelve bookings is a planning assumption drawn from the [registry fee reserve](../../contract/delegation/registry.algo.ts#L82). Neither key lifetime nor enrollment is measured on mainnet.

First payments fall by 40.6185 ALGO across 1,453 keys. We subtract 1.9436 ALGO for all 66 possible first-page headers, one extra gate program page and a 0.001 deployment fee allowance. This charges even unused tables. The remaining **0.026617 ALGO per key** must cover all extra fees, including setup calls, resource groups and any paid retries. Common payments and fees cancel. Deposit funding and the minimum balance it covers are counted separately.

| Bookings per key | Extra ALGO per booking | Net saving for all keys | Average saving per key | Decision |
|---:|---:|---:|---:|---|
| 12 | 0.001 | 21.2389 | 0.014617 | Pass |
| 12 | 0.002 | 3.8029 | 0.002617 | Pass |
| 14 | 0.002 | −2.0091 | −0.001383 | Fail |
| 27 | 0.001 | −0.5561 | −0.000383 | Fail |

At 12 bookings the average extra fee may reach **0.002218 ALGO per booking**. The second row is a sensitivity test. It is not a guaranteed fee ceiling. At 0.001 extra per booking the average saving runs out on booking 27. A Réti-heavy population has less headroom, and smaller populations spread setup over fewer keys.

### Balance locked in storage

For identifier length k and row width w, a page holds floor((limit − k) / w) rows. A median split leaves each child at least half full rounded down. Rows never shrink. After separately funding one header per table, each inserted row can fund its bytes and a share of the next header. The [box minimum balance formula](https://dev.algorand.co/concepts/smart-contracts/storage/box/) gives a header cost of 2,500 + 400 × (1 + 2k) microALGO. The calculator checks coverage for native sizes 1 through 30 and for Réti, grants and revocations.

| ALGO locked for the modeled population | Current | Shared upper bound |
|---|---:|---:|
| All scheduled manually | 306.4904 | 259.3349 |
| All scheduled automatically | 405.6689 | 357.0873 |
| All manual bookings cancelled, grants retained | 147.3787 | 259.3349 |

These figures include registry rows and the incremental gate program page. Shared calendar and base balances are omitted. **Dormant keys are expensive.** The current gate frees permit space on cancellation. Shared pages keep the entire prepaid slot indefinitely. A churn-heavy deployment needs a separate analysis of locked capital.

## Deployment and verification

The gate grew from 8,183 to 9,554 bytes including clear state. The fourth extra program page exceeds the current gate's upgrade check. A compatible transition or fresh deployment is required. The registry still fits its existing page allocation, but its program hash changes. Beyond 8,192 bytes the gate also uses 1,362 bytes of shared I/O budget. [Protocol limits](https://dev.algorand.co/concepts/protocol/protocol-parameters/) include 2,048 bytes per box reference and 16 access entries per app call. Long hint lists can exceed the normal 1,024-byte note size and incur extra fees.

Before adoption, implement routing in every reader and transaction builder, design a migration that preserves paid keys and grants, and replay observed lifetimes and cancellations. Test full grant and marker pages, simultaneous splits, maximum rosters, adversarial hints, governance calls and fee pooling. The fixture handles root pages and one specific split. The experiments cover up to five native members and one Réti pool. They do not establish feasibility at every roster size.

Run from the repository root with the project's contract dependencies installed, Bun, Algorand node tools and the shell integration test prerequisites. The runner uses a temporary checkout of the relevant sources and a new private network for each run. Current mode uses the checked-in TEAL. Paged mode compiles the patched contracts and verifies the registry pin. Measurements used algod 5.1.0, PuyaTS 1.3.1 and Puya 5.10.1. Generated addresses may change search costs.

```bash
bash research/pages/run.sh current
bash research/pages/run.sh paged
bash research/pages/run.sh split
WORKLOAD=cycle bash research/pages/run.sh current
WORKLOAD=cycle bash research/pages/run.sh paged
python3 research/pages/cost.py
python3 research/pages/cost.py --bookings 12 --overhead 1000
python3 research/pages/cost.py --bookings 27 --overhead 1000
```

The last command intentionally reports a failed cost test. Overhead is in microALGO per booking.
