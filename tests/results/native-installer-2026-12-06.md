# Algorand native installer

| Host | Fresh stable install via `update.sh -i` | Installed vendor `update.sh -u`, 5.0.5 → 5.1.1 | NodeUp archive/goal, 5.0.5 → 5.1.1 |
| --- | --- | --- | --- |
| Linux amd64, physical host | Pass | Pass | Pass, new PID 3657754, round 136 |
| macOS arm64, rented Mac mini | Pass | Pass | Pass, new PID 21656, round 113 |

The fresh installation fetched stable 5.1.1. For each historical baseline, the authenticated 5.0.5 tarball supplied the vendor installer's post-download stage (`-i -r`). The vendor upgrade and NodeUp upgrade used separate installations. The latter ran a private network, checked the on-chain consent, preserved participation keys and configuration, and observed advancing rounds after restart. A subsequent poll kept the new PID.

Reproduce with `bash tests/native-tarball.sh /path/to/old.tar.gz /path/to/new.tar.gz` using the official archives named in the script.
