# Nodely Updater: code audit

Audit date: 2026-12-04 (Europe/Warsaw). Audited commit: `65f3462` on `main`, in sync with `origin/main`.

## Verdict

The trust model is sound and the code fails closed. An update needs three independent things to agree: an on-chain approval by the release authority, an on-chain gate signed by the validator, and a local whitelist plus GitHub's own release record. I found no way for the contract, a mirror or a manifest to make a node install anything other than a newer official stable release.

The problems are in operations, not in authorization. Two of them can take validators offline and should be fixed before anyone schedules this on a real node:

1. **A node controlled through `goal` is killed right after a successful update** when the updater runs from the documented systemd timer (finding H1, reproduced).
2. **Every node scheduled with the systemd timer or the launchd template polls at exactly the top of the hour**, so validators with an open gate restart within the same few minutes (finding H2).

Below those sit seven medium findings (a Homebrew failure path that leaves the node stopped, an authorization predicate looser than the README states, an unattended-upgrade bypass on Debian, and others) and twelve low ones.

The code base is two days old (five commits, 2026-12-03 to 2026-12-04) and was ported from Python to Bash and PowerShell in one commit. Native macOS and Windows paths have never run against a real service. Treat everything outside Linux as experimental.

## Scope and method

Read in full: all 2,260 tracked lines (`updater.sh`, `updater.ps1`, `lib/`, `release.sh`, `contract/`, `release-sources.json`, `examples/`, `tests/`, the four documents).

Run on this workstation (Linux, Bash 5, jq 1.8.1, goal 5.1.0):

| Check | Result |
|---|---|
| `shellcheck -x updater.sh release.sh` | Clean |
| `bash tests/failures.sh` | Passed (1.0 s) |
| `bash tests/sources.sh` | Passed (0.3 s) |
| `bash tests/sources.sh --live` | Passed (1.4 s). The GitHub release record and the asset redirect host in the whitelist are valid today |
| `goal clerk compile` of both TEAL programs | SHA-256 of the bytecode equals the digests pinned in `lib/ledger.sh:33` and `lib/windows.ps1:246`, and the base64 fixture in `tests/windows-logic.ps1` |
| `systemd-analyze verify` on the example units | No output about these two units |
| Whitelisted filenames against the real 5.1.1 release | All 15 platform entries name assets that exist and carry a `digest` |

Not run: `tests/windows-logic.ps1` (no `pwsh` here), the container, VM and private-ledger suites (they need Docker, a KVM guest and the fixtures), and anything on macOS or Windows. Findings in those areas are from reading the code and are marked as such.

## What holds up

- **Authorization chain.** App ID, creator and both program hashes are pinned locally. Allowlist and gates are read within one ledger round and re-read immediately before the stop. Re-approving a digest changes the binding (it embeds the approval transaction ID), so old gates cannot be replayed.
- **Source policy.** Asset and signature URLs must equal whitelisted strings exactly. Redirects are followed by hand, once, only to the repository's own asset store, and the rejected hops are never requested (tested with a recording transport).
- **Content addressing.** Every cached file is re-hashed before use. A forged file preseeded under its own hash is refused because the official record does not list it (tested).
- **No downgrade.** The version must strictly increase and both the running and the target build must be on the stable channel.
- **Journal.** Each phase is written atomically before it starts. An interrupted file swap is rolled back from backups (tested), and a changed configuration blocks recovery (tested).
- **Small details done right.** The API token goes to curl on stdin, never on the command line. Daemons and package scripts do not inherit the lock descriptor (tested). `curl -q` and `--noproxy '*'` keep the local API call away from user configuration and proxies.

## Findings

