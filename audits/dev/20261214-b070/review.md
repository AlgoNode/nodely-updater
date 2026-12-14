# B070 independent review: format 4 gate (PR #16)

- **Date:** 2026-12-14
- **Target:** branch `b070-contract-leftovers`, PR #16. Contract change `7d1bdf2..0bf1cf1`, merged with `origin/main` at `77dcd56` (the only conflict was in `docs/USER-GUIDE.md`; `contract/` unchanged by the merge).
- **Reviewer:** one fresh reviewer agent (Claude Opus), read-only. It was given the diff, the contract sources (`contract/updater.algo.ts`, `calendar.algo.ts`, `upgrade.algo.ts`, `contract/delegation/`), the clients and the tests, and no prior opinion.
- **Verification:** every finding was re-checked against the source by the session that fixed the branch. The minimum-balance question was checked against go-algorand (`ledger/eval/applications.go`, `ledger/eval/eval.go`).
- **Program size:** `Updater` approval 8,180 B + clear 4 B = 8,184 of 8,192 B, **8 B free** (`contract/artifacts.py --check` reproduces it).

## Scope checked

| Area | Result |
|---|---|
| Refund correctness | No drain, no double refund, no wrong receiver, no refund on automatic bookings. A receipt is written only by `prepay`, only when none exists, with payer `Txn.sender`, and `deposit()` requires that same sender. The receipt is deleted before the payment, so a second cancel pays nothing. A kind-3 permit or an existing level record keeps the receipt and pays nothing. A third-party cancel pays the stored payer, never the caller. No governance path deletes permits or receipts |
| Fee and box rent | `5000 + 400 × (2k + 226 + tail)` is exactly the permit (`k`, 169 + tail) plus the 56-byte receipt (`1 + k`). The tail length is fixed per key, so a rebook never grows the permit past what was paid. The inner payment has `fee: 0`: the caller pays 2,000 microAlgo. The smallest refund is 147,400 microAlgo, so a closed payer account can still receive it |
| Stale cancel authorization | Offsets are correct (until 96, cycle 104, kind 112, end 153). A third party cannot make a live booking stale: that needs a pause, a majority change of the release, or the window or expiry to pass. Wrong `members` give another key, which is not stale. The minimum-lifetime check cannot underflow (`end > now`, `until > round`) |
| `setPolicy` | Bounds are the same as in the three old methods. The ballot is `sha256(selector ‖ sequence ‖ 5 values)`, so votes for different tuples never count together, and old `setSmallPolicy` / `setGrowthReserve` / `setHoldRounds` ballots cannot match. The ARC-56 arity table matches all 28 methods. The 'release table full' check still holds inside the deciding vote |
| Format 4 migration | `old ‖ sender ‖ zero(8)` reads a 56-byte receipt as its stored payer and rent, and a 16-byte receipt as the caller and 0. A third party who triggers it receives 0 |
| Clients, formats 2-4 | Shell and PowerShell deposit formulas agree with the contract for formats 2, 3 and 4 (native `324 + 32n`, Réti 380); marker references from format 3; `autoattest/tiers.py` accepts 2, 3 and 4 |

## Findings

| # | Finding | Severity | Verdict | Fix |
|---|---|---|---|---|
| F1 | Marker rent is charged again after every refunding cancel | Low | Confirmed, by design; not fixed. **Operator decision** | Docs state the cost (GOVERNANCE.md, Rent refund) |
| F2 | Anyone can force a full redeposit by cancelling a stale booking, including deleting a legacy 16-byte receipt | Low | Confirmed, by design; not fixed. **Operator decision** | Docs state that a stranger can trigger it |
| F3 | A receipt that outlives its permit is refunded from the gate's shared free balance | Low | Confirmed | GOVERNANCE.md: the claim "a refund keeps it above its minimum balance" corrected |
| Q1 | Does the inner payment fail if the minimum balance is checked before the permit is deleted? | - | Rejected | None needed |
| I1 | Anyone can cancel an old-cycle unfinished automatic permit after a resume, which unblocks `bookAuto` | Info | Confirmed, intended | None |
| I2 | Stale docs about sending ALGO and the creation format | Info | Partly confirmed | GOVERNANCE.md and TESTING.md corrected |
| I3 | The client skips the expiry minimum for window 0 (earliest) | Info | Confirmed, not fixed | None |
| I4 | The lifetime rule assumes rounds of at least 2 s | Info | Confirmed, not exploitable today | None |
| I5 | No migration test from format 2 | Info | Confirmed, not fixed | None |

### F1: marker rent charged again (low, operator decision)

- `prepay` ([updater.algo.ts:750](../../../contract/updater.algo.ts)) charges for markers (22,100 microAlgo per native account, 16,100 per Réti node) whenever the receipt is missing. No `m` box is ever deleted (the only `Box.delete` calls are for `t`, receipt, permit and level keys).
- On formats 2 and 3 the receipt was never deleted, so a key paid marker rent once. On format 4 every non-automatic cancel deletes the receipt, so the next booking pays the markers again. The gate keeps that amount.
- GOVERNANCE.md already says "The node's next booking pays the full deposit again, markers included", so this is the intended design.
- The suggested fixes do not work here:
  - Refunding the marker rent leaves permanent marker boxes without funding, which is a drain.
  - Charging only for missing markers needs a per-member `Box.length` loop in the contract and a matching change in both clients' deposit formulas. That is far beyond the 8 free bytes.
