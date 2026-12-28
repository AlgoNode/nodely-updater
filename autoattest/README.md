# Autoattest

The service that proposes each new upstream release on the gate, so the version is on-chain and nobody types it.

- It reads the latest stable release on GitHub, builds the manifest with [release-version.sh](../release-version.sh), publishes it, and checks the mirror serves the exact bytes.
- Then it calls `proposeRelease` as an automated attester: the version, the `algod` digests, their platform masks and the release flags (`AUTOATTEST_FLAGS`, default 2: consensus upgrade) go on-chain. Admins still vote on each digest.
- By default it only proposes. Optional passes vouch for a published build, raise concerns, and book majority-approved releases using a separate fee payer. It never signs an admin approval.
- Status: running for the mainnet gate 3814814814 and testnet gate 781362887. Tested on a private ledger ([results](../tests/results/autoattest-2026-12-10.md)). It proposed 5.1.2 on mainnet on 2026-12-19. Manifests are served from `https://nup.run/m/<sha256>.json`; [`publish-s3.sh`](publish-s3.sh) uploads them.

## Release tiers

These passes require Python 3.11 or newer, included in the Docker image. Both signing paths are off by default. Keep the state directory and keys private. Use a separate state directory for each network and gate.

- Set `AUTOATTEST_VOTE=1` before building a release. The service keeps the upstream record, checks the exact proposal, manifest, every uploaded asset digest and fresh tag metadata. Before signing it retrieves the tag again without a cache. After the settlement delay, it publishes and reads back `<manifest>.report.json`, then simulates and sends a group with one verdict 3 per eligible digest. Each new early record costs 32,900 microAlgos plus transaction fees. The service never vouches for binary-only proposals, marked digests or conflicting records.
- `done/` records the confirmed proposal. `votes/` records the verified on-chain result. `vote-pending/` prevents an uncertain send from paying again. The watcher follows the three newest versions with stored build evidence that still lack approval for at least one digest. It also checks unresolved sends. Keep the corresponding downloads and signatures in `AUTOATTEST_FILES/<version>`. Each pass checks their hashes and verifies each detached signature with `gpgv`. A withdrawn or changed tag, an asset that loses its published digest, or a bad, expired or revoked signature after a vouch triggers verdict 2. A missing key, local cache error or network failure fails the check without issuing a concern.
- Keep the conservative consensus flag (2), or set `AUTOATTEST_FLAGS=auto` with voting enabled. Auto scans the archive's daemon bytes, rechecks their hashes and refuses missing current or removed protocol IDs. Clearing the consensus bit requires agreement across daemons, the release statement, and saved proof for both the preceding published version and the highest approval. Missing history keeps the bit set. The statement always comes from the go-algorand notes: `func-windows` reads the release list that the `algorand` set keeps, so run both sets in one state directory.
- Set `AUTOATTEST_HOLD_FOR_FLAGS` for an operator review interval after publication. Before the proposal is prepared, run `autoattest/autoattest.sh critical algorand 5.1.1` with the same `AUTOATTEST_STATE` to mark that version only. The command records intent without signing. A public disclosure of an approved binary-only release inherits critical. The service tracks binary-only proposals in `binary-only/`. A public proposal for that version in the same repository sets `source-published`. This indicator does not independently verify source availability. Overdue disclosure raises `source-overdue` and fails the vote pass.
- For automatic bookings mount a separate, owner-only algokey file as `AUTOATTEST_KEEPER_KEYFILE`. The keeper may hold no gate role. It scans releases and levels at a fixed round, prioritizes critical releases and orders validators by the approval ID and validator key. It checks grants and platform coverage, simulates before and after adjusting fees and verifies each permit. It skips a level record that cannot be booked, such as one with more than five grants or a repeated account, and goes on after a refusal: neither stops the other validators. A node error does stop the pass and fails the health check. A delegate prepays storage at opt-in. The keeper pays fees only. A fee limit applies to each pass. No automatic rebooking occurs without independent evidence of a missed window. Status reports this explicitly.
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
    X -->|absent| Y{"Same version, flags and digests<br/>under another manifest?"}
    Y -->|yes| E6["proposal-duplicate, investigate"]
    Y -->|no| F{"Balance covers deposit<br/>+ fees + minimum?"}
    F -->|no| E4["error: fund the attester"]
    F -->|yes| G["goal builds [payment, proposeRelease]<br/>algokey signs, goal sends"]
    G --> H{"Box equals expected?"}
    H -->|yes| R2["record done: version, manifest, txid, time"]
    H -->|no| E5["error: not recorded"]
