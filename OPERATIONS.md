# Release authority and validator operations

## Deploy the application

Deploy from a funded account. Creation sets the first roster and guardian. Subsequent authority comes from the current roster. The creator address remains part of the updater’s deployment identity. Changing the immutable programs requires a new application ID, new pins, and fresh node-scoped grants. Clients with the previous pins reject this version and vice versa.

Set `RETI_REGISTRY=2714516089` on mainnet. For private nets supply the test registry ID or zero to disable Réti. Set `ADMINS` to a JSON array of 3, 5, 7, 9 or 11 distinct, nonzero Algorand addresses, and `GUARDIAN` to a nonzero address. Every occupied seat counts toward the majority. Verify each address and who controls its spending key. Use the same network for building, signing and confirming each transaction.

```sh
goal app create --creator "$CREATOR" --approval-prog contract/delegation/approval.teal \
  --clear-prog contract/delegation/clear.teal --global-ints 0 --global-byteslices 0 \
  --local-ints 0 --local-byteslices 0
# Set DELEGATION_REGISTRY to the confirmed ID. Fund its base minimum before settlement.
REGISTRY_ACCOUNT=$(goal app info --app-id "$DELEGATION_REGISTRY" | awk '/Application account:/{print $NF}')
goal clerk send -f "$CREATOR" -t "$REGISTRY_ACCOUNT" -a 100000
goal app method --create --from "$CREATOR" --method 'create(address[],address,uint64,uint64)void' \
  --arg "$ADMINS" --arg "$(jq -Rn --arg a "$GUARDIAN" '$a')" --arg "$RETI_REGISTRY" \
  --arg "$DELEGATION_REGISTRY" --foreign-app "$DELEGATION_REGISTRY" \
  --approval-prog contract/approval.teal --clear-prog contract/clear.teal \
  --extra-pages 2 --global-ints 10 --global-byteslices 24 --local-ints 0 --local-byteslices 0 --fee 20000
```

Record and distribute the confirmed application ID, creator and genesis hash. Fund the application account before the first approval. There are 64 release entries shared across platforms, independent of roster size. At a box minimum balance of 2,500 + 400 microAlgos per key and value byte, each release box needs 41,300 microAlgos. The 3,200-byte calendar costs 1,285,700 microAlgos when first used. Allow additional balance for outstanding per-node receipts and the application account minimum. The fee above is a private-ledger-tested budget at a 1,000 microAlgo base fee. Simulate for the deployed network and signing scheme, especially for creation and roster changes. [Algorand TypeScript source](contract/updater.algo.ts) · [ARC-56 interface](contract/Updater.arc56.json)

## Governance

Read the application from your trusted algod before signing. Set `ALGOD_URL` to its origin. Set `ALGOD_TOKEN` to the required token, or an empty string on a public endpoint.

```sh
printf 'X-Algo-API-Token: %s\n' "$ALGOD_TOKEN" | curl -fsS --header @- \
  "$ALGOD_URL/v2/applications/$APP_ID" > app.json
SEQ=$(jq -er '.params."global-state"[] | select(.key=="c2VxdWVuY2U=") | .value.uint' app.json)
```

Each admin signs an independent call for the same method, sequence and arguments. A majority of 2/3, 3/5, 4/7, 5/9 or 6/11 executes the decision in the final vote transaction. Each seat has one replaceable vote. `withdrawVote(uint64)void` clears the sender’s vote. A completed decision or a new pause advances the global sequence, retiring outstanding ballots. Read it again before the next decision.

| Operation | Who can authorize it | ARC-4 method |
|---|---|---|
| Approve or withdraw an exact release | Current admin majority | `approveRelease(uint64,byte[32],byte[32])void`, `removeRelease(uint64,byte[32])void` |
| Replace seats or change their number atomically | Current admin majority | `replaceAdmins(uint64,address[])void` |
| Set ordinary limit, total hourly limit and exclusive small-validator threshold | Current admin majority | `setSmallPolicy(uint64,uint64,uint64,uint64)void` |
| Set the relative growth reserve for stake-weighted bookings | Current admin majority | `setGrowthReserve(uint64,uint64)void` |
| Rotate the guardian | Current admin majority | `rotateGuardian(uint64,address)void` |
| Immediately pause installations | Guardian or any single current admin | `pause()void` |
| Resume installations | Current admin majority | `resume(uint64)void` |

