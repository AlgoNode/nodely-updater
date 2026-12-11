# Node upgrade decision matrix

This page lists what one poll does in every situation the updater knows about. It is a reference for reviewers, contributors and curious validators. For day-to-day use, read the [user guide](USER-GUIDE.md).

## How to read this

- A validator authorizes an exact release from another machine. The node acts on it at its next poll.
- Pick the column for the node's **sync state at the start of the poll** and its **configured mode**. A healthy node uses its local ledger in either mode, so those two cases share one column.
- Follow every row that applies. The rows are grouped by topic and are only roughly in the order the poll checks them.
- An existing journal or an explicit rollback takes its own path (the "Journal recovery" and "Operator rollback" rows) before any new authorization is looked at.

| Term | Meaning |
|---|---|
| Sync impaired | The local API answers, but reports an unsupported consensus round, round zero, an active catchup or catchpoint, at least 120 seconds since the last round, or a latest block header more than 120 seconds old. |
| Standard mode | The default. A sync-impaired node refuses every new upgrade. |
| Mainnet recovery mode | Opt-in for mainnet nodes (`"mainnet_recovery": true` in the [profile](REFERENCE.md#profile-nodejson)). When the node is sync impaired, the ledger decision is read from the two RPCs instead of the local ledger. |
| RPCs | The two mainnet sources in the installed whitelist ([release-sources.json](../release-sources.json)): Nodely and dRPC. |
| Decision round | The local round for a healthy node. In recovery, the fresh common round that both RPCs verify. |
| Local participation-key inventory | The list of participation keys on this node. It is read from the local node in every column. |
| Continue | The next check still applies. |
| Skip account | This validator account contributes no authorization. Another eligible validator on the same host can still authorize. |
| No change | The poll succeeds and installs nothing. |
| Refuse | The poll ends with an error. |
| Refuse before stop | The poll ends with an error before the running node is stopped. |
| — (dash) | Not reached: in standard mode a new upgrade already stopped at the sync check. |
| Same | Same outcome as the nearest column to the left that is not a dash (in practice the Healthy column). |

## Order of the checks

```mermaid
flowchart TD
    poll["Poll (every five minutes)"] --> host["Host and configuration"]
    host --> journal{"Journal or rollback in progress?"}
    journal -- yes --> recover["Journal recovery or rollback"]
    recover --> health
    journal -- no --> identity["Local identity and endpoint"]
    identity --> ledger["Ledger selection (local or RPCs)"]
    ledger --> part["Participation keys per account"]
    part --> gov["Governance: approval and pause"]
    gov --> grant["Grant and booking"]
    grant --> release["Release: platform, version, digest, proposal"]
    release --> delivery["Delivery from permitted sources"]
    delivery --> signing["Signature check"]
    signing --> window["Start window (more than 5 minutes away: keep the verified download and wait)"]
    window --> preflight["Install preflight"]
    preflight --> final["Final check of the authorization"]
    final --> apply["Apply: stop, install, start"]
    apply --> health["Local health"]
    health --> done(["Upgrade verified, journal cleared"])
```

- In general, a failed host, identity, ledger or release check refuses the poll.
- A failed participation, grant or booking check skips that account. With no account left, the result is *No change*.
- Every check up to the final check runs while the old node keeps running.

## Decision table

| Decision point | Observed state | Healthy · either mode | Sync impaired · standard | Sync impaired · mainnet recovery |
|---|---|---|---|---|
| Poll | Host asleep, scheduler disabled, or job never starts | No poll | No poll | No poll |
| Poll | Another updater holds the lock | No second install | No second install | No second install |
| Poll | Windows task wakes a stopped WSL distro; configured daemon and listener become ready | Evaluate fresh local state | Apply sync check | Apply sync check, then use RPCs if needed |
| Host | Unsupported installation/controller, unsafe permissions or state directory, or missing prerequisite | Refuse | Refuse | Refuse |
| Configuration | Recovery explicitly enabled with a different genesis or invalid endpoint policy | Refuse if enabled | Setting inapplicable | Refuse |
| Journal | Interrupted operation already recorded | Follow journal rows below | Follow journal rows below | Follow journal rows below |
| Local identity | Fresh poll finds the daemon stopped or cannot verify its process, service, API listener, token, build or configured genesis | Refuse | Refuse | Refuse |
| Local endpoint | Port changed, discovery enabled, new listener belongs to configured daemon | Follow new port | Follow new port to sync check | Follow new port to sync check |
| Local endpoint | Pinned port changed, ownership changed, or configured FUNC owns a shared/adopted installation | Refuse | Refuse | Refuse |
| Ledger selection | Local status and header are valid for the sync state in this column | Use local ledger | **Refuse** | Read both RPCs |
| Ledger selection | Required local status/header read fails, is malformed, or header is over 30 seconds in the future | Refuse | Refuse | Refuse |
| Local inventory | Cannot read or validate the required local participation-key inventory | Refuse | — | Refuse |
| RPCs | Both serve configured genesis, a fresh common round at least as high as the local round, and the same block hash | Use local ledger | — | Use common round |
| RPCs | Either unavailable, wrong network, stale, catching up, behind the node, or returns invalid data | Use local ledger | — | Refuse |
| Snapshot | Decision reads cross a round boundary, or the two RPC rounds differ | Retry local snapshot; refuse if exhausted | — | Retry paired snapshot; refuse if exhausted |
| RPCs | Same round, different block hash, registration, or active authorization (account, digest, binding or expiry) | Use local ledger | — | Refuse |
| Contract | Wrong application ID or creator, or invalid required state | Refuse | — | Refuse |
| Contract | Approval program is a legacy pin (v0.5.0 to v0.5.2, fixed-reserve calendar; the testnet gate) with the pinned clear program | Continue with that program's rules; no upgrade state is read | — | Same |
| Contract | Legacy pin with another clear program | Refuse (`unrecognized contract`) | — | Refuse |
| Contract | Any other approval program (the current pin or one installed by an upgrade) whose `format` is a number this NodeUp knows (2) | Continue with the current rules | — | Same |
| Contract | Any other approval program with `format` missing, not an integer, or unknown, including 1 (the never-deployed upgradable gate without release tiers) | Refuse before any other state is read (`unrecognized contract`; Windows `Unrecognized application code`) | — | Refuse |
| Contract | Format path; the gate's delegation registry names another gate, or none | Refuse (`delegation registry is bound to another gate`) | — | Refuse |
| Contract | Format path; the gate's delegation registry has `format` missing or unknown | Refuse (`unrecognized delegation registry program`) | — | Refuse |
| Contract | Format path; a gate, registry or give-up decision is pending under the current epoch, not lapsed, not given up, and (registry) not yet executed | Continue; print one line per decision; on `apply` send `UpgradePending` once and write `pending_upgrades` | — | Same |
| Contract | Format path; a pending decision is malformed | Refuse (`invalid pending upgrade`) | — | Refuse |
| RPCs | Same round, different gate program or different pending contract upgrades | Use local ledger | — | Refuse |
| Participation | No local key for this account, even though it has a current on-chain booking | Skip account | — | Skip account |
| Participation | Account online; both registered public keys match one in-range local record | Count its booking | — | Count its booking |
| Participation | Account suspended and offline; ledger retains the matching, in-range vote and selection keys | Count its booking | — | Count its booking |
| Participation | Registration cleared after going offline, or locally generated key never registered | Skip account | — | Skip account |
| Participation | Old key left behind after rotation; only vote or selection key matches, or the two matches belong to different local records | Skip account | — | Skip account |
| Participation | Duplicate or overlapping local keys, including an old key; one record matches the complete current pair and is in range | Count account once | — | Count account once |
| Participation | Decision round is before the first or after the last local voting, on-chain voting, or reported effective round | Skip account | — | Skip account at common round |
| Participation | Key was valid at the stalled node’s last round but expired before the common round | Evaluate at current local round | — | **Skip account** |
| Participation | Decision round equals the first or last valid round of a key; all other applicable intervals cover that round | Count its booking | — | Count its booking |
| Participation | Local effective bounds absent; registered pair matches and both voting intervals cover the decision round | Count its booking | — | Count its booking |
| Participation | Same registered key copied to two hosts, valid on both | Both can count its booking | — | Both can count its booking |
| Governance | Fewer than a majority of the current admin seats (2 of 3, 3 of 5, 4 of 7, 5 of 9, 6 of 11) voted for that approval, plus one per reject with five or more seats (current program) | No new approval | — | No new approval |
| Governance | Another seat holds the release digest (current program) | No new approval until the hold ends; an approval already in place still counts | — | Same |
| Governance | Seats abstain, check in or attest; a seat or automated attester proposes a release | No change | — | No change |
| Governance | Next gate: an automated attester vouches; a seat or attester raises a concern; a seat holds; a seat proposes a binary-only release; the majority removes a release or changes the attesters | No change by itself. Changes what an early booking may install (Release tier rows) | — | Same |
| Governance | Next gate: the delegate sets, lowers or clears the automatic level, or declines a binary | A lower level, level 0 or a decline deletes a pending automatic booking it no longer covers: no booking for this node | — | Same |
| Governance | Admins vote to approve a daemon digest that the manifest's proposal does not list (current program) | Contract refuses the vote (`release not proposed`); no new approval | — | Same |
| Governance | Guardian or one current admin pauses, including during staging before the final check | No new install | — | No new install |
| Governance | Majority resumes, but validator consent comes from an earlier generation | Skip account | — | Skip account |
| Governance | Signed booking arrives after its release approval or resume transaction changed | Reject booking transaction | — | Reject booking transaction |
| Governance | Recovery sources disagree on the pause generation | Use local ledger | — | Refuse |
| Validator booking | A native F1 delegate signs a booking under live grants for all matched parents | Count its booking | — | Count its booking |
| Validator booking | Missing, expired or revoked grant, missing booking, or canceled booking | Skip account | — | Skip account |
| Validator booking | Exact approval selected; booking unexpired or decision round equals its expiry | Count authorization | — | Count authorization |
| Validator booking | Decision round exceeds booking expiry, even though key is still valid | Skip account | — | Skip account |
| Booking submission | Validator’s transaction is unconfirmed or rejected (for example, expiry at submission is not 1–60,000 rounds ahead, or target is unapproved) | Use existing confirmed booking, if any | — | Use existing confirmed booking, if any |
| Release authority | Release has no current approval, was withdrawn, or was reapproved and the booking still names the previous approval | Skip account | — | Skip account |
| Release authority | Same daemon digest reapproved; delegate makes a fresh booking bound to that approval transaction and manifest | Count new authorization | — | Count new authorization |
| Booking data | Eligible account has malformed booking values or an ambiguous account response | Refuse | — | Refuse |
| Shared node | Zero eligible accounts with a current booking, including a node whose validators never subscribed | **No change** | — | **No change** |
| Shared node | Only some of the participating accounts grant authority over the complete membership | Keep node running | — | Keep node running |
| Shared node | All participating parents grant the same delegate authority over this membership and its booking selects an approved release | Evaluate booking | — | Evaluate agreed booking |
| Command | `configure` passes layout and decision checks, with or without a current booking | Emit configuration | — | Emit configuration |
| Installed digest | `check` or `apply` finds the authorized daemon digest already installed | No change | — | No change |
| Booking | Native or Réti node below the governed small threshold; the delegate holds a live grant from each matched parent (native) or from the current Réti validator owner (Réti) | Stage for its booked UTC window | — | Same after RPC agreement |
| Booking | Native or Réti node at or above the governed threshold; the delegate holds a live grant from each matched parent (native) or from the current Réti validator owner (Réti); signed membership covers all local participants and live weight fits | Stage for its booked window | — | Same after RPC agreement |
| Booking | Missing delegation at consent, requested UTC hour full, more than 24h ahead, or node above 10% | Contract rejects the new request | — | Same contract rule |
| Booking | Live stake exceeds allowance or large-node membership differs | Skip grant | — | Skip grant |
| Réti | Current registry owner granted authority to the signer, and node assignment and local pools match | Evaluate booking | — | Evaluate agreed booking |
| Réti | Manager without an owner grant, transferred ownership, changed pool assignment, or mismatched local pools | No usable grant | — | No usable grant |
| Start window | Future start more than five minutes away | Cache verified release and wait for next poll | — | Same |
| Start window | Either ledger time or host time is outside the individual start window at final check | Keep daemon running | — | Same |
| Start window | Booked start missed | Delegate (B) must book again | — | Same |
| Release | Newer stable target, correct platform/architecture/adapter, manifest and daemon digest match | Stage release | — | Stage release |
| Release | Missing platform, wrong digest or channel, downgrade, or same version with different bytes | Refuse before stop | — | Refuse before stop |
| Release proposal | Gate runs the current program; the manifest's proposal lists the booked daemon digest and its version equals this platform's manifest entry | Continue | — | Continue |
| Release proposal | Gate runs the current program; proposal missing, of the wrong length, not listing the booked digest, or naming another version | Refuse before stop (`release proposal mismatch`). `check` stops the same way. The preview stops on a missing, malformed or unlisted proposal; on another version only where it has the manifest (Bash with a cached manifest, never on Windows) | — | Refuse before stop |
| Release proposal | Gate runs an older pinned program (the testnet gate runs 0.5.2) | No proposal check | — | Same |
| Release tier | Next gate. Normal booking (kind 0) of a release without the binary-only flag, or automatic booking (kind 3) of any approved release | Continue | — | Continue |
| Release tier | Normal booking (kind 0) of a binary-only release | Skip account (`Booking skipped: binary-only release booked without acknowledgement.`) | — | Same |
| Release tier | Acknowledged booking (kind 2) of a binary-only release, on Linux or macOS with `gpgv` and the pinned keyring | Continue; pinned signature required before staging | — | Same |
| Release tier | Acknowledged booking (kind 2) of a release that is not binary-only | Skip account | — | Same |
| Release tier | Binary-only release on Windows | Refuse before download (`Binary-only releases: not verifiable here ...; waiting for the public build`) | — | Same |
| Release tier | Binary-only release on a host without `gpgv` or the pinned keyring | Refuse before download (`binary-only release needs gpgv and the pinned Algorand keyring (...)`) | — | Same |
| Release tier | Binary-only or signed early release in a root job whose only `gpgv` is not root-owned (macOS FUNC with Homebrew `gpgv`) | Refuse before download (`... needs gpgv and the pinned Algorand keyring (gpgv is not root-owned; ...)`) | — | Same |
| Release tier | Early booking on a platform Algorand signs (Linux, the macOS universal archive), manifest entry without a signature | Refuse (`early release needs an Algorand signature`) | — | Same |
| Release tier | Early booking (kind 1); early record open: no marks, current attester generation, enough vouches, same manifest | Continue; GitHub release record required, pinned signature when the entry is signed | — | Continue when both RPCs agree on the early record |
| Release tier | Early booking; record blocked, new generation, threshold raised or set to 0, or vouches below it | Skip account (`Booking skipped: the early release is closed (REASON).`, REASON `blocked`, `new attester set`, `the early path is off`, `too few vouches`, `the attesters vouched for another manifest` or `no early record`) | — | Same |
| Release tier | Any skipped booking that is not automatic, of this pause cycle, window and expiry not passed (also one skipped for stake above its share, other accounts or a revoked grant) | Skip account. The report adds `Your KIND booking cannot install and holds the automatic slot until ...`: the gate refuses automatic bookings for this validator meanwhile (`manual booking pending`) | — | Same |
| Release tier | Booking whose window has ended (any kind) | Dropped without a message | — | Same |
| Release tier | Level 1 or higher set for another platform bit, or a level grant that expires within 34,000 rounds or is not live | Continue; the report warns (`Automatic upgrades: level set for platform bit N, not this host's bit M; run set-level here`, `Automatic upgrades: refused, the level's grants expire before round R; renew them and run set-level`). `releases` shows `automatic no (...)` | — | Same |
| Release tier | Early booking; majority then approved the same manifest without the binary-only flag | Continue | — | Same |
| Release tier | Early booking; majority approved another manifest of that binary | Skip account (`Booking skipped: the majority approved another manifest of this early release.`) | — | Same |
| Release tier | Booking kind above 3 | Refuse (`malformed booking`) | — | Same |
| Release tier | RPCs disagree on the early record or the level record | Use local ledger | — | Refuse (`... disagree on validator authorization at round N`, `... disagree on the level record at round N`) |
| Same version | RPCs disagree on the early record of the running build | Use local ledger | — | Refuse (`mainnet recovery endpoints disagree on the running build's early record at round N`) |
| Same version | Running build installed by NodeUp as binary-only and marked binary-only on-chain; booked release of the same version without the binary-only flag; normal or automatic booking; archive or FUNC install | Stage release | — | Same |
| Same version | As above on DEB, RPM or Homebrew | Refuse before stop (`same-version replacement needs a newer package version`) | — | Same |
| Same version | Any other release of the running version (no receipt, a public build, the new release binary-only, an early or acknowledged booking) | Refuse before stop (`release mismatch or downgrade`) | — | Same |
| Native Windows FUNC | GalaxyPay stable release reports `dev`; installed build provenance and exact candidate digest/build verify | Continue | — | Continue |
| Delivery | Primary unavailable or cache partial/corrupt; another permitted source or retry yields verified bytes and provenance | Continue | — | Continue |
| Delivery | All required bytes and verifiable release provenance available from permitted cache/source paths | Continue | — | Continue; RPC agreement still required |
| Delivery | Origin or redirect violates whitelist, provenance missing, or no permitted source yields verified bytes | Refuse before stop | — | Refuse before stop |
| Signing | DEB/RPM signer missing locally; configured, cached or whitelisted vendor key verifies the package, including RPM’s embedded signature | Continue | — | Continue |
| Signing | Required signature/key unavailable, expired, revoked or invalid; or supplied signature fails verification | Refuse before stop | — | Refuse before stop |
| Signing | Archive/FUNC has no signature and local policy permits unsigned artifacts; required source and digest checks pass | Continue | — | Continue |
| Install preflight | Unsafe archive member, insufficient space, DEB hold/dirty state/unexpected package changes, failing RPM transaction, or unverified Homebrew recipe | Refuse before stop | — | Refuse before stop |
| Command | `check` successfully stages and verifies a new release | Ready; daemon stays up | — | Ready; daemon stays up |
| Final check | During staging, cancellation, expiry, rotation, withdrawal, or disagreement removes authorization for the selected digest and binding; or installation identity changes | Refuse before stop | — | Refuse before stop |
| Final check | Effective booking set changes during staging, including a co-hosted signer dropping out | Refuse this attempt and reevaluate at the next poll | — | Same |
| Final check | The gate's or its registry's approval program or `format` changes during staging (a contract upgrade ran) | Refuse before stop (`gate program changed during this pass; the next pass starts fresh`) | — | Same |
| Apply | Verified new release; final checks pass, install succeeds and local health passes | **Upgrade verified** | — | **Upgrade verified** |
| Journal recovery | `check` encounters an existing journal | Refuse; use `apply` | Refuse; use `apply` | Refuse; use `apply` |
| Journal recovery | `apply` finds stopping phase with original digest, or a recoverable partial archive/FUNC swap with daemon stopped, or a host reboot during the swap (the restarted old or target daemon is stopped first) | Recover original; verify locally | Same | Same |
| Journal recovery | Interrupted package install; previous installation is verified intact, or exact target package and binary are installed | Start verified version; verify locally | Same | Same |
| Journal recovery | Booking expires or the admin majority withdraws the approval after shutdown has begun | Finish or recover recorded operation | Same | Same |
| Journal recovery | Starting phase with expected target digest, including after process interruption or reboot | Start if needed; verify locally | Same | Same |
| Journal recovery | Journal/config mismatch, unexpected installed hash, inconsistent package database, or daemon running again during a partial swap without a host reboot | Refuse; retain journal | Same | Same |
| Final health | Expected digest, running build and genesis; two fresh, advancing local rounds above the pre-stop local round | Clear journal | Clear journal on recovery | Clear journal |
| Final health | Start fails, digest/build/genesis differs, or local ledger cannot demonstrate fresh progress within health window | Retain journal | Retain journal on recovery | Retain journal even if RPCs are healthy |
| Operator rollback | Explicit archive/FUNC rollback with matching config, verified backups and compatible previous build | Restore previous; verify locally | Same | Same |
| Operator rollback | Package-managed install, missing backup, or mismatched configuration or backup digest | Refuse rollback | Same | Same |
| Operator rollback | Restoration interrupted with a rollback journal | Resume rollback on `apply` or `rollback` | Same | Same |
| Operator rollback | Previous binaries restored but incompatible with the current ledger or participation database | Health fails; retain journal | Same | Same |

For example, a node stalled at round 100 with key expiry 105, booking expiry 150, and both RPCs at round 110 gets **No change** in recovery mode if that is its only validator. The booking is still valid, but that account’s key has expired. If another validator on the host has a matching registered key through round 120 and a current booking for the release, the same poll can proceed. In standard mode the sync check refuses either poll.

An ordinary new installation requires every applicable check through final health. Public recovery changes where the ledger decision is read. It still requires a working local API, local participation inventory and local post-install progress. A journal resumes the recorded transaction, and operator rollback uses the recorded backup. Neither starts a new remotely authorized upgrade.

- Maintain this table with changes to the decision rules.
- The shared vectors exercise authorization: [Shared authorization cases](../tests/fixtures/gates.json).
- The platform suites cover source verification, installation and recovery: [Bash decisions](../lib/ledger.sh) · [Windows decisions and recovery](../lib/windows.ps1) · [Package and archive recovery](../lib/recovery.sh).
- Host acceptance results are recorded separately: [Acceptance results](TESTING.md).

## How many nodes can start at once

Format 3 opens a five-minute window immediately below 30,000 online ALGO. At or above that floor the calendars limit scheduled starts. Overlapping native rosters share a reservation limit for each participation account. The limits and their reasoning are in [Upgrade calendar policy](GOVERNANCE.md#upgrade-calendar-policy).
