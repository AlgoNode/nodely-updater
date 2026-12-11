# NodeUp smart contracts: audit

- Audit date: 2026-12-11 (Europe/Warsaw). Auditor: Claude Mythos 5.2.
- Audited commit: `1e7332d` on `main` (contract sources last changed in `6020e77`).
- Scope: the gate (`Updater`), its delegation registry (`DelegationRegistry`), the grant escrow and the shared calendar, upgrade and payment-proof code. The node clients (`updater.sh`, `lib/`) were read only where a contract rule depends on a client check.
- `audits/dev/20261211/audit-astra62.md` appeared in this folder while this audit ran. I saw its section headings in a directory listing and did not read its text. Every finding below was derived from the source and, where marked, reproduced on a private ledger.

| Program | Source | Bytes | SHA-256 of the compiled program |
|---|---|---|---|
| Gate approval | `contract/updater.algo.ts`, `calendar.algo.ts`, `upgrade.algo.ts` | 8,097 | `c3d069c937bd0ad8794caf8c87740d4be77c39bdd2aff31739721ae4ff745655` |
| Gate clear | - | 4 | `ebf590a0e4e35bf753f533eb6e5a8d40f36b895fea7c7d489a3a0045c011de33` |
| Registry approval | `contract/delegation/registry.algo.ts`, `proof.algo.ts`, `upgrade.algo.ts` | 1,915 | `1b7df5474a43baa1621da1b7dd564be6119d7fc5ab27686ed7ff5a7b31aa19fa` |
| Registry clear | - | 4 | `ebf590a0…c011de33` |
| Grant escrow (LogicSig template) | `contract/delegation/escrow.teal` | 291 with its 112-byte parameter | per grant |

## Verdict

- I found no way to make the gate record an approval, an early opening, a booking or a grant that its rules do not allow, and no way to move ALGO out of the gate, the registry or an escrow other than the paths the code names.
- The weak part is the upgrade calendar. It can be filled by accounts that hold no stake, for about 70 ALGO, and the admins have no call that removes such bookings (H1). Two related gaps let one key use up an hour's priority starts (M1) and let one large account reserve its stake many times (M2).
- The remaining findings are low: a grant proves a payment and nothing more (L1), a reject does not bind a majority that votes in one group (L2), and four smaller gaps between the documents and the program (L3 to L6).
- None of the findings makes a node install software. All of them cost availability of bookings, or admin and validator attention.
- The gate has 91 program bytes free. Every on-chain fix below needs room, so decide them together.

## Findings

