# Pinned Algorand keys for binary-only releases (2026-12-10)

`lib/algorand-keys.gpg` holds the two Algorand signing keys that NodeUp accepts for binary-only releases
(B087) and for early installs whose manifest entry has a signature. `release-sources.json` names their primary
fingerprints under `algorand_keys`. The client never fetches a key and never uses the profile keyring for these
checks (`verify_pinned_signature` in `lib/sources.sh`).

## Keys

| Role | Primary fingerprint | Signing subkey | Signs |
|---|---|---|---|
| `release` | `611DE94A396F01359C72AF56EDACD29DA10A4EA6` (dev@algorand.com) | `A2696A69562A3F158F5DD446F1C9063D88DB5791` (created 2026-10-31, expires 2030-10-30) | `.tar.gz`, `.deb`, hashes files |
| `rpm` | `1393C1B569ED363091FDBB6622999ED991A8BA41` (Algorand RPM <rpm@algorand.com>) | none: the primary signs | `.rpm` |

The ring is `gpg --export-options export-minimal --export` of both keys: 3679 bytes,
sha256 `dedeb30f702d5f1ac89a19db80c3ebcc86659c772ce02a3a5c0778e16b926b27`.

## Fingerprint confirmation (two or more independent sources each)

Release key `611DE94A…4EA6`:
1. `https://releases.algorand.com/key.pub`, fetched over TLS (the URL in `release-sources.json`). It carries the
   primary key and the current signing subkey `A2696A69…5791`.
2. `keyserver.ubuntu.com`: the same primary fingerprint (with older subkeys only).
3. `algorandfoundation/devportal`, the manual installation page: lists `611DE94A396F01359C72AF56EDACD29DA10A4EA6`
   and the subkey `A2696A69562A3F158F5DD446F1C9063D88DB5791`.
4. `algorandfoundation/nodekit`, `internal/algod/linux/apt.go`: `algorandPrimaryFingerprint` is the same value.

RPM key `1393C1B5…BA41`:
1. `https://releases.algorand.com/rpm/rpm_algorand.pub`, fetched over TLS (UID "Algorand RPM <rpm@algorand.com>").
2. This repo's own record from commit 47d80e6 (2026-12-03): the RPM key fingerprint in docs/TESTING.md and
   docs/REFERENCE.md, recorded from earlier RPM installs.
3. `algorand/go-algorand`, `scripts/release/mule/sign/sign.sh` and `scripts/release/mule/verify/task.sh`: `.tar.gz`
   and `.deb` files are detached-signed by dev@algorand.com, `.rpm` files by `gpg -u rpm@algorand.com`, which is the
   UID of this key.

Public key servers (keyserver.ubuntu.com, keys.openpgp.org, keys.mailvelope.com) returned 404 for the RPM key;
pgp.mit.edu returned 503.

## Who signed the 5.1.1 files

GitHub release `v5.1.1-stable` (not a draft, not a prerelease). Issuer of every `.sig`, read with `gpg --list-packets`:

| Files | Issuer | Key |
|---|---|---|
| `algorand-5.1.1-1.{x86_64,aarch64}.rpm`, `algorand-devtools-5.1.1-1.{x86_64,aarch64}.rpm` | `1393C1B5…BA41` | rpm |
| `algorand{,-devtools}_stable_linux-{amd64,arm64}_5.1.1.deb` | `A2696A69…5791` | release (subkey) |
| `node_`, `tools_`, `install_stable_linux-{amd64,arm64}_5.1.1.tar.gz` | `A2696A69…5791` | release (subkey) |
| `node_`, `tools_`, `install_stable_darwin-universal_5.1.1.tar.gz` | `A2696A69…5791` | release (subkey) |
| `hashes_stable_{linux_amd64,linux_arm64,darwin_universal}_5.1.1` | `A2696A69…5791` | release (subkey) |

Verified with `gpgv --keyring lib/algorand-keys.gpg` (VALIDSIG, primary fingerprint in field 12):
the three hashes files, `install_stable_linux-amd64` and `install_stable_darwin-universal`,
`algorand-devtools-5.1.1-1.x86_64.rpm` (primary `1393C1B5…`), the `algorand-devtools` amd64 deb, and the full
`node_stable_linux-amd64_5.1.1.tar.gz` (sha256 `d4b1519ab3e7270591e5c0feccc573c23545b85e31208aa52874c5f3740ea2f5`,
signed 2026-11-18, primary `611DE94A…`). Each sha256 matched the GitHub asset digest. The hashes files list the
digests of the node archives, debs and rpms.

`tests/fixtures/algorand-signatures/` keeps the signed `hashes_stable_linux_amd64_5.1.1` and its `.sig`;
`tests/archive-signatures.sh` checks that the pinned ring verifies it and that the ring's primary keys are exactly
`algorand_keys`.

## Platforms with no signed file

- **macOS per-architecture builds**: `node_stable_darwin-amd64_5.1.1.tar.gz` and `node_stable_darwin-arm64_5.1.1.tar.gz`
  have no `.sig`. Only the darwin-universal files are signed. `release-sources.json` lists darwin-universal first
  for every darwin platform, so a binary-only release for macOS must use the universal archive.
- **Windows**: the GalaxyPay `go-algo-win` v5.1.1 assets are only `node.tar.gz` and `.sha256`, with no Algorand
  signature. Windows refuses binary-only releases (the PowerShell stage).
- **Homebrew** (darwin-*-brew): the formula installs the universal archive; the same signature applies.

## The older macOS signer

`tests/results/macos-26.7.3-2026-12-08.md` notes that the 5.0.4 darwin `.sig` was made by
`F321C257B7CC77F631EE89C3007CB592A5D131FE`, which the current `key.pub` does not carry. 5.0.5 and 5.1.1 verify
with `611DE94A…`. That key is not pinned: a binary-only release signed by it would be refused.
