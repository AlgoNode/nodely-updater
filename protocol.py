"""Read-only local algod client and validator authorization policy."""

import base64
import hashlib
import ipaddress
import json
import re
import time
from pathlib import Path
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener


class Refused(RuntimeError):
    pass


def require(condition, message):
    if not condition:
        raise Refused(message)


def uint(value):
    require(type(value) is int and 0 <= value < 2**64, "invalid unsigned integer")
    return value


def b64(value):
    return base64.b64decode(value, validate=True)


def digest(value):
    require(isinstance(value, str) and re.fullmatch("[0-9a-f]{64}", value), "invalid SHA-256")
    return value


def sha(path):
    h = hashlib.sha256()
    with Path(path).open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def address(value):
    require(re.fullmatch("[A-Z2-7]{58}", value), "malformed participation address")
    raw = base64.b32decode(value + "=" * 6)
    require(hashlib.new("sha512_256", raw[:32]).digest()[-4:] == raw[32:], "bad address checksum")
    return value


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


class Algod:
    def __init__(self, cfg):
        url = urlsplit(cfg["algod_url"])
        require(
            url.scheme == "http"
            and ipaddress.ip_address(url.hostname).is_loopback
            and url.port
            and not (url.username or url.password or url.query or url.fragment)
            and url.path in ("", "/"),
            "algod_url must be a numeric loopback HTTP endpoint",
        )
        self.base = cfg["algod_url"].rstrip("/")
        self.client = build_opener(ProxyHandler({}), NoRedirect())
        self.cfg = cfg

    def use_verified_port(self, port):
        host = urlsplit(self.cfg["algod_url"]).hostname
        authority = f"[{host}]" if ":" in host else host
        self.base = f"http://{authority}:{port}"

    def get(self, route, missing=False):
        token = Path(self.cfg["token_file"]).read_text().strip()
        require(bool(token), "empty algod token")
        req = Request(self.base + route, headers={"X-Algo-API-Token": token})
        try:
            with self.client.open(req, timeout=12) as res:
                body = res.read(8 * 1024 * 1024 + 1)
                require(len(body) <= 8 * 1024 * 1024, "algod response too large")
                return json.loads(body)
        except HTTPError as exc:
            with exc:
                if missing and exc.code == 404:
                    if json.loads(exc.read(4096)).get("message") == "account application info not found":
                        return {}
                raise Refused(f"algod {route} returned HTTP {exc.code}") from exc

    def tip(self):
        ver = self.get("/versions")
        require(
            len(b64(self.cfg["genesis_hash"])) == 32
            and ver["genesis_hash_b64"] == self.cfg["genesis_hash"],
            "unexpected genesis hash",
        )
        status = self.get("/v2/status")
        rnd = uint(status["last-round"])
        require(
            rnd
            and not status.get("catchpoint")
            and uint(status["catchup-time"]) == 0
            and uint(status["time-since-last-round"]) < 120_000_000_000,
            "node is catching up or stalled",
        )
        block = self.get(f"/v2/blocks/{rnd}?format=json&header-only=true")["block"]
        require(
            block["rnd"] == rnd and -30 <= time.time() - uint(block["ts"]) <= 120,
            "local ledger tip is stale or system clock is incorrect",
        )
        build = ver["build"]
        return rnd, tuple(uint(build[k]) for k in ("major", "minor", "build_number")), build["channel"]

    def decision(self):
        # Global state and account endpoints return the node's latest round. Retry a read
        # that straddled a block so that a decision never combines gates from different rounds.
        for _ in range(4):
            rnd, version, channel = self.tip()
            targets = self._targets(rnd)
            if self.get("/v2/status")["last-round"] == rnd:
                require(len(targets) <= 1, "conflicting validator gates")
                return next(iter(targets), None), version, channel
        raise Refused("ledger advanced throughout authorization reads; retry next poll")

    def _targets(self, rnd):
        app = uint(self.cfg["app_id"])
        require(app > 0, "app_id must be positive")
        params = self.get(f"/v2/applications/{app}")
        require(params["id"] == app, "wrong application")
        params = params["params"]
        for key, expected in PROGRAMS.items():
            require(
                hashlib.sha256(b64(params[key])).hexdigest() == expected,
                "unrecognized contract bytecode",
            )
        require(params["creator"] == self.cfg["creator"], "unexpected app creator")
        approved = kv(params.get("global-state", []))
        keys = self.get("/v2/participation")
        require(isinstance(keys, list), "invalid participation response")
        accounts = {}
        for record in keys:
            acct = address(record["address"])
            key = record["key"]
            first = max(uint(key["vote-first-valid"]), uint(record.get("effective-first-valid", 0)))
            last = min(uint(key["vote-last-valid"]), uint(record.get("effective-last-valid", 2**64 - 1)))
            accounts.setdefault(acct, []).append((first, last))
        targets = set()
        for acct, windows in sorted(accounts.items()):
            info = self.get(f"/v2/accounts/{acct}/applications/{app}", missing=True)
            local = info.get("app-local-state")
            if local is None:
                continue
            observed = uint(info["round"])
            require(observed >= rnd and local["id"] == app, "inconsistent account application read")
            fields = kv(local.get("key-value", []))
            if b"target" not in fields or not any(a <= observed <= z for a, z in windows):
                continue
            target, binding = fields[b"target"], fields[b"approval"]
            require(
                isinstance(target, bytes)
                and len(target) == 32
                and isinstance(binding, bytes)
                and len(binding) == 64,
                "malformed gate",
            )
            if observed <= uint(fields[b"until"]) and approved.get(target) == binding:
                targets.add((target.hex(), binding.hex()))
        return targets


def kv(entries):
    result = {}
    for entry in entries:
        k, v = b64(entry["key"]), entry["value"]
        require(k not in result and v["type"] in (1, 2), "invalid app state")
        result[k] = b64(v["bytes"]) if v["type"] == 1 else uint(v["uint"])
    return result


PROGRAMS = {
    "approval-program": "08e9474a9a36438f25e4ba8ba8002e2e41a9da00803ba6046ecb4ef27820d198",
    "clear-state-program": "231654048e28b40e1a7d043b5ebd2f998843458fba11c2bc5891bb97bfc27c0b",
}
