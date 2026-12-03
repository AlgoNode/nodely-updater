# Release authority and validator operations

## Deploy the application

Use a funded release-authority account on the intended network. Its creator address controls approvals and removals. A multisignature creator can use Algorand's normal multisignature transaction workflow. The contract rejects application updates and deletion. Changing its code requires explicit distribution of a new app ID and client pin.

From a machine with a configured `goal` wallet and a node on that network, set `ALGORAND_DATA` to that node's data directory. Deploy once and record the confirmed app ID.

```sh
goal app create --creator "$CREATOR" \
  --approval-prog contract/approval.teal --clear-prog contract/clear.teal \
  --global-ints 0 --global-byteslices 32 --local-ints 1 --local-byteslices 2
```

This schema holds up to 32 simultaneous approved daemon hashes. Remove retired entries to free slots. Allow for the application creation minimum balance, per-account opt-in balance and transaction fees. Distribute the genesis hash independently. You can compare the `genesis_hash_b64` field of `GET /versions` with a trusted node on that network.

## Prepare and publish a release

1. Fetch the exact upstream release assets on a trusted publishing machine. Verify the vendor's signatures and fingerprints against your established release-key trust. The input archive/package supplies executables and may include privileged maintainer scripts. The publisher computes hashes from the supplied bytes. Hosts independently require those hashes and URLs to match the published upstream stable release before staging. [Algorand releases](https://github.com/algorand/go-algorand/releases) · [Windows FUNC node releases](https://github.com/GalaxyPay/go-algo-win/releases)
2. Prepare a manifest from those files. Supply the exact canonical upstream asset and signature URLs listed for the platform in `release-sources.json`. Every supplied URL must match, including entries inherited with `--extend`. The example uses an actual release filename. Adapt it to the release you intend to authorize.

```sh
v=5.1.1
file=algorand_stable_linux-amd64_${v}.deb
base=https://github.com/algorand/go-algorand/releases/download/v${v}-stable
gpgv --keyring /etc/nodely-updater/algorand-release.gpg "$file.sig" "$file"
./release.sh "$file" --version "$v" --platform linux-amd64-deb \
  --url "$base/$file" --signature "$file.sig" --signature-url "$base/$file.sig" \
  --output catalog
```

Platform keys use `linux`, `darwin` or `windows`, then `amd64` or `arm64`, then `deb`, `rpm`, `brew`, `func` or `archive`. WSL uses its Linux architecture. Run native 64-bit PowerShell for the node architecture. Generate RPM entries on a machine with RPM. For Homebrew pass the upstream node tarball plus `--formula /path/to/clean/homebrew-node/Formula/algorand.rb`. The output for each release includes the raw daemon digest and manifest digest in hex and as a `b64:` goal argument.

3. When supporting several install formats, pass `--extend catalog/<previous-digest>.json` on successive invocations. Publish the **final** JSON file under `<manifest-sha256>.json` on each configured HTTPS mirror. Every byte, including the final newline, contributes to its hash. One global entry per daemon digest can point to the same final multi-platform manifest. This matters when an archive and a package contain byte-identical daemons. For validators using different daemon hashes on separate machines, issue a gate for each digest in turn and allow its hosts to poll.
4. Set `TARGET_ARG` and `MANIFEST_ARG` to the corresponding printed `b64:...` values. Submit as creator.

```sh
goal app call --app-id "$APP_ID" --from "$CREATOR" \
  --app-arg str:approve --app-arg "$TARGET_ARG" --app-arg "$MANIFEST_ARG"
```

The global state key is the 32-byte daemon digest. The value is the 32-byte approval transaction ID followed by the 32-byte manifest digest. Reapproving a digest produces a new binding and requires a fresh validator gate.

## Authorize away from the node

Use the validator **parent account** that appears in the participation key record. Sign with its normal spending authority, including its authorized signer if rekeyed. This can happen on a separate wallet workstation connected to the same network. Participation key files stay on the node. In a wallet transaction composer the operations below are ordinary application transactions. Select the correct network, application ID and sender. For offline or hardware signing, `goal ... --out request.txn` prepares the unsigned transaction for your usual signing and submission flow.

Opt in once, then request the release. Set `EXPIRY_ROUND` to an absolute round later than the current round and no more than 30,000 rounds ahead. Allow at least an hour of rounds plus polling, catchup and staging margin. For example, current round plus 5,000 is a practical starting window on a chain producing a block every few seconds.

```sh
goal app optin --app-id "$APP_ID" --from "$VALIDATOR"
goal app call --app-id "$APP_ID" --from "$VALIDATOR" \
  --app-arg str:gate --app-arg "$TARGET_ARG" --app-arg "int:$EXPIRY_ROUND"
```

The gate call has three byte arguments in order. The first is UTF-8 `gate`, the second is the raw 32-byte daemon digest, and the third is an unsigned 8-byte big-endian expiry round. The contract only writes the sender's local state. Confirm the transaction on chain. Closing or clearing local state also clears the gate. The host checks installed participation keys and their validity intervals. If several operators share a node, **any one** of those eligible accounts can authorize it unless another eligible account requests a conflicting target. Anyone with a valid copy of the account's participation key can observe the same gate on their own host.

