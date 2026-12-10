# Governance

This document is for admins (governors), the guardian, release publishers and anyone deciding whether to trust the gate.

- Upgrades come only from official upstream releases. A majority of admin seats must approve the exact build (two SHA-256 digests) on-chain.
- In the current program, with 5 or more seats each reject raises that majority by one, and any single admin can hold a release once, for about 24 hours by default ([Voting](#voting)). The testnet gate runs the previous program, which has neither.
- In the current program, a binary can be approved only if a release proposal lists it. A proposal puts the version and the `algod` digests of one manifest on-chain, and nodes refuse a manifest whose version differs (`release proposal mismatch`). See [Propose a release](#propose-a-release).
- The testnet gate (application 781261064) runs the 0.5.2 program: no proposals, rejects or holds. The proposal flow applies from the next gate, once one is deployed.
- An approval upgrades no node by itself. Each validator's own delegate (B) must book the release for that node.
- The guardian or any single admin can pause the gate. Only a majority can resume it.
- The gate cannot be updated or deleted, never sends ALGO, never rekeys and stores no download locations.
- Status: the only deployed gate is on Algorand testnet (application 781261064). No mainnet gate exists yet.

Validators who want to install NodeUp start with the [user guide](USER-GUIDE.md). The contract source is [contract/updater.algo.ts](../contract/updater.algo.ts) and [contract/calendar.algo.ts](../contract/calendar.algo.ts); the interface is [contract/Updater.arc56.json](../contract/Updater.arc56.json).

## Roles

| Role | How many | What it holds | What it can do | What it cannot do |
|---|---|---|---|---|
| Admin seat (governor) | 3, 5, 7, 9 or 11 | One account key per seat | Vote to approve or remove a release, replace the admins, rotate the guardian, set the calendar policy, the hold length and the automated attesters, resume. Alone: pause, propose a release, reject a release, hold a release, abstain, check in, attest. Withdraw its own vote. | Book or cancel for a validator, install anything, move funds, change the code or the registry IDs, end another seat's hold, change or delete a proposal |
| Guardian | 1 | One account key | Pause alone | Resume, vote, propose or approve releases (unless it also holds a seat) |
| Automated attester | 0 to 5 | One funded account key per slot, named by a majority | Exactly two methods, each marked as automated: publish a verdict (`attestRelease`) and propose a release (`proposeRelease`). Pays the proposal deposit and its own fees. | Vote, approve, reject, hold, abstain, check in, pause or anything else |
| Creator | 1 | The account that created the gate | Choose the first admins, the guardian, the Réti registry and the delegation registry at creation | Anything after creation. Nodes still check the creator address as part of the gate's identity. |
| Release publisher | Any number | Nothing on-chain, unless it also holds a seat or an automated attester key | Build a manifest with `release.sh` and publish it on HTTPS mirrors. With a seat or attester key: propose it. | Approve anything, or change a published manifest: nodes accept a manifest only if its SHA-256 matches the approved digest |
| Validator owner wallet (A) | One per participating account | The validator's funds | Grant or revoke B with one ordinary PAY transaction each. Optionally cancel its node's booking: a native node with `cancel` and empty grants, a Réti owner with `cancelReti`. | Book. Its key never has to be on the node. |
| Delegate (B) | One per grant | A separate low-value account | Book or cancel an approved, newer release for the granted node | Book an unapproved release, book without a live grant, move A's funds |
| NodeUp maintainer | 1 | The NodeUp release key | Publish signed NodeUp releases, including the release whitelist `release-sources.json` | Approve releases or pause, unless it also holds a seat or the guardian key |

- Who holds the seats and the guardian key is defined by each deployment. The repository does not name them.
- The code does not forbid the guardian from also holding a seat.
- The code does not forbid an automated attester address from also holding a seat. Its attestations and proposals then count as the seat's ([Attest a release](#attest-a-release)).

```mermaid
flowchart LR
    proposer["One seat or automated attester"] -->|"propose: version, digests"| proposals["Release proposals"]
    proposals -->|"only listed digests"| admins
    proposals -->|"version check"| node
    admins["Admins (majority)"] -->|"approve, remove"| releases["Approved releases"]
    admins -->|"policy, admins, guardian, resume"| gate["Gate settings"]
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
- Each D works once: settlement creates its box, and a second use fails (`escrow already consumed`).
- A revocation is a second PAY to a separate escrow. The grant record stays, with its status flag cleared.
- An unsettled escrow can only be closed back to A, and only after its last settlement round.

## What governors can and cannot do

The complete list of settings a majority controls:

- Approved releases: add, replace or remove a daemon digest and its manifest digest (`approveRelease`, `removeRelease`). In the current program, only a daemon digest listed in that manifest's proposal can be approved.
- The admin list and the number of seats (`replaceAdmins`).
- The guardian address (`rotateGuardian`).
- The small-validator calendar: starts per hour, maximum starts per hour, small-validator threshold (`setSmallPolicy`).
- The growth reserve of the stake-weighted calendar (`setGrowthReserve`).
- The hold length for later holds, 1,300 to 216,000 rounds (`setHoldRounds`).
- Up to five automated attester addresses (`setAutoAttesters`).
- Ending a pause (`resume`). Any single admin can start one (`pause`).

Any single admin, alone: pause, propose a release ([Propose a release](#propose-a-release)), reject a release, hold a release, abstain, check in and attest ([Voting](#voting)).

Fixed in the code, for everyone, forever:

- The program itself. The gate accepts only plain application calls. Nobody can update or delete it.
- The delegation registry ID and the Réti registry ID (on mainnet the gate requires Réti registry 2714516089).
- Seat counts (odd, 3 to 11), the majority rule, the reject rule and the 64-release limit.
- The hold rules: the length bounds, one hold per address per release, at most 32 holds per release, and that only the holder can end a running hold early. No majority, guardian or setting can end or shorten it.
- Five automated attester slots, which can only attest and propose.
- Release proposals: 1 to 8 daemon digests each, one proposal per manifest digest, written once and never changed or deleted.
- The 10% hourly cap of the stake-weighted calendar, the 24-hour calendar horizon, five-minute start windows and the 60,000-round booking expiry bound.
- No payments, asset transfers or rekeys from the gate. ALGO sent to the gate account stays there.
- Hashes only: the gate cannot name a download location.

Controlled only by each validator:

- Whether to grant at all, which delegate (B), the grant expiry, and revocation.
- Whether, which approved release and when to book.
- The release whitelist on the node, the manifest mirrors in the [profile](REFERENCE.md#profile-nodejson) and the scheduled job.
- Rollback on the node ([Roll back](USER-GUIDE.md#roll-back)) and telemetry ([Telemetry](USER-GUIDE.md#telemetry)).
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
- Arguments are checked before the vote is stored: policy ranges, a nonzero guardian, that a release to remove exists, that the gate is paused for `resume`. `release table full` is checked only when the deciding vote executes.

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

Read the gate from an algod you trust before every vote. Set `ALGOD_URL` to its origin, `ALGOD_TOKEN` to its token (empty on a public endpoint) and `APP_ID` to the gate (781261064 on testnet).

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
   goal app method --app-id "$APP_ID" --from "$ADMIN" --fee 20000 \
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

The full method list is in [Method reference](#method-reference). To sign away from a networked machine, see [Sign with Falcon-1024](#sign-with-falcon-1024).

### Reject

`reject(sequence, target, manifest)` is a vote against `approveRelease` with the same sequence, daemon digest and manifest digest.

- It replaces the seat's earlier vote and never decides anything.
- With 5 or more seats, each reject raises the approvals needed by one: the release passes when its approvals are more than half the seats plus the rejects.
- With 3 seats, rejects count 0. A reject only takes back that seat's approval.
- A reject names one manifest. It does not count against an approval of the same digest with another manifest.
- Rejects count against release approval only. `removeRelease`, `resume`, `replaceAdmins` and every other decision keep the plain majority.
- A reject is accepted while the release is held.

| Seats | Approvals needed with R rejects | Rejects that block even if every other seat approves |
|---|---|---|
| 3 | 2 | none |
| 5 | 3 + R | 2 |
| 7 | 4 + R | 2 |
| 9 | 5 + R | 3 |
| 11 | 6 + R | 3 |

A blocking minority stops new approvals of that release for as long as it rejects again at each sequence. The majority's remedy is `replaceAdmins`, which rejects cannot block.

Reject. Set `TARGET` and `MANIFEST` as in [Approve a release](#approve-a-release), step 2. Linux or macOS:

```sh
goal app method --app-id "$APP_ID" --from "$ADMIN" --fee 20000 \
  --method 'reject(uint64,byte[32],byte[32])void' --arg "$SEQ" --arg "$TARGET" --arg "$MANIFEST"
```

If your own hold is still running, add `--box "b64:$PREVIOUS_HOLD_BOX"` ([Hold a release](#hold-a-release)). The reject ends that hold.

### Abstain and check-in

- `abstain(sequence)` marks the seat active during the vote at the current sequence and emits `Abstained`. It changes no rule and writes no vote. An earlier approve or reject by the same seat keeps counting. An abstaining seat otherwise counts like a silent one. It does not end a hold.
- `checkIn()` only records that the seat's key is live and emits `CheckedIn`.
- Every call a seat signs as a seat stamps its last active round in `seen`: votes, `reject`, `abstain`, `hold`, `withdrawVote`, `checkIn`, `attestRelease`, `proposeRelease` and a seat's `pause`. A pause by a guardian that holds no seat stamps nothing; a guardian that also holds a seat is stamped as that seat. Bookings and cancels stamp nothing.
- The stamp shows that the key signed an accepted call. It says nothing about how the seat voted.

Commands. Linux or macOS:

```sh
goal app method --app-id "$APP_ID" --from "$ADMIN" --method 'abstain(uint64)void' --arg "$SEQ"
goal app method --app-id "$APP_ID" --from "$ADMIN" --method 'checkIn()void'
```

### Hold a release

`hold(target)` stops new approvals of one daemon digest by every other address.

- While it runs, their `approveRelease` calls for that digest are refused with `release on hold` and are not recorded. The refusal comes before the sender and sequence checks, so it does not show whether the call was otherwise valid.
- Approvals recorded before the hold stay. After the hold ends, the next approval at the same sequence counts them.
- A hold blocks release approval only. Rejects, `removeRelease`, an approval already in place, bookings against it and every other decision are not affected.
- A hold placed at round r runs while the round is below r + L, where L is the hold length when it was placed. Approval works again from round r + L.
- L starts at 30,900 rounds, about 24 hours at 2.8 seconds per round. A majority sets it with `setHoldRounds(sequence, rounds)`, from 1,300 to 216,000 rounds (about 1 hour to 7 days). Other values fail with `invalid hold length`. A new length applies to later holds only.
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

- The hold call must follow, in the same group, a payment from the holder to the gate account with no rekey or close. The first hold on a digest pays exactly 31,700 microAlgo and creates that digest's hold table. Each later hold on it pays exactly 16,000 microAlgo. Any other amount fails with `missing permit storage deposit`. Deposits are not refunded.
- A digest's hold table holds at most 32 entries (`hold table full`). It is never deleted.
- The hold table is a box named with the ASCII letter `H` followed by the raw 32-byte daemon digest.
- While your own hold runs, your next `approveRelease`, `reject`, `withdrawVote` or `hold` must also reference the hold table of the release you hold, or the transaction fails. Other calls need no box.

1. Build the box reference and check whether the hold table exists. Linux or macOS:

   ```sh
   HOLD_BOX=$({ printf H; printf '%s' "${TARGET_ARG#b64:}" | openssl base64 -A -d; } | openssl base64 -A)
   printf 'X-Algo-API-Token: %s\n' "$ALGOD_TOKEN" | curl -sS -o /dev/null -w '%{http_code}\n' --header @- \
     "$ALGOD_URL/v2/applications/$APP_ID/box?name=b64:$(jq -rn --arg b "$HOLD_BOX" '$b|@uri')"
   ```

   `404` means no hold table yet: pay 31,700. `200` means it exists: pay 16,000.

2. If you already hold another release, read your current hold from the gate state ([Voting](#voting), step 1) and build its box reference. Linux or macOS:

   ```sh
   HOLDER_KEY=$({ printf h; printf '%s======' "$ADMIN" | base32 -d | head -c 32; } | openssl base64 -A)
   PREVIOUS_HOLD_BOX=$({ printf H; jq -er --arg k "$HOLDER_KEY" '.params."global-state"[] | select(.key==$k) | .value.bytes' app.json |
     openssl base64 -A -d | head -c 32; } | openssl base64 -A)
   ```

3. Group the deposit payment directly before the call, sign and send. Add `--box "b64:$PREVIOUS_HOLD_BOX"` to the `hold` line if you set it in step 2. Linux or macOS:

   ```sh
   GATE_ACCOUNT=$(goal app info --app-id "$APP_ID" | awk '/Application account:/{print $NF}')
   goal clerk send -f "$ADMIN" -t "$GATE_ACCOUNT" -a 31700 --out hold-pay.txn
   goal app method --app-id "$APP_ID" --from "$ADMIN" --box "b64:$HOLD_BOX" --fee 20000 \
     --method 'hold(byte[32])void' --arg "$TARGET" --out hold-call.txn
   cat hold-pay.txn hold-call.txn > hold.txn
   goal clerk group -i hold.txn -o hold.grouped
   goal clerk sign -i hold.grouped -o hold.signed
   goal clerk rawsend --filename hold.signed
   ```

   With a Falcon-1024 key, split and sign each part as in [Sign with Falcon-1024](#sign-with-falcon-1024).

### Attest a release

`attestRelease(target, manifest, verdict, report)` publishes a verdict on a release as an `Attested` event.

- Verdict 0 means reproduced, 1 tested and 2 concern. Other values fail with `invalid verdict`.
- `report` is the SHA-256 of the attester's report.
- Nothing is stored and nothing on-chain reads verdicts. The call is not tied to the sequence and does not touch votes, holds or the sequence.
- A current seat always attests as itself: the event carries automated = 0 and the seat's last active round is stamped, even when its address is also in an automated attester slot.
- Any other address in an automated attester slot attests with automated = 1 and stamps nothing. Everyone else fails with `not a current admin`.

Automated attesters, for example a pipeline that reproduces and tests builds:

- A majority names up to five with `setAutoAttesters(sequence, addresses)`. The list replaces all five slots. An empty list clears them. Six or more fail with `expected at most 5 automated attesters`.
- The contract does not check the list for duplicates, the zero address or seat addresses.
- An automated attester can call `attestRelease` and `proposeRelease` only ([Propose a release](#propose-a-release)). Every vote, `withdrawVote`, `reject`, `abstain`, `hold`, `checkIn` and `pause` refuses it with `not a current admin`.
- Fund each automated attester account: its minimum balance, its fees, and the deposit for every proposal it sends. An attester that only attests needs its fees.

1. Each voting admin submits the same list, as a JSON array in the same order. Linux or macOS:

   ```sh
   ATTESTERS='["ADDRESS1","ADDRESS2"]'
   goal app method --app-id "$APP_ID" --from "$ADMIN" --fee 20000 \
     --method 'setAutoAttesters(uint64,address[])void' --arg "$SEQ" --arg "$ATTESTERS"
   ```

2. Attest. Set `ATTESTER` to a seat or automated attester address, `TARGET` and `MANIFEST` as in [Approve a release](#approve-a-release), step 2, and the verdict as a number. Linux or macOS:

   ```sh
   REPORT=$(jq -Rn --arg x "$(openssl dgst -sha256 -binary report.txt | openssl base64 -A)" '$x')
   goal app method --app-id "$APP_ID" --from "$ATTESTER" \
     --method 'attestRelease(byte[32],byte[32],uint8,byte[32])void' --arg "$TARGET" --arg "$MANIFEST" --arg 0 --arg "$REPORT"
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

2. Who approves or rejects one release at the current sequence. Set `TARGET_ARG` and `MANIFEST_ARG` as in [Approve a release](#approve-a-release), step 1. Linux or macOS:

   ```sh
   hex() { printf '%s' "$1" | sed 's/../\\x&/g'; }
   BALLOT=$({ printf "$(hex 36bf935f)$(hex "$(printf '%016x' "$SEQ")")"
     for a in "$TARGET_ARG" "$MANIFEST_ARG"; do printf '%s' "${a#b64:}" | openssl base64 -A -d; done
   } | openssl dgst -sha256 -binary | openssl base64 -A)
   AGAINST=$({ printf '%s' -; printf '%s' "$BALLOT" | openssl base64 -A -d; } | openssl base64 -A)
   jq -r --arg for "$BALLOT" --arg against "$AGAINST" '.params."global-state"[] | select(.key | startswith("dgAAAAAAAAA")) |
     "seat \(.key[11:] | explode[0] - 65): \(if .value.bytes == $for then "approve" elif .value.bytes == $against then "reject" else "other" end)"' app.json
   ```

   A seat's vote is at key `v` + itob(seat). A 32-byte value is an approve or other ballot; `36bf935f` is the `approveRelease` selector. A 33-byte value is a reject: `-` followed by the release ballot it opposes. A missing key means no vote. Votes from an earlier sequence stay until replaced but no longer count.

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

## Approve a release

- One admin vote approves one `algod` binary. A manifest with three daemon digests needs three approvals, each by a majority.
- Each executed approval raises the sequence by one. Read the sequence again before the next vote.
- In the current program, the target must be listed in the proposal for the same manifest ([Propose a release](#propose-a-release)). Otherwise the call fails with `release not proposed` and nothing is recorded. This check comes first, before the hold, sender and sequence checks.

An approval stores one box per daemon digest:

| Part | Content |
|---|---|
| Box name | ASCII `t` followed by the raw 32-byte daemon (`algod`) digest |
| Box value | 32-byte ID of the vote transaction that executed the approval (the approval ID), then the 32-byte manifest digest |
| Limit | 64 boxes at once, shared by all platforms |

1. Get the two `b64:` values from the publisher's summary: the `manifest` line and one `algod` line after the `version` line of `release-version.sh` output (or `manifest` and `digests` in `<manifest-sha256>.proposal.json`, converted to base64). With the manual `release.sh` chain, use the lines of the last run only. Check them and the proposal first: [Check a release before you vote](#check-a-release-before-you-vote).

   ```sh
   TARGET_ARG=b64:...      # from the "algod" line
   MANIFEST_ARG=b64:...    # from the "manifest" line
   ```

2. Build the arguments and the box references: the release box, the release's hold table and the manifest's proposal. Linux or macOS:

   ```sh
   TARGET=$(jq -Rn --arg x "${TARGET_ARG#b64:}" '$x')
   MANIFEST=$(jq -Rn --arg x "${MANIFEST_ARG#b64:}" '$x')
   RELEASE_BOX=$({ printf t; printf '%s' "${TARGET_ARG#b64:}" | openssl base64 -A -d; } | openssl base64 -A)
   HOLD_BOX=$({ printf H; printf '%s' "${TARGET_ARG#b64:}" | openssl base64 -A -d; } | openssl base64 -A)
   PROPOSAL_BOX=$({ printf p; printf '%s' "${MANIFEST_ARG#b64:}" | openssl base64 -A -d; } | openssl base64 -A)
   ```

3. Read the sequence ([Voting](#voting), step 1), then vote. Linux or macOS:

   ```sh
   goal app method --app-id "$APP_ID" --from "$ADMIN" --box "b64:$RELEASE_BOX" --box "b64:$HOLD_BOX" \
     --box "b64:$PROPOSAL_BOX" --fee 20000 \
     --method 'approveRelease(uint64,byte[32],byte[32])void' --arg "$SEQ" --arg "$TARGET" --arg "$MANIFEST"
   ```

   - Every approval references the release's hold table, even when nobody ever held the release.
   - Every approval references the proposal box `p` + manifest digest. On a gate running the current program, a call without it fails. The 0.5.2 program (testnet today) has no proposals and does not read that box.
   - While another address holds the release, the call fails with `release on hold` and nothing is recorded. Send it again after the hold ends ([Hold a release](#hold-a-release)).
   - If your own hold on another release is still running, add `--box "b64:$PREVIOUS_HOLD_BOX"` ([Hold a release](#hold-a-release), step 2). The approval ends that hold.

4. To withdraw an approval, a majority votes for removal. Linux or macOS:

   ```sh
   goal app method --app-id "$APP_ID" --from "$ADMIN" --box "b64:$RELEASE_BOX" --fee 20000 \
     --method 'removeRelease(uint64,byte[32])void' --arg "$SEQ" --arg "$TARGET"
   ```

5. Check the result: this prints the approved manifest digest, or fails if there is no approval. Linux or macOS:

   ```sh
   ENC=$(printf '%s' "$RELEASE_BOX" | jq -sRr @uri)
   printf 'X-Algo-API-Token: %s\n' "$ALGOD_TOKEN" | curl -fsS --header @- \
     "$ALGOD_URL/v2/applications/$APP_ID/box?name=b64:$ENC" |
     jq -er .value | openssl base64 -A -d | tail -c 32 | od -An -v -tx1 | tr -d ' \n'; echo
   ```

What happens to existing bookings:

| Action | On-chain | On the node |
|---|---|---|
| Reapprove the same digest | Uses no new slot. The value gets the new approval ID (and the new manifest, if changed; a changed manifest needs its own proposal listing the digest). New bookings must quote the new approval ID (`release approval changed`). Old bookings stay in their boxes with their calendar charge. | The node compares each booking with the current release box and ignores the old one. The delegate must book again. |
| Remove a release | Deletes the box. New bookings fail with `unknown release`. Old bookings and their calendar charge stay until rebooked or cancelled. | The node no longer finds the release and does not use the booking. |

- How the approved digests reach delegates is defined by the deployment. NodeUp has no command that lists or announces approvals.
- Delegates book with the steps in [When a new release is approved (booking)](USER-GUIDE.md#when-a-new-release-is-approved-booking).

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
- On-chain, a pause deletes no booking and frees no calendar capacity. The node ignores every booking made in an earlier cycle.
- The node checks the ledger again right before it stops the daemon. A node that has already started the shutdown finishes or recovers its journal.
- After a resume, each validator's delegate must book again, quoting the new `consent`. A rebooking for the same node returns the old unstarted reservation to the calendar.
- A pause cannot be repeated while the gate is paused. Use the paused time to vote on `replaceAdmins` or `rotateGuardian` if the pause was misused.

Commands. Linux or macOS:

```sh
# Pause: the guardian or any one admin
goal app method --app-id "$APP_ID" --from "$GUARDIAN" --fee 20000 --method 'pause()void'
# Resume: one call per voting admin, with the current sequence
goal app method --app-id "$APP_ID" --from "$ADMIN" --fee 20000 --method 'resume(uint64)void' --arg "$SEQ"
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
   goal app method --app-id "$APP_ID" --from "$ADMIN" --fee 20000 \
     --method 'replaceAdmins(uint64,address[])void' --arg "$SEQ" --arg "$NEW_ADMINS"
   ```

2. Or each voting admin rotates the guardian. Linux or macOS:

   ```sh
   goal app method --app-id "$APP_ID" --from "$ADMIN" --fee 20000 \
     --method 'rotateGuardian(uint64,address)void' --arg "$SEQ" --arg "\"$NEW_GUARDIAN\""
   ```

> **Warning:** if more than half of the seats lose their keys, no decision can ever pass again: no approval, no removal, no resume, no admin change. There is no override. The only way out is a new gate, which needs a new application ID and new grants from every validator. Replace a lost seat while a majority still holds its keys.

## Upgrade calendar policy

The gate spreads upgrade starts with two independent calendars in one 3,200-byte box. Both cover the current UTC hour and the next 24 hours.

| Node's share of online stake | Calendar | Start |
|---|---|---|
| Below the threshold (default 1%, strict: exactly 1% is not small) | Small-validator calendar | One of `ordinary` fixed minutes per UTC hour, from the next full hour. A priority booking starts now, in the current hour, while the hour has fewer than `maximum` starts. |
| From the threshold to 10% | Stake-weighted calendar | A five-minute window in the first hour (or the requested hour) with room for the node's share |
| Above 10% on one node | None | Refused (`node exceeds hourly capacity`) |

- Stake is the sum of the node's online accounts, divided by total online stake, in millionths, rounded up. Offline accounts count zero. Réti nodes use the same calendars.
- Small calendar, default order of start minutes: 0, 28, 12, 44, 4, 20, 36, 52, 8, 16, 24, 32, 40, 48, 56. A small window closes after five minutes or at the next UTC hour, whichever is first.
- Ordinary and priority bookings share one count per hour. A full ordinary hour rolls to the next free hour. A full priority hour or a full requested hour fails (`requested hour full`).
- Stake-weighted calendar: the hour holds at most 10% of online stake. The node is charged its share plus the growth reserve, capped at the hour's free capacity. Within the hour the gate picks the five-minute start with the least booked stake nearby (up to 40 minutes on each side, across hour boundaries). Ties take the earliest start.
- A rebooking or cancel before the start returns the reservation. From the start onward, the hour keeps the charge.
- The calendars limit starts, not outages. An upgrade can run past its window and unrelated downtime also takes stake offline. The gate gets no completion signal.

| Setting | Default | Allowed range | Method |
|---|---|---|---|
| Ordinary small starts per hour | 15 | 1-60 | `setSmallPolicy(sequence, ordinary, maximum, threshold)` |
| Maximum small starts per hour, priority included | 20 | at least `ordinary` | `setSmallPolicy` |
| Small-validator threshold | 10,000 millionths (1%) | 1-100,000 millionths | `setSmallPolicy` |
| Growth reserve | 500 basis points (5%) | 0-10,000 | `setGrowthReserve(sequence, basisPoints)` |
| Stake-weighted hourly cap | 10% of online stake | fixed | - |
| Horizon | 24 hours | fixed | - |
| Booking expiry | at most 60,000 rounds ahead | fixed | - |

- Changes apply to new and replaced bookings. Existing starts and their charges stay counted.
- Example of the growth reserve: a 6% validator normally reserves 6.30%. If its hour has only 6.10% free, it books 6.10%. The node must fit at its bare share first.

Change the policy. Linux or macOS, one call per voting admin (values shown are the defaults):

```sh
# ordinary, maximum, threshold
goal app method --app-id "$APP_ID" --from "$ADMIN" --fee 20000 \
  --method 'setSmallPolicy(uint64,uint64,uint64,uint64)void' --arg "$SEQ" --arg 15 --arg 20 --arg 10000
# growth reserve in basis points
goal app method --app-id "$APP_ID" --from "$ADMIN" --fee 20000 \
  --method 'setGrowthReserve(uint64,uint64)void' --arg "$SEQ" --arg 500
```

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

A proposal is the only way to make a binary approvable. It puts the version and the daemon digests of one manifest on-chain. Current program only: the testnet gate (0.5.2 program) has no `proposeRelease`. This flow applies from the next gate.

```mermaid
flowchart LR
    M["Manifest on mirrors"] --> P["proposeRelease<br/>one seat or automated attester"]
    P --> B["Box p + manifest digest:<br/>version, 1 to 8 digests"]
    B --> V["approveRelease<br/>one majority vote per digest"]
    V --> N["Node: proposal version<br/>equals manifest version?"]
```

| Item | Rule |
|---|---|
| Method | `proposeRelease(uint64,uint64,uint64,byte[32],byte[])void`: major, minor, patch, manifest digest, digests |
| Caller | Any current seat (event marks automated = 0) or an address in an automated attester slot (automated = 1). Anyone else: `not a current admin` |
| Digests | The raw 32-byte `algod` digests, joined: 1 to 8 of them (32 to 256 bytes). Otherwise `expected 1 to 8 digests` |
| Once per manifest | A second proposal for the same manifest digest fails with `manifest already proposed` |
| Deposit | The transaction directly before the call, in the same group: a payment from the caller to the gate account, no rekey or close, of exactly 2,500 + 400 × (57 + 32 × digests) microAlgo. A wrong amount, payer, receiver, rekey or close fails with `missing permit storage deposit`. A call with no transaction before it, or with something other than a payment before it, fails on an assert without a message. Not refunded |
| Box name | ASCII `p` followed by the raw 32-byte manifest digest (33 bytes). The call must reference it |
| Box value | itob(major), itob(minor), itob(patch), then the digests: 24 + 32 × digests bytes |
| Event | `ReleaseProposed(sender, automated, major, minor, patch, manifest, digests)` |
| Lifetime | Never changed, never deleted. Not tied to the sequence; touches no vote or hold |

| Digests | Deposit (microAlgo) |
|---|---|
| 1 | 38,100 |
| 2 | 50,900 |
| 4 | 76,500 |
| 8 | 127,700 |

What the proposal changes:

- Approval: `approveRelease` accepts only a target listed in the proposal of the same manifest (`release not proposed`). One admin vote still approves one binary.
- Nodes: on a gate running the current program, a node reads the proposal before it installs. It refuses with `release proposal mismatch` unless the box value is 24 + 32n bytes with n from 1 to 8, the booked digest is in the list, and `major.minor.patch` equals the `version` of its platform's entry in the manifest ([Verification steps](REFERENCE.md#verification-steps)).
- Windows: GalaxyPay publishes the Windows FUNC build later. It gets its own manifest and its own proposal, for the same version.

A wrong proposal:

- It cannot be changed or deleted. Do not approve it. It makes nothing installable on its own.
- It still takes its manifest digest: that manifest cannot be proposed again. Publish a manifest with different bytes (for example another `--extend` order or URL list), and propose that one.

Built: `release-version.sh` builds the manifest and the proposal arguments of a version with one command ([One command per version](#one-command-per-version)). The autoattest service runs it and proposes each new upstream release as the automated attester ([Automated proposals](#automated-proposals)); it is not deployed. The manifest mirror `https://nup.run/m` is served from a storage bucket; it is empty until the first proposal. Planned, not built yet: a nup.run governance page that groups voting sessions by version.

`release-version.sh` prints `manifest`, `digests` and `deposit`, and writes them to `<manifest-sha256>.proposal.json`. Use them to cross-check, not instead of steps 1-2: steps 1-2 set the variables step 3 needs. Run them with `MANIFEST_FILE` set to the manifest `release-version.sh` wrote (`<output>/<manifest-sha256>.json`). `MANIFEST_B64`, the base64 string inside `DIGESTS` and `DEPOSIT` must equal the `b64:` value of its `manifest` line, the `b64:` value of its `digests` line and its `deposit` line.

1. Set the manifest file and read the version and the distinct daemon digests. Linux or macOS:

   ```sh
   MANIFEST_FILE=catalog/<manifest-sha256>.json
   VERSION=$(jq -er '[.artifacts[].version] | unique | if length == 1 then .[0] else error("mixed versions") end' "$MANIFEST_FILE")
   IFS=. read -r MAJOR MINOR PATCH <<< "$VERSION"
   DIGESTS_HEX=$(jq -er '[.artifacts[].algod_sha256] | unique | join("")' "$MANIFEST_FILE")
   COUNT=$(( ${#DIGESTS_HEX} / 64 ))
   echo "$VERSION, $COUNT digests"   # COUNT must be 1 to 8
   ```

2. Build the arguments, the box reference and the deposit. Linux or macOS:

   ```sh
   hex() { printf '%s' "$1" | sed 's/../\\x&/g'; }
   MANIFEST_B64=$(openssl dgst -sha256 -binary "$MANIFEST_FILE" | openssl base64 -A)
   MANIFEST=$(jq -Rn --arg x "$MANIFEST_B64" '$x')
   DIGESTS=$(jq -Rn --arg x "$(printf "$(hex "$DIGESTS_HEX")" | openssl base64 -A)" '$x')
   PROPOSAL_BOX=$({ printf p; printf '%s' "$MANIFEST_B64" | openssl base64 -A -d; } | openssl base64 -A)
   DEPOSIT=$(( 2500 + 400 * (57 + 32 * COUNT) ))
   ```

3. Group the deposit payment directly before the call, sign and send. `PROPOSER` is a seat or automated attester address. Linux or macOS:

   ```sh
   GATE_ACCOUNT=$(goal app info --app-id "$APP_ID" | awk '/Application account:/{print $NF}')
   goal clerk send -f "$PROPOSER" -t "$GATE_ACCOUNT" -a "$DEPOSIT" --out propose-pay.txn
   goal app method --app-id "$APP_ID" --from "$PROPOSER" --box "b64:$PROPOSAL_BOX" \
     --method 'proposeRelease(uint64,uint64,uint64,byte[32],byte[])void' \
     --arg "$MAJOR" --arg "$MINOR" --arg "$PATCH" --arg "$MANIFEST" --arg "$DIGESTS" --out propose-call.txn
   cat propose-pay.txn propose-call.txn > propose.txn
   goal clerk group -i propose.txn -o propose.grouped
   goal clerk sign -i propose.grouped -o propose.signed
   goal clerk rawsend --filename propose.signed
   ```

   With a Falcon-1024 key, split and sign each part as in [Sign with Falcon-1024](#sign-with-falcon-1024).

4. Read the proposal back ([Check a release before you vote](#check-a-release-before-you-vote), step 11).

### Automated proposals

The [autoattest service](../autoattest/README.md) does steps 1-3 for each new upstream release, so the version on-chain comes from the release tag, not from a person.

| Step | What it does |
|---|---|
| Find | Reads the latest stable `vX.Y.Z-stable` release of each set on GitHub (ETag reused) |
| Wait | For `algorand`, waits up to 6 hours for the Homebrew tap to name the version; then builds without the `-brew` keys |
| Build | `release-version.sh VERSION --set SET --download`, the same command admins run. The deb and rpm versions inside the signed packages must equal the tag; every `algorand` entry must carry its `.sig` |
| Publish | Copies the manifest to the mirror and fetches it back; no proposal unless the mirror serves the exact bytes |
| Propose | `[payment, proposeRelease]` built with `goal` as in step 3, signed with `algokey` by a key in an automated attester slot (automated = 1) |
| Record | Reads the box back; records version, manifest and transaction id. A second pass does nothing. A send is noted as pending first, so a crash after the send does not lead to a second paid proposal of the same version |

- It never votes, never attests and calls no other method. Admins still approve each digest ([Approve a release](#approve-a-release)).
- It refuses a version lower than one it already proposed, and reports, without recording, a different proposal already on the gate for the same manifest.
- Status: built and tested on a private ledger, including one real pass for 5.1.1 in its container ([results](../tests/results/autoattest-2026-12-10.md)). Not deployed. It needs a gate with `proposeRelease` (backlog B077). The mirror exists: `https://nup.run/m/<sha256>.json` is served from a storage bucket that holds no manifest yet, and `publish-s3.sh` uploads to it.

## Check a release before you vote

Recompute everything yourself. Do not rely on the publisher's output.

1. Download the manifest from a mirror and confirm `sha256sum <digest>.json` equals the proposed manifest digest and the file name.
2. Check every key in `.artifacts` is one of the 15 supported platform keys.
3. Check `channel` is `stable` and `version` is the release you intend to approve.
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

11. Current program: read the proposal for the manifest and compare it with the manifest. Build `PROPOSAL_BOX` as in [Approve a release](#approve-a-release), step 2. Linux or macOS:

    ```sh
    printf 'X-Algo-API-Token: %s\n' "$ALGOD_TOKEN" | curl -fsS --header @- \
      "$ALGOD_URL/v2/applications/$APP_ID/box?name=b64:$(jq -rn --arg b "$PROPOSAL_BOX" '$b|@uri')" |
      jq -er .value | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n' |
      { read -r p || true; printf '%d.%d.%d\n' "$((16#${p:0:16}))" "$((16#${p:16:16}))" "$((16#${p:32:16}))"; printf '%s\n' "${p:48}" | fold -w 64; }
    ```

    - The first line is the proposed version. It must equal the `version` of every entry in the manifest.
    - Each later line is one proposed daemon digest in hex. The `algod_sha256` you vote for must be one of them.
    - `curl` failing with `404` means no proposal: the approval would fail with `release not proposed`.
    - A wrong proposal cannot be fixed or deleted. Do not approve its digests ([Propose a release](#propose-a-release)).

12. Vote with the `algod_sha256` of the platform you intend to enable and the final manifest digest. One vote approves one binary: repeat for each platform's digest at the next sequence.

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

## Deploy a gate

The gate requires the pinned delegation registry. Do every step on the same network.

1. Create the delegation registry. Linux or macOS:

   ```sh
   goal app create --creator "$CREATOR" --approval-prog contract/delegation/approval.teal \
     --clear-prog contract/delegation/clear.teal --global-ints 0 --global-byteslices 0 \
     --local-ints 0 --local-byteslices 0
   ```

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
   ```

4. Create the gate. Linux or macOS:

   ```sh
   goal app method --create --from "$CREATOR" --method 'create(address[],address,uint64,uint64)void' \
     --arg "$ADMINS" --arg "$(jq -Rn --arg a "$GUARDIAN" '$a')" --arg "$RETI_REGISTRY" \
     --arg "$DELEGATION_REGISTRY" --foreign-app "$DELEGATION_REGISTRY" \
     --approval-prog contract/approval.teal --clear-prog contract/clear.teal \
     --extra-pages 2 --global-ints 11 --global-byteslices 41 --local-ints 0 --local-byteslices 0 --fee 20000
   ```

   Set `APP_ID` to the ID in the line `Created app with app index`. The creator's minimum balance rises by 100,000 microAlgo per program page, 50,000 per byte slice and 28,500 per integer: 2,663,500 microAlgo for this gate.

5. Fund the gate account before the first approval ([Costs and funding](#costs-and-funding)). Linux or macOS:

   ```sh
   GATE_ACCOUNT=$(goal app info --app-id "$APP_ID" | awk '/Application account:/{print $NF}')
   goal clerk send -f "$CREATOR" -t "$GATE_ACCOUNT" -a "$AMOUNT"
   ```

6. Publish the application ID, the creator address, the manifest mirror URL and the network (genesis hash). The installers take the first three as `--app-id`, `--creator` and `--mirror` ([Installer options](REFERENCE.md#installer-options)) and read the genesis hash from the local node. `updater.sh configure` takes it as `--genesis-hash`.

- `create` fails with `unrecognized delegation registry` if the registry is not the pinned program, `wrong mainnet registry` for another Réti ID on mainnet, and `invalid schema` for other state sizes.
- A gate with another program needs a new NodeUp release with new pins. Grants name the gate's application ID, so every new gate needs new grants from every validator.
- The pin `approval-program` is the current program, with reject, abstain, hold, check-in, attestation and release proposals. The pin `v0.5.2-approval-program` is the previous program, which the testnet gate runs. Clients built from this source accept both, and check proposals only on a gate running the current program. NodeUp 0.5.6 and older refuse gates running the current program. A gate keeps the governance rules of the program it was created with. Moving a gate to the current program means creating a new gate.
- The `--fee 20000` was tested on a private ledger at a 1,000 microAlgo base fee. Simulate on the target network.
- Check a deployed gate: the SHA-256 of its approval program must be one of the pins in [lib/contract-pins.json](../lib/contract-pins.json), its clear-state program must match `clear-state-program`, and `.params.creator` must be the published creator. Save the application first ([Voting](#voting), step 1), then hash each program. Linux or macOS:

  ```sh
  jq -er '.params.creator' app.json
  jq -er '.params."clear-state-program"' app.json | openssl base64 -A -d | openssl dgst -sha256
  jq -er '.params."approval-program"' app.json | openssl base64 -A -d | openssl dgst -sha256
  ```

## Costs and funding

Box minimum balance is 2,500 + 400 × (name bytes + value bytes) microAlgo.

| Item | Size | Amount (microAlgo) | Who pays |
|---|---|---|---|
| Gate account base minimum | - | 100,000 | Gate funder |
| Release box, each | 33 + 64 bytes | 41,300 (2,643,200 for all 64) | Gate funder |
| Calendar box, once, at the first booking | 8 + 3,200 bytes | 1,285,700 | Gate funder |
| Booking receipt, native node, per concurrent booking | 34 + 16 bytes | 22,500 | Gate funder |
| Booking receipt, Réti node | 18 + 16 bytes | 16,100 | Gate funder |
| Booking permit, native node, first booking | 33 + 200 + 32 × accounts | 2,500 + 400 × (233 + 32 × accounts); 108,500 for one account | Delegate (B), in a payment right before the booking |
| Booking permit, Réti node | 17 + 288 bytes | 124,500 | Delegate (B) |
| Hold table, first hold on a digest | 33 + 40 bytes | 31,700 | The holding admin, in a payment right before the hold |
| Each later hold on the same digest | 40 more bytes | 16,000 | The holding admin, in a payment right before the hold |
| Release proposal, one per manifest (current program) | 33 + 24 + 32 × digests bytes | 2,500 + 400 × (57 + 32 × digests): 38,100 for one digest, 76,500 for four, 127,700 for eight | The proposer (seat or automated attester), in a payment right before the proposal |
| Transaction fees, including inner calls | - | Caller pays. Tests use 20,000 for create and votes. The booking generator sets 257 minimum fees for a booking call. | Each signer |
| Gate creation minimum | Schema 11 numbers, 41 byte slices, 2 extra pages | 2,663,500 (100,000 per page, 28,500 per number, 50,000 per byte slice) | Creator |

- Example funding for 10 releases and 100 concurrent native bookings: 100,000 + 10 × 41,300 + 1,285,700 + 100 × 22,500 = 4,048,700 microAlgo.
- The gate does not check who funds it. Who keeps the gate account topped up is defined by the deployment.
- Nothing ever leaves the gate account. A deleted box frees minimum balance for later boxes. Permit deposits are not refunded on cancel; the next booking pays again.
- A hold deposit covers exactly the minimum balance its hold table entry adds. Hold tables are never deleted, so the deposits stay in the gate account: up to 527,700 microAlgo per held digest (32 entries).
- A proposal deposit covers exactly its box. Proposals are never deleted, so the deposit stays in the gate account.
- The automated attester is a funded account: keep its minimum balance plus the deposits and fees of the proposals it will send.
- Validator costs (grant, revoke, booking) are in [What it costs](USER-GUIDE.md#what-it-costs).

## Publish a NodeUp release

The NodeUp maintainer signs NodeUp releases with the NodeUp release key:

| Item | Value |
|---|---|
| Fingerprint | `B13C 12D9 898E 128C 1136 B022 931A B1B1 1249 1E63` |
| User ID | `security@nodely.io` |
| Expires | 2028-01-12 |
| Public key | Embedded in `install-linux.sh`, `install-macos.sh` and `install-windows.ps1`, and in `keys/updater-release.asc` of the nup.run site repository |

1. Set `lib/VERSION`, commit, then tag, build and sign from a clean checkout. Linux:

   ```sh
   signing_fingerprint=B13C12D9898E128C1136B022931AB1B112491E63
   version=$(cat lib/VERSION)
   tag="v$version"
   git tag -s -u "$signing_fingerprint" "$tag" -m "Nodely Updater $version"
   git archive --prefix="nodely-updater-$version/" --format=tar.gz -o "nodely-updater-$version.tar.gz" "$tag"
   sha256sum "nodely-updater-$version.tar.gz" > SHA256SUMS
   gpg --local-user "$signing_fingerprint" --armor --detach-sign SHA256SUMS
   ```

2. Upload `nodely-updater-<version>.tar.gz`, `SHA256SUMS` and `SHA256SUMS.asc` to the GitHub release `v<version>` of `AlgoNode/nodely-updater`. The installers and the site expect these exact names.
3. To ship it on nup.run, change `UPDATER_VERSION` in `networks/<network>.env` of the site repository and push. The site build refuses a release without a good release-key signature on `SHA256SUMS`, an archive that does not match it, or a `lib/VERSION` that differs.
4. Anyone can verify a release. Linux (`shasum -a 256 -c SHA256SUMS` on macOS):

   ```sh
   sed -n '/BEGIN PGP PUBLIC KEY BLOCK/,/END PGP PUBLIC KEY BLOCK/p' install-linux.sh > updater-release.asc
   gpg --show-keys --with-fingerprint updater-release.asc   # must show the fingerprint above
   gpg --dearmor < updater-release.asc > "$PWD/updater-release.gpg"
   gpgv --keyring "$PWD/updater-release.gpg" SHA256SUMS.asc SHA256SUMS
   sha256sum -c SHA256SUMS
   ```

5. For a source checkout, run `git verify-tag v<version>` and check the signer fingerprint.

- The one-line installers check the archive digest. They check the signature when `gpg` is installed and `SHA256SUMS.asc` exists, and warn when they cannot.
- NodeUp never replaces its own scripts. Validators update with [Update or remove NodeUp](USER-GUIDE.md#update-or-remove-nodeup).

Daily source check:

- A GitHub Actions workflow ("Live release sources") runs every day at 05:37 UTC: `bash tests/sources.sh --live` and `pwsh -NoProfile -File tests/windows-logic.ps1 -LiveSources`.
- It checks one fixed release (5.1.1, `linux-amd64-deb`): the GitHub record and both digests, the redirect host when the `.sig` is downloaded from GitHub, and the same `.sig` on the Algorand release channel. The Windows part checks the GalaxyPay release record and the daemon digest. It does not look for new releases.
- If it reports a new delivery host: verify the redirect against the official GitHub release yourself. Each `delivery_base` entry must be an HTTPS prefix ending in `/`; include the repository ID (`{id}`) in the path, as the existing entry does. Ship the changed `release-sources.json` in a new NodeUp release and test it on a canary node before wide use.
- It can also fail on a GitHub rate limit (`retry later`) or a changed upstream asset (`hash does not match the official repository release record`).

## Risks

| Risk | Consequence | Mitigation in the design |
|---|---|---|
| More than half the seats lose their keys | No approval, removal, resume or admin change can pass, ever | Odd seat counts. Replace lost seats while a majority remains. Last resort: a new gate, new pins and new grants from every validator. Running nodes keep running. |
| A malicious or compromised majority | Can approve any digest, remove releases, change policy, resume, replace admins | Nodes install only official upstream files from their own whitelist, only newer versions, only after their own delegate books. The gate cannot move funds, name a download location or change its code. |
| One admin or the guardian misuses pause | New bookings stop. Every booking must be made again after resume. Pending ballots are retired. | Pause cannot repeat while paused: the majority can vote `replaceAdmins` or `rotateGuardian` before it resumes. |
| The gate is paused | No new upgrades start | Running nodes are unaffected. Cancels and votes still work. |
| Upstream compromise (a bad but correctly signed official release) | NodeUp's file checks pass | Admins check before voting. Delegates choose whether to book. The calendars limit how much stake starts per hour. Validators can roll back. |
| Upstream delivery changes | Downloads stop matching the whitelist | The daily source check. Nodes refuse before stopping the daemon. |
| Stolen delegate (B) key | B can book or cancel approved, newer releases for that node | Until the grant expires or the owner revokes it. B cannot move A's funds. |
| Gate account underfunded | Approvals or bookings fail on minimum balance | Fund ahead ([Costs and funding](#costs-and-funding)). |
| Contract bug | Cannot be fixed in place | Audits in [audits/](../audits/). A fix means a new gate. |
| The current program is not audited | The audits in [audits/](../audits/) cover the previous program (`675dc67…`) only. Reject, abstain, hold, check-in, attestation, release proposals and the changed majority rule for release approval have had no audit. | Tests on private ledgers ([TESTING.md](TESTING.md#contract-and-decision-tests)). |
| A minority rejects | 2 of 5, 2 of 7, 3 of 9 or 3 of 11 seats can stop new approvals of a release for as long as they reject at each sequence | The majority can replace them with `replaceAdmins`, which rejects cannot block. |
| Holds one after another | Each address delays a release by at most one hold length. Several seats holding in turn delay it by one hold length each: with roster changes, up to 32 holders × 216,000 rounds. | The majority can lower the hold length for later holds (not below 1,300 rounds) and replace holders. It cannot end a running hold. A seat holds one release at a time, so a lone holder cannot block two releases. |
| Evicted or readmitted holder | An evicted holder's hold runs to expiry, and nobody can end it early. Readmitted while it runs, the holder ends it only by approving that release, and can meanwhile hold a second release. | Expiry. |
| Hold limit is per address | A seat whose address is replaced by a new key can hold the same release again | The majority decides which addresses hold seats. |
| A hold deletes the holder's vote | Placing a hold removes the seat's current vote on any decision, not only on the held release | The seat votes again after placing the hold. |
| "Once per digest" lasts forever | A seat that held a digest cannot hold a later reapproval of it with another manifest | - |
| Missing box reference | `approveRelease` without the release's hold table or the manifest's proposal box, or a running holder's next vote about releases without the table of the release it holds, fails | The commands in [Approve a release](#approve-a-release) and [Hold a release](#hold-a-release) include them. |
| Wrong proposal | A proposal with a wrong version or digest stays on-chain forever and takes its manifest digest | Admins do not approve it. A manifest with different bytes gets a new proposal. Nodes refuse a manifest whose version differs from its proposal. |
| Proposal spam | Any seat or automated attester can write proposals | Each costs its deposit, which is never refunded. A proposal approves nothing. The majority replaces the key with `replaceAdmins` or `setAutoAttesters`. |
| Last active round is a weak signal | Any accepted call a seat signs as a seat stamps it, including a pause. Automated attesters never stamp. | Read it as "this key signed a call", not as how the seat voted. |
| Compromised automated attester key | False verdicts in `Attested` events, wrong proposals, and the key's funds spent on deposits | Verdicts gate nothing on-chain, and a proposal only makes digests approvable: a majority still votes on each one. Treat automated = 1 as pipeline output. The majority replaces the key with `setAutoAttesters`. |
| Test status | Only testnet has a gate (781261064). No mainnet gate exists. In the test record, node upgrades ran on private test ledgers; the testnet run covered installation and delegation only. Reject, abstain, hold, check-in, attestation and release proposals ran only on private test ledgers. The testnet gate runs the 0.5.2 program, without proposals. | See [TESTING.md](TESTING.md). |

## Method reference

All methods are plain application calls. A call must have exactly the method's argument count (`wrong argument count`) and no rekey (`unexpected rekey`).

| ABI signature | Caller | Effect | Event |
|---|---|---|---|
| `create(address[],address,uint64,uint64)void` | Creator, once | Sets admins, guardian, Réti registry, delegation registry, default policy, `sequence` 1, `cycle` 0 | - |
| `setSmallPolicy(uint64,uint64,uint64,uint64)void` | Admin vote | Sets ordinary starts, maximum starts, threshold | `Vote`, `SmallPolicyChanged` |
| `setGrowthReserve(uint64,uint64)void` | Admin vote | Sets the growth reserve in basis points | `Vote`, `GrowthReserveChanged` |
| `withdrawVote(uint64)void` | Admin | Deletes the sender's vote, ends its running hold | `HoldEnded`, `VoteWithdrawn` |
| `approveRelease(uint64,byte[32],byte[32])void` | Admin vote | Refuses a target not listed in the manifest's proposal, ends the sender's running hold, refuses while another address holds the release, writes the release box | `HoldEnded`, `Vote`, `ReleaseApproved` |
| `reject(uint64,byte[32],byte[32])void` | Admin | Votes against one release approval, ends the sender's running hold | `HoldEnded`, `Rejected` |
| `abstain(uint64)void` | Admin | Stamps the seat active, nothing else | `Abstained` |
| `hold(byte[32])void` | Admin, after a deposit payment | Ends the sender's previous hold, holds the release, deletes the sender's vote | `HoldEnded`, `Held` |
| `setHoldRounds(uint64,uint64)void` | Admin vote | Sets the hold length for later holds | `Vote`, `HoldRoundsChanged` |
| `checkIn()void` | Admin | Stamps the seat active | `CheckedIn` |
| `setAutoAttesters(uint64,address[])void` | Admin vote | Replaces the five automated attester slots | `Vote`, `AutoAttestersChanged` |
| `attestRelease(byte[32],byte[32],uint8,byte[32])void` | Admin or automated attester | Publishes a verdict | `Attested` |
| `proposeRelease(uint64,uint64,uint64,byte[32],byte[])void` | Admin or automated attester, after a deposit payment | Writes the proposal box `p` + manifest digest: version and 1 to 8 daemon digests, once | `ReleaseProposed` |
| `removeRelease(uint64,byte[32])void` | Admin vote | Deletes the release box | `Vote`, `ReleaseRemoved` |
| `replaceAdmins(uint64,address[])void` | Admin vote | Replaces the admin list and seat count | `Vote`, `RosterChanged` (with the list's SHA-256) |
| `rotateGuardian(uint64,address)void` | Admin vote | Sets the guardian | `Vote`, `GuardianChanged` |
| `pause()void` | Guardian or one admin | `cycle` to odd, `sequence` +1 | `Paused` |
| `resume(uint64)void` | Admin vote | `cycle` to even, new `consent`, `sequence` +1 | `Vote`, `Resumed` |
| `bookNative(byte[32],byte[32],byte[32],uint64,byte[],byte[],uint64)void` | Delegate (B) | Books a native node: target, approval ID, consent, expiry, sorted accounts, grant IDs, requested hour | `GateOpened` |
| `bookReti(byte[32],byte[32],byte[32],uint64,uint64,uint64,byte[24],byte[32],uint64)void` | Delegate (B) of the Réti owner | Books a Réti node slot (1-8) | `RetiGateOpened` |
| `cancel(byte[],byte[])void` | Delegate with live grants, or any account of the booked node with empty grants | Deletes the booking, returns an unstarted reservation | `GateCancelled` |
| `cancelReti(uint64,uint64,byte[24],byte[32])void` | Current Réti owner, or the delegate with a live grant | Deletes the booking, returns an unstarted reservation | - |

Governor events (ARC-28):

| Event | Fields |
|---|---|
| `Rejected(uint64,uint64,byte[32],byte[32])` | sequence, seat, daemon digest, manifest digest |
| `Abstained(uint64,uint64)` | sequence, seat |
| `Held(uint64,byte[32],uint64)` | seat, daemon digest, end round |
| `HoldEnded(address,byte[32])` | holder, daemon digest. Emitted only when the holder ends a running hold early |
| `HoldRoundsChanged(uint64,uint64)` | sequence, new hold length |
| `CheckedIn(uint64)` | seat |
| `Attested(address,uint64,byte[32],byte[32],uint8,byte[32])` | attester, automated (0 seat, 1 automated attester), daemon digest, manifest digest, verdict, report SHA-256 |
| `AutoAttestersChanged(uint64,byte[32])` | sequence, SHA-256 of the ABI-encoded address list including its 2-byte length prefix |
| `ReleaseProposed(address,uint64,uint64,uint64,uint64,byte[32],byte[])` | proposer, automated (0 seat, 1 automated attester), major, minor, patch, manifest digest, the joined daemon digests |

An expired hold emits nothing. `Vote` and `VoteWithdrawn` are unchanged.
