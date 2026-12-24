# Install NodeUp on Ubuntu or Debian

> **Use this guide if** your validator runs on Ubuntu, Debian or a distribution based on them, with systemd 247 or newer.
> **Use another guide** for [macOS](macos.md), [Windows FUNC](windows-func.md) or [Linux inside WSL](wsl.md).

## Quick install (one line)

### Before you run it

- Your node is running, synchronized, and has an active participation key registered on chain.
- Your node is on Algorand **mainnet**. The [verified command](../../README.md#install-copy-and-paste) reads the install script from mainnet gate 3814814814 and installs NodeUp v0.5.14. For testnet use the [manual installation](#manual-installation) with the testnet values.
- You have Pera Wallet with your owner wallet (A). You pay about 3.28 ALGO from it during the install, once for each participation account the node runs ([what it costs](../USER-GUIDE.md#what-it-costs)).
- You run the command in a terminal you can type into. The install shows secret words and QR codes and waits for your payment.

### Run it

Your own synced node reads the script the admins voted into the gate. Install GnuPG first. Set `ALGORAND_DATA` to your node's data directory. For FUNC, write the full path of its `goal` in place of `goal`. If the command finds no script it runs nothing.

1. Check the node without installing NodeUp (Linux):

   ```bash
   goal app box info --app-id 3814814814 -n str:install.sh | sed -n 's/^Value: str://p' | sudo bash -s -- --plan
   ```

2. Install (Linux):

   ```bash
   goal app box info --app-id 3814814814 -n str:install.sh | sed -n 's/^Value: str://p' | sudo bash
   ```

3. Answer `A` (automated) or `C` (custom) at the first question. Follow the screen until it prints `NodeUp 0.5.14 is installed.`

On a node of another network the installer stops with `this installer targets another network` and does not install NodeUp.

### Common options

Put the options after `bash -s --`.

```bash
goal app box info --app-id 3814814814 -n str:install.sh | sed -n 's/^Value: str://p' | sudo bash -s -- --telemetry off --expiry 63072000r
```

| Option | Effect |
|---|---|
| `--plan` | Checks the node and prints the plan. Installs nothing: if `jq` or `curl` is missing it stops and names it. |
| `--yes` | Skips the setup questions. You still need a terminal for the words, the QR codes and the payment. |
| `--nodekit /usr/local/bin/nodekit` | Controls a DEB node running under `algorand.service` through an administrator-owned NodeKit executable. |
| `--custom` | Asks three questions: telemetry, delegate key type, authority length. |
| `--telemetry off` | Does not turn on Nodely telemetry. It does not turn off telemetry that is already on. |
| `--public-name NAME` | Shows the node as `@NAME` in Nodely telemetry instead of `anon`. |
| `--delegate falcon` | Creates a Falcon-1024 delegate instead of Ed25519. `--delegate ADDRESS` uses an account you already have. |
| `--expiry 7776000r`, `31536000r`, `63072000r` or a round | Last round of the grant. Default `31536000r`. |
| Release and gate options | The script in the gate fixes the version, archive SHA-256, download URL, gate, creator and mirror. |

Presets ending in `r` add that many rounds to the current round. Calendar duration depends on block time. A bare number is an absolute round.

All options: [installer options](../REFERENCE.md#installer-options).

## What the installer does

1. Shows its plan and asks `Automated setup [A] or custom [C]?`.
2. Installs `jq` and `curl` with APT if they are missing. It does not run `apt-get update`.
3. Finds the running `algod` and checks that it is synced and has an active participation key registered on chain. It stops if not, or if it finds more than one such node.
4. Detects the installation: DEB package, Linux FUNC, or standalone archive. The job runs as root, except for a standalone node started by `goal`, where it runs as the node owner.
5. Checks that the gate exists on this node's network. `--plan` stops after this step.
6. Downloads NodeUp and requires the pinned archive SHA-256 and a valid signature over the matching checksum list.
7. Replaces `/opt/nodely-updater` with the new scripts.
8. Writes the profile `/etc/nodely-updater/node.json`. State goes to `/var/lib/nodely-updater`.
9. DEB only: adds `Unattended-Upgrade::Package-Blacklist { "^algorand$"; };` to `/etc/apt/apt.conf.d/99-nodely-updater`, so unattended upgrades never touch algod.
10. Turns on Nodely telemetry, unless you chose off. `algod` reads it only when it starts, so when this run turned it on the installer asks `Restart the node now so Nodely telemetry starts? A restart pauses participation for about a minute. [y/N]`. Yes restarts the node through its service manager and waits until it is synced again. No, or `--yes`, leaves the node running: telemetry starts at its next restart, and the step and the summary say so. When telemetry was already on with the same settings, the step says `Nodely telemetry is already on: no restart needed` and asks nothing. No question with `--plan` either.
11. Creates the delegate (B). It shows B's 25 words and a QR code for Pera, and saves the words to `/etc/nodely-updater/delegate.mnemonic`.
12. Shows the payment from your owner wallet (A) to a one-time escrow (D) as a QR code. You send it in Pera with an empty note. The installer waits, then settles the grant.
13. Installs and starts `nodely-updater.timer` (every five minutes).
14. Prints a summary and removes its temporary files.

```mermaid
sequenceDiagram
    participant You
    participant I as Installer
    participant P as Pera Wallet
    participant C as Algorand
    I->>You: 25 words and QR for delegate B
    You->>P: Import B
    I->>You: Payment QR from owner A to escrow D
    You->>P: Send PAY from A, empty note
    P->>C: PAY A to D
    I->>C: Finds the payment and settles the grant
    C-->>I: Grant live, rest of D goes to B
    I->>I: Starts the five-minute timer
```

Files the installer leaves:

| File | Why |
|---|---|
| `/etc/nodely-updater/delegate.mnemonic` | B's 25 words. Anyone who can read them can sign as B. NodeUp never reads or deletes this file: delete it yourself once your own copy is safe. |
| `/etc/nodely-updater/node.json.delegation-*.json` | The public grant request. You need it to [revoke or refund the grant](../USER-GUIDE.md#renew-revoke-or-refund-a-grant). |

The summary ends with what to do next: keep B's words safe, and book each approved release ([booking](../USER-GUIDE.md#when-a-new-release-is-approved-booking)). In 0.5.6 and older it ends instead with `Fund the delegate with a few ALGO` and `Approve the upgrade window in Pera`. Neither applies:

- Settlement already sends 3.208 ALGO to B, enough for about 11 bookings.
- Booking a release is a command-line flow, not a Pera screen.

Send the payment before the `Last settlement round` the installer prints, about 1,200 rounds after the request starts. If you miss it, wait until that round has passed and [refund the escrow](../USER-GUIDE.md#renew-revoke-or-refund-a-grant).

## Manual installation

Use this for a DEB node when you want to run every step yourself. You need a trusted `jq` 1.6 or newer. Every directory on the root job's PATH must be writable only by administrators.

1. Check the node service and package (Linux):

   ```bash
   systemctl status algorand.service
   dpkg-query -W algorand
   ```

2. Get the NodeUp release and check its signed tag. Import the NodeUp release key first ([signing keys](../REFERENCE.md#signing-keys)) (Linux):

   ```bash
   git clone https://github.com/AlgoNode/nodely-updater.git
   cd nodely-updater
   git checkout v0.5.14
   git verify-tag v0.5.14
   ```

3. Copy the scripts and create the private directories (Linux):

   ```bash
   sudo install -d -m 755 /opt/nodely-updater
   git archive HEAD updater.sh dry-upgrade.sh 'enable-nodely-*.sh' install-scheduler.sh examples lib release-sources.json contract/delegation/escrow.teal |
     sudo tar --no-same-owner --no-same-permissions -x -C /opt/nodely-updater
   sudo install -d -m 700 /etc/nodely-updater /var/lib/nodely-updater
   ```

4. Keep unattended upgrades away from algod (Linux). Also remove any other job of yours that updates the node. Security updates for other packages stay on.

   ```bash
   echo 'Unattended-Upgrade::Package-Blacklist { "^algorand$"; };' | sudo tee -a /etc/apt/apt.conf.d/99-nodely-updater
   ```
   If you hold the package with `apt-mark hold algorand`, add this exclusion first and then remove the hold (`sudo apt-mark unhold algorand`). NodeUp refuses a held package.


5. Set the gate values. These are the mainnet values the install command uses (Linux):

   ```bash
   APP_ID=3814814814
   CREATOR=BYWHDDCKY5QTP3ZAKF4LIHICZXOP5LR6FBLDUJ4NQG6BQZZYITWVGSEKVA
   GENESIS_HASH='wGHE2Pwdvd7S12BL5FaOP20EGYesN73ktiC1qzkkit8='
   MANIFEST_BASE_URL=https://nup.run/m
   ```

   On testnet use `APP_ID=781362887`, `CREATOR=COOP4HTKFJZCEZBDXCTCQBVIGOQXLBPNMBASVT3MYUCSDRZVYRVHFR6P2E`, `GENESIS_HASH='SGO1GKSzyE7IEPItTxCByw9x8FmnrCDexi9/cOUJOiI='` instead. The mirror stays the same.

6. Write the profile. `/var/lib/algorand` is the DEB default; use your node's data directory if it differs (Linux):

   ```bash
   umask 077
   profile=$(mktemp)
   sudo /opt/nodely-updater/updater.sh configure \
     --data-dir /var/lib/algorand --state-dir /var/lib/nodely-updater \
     --controller systemd --app-id "$APP_ID" --creator "$CREATOR" \
     --genesis-hash "$GENESIS_HASH" --mirror "$MANIFEST_BASE_URL" > "$profile" &&
     sudo install -m 600 "$profile" /etc/nodely-updater/node.json
   rm -f "$profile"
   ```

   | Your node | Change to the command |
   |---|---|
   | Managed by NodeKit | Replace `--controller systemd` with `--nodekit /absolute/path/to/nodekit` (an administrator-owned binary) |
   | Réti pool node | Add `--reti-validator ID --reti-node SLOT` |

7. Check the profile (Linux). The adapter must be `deb`, and the node and participation accounts must be yours. Fix any error before you go on.

   ```bash
   sudo /opt/nodely-updater/updater.sh preview /etc/nodely-updater/node.json
   ```

8. Register the timer in an interactive terminal (Linux):

   ```bash
   sudo /opt/nodely-updater/install-scheduler.sh /etc/nodely-updater/node.json
   ```

   If the node has no grant yet, registration runs the grant setup:

   | Prompt | Your answer |
   |---|---|
   | `Choose 1, 2 or 3` | `1` new Falcon-1024 delegate, `2` new Ed25519 delegate (Pera Algo25), `3` an existing address |
   | `... enter the address shown by your wallet to confirm the backup` | B's address from your signing wallet |
   | `Enter the last round of delegated authority` | A round number above the current round shown |
   | `Type yes to continue` | `yes`, after you check the amount |
   | Payment QR | Send the PAY from A in Pera, empty note |

   A checkbox screen then sets Nodely telemetry. Use the arrow keys or Tab to move, Space to toggle, and Enter on **Apply choices**.

More on manual registration: [SCHEDULING.md](../SCHEDULING.md).

## Check that it runs

1. See the timer and its next run (Linux):

   ```bash
   systemctl list-timers --all nodely-updater.timer
   ```

2. Read the last polls, after the first one has run (Linux):

   ```bash
   sudo journalctl -u nodely-updater.service -n 40
   ```

3. Read the result of the last poll (Linux):

   ```bash
   sudo jq . /var/lib/nodely-updater/last-poll.json
   ```

A healthy node looks like this:

| Check | Healthy result |
|---|---|
| Timer | `nodely-updater.timer` has a time in the `NEXT` column |
| Journal | `No currently authorized release`, `Approved daemon already installed`, or `Release cached; outside booking window` |
| `last-poll.json` | `"outcome": "succeeded"` |

Remote progress needs Nodely telemetry on a mainnet or testnet node with a valid telemetry GUID. Without it you see progress only in the journal. See [telemetry](../USER-GUIDE.md#telemetry).

## Change or remove the job

| Task | Command (Linux) |
|---|---|
| Reinstall or update NodeUp | Run the [install command](#run-it) again. It replaces `/opt/nodely-updater`. |
| Refresh the timer after a script or profile change | `sudo /opt/nodely-updater/install-scheduler.sh --refresh` |
| Register the timer while an APT auto-install policy still covers algorand | Add `--force` to the registration command. Every poll still refuses to upgrade until you add the `Package-Blacklist` entry from step 4. |
| Remove the timer and service | `sudo /opt/nodely-updater/install-scheduler.sh --uninstall` |

If an upgrade is running, `--uninstall` leaves the timer enabled. Run it again after the upgrade ends.

The install command ending in `sudo bash -s -- --uninstall` [removes the job and archives the installation](../REFERENCE.md#uninstall-nodeup). Revoke the grant first if you want to end it.

On the scheduler helper, `--uninstall` removes only the timer and service. `/opt/nodely-updater`, `/etc/nodely-updater`, `/var/lib/nodely-updater` and the APT policy file stay.

Removing the job does not end the grant: [revoke it](../USER-GUIDE.md#renew-revoke-or-refund-a-grant) separately.

## Next steps

- [Authorize upgrades (the grant)](../USER-GUIDE.md#authorize-upgrades-the-grant)
- [When a new release is approved (booking)](../USER-GUIDE.md#when-a-new-release-is-approved-booking)
- [Watch an upgrade](../USER-GUIDE.md#watch-an-upgrade)
- [Installer options](../REFERENCE.md#installer-options)
