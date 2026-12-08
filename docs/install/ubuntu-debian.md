# Install NodeUp on Ubuntu or Debian

## One-line installer

The installer handles a host that already runs a synchronized validator with an active participation key. It shows every step, offers the automated setup or a custom one, and then installs the verified release, excludes algod from unattended upgrades, enables Nodely telemetry, creates the upgrade delegate with its words and QR for Pera Wallet, prints the owner's payment QR and waits for the grant, registers the five-minute systemd timer and removes its scratch files. It refuses before downloading when no running node is synced with an active key registered for its account, and on hosts that are neither Ubuntu nor Debian or lack systemd 247 or newer.

```sh
curl -fsSL https://raw.githubusercontent.com/AlgoNode/nodely-updater/main/install-linux.sh |
  sudo bash -s -- --app-id "$APP_ID" --creator "$CREATOR" --mirror "$MANIFEST_BASE_URL" \
                    --token "$UPDATER_TOKEN"
```

The gate identity comes from the deployment operator. Without `--token`, remote upgrade monitoring stays unavailable and the journal is the only progress record. Useful options: `--telemetry off`, `--delegate falcon`, `--expiry 90d|1y|2y`, `--public-name NAME`, `--version X.Y.Z`, `--release-base URL` (mirror), `--plan` (checks the node and prints the plan without changing anything), and `--yes` (automated setup without prompting). A DEB installation keeps the profile in `/etc/nodely-updater`; a standalone node owned by an account runs the job as that account with the profile and state private to it.

The delegate signs bookings later, so fund it with a few ALGO after importing it into Pera Wallet.
The installer needs a NodeUp release that includes the `enroll` action. Releases before it, including v0.5.1, are refused with a message; point `--release-base` at a newer mirror until the next release is published. The owner wallet approves the first payment and every upgrade window.

## Prepare the host

Use this guide for a running, synchronized Algorand validator installed from a DEB package. The standard timer runs as root every five minutes. It requires systemd 247 or newer. For a Windows-hosted distro, follow the [WSL guide](wsl.md).

Start in a trusted NodeUp Git checkout at the release you intend to install. Confirm that `algorand.service` owns the expected daemon. The example uses its default data directory. Replace it if the service uses a different one.

```bash
systemctl status algorand.service
dpkg-query -W algorand
sudo install -d -m 755 /opt/nodely-updater
git archive HEAD updater.sh dry-upgrade.sh enable-nodely-telemery.sh install-scheduler.sh examples lib release-sources.json contract/delegation/escrow.teal |
  sudo tar --no-same-owner --no-same-permissions -x -C /opt/nodely-updater
sudo install -d -m 700 /etc/nodely-updater /var/lib/nodely-updater
```

Exclude algod from unattended APT upgrades. Add the following entry to `/etc/apt/apt.conf.d/99-nodely-updater` and remove overlapping jobs that update the node. Leave security updates for other packages enabled.

```text
Unattended-Upgrade::Package-Blacklist { "^algorand$"; };
```

## Generate and check the profile

Set `APP_ID`, `CREATOR`, `GENESIS_HASH`, and `MANIFEST_BASE_URL` to the gate application ID, creator address, base64 network genesis hash, and HTTPS manifest mirror supplied by your deployment operator. For NodeKit, replace `--controller systemd` with `--nodekit /absolute/path/to/nodekit` using an administrator-owned binary. For a Réti node, also pass `--reti-validator ID --reti-node SLOT`.

```bash
umask 077
profile=$(mktemp)
sudo /opt/nodely-updater/updater.sh configure \
  --data-dir /var/lib/algorand --state-dir /var/lib/nodely-updater \
  --controller systemd --app-id "$APP_ID" --creator "$CREATOR" \
  --genesis-hash "$GENESIS_HASH" --mirror "$MANIFEST_BASE_URL" > "$profile" &&
  sudo install -m 600 "$profile" /etc/nodely-updater/node.json
rm -f "$profile"
sudo /opt/nodely-updater/updater.sh preview /etc/nodely-updater/node.json
```

Confirm the adapter is `deb` and that the displayed node and participation accounts are yours. If preview reports an error, resolve it before registering.

## Register and verify

Run registration in an interactive terminal. If a delegation is needed, follow the wallet prompts and keep the public request alongside the profile.

```bash
sudo /opt/nodely-updater/install-scheduler.sh /etc/nodely-updater/node.json
systemctl list-timers --all nodely-updater.timer
sudo journalctl -u nodely-updater.service -n 40
```

Look for the next timer trigger and, after it fires, a poll result in the journal. Use the same installer with `--refresh` after changing the job or `--uninstall` to remove it.

**Remote monitoring.** Without Nodely telemetry, you cannot monitor this node’s upgrade progress through Nodely. Mainnet reporting also needs a valid algod telemetry GUID and a scoped updater token in the private state directory. To capture the installation event, provision the token before registration. Local progress remains available in the journal. [Telemetry setup](../../OPERATIONS.md#upgrader-events-at-the-telemetry-proxy)
