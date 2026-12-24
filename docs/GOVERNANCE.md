# Governance

This document is for admins (governors), the guardian, release publishers and anyone deciding whether to trust the gate.

- Upgrades come only from official upstream releases. A majority of admin seats must approve the exact build (two SHA-256 digests) on-chain.
- With five or more seats each current reject raises the required majority for its exact bundle by one. Any single admin can hold a release once, for about 24 hours by default ([Voting](#voting)).
- In the current program, a binary can be approved only if a release proposal lists it. A proposal puts the version and the `algod` digests of one manifest on-chain, and nodes refuse a manifest whose version differs (`release proposal mismatch`). See [Propose a release](#propose-a-release).
- **Mainnet gate: application 3814814814**, format 5, with delegation registry 3817328145. The current seats, policy and votes are on [nup.run](https://nup.run/#/gov). New seat holders start with the [quick start](#new-governor-quick-start).
- Where this guide says "formats 2 and 3", the rule also holds on formats 4 and 5, unless the text gives a newer format its own rule.
- The testnet gate 781362887 uses format 3 with proposals, rejects, holds, upgrades and release tiers. The older 781261064 runs 0.5.2. This source builds format 5: format 4 (format 3 plus the [B070 changes](#interface-number)) with the [bootstrap boxes](#set-the-bootstrap-scripts) at 4 extra pages.
- An approval upgrades no node by itself. Each validator's own delegate (B) must book the release for that node, or opt in to automatic bookings by level.
- Gate formats 2 and 3 support [release tiers](#release-tiers): flags (critical, consensus upgrade, binary-only) and a platform mask per binary in each proposal, early bookings after an automated attester's vouch, binary-only releases, and automatic bookings by level.
- The guardian or any single admin can pause the gate. Only a majority can resume it.
- The gate cannot be deleted. It never rekeys and stores no download locations. Formats 2 and 3 never send ALGO; format 4 sends ALGO only as the [rent refund](#rent-refund) to the account that paid the deposit.
- An admin majority approves the exact programs for the gate and registry. Anyone can install them after the gate's `wait`. Mainnet starts with the short deployment wait. A majority can raise it permanently to three days under this program. There is no veto. The majority can also give up upgrades for good. See [Upgrade the contracts](#upgrade-the-contracts).
- The older testnet gate (781261064) and its registry (781261050) cannot be changed. The upgradable programs run on testnet as gate 781362887 and registry 781362885, with a 15-minute wait.
- Creator of the mainnet gate: `BYWHDDCKY5QTP3ZAKF4LIHICZXOP5LR6FBLDUJ4NQG6BQZZYITWVGSEKVA`. Its upgrade wait was 900 seconds when read on 2026-12-24; read `wait` before relying on it.

Validators who want to install NodeUp start with the [user guide](USER-GUIDE.md). The contract source is [contract/updater.algo.ts](../contract/updater.algo.ts) and [contract/calendar.algo.ts](../contract/calendar.algo.ts); the interface is [contract/Updater.arc56.json](../contract/Updater.arc56.json).

## New governor quick start

You hold an admin seat on the mainnet gate. Prove that you can sign for it with a check-in: it casts no vote and costs one transaction fee (0.001 ALGO for an Ed25519 key).

| Your key is in | Do this |
|---|---|
| Pera or Lute | Open [Governance on nup.run](https://nup.run/#/gov), choose **Start the governor guide** and then **Show that my seat is staffed**. Read [Sign with Pera or Lute](#sign-with-pera-or-lute) first |
| The `goal` wallet of your own node | Follow the steps below. This is the safer way: no web page is involved |
| A Falcon key file | Follow the steps below, with `algokey` in step 3 ([Sign with Falcon-1024](#sign-with-falcon-1024)) |

For the steps below you need `goal`, `jq` and `curl`, a mainnet node, and the seat's signing key in that node's `goal` wallet (`goal account list`).

1. Set the gate and your seat address. Linux or macOS:

   ```sh
   APP_ID=3814814814
   ALGOD_URL=https://mainnet-api.4160.nodely.dev   # or your own node
   ALGOD_TOKEN=                                    # empty on this public endpoint
   ADMIN=YOUR_SEAT_ADDRESS
   ```

2. Find the address whose key signs for the seat. It differs from `ADMIN` when the account is rekeyed. Linux or macOS:

   ```sh
   SIGNER=$(printf 'X-Algo-API-Token: %s\n' "$ALGOD_TOKEN" | curl -fsS --header @- \
     "$ALGOD_URL/v2/accounts/$ADMIN?exclude=all" | jq -er '."auth-addr" // .address')
   echo "$SIGNER"
   ```

3. Write the check-in to a file, read it, sign it and send it. Linux or macOS:

   ```sh
   goal app method --app-id "$APP_ID" --box str:install.sh --from "$ADMIN" --method 'checkIn()void' --out checkin.txn
   goal clerk inspect checkin.txn
   goal clerk sign -S "$SIGNER" -i checkin.txn -o checkin.signed
   goal clerk rawsend -f checkin.signed
   ```

4. Open [Governance on nup.run](https://nup.run/#/gov). **Last active** of your seat is no longer `never`.

What to do next:

| When | Read |
|---|---|
| A new Algorand release is proposed | [Check a release before you vote](#check-a-release-before-you-vote), then [approve](#approve-a-release) or [reject](#reject) it |
| You need more time to check a release | [Hold a release](#hold-a-release): once per release, about 24 hours |
| Something is wrong with a release or the gate | [Pause](#pause-and-resume): any one seat can pause, only a majority can resume |
| Your key is lost or exposed | Tell the other governors at once: a majority [replaces the seat](#change-the-admins-or-the-guardian) |

Read the current sequence again before every vote ([Voting](#voting), step 1). If your seat is rekeyed, sign every command in this guide as in [Sign for a rekeyed seat](#sign-for-a-rekeyed-seat).

## Sign with Pera or Lute

The governor guide on [nup.run](https://nup.run/#/gov) can check in, approve or reject a proposed release, hold it, and pause. It signs in your wallet, or writes `goal` and `algokey` commands for the same call. Every other decision needs `goal`. Never connect an automated attester's key to a web page.

**The risk:** a changed page could show one hash and ask your wallet to sign another. Pera and Lute do not show the contents of a call at first. Compare them yourself every time:

1. Before an approve or a reject, [check the release](#check-a-release-before-you-vote) on your own computer. `release-version.sh` prints the manifest hash and each `algod` hash, also in base64 after `b64:`.
2. Answer the questions of the guide and choose **In Pera or Lute**.
3. In the wallet, open the full transaction before you approve. In Pera, tap the request, then **Raw Transaction**. In Lute, press **View raw**.
4. Check that `apid` is `3814814814`, and that the list `apaa` is one of these, in this order:

   | Task | `apaa`, first value | Next values |
   |---|---|---|
   | Check in | `71K8Ew==` | none |
   | Approve | `NXAnIA==` | sequence, `algod` hash, manifest hash, flags |
   | Reject | `vSZxXg==` | sequence, `algod` hash, manifest hash, flags |
   | Hold | `00wdig==` | `algod` hash |
   | Pause | `AXj5Sw==` | none |

5. Compare the two hashes with the `b64:` values that your own computer printed, not only with the page.
6. Check the flags value: `AA==` none, `AQ==` critical, `Ag==` consensus upgrade, `Aw==` both, `BQ==` critical and binary-only, `Bw==` all three.
7. Reject the request if it closes or rekeys your account, or pays anyone. Only a hold has a payment: at most 0.0646 ALGO to the gate account `YP5ZTXQQ53UW3UO6HYJUFZQII7GERYMAXZBBWZ2SBCY2J4K45JIKHOXWY4`.

If a value differs, reject the request and tell the other governors.

- A rekeyed seat signs with its current key, so the wallet must hold that key too. The guide names it.
- Pera and Lute cannot sign with a Falcon key file. Choose **In a Falcon key file** in the guide and run the commands it shows.
- Import your 25 words only in the wallet app. Never type them on a web page.

## Roles

| Role | How many | What it holds | What it can do | What it cannot do |
|---|---|---|---|---|
| Admin seat (governor) | 3, 5, 7, 9 or 11 | One account key per seat | Vote to approve or remove a release, replace the admins, rotate the guardian, set the calendar policy, the hold length and the automated attesters, resume. Upgradable gate: vote to approve or cancel a program upgrade of the gate or its registry, or to give up upgrades. Alone: pause, propose a release, reject a release, hold a release, abstain, check in, attest. Withdraw its own vote. | Book or cancel for a validator, except the automatic booking anyone can make (`bookAuto`). Install anything, change the registry IDs, end another seat's hold, change or delete a proposal. Change the code alone, or before the waiting time ends ([Upgrade the contracts](#upgrade-the-contracts)) |
| Guardian | 1 | One account key | Pause alone | Resume, vote, propose or approve releases (unless it also holds a seat). Cancel or delay an upgrade: a pause does not stop one |
| Anyone | Any account | Its own fees | Upgradable gate: carry out an approved upgrade or the approved end of upgrades once the wait is over. On formats 2 and 3, book a validator's automatic upgrade (`bookAuto`) when its level covers an approved release | Choose the programs or the time: only the exact approved programs pass, and only in their window. Choose the hour, the expiry or the delegate of an automatic booking |
| Automated attester | 0 to 5 | One funded account key per slot, named by a majority | Exactly two methods, each marked as automated: publish a verdict (`attestRelease`) and propose a release (`proposeRelease`). On formats 2 and 3, its verdict 0, 1 or 3 is a vouch that can open a release early ([Early releases](#early-releases)). Pays the proposal and early record deposits and its own fees. | Vote, approve, reject, hold, abstain, check in, pause, or anything else that needs a seat. Propose a binary-only release. Like any account it can carry out an approved upgrade after the wait |
| Creator | 1 | The account that created the gate | Choose the first admins, the guardian, the Réti registry, the delegation registry and (upgradable gate) the upgrade waiting time at creation | Anything after creation. Nodes still check the creator address as part of the gate's identity. |
| Release publisher | Any number | Nothing on-chain, unless it also holds a seat or an automated attester key | Build a manifest with `release.sh` and publish it on HTTPS mirrors. With a seat or attester key: propose it. | Approve anything, or change a published manifest: nodes accept a manifest only if its SHA-256 matches the approved digest |
| Validator owner wallet (A) | One per participating account | The validator's funds | Grant or revoke B with one ordinary PAY transaction each. Optionally cancel its node's booking: a native node with `cancel` and empty grants, a Réti owner with `cancelReti`. | Book. Its key never has to be on the node. |
| Delegate (B) | One per grant | A separate low-value account | Book or cancel an approved, newer release for the granted node. On formats 2 and 3, book early, book a binary-only release with an acknowledgement, set the node's automatic level or decline one binary (`setLevel`) | Book an unapproved release outside the early path, book without a live grant, move A's funds |
| NodeUp maintainer | 1 | The NodeUp release key | Publish signed NodeUp releases, including the release whitelist `release-sources.json` | Approve releases or pause, unless it also holds a seat or the guardian key |

- Who holds the seats and the guardian key is defined by each deployment. The repository does not name them.
- The code does not forbid the guardian from also holding a seat.
- Format 3 requires separate admin and automated attester keys. On format 2, if an automated attester also holds a seat, its attestations and proposals count as the seat's ([Attest a release](#attest-a-release)).

```mermaid
flowchart LR
    proposer["One seat or automated attester"] -->|"propose: version, digests"| proposals["Release proposals"]
    proposals -->|"only listed digests"| admins
    proposals -->|"version check"| node
    admins["Admins (majority)"] -->|"approve, remove"| releases["Approved releases"]
    admins -->|"policy, admins, guardian, resume"| gate["Gate settings"]
    admins -->|"approve upgrade"| wait["Wait: the gate's wait"]
    wait -->|"anyone executes"| code["Gate and registry programs"]
    guardian["Guardian or one admin"] -->|pause| gate
    publisher["Release publisher"] -->|manifest| mirror["HTTPS mirror"]
    owner["Owner wallet (A)"] -->|"PAY: grant or revoke"| registry["Delegation registry"]
    delegate["Delegate (B)"] -->|booking| bookings["Booking for one node"]
    releases --> node["Node poll"]
    mirror --> node
    registry --> node
    bookings --> node
```

### Delegation registry

- A grant is one PAY from A to a one-time escrow D, a LogicSig built from [contract/delegation/escrow.teal](../contract/delegation/escrow.teal).
- Settlement is a group of three transactions signed by D: a storage deposit, the registry call and a closing payment to B. The registry checks the PAY with a SHA-512/256 inclusion proof against the block's transaction commitment, so the PAY must have no note, lease, rekey or group.

**Use an owner account that controls every payment.** The proof authenticates a plain payment with the exact sender, recipient and amount. A withdrawal service, exchange, faucet or payout account that lets customers direct such payments can unintentionally grant or revoke access. A scheduled poll accepts any delegate with live grants for the node, even if the profile names a different one. Use dedicated accounts for participation and Réti ownership.
- Each D works once: settlement creates its box, and a second use fails (`escrow already consumed`).
- A revocation is a second PAY to a separate escrow. The grant record stays, with its status flag cleared.
- An unsettled escrow can only be closed back to A, and only after its last settlement round.
- Upgradable registry (781362885 on testnet): the gate's creation binds the registry to that one gate, once (`gate` in the registry's state). Only a gate of the registry's own creator can bind it. That gate's admin majority approves a registry upgrade with the same wait, and the registry reads the approval from the gate's state. Grants stay through an upgrade.
- The older testnet registry (781261050) has no binding and cannot be upgraded. Registry 781362885 is bound to gate 781362887.

## What governors can and cannot do

The complete list of settings a majority controls:

- Approved releases: add, replace or remove a daemon digest and its manifest digest (`approveRelease`, `removeRelease`). In the current program, only a daemon digest listed in that manifest's proposal can be approved.
- The admin list and the number of seats (`replaceAdmins`).
- The guardian address (`rotateGuardian`).
- The calendar and hold policy, in one vote (`setPolicy`; format 3 has `setSmallPolicy`, `setGrowthReserve` and `setHoldRounds`): small-validator starts per hour, maximum starts per hour and threshold, the growth reserve of the stake-weighted calendar, and the hold length for later holds, 1,300 to 216,000 rounds.
- Up to five automated attester addresses and the early threshold: how many of their vouches open a release early, 0 to switch the early path off (`setAutoAttesters`). Each decision voids every earlier vouch.
- Ending a pause (`resume`). Any single admin can start one (`pause`).
- Upgradable gate only: the programs of the gate and of its delegation registry (`approveUpgrade`, `cancelUpgrade`), and giving up upgrades for good. An approved upgrade runs only after the waiting time. See [Upgrade the contracts](#upgrade-the-contracts). Format 3 also provides `enableUpgradeDelay`.

Any single admin, alone: pause, propose a release ([Propose a release](#propose-a-release)), reject a release, hold a release, abstain, check in and attest ([Voting](#voting)).

Fixed in the program. On the older 0.5.2 testnet gate, and on a gate that gave up upgrades, these are fixed forever. On an upgradable gate an executed upgrade can change any of them, but only after the waiting time:

- Deletion. Nobody can delete the gate or its registry. Opt-in, close-out and delete calls are refused. The only accepted update is `upgrade()` with the approved programs.
- The 15-minute minimum wait, the ban on shortening the wait and the 30-day execution window.
- The delegation registry ID and the Réti registry ID (on mainnet the gate requires Réti registry 2714516089).
- Seat counts (odd, 3 to 11), the majority rule, the reject rule and the 64-release limit.
- The hold rules: the length bounds, one hold per address per release, at most 32 holds per release, and that only the holder can end a running hold early. No majority, guardian or setting can end or shorten it.
- Five automated attester slots, which can only attest (and so vouch) and propose. They cannot propose a binary-only release.
- Release proposals: 1 to 8 distinct daemon digests each, one proposal per manifest digest and flags, written once and never changed or deleted.
- The early block: a concern, a hold, a removal or a binary-only proposal closes a binary's early path for good. Only the majority's approval of that binary makes it bookable again.
- The automatic coverage of each level and the limit of 3 automatic rebooks per approval and pause cycle.
- The 10% hourly cap of the stake-weighted calendar, the 24-hour calendar horizon, five-minute start windows and the 60,000-round booking expiry bound.
- No payments, asset transfers or rekeys from the gate. ALGO sent to the gate account stays there.
- Hashes only: the gate cannot name a download location.

Controlled only by each validator:

- Whether to grant at all, which delegate (B), the grant expiry, and revocation.
- Whether, which approved release and when to book.
- On formats 2 and 3, whether to book a release early or a binary-only release, the automatic level (manual, critical, no-consensus or all) and which binary to decline. Only the delegate can change them.
- The release whitelist on the node, the manifest mirrors in the [profile](REFERENCE.md#profile-nodejson) and the scheduled job.
- Rollback on the node ([Roll back](USER-GUIDE.md#roll-back)) and telemetry ([Telemetry](USER-GUIDE.md#telemetry)).
- What to do about a pending upgrade during the wait: keep going, revoke the grant, or remove the five-minute job ([The validator's brake](#the-validators-brake)).
- The node refuses any approved build that is not an official upstream file in its local whitelist or is not newer than the running version ([Verification steps](REFERENCE.md#verification-steps)). On a gate running the current program it also refuses a manifest whose version differs from the proposal (`release proposal mismatch`).

## Voting

| Seats | Matching votes needed |
|---|---|
| 3 | 2 |
| 5 | 3 |
| 7 | 4 |
| 9 | 5 |
| 11 | 6 |

- Release approval also counts rejects, and a hold blocks it: see [Reject](#reject) and [Hold a release](#hold-a-release). Every other decision uses this table as it is.
- Every vote carries the current governance `sequence`. A vote with another number fails with `stale governance sequence`.
- A ballot is the SHA-256 of the method selector, the sequence and the exact arguments after the sequence (for `resume`, the pause `cycle` instead). Votes count together only when they are byte-identical. For `replaceAdmins`, all voters must list the addresses in the same order.
- Each seat holds one vote. A new vote from the same seat replaces its earlier vote, even for another proposal. A reject is a vote too. Placing a hold deletes the seat's vote.
- `withdrawVote(sequence)` deletes your own vote. It does not change the sequence. If your hold is still running, it also ends the hold.
- A vote below the majority is stored and emits a `Vote` event. The vote that reaches the majority executes the decision in the same transaction.
- The sequence goes up by one when a decision executes and on every pause. Both retire all pending ballots: read the sequence again and vote again.
- Format 5 gates are 8,551 bytes, above 8,192. Every group that calls the gate, or names it as a foreign application, then needs at least one box reference of the gate, or the node refuses it with `read budget exceeded (363 > 0)` before the program runs. Any name works, the box need not exist. The budget (1,024 bytes per reference in go-algorand's parameters) is shared with the boxes the call reads, so every command here adds `--box str:install.sh`, also when it lists other boxes. NodeUp's booking and level requests list enough gate boxes already (tests/tiers.sh, tests/stale-bookings.sh). A registry call that names the gate adds `--box "$APP_ID,str:install.sh"`.
- The gate checks policy ranges, the guardian address, the release to remove and the pause required for `resume` before storing a vote. Every vote for a digest that is not yet in the release table checks the 64-release limit (`release table full`), so a full table refuses the first vote, not only the deciding one. Votes reserve no space. At capacity, reapproval still works. For a new digest, remove a superseded release first and vote again at the new sequence.

```mermaid
sequenceDiagram
    participant S0 as Admin seat 0
    participant S1 as Admin seat 1
    participant G as Gate (3 seats)
    S0->>G: approveRelease(seq 7, target, manifest)
    G-->>S0: Vote stored, 1 of 2
    S1->>G: approveRelease(seq 7, target, manifest)
    G-->>S1: 2 of 2, ReleaseApproved, sequence becomes 8
```

Read the gate from an algod you trust before every vote. Set `ALGOD_URL` to its origin, `ALGOD_TOKEN` to its token (empty on a public endpoint) and `APP_ID` to the gate (3814814814 on mainnet, 781362887 on testnet).

1. Download the gate state and read the current sequence. Linux or macOS:

   ```sh
   printf 'X-Algo-API-Token: %s\n' "$ALGOD_TOKEN" | curl -fsS --header @- \
     "$ALGOD_URL/v2/applications/$APP_ID" > app.json
   SEQ=$(jq -er '.params."global-state"[] | select(.key=="c2VxdWVuY2U=") | .value.uint' app.json)
   echo "$SEQ"
   ```

2. Optional: print every number setting (sequence, cycle, seats, releases, policy, hold length). Linux or macOS:

   ```sh
   jq -r '.params."global-state"[] | select(.value.type==2) | "\(.key|@base64d) \(.value.uint)"' app.json
   ```

3. Withdraw your vote if needed. Linux or macOS, on the admin's signing machine:

   ```sh
   goal app method --app-id "$APP_ID" --box str:install.sh --from "$ADMIN" --fee 20000 \
     --method 'withdrawVote(uint64)void' --arg "$SEQ"
   ```

| State key | Meaning |
|---|---|
| `sequence` | Governance sequence every vote must quote |
| `cycle` | Pause generation: even = active, odd = paused |
| `consent` | Transaction ID of the creation or the last resume. Bookings must quote it. |
| `seats` | Number of admin seats |
| `releases` | Number of approved releases (at most 64) |
| `ordinary`, `hourLimit`, `threshold`, `growthBps` | Calendar policy |
| `guardian` | Guardian address |
| `delegation` | Delegation registry application ID, fixed at creation |
| `registry` | Réti registry application ID, fixed at creation (0 = Réti disabled) |
| `holdRounds` | Hold length in rounds for new holds (30,900 at creation) |
| `seen` | Last active round of each seat, 8 bytes per seat number. 0 = never |
| `a` + 8-byte seat number, `v` + 8-byte seat number | Seat address and that seat's current ballot. A 33-byte ballot is a reject |
| `h` + 32-byte public key | That seat's current hold: the held daemon digest, then the end round |
| `u` + 8-byte slot number (0 to 4) | Automated attester address. A missing key is an empty slot |
| `early` | Vouches needed to open a release early. 0 at creation (early path off) ([Early releases](#early-releases)) |
| `attesters` | The attester generation. 0 at creation, +1 at every executed `setAutoAttesters`. Vouches of an older generation do not count |
| `format` | Interface number checked by nodes. 4 at creation in this source (3 on a format 3 gate). An executed gate upgrade sets the approved number |
| `wait` | Seconds between the deciding vote and earliest execution. Initially 900 to 31,536,000. A majority can raise a shorter wait to 259,200 once |
| `epoch` | Upgradable gate: 0 at creation, +1 at every executed `replaceAdmins`, `rotateGuardian` or `enableUpgradeDelay`. A pending upgrade approved under an older epoch can no longer run |
| `renounced` | Upgradable gate: 1 once upgrades are given up for good, else 0 |
| `upg0`, `upg1`, `upg2` | Upgradable gate: the pending upgrade of the gate, of its registry, and the pending end of upgrades. 116 bytes each, present only while pending ([Upgrade the contracts](#upgrade-the-contracts)) |

The full method list is in [Method reference](#method-reference). To sign away from a networked machine, see [Sign with Falcon-1024](#sign-with-falcon-1024).

### Reject

`reject(sequence, target, manifest, flags)` is a vote against `approveRelease` with the same sequence, daemon digest, manifest digest and flags ([Flags and platform masks](#flags-and-platform-masks)).

- It replaces the seat's earlier vote and never decides anything.
- With 5 or more seats, each reject raises the approvals needed by one: the release passes when its approvals are more than half the seats plus the rejects.
- With 3 seats, rejects count 0. A reject only takes back that seat's approval.
- A reject names one manifest and one set of flags. It does not count against an approval of the same digest with another manifest or other flags.
- Rejects count against release approval only. `removeRelease`, `resume`, `replaceAdmins` and every other decision keep the plain majority.
- A reject is accepted while the release is held.

| Seats | Approvals needed with R current rejects | Rejects sufficient to block this bundle at this sequence |
|---|---|---|
| 3 | 2 | none |
| 5 | 3 + R | 2 |
| 7 | 4 + R | 2 |
| 9 | 5 + R | 3 |
| 11 | 6 + R | 3 |

Rejects expire at the next sequence. A majority can decide another motion and approve the release at the new sequence in one atomic group, before anyone can reject again. A reject therefore offers no guaranteed review time. For a temporary block on the digest across sequences, place a [hold](#hold-a-release) before the deciding vote.

Reject. Set `TARGET`, `MANIFEST` and `FLAGS` as in [Approve a release](#approve-a-release), step 2. Linux or macOS:

```sh
goal app method --app-id "$APP_ID" --box str:install.sh --from "$ADMIN" --fee 20000 \
  --method 'reject(uint64,byte[32],byte[32],uint8)void' --arg "$SEQ" --arg "$TARGET" --arg "$MANIFEST" --arg "$FLAGS"
```

If your own hold is still running, add `--box "b64:$PREVIOUS_HOLD_BOX"` ([Hold a release](#hold-a-release)). The reject ends that hold.

### Abstain and check-in

- `abstain(sequence)` marks the seat active during the vote at the current sequence and emits `Abstained`. It changes no rule and writes no vote. An earlier approve or reject by the same seat keeps counting. An abstaining seat otherwise counts like a silent one. It does not end a hold.
- `checkIn()` only records that the seat's key is live and emits `CheckedIn`.
- Every call a seat signs as a seat stamps its last active round in `seen`: votes, `reject`, `abstain`, `hold`, `withdrawVote`, `checkIn`, `attestRelease`, `proposeRelease` and a seat's `pause`. A pause by a guardian that holds no seat stamps nothing; a guardian that also holds a seat is stamped as that seat. Bookings and cancels stamp nothing.
- The stamp shows that the key signed an accepted call. It says nothing about how the seat voted.

Commands. Linux or macOS:

```sh
goal app method --app-id "$APP_ID" --box str:install.sh --from "$ADMIN" --method 'abstain(uint64)void' --arg "$SEQ"
goal app method --app-id "$APP_ID" --box str:install.sh --from "$ADMIN" --method 'checkIn()void'
```

### Hold a release

`hold(target)` stops new approvals of one daemon digest by every other address.

- While it runs, their `approveRelease` calls for that digest are refused with `release on hold` and are not recorded. The refusal comes before the sender and sequence checks, so it does not show whether the call was otherwise valid.
- Approvals recorded before the hold stay. After the hold ends, the next approval at the same sequence counts them.
- A hold blocks release approval only. Rejects, `removeRelease`, an approval already in place, bookings against it and every other decision are not affected.
- On formats 2 and 3, a hold also closes the release's early path for good ([Early releases](#early-releases)). This outlasts the hold: after it ends, only the majority's approval makes the binary bookable.
- A hold placed at round r runs while the round is below r + L, where L is the hold length when it was placed. Approval works again from round r + L.
- L starts at 30,900 rounds, about 24 hours at 2.8 seconds per round. A majority sets it with the last value of `setPolicy` (format 3: `setHoldRounds(sequence, rounds)`), from 1,300 to 216,000 rounds (about 1 hour to 7 days). Other values fail with `invalid hold length`. A new length applies to later holds only.
- A hold is not tied to the sequence. Decisions, pauses and resumes leave it running.

Ending a hold early:

- Only the holding seat can, and only with a vote about releases: `approveRelease` of any release, `reject`, `withdrawVote`, or `hold` on another release. Each emits `HoldEnded`. An expired hold emits nothing.
- The holder's own approval of the held release ends the hold and counts at once.
- `abstain`, `checkIn`, `attestRelease`, `proposeRelease`, `pause` and votes on other decisions leave it running.
- No majority, guardian or setting can end or shorten a running hold.

Other rules:

- Placing a hold deletes the seat's current vote, whatever decision it was for. The seat can vote on other decisions afterwards and keep the hold.
- A seat holds one release at a time. A new hold ends its previous one.
- Each address can hold a given digest once, ever. A second attempt fails with `hold already used`: after expiry, after the holder ended it, after holding another release in between, and after eviction and readmission. This also covers a later reapproval of the same digest with another manifest.
- The rule is per address, not per seat. A seat whose address is replaced by a new key can hold the same release again.
- A seat removed by `replaceAdmins` keeps its running hold until expiry ([Change the admins or the guardian](#change-the-admins-or-the-guardian)).

Deposit and boxes:

- The hold call must follow, in the same group, a payment from the holder to the gate account with no rekey or close. The first hold on a digest pays 31,700 microAlgo to create that digest's hold table. Each later hold pays 16,000 microAlgo. Add 32,900 microAlgo when the hold also creates the digest's early record. Any other amount fails with `missing permit storage deposit`. Deposits are not refunded.
- A digest's hold table holds at most 32 entries (`hold table full`). It is never deleted.
- The hold table is a box named with the ASCII letter `H` followed by the raw 32-byte daemon digest.
- While your own hold runs, your next `approveRelease`, `reject`, `withdrawVote` or `hold` must also reference the hold table of the release you hold, or the transaction fails. Other calls need no box.

1. Build the box references and check whether the hold table and the early record exist. Linux or macOS:

   ```sh
   HOLD_BOX=$({ printf H; printf '%s' "${TARGET_ARG#b64:}" | openssl base64 -A -d; } | openssl base64 -A)
   EARLY_BOX=$({ printf e; printf '%s' "${TARGET_ARG#b64:}" | openssl base64 -A -d; } | openssl base64 -A)
   for BOX in "$HOLD_BOX" "$EARLY_BOX"; do
     printf 'X-Algo-API-Token: %s\n' "$ALGOD_TOKEN" | curl -sS -o /dev/null -w '%{http_code}\n' --header @- \
       "$ALGOD_URL/v2/applications/$APP_ID/box?name=b64:$(jq -rn --arg b "$BOX" '$b|@uri')"
   done
   ```

   | Hold table (line 1) | Early record (line 2) | Set `DEPOSIT` to |
   |---|---|---|
   | `404` | `404` | 64,600 |
   | `404` | `200` | 31,700 |
   | `200` | `404` | 48,900 |
   | `200` | `200` | 16,000 |

   The older immutable gate 781261064 has no `hold` method. Do not send a hold deposit to that gate.

2. If you already hold another release, read your current hold from the gate state ([Voting](#voting), step 1) and build its box reference. Linux or macOS:

   ```sh
   HOLDER_KEY=$({ printf h; printf '%s======' "$ADMIN" | base32 -d | head -c 32; } | openssl base64 -A)
   PREVIOUS_HOLD_BOX=$({ printf H; jq -er --arg k "$HOLDER_KEY" '.params."global-state"[] | select(.key==$k) | .value.bytes' app.json |
     openssl base64 -A -d | head -c 32; } | openssl base64 -A)
   ```

3. Group the deposit payment directly before the call, sign and send. Add `--box "b64:$PREVIOUS_HOLD_BOX"` to the `hold` line if you set it in step 2. Linux or macOS:

   ```sh
   GATE_ACCOUNT=$(goal app info --app-id "$APP_ID" | awk '/Application account:/{print $NF}')
   goal clerk send -f "$ADMIN" -t "$GATE_ACCOUNT" -a "$DEPOSIT" --out hold-pay.txn
   goal app method --app-id "$APP_ID" --box str:install.sh --from "$ADMIN" --box "b64:$HOLD_BOX" --box "b64:$EARLY_BOX" --fee 20000 \
     --method 'hold(byte[32])void' --arg "$TARGET" --out hold-call.txn
   cat hold-pay.txn hold-call.txn > hold.txn
   goal clerk group -i hold.txn -o hold.grouped
   goal clerk sign -i hold.grouped -o hold.signed
   goal clerk rawsend --filename hold.signed
   ```

   With a Falcon-1024 key, split and sign each part as in [Sign with Falcon-1024](#sign-with-falcon-1024).

### Attest a release

`attestRelease(target, manifest, flags, verdict, report)` publishes a verdict on a release as an `Attested` event. `flags` names the proposal ([Flags and platform masks](#flags-and-platform-masks)).

| Verdict | Meaning | From a seat | From an automated attester |
|---|---|---|---|
| 0 | Reproduced | Event only | Vouch ([Early releases](#early-releases)) |
| 1 | Tested | Event only | Vouch |
| 2 | Concern | Closes the release's early path for good | Same |
| 3 | Official: the file matches what upstream published | Event only | Vouch |

- Other verdicts fail with `invalid verdict`.
- `report` is the SHA-256 of the attester's report. The contract stores it nowhere.
- The call is not tied to the sequence and does not touch votes, holds or the sequence.
- A seat attests as itself. Its event carries automated = 0 and the gate stamps the seat's last active round.
- Any other address in an automated attester slot attests with automated = 1 and stamps nothing. Everyone else fails with `not a current admin`.
- A vouch needs the target listed in the proposal of that manifest and those flags (`release not proposed`) and flags without the binary-only bit (`binary-only release has no early path`).
- A call that creates the release's early record must follow a payment of exactly 32,900 microAlgo from the sender in the same group (`missing permit storage deposit`; with nothing before it, an assert without a message). That is the first vouch, or a concern on a digest with no record yet.

Automated attesters, for example a pipeline that reproduces and tests builds:

- A majority names up to five with `setAutoAttesters(sequence, addresses, early)`. The list replaces all five slots. An empty list clears them. Six or more fail with `expected at most 5 automated attesters`.
- `early` is the number of vouches that open a release early, from 0 (early path off) to the number of addresses (`invalid early threshold`). The gate starts with 0.
- Every executed `setAutoAttesters` adds 1 to `attesters`, the attester generation. Vouches of an earlier generation no longer count.
- The ballot covers the addresses and `early`. Voters must submit both the same.
- In format 3, the deciding vote checks that every automated attester is nonzero and distinct, even with early access off. Both `setAutoAttesters` and `replaceAdmins` require disjoint admin and attester lists. Remove a key from its old role before assigning the other role.
- An automated attester can call `attestRelease` and `proposeRelease` only ([Propose a release](#propose-a-release)). Every vote, `withdrawVote`, `reject`, `abstain`, `hold`, `checkIn` and `pause` refuses it with `not a current admin`.
- Fund each automated attester account: its minimum balance, its fees, the deposit for every proposal it sends and 32,900 microAlgo for every early record its vouch creates.

1. Each voting admin submits the same list, as a JSON array in the same order, and the same threshold. Linux or macOS:

   ```sh
   ATTESTERS='["ADDRESS1","ADDRESS2"]'
   EARLY=1   # vouches that open a release early; 0 switches the early path off
   goal app method --app-id "$APP_ID" --box str:install.sh --from "$ADMIN" --fee 20000 \
     --method 'setAutoAttesters(uint64,address[],uint64)void' --arg "$SEQ" --arg "$ATTESTERS" --arg "$EARLY"
   ```

2. Attest. Set `ATTESTER` to a seat or automated attester address, `TARGET`, `MANIFEST`, `FLAGS`, `PROPOSAL_BOX` and `EARLY_BOX` as in [Approve a release](#approve-a-release), step 2, and `VERDICT` as a number. Check the early record as in [Hold a release](#hold-a-release), step 1 (line 2). Linux or macOS:

   ```sh
   REPORT=$(jq -Rn --arg x "$(openssl dgst -sha256 -binary report.txt | openssl base64 -A)" '$x')
   goal app method --app-id "$APP_ID" --box str:install.sh --from "$ATTESTER" --fee 2000 --box "b64:$PROPOSAL_BOX" --box "b64:$EARLY_BOX" \
     --method 'attestRelease(byte[32],byte[32],uint8,uint8,byte[32])void' \
     --arg "$TARGET" --arg "$MANIFEST" --arg "$FLAGS" --arg "$VERDICT" --arg "$REPORT" --out attest-call.txn
   ```

   - Early record exists (`200`), or a seat's verdict 0, 1 or 3: send it alone with `goal clerk sign -i attest-call.txn -o attest.signed` and `goal clerk rawsend --filename attest.signed`.
   - No early record (`404`) and a vouch or a concern: group a 32,900 payment before it.

     ```sh
     GATE_ACCOUNT=$(goal app info --app-id "$APP_ID" | awk '/Application account:/{print $NF}')
     goal clerk send -f "$ATTESTER" -t "$GATE_ACCOUNT" -a 32900 --out attest-pay.txn
     cat attest-pay.txn attest-call.txn > attest.txn
     goal clerk group -i attest.txn -o attest.grouped
     goal clerk sign -i attest.grouped -o attest.signed
     goal clerk rawsend --filename attest.signed
     ```

### Read the governor state

Save the gate state first ([Voting](#voting), step 1). Integers are 8-byte big-endian. Seat i is the address in global key `a` + itob(i); its base64 key is `YQAAAAAAAAA` followed by the letter A + i.

1. Hold length and each seat's last active round. Linux or macOS:

   ```sh
   state() { jq -er --arg k "$1" '.params."global-state"[] | select(.key==$k) | .value.'"$2" app.json; }
   state aG9sZFJvdW5kcw== uint
   # seat number, last active round (0 = never)
   state c2Vlbg== bytes | openssl base64 -A -d | od -An -v -tu1 |
     awk '{for(i=1;i<=NF;i++){v=v*256+$i; if(++n%8==0){print n/8-1, v; v=0}}}'
   ```

2. Who approves or rejects one release at the current sequence. Set `TARGET_ARG`, `MANIFEST_ARG` and `FLAG_BYTE` as in [Approve a release](#approve-a-release), steps 1 and 2. Linux or macOS:

   ```sh
   hex() { printf '%s' "$1" | sed 's/../\\x&/g'; }
   BALLOT=$({ printf "$(hex 35702720)$(hex "$(printf '%016x' "$SEQ")")"
     for a in "$TARGET_ARG" "$MANIFEST_ARG"; do printf '%s' "${a#b64:}" | openssl base64 -A -d; done
     printf "$FLAG_BYTE"
   } | openssl dgst -sha256 -binary | openssl base64 -A)
   AGAINST=$({ printf '%s' -; printf '%s' "$BALLOT" | openssl base64 -A -d; } | openssl base64 -A)
   jq -r --arg for "$BALLOT" --arg against "$AGAINST" '.params."global-state"[] | select(.key | startswith("dgAAAAAAAAA")) |
     "seat \(.key[11:] | explode[0] - 65): \(if .value.bytes == $for then "approve" elif .value.bytes == $against then "reject" else "other" end)"' app.json
   ```

   A seat's vote is at key `v` + itob(seat). A 32-byte value is a ballot hash. The selector `35702720` identifies `approveRelease(uint64,byte[32],byte[32],uint8)void`, the signature for formats 2 and 3. The last byte of the input to the ballot hash is the flags byte. A 33-byte value is a reject: `-` followed by the release ballot it opposes. A missing key means no vote. Votes from an earlier sequence stay until replaced but no longer count.

3. The hold table of one release: every hold ever placed on that digest, in placement order, as the holder's 32-byte public key and the round its hold ends. A hold is running while that round is above the current round. An ended hold keeps its entry with the round it ended. Linux or macOS:

   ```sh
   printf 'X-Algo-API-Token: %s\n' "$ALGOD_TOKEN" | curl -fsS --header @- \
     "$ALGOD_URL/v2/applications/$APP_ID/box?name=b64:$(jq -rn --arg b "$HOLD_BOX" '$b|@uri')" |
     jq -er .value | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n' | fold -w 80 |
     while read -r e || [[ -n $e ]]; do printf '%s %d\n' "${e:0:64}" "$((16#${e:64:16}))"; done
   ```

4. One seat's current hold: the held digest followed by the end round, empty if none. Linux or macOS:

   ```sh
   HOLDER_KEY=$({ printf h; printf '%s======' "$ADMIN" | base32 -d | head -c 32; } | openssl base64 -A)
   jq -r --arg k "$HOLDER_KEY" '.params."global-state"[] | select(.key==$k) | .value.bytes' app.json
   ```

   The key is deleted when the seat ends the hold with a vote or leaves the admin list, and replaced when the seat places another hold. After the hold expires, the key stays until the seat's next vote about releases.

5. The automated attester slots are at `u` + itob(k) for k = 0 to 4, base64 `dQAAAAAAAAA` followed by the letter A + k. Each holds a 32-byte public key. This prints the slot number and the key in base64. Linux or macOS:

   ```sh
   jq -r '.params."global-state"[] | select(.key | startswith("dQAAAAAAAAA")) | "\(.key[11:] | explode[0] - 65) \(.value.bytes)"' app.json
   ```

6. Read the early threshold and the attester generation with `state` from step 1. Linux or macOS:

   ```sh
   echo "early $(state ZWFybHk= uint) generation $(state YXR0ZXN0ZXJz uint)"
   ```

## Approve a release

- One admin vote approves one `algod` binary. A manifest with three daemon digests needs three approvals, each by a majority.
- Each executed approval raises the sequence by one. Read the sequence again before the next vote.
- In the current program, the target must be listed in the proposal for the same manifest ([Propose a release](#propose-a-release)). Otherwise the call fails with `release not proposed` and nothing is recorded. This check comes first, before the hold, sender and sequence checks.
- On formats 2 and 3, the vote also names the proposal's flags, and the target must be listed in the proposal of that manifest and those flags. Votes for other flags do not count together ([Flags and platform masks](#flags-and-platform-masks)).

An approval stores one box per daemon digest:

| Part | Content |
|---|---|
| Box name | ASCII `t` followed by the raw 32-byte daemon (`algod`) digest |
| Box value, 0.5.2 program (testnet) | 32-byte ID of the vote transaction that executed the approval (the approval ID), then the 32-byte manifest digest: 64 bytes |
| Box value, formats 2 and 3 | Approval ID (32), manifest digest (32), flags (1), version major, minor, patch (8 each), the target's platform mask from the proposal (8): 97 bytes |
| Limit | 64 boxes at once, shared by all platforms |

1. Get the two `b64:` values from the publisher's summary: the `manifest` line and one `algod` line after the `version` line of `release-version.sh` output (or `manifest` and `digests` in `<manifest-sha256>.proposal.json`, converted to base64). With the manual `release.sh` chain, use the lines of the last run only. Check them and the proposal first: [Check a release before you vote](#check-a-release-before-you-vote).

   ```sh
   TARGET_ARG=b64:...      # from the "algod" line
   MANIFEST_ARG=b64:...    # from the "manifest" line
   ```

2. Build the arguments and the box references: the release box, the release's hold table, the early record and the proposal. `FLAGS` is the number of the proposal you vote for, 0 to 7 (the `flags` line of [Check a release before you vote](#check-a-release-before-you-vote), step 11). Linux or macOS:

   ```sh
   FLAGS=0
   FLAG_BYTE=$(printf '\\%03o' "$FLAGS")
   TARGET=$(jq -Rn --arg x "${TARGET_ARG#b64:}" '$x')
   MANIFEST=$(jq -Rn --arg x "${MANIFEST_ARG#b64:}" '$x')
   RELEASE_BOX=$({ printf t; printf '%s' "${TARGET_ARG#b64:}" | openssl base64 -A -d; } | openssl base64 -A)
   HOLD_BOX=$({ printf H; printf '%s' "${TARGET_ARG#b64:}" | openssl base64 -A -d; } | openssl base64 -A)
   EARLY_BOX=$({ printf e; printf '%s' "${TARGET_ARG#b64:}" | openssl base64 -A -d; } | openssl base64 -A)
   PROPOSAL_BOX=$({ printf p; printf '%s' "${MANIFEST_ARG#b64:}" | openssl base64 -A -d; printf "$FLAG_BYTE"; } | openssl base64 -A)
   ```

3. Check for [superseded approvals](#retire-superseded-releases) on every platform in the bundle. Read the sequence ([Voting](#voting), step 1), then vote. Linux or macOS:

   ```sh
   goal app method --app-id "$APP_ID" --box str:install.sh --from "$ADMIN" --box "b64:$RELEASE_BOX" --box "b64:$HOLD_BOX" \
     --box "b64:$PROPOSAL_BOX" --fee 20000 \
     --method 'approveRelease(uint64,byte[32],byte[32],uint8)void' --arg "$SEQ" --arg "$TARGET" --arg "$MANIFEST" --arg "$FLAGS"
   ```

   - Every approval references the release's hold table, even when nobody ever held the release.
   - Every approval references the proposal box `p` + manifest digest + flags byte. A call without it fails with `release not proposed`.
   - These commands apply to formats 2 and 3. The older testnet gate 781261064 takes `approveRelease(uint64,byte[32],byte[32])void` without flags, has no proposals and does not read the `p` box.
   - While another address holds the release, the call fails with `release on hold` and nothing is recorded. Send it again after the hold ends ([Hold a release](#hold-a-release)).
   - If your own hold on another release is still running, add `--box "b64:$PREVIOUS_HOLD_BOX"` ([Hold a release](#hold-a-release), step 2). The approval ends that hold.

4. To withdraw an approval, a majority votes for removal. On formats 2 and 3, the deciding vote also closes the binary's early path for good, and the gate account pays the new early record (32,900 microAlgo) when there is none. Linux or macOS:

   ```sh
   goal app method --app-id "$APP_ID" --box str:install.sh --from "$ADMIN" --box "b64:$RELEASE_BOX" --box "b64:$EARLY_BOX" --fee 20000 \
     --method 'removeRelease(uint64,byte[32])void' --arg "$SEQ" --arg "$TARGET"
   ```

5. Check the result: this prints the approval ID, manifest digest, flags, version and platform mask of the 97-byte release box used in formats 2 and 3, or fails if there is no approval. Linux or macOS:

   ```sh
   ENC=$(printf '%s' "$RELEASE_BOX" | jq -sRr @uri)
   printf 'X-Algo-API-Token: %s\n' "$ALGOD_TOKEN" | curl -fsS --header @- \
     "$ALGOD_URL/v2/applications/$APP_ID/box?name=b64:$ENC" |
     jq -er .value | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n' |
     { read -r t || true; echo "approval ${t:0:64}"; echo "manifest ${t:64:64}"; echo "flags $((16#${t:128:2}))"
       echo "version $((16#${t:130:16})).$((16#${t:146:16})).$((16#${t:162:16}))"; echo "mask $((16#${t:178:16}))"; }
   ```

   On the older gate 781261064 the box holds 64 bytes. Only the `approval` and `manifest` fields exist.

What happens to existing bookings:

| Action | On-chain | On the node |
|---|---|---|
| Reapprove the same digest | Uses no new slot. The value gets the new approval ID (and the new manifest, if changed; a changed manifest needs its own proposal listing the digest). New bookings must quote the new approval ID (`release approval changed`). Old bookings stay in their boxes with their calendar charge. | The node compares each booking with the current release box and ignores the old one. The delegate must book again. |
| Remove a release | Deletes the box. New bookings fail with `unknown release`. Old bookings and their calendar charge stay until rebooked or cancelled. On formats 2 and 3, the binary's early path closes for good. | The node no longer finds the release and does not use the booking, early bookings included. |

The gate stores permits by node with no reverse index by release. A governance call cannot look up and refund every affected reservation. Reapproval, removal and [pause](#pause-and-resume) leave the bookings and their future charges in place. In the program from this checkout, anyone can then cancel them ([Stale bookings](#stale-bookings)). A delegate can instead book a replacement when the gate is running. Once a start has passed, its charge stays in that hour even after cancellation.

Manual expiry uses rounds and the calendar uses block timestamps. In the program from this checkout, the gate refuses a manual booking (modes 0, 1 and 2) whose expiry comes before its window ends: `expiry - current round` must be at least half the seconds from the latest block to the window end (`expires before its window`). This counts a round as 2 seconds, shorter than any observed round, so an accepted booking outlives its window. An immediate window needs 150 rounds. A window 24 hours ahead needs up to 43,350, within the 60,000-round bound. `booking-request` (Windows `-ExpiryRound`) checks a requested hour before it writes the request. For the earliest window, which the gate picks, allow 43,350 rounds or simulate first. `bookAuto` is exempt: its expiry comes from the grants (at least 34,000 rounds ahead). Earlier programs accept a short-lived booking that the node then ignores.

### Stale bookings

In the program from this checkout, `cancel` and `cancelReti` accept any sender when the booking is stale: the node can no longer install it. A stale booking is one of these:

| Booking | Stale when |
|---|---|
| Any kind | It was made in an earlier pause cycle (the gate was paused after it) |
| Normal, binary-only or automatic | Its release box is gone (`removeRelease`) or names another approval ID (reapproval) |
| Manual (normal, early, binary-only) | Its window has ended or its expiry round has passed |

- A cancel of a stale booking needs no grant and no seat. Native: `cancel(members, "")` with the booked member list. Réti: `cancelReti(validator, node, …)`. The pool IDs and the grant are then not checked.
- It works like an owner's cancel: an unstarted reservation returns to the calendar, the permit is deleted and `GateCancelled(caller)` is logged. A started window keeps its charge.
- The permit and receipt rent goes back to the account that paid it, never to the caller ([Rent refund](#rent-refund)). The caller pays only the fees, 2,000 microAlgo with the refund payment.
- A live booking still needs its owner, delegate or Réti owner (`current booking owner required`, `invalid delegation`).
- A finished automatic booking is not stale: `bookAuto` rebooks it (up to 3 times). An early booking is stale only by cycle, window or expiry: after `removeRelease` its early record is blocked and the node skips it, but the gate frees its charge only once the window passes.
- Every cancel reads the release box of the booked target (`t` + digest) to decide, and the level record (`l` + permit name) for the refund. Add both to the box references, and the payer's account (bytes 16 to 48 of the receipt) to the accounts.

#### Rent refund

In format 4, the receipt `b` + permit name holds start, weight, payer and rent: four fields, 56 bytes. The payer is the account that sent the deposit; the rent is the permit and receipt part of that deposit.

- Every `cancel` and `cancelReti`, stale or not, pays the stored rent to the stored payer and deletes the receipt. It is the gate's only payment ([section 9 of tests/tiers.sh](../tests/tiers.sh), checked in `contract/artifacts.py`).
- A later booker who replaced the booking without a deposit gets nothing: the payer does.
- The node's next booking pays the full deposit again, markers included.
- Marker rent is not refunded: the markers keep the node's charged hours and stay.
- With a level record the cancel refunds nothing and keeps the receipt: that rent is prepaid for `bookAuto` ([Automatic upgrades](#automatic-upgrades)). An automatic booking's cancel never refunds.
- The deposit's rent stays in the gate's balance until the refund, but approvals, early records, the calendar and markers for upgraded format 2 receipts are paid from that same balance. A receipt that outlives its permit (for example after `setLevel` to level 0) is refunded from that shared balance. On an underfunded gate the cancel fails until the gate is topped up ([funding](#costs-and-funding)).
- Anyone may cancel a stale booking, so anyone may trigger the refund and the receipt's deletion, including a 16-byte receipt from format 2 or 3 (paid 0). The node's next booking then pays the full deposit again; its marker part (22,100 microAlgo per native account, 16,100 per Réti node) is not refunded.
- After an upgrade from format 2 or 3, old receipts keep 16 bytes: no payer, no rent. Bookings still use them with no deposit. A cancel deletes one with a 0 payment to the caller (the format 2 or 3 rent stays with the gate), and the node's next booking pays the format 4 deposit.
- NodeUp does not send cancels: the node signs no transactions. Admins, delegates or keepers can clear stale bookings after a removal, a reapproval or a pause.

- How the approved digests reach delegates is defined by the deployment. On formats 2 and 3, each node lists them with `updater.sh releases` ([List releases](USER-GUIDE.md#list-releases)). This listing is unavailable on the older gate 781261064.
- Delegates book with the steps in [When a new release is approved (booking)](USER-GUIDE.md#when-a-new-release-is-approved-booking).

## Release tiers

Testnet gate 781362887 launched with release tiers in format 2. This guide describes the format 3 implementation from this checkout. See [Interface number](#interface-number) for differences. Gate 781261064 has no release tiers.

| Tier | Who books | Needs the majority's approval? | Book with |
|---|---|---|---|
| Normal | The validator's delegate (B) | Yes | `booking-request` (booking mode 0) |
| Early | The delegate, by hand only | No. The configured threshold of automated vouches must be met | `booking-request --early` (mode 1) |
| Binary-only | The delegate with an explicit acknowledgement, or automatically at level critical and up | Yes | `booking-request --binary-only` (mode 2) |
| Automatic | Anyone, for a validator whose delegate set a level that covers the release | Yes | `bookAuto`; no NodeUp command ([Automatic upgrades](#automatic-upgrades)) |

The booking mode is stored in the booking as its kind byte: 0 normal, 1 early, 2 binary-only acknowledged, 3 automatic. Validator steps: [Release tiers in the user guide](USER-GUIDE.md#release-tiers).

### Flags and platform masks

Whoever creates the proposal sets its flags: an automated attester or a seat ([Propose a release](#propose-a-release)).

| Bit | Value | Name | Meaning |
|---|---|---|---|
| 0 | 1 | critical | Taken automatically from level 1 (critical) up |
| 1 | 2 | consensus | The release carries a consensus (protocol) upgrade. Without the critical bit, only level 3 (all) takes it automatically |
| 2 | 4 | binary-only | No public source code yet ([Binary-only releases](#binary-only-releases)). Needs the critical bit and a seat |

- Bits 3 to 7 must be 0 (`invalid release flags`). Valid flags: 0 to 7, except 4 and 6.
- The flags are part of the proposal box name: `p` + manifest digest + flags byte. The same manifest can be proposed once per flags value.
- The flags are part of every approve and reject ballot. Votes for the same digest with other flags do not add up.
- The approval copies the voted flags, the version and the target's platform mask into the release box. Only the approved flags reach nodes and automatic bookings.
- Each daemon digest gets an 8-byte platform mask in the proposal, in the same order as the digests. Bit `i` is the platform with index `i` in `platform_index` of [release-sources.json](../release-sources.json) (15 platforms today, at most 64).
- Supply each digest once (`duplicate digest`). Combine all its platform bits in one mask. Masks must be nonzero and disjoint (`overlapping platform masks`).
- An automatic booking needs the validator's platform bit in the approved mask (`release is for another platform`). Manual bookings do not check the mask; the node checks its own platform in the manifest.

### Correct the flags with a second bundle

Wrong flags change who gets a release automatically. A missing critical bit keeps it from level 1 validators; a missing consensus bit hands a protocol upgrade to level 2.

1. Do not approve the wrong bundle. A proposal can never be changed or deleted.
2. One seat proposes the same manifest again with the right flags ([Propose a release](#propose-a-release), with `FLAGS` set). It costs a new deposit.
3. Admins vote for that bundle: `approveRelease` with the corrected `FLAGS` ([Approve a release](#approve-a-release)).
4. If the wrong bundle was already approved, approve the corrected bundle. Its new approval ID invalidates the old booking at the node. Validators can book by hand immediately. The [same-version rule](#same-version-rule-of-bookauto) still applies to automatic bookings.

Tested: [tests/tiers.sh](../tests/tiers.sh) case 7.12 (a seat proposes the pipeline's manifest with flags 3; the majority approves that bundle; the release box carries flags 3).

### Early releases

An automated attester's vouch can open a proposed release for validators who book it by hand, before any majority vote.

```mermaid
stateDiagram-v2
    [*] --> Proposed: proposeRelease, flags without binary-only
    Proposed --> Open: automated vouches reach the early threshold
    Open --> Open: more vouches
    Open --> Blocked: concern, hold, removal, binary-only proposal, or attesters disagree
    Proposed --> Blocked: same brakes
    Open --> Closed: new attester set or threshold raised
    Closed --> Open: enough vouches of the new generation
    Open --> Approved: majority approves the binary
    Blocked --> Approved: majority approves the binary
    Approved --> [*]
    note right of Blocked
        Lasting: never open again.
        Only normal bookings after approval.
    end note
```

A release is open early when all of these hold:

| Check | Refusal when not |
|---|---|
| The binary has no release box yet (no majority approval) | `release approved, book it without early` |
| The booking quotes 32 zero bytes as approval ID | `release approval changed` |
| Its early record exists, has no marks and the current attester generation | `release not open early` |
| `early` is not 0, and the record's vouches are at least `early` | `release not open early` |

The early record is the box `e` + daemon digest, 43 bytes, never deleted:

| Bytes | Field |
|---|---|
| 0-31 | Manifest digest of the first vouch |
| 32 | Flags of that proposal |
| 33 | Vouch bits: bit `i` = automated attester slot `i` |
| 34 | Marks: bit 0 blocked, bit 1 binary-only |
| 35-42 | Attester generation of the vouches |

How a vouch counts:

- The first vouch creates the record and pays its rent (32,900 microAlgo).
- On an unmarked record, the first vouch of a newer generation replaces the previous manifest, flags and votes. A block or binary-only mark survives rotation.
- Two vouches in the same generation that disagree on the manifest or flags block the early path.
- A record with marks never changes again through vouches. Later vouches are accepted and ignored.

The brakes:

| Brake | Who | Effect |
|---|---|---|
| Concern (`attestRelease` verdict 2) | Any one seat or automated attester | Blocked for good |
| Hold | Any one seat | Blocked for good, also after the hold ends |
| `removeRelease` | Majority | Blocked for good |
| Binary-only proposal of the same binary | One seat | Blocked and marked binary-only for good |
| `setAutoAttesters` | Majority | New generation: every earlier vouch stops counting. Can also raise `early` or set it to 0 |

- After a block, only the majority's approval of the binary makes it bookable, and only with normal or automatic bookings.
- The approval never reads or clears the early record. A later removal leaves the binary blocked.
- Nodes check the early record again at every poll. A block, a new generation or too few vouches makes them drop an early booking before installing it: `Booking skipped: the early release is closed (REASON).` REASON is one of `blocked`, `new attester set`, `too few vouches`, `the attesters vouched for another manifest`, `the early path is off`, `no early record`.
- A dropped early booking still holds the validator's automatic slot until its window ends ([Known limitations](#known-limitations-of-automatic-upgrades)). The delegate cancels it.
- After the majority approves the same manifest without the binary-only flag, nodes keep accepting the early booking. Another manifest makes them drop it.
- Early bookings have no stake cap of their own ("No cap"). They use the same calendar as every booking, so a single node above 10% of online stake is still refused (`node exceeds hourly capacity`).
- Automatic bookings never take the early path.

Read one early record. Build `EARLY_BOX` as in [Approve a release](#approve-a-release), step 2. Linux or macOS:

```sh
printf 'X-Algo-API-Token: %s\n' "$ALGOD_TOKEN" | curl -fsS --header @- \
  "$ALGOD_URL/v2/applications/$APP_ID/box?name=b64:$(jq -rn --arg b "$EARLY_BOX" '$b|@uri')" |
  jq -er .value | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n' |
  { read -r e || true; echo "manifest ${e:0:64}"; echo "flags $((16#${e:64:2}))"; echo "vouch bits $((16#${e:66:2}))"
    echo "marks $((16#${e:68:2}))"; echo "generation $((16#${e:70:16}))"; }
```

- `404`: no vouch, concern, hold, removal or binary-only proposal yet.
- `marks 1`: blocked. `marks 3`: blocked and binary-only.
- Compare `generation` with `attesters` and the number of set vouch bits with `early` ([Read the governor state](#read-the-governor-state), step 6).

### Binary-only releases

A binary-only release is a critical release that is binary only: Algorand publishes signed files, and the source code follows later. Nobody can rebuild it. Trust rests on Algorand's signature and on the admin majority.

| Rule | Where it is enforced |
|---|---|
| Flags must include critical: 5, or 7 with a consensus upgrade | Gate (`binary-only needs a critical flag and an admin seat`) |
| Only a seat can propose it, never an automated attester | Gate (same error) |
| The proposal marks every listed binary's early record blocked and binary-only, for good | Gate |
| Never bookable before the majority approves | Gate: no early path (`binary-only release has no early path`, `release not open early`) |
| A normal booking needs an acknowledgement (booking mode 2) | Gate (`binary-only release needs acknowledgement`); the node also skips a kind 0 booking |
| Levels critical, no-consensus and all take it automatically | Gate (coverage table in [Automatic upgrades](#automatic-upgrades)) |
| Every manifest entry needs an Algorand signature that verifies with the keys pinned in NodeUp | Node, before any byte is staged ([Pinned Algorand keys](REFERENCE.md#pinned-algorand-keys)) |
| Windows never installs it | Node: GalaxyPay Windows builds carry no Algorand signature |

Admin steps:

1. Get the signed files from Algorand's hosts: the GitHub release `vX.Y.Z-stable` of `algorand/go-algorand` or the Algorand release channel. Download each file and its `.sig`.
2. Check each signature with the ring that nodes use, from the NodeUp source checkout. Linux or macOS:

   ```sh
   gpgv --status-fd 1 --keyring "$PWD/lib/algorand-keys.gpg" "$file.sig" "$file" | grep VALIDSIG
   ```

   The line must end in `611DE94A396F01359C72AF56EDACD29DA10A4EA6` (RPM: `1393C1B569ED363091FDBB6622999ED991A8BA41`).
3. Build the manifest as in [Prepare and publish a release](#prepare-and-publish-a-release) with `--signature`, `--signature-url` and `--keyring "$PWD/lib/algorand-keys.gpg"` for every entry. An entry without a signature makes every node refuse it (`binary-only release needs an Algorand signature`).
   - macOS: use the `darwin-universal` archive. The per-architecture archives of 5.1.1 had no signature.
   - Leave out `windows-amd64-func`.
4. One seat proposes it with `FLAGS=5` (or 7) and the extra deposit ([Propose a release](#propose-a-release), step 3).
5. The majority approves each digest with the same `FLAGS` ([Approve a release](#approve-a-release)).
6. Tell validators. Level manual books with `booking-request --binary-only`. Levels critical and up are booked automatically by whoever calls `bookAuto`.
7. When the source and the public build are out, propose the public build's manifest without the binary-only bit (keep critical) and approve it.
   - In the same session, each admin also votes `removeRelease` for the binary-only build. Never resume a paused gate while both builds are approved ([same-version rule](#same-version-rule-of-bookauto)).
   - Automatic bookings move from the binary-only build to the public build in the same cycle. The reverse is refused.
   - Archive and FUNC nodes running the binary-only build replace it with the public build of the same version.
   - DEB, RPM and Homebrew nodes keep the binary-only build until the next version (`same-version replacement needs a newer package version`).
   - A public build with the same digest is already installed: nodes report `Approved daemon already installed`.


### Automatic upgrades

The delegate (B) stores a level once. Anyone can then book each covered, majority-approved release for that validator, without a storage payment.

```mermaid
flowchart LR
    B["Delegate B<br/>setLevel: level, platform,<br/>declined binary"] --> L["Level record<br/>l + permit key"]
    M["Admin majority<br/>approves a release"] --> T["Release box<br/>flags, version, mask"]
    K["Anyone<br/>bookAuto"] --> G{"Gate checks:<br/>level covers flags,<br/>platform, not declined,<br/>version rule, grants live"}
    L --> G
    T --> G
    G -- yes --> P["Booking kind 3<br/>delegate = grant delegate<br/>first free window"]
    P --> N["Node installs it<br/>like any booking"]
```

| Level | Name | Takes releases with flags |
|---|---|---|
| 0 | manual | none (book by hand) |
| 1 | critical | 1, 3, 5, 7 (critical) |
| 2 | no-consensus | 0, 1, 3, 5, 7 (critical, or no consensus upgrade) |
| 3 | all | every flag value |

`setLevel(validator, node, expected, members, grants, level, platform, declined)`:

- Only the delegate named by every live grant of the node can call it (`invalid delegation`). Native nodes pass validator 0, node 0, 24 zero bytes, the sorted members and the grant IDs. Réti nodes pass the validator, the node slot, its three pool IDs, no members and the owner's grant.
- No booking is needed: a node can set its first level before it ever booked, or after a cancel, a decline or a lower level.
- `level` 0 to 3, `platform` 0 to 63 (the node's `platform_index` bit), `declined` one daemon digest or 32 zero bytes (`invalid level`). One declined digest per node: a new one replaces the old one.
- The automatic booking (kind 3) is deleted at once by a platform change, level 0, by a level lower than the stored one, or by declining its binary. Its unstarted window goes back to the calendar. A manual booking is never touched. Nothing is refunded.
- Level 0 with no declined binary deletes the level record. Level 0 with a declined binary keeps it, so a later raise still refuses that binary. Nothing is refunded.
- Changing the platform clears booking history so the same version can be booked for the new platform. Other edits keep the prior approval, version, cycle, build class and rebook counter. Deleting and recreating the record clears them.
- Payment, in a payment transaction right before the call, exact to the microAlgo (`missing permit storage deposit`):

| Node state | Payment |
|---|---|
| No level record, never booked (no receipt) | Level, booking, receipt and marker deposits total 238,000 for one native account (68,500 + 169,500) or 235,200 for Réti (62,100 + 173,100) on format 4; 222,000 (68,500 + 153,500) or 219,200 (62,100 + 157,100) on format 3. The empty receipt is written at once |
| No level record, booked before (receipt exists) | Level record only: 68,500 (native, one account), 62,100 (Réti) |
| Level record exists | Nothing: a single application call |

`bookAuto(target, validator, node, expected, members)` checks, in order:

| # | Check | Refusal |
|---|---|---|
| 1 | Gate not paused | `paused` |
| 2 | The target has a release box (majority approval) | `unknown release` |
| 3 | The node has a level record | `no automatic level` |
| 4 | The level covers the approved flags (table above) | `level does not cover release` |
| 5 | The target is not the declined binary | `release declined` |
| 6 | The approved mask has the level record's platform bit | `release is for another platform` |
| 7 | Same approval and cycle as the last automatic booking: only a rebook (below) | `already booked or older` |
| 8 | With previous history, a different approval needs a higher version, a later cycle at the same version, or a binary-only to public transition ([same version](#same-version-rule-of-bookauto)) | `already booked or older` |
| 9 | No unfinished manual booking (kind 0, 1 or 2) in this cycle | `manual booking pending` |
| 10 | No unfinished automatic booking in any cycle, except when the public build replaces a binary-only build of the same version | `automatic booking pending` |
| 11 | Every grant in the level record is live and all name one delegate | `invalid delegation` |
| 12 | The earliest grant expiry is at least 34,000 rounds away (about 24 hours at 2.55 s per round) | `grant expires too soon` |

- The caller chooses the eligible build and when to submit. On a fresh record the caller can pick an approved build older than the installed version. The node skips it, but a scheduled start can still be spent. The gate sets the expiry to the earliest grant expiry capped at 60,000 rounds ahead and assigns the first free start, or an immediate window below the scheduling floor. Automatic bookings never request priority.
- The booking names the grants' delegate from the registry's reply, never the caller, so nodes accept it.
- Events: `GateOpened(delegate, target, expiry, cycle)` for a native node, or `RetiGateOpened(validator, node, target, expiry)` for a Réti node, then `AutoBooked(key, target)`. The delegate in `GateOpened` is the grants' delegate, not the caller. Manual bookings log the same gate-opened events as before.
- Anyone can rebook a finished automatic permit for the same approval and cycle up to three times. It must still be present, with its window ended or expiry passed. Cancellation prevents these retries. A permitted change in version, cycle or build class starts a new counter.
- A future or open automatic window holds its slot even across a pause and resume. Once it ends, the first available stake-weighted start skips any UTC hour already charged to a member. An explicit request for a charged hour still fails.
- A manual booking by the delegate replaces an automatic one at any time.
- Native nodes with four or five accounts use a grouped `resources()void` call to carry the additional marker references. Automatic bookings cover up to five native accounts and Réti nodes.
- A revoked grant makes `bookAuto` fail in the registry. The level record stays until the delegate removes it; the gate cannot delete it without the delegate.

#### Same-version rule of bookAuto

The gate compares version first, then cycle, then build class. It stores the retry count in the low two bits of level byte 98 and the binary-only flag in bit 2. A format 2 record has no class bit and is treated as public until the next successful booking or reset.

| Last booking | Requested approval for the same version and cycle | Result |
|---|---|---|
| Binary-only | Public | Allowed once, including while the old window is open |
| Public | Any different public approval, including reapproval of the same digest | Refused |
| Either class | A different binary-only approval | Refused |
| Either class | Identical approval | Only the three retries above |

A later cycle permits the same version again. A lower version stays blocked across cycles. Declines, platform, grants and level checks still apply. The `releases` list reports `no (same version already booked this cycle)` on a refused change.

#### Retire superseded releases

On a new or reset level, any caller can book older approvals in ascending version order. Each finished window consumes capacity even if the node already runs a newer version. Governors maintain the set of available approvals.

1. Compare the platform masks and versions of current approvals with the incoming release. If a single digest still serves a platform without a successor, arrange coverage for that platform before removing it.
2. In the same voting session, use [removeRelease](#approve-a-release) for every superseded digest, including earlier versions and binary-only builds replaced by public builds. Read a fresh sequence for each removal. Removal also invalidates existing bookings for that digest. The delegate can book the successor manually.
3. Verify that only the intended release remains approved for each affected platform. Recheck the table before voting to resume. If a replacement is ready during a pause, approve it and retire its predecessor before resuming so the keeper can book the replacement on its first pass.

#### Correct a release version

Compare the proposal with **every** manifest entry before voting. Nodes reject a mismatch, but the gate has already recorded the proposed version when `bookAuto` succeeds. If the version was overstated, remove the bad approval and approve a corrected proposal. A proposal is immutable, so use a new manifest digest or a valid different flag bundle. A delegate can book the correction manually. To restore automatic booking below the recorded version, follow [Reset automatic booking history](USER-GUIDE.md#reset-automatic-booking-history). Cancelling, replacing the approval or pausing alone leaves the version in place.

#### Known limitations of automatic upgrades

- A manual booking that can no longer install still holds the validator's automatic slot until its window ends or its expiry passes (`manual booking pending`). Examples: an early booking whose early record was blocked after the booking, or a booking skipped for stake above its booked share, other accounts or a revoked grant. The delegate cancels it, or books the approved release by hand. The node's preview and log show `Your early booking cannot install and holds the automatic slot until ...` ([user guide](USER-GUIDE.md#what-the-preview-and-the-log-show)).
- Rent paid at `setLevel` is not set aside. It goes into the gate account's balance like every other deposit. See [Gate account reserve](#gate-account-reserve).
- A native account already reserved in another roster blocks that roster from taking another scheduled start. Release the old future reservation first.

NodeUp has no command that calls `bookAuto`. Any account can send it; the call and its references are in `auto_book` of [tests/tiers.sh](../tests/tiers.sh). See the planned pipeline in [Propose a release](#propose-a-release).

## Pause and resume

| | Pause | Resume |
|---|---|---|
| Who | Guardian or any single admin | Majority vote |
| Method | `pause()void` | `resume(uint64)void` with the current sequence |
| Allowed when | The gate is active | The gate is paused |
| Effect | `cycle` becomes odd, `sequence` +1 (retires all pending ballots) | `cycle` becomes even, `consent` becomes this transaction's ID, `sequence` +1 (retires all pending ballots) |
| Event | `Paused(cycle, sender)` | `Resumed(cycle)` |

```mermaid
stateDiagram-v2
    [*] --> Active
    Active --> Paused: pause by guardian or one admin
    Paused --> Active: resume by admin majority
    note right of Paused
        New bookings fail
        Cancels and votes still work
    end note
```

- While paused, every new booking fails with `paused`. Cancels and governance votes still work.
- Release approvals survive a pause. Grants are not affected.
- On-chain, a pause deletes no booking and frees no calendar capacity by itself. The node ignores every booking made in an earlier cycle. In the program from this checkout, anyone can cancel those bookings and return their future charges ([Stale bookings](#stale-bookings)).
- The node checks the ledger again right before it stops the daemon. A node that has already started the shutdown finishes or recovers its journal.
- After a resume, each validator's delegate must book again, quoting the new `consent`. A rebooking for the same node returns the old unstarted reservation to the calendar.
- In format 3, after a resume, `bookAuto` can book the same version again once the old automatic permit finishes or the delegate cancels it. [Retire superseded approvals](#retire-superseded-releases) before voting to resume.
- A pause cannot be repeated while the gate is paused. Use the paused time to vote on `replaceAdmins` or `rotateGuardian` if the pause was misused.

Commands. Linux or macOS:

```sh
# Pause: the guardian or any one admin
goal app method --app-id "$APP_ID" --from "$GUARDIAN" --fee 20000 --method 'pause()void' --box str:install.sh
# Resume: one call per voting admin, with the current sequence
goal app method --app-id "$APP_ID" --from "$ADMIN" --fee 20000 --method 'resume(uint64)void' --arg "$SEQ" --box str:install.sh
```

## Change the admins or the guardian

- `replaceAdmins(sequence, admins)` replaces the whole list in one decision. It can also change the number of seats.
- The new list must have 3 to 11 entries, an odd count, no zero address and no duplicates. Errors: `expected 3 to 11 odd seats`, `zero admin`, `duplicate admin`.
- These checks run when the deciding vote executes. Every voter must submit the same list in the same order.
- `rotateGuardian(sequence, guardian)` sets a new nonzero guardian.
- Rejects and holds do not affect either decision: they need the plain majority.

What a new admin list does to activity stamps and holds:

- An address kept in the new list keeps its last active round, at its new seat number. A new address starts at 0.
- An address that leaves the list loses its hold pointer (`h` key). Its running hold stays in the hold table and blocks approval of that release until it expires.
- If that address is readmitted while its hold still runs, only its own `approveRelease` of that release ends the hold early. Its `reject`, `withdrawVote` or a hold on another release do not, so it can hold two releases at once.
- Earlier holds still count after readmission: the address cannot hold those releases again.

1. Each voting admin submits the same new list, as a JSON array in the same order. Linux or macOS:

   ```sh
   NEW_ADMINS='["ADDRESS1","ADDRESS2","ADDRESS3"]'
   goal app method --app-id "$APP_ID" --box str:install.sh --from "$ADMIN" --fee 20000 \
     --method 'replaceAdmins(uint64,address[])void' --arg "$SEQ" --arg "$NEW_ADMINS"
   ```

2. Or each voting admin rotates the guardian. Linux or macOS:

   ```sh
   goal app method --app-id "$APP_ID" --box str:install.sh --from "$ADMIN" --fee 20000 \
     --method 'rotateGuardian(uint64,address)void' --arg "$SEQ" --arg "\"$NEW_GUARDIAN\""
   ```

> **Warning:** if more than half of the seats lose their keys, no decision can ever pass again: no approval, no removal, no resume, no admin change. There is no override, and an upgrade needs the same majority. The only way out is a new gate, which needs a new application ID and new grants from every validator. Replace a lost seat while a majority still holds its keys.

- Upgradable gate: every executed `replaceAdmins` and `rotateGuardian` adds 1 to `epoch`. Any upgrade approved before it can no longer run (`approved before the keys changed`). Approve it again under the new keys if it is still wanted.

## Upgrade the contracts

This section is about the programs of the gate and its delegation registry, not about `algod` releases.

- Testnet gate 781362887 and registry 781362885 support upgrades. The older testnet gate (781261064) and its registry (781261050) cannot be upgraded.
- An admin majority approves the exact new programs with `approveUpgrade`. The same vote rules apply as for every other decision ([Voting](#voting)). Rejects and holds do not apply.
- The gate accepts 900 to 31,536,000 seconds at creation on every network. Mainnet deployment starts at 900 seconds with the three-day delay off. Read the actual `wait` before relying on the gate.
- After the wait, anyone can carry out the upgrade, for 30 days. The update must carry exactly the approved programs and sizes.
- There is no veto. The guardian cannot cancel, and a pause does not stop an upgrade. Only the majority can cancel (`cancelUpgrade`).
- The application ID, the application address, the global state, every box, every grant and every booking stay. Validators keep their grants.
- The majority can give up upgrades for good (`renounce`), with the same wait. After that the programs are fixed forever.
- A roster or guardian change or enabling the three-day delay invalidates earlier upgrade decisions.

**Enable the three-day delay.** In format 3, when `wait` is shorter than 259,200 seconds, each supporting admin reads the same `SEQ` as in [Voting](#voting) and sends the following call.

```sh
goal app method --app-id "$APP_ID" --box str:install.sh --from "$ADMIN" --fee 20000 \
  --method 'enableUpgradeDelay(uint64)void' --arg "$SEQ"
```

The deciding vote sets `wait` to 259,200 and increments `epoch`. Prior gate, registry and renunciation decisions can no longer execute. Vote again under the new wait if needed. Refresh `app.json` and verify the value with `jq -er '.params."global-state"[] | select(.key=="d2FpdA==") | .value.uint' app.json`. This program has no way to shorten the wait. An approved replacement program could change the rules for subsequent upgrades.

```mermaid
stateDiagram-v2
    [*] --> Voting: admins vote approveUpgrade
    Voting --> Waiting: deciding vote stores the decision
    Waiting --> Waiting: a new approval for the same target replaces it
    Waiting --> Cancelled: majority votes cancelUpgrade
    Waiting --> Void: keys change or delay enabled
    Waiting --> Executable: ready time reached
    Executable --> Executed: anyone sends the exact approved programs
    Executable --> Cancelled: majority votes cancelUpgrade
    Executable --> Void: keys change or delay enabled
    Executable --> Lapsed: 30 days after the ready time
    Executed --> [*]
    Cancelled --> [*]
    Void --> [*]
    Lapsed --> [*]
```

### What an upgrade can and cannot do

| After the wait, an admin majority can | It still cannot |
|---|---|
| Replace every rule of the gate: voting, holds, calendar, pause, proposals | Make a node install a file that is not an official upstream release from that node's own whitelist (`release-sources.json`) |
| Forge bookings or grants: a new program can write them, so nodes install an official, newer release at a time their validator did not book | Make a node install an older or the same version, a prerelease or a draft |
| Move the ALGO held by the gate's and the registry's application accounts: booking permit, hold and proposal deposits, box minimums, anything sent there. A registry upgrade can also move the owner's payment in a grant escrow that is not settled yet: the escrow's settle path leaves the amount to the registry program | Skip a release signature check the node requires (DEB, RPM, or a configured keyring) |
| Set new rules for later upgrades, including no wait at all | Touch the validators' own accounts: owner wallet (A), delegate (B), participation keys |
| Change the interface number (`format`). Nodes that do not know the new number stop and wait ([below](#the-validators-brake)) | Hide a pending upgrade: it is public state, and NodeUp prints it during the wait |

- The wait protects each upgrade that the current program decides. A program installed by an upgrade sets its own rules for the next one.
- An immutable gate, such as 781261064, has none of the powers in the left column.

### The validator's brake

The waiting time is the only protection. Use it.

| When | What NodeUp shows |
|---|---|
| `check`, preview, `configure`, and `apply` in a terminal | `⏳ gate upgrade pending: program <hash> ready <UTC time>`, `⏳ registry upgrade pending: ...` or `⏳ upgrades will be given up at <UTC time>` |
| Scheduled `apply` | The same lines in the log, after the decision |
| `last-poll.json` | `pending_upgrades`: kind, program hash, ready time |
| Nodely telemetry on | One `UpgradePending` event per new decision ([telemetry events](REFERENCE.md#telemetry-events)) |

- The `<hash>` is the program hash from `contract/program-hash.sh`, not a SHA-256 pin. Compare it with what the admins published.
- A ready time after the year 9999, which only a program installed by an upgrade could store, shows as `unix time N`, or as `never` when it is 2^56 seconds or more.
- If you do not accept the upgrade, act before the ready time:
  - Remove the five-minute job ([Stop it](../README.md#stop-it)). This works whatever any contract does.
  - Or revoke the grant ([renew, revoke or refund a grant](USER-GUIDE.md#renew-revoke-or-refund-a-grant)). This holds only while the registry program honours revocations. A registry upgrade shows as `registry upgrade pending`.
- After an executed upgrade, NodeUp keeps working when the gate's `format` is a number it knows (2 and 3 today). Any other number stops every poll with `unrecognized contract` before the node is touched, until a NodeUp release knows that number. A registry `format` it does not know stops it with `unrecognized delegation registry program`.
- A gate that runs a legacy pinned program (such as 781261064) has no pending upgrades, and NodeUp shows none.

### What admins check and the contract checks

A decision is 116 bytes in the gate's global state: `upg0` for the gate, `upg1` for its registry, `upg2` for giving up upgrades.

| Bytes | Field |
|---|---|
| 0-31 | Approval program hash |
| 32-63 | Clear program hash |
| 64-95 | Source reference. Stored and logged, never checked |
| 96 | Extra program pages |
| 97 | Global integers |
| 98 | Global byte slices |
| 99 | Interface number (`format`) after the upgrade |
| 100-107 | Ready time, Unix seconds: the latest block time at the deciding vote plus `wait` |
| 108-115 | `epoch` at the deciding vote |

- Program hash: the SHA-512/256 of the joined SHA-512/256 of each 4,096-byte page of the compiled program. `contract/program-hash.sh` prints it.
- Sizes all zero keep the current sizes. Non-zero sizes replace the extra pages and both global schema counts. Local state never changes.

| Call | Check, in order | Error |
|---|---|---|
| `approveUpgrade`, each vote | Upgrades not given up | `upgrades were given up` |
| | Target 0 (gate), 1 (registry) or 2 (give up) | `invalid upgrade target` |
| | Target 2: hashes, reference, sizes and format all zero | `renounce takes no program` |
| | Target 0 or 1: format not 0, extra pages at most 7 (AVM 13; gates of format 3 and earlier allow 3), integers + byte slices at most 64 | `invalid upgrade sizes` |
| | Current sequence, sender holds a seat | `stale governance sequence`, `not a current admin` |
| `cancelUpgrade`, each vote | Target 0, 1 or 2, and a decision is stored for it | `invalid upgrade target`, `no pending upgrade` |
| `upgrade()` (gate), registry `upgrade` | Registry only: exactly the argument `upgrade`, registry bound to a gate | `not an upgrade` |
| | Upgrades not given up | `upgrades were given up` |
| | A decision is stored | `no approved upgrade` |
| | Its epoch matches the current keys and upgrade wait | `approved before the keys changed` |
| | Latest block time at or after the ready time | `still waiting` |
| | Latest block time at most 30 days (2,592,000 s) after the ready time | `lapsed` |
| | Registry only: this decision did not run yet (`done` differs from its ready time) | `upgrade already executed` |
| | SHA-512/256 page hash of the new approval program | `not the approved approval program` |
| | Same for the clear program | `not the approved clear program` |
| | Extra pages and global sizes of the update equal the decision | `not the approved sizes` |
| `renounce()` | Same as `upgrade()` from "not given up" to "lapsed", on `upg2` | Same |

Effects:

- Gate upgrade: new programs, `format` set to the approved number, `upg0` deleted, event `Upgraded`.
- Registry upgrade: new programs, registry `format` set, registry `done` set to the ready time, event `Upgraded` logged by the registry. `upg1` stays on the gate.
- Give up: `renounced` = 1, `upg0`, `upg1` and `upg2` deleted, event `Renounced`. Later `approveUpgrade`, `upgrade()`, `renounce()` and registry upgrades fail with `upgrades were given up`.
- A later transaction in the same group as `upgrade()` already runs the new program.

### Interface number

| Program | Gate `format` | Clients that accept it |
|---|---|---|
| Upgradable gate without release tiers (never deployed) | 1 | None released: only the unreleased 0.5.7 source |
| Release tiers gate (testnet 781362887 at launch) | 2 | NodeUp 0.5.8 and this checkout |
| Per-account calendar and immediate bookings | 3 | NodeUp from this source |
| Stale-booking cleanup, minimum lifetime, rent refund, one policy vote | 4 | NodeUp from this source |
| On-chain bootstrap boxes (`setBootstrap`), 4 extra pages (this source) | 5 | NodeUp from this source |

- Format 3 keeps all 28 v0.5.8 method signatures and adds `resources` and `enableUpgradeDelay`. It changes [booking deposits](#costs-and-funding), adds per-account markers and logs `GateCancelled` on Réti cancellations. Check the [build and audit record](../tests/results/contract-provenance-2026-12-12.md) against the exact release before relying on its behavior.
- Format 4 (B070, this source) lets anyone cancel [stale bookings](#stale-bookings), refuses manual bookings that expire before their window ends, returns the [rent](#rent-refund) on cancel (56-byte receipts: deposits rise by 16,000 microAlgo), and replaces `setSmallPolicy`, `setGrowthReserve` and `setHoldRounds` with one `setPolicy` vote (`PolicyChanged`). Elsewhere in this guide format 4 behaves as format 3. Not for deployment until the audit fixes (B095) join it.
- Format 4 approves upgrades of up to 7 extra pages (AVM 13); the format 4 of 162293a and format 3 approve at most 3. Its program is pinned in `tests/fixtures/format4-approval.json`: the 162293a program with one byte changed.
- Format 5 adds [the bootstrap boxes](#set-the-bootstrap-scripts) and grows the program to 8,551 bytes at 4 extra pages. Every call then needs a box reference ([Voting](#voting)). Elsewhere format 5 behaves as format 4.
- Format 5 of this source also has `setup`, which installs a gate on a [pre-minted app ID](#deploy-the-gate-on-a-pre-minted-app-id) once and is refused on every initialized gate. No client calls it and no client-visible layout changes, so the interface number stays 5. Its delegation registry accepts a gate ID at creation; the registry's `format` stays 1.
- A gate of format 3 (or the format 4 of 162293a) reaches format 5 in two upgrades: first format 4 (`tests/fixtures/format4-approval.json`) at `0 0 0` sizes, then format 5 at `4 17 44`. A one-step approval of 4 pages fails with `invalid upgrade sizes`.
- Testnet gate 781362887 runs that format 3 program at 3 extra pages (approval SHA-256 `ad3ccee0…464a`, read 2026-12-18; `tests/fixtures/format3-approval.json`). tests/stale-bookings.sh upgrades exactly this program along both steps.
- This gate sets `format` 5 at creation. NodeUp from this source understands formats 2, 3, 4 and 5. Installed clients that know only 2 to 4 stop with `unrecognized contract` on a format 5 gate: ship them first.
- A gate that reports 1 stops every poll with `unrecognized contract` (Windows: `Unrecognized application code`). Its layouts differ: it has no booking modes, flags or level records.
- When installing this program on an existing gate use `5` as the final `approveUpgrade` argument, with sizes `4 17 44` ([step 3](#upgrade-step-by-step)).
- Keep the interface number only when every client-visible layout, call and deposit remains compatible.
- An upgrade that changes any of them must use a new number. Ship a NodeUp release that knows the new number first, and give validators time to install it. Nodes without it stop with `unrecognized contract` and touch nothing.
- The registry has its own `format`, still 1. NodeUp accepts an unpinned registry only when its `gate` is the node's gate and its `format` is 1.

#### Migrate a format 2 gate

1. Deploy clients that understand both formats before the gate upgrade. Rebuild any unsigned requests after the change. The registry stays at format 1.
2. Check that attesters are nonzero, distinct and separate from seats. Retire superseded builds. Check old proposals for duplicate digests and avoid approving them. Publish a new manifest with combined platform masks for any affected builds. Old boxes remain immutable.
3. Pause bookings for at least 25 hours before activating the new program. This drains the old 24-hour calendar and the last charged UTC hour. Format 2 reservations have no account markers.
4. Existing receipts prepaid only the old rent. Fund the gate for 22,100 microAlgo per distinct native account and 16,100 per Réti node with old receipts, in addition to the [gate account reserve](#gate-account-reserve). If old roster membership is unavailable, budget for all members of each recorded roster.
5. Upgrade with format 4 (format 3 for the format 3 program), verify `format` and `wait`, and resume by majority. A pause voids old bookings. Old level records retain their version and retry history.

### Upgrade step by step

Set `ALGOD_URL`, `ALGOD_TOKEN` and `APP_ID` as in [Voting](#voting). Set `DELEGATION_REGISTRY` to the gate's registry. `goal` must be on `PATH`.

1. Build the new programs from the agreed source and check that the build reproduces. In the source checkout:

   ```sh
   cd contract && bun install --frozen-lockfile && bun run build && python3 artifacts.py --check && cd ..
   ```

2. Hash the exact files that will be sent. Every admin does this and compares the hex lines. Linux or macOS:

   ```sh
   NEW_APPROVAL=contract/approval.teal   # registry: contract/delegation/approval.teal
   NEW_CLEAR=contract/clear.teal         # registry: contract/delegation/clear.teal
   contract/program-hash.sh "$NEW_APPROVAL"
   contract/program-hash.sh "$NEW_CLEAR"
   APPROVAL=$(contract/program-hash.sh "$NEW_APPROVAL" | sed -n 2p | jq -R .)
   CLEAR=$(contract/program-hash.sh "$NEW_CLEAR" | sed -n 2p | jq -R .)
   COMMIT=$(openssl dgst -sha256 -binary nodely-updater-X.Y.Z.tar.gz | openssl base64 -A | jq -R .)
   ```

   - Line 1 is the hash in hex (what NodeUp prints), line 2 the same in base64.
   - A `.teal` file is assembled by the local `goal`. Another `goal` version can assemble other bytes. Then the update fails with `not the approved approval program`.
   - `COMMIT` names the source. The contract stores it and checks nothing. The example uses the SHA-256 of the signed NodeUp release archive.

3. Read the sequence ([Voting](#voting), step 1). Each voting admin approves. Target `0` is the gate, `1` the registry. The four numbers are extra pages, global integers, global byte slices and the new format. `0 0 0` keeps the sizes. The format of the gate built here is `5`, at 4 extra pages, 17 integers and 44 byte slices ([Interface number](#interface-number)). Format 4 and 5 gates approve up to 7 extra pages; older gates up to 3. Linux or macOS:

   ```sh
   PAGES=0
   UINTS=0
   SLICES=0
   case "$PAGES" in 0|1|2|3|4|5|6|7) ;; *) echo 'Extra pages must be 0 through 7' >&2; exit 1 ;; esac
   UP='approveUpgrade(uint64,uint64,byte[32],byte[32],byte[32],uint8,uint8,uint8,uint8)void'
   goal app method --app-id "$APP_ID" --from "$ADMIN" --fee 20000 --method "$UP" \
     --arg "$SEQ" --arg 0 --arg "$APPROVAL" --arg "$CLEAR" --arg "$COMMIT" --arg "$PAGES" --arg "$UINTS" --arg "$SLICES" --arg 5 \
     --box str:install.sh
   ```

   Check sizes before each vote, including on earlier gates. To change the allocation, supply all three new sizes. The approval and clear programs together must fit in `2048 × (1 + extra pages)` bytes at the resulting allocation. The deciding vote emits `UpgradeApproved` and raises the sequence. A new approval for the same target replaces the pending one and restarts the wait.

4. Read the pending decision. Save the gate state first ([Voting](#voting), step 1). Use `dXBnMA==` for the gate, `dXBnMQ==` for the registry, `dXBnMg==` for giving up. Linux or macOS:

   ```sh
   V=$(jq -r '.params."global-state"[] | select(.key=="dXBnMA==") | .value.bytes' app.json |
     openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n')
   if [ -z "$V" ]; then echo "nothing pending"; else
     echo "approval ${V:0:64}"; echo "clear ${V:64:64}"; echo "source ${V:128:64}"
     echo "pages $((16#${V:192:2})) ints $((16#${V:194:2})) slices $((16#${V:196:2})) format $((16#${V:198:2}))"
     echo "ready $((16#${V:200:16})) epoch $((16#${V:216:16}))"
   fi
   jq -r '.params."global-state"[] | select(.key=="ZXBvY2g=" or .key=="cmVub3VuY2Vk" or .key=="d2FpdA==") |
     "\(.key|@base64d) \(.value.uint)"' app.json
   ```

   - `nothing pending`: no decision is stored for that target.
   - A ready time of 2^63 seconds or more prints as a negative number here. NodeUp shows it as `never`.
   - The decision can run only while its `epoch` equals the gate's `epoch`, `renounced` is 0 and the latest block time is between its ready time and 30 days (2,592,000 s) after it.
   - A registry decision (`dXBnMQ==`) stays in the gate's state after it runs. It is spent when its ready time equals the registry's `done`:

     ```sh
     printf 'X-Algo-API-Token: %s\n' "$ALGOD_TOKEN" | curl -fsS --header @- "$ALGOD_URL/v2/applications/$DELEGATION_REGISTRY" |
       jq -r '.params."global-state"[] | select(.key=="ZG9uZQ==") | .value.uint'
     ```

   - Ready time in UTC: `date -u -d @READY` (Linux) or `date -u -r READY` (macOS).

5. After the ready time, anyone carries out a gate upgrade. Linux or macOS:

   ```sh
   goal app method --app-id "$APP_ID" --from "$SENDER" --fee 2000 \
     --method 'upgrade()void' --on-completion UpdateApplication \
     --approval-prog "$NEW_APPROVAL" --clear-prog "$NEW_CLEAR" --box str:install.sh
   ```

   - With approved sizes other than `0 0 0`, add `--extra-pages P --global-ints I --global-byteslices S` with exactly those numbers.
   - With non-zero sizes the sender takes over the minimum balance of the extra pages and the global state. Measured for 3 pages, 18 integers and 44 byte slices: the sender's minimum balance rose by 3,013,000 microAlgo and the creator's fell by 2,984,500 (the old sizes: 3 pages, 17 integers, 44 byte slices). Format 4 to 5 at `4 17 44`: the sender's minimum rose by 3,084,500 (tests/gate-bootstrap.sh). A sender without that balance is refused (`below min`).
   - A program above 8,192 bytes also needs write budget for the excess (`write budget exceeded (363 > 0)` without a box reference). One reference covers format 5's 363 bytes (measured). Each reference adds the consensus box I/O budget (1,024 bytes in go-algorand's parameters; not measured here).
   - The tests used `--fee 2000`. 1,000 is enough at a 1,000 microAlgo base fee.

6. A registry upgrade (target `1`) is carried out on the registry, naming the gate. Linux or macOS:

   ```sh
   goal app update --app-id "$DELEGATION_REGISTRY" --from "$SENDER" --fee 2000 \
     --approval-prog "$NEW_APPROVAL" --clear-prog "$NEW_CLEAR" \
     --app-arg str:upgrade --foreign-app "$APP_ID"
   ```

7. Read the sequence ([Voting](#voting), step 1). Cancel a pending decision: each voting admin, with the target. Linux or macOS:

   ```sh
   goal app method --app-id "$APP_ID" --box str:install.sh --from "$ADMIN" --fee 20000 \
     --method 'cancelUpgrade(uint64,uint64)void' --arg "$SEQ" --arg 0
   ```

8. Read the sequence ([Voting](#voting), step 1). Give up upgrades for good: each voting admin approves target `2` with zeros, then anyone sends `renounce()` after the wait. Linux or macOS:

   ```sh
   UP='approveUpgrade(uint64,uint64,byte[32],byte[32],byte[32],uint8,uint8,uint8,uint8)void'
   ZERO=$(head -c 32 /dev/zero | openssl base64 -A | jq -R .)
   goal app method --app-id "$APP_ID" --box str:install.sh --from "$ADMIN" --fee 20000 --method "$UP" \
     --arg "$SEQ" --arg 2 --arg "$ZERO" --arg "$ZERO" --arg "$ZERO" --arg 0 --arg 0 --arg 0 --arg 0
   # after the ready time, anyone:
   goal app method --app-id "$APP_ID" --box str:install.sh --from "$SENDER" --fee 20000 --method 'renounce()void'
   ```

   - Until someone sends `renounce()`, an approved gate or registry upgrade can still run, and the majority can still cancel target `2` (step 7).
   - `renounce()` must come within 30 days of the ready time, or the decision lapses.

With a Falcon-1024 key, add `--out` and sign as in [Sign with Falcon-1024](#sign-with-falcon-1024).

## Set the bootstrap scripts

From format 5 the gate holds the install scripts that validators run with `goal` ([README](../README.md#next-the-install-script-from-the-gate)). One majority vote sets all three boxes.

| Box | Value | Who reads it |
|---|---|---|
| `install.sh` | One line of printable ASCII, 1 to 1,000 bytes: the Unix bootstrap script | `goal app box info … \| sed … \| sudo bash` |
| `install.ps1` | One line of printable ASCII, 1 to 1,000 bytes: the Windows bootstrap script | `iex (-join ((& $env:NUP_GOAL app box info …) -match … -replace …))` |
| `nup-local.html` | 64 lowercase hex digits: the SHA-256 of `nup-local.html`, the single-file nup.run app | Anyone comparing a downloaded copy |

- Each script pins one NodeUp release: the version-pinned GitHub release URL and the archive SHA-256 from its signed `SHA256SUMS`. It downloads the archive, checks the SHA-256, unpacks it and runs `install-linux.sh`, `install-macos.sh` or `install-windows.ps1` with this network's gate ID, creator and manifest mirror. The installer then checks the release signature, as today.
- The gate does not pin NodeUp archives: the vote on the script bytes is the approval.
- `goal` prints a value as `Value: str:…` only when every byte is printable ASCII. A newline, tab or other byte prints as `b64:` and the command runs nothing. The gate checks lengths only; `contract/render-bootstrap.sh` checks the bytes.
- Windows options: the script passes `$env:NUP_OPTIONS`, split on spaces, to the installer, for example `-Plan`.
- Reads work while the gate is paused. A pause stops votes only.

Steps:

1. Every voting admin renders the scripts from the signed release and the hash of `nup-local.html` from the signed nup.run site tag (its `SHA256SUMS`). Linux or macOS:

   ```sh
   contract/render-bootstrap.sh testnet 0.5.13 "$NUP_LOCAL_SHA256"
   ```

   - It reads the gate ID, creator and mirror from `contract/bootstrap/testnet.env`.
   - It checks the `SHA256SUMS` signature with the release key embedded in `install-linux.sh`.
   - It refuses a script that is not one line of printable ASCII or is above 1,000 bytes.
   - It writes `install.sh`, `install.ps1` and `nup-local.html` (the exact box values) and prints their SHA-256 and the vote command. Compare the SHA-256 lines with the other admins before voting.
2. Fund the gate account with the box rent: 2,500 + 400 × (name + value) microAlgo per box ([costs](#costs-and-funding)). The deciding vote fails with `below min` otherwise.
3. Read the sequence ([Voting](#voting), step 1). Each voting admin runs the printed command with it:

   ```sh
   goal app method --app-id "$APP_ID" --from "$ADMIN" --method 'setBootstrap(uint64,byte[],byte[],byte[])void' --arg "$SEQ" \
     --arg "$(openssl base64 -A < install.sh | jq -Rs .)" --arg "$(openssl base64 -A < install.ps1 | jq -Rs .)" \
     --arg "$(openssl base64 -A < nup-local.html | jq -Rs .)" --box str:install.sh --box str:install.ps1 --box str:nup-local.html
   ```

4. Read the boxes back from your own node:

   ```sh
   goal app box info --app-id "$APP_ID" -n str:install.sh
   goal app box info --app-id "$APP_ID" -n str:install.ps1
   goal app box info --app-id "$APP_ID" -n str:nup-local.html
   ```

| Error | Meaning |
|---|---|
| `invalid bootstrap script` | A script is empty or above 1,000 bytes |
| `invalid local app hash` | The hash is not 64 bytes |
| `stale governance sequence`, `not a current admin` | As for every vote |
| `below min` | The gate account cannot pay the box rent |

## Upgrade calendar policy

The gate spreads upgrade starts with two independent calendars in one 3,200-byte box. Both cover the current UTC hour and the next 24 hours.

| Aggregate online stake | Calendar | Start |
|---|---|---|
| Below 30,000 ALGO, including zero | None | Now for 300 seconds. Default or priority requests are accepted. An explicit hour fails with `below scheduling floor` |
| At least 30,000 ALGO and strictly below the share threshold (default 1%) | Small-validator calendar | One of `ordinary` fixed minutes per UTC hour, from the next full hour. Priority starts now if the hour has fewer than `maximum` starts |
| From the threshold to 10% | Stake-weighted calendar | A five-minute window in the first hour (or the requested hour) with room for the node's share |
| Above 10% on one node | None | Refused (`node exceeds hourly capacity`) |

- Apply the absolute floor first, including on Réti. Offline accounts contribute zero. Immediate permits carry weight 1,000,000. At activation the client skips them if online stake has reached 30,000 ALGO. Otherwise scheduled stake uses the exact share for the threshold comparison and rounds the charge up to millionths.
- Small calendar, default order of start minutes: 0, 28, 12, 44, 4, 20, 36, 52, 8, 16, 24, 32, 40, 48, 56. A small window closes after five minutes or at the next UTC hour, whichever is first.
- Ordinary and priority bookings share one count per hour. A full ordinary hour rolls to the next free hour. A full priority hour or a full requested hour fails (`requested hour full`).
- Stake-weighted calendar: the hour holds at most 10% of online stake. The node is charged its share plus the growth reserve, capped at the hour's free capacity. Within the hour the gate picks the five-minute start with the least booked stake nearby (up to 40 minutes on each side, across hour boundaries). Ties take the earliest start.
- A future reservation is refundable on replacement or cancellation. Once opened, the hour stays charged even after cancellation, replacement or a switch to priority.
- Each native member has a gate box `m || address`. A Réti node has `m || permit key`. Each stores the reserved start and last charged UTC hour as two big-endian uint64 values. Each key can have one future reservation and one opened start per UTC hour across both calendars. Overlapping native lists must release the other reservation first. A charge in the current hour can require a later explicit hour. A reservation counts as "already booked" only until its start: once its window opens, the start becomes that hour's charge, and the same key can join a new booking for a later hour while its permit is still live. Capacity is never counted twice.
- Include marker boxes on booking, cancellation and level changes. For four or five native members the clients place the marker boxes on a `resources()void` call before the optional deposit and action in one atomic group. The call changes no state.
- The calendars limit starts, not outages. An upgrade can run past its window and unrelated downtime also takes stake offline. The gate gets no completion signal.

| Setting | Default | Allowed range | Method |
|---|---|---|---|
| Ordinary small starts per hour | 15 | 1-60 | `setPolicy(sequence, ordinary, maximum, threshold, basisPoints, rounds)` |
| Maximum small starts per hour, priority included | 20 | at least `ordinary` | `setPolicy` |
| Small-validator threshold | 10,000 millionths (1%) | 1-100,000 millionths | `setPolicy` |
| Growth reserve | 500 basis points (5%) | 0-10,000 | `setPolicy` |
| Hold length | 30,900 rounds | 1,300-216,000 | `setPolicy` |
| Stake-weighted hourly cap | 10% of online stake | fixed | - |
| Horizon | 24 hours | fixed | - |
| Booking expiry | at most 60,000 rounds ahead | fixed | - |

- Changes apply to new and replaced bookings. Existing starts and their charges stay counted.
- As a conservative operating range keep `ordinary` at 1–15, `maximum` between `ordinary` and 20, and `threshold` at 1–10,000 millionths. The contract allows an unbounded policy maximum within uint64 and a threshold as high as 10%. Review the combined exposure before raising either. The 10% hourly cap applies only to the stake-weighted calendar. Immediate windows consume no slots.
- Example of the growth reserve: a 6% validator normally reserves 6.30%. If its hour has only 6.10% free, it books 6.10%. The node must fit at its bare share first.

Change the policy. One vote restates all five values: copy the current ones from the gate's global state and change only what the majority agreed. Every supporting admin sends the same values. Read the current policy and the sequence first:

```sh
goal app read --global --app-id "$APP_ID" |
  jq '{sequence: .sequence.ui, ordinary: .ordinary.ui, hourLimit: .hourLimit.ui, threshold: .threshold.ui, growthBps: .growthBps.ui, holdRounds: .holdRounds.ui}'
```

Then, Linux or macOS, one call per voting admin (values shown are the defaults):

```sh
# ordinary, maximum, threshold, growth reserve in basis points, hold length in rounds
goal app method --app-id "$APP_ID" --box str:install.sh --from "$ADMIN" --fee 20000 \
  --method 'setPolicy(uint64,uint64,uint64,uint64,uint64,uint64)void' --arg "$SEQ" --arg 15 --arg 20 --arg 10000 --arg 500 --arg 30900
```

On a format 3 gate use `setSmallPolicy(uint64,uint64,uint64,uint64)void` (ordinary, maximum, threshold), `setGrowthReserve(uint64,uint64)void` and `setHoldRounds(uint64,uint64)void`.

Worked example: 100 separate native validators, each with 0.5% of online stake, all book the same release with default policy.

| Quantity | Value |
|---|---|
| Weight of each booking | 5,000 millionths, below the 10,000 threshold: small calendar |
| Ordinary hours filled | Six hours of 15 starts, a seventh with 10 |
| Stake starting in one full ordinary hour | 15 × 0.5% = 7.5% |
| With 5 priority bookings (only in the current hour) | 20 starts, 10% of stake |
| Stake-weighted calendar in the same hour | Up to another 10%, independently |
| Worst case at the default policy | 20 small validators slightly under 1% each (almost 20%) plus up to 10% from the stake-weighted calendar: almost 30% of online stake starting in one hour |

- Older gates that nodes still accept (v0.5.0 and v0.5.1) give small validators a short opening delay and no closing time. There, all 100 bookings could be open at once: 50% of online stake.
- Coordinate approvals and bookings in batches across validators. Give each batch time to regain sync before the next opens.

## Prepare and publish a release

Publishers never build algod. They describe official upstream files in a manifest: [algorand/go-algorand](https://github.com/algorand/go-algorand/releases) and, for Windows FUNC, [GalaxyPay/go-algo-win](https://github.com/GalaxyPay/go-algo-win/releases).

Tools on the publishing machine: `bash`, `jq`, `openssl`, `curl`, `tar`, `gpgv`; `dpkg-deb` for DEB, `rpm` for RPM, `git` for Homebrew, `gpg` when no `--keyring` is given.

### One command per version

`release-version.sh` builds the whole manifest of one version and one set. A pipeline and every admin run the same command and get the same digest.

| Set | Repository | Platforms | Proposal |
|---|---|---|---|
| `algorand` | `algorand/go-algorand` | 14 with `--tap`, else 12 (Homebrew skipped) | One |
| `func-windows` | `GalaxyPay/go-algo-win` | 1 (`windows-amd64-func`), usually published later | Its own |

1. Get a keyring with the Algorand release and RPM keys and a checkout of the Homebrew tap whose formula names this version. Linux or macOS:

   ```sh
   v=5.1.1
   mkdir -p "files/$v" catalog
   git clone https://github.com/algorandfoundation/homebrew-node.git tap   # or: git -C tap pull --ff-only
   git -C tap log --oneline -1 -- Formula/algorand.rb   # "Update Algorand version to $v"
   ```

   One files folder per version: `node.tar.gz` has the same name in every version.

   `ALGORAND_KEYRING` is the absolute path of a keyring with the Algorand keys you trust. It needs both keys: the release key signs the DEB and tarball `.sig` files, the RPM key signs the RPM `.sig` files. Check the fingerprints out of band; these URLs are only TLS. Linux or macOS:

   ```sh
   mkdir -p -m 700 keys
   curl -fsS -O https://releases.algorand.com/key.pub -O https://releases.algorand.com/rpm/rpm_algorand.pub
   gpg --homedir keys --batch --import key.pub rpm_algorand.pub
   gpg --homedir keys --fingerprint     # 611D E94A ... 4EA6 (release), 1393 C1B5 ... BA41 (RPM)
   gpg --homedir keys --batch --export > algorand.gpg
   ALGORAND_KEYRING=$PWD/algorand.gpg
   ```

2. Build the `algorand` set. `--download` fetches the missing files and their `.sig` into `files/$v` (1.74 GB for 5.1.1). Linux:

   ```sh
   ./release-version.sh "$v" --set algorand --files "files/$v" --output catalog \
     --keyring "$ALGORAND_KEYRING" --tap tap --download
   ```

3. When GalaxyPay has published the Windows FUNC build, build its set. Linux or macOS:

   ```sh
   ./release-version.sh "$v" --set func-windows --files "files/$v" --output catalog --download
   ```

4. Publish each `catalog/<manifest-sha256>.json` on every HTTPS mirror. Each set's `catalog/<manifest-sha256>.proposal.json` holds the proposal arguments.
5. Propose each manifest on-chain: [Propose a release](#propose-a-release).

What it does:

- Platform keys: the keys of `.platforms` in [release-sources.json](../release-sources.json) whose repository is the set, in byte order (`LC_ALL=C`). `-brew` keys only with `--tap`; otherwise one `skipped` line names them.
- File per key: `<files>/<first asset name>`; URL: the official asset URL. A `<name>.sig` next to it is added as the signature. DEB and RPM without `.sig` stop the build. An archive with `.sig` needs `--keyring`.
- `--download`: reads the official GitHub release record, downloads only missing or partial files (resumed), never rewrites a complete file, and fetches a `.sig` only when the record lists it. Every file must match the record's SHA-256; a file of another version under the same name stops the build: remove it.
- `--tap`: refused unless its `origin` is `https://github.com/algorandfoundation/homebrew-node.git`, `Formula/algorand.rb` is committed (the file equals `HEAD:Formula/algorand.rb`), `HEAD` is on `main` fetched from that URL by the command itself (one `git fetch`, as nodes do), and the committed formula's version, `url` and `sha256` match this version and the macOS file.
- `tap_commit` is the last commit that changed `Formula/algorand.rb`, not `HEAD`. Any checkout of `main` at or after it gives the same digest, until the formula changes again.
- It runs `release.sh` once per key, each run extending the previous one, in a private work directory. Runs share one private state directory (`NODEUP_RELEASE_STATE`): the `release.sh` runs read the release record once per set. `--download` reads it once more, so 2 calls per set with `--download` and 1 without. Unauthenticated GitHub API allows 60 calls per hour.
- `NODEUP_RELEASE_STATE` is internal to `release-version.sh`: one new private directory per run, never reused across releases. Records and keys cached there are not fetched again. `release.sh` refuses a directory that is not yours, is a link, or is group or world writable.
- It refuses an entry with another version, and more than 8 distinct `algod_sha256`.

Output (stdout), 5.1.1 shortened. `release.sh` prints its own two lines per key first; the summary starts at the `version` line:

```text
version 5.1.1
set algorand
platforms 14
manifest a5356787b01c22c8ff67c84913a1770e69831a02da43bb2911dc556bf4430027 b64:pTVnh7Ac...
algod 1a9bdb12... b64:GpvbEj/h... linux-arm64-archive,linux-arm64-deb,linux-arm64-func,linux-arm64-rpm
algod 9b45c6d6... b64:m0XG1n+Z... linux-amd64-archive,linux-amd64-deb,linux-amd64-func,linux-amd64-rpm
algod cdc9bcd8... b64:zcm82DbC... darwin-amd64-archive,darwin-amd64-brew,darwin-amd64-func,darwin-arm64-archive,darwin-arm64-brew,darwin-arm64-func
digests b64:GpvbEj/h...
deposit 63700
```

| Line | Use |
|---|---|
| `manifest` | Hex and base64 of the `byte[32]` manifest argument of `proposeRelease` and `approveRelease`. Quote the base64 with `jq -Rn` as in [Propose a release](#propose-a-release) step 2 before passing it to `goal` |
| `algod` | One per distinct daemon digest, sorted by hex, with its platform keys. One approval each |
| `digests` | Base64 of the `byte[]` digests argument of `proposeRelease`: the raw digests joined in that order. Quote it with `jq -Rn` too |
| `deposit` | microAlgo of the payment grouped before `proposeRelease` |

`<manifest-sha256>.proposal.json`: `version`, `major`, `minor`, `patch`, `set`, `manifest`, `digests` (hex list), `deposit`, `platforms`.

Same digest, same inputs:

- Same files, same `release-sources.json`, same formula commit (stored as `tap_commit` in the Homebrew entries). A tap checkout at or after it gives that commit; a later formula change gives another digest.
- The same `jq` output format: `release.sh` writes the manifest with `jq`'s default indentation. The recorded 5.1.1 digests were built with jq 1.7.1; jq 1.8.1 rebuilt the Windows manifest and re-prints both manifests byte for byte ([results](../tests/results/release-version-2026-12-10.md)). Another jq version may change the bytes.
- The command does not decide which formula is right: it checks that the committed formula names this version and file.

### One file at a time (manual)

The manual path, one platform key per run. It gives the same manifest as `release-version.sh` only if you run every key of the set in byte order (`LC_ALL=C`), pass each file's `.sig` when one exists (archive, FUNC and Homebrew too, with `--keyring`), and use one primary URL per file.

1. Download the upstream file and its `.sig` from the official release. Linux:

   ```sh
   v=5.1.1
   file=algorand_stable_linux-amd64_${v}.deb
   base=https://github.com/algorand/go-algorand/releases/download/v${v}-stable
   curl -fL -O "$base/$file" -O "$base/$file.sig"
   ```

2. Build the manifest. `release.sh` verifies the signature itself, checks every entry against the whitelist and the official GitHub release record, and writes `catalog/<manifest-sha256>.json`. `ALGORAND_KEYRING` is the absolute path of a keyring with the Algorand keys you trust; leave out `--keyring` to fetch the vendor key. Linux:

   ```sh
   ./release.sh "$file" --version "$v" --platform linux-amd64-deb \
     --url "$base/$file" --signature "$file.sig" --signature-url "$base/$file.sig" \
     --keyring "$ALGORAND_KEYRING" --output catalog
   ```

3. Add more platforms to the same manifest: download that platform's upstream file too, then pass `--extend` with the manifest written by the previous run (replace `<previous-digest>`). Linux:

   ```sh
   curl -fL -O "$base/node_stable_linux-amd64_${v}.tar.gz"
   ./release.sh "node_stable_linux-amd64_${v}.tar.gz" --version "$v" --platform linux-amd64-archive \
     --url "$base/node_stable_linux-amd64_${v}.tar.gz" --output catalog --extend catalog/<previous-digest>.json
   ```

4. Publish only the final file on every HTTPS mirror as `<manifest-sha256>.json`. Every byte, including the final newline, is part of its digest.
5. Propose it on-chain, or ask a seat or the automated attester to: [Propose a release](#propose-a-release).
6. Give the admins the last two output lines and the `algod_sha256` of every platform:

   ```text
   algod <64 hex> b64:<base64>
   manifest <64 hex> b64:<base64>
   ```

Rules:

- DEB and RPM need `--signature` and `--signature-url`. Without `--keyring`, the vendor key is fetched (DEB and RPM only). Archive, FUNC and Homebrew entries with a signature need `--keyring`.
- Homebrew needs `--formula /path/to/clean/homebrew-node/Formula/algorand.rb`, committed in its checkout. Generate RPM entries on a machine with `rpm`.
- `--url` and `--signature-url` can repeat. Allowed URLs: the GitHub asset URL `https://github.com/<repo>/releases/download/v<version>-stable/<file>`, or `https://releases.algorand.com/channel/.../<file>` with an allowed file name.
- With `--extend`, the printed `algod` line belongs to this run's file only. Read the other digests from the `algod_sha256` fields of the final manifest. Each distinct daemon digest needs its own approval; all can point at the same final manifest.
- Keep one version per manifest. A proposal names one version, and a node refuses its platform's entry if the `version` differs. `release.sh --extend` does not check this.
- A proposal lists 1 to 8 daemon digests. Keep the distinct `algod_sha256` values of one manifest at 8 or fewer.
- The manifest bytes depend on the order of `--extend` runs. `release-version.sh` uses byte order of the platform keys; run the keys in that order, with the same `.sig` files and URLs, to get its digest.
- Windows FUNC builds come later, from GalaxyPay. Build a separate manifest with only `windows-amd64-func` for the same version, and propose it on its own.
- Windows FUNC archives have no upstream detached signature. The approval vouches for their exact digest.

Manifest format (one entry shown):

```json
{"schema":1,"artifacts":{"linux-amd64-deb":{"version":"5.1.1","channel":"stable",
 "algod_sha256":"<hex>","sha256":"<hex>","urls":["https://github.com/..."],
 "package_version":"<from the package>","signature":{"sha256":"<hex>","urls":["https://github.com/..."]}}}}
```

| Field | Meaning |
|---|---|
| `version`, `channel` | Upstream `X.Y.Z`; always `stable` |
| `algod_sha256` | Digest of the `algod` executable inside the file: the on-chain target |
| `sha256`, `urls` | Digest of the whole file and its 1-8 HTTPS URLs |
| `package_version` | DEB and RPM only |
| `signature` | Digest and URLs of the detached signature |
| `formula_sha256`, `tap_commit` | Homebrew only: digest of the committed formula, and the last tap commit that changed it |

Platform keys are `<os>-<arch>-<format>`. The node accepts the 15 keys listed in [release-sources.json](../release-sources.json): `linux-{amd64,arm64}-{deb,rpm,archive,func}`, `darwin-{amd64,arm64}-{archive,func,brew}` and `windows-amd64-func`. WSL uses its Linux key. See [Release sources](REFERENCE.md#release-sources).

Mirror layout: each node fetches `<mirror>/<manifest-sha256>.json` from 1-8 mirrors in its profile and accepts a file only if its SHA-256 matches the name. The nup.run mirror is `https://nup.run/m`; its files live in the `m/` folder of the site repository, which refuses a file not named by its own SHA-256.

## Propose a release

A proposal is the only way to make a binary approvable. It puts the version, the daemon digests of one manifest, the release flags and a platform mask per digest on-chain. The older gate 781261064 has no `proposeRelease`.

```mermaid
flowchart LR
    M["Manifest on mirrors"] --> P["proposeRelease<br/>one seat or automated attester"]
    P --> B["Box p + manifest digest + flags:<br/>version, 1 to 8 digests,<br/>one platform mask each"]
    B --> V["approveRelease<br/>one majority vote per digest"]
    B --> E["Automated vouch:<br/>early bookings"]
    V --> N["Node: proposal version<br/>equals manifest version?"]
```

| Item | Rule |
|---|---|
| Method | `proposeRelease(uint64,uint64,uint64,byte[32],byte[],uint8,byte[])void`: major, minor, patch, manifest digest, digests, flags, masks |
| Caller | Any current seat (event marks automated = 0) or an address in an automated attester slot (automated = 1). Anyone else: `not a current admin` |
| Digests | The raw 32-byte `algod` digests, joined: 1 to 8 of them (32 to 256 bytes). Otherwise `expected 1 to 8 digests` |
| Flags | 0 to 7: bit 0 critical, bit 1 consensus upgrade, bit 2 binary-only ([Flags and platform masks](#flags-and-platform-masks)). Above 7: `invalid release flags`. Binary-only without critical, or from an automated attester: `binary-only needs a critical flag and an admin seat` |
| Masks | One 8-byte big-endian mask per distinct digest, same order. Each non-zero, none overlapping, exactly 8 bytes per digest. Otherwise `overlapping platform masks` |
| Once per manifest and flags | A second proposal for the same manifest digest and flags fails with `manifest already proposed`. Other flags are a new proposal |
| Deposit | The transaction directly before the call, in the same group: a payment from the caller to the gate account, no rekey or close, of exactly 2,500 + 400 × (58 + 40 × digests) microAlgo. A binary-only proposal adds 32,900 for each digest that has no early record yet. A wrong amount, payer, receiver, rekey or close fails with `missing permit storage deposit`. A call with no transaction before it, or with something other than a payment before it, fails on an assert without a message. Not refunded |
| Box name | ASCII `p`, the raw 32-byte manifest digest, the flags byte (34 bytes). The call must reference it. A binary-only proposal also references the early record `e` + digest of every digest |
| Box value | itob(major), itob(minor), itob(patch), the digests, then the masks: 24 + 40 × digests bytes |
| Event | `ReleaseProposed(sender, automated, major, minor, patch, manifest, digests, flags, masks)` |
| Lifetime | The current program never changes or deletes it (an executed [contract upgrade](#upgrade-the-contracts) could). Not tied to the sequence; touches no vote or hold |

| Digests | Deposit (microAlgo) | Binary-only, no early records yet |
|---|---|---|
| 1 | 41,700 | 74,600 |
| 2 | 57,700 | 123,500 |
| 4 | 89,700 | 221,300 |
| 8 | 153,700 | 416,900 |

What the proposal changes:

- Approval: `approveRelease` accepts only a target listed in the proposal of the same manifest and flags (`release not proposed`). One admin vote still approves one binary.
- Early path: an automated attester's vouch for a listed digest can open it early ([Early releases](#early-releases)). A binary-only proposal closes the early path of every digest it lists, for good.
- Nodes: a node reads the proposal before it installs. It refuses with `release proposal mismatch` unless the box value is 24 + 40n bytes with n from 1 to 8, the booked digest is in the list, and `major.minor.patch` equals the `version` of its platform's entry in the manifest ([Verification steps](REFERENCE.md#verification-steps)).
- Windows: GalaxyPay publishes the Windows FUNC build later. It gets its own manifest and its own proposal, for the same version.

A wrong proposal:

- The current program cannot change or delete it (only an executed [contract upgrade](#upgrade-the-contracts) could). Do not approve it. It makes nothing installable on its own, but an automated vouch can still open a listed binary early: a seat's concern or hold closes that ([Early releases](#early-releases)).
- Wrong flags: propose the same manifest with the right flags ([Correct the flags with a second bundle](#correct-the-flags-with-a-second-bundle)).
- A wrong version or digest takes its manifest digest for those flags. Publish a manifest with different bytes (for example another `--extend` order or URL list), and propose that one.

`release-version.sh` builds the manifest and proposal arguments for one version. The [automated service](../autoattest/README.md#release-tiers) can propose, vouch after settlement and raise concerns. Critical flags are version-specific. The separate keeper can book majority-approved releases for eligible validators. Neither key has an admin vote. Use the goal procedures below from an independently trusted checkout. The hosted governance page is for inspection only.

`release-version.sh` prints `manifest`, `digests`, `masks` and `deposit`, and writes them to `<manifest-sha256>.proposal.json`. Use them to cross-check, not instead of steps 1-2: steps 1-2 set the variables step 3 needs. Run them with `MANIFEST_FILE` set to the manifest `release-version.sh` wrote (`<output>/<manifest-sha256>.json`). `MANIFEST_B64`, the base64 strings inside `DIGESTS` and `MASKS`, and `DEPOSIT` must equal the `b64:` value of its `manifest` line, the `b64:` values of its `digests` and `masks` lines and its `deposit` line (a binary-only proposal adds the early-record rent of step 3).

1. Set the manifest file and read the version, the distinct daemon digests and their platform masks. Run it in the NodeUp source checkout, which has `release-sources.json`. Linux or macOS:

   ```sh
   MANIFEST_FILE=catalog/<manifest-sha256>.json
   VERSION=$(jq -er '[.artifacts[].version] | unique | if length == 1 then .[0] else error("mixed versions") end' "$MANIFEST_FILE")
   IFS=. read -r MAJOR MINOR PATCH <<< "$VERSION"
   DIGESTS_HEX=$(jq -er '[.artifacts[].algod_sha256] | unique | join("")' "$MANIFEST_FILE")
   MASKS_HEX=$(jq -er --slurpfile p release-sources.json '.artifacts | to_entries | group_by(.value.algod_sha256)[] |
     map($p[0].platform_index[.key] | pow(2; .)) | add' "$MANIFEST_FILE" | while read -r m; do printf '%016x' "$m"; done)
   COUNT=$(( ${#DIGESTS_HEX} / 64 ))
   echo "$VERSION, $COUNT digests, masks $MASKS_HEX"   # COUNT must be 1 to 8
   ```

2. Choose the flags and build the arguments, the box reference and the deposit. Linux or macOS:

   ```sh
   FLAGS=1          # 0 none, 1 critical, 2 consensus upgrade, 3 both; a seat's binary-only release: 5 or 7
   hex() { printf '%s' "$1" | sed 's/../\\x&/g'; }
   b64arg() { jq -Rn --arg x "$(printf "$(hex "$1")" | openssl base64 -A)" '$x'; }
   MANIFEST_B64=$(openssl dgst -sha256 -binary "$MANIFEST_FILE" | openssl base64 -A)
   MANIFEST=$(jq -Rn --arg x "$MANIFEST_B64" '$x')
   DIGESTS=$(b64arg "$DIGESTS_HEX")
   MASKS=$(b64arg "$MASKS_HEX")
   PROPOSAL_BOX=$({ printf p; printf '%s' "$MANIFEST_B64" | openssl base64 -A -d; printf "$(printf '\\%03o' "$FLAGS")"; } | openssl base64 -A)
   DEPOSIT=$(( 2500 + 400 * (58 + 40 * COUNT) ))
   ```

3. Binary-only only (`FLAGS` 5 or 7): reference every digest's early record and pay 32,900 for each one that does not exist. Linux or macOS:

   ```sh
   EXTRA=()
   for D in $(printf '%s' "$DIGESTS_HEX" | fold -w 64); do
     B=$({ printf e; printf "$(hex "$D")"; } | openssl base64 -A)
     EXTRA+=(--box "b64:$B")
     CODE=$(printf 'X-Algo-API-Token: %s\n' "$ALGOD_TOKEN" | curl -sS -o /dev/null -w '%{http_code}' --header @- \
       "$ALGOD_URL/v2/applications/$APP_ID/box?name=b64:$(jq -rn --arg b "$B" '$b|@uri')")
     if [ "$CODE" = 404 ]; then DEPOSIT=$((DEPOSIT + 32900)); fi
   done
   EXTRA+=(--access)
   ```

   For other flags set `EXTRA=()`. `--access` puts the references in the access list, which takes the proposal box and up to 8 early records.

4. Group the deposit payment directly before the call, sign and send. `PROPOSER` is a seat or automated attester address. Linux or macOS:

   ```sh
   GATE_ACCOUNT=$(goal app info --app-id "$APP_ID" | awk '/Application account:/{print $NF}')
   goal clerk send -f "$PROPOSER" -t "$GATE_ACCOUNT" -a "$DEPOSIT" --out propose-pay.txn
   goal app method --app-id "$APP_ID" --box str:install.sh --from "$PROPOSER" --box "b64:$PROPOSAL_BOX" "${EXTRA[@]}" --fee 4000 \
     --method 'proposeRelease(uint64,uint64,uint64,byte[32],byte[],uint8,byte[])void' \
     --arg "$MAJOR" --arg "$MINOR" --arg "$PATCH" --arg "$MANIFEST" --arg "$DIGESTS" --arg "$FLAGS" --arg "$MASKS" \
     --out propose-call.txn
   cat propose-pay.txn propose-call.txn > propose.txn
   goal clerk group -i propose.txn -o propose.grouped
   goal clerk sign -i propose.grouped -o propose.signed
   goal clerk rawsend --filename propose.signed
   ```

   - Allow for the digest comparisons and mask checks. An eight-digest binary-only proposal measured 1,735 opcodes and two budget calls. The example allows a margin for the caller’s position in the roster.
   - With a Falcon-1024 key, split and sign each part as in [Sign with Falcon-1024](#sign-with-falcon-1024).

5. Read the proposal back ([Check a release before you vote](#check-a-release-before-you-vote), step 11).

### Automated proposals

The [autoattest service](../autoattest/README.md) does steps 1, 2 and 4 for each new upstream release, so the version on-chain comes from the release tag, not from a person.

| Step | What it does |
|---|---|
| Find | Reads the latest stable `vX.Y.Z-stable` release of each set on GitHub (ETag reused) |
| Wait | For `algorand`, waits up to 6 hours for the Homebrew tap to name the version; then builds without the `-brew` keys |
| Build | `release-version.sh VERSION --set SET --download`, the same command admins run. The deb and rpm versions inside the signed packages must equal the tag; every `algorand` entry must carry its `.sig` |
| Publish | Copies the manifest to the mirror and fetches it back; no proposal unless the mirror serves the exact bytes |
| Propose | `[payment, proposeRelease]` built with `goal` as in step 4, with the platform masks from the build and the flags in `AUTOATTEST_FLAGS` (default 2), signed with `algokey` by a key in an automated attester slot (automated = 1) |
| Record | Reads the box back; records version, manifest and transaction id. A second pass does nothing. A send is noted as pending first, so a crash after the send does not lead to a second paid proposal of the same version |

- Automated attestations and keeper bookings are optional. [Admins approve each digest](#approve-a-release) independently.
- It refuses a version lower than one it already proposed, and reports, without recording, a different proposal already on the gate for the same manifest.
- Status: built and tested on a private ledger, including one real pass for 5.1.1 in its container ([results](../tests/results/autoattest-2026-12-10.md)). It runs for the mainnet gate, with one attester slot in use and `AUTOATTEST_FLAGS=auto`: it leaves out the consensus-upgrade flag only when it can prove that the release changes no protocol. Admins still check the flags themselves. The mirror `https://nup.run/m/<sha256>.json` serves its manifests, and `publish-s3.sh` uploads to it.

## Check a release before you vote

Recompute everything yourself. Do not rely on the publisher's output.

1. Download the manifest from a mirror and confirm `sha256sum <digest>.json` equals the proposed manifest digest and the file name.
2. Check every key in `.artifacts` is one of the 15 supported platform keys.
3. Check `channel` is `stable` and `version` is the release you intend to approve.
   - Check the flags. Critical only for a release that validators at level critical must take. Consensus upgrade whenever the release changes the protocol: read the upstream release notes and compare the consensus versions with the previous release. Binary-only only for a release whose source is not public ([Binary-only releases](#binary-only-releases)).
4. Check every URL is the official upstream asset (or release-channel) URL for that version and file.
5. Open `https://api.github.com/repos/<repo>/releases/tags/v<version>-stable`. Check the release is not a draft or prerelease and each asset's `digest` is `sha256:<sha256>` from the manifest.
6. Download each file, hash it, extract `algod` (`usr/bin/algod` in a DEB, `/usr/bin/algod` in an RPM, `bin/algod` or `bin/algod.exe` in a tarball) and hash it. It must equal `algod_sha256`.
7. For DEB and RPM, verify the `.sig` with the Algorand key and hash the `.sig` file. The approval also covers the package's maintainer scripts, which run as root during install: review them (`dpkg-deb -e FILE`, `rpm -qp --scripts FILE`) and compare them with the previous approved release.
8. For Homebrew, check `tap_commit` is on `main` of `algorandfoundation/homebrew-node` and `formula_sha256` matches `Formula/algorand.rb` at that commit.
9. Or rebuild the manifest with the same command: `release-version.sh VERSION --set SET --files DIR --output DIR --keyring "$ALGORAND_KEYRING" [--tap DIR] --download`, with the tap at or after the manifest's `tap_commit` ([One command per version](#one-command-per-version)). It does checks 2-7 and must print the same `manifest` line, and its `algod` and `digests` lines must match the proposal. A manual `release.sh` chain with the same files, URLs and key order gives the same result. You still do check 1 yourself, comparing its output file with the mirror copy byte for byte. For Homebrew, `release-version.sh` fetches `main` from `algorandfoundation/homebrew-node` itself and refuses a `HEAD` outside it; `tap_commit` is an ancestor of that `HEAD` and the formula is the committed one (check 8).
10. Decode the `b64:` values and compare with the hex digests. Linux or macOS:

    ```sh
    for v in "$TARGET_ARG" "$MANIFEST_ARG"; do
      printf '%s' "${v#b64:}" | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n'; echo
    done
    ```

11. Read the proposal for the manifest and flags and compare it with the manifest. Build `PROPOSAL_BOX` as in [Approve a release](#approve-a-release), step 2, with the `FLAGS` you expect. Linux or macOS:

    ```sh
    printf 'X-Algo-API-Token: %s\n' "$ALGOD_TOKEN" | curl -fsS --header @- \
      "$ALGOD_URL/v2/applications/$APP_ID/box?name=b64:$(jq -rn --arg b "$PROPOSAL_BOX" '$b|@uri')" |
      jq -er .value | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n' |
      { read -r p || true; n=$(( (${#p} - 48) / 80 ))
        printf '%d.%d.%d\n' "$((16#${p:0:16}))" "$((16#${p:16:16}))" "$((16#${p:32:16}))"
        for i in $(seq 0 $((n - 1))); do echo "${p:$((48 + 64 * i)):64} mask $((16#${p:$((48 + 64 * n + 16 * i)):16}))"; done; }
    ```

    - The first line is the proposed version. It must equal the `version` of every entry in the manifest.
    - Each later line is one proposed daemon digest in hex and its platform mask. Reject any repeated digest. The `algod_sha256` you vote for must be one of them.
    - Each mask must have exactly the bits of the manifest keys that carry that digest: bit `i` is `platform_index` value `i` in [release-sources.json](../release-sources.json). A missing bit keeps automatic bookings away from that platform; an extra bit offers the binary to a platform it was not built for, which the node then refuses by its manifest entry.
    - `curl` failing with `404` means no proposal with these flags: the approval would fail with `release not proposed`. Try the other flag values to find the proposals of this manifest.
    - A wrong proposal cannot be fixed or deleted. Do not approve its digests ([Propose a release](#propose-a-release)).

12. Vote with the `algod_sha256` of the platform you intend to enable, the final manifest digest and the flags. One vote approves one binary: repeat for each platform's digest at the next sequence.

## Sign with Falcon-1024

Admins, the guardian and delegates can sign with a native Falcon-1024 account or an account rekeyed to one. The gate checks the sender. Algod checks the signature. Gate calls must have no rekey.

1. Add `--out request.txn` to any `goal app method` command above. This writes the unsigned call instead of sending it.
2. Inspect it on the signing machine: network, sender, application ID, arguments, fee and validity. Linux or macOS:

   ```sh
   goal clerk inspect request.txn
   ```

3. Sign. Linux or macOS:

   ```sh
   algokey pq sign --keyfile "$F1_KEYFILE" --txfile request.txn --outfile request.signed
   ```

4. Submit and wait for confirmation. Linux or macOS:

   ```sh
   goal clerk rawsend --filename request.signed
   ```

- Set the fee before signing. A standalone Falcon transaction needs at least three minimum fees (3,000 microAlgo at a 1,000 microAlgo base fee). Gate calls that buy opcode budget need more: the tests use 20,000.
- A group (such as a first booking or a hold with its deposit payment): group it with `goal clerk group`, split it with `goal clerk split`, sign each part, then concatenate the signed parts in the original order. Tested in [tests/native-f1.sh](../tests/native-f1.sh).
- An Ed25519 key in a `goal` wallet signs with `goal clerk sign`.

### Sign for a rekeyed seat

A rekeyed account keeps its address, but another key signs for it. The gate checks only the address, so the seat keeps working. `goal app method` cannot sign for it: it accepts `-S` (`--signer`) and ignores it, and algod refuses the call with `should have been authorized by` (seen with goal 5.1.x). Sign in a separate step instead.

1. Set `SIGNER` as in the [quick start](#new-governor-quick-start), step 2. Add `--out request.txn` to the `goal app method` command.
2. Sign with that key and send. Linux or macOS:

   ```sh
   goal clerk inspect request.txn
   goal clerk sign -S "$SIGNER" -i request.txn -o request.signed
   goal clerk rawsend -f request.signed
   ```

These steps also work for a seat that is not rekeyed: `SIGNER` is then the seat's own address. If the signing key is a Falcon key, sign with `algokey pq sign` as above.

## Deploy a gate

The gate requires the pinned delegation registry, and its creation binds that registry to it. Do every step on the same network, and create the registry and the gate from the same account (`CREATOR`): the registry accepts `bind` only from an application created by its own creator. For a gate on a pre-minted app ID, see [Deploy the gate on a pre-minted app ID](#deploy-the-gate-on-a-pre-minted-app-id).

```mermaid
flowchart LR
    R["1. Create the registry<br/>gate = 0, format = 1"] --> F["2. Fund the registry account"]
    F --> G["4. Create the gate<br/>checks the registry hash"]
    G -->|"inner call: bind"| B["Registry gate = gate ID<br/>(once, for good)"]
    G --> P["5. Fund the gate, 6. publish"]
```

- Run every step from the source checkout of the release. The commands use relative `contract/` paths.
- Use a machine whose `goal` reaches the target network: `ALGORAND_DATA` set, or add `-d DIR` to each `goal` command.
- Set `CREATOR` to an address in that `goal` wallet.
- `goal` assembles the `.teal` files. Before step 1, check that it assembles the pinned registry, or step 4 fails with `unrecognized delegation registry`. The digest that `openssl` prints must equal the pin that `jq` prints. Linux or macOS:

  ```sh
  goal clerk compile -o registry.bin contract/delegation/approval.teal
  openssl dgst -sha256 -r registry.bin
  jq -r '."approval-program"' lib/delegation-pins.json
  ```

1. Create the delegation registry. Linux or macOS:

   ```sh
   goal app create --creator "$CREATOR" --approval-prog contract/delegation/approval.teal \
     --clear-prog contract/delegation/clear.teal --global-ints 3 --global-byteslices 0 \
     --local-ints 0 --local-byteslices 0 --extra-pages 1
   ```

   Other sizes fail with `invalid schema`. The creator's minimum balance rises by 285,500 microAlgo (100,000 for the application, 100,000 for the extra page, 28,500 per integer).

2. Set `DELEGATION_REGISTRY` to the new ID and fund its account with the base minimum. Linux or macOS:

   ```sh
   REGISTRY_ACCOUNT=$(goal app info --app-id "$DELEGATION_REGISTRY" | awk '/Application account:/{print $NF}')
   goal clerk send -f "$CREATOR" -t "$REGISTRY_ACCOUNT" -a 100000
   ```

3. Set the parameters. Check every address and who controls its key. Linux or macOS:

   ```sh
   ADMINS='["ADDRESS1","ADDRESS2","ADDRESS3"]'   # 3, 5, 7, 9 or 11 distinct, nonzero
   GUARDIAN=ADDRESS                             # nonzero
   RETI_REGISTRY=2714516089                     # required on mainnet; elsewhere the Réti registry ID, or 0 to disable Réti
   WAIT=900                                     # initial 15-minute wait, raise to 259200 by majority
   ```

4. Create the gate. Linux or macOS:

   ```sh
   goal app method --create --from "$CREATOR" --method 'create(address[],address,uint64,uint64,uint64)void' \
     --arg "$ADMINS" --arg "$(jq -Rn --arg a "$GUARDIAN" '$a')" --arg "$RETI_REGISTRY" \
     --arg "$DELEGATION_REGISTRY" --arg "$WAIT" --foreign-app "$DELEGATION_REGISTRY" \
     --approval-prog contract/approval.teal --clear-prog contract/clear.teal \
     --extra-pages 4 --global-ints 17 --global-byteslices 44 --local-ints 0 --local-byteslices 0 --fee 20000 --box str:install.sh
   ```

   - Set `APP_ID` to the ID in the line `Created app with app index`.
   - The box reference gives the write budget for the 363 program bytes above 8,192 (`write budget exceeded` without it).
   - The creator's minimum balance rises by 100,000 microAlgo for the application and per extra page (5 in all), 28,500 per integer and 50,000 per byte slice: 3,184,500 microAlgo for this gate (4 extra pages, 17 integers, 44 byte slices).
   - The fee also pays the inner `bind` call to the registry.
   - Check the binding as in *Check a deployed gate* below: the registry's `gate` must equal `APP_ID`.

5. Fund the gate account with **at least 10 ALGO** before the first proposal, deposit or approval. Keep this [base reserve](#gate-account-reserve) separate in your accounting from delegate prepayments. An unfunded gate refuses the first deposit payment (`below min 100000`). Run these commands on Linux or macOS.

   ```sh
   GATE_ACCOUNT=$(goal app info --app-id "$APP_ID" | awk '/Application account:/{print $NF}')
   AMOUNT=10000000
   goal clerk send -f "$CREATOR" -t "$GATE_ACCOUNT" -a "$AMOUNT"
   ```

6. Publish the application ID, the creator address, the manifest mirror URL, the network (genesis hash) and the waiting time. The installers take the first three as `--app-id`, `--creator` and `--mirror` ([Installer options](REFERENCE.md#installer-options)) and read the genesis hash from the local node. `updater.sh configure` takes it as `--genesis-hash`.

- `goal` shows a refusal as `logic eval error: assert failed pc=N. Details: app=ID, pc=N`, not as the texts below.
- For the gate (`ID` is the new or the gate's ID), look `N` up in the ARC-56 file: `jq --argjson pc N '.sourceInfo.approval.sourceInfo[] | select(.pc|index($pc)) | .errorMessage' contract/Updater.arc56.json`.
- For the registry, take the entry `Details: app=ID, pc=N` whose `ID` is `DELEGATION_REGISTRY`. Inside the gate's `create` it is the first of two. Set `N` to its pc, and print the refusing TEAL line from the source checkout. The last line reads `assert // <error text>`. Linux or macOS:

  ```sh
  N=157
  goal clerk compile -m -o registry.bin contract/delegation/approval.teal
  python3 - "$N" <<'PY'
  import importlib.util, json, sys
  spec = importlib.util.spec_from_file_location("avm", "tests/avm-refusal.py")
  avm = importlib.util.module_from_spec(spec); spec.loader.exec_module(avm)
  line = avm.source_line(json.load(open("registry.bin.map"))["mappings"], int(sys.argv[1]))
  print(open("contract/delegation/approval.teal").read().splitlines()[line].strip())
  PY
  ```

  - `N=157` prints `assert // still waiting`: a registry upgrade sent before its ready time.
  - [tests/avm-refusal.py](../tests/avm-refusal.py) does the same mapping for the tests.

| `create` error | Cause |
|---|---|
| `zero guardian` | `GUARDIAN` is the zero address |
| `expected 3 to 11 odd seats` | `ADMINS` does not hold 3, 5, 7, 9 or 11 addresses |
| `duplicate admin` | An address appears twice in `ADMINS` |
| `zero admin` | `ADMINS` contains the zero address |
| `upgrade wait below 15 minutes` | `WAIT` below 900 |
| `upgrade wait above 1 year` | `WAIT` above 31,536,000. A larger wait could overflow the ready time and end upgrades unseen |
| `unrecognized delegation registry` | `DELEGATION_REGISTRY` is 0, or the registry's approval SHA-256 is not the `approval-program` pin of [lib/delegation-pins.json](../lib/delegation-pins.json), or its clear program is not `clear-state-program` |
| `registry already bound` | Another gate of the same creator bound this registry first, or the registry was created for another app ID. Create a new registry |
| `bind is called by a gate of the same creator` | The gate's creator is not the registry's creator. Create both from the same account |
| `wrong mainnet registry` | Another Réti ID on mainnet |
| `invalid schema` | Other state sizes (format 5 needs 17 integers and 44 byte slices), or other than 4 extra pages. With fewer extra pages the node refuses first with `approval program too long` |

- A registry created without arguments accepts `bind` once, from an application whose creator is the registry's creator. A registry created with one 8-byte argument (an app ID) accepts it only from that application ([pre-minted app ID](#deploy-the-gate-on-a-pre-minted-app-id)). It cannot pin the gate's program, because the gate pins the registry and not the other way round. NodeUp therefore checks both directions: the gate's `delegation` names the registry, and the registry's `gate` names the gate (`delegation registry is bound to another gate`).
- Grants name the gate's application ID. A new gate needs new grants from every validator. An upgrade of an existing gate keeps them.
- Pins in [lib/contract-pins.json](../lib/contract-pins.json):
  - `approval-program` is the format 5 program built from this checkout. NodeUp from this source accepts it, and any program an upgrade puts in its place, only by its `format` ([Interface number](#interface-number)).
  - `v0.5.2-approval-program` is the immutable program on testnet gate 781261064. `fixed-reserve-calendar-approval-program`, `v0.5.1-approval-program` and `v0.5.0-approval-program` are older immutable programs. A gate with one of these pins keeps its rules for good and must also match `clear-state-program`.
  - The immutable program with proposals that preceded the upgradable one was never deployed and has no pin.
  - NodeUp 0.5.6 and older refuse every upgradable gate. 0.5.7 was never released ([Interface number](#interface-number)). Gate 781362887 launched with 0.5.8. Grants for 781261064 do not carry over.
- The `--fee 20000` was tested on a private ledger at a 1,000 microAlgo base fee. Simulate on the target network.
- Check a deployed gate. Save the application first ([Voting](#voting), step 1). `.params.creator` must be the published creator. Then hash the approval program. Linux or macOS:

  ```sh
  jq -er '.params.creator' app.json
  jq -er '.params."approval-program"' app.json | openssl base64 -A -d | openssl dgst -sha256
  jq -er '.params."clear-state-program"' app.json | openssl base64 -A -d | openssl dgst -sha256
  jq -r '.params."global-state"[] | select(.key=="Zm9ybWF0" or .key=="d2FpdA==" or .key=="ZXBvY2g=" or .key=="cmVub3VuY2Vk") |
    "\(.key|@base64d) \(.value.uint)"' app.json
  ```

  Read the registry the gate names. `gate` must equal `APP_ID` and the registry's `format` must be 1. Linux or macOS:

  ```sh
  REGISTRY=$(jq -er '.params."global-state"[] | select(.key=="ZGVsZWdhdGlvbg==") | .value.uint' app.json)
  printf 'X-Algo-API-Token: %s\n' "$ALGOD_TOKEN" | curl -fsS --header @- "$ALGOD_URL/v2/applications/$REGISTRY" > registry.json
  jq -r '.params."global-state"[] | select(.key=="Z2F0ZQ==" or .key=="Zm9ybWF0") | "\(.key|@base64d) \(.value.uint)"' registry.json
  ```

  - Approval SHA-256 equal to a legacy pin (`v0.5.2-approval-program` or older): the clear-state SHA-256 must equal `clear-state-program`. No upgrade keys exist.
  - Any other approval SHA-256: the gate must report `format` 2 or 3 and its registry's `gate` must be this gate. At creation compare both programs with the pins in the deployment's source release. For the original 781362887 deployment use the [v0.5.8 build](../tests/results/contract-provenance-2026-12-12.md). After an upgrade compare each program hash with the approved one ([Upgrade the contracts](#upgrade-the-contracts)). Linux or macOS: `jq -er '.params."approval-program"' app.json | openssl base64 -A -d > gate.bin && contract/program-hash.sh gate.bin`.

## Deploy the gate on a pre-minted app ID

The [app-ID minter](../contract/minter/README.md) puts a placeholder on a chosen app ID. For mainnet that is **3814814814**, created by the minter account `BYWHDDCKY5QTP3ZAKF4LIHICZXOP5LR6FBLDUJ4NQG6BQZZYITWVGSEKVA` (minter app 3813849450). Only the placeholder key `UYRVEJNBLI2GLANKZGIC43FTAYK2T5PMR5BGI3KNBNAE43W3WIZGLXNNY4` may update the placeholder, and nobody may delete it. The gate's `create` never runs on such an ID, so the gate is installed by one atomic group from the placeholder key:

```mermaid
flowchart LR
    R["1. Create and fund the registry<br/>named for APP_ID"] --> F["2. Fund the key"]
    F --> G["3-4. One group from KEY:<br/>update to the gate, then setup"]
    G -->|"inner call: bind"| B["Registry gate = APP_ID"]
    G --> P["5. Fund the gate, 6. check, 7. publish"]
```

- `setup` takes the same arguments and makes the same checks as `create`: the roster, the guardian, the wait, the Réti registry (2714516089 on mainnet), the pinned delegation registry, and the sizes now in force (4 extra pages, 17 integers, 44 byte slices, no local state).
- `setup` runs only right after an UpdateApplication of the same app in the same group, from the same sender, and only while the gate has no `format`. On the placeholder only the key can send that update, so nobody else can set the gate up first, and an observer cannot change the signed group. An initialized gate refuses `setup` for good (`gate already set up`), also after an approved `upgrade()` in the same group.
- A refused group changes nothing: the placeholder stays and the group can be sent again.
- **Never send the update alone.** An update without `setup` in its group leaves a gate without admins that nobody can set up or update: the ID is lost. Build one group, simulate it, then send it (steps 3 and 4).
- The registry is named for `APP_ID` at its creation and accepts `bind` only from that application. Any account can create it. A gate created by the minter cannot bind a registry of the [ordinary kind](#deploy-a-gate) (`bind is called by a gate of the same creator`).
- The key becomes the gate's size sponsor: its minimum balance rises by 3,084,500 microAlgo for the 4 extra pages, 17 integers and 44 byte slices. It stays there until a later update that sets sizes (any nonzero sizes, also the same ones) moves the sponsorship to that update's sender. The minter account pays nothing more.

Run the steps from the source checkout of the release, with `goal` on the target network. `KEY` and `FUNDER` must be addresses in the `goal` wallet that signs (`goal account list`). The private-ledger test [tests/golden-gate.sh](../tests/golden-gate.sh) runs the blocks marked `# docs-test`.

0. Set the parameters and check the placeholder and the programs. The approval SHA-256 of the placeholder on 3814814814 is `f0f51c25520e2c4d6152e51092607d39b7158ffaccd29778fc8ca3d5e4fce78f` (contract/minter/placeholder.teal.in with that ID and key). Linux or macOS:

   ```sh
   APP_ID=3814814814
   KEY=UYRVEJNBLI2GLANKZGIC43FTAYK2T5PMR5BGI3KNBNAE43W3WIZGLXNNY4   # the placeholder key, in the goal wallet
   FUNDER=ADDRESS                               # pays the registry and the gate account
   ADMINS='["ADDRESS1","ADDRESS2","ADDRESS3"]'   # 3, 5, 7, 9 or 11 distinct, nonzero
   GUARDIAN=ADDRESS                             # nonzero
   RETI_REGISTRY=2714516089                     # required on mainnet
   WAIT=900                                     # initial 15-minute wait, raise to 259200 by majority
   goal app info --app-id "$APP_ID"
   goal clerk compile -o registry.bin contract/delegation/approval.teal && openssl dgst -sha256 -r registry.bin
   jq -r '."approval-program"' lib/delegation-pins.json
   goal clerk compile -o gate.bin contract/approval.teal && openssl dgst -sha256 -r gate.bin
   jq -r '."approval-program"' lib/contract-pins.json
   ```

   `goal app info` must show the minter account as `Creator`; each digest must equal the pin printed after it.

1. Create the delegation registry named for the gate (one 8-byte argument) and fund its account with the base minimum. Linux or macOS:

   ```sh
   # docs-test
   DELEGATION_REGISTRY=$(goal app create --creator "$FUNDER" --approval-prog contract/delegation/approval.teal \
     --clear-prog contract/delegation/clear.teal --global-ints 3 --global-byteslices 0 \
     --local-ints 0 --local-byteslices 0 --extra-pages 1 --app-arg "int:$APP_ID" |
     awk '/Created app with app index/{print $NF}')
   echo "DELEGATION_REGISTRY=$DELEGATION_REGISTRY"
   REGISTRY_ACCOUNT=$(goal app info --app-id "$DELEGATION_REGISTRY" | awk '/Application account:/{print $NF}')
   goal clerk send -f "$FUNDER" -t "$REGISTRY_ACCOUNT" -a 100000
   ```

   The registry's `gate` already reads `APP_ID`; NodeUp also needs the gate's `delegation` to name the registry, which step 4 sets.

2. Fund the key for the sizes and the fees: at least 3,106,500 microAlgo spendable (3,084,500 for the sizes, 22,000 for the fees). An empty key also needs its 100,000 base minimum: 3,206,500 in all. The command sends 3.3 ALGO. Linux or macOS:

   ```sh
   # docs-test
   goal clerk send -f "$FUNDER" -t "$KEY" -a 3300000
   ```

3. Build the group: the update to the gate program with its sizes, then `setup`, both from the key. Both name a box (`--box str:install.sh`): the program is 363 bytes above 8,192 (approval and clear together). Linux or macOS:

   ```sh
   # docs-test
   goal app update --app-id "$APP_ID" --from "$KEY" --approval-prog contract/approval.teal \
     --clear-prog contract/clear.teal --extra-pages 4 --global-ints 17 --global-byteslices 44 \
     --box str:install.sh --fee 2000 -o update.tx
   goal app method --app-id "$APP_ID" --from "$KEY" --method 'setup(address[],address,uint64,uint64,uint64)void' \
     --arg "$ADMINS" --arg "$(jq -Rn --arg a "$GUARDIAN" '$a')" --arg "$RETI_REGISTRY" \
     --arg "$DELEGATION_REGISTRY" --arg "$WAIT" --foreign-app "$DELEGATION_REGISTRY" \
     --box str:install.sh --fee 20000 -o setup.tx
   cat update.tx setup.tx > adopt.tx
   goal clerk group -i adopt.tx -o adopt.gtx
   goal clerk sign -i adopt.gtx -o adopt.stx
   ```

   On an offline signer, copy `adopt.gtx` there, sign it with the key, and bring `adopt.stx` back.

4. Simulate the signed group; it must print `true`. Then send it, once. Linux or macOS:

   ```sh
   # docs-test
   goal clerk simulate -t adopt.stx | jq -e '."txn-groups"[0]."failure-message" == null'
   goal clerk rawsend -f adopt.stx
   ```

   On a refusal nothing changes: read the error as in [Deploy a gate](#deploy-a-gate) and the table below, fix the cause, rebuild the group from step 3.

5. Fund the gate account with **at least 10 ALGO** ([base reserve](#gate-account-reserve)). Linux or macOS:

   ```sh
   # docs-test
   GATE_ACCOUNT=$(goal app info --app-id "$APP_ID" | awk '/Application account:/{print $NF}')
   goal clerk send -f "$FUNDER" -t "$GATE_ACCOUNT" -a 10000000
   ```

6. Check the gate as in *Check a deployed gate* ([Deploy a gate](#deploy-a-gate)): the approval SHA-256 equals the `approval-program` pin, `format` 5, `wait` as set, `delegation` = `DELEGATION_REGISTRY`, and the registry's `gate` = `APP_ID`. `.params.creator` stays the minter account.

7. Publish the application ID, **the minter account as the creator** (`BYWHDDCKY5QTP3ZAKF4LIHICZXOP5LR6FBLDUJ4NQG6BQZZYITWVGSEKVA` for 3814814814), the manifest mirror URL, the network and the waiting time. The installers take them as `--app-id`, `--creator` and `--mirror`.

| `setup` error | Cause |
|---|---|
| (placeholder refusal, `rejected by logic` without an error text) | The update is not from the key, or `setup` was sent to the placeholder before its update |
| `setup must follow the update` | `setup` is not right after the update of this app in the same group (another transaction in between, the update in another group, or another app's update), or the two senders differ |
| `gate already set up` | The gate has a `format`: it was created with `create` or already set up |
| `invalid schema` | The update's sizes are not 4 extra pages, 17 integers and 44 byte slices |
| `bind is called by a gate of the same creator` | The registry was created without the gate's ID. Create one with `--app-arg "int:$APP_ID"` |
| `registry already bound` | The registry was created for another app ID, or another gate bound it |
| Others | As for [`create`](#deploy-a-gate) |

Costs on mainnet at the 1,000 microAlgo minimum fee:

| Item | Amount (microAlgo) | Who pays |
|---|---|---|
| Registry creation minimum (3 integers, 1 extra page) and its fee | 285,500 + 1,000 | `FUNDER` (the registry's creator) |
| Registry account base minimum | 100,000 | `FUNDER` |
| Gate sizes (4 extra pages, 17 integers, 44 byte slices), held while the key is the size sponsor | 3,084,500 | The key |
| Update fee (program size surcharge included) and `setup` fee (inner `bind` and budget calls) | 2,000 + 20,000 | The key |
| Gate account reserve | 10,000,000 or more | `FUNDER` |
| The placeholder's 100,000 application base | Already paid at the mint | The minter account |

## Costs and funding

Box minimum balance is 2,500 + 400 × (name bytes + value bytes) microAlgo.

| Item | Size | Amount (microAlgo) | Who pays |
|---|---|---|---|
| Gate account base minimum | - | 100,000 | Gate funder |
| Release box, each | 33 + 97 bytes (781261064 uses 33 + 64) | 54,500 (3,488,000 for all 64). Gate 781261064 uses 41,300 | Gate funder |
| Calendar box, once, at the first scheduled booking | 8 + 3,200 bytes | 1,285,700 | Gate funder |
| Format 4 native node, booking or `setLevel` with no receipt | Booking 33 + 201 + 32 × accounts, receipt 34 + 56, marker 33 + 16 per member | 169,500 for one account, +34,900 per additional account. A cancel returns 147,400 (+12,800 per additional account) to the payer | Delegate (B) |
| Format 4 Réti node, booking or `setLevel` with no receipt | Booking 17 + 289, receipt 18 + 56, marker 18 + 16 | 173,100. A cancel returns 157,000 to the payer | Delegate (B) |
| Format 3 native node, first booking or first `setLevel` | Booking 33 + 201 + 32 × accounts, receipt 34 + 16, marker 33 + 16 per member | 153,500 for one account, +34,900 per additional account | Delegate (B) |
| Format 3 Réti node, first booking or first `setLevel` | Booking 17 + 289, receipt 18 + 16, marker 18 + 16 | 157,100 | Delegate (B) |
| Format 2, first booking or first `setLevel` | Same permit and receipt as format 3, no markers | Native 131,400 for one account, +12,800 per additional account. Réti 141,000 | Delegate (B) |
| Older testnet gate 781261064 (0.5.2), booking box | Native 33 + 200 + 32 × accounts, Réti 17 + 288 | 108,500 for one account, Réti 124,500 | Delegate (B), at the first booking. Receipts (22,500 native, 16,100 Réti) are paid by the gate funder |
| Level record, at the first `setLevel` | Native 34 + 99 + 32 × accounts, Réti 18 + 131 | Native 2,500 + 400 × (133 + 32 × accounts): 68,500 for one account. Réti 62,100 | Delegate (B), in a payment right before `setLevel`, together with the booking box and receipt when the node never booked. Never refunded |
| Early record, one per binary | 33 + 43 bytes | 32,900 | Whoever creates it: the first vouch, a concern, a hold or a binary-only proposal. The gate account when a `removeRelease` creates it |
| Hold table, first hold on a digest | 33 + 40 bytes | 31,700 | The holding admin, in a payment right before the hold |
| Each later hold on the same digest | 40 more bytes | 16,000 | The holding admin, in a payment right before the hold |
| Release proposal, one per manifest and flags | 34 + 24 + 40 × digests bytes | 2,500 + 400 × (58 + 40 × digests): 41,700 for one digest, 89,700 for four, 153,700 for eight. Binary-only: + 32,900 per new early record | The proposer (seat or automated attester), in a payment right before the proposal |
| Transaction fees, including inner calls | - | Caller pays. Tests use 20,000 for create and votes. The booking generator sets 257 minimum fees for a booking call, the level generator 20. A `bookAuto` pays one minimum fee per outer and inner call, measured at 2,000 to 14,000 ([costs measured](#measured-calls)) | Each signer |
| Gate creation minimum | Schema 17 numbers, 44 byte slices, 4 extra pages | 3,184,500 (100,000 per page, 28,500 per number, 50,000 per byte slice) | Creator |
| Bootstrap boxes `install.sh`, `install.ps1`, `nup-local.html` | 10 + script, 11 + script, 14 + 64 bytes | 2,500 + 400 × (name + value) each: about 0.4 ALGO per 1,000-byte script, 33,700 for the hash | The gate account, at the deciding `setBootstrap` vote. Fund it first. A new decision replaces the boxes and frees the old rent |
| Registry creation minimum | 3 numbers, 1 extra page | 285,500 | Creator |
| Upgrade with new sizes | The approved extra pages and global schema | 100,000 per extra page, 28,500 per number, 50,000 per byte slice: 3,013,000 for 3 extra pages, 18 numbers, 44 byte slices | The sender of the update, which becomes the size sponsor. The previous sponsor's minimum (the creator's, or the sender's of the last update that changed sizes) falls by the same items at the old sizes (2,984,500 for this gate). The creator keeps the 100,000 application base |
| Carrying out an upgrade | - | Fee 1,037 for a format 5 program (measured: 1,000 is refused, `less than 1.037mA`; the size surcharge on 363 bytes above 8,192). Format 4 and older programs: 1,000. Tests use 2,000. `upgrade()` uses 468 of 700 opcodes (format 5), the registry upgrade 399 | Anyone |

- With 10 approved releases and the calendar allocated, the gate uses 1,930,700 microAlgo of its base reserve before any app-funded early records.
- The gate does not check who funds it. Who keeps the gate account topped up is defined by the deployment.
- Format 4 sends one thing from the gate account: the [rent refund](#rent-refund) of a cancel, to the account that paid that rent. Nothing else is refunded: not a lower level, a decline or level 0, not marker rent, and not a cancel's rent when a level record keeps it prepaid. A program installed by an upgrade could send more. A deleted box frees minimum balance for later boxes. Formats 2 and 3 never send anything and keep the receipt after a cancel, so later bookings need no new deposit. On the older gate 781261064 the next booking pays again.
- A hold deposit covers exactly the minimum balance its hold table entry adds. Hold tables are never deleted, so the deposits stay in the gate account: up to 527,700 microAlgo per held digest (32 entries).
- A proposal deposit covers exactly its box. Proposals are never deleted, so the deposit stays in the gate account.
- The automated attester is a funded account: keep its minimum balance plus the deposits and fees of the proposals it will send.

### Gate account reserve

Fund a new gate with at least **10 ALGO (10,000,000 microAlgo)** from the deployment budget. The peak minimum balance for the account, calendar, 64 release slots and permanent early records funded by the gate is

```text
100,000 + 1,285,700 + 64 × 54,500 + K × 32,900 = 4,873,700 + K × 32,900 microAlgo
```

Count one in `K` whenever `removeRelease` creates a new early record for a digest that lacked one. Removing an approval frees 54,500 microAlgo, but the next approval can reuse that slot. The early record stays. Keep the base funding at or above `max(10,000,000, 4,873,700 + K × 32,900 + 5,000,000)` microAlgo to preserve a 5 ALGO margin even at full capacity. At 64 approvals, top up before the fourth such removal if you started with exactly 10 ALGO.

Prepaid rent from `setLevel` joins the same balance. A receipt can outlive a booking, so later booking and marker writes may consume funds that look free today. Track these commitments separately.

| What | Amount (microAlgo) |
|---|---|
| Each approved release box | 54,500 |
| The early record that a `removeRelease` creates, when the binary had none | 32,900 |
| The calendar box, at the first scheduled booking | 1,285,700 |
| The booking box of a node that has a receipt but no booking box, when it is booked again (manual or automatic) | 108,900 for a native node with one account, + 12,800 per extra account. Réti: 124,900 |
| Prepaid markers still to be written, including those for upgraded format 2 receipts | 22,100 per native account or 16,100 per Réti node |

[Autoattest](../autoattest/README.md) checks `amount - min-balance` on each pass and each keeper run. Below 5,000,000 microAlgo, `health` fails with `gate-low-reserve`. Check `status` for the application ID, round and free balance. This alert measures the raw balance. It cannot detect a shortfall hidden by unused prepayments. Check the funding formula and future commitments before approving more releases.

Linux or macOS, with `goal` on `PATH` for the account address:

```sh
GATE_ACCOUNT=$(goal app info --app-id "$APP_ID" | awk '/Application account:/{print $NF}')
printf 'X-Algo-API-Token: %s\n' "$ALGOD_TOKEN" | curl -fsS --header @- "$ALGOD_URL/v2/accounts/$GATE_ACCOUNT?exclude=all" |
  jq -r '"spendable \(.amount - ."min-balance") microAlgo"'
printf 'X-Algo-API-Token: %s\n' "$ALGOD_TOKEN" | curl -fsS --header @- "$ALGOD_URL/v2/applications/$APP_ID/boxes" |
  jq -r '.boxes[].name' | while read -r b; do printf '%s' "$b" | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n'; echo; done |
  awk '{has[$0]=1; if (substr($0,1,2)=="62") r[substr($0,3)]=1}
    END {for (k in r) if (!has[k]) { if (substr(k,1,2)=="6e") n++; else m++ }
      printf "receipts without a booking box: %d native, %d Reti; their booking boxes at one account each: %d microAlgo\n", n, m, n*108900+m*124900}'
```

- The second line estimates only one native account per receipt. Include all pages of boxes, extra native accounts and unwritten markers. From `spendable`, subtract these future booking costs, 54,500 per unfilled release slot, 1,285,700 if the calendar is absent and 32,900 per future app-funded early record. Top up if less than 5,000,000 microAlgo remains.
- Every `setLevel` of a node that never booked adds a receipt without a booking box. So does every decline or lowered level, and on formats 2 and 3 every cancel. On format 4 a cancel deletes the receipt and refunds its rent, unless a level record keeps it; old 16-byte receipts from an upgraded gate go on their next cancel.
- Validator costs (grant, revoke, booking) are in [What it costs](USER-GUIDE.md#what-it-costs).

### Measured calls

These format 3 measurements vary with the search for a free start. They come from private-ledger simulations in [tests/tiers.sh](../tests/tiers.sh) and [tests/governor-limits.sh](../tests/governor-limits.sh). Allow 1,000 microAlgo per transaction and per inner call, including any deposit payment and grouped resource call.

| Call | Opcodes used (available) | Inner calls | Fee needed | Box references (all references) |
|---|---|---|---|---|
| `setLevel`, native, 1 account, new level record | 540 (1,400) | 1 | 2,000 + 1,000 | 6 (8) |
| `setLevel`, Réti node, new level record | 837 (2,800) | 3 | 4,000 + 1,000 | 7 (10) |
| `bookAuto`, native, 1 account, small validator | 746 (1,400) | 1 | 2,000 | 7 (9) |
| `bookAuto`, native, 1 account, 6% of online stake | 9,157 (9,800) | 13 | 14,000 | 7 (9) |
| `bookAuto`, native, 5 accounts, grouped | 2,104 (4,900) | 5 | 6,000 + 1,000 | 15 (21) |
| `bookAuto`, Réti node, one pool | 1,048 (2,800) | 3 | 4,000 | 8 (11) |
| Early `bookNative`, 1 account, small validator | 1,203 (2,100) | 2 | 3,000 + 1,000 | 7 |
| Early `bookNative`, 1 account, 6% of online stake | 10,463 (11,200) | 15 | 16,000 + 1,000 | 7 |
| Normal `bookNative`, 1 account, 6% of online stake | 10,354 (11,200) | 15 | 16,000 + 1,000 | 6 |
| Binary-only `proposeRelease`, 8 digests | 1,735 (2,100) | 2 | 3,000 + 1,000 (deposit 416,900) | 9, through the access list |
| Deciding `approveRelease`, 11 seats, fullest tables | 3,236 (3,500) | 4 | 5,000 | - |
| Deciding `approveUpgrade`, 11 seats | 917 (1,400) | 1 | 2,000 | - |

### Program size

| Item | Value |
|---|---|
| Approval program | 8,551 bytes |
| Clear program | 4 bytes (`0x0d810143`) |
| Extra pages | 4: 10,240 bytes, approval and clear together (1,685 free). AVM 13 allows up to 7 (16,384 bytes) |
| Above 8,192 bytes | 363 bytes (approval and clear): every call needs a box reference ([Voting](#voting)) |
| `approval-program` pin (SHA-256) | `d0f94056b309b26f91d3bb2b3dff1cc3e85784b0e056ab8732a36de4809c3c89` |
| `clear-state-program` pin (SHA-256) | `ebf590a0e4e35bf753f533eb6e5a8d40f36b895fea7c7d489a3a0045c011de33` |
| Upgrade program hash of `contract/approval.teal` (for `approveUpgrade`) | hex `cbc9b47cea4f59d573cc0088374cfeb831bfa0c847f6b5a05824db2b74db06a8`, base64 `y8m0fOpPWdVzzACIN0z+uDG/oMhH9rWgWCTbK3TbBqg=` |
| Upgrade program hash of `contract/clear.teal` | hex `a4a060e12f023d444bedf4233ac94bbf179d279169a1f081f6100c048c0f17d9`, base64 `pKBg4S8CPURL7fQjOslLvxedJ5FpofCB9hAMBIwPF9k=` |
| Interface number | `format` 5 |

Check them from the source checkout, with Algorand 5.1.1 `goal` on `PATH`. Linux:

```sh
goal clerk compile -o approval.bin contract/approval.teal && wc -c < approval.bin && sha256sum approval.bin
contract/program-hash.sh contract/approval.teal
```

What the size above 8,192 bytes costs (measured on a private ledger, tests/gate-bootstrap.sh):

- Every group that calls the gate, or names it as a foreign application, needs at least one box reference. Without one the node refuses it: `read budget exceeded (363 > 0)`. Each reference adds the consensus box I/O budget (1,024 bytes in go-algorand's parameters), shared with the boxes the call reads.
- A create or update needs write budget for the excess: one box reference per 1,024 bytes (`write budget exceeded (363 > 0)`). Consensus v43 also charges `PerByteTxnSurcharge` on the program bytes above 8,192 (0.0001 × min fee per byte: measured 1,037 microAlgo for the upgrade, not 1,000). The 2,000 and 20,000 fees in these commands cover it.
- NodeUp's booking, level and cancel requests already list gate boxes with room for the excess. Admin commands in this file add `--box str:install.sh`.
- Up to format 4 the gate stayed at 3 extra pages, below 8,192 bytes, to avoid these references. Format 5's `setBootstrap` did not fit in the 3 bytes left.

## Method reference

All methods are plain (NoOp) application calls, except `upgrade()`, which is an UpdateApplication call. A call must have exactly the method's argument count (`wrong argument count`) and no rekey (`unexpected rekey`). Any other OnCompletion (delete, opt-in, close-out, or an update without `upgrade()`) fails with an assert. This table describes the format 5 program built from this checkout. Format 5 calls need a box reference ([Voting](#voting)). The older gate 781261064 has no proposals, holds, rejects, upgrades or release tiers, and its booking methods take no booking mode.

| ABI signature | Caller | Effect | Event |
|---|---|---|---|
| `create(address[],address,uint64,uint64,uint64)void` | Creator, once | Sets admins, guardian, Réti registry, delegation registry, upgrade wait, default policy, `sequence` 1, `cycle` 0, `format` 5, `epoch` 0, `early` 0, `attesters` 0. Requires exactly 4 extra pages, 17 integers and 44 byte slices. Binds the registry with an inner call | - |
| `setup(address[],address,uint64,uint64,uint64)void` | The sender of the update right before it in the same group (on a placeholder: its key), once | Does what `create` does on a gate installed by an update ([pre-minted app ID](#deploy-the-gate-on-a-pre-minted-app-id)). Requires no `format` yet and 4 extra pages, 17 integers, 44 byte slices and no local state in force. Refusals: `gate already set up`, `setup must follow the update`, `invalid schema`, then as `create` | - |
| `setPolicy(uint64,uint64,uint64,uint64,uint64,uint64)void` | Admin vote | Sets ordinary starts, maximum starts, threshold, the growth reserve in basis points and the hold length. Format 3 has `setSmallPolicy`, `setGrowthReserve` and `setHoldRounds` instead | `Vote`, `PolicyChanged` |
| `withdrawVote(uint64)void` | Admin | Deletes the sender's vote, ends its running hold | `HoldEnded`, `VoteWithdrawn` |
| `approveRelease(uint64,byte[32],byte[32],uint8)void` | Admin vote | Sequence, target, manifest, flags. Refuses a target not listed in the proposal of that manifest and flags, ends the sender's running hold, refuses while another address holds the release, writes the 97-byte release box | `HoldEnded`, `Vote`, `ReleaseApproved(sequence, target, manifest, flags)` |
| `reject(uint64,byte[32],byte[32],uint8)void` | Admin | Votes against one release approval with those flags, ends the sender's running hold | `HoldEnded`, `Rejected(sequence, seat, target, manifest, flags)` |
| `abstain(uint64)void` | Admin | Stamps the seat active, nothing else | `Abstained` |
| `hold(byte[32])void` | Admin, after a deposit payment | Ends the sender's previous hold, holds the release, deletes the sender's vote, blocks the early record | `HoldEnded`, `EarlyBlocked`, `Held` |
| `checkIn()void` | Admin | Stamps the seat active | `CheckedIn` |
| `setAutoAttesters(uint64,address[],uint64)void` | Admin vote | Replaces the five automated attester slots, sets `early`, `attesters` +1 | `Vote`, `AutoAttestersChanged(sequence, SHA-256 of the list, early)` |
| `attestRelease(byte[32],byte[32],uint8,uint8,byte[32])void` | Admin or automated attester; a payment first when it creates the early record | Target, manifest, flags, verdict 0-3, report. Publishes a verdict; a concern blocks the early record; an automated vouch counts toward early | `Attested(sender, automated, target, manifest, verdict, report)`, `EarlyBlocked`, `EarlyVouched(target, manifest, slot)` |
| `proposeRelease(uint64,uint64,uint64,byte[32],byte[],uint8,byte[])void` | Admin or automated attester, after a deposit payment; binary-only: admin only | Writes the proposal box `p` + manifest digest + flags: version, 1 to 8 daemon digests and their platform masks, once. Binary-only: blocks and marks each digest's early record | `ReleaseProposed(sender, automated, major, minor, patch, manifest, digests, flags, masks)`, `EarlyBlocked` |
| `removeRelease(uint64,byte[32])void` | Admin vote | Deletes the release box, blocks the early record (the gate account pays a new one) | `Vote`, `EarlyBlocked`, `ReleaseRemoved` |
| `replaceAdmins(uint64,address[])void` | Admin vote | Replaces the admin list and seat count, `epoch` +1 | `Vote`, `RosterChanged` (with the list's SHA-256) |
| `rotateGuardian(uint64,address)void` | Admin vote | Sets the guardian, `epoch` +1 | `Vote`, `GuardianChanged` |
| `approveUpgrade(uint64,uint64,byte[32],byte[32],byte[32],uint8,uint8,uint8,uint8)void` | Admin vote | Sequence, target (0 gate, 1 registry, 2 give up), approval hash, clear hash, source reference, extra pages, global integers, global byte slices, format. Stores `upg` + target with the ready time and epoch | `Vote`, `UpgradeApproved` |
| `cancelUpgrade(uint64,uint64)void` | Admin vote | Deletes the pending decision of the target | `Vote`, `UpgradeCancelled` |
| `enableUpgradeDelay(uint64)void` | Admin vote | Raises a shorter wait to 259,200 seconds and increments `epoch` | `Vote`, `UpgradeDelayEnabled(sequence)` |
| `resources()void` | Anyone | Supplies box references to its atomic group | - |
| `setBootstrap(uint64,byte[],byte[],byte[])void` | Admin vote; the gate account pays the box rent | Sequence, the Unix script (1 to 1,000 bytes), the Windows script (1 to 1,000 bytes), the hex SHA-256 of `nup-local.html` (64 bytes). The ballot binds sha256(sh), sha256(ps1) and the hash. The deciding vote replaces boxes `install.sh`, `install.ps1` and `nup-local.html`. Format 5 | `Vote`, `BootstrapChanged(sequence, sha256(sh), sha256(ps1), hash)` |
| `upgrade()void` (UpdateApplication) | Anyone, after the wait, also while paused | Installs the approved programs and sizes, sets `format`, deletes `upg0` | `Upgraded` |
| `renounce()void` | Anyone, after the wait | Sets `renounced` 1, deletes `upg0`, `upg1`, `upg2` | `Renounced` |
| `pause()void` | Guardian or one admin | `cycle` to odd, `sequence` +1 | `Paused` |
| `resume(uint64)void` | Admin vote | `cycle` to even, new `consent`, `sequence` +1 | `Vote`, `Resumed` |
| `bookNative(byte[32],byte[32],byte[32],uint64,byte[],byte[],uint64,uint8)void` | Delegate (B); a payment first when the node has no receipt yet | Books a native node: target, approval ID (32 zero bytes for early), consent, expiry, sorted accounts, grant IDs, requested hour, booking mode (0 normal, 1 early, 2 binary-only acknowledged) | `GateOpened(sender, target, expiry, cycle)` |
| `bookReti(byte[32],byte[32],byte[32],uint64,uint64,uint64,byte[24],byte[32],uint64,uint8)void` | Delegate (B) of the Réti owner | Books a Réti node slot (1-8), same modes | `RetiGateOpened(validator, node, target, expiry)` |
| `setLevel(uint64,uint64,byte[24],byte[],byte[],uint8,uint8,byte[32])void` | Delegate (B) of every grant; a payment first when the level record is new or the node has no receipt yet | Validator (0 = native), node, pool IDs, members, grants, level 0-3, platform bit, declined digest. No booking needed. Writes or deletes the level record; deletes the automatic booking on a platform change, level 0, a lower level or a decline of its binary | `LevelSet(key, level, platform, declined)` |
| `bookAuto(byte[32],uint64,uint64,byte[24],byte[])void` | Anyone, no payment | Target, validator, node, pool IDs, members. Books an approved release the node's level covers, as kind 3, for the grants' delegate | `GateOpened(delegate, target, expiry, cycle)` (native) or `RetiGateOpened(validator, node, target, expiry)` (Réti), then `AutoBooked(key, target)` |
| `cancel(byte[],byte[])void` | Delegate with live grants, or any account of the booked node with empty grants; anyone for a [stale booking](#stale-bookings) | Deletes the booking, returns an unstarted reservation, pays the receipt's rent to its payer and deletes the receipt unless a level record keeps it ([Rent refund](#rent-refund)) | `GateCancelled` (caller) |
| `cancelReti(uint64,uint64,byte[24],byte[32])void` | Current Réti owner, or the delegate with a live grant; anyone for a [stale booking](#stale-bookings) | Deletes the booking, returns an unstarted reservation, pays the receipt's rent to its payer and deletes the receipt unless a level record keeps it ([Rent refund](#rent-refund)) | `GateCancelled` (caller) |

Governor events (ARC-28):

| Event | Fields |
|---|---|
| `Rejected(uint64,uint64,byte[32],byte[32],uint8)` | sequence, seat, daemon digest, manifest digest, flags |
| `Abstained(uint64,uint64)` | sequence, seat |
| `Held(uint64,byte[32],uint64)` | seat, daemon digest, end round |
| `HoldEnded(address,byte[32])` | holder, daemon digest. Emitted only when the holder ends a running hold early |
| `PolicyChanged(uint64,uint64,uint64,uint64,uint64,uint64)` | sequence, ordinary starts, maximum starts, threshold, growth reserve, hold length. Format 3 logs `SmallPolicyChanged`, `GrowthReserveChanged` and `HoldRoundsChanged` |
| `CheckedIn(uint64)` | seat |
| `Attested(address,uint64,byte[32],byte[32],uint8,byte[32])` | attester, automated (0 seat, 1 automated attester), daemon digest, manifest digest, verdict, report SHA-256 |
| `AutoAttestersChanged(uint64,byte[32],uint64)` | sequence, SHA-256 of the ABI-encoded address list including its 2-byte length prefix, early threshold |
| `ReleaseProposed(address,uint64,uint64,uint64,uint64,byte[32],byte[],uint8,byte[])` | proposer, automated (0 seat, 1 automated attester), major, minor, patch, manifest digest, the joined daemon digests, flags, the joined platform masks |
| `ReleaseApproved(uint64,byte[32],byte[32],uint8)` | sequence, daemon digest, manifest digest, flags |
| `EarlyVouched(byte[32],byte[32],uint64)` | daemon digest, manifest digest, automated attester slot. A vouch that counted |
| `EarlyBlocked(byte[32])` | daemon digest. Emitted by every concern, hold, deciding removal, binary-only proposal and vouch that disagrees with the record, also when the record was already blocked |
| `LevelSet(byte[],uint8,uint8,byte[32])` | booking box name (`n` + 32 bytes or `r` + 16 bytes), level, platform bit, declined digest |
| `AutoBooked(byte[],byte[32])` | booking box name, daemon digest |
| `UpgradeDelayEnabled(uint64)` | sequence |
| `UpgradeApproved(uint64,uint64,byte[32],byte[32],byte[32],uint8,uint8,uint8,uint8,uint64,uint64)` | sequence, target, approval hash, clear hash, source reference, extra pages, global integers, global byte slices, format, ready time, epoch |
| `UpgradeCancelled(uint64,uint64)` | sequence, target |
| `Upgraded(byte[32],byte[32],byte[32],uint8)` | approval hash, clear hash, source reference, format. Logged by the gate, and by the registry for its own upgrade |
| `Renounced(uint64)` | latest block time |

An expired hold emits nothing. `Vote` and `VoteWithdrawn` are unchanged.

Delegation registry calls (upgradable registry):

| Call | Caller | Effect | Errors |
|---|---|---|---|
| Create, NoOp, no arguments or one 8-byte app ID, 3 global integers, 1 extra page | Creator (anyone) | `gate` 0, or the named app ID; `format` 1, `done` 0 | `invalid schema`; more than one argument is refused |
| App call with the single argument `bind` | `gate` 0: an application created by the registry's creator (the gate's `create`), once. `gate` set: only that application (the gate's `setup`) | `gate` = the calling application | `bind is called by a gate`, `bind is called by a gate of the same creator`, `registry already bound` |
| `grant`, `settle` | Unchanged | Unchanged. Grant records, replies and the escrow are the same as before | Unchanged |
| UpdateApplication with the single argument `upgrade`, gate as foreign app | Anyone, after the wait | Installs the programs in the gate's `upg1`, sets `format`, `done` = ready time | `not an upgrade`, then as `upgrade()` ([checks](#what-admins-check-and-the-contract-checks)), `upgrade already executed` |
| Any other OnCompletion | - | Refused | assert |
