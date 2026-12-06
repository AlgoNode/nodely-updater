"""Run production apply against controlled algod responses from a systemd timer."""
import base64
import hashlib
import json
import os
import platform
from pathlib import Path
import shutil
import ssl
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote

root = Path(__file__).resolve().parents[1]
lab = Path(sys.argv[2])
vectors = json.loads((root / "tests/fixtures/gates.json").read_text())
programs = json.loads((root / "tests/fixtures/programs.json").read_text())
policy = json.loads((root / "release-sources.json").read_text())["mainnet_recovery"]
creator = "A" * 58


def serve():
    def handler(source):
        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                path = self.path
                local = source == "local"
                token = self.headers.get("X-Algo-API-Token")
                if (local and token != "fixture") or (not local and token):
                    self.send_error(403)
                    return
                case = json.loads((lab / "case").read_text())
                v = case["vector"]
                fault = case["fault"]
                remote = not local
                second = source == "second"
                r = 5 if local and case["stalled"] else 10
                if local and fault == "zero-round":
                    r = 0
                if second and fault == "round":
                    r += 1
                status = 200
                a = v["approved"]
                h = case["time"]
                if local and fault == "local-stale" or remote and fault == "remote-stale":
                    h -= 180
                if fault == "future-header":
                    h += 300
                with (lab / "requests").open("a") as out:
                    print(source, path, file=out)
                if remote and path == "/v2/participation":
                    self.send_error(403)
                    return
                if remote and fault == source + "-down" or local and fault == "inventory-down" and path == "/v2/participation":
                    status, payload = 503, {}
                elif path == "/versions":
                    payload = {"genesis_hash_b64": "bad" if fault == "genesis" and remote else policy["genesis_hash"],
                               "build": {"major": 5, "minor": 0, "build_number": 5, "channel": "stable"}}
                elif path == "/v2/status":
                    if remote and fault == "behind":
                        r = 4
                    payload = {"last-round": r, "catchup-time": int(fault == "catchup" and local),
                               "time-since-last-round": 1, "stopped-at-unsupported-round": local and case["stalled"]}
                    if local and fault == "invalid-status":
                        payload["last-round"] = "invalid"
                    if local and fault == "catchpoint":
                        payload["catchpoint"] = "10#fixture"
                elif path.endswith("/hash"):
                    payload = {"blockHash": ("B" if second and fault == "hash" else "A") * 52}
                elif path.startswith("/v2/blocks/"):
                    payload = {"block": {"rnd": r, "ts": None if fault == "invalid-header" else h}}
                elif path == "/v2/applications/1":
                    payload = {"id": 2 if fault == "app-id" else 1, "params": {
                        **programs, "creator": "B" * 58 if fault == "creator" else creator, "global-state": a}}
                    if fault == "program":
                        payload["params"]["approval-program"] = "AQ=="
                    if fault == "cycle-bad":
                        payload["params"]["global-state"] = []
                    if second and fault == "cycle-disagree":
                        next(e for e in a if e["key"] == "Y3ljbGU=")["value"]["uint"] += 2
                elif path == "/v2/ledger/supply":
                    payload = {"current_round": r, "online-stake": 1000000000}
                elif path.startswith("/v2/applications/1/box?"):
                    name = unquote(path.split("b64:", 1)[1])
                    key = base64.b64encode(base64.b64decode(name)[1:]).decode()
                    entry = next((e for e in a if e["key"] == key), None)
                    if entry and fault != "removed":
                        payload = {"round": r, "name": name, "value": entry["value"]["bytes"]}
                    else:
                        status, payload = 404, {"message": "box not found"}
                elif path == "/v2/participation":
                    payload = v["keys"]
                elif path.startswith("/v2/accounts/"):
                    addr = path.split("/")[3].split("?")[0]
                    item = v["accounts"].get(addr) or {}
                    state = item.get("app-local-state")
                    if path.endswith("/applications/1"):
                        if state:
                            payload = item
                        else:
                            status, payload = 404, {"message": "account application info not found"}
                    else:
                        states = [state] if state and not (second and fault == "revoked") else []
                        payload = {"address": addr, "round": r + int(second and fault == "unstable"),
                                   "status": v.get("accountStatus", "Online"), "amount": 20000000 if fault == "stake-growth" else 500000,
                                   "participation": v["registration"], "apps-local-state": states,
                                   "total-apps-opted-in": len(states)}
                        if fault == "suspended":
                            payload.update(json.loads((root / "tests/fixtures/suspended-account.json").read_text()))
                        if second and fault == "registration":
                            payload["participation"] = None
                        if second and fault == "partial":
                            payload["total-apps-opted-in"] += 1
                else:
                    status, payload = 404, {}
                body = json.dumps(payload).encode()
                self.send_response(status)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        return Handler

    servers = []
    for source in ("local", "first", "second"):
        server = ThreadingHTTPServer(("127.0.0.1", 0), handler(source))
        if source != "local":
            tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            tls.load_cert_chain(lab / "cert.pem", lab / "key.pem")
            server.socket = tls.wrap_socket(server.socket, server_side=True)
        (lab / (source + ".port")).write_text(str(server.server_port))
        threading.Thread(target=server.serve_forever, daemon=True).start()
        servers.append(server)
    with (lab / "data/algod.lock").open("a"):
        (lab / "data/algod.pid").write_text(str(os.getpid()))
        (lab / "data/algod.net").write_text("127.0.0.1:" + (lab / "local.port").read_text())
        threading.Event().wait()


