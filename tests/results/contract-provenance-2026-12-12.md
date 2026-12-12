# Gate and registry build checks, 2026-12-12

The two December 11 reviews cover the programs served for testnet gate 781362887 and registry 781362885. **Both approval programs in the working tree differ from the reviewed deployments.** Mainnet review of the proposed release remains open.

## Testnet and audit scope

- `git verify-tag --raw v0.5.8` returned a valid signature for the [documented release key](../../docs/GOVERNANCE.md#publish-a-nodeup-release), fingerprint `B13C12D9898E128C1136B022931AB1B112491E63`. The tag points to `1f9bd042bd37b9ebdf3d9b87eca74bfd5e228132`.
- `git diff` found no differences under `contract/` or in either program pin file between the deployment source `6020e77`, the tag and `1e7332d`, the revision reviewed by [Astra](../../audits/dev/20261211/audit-astra62.md) and [Mythos](../../audits/dev/20261211/audit-mythos52.md).
- At 01:23 UTC, read-only application responses from one public endpoint for the [gate](https://testnet-api.4160.nodely.dev/v2/applications/781362887) and [registry](https://testnet-api.4160.nodely.dev/v2/applications/781362885) matched all four independently assembled v0.5.8 programs byte for byte. This records the endpoint's view at that time. The applications are upgradable. Recheck both through a trusted, synchronized node before relying on them.
- [Carbon4](../../audits/dev/20261212/audit-carbon4.md) reviewed the gate and registry at `3dc9a49`. Its gate differs from v0.5.8. The working tree includes further changes to both programs.

## Reproduction

Each source tree was built in an isolated directory without prior build output. In each `contract/` directory, `bun install --offline --frozen-lockfile`, `bun run build` and `python3 artifacts.py --check` passed. The toolchain was Bun 1.4.3, puya-ts 1.3.1, Puya 5.10.1 and AVM 13. Independent `goal clerk compile` assembly with local goal 5.1.0 produced identical binary files to Puya for all 12 programs. The clear program in every case was 4 bytes with SHA-256 `ebf590a0e4e35bf753f533eb6e5a8d40f36b895fea7c7d489a3a0045c011de33`.

| Source | Approval program | Bytes | SHA-256 |
|---|---|---:|---|
| v0.5.8 | Gate | 8,097 | `c3d069c937bd0ad8794caf8c87740d4be77c39bdd2aff31739721ae4ff745655` |
| v0.5.8 and 3dc9a49 | Registry | 1,915 | `1b7df5474a43baa1621da1b7dd564be6119d7fc5ab27686ed7ff5a7b31aa19fa` |
| 3dc9a49 | Gate | 8,158 | `c31f6eea3d54b62d50e9c183e948ba94437ed129f11ef9627525ee802e501d86` |
| Working tree | Gate | 8,179 | `ad3ccee0a5a68d99423814bce88fd0f989498988d8fa2c3823dcd71ec682464a` |
| Working tree | Registry | 1,872 | `0858c489d967f0593b5d032796e3fbe89490eeda4fe8f9e0a820455691972b02` |

The gate has 9 bytes left in its 8,192-byte allocation. For upgrade votes derive page hashes from the actual programs with [program-hash.sh](../../contract/program-hash.sh). The table records SHA-256 pins.

## Private ledger

[Governor limits](../governor-limits.sh) ran against the working-tree programs on a disposable dev-mode ledger. Only the temporary wallet used reduced key derivation costs. A 32-entry hold table rejected a 33rd holder. With 11 governors, rejection, withdrawal and approval ended the caller's hold. The deciding release vote used 3,236 of 3,500 opcodes and the deciding upgrade vote used 917 of 1,400. The full state fit 44 byte slices and 17 integers. Malformed reject votes failed at the expected target, manifest and flags length checks. The fifth automated attester proposed eight digests and vouched for the last.

## Compatibility and remaining review

The ARC-56 method comparison found all 28 v0.5.8 signatures in the working tree plus `resources` and `enableUpgradeDelay`. The booking deposits and calendar behavior change. NodeUp 0.5.8 accepts gate format 2, while this checkout accepts formats 2 and 3. Both registry versions use format 1. Follow the [migration procedure](../../docs/GOVERNANCE.md#migrate-a-format-2-gate) before upgrading an existing deployment.

Before mainnet, identify the exact candidate revision and compare its binaries with the review scope. Review the changed gate and registry together, including the reject tally, hold deposits and termination, admin and attester separation, and compatibility of the booking and upgrade paths. No public transaction or migration was performed in these checks.