| ID | Severity | Finding | Reproduced | In the documents today |
|---|---|---|---|---|
| H1 | High (availability) | Keys with no online stake can take every ordinary start of the small-validator calendar | Yes (P2) | No |
| M1 | Medium | One key can use up every priority start of an hour | Yes (P1) | No |
| M2 | Medium | The stake-weighted calendar charges per key, so one account's stake is reserved once per member list | Yes (P3) | No |
| L1 | Low | A grant or revocation proves a payment from A, not A's intent | By reading | No |
| L2 | Low | Rejects do not bind a majority that votes in one group | Yes (R1) | Partly: the reject table says 2 of 5 block |
| L3 | Low | A digest listed twice in a proposal keeps only its first platform mask | Yes (P4) | No |
| L4 | Low | The 3-day mainnet upgrade wait is checked by nothing | By reading | Contradictory |
| L5 | Low | A platform change keeps the automatic booking made for the old platform | Yes (Q1) | No |
| L6 | Low | An approved proposal with a too-high version stops later automatic bookings | By reading | Partly ("Wrong proposal") |
| I1 to I6 | Informational | See [Informational](#informational) | - | - |

Severity is my grading: High = anyone can deny the gate's main service to most validators at low cost; Medium = the same for a part of the service, or with a costly precondition; Low = needs an unusual precondition or an admin error.

### H1. Keys with no online stake can take every ordinary start of the small-validator calendar

Where:

- [`weight()`](../../../contract/updater.algo.ts#L638-L656) adds only online balances (line 648). A member list whose total is 0 is "small" (line 654).
- [`book()`](../../../contract/updater.algo.ts#L722-L733) then takes a start from [`allocateSmall()`](../../../contract/calendar.algo.ts#L89-L134): `ordinary` starts per hour (default 15), 24 hours ahead.
- A key is `n` + SHA-256 of any sorted account list. Its only requirement is a grant from each account to the caller.
- No admin call cancels or expires another key's booking. A pause does not return starts.

Attack:

1. Create funded accounts that never go online. Each grants the attacker's delegate with the normal PAY. The delegate gets the payment back at settlement, less the registry storage.
2. Book each key into the next free start. 15 keys fill an hour; 360 keys fill the 24 bookable hours. Any approved release works as the target, also an old one still in the release table.
3. A bot rebooks each key when its start has passed. A start of hour H+24 becomes bookable when the clock passes the same minute of hour H, so the bot takes it in that block.

| Cost for the attacker | microAlgo |
|---|---|
| Grant, net (registry box 57,300 + payment and settlement fees) | about 61,300, once per key |
| Booking box and receipt, one account | 131,400, once per key |
| Each later booking | fees only, about 3,000 |
| 360 keys | about 70 ALGO once, then 1 to 2 ALGO per day |

Effect:

- An honest small validator gets `requested hour full` for a chosen hour and `calendar full` for "first free".
- Small validators are every node below the threshold (default 1% of online stake).
- Automatic bookings (`bookAuto`) use the same starts and fail the same way.
- Nodes keep running. They do not upgrade through NodeUp until a start is free. During a critical release this delays every small validator that relies on the job.

Reproduced (P2): 15 keys with no stake took all 15 starts of one hour; the 0.5% validator was refused that hour with `requested hour full`.

What admins can do today:

- `setSmallPolicy` with `ordinary` 60 raises the attacker's one-time cost to about 280 ALGO. Nothing removes the bookings already made.

Fix options (each needs program bytes):

- A stake floor for the shared starts: keys below a floor (for example 30,000 ALGO online) draw from a small separate count per hour, so real validators keep the rest. Offline and suspended nodes can still book, in that lane.
- Or require online stake at or above a floor and let offline nodes upgrade by hand.
- Either way, add an admin-voted removal of a named booking, or an expiry of unused starts, so a filled calendar can be cleared.

### M1. One key can use up every priority start of an hour

Where:

- A priority booking starts "now" and adds 1 to the hour's count ([calendar.algo.ts:94, 107-108, 130](../../../contract/calendar.algo.ts#L94-L130)).
- [`refund()`](../../../contract/calendar.algo.ts#L142-L143) returns only starts that are still in the future. A priority start never is.
- So each repeat of `bookNative` or `bookReti` with `requested = 1` by the same key adds one more start, until the hour reaches `maximum` (default 20).

Reproduced (P1): one key with no stake was accepted 20 times in one hour. The 0.5% validator's priority booking was then refused with `requested hour full`.

Effect:

- Priority is closed for everyone in that hour. Cost: one key (about 0.2 ALGO once) and at most 20 fees per hour; 5 when the hour's ordinary starts are taken.
- An honest validator that repeats a priority booking after a missed window also burns a second start.
- Together with H1, no small validator can book at all.

Fix: one counted start per key per hour. When the key's receipt already holds a small start in the current hour, refuse the new priority booking or keep the count unchanged. This is a few bytes in `book()`.

### M2. The stake-weighted calendar charges per key, so one account's stake is reserved once per member list

Where:

- The permit key of a native node is the hash of its member list ([updater.algo.ts:692-696](../../../contract/updater.algo.ts#L692-L696)). The weight is the sum of the members' online stake.
- Nothing ties an account to one live reservation. `{V}`, `{V, x1}`, `{V, x2}` are three keys, each charged V's full share plus the growth reserve. `x1`, `x2` can be accounts with no stake.

Reproduced (P3): V1 holds 6%. Four member lists that contain V1 reserved 63,000 millionths in each of four hours. V2 (6%) was refused in all four with `requested hour full`, although V1 can restart only once.

Effect and cost:

- The holder must control at least the threshold (default 1% of online stake), or obtain a grant from such an account (L1).
- A 3% holder fills each hour to 94.5% with three lists. 75 lists (about 20 ALGO in grants and boxes) keep every validator at or above 1% out of all 25 hours of the horizon. Rebooking costs fees.
- This overstates stake, so the 10% hourly cap is never exceeded. The harm is denial of bookings to large validators.

Fix options:

- One live reservation per account: a marker per member, written by `book()` and cleared by cancel or by the next booking after the window. This is the complete fix and costs a box per member and program bytes.
- Smaller step: refuse members with no online stake in a stake-weighted booking. It removes the free padding; a holder with several online accounts can still combine them. It also refuses a node that has a suspended account next to online ones, so weigh it against that case ([SCENARIOS.md](../../../docs/SCENARIOS.md)).

### L1. A grant or revocation proves a payment from A, not A's intent

Where: [`settle`](../../../contract/delegation/registry.algo.ts#L46-L86) accepts any plain PAY from A to the escrow with the exact amount ([proof.algo.ts](../../../contract/delegation/proof.algo.ts)).

- Whoever can make account A pay a chosen address a chosen amount gets a grant in A's name: 3,281,300 microAlgo to the escrow of their own delegate. Examples: a custodial or exchange wallet that pays withdrawals, a faucet, a payout service. The payment must have no note, lease, rekey, close or group.
- The same works for a revocation: 131,700 microAlgo to a revocation escrow ends A's real grant. The remainder returns to A.
- The node accepts a booking from any delegate whose grants are live for its accounts; a scheduled poll does not compare the delegate with a configured one ([lib/booking.sh:77-108](../../../lib/booking.sh#L77-L108)).

Effect, only for accounts that pay on request:

- The attacker has the delegate's powers for that node if it runs NodeUp: book approved releases, book early, set the automatic level, cancel.
- Without NodeUp on that node: the attacker can use A's stake weight in the calendar (M2).
- A's other funds are not at risk.

Fix: state it in the user guide ("do not use NodeUp for a participating account that also pays out on request"). If such accounts must be supported, add a second grant path signed by A as an application call.

### L2. Rejects do not bind a majority that votes in one group

Where: a reject is a ballot for one sequence, manifest and flags ([updater.algo.ts:212-233, 272-280](../../../contract/updater.algo.ts#L212-L280)). Any decision advances the sequence and makes every reject stale.

Reproduced (R1), 5 seats: two seats rejected; three approvals did not pass. Then one atomic group of six calls (three votes for `setHoldRounds` with the current value, three `approveRelease` at the next sequence) approved the release. The rejecting seats had no round in which to reject again.

- By reading, also without a sequence change: a seat has one ballot, so two rejecting seats cannot cover three bundles of the same digest (other manifest bytes or other flags). The third passes with three approvals.
- [GOVERNANCE.md, Reject](../../../docs/GOVERNANCE.md#reject) lists "rejects that block even if every other seat approves". That holds only while the approving seats vote one by one.
- A hold is the only brake a majority cannot pass, and only when it is placed before the deciding vote.

Fix: correct the document. If a binding reject is wanted, count rejects per digest across sequences (new state, more bytes).

### L3. A digest listed twice in a proposal keeps only its first platform mask

Where: [`proposeRelease`](../../../contract/updater.algo.ts#L441-L470) checks that masks do not overlap, not that digests differ. [`listed()`](../../../contract/updater.algo.ts#L381-L386) returns the first match, and [`approveRelease`](../../../contract/updater.algo.ts#L488-L489) copies that mask.

Reproduced (P4): a proposal with one digest twice (masks 1 and 2) was accepted; the approved release has mask 1.

Effect: `bookAuto` refuses the second platform (`release is for another platform`). The proposal cannot be changed; the fix is a new manifest with other bytes. Manual bookings are not affected.

Fix: refuse a repeated digest in `proposeRelease`, or check it in `release.sh`, the automated proposer and "Check a release before you vote".

### L4. The 3-day mainnet upgrade wait is checked by nothing

- The program accepts 900 seconds on every network ([upgrade.algo.ts:10](../../../contract/upgrade.algo.ts#L10), [updater.algo.ts:116](../../../contract/updater.algo.ts#L116)). `wait` cannot be changed later.
- The clients do not read `wait`.
- [GOVERNANCE.md:85](../../../docs/GOVERNANCE.md) lists "at least 3 days on a mainnet gate" under "Fixed in the program". Line 843 says the contract does not enforce it.
- After the wait, a majority can replace both programs. A 15-minute gate gives validators 15 minutes to use "the validator's brake".

Fix: enforce 259,200 inside the existing mainnet branch of `create()` (lines 120-122), or make the clients refuse a mainnet gate with a shorter wait. Correct line 85 in either case.

### L5. A platform change keeps the automatic booking made for the old platform

Where: [`setLevel`](../../../contract/updater.algo.ts#L834-L835) cancels the automatic booking for level 0, a lower level or a declined binary. It does not compare the platform.

Reproduced (Q1): level 3, platform 0; `bookAuto` of a digest with mask 1; `setLevel` to platform 1. The kind 3 booking of the platform-0 digest stayed. The same `bookAuto` is then refused.

Effect: the stale booking holds the node's start until its window ends. The node checks its own platform in the manifest, so it installs nothing wrong. The right build of the same version can be booked over it.

Fix: cancel the automatic booking when the platform byte changes.

### L6. An approved proposal with a too-high version stops later automatic bookings

Where: `bookAuto` books only a version above the last one in the level record ([updater.algo.ts:886-887](../../../contract/updater.algo.ts#L886-L887)). The version comes from the proposal, which the first proposer of a manifest and flags writes for good.

- If the majority approves a proposal whose version is too high (5.10.0 for 5.1.0) and it is booked automatically, every such level record keeps that version.
- The corrected release and every later lower version are refused with `already booked or older`. A pause and resume does not help: the version is compared first.
- Recovery is per validator: the delegate deletes the level record (level 0, no declined binary) and sets it again, paying 68,500 microAlgo.
- Nodes refuse a manifest whose version differs from the proposal, so nothing wrong installs.

Fix: add the version comparison to "Check a release before you vote" as a required step, and the recovery to the user guide.

### Informational

| ID | Note |
|---|---|
| I1 | `bookAuto`'s caller chooses the build and the moment. On a new level record any covered approved release can be booked, also one older than the node runs (the node skips it; the start is used). With a binary-only build and its public build both approved, the caller picks which is booked first. Remove superseded releases, as [GOVERNANCE.md](../../../docs/GOVERNANCE.md#same-version-rule-of-bookauto) already advises, and change "the caller chooses nothing" to "the caller chooses the build and the moment". |
| I2 | `maximum` has no upper bound and `threshold` can be 10% (`setSmallPolicy`). With such values the small calendar no longer spreads starts. A majority setting; name safe ranges in the document. |
| I3 | The gate starts with `early` = 1. It has no effect until attesters are named, and every `setAutoAttesters` sets it again. Duplicate keys or seat addresses in the list make a threshold unreachable (documented). |
| I4 | 91 program bytes are free. Passing 8,192 bytes costs every caller extra references ([Program size](../../../docs/GOVERNANCE.md#program-size)). Plan the fixes as one upgrade. |
| I5 | Release boxes, the calendar box and a `removeRelease` early record are paid from the gate account. Short funds stop the deciding vote or the first booking (documented in "Gate account reserve"). |
| I6 | `seen` is written on every seat call and never read by the program. The events already record each seat call; dropping the stamp would free bytes for the fixes. |

## What holds up

Checked by reading every source line, by recomputing each record offset and box size, and by the runs in [Checks](#checks).

| Property | Evidence |
|---|---|
| Builds are reproducible | A clean export of `1e7332d` built with puya-ts 1.3.1 gives the pinned programs; `artifacts.py --check` passes |
| Only NoOp calls, plus `upgrade()` as an update | Router in `contract/approval.teal` lines 115-134, 388-398 and 412-417: every other completion fails; a bare call fails |
| Nothing leaves the gate account | The only inner transactions are fee-0 budget calls, the `bind` and `grant` calls and the two Réti reads; `artifacts.py` checks their exact fields |
| Every box a non-admin creates is paid exactly | `deposit()` (lines 709-715) with the rents of hold, early, proposal, level, booking and receipt boxes recomputed against box sizes |
| No key collisions | Box names differ by first byte and length (`t e H p n r b l` + `calendar`); global keys by length |
| Global state fits | Worst case 3 + 11 seats + 11 votes + 5 attesters + 3 upgrades + 11 hold pointers = 44 byte slices |
| Ballots cannot be reused | Selector, sequence and payload are hashed; a decision or a pause makes all ballots stale before a new roster is written |
| A hold cannot be ended by others | Only the holder's own entry is ended; the deciding and every other approval is refused while another address holds |
| An early block lasts | No path clears the marks byte; approval never reads the record; removal sets it |
| Bookings bind to state | Approval ID, consent, cycle, and live grants of every member or the Réti owner for the exact scope (gate ID, member list or node and pools) |
| Calendar accounting | Rows cannot be retagged while they hold a future start; refunds match the stored charge; no underflow path found |
| Escrow | Compiled `escrow.teal` equals `escrowBody`; the settle branch can pay only the registry (exact storage), fees at most 16 minimum fees, remainder to B; after the last settlement round only a close to A |
| Payment proof | Binds sender, receiver, amount, fee, validity rounds, genesis hash and type; leaf and node hashes use different prefixes; the index must end at 0; each escrow settles once |
| Upgrades | Exact page hashes and sizes, ready time, 30-day window, epoch; the registry runs a decision once; `renounce` ends both |
| Réti registry | Mainnet application 2714516089 (6,331 bytes, read 2026-12-11) fails every completion except NoOp: it cannot be updated or deleted |

## Documented risks I re-checked

| Risk in [GOVERNANCE.md, Risks](../../../docs/GOVERNANCE.md#risks) | My reading |
|---|---|
| Two approved public builds of one version | Confirmed in `bookAuto` lines 881-889. Unlimited switches, counter reset. An on-chain fix needs the flags of the last booking in the level record (the rebook byte has spare bits), so that only the move from a binary-only build to its public build passes. |
| A stranger spends three rebooks | Confirmed. Also after a finished manual booking of the same release: one automatic booking plus three rebooks. |
| Stolen automated attester key | Confirmed: with threshold 1 the key proposes and vouches alone. The node-side checks (official file, newer version, signature) are the limit. |
| Wrong proposal, proposal spam | Confirmed: first proposer of a manifest and flags wins for good. See L3 and L6 for two effects not listed. |
| Majority powers, no veto on upgrades | Confirmed. See L2 and L4. |
| Gate account underfunded | Confirmed (I5). |

## Trust boundaries

- Admin majority: approves any digest at once; after `wait`, replaces both programs.
- Automated attesters, `early` of them together: open any proposed build that is not binary-only for early bookings by hand.
- Creator: chooses registries, seats and `wait` at creation, nothing later. The registry accepts `bind` only from an application of its own creator, once.
- Réti registry: the gate trusts its owner and pool answers. The mainnet registry is immutable (table above).
- Node clients enforce what the contract cannot: official upstream files only, newer versions only, the proposal's version, the platform in the manifest, the early record at every poll, the current cycle, live grants, and stake against the booked share.

## Suggested order of work

1. H1 and M1 before any mainnet gate: stake floor or separate lane, one priority start per key per hour, and an admin-voted way to clear bookings.
2. L4: mainnet wait floor in `create()`; fix GOVERNANCE.md line 85.
3. M2: decide between a per-account marker and the smaller step.
4. L3, L5 and the two-public-builds rule: small checks, same upgrade.
5. Documents: L1, L2, L6, I1 to I3.

## Checks

| Check | Result |
|---|---|
| Build of a clean export of `1e7332d` (puya-ts 1.3.1, puya 5.10.1) and `artifacts.py --check` | Pass; programs equal `lib/contract-pins.json`, `lib/delegation-pins.json` and the registry hash in `updater.algo.ts:128` |
| `escrow.teal` compiled with a dummy parameter (goal 5.1.0) | 291 bytes; bytes after the parameter equal `escrowBody` |
| Mainnet read of Réti registry 2714516089 | Update and delete fail in its first `switch` |
| PoC 1 (P1 to P4) on a dev-mode private ledger, committed TEAL, harness of `tests/tiers.sh` | All four reproduced, 116 s |
| PoC 2 (R1, Q1), 5 seats | Both reproduced, 34 s |
| `tests/upgrades.sh`, clean export, private PID namespace | Pass, 179 s, 27 cases |
| `tests/governor-limits.sh`, clean export | Pass, 235 s |
| `tests/bookings.sh`, clean export | Pass, 242 s |
| `tests/tiers.sh`, clean export, private PID namespace | Pass, 355 s, 55 cases |

- The repository's suites need a private PID namespace on this workstation (`unshare --user --map-current-user --pid --fork --mount-proc`): another session's `algod` stops their client steps otherwise.
- Not done: a run on testnet or mainnet gates, the Falcon-1024 signing path, any PowerShell client, and a formal model of the calendar.
- `contract/out/` in the working tree is older than the sources (built 2026-12-10 03:09) and fails `artifacts.py --check`. It is ignored by git. Rebuild before running `tests/tiers.sh` from the working tree.

## Appendix A: PoC output

```text
POC P1 priority bookings accepted for ONE zero-stake key in hour 499170: 20 (small count in row: 20)
POC P1 an honest small validator (0.5% stake) is refused priority in the same hour: requested hour full
POC P2 ordinary starts taken in hour 499173 by 15 zero-stake keys: 15
POC P2 the honest small validator is refused that hour: requested hour full
POC P3 {V1} booked hour 499175, row total 63000
POC P3 {V1,sybil1} booked hour 499176, row total 63000
POC P3 {V1,sybil2} booked hour 499177, row total 63000
POC P3 {V1,sybil3} booked hour 499178, row total 63000
POC P3 V2 (6%) is refused in all 4 hours although V1's 6% can only restart once
POC P4 proposal with the digest twice (masks 1 and 2) accepted; approved mask = 1
POC R1 two rejects of five: three approvals at sequence 1 do not pass (no release box)
POC R1 one atomic group of six calls (3 x setHoldRounds to the current value, 3 x approveRelease) approves it: sequence 3, release box written
POC Q1 level record now names platform 1; the kind 3 booking of the platform-0 digest (mask 1) is still in place
POC Q1 the same automatic booking would now be refused: release is for another platform
```

## Appendix B: PoC script

Setup: lines 1-81, 99-105, 115-186 and 498-567 of `tests/tiers.sh` at `1e7332d`, with `root` set to the checkout. Then PoC 1:

```bash
cal_hex() { box_hex "$(printf calendar | openssl base64 -A)"; }
row_small() { local c h=$1 o; c=$(cal_hex); o=$(( (h % 25) * 256 )); [[ $((16#${c:o:16})) == "$h" ]] && echo $((16#${c:o+224:16})) || echo 0; }
row_total() { local c h=$1 o; c=$(cal_hex); o=$(( (h % 25) * 256 )); [[ $((16#${c:o:16})) == "$h" ]] && echo $((16#${c:o+16:16})) || echo 0; }
T=$(tgt PocT); MT=$(tgt PocM)
propose_release "${A[0]}" 9.0.0 "$MT" "$T"; approve "$T" "$MT" 0
bookit() { local req=$1; shift; book_mode=0 targ=$T approval=$(approval_arg "$(plain_b64 "$T")") expiry=$(($(last_round)+20000)) book_members "$req" "$@"; }
h=$(( $(now) / 3600 + 1 )); at $((h * 3600 + 5))
# P1
S1=$(member); n=0
while bookit 1 "$S1" > "$lab/p1" 2>&1; do n=$((n+1)); ((n < 40)) || break; done
echo "P1 accepted $n, row count $(row_small "$h")"
deny 'requested hour full' bookit 1 "$parent"
# P2
H2=$(( $(now) / 3600 + 3 ))
for i in $(seq 1 15); do s=$(member); bookit $((H2 * 3600)) "$s" >/dev/null; done
deny 'requested hour full' bookit $((H2 * 3600)) "$parent"
# P3
H3=$(( $(now) / 3600 + 5 ))
bookit $((H3 * 3600)) "$V1" >/dev/null
for k in 1 2 3; do x=$(member); bookit $(((H3 + k) * 3600)) "$V1" "$x" >/dev/null; done
for k in 0 1 2 3; do deny 'requested hour full' bookit $(((H3 + k) * 3600)) "$V2"; done
# P4
Dd=$(tgt PocDup); Md=$(tgt PocMdup)
propose_masks="$(word_hex 1)$(word_hex 2)" propose_release "${A[0]}" 9.1.0 "$Md" "$Dd" "$Dd"
approve "$Dd" "$Md" 0
r=$(release_hex "$Dd"); echo "P4 approved mask $((16#${r:178:16}))"
```

PoC 2: the same setup with five seats (`for i in 0 1 2 3 4` for `A`):

```bash
decide() { local sig=$1 s k; shift; s=$(sequence); for k in 0 1 2; do call "${A[k]}" "$sig" --arg "$s" "$@"; done; [[ $(sequence) == $((s + 1)) ]]; }
T=$(tgt RejT); MT=$(tgt RejM); propose_release "${A[0]}" 9.0.0 "$MT" "$T"; s=$(sequence)
for k in 3 4; do call "${A[k]}" "$reject_abi" --arg "$s" --arg "$T" --arg "$MT" --arg 0; done
for k in 0 1 2; do call "${A[k]}" "$approve_abi" --arg "$s" --arg "$T" --arg "$MT" --arg 0; done
[[ $(sequence) == "$s" && -z $(release_hex "$T") ]]
: > "$lab/bypass.txn"
for k in 0 1 2; do
    goal app method --app-id "$app" --from "${A[k]}" --method 'setHoldRounds(uint64,uint64)void' --arg "$s" --arg 30900 --fee 20000 --out "$lab/b$k" >/dev/null
    cat "$lab/b$k" >> "$lab/bypass.txn"
done
for k in 0 1 2; do
    method_refs "${A[k]}" "$approve_abi" --arg "$((s + 1))" --arg "$T" --arg "$MT" --arg 0
    goal app method --app-id "$app" --from "${A[k]}" --method "$approve_abi" --arg "$((s + 1))" --arg "$T" --arg "$MT" --arg 0 "${refs[@]}" --fee 20000 --out "$lab/c$k" >/dev/null
    cat "$lab/c$k" >> "$lab/bypass.txn"
done
goal clerk group -i "$lab/bypass.txn" -o "$lab/bypass.grp" >/dev/null
goal clerk sign -i "$lab/bypass.grp" -o "$lab/bypass.stxn" >/dev/null
goal clerk rawsend -f "$lab/bypass.stxn"
[[ $(sequence) == $((s + 2)) && -n $(release_hex "$T") ]]
# Q1
X=$(tgt PlatT); MX=$(tgt PlatM)
propose_masks=$(word_hex 1) propose_release "${A[0]}" 9.2.0 "$MX" "$X"; approve "$X" "$MX" 0
W=$(member)
set_level "$(($(level_rent 1) + $(native_permit_rent 1)))" 3 0 "$none" "$W"
auto_book "$X" "$W"; [[ $(permit_kind) == 03 ]]
set_level 0 3 1 "$none" "$W"
[[ $(permit_kind) == 03 ]]
deny 'release is for another platform' auto_book "$X" "$W"
```
