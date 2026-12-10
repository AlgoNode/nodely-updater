# Governance

This document is for admins (governors), the guardian, release publishers and anyone deciding whether to trust the gate.

- Upgrades come only from official upstream releases. A majority of admin seats must approve the exact build (two SHA-256 digests) on-chain.
- An approval upgrades no node by itself. Each validator's own delegate (B) must book the release for that node.
- The guardian or any single admin can pause the gate. Only a majority can resume it.
- The gate cannot be updated or deleted, never sends ALGO, never rekeys and stores no download locations.
- Status: the only deployed gate is on Algorand testnet (application 781261064). No mainnet gate exists yet.

Validators who want to install NodeUp start with the [user guide](USER-GUIDE.md). The contract source is [contract/updater.algo.ts](../contract/updater.algo.ts) and [contract/calendar.algo.ts](../contract/calendar.algo.ts); the interface is [contract/Updater.arc56.json](../contract/Updater.arc56.json).

## Roles

| Role | How many | What it holds | What it can do | What it cannot do |
|---|---|---|---|---|
| Admin seat (governor) | 3, 5, 7, 9 or 11 | One account key per seat | Vote to approve or remove a release, replace the admins, rotate the guardian, set the calendar policy, resume. Pause alone. Withdraw its own vote. | Book or cancel for a validator, install anything, move funds, change the code or the registry IDs |
| Guardian | 1 | One account key | Pause alone | Resume, vote, approve releases (unless it also holds a seat) |
| Creator | 1 | The account that created the gate | Choose the first admins, the guardian, the Réti registry and the delegation registry at creation | Anything after creation. Nodes still check the creator address as part of the gate's identity. |
| Release publisher | Any number | Nothing on-chain | Build a manifest with `release.sh` and publish it on HTTPS mirrors | Approve anything, or change a published manifest: nodes accept a manifest only if its SHA-256 matches the approved digest |
| Validator owner wallet (A) | One per participating account | The validator's funds | Grant or revoke B with one ordinary PAY transaction each. Optionally cancel its node's booking: a native node with `cancel` and empty grants, a Réti owner with `cancelReti`. | Book. Its key never has to be on the node. |
| Delegate (B) | One per grant | A separate low-value account | Book or cancel an approved, newer release for the granted node | Book an unapproved release, book without a live grant, move A's funds |
| NodeUp maintainer | 1 | The NodeUp release key | Publish signed NodeUp releases, including the release whitelist `release-sources.json` | Approve releases or pause, unless it also holds a seat or the guardian key |

- Who holds the seats and the guardian key is defined by each deployment. The repository does not name them.
- The code does not forbid the guardian from also holding a seat.

