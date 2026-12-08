# Node upgrade decision matrix

A validator can authorize an exact release from another machine. The node acts on that authorization when its updater next runs. To determine what happens, pick the column for the node’s **initial sync state and configured mode**, then follow the applicable rows. A healthy node uses its local ledger in either mode, so those two combinations share a column.

**Sync impaired** means the local API still answers but reports unsupported consensus, round zero, active catchup or a catchpoint, at least 120 seconds since the last round, or a block header more than 120 seconds old. **RPCs** means the two mainnet sources in the installed whitelist, Nodely and dRPC. **Decision round** means the local round for a healthy node or the fresh common round verified by both RPCs for recovery. Local participation-key inventory is required in both cases.

**How to read the outcomes.** *Continue* means the next check still applies. *Skip account* means that validator contributes no authorization; another eligible validator on the same host can still authorize. *No change* means a successful poll with no install. *Refuse* ends this poll with an error. A dash means a new upgrade already stopped at the sync check. An existing journal or explicit rollback takes its own path before new authorization is evaluated.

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
| Contract | Wrong application ID, creator or pinned program, or invalid required state | Refuse | — | Refuse |
| Participation | No local key for this account, even though its on-chain gate is open | Skip account | — | Skip account |
| Participation | Account online; both registered public keys match one in-range local record | Count its gate | — | Count its gate |
| Participation | Account suspended and offline; ledger retains the matching, in-range vote and selection keys | Count its gate | — | Count its gate |
| Participation | Registration cleared after going offline, or locally generated key never registered | Skip account | — | Skip account |
| Participation | Old key left behind after rotation; only vote or selection key matches, or the two matches belong to different local records | Skip account | — | Skip account |
| Participation | Duplicate or overlapping local keys, including an old key; one record matches the complete current pair and is in range | Count account once | — | Count account once |
| Participation | Decision round is before the first or after the last local voting, on-chain voting, or reported effective round | Skip account | — | Skip account at common round |
| Participation | Key was valid at the stalled node’s last round but expired before the common round | Evaluate at current local round | — | **Skip account** |
| Participation | Decision round equals the first or last valid round of a key; all other applicable intervals cover that round | Count its gate | — | Count its gate |
| Participation | Local effective bounds absent; registered pair matches and both voting intervals cover the decision round | Count its gate | — | Count its gate |
| Participation | Same registered key copied to two hosts, valid on both | Both can count its gate | — | Both can count its gate |
| Governance | A release has fewer than half plus one of the current admin seats voting for that approval | No new approval | — | No new approval |
| Governance | Guardian or one current admin pauses, including during staging before the final check | No new install | — | No new install |
| Governance | Majority resumes, but validator consent comes from an earlier generation | Skip account | — | Skip account |
| Governance | Signed gate arrives after its release approval or resume transaction changed | Reject gate transaction | — | Reject gate transaction |
| Governance | Recovery sources disagree on the pause generation | Use local ledger | — | Refuse |
| Validator gate | A native F1 delegate signs a booking under live grants for all matched parents | Count its gate | — | Count its gate |
| Validator gate | Missing, expired or revoked grant, missing booking, or canceled booking | Skip account | — | Skip account |
| Validator gate | Exact approval selected; gate unexpired or decision round equals its expiry | Count authorization | — | Count authorization |
| Validator gate | Decision round exceeds gate expiry, even though key is still valid | Skip account | — | Skip account |
| Gate submission | Validator’s transaction is unconfirmed or rejected (for example, expiry at submission is not 1–60,000 rounds ahead, or target is unapproved) | Use existing confirmed gate, if any | — | Use existing confirmed gate, if any |
| Release authority | Release has no current approval, was withdrawn, or was reapproved and the gate still names the previous approval | Skip account | — | Skip account |
| Release authority | Same daemon digest reapproved; validator opens a fresh gate bound to that approval transaction and manifest | Count new authorization | — | Count new authorization |
| Gate data | Eligible account has malformed gate values or an ambiguous account response | Refuse | — | Refuse |
| Shared node | Zero eligible accounts with a current gate, including a node whose validators never subscribed | **No change** | — | **No change** |
| Shared node | Only some of the participating accounts grant authority over the complete membership | Keep node running | — | Keep node running |
| Shared node | All participating parents grant the same delegate authority over this membership and its booking selects an approved release | Evaluate booking | — | Evaluate agreed booking |
| Command | `configure` passes layout and decision checks, with an open or closed gate | Emit configuration | — | Emit configuration |
| Installed digest | `check` or `apply` finds the authorized daemon digest already installed | No change | — | No change |
| Booking | Native node below the governed small threshold, delegate holds a live grant from each matched parent | Stage for its counted UTC window | — | Same after RPC agreement |
| Booking | Native node at or above the governed threshold, signed membership covers all local participants and live weight fits | Stage for its booked window | — | Same after RPC agreement |
| Booking | Missing delegation at consent, requested UTC hour full, more than 24h ahead, or node above 10% | Contract rejects the new request | — | Same contract rule |
| Booking | Live stake exceeds allowance or large-node membership differs | Skip grant | — | Skip grant |
| Réti | Current registry owner granted authority to the signer, and node assignment and local pools match | Evaluate booking | — | Evaluate agreed booking |
| Réti | Manager without an owner grant, transferred ownership, changed pool assignment, or mismatched local pools | No usable grant | — | No usable grant |
| Start window | Future start more than five minutes away | Cache verified release and wait for next poll | — | Same |
| Start window | Either ledger time or host time is outside the individual start window at final check | Keep daemon running | — | Same |
| Start window | Booked start missed | Owner must rebook | — | Same |
| Release | Newer stable target, correct platform/architecture/adapter, manifest and daemon digest match | Stage release | — | Stage release |
| Release | Missing platform, wrong digest or channel, downgrade, or same version with different bytes | Refuse before stop | — | Refuse before stop |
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
| Apply | Verified new release; final checks pass, install succeeds and local health passes | **Upgrade verified** | — | **Upgrade verified** |
| Journal recovery | `check` encounters an existing journal | Refuse; use `apply` | Refuse; use `apply` | Refuse; use `apply` |
| Journal recovery | `apply` finds stopping phase with original digest, or a recoverable partial archive/FUNC swap with daemon stopped | Recover original; verify locally | Same | Same |
| Journal recovery | Interrupted package install; previous installation is verified intact, or exact target package and binary are installed | Start verified version; verify locally | Same | Same |
| Journal recovery | Gate expires or publisher withdraws approval after shutdown has begun | Finish or recover recorded operation | Same | Same |
| Journal recovery | Starting phase with expected target digest, including after process interruption or reboot | Start if needed; verify locally | Same | Same |
| Journal recovery | Journal/config mismatch, unexpected installed hash, inconsistent package database, or daemon restarted during partial swap | Refuse; retain journal | Same | Same |
| Final health | Expected digest, running build and genesis; two fresh, advancing local rounds above the pre-stop local round | Clear journal | Clear journal on recovery | Clear journal |
| Final health | Start fails, digest/build/genesis differs, or local ledger cannot demonstrate fresh progress within health window | Retain journal | Retain journal on recovery | Retain journal even if RPCs are healthy |
| Operator rollback | Explicit archive/FUNC rollback with matching config, verified backups and compatible previous build | Restore previous; verify locally | Same | Same |
| Operator rollback | Package-managed install, missing backup, or mismatched configuration or backup digest | Refuse rollback | Same | Same |
| Operator rollback | Restoration interrupted with a rollback journal | Resume rollback on `apply` or `rollback` | Same | Same |
| Operator rollback | Previous binaries restored but incompatible with the current ledger or participation database | Health fails; retain journal | Same | Same |