A pause invalidates every existing validator gate. Release approvals survive, validators can cancel while paused, and each validator signs fresh consent after resume. Hosts check the ledger again immediately before stopping the daemon. A host that has already started shutdown finishes or recovers its journal. Membership votes, release decisions, pauses, resumes and validator actions emit ARC-28 events.

## Prepare and publish a release

1. Fetch the exact upstream release assets on a trusted publishing machine. Verify the vendor's signatures and fingerprints against your established release-key trust. The input archive/package supplies executables and may include privileged maintainer scripts. The publisher computes hashes from the supplied bytes. Hosts independently require those hashes and URLs to match the published upstream stable release before staging. [Algorand releases](https://github.com/algorand/go-algorand/releases) · [Windows FUNC node releases](https://github.com/GalaxyPay/go-algo-win/releases)
2. Prepare a manifest from those files. Supply the exact canonical upstream asset and signature URLs listed for the platform in `release-sources.json`. Every supplied URL must match, including entries inherited with `--extend`. The example uses an actual release filename. Adapt it to the release you intend to authorize.

```sh
v=5.1.1
file=algorand_stable_linux-amd64_${v}.deb
base=https://github.com/algorand/go-algorand/releases/download/v${v}-stable
gpgv --keyring /etc/nodely-updater/algorand-release.gpg "$file.sig" "$file"
./release.sh "$file" --version "$v" --platform linux-amd64-deb \
  --url "$base/$file" --signature "$file.sig" --signature-url "$base/$file.sig" --keyring /etc/nodely-updater/algorand-release.gpg \
  --output catalog
```

Platform keys use `linux`, `darwin` or `windows`, then `amd64` or `arm64`, then `deb`, `rpm`, `brew`, `func` or `archive`. WSL uses its Linux architecture. Run native 64-bit PowerShell for the node architecture. Generate RPM entries on a machine with RPM. For Homebrew pass the upstream node tarball plus `--formula /path/to/clean/homebrew-node/Formula/algorand.rb`. The output for each release includes the raw daemon digest and manifest digest in hex and as a `b64:` goal argument.

3. When supporting several install formats, pass `--extend catalog/<previous-digest>.json` on successive invocations. Publish the **final** JSON file under `<manifest-sha256>.json` on each configured HTTPS mirror. Every byte, including the final newline, contributes to its hash. One release entry per daemon digest can point to the same final multi-platform manifest. This matters when an archive and a package contain byte-identical daemons. For validators using different daemon hashes on separate machines, issue a gate for each digest in turn and allow its hosts to poll.
4. Set `TARGET_ARG` and `MANIFEST_ARG` to the printed `b64:...` values. Each voting admin submits the following with the same sequence and hashes. ARC-4 byte arrays are JSON base64 strings in `goal app method`.

```sh
TARGET=$(jq -Rn --arg x "${TARGET_ARG#b64:}" '$x')
MANIFEST=$(jq -Rn --arg x "${MANIFEST_ARG#b64:}" '$x')
RELEASE_BOX=$({ printf t; printf '%s' "${TARGET_ARG#b64:}" | openssl base64 -A -d; } | openssl base64 -A)
goal app method --app-id "$APP_ID" --from "$ADMIN" --box "b64:$RELEASE_BOX" --fee 20000 \
  --method 'approveRelease(uint64,byte[32],byte[32])void' --arg "$SEQ" --arg "$TARGET" --arg "$MANIFEST"
```

The box name is the ASCII letter `t` followed by the raw 32-byte daemon digest. The value is the 32-byte approval transaction ID followed by the 32-byte manifest digest. Reapproving a digest produces a new binding and requires a fresh validator gate.

## Authorize away from the node

Run interactive scheduler installation against the selected local node. Review the participating accounts, delegate address B, expiry round, amount and refund address A before confirming. For a native node each participating parent funds its own grant. For a Réti node the current validator owner funds one grant covering its pool assignment. The manager can be B.

When choosing B, select a new Falcon-1024 account, a new classic Ed25519 account, or enter an existing wallet address. For a new account the terminal shows the private 25-word recovery phrase and its QR. Anyone who sees either can sign as B. Save the words privately. In Pera Mobile choose **Import Quantum account** for Falcon or **Recover an account → Algo25** for Ed25519. On that passphrase screen choose **Scan QR Code**, complete the import and enter the address Pera shows to confirm B. The next QR requests the owner's payment. [Pera account recovery](https://support.perawallet.app/support/backup-and-recovery/recover-or-import-an-algorand-account-with-recovery-passphrase/)