```

- Each set (`algorand`, `func-windows`) runs on its own. One failed set does not stop the other.
- At most one new proposal per set per pass. A version lower than one already done is refused.
- A send is written to `pending/<version>.json` before it goes out. Until that send is settled (on the gate, or past its last valid round), the version is not built or paid again, even if a new build would give another manifest.
- Before sending, the service scans proposals at one round. If local state was lost and a rebuild changes the manifest, it refuses to pay again for the same version, flags and set of daemon digests. Flag corrections remain possible. Keep one active proposer per state directory. A concurrent send by another instance can race the scan.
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
| The public keyring bundled in the image | Verifies the `.sig` files of official Algorand packages and archives |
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
| `AUTOATTEST_KEYRING` | Yes | `/opt/nodeup/lib/algorand-keys.gpg` in the image | Public keyring with the two primary fingerprints pinned in `release-sources.json` |
| `AUTOATTEST_GITHUB_HEADER_FILE` | No | disabled | Absolute path to a private file such as `/keys/github.header` (0400 or 0600) with one line, `Authorization: Bearer TOKEN`. Use a read-only token for public release metadata. Only GitHub API calls for release lists and tags receive the header |
| `AUTOATTEST_MIRROR_URL` | Yes | | `https://` base URL nodes read; the service fetches `<base>/<sha256>.json` |
| `AUTOATTEST_PUBLISH_DIR` | One of the two | | Folder the manifest is copied into as `<sha256>.json` |
| `AUTOATTEST_PUBLISH_CMD` | One of the two | | Absolute path of an executable; run with the manifest path as its only argument |
| `AUTOATTEST_TAP` | No | `AUTOATTEST_STATE/tap` | Homebrew tap clone; cloned from `release-sources.json` when missing |
| `AUTOATTEST_SETS` | No | Every key of `.repositories` in `release-sources.json` | Sets, separated by spaces or commas (`algorand,func-windows`) |
| `AUTOATTEST_FLAGS` | No | 2 | Consensus (2), operator-declared no consensus (0) or auto. Mark critical separately per version |
| `AUTOATTEST_VOTE` | No | 0 | Enable automated attestations and concern watch with 1 |
| `AUTOATTEST_SETTLE` | No | 1800 | Minimum seconds after upstream publication before vouching |
| `AUTOATTEST_HOLD_FOR_FLAGS` | No | 0 | Minimum seconds after publication before proposal |
| `AUTOATTEST_SOURCE_DELAY_DAYS` | No | 30 | Alert after this many days since first observing an undisclosed binary-only bundle |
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
- This behavior depends on the pinned `goal` 5.1.1 client. Before changing versions, run `bash tests/autoattest.sh ledger` with that version. It isolates the service's copy of `goal` from the private node's kmd executable.
- GitHub without a token allows 60 API calls per hour per IP address. A conditional request answered 304 still counts (measured). Two sets every 300 s use 24 requests per hour for release lists alone. With voting enabled, six watched versions can add 72 requests per hour before new builds and pre-signing checks. Use `AUTOATTEST_INTERVAL=900` for two busy sets on one unauthenticated address and keep other GitHub API traffic off that address.

## Set up

1. Build the image from the repository root and copy it to the host. BuildKit selects a separately pinned 5.1.1 archive for `linux/amd64` or `linux/arm64`. Cross-builds require a builder that can execute target-platform Debian commands.

   ```sh
   docker build -f autoattest/Dockerfile -t nodeup-autoattest:0.1 .
   bash tests/autoattest-image.sh nodeup-autoattest:0.1
   docker save nodeup-autoattest:0.1 | zstd | ssh HOST 'zstd -d | docker load'
   ```

2. Copy `compose.yml` and `.env.example` into a separate stack directory for this gate and network. Keep the same Compose project name on restarts to retain the state and download volumes. In that directory run

   ```sh
   umask 077
   mkdir -p keys algod
   cp -n .env.example .env
   chmod 600 .env
   ```

3. Have the fleet vault deliver the automated attester's 32-byte `algokey` file as `keys/attester.key`. Keep its public address in `keys/attester.pub`. For automatic bookings provision a separate funded fee payer as `keys/keeper.key`. It must have no gate role. For GitHub authentication mount a private `keys/github.header` and set `AUTOATTEST_GITHUB_HEADER_FILE=/keys/github.header`. Keep signing keys, mnemonics and API credentials out of the image, repository, Compose file and terminal logs.

