# B112 macOS retest with v0.5.11, 2026-12-13

Host: rented Apple silicon Mac (Scaleway M2-M `hetzmac-mac`), macOS 26.7.3 (25G342), arm64, Homebrew algod 5.1.1.
Release under test: signed GitHub release **v0.5.11**, downloaded on the Mac from
`github.com/AlgoNode/nodely-updater/releases/download/v0.5.11/`. Times are UTC (Warsaw = UTC+1).

Verdict: **PASS**. The job v0.5.11 writes has exactly eight arguments, and launchd ran it on schedule with no
`Command failed` lines. The v0.5.10 method still yields nine arguments on this macOS (control).

## Release verification

- Archive SHA-256 on the Mac: `83688b2536f836f8111366512962ec128e5c55d1f3235193863377d2b72b88cc`. It matches the
  pinned digest and the `SHA256SUMS` line (`shasum -a 256 -c SHA256SUMS`: OK).
- `SHA256SUMS.asc` was checked in a clean GnuPG home holding only the public key block from the repo checkout
  (`install-macos.sh` on main at the v0.5.11 commit). Imported fingerprint `B13C12D9898E128C1136B022931AB1B112491E63`.
  `VALIDSIG B13C12D9898E128C1136B022931AB1B112491E63 2026-12-13`.
- v0.5.10 was checked the same way: archive `ade232ce…288b60` OK, `VALIDSIG B13C…1E63 2026-12-12`.
- The installer verified it again on its own: `🔏 Signature verified for B13C12D9898E128C1136B022931AB1B112491E63`,
  `✅ NodeUp 0.5.11 downloaded and verified`.

## Path used

This is the validator path: `install-macos.sh` → `register_job` → `examples/launchd/register.sh`.

- **Node:** Homebrew algod 5.1.1 on a fresh private `goal network`. One online wallet (50 %) is hosted on the node,
  plus one offline wallet (50 %). `LastPartKeyRound` is 500000. A single 100 % wallet would exceed 2^53 µAlgo and is
  refused with "invalid participating balance".
- **Contracts:** deployed from the v0.5.11 archive's `contract/` with the B051 driver logic: registry 1001, Réti
  stub 1003, gate 1005.
- **Installer:** v0.5.11 `install-macos.sh --app-id 1005 --creator <owner> --mirror https://fixture.invalid
  --delegate ed25519 --version 0.5.11 --archive-sha256 83688b… --telemetry off --yes`. It finished with rc 0:
  - adapter brew / controller goal, job runs as `m1`
  - Nodely telemetry left disabled
  - delegated authority live; the 25-word file existed and only its word count was read
  - `✅ Job org.nodely.updater installed; log /Users/m1/nodely-updater.log`
- **Escrow funding:** the delegate escrow must be paid by the node's participating account. Funding from the gate
  creator was refused with "Funded escrow has no matching payment in the proof window".
- **Cost:** 0 ALGO; no testnet or mainnet funds used.

## Check 1: ProgramArguments (PASS)

The code intends eight arguments: `/bin/bash`, `$install_dir/updater.sh`, `apply`, `$config_file`, `--splay`,
`290`, `--log-file`, `$log_file`. For a non-root job, `$log_file` is `$job_home/nodely-updater.log`
(`install-macos.sh` `register_job`, `lib/scheduler-files.sh` `launchd_set_log`).

The live `/Library/LaunchDaemons/org.nodely.updater.plist`, the managed
`/Library/Application Support/Nodely Updater/scheduler/base.plist` and the installer's `prepared.plist` were all
identical:

```
$ sudo /usr/libexec/PlistBuddy -c 'Print :ProgramArguments' /Library/LaunchDaemons/org.nodely.updater.plist
Array {
    /bin/bash
    /opt/nodely-updater/updater.sh
    apply
    /etc/nodely-updater/node.json
    --splay
    290
    --log-file
    /Users/m1/nodely-updater.log
}
count=8                      (plutil -extract ProgramArguments raw)
Print: Entry, ":ProgramArguments:8", Does Not Exist   (rc=1)
```

What launchd loaded (`launchctl print system/org.nodely.updater`):

```
	arguments = {
		/bin/bash
		/opt/nodely-updater/updater.sh
		apply
		/etc/nodely-updater/node.json
		--splay
		290
		--log-file
		/Users/m1/nodely-updater.log
	}
```

## Check 2: scheduled runs (PASS)

The job was bootstrapped at 13:51:38 (RunAtLoad). It was observed until 14:13:15.

`/Users/m1/nodely-updater.log`, complete:

