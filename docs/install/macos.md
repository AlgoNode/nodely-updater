# Install NodeUp on macOS

NodeUp uses a system LaunchDaemon on Intel and Apple Silicon Macs. The example below covers a dedicated FUNC node. It assumes algod is running and synchronized, FUNC updates are set to manual or notify, and the system job has a trusted `jq` 1.6 or newer. Keep the scripts and every directory on a root job’s PATH under administrator control.

## Configure a FUNC node

Start in a trusted NodeUp Git checkout at the release you intend to install. Obtain the gate application ID, creator address, base64 network genesis hash and HTTPS manifest mirror from the deployment operator. Set `APP_ID`, `CREATOR`, `GENESIS_HASH`, and `MANIFEST_BASE_URL` in your shell.

```bash
sudo launchctl print system/func.algorand
sudo install -d -m 755 /opt/nodely-updater
git archive HEAD updater.sh dry-upgrade.sh enable-nodely-telemery.sh examples lib release-sources.json contract/delegation/escrow.teal |
  sudo tar --no-same-owner --no-same-permissions -x -C /opt/nodely-updater
sudo install -d -m 700 /etc/nodely-updater /var/lib/nodely-updater
umask 077
profile=$(mktemp)
sudo /opt/nodely-updater/updater.sh configure \
  --data-dir /usr/local/share/func/algorand --state-dir /var/lib/nodely-updater \
  --controller launchd --app-id "$APP_ID" --creator "$CREATOR" \
  --genesis-hash "$GENESIS_HASH" --mirror "$MANIFEST_BASE_URL" > "$profile" &&
  sudo install -m 600 "$profile" /etc/nodely-updater/node.json
rm -f "$profile"
sudo /opt/nodely-updater/updater.sh preview /etc/nodely-updater/node.json
```

Use the actual data directory if FUNC has been relocated. Check that preview identifies the expected node, accounts and FUNC adapter.

## Register and verify

```bash
sudo /opt/nodely-updater/examples/launchd/register.sh
sudo launchctl print system/org.nodely.updater
sudo tail -n 40 /var/log/nodely-updater.log
```

The helper discovers the saved profile and runs enrollment if needed. The job starts on load and polls every five minutes while the Mac is awake. Check the job’s last exit status and log after the first poll. Use `register.sh --refresh` after updating the job and `register.sh --uninstall` to remove it.

## Homebrew and NodeKit installations

Install the NodeUp scripts under the same protected `/opt/nodely-updater` path. Run `configure` and `preview` as the **Homebrew and node data owner**. Use that account’s actual data directory, a separate private state directory it owns, and a profile directory it can write during enrollment. Choose the controller that starts your running validator.

| Existing node controller | Configure argument |
|---|---|
| Standalone node started by goal | `--controller goal` |
| NodeKit system service | `--nodekit /absolute/path/to/nodekit` |
| System LaunchDaemon | `--controller launchd --label YOUR_NODE_LABEL` |

For a profile in the owner’s home directory, make an administrator-owned copy of the supplied plist template under a protected path. Set `ProgramArguments[3]` to the absolute profile path and `UserName` to the node owner. Set `EnvironmentVariables.HOME` and include the actual Homebrew bin in `EnvironmentVariables.PATH`. Set both log paths to files writable by the scheduled user. Register with `sudo /opt/nodely-updater/examples/launchd/register.sh /absolute/path/to/prepared.plist`. For launchd or NodeKit control, verify that this user can stop and start the selected service noninteractively. [LaunchDaemon settings and service permissions](../../SCHEDULING.md#macos-launchd)

**Remote monitoring.** Without Nodely telemetry, you cannot monitor this node’s upgrade progress through Nodely. Mainnet reporting needs a valid algod telemetry GUID and the scoped updater token in the scheduled user’s private state directory. Provision the token before registration to capture the installation event. Local progress remains available in the configured log. [Telemetry setup](../../OPERATIONS.md#upgrader-events-at-the-telemetry-proxy)
