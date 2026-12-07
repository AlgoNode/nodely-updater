# Delegated enrollment on private Algorand 5.1.1 ledgers

| Environment | Operation | Observed result |
|---|---|---|
| Linux, Bash, AVM 13 | Interrupted enrollment after the terminal payment QR appeared, restarted, paid from the required account and ran scheduler preflight | The saved request and QR destination were identical. The registry accepted the three D-signed transactions and preflight found the live grant. |
| Windows 11, Windows PowerShell 5.1, native goal.exe | Created a private ledger, interrupted the enrollment helper after QR rendering, resumed, funded D and read the gate through the production decision function | The first run exposed a path-length failure while saving the request. With the shortened filename the settlement group confirmed in round 5. The reader found the grant. The test stopped its private node. |
| Linux, four-transaction consensus block | Submitted four independent transactions, obtained the proof for the standalone funding PAY and settled using it | The PAY occupied leaf 1 in a depth-2 tree. The registry accepted algod’s SHA-512/256 proof and its minimum balance increased by 57,300 microAlgos. |
| Linux, AVM 13 historical round bounds | Simulated a fully signed group with the funding round at both inclusive bounds, then submitted groups just outside the bounds | Simulation succeeded at the intersection. The node rejected both out-of-window groups. |
| Linux, separate live grant for the same scope | Revoked the grant named in a booking while keeping another grant active | Scheduler registration accepted the independent grant. A subsequent scheduled check refused the old booking. |
| Terminal QR | Compared native Windows and Unix matrices and decoded the URI with ZBar | The matrices agreed and the decoded URI contained the expected destination and microAlgo amount. A physical Pera scan remains unverified. |

The tests used private wallet funds. These runs verified enrollment and authorization. A full updater binary swap under a real platform scheduler is a separate acceptance case. macOS and WSL enrollment results are pending.
