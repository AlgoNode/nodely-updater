# Autoattest

The service that proposes each new upstream release on the gate, so the version is on-chain and nobody types it.

- It reads the latest stable release on GitHub, builds the manifest with [release-version.sh](../release-version.sh), publishes it, and checks the mirror serves the exact bytes.
- Then it calls `proposeRelease` as an automated attester: the version, the `algod` digests, their platform masks and the release flags (`AUTOATTEST_FLAGS`, default 2: consensus upgrade) go on-chain. Admins still vote on each digest.
- By default it only proposes. Optional passes vouch for a published build, raise concerns, and book majority-approved releases using a separate fee payer. It never signs an admin approval.
- Status: built and tested on a private ledger ([results](../tests/results/autoattest-2026-12-10.md)). Not deployed. Testnet gate 781362887 (NodeUp 0.5.8) has `proposeRelease` with flags and masks. The mirror exists: `https://nup.run/m/<sha256>.json` is served from a storage bucket that holds no manifest yet, and [`publish-s3.sh`](publish-s3.sh) uploads to it.

## Release tiers

These passes require Python 3.11 or newer, included in the Docker image. Both signing paths are off by default. Keep the state directory and keys private. Use a separate state directory for each network and gate.

- Set `AUTOATTEST_VOTE=1` before building a release. The service keeps the upstream record, checks the exact proposal, manifest, every uploaded asset digest and fresh tag metadata. Before signing it retrieves the tag again without a cache. After the settlement delay, it publishes and reads back `<manifest>.report.json`, then simulates and sends a group with one verdict 3 per eligible digest. Each new early record costs 32,900 microAlgos plus transaction fees. The service never vouches for binary-only proposals, marked digests or conflicting records.
- `done/` records the confirmed proposal. `votes/` records the verified on-chain result. `vote-pending/` prevents an uncertain send from paying again. The three most recent proposals are checked on subsequent passes. A withdrawn or changed tag following a vouch triggers verdict 2. Transport errors stop the pass. Builds from before voting was enabled have no upstream evidence and are skipped.
- Keep the conservative consensus flag (2), or set `AUTOATTEST_FLAGS=auto` with voting enabled. Auto scans the archive's daemon bytes, rechecks their hashes and refuses missing current or removed protocol IDs. Clearing the consensus bit requires agreement across daemons, the release statement, and saved proof for both the preceding published version and the highest approval. Missing history keeps the bit set.
- Set `AUTOATTEST_HOLD_FOR_FLAGS` for an operator review interval after publication. Before the proposal is prepared, run `autoattest/autoattest.sh critical algorand 5.1.1` with the same `AUTOATTEST_STATE` to mark that version only. The command records intent without signing. A public disclosure of an approved binary-only release inherits critical. Binary-only proposals are tracked in `embargo/`. Overdue disclosure fails the vote pass, with no automatic on-chain deadline.
- For automatic bookings mount a separate, owner-only algokey file as `AUTOATTEST_KEEPER_KEYFILE`. The keeper may hold no gate role. It scans releases and levels at a fixed round, prioritizes critical releases and orders validators by the approval ID and validator key. It checks grants and platform coverage, simulates before and after adjusting fees and verifies each permit. A delegate prepays storage at opt-in. The keeper pays fees only. A fee limit applies to each pass. No automatic rebooking occurs without independent evidence of a missed window. Status reports this explicitly.
- In loop mode a keeper pass runs after the proposal pass and at the configured interval during the sleep between passes. A slow build or a long pass can delay it. A keeper failure makes health fail. No wallet or browser session is needed.

## One pass