4. **Live governance step, on the admins' own machines.** Skip this and the funding step for the offline check. If the attester is already enrolled, leave its slot intact. Otherwise a majority of seats submits the same list, as in [Attest a release](../docs/GOVERNANCE.md#attest-a-release). Include every attester you keep. The list replaces all five slots and advances the generation, closing earlier vouches. The example uses one vouch to enable early bookings. Use the threshold agreed by the admins, or zero to disable early bookings.

   ```sh
   ATTESTERS='["ATTESTER_ADDRESS"]'
   EARLY=1
   goal app method --app-id "$APP_ID" --from "$ADMIN" --fee 20000 \
     --method 'setAutoAttesters(uint64,address[],uint64)void' --arg "$SEQ" --arg "$ATTESTERS" --arg "$EARLY"
   ```

5. **Live funding step, on the funder's machine.** Use the verified public attester address. Fund the attester with at least 0.1 ALGO plus proposal deposits and fees. Budget another 0.0359 ALGO per new digest when voting is enabled at a minimum fee of 0.001 ALGO.

   ```sh
   goal clerk send -f "$FUNDER" -t "$ATTESTER_ADDRESS" -a 1100000
   ```

6. Use the image's [reviewed public keyring](../tests/results/algorand-keys-2026-12-10.md). Both `check` and normal startup compare its primary fingerprints against the release policy.

   | Key | Fingerprint |
   |---|---|
   | Algorand developers (release: DEB, tarballs) | `611D E94A 396F 0135 9C72 AF56 EDAC D29D A10A 4EA6` |
   | Algorand RPM | `1393 C1B5 69ED 3630 91FD BB66 2299 9ED9 91A8 BA41` |

   Any other fingerprint, or a third key: stop. Do not start the service.

7. Supply `algod/algod.net` with the reachable `host:port` and `algod/algod.token` from the vault. The container uses its own network namespace, so a host loopback address will fail. After provisioning every file, set the permissions for the service user.

   ```sh
   sudo chown -R 10001:10001 keys algod
   sudo chmod 700 keys algod
   sudo find keys algod -type f -exec chmod 400 {} +
   ```

