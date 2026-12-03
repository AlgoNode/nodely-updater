"""Content-addressed, bounded downloads. Only regular, named node binaries are staged."""

import contextlib
import hashlib
import http.client
import json
import os
import platform
import shutil
import tarfile
import tempfile
import time
from pathlib import Path
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, build_opener

from protocol import Refused, digest, require, sha

MIB = 1024 * 1024
TOOLS = {
    "algod",
    "algoh",
    "algotmpl",
    "goal",
    "kmd",
    "algokey",
    "algocfg",
    "diagcfg",
    "carpenter",
    "catchpointdump",
    "netgoal",
    "catchupsrv",
    "msgpacktool",
    "node_exporter",
    "tealcut",
    "tealdbg",
}


def syncdir(path):
    if os.name == "posix":
        fd = os.open(path, os.O_RDONLY)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)


def atomic_json(path, data):
    with tempfile.NamedTemporaryFile("w", dir=path.parent, delete=False) as f:
        tmp = Path(f.name)
        try:
            json.dump(data, f)
            f.flush()
            os.fsync(f.fileno())
        except BaseException:
            tmp.unlink(missing_ok=True)
            raise
    try:
        os.replace(tmp, path)
        syncdir(path.parent)
    finally:
        tmp.unlink(missing_ok=True)


def secure_url(url):
    u = urlsplit(url)
    require(
        u.scheme == "https" and u.hostname and not u.username and not u.password and not u.fragment,
        "download URLs must use HTTPS",
    )
    return url


class TLSRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        secure_url(newurl)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def fetch(cache, checksum, urls, limit, opener=None):
    target = cache / digest(checksum)
    if target.exists():
        if target.stat().st_size <= limit and sha(target) == checksum:
            return target
        target.unlink()
    require(isinstance(urls, list) and 1 <= len(urls) <= 8, "one to eight mirrors required")
    client = opener or build_opener(TLSRedirect())
    errors = []
    for url in urls:
        secure_url(url)
        try:
            with contextlib.ExitStack() as cleanup:
                with (
                    client.open(url, timeout=20) as res,
                    tempfile.NamedTemporaryFile(dir=cache, delete=False) as f,
                ):
                    tmp = Path(f.name)
                    cleanup.callback(tmp.unlink, missing_ok=True)
                    length = res.headers.get("Content-Length")
                    require(length is None or 0 < int(length) <= limit, "invalid content length")
                    h, size, deadline = hashlib.sha256(), 0, time.monotonic() + 300
                    for chunk in iter(lambda: res.read(256 * 1024), b""):
                        size += len(chunk)
                        require(size <= limit and time.monotonic() < deadline, "download limit reached")
                        f.write(chunk)
                        h.update(chunk)
                    require(length is None or size == int(length), "truncated download")
                    require(h.hexdigest() == checksum, "content digest mismatch")
                    f.flush()
                    os.fsync(f.fileno())
                os.replace(tmp, target)
                syncdir(cache)
                return target
        except (OSError, ValueError, http.client.HTTPException, Refused) as exc:
            errors.append(f"{urlsplit(url).hostname}: {type(exc).__name__} {exc}")
    raise Refused("all mirrors failed: " + " | ".join(errors))


def platform_key(adapter):
    arch = {"amd64": "amd64", "x86_64": "amd64", "arm64": "arm64", "aarch64": "arm64"}
    return "-".join((platform.system().lower(), arch[platform.machine().lower()], adapter))


def extract_tools(archive, stage, windows=False):
    """Stream without extractall; ignore non-binary members and cap expansion."""
    suffix = ".exe" if windows else ""
    allowed = {n + suffix for n in TOOLS}
    seen, expanded = set(), 0
    with tarfile.open(archive, "r|gz") as tar:
        for index, m in enumerate(tar):
            expanded += max(m.size, 0)
            require(index < 4096 and expanded <= 1536 * MIB, "archive expansion limit")
            name = m.name.removeprefix("./")
            parts = name.split("/")
            require(
                not name.startswith("/") and ".." not in parts and "\\" not in name,
                "unsafe archive path",
            )
            if len(parts) != 2 or parts[0] != "bin" or parts[1] not in allowed:
                continue
            require(
                m.isfile() and parts[1] not in seen and 0 < m.size <= 384 * MIB,
                "invalid or duplicate binary member",
            )
            seen.add(parts[1])
            with tar.extractfile(m) as src, (stage / parts[1]).open("xb") as dst:
                shutil.copyfileobj(src, dst)
    require("algod" + suffix in seen and "goal" + suffix in seen, "missing algod or goal in archive")
    return sorted(seen)
