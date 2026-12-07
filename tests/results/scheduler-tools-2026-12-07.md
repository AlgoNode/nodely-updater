# Scheduler dependency preflight on December 7, 2026

| Platform | Test | Result |
|---|---|---|
| Linux systemd | Ran the installer as root with an isolated archive profile and its configured `goal` missing, including `--force`. | Registration stopped at preflight and printed the exact missing path. |
| Linux package controller | Checked a fixture `goal` owned by root, first mode 0700 and then 0755, using the `algorand` service account. | Refused the inaccessible executable and accepted it after the permission change. |
| Linux and macOS | Removed adapter-specific tools from an isolated PATH for DEB, RPM, archive, Homebrew and NodeKit. Tested an unusable macOS developer tool and the `gpgv2` fallback. | Reported each missing dependency. A non-executable verifier was rejected. |
| Physical macOS launchd | Ran the prepared-plist registrar with a missing `goal` and `--force`. Ran a successful preflight separately against a live private-network archive installation. | The registrar named the missing executable. Successful preflight preserved the node PID and created no updater state. |
| Native Windows 11 FUNC | Ran the production registrar with an explicit profile that required signatures, on a machine PATH without `gpgv.exe`. Also tested unsigned dependencies and a configured verifier with a missing keyring. | The registrar reported the missing verifier before reaching task creation. Dependency checks accepted the unsigned configuration and refused the missing keyring. |
| Windows 11 WSL registration | Ran registration with an unavailable distro and `-Force`. | Failed before task creation. A positive WSL run was unavailable because this host had no WSL installation. |

The portable fault tests run in `tests/scheduler-tools.sh`. The Linux CLI success and refusal cases run in `tests/configure.sh`. Native PowerShell cases run on Windows in `tests/windows-logic.ps1`.
