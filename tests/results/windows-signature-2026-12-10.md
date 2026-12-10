# Windows installer signature check, 2026-12-10

Host: Windows 11 Home, Windows PowerShell 5.1.26100, elevated ssh session. GnuPG 2.5.19 was
installed for this run with `winget install --id GnuPG.GnuPG --exact --source winget --scope machine`
and removed afterwards. The host had no `gpg.exe` before, so the earlier
[installer run](windows-installer-2026-12-09.md) skipped the signature.

Only the installer's "Downloading and verifying the NodeUp release" step was run, in a child
`powershell.exe`, against the published release (NodeUp 0.5.6, `SHA256SUMS` and `SHA256SUMS.asc`
from GitHub). No full installation was made with `gpg.exe` present.

| Installer | `gpg.exe` | Result |
|---|---|---|
| 0.5.6 | absent | `gpg.exe is unavailable: verified the archive digest only`, exit 0 |
| 0.5.6 | present | Stopped: `Cannot overwrite variable HOME because it is read-only or constant`, exit 1 |
| 0.5.6 with only the variable renamed | present | Stopped: PowerShell 5.1 raised gpg's stderr line for the good signature as `NativeCommandError`, exit 1 |
| Fixed | present | `Signature verified for B13C12D9898E128C1136B022931AB1B112491E63`, exit 0 |
| Fixed, one line appended to the downloaded `SHA256SUMS` | present | `Stopped: release signature does not verify against the NodeUp release key`, exit 1 |
| 0.5.6, the folder of `gpg.exe` removed from `PATH` in the same window | hidden | `gpg.exe is unavailable: verified the archive digest only`, exit 0 |

Three defects were fixed:

- The step assigned `$home`. `$HOME` is a read-only automatic variable, so the installer stopped on
  every host with `gpg.exe`.
- `gpg --verify` writes to stderr even for a good signature. With `2>$null` and
  `$ErrorActionPreference='Stop'`, Windows PowerShell 5.1 turns that line into a terminating error.
  The installer now lowers the preference around both gpg calls, as `lib/windows.ps1` already does
  for `gpgv.exe`. It passes `--no-autostart` so gpg starts no agent, and `--homedir` instead of
  setting `GNUPGHOME`, so the caller's PowerShell session keeps its own value.
- The step piped the release key to `gpg --import`. gpg switches the console to code page 65001 and
  leaves it there. Every Windows PowerShell 5.1 process started in that window afterwards puts a
  byte-order mark in front of piped text (measured: `ef bb bf 61 62 63` for `abc`), and gpg then finds
  `no valid OpenPGP data`. A second installer run in the same window therefore stopped with
  `could not import the NodeUp release key`. The installer now writes the key to a file and imports
  that. The fixed step ran six times in one session, alternating a good and an altered checksum
  list, with the right result each time. No other NodeUp PowerShell code pipes data into a program.

`tests/install-windows.ps1` then passed on the same host with `gpg.exe` present: arguments, the
read-only variable scan over 30 scripts, the closing lines, and the plan with telemetry on and off.