def suite():
    key = base64.b64encode(hashlib.sha256((lab / "bin/algod").read_bytes()).digest()).decode()
    zero = base64.b64encode(bytes(32)).decode()

    def apply(name, vec, fault="", stalled=False, recovery=False, expect="target", message="", overrides=None, manifest=None):
        changed = json.loads(json.dumps(vec).replace('"' + zero + '"', '"' + key + '"'))
        if manifest is not None:
            raw = json.dumps(manifest).encode()
            digest = hashlib.sha256(raw).digest()
            (lab / "state/cache" / digest.hex()).write_bytes(raw)
            original = base64.b64encode(bytes(64)).decode()
            binding = base64.b64encode(bytes(32) + digest).decode()
            data = json.dumps(vec).replace(original, binding)
            if fault in ("staging-space", "install-space"):
                item = next(iter(manifest["artifacts"].values()))
                target = base64.b64encode(bytes.fromhex(item["algod_sha256"])).decode()
                data = data.replace('"' + zero + '"', '"' + target + '"')
            changed = json.loads(data)
        (lab / "case").write_text(json.dumps({"vector": changed, "fault": fault, "stalled": stalled, "time": int(time.time())}))
        (lab / "requests").write_text("")
        config = json.loads((lab / "base.json").read_text())
        config["mainnet_recovery"] = recovery
        config.update(overrides or {})
        (lab / "node.json").write_text(json.dumps(config))
        result = subprocess.run([root / "updater.sh", "apply", lab / "node.json"], text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
        msg = {"target": "Approved daemon already installed", "closed": "No currently authorized release", "error": message}[expect]
        assert (result.returncode != 0) == (expect == "error") and msg.lower() in result.stdout.lower(), (name, result.stdout)
        requests = (lab / "requests").read_text()
        fallback = stalled or fault in ("catchup", "local-stale", "catchpoint", "zero-round")
        if fallback and recovery and fault != "inventory-down":
            assert "first /versions" in requests and "second /versions" in requests, name
        else:
            assert "first " not in requests and "second " not in requests, name
        assert not (lab / "state/transaction.json").exists(), name
        print("PASS", name, "-", msg, flush=True)

    for vector in vectors["cases"]:
        v = vectors["base"] | vector
        for stalled in (False, True):
            apply(v["name"] + ("/two-rpc" if stalled else "/local"), v, stalled=stalled, recovery=stalled,
                  expect=v["expect"], message=v.get("error", ""))
    base = vectors["base"]
    rpc_errors = {
        "hash": "disagree on the block hash", "round": "consistent ledger round",
        "genesis": "unexpected public network", "remote-stale": "stale or behind", "behind": "stale or behind",
        "first-down": "HTTP 503", "second-down": "HTTP 503", "unstable": "consistent ledger round",
        "partial": "invalid public account state", "revoked": "disagree on validator authorization",
        "registration": "disagree on validator registration", "cycle-disagree": "disagree on the governance cycle",
    }
    for fault, message in rpc_errors.items():
        apply(fault, base, fault, True, True, "error", message)
    local_errors = {
        "app-id": "unexpected application", "creator": "unexpected application", "program": "unrecognized contract",
        "cycle-bad": "invalid governance cycle", "inventory-down": "HTTP 503",
        "future-header": "block timestamp is in the future", "invalid-header": "invalid block header",
        "invalid-status": "invalid algod status",
    }
    for fault, message in local_errors.items():
        apply(fault, base, fault, recovery=True, expect="error", message=message)
    for fault in ("removed", "stake-growth"):
        apply(fault, base, fault, expect="closed")
    apply("suspended-two-rpc", base, "suspended", True, True)
    apply("healthy-recovery-enabled", base, recovery=True)
    apply("stalled-standard", base, stalled=True, expect="error", message="node stalled or catching up")
    for fault in ("catchup", "local-stale", "catchpoint", "zero-round"):
        apply(fault + "-two-rpc", base, fault, recovery=True)
    expired = {"algod_url": "http://127.0.0.1:1", "follow_algod_port": False}
    apply("pinned-port-changed", base, overrides=expired, expect="error", message="port changed")
    apply("discovered-port-changed", base, overrides=expired | {"follow_algod_port": True})
    apply("ineligible-network", base, recovery=True, overrides={"genesis_hash": zero},
          expect="error", message="missing matching mainnet recovery endpoints")
    apply("unsupported-controller", base, overrides={"controller": "launchd"}, expect="error", message="unsupported adapter/controller")
    apply("wrong-local-network", base, overrides={"genesis_hash": zero}, expect="error", message="unexpected network/build")
    apply("missing-platform", base, manifest={"schema": 1, "artifacts": {}}, expect="error", message="missing platform")
    for name, version, channel, target in (
        ("downgrade", "4.9.9", "stable", "0" * 64), ("same-version-new-bytes", "5.0.5", "stable", "0" * 64),
        ("unstable-channel", "5.1.1", "beta", "0" * 64), ("wrong-daemon", "5.1.1", "stable", "f" * 64),
    ):
        item = {"version": version, "channel": channel, "algod_sha256": target}
        arch = {"x86_64": "amd64", "aarch64": "arm64"}[platform.machine()]
        apply(name, base, manifest={"schema": 1, "artifacts": {f"linux-{arch}-archive": item}},
              expect="error", message="release mismatch or downgrade")
    if (lab / "artifact-path").exists():
        manifest = json.loads(next((lab / "catalog").glob("*.json")).read_text())
        item = next(iter(manifest["artifacts"].values()))
        shutil.copyfile((lab / "artifact-path").read_text().strip(), lab / "state/cache" / item["sha256"])
        for fault, message in (("staging-space", "insufficient staging space"), ("install-space", "insufficient installation space")):
            apply(fault, base, fault, manifest=manifest, expect="error", message=message)
    print("SCHEDULED LEDGER SUITE PASSED", flush=True)


if __name__ == "__main__":
    if sys.argv[1] == "serve":
        serve()
    else:
        suite()
