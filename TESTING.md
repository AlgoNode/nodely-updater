# Validation

The Linux acceptance scenario uses official **5.0.5-stable → 5.1.1-stable** releases, a fresh private network and disposable funded accounts. It deploys the actual TEAL contract using `goal`, opts in two validators, rejects an unauthorized publisher, removes and reapproves a release, verifies that the old gate stays closed, detects conflicting gates, cancels one, stages the approved artifact, upgrades the node and runs the next poll. Success requires the new binary hash, the expected build on the original genesis, and further rounds after startup.

| Environment | Coverage |
|---|---|
| Ubuntu 24.04 x86-64 on testbox | Official tarball, standalone `goal` controller, three real participation accounts on a private ledger. |
| Debian 12 disposable container | Setup and upgrade with Python absent, real signed DEB install, APT simulation, dpkg database, local signature verification, process restart and idempotent subsequent poll. |
| Rocky Linux 9 disposable container | Real signed RPM, embedded and detached signature verification, package transaction and advancing ledger. |
| Ubuntu 24.04 KVM guest on testbox | NodeKit v1.7.1 controlling a real systemd service across an exact DEB update. The FUNC test recreates the upstream Linux service layout with a dedicated service identity and binary directory. |
| macOS / Windows assets | PowerShell on Linux extracted the GalaxyPay 5.1.1 Windows x64 archive and verified the daemon digest. Native service, file-lock, ACL, scheduling and Homebrew execution require the target hosts. |
| WSL | Shared Linux code paths and a Windows-host scheduler recipe. Distro cold start and sleep/resume require a Windows host. |

The network fixtures preseed the exact manifest, archive and package signatures in the content-addressed cache. The private ledger also approves a manifest containing an unlisted URL while the official package is cached. The poll must refuse it without restarting the node or creating a journal. The fixtures need HTTPS access to the official release API for the initial provenance check. The Linux service fixtures exercise the node lifecycle independently of the FUNC graphical UI.

## Local checks

Run the complete offline Linux suite with `bash tests/check.sh` (includes PowerShell, TEAL compilation and the loopback configure fixture).

```sh
bash tests/failures.sh
bash tests/sources.sh
pwsh -NoProfile -File tests/windows-logic.ps1
goal clerk compile -n contract/approval.teal
goal clerk compile -n contract/clear.teal
systemd-analyze verify examples/systemd/nodely-updater.service examples/systemd/nodely-updater.timer
```

The Bash failure suite covers partial transfers, DNS errors, mirror fallback, corrupted cache, insecure URLs, pacman ownership, lock inheritance, an interrupted file replacement and a configuration change during recovery. The expired-key case signs a blob with a short-lived disposable OpenPGP key in the past and uses the real local verifier. The PowerShell suite checks bounded downloads, HTTPS policy, cached content, journal writes, and expired and revoked gates. Pass `-Archive PATH` to include the GalaxyPay 5.1.1 archive check.

Run `bash tests/sources.sh --live` to verify a real Algorand release record and follow the repository-scoped download redirect for its DEB signature. Run `pwsh -NoProfile -File tests/windows-logic.ps1 -LiveSources` to verify the GalaxyPay release record, download the official Windows archive and check its daemon digest. The offline checks cover other repositories, wrong versions, mismatched hashes, signatures and disallowed redirects.

## Reproduce the package runs on a disposable Linux host

From a checkout with `gh`, Docker, GnuPG and network access, create a new scratch directory. The scripts mount the fixtures read-only and use separate disposable containers.

```sh
fixtures=$(mktemp -d)
mkdir "$fixtures/src"
git archive HEAD | tar -x -C "$fixtures/src"
for version in 5.0.5 5.1.1; do
  gh release download "v${version}-stable" -R algorand/go-algorand -D "$fixtures" \
    -p "algorand_stable_linux-amd64_${version}.deb*" -p "algorand-${version}-1.x86_64.rpm*"
done
curl -fsSL https://raw.githubusercontent.com/algorand/go-algorand/v5.0.5-stable/test/testdata/nettemplates/SingleNodeNetwork.json -o "$fixtures/template.json"
curl -fsSL https://releases.algorand.com/key.pub -o "$fixtures/release.asc"
curl -fsSL https://releases.algorand.com/rpm/rpm_algorand.pub -o "$fixtures/rpm.asc"
gpg --show-keys --with-fingerprint "$fixtures/release.asc" "$fixtures/rpm.asc"
```

Compare primary fingerprints with your independent trust records before continuing. For the tested releases they were `611DE94A396F01359C72AF56EDACD29DA10A4EA6` for the developers' key and `1393C1B569ED363091FDBB6622999ED991A8BA41` for RPM.

```sh
gpg --dearmor -o "$fixtures/release.gpg" "$fixtures/release.asc"
gpg --dearmor -o "$fixtures/rpm.gpg" "$fixtures/rpm.asc"
docker run --rm -v "$fixtures:/fixtures:ro" debian:bookworm-slim sh /fixtures/src/tests/container-packages.sh deb
docker run --rm -v "$fixtures:/fixtures:ro" rockylinux/rockylinux:9-minimal sh /fixtures/src/tests/container-packages.sh rpm
```

With a standalone Linux archive fixture and a user systemd manager, set `NODELY_TEST_GOAL_TIMER=1` when running `tests/private-chain.sh`. The real example timer and service perform the authorized upgrade. The test checks the same daemon PID and advancing rounds 30 seconds after the job exits, then checks the next poll. Verified locally on systemd 259 with the official 5.0.5 and 5.1.1 archives.

The compatible-patch rollback run used 5.0.4 → 5.0.5 with `NODELY_TEST_RELEASE_VERSION=5.0.5 NODELY_TEST_GOAL_TIMER=1 NODELY_TEST_ROLLBACK=1`. The timer upgraded the node, the validator canceled its gate, and explicit rollback restored the previous digest and an advancing ledger. The 5.1.1 → 5.0.5 return encountered an incompatible participation database and retained its recovery journal.

The systemd runner is `tests/systemd-vm.sh`. Use a fresh disposable Ubuntu KVM guest with the same fixtures at `/fixtures`, both official node tarballs and the NodeKit v1.7.1 Linux amd64 executable named `nodekit`. Create `/run/nodely-disposable-vm` inside that guest and run the script as root. It creates private ledgers and replaces the guest's Algorand service definition. Destroy the guest after the run.

## Native host acceptance

For each supplied macOS, Windows or WSL host, record the installed controller, service identity, data directory, executable and architecture. Use a disposable network or canary node. Confirm a closed gate, a verified dry run, a successful exact upgrade and a subsequent no-op. Then exercise a revoked gate, a blocked primary mirror, interrupted service startup, a machine reboot with an outstanding journal, and a missed hourly tick. On macOS include Homebrew tap drift and the FUNC system launch daemon. On Windows include locked executables, the FUNC service wrapper, protected ACLs, Task Scheduler's SYSTEM identity, and a stopped WSL distro.
