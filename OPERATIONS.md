# Release authority and validator operations

## Deploy the application

Deploy from a funded account. Creation sets the first roster and guardian. Subsequent authority comes from the current roster. The creator address remains part of the updater’s deployment identity. Changing the immutable programs requires a new application ID, new pins, and fresh validator opt-ins. Clients with the previous pins reject this version and vice versa.

Set `ADMINS` to a JSON array of 3, 5, 7, 9 or 11 distinct, nonzero Algorand addresses, and `GUARDIAN` to a nonzero address. Every occupied seat counts toward the majority. Verify each address and who controls its spending key. Use the same network for building, signing and confirming each transaction.

```sh
goal app method --create --from "$CREATOR" --method 'create(address[],address)void' \
  --arg "$ADMINS" --arg "$(jq -Rn --arg a "$GUARDIAN" '$a')" \
  --approval-prog contract/approval.teal --clear-prog contract/clear.teal \
  --global-ints 4 --global-byteslices 56 --local-ints 2 --local-byteslices 2 --fee 13000
```

Record and distribute the confirmed application ID, creator and genesis hash. The schema reserves room for 32 approved releases even at the largest roster. The fee above is a private-ledger-tested budget at a 1,000 microAlgo base fee. Simulate for the deployed network and signing scheme, especially for creation and roster changes. [Algorand TypeScript source](contract/updater.algo.ts) · [ARC-56 interface](contract/Updater.arc56.json)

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

3. When supporting several install formats, pass `--extend catalog/<previous-digest>.json` on successive invocations. Publish the **final** JSON file under `<manifest-sha256>.json` on each configured HTTPS mirror. Every byte, including the final newline, contributes to its hash. One global entry per daemon digest can point to the same final multi-platform manifest. This matters when an archive and a package contain byte-identical daemons. For validators using different daemon hashes on separate machines, issue a gate for each digest in turn and allow its hosts to poll.
4. Set `TARGET_ARG` and `MANIFEST_ARG` to the printed `b64:...` values. Each voting admin submits the following with the same sequence and hashes. ARC-4 byte arrays are JSON base64 strings in `goal app method`.

```sh
TARGET=$(jq -Rn --arg x "${TARGET_ARG#b64:}" '$x')
MANIFEST=$(jq -Rn --arg x "${MANIFEST_ARG#b64:}" '$x')
goal app method --app-id "$APP_ID" --from "$ADMIN" \
  --method 'approveRelease(uint64,byte[32],byte[32])void' --arg "$SEQ" --arg "$TARGET" --arg "$MANIFEST"
```

The global state key is the 32-byte daemon digest. The value is the 32-byte approval transaction ID followed by the 32-byte manifest digest. Reapproving a digest produces a new binding and requires a fresh validator gate.

## Authorize away from the node

Use the validator **parent account** that appears in the participation key record. Sign with its normal spending authority, including its authorized signer if rekeyed. This can happen on a separate wallet workstation connected to the same network. Participation key files stay on the node. In a wallet transaction composer the operations below are ordinary application transactions. Select the correct network, application ID and sender. For offline or hardware signing, `goal ... --out request.txn` prepares the unsigned transaction for your usual signing and submission flow.

Opt in once, then request the release. Set `EXPIRY_ROUND` to an absolute round later than the current round and no more than 30,000 rounds ahead. Allow at least an hour of rounds plus polling, catchup and staging margin. For example, current round plus 5,000 is a practical starting window on a chain producing a block every few seconds.

```sh
goal app optin --app-id "$APP_ID" --from "$VALIDATOR"
# Refresh app.json after approval or resume. Confirm the selected manifest before signing.
BINDING=$(jq -er --arg t "${TARGET_ARG#b64:}" '.params."global-state"[] | select(.key==$t) | .value.bytes' app.json)
APPROVED_MANIFEST=$(printf '%s' "$BINDING" | openssl base64 -A -d | tail -c 32 | openssl base64 -A)
test "$APPROVED_MANIFEST" = "${MANIFEST_ARG#b64:}" || exit 1
APPROVAL=$(printf '%s' "$BINDING" | openssl base64 -A -d | head -c 32 | openssl base64 -A | jq -Rs .)
CONSENT=$(jq -ce '.params."global-state"[] | select(.key=="Y29uc2VudA==") | .value.bytes' app.json)
GATE='gate(byte[32],byte[32],byte[32],uint64)void'
goal app method --app-id "$APP_ID" --from "$VALIDATOR" --method "$GATE" \
  --arg "$TARGET" --arg "$APPROVAL" --arg "$CONSENT" --arg "$EXPIRY_ROUND"
```

The validator signs the exact release approval transaction ID, the current creation/resume transaction ID, and the expiry round. Withdrawing or reapproving the release, or pausing and resuming, invalidates the corresponding earlier consent. Closing or clearing local state also clears the gate. The host compares the registered vote and selection keys to a single local participation record and checks both validity intervals at the decision round. If several operators share a node, **any one** of those eligible accounts can authorize it unless another eligible account requests a conflicting target. Anyone with a valid copy of the account's participation key can use the same gate on their own host. [Upgrade scenarios](SCENARIOS.md)

```sh
# Validator closes their gate.
goal app method --app-id "$APP_ID" --from "$VALIDATOR" --method 'cancel()void'
# Each admin voting to withdraw uses the same current sequence and target.
goal app method --app-id "$APP_ID" --from "$ADMIN" --method 'removeRelease(uint64,byte[32])void' --arg "$SEQ" --arg "$TARGET"
```

Cancellation or withdrawal takes effect at the next authorization read. Once a host stops its local node it must finish or recover the recorded operation before it can read another block.

## Sign contract transactions with native F1

Each admin, guardian or validator can sign with a native Falcon-1024 account or an account previously rekeyed to F1. The application authenticates roles by sender. Algod verifies the signature envelope. Application approval calls require zero `RekeyTo`. Clear-state is a protocol-level exit and discards the sender’s consent. The application never issues an inner rekey. [Algorand transaction signing](https://dev.algorand.co/concepts/transactions/signing/)

To sign the validator call above offline, prepare the unsigned transaction, transfer it to the signing machine, inspect it and sign it. Submit the signed file from a connected machine.

```sh
goal app method --app-id "$APP_ID" --from "$VALIDATOR" --method "$GATE" \
  --arg "$TARGET" --arg "$APPROVAL" --arg "$CONSENT" --arg "$EXPIRY_ROUND" --fee 3000 --out gate.txn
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
