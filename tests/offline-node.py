"""Loopback algod fixture for the Linux configure/check entry points."""
import base64
import hashlib
import json
import os
import sys
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import quote

data = Path(sys.argv[1])
programs = json.loads((Path(__file__).parent / "fixtures/v051-programs.json").read_text())
genesis = (data / "genesis-hash").read_text().strip()
creator = "A" * 58


class Algod(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/versions" and self.headers.get("X-Algo-API-Token") != "fixture":
            self.send_error(403)
            return
        routes = {
            "/versions": {"genesis_hash_b64": genesis, "build": {
                "major": 5, "minor": 1, "build_number": 1, "channel": "stable"}},
            "/v2/status": {"last-round": 10, "catchup-time": 0, "time-since-last-round": 0},
            "/v2/blocks/10?format=json&header-only=true": {"block": {"rnd": 10, "ts": int(time.time())}},
            "/v2/applications/1": {"id": 1, "params": {"creator": creator, **programs,
                "global-state": [{"key": "Y3ljbGU=", "value": {"type": 2, "uint": 0}},
                                 {"key":"ZGVsZWdhdGlvbg==","value":{"type":2,"uint":2}}]}},
            "/v2/participation": None,
        }
        if (data / "keys.json").exists():
            routes["/v2/participation"] = json.loads((data / "keys.json").read_text())
        if (data / "account.json").exists():
            account = json.loads((data / "account.json").read_text())
            routes[f"/v2/accounts/{account['address']}?exclude=all"] = account
            grant = bytes.fromhex("11"*32)
            name = base64.b64encode(grant).decode()
            grant_route = "/v2/applications/2/box?name=b64:" + quote(name, safe="")
            if (data / "grant.active").exists():
                member = base64.b32decode(account["address"] + "======")[:32]
                node_key = b"n" + hashlib.sha256(member).digest()
                scope = hashlib.sha256(b"NodeUp/v1" + (1).to_bytes(8, "big") + node_key).digest()
                record = member + bytes.fromhex("22"*32) + scope + (100).to_bytes(8,"big") + b"\x01"
                routes[grant_route] = {"round":10,"name":name,"value":base64.b64encode(record).decode()}
            if "/box?name=" in self.path and self.path not in routes:
                self.send_response(404)
                self.end_headers()
                self.wfile.write(b'{"message":"box not found"}')
                return
        if self.path not in routes:
            self.send_error(404)
            return
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(routes[self.path]).encode())

    def log_message(self, *args):
        pass


with (data / "algod.lock").open("a"), HTTPServer(("127.0.0.1", 0), Algod) as server:
    (data / "algod.pid").write_text(str(os.getpid()))
    (data / "algod.admin.token").write_text("fixture")
    (data / "algod.net").write_text(f"127.0.0.1:{server.server_port}")
    server.serve_forever()