```mermaid
flowchart LR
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

- Approved releases: add, replace or remove a daemon digest and its manifest digest (`approveRelease`, `removeRelease`).
- The admin list and the number of seats (`replaceAdmins`).
- The guardian address (`rotateGuardian`).
- The small-validator calendar: starts per hour, maximum starts per hour, small-validator threshold (`setSmallPolicy`).
- The growth reserve of the stake-weighted calendar (`setGrowthReserve`).
- Ending a pause (`resume`). Any single admin can start one (`pause`).

Fixed in the code, for everyone, forever:

- The program itself. The gate accepts only plain application calls. Nobody can update or delete it.
- The delegation registry ID and the Réti registry ID (on mainnet the gate requires Réti registry 2714516089).
- Seat counts (odd, 3 to 11), the majority rule and the 64-release limit.
- The 10% hourly cap of the stake-weighted calendar, the 24-hour calendar horizon, five-minute start windows and the 60,000-round booking expiry bound.
- No payments, asset transfers or rekeys from the gate. ALGO sent to the gate account stays there.
- Hashes only: the gate cannot name a download location.

Controlled only by each validator:

- Whether to grant at all, which delegate (B), the grant expiry, and revocation.
- Whether, which approved release and when to book.
- The release whitelist on the node, the manifest mirrors in the [profile](REFERENCE.md#profile-nodejson) and the scheduled job.
- Rollback on the node ([Roll back](USER-GUIDE.md#roll-back)) and telemetry ([Telemetry](USER-GUIDE.md#telemetry)).
- The node refuses any approved build that is not an official upstream file in its local whitelist or is not newer than the running version ([Verification steps](REFERENCE.md#verification-steps)).

## Voting

| Seats | Matching votes needed |
|---|---|
| 3 | 2 |
| 5 | 3 |
| 7 | 4 |
| 9 | 5 |
| 11 | 6 |

- Every vote carries the current governance `sequence`. A vote with another number fails with `stale governance sequence`.
- A ballot is the SHA-256 of the method, the sequence and the exact arguments. Votes count together only when they are byte-identical. For `replaceAdmins`, all voters must list the addresses in the same order.
- Each seat holds one vote. A new vote from the same seat replaces its earlier vote, even for another proposal.
- `withdrawVote(sequence)` deletes your own vote. It does not change the sequence.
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

2. Optional: print every number setting (sequence, cycle, seats, releases, policy). Linux or macOS:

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
| `a` + 8-byte seat number, `v` + 8-byte seat number | Seat address and that seat's current ballot |

The full method list is in [Method reference](#method-reference). To sign away from a networked machine, see [Sign with Falcon-1024](#sign-with-falcon-1024).

## Approve a release

An approval stores one box per daemon digest:

| Part | Content |
|---|---|
| Box name | ASCII `t` followed by the raw 32-byte daemon (`algod`) digest |
| Box value | 32-byte ID of the vote transaction that executed the approval (the approval ID), then the 32-byte manifest digest |
| Limit | 64 boxes at once, shared by all platforms |

1. Get the two `b64:` values from the publisher's `release.sh` output (lines `algod` and `manifest`). Check them first: [Check a release before you vote](#check-a-release-before-you-vote).

   ```sh
   TARGET_ARG=b64:...      # from the "algod" line
   MANIFEST_ARG=b64:...    # from the "manifest" line
   ```

2. Build the arguments and the box reference. Linux or macOS:

   ```sh
   TARGET=$(jq -Rn --arg x "${TARGET_ARG#b64:}" '$x')
   MANIFEST=$(jq -Rn --arg x "${MANIFEST_ARG#b64:}" '$x')
   RELEASE_BOX=$({ printf t; printf '%s' "${TARGET_ARG#b64:}" | openssl base64 -A -d; } | openssl base64 -A)
   ```

3. Read the sequence ([Voting](#voting), step 1), then vote. Linux or macOS:

   ```sh
   goal app method --app-id "$APP_ID" --from "$ADMIN" --box "b64:$RELEASE_BOX" --fee 20000 \
     --method 'approveRelease(uint64,byte[32],byte[32])void' --arg "$SEQ" --arg "$TARGET" --arg "$MANIFEST"
   ```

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
| Reapprove the same digest | Uses no new slot. The value gets the new approval ID (and the new manifest, if changed). New bookings must quote the new approval ID (`release approval changed`). Old bookings stay in their boxes with their calendar charge. | The node compares each booking with the current release box and ignores the old one. The delegate must book again. |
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
5. Give the admins the last two output lines:

   ```text
   algod <64 hex> b64:<base64>
   manifest <64 hex> b64:<base64>
   ```

Rules:

- DEB and RPM need `--signature` and `--signature-url`. Without `--keyring`, the vendor key is fetched (DEB and RPM only). Archive, FUNC and Homebrew entries with a signature need `--keyring`.
- Homebrew needs `--formula /path/to/clean/homebrew-node/Formula/algorand.rb`, committed in its checkout. Generate RPM entries on a machine with `rpm`.
- `--url` and `--signature-url` can repeat. Allowed URLs: the GitHub asset URL `https://github.com/<repo>/releases/download/v<version>-stable/<file>`, or `https://releases.algorand.com/channel/.../<file>` with an allowed file name.
- With `--extend`, the printed `algod` line belongs to this run's file only. Read the other digests from the `algod_sha256` fields of the final manifest. Each distinct daemon digest needs its own approval; all can point at the same final manifest.
- The manifest bytes depend on the order of `--extend` runs.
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
| `formula_sha256`, `tap_commit` | Homebrew only |

