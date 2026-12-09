# Nodely Updater

A shell updater that polls every five minutes for Algorand validators. A majority of the current admin seats approves release digests on-chain. A validator owner grants a delegate authority over a specific node by sending an ordinary wallet payment. The delegate signs a booking for an approved digest. A host holding the in-range participation key pair currently registered for that account can then install that exact release. The polling host needs its local algod API token and installation privileges. The validator can sign from a different machine. The release authority and delegate can both sign with native Falcon-1024 (`f1`), including through a rekeyed account. [Native F1 signing](OPERATIONS.md#sign-contract-transactions-with-native-f1)

## How your node decides what to install

**The smart contract cannot direct your updater to an unofficial repository.** The list of permitted repositories and release filenames lives on your node, beside the script. Changing it requires access to that local file. You can inspect the policy before enabling the five-minute job. [Bundled release whitelist](release-sources.json)

1. **The admin majority approves a build for rollout.** The immutable contract records two SHA-256 hashes on-chain, one for the `algod` executable and one for the manifest describing the release files. The updater checks the configured network, application ID, creator and contract code against the local configuration and script. [Contract source](contract/updater.algo.ts)
2. **Your validator authorizes that specific approval.** Your delegate signs a booking with the release approval ID, node scope and an expiry round. By default, the updater reads that permission through your local `algod` for accounts with valid participation keys on the node. A guardian or any current admin can pause all new installations. Resuming takes a majority vote and each delegate must sign a fresh booking. A closed gate means the poll ends before contacting GitHub. On the new gate, a node below 1% of online stake books one of 15 ordinary starts per UTC hour. Priority can use the current hour, up to 20 ordinary and priority starts combined. Nodes at or above the threshold share a separate calendar capped at 10% of online stake per hour. A Réti validator owner can authorize one specific node. [Authorize or cancel an update](OPERATIONS.md#authorize-away-from-the-node)
3. **Your node verifies the files while it keeps running.** It checks the manifest against its on-chain hash, then checks every package and signature URL for your installation against the local whitelist. For GitHub assets it compares the published stable release digest with the manifest. For direct release-channel assets it downloads the bytes from the approved origin and verifies their hash. It saves evidence of that check and rehashes cached files before use. DEB and RPM installations also verify release signatures.
4. **The updater checks again before stopping the service.** The selected release must still be approved, the validator authorization must still be live, and the new version must be newer than the running one. After restart, the updater checks the installed executable’s hash, the reported build and network, and that the ledger advances.

### Release sources

Linux and macOS binaries come from `algorand/go-algorand`. Homebrew also checks that the formula commit belongs to the official tap’s main branch. Native Windows FUNC uses `GalaxyPay/go-algo-win`, the Windows build distributed by the FUNC project. The policy also accepts platform release filenames under `https://releases.algorand.com/channel/` via direct HTTPS. The manifest mirror serves JSON. GitHub downloads can follow one redirect to the repository’s asset storage.

For example, suppose an approved manifest names a fork on GitHub and supplies the correct hash for the file in that fork. Even if you sign the gate, the repository path fails the local check. The updater leaves `algod` running. The private-ledger test exercises this case with an unlisted URL and a genuine package already in the cache. [Private-ledger test](tests/private-chain.sh)

These checks establish who published the bytes and who authorized their installation. You still trust the upstream maintainers to publish sound builds, GitHub to report their release records accurately, and the administrator who installs the updater and protects its local policy. To see the decision on your own node before scheduling updates, run the `check` command in the quick start below.

## Operator quick start

Choose the installation guide for the host that runs your validator.

| Installation | Scheduler |
|---|---|
| [macOS one-line installer](docs/install/macos.md#one-line-installer) | System LaunchDaemon, automated |
| [Ubuntu or Debian one-line installer](docs/install/ubuntu-debian.md#one-line-installer) | systemd timer, automated |
| [Ubuntu or Debian](docs/install/ubuntu-debian.md) | systemd timer |
| [Ubuntu or Debian under WSL](docs/install/wsl.md) | Windows Task Scheduler with a WSL keep-running task |
| [Native Windows FUNC one-line installer](docs/install/windows-func.md#one-line-installer) | Windows Task Scheduler as SYSTEM, automated |
| [Native Windows with FUNC](docs/install/windows-func.md) | Windows Task Scheduler as SYSTEM |
| [macOS with FUNC, Homebrew or NodeKit](docs/install/macos.md) | System LaunchDaemon |

**Without Nodely telemetry you cannot monitor upgrade progress through Nodely.** Remote reporting works on mainnet and testnet nodes and also requires a valid algod telemetry GUID; the updater ships its own public events token. Local scheduler logs remain available. [Telemetry setup](OPERATIONS.md#upgrader-events-at-the-telemetry-proxy)

NodeUp ships no binaries on any platform. Every new project dependency requires explicit operator signoff before it is added. Runtime tools such as `jq` come from the host. During an authorized upgrade, NodeUp obtains the selected node release from the configured upstream sources.

During interactive setup and scheduler preflight, NodeUp offers to install missing curl, jq and required GnuPG tools through APT, DNF or an existing Homebrew installation. Review the displayed command and enter `y` to run it. Signed native Windows profiles offer GnuPG through WinGet when available. Unattended jobs and dry runs report missing tools without installing packages.

Setup and scheduled polling require no Python installation. The Unix entry point is `updater.sh`. Native Windows uses `updater.ps1`.

1. Deploy or select the immutable application on your network. Obtain its app ID, creator address, network genesis hash and an HTTPS manifest mirror through your own trusted channel. See [application and release operations](OPERATIONS.md).
2. On Linux, WSL and macOS copy `updater.sh`, `dry-upgrade.sh`, `enable-nodely-telemery.sh`, `install-scheduler.sh`, `examples/`, `release-sources.json` and `lib/` into the same administrator-controlled directory. The script runs under Bash 3.2+ and uses `jq` 1.6+, curl, OpenSSL, tar, gzip and standard OS utilities. Linux uses `flock`, and macOS uses `shlock` and `lsof`. On native Windows copy `updater.ps1`, `release-sources.json` and the adjacent `lib/` directory and run with Windows PowerShell 5.1+. On every platform, copy `contract/delegation/escrow.teal` under the same relative path. Enrollment compiles this source using the selected node installation’s AVM 13 `goal`. DEB and RPM installations also use their existing package tools and GnuPG. The updater can retrieve a missing package signing key from Algorand’s configured HTTPS key endpoint.
3. Identify the **data directory for the running service**. Select the corresponding adapter below. Remove overlapping update jobs and exclude Algorand from unattended package upgrades. On Debian, add `Unattended-Upgrade::Package-Blacklist { "^algorand$"; };` to `/etc/apt/apt.conf.d/99-nodely-updater`. In FUNC choose its notification/manual update mode. An independent updater can otherwise change the same executables without consulting the contract.
4. Generate the configuration as the identity that will run the scheduled job. The generator checks the local API, contract, participation keys, live executable and service. The following example is for a NodeKit installation on Debian or Ubuntu. Replace the variables with your values. For a plain packaged systemd service omit the NodeKit option.

```sh
umask 077
/opt/nodely-updater/updater.sh configure \
  --data-dir /var/lib/algorand --state-dir /var/lib/nodely-updater \
  --nodekit /usr/local/bin/nodekit --keyring /etc/nodely-updater/algorand-release.gpg \
  --app-id "$APP_ID" --creator "$CREATOR" --genesis-hash "$GENESIS_HASH" \
  --mirror "$MANIFEST_BASE_URL" > node.json.new &&
  install -m 600 node.json.new /etc/nodely-updater/node.json
/opt/nodely-updater/updater.sh check /etc/nodely-updater/node.json
```

5. Install the [five-minute schedule](SCHEDULING.md). Use one configuration, scheduler and private state directory per binary installation. A gate opened just after a successful poll is picked up on the next five-minute tick when the host is awake, the node is synchronized and the release can be verified. Downloads, installation and health verification take additional time.

Existing configurations can be reused. Previously approved manifests must satisfy the local source policy. For a manifest containing third-party artifact mirrors, replace those URLs, publish and approve the new manifest digest, then open a fresh validator gate. Complete any outstanding transaction with the version that created its journal before switching schedulers. The new scripts reject an unfamiliar journal format.

### Optional mainnet recovery

Use `--mainnet-recovery` with `updater.sh configure`, or `-MainnetRecovery` with `updater.ps1 configure`. For an existing mainnet configuration set `"mainnet_recovery": true`. The default is off.

When the local daemon reports catchup, stops at an unsupported consensus round, or has a stale tip, the updater consults both Nodely and dRPC using the HTTPS origins in the installed `release-sources.json`. Both must report the configured mainnet genesis, the same fresh round and block hash, and the same active authorizations for locally eligible accounts. The updater checks the pinned contract on each endpoint and compares each authorizing account, target digest, release approval binding and expiry. It repeats the decision immediately before stopping the service. An unavailable endpoint, disagreement, or failure to obtain a consistent round blocks the upgrade. Healthy nodes use their local ledger.

Both providers receive the queried validator addresses. Agreement corroborates the RPC responses. The comparison still depends on the providers’ view of mainnet.

This repository is public, so its code calls public algod and indexer endpoints without the Nodely API token. The recovery checks, the release-source canary and the macOS installer use tokenless endpoints; the local node is read through its own token file.

The running binary's build and participation-key inventory always come from the local node. A suspended validator can authorize recovery through its open gate while its on-chain vote and selection keys still match a single in-range local record. An absent, expired or canceled gate grants no release. After installation, the local daemon must itself serve fresh, advancing rounds before the updater clears the journal. [Upgrade scenarios and decision matrix](SCENARIOS.md)

### Installation matrix

| Running installation | Identification and update path |
|---|---|
| Debian / Ubuntu, including WSL | Discover ownership of `/usr/bin/algod` with `dpkg-query`. Verify the detached release signature and daemon inside the exact DEB, simulate dependency changes with APT, then install the local file with dpkg. Holds, outstanding configuration work and additional package changes block the update. |
| Fedora / RHEL family | Discover ownership with RPM. Verify the detached release signature, embedded RPM signature, architecture, identity and signed payload digest. Run an RPM transaction test before upgrading the local package. |
| NodeKit on Linux or macOS | **Upgrading `algod` does not upgrade NodeKit.** Pass `--nodekit /absolute/path/to/nodekit` to use NodeKit to stop and start the service. The validator authorizes a specific `algod` SHA-256. The updater uses DEB, RPM or Homebrew to install that exact release and verifies the installed hash. It skips `nodekit upgrade` because in NodeKit v1.7.1 that command can also update NodeKit itself and has no option to pin the authorized `algod` digest. [NodeKit upgrade implementation](https://github.com/algorandfoundation/nodekit/blob/v1.7.1/cmd/upgrade.go) |
| macOS Homebrew | Use the Foundation tap and the stable `opt` path. Run as the Homebrew owner. The release manifest pins the source tarball, formula and tap commit. A clean tap can fast-forward to that commit. Homebrew consumes the preverified source archive. A tap already ahead of a mismatching recipe requires a newly approved release. [Official formula](https://github.com/algorandfoundation/homebrew-node/blob/main/Formula/algorand.rb) |
| FUNC native Linux / macOS / Windows | The default binary roots are `/usr/share/func/bin`, `/usr/local/share/func/bin`, and `%ProgramData%\func\bin`. FUNC can relocate its data. Pass the actual node data directory, normally the `algorand` directory under the FUNC data root. The updater stages the release tarball, backs up and replaces installed supported tools, and controls `algorand.service`, `func.algorand` or the Windows **Algorand Node** service. Native Windows uses the GalaxyPay go-algo-win release. Adopted installations use their original manager. Dedicated Algorand installations are supported. A shared Voi installation requires separate binaries before enabling unattended updates. [FUNC documentation](https://github.com/GalaxyPay/func) · [service implementation](https://github.com/GalaxyPay/func/blob/main/FUNC/Node.cs) |
| Direct archive replacement on Linux or macOS | Point at the actual data directory, commonly `~/node/data`. Use `--controller goal` for a standalone node owned by the updater identity, or explicitly select its systemd unit or system launch daemon. The adapter replaces existing supported executables from the approved `bin/` members. Configuration, genesis, key and ledger files stay in the data directory. |
| Algorand native tarball installer on Linux or macOS (`update.sh` and `updater`) | Tested with the archive adapter and an explicit goal controller on Linux amd64 and macOS arm64. NodeUp replaces the approved binaries in the installation created by the vendor script. |
| Arch / Omarchy pacman or AUR package | Setup and runtime check pacman ownership of the live executable and refuse archive replacement of a package-owned binary. Official standalone archive installs use the archive path. |
| Docker images, source builds, multiservice shared prefixes | Image-backed nodes should use an image deployment process. A custom installation requires confirming its ownership, executable layout and service lifecycle before using an archive adapter. The project targets the packaged and standalone installations above. |

Dedicated native FUNC on Windows 11 x64 accepts GalaxyPay stable releases whose executables report `dev`. For an existing installation, the updater verifies the daemon’s exact SHA-256 against the executable in the matching published stable archive or its own verified installation record. The Windows and WSL2 results are recorded in [the host acceptance tests](TESTING.md#native-host-acceptance). Six native Apple Silicon installation/controller combinations passed, including timer and rollback checks. [macOS results](tests/results/macos-arm64-2026-12-06.md)

The manual installation guide covers package managers, the official tarball/updater layout and Windows options. The software update guide describes the normal lifecycle for each manager. [Algorand installation guide](https://dev.algorand.co/nodes/installation/manual-installation/) · [Algorand software updates](https://dev.algorand.co/nodes/management/software-updates/)

### What a scheduled poll does

- Checks that the configured live algod owns the API listener and uses numeric loopback with proxies and redirects disabled. Generated configurations follow port changes recorded in `algod.net`; an explicit URL pins the port. Checks genesis hash, catchup status, round age and recent block timestamp. The app ID, creator, approval program and clear program must match.
- Matches local participation keys against on-chain registrations at the decision round. A native booking covers the complete set of matched parents and requires a live grant from each. A Réti booking requires the current owner's grant covering the exact assigned pools.
- Reads the allowlist and account gates within a consistent ledger round. Changing the allowlist entry invalidates existing gates. A gate specifies an inclusive expiry round. Downloads and verification happen while the node stays online.
- Rechecks authorization, installed hash, running process and service immediately before stopping. A matching installed digest is a no-op. A version must strictly increase on the stable channel.
- Journals the operation, installs, checks the exact digest on disk, reconciles service startup and verifies the expected build on the expected network across advancing rounds.

`check` evaluates the same release and preflight checks while the daemon stays online. It writes staging/cache data and may refresh the pinned Homebrew tap and download cache. With a closed gate both commands return successfully without downloading a release. `apply` also resumes an interrupted transaction. Exit code 1 records a refusal or operational failure. Configure monitoring for consecutive nonzero exits and for a missing scheduled run.

If the upgraded daemon responds but the updater cannot verify advancing, fresh rounds during its configured startup health window, the job logs the pre-upgrade round and the last fresh round it observed. Open the link in that message for interactive troubleshooting. [NoA agent](https://g.nodely.io)

See [failure handling and recovery](OPERATIONS.md#failure-handling) and [validation coverage](TESTING.md).

### Preview an upgrade

Run `./updater.sh apply --dry` as the account that runs NodeUp. This launches `dry-upgrade.sh`. You can also use `upgrade --dry` or run the wrapper directly. Native PowerShell uses `.\updater.ps1 apply -Dry`. Each accepts an optional profile path.

With no path, discovery selects the sole running node or the sole verified active-key holder. Ambiguous results prompt for a numbered configuration. The report shows the verified PID, data and executable paths, controller, participation matches, consent and booking. A refusal exits nonzero.

The preview uses temporary scratch space and reads the chain. It leaves the daemon, packages, services, work directory and persistent cache untouched. Release download, signature verification and staging are part of `updater.sh check` or `apply`.

Interactive commands show their preflight steps on the terminal. Scheduler jobs and redirected runs emit plain text. Configuration JSON and selected paths remain on standard output.

### Nodely telemetry

For updater heartbeats, enable Nodely telemetry on the selected mainnet or testnet node. Use the scripts and `lib/` from a NodeUp release archive, or run from a Git checkout. The first scheduled run sends a heartbeat with the updater tag and Git hash. Subsequent runs send one when 24 hours have elapsed since the last accepted heartbeat. [Updater event setup](OPERATIONS.md#upgrader-events-at-the-telemetry-proxy)

Run `./enable-nodely-telemery.sh` for the anonymous name `anon`. Add `--public-name MyNode` to publish `@MyNode`. On native Windows FUNC, use `updater.ps1 telemetry [-PublicName MyNode]`. The helper writes the selected installation's `logging.config`. It retains an existing per-node GUID or creates a new one for that data directory. Settings take effect at the daemon's next restart. The preview and preflight show the configured provider and naming mode. A configured provider alone cannot confirm delivery. Telemetry associates node activity with a persistent GUID. [Nodely quickstart](https://nodely.io/docs/telemetry/quickstart/)

## Credits

Planned by Mythos 5.2.

Implemented by Astra 6.2 and Opus 5.5.

Audited by Mythos 5.2 and Carbon 4.

Tested on real hardware by Astra 6.2, Grok 4.7 and self-hosted DeepSeek 4.1 Flash and GLM 5.2.

## License

Nodely Updater is licensed under the GNU Affero General Public License, version 3 or, at your option, any later version (`AGPL-3.0-or-later`). [Full license text](LICENSE)
