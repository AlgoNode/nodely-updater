# Installer hash approvals

Deploy one immutable registry per network. The creator must be the independently checked admin majority multisig. The app checks the sender, so a single-key deployment would have single-key control. Reject that deployment. Keep the multisig unrekeyed. Compare the creator, genesis hash, app ID and both compiled programs independently before pinning the ID in the signed site network file.

Use a trusted local goal installation and the corresponding synced node. With three admin public keys in an agreed order, each participant registers the same account locally and verifies its address.

```bash
goal account multisig new -T 2 "$A" "$B" "$C"
contract/installer/request.sh create "$MULTISIG" create.txn
goal clerk inspect create.txn
goal clerk multisig sign -t create.txn -a "$A"
# Transfer the inspected, partially signed file to B. B checks all fields again.
goal clerk multisig sign -t create.txn -a "$B"
goal clerk rawsend -f create.txn
```

Record the new ID. Fund its application account with at least 165,000 microAlgos for the base minimum and two boxes (200,000 was tested). For each release, each signer runs the signed-tag verification command in nup-run-site independently. Use the two lowercase hex digests, in Unix and Windows order.

```bash
contract/installer/request.sh approve "$MULTISIG" "$ID" "$UNIX_SHA256" "$WINDOWS_SHA256" approval.txn
goal clerk inspect approval.txn
# Sign with a majority and send as above, substituting approval.txn.
goal app box info --app-id "$ID" -n str:install.sh
goal app box info --app-id "$ID" -n str:install.ps1
```

Check the exact application call, both arguments, sender, fee, network, validity, absence of rekeying and group before signing. Both boxes change together. Approve before publishing. Until deploy completes the old site will fail verification. Rollback requires another multisig approval. Use the bootstrap command from the verified site tag. A compromised web page can replace any command copied from it.

Run `bash tests/installer-app.sh` for the private-ledger exercise.

## Rotate the installer multisig

The registry authorizes its immutable creator. Changing the gate's admin roster does not rotate this account. Keep the creator unrekeyed and repeat the following for each network.

1. Agree on the new ordered keys and majority threshold. Each signer independently derives and checks the new multisig address.
2. Deploy and fund a new registry from that multisig using the creation procedure above. Verify the network genesis hash, app ID, creator and compiled programs independently. Approve both verified installer digests and read back both boxes before switching clients.
3. Pin the replacement ID in the site's signed network file. Render and test the bootstrap checks for that network from the verified new tag, then distribute those checks and retire the old ID.

Old bootstrap commands still trust the old registry. A replacement cannot disable that registry or revoke copies of the old commands. If the old keys may be compromised, tell operators to discard those copies and obtain the new signed tag independently. For a rollback, verify the older installers and approve their digests on the replacement registry.

## Validator bootstrap

The testnet registry is application `781436871`, pinned in the signed site tag `site-testnet-2026-12-13`. Mainnet has no registry yet: it is pending independent admins, and no protected mainnet one-liner exists until then. Use a reviewed, signed site tag and confirm its network and registry ID. In that checkout, run `python3 bootstrap/render.py testnet` (Windows `py -3 bootstrap/render.py testnet`) to create local `check.sh` and `check.ps1`. Run `bash ./check.sh --plan` or `.\check.ps1 -Plan` before installing. The page's copy buttons and the one-liners in NodeUp's README contain the same checks; `tests/docs-one-liners.sh` keeps the README copy byte for byte.

Select the synchronized node with `ALGORAND_DATA` as the invoking user. Use `NUP_GOAL` for the path to FUNC's goal binary or `NUP_CONTAINER` on Unix for a NodeKit container with goal on its PATH. Only the verified dispatcher needs sudo. Windows needs an elevated native PowerShell session. If no local goal is available, set `NUP_REST=1` explicitly to require two public endpoints to agree on the network and digest with fresh blocks. Unix REST mode needs jq. A local failure never triggers a fallback.
