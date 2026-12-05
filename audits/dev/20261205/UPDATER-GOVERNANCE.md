# Updater contract review against QTScan findings

**December 5, 2026.** The review covered the two compiled application programs, their TypeScript source, the Bash and PowerShell gate readers, and the private-ledger governance tests. The approval program SHA-256 is `d3caa31a70764aebb324c309a6b1edd5bd5a8d6f0f9849a6102ef343ea19a0f2`. The clear program SHA-256 is `d17be8c9ad6dedb5b4394a8fdc00273a4deb4725415ff8ce151a12544b4a280a`. [Source](../../../contract/updater.algo.ts) · [Client pins](../../../lib/contract-pins.json)

## Scope and evidence

The QTScan source was the local audit-v2 checkout at `e9d541f4`, also the head of its upstream branch at review time. The comparison used its 40-rule checklist and the 26 cases adjudicated real among the 43 entries in its frozen ground truth. An inventory of the available findings files under `reports`, `codewhale-run`, and `qtharness-run` yielded 2,105 files and 3,889 finding rows, including repeated runs and fixtures. Of these, 888 rows carried the verification status `confirmed`. The comparison used rule families and reviewed confirmed findings without rule tags. Counts are records, not distinct vulnerabilities.

QTScan parsed the approval and clear bytecode. Its static evaluator returned 26 rules as inapplicable, 3 for review, 11 unresolved, and zero blocking results. The table records the manual disposition of all 14 review or unresolved rules. The evaluator reports limited coverage of three inner-transaction opcodes. The build independently checks the entire emitted inner transaction against the compiler's fixed budget-call sequence. The ledger tests run the compiled programs and submit real signed transactions. [Artifact verification](../../../contract/artifacts.py) · [Private-ledger test](../../../tests/native-f1.sh)

| Rule family | Updater-specific disposition and evidence |
|---|---|
| Rekey, close, fee and composition | Every path through the approval program checks zero `RekeyTo` before dispatch. The sole inner transaction creates and deletes a fixed budget helper with fee zero. It has no caller-controlled fields, alternate sender, or rekey destination. Clear-state returns immediately. On a private ledger, the app account retained its spending authority after all operations, including the eleven-seat case. |
| QTS-APP-01, 02, 03, 04, 05 | The only creation method initializes governance in the creation transaction. Update and delete fail even for the creator. Opt-in and close-out accept no arguments. Gate and cancel write only the authenticated sender's local state. Clear-state discards that consent. The release table, ballots, roster and incident generation live in global state. |
| QTS-AUTH-04, QTS-VAL-02 | Each vote binds the method selector, governance sequence and exact payload. One current seat contributes one replaceable vote. Distinct nonzero addresses and an odd roster of 3–11 are enforced. The previous roster authorizes an atomic replacement. Governance emits ARC-28 events. Both clients pin the application ID, creator, network and program digests. |
| QTS-AVL-03, 04 | Roster loops are bounded by eleven seats. The state schema reserves room for 32 approved releases and the complete governance roster. The ledger test fills all 32 slots, rejects a 33rd approval and still changes the roster. The approval dispatcher checks method arity before dispatch. QTScan retained an argument-bound obligation on the compiled router. A manual trace and signed calls with both missing and surplus arguments confirmed refusal. |
| QTS-GRP-03, QTS-VAL-04, 06 | The contract has no deposits, withdrawals, transfer beneficiaries or ASA operations. No authorization depends on a sibling payment, asset ID, amount or group position. Sending ALGO to the application creates no balance claim or withdrawal right. |
| QTS-VAL-05, 07 | Integer division sets the strict majority threshold. Tests exercise one vote below quorum and the deciding vote for all five sizes. AVM checked arithmetic applies to sequence, generation and round bounds. Release counts increase only on a new entry and decrease only on an existing entry. |
| Consent, replay and state existence | A gate binds the digest, release approval TXID, most recent creation/resume TXID and expiry. A queued gate carrying an earlier binding fails. Previously confirmed gates also become ineligible on pause and remain so after resume. Removing and reapproving the same release requires fresh consent. Missing ballot and approval keys are checked explicitly. |

The corpus also covers escrow LogicSig templates, vaults, AMMs, rewards, oracles, bridges, foreign assets and boxes. This contract issues no LogicSig, values no collateral, manages no asset reserves, and reads no foreign application state.

## Trust boundaries

A guardian or any current admin can interrupt service. Only a majority can resume. A person controlling the spending keys for a majority of distinct seat addresses controls the majority. These are operational authorities and deserve independent key custody.

Algorand verifies the spending authority of each sender. A previously rekeyed account can use its current signer. The approval program rejects a rekey on the app call itself. Separate transactions by a wallet, including its protocol-level clear-state exit, belong to that wallet. The contract does not inspect the signed envelope or enforce a LogicSig ban. [Algorand application lifecycle](https://dev.algorand.co/concepts/smart-contracts/apps/) · [Transaction authorization](https://specs.algorand.co/ledger/ledger-txn-authorization)

This is a source and bytecode review against the identified corpus. Independent audit sign-off, the custody of deployment keys, and the configuration of a future public deployment remain outside the verified result.