Select the displayed sender A in Pera. Scan the terminal QR or enter the displayed destination D and exact amount. Send one standalone payment with an empty note. Keep the public request file beside the node profile. Restarting onboarding resumes that request. The tool asks the local algod for the confirmed payment’s SHA-512/256 inclusion proof, then uses D to sign the storage deposit, registry call and closing payment to B. The registry checks the proof against the block commitment and permanently records that D was consumed. Scheduled polls only read the chain.

At a 1,000 microAlgo base fee, the grant request is 3.281300 ALGO. It includes a 0.057300 ALGO registry storage deposit, up to 0.016 ALGO in settlement fees, B’s base minimum of 0.100 ALGO and a conservative fee reserve for twelve Falcon approvals. The first booking for a scope also requires a permit storage deposit. Each owner controls expiry and can revoke earlier with a separately derived payment to a revocation escrow. For a new registry deployment, the last settlement round is the earlier of grant expiry and 1,200 rounds after the request was created. The QR screen shows this round and the first refundable round. If enrollment is interrupted, anyone can close an unsettled balance back to A starting in the following round for at most one base fee. A confirmed grant continues through its own expiry. The immutable v0.5.0 registry and its saved requests retain their original grant-expiry deadline. Preserve the request to reconstruct the refund program.

**If you lose B’s keys**, each owner A can revoke its active grant at any time using its saved public request. Only the owner wallet is needed to authorize revocation. Once all revocations are confirmed, rerun interactive scheduler installation and choose a new B. If the grants have already expired, go straight to enrollment. Any ALGO left in the old B still requires that account’s signing key to spend.

To revoke a confirmed grant, supply the public request saved during enrollment. The terminal shows the owner and the price of the revocation, then displays a second Pera payment request. At a 1,000 microAlgo base fee this second payment is 0.131700 ALGO. D closes back to A during settlement. The registry retains the grant with its revoked flag and a separate consumed marker for the revocation escrow.

```sh
./updater.sh revoke-delegation /absolute/path/node.json /absolute/path/grant-request.json
./updater.sh refund-delegation /absolute/path/node.json /absolute/path/unsettled-request.json
```

On native Windows use `updater.ps1 revoke-delegation -Config C:\path\node.json -Request C:\path\grant-request.json` or the corresponding `refund-delegation` command. Refunds work for either kind of unsettled request after its last settlement round. The saved program fixes the destination, and the submitting machine only needs access to a synchronized node on the same network.

Keep a copy of each public grant request somewhere you can reach if the validator goes offline. On a Linux or macOS machine with AVM 13 `goal` on PATH and a synchronized local algod on the same genesis, open a terminal and run

```sh
./updater.sh revoke-delegation --data-dir /absolute/path/to/peer/data /absolute/path/to/saved-grant.json
```

Check the displayed owner, delegate and grant ID. Confirm and pay the revocation request from A in Pera. Leave the terminal open until it reports the revoked grant. The helper uses the peer’s local algod and goal to settle the payment. The owner wallet can stay on the phone. Repeat for each grant you want to revoke. The Windows command above also takes the alternate machine’s profile.

Native grants bind the complete set of accounts whose local keys match their active registrations. Adding or removing an account, or losing the last matching in-range key for one, changes the scope and requires fresh grants from every owner in the new set. For Réti, the node must hold matching in-range keys for every pool assigned to its validator and node slot. Changes to the assignment or its owner require a fresh grant.

A booking binds the selected release approval ID, the current creation/resume transaction ID, the complete node membership and the specific grant IDs. Choose a future expiry within 60,000 rounds and within every grant’s validity. Withdrawal or reapproval of a release invalidates the previous booking. A pause and resume requires a fresh booking. The updater rechecks all authorities before stopping the daemon. [Executable settlement and booking examples](tests/delegation-registry.sh)

## Book an upgrade window

The new immutable gate keeps two independent calendars in one 3,200-byte box. A ring of 25 UTC hour tags covers the current partial hour and the next 24 hours. Previously deployed gates keep their original rules. Moving to the new gate requires deploying it, selecting its application ID, and authorizing fresh grants for that gate.

The node polls every five minutes and reads the chain. Submit booking transactions from the delegate's signing workstation. Select `requested=0` for the first available UTC hour or supply the Unix timestamp of a chosen UTC hour boundary. A full or out-of-range explicit request fails atomically and preserves any earlier reservation.

