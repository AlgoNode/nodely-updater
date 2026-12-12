#!/usr/bin/env python3
"""Serve canned algod REST answers for installer refusal tests.

Usage: fake-algod-api.py TOKEN SCENARIO_DIR
Prints the bound port on stdout, then serves until killed. SCENARIO_DIR holds
status.json, block.json, participation.json and account-<ADDRESS>.json; the
test rewrites them between cases, so every request reads the current files.
"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import sys
from urllib.parse import urlsplit

TOKEN, ROOT = sys.argv[1], Path(sys.argv[2])


def route(path):
    parts = urlsplit(path).path.strip("/").split("/")
    if parts == ["v2", "status"]:
        return "status.json"
    if parts == ["v2", "participation"]:
        return "participation.json"
    if len(parts) == 3 and parts[:2] == ["v2", "blocks"]:
        return "block.json"
    if len(parts) == 3 and parts[:2] == ["v2", "accounts"]:
        return f"account-{parts[2]}.json"
    if len(parts) == 3 and parts[:2] == ["v2", "applications"] and parts[2].isdigit():
        return f"app-{parts[2]}.json"
    return None


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        name = route(self.path)
        if self.headers.get("X-Algo-API-Token") != TOKEN:
            self.send_error(401)
            return
        if name is None or not (ROOT / name).is_file():
            self.send_error(404)
            return
        body = (ROOT / name).read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(server.server_address[1], flush=True)
server.serve_forever()
