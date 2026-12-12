# Autoattest service: one real pass for 5.1.1, 2026-12-10

The autoattest image ran one pass for the real 5.1.1 release, both sets, against a private ledger. Nothing was sent to a public network. Nothing was deployed.

## Reproducibility check on 2026-12-12

Rebuilt the `algorand` manifest with `release-version.sh`, jq 1.8.1, the signed 5.1.1 packages and archives, the Algorand keyring and a local copy of the Homebrew tap at `b969d80c35f81f0712b8001b4735ad31a3150ade`. The SHA-256 was `a5356787b01c22c8ff67c84913a1770e69831a02da43bb2911dc556bf4430027`, the same as the jq 1.7.1 run below. This check covers manifest bytes only. Proposal fields and deposits have changed since that run.

## Container retest on 2026-12-12

Built the current image for native Linux amd64 and ran `bash tests/autoattest.sh container IMAGE` against a fresh private ledger, using 15 digest-checked public release files, the official tap at the same commit, the public keyring and a BusyBox loopback mirror. Both 5.1.1 manifests matched the hashes below. The first pass took 91 seconds.

| Set | Round | Flags | Digests | Deposit (microAlgo) | Fees (microAlgo) | Automated |
|---|---|---|---|---|---|---|
| `algorand` | 12 | 2 | 3 | 73,700 | 3,000 | 1 |
| `func-windows` | 13 | 2 | 1 | 41,700 | 3,000 | 1 |

The second pass took two seconds with no builds or transactions. Health passed and status reported 9,900,000 microAlgo free on the gate at round 13. The ARM64 archive passed its pin and binary architecture checks. The host had no ARM64 emulation, so the container run covered amd64 only.

## Setup

- Image `nodeup-autoattest`, built from `autoattest/Dockerfile`: `debian:trixie-slim` pinned by digest, 333,335,734 bytes (333 MB).
- In the image: jq 1.7.1 (Debian package; `jq --version` prints `jq-1.7`), OpenSSL 3.5.10, curl 8.14.1, gpgv 2.4.7, git 2.47.3, rpm 4.20.1, dpkg 1.22.22, bash 5.2.37, and `goal` and `algokey` 5.1.1 from the official tarball (sha256 `d4b1519a…a2f5`, the pin in `.github/workflows/check.yml`).
- Private ledger: `goal network create --devMode`, Algorand 5.1.1. The gate from `contract/approval.teal` with three seats. Two seats named a fresh `algokey` key the automated attester (`setAutoAttesters`). The attester was funded with 1 ALGO.
- The container: `docker run --network host --read-only --user <uid>:<gid>`. Mounts: state and files folders, the official 5.1.1 files read-only as `/files/5.1.1` (so nothing was downloaded again), a copy of the Homebrew tap, the keyring and key read-only, and a read-only folder with only `algod.net` and `algod.token`.
- Keyring: the release key `611D E94A 396F 0135 9C72 AF56 EDAC D29D A10A 4EA6` and the RPM key `1393 C1B5 69ED 3630 91FD BB66 2299 9ED9 91A8 BA41`, checked with `gpg --show-keys --with-fingerprint`.
- Mirror: the publish folder served by a throwaway `python3 -m http.server` on 127.0.0.1, with `AUTOATTEST_TEST_HTTP_MIRROR=1` (test only).
- GitHub: the real API, unauthenticated. The service fetched the tap's `main` (`b969d80`) from GitHub.

## Command

```sh
# FILES: the official 5.1.1 files; KEYRING: both Algorand keys; TAP: a homebrew-node clone.
docker build -f autoattest/Dockerfile -t nodeup-autoattest:test .
AUTOATTEST_RUN_VERSION=5.1.1 AUTOATTEST_RUN_FILES="$FILES" AUTOATTEST_RUN_KEYRING="$KEYRING" AUTOATTEST_RUN_TAP="$TAP" \
  bash tests/autoattest.sh container nodeup-autoattest:test
```

The test creates the ledger, gate and attester, runs the image with `once` twice, then `status` and `health`, and checks each proposal on-chain.

## Results

| Set | Version on-chain | Manifest SHA-256 | Digests | Deposit | Automated | Round |
|---|---|---|---|---|---|---|
| `algorand` | 5.1.1 | `a5356787b01c22c8ff67c84913a1770e69831a02da43bb2911dc556bf4430027` | 3 | 63,700 | 1 | 11 |
| `func-windows` | 5.1.1 | `dbd28cf52756a03c81f0f8c6efd9d07cce2c48e094d5da293a448d4523699c89` | 1 | 38,100 | 1 | 12 |

