# Release authority and validator operations

## Deploy the application

Deploy from a funded account. Creation sets the first roster and guardian. Subsequent authority comes from the current roster. The creator address remains part of the updater’s deployment identity. Changing the immutable programs requires a new application ID, new pins, and fresh validator opt-ins. Clients with the previous pins reject this version and vice versa.

Set `RETI_REGISTRY=2714516089` on mainnet. For private nets supply the test registry ID or zero to disable Réti. Set `ADMINS` to a JSON array of 3, 5, 7, 9 or 11 distinct, nonzero Algorand addresses, and `GUARDIAN` to a nonzero address. Every occupied seat counts toward the majority. Verify each address and who controls its spending key. Use the same network for building, signing and confirming each transaction.

```sh
goal app method --create --from "$CREATOR" --method 'create(address[],address,uint64)void' \
  --arg "$ADMINS" --arg "$(jq -Rn --arg a "$GUARDIAN" '$a')" --arg "$RETI_REGISTRY" \
  --approval-prog contract/approval.teal --clear-prog contract/clear.teal \
  --extra-pages 1 --global-ints 5 --global-byteslices 24 --local-ints 2 --local-byteslices 4 --fee 20000
```

Record and distribute the confirmed application ID, creator and genesis hash. Fund the application account before the first approval. There are 64 release entries shared across platforms, independent of roster size. At a box minimum balance of 2,500 + 400 microAlgos per key and value byte, each release box needs 41,300 microAlgos. The 2,800-byte calendar costs 1,125,700 microAlgos when first used. Allow additional balance for outstanding per-node receipts and the application account minimum. The fee above is a private-ledger-tested budget at a 1,000 microAlgo base fee. Simulate for the deployed network and signing scheme, especially for creation and roster changes. [Algorand TypeScript source](contract/updater.algo.ts) · [ARC-56 interface](contract/Updater.arc56.json)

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

Use the validator **parent account** that appears in the participation key record. Sign with its normal spending authority, including its authorized signer if rekeyed. This can happen on a separate wallet workstation connected to the same network. Participation key files stay on the node. In a wallet transaction composer the operations below are ordinary application transactions. Select the correct network, application ID and sender. For offline or hardware signing, `goal ... --out request.txn` prepares the unsigned transaction for your usual signing and submission flow.

Opt in once, then request the release. Set `EXPIRY_ROUND` to an absolute round later than the current round and no more than 60,000 rounds ahead. Choose an expiry that covers the booked start and staging time.

```sh
goal app optin --app-id "$APP_ID" --from "$VALIDATOR"
# Refresh app.json after approval or resume. Confirm the selected manifest before signing.
BOX_QUERY=$(printf '%s' "$RELEASE_BOX" | jq -sRr @uri)
BINDING=$(curl -fsS -H "X-Algo-API-Token: $ALGOD_TOKEN" "$ALGOD_URL/v2/applications/$APP_ID/box?name=b64:$BOX_QUERY" | jq -er .value)
# On the signing workstation, encode b followed by the raw parent public key.
BOOKING_BOX=$(python3 -c 'import base64,sys; print(base64.b64encode(b"b"+base64.b32decode(sys.argv[1]+"======")[:32]).decode())' "$VALIDATOR")
RESOURCES=(--box "b64:$RELEASE_BOX" --box "b64:$BOOKING_BOX" --box str:calendar)
APPROVED_MANIFEST=$(printf '%s' "$BINDING" | openssl base64 -A -d | tail -c 32 | openssl base64 -A)
test "$APPROVED_MANIFEST" = "${MANIFEST_ARG#b64:}" || exit 1
APPROVAL=$(printf '%s' "$BINDING" | openssl base64 -A -d | head -c 32 | openssl base64 -A | jq -Rs .)
CONSENT=$(jq -ce '.params."global-state"[] | select(.key=="Y29uc2VudA==") | .value.bytes' app.json)
GATE='gate(byte[32],byte[32],byte[32],uint64)void'
goal app method --app-id "$APP_ID" --from "$VALIDATOR" --method "$GATE" "${RESOURCES[@]}" \
  --arg "$TARGET" --arg "$APPROVAL" --arg "$CONSENT" --arg "$EXPIRY_ROUND" --fee 100000
```

