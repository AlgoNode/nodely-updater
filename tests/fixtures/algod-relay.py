"""Loopback TLS relay to one disposable peer for the scheduled recovery test."""
import http.client
import json
import ssl
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

lab, data = map(Path, sys.argv[1:3])
name = sys.argv[3]


class Relay(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.headers.get("X-Algo-API-Token") or self.path.startswith("/v2/participation"):
            self.send_error(403)
            return
        port = int((data / "algod.net").read_text().strip().split(":")[-1])
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=8)
        try:
            conn.request("GET", self.path, headers={"X-Algo-API-Token": (data / "algod.token").read_text().strip()})
            reply = conn.getresponse()
            body = reply.read()
            if self.path.endswith("/hash") and name == "secondary" and (lab / "diverge").exists():
                body = json.dumps({"blockHash": "A" * 52}).encode()
            self.send_response(reply.status)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        finally:
            conn.close()

    def log_message(self, fmt, *args):
        with (lab / (name + ".requests")).open("a") as out:
            print(self.path, file=out)


with ThreadingHTTPServer(("127.0.0.1", 0), Relay) as server:
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(lab / "cert.pem", lab / "key.pem")
    server.socket = tls.wrap_socket(server.socket, server_side=True)
    (lab / (name + ".port")).write_text(str(server.server_port))
    server.serve_forever()