- Both manifests equal the ones `release-version.sh` built by hand ([release manifests](release-version-2026-12-10.md)).
- The `algorand` build used the tap (`tap=yes`): the formula named 5.1.1, so the Homebrew wait did not apply.
- Fees: 2,000 microAlgo per proposal (two transactions at the 1,000 minimum). `goal` chose them; `--fee` is not needed.
- The service checked, before publishing, that the deb and rpm versions inside the signed packages equal the tag (5.1.1 and 5.1.1-1) and that every `algorand` entry carries its upstream signature. Both held for the real files.
- Before each send it wrote a pending record with the group's last valid round (1010 and 1011), and removed it after the box read-back.

First pass log (attester address shortened):

```text
pass-start sets=algorand func-windows app=1006
release-list set=algorand fetched (HTTP 200)
release set=algorand version=5.1.1 published=2026-11-19T21:41:31Z
build set=algorand version=5.1.1 tap=yes
built set=algorand version=5.1.1 manifest=a5356787… digests=3 deposit=63700
published set=algorand manifest=a5356787… dir
mirror-ok set=algorand url=http://127.0.0.1:20984/a5356787….json
sending set=algorand version=5.1.1 manifest=a5356787… from=ATTESTER… deposit=63700 fees=2000 last-valid=1010
proposed set=algorand version=5.1.1 manifest=a5356787… txid=5L6YVSKE… round=11
release-list set=func-windows fetched (HTTP 200)
release set=func-windows version=5.1.1 published=2026-11-19T22:54:56Z
build set=func-windows version=5.1.1 tap=no
built set=func-windows version=5.1.1 manifest=dbd28cf5… digests=1 deposit=38100
published set=func-windows manifest=dbd28cf5… dir
mirror-ok set=func-windows url=http://127.0.0.1:20984/dbd28cf5….json
sending set=func-windows version=5.1.1 manifest=dbd28cf5… from=ATTESTER… deposit=38100 fees=2000 last-valid=1011
proposed set=func-windows version=5.1.1 manifest=dbd28cf5… txid=KQMIQLUA… round=12
pass-end ok
```

Second pass: `already-done` for both sets, no build, no transaction. `health`: healthy.

## Time and API calls

| Item | Value |
|---|---|
| First pass (both sets, files present, every file hashed) | 110 s: `algorand` 99 s build, `func-windows` 8 s build, each proposal under 1 s |
| Second pass | 1 s |
| Whole test (ledger, gate, both passes) | 121 s |
| GitHub API calls, first pass | 6: 1 release list per set, 2 per set from `release-version.sh --download` |
| GitHub API calls, second pass | 2: conditional requests answered 304 |

- Measured separately: an unauthenticated conditional request answered 304 lowered `x-ratelimit-remaining` by one. The ETag saves the body, not the rate limit. Two sets every 300 s use 24 of the 60 calls per hour.

## Other checks on this date

- `bash tests/autoattest.sh` (offline, 8 s) and `bash tests/autoattest.sh ledger` (private ledger, 16 s) passed.
- Twenty mutations of `autoattest.sh`, one at a time in scratch copies, each failed the suite ([list](../../docs/TESTING.md)). Among them: no balance check (the unfunded group reached algod and was rejected there instead), record before confirmation, no pending record, no `ALGORAND_DATA` for `goal`, the lock left open in the builder.
- `goal` with a data folder holding only `algod.net` and `algod.token`: fails (`goal.cache` needs a writable folder; `clerk send --out` needs `genesis.json` and a kmd folder, and starts kmd). The service therefore copies both files into its own folder, writes `genesis.json` from algod's `/genesis`, and gives `goal` a kmd folder naming the service's own process, so kmd is never started. Tested with a read-only mounted folder.

## Upload script on a real bucket

`autoattest/publish-s3.sh` was run by hand against a Cloudflare R2 bucket with an API token limited to that bucket.

| Check | Result |
|---|---|
| New test manifest | Stored as `<prefix><sha256>.json`; read back with the same bytes |
| Same manifest again | `is already stored`, exit 0 |
| Object of that name holding other bytes | Refused: `exists with other bytes`, exit 1 |
| The same script inside the image (read-only root, curl 8.14.1) | Stored, then `is already stored` |
| The token on another bucket, on the bucket list, on the account's token list and Pages project | HTTP 403 each |

The test objects were deleted afterwards.

## Mirror address

Since 2026-12-10 `https://nup.run/m/<sha256>.json` is served from that bucket (objects are stored under the key prefix `m/`).

| Check from outside | Result |
|---|---|
| A test manifest uploaded with `publish-s3.sh`, read on `https://nup.run/m/` and `https://www.nup.run/m/` | HTTP 200, same bytes, `Content-Type: application/json`, `Access-Control-Allow-Origin: *` |
| An unknown digest; `/m/`; `/m` | HTTP 404 |
| `/install.sh`, `/install.ps1`, `/SHA256SUMS` before and after the change | Same bytes |
| The test manifest after deletion | HTTP 404 |

The bucket holds no manifest yet.