- **Cost:** 22,100 microAlgo per native account (16,100 per Réti node) for each cancel and rebook.

### F2: stranger forces a redeposit (low, operator decision)

- After a pause and resume, or once a window or expiry passes, every such booking is stale and anyone can cancel it (`cancel` and `cancelReti`, [updater.algo.ts:1033](../../../contract/updater.algo.ts), [:1054](../../../contract/updater.algo.ts)).
- The cancel refunds the 56-byte rent to its payer, or deletes a 16-byte legacy receipt with a 0 payment. The node's next booking then pays the full format 4 deposit.
- The permit and receipt part comes back on a later cancel; the marker part (F1) does not.
- A rebook signed with no deposit, because a receipt existed, fails at `deposit()` if a stale cancel lands first. It must be re-signed with the deposit.
- The suggested fix (keep the receipt on a third-party stale cancel) contradicts the B070 behaviour: "anyone can cancel a stale booking", "every non-automatic cancel refunds", and old receipts read as "payer = caller, rent 0". It also costs bytes.
- The legacy rent was never refundable on formats 2 and 3, so the delegate loses nothing beyond F1's marker rent. The attacker pays 2,000 microAlgo per cancel.
- GOVERNANCE.md (Rent refund) now says that anyone can trigger this.

### F3: orphaned receipt and shared balance (low, docs fixed)

- After the first `setLevel` and then `setLevel` to level 0 with nothing declined, or after a cancel with a level record followed by its removal, a 56-byte receipt can remain with no permit and no level record. Its permit share has been in the gate's free balance since the deposit.
- `approveRelease` ([:507](../../../contract/updater.algo.ts)), `removeRelease` early records, the calendar box and markers for legacy receipts are funded from that same balance with no deposit. On an underfunded gate the later refund makes the cancel fail until someone tops the gate up. Nothing is lost.
- GOVERNANCE.md said "The gate held the refunded rent since the deposit, so a refund keeps it above its minimum balance". That is not strictly true and has been rewritten.
- A refund inside `setLevel` would contradict the USER-GUIDE's "no refund" and cost bytes. The funding guidance at "Costs and funding" already tells operators to track these commitments.

### Q1: minimum balance during the inner payment (rejected)

- `cancelBooking` deletes the receipt, pays the receipt's rent, then deletes the permit.
- go-algorand skips minimum-balance checks for inner transactions (`ledger/eval/applications.go`: "We don't check min balances during in app txns ... `checkMinBalance` will take care of it when the top-level txn concludes"). `eval.go` then runs `checkMinBalance` over all modified accounts, the gate included, after the top-level transaction.
- By then the permit is deleted, so the order does not matter. Reordering would cost bytes for no effect.

### I1-I5 (info)

- **I1:** cancelling an old-cycle unfinished automatic permit returns its calendar capacity and lets `bookAuto` book the new cycle. This is consistent with "anyone can cancel a stale booking". The 'automatic booking pending' guard now applies only to current-cycle permits.
- **I2:** confirmed and fixed:
  - GOVERNANCE.md, overview: "Its program never sends ALGO" now says formats 2 and 3 never send ALGO and format 4 sends only the rent refund.
  - GOVERNANCE.md, global state table: `format` is 4 at creation in this source.
  - TESTING.md, `tests/tiers.sh` Money row: "sends no ALGO ... nothing is refunded" now describes the refund that section 9 checks. The reviewer missed this one.
  - Not changed: README.md ("The gate never sends ALGO") and USER-GUIDE.md ("The current gate program never sends ALGO"). Both describe the deployed format 2/3 gates and already say a later gate could differ.
  - No test guards these doc lines, so the doc fixes carry no failing test. The existing doc tests (`tests/docs-one-liners.sh`, `tests/docs-output-paths.sh`) pass.
- **I3:** for window 0 the window is chosen on-chain, so the client cannot compute the minimum. A short expiry fails atomically on-chain with `expires before its window`, and nothing is paid. Not fixed.
- **I4:** a round counts as at most 2 s. With faster rounds a live booking's expiry could pass before its window ends, which makes it stale and cancellable by anyone. Mainnet rounds take about 2.8 s. Revisit if consensus round time drops below 2 s.
- **I5:** a format 2 receipt has the same 16-byte layout as a format 3 one, and the migration code path is the same. Only the format 3 fixture (`tests/fixtures/format3-approval.json`) is tested.

## Outcome

- No critical, high or medium findings.
- **No contract change.** The program is unchanged at 8,184 / 8,192 B, 8 B free.
- **Doc fixes:** GOVERNANCE.md (overview, `format` row, Rent refund) and TESTING.md (tiers Money row).
- **Operator decisions:** F1 and F2. Either accept the marker re-charge and the third-party-triggered redeposit as the format 4 cost, or schedule a contract change that charges markers only once. That change needs bytes this program does not have, plus client deposit changes.
