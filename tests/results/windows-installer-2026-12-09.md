# Windows one-line installer run, 2026-12-09

Host: Windows 11 Home, PowerShell 5.1.26100, user `inval`, elevated ssh session. No Algorand
installation was present, so the GalaxyPay go-algo-win 5.1.1 node package was unpacked to
`%ProgramData%\func` (binaries and a private `goal network` node under `func\algorand`, key valid
to round 500000), run through a service named `Algorand Node`, and the delegation registry (1001),
reti stub (1003) and gate (1005) were deployed there.

`install-windows.ps1 -AppId 1005 -Creator K7OXJX…P2OY -Mirror https://fixture.invalid -Yes`
completed: the node was found synced with an active registered participation key, the release was
downloaded and its digest verified (gpg is not installed on the host, so the signature was skipped
with a warning), the scripts were installed under `%Program Files%\Nodely Updater`, the profile
was written under `%ProgramData%\Nodely Updater` with the SYSTEM/Administrators ACL, Nodely
telemetry was enabled, the delegate wallet was created with its 25 words, the owner funded the
3,281,300 µA escrow with an empty note, the grant settled ("Verified delegated authority for gate
1005"), and the `Nodely Algorand Updater` task was registered as SYSTEM to run every five minutes.

Installer defects found by this run and fixed in the same session:

- The participation check built its URL from `$key.address` on a nested array; the installer now
  flattens `/v2/participation` before use. The same flattening was added to `lib/discovery.ps1`
  and `lib/delegation.ps1`.
- GitHub serves `SHA256SUMS` as bytes, so PowerShell 5.1 returned a byte array and the line match
  failed; the installer decodes it to text first.
- The delegate and expiry are validated before the platform check, so argument tests run anywhere.

## Remaining scenarios, later the same day

After rebuilding the private ledger with a longer participation window:

| Scenario | Result |
|---|---|
| Default FUNC root, telemetry off | PASS: rc=0, "Telemetry off", grant live, task registered |
| Relocated FUNC root (`C:\ProgramData\func-relocated`), telemetry on | PASS: profile written with the relocated paths, grant live, task registered |
| Relocated FUNC root, telemetry off | PASS: rc=0, "Telemetry off", preflight passed, task registered |

The relocated run set `FUNC_DATA_DIR` to the new root for the installer session, matching what a
real FUNC relocation needs; the profile records the relocated binary and data paths. The move also
showed that `icacls /inheritance:r … /T` can leave files with an empty DACL, which blocks
`CreateProcess`; `takeown /R /A` followed by `icacls /reset /T` repairs it.
