# Install NodeUp on macOS

> **Use this guide if** your validator runs on a Mac as a FUNC, Homebrew or standalone node.
> **Use another guide** for [Ubuntu or Debian](ubuntu-debian.md), [Windows FUNC](windows-func.md) or [Linux inside WSL](wsl.md).

## Quick install (one line)

### Before you run it

- Your node is running, synchronized, and has an active participation key registered on chain.
- Your node is on Algorand **mainnet**. The [verified command](../../README.md#install-copy-and-paste) reads the install script from mainnet gate 3814814814 and installs NodeUp v0.5.15. For testnet use the [manual installation](#manual-installation) with the testnet values.
- You have Pera Wallet with your owner wallet (A). You pay about 3.28 ALGO from it during the install, once for each participation account the node runs ([what it costs](../USER-GUIDE.md#what-it-costs)).
- Homebrew is installed if your Mac lacks `jq`. FUNC only: the job runs as root and needs a `jq` that only root can change. Use a macOS that has `/usr/bin/jq`; Homebrew's `jq` is refused ([a root job's tools](#a-root-jobs-tools)). Keep `/usr/bin` on the administrator's PATH for the system tools `curl`, `tar` and `shasum`. The installer uses `/usr/bin/shasum` for SHA-512/256.
- Optional, for binary-only releases: `gpgv`. The installer offers `gnupg` from Homebrew. FUNC only: the job runs as root and uses only a root-owned `gpgv`, so install the GnuPG for macOS package from gnupg.org instead ([book a binary-only release](../USER-GUIDE.md#book-a-binary-only-release)).
- FUNC only: FUNC node updates are set to manual or notify.
- You run the command in Terminal. The install shows secret words and QR codes and waits for your payment.

### Run it

Your own synced node reads the script the admins voted into the gate. Install GnuPG first. Set `ALGORAND_DATA` to your node's data directory. For FUNC, write the full path of its `goal` in place of `goal`. If the command finds no script it runs nothing.

1. Check the node without installing NodeUp (macOS):

   ```bash
   goal app box info --app-id 3814814814 -n str:install.sh | sed -n 's/^Value: str://p' | sudo bash -s -- --plan
   ```

2. Install (macOS):

   ```bash
   goal app box info --app-id 3814814814 -n str:install.sh | sed -n 's/^Value: str://p' | sudo bash
   ```

3. Answer `A` (automated) or `C` (custom) at the first question. Follow the screen until it prints `NodeUp 0.5.15 is installed.`

The same command serves Linux and macOS. On a node of another network the installer stops with `this installer targets another network` and does not install NodeUp.

### Common options

Put the options after `bash -s --`.

```bash
goal app box info --app-id 3814814814 -n str:install.sh | sed -n 's/^Value: str://p' | sudo bash -s -- --telemetry off --expiry 63072000r
```

| Option | Effect |
|---|---|
| `--plan` | Checks the node and prints the plan. Installs nothing: if a tool is missing it stops and names it. |
| `--yes` | Skips the setup questions. You still need a terminal for the words, the QR codes and the payment. |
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
2. Installs missing `jq` with Homebrew as the Homebrew owner. On FUNC the installer then stops, because a root job cannot use that one ([a root job's tools](#a-root-jobs-tools)). Checks that `/usr/bin/shasum` has SHA-512/256.
   - Step "Binary-only releases": finds `gpgv` or offers `gnupg` from Homebrew. On FUNC, a `gpgv` that is not root-owned is left out of the job's PATH, with the warning `gpgv in DIR is not root-owned: this root job will refuse binary-only releases and early releases that Algorand signs; install the GnuPG for macOS package (gnupg.org) for a root-owned gpgv`.
3. Finds the running `algod` and checks that it is synced. At least one local participation key must be effective at the current round and match the registered vote and selection keys of an online account.
4. Detects the installation and picks how to stop and start the node:

   | Installation | Node control | Job runs as |
   |---|---|---|
   | FUNC | LaunchDaemon `func.algorand` | root |
   | Homebrew (`algorandfoundation/node/algorand`) | its LaunchDaemon if one runs the node, else NodeKit if it sits next to `brew`, else `goal` | node owner |
   | Standalone archive | its LaunchDaemon if one runs the node, else `goal` | node owner |

5. Checks that the gate exists on this node's network. `--plan` stops after this step.
6. Downloads NodeUp and requires the pinned archive SHA-256 and a valid signature over the matching checksum list.
7. Replaces `/opt/nodely-updater` with the new scripts.
8. Writes the profile `/etc/nodely-updater/node.json`. State goes to `/var/lib/nodely-updater`.
9. Turns on Nodely telemetry, unless you chose off. `algod` reads it only when it starts, so when this run turned it on the installer asks `Restart the node now so Nodely telemetry starts? A restart pauses participation for about a minute. [y/N]`. Yes restarts the node through its service manager and waits until it is synced again. No, or `--yes`, leaves the node running: telemetry starts at its next restart, and the step and the summary say so. When telemetry was already on with the same settings, the step says `Nodely telemetry is already on: no restart needed` and asks nothing. No question with `--plan` either.
10. Creates the delegate (B). It shows B's 25 words and a QR code for Pera, and saves the words to `/etc/nodely-updater/delegate.mnemonic`.
11. Shows the payment from your owner wallet (A) to a one-time escrow (D) as a QR code. You send it in Pera with an empty note. The installer waits, then settles the grant.
12. If the job runs as the node owner and the node is a LaunchDaemon, writes `/etc/sudoers.d/nodely-updater`. It lets that account stop and start only that LaunchDaemon.
13. Builds `/Library/Application Support/Nodely Updater/prepared.plist` and registers the LaunchDaemon `org.nodely.updater` (every five minutes).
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
    I->>I: Registers the five-minute LaunchDaemon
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

### FUNC node

This assumes a dedicated FUNC node that is running and synchronized, FUNC updates set to manual or notify, and a trusted `jq` 1.6 or newer for the root job. The grant setup takes SHA-512/256 from the system `/usr/bin/shasum`. Every directory on the root job's PATH must be writable only by administrators.

1. Check the FUNC service (macOS):

   ```bash
   sudo launchctl print system/func.algorand
   ```

2. Get the NodeUp release and check its signed tag. Import the NodeUp release key first ([signing keys](../REFERENCE.md#signing-keys)) (macOS):

   ```bash
   git clone https://github.com/AlgoNode/nodely-updater.git
   cd nodely-updater
   git checkout v0.5.15
   git verify-tag v0.5.15
   ```

3. Copy the scripts and create the private directories (macOS):

   ```bash
   sudo install -d -m 755 /opt/nodely-updater
   git archive HEAD updater.sh dry-upgrade.sh 'enable-nodely-*.sh' examples lib release-sources.json contract/delegation/escrow.teal |
     sudo tar --no-same-owner --no-same-permissions -x -C /opt/nodely-updater
   sudo install -d -m 700 /etc/nodely-updater /var/lib/nodely-updater
   ```

4. Set the gate values. These are the mainnet values the install command uses (macOS):

   ```bash
   APP_ID=3814814814
   CREATOR=BYWHDDCKY5QTP3ZAKF4LIHICZXOP5LR6FBLDUJ4NQG6BQZZYITWVGSEKVA
   GENESIS_HASH='wGHE2Pwdvd7S12BL5FaOP20EGYesN73ktiC1qzkkit8='
   MANIFEST_BASE_URL=https://nup.run/m
   ```

   On testnet use `APP_ID=781362887`, `CREATOR=COOP4HTKFJZCEZBDXCTCQBVIGOQXLBPNMBASVT3MYUCSDRZVYRVHFR6P2E`, `GENESIS_HASH='SGO1GKSzyE7IEPItTxCByw9x8FmnrCDexi9/cOUJOiI='` instead. The mirror stays the same.

5. Write the profile. Use your actual data directory if FUNC was relocated (macOS):

   ```bash
   umask 077
   profile=$(mktemp)
   sudo /opt/nodely-updater/updater.sh configure \
     --data-dir /usr/local/share/func/algorand --state-dir /var/lib/nodely-updater \
     --controller launchd --app-id "$APP_ID" --creator "$CREATOR" \
     --genesis-hash "$GENESIS_HASH" --mirror "$MANIFEST_BASE_URL" > "$profile" &&
     sudo install -m 600 "$profile" /etc/nodely-updater/node.json
   rm -f "$profile"
   ```

6. Check the profile (macOS). It must show your node, your accounts and the FUNC adapter.

   ```bash
   sudo /opt/nodely-updater/updater.sh preview /etc/nodely-updater/node.json
   ```

7. Register the LaunchDaemon in Terminal (macOS). It finds the saved profile. If the node has no grant yet, it runs the grant setup: choose the delegate type, back up B and verify its address, enter the last round of the grant, type `yes`, and send the payment from A.

   ```bash
   sudo /opt/nodely-updater/examples/launchd/register.sh
   ```

   For a node without a grant, register a prepared plist instead. Copy [the plist template](../../examples/launchd/org.nodely.updater.plist), add the folder of a root-owned `jq` to its `EnvironmentVariables.PATH` if your macOS has no `/usr/bin/jq` (and the folder of a root-owned `gpgv`, for binary-only releases), then pass its absolute path to `register.sh`. It refuses a root job whose PATH another user can change. Or use the install command, which does this for you.

### A root job's tools

A FUNC job runs as root every five minutes. Any user who can change a program it runs, a library of that program or a folder on its PATH becomes root. So the installer and `register.sh` accept only:

- folders that belong to root, as does every folder above them, and that nobody else can write to;
- `/usr/bin/jq`, or another `jq` that belongs to root together with every library it loads.

Homebrew's folders belong to the Homebrew user, on an Intel Mac `/usr/local/bin` too. If your macOS has no `/usr/bin/jq`, put the official binary from jqlang.org in a folder such as `/opt/nodeup-tools`, owned by root with mode 755, install Apple's command line tools (`xcode-select --install`), and run the installer with that folder on the PATH.

A FUNC install made by NodeUp 0.5.14 or earlier has `/usr/local/bin` first on its job's PATH and may use a copy of Homebrew's `jq` there. Rerun the install command of 0.5.15 or later to replace the job. The old `/usr/local/bin/jq` stays; NodeUp no longer uses it, so remove it if nothing else does.

### Homebrew or NodeKit node

1. Do steps 2 to 4 above. The scripts stay under the root-owned `/opt/nodely-updater`.
2. Run `configure` and `preview` as the **Homebrew and node data owner**, not root. Use that account's data directory, a separate private state directory it owns, and a profile directory it can write during the grant setup.
3. Pick the controller that starts your running validator:

   | Your node is started by | `configure` argument |
   |---|---|
   | `goal` (standalone) | `--controller goal` |
   | NodeKit system service | `--nodekit /absolute/path/to/nodekit` |
   | A system LaunchDaemon | `--controller launchd --label YOUR_NODE_LABEL` |

4. Prepare the job file. Copy [the plist template](../../examples/launchd/org.nodely.updater.plist) to a protected path owned by an administrator, then set:

   | Key | Value |
   |---|---|
   | `ProgramArguments[3]` | absolute path of the profile |
   | `UserName` | the node owner |
   | `EnvironmentVariables.HOME` | the node owner's home |
   | `EnvironmentVariables.PATH` | include the Homebrew `bin` directory |
   | `ProgramArguments` index 7 after `--log-file` | a file in a directory the node owner can write |

5. Register it (macOS):

   ```bash
   sudo /opt/nodely-updater/examples/launchd/register.sh /absolute/path/to/prepared.plist
   ```

6. With the launchd or NodeKit controller, check that the node owner can stop and start the node service without a password prompt. For the launchd controller, the installer writes `/etc/sudoers.d/nodely-updater`, which lets the node owner run `launchctl bootout` and `bootstrap` for that LaunchDaemon only. For NodeKit it writes no rule: check that `nodekit stop` and `nodekit start` work for the node owner without a prompt.
7. Keep the `algorandfoundation/node` tap clean and on `main`. NodeUp fast-forwards it to the approved commit. If the tap has local changes (`tap has changed`) or has moved past that commit with a different formula, the upgrade refuses. Restore the tap, or wait for a newly approved release that matches it.

LaunchDaemon settings and service permissions: [SCHEDULING.md](../SCHEDULING.md).

## Check that it runs

1. See the job and its last exit code (macOS):

   ```bash
   sudo launchctl print system/org.nodely.updater
   ```

2. Read the last polls (macOS):

   ```bash
   sudo tail -n 40 /var/log/nodely-updater.log
   ```

3. Read the result of the last poll (macOS):

   ```bash
   sudo jq . /var/lib/nodely-updater/last-poll.json
   ```

A healthy node looks like this:

| Check | Healthy result |
|---|---|
| `launchctl print` | the job is listed, `last exit code = 0` after the first poll |
| Log | `No currently authorized release`, `Approved daemon already installed`, or `Release cached; outside booking window` |
| `last-poll.json` | `"outcome": "succeeded"` |

The job runs at load and every five minutes while the Mac is awake. New templates rotate the log to `.1` at 1 MiB. Non-root jobs write `~/nodely-updater.log` in the scheduled user’s home directory. Remote progress needs Nodely telemetry on a mainnet or testnet node with a valid telemetry GUID ([telemetry](../USER-GUIDE.md#telemetry)).

## Change or remove the job

| Task | Command (macOS) |
|---|---|
| Reinstall or update NodeUp | Run the [install command](#run-it) again. It replaces `/opt/nodely-updater`. |
| Refresh the job after a script or plist change | `sudo /opt/nodely-updater/examples/launchd/register.sh --refresh "/Library/Application Support/Nodely Updater/prepared.plist"` |
| Register the job while Homebrew autoupdate still upgrades packages | Add `--force` to the registration command. Every poll still refuses to upgrade until you remove the `brew upgrade` part of the autoupdate job. |
| Remove the job | `sudo /opt/nodely-updater/examples/launchd/register.sh --uninstall` |

After a one-line install, always pass `prepared.plist` to `--refresh`. Without it the job is rebuilt from the stock template and loses the installer's PATH and account settings.

The install command ending in `sudo bash -s -- --uninstall` [removes the job and archives the installation](../REFERENCE.md#uninstall-nodeup). Revoke the grant first if you want to end it.

On the scheduler helper, `--uninstall` removes only the LaunchDaemon and refuses while a poll is running. Scripts, profile, state, log, the sudoers file and `prepared.plist` stay.

Removing the job does not end the grant: [revoke it](../USER-GUIDE.md#renew-revoke-or-refund-a-grant) separately.

## Next steps

- [Authorize upgrades (the grant)](../USER-GUIDE.md#authorize-upgrades-the-grant)
- [When a new release is approved (booking)](../USER-GUIDE.md#when-a-new-release-is-approved-booking)
- [Watch an upgrade](../USER-GUIDE.md#watch-an-upgrade)
- [Installer options](../REFERENCE.md#installer-options)