```mermaid
flowchart TD
    A["GitHub release list<br/>(If-None-Match: stored ETag)"] -->|403 / 429| Z1["log rate-limited, skip set"]
    A --> B{"Highest vX.Y.Z-stable<br/>already done?"}
    B -->|yes| Z2["already-done"]
    B -->|lower than done| E1["error: refusing"]
    B -->|"new, a send pending"| Z4["pending: wait for it,<br/>no build, no payment"]
    B -->|new| C{"Set has Homebrew keys?"}
    C -->|"tap names version"| D["release-version.sh --download --tap"]
    C -->|"no, release younger than BREW_WAIT"| Z3["waiting for the Homebrew tap"]
    C -->|"no, older"| D2["release-version.sh --download<br/>(Homebrew keys skipped)"]
    C -->|"no Homebrew keys"| D2
    D --> P["Publish manifest"]
    D2 --> P
    P --> M{"Mirror serves<br/>the exact bytes?"}
    M -->|no| E2["error: mirror-missing, no proposal"]
    M -->|yes| X{"Box p + manifest<br/>on the gate?"}
    X -->|"equal"| R1["record done"]
    X -->|"different"| E3["error: proposal-conflict, not recorded"]
    X -->|absent| F{"Balance covers deposit<br/>+ fees + minimum?"}
    F -->|no| E4["error: fund the attester"]
    F -->|yes| G["goal builds [payment, proposeRelease]<br/>algokey signs, goal sends"]
    G --> H{"Box equals expected?"}
    H -->|yes| R2["record done: version, manifest, txid, time"]
    H -->|no| E5["error: not recorded"]
```

- Each set (`algorand`, `func-windows`) runs on its own. One failed set does not stop the other.
- At most one new proposal per set per pass. A version lower than one already done is refused.
- A send is written to `pending/<version>.json` before it goes out. Until that send is settled (on the gate, or past its last valid round), the version is not built or paid again, even if a new build would give another manifest.
- The deb and rpm versions inside the signed packages must equal the release tag, and every `algorand` entry must carry its upstream `.sig`. Otherwise nothing is published or proposed.
- One instance per state folder: a second one exits (`flock`).
- Every network call has a timeout. Logs never hold the algod token or the key.

## What you need

| Item | Why |
|---|---|
| A host with Docker and the image | The service runs as one compose stack, no published ports |
| An algod it can reach | Reads the gate and sends the proposal. Only `algod.net` and `algod.token` are mounted |
| An attester key in an automated attester slot | Signs the proposal. Created with `algokey`, never in kmd |
| ALGO on the attester account | Minimum balance 0.1 ALGO, plus 3,000 microAlgo in fees for up to three digests or 5,000 for four to eight digests and the deposit per proposal |
| A keyring with the two Algorand keys | Verifies the `.sig` files of the official packages |
| A mirror and a way to write to it | Nodes fetch `<mirror>/<sha256>.json`; voting must not start on a manifest they cannot fetch |
| About 2 GB of disk per version | The official files are kept in `AUTOATTEST_FILES/<version>` |

Deposits:

| Set | Digests | Deposit (microAlgo) | With fees |
|---|---|---|---|
| `algorand` | 3 | 73,700 | 76,700 |
| `func-windows` | 1 | 41,700 | 44,700 |

The deposit is 2,500 + 400 × (58 + 40 × digests). About 0.12 ALGO per upstream release. Fund 1 ALGO above the minimum for several releases.

## Configuration

Environment only. The service refuses to start, naming each missing variable.

