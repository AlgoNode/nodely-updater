"""Loopback algod fixture for the Linux configure/check entry points."""
import json
import os
import sys
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

data = Path(sys.argv[1])
programs = json.loads((Path(__file__).parent / "fixtures/programs.json").read_text())
genesis = (data / "genesis-hash").read_text().strip()
creator = "A" * 58


class Algod(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.headers.get("X-Algo-API-Token") != "fixture":
            self.send_error(403)
            return
        routes = {
            "/versions": {"genesis_hash_b64": genesis, "build": {
                "major": 5, "minor": 1, "build_number": 1, "channel": "stable"}},
            "/v2/status": {"last-round": 10, "catchup-time": 0, "time-since-last-round": 0},
            "/v2/blocks/10?format=json&header-only=true": {"block": {"rnd": 10, "ts": int(time.time())}},
            "/v2/applications/1": {"id": 1, "params": {"creator": creator, **programs,
                "global-state": [{"key": "Y3ljbGU=", "value": {"type": 2, "uint": 0}}]}},
            "/v2/participation": None,
        }
        if (data / "keys.json").exists():
            routes["/v2/participation"] = json.loads((data / "keys.json").read_text())
        if (data / "account.json").exists():
            account = json.loads((data / "account.json").read_text())
            routes[f"/v2/accounts/{account['address']}?exclude=all"] = account
            route = f"/v2/accounts/{account['address']}/applications/1"
            if (data / "optin.json").exists():
                routes[route] = json.loads((data / "optin.json").read_text())
            elif self.path == route:
                self.send_response(404)
                self.end_headers()
                self.wfile.write(b'{"message":"account application info not found"}')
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
