#!/usr/bin/env python3
"""Identify the running node's installation and print an operator configuration."""

import argparse
import json
import os
import platform
import shutil
import sys
from pathlib import Path
from urllib.parse import urlsplit

from artifacts import secure_url
from install import daemon, pid_of, process_exe, run
from protocol import Algod, Refused, address, require


def discover(data, binary=None):
    pid = pid_of({"data_dir": data})
    exe = process_exe(pid)
    require(
        exe.is_absolute() and exe.name.lower() == daemon(), "algod.pid does not identify a live algod"
    )
    bindir = binary or exe.parent
    require((bindir / daemon()).samefile(exe), "binary directory differs from live process")
    funcroot = os.getenv("FUNC_DATA_DIR")
    standard = {
        "Linux": "/usr/share/func",
        "Darwin": "/usr/local/share/func",
        "Windows": str(Path(os.getenv("ProgramData", "C:/ProgramData")) / "func"),
    }
    root = Path(funcroot or standard[platform.system()])
    if (root / "bin").resolve() == bindir.resolve():
        return "func", bindir
    if platform.system() == "Linux":
        for name, tool, args in (
            ("deb", "dpkg-query", ["-S", exe]),
            ("rpm", "rpm", ["-qf", "--qf", "%{NAME}", exe]),
        ):
            if shutil.which(tool):
                res = run(tool, *args, check=False)
                if res.returncode == 0 and res.stdout.split(": ")[0].strip() == "algorand":
                    return name, bindir
    if platform.system() == "Darwin" and shutil.which("brew"):
        result = run("brew", "--prefix", "algorandfoundation/node/algorand", check=False)
        opt = Path(result.stdout.strip()) / "bin"
        if result.returncode == 0 and (opt / "algod").exists() and (opt / "algod").samefile(exe):
            return "brew", opt
    require(os.name != "nt", "expected a native Windows FUNC node")
    return "archive", bindir


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--data-dir", type=Path, required=True)
    p.add_argument("--binary-dir", type=Path)
    p.add_argument("--state-dir", type=Path, required=True)
    p.add_argument("--app-id", type=int, required=True)
    p.add_argument("--creator", required=True)
    p.add_argument(
        "--genesis-hash", required=True, help="independently verified base64 network genesis hash"
    )
    p.add_argument("--mirror", action="append", required=True)
    p.add_argument("--keyring", type=Path)
    p.add_argument("--nodekit", type=Path, help="use this NodeKit executable for its managed service")
    p.add_argument("--controller", choices=["systemd", "goal", "launchd", "windows"])
    p.add_argument("--unit", default="algorand.service")
    p.add_argument("--label")
    p.add_argument("--algod-url", help="override the numeric loopback URL derived from algod.net")
    args = p.parse_args()
    data = args.data_dir.resolve(strict=True)
    kind, binary = discover(data, args.binary_dir)
    port = urlsplit("//" + (data / "algod.net").read_text().strip()).port
    cfg = {
        "adapter": kind,
        "binary_dir": str(binary),
        "data_dir": str(data),
        "state_dir": str(args.state_dir.resolve()),
        "creator": address(args.creator),
        "app_id": args.app_id,
        "algod_url": args.algod_url or f"http://127.0.0.1:{port}",
        "follow_algod_port": args.algod_url is None,
        "token_file": str(data / "algod.admin.token"),
        "genesis_hash": args.genesis_hash,
        "manifest_mirrors": [secure_url(u) for u in args.mirror],
    }
    if args.nodekit:
        require(
            not args.controller and kind in ("deb", "rpm", "brew"),
            "NodeKit requires a package-managed node",
        )
        cfg.update(controller="nodekit", nodekit=str(args.nodekit.resolve(strict=True)))
    elif args.controller:
        cfg["controller"] = args.controller
    elif kind == "func":
        cfg["controller"] = {"Linux": "systemd", "Darwin": "launchd", "Windows": "windows"}[
            platform.system()
        ]
    elif kind in ("deb", "rpm") and Path("/run/systemd/system").is_dir():
        cfg["controller"] = "systemd"
    else:
        raise Refused("specify --controller for this installation")
    if cfg["controller"] == "systemd":
        cfg["unit"] = args.unit
    if cfg["controller"] == "launchd":
        require(args.label or kind == "func", "supply the launch daemon label")
        cfg["label"] = args.label or "func.algorand"
    if kind in ("deb", "rpm") or args.keyring:
        require(args.keyring, "supply the trusted release --keyring")
        cfg["release_keyring"] = str(args.keyring.resolve(strict=True))
        cfg["require_signature"] = True
    # Inspect the actual network, contract, token scope, participation keys and service.
    api = Algod(cfg)
    from updater import verify_layout

    api.use_verified_port(verify_layout(cfg))
    gate, _, _ = api.decision()
    print(
        f"Detected {kind}, {cfg['controller']}; active target {gate[0] if gate else 'none'}",
        file=sys.stderr,
    )
    print(json.dumps(cfg, indent=2))


if __name__ == "__main__":
    main()