| Variable | Required | Default | Meaning |
|---|---|---|---|
| `AUTOATTEST_APP_ID` | Yes | | Gate application id |
| `AUTOATTEST_ALGOD_DIR` | Yes | | Folder with only `algod.net` (`host:port`) and `algod.token`. May be read-only |
| `AUTOATTEST_KEYFILE` | Yes | | `algokey` key file of the attester (32 bytes). Mode 0400 or 0600: a key readable by group or others is refused |
| `AUTOATTEST_STATE` | Yes | `/state` in the image | Lock, ETags, done, pending and conflict records, manifests, goal folder. `TMPDIR` (when unset) and `HOME` (when not writable, as in the image) go under it |
| `AUTOATTEST_FILES` | Yes | `/files` in the image | Download cache, one folder per version |
| `AUTOATTEST_KEYRING` | Yes | | Absolute path of a `gpgv` keyring with the two Algorand keys |
| `AUTOATTEST_MIRROR_URL` | Yes | | `https://` base URL nodes read; the service fetches `<base>/<sha256>.json` |
| `AUTOATTEST_PUBLISH_DIR` | One of the two | | Folder the manifest is copied into as `<sha256>.json` |
| `AUTOATTEST_PUBLISH_CMD` | One of the two | | Absolute path of an executable; run with the manifest path as its only argument |
| `AUTOATTEST_TAP` | No | `AUTOATTEST_STATE/tap` | Homebrew tap clone; cloned from `release-sources.json` when missing |
| `AUTOATTEST_SETS` | No | Every key of `.repositories` in `release-sources.json` | Sets, separated by spaces or commas (`algorand,func-windows`) |
| `AUTOATTEST_FLAGS` | No | 2 | Consensus (2), operator-declared no consensus (0) or auto. Mark critical separately per version |
| `AUTOATTEST_VOTE` | No | 0 | Enable automated attestations and concern watch with 1 |
| `AUTOATTEST_SETTLE` | No | 1800 | Minimum seconds after upstream publication before vouching |
| `AUTOATTEST_HOLD_FOR_FLAGS` | No | 0 | Minimum seconds after publication before proposal |
| `AUTOATTEST_EMBARGO_DAYS` | No | 30 | Alert after this many days since first observing an undisclosed binary-only bundle |
| `AUTOATTEST_KEEPER_KEYFILE` | No | disabled | Dedicated signing key, separate from the attester |
| `AUTOATTEST_KEEPER_INTERVAL` | No | 60 | Seconds between keeper passes during the polling wait |
| `AUTOATTEST_KEEPER_MAX_FEES` | No | 100000 | Maximum microAlgos in keeper fees per pass |
| `AUTOATTEST_INTERVAL` | No | 300 | Seconds between passes |
| `AUTOATTEST_BREW_WAIT` | No | 21600 | Seconds after publication to wait for the Homebrew tap |
| `AUTOATTEST_TEST_HTTP_MIRROR` | Tests only | | `1` allows `http://127.0.0.1` or `http://localhost` as the mirror |
| `AUTOATTEST_BUILDER` | Tests only | | A fake builder; logged as `test-builder` |

- The Homebrew tap followed the last two go-algorand releases within 9 and 13 minutes; 6 hours of `AUTOATTEST_BREW_WAIT` leaves room. After the wait, the `algorand` manifest is built without the two `-brew` keys.
- GalaxyPay published the Windows FUNC build 73 and 20 minutes after the last two releases. `func-windows` is simply proposed when its release appears.
- Why the folder copy: `goal` writes `goal.cache` into its data folder and needs `genesis.json`, even for `--out` files. The service copies `algod.net` and `algod.token` into `AUTOATTEST_STATE/goal`, reads `genesis.json` from algod, and gives `goal` a kmd folder that names the service's own process, so `goal` never starts kmd. The image has no kmd.
- GitHub without a token allows 60 API calls per hour per IP address. A conditional request answered 304 still counts (measured). Two sets every 300 s use 24 calls per hour, plus 2 per set when a new release is built. Keep `AUTOATTEST_INTERVAL` at 300 or more, and do not share the egress address with other GitHub API users.

## Set up

1. Build the image from the repository root and copy it to the host. Linux:

   ```sh
   docker build -f autoattest/Dockerfile -t nodeup-autoattest:0.1 .
   docker save nodeup-autoattest:0.1 | zstd | ssh HOST 'zstd -d | docker load'
   ```

2. On the host, make the stack folder from this folder: `compose.yml`, `.env.example`. Linux:

   ```sh
   mkdir -p keys algod
   cp .env.example .env && chmod 600 .env
   ```

3. Create the attester key with the official `algokey` (from the 5.1.1 tarball). It prints the mnemonic: write it down offline or discard it. Never paste it anywhere. Linux:

   ```sh
   algokey generate -f keys/attester.key -p keys/attester.pub
   cat keys/attester.pub      # the attester address
   ```

