#!/usr/bin/env python3
"""Build a content-addressed manifest for an independently authenticated release."""

import argparse
import base64
import hashlib
import json
import re
import tempfile
from pathlib import Path

from artifacts import extract_tools, secure_url
from install import output
from protocol import digest, require, sha


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("artifact", type=Path)
    p.add_argument(
        "--platform", required=True, help="e.g. linux-amd64-deb, darwin-arm64-brew, windows-amd64-func"
    )
    p.add_argument("--version", required=True, help="algod version (major.minor.build)")
    p.add_argument(
        "--url", action="append", required=True, help="immutable artifact URL; repeat for mirrors"
    )
    p.add_argument("--signature", type=Path)
    p.add_argument("--signature-url", action="append")
    p.add_argument(
        "--extend", type=Path, help="copy the other platform entries from a previously built manifest"
    )
    p.add_argument("--formula", type=Path, help="exact upstream Homebrew formula")
    p.add_argument("--output", type=Path, required=True, help="directory served by the manifest mirror")
    args = p.parse_args()
    require(
        re.fullmatch(r"(linux|darwin|windows)-(amd64|arm64)-(deb|rpm|brew|func|archive)", args.platform),
        "unsupported platform key",
    )
    require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", args.version), "invalid version")
    osname, _, kind = args.platform.split("-")
    item = dict(
        version=args.version,
        channel="stable",
        sha256=sha(args.artifact),
        urls=[secure_url(u) for u in args.url],
    )
    if args.signature or kind in ("rpm", "deb"):
        require(args.signature and args.signature_url, "supply detached signature and immutable URL")
        item["signature"] = {
            "sha256": sha(args.signature),
            "urls": [secure_url(u) for u in args.signature_url],
        }
    if kind == "brew":
        require(args.formula is not None, "pass the exact tapped formula")
        item["formula_sha256"] = sha(args.formula)
        item["tap_commit"] = output("git", "-C", args.formula.parent, "rev-parse", "HEAD")
        require(
            not output(
                "git", "-C", args.formula.parent, "status", "--porcelain", "--", args.formula.name
            ),
            "formula has uncommitted changes",
        )
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        if kind == "rpm":
            item["package_version"] = output(
                "rpm", "-qp", "--qf", "%{VERSION}-%{RELEASE}", args.artifact
            )
            files = output("rpm", "-qp", "--qf", "[%{FILENAMES} %{FILEDIGESTS}\\n]", args.artifact)
            target = digest(dict(line.split(" ", 1) for line in files.splitlines())["/usr/bin/algod"])
        elif kind == "deb":
            item["package_version"] = output("dpkg-deb", "-f", args.artifact, "Version")
            output("dpkg-deb", "-x", args.artifact, folder)
            target = sha(folder / "usr/bin/algod")
        else:
            extract_tools(args.artifact, folder, osname == "windows")
            target = sha(folder / ("algod.exe" if osname == "windows" else "algod"))
    item["algod_sha256"] = target
    catalog = json.loads(args.extend.read_bytes()) if args.extend else {"schema": 1, "artifacts": {}}
    require(catalog["schema"] == 1 and isinstance(catalog["artifacts"], dict), "invalid base manifest")
    catalog["artifacts"][args.platform] = item
    raw = (json.dumps(catalog, sort_keys=True, indent=2) + "\n").encode()
    manifest = hashlib.sha256(raw).hexdigest()
    args.output.mkdir(parents=True, exist_ok=True)
    (args.output / (manifest + ".json")).write_bytes(raw)
    for name, value in (("algod", target), ("manifest", manifest)):
        print(name, value, "b64:" + base64.b64encode(bytes.fromhex(value)).decode())


if __name__ == "__main__":
    main()
