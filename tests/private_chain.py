"""Integration runner for an ephemeral SingleNodeNetwork named updaterqa, with disposable keys."""

import base64
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from protocol import Algod, sha


def main():
    lab, binary, artifact, adapter = (
        Path(sys.argv[1]).resolve(),
        Path(sys.argv[2]).resolve(),
        Path(sys.argv[3]).resolve(),
        sys.argv[4],
    )
    data = lab / "net/Primary"
    assert json.loads((data / "genesis.json").read_text())["network"] == "updaterqa"
    goal = binary / "goal"

    def cli(*args, fail=False):
        result = subprocess.run([goal, *args, "-d", data], capture_output=True, text=True)
        if fail:
            assert result.returncode, result.stdout
        elif result.returncode:
            raise RuntimeError(result.stderr + result.stdout)
        return result.stdout

    listing = cli("account", "list")
    accounts = re.findall(r"^\[online\]\s+([A-Z2-7]{58})", listing, re.MULTILINE)
    assert len(accounts) == 3, listing
    creator, val, val2 = accounts
    result = cli(
        "app",
        "create",
        "--creator",
        creator,
        "--approval-prog",
        ROOT / "contract/approval.teal",
        "--clear-prog",
        ROOT / "contract/clear.teal",
        "--global-byteslices",
        "32",
        "--global-ints",
        "0",
        "--local-byteslices",
        "2",
        "--local-ints",
        "1",
    )
    app = re.search(r"Created app with app index (\d+)", result, re.IGNORECASE)[1]
    addr = (data / "algod.net").read_text().strip()
    state = lab / "state"
    state.mkdir(mode=0o700, exist_ok=True)
    cfg = dict(
        data_dir=str(data),
        binary_dir=str(binary),
        state_dir=str(state),
        token_file=str(data / "algod.admin.token"),
        algod_url="http://" + addr,
        app_id=int(app),
        creator=creator,
        controller="goal",
        adapter=adapter,
        manifest_mirrors=["https://mirror.invalid"],
    )
    if len(sys.argv) > 5:
        cfg["controller"] = sys.argv[5]
        if cfg["controller"] == "nodekit":
            cfg["nodekit"] = "/usr/local/bin/nodekit"
    api = Algod(cfg)
    cfg["genesis_hash"] = api.get("/versions")["genesis_hash_b64"]
    url = "https://fixture.invalid/" + artifact.name
    release = [
        sys.executable,
        ROOT / "release.py",
        artifact,
        "--platform",
        "linux-amd64-" + adapter,
        "--version",
        "5.1.1",
        "--url",
        url,
        "--output",
        lab / "catalog",
    ]
    if adapter in ("deb", "rpm"):
        sig = Path(str(artifact) + ".sig")
        release.extend(["--signature", sig, "--signature-url", url + ".sig"])
        cfg["release_keyring"] = str(lab / ("release.gpg" if adapter == "deb" else "rpm.gpg"))
    subprocess.run(release, check=True)
    (index,) = (lab / "catalog").glob("*.json")
    target = next(iter(json.loads(index.read_bytes())["artifacts"].values()))["algod_sha256"]
    cache = state / "cache"
    cache.mkdir(exist_ok=True)
    shutil.copyfile(index, cache / index.stem)
    shutil.copyfile(artifact, cache / sha(artifact))
    if adapter in ("deb", "rpm"):
        shutil.copyfile(sig, cache / sha(sig))
    config = lab / "qa.json"
    config.write_text(json.dumps(cfg))

    def poll(action, ok=True):
        proc = subprocess.run(
            [sys.executable, ROOT / "updater.py", action, config], capture_output=True, text=True
        )
        print(proc.stdout, proc.stderr, flush=True)
        assert (proc.returncode == 0) == ok
        return proc.stdout

    def arg(h):
        return "b64:" + base64.b64encode(bytes.fromhex(h)).decode()

    def call(acct, verb, *args, fail=False):
        flags = [opt for field in ("str:" + verb, *args) for opt in ("--app-arg", field)]
        cli("app", "call", "--app-id", app, "--from", acct, *flags, fail=fail)

    def gate(acct, h, until):
        call(acct, "gate", arg(h), "int:" + str(until))

    for v in (val, val2):
        cli("app", "optin", "--app-id", app, "--from", v)
    assert "No currently" in poll("apply")
    call(val, "approve", arg(target), arg(index.stem), fail=True)
    call(creator, "approve", arg(target), arg(index.stem))
    expiry = api.tip()[0] + 2500
    gate(val, target, expiry)
    call(creator, "remove", arg(target))
    assert "No currently" in poll("apply")
    call(creator, "approve", arg(target), arg(index.stem))
    assert "No currently" in poll("apply")
    gate(val, target, expiry)
    other = "01" * 32
    call(creator, "approve", arg(other), arg(index.stem))
    gate(val2, other, expiry)
    assert "conflicting" in poll("apply", False)
    call(val2, "cancel")
    assert "ready to apply" in poll("check")
    assert "Verified the installed" in poll("apply")
    assert "already installed" in poll("apply")
    assert not (state / "transaction.json").exists()


if __name__ == "__main__":
    main()