4. Get the key into an automated attester slot. A majority of seats submits the same list, as in [Attest a release](../docs/GOVERNANCE.md#attest-a-release). The list replaces all five slots: include the attesters you keep. Linux or macOS:

   ```sh
   ATTESTERS='["ATTESTER_ADDRESS"]'
   goal app method --app-id "$APP_ID" --from "$ADMIN" --fee 20000 \
     --method 'setAutoAttesters(uint64,address[])void' --arg "$SEQ" --arg "$ATTESTERS"
   ```

5. Fund the attester: 0.1 ALGO minimum plus about 0.11 ALGO per release. Linux or macOS:

   ```sh
   goal clerk send -f "$FUNDER" -t "$(cat keys/attester.pub)" -a 1100000
   ```

6. Build the keyring and check both fingerprints against a source other than releases.algorand.com, for example the go-algorand repository or a colleague's copy. Linux:

   ```sh
   mkdir -p -m 700 gpg
   curl -fsS -O https://releases.algorand.com/key.pub -O https://releases.algorand.com/rpm/rpm_algorand.pub
   gpg --homedir gpg --batch --import key.pub rpm_algorand.pub
   gpg --homedir gpg --fingerprint
   gpg --homedir gpg --batch --export > keys/algorand.gpg
   rm -rf gpg
   ```

   | Key | Fingerprint |
   |---|---|
   | Algorand developers (release: DEB, tarballs) | `611D E94A 396F 0135 9C72 AF56 EDAC D29D A10A 4EA6` |
   | Algorand RPM | `1393 C1B5 69ED 3630 91FD BB66 2299 9ED9 91A8 BA41` |

   Any other fingerprint, or a third key: stop. Do not start the service.

7. Point it at an algod. Linux:

   ```sh
   printf 'ALGOD_HOST:PORT' > algod/algod.net
   printf '%s' "$ALGOD_TOKEN" > algod/algod.token
   sudo chown -R 10001:10001 keys algod && sudo chmod 400 keys/* algod/*
   ```

8. Fill `.env`: `AUTOATTEST_IMAGE_TAG`, `AUTOATTEST_APP_ID`, `AUTOATTEST_MIRROR_URL`, and `AUTOATTEST_PUBLISH_DIR` or `AUTOATTEST_PUBLISH_CMD`. The path variables already name the container paths.

   - `AUTOATTEST_PUBLISH_DIR`: mount that folder in `compose.yml` (the commented `publish` line).
   - `AUTOATTEST_PUBLISH_CMD=/opt/nodeup/autoattest/publish-s3.sh`: the upload script in the image, for an S3-compatible bucket such as Cloudflare R2. Fill the `PUBLISH_S3_*` variables:

     | Variable | Value |
     |---|---|
     | `PUBLISH_S3_ENDPOINT` | `https://<account-id>.r2.cloudflarestorage.com` |
     | `PUBLISH_S3_BUCKET` | Bucket name |
     | `PUBLISH_S3_ACCESS_KEY_ID` | R2: the id of an API token limited to this bucket (permission "Workers R2 Storage Bucket Item Write") |
     | `PUBLISH_S3_SECRET_ACCESS_KEY` | R2: the SHA-256 (hex) of that token's value |
     | `PUBLISH_S3_PREFIX` | Optional key prefix ending with `/` |

     It stores the manifest as `<sha256>.json` and never overwrites: an object that already exists must hold the same bytes. The credentials reach `curl` on its standard input, not on a command line.
   - Your own `AUTOATTEST_PUBLISH_CMD`: mount the script read-only. The image has `bash`, `curl` (with `--aws-sigv4` for S3-style buckets), `jq` and `openssl`, nothing else.
   - Either way the credential sits on this host: see [Security](#security).

## Run

| Command | What it does |
|---|---|
| `docker compose run --rm autoattest once` | One pass; exit 0 when nothing failed |
| `docker compose up -d` | Starts `loop`: a pass every `AUTOATTEST_INTERVAL`; a failed pass is logged and the loop goes on |
| `docker compose run --rm autoattest status` | Last pass, last success, and per set the last version done with manifest and transaction id |
| `docker compose ps` | Health: unhealthy when the last successful pass (or the start) is older than three intervals |
| `docker compose logs -f autoattest` | One line per event |
| `docker compose down` | Stops it; the `state` and `files` volumes stay |

Start with `once` and read its log before `up -d`.

## Log lines

Every line: UTC time, event, details. Errors start with `error`; per-set errors start with `error set=<set>`. A pass with any error ends `pass-end failed=<sets>`.

| Event | Meaning | Action |
|---|---|---|
| `pass-start` / `pass-end ok` | A pass began / ended with no error | None |
| `release-list … fetched (HTTP 200)` | GitHub answered with a new list | None |
| `release-list … unchanged (HTTP 304, ETag reused)` | Same list as last time | None |
| `rate-limited … HTTP 403/429` | GitHub refused; the set is skipped this pass. The pass ends `pass-end ok rate-limited=<sets>` and does not count as a success, so health turns unhealthy after three intervals of it | Check no other job uses the same address |
| `already-done` | This version is recorded as done | None |
| `release` | A new version was found | None |
| `tap-cloned` | The Homebrew tap was cloned into the state | None |
| `waiting for the Homebrew tap` | The tap names another version and the release is younger than `AUTOATTEST_BREW_WAIT` | None; the next passes retry |
| `brew-timeout` | The wait ran out; the manifest is built without Homebrew keys | Normal if the tap is late |
| `build` / `built` | `release-version.sh` started / gave the manifest, digest count and deposit | None |
| `published` | The manifest was copied (`dir`) and/or the command ran (`cmd`) | None |
| `mirror-ok` | The mirror serves the exact bytes | None |
| `error … mirror-missing` | The mirror does not serve the bytes; nothing proposed | Fix publishing or the mirror URL |
| `already-proposed` | The gate already holds this exact proposal; recorded as done | None |
| `error … proposal-conflict` | The gate holds another proposal for this manifest; nothing recorded | Admins must not approve the wrong one; investigate who proposed it |
| `error … proposal-conflict-known` | A conflict found earlier for this version (`AUTOATTEST_STATE/sets/<set>/conflict/<version>.json`); nothing is built again, the pass fails until you act | After investigating, delete that file to make the service try the version again |
| `error … is not in an automated attester slot` | The key is not an attester of this gate | Step 4 |
| `error … cannot cover deposit` | Not enough ALGO; nothing sent | Step 5 |
| `sending` / `proposed` | The group was sent / confirmed, the box checked, recorded with `txid` and `round` | Tell the admins to vote |
| `pending` | A send of this version was not recorded (killed, timed out, not confirmed) and its group is still valid; nothing is built or sent again | None; the next passes settle it |
| `pending-expired` | The unrecorded send passed its last valid round without a proposal; the version is built and sent again | None |
| `already-proposed … the earlier send confirmed` | An unrecorded send did reach the gate; recorded without building again | None |
| `error … refusing version` | GitHub's latest is lower than a version already done | Check the upstream releases |
| `error … build failed` | `release-version.sh` stopped; its last line follows | Read it; usually a download or a signature |
| `stop …` | The service did not start (configuration, lock) | Fix and restart |
| `error algod unreachable` / `error algod returned HTTP …` / `error algod gave no genesis` / `error cannot read AUTOATTEST_KEYFILE with algokey` / `error algokey gave no address` | algod or the attester key could not be prepared; every set fails this pass, nothing is built or sent | Check that `algod.net` and `algod.token` point at a running algod, and check the key file mount and its mode |
| `error … a signed package version in the manifest is not …` | The deb or rpm version inside the signed package differs from the release tag; nothing published or proposed | Check the upstream release: its files may belong to another version |
| `error … has no upstream signature` | An `algorand` entry has no `.sig`; nothing published or proposed | Check the upstream release assets |

## Security

| A compromised service host can | It cannot |
|---|---|
| Send all of the attester's ALGO above its minimum to any address, or rekey the account (keep the balance small) | Approve anything: approvals need a majority of seats |
| Propose wrong manifests or digests (automated = 1) | Vote, reject, hold, pause or change the admins |
| Publish false verdicts with `attestRelease` (automated = 1); they gate nothing on-chain ([risks](../docs/GOVERNANCE.md#risks)) | Make a verdict count as an approval |
| Take a manifest digest with a wrong proposal (it cannot be replaced) | Make a node install a binary no majority approved |
| Publish wrong files on the mirror, if the publish credential is there | Make a node accept a manifest whose SHA-256 differs from its name |
| Read the algod token | Touch seat keys: none are on this host |

- Keep the attester balance small. Replace a lost key with `setAutoAttesters` (a majority vote).
- Admins check every proposal before voting ([Check a release before you vote](../docs/GOVERNANCE.md#check-a-release-before-you-vote)).
- The container runs as uid 10001 under an init process (`init: true`), with a read-only root filesystem, no capabilities and no published ports.

## Tests

| Command | What |
|---|---|
| `bash tests/autoattest.sh` | Offline: stubbed GitHub, mirror, algod and builder |
| `bash tests/autoattest.sh ledger` | Private ledger: the real gate, `goal` and `algokey`, a fake builder |
| `bash tests/autoattest.sh container IMAGE` | One real pass in the image on a private ledger |

See [TESTING](../docs/TESTING.md) and the [5.1.1 run](../tests/results/autoattest-2026-12-10.md).
