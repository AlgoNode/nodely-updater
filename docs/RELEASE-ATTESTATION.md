# Release build attestation

NodeUp releases are built twice: once by GitHub Actions and once by the maintainer. The maintainer signs only when
both builds give the same archive. A single compromised side (CI or the workstation) cannot publish a signed digest
alone.

| Side | Does | Does not |
|---|---|---|
| GitHub Actions ([release.yml](../.github/workflows/release.yml)) | Waits for one reviewer approval (environment `production`), checks the tag signature, builds the archive, writes `SHA256SUMS`, attests build provenance (Sigstore, public log) | Sign, publish or touch the release |
| Maintainer | Rebuilds locally, runs [release-attest-check.sh](../release-attest-check.sh), signs `SHA256SUMS` with the release key, publishes | Sign a digest that CI did not attest |

The installers still check only the GPG signature on `SHA256SUMS`. The attestation is for the maintainer, admins and
monitors.

## Publish a release

1. Set `lib/VERSION`, commit, push, then create and push the signed tag (only repository admins can create `v*` tags):

   ```sh
   signing_fingerprint=B13C12D9898E128C1136B022931AB1B112491E63
   version=$(cat lib/VERSION)
   git tag -s -u "$signing_fingerprint" "v$version" -m "Nodely Updater $version"
   git push origin "v$version"
   ```

2. The tag push starts "Release build". It waits for one approval in the Actions UI: urtho or ctibo opens the run,
   clicks "Review deployments", ticks `production` and approves (self-approval is allowed). Then wait for it to pass
   (`gh run watch`). To run it again: `gh workflow run release.yml --ref "v$version"`, which waits for approval too.
   The `production` environment accepts only `v*` tag refs.
3. In a clean clone, rebuild and compare with the attestation. Sign only after `OK`:

   ```sh
   ./release-attest-check.sh "$version" "$HOME/release-$version"
   gpg --local-user "$signing_fingerprint" --armor --detach-sign "$HOME/release-$version/SHA256SUMS"
   ```

   The script checks that the tag is signed by the release key, builds the archive with the same `git archive`
   command as CI, and runs `gh attestation verify` on it. That passes only if CI's release workflow attested this
   exact SHA-256, on the tag ref, from the tagged commit, on a GitHub-hosted runner.
4. Releases are immutable once published. Create a draft, upload all three files, then publish. Files cannot be
   added or replaced after publishing:

   ```sh
   cd "$HOME/release-$version"
   gh release create "v$version" --repo AlgoNode/nodely-updater --draft --verify-tag --title "v$version" \
     "nodely-updater-$version.tar.gz" SHA256SUMS SHA256SUMS.asc
   gh release edit "v$version" --repo AlgoNode/nodely-updater --draft=false
   ```

5. Pin the release on nup.run, then have the admins vote its install scripts into the gate ([set the bootstrap scripts](GOVERNANCE.md#set-the-bootstrap-scripts)).

## If the check fails

| Message | Meaning | Do |
|---|---|---|
| `no valid CI attestation` | CI did not run, is still waiting for approval, failed, or built different bytes | Do not sign. Compare the run's `SHA256SUMS` artifact with yours. Find why. |
| `not signed by` | The tag is unsigned or signed by another key | Do not sign. Treat as an incident. |
| `attested subjects do not include` | The attestation names another file | Do not sign. |

Anyone can check a published release the same way: `gh attestation verify nodely-updater-<version>.tar.gz --repo
AlgoNode/nodely-updater --signer-workflow AlgoNode/nodely-updater/.github/workflows/release.yml`.

Releases before the first one built with this workflow (v0.5.10 and older) have no attestation.