For example, a node stalled at round 100 with key expiry 105, gate expiry 150, and both RPCs at round 110 gets **No change** in recovery mode if that is its only validator. The gate is still open, but that account’s key has expired. If another validator on the host has a matching registered key through round 120 and a current gate for the release, the same poll can proceed. In standard mode the sync check refuses either poll.

An ordinary new installation requires every applicable check through final health. Public recovery changes where the ledger decision is read. It still requires a working local API, local participation inventory and local post-install progress. A journal resumes the recorded transaction, and operator rollback uses the recorded backup. Neither starts a new remotely authorized upgrade.

Maintain this table with changes to the decision rules. The shared vectors exercise authorization; the platform suites cover source verification, installation and recovery. Host acceptance results are recorded separately. [Shared gate cases](tests/fixtures/gates.json) · [Bash decisions](lib/ledger.sh) · [Windows decisions and recovery](lib/windows.ps1) · [Package and archive recovery](lib/recovery.sh) · [Acceptance results](TESTING.md)

## Aggregate stake in a small-validator batch

Consider 100 distinct native validators, each with 0.5% of online stake, granting the same delegate authority for the same release. Each booking weighs 5,000 millionths, below the 10,000-millionth threshold. The v0.5.0 small-node path assigns a deterministic opening delay of 0–299 seconds and no closing timestamp. Once the last delay has elapsed, all 100 bookings can be open at once until their expiry rounds. If their polls coincide then, 50% of online stake can start an upgrade together. The example uses 100 disjoint account sets and one booking per scope. The 10% hourly calendar reserves zero capacity for these bookings.

On the new gate, the same 100 validators initially fill six ordinary hours with 15 bookings each and a seventh with 10. A full ordinary hour covers 7.5% of stake in this example. Five additional priority bookings in that hour bring the total to 20 starts and 10% of stake. The separate large-validator calendar can independently reserve 10% of stake in the same hour. At the default small threshold, 20 validators each just under 1% can collectively account for almost 20% of stake. These limits apply to starts. The length of an outage can extend beyond its start window.