8. Fill `.env`: `AUTOATTEST_IMAGE_TAG`, `AUTOATTEST_APP_ID`, `AUTOATTEST_MIRROR_URL`, and `AUTOATTEST_PUBLISH_DIR` or `AUTOATTEST_PUBLISH_CMD`. The path variables already name the container paths.

   - `AUTOATTEST_PUBLISH_DIR`: mount that folder in `compose.yml` (the commented `publish` line).
   - `AUTOATTEST_PUBLISH_CMD=/opt/nodeup/autoattest/publish-s3.sh`: the upload script in the image, for an S3-compatible bucket such as Cloudflare R2. Fill the `PUBLISH_S3_*` variables:

     | Variable | Value |
     |---|---|
     | `PUBLISH_S3_ENDPOINT` | `https://<account-id>.r2.cloudflarestorage.com` |
     | `PUBLISH_S3_BUCKET` | Bucket name |
     | `PUBLISH_S3_ACCESS_KEY_ID_FILE` | `/keys/r2.id` containing the access ID for a credential limited to this bucket |
     | `PUBLISH_S3_SECRET_ACCESS_KEY_FILE` | `/keys/r2.secret` containing the secret access key |
     | `PUBLISH_S3_PREFIX` | `m/` for `AUTOATTEST_MIRROR_URL=https://nup.run/m` |

     The publisher stores `<sha256>.json` and, with voting enabled, `<sha256>.report.json`. An existing object must hold identical bytes. The credentials reach `curl` on standard input. Older stacks can still supply `PUBLISH_S3_ACCESS_KEY_ID` and `PUBLISH_S3_SECRET_ACCESS_KEY` directly. Use one source per credential.
   - Your own `AUTOATTEST_PUBLISH_CMD` must be executable, mounted read-only and preserve the names of both object types.
   - Either way the credential sits on this host: see [Security](#security).

## Verify before starting

Run these checks in the stack directory after loading the image. Both commands work without an enrolled attester or a funded account.

```sh
docker compose config --quiet
docker compose run --rm --no-deps --pull never autoattest check
```

`check` validates configuration, file permissions, public signing fingerprints and the bundled S3 publisher's settings. It inspects signing file metadata without opening the keys, uses a temporary folder on the state volume and prints the app, repository sets and enabled roles. It never contacts the network, builds, uploads, starts a loop or signs. A custom publisher is checked for executability only. Check the reported roles before continuing. To enable the watcher for a new build, set `AUTOATTEST_VOTE=1` before the first pass. To enable automatic bookings, set `AUTOATTEST_KEEPER_KEYFILE=/keys/keeper.key`.

Separately, use the verification steps in [Deploy a gate](../docs/GOVERNANCE.md#deploy-a-gate) to confirm the intended network and gate. Compare the public attester address to the automated slots and verify the keeper has no gate role. Check the [gate reserve](../docs/GOVERNANCE.md#gate-account-reserve), account funding and mirror routing for both filenames. The offline checks cannot verify those conditions or external credentials.

## Run

**Both `once` and `loop` perform live work.** They can publish files, sign proposals, vouch, raise concerns and pay booking fees according to the enabled roles. Use them only when those actions are authorized.

| Command | What it does |
|---|---|
| `docker compose run --rm autoattest once` | One pass; exit 0 when nothing failed |
| `docker compose up -d` | Starts `loop`: a pass every `AUTOATTEST_INTERVAL`; a failed pass is logged and the loop goes on |
| `docker compose run --rm autoattest status` | Last pass, last success, and per set the last version done with manifest and transaction id |
| `docker compose ps` | Health fails when the last successful pass (or start) is older than three intervals, the gate has less than 5 ALGO free, the keeper fails or a disclosure is overdue |
| `docker compose logs -f autoattest` | One line per event |
| `docker compose down` | Stops it; the `state` and `files` volumes stay |

After an authorized first pass, inspect the log, `status` and `health` before enabling the loop. A repeat pass should record `already-done` for unchanged proposals. The watcher and keeper may still have work to do.

## Log lines

Every line: UTC time, event, details. Errors start with `error`; per-set errors start with `error set=<set>`. A pass with any error ends `pass-end failed=<sets>`.

| Event | Meaning | Action |
|---|---|---|
| `pass-start` / `pass-end ok` | A pass began / ended with no error | None |
| `release-list … fetched (HTTP 200)` | GitHub answered with a new list | None |
| `release-list … unchanged (HTTP 304, ETag reused)` | Same list as last time | None |
| `rate-limited … HTTP 403/429` | GitHub refused; the set is skipped this pass. The pass ends `pass-end ok rate-limited=<sets>` and does not count as a success, so health turns unhealthy after three intervals of it | Check no other job uses the same address |
| `already-done` | This version is recorded as done | None |
| `gate-low-reserve` | The gate has less than 5 ALGO above minimum balance. Every proposal and keeper pass checks this, even when voting is disabled | Check `status` for the latest round and free microAlgo. Follow [Gate account reserve](../docs/GOVERNANCE.md#gate-account-reserve) to allow for prepaid bookings before topping up |
| `error … proposal-duplicate` | Another manifest already has the same version, flags and daemon digests | Compare both manifests and restore the original state or build inputs after review |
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
| Publish false verdicts. A vouch can open manual early bookings if it meets the threshold. A concern can block early bookings | Authorize automatic upgrades without majority approval |
| Publish a wrong proposal for a manifest and flags pair | Bypass the node’s independent checks on the upstream release and binary |
| Publish wrong files on the mirror, if the publish credential is there | Make a node accept a manifest whose SHA-256 differs from its name |
| Read the algod token | Touch seat keys: none are on this host |

- Keep the attester balance small. Replace a lost key with `setAutoAttesters` (a majority vote).
- Admins check every proposal before voting ([Check a release before you vote](../docs/GOVERNANCE.md#check-a-release-before-you-vote)).
- The container runs as uid 10001 under an init process (`init: true`), with a read-only root filesystem, no capabilities and no published ports.

## Tests

| Command | What |
|---|---|
| `bash tests/autoattest.sh` | Offline: stubbed GitHub, mirror, algod and builder |
| `bash tests/autoattest-image.sh IMAGE` | Checks the loaded image with synthetic mounts, no network and no persistent volumes. Tests both proposal-only and vote plus keeper configuration |
| `bash tests/autoattest.sh ledger` | Private ledger: the real gate, `goal` and `algokey`, a fake builder |
| `bash tests/autoattest.sh container IMAGE` | One real pass in the image on a private ledger. Requires BusyBox with `httpd` on the test host for the loopback mirror |

See [TESTING](../docs/TESTING.md) and the [5.1.1 run](../tests/results/autoattest-2026-12-10.md).