```sh
# Validator closes their gate.
goal app call --app-id "$APP_ID" --from "$VALIDATOR" --app-arg str:cancel
# Publisher withdraws the release for all hosts.
goal app call --app-id "$APP_ID" --from "$CREATOR" --app-arg str:remove --app-arg "$TARGET_ARG"
```

Cancellation or withdrawal takes effect at the next authorization read. Once a host stops its local node it must finish or recover the recorded operation before it can read another block.

## Key provisioning

Official releases use the developers' key for DEBs and tarballs and the Algorand RPM key for RPMs. Build a **dedicated binary OpenPGP keyring** for each package adapter. Inspect the full primary fingerprint with `gpg --show-keys --with-fingerprint <keyfile>`, compare it with your established independent trust record, then run `gpg --dearmor --output /absolute/path/to/release.gpg <keyfile>`. Provision the RPM signing key into the distro's RPM key database as well. Ship the keyring to the machine through your existing trusted administrative channel. The upstream release process identifies the key sources. [Algorand release-key publication](https://github.com/algorand/go-algorand/blob/master/scripts/release/mule/deploy/releases_page/html.tpl) · [NodeKit's primary-key validation](https://github.com/algorandfoundation/nodekit/blob/v1.7.1/internal/algod/linux/apt.go)

Package adapters always require a good detached signature. RPM also requires a valid embedded signature. Archive or FUNC installations can require a detached signature by setting `require_signature` to true and providing `release_keyring`. Passing `--keyring` to the configuration generator sets both. FUNC Windows release archives currently publish a SHA-256 sidecar. For that format the release authority authenticates the build and commits its exact digest in the manifest.

## Failure handling

| Event | Automatic behavior and operator action |
|---|---|
| DNS outage, TLS failure, truncated or corrupt download | Try the remaining locally permitted sources. Bound download time, archive size and expansion. Discard failed downloads. Rehash cached content before reuse. A prior successful release lookup allows reuse of independently verified cached content. The existing daemon keeps running during staging. |
| Air-gapped or intermittent asset delivery | Preseed files in the private `state_dir/cache/` under their lowercase SHA-256 hex names, including the manifest and detached signature. Copy complete files atomically as the updater identity. First use of a version requires HTTPS access to the official GitHub release API. The updater retains its verified release record in the separate private `state_dir/official-records-v1/` directory for offline retries. Keep that directory under the updater’s control. Cached bytes alone cannot establish provenance. The node still needs a fresh local ledger. Retire old cache entries between polls to reclaim space. |
| Expired APT repository key or unavailable package repository | The exact-release DEB path verifies its own detached signature and uses local dpkg/APT metadata. It can proceed during a repository outage if a trusted, valid release signature and all dependencies are available. An expired, revoked or unknown **release signing** key blocks the install. Verify renewed key material and replace the dedicated keyring through your trusted administrative process. |
| Unlisted URL, missing upstream SHA-256, prerelease, or different upstream digest | Refuse before service shutdown, including when a matching file exists in the download cache. If upstream republishes the same tag, independently review the change before removing its cached official record and retrying. |
| Hold, broken dependencies, changed package ownership, insufficient disk, conflicting gates, stale ledger or 401/403 | Stop before service shutdown. Correct the reported condition. Later polls retry. Allow disk space for the compressed archive, staged binaries, backup and package transaction in addition to normal ledger growth. |
| Duplicate scheduler invocation | The OS releases a per-state-directory lock when the process exits. The overlapping run exits with a diagnostic. Configure a single writer per installation and keep package managers, GUI updates and simultaneous manual upgrades out of that window. |
| Interruption before activation | An atomic journal records each phase. A subsequent `apply` restores the previous file set if interrupted during a stopped-node file swap and restarts the previous node. If the machine rebooted into a partially swapped installation, the updater pauses for inspection. |
| Failure during DEB, RPM or Homebrew transaction | The journal survives. An intact, verified previous DEB/RPM may be restarted after a pre-install failure. A complete new package is health-checked. A mixed installation needs its package manager repaired using the verified artifact in `state_dir/work/`. Review `dpkg --audit`, `rpm -V algorand` or `brew info algorand`, as appropriate. Resume with `apply`. |
| Upgraded daemon responds but sync verification times out | The updater looks for two increasing, fresh rounds above the pre-upgrade round within 120 seconds. Check the scheduled job log for the build, pre-upgrade round and last verified fresh round. The journal stays in place. Use those observations for interactive troubleshooting, then run `apply` to recheck after repair. [NoA agent](https://g.nodely.io) |
| Version/hash differs or migration may have run | Preserve the journal and staged evidence. Inspect algod and service logs, disk and ledger health. Resume with `apply` after repair. Automatic binary downgrades after activation could corrupt a migrated ledger. Use an operator-approved compatible backup if ledger recovery is needed. |

Keep the node's normal restorable backup, including participation keys and configuration. The updater's file backup is scoped to the executables it replaces. During recovery keep the same config and state directory. Preserve the journal and backups until the live process, intended hash and advancing rounds are verified. The updater does not initiate fast catchup, re-register participation keys or deploy a public application.
