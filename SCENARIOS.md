# Node upgrade authorization scenarios

A validator can authorize a release remotely by signing an application call. On its next poll, the updater checks that authorization and its local participation keys. It checks again immediately before stopping the daemon. The tables describe whether the updater may install the release. Package verification, installation and local health checks must also pass.

## Unsupported consensus and key expiry

Assume one validator, a matching registered key, and an open, unexpired gate for the exact release approved by the release authority. “Expired” means the decision round is **after** the last valid round. The last valid round itself is eligible.

| Stalled on unsupported consensus | Participation key expired | Standard mode | Optional mainnet recovery enabled |
|---|---|---|---|
| False | False | Allow using the local ledger | Allow using the local ledger |
| False | True | Deny | Deny |
| True | False | Deny | Allow if Nodely and dRPC agree |
| True | True | Deny | Deny |

A healthy node uses its own fresh ledger in both modes. During recovery, both public RPCs must report the same fresh mainnet round, block hash, registered keys and validator authorizations. If the node stalled at round 100, the key expired at 105 and the RPCs agree on 110, the updater denies the upgrade. Catchup and a stale block timestamp use the same recovery rules as unsupported consensus. Participation-key inventory always comes from the local daemon.

## Registration and release authorization

Each row varies one condition from the eligible case above. The account’s registered vote **and** selection public keys must match a single local participation record for that account. The decision round must fall inside the local and on-chain voting intervals and any effective bounds reported locally.

| Scenario at the decision round | Outcome |
|---|---|
| The matching key is in range and the validator’s release gate is active | Allow |
| The protocol suspended the account and marked it offline, but its registered keys still match | Allow |
| The account went offline and its registration was cleared | Deny |
| The local key was generated but never registered, or registration moved to a different key pair | Deny for that key |
| The vote key matches one local record and the selection key matches another | Deny |
| The old and replacement keys are both installed and the replacement matches the current registration | Allow through the replacement key |
| Local effective bounds are absent, but the on-chain pair matches and both voting intervals cover the round | Allow |
| Any applicable validity interval starts after the decision round or has already ended | Deny for that key |
| No matching local key, no active validator gate, or the release authority withdrew or replaced the approved binding | Deny |
| Several eligible validators authorize the same release, or only one has an active gate | Allow |
| Eligible validators authorize conflicting releases | Deny |
| During public recovery either RPC is unavailable or they disagree on registration or authorization | Deny |

The gate applies to the validator account. A second host holding a copy of the same registered participation key can also act on that gate. An upgraded daemon must serve fresh, advancing rounds locally before the updater clears its transaction journal.

When changing the policy, update these tables and the shared decision cases together. [Shared gate cases](tests/fixtures/gates.json) · [Bash checks](tests/gates.sh) · [PowerShell checks](tests/windows-logic.ps1)