Platform keys are `<os>-<arch>-<format>`. The node accepts the 15 keys listed in [release-sources.json](../release-sources.json): `linux-{amd64,arm64}-{deb,rpm,archive,func}`, `darwin-{amd64,arm64}-{archive,func,brew}` and `windows-amd64-func`. WSL uses its Linux key. See [Release sources](REFERENCE.md#release-sources).

Mirror layout: each node fetches `<mirror>/<manifest-sha256>.json` from 1-8 mirrors in its profile and accepts a file only if its SHA-256 matches the name. The nup.run mirror is `https://nup.run/m`; its files live in the `m/` folder of the site repository, which refuses a file not named by its own SHA-256.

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
9. Or rerun `release.sh` with the same files, URLs, platforms and order. It does checks 2-7 and must print the same `manifest` line (the `algod` line is for the last file only). You still do check 1 yourself, comparing its output file with the mirror copy byte for byte. For Homebrew, check yourself that the tap checkout you passed is `main` of `algorandfoundation/homebrew-node` (check 8).
10. Decode the `b64:` values and compare with the hex digests. Linux or macOS:

    ```sh
    for v in "$TARGET_ARG" "$MANIFEST_ARG"; do
      printf '%s' "${v#b64:}" | openssl base64 -A -d | od -An -v -tx1 | tr -d ' \n'; echo
    done
    ```

11. Vote with the `algod_sha256` of the platform you intend to enable and the final manifest digest.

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
- A group (such as a first booking with its deposit payment): group it with `goal clerk group`, split it with `goal clerk split`, sign each part, then concatenate the signed parts in the original order. Tested in [tests/native-f1.sh](../tests/native-f1.sh).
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
     --extra-pages 2 --global-ints 10 --global-byteslices 24 --local-ints 0 --local-byteslices 0 --fee 20000
   ```

   Set `APP_ID` to the ID in the line `Created app with app index`.

5. Fund the gate account before the first approval ([Costs and funding](#costs-and-funding)). Linux or macOS:

   ```sh
   GATE_ACCOUNT=$(goal app info --app-id "$APP_ID" | awk '/Application account:/{print $NF}')
   goal clerk send -f "$CREATOR" -t "$GATE_ACCOUNT" -a "$AMOUNT"
   ```

6. Publish the application ID, the creator address, the manifest mirror URL and the network (genesis hash). The installers take the first three as `--app-id`, `--creator` and `--mirror` ([Installer options](REFERENCE.md#installer-options)) and read the genesis hash from the local node. `updater.sh configure` takes it as `--genesis-hash`.

- `create` fails with `unrecognized delegation registry` if the registry is not the pinned program, `wrong mainnet registry` for another Réti ID on mainnet, and `invalid schema` for other state sizes.
- A gate with another program needs a new NodeUp release with new pins. Grants name the gate's application ID, so every new gate needs new grants from every validator.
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
| Transaction fees, including inner calls | - | Caller pays. Tests use 20,000 for create and votes. The booking generator sets 257 minimum fees for a booking call. | Each signer |
| Gate creation minimum | Schema 10 numbers, 24 byte slices, 2 extra pages | Set by the Algorand protocol | Creator |

- Example funding for 10 releases and 100 concurrent native bookings: 100,000 + 10 × 41,300 + 1,285,700 + 100 × 22,500 = 4,048,700 microAlgo.
- The gate does not check who funds it. Who keeps the gate account topped up is defined by the deployment.
- Nothing ever leaves the gate account. A deleted box frees minimum balance for later boxes. Permit deposits are not refunded on cancel; the next booking pays again.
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
| Test status | Only testnet has a gate (781261064). No mainnet gate exists. In the test record, node upgrades ran on private test ledgers; the testnet run covered installation and delegation only. | See [TESTING.md](TESTING.md). |

## Method reference

All methods are plain application calls. A call must have exactly the method's argument count (`wrong argument count`) and no rekey (`unexpected rekey`).

| ABI signature | Caller | Effect | Event |
|---|---|---|---|
| `create(address[],address,uint64,uint64)void` | Creator, once | Sets admins, guardian, Réti registry, delegation registry, default policy, `sequence` 1, `cycle` 0 | - |
| `setSmallPolicy(uint64,uint64,uint64,uint64)void` | Admin vote | Sets ordinary starts, maximum starts, threshold | `Vote`, `SmallPolicyChanged` |
| `setGrowthReserve(uint64,uint64)void` | Admin vote | Sets the growth reserve in basis points | `Vote`, `GrowthReserveChanged` |
| `withdrawVote(uint64)void` | Admin | Deletes the sender's vote | `VoteWithdrawn` |
| `approveRelease(uint64,byte[32],byte[32])void` | Admin vote | Writes the release box | `Vote`, `ReleaseApproved` |
| `removeRelease(uint64,byte[32])void` | Admin vote | Deletes the release box | `Vote`, `ReleaseRemoved` |
| `replaceAdmins(uint64,address[])void` | Admin vote | Replaces the admin list and seat count | `Vote`, `RosterChanged` (with the list's SHA-256) |
| `rotateGuardian(uint64,address)void` | Admin vote | Sets the guardian | `Vote`, `GuardianChanged` |
| `pause()void` | Guardian or one admin | `cycle` to odd, `sequence` +1 | `Paused` |
| `resume(uint64)void` | Admin vote | `cycle` to even, new `consent`, `sequence` +1 | `Vote`, `Resumed` |
| `bookNative(byte[32],byte[32],byte[32],uint64,byte[],byte[],uint64)void` | Delegate (B) | Books a native node: target, approval ID, consent, expiry, sorted accounts, grant IDs, requested hour | `GateOpened` |
| `bookReti(byte[32],byte[32],byte[32],uint64,uint64,uint64,byte[24],byte[32],uint64)void` | Delegate (B) of the Réti owner | Books a Réti node slot (1-8) | `RetiGateOpened` |
| `cancel(byte[],byte[])void` | Delegate with live grants, or any account of the booked node with empty grants | Deletes the booking, returns an unstarted reservation | `GateCancelled` |
| `cancelReti(uint64,uint64,byte[24],byte[32])void` | Current Réti owner, or the delegate with a live grant | Deletes the booking, returns an unstarted reservation | - |