```
2026-12-13T13:55:19Z Telemetry: disabled · instance configuration
2026-12-13T13:55:19Z Automatic upgrades: manual
2026-12-13T13:55:19Z No currently authorized release
2026-12-13T14:03:41Z Telemetry: disabled · instance configuration
2026-12-13T14:03:42Z Automatic upgrades: manual
2026-12-13T14:03:42Z No currently authorized release
2026-12-13T14:08:40Z Telemetry: disabled · instance configuration
2026-12-13T14:08:41Z Automatic upgrades: manual
2026-12-13T14:08:41Z No currently authorized release
```

- **13:55:19:** the RunAtLoad run, logged after its splay. The 13:55 calendar tick fell inside that run and did
  not start another one: at 13:56:59 launchd still showed `runs = 1`, `last exit code = 0`.
- Each log entry comes 220–221 s after its trigger: bootstrap 13:51:38 → 13:55:19, tick 14:00:00 → 14:03:41,
  tick 14:05:00 → 14:08:40. That constant offset ties the second and third entries to the calendar ticks.
- **14:03:41 and 14:08:40:** two scheduled runs, from the 14:00 and 14:05 calendar ticks, each logged after its
  splay. At 14:06:44 launchd showed `runs = 3`.
- **14:13:15:** `runs = 4` (the 14:10 tick was in its splay), `last exit code = 0`, spawn type daemon.
- `grep -c 'Command failed' ~/nodely-updater.log` → **0**. The log has no other errors.
- `/var/lib/nodely-updater/last-poll.json` →
  `{"time":1797170920,"outcome":"succeeded","phase":"authorization","running_binary_only":false}` (14:08:40).

"No currently authorized release" is expected: gate 1005 on the private ledger has no approved release.

## Check 3: control with v0.5.10 (PASS, shows the bug)

The v0.5.10 `install-macos.sh` line 599 was run on a copy of the v0.5.10 template, with the same profile path:
`plutil -replace ProgramArguments.7 -string "$log_file" "$tmp/job.plist"`. The template is byte-identical to
v0.5.11's.

```
rc=0
Array {
    /bin/bash
    /opt/nodely-updater/updater.sh
    apply
    /etc/nodely-updater/node.json
    --splay
    290
    --log-file
    /Users/m1/nodely-updater.log
    /var/log/nodely-updater.log
}
count=9
```

The v0.5.11 method (`PlistBuddy Set :ProgramArguments:7`) on the same template gave `count=8`.

This control works at the plist level only. A full v0.5.10 install was not repeated; the 2026-12-12 record shows
its effect (`last exit code = 2`, no log).

## Side observation

`install-macos.sh --uninstall` from v0.5.11 ran with a plain sudo PATH on this Homebrew Mac. It verified the
release and moved the scripts, profile and state aside. This covers the v0.5.9 uninstall defects fixed in PR #9.
The first try was refused while a poll was in its splay ("retry after the current apply finishes"); the second
passed.

## Cleanup

- **NodeUp:**
  - removed with `--uninstall`; its `.removed-*` archives were then deleted
  - the launchd job is gone (`launchctl print` fails)
  - `/Library/LaunchDaemons` is back to the four Scaleway/MacPorts plists
  - the sudoers rule is gone (`/etc/sudoers.d` holds only `99-m1`)
  - `/Library/Application Support/Nodely Updater` was removed. It already held a stale `prepared.plist` from
    2026-12-12 before this run.
  - `~/nodely-updater.log` was removed
- **Ledger and test files:** the private ledger (`~/tn`, algod and kmd stopped) and the driver, releases, keyring
  and logs (`~/b112`, `~/b051-install-*.log`, `~/reti*.teal`) were removed.
- **Homebrew:**
  - `algorand`, `gnupg` and their dependencies were uninstalled; `brew autoremove`, untap
    `algorandfoundation/node`, cache cleared
  - `brew list` and `brew tap` are empty, as at the start
  - Homebrew itself and the server are kept
- **Not removed:** older leftovers from 2026-12-09 sessions remain in `/private/tmp`: 16 `nodeup-gpg.*` root-owned
  directories, plus `funcinst`, `g1`, `gpgshort`, `mini.*`, `dg.*` and `tp.*`. None were created by this run.
  - Sixteen `gpg-agent --homedir /private/tmp/nodeup-gpg.*` daemons from those sessions are still running.
  - Homebrew config residue in `/opt/homebrew/etc` and `/opt/homebrew/var` dates from 2026-12-08, as does
    `~/.homebrew`.
