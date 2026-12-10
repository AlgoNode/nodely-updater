# NodeUp user guide

This guide is for validators who run NodeUp 0.5.6 or plan to install it. The [README](../README.md) has the short install. Every command, option, file and message is listed in the [reference](REFERENCE.md), and admin topics are in [governance](GOVERNANCE.md).

## Words used in this guide

| Word | Plain meaning |
|---|---|
| NodeUp | These scripts. They run on your node every five minutes and install a new `algod` only when every check passes. |
| gate | The on-chain application that records approved releases and bookings. It cannot be deleted. The testnet gate cannot be changed; the next gate can be upgraded after a public wait ([can the rules change?](#can-the-rules-change)). |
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
| Upgrade the gate's or registry's program (next gate only) | Majority vote, then a wait of at least 3 days | No | No | No | Shows it during the wait, follows it after |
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
| Testnet gate 781261064 and its registry | No. Their programs can never change. |
| Next gate and its registry (not deployed yet) | Yes, by an upgrade: an admin majority approves the exact new program, then everyone waits at least 3 days. After the wait anyone can install exactly that program. There is no veto. The admins can also give up upgrades for good. |

- An upgrade keeps the gate's ID and address, your grant and your bookings. You do nothing if you agree.
- A new program could change every rule, including writing bookings for your node. It still cannot make your node install anything but an official, newer release from your local whitelist.
- During the wait your node prints the pending change ([watch an upgrade](#watch-an-upgrade)). That wait is your time to decide.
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

- The nup.run one-line installers target **Algorand testnet** only (gate application 781261064) and install NodeUp v0.5.6.
- No mainnet gate is deployed yet. On a node of another network the installer stops with `this installer targets another network` and changes nothing.

## Install

| System | Install | Dry run, does not install NodeUp |
|---|---|---|
| Ubuntu or Debian, macOS | `curl -fsSL https://nup.run/install.sh \| sudo bash` | `curl -fsSL https://nup.run/install.sh \| sudo bash -s -- --plan` |
| Windows with FUNC, elevated Windows PowerShell | `irm https://nup.run/install.ps1 \| iex` | `& ([scriptblock]::Create((irm https://nup.run/install.ps1))) -Plan` |

Other options go after `bash -s --` on Linux and macOS, or after the scriptblock on Windows. All of them are in [installer options](REFERENCE.md#installer-options). The dry run installs nothing. In 0.5.6 and older it installs missing `jq` and `curl` on Linux and macOS.

What the installer does, in order:

1. Shows its plan and asks `Automated setup [A] or custom [C]?`.
2. Checks its tools. It installs missing `jq` and `curl` with APT on Ubuntu and Debian, or with Homebrew on macOS (there also `openssl@3`). A dry run installs nothing and stops here if one is missing.
3. Finds the running `algod` and checks that it is in sync with an active registered key.
4. Detects the installation type (package, FUNC, Homebrew or standalone) and how to stop and start it.
5. Checks that the gate exists on your node's network. A dry run stops here.
6. Downloads NodeUp v0.5.6 and checks its SHA-256. It checks the signature only when `gpg` is installed, and otherwise warns `verified the archive digest only`.
7. Copies the scripts and writes the profile.
8. Debian package only: excludes `algorand` from unattended upgrades.
9. Turns on Nodely telemetry, unless you chose off.
10. Creates the grant. You pay from Pera here. See [Authorize upgrades](#authorize-upgrades-the-grant).
11. macOS, when the job runs as the node owner and launchd runs the node: lets that user run `launchctl bootout` and `bootstrap` for the node without a password (`/etc/sudoers.d/nodely-updater`).
12. Registers the five-minute job and prints a summary.

| Choice | Telemetry | Delegate (B) | Grant expiry |
|---|---|---|---|
| Automated (default) | On, name `anon` | New Ed25519 account | `1y` preset |
| Custom | You choose | Ed25519 or Falcon-1024 (only if you can make a Falcon key file yourself) | 90d, 1y or 2y preset |

For manual installation: [Ubuntu or Debian](install/ubuntu-debian.md), [macOS](install/macos.md), [Windows with FUNC](install/windows-func.md), [WSL](install/wsl.md), and [scheduler registration](SCHEDULING.md).

What the installer leaves on disk:

| Item | Linux and macOS | Windows |
|---|---|---|
| Scripts | `/opt/nodely-updater` | `C:\Program Files\Nodely Updater` |
| Profile | `/etc/nodely-updater/node.json` | `%ProgramData%\Nodely Updater\node.json` |
| Saved grant request | `/etc/nodely-updater/node.json.delegation-<id>.json` | `%ProgramData%\Nodely Updater\node.json.delegation-<id>.json` |
| Delegate words (new B only) | `/etc/nodely-updater/delegate.mnemonic` | `%ProgramData%\Nodely Updater\delegate.mnemonic` |
| State | `/var/lib/nodely-updater` | `%ProgramData%\Nodely Updater\state` |
| Log | Linux: system journal. macOS: `/var/log/nodely-updater.log` | `%ProgramData%\Nodely Updater\updater.log` |
| Job | Linux: `/etc/systemd/system/nodely-updater.service` and `.timer`. macOS: `/Library/LaunchDaemons/org.nodely.updater.plist` | Scheduled task `Nodely Algorand Updater` |
| APT exclusion (Debian package only) | `/etc/apt/apt.conf.d/99-nodely-updater` | - |
| sudo rule (macOS, see step 11) | `/etc/sudoers.d/nodely-updater` | - |

| Confirm the job is active | Command |
|---|---|
| Linux (`nodely-updater.timer`) | `systemctl list-timers nodely-updater.timer` |
| macOS (`org.nodely.updater`) | `sudo launchctl print system/org.nodely.updater` |
| Windows (task `Nodely Algorand Updater`, runs as SYSTEM) | `Get-ScheduledTaskInfo -TaskName 'Nodely Algorand Updater'` |

**The job's account.** The installer prints `Adapter … · job runs as USER` (macOS also shows it on the summary's `Job` line). It is root, except on a Linux standalone node without a systemd unit and on a macOS Homebrew, NodeKit or archive node, where it is the account that runs `algod`. The `updater.sh` commands in this guide use `sudo`; when the job runs as another user, use `sudo -u USER` instead.

The installer ends with what to do next: keep the delegate words safe, and book each approved release as described in [booking](#when-a-new-release-is-approved-booking). In 0.5.6 and older its last lines say to fund the delegate and to approve windows in Pera. Neither applies: the grant already funds B, and Pera Wallet cannot sign bookings.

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

Steps you perform:

1. Read the list of participation accounts. Accounts marked `matched` must each pay. On a Réti node the validator owner pays.
2. If NodeUp creates a new B, it prints 25 words and a QR. Anyone who sees them can sign as B.
3. In Pera, import B and scan the QR on the passphrase screen. Ed25519: **Recover an account → Algo25**. Falcon-1024: **Import Quantum account**.
4. Write the 25 words down and keep them offline.
5. In Pera, select the displayed sender A. Scan the payment QR, or enter destination D and the exact amount.
6. Leave the note empty and send one plain payment: from exactly A, for exactly the amount, no note, lease, rekey or group.
7. Keep the terminal open until it prints `Delegated authority is live for this node`.

| Delegate type | When to choose it | How it signs bookings |
|---|---|---|
| New Ed25519 (default) | Most validators. Pera imports it as Algo25. | `goal clerk sign` with B in a goal wallet |
| New Falcon-1024 | You want a post-quantum key and have your own tool that turns the 25 words into an `algokey` Falcon key file | `algokey pq sign` with that key file. NodeUp keeps only the words and cannot create the key file. |
| Existing address | You already run a booking account, for example a Réti manager | Wherever that key lives. NodeUp prints no words. |

The delegate words file (`delegate.mnemonic`) holds B's words, readable only by administrators and by [the job's account](#install) when that is the node owner. NodeUp never reads it again, but anyone who can read it can book or cancel upgrades for this node until the grant ends. Once you have a safe offline copy, delete the file.

| | Native node | Réti node |
|---|---|---|
| Who pays (A) | Every participating account whose local key matches its registration | The current Réti validator owner |
| Grants | One per account, same B and expiry, one payment QR each | One for the node |
| Grant covers | This gate and this exact set of accounts | This gate, the validator, the node slot and its pools |

Expiry presets add a fixed number of rounds to the current round: `90d` 7,776,000, `1y` (default) 31,536,000, `2y` 63,072,000. They count one round per second, so the real time is longer when rounds take longer than one second. You can also give an exact round with `--expiry ROUND` (Windows `-Expiry ROUND`).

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

An approval alone upgrades no node. Your node installs a release only after B books it for that node.

- Booking is a command-line flow today: the node writes an unsigned file, B signs it, and you submit it.
- There is no Pera, Lora or web page flow for booking today.
- How approvals are announced is defined by the deployment. NodeUp has no command that lists approved releases.
- To check a release yourself, see [check a release before you vote](GOVERNANCE.md#check-a-release-before-you-vote).

| You need | Where it comes from |
|---|---|
| The `algod` SHA-256 for your platform | From the admins of the gate you use. On chain each approval is a gate box named `t` followed by the 32-byte SHA-256: `goal app box list --app-id 781261064` on testnet. |
| The current round | The preview line `App … round N`, see [Watch an upgrade](#watch-an-upgrade) |
| An expiry round | After your window, at most 60,000 rounds ahead, not after the grant expiry |
| B's signing key | A goal wallet (Ed25519) or a Falcon key file, on the signing machine |

The commands use `sudo`. If [the job's account](#install) is not root, use `sudo -u USER` instead.

1. On the node, write the unsigned booking. Replace `SHA256` and `ROUND`. The output file must not exist yet.

   ```sh
   # Linux and macOS
   sudo /opt/nodely-updater/updater.sh booking-request /etc/nodely-updater/node.json \
     --target SHA256 --expiry ROUND --out /var/tmp/booking.txn
   ```

   ```powershell
   # Windows, elevated PowerShell
   $nup = 'C:\Program Files\Nodely Updater\updater.ps1'; $cfg = "$env:ProgramData\Nodely Updater\node.json"
   powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $nup booking-request $cfg `
     -TargetDigest SHA256 -ExpiryRound ROUND -OutputFile "$env:ProgramData\Nodely Updater\booking.txn"
   ```

   On Windows the output folder must be writable only by Administrators and SYSTEM. A folder under your user profile is refused.

2. Check what it printed: gate, delegate, SHA-256, expiry, accounts, owners, deposit and fee. Copy the file to B's signing machine and inspect it with `goal clerk inspect booking.txn`.
3. Sign it as B.

   ```sh
   # Ed25519 B held in a goal wallet on this machine
   # DATA_DIR: a node data directory whose kmd holds B's wallet
   goal clerk sign -d DATA_DIR -w WALLET -i booking.txn -o booking.signed
   ```

   ```sh
   # Falcon-1024 B, first booking (a group of two): sign each member, join in order
   goal clerk split -i booking.txn -o member.txn
   algokey pq sign --keyfile B.key --txfile member-0.txn --outfile sig-0
   algokey pq sign --keyfile B.key --txfile member-1.txn --outfile sig-1
   cat sig-0 sig-1 > booking.signed
   ```

   A replacement booking is one transaction. For Falcon, sign it directly: `algokey pq sign --keyfile B.key --txfile booking.txn --outfile booking.signed`.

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

Pick a start window:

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
- the node's stake crosses the 1% line, or grows past its reserved share;
- you rolled that booking back (see [roll back](#roll-back)).

| Error at submission | Meaning |
|---|---|
| `requested hour full` | That hour has no free start. Pick another hour. |
| `calendar full` | No free start in the next 24 hours |
| `hour outside calendar` | The hour is not within the next 24 hours |
| `priority requires a small validator` | Your node is at or above 1% of online stake |
| `node exceeds hourly capacity` | The node holds more than 10% of online stake |
| `paused` | The gate is paused |

Cancel or change a booking:

- To change it, book again for the same node. The new booking replaces the old one, and a future reservation is released first.
- NodeUp has no cancel command today. The gate's cancel methods can be signed by B, by any participation account in the booked set (native node), or by the current Réti validator owner (Réti node), as a hand-built application call. Simulate it first; the tests use a 100,000 microAlgo fee.
  - Native: `cancel(byte[],byte[])void`. `members` is the raw 32-byte public keys of every booked account, sorted in unsigned byte order and joined. `grants` is the 32-byte grant keys in the same order when B signs, or empty when an owner in the set signs.
  - Réti: `cancelReti(uint64,uint64,byte[24],byte[32])void` with the validator ID, the node slot, the three pool app IDs as big-endian uint64 in registry slot order (0 for an empty slot), and the grant ID.
  - Box references: the permit (`n` + SHA-256 of `members` for native, `r` + validator + node as uint64 for Réti), the receipt (`b` + permit name) and `calendar`. Réti also needs the Réti registry app and its resources for the owner lookup.
  - Before the start the reservation returns to the calendar. From the start onward the hour keeps its charge.
- Revoking the grant makes your node ignore the booking, but does not free its calendar seat.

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
| First booking permit deposit | Native: 0.1085 for one account, plus 0.0128 per extra account. Réti: 0.1245. Plus a 0.001 fee. | Delegate (B) | No. A replacement reuses it. A cancel deletes it without refund. |
| Refund of an unsettled request | 0.001 ALGO fee | Taken from the refund | The rest returns to A |

Pera adds the normal network fee to each payment from A. When B's budget runs out, send B more ALGO with any ordinary payment.

## Telemetry

Nodely telemetry is `algod`'s own telemetry, pointed at Nodely. The same setting lets NodeUp report upgrade progress. Without it you follow upgrades only in the local log.

- The installer turns it on by default, with the name `anon`.
- Reports go only from mainnet and testnet nodes. NodeUp ships a public token for them, so you configure nothing.
- A random GUID per node links NodeUp events to your `algod` telemetry.

| Turn it on | Command |
|---|---|
| Linux or macOS, name `anon` | `sudo /opt/nodely-updater/enable-nodely-telemery.sh /etc/nodely-updater/node.json` |
| Linux or macOS, name `@MyNode` | `sudo /opt/nodely-updater/enable-nodely-telemery.sh /etc/nodely-updater/node.json --public-name MyNode` |
| Windows, name `anon` | `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\updater.ps1' telemetry "$env:ProgramData\Nodely Updater\node.json"` |
| Windows, name `@MyNode` | `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\updater.ps1' telemetry "$env:ProgramData\Nodely Updater\node.json" -PublicName MyNode` |

- The script name is spelled `telemery`.
- `algod` uses the new setting after its next restart. NodeUp's reports follow it from the next poll.
- Running it again without a public name switches back to `anon`.

What NodeUp sends: the event phase, the GUID, the NodeUp version and commit, the approved SHA-256, a short failure code, the system, architecture, subsystem (native or WSL) and installation type, and the `algod` version, plus the NodeKit or FUNC version when you use them. On `apply` it also sends one `UpgradePending` event for each new pending contract upgrade, with its kind and program hash. See [telemetry events](REFERENCE.md#telemetry-events).

What NodeUp never sends: account addresses, keys, tokens, the 25 words, file paths, host names, error text, or your telemetry name.

There is no off command. To turn it off, run the scheduler registration again. It shows a menu: move to **Nodely telemetry** with Tab, clear it with Space, then press Enter on **Apply choices**.

| System | Command |
|---|---|
| Linux | `sudo /opt/nodely-updater/install-scheduler.sh --refresh` |
| macOS | `sudo /opt/nodely-updater/examples/launchd/register.sh --refresh` |
| Windows | `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\examples\windows\register.ps1' -Refresh -RemoteSigned` |

The installer option `--telemetry off` (Windows `-Telemetry off`) only skips turning it on. Running the installer again without it turns telemetry back on, so add it every time you rerun the one-liner to update or renew.

## Renew, revoke or refund a grant

Every action here needs your saved grant request. It is public data with no keys in it. Keep a copy somewhere you can reach if the node goes offline.

| Find it | Command |
|---|---|
| Linux or macOS | `sudo ls /etc/nodely-updater/` |
| Windows | `Get-ChildItem -LiteralPath "$env:ProgramData\Nodely Updater" -Filter 'node.json.delegation-*.json'` |

**Renew after expiry.** Run the one-line installer again. To keep the same B, pass its address. If you turned telemetry off, also pass `--telemetry off` (Windows `-Telemetry off`). While a grant is still live, the installer keeps it unchanged, so to renew early or change B, revoke first.

| System | Command |
|---|---|
| Linux or macOS | `curl -fsSL https://nup.run/install.sh \| sudo bash -s -- --delegate B_ADDRESS` |
| Windows | `& ([scriptblock]::Create((irm https://nup.run/install.ps1))) -Delegate B_ADDRESS` |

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
| Windows installer stops with `Cannot overwrite variable HOME` | The installers of 0.5.6 and older cannot check the signature when `gpg.exe` is installed. They stop before changing anything. | In the same PowerShell window run `$env:Path=(($env:Path -split ';') -notlike ((Split-Path (Get-Command gpg.exe).Source)+'*')) -join ';'`, then the one-liner again. It then checks the SHA-256 only. |
| `the running node is not synced with an active participation key` | Catchup is running, or no local key matches your on-chain registration | Wait for sync, register your key online, run the installer again |
| `no running algod` | The node is stopped | Start it, wait for sync, try again |
| `supported distributions are Ubuntu and Debian` | The Linux installer refuses other distributions | See [supported installations](REFERENCE.md#supported-installations) |
| `stop or reconfigure the other node` | More than one eligible node runs on the host | See [Advanced setups](#advanced-setups) |
| `settlement window ended; refund to … after round …` | The grant payment was not settled in time | [Refund](#renew-revoke-or-refund-a-grant), then run the installer again |
| `No currently authorized release` | No live booking for this node | Normal. Book when a release is approved. |
| `Release cached; outside booking window` | Release verified, waiting for the window | Normal |
| `Outside authorized start window` or `Booking skipped: …` | The window closed, or your stake crossed a calendar limit | Book again |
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

| Event | What NodeUp does on its own |
|---|---|
| Download fails or a file is corrupt | Tries the other allowed sources, discards bad bytes, retries next poll. The node keeps running. |
| Any failure before the service stops | Refuses and leaves the node running |
| Failure after stop, before files change | Restarts the old `algod` and checks it |
| Interrupted file swap, or host reboot during it | Restores the previous files, restarts and checks. If `algod` was restarted by hand in the same boot, it stops and asks you to inspect the journal. |
| New `algod` fails the health check | Keeps the new files and the journal. Never downgrades on its own. |

The health check waits up to 600 seconds by default. Change it with `health_timeout` in the [profile](REFERENCE.md#profile-nodejson), but only when no `transaction.json` exists in the state directory. While a journal exists, keep the profile and state directory unchanged, or recovery stops. The full decision matrix is in [scenarios](SCENARIOS.md).

## Update or remove NodeUp

**Update** by running the one-line installer again. It replaces the scripts with the version nup.run serves and keeps a live grant.

1. Check that no upgrade is in progress: `transaction.json` must not exist in the state directory (`/var/lib/nodely-updater` or `%ProgramData%\Nodely Updater\state`).
2. Install `gpg` first so the installer also checks the signature: `sudo apt-get install gpg` (Ubuntu, Debian), `brew install gnupg` (macOS), or `winget install --id GnuPG.GnuPG --exact --source winget --scope machine` (Windows, only for installers newer than 0.5.6, see [troubleshooting](#troubleshooting)).
3. Run the one-liner from [Install](#install). If you turned telemetry off, add `--telemetry off` (Windows `-Telemetry off`).
4. Check the version: `sudo /opt/nodely-updater/updater.sh version`, or on Windows `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\updater.ps1' version`.

To check a release archive by hand, verify it against the NodeUp release key, fingerprint `B13C 12D9 898E 128C 1136 B022 931A B1B1 1249 1E63`. See [signing keys](REFERENCE.md#signing-keys).

```sh
gpgv --keyring /absolute/path/to/updater-release.gpg SHA256SUMS.asc SHA256SUMS
sha256sum -c SHA256SUMS          # macOS: shasum -a 256 -c SHA256SUMS
```

**Remove the scheduled job.** There is no full uninstall command. These commands remove only the job. If a poll is running they stop and ask you to retry (on Linux the timer is already disabled at that point); run the command again after the poll finishes.

| System | Command |
|---|---|
| Linux | `sudo /opt/nodely-updater/install-scheduler.sh --uninstall` |
| macOS | `sudo /opt/nodely-updater/examples/launchd/register.sh --uninstall` |
| Windows | `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\examples\windows\register.ps1' -Uninstall` |

- Left on disk: scripts, profile, grant requests, delegate words file, state directory and logs. Linux also keeps the APT exclusion, and macOS `/etc/sudoers.d/nodely-updater` when the installer created it.
- `algod`'s telemetry setting (`logging.config` in the node's data directory) also stays, so `algod` keeps reporting to Nodely. Turn [telemetry](#telemetry) off before you remove the job, or set `"Enable": false` in that file and restart `algod`.
- Your grant stays live on chain until it expires or you [revoke](#renew-revoke-or-refund-a-grant) it.

**Update a manual installation** (RPM, WSL, NodeKit on Linux, several nodes on one host, a custom gate):

1. Remove the job with the commands above.
2. If `transaction.json` exists in the state directory, run `apply` with the installed version until it is gone.
3. Verify the new release as shown above. Replace `updater.sh` or `updater.ps1`, `lib/`, `release-sources.json`, `examples/`, the helper scripts and `contract/delegation/escrow.teal` together, never one file alone.
4. Run `version` and `check`.
5. Register the job again ([scheduler registration](SCHEDULING.md)).

## Advanced setups

**Several nodes on one host** (Linux and macOS). The one-line installer refuses this. Configure each node by hand with its own profile, job and empty state directory, and list every installation in one inventory file:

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
- When the local node is catching up or stale, NodeUp asks the two public endpoints in `release-sources.json` (Nodely and dRPC). Both must agree on the round, block hash and bookings, or nothing happens.
- Both providers see your validator addresses. The health check after an upgrade always uses your local node.

**Réti nodes.** The current validator owner pays one grant for the node, and the pool manager can be B. Manual profiles need `--reti-validator ID --reti-node N`. A new owner or pool assignment needs a new grant.

**NodeKit.** NodeUp uses NodeKit only to stop and start the service, never `nodekit upgrade`, so upgrading `algod` does not upgrade NodeKit.

- macOS: the installer selects NodeKit when it sits beside `brew` and no LaunchDaemon owns the node.
- Linux: the installer treats a NodeKit Debian node as a systemd service. To use NodeKit, configure by hand with `--nodekit /absolute/path/to/nodekit` ([Ubuntu or Debian](install/ubuntu-debian.md)).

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