The validator signs the exact release approval transaction ID, the current creation/resume transaction ID, and the expiry round. Withdrawing or reapproving the release, or pausing and resuming, invalidates the corresponding earlier consent. Closing or clearing local state also clears the gate. The host compares the registered vote and selection keys to a single local participation record and checks both validity intervals at the decision round. For a co-hosted native node representing at most 1% in aggregate, any eligible account can authorize its upgrade. Larger nodes require a permit covering all participating parents on the host. Conflicting release requests stop the poll. Anyone with a valid copy of the account's participation key can use the same gate on their own host. [Upgrade scenarios](SCENARIOS.md)

```sh
# Validator closes their gate.
goal app method --app-id "$APP_ID" --from "$VALIDATOR" --method 'cancel()void' --box "b64:$BOOKING_BOX" --box str:calendar
# Each admin voting to withdraw uses the same current sequence and target.
goal app method --app-id "$APP_ID" --from "$ADMIN" --method 'removeRelease(uint64,byte[32])void' --box "b64:$RELEASE_BOX" --fee 20000 --arg "$SEQ" --arg "$TARGET"
```

Cancellation or withdrawal takes effect at the next authorization read. Once a host stops its local node it must finish or recover the recorded operation before it can read another block.

## Book an upgrade window

The node polls every five minutes and reads the chain. Submit booking transactions from the owner's signing workstation. Select `requested=0` for the first available UTC hour or supply the Unix timestamp of a chosen UTC hour boundary. A full or out-of-range explicit request fails atomically and preserves any earlier reservation.

| Node share of online stake at consent | Start assigned by contract | Operator action |
|---|---|---|
| Up to and including 1% | Consent timestamp plus a deterministic 0–299 seconds | Request the first available start. The gate remains valid through its expiry round. |
| Above 1%, through 10% | A five-minute window within the next 24 hours | Use the first available hour or request a specific hour. After a missed window, submit fresh consent. |
| Above 10% on one node | No single reservation fits | Independently operated nodes can book for their respective stake. |

