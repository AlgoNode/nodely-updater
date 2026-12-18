# NodeUp (Nodely Updater)

NodeUp keeps the `algod` on your Algorand validator node up to date. It installs only an official build that a majority of community admins approved on-chain and that your own delegate booked for your node.

> **Status:** v0.5.8 · Algorand **testnet only** today (gate application `781362887`, the next gate: upgradable, with [release tiers](#how-fast-do-i-get-a-release) and a 15-minute upgrade wait) · no mainnet gate is deployed yet · upgrades so far ran on private test networks, and scanning the QR codes with a phone wallet is not yet tested end to end ([what was tested](docs/TESTING.md)). The older testnet gate `781261064` still exists; NodeUp 0.5.8 installs against the new one.

## Key features

- **Official releases, approved by the community.** Binaries come only from the official upstream releases (`algorand/go-algorand`, and `GalaxyPay/go-algo-win` for Windows FUNC). NodeUp ships no binaries. Each build must be approved on-chain by a majority of the admin seats; in the current contract, with five or more seats each reject raises that majority by one, and any single admin can hold a release once, for about a day by default ([voting](docs/GOVERNANCE.md#voting)).
- **Version on-chain.** On the next gate, each release is first proposed on-chain with its version and `algod` hashes. Admins can approve only a proposed `algod`, and your node refuses a manifest whose version differs. The testnet gate runs the older program, without proposals ([propose a release](docs/GOVERNANCE.md#propose-a-release)).
- **Nothing installs until it is booked.** An approval alone upgrades no node. Your own delegate books each approved release for your node, or picks an automatic level. At level manual, or with no level, nobody else can book for you. With one, anyone, admins too, can book the approved releases it covers.
- **Early upgrades for the impatient (next gate).** Your delegate can book a release by hand as soon as an automated attester has vouched for it, before the admins vote. Any single admin can close that early path ([how fast](#how-fast-do-i-get-a-release)).
- **Automatic upgrades by level (next gate).** Your delegate picks a level once: manual, critical, no-consensus or all. Anyone can then book each approved release your level covers, and your node installs it. The admin majority must still approve every release.
- **Binary-only releases (next gate).** A critical fix that Algorand publishes as signed files before its source code. Your node installs it only with Algorand's signature checked against keys built into NodeUp. Windows never installs one.
- **Separate approval account.** A separate low-value account, the delegate, approves each upgrade for your node by booking it. Your validator's owner wallet stays off the node.
- **Plain PAY transactions.** You authorize the delegate with one ordinary payment from your phone wallet, and revoke it with another. The owner wallet never signs an application call for this. Only use accounts whose outgoing payments you control. A customer-directed withdrawal could grant or revoke access.
- **Upgrade windows.** Hourly caps stagger scheduled starts. The format 3 gate built here gives nodes below 30,000 online ALGO an immediate five-minute window without reserving a slot. Testnet gate 781362887 still uses format 2.
- **Checks before and after.** Approved hashes and a local list of allowed download sources before the swap (DEB and RPM also check Algorand's release signature), a health check after it. If a standalone or FUNC swap fails before the new `algod` runs, the old files are put back automatically.
- **Emergency pause.** The guardian or any single admin can stop all new upgrades. Resuming takes a majority vote, and every node books again.
- **Public contract upgrades.** An admin majority approves the change. Your node shows it during the gate's wait, which is at least 15 minutes. Format 3 lets a majority permanently [enable a three-day delay](docs/GOVERNANCE.md#upgrade-the-contracts) under this program.
- **Works with what you run.** DEB, RPM, Homebrew, FUNC, NodeKit and standalone installs on Linux, macOS, Windows and WSL. [One-line installers](#install-copy-and-paste) for Ubuntu/Debian, macOS and Windows FUNC.
- **Shell scripts only.** Bash on Linux and macOS, Windows PowerShell on Windows. No Python, nothing to compile.
- **Post-quantum option.** The delegate can be a Falcon-1024 account. Admins can sign with Falcon-1024 too.
- **Réti pools.** A Réti validator owner can authorize one pool node.
- **Progress reports** through Nodely telemetry, on by default in the installer. To keep it off, choose custom setup or pass `--telemetry off`.
- **Open source** under AGPL-3.0-or-later. Audit reports are in [audits/](audits/).

## How it works

```mermaid
flowchart LR
    U["Algorand publishes<br/>a release"] --> Q["One admin or the<br/>automated attester<br/>proposes it on-chain:<br/>version and hashes"]
    Q --> V["Admins vote:<br/>majority approves<br/>each proposed hash"]
    V --> B["Your delegate<br/>books it for<br/>your node"]
    B --> P["Your node checks<br/>every 5 minutes"]
    P --> C["Download from the<br/>official source<br/>and verify"]
    C --> W["Wait for your<br/>start window"]
    W --> I["Stop, install,<br/>start"]
    I --> H{"Healthy?"}
    H -- yes --> OK["Done"]
    H -- no --> J["Logs why<br/>and waits for you"]
```

Who holds which key:

```mermaid
flowchart LR
    A["Owner wallet (A)<br/>on your phone"] -- "one PAY" --> D["Escrow (D)<br/>one-time address"]
    D -- "records the grant,<br/>passes on the fee budget" --> B["Delegate (B)<br/>low-value account"]
    B -- "signs bookings" --> G["Gate<br/>on-chain application"]
    N["Your node"] -- "reads approvals<br/>and bookings" --> G
```

| Name | What it is |
|---|---|
| Admins | The seat holders who vote on releases. A gate has 3, 5, 7, 9 or 11 seats. |
| Automated attester | A key the admins name that can only publish verdicts and propose releases. |
| Proposal | An on-chain record of one release manifest: its version and its `algod` hashes. Written once; the current gate program never changes it (an executed [contract upgrade](#can-the-rules-change) could). |
| Guardian | One key that can only pause new upgrades. |
| Gate | The application that stores approvals and bookings. It cannot be deleted. Gate 781362887 supports upgrades after a public wait. |
| Owner wallet (A) | Your validator account, in Pera Wallet on your phone. |
| Delegate (B) | A separate small account that may book upgrades for this one node. |
| Escrow (D) | A one-time address the installer shows for your payment. Nobody holds a key for it. |
| Grant | A's permission for B. One PAY creates it, one PAY revokes it. |
| Booking | B's reservation of one approved release and a start time for your node. |

## Install (copy and paste)

Use the **protected one-liner**. It reads the approved installer hash from the installer registry, through your own node, downloads the installer from nup.run and runs it only if the hash matches.

- Testnet only for now: installer registry application `781436871`. Mainnet has no registry yet; it is pending independent admins.
- Run it as the node owner, not with `sudo`. It asks for `sudo` only after the hash check. Windows: elevated Windows PowerShell.
- Set `ALGORAND_DATA` to your node's data directory first. FUNC: `NUP_GOAL` names its `goal`. NodeKit: `NUP_CONTAINER` names its container.
- No local `goal`? Set `NUP_REST=1` to require two public endpoints to agree instead.
- The copy buttons on [nup.run](https://nup.run) and `check.sh` / `check.ps1` from the signed site tag `site-testnet-2026-12-13` hold the same check, word for word ([validator bootstrap](contract/installer/README.md#validator-bootstrap)). Never trust one web page alone: compare two sources.
- GnuPG must be on the host. The installer checks the release signature with it.

| Your node runs on | Paste this | Where |
|---|---|---|
| Ubuntu or Debian (DEB package, FUNC or standalone) | Linux and macOS one-liner below, or `bash ./check.sh` | Terminal |
| macOS (Homebrew, FUNC, NodeKit or standalone) | Linux and macOS one-liner below, or `bash ./check.sh` | Terminal |
| Windows with FUNC | Windows one-liner below, or `.\check.ps1` | Windows PowerShell, opened with **Run as administrator** |
| WSL with Ubuntu or Debian and systemd | Linux and macOS one-liner, or `bash ./check.sh`, inside the running distro | [WSL guide](docs/install/wsl.md) |
| WSL without systemd, Fedora or RHEL (RPM), other layouts | Manual install | [WSL guide](docs/install/wsl.md) · [supported installations](docs/REFERENCE.md#supported-installations) |

Linux and macOS (testnet):

```bash
bash -c 'set -euo pipefail; d=$(mktemp -d); trap '"'"'rm -rf "$d"'"'"' EXIT; fail() { echo "NodeUp: $*" >&2; exit 1; }; g() { if [ -n "${NUP_CONTAINER:-}" ]; then docker exec "$NUP_CONTAINER" goal "$@"; else "${NUP_GOAL:-goal}" "$@"; fi; }; if [ "${NUP_REST:-0}" = 1 ]; then for host in https://testnet-api.algonode.cloud https://testnet-api.4160.nodely.dev; do curl -qfsS --proto '"'"'=https'"'"' "$host/v2/transactions/params" | jq -e '"'"'."genesis-hash"=="SGO1GKSzyE7IEPItTxCByw9x8FmnrCDexi9/cOUJOiI="'"'"' >/dev/null; round=$(curl -qfsS --proto '"'"'=https'"'"' "$host/v2/status" | jq -er '"'"'select(."catchup-time"==0) | ."last-round" | numbers'"'"'); [[ $round =~ ^[1-9][0-9]*$ ]] || fail "invalid node round"; curl -qfsS --proto '"'"'=https'"'"' "$host/v2/blocks/$round?format=json" | jq -e '"'"'(.block.ts-now)|(. > -90 and . < 90)'"'"' >/dev/null; digest=$(curl -qfsS --proto '"'"'=https'"'"' "$host/v2/applications/781436871/box?name=str:install.sh" | jq -er '"'"'.value | @base64d'"'"'); [ "${pin-$digest}" = "$digest" ] || fail "registry responses disagree"; pin=$digest; done; else status=$(g node status) || fail "set ALGORAND_DATA for your validator or select NUP_CONTAINER"; printf '"'"'%s\n'"'"' "$status" | grep -Fxq '"'"'Genesis hash: SGO1GKSzyE7IEPItTxCByw9x8FmnrCDexi9/cOUJOiI='"'"' || fail "wrong network, expected testnet"; printf '"'"'%s\n'"'"' "$status" | grep -Eq '"'"'^Time since last block: ([0-9]|[1-5][0-9])(\.[0-9]+)?s$'"'"' || fail "node is stale"; printf '"'"'%s\n'"'"' "$status" | grep -Eq '"'"'^Sync Time: 0(\.0+)?s$'"'"' || fail "node is catching up"; box=$(g app box info --app-id 781436871 -n str:install.sh); pin=$(printf '"'"'%s\n'"'"' "$box" | sed -n '"'"'s/^Value: str://p'"'"'); fi; [[ $pin =~ ^[0-9a-f]{64}$ ]] || fail "no approved installer"; curl -qfsS --proto '"'"'=https'"'"' '"'"'https://nup.run/install.sh'"'"' -o "$d/script"; if command -v sha256sum >/dev/null; then hash=$(sha256sum "$d/script"); else hash=$(shasum -a 256 "$d/script"); fi; [ "${hash%% *}" = "$pin" ] || fail "unapproved installer"; sudo bash "$d/script" "$@";' nodeup
```

Windows (testnet, elevated Windows PowerShell):

```powershell
& { $ErrorActionPreference='Stop'; $ProgressPreference='SilentlyContinue'; $goal=if ($env:NUP_GOAL) { $env:NUP_GOAL } else { 'goal.exe' }; if ($env:NUP_REST -eq '1') { $pin=$null; foreach ($hostUrl in 'https://testnet-api.algonode.cloud','https://testnet-api.4160.nodely.dev') { if ((Invoke-RestMethod "$hostUrl/v2/transactions/params").'genesis-hash' -cne 'SGO1GKSzyE7IEPItTxCByw9x8FmnrCDexi9/cOUJOiI=') { throw 'Wrong network' }; $status=Invoke-RestMethod "$hostUrl/v2/status"; if ([string]$status.'last-round' -cnotmatch '\A[1-9][0-9]*\z') { throw 'Invalid node round' }; $block=Invoke-RestMethod "$hostUrl/v2/blocks/$($status.'last-round')?format=json"; if ($status.'catchup-time' -ne 0 -or [Math]::Abs([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-$block.block.ts) -ge 90) { throw 'Node is stale' }; $box=Invoke-RestMethod "$hostUrl/v2/applications/781436871/box?name=str:install.ps1"; $digest=[Text.Encoding]::ASCII.GetString([Convert]::FromBase64String($box.value)); if ($null -ne $pin -and $pin -cne $digest) { throw 'Registry responses disagree' }; $pin=$digest; }; } else { $kmdPid=if ($env:ALGORAND_DATA) { Join-Path (Join-Path $env:ALGORAND_DATA 'kmd-v0.5') 'kmd.pid' }; $kmd={ $k=0; $kmdPid -and [IO.File]::Exists($kmdPid) -and [int]::TryParse([IO.File]::ReadAllText($kmdPid).Trim(),[ref]$k) -and (Get-Process -Id $k -ErrorAction Ignore).ProcessName -eq 'kmd' }; $kmdBefore=& $kmd; try { $s=& $goal node status; if ($LASTEXITCODE -or $s -cnotcontains 'Genesis hash: SGO1GKSzyE7IEPItTxCByw9x8FmnrCDexi9/cOUJOiI=' -or !($s -match '^Time since last block: ([0-9]|[1-5][0-9])(\.[0-9]+)?s$') -or !($s -match '^Sync Time: 0(\.0+)?s$')) { throw 'Select a synced testnet node with ALGORAND_DATA' }; $box=& $goal app box info --app-id 781436871 -n str:install.ps1; if ($LASTEXITCODE) { throw 'Registry read failed' }; } finally { if (!$kmdBefore -and (& $kmd)) { $null=& $goal kmd stop 2>&1 }; }; $pin=($box -cmatch '^Value: str:') -creplace '^Value: str:','' -join ''; }; if ($pin -cnotmatch '\A[0-9a-f]{64}\z') { throw 'No approved installer' }; $file=[IO.Path]::GetTempFileName(); try { Invoke-WebRequest -UseBasicParsing 'https://nup.run/install.ps1' -OutFile $file; if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $pin) { throw 'Unapproved installer' }; & ([scriptblock]::Create([IO.File]::ReadAllText($file))) @args; } finally { Remove-Item -LiteralPath $file -Force }; }
```

Installer options go at the end: after the last word `nodeup` on Linux and macOS, after the closing `}` on Windows, or after `bash ./check.sh` and `.\check.ps1`.

Want to look first? Add `--plan` (Windows `-Plan`). It checks your node, prints the plan and exits. It installs nothing. In 0.5.6 and older it installs `jq` or `curl` on Linux and macOS if they are missing.

```bash
# Linux and macOS, with the files from the signed tag
bash ./check.sh --plan
```

```powershell
# Windows (elevated Windows PowerShell), with the files from the signed tag
.\check.ps1 -Plan
```

### Next: the install script from the gate

From gate format 5 the gate keeps the install script itself, in boxes set by an admin majority vote. Your own synced node reads it; no web server is involved.

- Not live yet. It works once the testnet gate runs format 5 and the admins have voted the scripts in. Until then the command finds no script and runs nothing.
- Run it as the node owner. Only the script read from the box runs with `sudo`. Set `ALGORAND_DATA` to your node's data directory first.
- The script pins the NodeUp release (version and archive SHA-256) and this network's gate. The installer then checks the release signature, as today.
- Look first: `goal app box info --app-id 781362887 -n str:install.sh` prints the script.

Linux and macOS (testnet gate 781362887):

```bash
goal app box info --app-id 781362887 -n str:install.sh | sed -n 's/^Value: str://p' | sudo bash
```

Options go after `bash -s --`, for example `... | sudo bash -s -- --plan`.

Windows (elevated Windows PowerShell; `NUP_GOAL` names FUNC's `goal.exe`):

```powershell
iex (-join ((& $env:NUP_GOAL app box info --app-id 781362887 -n str:install.ps1) -match '^Value: str:' -replace '^Value: str:'))
```

Options go in `NUP_OPTIONS` first, for example `$env:NUP_OPTIONS='-Plan'`.

The gate also pins the local copy of the nup.run app: compare `sha256sum nup-local.html` with `goal app box info --app-id 781362887 -n str:nup-local.html`.

### Have these ready

- A running, synced **testnet** validator node with an active participation key registered on chain.
- Administrator rights: `sudo` on Linux and macOS, **Run as administrator** on Windows.
- Linux: Ubuntu or Debian with systemd 247 or newer. Windows: FUNC with its **Algorand Node** service.
- FUNC on any system: FUNC's own node updates set to manual or notify.
- **Pera Wallet** on your phone, **switched to TestNet**, with your validator account in it. This is the owner wallet (A).
- About **3.3 testnet ALGO for each participating account** on this node, in the owner wallet. See [what it costs](#what-it-costs).
- Paper or a password manager for 25 recovery words.
- Time to stay at the terminal until the installer finishes.

On a node of another network the installer stops with `this installer targets another network` before it downloads or installs NodeUp.

> **Check the network in Pera before you pay.** The payment QR does not name a network. A payment sent on MainNet does not create a grant.

### What the installer shows and asks

| Step | What you see | What you do |
|---|---|---|
| 1 | The plan, then `Automated setup [A] or custom [C]?` | Press Enter for automated: telemetry on, a new Ed25519 delegate, a grant lasting 31,536,000 rounds. Custom lets you change these three. |
| 2 | Checks: tools, running node, sync, participation key. Linux and macOS also: `Binary-only releases`, which looks for `gpgv` (Algorand's signature checker) and offers to install it | Answer `Y` to install `gpgv`. Without it your node keeps running but skips binary-only releases and most early releases. macOS FUNC needs another `gpgv`: see [book a binary-only release](docs/USER-GUIDE.md#book-a-binary-only-release). If the installer stops, read the message and fix that one thing. |
| 3 | Download of NodeUp, checked against the approved archive digest and mandatory release signature | Nothing |
| 4 | **QR code 1:** the 25 recovery words of the new delegate (B) | Write the words down. The installer does not wait here; it prints them again at the end. If signing with Pera, choose *Recover an account → Algo25*, then *Scan QR Code* and verify the address. |
| 5 | **QR code 2:** a payment request of about 3.28 ALGO, with the sender (A), destination (D) and amount printed below it | In Pera select the owner wallet (A) named on screen, scan or type the destination and amount, leave the note empty, send. A node with several participating accounts shows one request per account. |
| 6 | `Last settlement round`, then waiting for the payment, then `Delegated authority is live for this node` | Keep the window open and pay before that round. If the window closes, paste the install command again: it resumes the saved request. Paid too late? See [refund](docs/USER-GUIDE.md#renew-revoke-or-refund-a-grant). |
| 7 | The five-minute job is registered and a summary is printed | Done. NodeUp now checks every five minutes. The summary ends with what to do next. In 0.5.6 and older, ignore its lines about funding the delegate and approving in Pera: the grant already funded B, and booking is the [command-line step below](#when-a-new-release-is-approved). |

More detail: [user guide: install](docs/USER-GUIDE.md#install) · [all installer options](docs/REFERENCE.md#installer-options) · manual installation for [Ubuntu/Debian](docs/install/ubuntu-debian.md), [macOS](docs/install/macos.md), [Windows FUNC](docs/install/windows-func.md), [WSL](docs/install/wsl.md).

## When a new release is approved

Nothing upgrades until your delegate (B) books the release for your node. Approval alone does nothing.

| You need | Where it comes from |
|---|---|
| The approved `algod` SHA-256 for your platform | From the admins of the gate you use. NodeUp defines no announcement channel. On the next gate, `updater.sh releases` lists them from your node ([list releases](docs/USER-GUIDE.md#list-releases)). |
| An expiry round | A round after your start window and at most 60,000 rounds ahead. The preview shows the current round. |
| B's key in a signing tool | A `goal` wallet (Ed25519) or a Falcon key file for `algokey`. NodeUp does not load B's words into them for you. |

Book from the command line. This is the default and works for every delegate.

1. On the node, write an unsigned booking file.
   ```bash
   # Linux and macOS, when the installer summary says the job runs as root.
   # If it names another user, replace "sudo" with "sudo -u THAT_USER".
   sudo /opt/nodely-updater/updater.sh booking-request /etc/nodely-updater/node.json --target <ALGOD_SHA256> --expiry <ROUND> --out /etc/nodely-updater/booking.txn
   ```
   ```powershell
   # Windows (elevated Windows PowerShell)
   powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\updater.ps1' booking-request -Config "$env:ProgramData\Nodely Updater\node.json" -TargetDigest <ALGOD_SHA256> -ExpiryRound <ROUND> -OutputFile "$env:ProgramData\Nodely Updater\booking.txn"
   ```
2. Sign the file as the delegate (B) with `goal clerk sign` or `algokey`.
3. Send the signed file with `goal clerk rawsend`.

The next five-minute check sees the booking, downloads and verifies the release, and upgrades in your start window. Full steps: [user guide: booking](docs/USER-GUIDE.md#when-a-new-release-is-approved-booking).

**Or with Pera (Ed25519 B only):** recover B in Pera, then book on the web [Validator page](https://nup.run/#/validator). Steps: [book with Pera](docs/USER-GUIDE.md#book-with-pera).

## How fast do I get a release?

Next gate only. The testnet gate has only the normal path. Built and tested on private networks; not deployed.

| Path | When your node can upgrade | Who books | Needs the admin majority? |
|---|---|---|---|
| Normal | After the admins approve, in your next start window | Your delegate (B), by hand | Yes |
| Early | As soon as an automated attester vouched for the release, in your next start window | Your delegate, by hand, with `--early` | No |
| Automatic, by level | After the admins approve a release your level covers | Anyone, for you: no key or payment of yours needed per release | Yes |
| Binary-only | After the admins approve. Level manual: your delegate books it with `--binary-only`. Levels critical and up: automatically | Your delegate, or anyone at levels critical and up | Yes |

| Level | Takes automatically |
|---|---|
| manual (0) | Nothing. Book every release by hand |
| critical (1) | Releases flagged critical, including binary-only ones |
| no-consensus (2) | Critical releases, and releases without a consensus upgrade |
| all (3) | Every approved release |

Commands: [user guide: release tiers](docs/USER-GUIDE.md#release-tiers). NodeUp has no command that sends automatic bookings, and no service sends them yet: someone has to send each one ([governance](docs/GOVERNANCE.md#automatic-upgrades)).

| Question | Answer |
|---|---|
| What does an early upgrade skip? | The community review: no admin has voted on the release. |
| What does my node still check on an early upgrade? | The file's hash against the GitHub release. The download site against your node's list. That the version is newer. On Linux and macOS: Algorand's signature, with keys built into NodeUp, so the node needs `gpgv`. Windows builds and the per-architecture macOS builds carry no signature. |
| Who can stop an early release? | Any single admin, with a concern or a hold, for good. Your node drops a pending early booking at its next check. |
| Who can book for me at an automatic level? | Anyone. They choose nothing: not the release, the time or the expiry. The booking names your delegate, and your node treats it like your own. |
| Can an automatic level install something the admins did not approve? | No. Automatic bookings need the admin majority's approval, every time. They never take the early path. |
| Can I change my mind? | Yes. Your delegate can lower the level, go back to manual, or decline one release at any time, with or without a booking. Lowering the level, going back to manual or declining the booked release deletes a pending automatic booking at once. Your own booking always replaces an automatic one. |
| What does binary-only mean? | No source code is public yet, so nobody can rebuild the file and check it. Trust rests on Algorand's signature and on the admin majority. |
| What happens when the source of a binary-only release comes out? | Standalone (archive) and FUNC installs replace it with the public build of the same version. DEB, RPM and Homebrew installs keep it until the next version. |
| Does Windows take binary-only releases? | No. Windows builds carry no Algorand signature. Windows nodes wait for the public build. |

## Check that it is working

| System | Is the job scheduled? | Last log lines |
|---|---|---|
| Ubuntu / Debian | `systemctl list-timers --all nodely-updater.timer` | `sudo journalctl -u nodely-updater.service -n 40` |
| macOS | `sudo launchctl print system/org.nodely.updater` | `sudo tail -n 40 /var/log/nodely-updater.log` |
| Windows (elevated) | `Get-ScheduledTaskInfo -TaskName 'Nodely Algorand Updater'` | `Get-Content "$env:ProgramData\Nodely Updater\updater.log" -Tail 40` |

| Log line | Meaning |
|---|---|
| `No currently authorized release` | Normal. Nothing is booked for this node. |
| `Approved daemon already installed` | Up to date. |
| `Release cached; outside booking window` | Downloaded and verified. Waiting for your start window. |
| `Booking skipped: the early release is closed ...` | Next gate: an admin closed the early path of the release you booked early. Wait for the admins' approval and book again. Until its window ends, that booking also stops automatic bookings for your node: cancel it if you use a level. |
| `Starting scheduled upgrade at decision round ...` | The upgrade has started. |
| `Stopped: ...` | The check refused or failed. Read the reason, then see [troubleshooting](docs/USER-GUIDE.md#troubleshooting). |

More: [watch an upgrade](docs/USER-GUIDE.md#watch-an-upgrade).

## Is it safe?

| Worry | Answer |
|---|---|
| Can admins push an upgrade onto my node? | Testnet gate: no. Only your delegate's booking starts an upgrade. Next gate: not with a vote alone. At an automatic level, anyone can book the releases your level covers once the majority approved them. A contract upgrade could write bookings, but only after a public wait that your node shows ([can the rules change?](#can-the-rules-change)). |
| Can the gate send my node to a fake download? | No. The gate stores only hashes, never addresses. Download sources come from a whitelist file on your node. |
| Does my owner wallet key go on the node? | No. The owner wallet only sends plain payments from your phone. |
| Can NodeUp or the gate take my ALGO? | No. The gate never sends ALGO and cannot touch your accounts. On the next gate, an upgraded contract could move only the ALGO held by the gate's and the registry's own accounts, such as booking deposits, and your payment in a grant escrow that is not settled yet (normally seconds after you pay). |
| Can the gate be changed later? | Yes, for gate 781362887 and newer gates, after a majority vote and the public wait. See [Can the rules change?](#can-the-rules-change) |
| Can it downgrade my node? | No. Only a strictly newer stable version installs. |
| Can a wrong version slip into the manifest? | On the next gate, no. The version is on-chain in the release proposal, and your node stops with `release proposal mismatch` if the manifest says otherwise. |
| Does NodeUp change my keys or ledger? | No. It replaces the node's program files (DEB and RPM through the package manager) and, with telemetry on, the node's `logging.config`. A new `algod` may upgrade its own databases on first start, so an older build may not start on them again. |
| What if the upgrade fails? | Standalone and FUNC installs: if the swap fails before the new `algod` runs, NodeUp puts the old files back. DEB, RPM and Homebrew: NodeUp restarts the old version when the package manager left it intact, otherwise it stops and asks you to repair the package. If the new `algod` starts but fails the health check, NodeUp keeps it, logs why and waits for you. See [roll back](docs/USER-GUIDE.md#roll-back). |
| What if a release turns out bad? | The guardian or any single admin can pause the gate. Resuming needs a majority, and you book again. |
| Will every validator restart at the same time? | Hourly caps spread scheduled starts. Format 3 exempts nodes below 30,000 online ALGO. |

What a stolen key can do:

| Key | Can | Cannot |
|---|---|---|
| Delegate (B) | Book or cancel admin-approved, newer releases for your node until the grant expires or you revoke it. Next gate: also book early releases, set your automatic level or decline a release. Spend B's own small balance. | Move A's funds. Install an unapproved build. Downgrade. Touch other nodes. |
| One admin seat | Cast one vote. Propose a release. Pause the gate, which cancels every pending vote and every node's booking. Pause again after each resume. | Approve a release alone. Resume after a pause. Book for your node, except at your automatic level, where anyone can. |
| Automated attester | Publish verdicts. Propose releases, paying a deposit each time. Next gate: open a release early, for nodes whose delegate books it with `--early`. | Vote, approve or pause. Book, except at your automatic level, where anyone can. Propose a binary-only release. Open a release an admin closed. |
| Admin majority | Approve a build hash, one per vote (on the next gate, only one listed in a proposal). Replace the admins or the guardian. On the next gate, after the gate's wait: replace the contracts, and with them upgrade your node to an official newer release without your booking. | Point your node at another download site. Install an unofficial, older or unsigned build. Move A's or B's funds, except A's payment in a grant escrow not settled yet. Skip the wait. |
| Guardian | Pause the gate, with the same effect. | Vote, approve or resume. |

The installer leaves B's 25 words in `/etc/nodely-updater/delegate.mnemonic` (Windows: `%ProgramData%\Nodely Updater\delegate.mnemonic`). NodeUp never reads that file again. Anyone who can read it can book for your node, so delete it once your own copy is safe. If you lose the words, the ALGO in B is lost and you need a new grant.

### Can the rules change?

| Gate | Can its contract change? |
|---|---|
| Older testnet gate `781261064` | No. Nobody can change or delete it. |
| Testnet gate `781362887` (today, next-gate program) | Yes, by an admin majority after a 15-minute public wait. |
| Next gate (not deployed yet) | Yes, through an upgrade. The rules are below. |

How an upgrade works on the next gate:

- A majority of the admins approves the exact new program on-chain.
- Check the gate’s `wait`. Mainnet is planned to start at 15 minutes. The format 3 majority can raise that to three days once, invalidating pending upgrades. The installed program cannot lower it.
- After the wait, anyone can install exactly the approved program. Nobody can install another one.
- There is no veto. Only the admin majority can cancel.
- The admins can also give up upgrades for good.
- Your grant, the gate's address and its ID stay the same.

During the wait your node prints one line per pending change in `check`, the preview and the log. `<hash>` is 64 hex characters, the time is UTC.

| Line | Meaning |
|---|---|
| `gate upgrade pending: program <hash> ready <time>` | The gate's contract will change at that time or later |
| `registry upgrade pending: program <hash> ready <time>` | The delegation registry, which keeps your grant, will change |
| `upgrades will be given up at <time>` | From that time, for 30 days, anyone can end upgrades for good. Until someone does, an approved upgrade can still run, and the admins can still cancel. Nothing to do |

What to do:

1. Check the hash against what the admins published.
2. If you agree, do nothing. Your node keeps working after the upgrade.
3. If you do not agree, act before the ready time. [Stop it](#stop-it): remove the five-minute job. Or [revoke your grant](docs/USER-GUIDE.md#renew-revoke-or-refund-a-grant); this helps only when no registry upgrade is pending too.

After an upgrade that NodeUp does not know yet, every check stops and leaves your node as it is: `unrecognized contract` for the gate (Windows: `Unrecognized application code`), `unrecognized delegation registry program` for the registry. Update NodeUp when a new release is out. Details: [governance: upgrade the contracts](docs/GOVERNANCE.md#upgrade-the-contracts).

## What it costs

At the 0.001 ALGO minimum network fee:

| Action | Who pays | Amount |
|---|---|---|
| Grant, once per participating account | Owner wallet (A) | 3.2813 ALGO. 3.208 ALGO of it goes to B as its fee budget, enough for about 11 bookings. |
| Each booking | Delegate (B) | 0.257 ALGO. A first booking for one native account also deposits 0.1314 on format 2, 0.1535 on format 3 or 0.1695 on format 4 (format 4 returns 0.1474 on cancel). See [fees and deposits](docs/USER-GUIDE.md#what-it-costs). |
| Automatic upgrades | Delegate (B) | First enrollment for one native account costs 0.1999 ALGO on format 2, 0.222 on format 3 or 0.238 on format 4, plus a 0.02 fee. With a paid receipt the deposit is 0.0685. Whoever books pays the booking fee. |
| Revoke a grant | Owner wallet (A) | 0.1317 ALGO, of which 0.1 ALGO comes back. |

The installer adds 7,776,000, 31,536,000 (default) or 63,072,000 rounds to the current round. Use `--expiry ROUND` or `-Expiry ROUND` for an exact end round. The calendar duration varies with block time.

## Stop it

Removing the five-minute job stops all upgrades. Your node keeps running.

| System | Command |
|---|---|
| Ubuntu / Debian | `sudo /opt/nodely-updater/install-scheduler.sh --uninstall` |
| macOS | `sudo /opt/nodely-updater/examples/launchd/register.sh --uninstall` |
| Windows (elevated) | `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File 'C:\Program Files\Nodely Updater\examples\windows\register.ps1' -Uninstall` |

- The commands above leave files and local policy in place. To [uninstall a standard installation](docs/REFERENCE.md#uninstall-nodeup) with a verified installer newer than 0.5.8, run `bash ./check.sh --uninstall` or `.\check.ps1 -Uninstall` on Windows. The installer archives your profile, grant requests, delegate words, scripts and state. Keep those backups private.
- There is no command that turns telemetry off. See [telemetry](docs/USER-GUIDE.md#telemetry).
- To end B's authority as well, revoke the grant with one payment from your owner wallet: [renew, revoke or refund a grant](docs/USER-GUIDE.md#renew-revoke-or-refund-a-grant).

## Documentation

| Document | Read it when |
|---|---|
| [User guide](docs/USER-GUIDE.md) | You run a validator: install, grant, booking, telemetry, rollback, troubleshooting |
| [Reference](docs/REFERENCE.md) | You need a command, option, file path, exit code or the list of supported installations |
| [Governance](docs/GOVERNANCE.md) | You are an admin, the guardian or a release publisher, or you want to judge the governance |
| [Ubuntu / Debian](docs/install/ubuntu-debian.md) · [macOS](docs/install/macos.md) · [Windows FUNC](docs/install/windows-func.md) · [WSL](docs/install/wsl.md) | You install by hand |
| [Scheduling](docs/SCHEDULING.md) | You register, refresh or remove the five-minute job by hand |
| [Scenarios](docs/SCENARIOS.md) | You want to know what NodeUp does in a given situation |
| [Testing](docs/TESTING.md) | You want to see what was tested and where |
| [Audits](audits/) | You want the security reviews |

## Credits

Planned by Mythos 5.2.

Implemented by Astra 6.2 and Opus 5.5.

Audited by Mythos 5.2 and Carbon 4.

Tested on real hardware by Astra 6.2, Grok 4.7 and self-hosted DeepSeek 4.1 Flash and GLM 5.2.

## License

Nodely Updater is licensed under the GNU Affero General Public License, version 3 or, at your option, any later version (`AGPL-3.0-or-later`). [Full license text](LICENSE)
