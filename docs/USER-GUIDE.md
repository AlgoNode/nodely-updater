# NodeUp user guide

This guide is for validators who run NodeUp 0.5.8 or plan to install it. The [README](../README.md) has the short install. Every command, option, file and message is listed in the [reference](REFERENCE.md), and admin topics are in [governance](GOVERNANCE.md).

## Words used in this guide

| Word | Plain meaning |
|---|---|
| NodeUp | These scripts. They run on your node every five minutes and install a new `algod` only when every check passes. |
| gate | The on-chain application that records approved releases and bookings. It cannot be deleted. The older testnet gate 781261064 cannot change. Gate 781362887 and newer gates can be upgraded after a public wait ([can the rules change?](#can-the-rules-change)). |
| admins | The holders of the gate's seats. A majority of them approves a release; in the current contract, rejects can raise that majority and one admin can hold a release for a while ([voting](GOVERNANCE.md#voting)). Also called governors. |
| guardian | A key that can only pause new installations. |
| pending upgrade | A contract change the admin majority approved that waits for its ready time. NodeUp prints it. |
| proposal | An on-chain record of one release manifest: its version and the SHA-256 of each `algod` it lists. On the next gate, only a proposed `algod` can be approved. |
| approval | The admins' vote for one exact release: the SHA-256 of `algod` and of the release manifest. One approval covers one `algod`. |
| owner wallet (A) | The wallet of your validator account. For setup it only sends ordinary payments. |
| delegate (B) | A separate, low-value account that books upgrades for your node. |
| escrow (D) | A one-time payment address that NodeUp shows during setup. Nobody holds a key for it. |
| grant | A's permission for B to book upgrades for one node, until an expiry round. |
| booking | B's reservation of one approved release and a start window for one node. |
| profile | `node.json`, the settings file NodeUp writes for your node. |
| poll | One five-minute run of NodeUp. |
| round | One Algorand block. Expiry dates are given in rounds, not days. |

## How NodeUp works

```mermaid
flowchart TD
    U["Upstream publishes a stable algod release"] --> M["Publisher writes a manifest of file hashes"]
    M --> Q["One admin or the automated attester proposes it: version and algod hashes on-chain"]
    Q --> V["Admin majority approves the algod and manifest hashes"]
    V --> K["Your delegate B books a start window for your node"]
    K --> P["Your node polls every five minutes"]
    P --> C{"Files match the approval and the local whitelist?"}
    C -- "no" --> R["Old version keeps running"]
    C -- "yes" --> W["Wait for the booked window"]
    W --> S["Stop, install, restart"]
    S --> H{"Right build and ledger advancing?"}
    H -- "yes" --> D["Upgrade done"]
    H -- "no" --> J["Journal kept for recovery"]
```

Three accounts take part. Only A holds money you care about. To grant or revoke, A signs only a plain payment. The one optional exception is [cancelling a booking](#when-a-new-release-is-approved-booking) by hand.

```mermaid
flowchart LR
    A["Owner wallet A<br/>in Pera"] -- "one PAY to grant<br/>one PAY to revoke" --> D["Escrow D<br/>one-time address"]
    D -- "records the grant" --> R["Delegation registry"]
    D -- "booking budget" --> B["Delegate B"]
    B -- "signs bookings" --> G["Gate"]
    G -- "checks the grant" --> R
    N["Your node"] -- "reads only" --> G
```

| Action | Admins | Guardian | Owner wallet (A) | Delegate (B) | Your node |
|---|---|---|---|---|---|
| Propose a release (version and `algod` hashes) | Any one admin, or the automated attester | No | No | No | Checks the version against it |
| Approve or withdraw a release | Majority vote | No | No | No | No |
| Pause new installations | Any one admin | Yes | No | No | No |
| Resume after a pause | Majority vote | No | No | No | No |
| Upgrade the gate's or registry's program (next gate only) | Majority vote, then the gate's wait (at least 15 minutes, three days once enabled on format 3) | No | No | No | Shows it during the wait, follows it after |
| Grant or revoke B's authority | No | No | Yes, one PAY each | No | Builds the request |
| Book or replace a booking | No | No | No | Yes, approved releases only | Builds the unsigned file |
| Install a release | No | No | No | No | Yes, after every check |

What the gate can and cannot do:

- It stores only hashes. It cannot tell your node where to download anything.
- Allowed download locations are in a file on your node, `release-sources.json` beside the scripts. See [release sources](REFERENCE.md#release-sources).
- Binaries always come from the official upstream releases: `algorand/go-algorand`, or `GalaxyPay/go-algo-win` for Windows FUNC. NodeUp ships no binaries.
- The current gate program never sends ALGO and never rekeys an account. On the next gate an executed upgrade could ([can the rules change?](#can-the-rules-change)).
- A release must be stable and newer than the one you run. NodeUp never downgrades on its own.
- On a gate running the current program, the version is also on-chain in the release proposal. Your node refuses a manifest whose version differs (`release proposal mismatch`). The testnet gate runs the older program, without proposals.

### Can the rules change?

| Gate | Answer |
|---|---|
| Older testnet gate 781362887 and its registry | No. Their programs can never change. |
| Next gate and its registry (testnet gate 781362887, wait 15 minutes) | Yes, by an upgrade: an admin majority approves the exact new program, then everyone waits the gate's wait (at least 15 minutes, three days once enabled on format 3). After the wait anyone can install exactly that program. There is no veto. The admins can also give up upgrades for good. |

- An upgrade keeps the gate's ID and address, your grant and your bookings. You do nothing if you agree.
- A new program could change every rule, including writing bookings for your node. It still cannot make your node install anything but an official, newer release from your local whitelist.
- During the wait your node prints the pending change ([watch an upgrade](#watch-an-upgrade)). That wait is your time to decide.
- Read `wait` on your gate. Mainnet deployment is planned to start with a 15-minute wait. Under format 3 a majority can raise this once to three days, which invalidates pending decisions for both applications. See [Upgrade the contracts](GOVERNANCE.md#upgrade-the-contracts).
- Full rules and risks: [governance: upgrade the contracts](GOVERNANCE.md#upgrade-the-contracts).

You still trust the upstream maintainers, GitHub's release records, and whoever installs NodeUp on your node. All checks are listed in [verification steps](REFERENCE.md#verification-steps).

## Before you install

- [ ] A running validator node that is in sync.
- [ ] An active participation key on that node, registered on chain for your account.
- [ ] A supported system and installation type. See [supported installations](REFERENCE.md#supported-installations).
- [ ] FUNC users: FUNC node updates set to manual or notify. NodeUp refuses automatic FUNC updates.
- [ ] Pera Wallet on your phone with the owner account (A) in it, switched to the same network as the node (TestNet today). The payment QR does not name a network.
- [ ] About 3.3 ALGO per grant in the paying wallet: one grant per matched participation account on a native node, or one grant paid by the Réti validator owner.
- [ ] An interactive terminal. Setup shows QR codes and waits for your payment, so do not run it from a script.

Current status:

- The protected one-liners target **Algorand testnet** only (gate application 781362887, installer registry 781436871) and install NodeUp v0.5.8.
- Mainnet has no installer registry yet. It is pending independent admins.
- No mainnet gate is deployed yet. On a node of another network the installer stops with `this installer targets another network` and changes nothing.

## Install

Use the protected one-liner from [the README](../README.md#install-copy-and-paste): it reads the approved installer hash from testnet installer registry 781436871 and runs the nup.run installer only if it matches. Mainnet is pending independent admins. The same check, as local files `check.sh` and `check.ps1`, comes from the signed site tag `site-testnet-2026-12-13` ([validator bootstrap](../contract/installer/README.md#validator-bootstrap)). This guide shows the file form; the one-liner takes the same options.

| System | Install | Dry run, does not install NodeUp |
|---|---|---|
| Ubuntu or Debian, macOS | `bash ./check.sh` | `bash ./check.sh --plan` |
| Windows with FUNC, elevated Windows PowerShell | `.\check.ps1` | `.\check.ps1 -Plan` |

Other options go at the end: after `bash ./check.sh` or `.\check.ps1`, after the last word `nodeup` of the Linux and macOS one-liner, or after the closing `}` of the Windows one-liner. All of them are in [installer options](REFERENCE.md#installer-options). The dry run installs nothing. In 0.5.6 and older it installs missing `jq` and `curl` on Linux and macOS.

Next, from gate format 5: the install script comes from the gate itself ([README](../README.md#next-the-install-script-from-the-gate)). Not live until the testnet gate runs format 5 and the admins vote the scripts in.

| System | Install from the gate | Options |
|---|---|---|
| Ubuntu or Debian, macOS | `goal app box info --app-id 781362887 -n str:install.sh \| sed -n 's/^Value: str://p' \| sudo bash` | `... \| sudo bash -s -- --plan` |
| Windows with FUNC, elevated Windows PowerShell | `iex (-join ((& $env:NUP_GOAL app box info --app-id 781362887 -n str:install.ps1) -match '^Value: str:' -replace '^Value: str:'))` | `$env:NUP_OPTIONS='-Plan'` first |

What the installer does, in order:

1. Shows its plan and asks `Automated setup [A] or custom [C]?`.
2. Checks its tools. It installs missing `jq` and `curl` with APT on Ubuntu and Debian, or with Homebrew on macOS. macOS: SHA-512/256 comes from the system `/usr/bin/shasum`; Homebrew `openssl@3` is no longer installed. A dry run installs nothing and stops here if one is missing.
   - Step "Binary-only releases": it looks for `gpgv` (or `gpgv2`) and offers to install it: `gpgv` with APT, `gnupg2` with DNF, `gnupg` with Homebrew. Without it the node keeps running and refuses binary-only releases.
   - macOS FUNC: a `gpgv` that is not root-owned, such as Homebrew's, is left out of the root job, with a warning ([Book a binary-only release](#book-a-binary-only-release), step 1).
3. Finds the running `algod` and checks that it is in sync with an active registered key.
4. Detects the installation type (package, FUNC, Homebrew or standalone) and how to stop and start it.
5. Checks that the gate exists on your node's network. A dry run stops here.
6. Requires GnuPG to verify the signed checksum list and compares the download with the approved archive digest.
7. Copies the scripts and writes the profile.
8. Debian package only: excludes `algorand` from unattended upgrades.
9. Turns on Nodely telemetry, unless you chose off. `algod` reads it only when it starts.
   - When this run turned it on and the node is running, it asks `Restart the node now so Nodely telemetry starts? A restart pauses participation for about a minute. [y/N]`. Yes restarts the node through its own service manager (systemd, launchd, NodeKit or `goal`; on Windows the Algorand Node service) and waits until it is synced again. No, or `--yes` (Windows `-Yes`), leaves the node running: telemetry starts at its next restart, and the step and the summary say so. When telemetry was already on with the same settings, the step says `Nodely telemetry is already on: no restart needed` and asks nothing. No question with `--plan` either.
10. Creates the grant. You pay from Pera here. See [Authorize upgrades](#authorize-upgrades-the-grant).
11. macOS, when the job runs as the node owner and launchd runs the node: lets that user run `launchctl bootout` and `bootstrap` for the node without a password (`/etc/sudoers.d/nodely-updater`).
12. Registers the five-minute job and prints a summary.

| Choice | Telemetry | Delegate (B) | Grant expiry |
|---|---|---|---|
| Automated (default) | On, name `anon` | New Ed25519 account | `31536000r` preset |
| Custom | You choose | Ed25519 or Falcon-1024 (only if you can make a Falcon key file yourself) | 7776000r, 31536000r or 63072000r preset |

For manual installation: [Ubuntu or Debian](install/ubuntu-debian.md), [macOS](install/macos.md), [Windows with FUNC](install/windows-func.md), [WSL](install/wsl.md), and [scheduler registration](SCHEDULING.md).

What the installer leaves on disk:

| Item | Linux and macOS | Windows |
|---|---|---|
| Scripts | `/opt/nodely-updater` | `C:\Program Files\Nodely Updater` |
| Profile | `/etc/nodely-updater/node.json` | `%ProgramData%\Nodely Updater\node.json` |
| Saved grant request | `/etc/nodely-updater/node.json.delegation-<id>.json` | `%ProgramData%\Nodely Updater\node.json.delegation-<id>.json` |
| Delegate words (new B only) | `/etc/nodely-updater/delegate.mnemonic` | `%ProgramData%\Nodely Updater\delegate.mnemonic` |
| State | `/var/lib/nodely-updater` | `%ProgramData%\Nodely Updater\state` |
| Log | Linux: system journal. macOS: `/var/log/nodely-updater.log` as root or `~/nodely-updater.log` as the node owner | `%ProgramData%\Nodely Updater\updater.log` |
| Job | Linux: `/etc/systemd/system/nodely-updater.service` and `.timer`. macOS: `/Library/LaunchDaemons/org.nodely.updater.plist` | Scheduled task `Nodely Algorand Updater` |
| APT exclusion (Debian package only) | `/etc/apt/apt.conf.d/99-nodely-updater` | - |
| sudo rule (macOS, see step 11) | `/etc/sudoers.d/nodely-updater` | - |

| Confirm the job is active | Command |
|---|---|
| Linux (`nodely-updater.timer`) | `systemctl list-timers nodely-updater.timer` |
| macOS (`org.nodely.updater`) | `sudo launchctl print system/org.nodely.updater` |
| Windows (task `Nodely Algorand Updater`, runs as SYSTEM) | `Get-ScheduledTaskInfo -TaskName 'Nodely Algorand Updater'` |

**The job's account.** The installer prints `Adapter … · job runs as USER` (macOS also shows it on the summary's `Job` line). It is root, except on a Linux standalone node without a systemd unit and on a macOS Homebrew, NodeKit or archive node, where it is the account that runs `algod`. The `updater.sh` commands in this guide use `sudo`; when the job runs as another user, use `sudo -u USER` instead.

Keep the delegate words safe. The grant funds B. Follow the [booking instructions](#when-a-new-release-is-approved-booking) to schedule a release.

## Authorize upgrades (the grant)

```mermaid
sequenceDiagram
    participant You
    participant N as NodeUp on your node
    participant P as Pera with A
    participant D as Escrow D
    participant R as Registry
    participant B as Delegate B
    N->>You: Lists participation accounts
    N->>You: Shows B words and QR
    You->>P: Import B and save the words
    N->>You: Shows payment QR for D
    P->>D: One plain payment from A
    N->>N: Finds the payment in a block
    D->>R: Storage deposit and grant record
    D->>B: Rest of the payment
    N->>You: Delegated authority is live
```

**Choose an owner wallet whose outgoing payments only you control.** The registry accepts proof of an exact plain payment. A customer who can direct a withdrawal from an exchange, faucet or payout wallet may be able to grant or revoke access in that wallet's name. This matters for both native participation and Réti ownership. During scheduled checks your node accepts a booking from any delegate with valid grants for the node, even if your profile lists another delegate.

Follow these steps to establish the grant.

1. Read the list of participation accounts. Accounts marked `matched` must each pay. On a Réti node the validator owner pays.
2. If NodeUp creates a new B, it prints 25 words and a QR. Anyone who sees them can sign as B.
3. Verify B’s address in your signing wallet. If using Pera with an Ed25519 delegate, choose **Recover an account → Algo25** and scan the QR on the passphrase screen.
4. Write the 25 words down and keep them offline.
5. In Pera, select the displayed sender A. Scan the payment QR, or enter destination D and the exact amount.
6. Leave the note empty and send one plain payment: from exactly A, for exactly the amount, no note, lease, rekey or group.
7. Keep the terminal open until it prints `Delegated authority is live for this node`.

| Delegate type | When to choose it | How it signs bookings |
|---|---|---|
| New Ed25519 (default) | Most validators. Pera imports it as Algo25. | `goal clerk sign` with B in a goal wallet ([command line](#book-from-the-command-line)), or [Pera on the Validator page](#book-with-pera) |
| New Falcon-1024 | You want a post-quantum key and have your own tool that turns the 25 words into an `algokey` Falcon key file | `algokey pq sign` with that key file. NodeUp keeps only the words and cannot create the key file. |
| Existing address | You already run a booking account, for example a Réti manager | Wherever that key lives. NodeUp prints no words. |

The delegate words file (`delegate.mnemonic`) holds B's words, readable only by administrators and by [the job's account](#install) when that is the node owner. NodeUp never reads it again, but anyone who can read it can book or cancel upgrades for this node until the grant ends. Once you have a safe offline copy, delete the file.

| | Native node | Réti node |
|---|---|---|
| Who pays (A) | Every participating account whose local key matches its registration | The current Réti validator owner |
| Grants | One per account, same B and expiry, one payment QR each | One for the node |
| Grant covers | This gate and this exact set of accounts | This gate, the validator, the node slot and its pools |

The installer adds 7,776,000, 31,536,000 (default) or 63,072,000 rounds to the current round. Calendar duration depends on block time. For an exact end round use `--expiry ROUND` (Windows `-Expiry ROUND`).

The payment of 3.2813 ALGO per grant gives B 3.208 ALGO (its minimum balance plus a budget for about 11 bookings, the first of which also pays the permit deposit), locks 0.0573 ALGO in the registry and pays 0.016 ALGO in fees. None of it returns to A. See [What it costs](#what-it-costs).

If you close the terminal during setup:

- Run the installer again. It finds the saved request beside the profile and prints `Resuming the saved public request`.
- Settlement must happen within about 1,000 rounds after your payment is in a block. After that the payment cannot be settled.
- The QR screen shows the last settlement round and the first refund round. After that you can [refund](#renew-revoke-or-refund-a-grant) the payment.
- A payment from the wrong wallet is refused. A refund always goes to A, not to the wallet that paid.

| Event | New grant needed? |
|---|---|
| The grant expires or you revoke it | Yes |
| An account is added, removed, or loses its last valid key | Yes, from every owner in the new set |
| Réti owner or pool assignment changes | Yes |
| A new gate is deployed | Yes |
| The gate or its registry is upgraded | No. Grants stay. |
| A new release is approved, or a pause and resume | No, only a new booking |
| You renew participation keys for the same accounts | No |

## When a new release is approved (booking)

An approval alone upgrades no node. Your node installs a release only after it is booked for that node: by B, or, at an automatic level (next gate), by anyone, admins too ([automatic upgrades](#automatic-upgrades)).

- **Default: [book from the command line](#book-from-the-command-line).** The node writes the booking, B signs it with `goal` (Ed25519) or `algokey` (Falcon), and you send it. It is the only way for a Falcon B or an existing address. NodeUp does not load B's 25 words into `goal` or `algokey`; use your own wallet tooling.
- Optional for an Ed25519 B recovered in Pera: [book with Pera](#book-with-pera) on the web Validator page.
- Use [List releases](#list-releases) on the validator to identify the correct binary for its platform.
- To check a release yourself, see [check a release before you vote](GOVERNANCE.md#check-a-release-before-you-vote).

### Book from the command line

| You need | Where it comes from |
|---|---|
| The `algod` SHA-256 for your platform | From the admins of the gate you use. On chain each approval is a gate box named `t` followed by the 32-byte SHA-256: `goal app box list --app-id 781362887` on testnet. |
| The current round | The preview line `App … round N`, see [Watch an upgrade](#watch-an-upgrade) |
| An expiry round | After your window ends, at most 60,000 rounds ahead, not after the grant expiry. The gate from this checkout refuses one that may come first (`expires before its window`): allow half the seconds to the window end in rounds, up to 43,350 for the earliest window |
| B's signing key | A goal wallet (Ed25519) or a Falcon key file, on the signing machine |

The commands use `sudo`. If [the job's account](#install) is not root, use `sudo -u USER` instead.

1. On the node, write the unsigned booking. Replace `SHA256` and `ROUND`. The output file must not exist yet.

   ```sh
   # Linux and macOS
   sudo /opt/nodely-updater/updater.sh booking-request /etc/nodely-updater/node.json \
     --target SHA256 --expiry ROUND --out /etc/nodely-updater/booking.txn
   ```

   ```powershell
   # Windows, elevated PowerShell
   $nup = 'C:\Program Files\Nodely Updater\updater.ps1'; $cfg = "$env:ProgramData\Nodely Updater\node.json"
   powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $nup booking-request $cfg `
     -TargetDigest SHA256 -ExpiryRound ROUND -OutputFile "$env:ProgramData\Nodely Updater\booking.txn"
   ```

   On Windows the output folder must be writable only by Administrators and SYSTEM. A folder under your user profile is refused.
   On Linux and macOS a root job needs an output folder that only root can write, such as `/etc/nodely-updater`. A shared folder such as `/var/tmp` or `/tmp` is refused with `writable privileged path`. Read the file from there with `sudo`.

2. Check what it printed: gate, delegate, SHA-256, expiry, accounts, owners, deposit and fee. Copy the file to B's signing machine and inspect it with `goal clerk inspect booking.txn`. On format 3, four or five native accounts add a `resources()void` call first to provide account box references. Expect the optional deposit immediately before the final booking call. Sign every transaction in order.
3. Sign it as B.

   ```sh
   # Ed25519 B held in a goal wallet on this machine
   # DATA_DIR: a node data directory whose kmd holds B's wallet
   goal clerk sign -d DATA_DIR -w WALLET -i booking.txn -o booking.signed
   ```

   ```sh
   # Falcon-1024 B, two-member group. Use a fresh directory for each request.
   goal clerk split -i booking.txn -o member.txn
   algokey pq sign --keyfile B.key --txfile member-0.txn --outfile sig-0
   algokey pq sign --keyfile B.key --txfile member-1.txn --outfile sig-1
   cat sig-0 sig-1 > booking.signed
   ```

   For a three-member group, also sign `member-2.txn` as `sig-2` and join all three with `cat sig-0 sig-1 sig-2 > booking.signed`. For a single transaction use `algokey pq sign --keyfile B.key --txfile booking.txn --outfile booking.signed`.

4. Copy `booking.signed` back to the validator (into `/var/tmp` on Linux), or submit it from the signing machine if its `goal` reaches a synced node on the same network. Look for `committed in round`.

   ```sh
   # Linux, Debian package node
   sudo goal clerk rawsend -f /var/tmp/booking.signed -d /var/lib/algorand
   ```

   ```powershell
   # Windows FUNC node, elevated PowerShell
   & "$env:ProgramData\func\bin\goal.exe" clerk rawsend -f "$env:ProgramData\Nodely Updater\booking.signed" -d "$env:ProgramData\func\algorand"
   ```

Limits on signing today: NodeUp has no command that imports B's 25 words into a goal wallet, so use your own goal wallet tooling. For a new Falcon-1024 B the installer keeps only the 25 words, not a key file, and NodeUp has no command that turns the words into one.

### Book with Pera

The web [Validator](https://nup.run/#/validator) page can sign a booking with an Ed25519 B held in Pera. It builds a fresh request itself; it does not use a file from `booking-request` or check the files on your host.

1. Recover B in Pera with **Recover an account → Algo25**, on the node's network. Check its address against the installer's. Never type the words into a web page.
2. On the page, check the network and gate ID. Under **Already set up?**, enter your validator account, B or the Réti validator ID, then choose **Find my node**. Check the accounts, B and the permission shown.
3. Choose **Book an upgrade** (**Change the booking** if you have one). Pick the version and the build made for your system, then the start time, then **Review the booking**.
4. Choose **Connect wallet → Pera** and connect only B, never a governance wallet. Open **Exact transaction details** and compare the full SHA-256 with [List releases](#list-releases) on the node. Check expiry, deposit, fee and gate.
5. After the simulation passes, choose **Sign in Pera** and check the group in Pera. Expect a booking call from B and, for a first booking without a prepaid receipt, one payment to the gate. Reject any other payment, close or rekey. Check the booking on the node with [the preview](#watch-an-upgrade).

### Start windows, limits and cancelling

These apply to both ways of booking.

**Check your gate before picking a time.** Testnet gate 781362887 uses format 2. On format 3, if the node has **less than 30,000 ALGO online** in total, the window opens immediately for five minutes without using a calendar slot. Offline accounts contribute zero. Use the default or priority option and submit only when ready. An explicit hour fails. At exactly 30,000 ALGO the calendars below apply.

For scheduled upgrades, choose a start window.

| Option | Unix | Windows | Result |
|---|---|---|---|
| Earliest (default) | omit `--window` | omit `-Window` | First free start. Small validators start from the next full UTC hour. |
| Priority | `--priority` | `-Priority` | Small validators only. Opens when the booking is confirmed and closes 5 minutes later or at the end of the UTC hour. A full hour rejects it. Avoid the last 10 minutes of an hour: the node may not poll and download in time, and a missed window needs a new booking. |
| Specific hour | `--window UNIX_TIME` | `-Window UNIX_TIME` | A whole UTC hour within the next 24 hours |

In a terminal, without `--window` or `--priority`, NodeUp asks whether you want priority. To get `UNIX_TIME` for 14:00 UTC: `date -u -d '2026-12-11 14:00' +%s` on Linux, or `[DateTimeOffset]::Parse('2026-12-11T14:00:00Z').ToUnixTimeSeconds()` on Windows.

| Calendar | Small validators | Stake-weighted validators |
|---|---|---|
| Who | Node stake below 1% of online stake | From 1% up to 10% of online stake |
| Hourly limit | 15 ordinary starts, 20 including priority | 10% of online stake per hour |
| Start time | Fixed minutes, four minutes apart | The five-minute slot with the least booked stake nearby |
| Window | 5 minutes, cut at the end of the UTC hour | 5 minutes |
| Hour full | Rolls to the next hour, up to 24 hours | Rolls to the next hour, up to 24 hours |

A single node above 10% of online stake cannot book. Stake-weighted bookings reserve 5% more than the measured share when the hour has room. The admins set these limits, see [upgrade calendar policy](GOVERNANCE.md#upgrade-calendar-policy).

```mermaid
stateDiagram-v2
    [*] --> Booked: B submits the booking
    Booked --> Cached: next poll verifies the release
    Cached --> Staged: window starts within five minutes
    Staged --> Upgraded: all checks pass inside the window
    Cached --> Missed: window passes with the host down
    Missed --> Booked: B books again
    Upgraded --> [*]
```

While it waits, the log says `Release cached; outside booking window`. Inside the window the node checks everything again, then stops, installs and restarts `algod`.

A booking stops working when:

- the ledger passes its expiry round, or its window has passed;
- the gate is paused (after a resume, book again);
- the admins withdraw or re-approve that release;
- a grant is revoked or expires, or the set of accounts on the node changes;
- an immediate booking reaches 30,000 online ALGO, a small node reaches the share threshold, or a stake-weighted node grows past its reserved share, or
- you rolled that booking back (see [roll back](#roll-back)).

| Error at submission | Meaning |
|---|---|
| `requested hour full` | That hour has no free start. Pick another hour. |
| `calendar full` | No free start in the next 24 hours |
| `hour outside calendar` | The hour is not within the next 24 hours |
| `below scheduling floor` | Under 30,000 online ALGO, omit the hour for an immediate window |
| `member already booked` | Cancel the other roster's future reservation before using one of its accounts. Once that reservation's window has started it no longer blocks; choose a later hour |
| `member already charged this hour` | A member already used a scheduled start this UTC hour. Choose a later hour. Cancellation and replacement keep an opened charge |
| `priority requires a small validator` | Your node is at or above 1% of online stake |
| `node exceeds hourly capacity` | The node holds more than 10% of online stake |
| `paused` | The gate is paused |
| `expires before its window` | The expiry round may come before the window ends. Book again with a later expiry ([what you need](#when-a-new-release-is-approved-booking)) |

Cancel or change a booking:

- To change it, book again for the same node. The new booking replaces the old one, and a future reservation is released first.
- NodeUp has no cancel command today. The gate's cancel methods can be signed by B, by any participation account in the booked set (native node), or by the current Réti validator owner (Réti node), as a hand-built application call. Simulate it first; the tests use a 100,000 microAlgo fee.
  - Native: `cancel(byte[],byte[])void`. `members` is the raw 32-byte public keys of every booked account, sorted in unsigned byte order and joined. `grants` is the 32-byte grant keys in the same order when B signs, or empty when an owner in the set signs.
  - Réti: `cancelReti(uint64,uint64,byte[24],byte[32])void` with the validator ID, the node slot, the three pool app IDs as big-endian uint64 in registry slot order (0 for an empty slot), and the grant ID.
  - Box references: the permit (`n` + SHA-256 of `members` for native, `r` + validator + node as uint64 for Réti), the receipt (`b` + permit name), `calendar` and, on the gate from this checkout, the release of the booked digest (`t` + SHA-256) and the level record (`l` + permit name), plus the payer's account from bytes 16 to 48 of the receipt (format 4 pays it the rent back, so the call needs a 2,000 microAlgo fee at least). Réti also needs the Réti registry app and its resources for the owner lookup. On format 3 also supply `m` plus each native public key, or `m` plus the Réti permit name. See [calendar policy](GOVERNANCE.md#upgrade-calendar-policy).
  - Before the start the reservation returns to the calendar. From the start onward the hour keeps its charge.
- Revoking the grant makes your node ignore the booking, but does not free its calendar seat.
- On the gate from this checkout, anyone can cancel a booking the node can no longer install: after a pause, a removal or reapproval of its release, or once a manual booking's window has ended ([stale bookings](GOVERNANCE.md#stale-bookings)).
- On format 4 every cancel returns the permit and receipt rent to the account that paid the deposit, whoever cancels: 0.1474 ALGO for one native account (+0.0128 per extra account), 0.157 for Réti. Marker rent stays with the gate. With an automatic level the rent stays prepaid instead ([rent refund](GOVERNANCE.md#rent-refund)).

## Release tiers

Testnet gate `781362887` supports release tiers. Older gates may refuse these commands with `this gate has no automatic upgrades`.

| Path | What your delegate (B) does | When the node upgrades |
|---|---|---|
| Normal | Books an approved release: [booking](#when-a-new-release-is-approved-booking) | In the booked window |
| Early | Books with `--early` before the admins vote | In the booked window, if no admin closed the early path meanwhile |
| Binary-only | Books with `--binary-only` after the admins approve | In the booked window. Linux and macOS only |
| Automatic | Sets a level once with `set-level`. Anyone then books covered releases for your node | In the window the booking got |

```mermaid
flowchart TD
    P["Release proposed on-chain"] --> V{"Automated attester vouched?"}
    V -- yes --> E["Early: B books with --early"]
    P --> A{"Admin majority approved?"}
    A -- yes --> F{"Binary-only flag?"}
    F -- no --> N["Normal: B books"]
    F -- yes --> O["B books with --binary-only<br/>(Windows: never)"]
    A -- yes --> L{"Your level covers the flags?"}
    L -- yes --> K["Anyone books it for you"]
    E --> I["Node checks everything again<br/>at every poll, then installs"]
    N --> I
    O --> I
    K --> I
```

### List releases

`releases` reads the release proposals from your own node and shows the ones for your platform. Without `--all`, only versions newer than the installed one. It changes nothing.

```sh
# Linux and macOS
sudo /opt/nodely-updater/updater.sh releases /etc/nodely-updater/node.json
```

```powershell
# Windows, elevated PowerShell
$nup = 'C:\Program Files\Nodely Updater\updater.ps1'; $cfg = "$env:ProgramData\Nodely Updater\node.json"
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $nup releases $cfg
```

Example (private test ledger, shortened):

```text
Releases for linux-amd64-archive at round 277 (installed 5.1.1)
8.3.1  7a77dec6…8d38  flags none  blocked  declined no  automatic no  binary-only verifiable -
  -
8.3.0  d7fcf32e…8387d  flags none  early 1 of 1  declined no  automatic no  binary-only verifiable -
  updater.sh booking-request /etc/nodely-updater/node.json --target d7fcf32e… --early --manifest 7469366c… --expiry ROUND --out FILE
8.2.0  c7bf4bbd…4184  flags critical  approved  declined no  automatic yes  binary-only verifiable -
  updater.sh booking-request /etc/nodely-updater/node.json --target c7bf4bbd… --expiry ROUND --out FILE
8.1.0  24349c80…c14c  flags critical,binary-only  approved  declined no  automatic yes  binary-only verifiable yes
  updater.sh booking-request /etc/nodely-updater/node.json --target 24349c80… --expiry ROUND --binary-only --out FILE
```

| Column | Meaning |
|---|---|
| Version, digest | The release and the `algod` SHA-256 for your platform |
| `flags` | `critical`, `consensus` (a protocol upgrade), `binary-only`, or `none` |
| State | See the next table |
| `declined` | `yes` when your delegate declined this binary. `-`: no level record |
| `automatic` | Whether your level books it automatically. See the table after next. `-`: no level record |
| `binary-only verifiable` | For binary-only releases: `yes`, or `no` with the reason. Windows: always `no (Windows builds carry no Algorand signature)` |
| Second line | The booking command to start with: replace `ROUND` and `FILE`, then follow [booking](#when-a-new-release-is-approved-booking). `-`: nothing to book |

| State | Meaning |
|---|---|
| `approved` | The admin majority approved this bundle (manifest and flags) |
| `superseded (approved with flags X)` | The majority approved this binary in another bundle (another manifest or other flags). No booking line: book the `approved` row |
| `early k of N` | Open for `--early`: k vouches of the N needed |
| `blocked` | Closed early for good. Waiting for the admins |
| `proposed (binary-only, waiting for the majority)` | A seat proposed it as binary-only. Nothing can book it before the majority approves |
| `proposed` | None of the above |

| `automatic` | Meaning |
|---|---|
| `yes` | Anyone can book it for you now |
| `booked` | It was booked automatically for you in this pause cycle |
| `no` | Not approved, declined, or your level does not cover its flags |
| `no (level void)` | Your level record names other grants than your profile. Run `set-level` again |
| `no (level set for platform bit N; run set-level here)` | Your level was set on a node of another platform, and this release has no build for that platform. Run `set-level` on this node |
| `no (older than your last automatic booking)` | Your last automatic booking was a newer version |
| `no (same version already booked this cycle)` | Format 3 allows only a binary-only to public change at the same version in a cycle. See the [same-version rule](GOVERNANCE.md#same-version-rule-of-bookauto) |
| `no (your pending booking)` | A booking of yours that is not automatic holds the slot. Also a booking that cannot install ([below](#what-the-preview-and-the-log-show)) |
| `no (automatic booking pending)` | Your previous automatic window still holds the slot. Wait until it ends or the permit expires, or have your delegate cancel it. |
| `no (grants expire too soon)` | A grant named in your level record expires within 34,000 rounds, or is no longer live. [Renew the grant](#renew-revoke-or-refund-a-grant), then run `set-level` |

- `automatic` is the node's forecast. The gate decides. The reasons in brackets are checked from top to bottom: the row shows the first that applies.
- Linux and macOS: an approved binary-only row on a host that cannot verify it has the second line `not bookable here: binary-only releases are not verifiable (REASON)`. Windows prints `-`.
- Linux and macOS, on a platform Algorand signs: an `early` row on a host without `gpgv` or the pinned keyring has the second line `not bookable here: early releases need gpgv and the pinned Algorand keyring (REASON)` instead of a booking command.
- Add `--all` for older versions too, and `--json` for one JSON array with the same fields.
- Windows: `-All` and `-Json`. Only the local node is read, never the recovery endpoints.

### Book a release early

The early path lets you upgrade before the admins vote, once the automated attester vouched for the release. You skip the community review.

1. Find a row in state `early k of N` with `releases`.
2. Copy its booking line and replace `ROUND` and `FILE`, as in [booking](#when-a-new-release-is-approved-booking) step 1:

   ```sh
   # Linux and macOS
   sudo /opt/nodely-updater/updater.sh booking-request /etc/nodely-updater/node.json \
     --target SHA256 --early --manifest MANIFEST_SHA256 --expiry ROUND --out /etc/nodely-updater/booking.txn
   ```

   ```powershell
   # Windows, elevated PowerShell
   powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $nup booking-request $cfg `
     -TargetDigest SHA256 -Early -Manifest MANIFEST_SHA256 -ExpiryRound ROUND -OutputFile "$env:ProgramData\Nodely Updater\booking.txn"
   ```

3. Before it writes the file, NodeUp downloads the manifest, checks the release for your platform (newer version, whitelist, the GitHub release record, and Algorand's signature with the [pinned keys](REFERENCE.md#pinned-algorand-keys)) and prints `Verified early release X.Y.Z for PLATFORM`.
   - Algorand's signature is needed on every Linux and macOS platform that Algorand signs, even when the manifest entry has none (`early release needs an Algorand signature`). The per-architecture macOS archives are the exception: Algorand does not sign them.
   - Windows FUNC builds are not signed by Algorand: no signature check, the GitHub release record only.
   - So Linux and macOS need `gpgv` for early bookings too ([Book a binary-only release](#book-a-binary-only-release), step 1).
4. Sign and send it as in [booking](#when-a-new-release-is-approved-booking) steps 2 to 4.

- `--manifest` is optional. With it, NodeUp refuses if the attesters vouched for another manifest.
- Until it installs, your node checks the early path at every poll. If an admin closes it, the log says `Booking skipped: the early release is closed (REASON).` REASON is `blocked`, `new attester set`, `too few vouches`, `the attesters vouched for another manifest`, `the early path is off` or `no early record`. Book again after the admins approve, without `--early`.
- A skipped early booking still holds your automatic slot until its window ends: no automatic booking is made for you meanwhile. The preview and the log say `Your early booking cannot install and holds the automatic slot until ...`. Cancel it, or book the approved release by hand.
- If the admins approve the same manifest, your early booking stays valid. If they approve another manifest of the same binary, it is skipped.
- Once the admins approved the release, `--early` is refused: book it normally.

### Book a binary-only release

A binary-only release has no public source code yet. Algorand signed the files; the admin majority approved them. NodeUp checks Algorand's signature with keys built into NodeUp before anything is installed.

1. Make sure the host can verify: the `releases` row says `binary-only verifiable yes`. Otherwise install `gpgv`. NodeUp uses `gpgv` or `gpgv2`, whichever it finds first.

   | System | Install |
   |---|---|
   | Debian, Ubuntu | `sudo apt-get install gpgv` |
   | Fedora, RHEL family | `sudo dnf install gnupg2` |
   | macOS, job runs as your user | `brew install gnupg` |
   | macOS FUNC (job runs as root) | The GnuPG for macOS package from gnupg.org. Homebrew's `gpgv` does not count |
   | Windows | Not possible: Windows never installs binary-only releases |

   - A job that runs as root uses only a root-owned `gpgv`: the file, every folder above it and, on macOS, every library it loads outside `/usr/lib` and `/System` must belong to root and not be writable by others. Distribution packages and the GnuPG for macOS package meet this. Homebrew's files belong to the Homebrew user.
   - A link is followed to its real file, and NodeUp runs that file.
   - This rule is only for Algorand's signature (binary-only and early releases). A signature check with your own keyring (`--keyring`, `require_signature`) takes any `gpgv`, as before.
   - Otherwise the preview and the log say `Binary-only releases: not verifiable here (gpgv is not root-owned; a root job uses only a root-owned gpgv and libraries, such as the GnuPG for macOS package)`.
2. Write the booking with `--binary-only`:

   ```sh
   sudo /opt/nodely-updater/updater.sh booking-request /etc/nodely-updater/node.json \
     --target SHA256 --binary-only --expiry ROUND --out /etc/nodely-updater/booking.txn
   ```

3. NodeUp verifies the release and prints `BINARY ONLY: the source code of this critical release is not public yet; Algorand-signed; approved by the admin majority`. In a terminal, type `yes` to go on. Any other answer stops with `booking cancelled`.
4. Sign and send it as in [booking](#when-a-new-release-is-approved-booking) steps 2 to 4.

- Windows never installs binary-only releases: `-BinaryOnly` is refused, and the node waits for the public build.
- Without `--binary-only` the booking of such a release is refused (`binary-only release needs --binary-only`).
- When the public build of the same version is approved later, standalone (archive) and FUNC installs replace the binary-only build with it. DEB, RPM and Homebrew installs keep it until the next version.
- At level critical or higher, binary-only releases are booked automatically. Level manual always needs this step.
- Automatic bookings move from the binary-only build to the public build of the same version, never back in the same pause cycle.

### Automatic upgrades

Your delegate (B) stores one level for your node. Anyone can then book each approved release that your level covers: the node installs it like your own booking.

| Level | Name for `--level` | Books automatically |
|---|---|---|
| 0 | `manual` | Nothing |
| 1 | `critical` | Releases flagged critical, including binary-only ones |
| 2 | `no-consensus` | Critical releases, and releases without a consensus upgrade |
| 3 | `all` | Every approved release |

- The admin majority must approve every release first. Early releases are never booked automatically.
- Whoever books chooses an eligible release and when to submit. The gate checks your level and platform. It assigns the first available window or an immediate start below the format 3 scheduling floor. Expiry is the earliest grant expiry capped at 60,000 rounds ahead.
- Your grants must stay valid for at least 34,000 more rounds (about 24 hours). Otherwise nobody can book for you (`grant expires too soon`): [renew the grant](#renew-revoke-or-refund-a-grant).
- Your own booking always replaces an automatic one.
- While a booking of yours that is not automatic is pending in this cycle, nobody can book for you automatically (`manual booking pending`). That includes a booking your node skips, such as an early booking that an admin closed: cancel it, or book the approved release by hand.
- An automatic booking that ended without an upgrade can be booked again, up to 3 times per approval. After that, book by hand.
- On format 3, a newer version must wait for the previous automatic window to end or the permit to expire, even across a pause and resume. The public build of the same version can replace a binary-only booking immediately. A different public approval cannot reset the retry count in the same cycle. A later cycle allows the same version again.
- Nodes with more than 5 participation accounts cannot be booked automatically. `set-level` warns: `Automatic bookings cover nodes with up to 5 participation accounts; this node has more.`
- No service sends automatic bookings yet, and NodeUp has no command for it: any account can send the call ([governance](GOVERNANCE.md#automatic-upgrades)).

**From the command line** (default), set the level as follows.

1. On the node, write the unsigned group. Replace the level name; the output file must not exist yet. Your node needs no booking for this.

   ```sh
   # Linux and macOS
   sudo /opt/nodely-updater/updater.sh set-level /etc/nodely-updater/node.json --level critical --out /etc/nodely-updater/level.txn
   ```

   ```powershell
   # Windows, elevated PowerShell
   powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $nup set-level $cfg -Level critical -OutputFile "$env:ProgramData\Nodely Updater\level.txn"
   ```

2. Check what it printed. After the accounts and grants, the last lines read like this (a node with one account that was never booked):

   ```text
   Gate 1017, delegate ADDRESS, automatic level 1 (critical), platform linux-amd64-archive (bit 4), declined 0000…0000
   Deposit 238000 microAlgos to GATE_ADDRESS (level record 68500, permit and receipt 169500), application call fee 20000 microAlgos
   Unsigned transaction file /etc/nodely-updater/level.txn
   ```

   | Deposit line | When |
   |---|---|
   | `Deposit N microAlgos to GATE (level record L, permit and receipt P), ...` | The first level of a node with no receipt: 0.238 ALGO on format 4, 0.222 on format 3 or 0.1999 on format 2 for one participation account |
   | `Deposit N microAlgos to GATE (level record L), ...` | The first level of a node that has a receipt: 0.0685 ALGO for one account |
   | `Deposit 0 microAlgos to GATE, ...` | Any later change. You pay only the 0.02 ALGO fee |

   - Nothing is refunded: not when you lower the level, decline a release or go back to manual.
   - The request uses the grants in your profile (`delegation_grants`), like `booking-request`. It works with no booking, after a cancel, and after a decline.

3. Sign and submit the whole file as B, as for a [booking](#when-a-new-release-is-approved-booking). On format 3 a group for four or five native accounts includes an extra `resources()void` call costing 0.001 ALGO.
4. The preview and the log now show `Automatic upgrades: critical`.

Other lines `set-level` and `decline-release` can print:

| Line | Meaning |
|---|---|
| `Keeps the declined binary X; it is never booked automatically` | A binary you declined stays declined, also at level manual |
| `Replaces the earlier declined binary X; that binary becomes automatically bookable again` | You decline a new binary. Only one is declined at a time |
| `This deletes your pending automatic booking of X` | This call deletes your automatic booking: a lower level, manual, or declining its binary |
| `Levels critical and above also book critical binary-only releases; this host cannot verify them (REASON) and will refuse them, holding the calendar slot until the window ends` | Level critical or higher on a host that cannot verify binary-only releases. Always on Windows. Linux and macOS: install `gpgv` ([Book a binary-only release](#book-a-binary-only-release), step 1). Windows: the node skips the binary-only build and waits for the public build of the same version |

Change your mind at any time:

| You want | Command | Effect |
|---|---|---|
| A higher level | `set-level --level all` | A pending automatic booking stays |
| A lower level | `set-level --level critical` | A pending automatic booking is deleted at once, even when the new level covers it. Future automatic bookings must meet the new level and version rules |
| Manual | `set-level --level manual` | A pending automatic booking is deleted at once. With nothing declined, the level record is deleted (no refund). With a declined binary, the record stays at level manual and keeps it declined |
| Skip one release | `decline-release --target SHA256` | That binary is never booked automatically. A pending automatic booking of it is deleted. Your level stays. One declined binary at a time: a new decline replaces the old one |

```sh
# Linux and macOS: decline one binary
sudo /opt/nodely-updater/updater.sh decline-release /etc/nodely-updater/node.json --target SHA256 --out /etc/nodely-updater/decline.txn
```

```powershell
# Windows, elevated PowerShell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $nup decline-release $cfg -TargetDigest SHA256 -OutputFile "$env:ProgramData\Nodely Updater\decline.txn"
```

Sign and send `decline.txn` as B, like the level file.

- `decline-release` needs a level record first (`no automatic level: run set-level first`).
- Windows refuses other options: `-ExpiryRound` or `-Window` with `set-level` or `decline-release` (`Use -ExpiryRound and -Window with booking-request`), `-Window` with any other command (`Use -Window with booking-request`), `-TargetDigest` with `set-level` (`Set-level takes only -Level and -OutputFile`).
- If the ledger moves while the file is prepared: `ledger moved during preparation, retry` (Windows: `Ledger moved during preparation, retry`). Run the command again.
- On format 3, editing the platform cancels a pending automatic booking and clears its history, even if the level stays the same. A future reservation is returned. A manual booking stays in place. A decline covers a single digest.

**With Pera** (optional), find your node as in [Book with Pera](#book-with-pera) and connect B:

- **Set or change the level:** choose **Automatic upgrades**, pick which versions to accept and your system and install type, then **Review the setting**.
- **Skip one release:** choose **Skip one version**, pick it, then **Review**. The button needs a level first. Your level and platform stay as they are.

Open **Exact transaction details** and check the digest, deposit, fees and any cancellation before signing in Pera. Wait for confirmation and check the new level on the node. If the page does not show the buttons, use a command-line signer.

### Reset automatic booking history

If the admins approved an overstated version and then corrected it, the old version can still block automatic bookings. You can book the corrected approval manually. To restore automatic booking for a lower version, have the delegate reset the level record.

1. Save your current level and any declined digest. Confirm the bad approval was removed and the replacement version matches the manifest.
2. Run `set-level --level manual` and sign and submit the file. This cancels an automatic booking. If a decline remains, run `decline-release` with a target of 64 zeroes while still manual and submit that file too. Level zero with no decline deletes the record and its history.
3. Recreate your desired level. The level deposit is due again, 0.0685 ALGO for one native account or 0.0621 for Réti. Your receipt stays paid. To preserve a decline without a gap, submit a single `setLevel` call with both your restored level and the saved digest using the [contract interface](GOVERNANCE.md#automatic-upgrades). The CLI's separate `decline-release` call leaves the digest eligible until confirmed.

The same steps on Windows use `-Level manual` and `-TargetDigest`. Cancelling a booking or pausing the gate alone leaves the version history intact.

### What the preview and the log show

| Line | Meaning |
|---|---|
| `Booking     normal · flags none` | A normal booking. Flags: `critical`, `consensus`, `binary-only` or `none` |
| `Booking     early (1 of 1 vouches) · flags none` | An early booking; the early path is open |
| `Booking     early, approved by the majority · flags none` | An early booking of a release the admins since approved |
| `Booking     binary-only, acknowledged · flags critical,binary-only` | Your `--binary-only` booking |
| `Booking     automatic · flags critical` | Booked for you under your level |
| `Automatic upgrades: critical` | Your level: `manual`, `critical`, `no-consensus` or `all`. Shown with or without a booking. `manual` also when your node has no level record |
| `Automatic upgrades: level void: run set-level` | The level record names other grants than your profile. Run `set-level` again |
| `Automatic upgrades: level set for platform bit N, not this host's bit M; run set-level here` | Your level was set on a node of another platform. Nobody can book for this node. Run `set-level` here |
| `Automatic upgrades: refused, the level's grants expire before round R; renew them and run set-level` | A grant in your level record expires within 34,000 rounds or is no longer live. Nobody can book for you. [Renew the grant](#renew-revoke-or-refund-a-grant), then run `set-level` |
| `Declined binary: SHA256` | The binary your delegate declined |
| `Your early booking cannot install and holds the automatic slot until the window end 2026-12-20 14:05:00 UTC; book the approved release with booking-request or cancel it` | A booking of yours that the node skips (here an early one; also `normal` or `binary-only`) still stops automatic bookings until its window ends (or `until expiry round N`). Also when it was skipped for stake above its booked share, for another set of accounts, or for a revoked grant. Cancel it or book again |
| `Installed build is binary-only` | Linux and macOS: the running `algod` is a binary-only build NodeUp installed |
| `Binary-only releases: not verifiable here (REASON)` | This host would refuse binary-only releases, and why: `gpgv is missing; ...`, `gpgv is not root-owned; ...`, `the pinned Algorand keyring is missing`. Windows: always, `Windows builds carry no Algorand signature` |
| `Booking skipped: the early release is closed (REASON).` | An admin closed the early path, or the attesters changed ([Book a release early](#book-a-release-early)) |
| `Booking skipped: the majority approved another manifest of this early release.` | Your early booking no longer matches. Book the approved release |
| `Booking skipped: binary-only release booked without acknowledgement.` | Book again with `--binary-only` |

- A booking whose window has ended is dropped without a message.
- `last-poll.json` also has `booking` (`normal`, `early`, `binary-only` or `automatic`) and `flags` when a booking was decided, and `running_binary_only` (`true` or `false`).
- The preview (`apply --dry`, Windows `preview`) refuses a release this host cannot verify, as `check` does: `binary-only release needs gpgv and the pinned Algorand keyring (REASON)`, or `early release needs ...`.
- Linux and macOS: when the release manifest is already in the cache and its entry for your platform has no Algorand signature, the preview stops earlier with `binary-only release needs an Algorand signature` (or `early release needs an Algorand signature`).

## Watch an upgrade

Preview what the node would do. It changes nothing and downloads nothing. On Linux and macOS run these commands as [the job's account](#install).

| System | Command |
|---|---|
| Linux or macOS | `sudo /opt/nodely-updater/updater.sh apply --dry /etc/nodely-updater/node.json` |
| Windows | `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\updater.ps1' preview "$env:ProgramData\Nodely Updater\node.json"` |

- The preview shows the node, its controller, telemetry, matched accounts, the round, the booking and the planned actions. Without a profile path it picks the only running node, or asks you to choose.
- `check` instead of `apply --dry` also downloads, verifies and stages a booked release, ending with `Verified X.Y.Z; ready to apply`. It skips the window and the final checks before stop.

| What | Linux | macOS | Windows |
|---|---|---|---|
| Log | `sudo journalctl -u nodely-updater.service -n 40` | `sudo tail -n 40 /var/log/nodely-updater.log` | `Get-Content -LiteralPath "$env:ProgramData\Nodely Updater\updater.log" -Tail 40` |
| Last poll | `sudo jq . /var/lib/nodely-updater/last-poll.json` | same as Linux | `Get-Content -LiteralPath "$env:ProgramData\Nodely Updater\state\last-poll.json"` |

| `last-poll.json` field | Meaning |
|---|---|
| `time` | When the poll started, in Unix seconds (UTC) |
| `outcome` | `running`, `succeeded` or `failed` |
| `phase` | How far it got: `layout`, `authorization`, `preparation`, `apply`, `restart`, or `recovery` |
| `target` | The approved SHA-256, when there is one |
| `reason` | Only when `outcome` is `failed`: the phase where it failed |
| `pending_upgrades` | Only while a contract upgrade is pending: a list of `kind` (`gate`, `registry` or `renounce`), `program` (the program hash) and `ready` (Unix seconds) |

- A normal idle poll ends `succeeded` in phase `authorization` with no target. Its log says `No currently authorized release`.
- An old `time` means no poll ran recently. Check the job.
- A success logs `Starting scheduled upgrade at decision round …`, then `Verified the installed daemon and advancing ledger`. Later polls log `Approved daemon already installed`.

Exit codes are listed in [exit codes](REFERENCE.md#exit-codes).

Pending contract upgrades (next gate only; the testnet gate never shows them). The preview, `check` and `apply` in a terminal print them with ⏳; the scheduled job writes them to the log:

| Line | Meaning | What to do |
|---|---|---|
| `gate upgrade pending: program <hash> ready <UTC time>` | The admin majority approved a new gate program. It can be installed from that time, for 30 days | Compare the hash with what the admins published. If you agree, nothing. If not, remove the job or revoke the grant before that time |
| `registry upgrade pending: program <hash> ready <UTC time>` | Same for the delegation registry, which holds your grant | Same. A revocation means nothing to a registry program that ignores it, so removing the job is the safe choice |
| `upgrades will be given up at <UTC time>` | From that time, for 30 days, anyone can end upgrades for good. Until someone does, an approved upgrade can still run, and the admins can still cancel | Nothing |

- `<hash>` is the program hash that `contract/program-hash.sh` prints, not a SHA-256.
- After the upgrade NodeUp keeps working when it knows the new interface number. Otherwise every poll stops, with `unrecognized contract` for the gate (Windows: `Unrecognized application code`) or `unrecognized delegation registry program` for the registry, and leaves the node running as it is. Update NodeUp to a release that knows it.

## What it costs

At the 0.001 ALGO minimum fee:

| Item | Amount | Who pays | Comes back? |
|---|---|---|---|
| Grant, per participating account (native) or per node (Réti) | 3.2813 ALGO | Owner (A) | No. 3.208 goes to B as its booking budget, 0.0573 stays locked in the registry, and 0.016 pays the settlement fees. |
| Revocation | 0.1317 ALGO | Owner (A) | 0.1 returns to A. Net cost 0.0317. |
| Booking fee | 0.257 ALGO each | Delegate (B) | No |
| First booking deposit | For native nodes, 0.1695 ALGO plus 0.0349 per extra account on format 4, 0.1535 plus 0.0349 on format 3, or 0.1314 plus 0.0128 per extra account on format 2. Réti costs 0.1731 on format 4, 0.1571 on format 3 or 0.141 on format 2. Add 0.001 for the payment. | Delegate (B) | Format 4: a cancel returns all but the marker rent (0.0221 per account, 0.0161 Réti) to the payer, and the next booking pays again; with an automatic level it stays prepaid. Formats 2 and 3: paid once per node; a replacement or cancellation keeps the receipt. |
| Automatic level, first `set-level` (next gate) | Native: 0.0685 for one account, plus 0.0128 per extra account; Réti 0.0621. Plus the booking deposit above if the node was never booked. Plus a 0.02 fee | Delegate (B) | No, also not after level manual |
| Later `set-level` or `decline-release` (next gate) | 0.02 fee | Delegate (B) | No |
| Extra `resources` call for four or five native accounts on format 3 | 0.001 per group | Caller | No |
| Automatic booking (next gate) | Nothing for you | Whoever books | - |
| Refund of an unsettled request | 0.001 ALGO fee | Taken from the refund | The rest returns to A |

Pera adds the normal network fee to each payment from A. When B's budget runs out, send B more ALGO with any ordinary payment.

## Telemetry

Nodely telemetry is `algod`'s own telemetry, pointed at Nodely. The same setting lets NodeUp report upgrade progress. Without it you follow upgrades only in the local log.

- The installer turns it on by default, with the name `anon`.
- Reports go only from mainnet and testnet nodes. NodeUp includes the public bearer token. You do not need to configure one.
- A random GUID per node links NodeUp events to your `algod` telemetry.

| Turn it on | Command |
|---|---|
| Linux or macOS, name `anon` | `sudo /opt/nodely-updater/updater.sh telemetry /etc/nodely-updater/node.json` |
| Linux or macOS, name `@MyNode` | `sudo /opt/nodely-updater/updater.sh telemetry /etc/nodely-updater/node.json --public-name MyNode` |
| Windows, name `anon` | `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\updater.ps1' telemetry "$env:ProgramData\Nodely Updater\node.json"` |
| Windows, name `@MyNode` | `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\updater.ps1' telemetry "$env:ProgramData\Nodely Updater\node.json" -PublicName MyNode` |

- `algod` uses the new setting after its next restart. NodeUp's reports follow it from the next poll.
- Running it again without a public name switches back to `anon`.

What NodeUp sends: the event phase, the GUID, the NodeUp version and commit, the approved SHA-256, a short failure code, the system, architecture, subsystem (native or WSL) and installation type, and the `algod` version, plus the NodeKit or FUNC version when you use them. On `apply` it also sends one `UpgradePending` event for each new pending contract upgrade, with its kind and program hash. See [telemetry events](REFERENCE.md#telemetry-events).

What NodeUp never sends: account addresses, keys, tokens, the 25 words, file paths, host names, error text, or your telemetry name.

On **0.5.8**, turn off telemetry in the [scheduler registration menu](SCHEDULING.md). Run registration again with `--refresh` (Windows `-Refresh -RemoteSigned` if you chose RemoteSigned). Tab to **Nodely telemetry**, press Space to clear it and choose **Apply choices**.

With **scripts newer than 0.5.8**, you can also turn off telemetry for the selected node directly. This keeps the GUID and other settings in `logging.config`. NodeUp stops sending at the next poll and `algod` stops after its next restart.

| System | Command |
|---|---|
| Linux or macOS | `sudo /opt/nodely-updater/updater.sh telemetry /etc/nodely-updater/node.json --off` |
| Windows | `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\updater.ps1' telemetry "$env:ProgramData\Nodely Updater\node.json" -Off` |

The installer option `--telemetry off` (Windows `-Telemetry off`) only skips turning it on. Running the installer again without it turns telemetry back on, so add it every time you rerun the protected one-liner or `check.sh` to update or renew.

## Renew, revoke or refund a grant

Every action here needs your saved grant request. It is public data with no keys in it. Keep a copy somewhere you can reach if the node goes offline.

| Find it | Command |
|---|---|
| Linux or macOS | `sudo ls /etc/nodely-updater/` |
| Windows | `Get-ChildItem -LiteralPath "$env:ProgramData\Nodely Updater" -Filter 'node.json.delegation-*.json'` |

**Renew after expiry.** Run the protected one-liner or `check.sh` / `check.ps1` again ([Install](#install)). To keep the same B, pass its address at the end. If you turned telemetry off, also pass `--telemetry off` (Windows `-Telemetry off`). While a grant is still live, the installer keeps it unchanged, so to renew early or change B, revoke first.

| System | Command |
|---|---|
| Linux or macOS | `bash ./check.sh --delegate B_ADDRESS` |
| Windows | `.\check.ps1 -Delegate B_ADDRESS` |
| Protected one-liner from [the README](../README.md#install-copy-and-paste) | Paste it, then add a space and `--delegate B_ADDRESS` after the last word `nodeup` (Windows: `-Delegate B_ADDRESS` after the closing `}`) |

**Revoke.** Only A pays, B is not needed. The terminal asks you to type `yes`, then shows a Pera payment QR for 0.1317 ALGO. Keep it open until it prints `Revoked grant`.

```sh
# Linux or macOS
sudo /opt/nodely-updater/updater.sh revoke-delegation /etc/nodely-updater/node.json \
  /etc/nodely-updater/node.json.delegation-ID.json
```

```powershell
# Windows
$nup = 'C:\Program Files\Nodely Updater\updater.ps1'; $cfg = "$env:ProgramData\Nodely Updater\node.json"
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $nup revoke-delegation $cfg `
  -Request "$env:ProgramData\Nodely Updater\node.json.delegation-ID.json"
```

To revoke in a browser, find your node on the web [Validator](https://nup.run/#/validator) page and choose **End the permission**. Save the request file when the page asks, pay from A, and keep the page open until it says the permission has ended. If you close it too early, choose **Continue a saved request** and open that file.

To revoke from another Linux or macOS machine, it needs `goal` on its PATH and its own synced node on the same network: `./updater.sh revoke-delegation --data-dir /absolute/path/to/peer/data /absolute/path/to/saved-grant.json`. After a registry upgrade it follows the registry's own gate, when that gate names the registry back and both report an interface number this NodeUp knows. On Windows, revoking needs a NodeUp profile on that machine.

**Refund an unsettled request.** It works from the round after the last settlement round, and returns the whole balance to A minus 0.001 ALGO. Anyone with the request file and a synced node can submit it. Use the revoke command above with `refund-delegation` in place of `revoke-delegation`. The same command refunds an unsettled revocation payment: pass the saved `revoke-KEY.json` beside the grant request instead of the grant request.

**Lost or stolen delegate key.** With B's key someone can only book or cancel admin-approved, newer releases for this node, until the grant expires or is revoked. They cannot move A's funds, install anything unapproved, or touch other nodes.

1. Revoke every grant for the node.
2. Wait until each revocation is confirmed.
3. Run the installer again and let it create a new B.

ALGO left in the old B can only be spent with the old B's key.

## Roll back

| Installation | Rollback |
|---|---|
| Standalone archive, Linux or macOS FUNC, Windows FUNC | `rollback` command, one step back. On Linux and macOS run it as [the job's account](#install), for example `sudo -u algorand`. |
| Debian or RPM package, Homebrew, NodeKit on a package | Not supported. Use the package manager's own recovery. |

| System | Command |
|---|---|
| Linux or macOS | `sudo /opt/nodely-updater/updater.sh rollback /etc/nodely-updater/node.json` |
| Windows | `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\updater.ps1' rollback "$env:ProgramData\Nodely Updater\node.json"` |

- It checks the backup hashes, stops the service, restores the files and checks that the old build syncs.
- Only one step back is possible: a successful rollback deletes the backup. If it is interrupted, run `rollback` or `apply` again.
- Check the version boundary first. In tests 5.1.1 migrated the participation database, 5.0.5 then refused to start, and the node stayed stopped with the journal kept.
- After a rollback NodeUp declines that booking. Polls log `Operator rolled back this booking; waiting for fresh authorization`. A new booking, or a different approved release, lets the node upgrade again.

## Troubleshooting

| What you see | What it means | What to do |
|---|---|---|
| `this installer targets another network` | The gate does not exist on your node's network. Nothing changed. | nup.run targets testnet today |
| `missing jq: --plan installs nothing` (or another tool), on macOS also `openssl lacks sha512-256: --plan installs nothing` | The dry run found a tool missing and installed nothing | Run the installer without `--plan`; it installs the tool and goes on |
| Windows installer stops with `Cannot overwrite variable HOME` | An old installer cannot check the signature | Use a current verified installer with GnuPG. |
| `the running node is not synced: wait for catchup to finish and rerun` | Catchup is running, or the node has stalled | Wait for sync, run the installer again |
| `the running node is synced but has no active participation key registered on chain` | No local participation key matches the account's on-chain registration | Generate a participation key on the node, take the account online with it, run the installer again |
| `no running algod` | The node is stopped | Start it, wait for sync, try again |
| `supported distributions are Ubuntu and Debian` | The Linux installer refuses other distributions | See [supported installations](REFERENCE.md#supported-installations) |
| `stop or reconfigure the other node` | More than one eligible node runs on the host | See [Advanced setups](#advanced-setups) |
| `settlement window ended; refund to … after round …` | The grant payment was not settled in time | [Refund](#renew-revoke-or-refund-a-grant), then run the installer again |
| `No currently authorized release` | No live booking for this node | Normal. Book when a release is approved. |
| `Release cached; outside booking window` | Release verified, waiting for the window | Normal |
| `Outside authorized start window` or `Booking skipped: …` | The window closed, or your stake crossed a calendar limit | Book again |
| `Booking skipped: the early release is closed (REASON).` | Next gate: an admin closed the early path of your early booking, or the attesters changed. REASON: `blocked`, `new attester set`, `too few vouches`, `the attesters vouched for another manifest`, `the early path is off`, `no early record` | Wait for the admins' approval, then book without `--early`. Cancel the early booking if you want automatic bookings meanwhile |
| `Your early booking cannot install and holds the automatic slot until ...` (also `normal`, `binary-only`) | Next gate: a skipped booking of yours still stops automatic bookings until its window ends. Also a booking skipped for stake above its share, another set of accounts or a revoked grant | Cancel it, or book the approved release by hand |
| `Automatic upgrades: level set for platform bit N, not this host's bit M; run set-level here` | Next gate: your level was set on a node of another platform | Run `set-level` on this node |
| `Automatic upgrades: refused, the level's grants expire before round R; renew them and run set-level` | Next gate: a grant in your level record expires within 34,000 rounds or is no longer live | [Renew the grant](#renew-revoke-or-refund-a-grant), then run `set-level` |
| `Booking skipped: the majority approved another manifest of this early release.` | The admins approved the binary with another manifest | Book the approved release without `--early` |
| `Booking skipped: binary-only release booked without acknowledgement.` | A normal booking of a binary-only release | Book again with `--binary-only` |
| `Binary-only releases: not verifiable here (Windows builds carry no Algorand signature); waiting for the public build` | Windows never installs binary-only releases | Nothing. Book the public build when it is approved |
| `binary-only release needs gpgv and the pinned Algorand keyring (...)` (also `early release needs ...`) | The host lacks `gpgv`, a root job found only a `gpgv` that is not root-owned, or NodeUp's `lib/algorand-keys.gpg` is gone | Install `gpgv` (Debian, Ubuntu), `gnupg2` (Fedora) or `gnupg` (Homebrew). macOS FUNC: the GnuPG for macOS package. Missing keyring: reinstall NodeUp |
| `missing root-owned gpgv or gpgv2` | A root job found only a `gpgv` that is not root-owned | As above |
| `gpgv.exe is the MSYS build from Git for Windows, which cannot read a keyring at a Windows path; install GnuPG for Windows (PATH)` | Windows: the first `gpgv.exe` on `PATH` comes from Git for Windows | Install GnuPG for Windows and put its `bin` folder before Git's on the machine `PATH` |
| `early release needs an Algorand signature` | An early release on a platform Algorand signs, but the manifest entry has no signature | Nothing on your side. Book after the admins approve, or tell the admins |
| `grant expires too soon` | Next gate: nobody can book for you automatically while your grants expire within 34,000 rounds | Renew the grant |
| `manual booking pending` | Next gate: a booking of yours that is not automatic stops automatic bookings until its window ends | Cancel it, or wait |
| `binary-only release needs an Algorand signature` | The approved manifest has no Algorand signature for your file | Nothing on your side. Tell the admins |
| `binary-only release: signature not verified by the pinned Algorand keys` (also `early release: ...`) | The signature is bad, expired, revoked or from another key | Nothing on your side. The node stays as it is. Tell the admins |
| `early release needs the GitHub release record` | Early installs need GitHub's record of the release, and it was not found or not reachable | Wait and retry, or book after the admins approve |
| `same-version replacement needs a newer package version` | DEB, RPM or Homebrew: a public build cannot replace the binary-only build of the same version | Nothing. The next version installs normally |
| `malformed booking` | The booking box has an unknown kind | Nothing on your side. Tell the admins |
| `mainnet recovery endpoints disagree on the level record at round N` | Recovery mode: the two public endpoints see different level records | Nothing. The next poll retries |
| `another poll is running` | Two runs overlapped | Nothing. One job per installation. |
| `all mirrors failed verification or download` or `rate limit (HTTP 403/429)` | Network trouble, a corrupt download, or GitHub refused the lookup | Nothing. The next poll retries. |
| `asset or signature URL is outside the local release whitelist` | The approved manifest points somewhere not allowed | Nothing on your side. The node stays as it is. |
| `release mismatch or downgrade` | The release is not for your platform, or not newer | Nothing |
| `unrecognized contract` (Windows: `Unrecognized application code`) | The gate runs a program this NodeUp does not know: its approval program is not a legacy pin and its `format` is missing or a number this NodeUp does not know, or a legacy pin with another clear program. Nothing else was read and the node is untouched | After an announced contract upgrade, update NodeUp ([update or remove NodeUp](#update-or-remove-nodeup)). Otherwise check the app ID in the profile and tell the admins |
| `delegation registry is bound to another gate` (Windows: `Delegation registry is bound to another gate`) | The gate's registry names another gate | Nothing on your side. Tell the admins |
| `unrecognized delegation registry program` (Windows: `Unrecognized delegation registry program`, during a grant or revocation `Unrecognized delegation registry` or `Unrecognized registry`) | During a poll: your gate's registry reports a `format` this NodeUp does not know. During a grant or revocation: the registry is not a pinned program, and not bound to your gate (off-host: to a gate that names it back) with `format` 1 | Check the profile's app ID. Update NodeUp after an announced registry upgrade |
| `gate program changed during this pass; the next pass starts fresh` | The gate's or its registry's program or `format` changed while a release was staged | Nothing. The next poll starts over |
| `mainnet recovery endpoints disagree on the gate program …` or `… on pending upgrades …` | Recovery mode: the two public endpoints see different contract states | Nothing. The next poll retries |
| `invalid pending upgrade` or `invalid upgrade state` | The gate's upgrade state is malformed | Nothing on your side. Tell the admins |
| `release proposal mismatch` | The gate's proposal for this manifest is missing or malformed, does not list the booked `algod`, or names another version than the manifest. `check` shows it too. The preview shows it too, except a version difference when it has not read the manifest (always on Windows). | Nothing on your side. The node stays as it is. Tell the admins. |
| `insufficient staging space` or `insufficient installation space` | Not enough free disk | Free six times the package size plus 128 MiB for the state directory, and twice plus 128 MiB where `algod` lives |
| `exclude algorand in Unattended-Upgrade::Package-Blacklist` or `disable automatic FUNC node updates` | Something else could upgrade `algod` | Add the exclusion ([Ubuntu or Debian](install/ubuntu-debian.md)), or set FUNC updates to manual |
| `node stalled or catching up` or `stale ledger` | The local node is not in sync | Fix sync. Mainnet: see recovery mode below. |
| `Could not confirm post-upgrade sync … Journal retained` | The new `algod` runs but has not shown advancing rounds | Check the node. The next `apply` checks again. https://g.nodely.io offers guided help. |
| `interrupted transaction; apply to recover` | An earlier run stopped midway | Let the next poll run, or run `apply` |
| `Updater telemetry pending: install a git archive …` | The scripts were copied without release metadata | Install with the one-liner or from the release archive |
| `repair dpkg first` or `repair incomplete package` | dpkg has unfinished work, possibly from an interrupted upgrade | Run `sudo dpkg --audit`, finish or repair the listed packages, then let the next poll run |
| `incomplete DEB transaction`, `incomplete RPM transaction` or `incomplete installation; inspect package and journal` | The package install stopped partway. The node may be stopped. | Do not delete `transaction.json`. The verified package is `work/algorand.deb` or `work/algorand.rpm` in the state directory. Check with `sudo dpkg --audit`, `rpm -V algorand` or `brew info algorand`, repair the package, then run `apply` |
| `tap has changed`, `recipe commit is outside the official branch`, `local tap is outside the official branch` or `incorrect Homebrew formula` | Homebrew: the local `algorandfoundation/node` tap has local edits, is on another branch, or does not match the recipe pinned in the approved release | Nothing was stopped. Put the tap back on the official branch without local changes (`brew update`). If the tap is already ahead of the pinned recipe, wait for a newly approved release. |
| `pre-whitelist transaction or configuration changed; inspect journal` | The profile changed while an upgrade journal exists | Restore the profile that started the upgrade, then run `apply` |
| `algorand is held` | `apt-mark hold algorand` blocks NodeUp's exact-package install | First check that `/etc/apt/apt.conf.d/99-nodely-updater` excludes `algorand` (`apt-config dump \| grep -i blacklist`), then `sudo apt-mark unhold algorand` |
| `hash does not match the official repository release record` | The approved file differs from the GitHub release record saved on this node, or upstream changed the asset | Check the release on GitHub. If upstream re-published the tag and the admins approved the new files, delete the record for that tag from `official-records-v1/` in the state directory. The next poll fetches it again. |
| `another algod is running; supply a complete installation inventory` | A second `algod` runs on the host and the profile has no inventory | See [Advanced setups](#advanced-setups) |

Refusals of `booking-request`, `set-level`, `decline-release` and `releases` (next gate). Each prints `Stopped: ...` and writes no file.

| Message | What to do |
|---|---|
| `choose --early or --binary-only` (Windows: `Choose -Early or -BinaryOnly`) | Use one of them |
| `--manifest takes the SHA-256 of an early release manifest and needs --early` | Add `--early`, or drop `--manifest` |
| `this gate has no early releases`, `this gate has no automatic upgrades`, `this gate has no release proposals` | The gate runs an older program (the testnet gate). Book normally |
| `release approved, book it without --early` | The admins approved it. Drop `--early` |
| `release not open early` | No vouch yet, too few vouches, or an admin closed it. Wait for the approval |
| `the attesters vouched for another manifest` | Check the manifest digest, or drop `--manifest` |
| `early release needs the GitHub release record` | GitHub has no usable record yet. Retry later |
| `target has no current release approval` | The digest is not approved. Check it with `releases` |
| `binary-only release needs --binary-only` | Add `--binary-only` after reading [Book a binary-only release](#book-a-binary-only-release) |
| `release is not binary-only` | Drop `--binary-only` |
| `booking cancelled` | You did not type `yes` |
| `supply --level manual\|critical\|no-consensus\|all`, `set-level takes only --level and --out` | Give exactly `--level NAME --out FILE` |
| `supply --target SHA256`, `decline-release takes only --target and --out` | Give exactly `--target SHA256 --out FILE` |
| `no automatic level: run set-level first` | Set a level before declining |
| `this platform has no automatic upgrade index in the local whitelist` | Update NodeUp |
| `level record changed during preparation, retry` | Run the command again |
| `booking requires a synchronized local node and live grants for every member` | Also for `set-level` and `decline-release`. Wait for sync, or renew an expired grant ([renew](#renew-revoke-or-refund-a-grant)) |
| `supply a new absolute output path` | The output file exists or the path is relative |
| `unknown releases argument: ...` | Use only `--all` and `--json` |

| Event | What NodeUp does on its own |
|---|---|
| Download fails or a file is corrupt | Tries the other allowed sources, discards bad bytes, retries next poll. The node keeps running. |
| Any failure before the service stops | Refuses and leaves the node running |
| Failure after stop, before files change | Restarts the old `algod` and checks it |
| Interrupted file swap, or host reboot during it | Restores the previous files, restarts and checks. If `algod` was restarted by hand in the same boot, it stops and asks you to inspect the journal. |
| New `algod` fails the health check | Keeps the new files and the journal. Never downgrades on its own. |

The health check waits up to 600 seconds by default. Change it with `health_timeout` in the [profile](REFERENCE.md#profile-nodejson), but only when no `transaction.json` exists in the state directory. While a journal exists, keep the profile and state directory unchanged, or recovery stops. The full decision matrix is in [scenarios](SCENARIOS.md).

## Update or remove NodeUp

**Update** by running the protected one-liner (or `check.sh` / `check.ps1`) again. It replaces the scripts with the version nup.run serves, after checking its hash against the installer registry, and keeps a live grant.

1. Check that no upgrade is in progress: `transaction.json` must not exist in the state directory (`/var/lib/nodely-updater` or `%ProgramData%\Nodely Updater\state`).
2. The verified installer requires GnuPG to check the release signature. Install it with `sudo apt-get install gpg` (Ubuntu, Debian), `brew install gnupg` (macOS), or `winget install --id GnuPG.GnuPG --exact --source winget --scope machine` (Windows).
3. Run the protected one-liner or `bash ./check.sh` (Windows `.\check.ps1`) from [Install](#install). If you turned telemetry off, add `--telemetry off` (Windows `-Telemetry off`).
4. Check the version: `sudo /opt/nodely-updater/updater.sh version`, or on Windows `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\updater.ps1' version`.

To check a release archive by hand, verify it against the NodeUp release key, fingerprint `B13C 12D9 898E 128C 1136 B022 931A B1B1 1249 1E63`. See [signing keys](REFERENCE.md#signing-keys).

```sh
gpgv --keyring /absolute/path/to/updater-release.gpg SHA256SUMS.asc SHA256SUMS
sha256sum -c SHA256SUMS          # macOS: shasum -a 256 -c SHA256SUMS
```

**Uninstall a one-line installation.** With a verified installer newer than 0.5.8, [remove the managed job and archive your installation](REFERENCE.md#uninstall-nodeup). The grant stays live until expiry or revocation. To end it, [revoke first](#renew-revoke-or-refund-a-grant).

**Remove just the scheduled job.** These commands retain the installation. If a poll is running they stop and ask you to retry. Run the command again after the poll finishes.

| System | Command |
|---|---|
| Linux | `sudo /opt/nodely-updater/install-scheduler.sh --uninstall` |
| macOS | `sudo /opt/nodely-updater/examples/launchd/register.sh --uninstall` |
| Windows | `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\examples\windows\register.ps1' -Uninstall` |

- Left on disk: scripts, profile, grant requests, delegate words file, state directory and logs. Linux also keeps the APT exclusion, and macOS `/etc/sudoers.d/nodely-updater` when the installer created it.
- `algod`'s telemetry setting (`logging.config` in the node's data directory) also stays, so `algod` keeps reporting to Nodely. Turn [telemetry](#telemetry) off before you remove the job, or set `"Enable": false` in that file and restart `algod`.
- Your grant stays live on chain until it expires or you [revoke](#renew-revoke-or-refund-a-grant) it.

**Update a manual installation** (RPM, WSL, several nodes on one host, a custom gate):

1. Remove the job with the commands above.
2. If `transaction.json` exists in the state directory, run `apply` with the installed version until it is gone.
3. Verify the new release as shown above. Replace `updater.sh` or `updater.ps1`, `lib/`, `release-sources.json`, `examples/`, the helper scripts and `contract/delegation/escrow.teal` together, never one file alone.
4. Run `version` and `check`.
5. Register the job again ([scheduler registration](SCHEDULING.md)).

## Advanced setups

**Several nodes on one host** (Linux and macOS). The one-line installer refuses this. Configure each node by hand with its own profile, [named scheduler](SCHEDULING.md#named-schedulers) and empty state directory, and list every installation in one inventory file:

```json
[
  {"data_dir":"/var/lib/algorand","binary_dir":"/usr/bin"},
  {"data_dir":"/home/validator/node/data","binary_dir":"/home/validator/node"}
]
```

- Pass it with `updater.sh configure --installation-inventory /absolute/path/installations.json`, or set `installation_inventory` in the profile.
- List stopped nodes too, and update the file before you add a node. Two installations may not share a data or binary directory.
- For a root job, the inventory file and its folders must be owned by root and not writable by group or others.
- The inventory must list the configured installation exactly once. Without an inventory, a second running `algod` stops every poll with `another algod is running; supply a complete installation inventory`.
- Windows has no inventory.

**Mainnet recovery mode.** Off by default, mainnet profiles only, and no mainnet gate exists yet.

- Turn it on with `configure --mainnet-recovery` (Windows `-MainnetRecovery`), or set `"mainnet_recovery": true` in the profile.
- When the local node is catching up or stale, only `preview` and `configure` consult Nodely and dRPC for diagnostics. They compare the round, block hash and bookings.
- Wait for local sync before checking, applying, enrolling or preparing a booking or level change. Scheduled upgrades retry automatically. A node stuck on an unsupported protocol may need a manual upgrade.
- Both providers see your validator addresses. The health check after an upgrade always uses your local node.

**Réti nodes.** The current validator owner pays one grant for the node, and the pool manager can be B. Manual profiles need `--reti-validator ID --reti-node N`. A new owner or pool assignment needs a new grant.

**NodeKit.** NodeUp uses NodeKit only to stop and start the service, never `nodekit upgrade`, so upgrading `algod` does not upgrade NodeKit.

- macOS: the installer selects NodeKit when it sits beside `brew` and no LaunchDaemon owns the node.
- On Linux, version 0.5.8 uses systemd for Debian packages. To have NodeKit control the service, [configure it manually](install/ubuntu-debian.md) or pass `--nodekit /absolute/path/to/nodekit` to a newer installer.

**Offline or slow downloads.** Preseed the cache before the window:

- Copy the release file, its detached signature and the manifest into `state/cache/`, each named by its own lowercase SHA-256.
- Copy complete files (write to a temporary name, then rename), owned by and readable by the job's account.
- Refresh their timestamps with `touch`. Files older than 30 days are deleted at the start of the next poll.
- The first use still needs the official GitHub record or a direct download from the Algorand release channel, and the node must be in sync. NodeUp keeps those proofs under `state/official-records-v1/` and `state/official-channel-v1/`.

**Package signing keys.** Debian and RPM packages always need a valid upstream signature. Other installation types check one when you give a keyring. See [signing keys](REFERENCE.md#signing-keys).

## What NodeUp never does

- Never installs a release that the admin majority did not approve, or that your delegate did not book for this node.
- Never installs a manifest whose version differs from the on-chain proposal, on a gate running the current program.
- Never follows a gate or registry program whose interface number (`format`) it does not know. It stops instead.
- Never downloads release files or signatures from a place that is not in the local whitelist. Manifests come from your profile's mirrors and must match the hash approved on chain.
- Never downgrades `algod` on its own.
- Never stops the node outside the booked window.
- Never needs A's key on the node, and never asks A to sign anything but a plain payment.
- Never touches the ledger or participation keys. In the data directory it changes only `logging.config`, and only when you turn on Nodely telemetry. Its backup covers only the files it replaces.
- Never adds programs to an archive or FUNC installation that were not already there.
- Never starts fast catchup or registers participation keys.
- Never runs inside Docker or on a pacman-managed `algod`.
- Never sends telemetry from private networks, previews, checks or rollbacks.