The contract sums AVM voter balances for the signed membership at the protocol’s balance lookback, divides by online stake for the agreement round and rounds up to millionths. [AVM stake semantics](https://dev.algorand.co/concepts/smart-contracts/avm/)

Across all releases, an hour can reserve at most 100,000 millionths. For booked nodes the contract also charges up to 0.1% of the measured share as room for rewards and balance growth, limited to the remaining capacity of that hour. A 6% node normally reserves 6.006%. Within that hour the contract selects the five-minute start with the least nearby booked stake, weighting the closest starts most heavily and including neighboring hours. Ties take the earliest start. The client checks local participation, live stake and the release again before shutdown. A change that puts the node above its reserved share requires fresh consent. An unopened reservation can be cancelled or replaced. Once its window opens, the hour retains its charge even if the owner cancels. Clear-state removes native consent and retains the durable booking charge until cancellation, replacement or hour rollover.

The cap covers scheduled starts for large nodes. Small validators, upgrades that run past their hour, and unrelated downtime also affect the stake offline at any moment. The contract has no completion signal from the updater.

**Native shared nodes.** Sort the raw 32-byte parent public keys by unsigned byte value and concatenate them into `members`. Each additional parent opts in and signs `delegate(address,byte[32])void` with the booking parent and SHA-256 of those exact bytes. The booking parent must appear in the list. Call `bookNative(byte[32],byte[32],byte[32],uint64,byte[],uint64)void` with target, approval ID, consent generation ID, expiry round, base64 members and requested hour. Supply the same boxes as the singleton call and add the other parent accounts and their local state as transaction resources. Replacing a delegation changes who may issue the next booking.

**Réti nodes.** Configure the host with `--reti-validator ID --reti-node N` (PowerShell `-RetiValidator ID -RetiNode N`). Node numbers are 1 through 8. The validator owner signs `bookReti(byte[32],byte[32],byte[32],uint64,uint64,uint64,byte[24],uint64)void` with the same four release arguments, validator ID, node number, its three pool application IDs encoded as unsigned big-endian uint64s, and requested hour. Preserve the registry order and empty slots. The contract calls the pinned registry for the current owner and assignments. The updater reads the registry box again before shutdown. An ownership transfer or reassignment invalidates the receipt. The manager alone cannot consent. [Réti registry](https://github.com/algorandfoundation/reti)

For Réti supply the registry application, its box `v || uint64(validator)`, the pool application accounts, the release box, `calendar`, and the updater boxes `r || uint64(validator) || uint64(node)` and `b || r || uint64(validator) || uint64(node)`. All numeric components use big-endian order. The current owner can sign `cancelReti(uint64,uint64)void` with the same registry and booking resources. Simulate the complete call to establish resource references, box I/O and pooled fees before signing. The examples budget 100,000 microAlgos for a booking on a private ledger. The owner pays the transaction fee. [Executable signing examples](tests/bookings.sh)

## Sign contract transactions with native F1

Each admin, guardian or validator can sign with a native Falcon-1024 account or an account previously rekeyed to F1. The application authenticates roles by sender. Algod verifies the signature envelope. Application approval calls require zero `RekeyTo`. Clear-state is a protocol-level exit and discards the sender’s consent. The application never issues an inner rekey. [Algorand transaction signing](https://dev.algorand.co/concepts/transactions/signing/)

To sign the validator call above offline, prepare the unsigned transaction, transfer it to the signing machine, inspect it and sign it. Submit the signed file from a connected machine.

```sh
goal app method --app-id "$APP_ID" --from "$VALIDATOR" --method "$GATE" "${RESOURCES[@]}" \
  --arg "$TARGET" --arg "$APPROVAL" --arg "$CONSENT" --arg "$EXPIRY_ROUND" --fee 100000 --out gate.txn
algokey pq sign --keyfile "$F1_KEYFILE" --txfile gate.txn --outfile gate.signed
goal clerk inspect gate.signed
goal clerk rawsend --filename gate.signed
```

Set the fee before signing. At the current 1,000 microAlgo base minimum, a standalone native F1 transaction requires at least 3,000 microAlgos. Review the network, sender, application ID, arguments, fee and expiry on the signing machine. Submit the signed file and wait for confirmation. The same unsigned-file workflow applies to creation, approve, remove, opt-in, cancel, close-out and clear-state. Each vote uses the spending authority of its own current seat. Keep private key files on the signer. [Fee and signature rules](https://dev.algorand.co/concepts/transactions/signing/)

## Key provisioning

DEB and RPM packages require a valid detached signature. The updater first tries the configured release keyring, then its private vendor-key cache. If the signer is missing, it fetches the key from the package-specific HTTPS URL in the installed `release-sources.json`, verifies the signature and caches the verified keyring for offline retries. This trusts the HTTPS publisher to identify its current signing key. Install `gpg` and `gpgv` for automatic recovery. The publisher’s `release.sh` uses the same lookup.

RPM also checks the embedded package signature. When its signer is missing from the system RPM database, the updater verifies the package in a temporary RPM database. Only an authorized `apply` imports the matching key into the system RPM database and repeats the normal transaction check before stopping the service.

Archive or FUNC installations can require a detached signature by setting `require_signature` to true and providing `release_keyring`. Passing `--keyring` to the configuration generator sets both. FUNC Windows release archives currently publish a SHA-256 sidecar. For that format the release authority authenticates the build and commits its exact digest in the manifest.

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

The updater keeps the previous executable set under `state_dir/previous` after a successful upgrade. An activation failure retains the same set in the active transaction. Before restoring it, close the release gate, suspend the scheduler, and establish that the previous binary supports the current ledger and data schema. The 5.0.5 → 5.1.1 upgrade migrates the participation registry to schema 2. In a private-ledger test 5.0.5 refused to start on that schema and the rollback journal was retained. A return across that boundary requires an operator recovery plan covering participation state as well as the ledger.

Run `updater.sh rollback /absolute/path/to/node.json` or `updater.ps1 rollback C:\path\to\node.json` as the scheduled identity. The command checks the configuration, installed daemon and backup digests, stops the service, restores the executables and verifies the previous build advances on the original network. An interrupted operator rollback can be resumed with `apply` or `rollback`. Package-managed installations use their package manager's recovery procedure.

On Windows, the updater removes its own abandoned `nodely-*.part` and `.part.bak` replacements on the next locked run. Older updater versions used plain GUID filenames. Inspect any such files against the retained journal and backup before removing them.

Set `health_timeout` in the configuration before starting a transaction. The default is 600 seconds. Failures retain the journal for recovery. See [scheduler failure notifications](SCHEDULING.md).

### Verifying an updater release

A release maintainer sets `lib/VERSION` to the release version, commits it, and signs the corresponding tag with the designated updater release key. From a clean checkout, build the release archive and sign its checksum list using that same key.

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

A local test of tproxy revision `6e1bfa5` passed synthetic `/Upgrader/Intent`, `/Upgrader/Started`, `/Upgrader/Succeeded` and `/Upgrader/Failed` events through the same parser used for algod. All four produced the existing `telemetry.4160.all` record with the event name preserved. HTTP POST with JSON is technically sufficient. The current ingress checks HTTP Basic authentication and a mainnet path. Shared client credentials cannot establish which process originated an event.

NodeUp supports opt-in mainnet reporting at `https://tel.4160.nodely.io/v1/mainnet-v1.0/upgrader`. Obtain a separate updater token provisioned on the telemetry edges. Store its 64 lowercase hex characters in `state_dir/updater-events.token`. On Unix the updater account must own the file with mode 0400 or 0600. On Windows restrict the file ACL to the updater account, SYSTEM and Administrators. Remove the file to opt out. The selected node must also have effective Nodely telemetry enabled.

The first eligible scheduler run sends a `Heartbeat`, even when no upgrade is authorized. Each installation records the time of its last HTTP 202 response for a heartbeat in `state_dir/last-reported-heartbeat`. Once 24 hours have elapsed, the next poll sends one heartbeat, even if several days were missed. If the receiver is unavailable or rejects it, the next poll retries. A manual `apply` shares the same timer. An interruption between acceptance and saving the receipt can produce a duplicate.

An apply reports intent after it finds a new authorized digest. A successful intent POST is remembered for that approval binding. Started marks entry into staging. Succeeded follows the post-upgrade health check. An error after detection can report Failed with code preparation or apply. Dry runs, checks and rollbacks do not send events. Delivery is best effort with a two-second request timeout. A machine or process interruption can leave an incomplete event sequence. Every event identifies the installed NodeUp build with `tag` and `git_hash`. On a tagged release, `tag` is the release tag. Between releases it is the Git description of the commit relative to the nearest reachable version tag, or `untagged` if none is available. The hash is the full Git commit ID. Release archives carry both fields in `lib/BUILD`; running directly from a checkout uses Git. For a file-copy install, copy from the exported release archive so its identity travels with the scripts. A copy with no resolvable commit logs a diagnostic and skips reporting. Upgrade lifecycle events also include their phase, approved digest and optional failure code. The receiver uses its existing IP anonymization. Authorization to upgrade still comes from the ledger.

Each tproxy edge requires a scoped bearer token and permits four immediate requests per token, replenishing one every five minutes. A separate IP limiter covers all attempts. Provision the verifier hashes and roll out the receiver before issuing tokens to clients.
