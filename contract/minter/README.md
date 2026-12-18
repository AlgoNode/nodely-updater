# App-ID minter (B133)

Puts a placeholder app on an exact, chosen app ID, for example a memorable ID for the mainnet gate. App and asset IDs
come from the chain's transaction counter, which every transaction (inner ones included) moves by one.

- [minter.teal](minter.teal): the owner's `mint(target, approval, clear)` call, in a group with 15 `pad` calls that pool
  the budget for 256 inner transactions.
  1. Creates a placeholder (the probe); its ID shows where the group landed.
  2. If the probe is on the target, keeps it. If it is past the target, fails.
  3. Otherwise sends zero-ALGO self-payments to use up the IDs before the target, creates the placeholder on the
     target, and deletes the probe.
  A group that cannot land the target exactly fails as a whole: it is never committed and costs nothing. The group
  reaches targets 2 to 256 past the latest block's counter. Inner fees come from the minter account; a landed mint
  costs at most about 0.26 ALGO plus the placeholder's 0.1 ALGO minimum balance.
- [placeholder.teal.in](placeholder.teal.in): `@TARGET@` and `@KEY@` filled in per mint. Only `@KEY@` may update it
  (update may also grow its extra pages and global schema). Its creator, the minter, may delete it only when it is not
  on `@TARGET@`, which cleans up the probe and can never remove the app on the target.
- [mint.py](mint.py): `deploy`, `fund`, `once`, `watch`. `watch` reads each new block's counter and submits two
  groups per round while the target is in reach, until the target exists.
- The gate goes onto a minted ID with one group from the key: the update to the gate program, then the gate's `setup`. See [Deploy the gate on a pre-minted app ID](../../docs/GOVERNANCE.md#deploy-the-gate-on-a-pre-minted-app-id) (B136).
- No update, delete or opt-in of the minter itself. `withdraw(amount)` pays the owner.

Test: `bash tests/minter.sh` (private ledger). Python packages: `pip install --require-hashes -r requirements.txt` (compiled from requirements.in with `uv pip compile --generate-hashes`). Deployments, keys and the watcher stack: the nodeup project tracker
`trackers/B133/`.