| Node share of online stake at consent | Start assigned by contract | Operator action |
|---|---|---|
| Below 1% by default | One of 15 ordinary starts per hour, beginning with the next full UTC hour | Use the default or choose a future hour. Tick **Priority upgrade** to request an immediate start in the current hour, subject to the 20 total limit. |
| From 1% through 10% by default | A five-minute window within the next 24 hours | Use the first available hour or request a specific hour. After a missed window, submit fresh consent. |
| Above 10% on one node | No single reservation fits | Independently operated nodes can book for their respective stake. |

The contract sums AVM voter balances for the signed membership at the protocol’s balance lookback, divides by online stake for the agreement round and rounds up to millionths. [AVM stake semantics](https://dev.algorand.co/concepts/smart-contracts/avm/)

Small-validator limits count bookings across all releases and both native and Réti nodes. With the defaults, the ordinary grid is four minutes apart. Bookings fill the beginning, midpoint, quarters and remaining positions. A full ordinary hour rolls into the next available one within 24 hours. A full priority hour rejects the request. Already scheduled ordinary starts count toward the priority ceiling for that hour. A small start window closes five minutes after it opens or at the next UTC hour, whichever comes first. A late priority request may expire before the next poll.

Each admin voting to change the policy signs `setSmallPolicy(sequence, ordinary, maximum, threshold)` with the same arguments. Defaults are 15, 20 and 10,000 millionths. The ordinary grid supports 1–60 distinct minutes per hour. The combined maximum must be at least the ordinary limit. The strict threshold ranges from 1 to 100,000 millionths. At equality the stake-weighted calendar applies. Changes affect subsequent bookings. Existing starts and their signed activation bounds survive. Lowering a quota leaves previously allocated starts counted. The 24-hour horizon is fixed.

The stake-weighted calendar can reserve at most 100,000 millionths per hour across all releases. The default growth reserve is 5% of the measured share, rounded up to a millionth of online stake. A 6% validator normally reserves 6.30%. If its hour has only 6.10% free, it books that hour for 6.10%. A validator must fit at its measured share before any reserve is added. A current admin majority can set the reserve for future bookings by voting on `setGrowthReserve(sequence, basisPoints)`, where 500 means 5% and the supported range is 0–10,000 (0–100%). Governance changes apply to new and replaced bookings. Existing permits retain their recorded charge.

Within the booked hour the contract selects the five-minute start with the least nearby booked stake, weighting the closest starts most heavily and including neighboring hours. Ties take the earliest start. The client checks local participation, live stake and the release again before shutdown. A change that puts the node above its reserved share requires fresh consent. An unopened reservation can be cancelled or replaced. Once its window opens, the hour retains its charge even if the owner cancels.

The two calendars limit the number of small starts and the reserved stake of larger starts independently. Upgrades can run past their booked hour, and unrelated downtime also affects the stake offline at any moment. The contract has no completion signal from the updater.

**Native nodes.** Sort the raw 32-byte parent keys in unsigned byte order and concatenate them into `members`. Concatenate the corresponding 32-byte escrow keys in the same order into `grants`. B calls `bookNative(byte[32],byte[32],byte[32],uint64,byte[],byte[],uint64)void` with target digest, approval ID, consent generation, expiry round, members, grants and requested hour. To cancel, B calls `cancel(byte[],byte[])void` with members and grants.

**Réti nodes.** B calls `bookReti(byte[32],byte[32],byte[32],uint64,uint64,uint64,byte[24],byte[32],uint64)void` with the four release arguments, validator ID, node number, its three pool application IDs as big-endian uint64s, the grant ID and requested hour. Keep the registry’s slot order and zero slots. B can cancel using `cancelReti(uint64,uint64,byte[24],byte[32])void`. The current owner and exact pool assignment are rechecked on-chain and by the updater.

Include the pinned delegation registry and each grant box, the release box, the permit box and its booking receipt, all member accounts, and the calendar for a reservation. Réti also needs the Réti registry and its validator box. Group the first booking with a preceding payment from B to the gate covering the permit box’s exact storage increase. Simulate with current state before signing. [Working native and Réti transaction groups](tests/delegation-registry.sh)

On the new gate, a native owner can cancel even after revocation. Sign `cancel(byte[],byte[])void` from any account in the exact booked member set, passing the sorted members and an empty grant byte string. For Réti, the current validator owner can sign `cancelReti` with the validator, node, pool slots and grant ID recorded in the booking. Include the permit, receipt and calendar boxes. Réti also needs the registry resources for the current owner lookup. Before the reserved start, cancellation returns its weight to the calendar immediately. From the start onward, the hour retains its charge.

The delegate pays for each newly created permit. At the current box minimums, a native permit costs `2,500 + 400 × (33 + 200 + 32 × member_count)` microAlgos and a Réti permit costs 124,500 microAlgos. Replacing an existing permit reuses its storage. The gate operator funds the shared calendar once (1,285,700 microAlgos) and the receipt for each concurrent reservation (22,500 microAlgos per native scope or 16,100 per Réti scope), in addition to the account and release minimums. A deleted permit or receipt frees that minimum balance inside the gate account for later operations. The delegate’s deposit stays in the gate account.

## Sign contract transactions with native F1

Each admin, guardian or delegate can sign with a native Falcon-1024 account or an account previously rekeyed to F1. The application authenticates roles by sender. Algod verifies the signature envelope. Application approval calls require zero `RekeyTo`. The application never issues an inner rekey. [Algorand transaction signing](https://dev.algorand.co/concepts/transactions/signing/)

For a single unsigned transaction prepared on the signing workstation, inspect the fields before signing. For a booking group, assign the group ID first, split the grouped file into members, sign each member, then concatenate the signed transactions in original order for submission. [Tested F1 booking group](tests/delegation-registry.sh)

```sh
goal clerk inspect request.txn
algokey pq sign --keyfile "$F1_KEYFILE" --txfile request.txn --outfile request.signed
goal clerk rawsend --filename request.signed
```

Set the fee before signing. At the current 1,000 microAlgo base minimum, a standalone native F1 transaction requires at least 3,000 microAlgos. Review the network, sender, application ID, arguments, fee and expiry on the signing machine. Submit the signed file and wait for confirmation. The same unsigned-file workflow applies to creation, release votes, bookings and cancellations. Each vote uses the spending authority of its own current seat. Keep private key files on the signer. [Fee and signature rules](https://dev.algorand.co/concepts/transactions/signing/)

## Key provisioning

DEB and RPM packages require a valid detached signature. Supplying `--keyring` or setting `release_keyring` pins the allowed signing keys to that file. A missing keyring or an unknown signer stops verification. To authorize a rotation, verify the new fingerprint independently and replace the keyring with one containing the keys you approve. Both the publisher’s `release.sh` and the updater apply this policy to detached signatures.

With no configured keyring, the updater uses its private vendor-key cache. For an unknown signer it fetches the package-specific key from the HTTPS URL in the installed `release-sources.json`, verifies the signature and caches the verified keyring for offline retries. This trusts the HTTPS publisher to identify its current signing key. Install `gpg` and `gpgv` for this mode.

RPM also checks the embedded package signature. With a configured keyring, the updater verifies the embedded signer against that file in a temporary RPM database, even if the system already trusts the signer. With no configured keyring it accepts a system-trusted signer or verifies a missing signer using the vendor key. When the system needs the verified key, an authorized `apply` imports it and repeats the transaction check before stopping the service.

For archive and Windows FUNC installations, configuring `release_keyring` requires a valid detached signature from that keyring, even when `require_signature` is false. Setting `require_signature` to true requires both the keyring and signature. With both settings unset, published detached signatures are optional and the client skips GPG verification. Every mode verifies the upstream release origin, manifest and archive digests. Passing `--keyring` to the configuration generator sets both settings. FUNC Windows release archives currently publish a SHA-256 sidecar. For that format the release authority authenticates the build and commits its exact digest in the manifest.

## Failure handling

| Event | Automatic behavior and operator action |
|---|---|
| DNS outage, TLS failure, truncated or corrupt download | Try the remaining locally permitted sources. Bound download time, archive size and expansion. Discard failed downloads. Rehash cached content before reuse. A prior successful release lookup allows reuse of independently verified cached content. The existing daemon keeps running during staging. |
| Air-gapped or intermittent asset delivery | Preseed files in the private `state_dir/cache/` under their lowercase SHA-256 hex names, including the manifest and detached signature. Copy complete files atomically as the updater identity. First use requires the official GitHub release record or direct HTTPS verification of the bytes at the configured release channel. The updater retains GitHub records in `state_dir/official-records-v1/` and direct origin receipts in `state_dir/official-channel-v1/` for offline retries. Keep both directories under the updater’s control. Cached bytes alone cannot establish provenance. The node still needs a fresh local ledger. Verified cache hits refresh their timestamp. The updater prunes inactive cached downloads after 30 days. Refresh the modification time of older offline fixtures before preseeding them. |
| Expired APT repository key or unavailable package repository | The exact-release DEB path verifies its own detached signature and uses local dpkg/APT metadata. It can proceed during a repository outage if a trusted, valid release signature and all dependencies are available. A missing **package signing** key triggers automatic lookup. If the key source is unavailable or the published key cannot verify the package, the running node stays online and the next poll can retry. Expired, revoked and bad signatures fail verification. |
| Unlisted URL, missing upstream SHA-256, prerelease, or different upstream digest | Refuse before service shutdown, including when a matching file exists in the download cache. If upstream republishes the same tag, independently review the change before removing its cached official record and retrying. |
| Hold, broken dependencies, changed package ownership, insufficient disk, conflicting gates, stale ledger or 401/403 | Stop before service shutdown. Correct the reported condition. Later polls retry. Allow disk space for the compressed archive, staged binaries, backup and package transaction in addition to normal ledger growth. |
| Duplicate scheduler invocation | The OS releases a per-state-directory lock when the process exits. The overlapping run exits with a diagnostic. Configure a single writer per installation and keep package managers, GUI updates and simultaneous manual upgrades out of that window. |
| Interruption before activation | An atomic journal records each phase. A subsequent `apply` restores the previous file set if interrupted during a stopped-node file swap and restarts the previous node. If the machine rebooted into a partially swapped installation, the updater pauses for inspection. |
| Failure during DEB, RPM or Homebrew transaction | The journal survives. An intact previous Homebrew daemon or verified previous DEB/RPM may be restarted after a pre-install failure. A complete new package is health-checked. A mixed installation needs its package manager repaired using the verified artifact in `state_dir/work/`. Review `dpkg --audit`, `rpm -V algorand` or `brew info algorand`, as appropriate. Resume with `apply`. |
| Upgraded daemon responds but sync verification times out | The updater looks for two increasing, fresh rounds above the pre-upgrade round within the configured health window. Check the scheduled job log for the build, pre-upgrade round and last verified fresh round. The journal stays in place. Use those observations for interactive troubleshooting, then run `apply` to recheck after repair. [NoA agent](https://g.nodely.io) |
| Version/hash differs or migration may have run | Preserve the journal and staged evidence. Inspect algod and service logs, disk and ledger health. Resume with `apply` after repair. Automatic binary downgrades after activation could corrupt a migrated ledger. Use an operator-approved compatible backup if ledger recovery is needed. |

Keep the node's normal restorable backup, including participation keys and configuration. The updater's file backup is scoped to the executables it replaces. During recovery keep the same config and state directory. Preserve the journal and backups until the live process, intended hash and advancing rounds are verified. The updater does not initiate fast catchup, re-register participation keys or deploy a public application.

On Debian and Ubuntu the Algorand package enables its archive in unattended-upgrades. Put `Unattended-Upgrade::Package-Blacklist { "^algorand$"; };` in `/etc/apt/apt.conf.d/99-nodely-updater` and check the effective rules with `apt-config dump`. Install this exclusion before removing a package hold. An explicit local DEB install clears the hold even when the APT simulation accepts it.

Coordinate gate openings in batches across validators. Give each batch time to regain sync before opening the next.

If a daily source check reports a new delivery host, verify the redirect independently against the official GitHub release. Update the installed `release-sources.json` through the same administrative channel as the updater. Each `delivery_base` entry must use HTTPS and include the upstream repository ID in the path. Test the new policy on a canary before distributing it.


### Operator rollback for archive and FUNC installations

The updater keeps the previous executable set under `state_dir/previous` after a successful upgrade. An activation failure retains the same set in the active transaction. Before restoring it, establish that the previous binary supports the current ledger and data schema. The 5.0.5 → 5.1.1 upgrade migrates the participation registry to schema 2. In a private-ledger test 5.0.5 refused to start on that schema and the rollback journal was retained. A return across that boundary requires an operator recovery plan covering participation state as well as the ledger.

Run `updater.sh rollback /absolute/path/to/node.json` or `updater.ps1 rollback C:\path\to\node.json` as the scheduled identity. The command checks the configuration, installed daemon and backup digests, stops the service, restores the executables and verifies the previous build advances on the original network. An interrupted operator rollback can be resumed with `apply` or `rollback`. Successful operator rollback records the declined booking for that target in `state_dir/declined`. Subsequent polls leave the restored build running until the delegate issues a different booking (for example with a new expiry), or a different target is authorized. Grant renewal alone preserves rollback eligibility. For a backup created before booking fingerprints were recorded, retrying the same target requires the operator to remove its decline receipt after reviewing the authorization. Package-managed installations use their package manager's recovery procedure.

On Windows, the updater removes its own abandoned `nodely-*.part` and `.part.bak` replacements on the next locked run. Older updater versions used plain GUID filenames. Inspect any such files against the retained journal and backup before removing them.

Set `health_timeout` in the configuration before starting a transaction. The default is 600 seconds. Failures retain the journal for recovery. See [scheduler failure notifications](SCHEDULING.md).

### Verifying an updater release

A release maintainer sets `lib/VERSION` to the release version, commits it, and signs the corresponding tag with the designated updater release key (`security@nodely.io`, fingerprint B13C 12D9 898E 128C 1136 B022 931A B1B1 1249 1E63). The key's private half lives in the vault as `fleet://nodely-updater-release-key`; fetch it with `kpxc.py nodely-updater-release-key`, import it with `gpg --import`, and unlock it once per session, since the desktop asks for its passphrase. From a clean checkout, build the release archive and sign its checksum list using that same key.

```sh
version=$(cat lib/VERSION)
tag="v$version"
git tag -s -u "$signing_fingerprint" "$tag" -m "Nodely Updater $version"
git archive --prefix="nodely-updater-$version/" --format=tar.gz -o "nodely-updater-$version.tar.gz" "$tag"
sha256sum "nodely-updater-$version.tar.gz" > SHA256SUMS
gpg --local-user "$signing_fingerprint" --armor --detach-sign SHA256SUMS
```

Publish the archive, checksum list and detached signature together. On the node, verify `gpgv --keyring /absolute/path/to/updater-release.gpg SHA256SUMS.asc SHA256SUMS` against the independently provisioned maintainer key, then run `sha256sum -c SHA256SUMS` (`shasum -a 256 -c SHA256SUMS` on macOS). For source checkouts verify the signed tag with `git verify-tag` and check its signer fingerprint. Stop scheduling, finish any outstanding journal with the installed updater, replace the entire script and policy bundle together, run `updater.sh version` or `updater.ps1 version` and `check`, then re-enable scheduling.

### Hosts with multiple Unix installations

Pass `--installation-inventory /absolute/path/to/installations.json` to `updater.sh configure`, or set `installation_inventory` in the node configuration. Use the same inventory for each installation on that host. List every data directory, including stopped nodes, and the directory containing its actual executable. An inventory used by root must be administrator-owned.

```json
[
  {"data_dir":"/var/lib/algorand","binary_dir":"/usr/bin"},
  {"data_dir":"/home/validator/node/data","binary_dir":"/home/validator/node"}
]
```

NodeUp binds its configured data directory to a live PID, its open data lock, executable, API listener and controller, then reads that instance's participation records. It refuses to choose between installations by shell search path or home directory. A second running daemon requires an inventory and enough OS visibility to verify it. NodeUp refuses a declared sibling that shares the selected executable or data directory, even when the sibling is stopped. An undeclared stopped installation has no process to discover. Update the inventory before adding a node or reusing its binaries.

### Upgrader events at the telemetry proxy

The updater endpoints authenticate with a bearer token and return HTTP 202 when it accepts an event. The proxy emits the `telemetry.4160.upgrader` record. Its `uuid` field identifies the associated node in algod telemetry.

NodeUp reports from mainnet nodes to `https://tel.4160.nodely.io/v1/mainnet-v1.0/upgrader` and from testnet nodes to `https://tel.4160.nodely.io/v1/testnet-v1.0/upgrader`. Other networks never report. The scripts carry a built-in public token, like algod's telemetry credentials, so no per-installation token is needed. The opt-in is the selected node's effective Nodely telemetry: turn it off to stop reporting. A leftover `state_dir/updater-events.token` from older releases is ignored, and the installers' `--token` / `-Token` option is accepted but unused.

Each successful explicit scheduler install attempts one `Installed` event after registration. Refresh and removal skip this event. Without Nodely telemetry on a mainnet or testnet node, operators must use the local scheduler log to follow upgrade progress.

Current clients attach `os`, `arch`, `subsystem`, and `install_type` to every event. WSL reports Linux with subsystem `wsl`. Native hosts report `native`. The install type identifies the selected NodeKit controller or the detected DEB, RPM, Homebrew, FUNC or archive installation. An archive with an executable vendor `update.sh` reports `update-script`. When available, `algod_version` identifies the running daemon at event time. The selected manager contributes `nodekit_version` or `func_version` from local installation metadata. A stopped daemon or an unavailable manager version leaves that field absent.

The first eligible scheduler run sends a `Heartbeat`, even when no upgrade is authorized. Each installation records the time of its last HTTP 202 response for a heartbeat in `state_dir/last-reported-heartbeat`. Once 24 hours have elapsed, the next poll sends one heartbeat, even if several days were missed. If the receiver is unavailable or rejects it, the next poll retries. A manual `apply` shares the same timer. An interruption between acceptance and saving the receipt can produce a duplicate.

An apply reports intent after it finds a new authorized digest. A successful intent POST is remembered for that approval binding. Started marks entry into staging. Succeeded follows the post-upgrade health check. An error after detection can report Failed with code preparation or apply. Dry runs, checks and rollbacks do not send events. Delivery is best effort with a two-second request timeout. A machine or process interruption can leave an incomplete event sequence. Every event carries the selected node’s telemetry GUID in `uuid`, matching the UUID on its algod events. The updater reads `GUID` from the effective `logging.config` and skips reporting if it is missing, malformed or all zeros. Telemetry status flags an invalid GUID. Explicitly enabling telemetry repairs it once and preserves a valid existing GUID, including its original casing. Every event identifies the installed NodeUp build with `tag` and `git_hash`. On a tagged release, `tag` is the release tag. Between releases it is the Git description of the commit relative to the nearest reachable version tag, or `untagged` if none is available. The hash is the full Git commit ID. Release archives carry both fields in `lib/BUILD`; running directly from a checkout uses Git. For a file-copy install, copy from the exported release archive so its identity travels with the scripts. A copy with no resolvable commit logs a diagnostic and skips reporting. Upgrade lifecycle events also include their phase, approved digest and optional failure code. The receiver uses its existing IP anonymization. Authorization to upgrade still comes from the ledger.

Each tproxy edge accepts only bearer tokens whose SHA-256 digest is in its allow list. The built-in token's digest is `439667e587015096539e9ae37bc12e346135f521645ef81e20dbb87f52169139` (vault: `fleet://nodeup-updater-events-token`). Because every installation shares it, the per-token limit cannot separate nodes; the per-IP limiter is what bounds each sender. Replacing the token means a new release and a new digest on the edges before it ships.

### Monitor scheduled polls

After an apply acquires the private state lock and recognizes the state directory, it atomically updates `state_dir/last-poll.json`. The `time` field is the UTC Unix timestamp when the poll started. The outcome changes from `running` to `succeeded` or `failed`. Failures include a bounded reason such as `layout`, `authorization`, `preparation`, `apply` or `restart`, and the target SHA-256 when known. A stale timestamp indicates that no new poll acquired this installation's state. Compare it with the five-minute cadence and the maximum duration of the active job. If the file is absent, check the scheduler and its logs for failures opening the profile or state directory. A stale `running` record with a transaction journal identifies an interrupted poll.

Opted-in nodes with a known build and telemetry UUID can report a failed poll before target selection. The receiver accepts the bounded reason with an optional target. Local status remains available when the telemetry service cannot receive the event.

### Prepare an unsigned booking

On the node with the active participation keys, use the SHA-256 from the approved release, a future expiry round within every grant, and a new output file. Both clients use the profile chooser when the profile is omitted.

```sh
./updater.sh booking-request /etc/nodely-updater/node.json --target "$sha256" --expiry "$round" --window 0 --out "$PWD/booking.txn"
goal clerk inspect booking.txn
```

```powershell
.\updater.ps1 booking-request -Config $profile -TargetDigest $sha256 -ExpiryRound $round -Window 0 -OutputFile "$PWD\booking.txn"
```

Zero requests the earliest ordinary start. To request priority in a script, pass `--priority` on Unix or `-Priority` on Windows. The generator encodes this as requested value 1 in the signed call. A positive UTC hour boundary requests a specific hour. The gate validates eligibility at inclusion. The generator displays the participants, delegate, grants, target, expiry, window, storage deposit and application fee. The application call reserves a flat 257 minimum fees to cover inner transactions and opcode budget purchases. The first booking includes a separate payment with one minimum fee and the exact permit deposit. A replacement for the same scope reuses the permit. Review every transaction before transferring the unsigned file to the delegate's signer. The on-chain application rechecks the release, grants, stake and assignments when the signed transaction is included.
