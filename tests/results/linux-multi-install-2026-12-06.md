# Linux multi-install acceptance

Two separate Debian 12 amd64 KVM guests on the same host used the following sequence. The archive user installed the upstream 5.1.1 release with its own `update.sh -i -r` post-download stage and no participation keys. Root then installed the official 5.0.5 DEB. Three disposable validator keys were provisioned on the package node under the `algorand` account. A separate private peer provided consensus. The keyless archive used the same genesis and was started manually with only its home-directory `ALGORAND_DATA`. NodeUp inherited that same, deliberately wrong environment while managing the package node.

| Keyless neighbor during upgrade | Authorized DEB result | Neighbor result |
| --- | --- | --- |
| Running as archiveqa, PID 1130 | 5.0.5 → 5.1.1, PID 1119 → 9738, round 115 | Same PID and executable, same file hashes, zero participation keys, advancing private ledger |
| Stopped before consent, previously PID 1117 | 5.0.5 → 5.1.1, PID 1106 → 9642, round 69 | Stayed stopped, same binary and configuration hashes |

Both target nodes retained their keys, genesis and configuration. A second apply kept the new PID. Read-only previews and ambiguous-target refusals preserved persistent state and the original PID. Both guests rejected a dormant directory sharing the package binary via a symlink, an undeclared live neighbor, and copied PID/socket/token/lock metadata. Polling the keyless archive as its own user refused because that user could not inspect the cross-user package process. The package node's grant never authorized that invocation.

The DEB's default systemd service was masked because these fixtures explicitly exercised manual `goal` control under the package service account. Separate tests exercised the maintainer hook guards for default and instantiated units. Docker-hosted commands separately refused preview, apply, rollback and telemetry setup.

The scheduler test in the stopped-neighbor guest enabled a real APT automatic-install policy. Registration refused before creating units. A real POSIX dpkg frontend lock also refused forced registration. After release of the lock, forced registration enabled the five-minute timer. An apply with the conflict retained the original PID. Adding the Algorand exclusion allowed ordinary registration. The RPM timer and lock policy cases used controlled inputs.

Reproduce with `tests/multi-install-deb.sh active` and `tests/multi-install-deb.sh stopped`, each in a fresh, marked Debian QA guest with the required release files and checkout under `/fixtures`. Follow with `tests/scheduler-install-deb.sh` in the stopped-neighbor guest.

Additional cases worth running are a keyed user archive alongside a keyless system package, duplicated participating keys on separately installed daemons, a shared-binary RPM template instance, and replacement of a service definition during an authorized booking.
