# One-command release manifests for 5.1.1, 2026-12-10

`release-version.sh` built both 5.1.1 sets from the official files. Read-only: nothing was proposed or sent to any network.

## Setup

- Container `ubuntu:24.04` with `jq` 1.7.1 (Ubuntu package; `jq --version` prints `jq-1.7`), `openssl` 3.0.13, `curl` 8.5.0, `gpgv` 2.4.4, `dpkg`, `rpm` 4.18.2, `git` 2.43.0, bash 5.2. The repository was mounted read-only; the run used a non-root user.
- Keyring: the release key from `.signing_keys.release` and the RPM key from `.signing_keys.rpm` in `release-sources.json`, both fetched over TLS and **not pinned**. Fingerprints: `611D E94A 396F 0135 9C72 AF56 EDAC D29D A10A 4EA6` (release), `1393 C1B5 69ED 3630 91FD BB66 2299 9ED9 91A8 BA41` (RPM).
- The RPM `.sig` files are signed by the RPM key, not the release key. A keyring with only the release key stops at `linux-amd64-rpm` with `release signature not verified by configured keyring`.
- Tap: `algorandfoundation/homebrew-node` at `26df80823f4bb5c82b0e74ff83f1486792748c2d` ("Update Algorand version to 5.1.1") for the first run, and a copy at `main` (`b969d80c35f81f0712b8001b4735ad31a3150ade`, one later commit that does not touch the formula) for the second run. `release-version.sh` fetched `main` from GitHub for each run.

## Commands

```sh
# Run from a folder that holds files/, out/, tap/ and keyring/; REPO is the nodely-updater checkout.
"$REPO/release-version.sh" 5.1.1 --set algorand --files files --output out \
  --keyring "$PWD/keyring/algorand-release.gpg" --tap tap --download
"$REPO/release-version.sh" 5.1.1 --set func-windows --files files --output out --download
```

`keyring/algorand-release.gpg` holds both the release key and the RPM key (built like `algorand.gpg` in [GOVERNANCE](../../docs/GOVERNANCE.md#one-command-per-version)). All files were already present, so `--download` checked each one against the release record's SHA-256 and downloaded nothing.

The second run used the same commands without `--download`, the tap copy at `main`, a fresh work directory and another output folder.

## Results

| Set | Platforms | Manifest SHA-256 | Deposit (microAlgo) |
|---|---|---|---|
| `algorand` | 14 | `a5356787b01c22c8ff67c84913a1770e69831a02da43bb2911dc556bf4430027` | 63,700 |
| `func-windows` | 1 | `dbd28cf52756a03c81f0f8c6efd9d07cce2c48e094d5da293a448d4523699c89` | 38,100 |

`algod` lines:

```text
algod 1a9bdb123fe12ed183dc6275e4f2e4e44d63e2bdc816091a1b18109320026721 b64:GpvbEj/hLtGD3GJ15PLk5E1j4r3IFgkaGxgQkyACZyE= linux-arm64-archive,linux-arm64-deb,linux-arm64-func,linux-arm64-rpm
algod 9b45c6d67f995f6815323939776ee3a04e405fd8bc205fb4750422611058c7c6 b64:m0XG1n+ZX2gVMjk5d27joE5AX9i8IF+0dQQiYRBYx8Y= linux-amd64-archive,linux-amd64-deb,linux-amd64-func,linux-amd64-rpm
algod cdc9bcd836c2f29b75ba7e304a698ffa56a949adc9f7351d379e3a5e249ea9d0 b64:zcm82DbC8pt1un4wSmmP+lapSa3J9zUdN546XiSeqdA= darwin-amd64-archive,darwin-amd64-brew,darwin-amd64-func,darwin-arm64-archive,darwin-arm64-brew,darwin-arm64-func
algod fcfc845918d303e650d30d978e0ddd24248eba684af1681e53062f7f2d8ee69b b64:/PyEWRjTA+ZQ0w2Xjg3dJCSOumhK8WgeUwYvfy2O5ps= windows-amd64-func
```

- The four digests equal the separately measured 5.1.1 values: three in `algorand`, one in `func-windows`.
- The `digests` line of `algorand` equals the [Propose a release](../../docs/GOVERNANCE.md#propose-a-release) step 1-2 computation with `jq unique`.
- Homebrew entries: `tap_commit` `26df808…` (the last commit that changed the formula), `formula_sha256` `56c31f1c513015160a7631267c0ceb3085666271159797b4e07df74eb12d161b`. The same with the tap at `main` (`b969d80`).

Reproduction:

- Second run, tap at `main` (`b969d80`), fresh work directory, no download: both manifest digests and both `proposal.json` files identical (`diff -r` of the output folders).
- jq 1.8.1 (outside the container) rebuilt `func-windows` with the same digest, and `jq .` re-prints both manifests byte for byte. The `algorand` set was not rebuilt with jq 1.8.1 (no `rpm` there).

## Time, disk, API calls

| Item | Value |
|---|---|
| First build with downloads (earlier session) | `algorand` stopped after 111 s (missing RPM key, downloads included); rerun 92 s, `func-windows` 12 s with its download |
| Build with `--download`, files present (hash check of every file) | `algorand` 100 s, `func-windows` 9 s |
| Build without `--download` | `algorand` 90 s, `func-windows` 8 s |
| Files kept | 1.74 GB (15 files: 7 assets and 7 `.sig` for `algorand`, `node.tar.gz`) |
| Peak disk of the lab folder | 2.17 GB (files 1.74 GB, work directories up to about 0.42 GB; sampled every 2 s) |
| GitHub API calls | 2 per set with `--download` (download and `release.sh`), 1 per set without. Final runs: 6 (4 with `--download`, 2 without). Earlier session: 9 (failed first attempt 2, first build 4, second build 2, jq 1.8.1 check 1). All under 60 per hour |
| Tap fetches | 1 `git fetch` of `main` per `algorand` build with `--tap` (not counted against the API limit) |

## Limits

- The digest depends on the last tap commit that changed the formula when Homebrew entries are included; it is stored as `tap_commit`. Tap commits that do not touch the formula do not change it.
- It depends on `jq`'s output format (recorded with jq 1.7.1) and on running with the same `release-sources.json`.
- The keys were not pinned; compare the fingerprints above with an independent source before trusting them.