| ID | Severity | Finding | Evidence |
|---|---|---|---|
| H1 | High | `goal`-controlled node is killed when the scheduled job exits | Reproduced (systemd); by documentation (launchd) |
| H2 | High | systemd and launchd nodes all poll at the same second | By reading |
| M1 | Medium | Homebrew: a failed upgrade leaves the node stopped | Reproduced with a harness |
| M2 | Medium | Never-registered participation keys count as authorization | Reproduced with a fixture |
| M3 | Medium | Debian: bundled unattended upgrades bypass the gate, and the usual fix is refused | Upstream package checked |
| M4 | Medium | After activation there is no way back, the health window is 120 s, and nobody is told | By reading |
| M5 | Medium | One hard-coded GitHub asset host, one unauthenticated API | Works today |
| M6 | Medium | macOS and native Windows are documented as supported but have never run on a real host | TESTING.md |
| M7 | Medium | The protocol is implemented twice and the copies already differ | By reading |
| L1–L12 | Low | See below | |

### H1. A `goal`-controlled node is killed when the scheduled job exits

`service_action` starts a standalone node with `goal node start` ([lib/install.sh:68](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/lib/install.sh#L68)). `goal` launches `algod` as a plain child process (upstream `nodecontrol/algodControl.go` uses `exec.Command` with no new session). The new `algod` therefore lives in the control group of `nodely-updater.service`. That unit is `Type=oneshot` with the default `KillMode=control-group`, so systemd terminates everything left in the group when the script exits.

The documents lead to this combination for a standalone archive install: the README matrix says to use `--controller goal`, and [SCHEDULING.md:18](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/SCHEDULING.md#L18) says to schedule it with the systemd unit ("set `User=` in the service to its owner").

Reproduced the mechanism here:

```text
systemd-run --user --wait -p Type=oneshot bash -c 'setsid sleep 600 & ...'
default KillMode:    child was KILLED when the oneshot unit finished
KillMode=process:    child SURVIVED
```

Effect: the update succeeds, the health check passes (it runs while the unit is still alive), the journal is cleared, the job exits 0, and `algod` is terminated seconds later. The next polls fail in `layout` because `algod.pid` no longer points at a live `algod`. The validator stays offline until someone starts it by hand. The same happens after a rollback, which also restarts through `goal`.

launchd has the same rule (it kills the job's process group on exit unless `AbandonProcessGroup` is set), so `Darwin:archive:goal` and `Darwin:brew:goal` are probably affected. Not verified on a Mac; the claim rests on launchd's documented behaviour and on one upstream source file.

The acceptance run for the `goal` controller called the script directly, not through the timer, which is why it did not show up.

Suggested change:

- Add `KillMode=process` to the example unit for `goal` installs and `AbandonProcessGroup` to the launchd template, and say so in SCHEDULING.md.
- Add a guard: when `controller` is `goal` and `INVOCATION_ID` is set, refuse to run unless the unit's `KillMode` is `process`.
- Add an end-to-end run that goes through the real timer unit, then checks that `algod` is still alive 30 s after the job has finished.

### H2. systemd and launchd nodes all poll at the same second

[examples/systemd/nodely-updater.timer](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/examples/systemd/nodely-updater.timer) uses `OnCalendar=hourly` with `AccuracySec=1s` and no random delay. The launchd template fires at minute 0. Every validator on those two schedulers that has opened a gate for a release therefore starts its poll in the same second. All of them hit the mirrors and GitHub at once, and the stops follow as soon as each host has downloaded and staged the release, which spreads them over a few minutes at most.

Native Windows is not affected: `register.ps1` anchors the hourly trigger at registration time plus one minute, so those hosts are already spread out. The WSL trigger is whatever the operator sets.

One node restarting is harmless. The risk grows with adoption: the share of online stake that uses this updater goes offline together for the length of stop, install and start. This is the one finding that can affect the network and not just the operator.

Suggested change:

- systemd: `RandomizedDelaySec=50min` and `FixedRandomDelay=true`, drop `AccuracySec=1s`.
- WSL: tell the operator to pick a random minute for the Task Scheduler trigger.
- launchd has no jitter. Have the install step write a random `Minute`, or add a `--splay SECONDS` option that sleeps a host-stable pseudo-random time before the stop.
- State in OPERATIONS.md that the release authority should not ask all validators to open gates for the same hour.

### M1. Homebrew: a failed upgrade leaves the node stopped

For DEB and RPM, `recover` detects "the previous package is intact" and restarts the old node ([lib/recovery.sh:56-66](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/lib/recovery.sh#L56-L66)). There is no such branch for Homebrew. If `brew upgrade` fails without changing the binary, or the formula re-check in `install_prepared` ([lib/install.sh:203](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/lib/install.sh#L203)) fails, the node has already been stopped and the journal says `package`. `recover` then expects the new hash, finds the old one and stops.

Reproduced with a harness that sources the libraries (adapter `brew`, phase `package`, binary unchanged):

```text
Stopped: incomplete installation; inspect package and journal
rc=1, journal left in place, no start requested
```

Every later `apply` ends the same way, so the validator is offline until an operator intervenes.

Suggested change: in `recover`, treat `brew` + phase `package` + old hash as "restart previous". Move the formula re-check ahead of `phase stopping`, so it cannot fail with the node down.

### M2. Never-registered participation keys count as authorization

The README says a host needs "a currently valid participation key for that account". The code checks only that the key's vote range covers the current round. When `effective-first-valid` and `effective-last-valid` are absent, it assumes the key is eligible ([lib/ledger.sh:41-42](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/lib/ledger.sh#L41-L42), [lib/windows.ps1:254-256](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/lib/windows.ps1#L254-L256)).

Upstream defines those fields as "When registered, this is the first/last round it may be used", and algod's own `IsActive` test requires `EffectiveLast != 0`. A key that was generated but never registered on chain has neither field. Fixture run through the updater's filter at round 100:

```text
<never-registered key>   true
<registered key>         true
```

Generating a participation key needs only the account's address, not its secret. So anyone with the node's admin token can install a key for any account that has an open gate and "borrow" that gate. A key left behind on a host the validator has moved away from keeps working the same way.

The impact is bounded: the only thing gained is an upgrade to a release that the authority has approved and that passes every local check. It is still the core authorization predicate, and it is weaker than documented.

This may be deliberate. Both implementations handle the missing fields explicitly, and the PowerShell test uses a key without them and asserts that its gate is honoured ([tests/windows-logic.ps1:76](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/tests/windows-logic.ps1#L76) and line 83). If it is deliberate, the README should say "a key whose vote range covers the current round, registered or not".

Suggested change, two levels:

- Require registration, mirroring upstream: `(."effective-last-valid"//0) >= $r and (."effective-first-valid"//0) <= $r`. This closes the borrowed-gate case. It breaks the PowerShell test above, which then needs a registered fixture. Check first how genesis-online keys appear on the private test network, because that suite depends on them.
- Also read `/v2/accounts/{addr}` and require `status == "Online"` and the on-chain vote key to equal the local key's. Only this closes the left-behind-key case for certain; I did not establish whether a node clears the effective range of an old key when the account registers a new key held elsewhere.

### M3. Debian: bundled unattended upgrades bypass the gate, and the usual fix is refused

The Algorand DEB ships `/etc/apt/apt.conf.d/51algorand-upgrades` as a conffile. It adds `Algorand:<channel>` to `Unattended-Upgrade::Allowed-Origins`. On Ubuntu, where unattended-upgrades is on by default, a node installed from the Algorand APT repository upgrades itself without consulting the contract.

README step 3 tells the operator to "exclude Algorand from unattended package upgrades" but does not say how. The obvious way, `apt-mark hold algorand`, makes the updater refuse with "algorand is held" ([lib/install.sh:169](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/lib/install.sh#L169)). The updater checks FUNC's own update mode ([lib/install.sh:52](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/lib/install.sh#L52)) but has no matching check for APT or dnf-automatic.

Suggested change:

- Detect the competing updater: refuse (or at least warn in `configure` and `check`) when `apt-config dump` lists an `Algorand:` origin for unattended upgrades and the package is not blacklisted.
- Document `Unattended-Upgrade::Package-Blacklist { "algorand"; };` as the required step. It keeps APT out without a hold.
- Consider accepting a hold as well, since that is what operators will reach for. `dpkg --install` itself ignores holds, but verify first: the `apt-get --simulate` preflight at [lib/install.sh:172](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/lib/install.sh#L172) may refuse a held package. Not tested.

### M4. After activation there is no way back, the health window is 120 s, and nobody is told

Once the new binary is installed, the updater never returns to the old one. That is a deliberate and defensible choice (OPERATIONS.md explains the ledger-migration risk). Three things around it are thin:

- **The window is fixed at 120 s** ([lib/recovery.sh:15](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/lib/recovery.sh#L15)). A release with a database migration, or a node that needs a few minutes to catch up, produces exit 1 and a "could not confirm post-upgrade sync" message for an upgrade that is in fact fine. It clears on the next hourly run.
- **The only signal is the exit code.** The example unit has no `OnFailure=`, and the README asks the operator to build monitoring for "consecutive nonzero exits".
- **Manual rollback is not documented.** For archive and FUNC installs the old binaries sit in `state_dir/work/backup`, but no document says how to put them back, and there is no command for it.

Suggested change: make the window configurable (`health_timeout`, default 600 s; the unit already allows 45 minutes). Ship an `OnFailure=` example. Add an explicit, operator-invoked `rollback` action for archive and FUNC installs that restores the backup set and restarts, and document when it is safe.

### M5. One hard-coded GitHub asset host, one unauthenticated API

`delivery_base` in [release-sources.json:9](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/release-sources.json#L9) names a single host, `release-assets.githubusercontent.com`. If GitHub changes it, every download fails on every node until each operator replaces the local policy file by hand. That is the price of a local-only policy, but it should be a known procedure and not a surprise.

The first use of each version also needs one unauthenticated call to `api.github.com` (60 requests per hour per source address). Hosts behind a shared address can be refused, and the poll then reports "official release record unavailable" until a later hour.

Suggested change: let `delivery_base` be a list. Run `tests/sources.sh --live` and the PowerShell live test on a daily schedule in CI, so a host change is noticed before validators do. Document the emergency procedure for redistributing the policy file. Report an HTTP 403 or 429 from the API as a rate limit, not as a generic failure.

### M6. macOS and native Windows are documented as supported but have never run on a real host

TESTING.md says so plainly: "Native service, file-lock, ACL, scheduling and Homebrew execution require the target hosts". The README installation matrix lists these rows next to the tested Linux ones without that caveat. Open questions that only a host can answer include:

- Whether `brew upgrade` leaves `algod` byte-identical to the tarball member. If Homebrew re-signs or relocates the binary, the hash check after install fails with the node stopped (see M1).
- Whether Windows PowerShell 5.1 on Server 2016 negotiates TLS 1.2 with GitHub. Nothing sets `ServicePointManager.SecurityProtocol`.
- H1 on launchd.

Suggested change: mark the macOS, Homebrew and native Windows rows "experimental, not host-tested" in the README until the acceptance list in TESTING.md has been run and recorded.

### M7. The protocol is implemented twice and the copies already differ

Gate evaluation, source policy, download rules and recovery exist once in Bash (about 650 lines) and once in PowerShell (about 540 lines). The pinned program hashes are written out in both. Small differences are already there:

- A successful rollback prints "Previous installation restored" in Bash and "Verified the installed daemon and advancing ledger" in PowerShell ([lib/recovery.sh:82](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/lib/recovery.sh#L82), [lib/windows.ps1:408](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/lib/windows.ps1#L408)).
- Bash refuses a symlinked cache entry; PowerShell does not check for a reparse point ([lib/install.sh:80](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/lib/install.sh#L80), [lib/windows.ps1:133-134](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/lib/windows.ps1#L133-L134)).
- Only PowerShell has an offline test for gate evaluation.

Suggested change: keep both, but drive them from shared test vectors. Put gate cases (expired, revoked, conflicting, unregistered key, malformed state) and source-policy cases in JSON fixtures that both suites load. Move the two program hashes into one file that both scripts read.

### Low findings

| ID | Finding | Suggested change |
|---|---|---|
| L1 | When run as root, the ownership and symlink check covers the state directory, binary directory, NodeKit and keyring, but not the script directory, `release-sources.json` or the configuration ([updater.sh:166](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/updater.sh#L166)). The whitelist is the file the README's main claim rests on. | Add `$root`, `$policy` and `$config` to the loop. |
| L2 | Several failures exit through `set -e` with no "Stopped:" line (for example [lib/install.sh:142](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/lib/install.sh#L142) and [:167](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/lib/install.sh#L167)). Lines written with `--log-file` or by launchd carry no timestamp. | `set -E` plus an `ERR` trap that prints the failing line. Prefix `log` and `die` with a UTC timestamp. |
| L3 | Each download has a fixed 300 s budget and no resume ([lib/sources.sh:51](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/lib/sources.sh#L51)). The 5.1.1 Linux tarball is 201 MiB and the macOS one 399 MiB, so a node needs about 5.6 and 11.2 Mbit/s sustained or it can never update. Partial files stay in the cache after a kill, and the cache is never pruned. | Use `--speed-limit`/`--speed-time` for stalls, a longer total, and `-C -` on a per-digest part file. Delete `.download.*` and unreferenced cache entries at the start of a poll. |
| L4 | The staging space check asks for 3× the compressed size plus 128 MiB ([updater.sh:199-200](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/updater.sh#L199-L200)). The peak computed from measured sizes for Linux 5.1.1 is about 1.2 GiB (413 MiB raw tar, 387 MiB extracted, up to 387 MiB backups) against 731 MiB required; for macOS about 2.2 GiB against 1.3 GiB. It fails before the stop, so it is safe, but the message will be a raw write error. | Require 6× the compressed size, or extract straight from the gzip stream and skip the raw tar. |
| L5 | A manifest entry that carries a signature makes every archive and FUNC host require a keyring ([lib/install.sh:157](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/lib/install.sh#L157)), so a publisher's choice can stop hosts that were configured without one. | Document it in OPERATIONS.md, or verify the signature only where a keyring is configured. |
| L6 | `release.sh` does not check its input against the official release record and does not verify the signature it is given. A wrong file is noticed only after the on-chain approval, when every host refuses it. The usage line omits `--signature`, `--signature-url`, `--formula` and `--extend`. | Call `official_record` in `release.sh`, accept `--keyring` and run `gpgv`, complete the usage text. |
| L7 | The start-up check covers `jq curl openssl tar` only ([updater.sh:18](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/updater.sh#L18)). A missing `flock` is reported as "another poll is running". The jq 1.6 and curl 7.55 minimums are not checked. | Check `gzip`, `flock`/`shlock`, `lsof` and `gpgv` where needed, and the two versions. |
| L8 | Recovery from an interrupted swap decides "node restarted" with `kill -0` on the PID file ([lib/recovery.sh:52](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/lib/recovery.sh#L52)). A reused PID gives a false stop; a process owned by another user is read as "not running". | Use the `process_path` and `-ef` test that `start_if_needed` already uses. |
| L9 | Windows only: a hand-written tar reader ([lib/windows.ps1:292-339](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/lib/windows.ps1#L292-L339)) where `tar.exe` ships with Windows 10 1803 and Server 2019; `.bak` and `.part` files can stay in the binary directory after a crash. | Use `tar.exe` where present, or note in a comment why not. Sweep leftovers at start. |
| L10 | Tests: negative scenarios pass on any "Stopped:" text ([tests/failures.sh:19](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/tests/failures.sh#L19)); I ran each and all currently fail for the right reason, but a regression would not be caught. No offline Bash tests for `decision`, `layout`, `stage_archive`, `trusted_path`, `configure` or package-phase recovery. No CI and no single test entry point. | Assert the exact message per scenario. Add the shared vectors from M7. Add a workflow that runs shellcheck, both offline suites, the TEAL compile-and-compare and the PowerShell suite. |
| L11 | Repository: no LICENSE file on a GitHub remote. No version, tag or checksum for the updater itself, and no documented way to verify or upgrade a copy on a node. The Python entries in `.gitignore`, and the untracked `.ruff_cache/` and `tests/__pycache__/` directories, are leftovers of the removed Python version. The repository is not in the `_projects` registry. Two jq patterns end in `$`, which also matches before a trailing newline; harmless here because the values are compared exactly afterwards. | Add a licence. Add `updater.sh version` and signed, tagged releases with a checksum list. Remove the leftovers. Register the repository. Use `\\z`. |
| L12 | Contract, to decide before the first production deployment because the code and schema are immutable: (a) an opt-in call that also carries `gate` arguments is accepted and the arguments are silently ignored ([contract/approval.teal:10-13](https://github.com/AlgoNode/nodely-updater/blob/65f346270da3f014a01247b95fe39921be72fe8b/contract/approval.teal#L10-L13)); (b) 32 global slots, with one slot per distinct daemon digest and four or more digests per release, last four to eight releases before entries must be removed; the protocol maximum is 64; (c) nothing is logged, so monitoring has to read state deltas. | Handle opt-in plus gate in one call or reject opt-in with arguments. Create with 64 byte slices. Consider a `log` per approve, remove, gate and cancel. |

## Suggested order of work

**Before any real node is scheduled**

1. H1: `KillMode=process`, `AbandonProcessGroup`, the guard, and a test through the real timer.
2. H2: jitter in the systemd timer and the launchd template.
3. M1: restart-previous path for Homebrew, formula re-check before the stop.
4. M2: require a registered key.
5. M3: detect the Algorand unattended-upgrade origin; document the blacklist route.
6. M6: mark untested platforms as experimental in the README.

**Before the contract is deployed on a public network**

7. L12: the three contract decisions. They cannot be changed afterwards without a new app ID and a new pin on every node.

**Next**

8. M4: configurable health window, failure notification, explicit rollback action.
9. M5: delivery host list, daily live canary in CI.
10. L10 and M7: CI, exact assertions, shared test vectors.
11. L1, L2, L3, L4: path checks, diagnostics, download robustness, space check.

**Later**

12. L5 to L9 and L11.

A feature worth adding once the above is done: a read-only `status` action that lists what the authority has approved for this platform, whether a gate is open and until which round, and prints the exact `goal app call` line for the validator. Today the validator has to find the right digest and base64-encode it by hand.

## Appendix: measurements

Release 5.1.1, measured by streaming the official assets on 2026-12-04:

| Asset | Compressed | Uncompressed tar | Allowlisted `bin/` members | Largest member |
|---|---|---|---|---|
| `node_stable_linux-amd64_5.1.1.tar.gz` | 201 MiB | 413 MiB | 387 MiB | `algod`, 85 MiB |
| `node_stable_darwin-universal_5.1.1.tar.gz` | 399 MiB | 797 MiB | 748 MiB | `algod`, 167 MiB |

Both are inside the hard limits in the code (512 MiB download, 1.5 GiB raw tar, 384 MiB per member). The macOS download is at 78% of its limit.

The three `node_stable_darwin-*` assets of 5.1.1 have the same digest, so they are one file under three names.
