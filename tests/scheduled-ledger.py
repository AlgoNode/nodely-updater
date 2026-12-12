"""Run production apply against controlled algod responses from a systemd timer."""
import base64
import hashlib
import json
import os
import platform
import shutil
import ssl
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import quote, unquote

root = Path(__file__).resolve().parents[1]
lab = Path(sys.argv[2])
vectors = json.loads((root / "tests/fixtures/gates.json").read_text())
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
                    programs = json.loads((root / "tests/fixtures" / case.get("programs", "v051-programs.json")).read_text())
                    payload = {"id": 2 if fault == "app-id" else 1, "params": {
                        **programs, "creator": "B" * 58 if fault == "creator" else creator, "global-state": a}}
                    if case.get("programs") == "programs.json":
                        # The current program is upgradable: it reports interface 2 and is bound to its registry.
                        state = dict(vectors["upgrades"]["state"])
                        if case.get("pending"):
                            state.update(next(c for c in vectors["upgrades"]["cases"] if c["name"] == "pending_all")["state"])
                        payload["params"]["global-state"] = a + [{"key": k, "value": e} for k, e in state.items()]
                    if fault == "program":
                        # An unknown program without an interface number.
                        payload["params"]["approval-program"] = "AQ=="
                    if fault == "cycle-bad":
                        payload["params"]["global-state"] = []
                    if second and fault == "cycle-disagree":
                        next(e for e in a if e["key"] == "Y3ljbGU=")["value"]["uint"] += 2
                elif path == "/v2/applications/2":
                    payload = {"id": 2, "params": {**vectors["upgrades"]["registry_programs"],
                                                   "global-state": [{"key": k, "value": e} for k, e in vectors["upgrades"]["registry"].items()]}}
                elif path == "/v2/ledger/supply":
                    payload = {"current_round": r, "online-stake": 1000000000}
                elif "/box?name=b64:" in path:
                    app = int(path.split("/")[3])
                    name = unquote(path.split("b64:", 1)[1])
                    boxes = v["faultBoxes"]["revoked"] if second and fault == "revoked" else v["boxes"]
                    entry = next((e for e in boxes if e["app"] == app and e["name"] == name), None)
                    if entry and not (fault == "removed" and entry["role"] == "release"):
                        payload = {"round": r, "name": name, "value": entry["value"]}
                    else:
                        status, payload = 404, {"message": "box not found"}
                elif path == "/v2/participation":
                    payload = v["keys"]
                elif path.startswith("/v2/accounts/"):
                    addr = path.split("/")[3].split("?")[0]
                    payload = {"address": addr, "round": r + int(second and fault == "unstable"),
                               "status": v.get("accountStatus", "Online"), "amount": 20000000 if fault == "stake-growth" else 500000,
                               "participation": v["registration"] if v["accounts"].get(addr) else None}
                    if fault == "suspended":
                        payload.update(json.loads((root / "tests/fixtures/suspended-account.json").read_text()))
                    if second and fault == "registration":
                        payload["participation"] = None
                    if second and fault == "partial":
                        del payload["address"]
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


def platform_key():
    return "linux-" + {"x86_64": "amd64", "aarch64": "arm64"}[platform.machine()] + "-archive"


def suite(action="apply"):
    key = base64.b64encode(hashlib.sha256((lab / "bin/algod").read_bytes()).digest()).decode()
    zero = base64.b64encode(bytes(32)).decode()

    def apply(name, vec, fault="", stalled=False, recovery=False, expect="target", message="", overrides=None, manifest=None,
              action="apply", programs="v051-programs.json", pending=False):
        changed = json.loads(json.dumps(vec))
        target = base64.b64decode(key)
        binding = bytes(64)
        digest = bytes(32)
        if manifest is not None:
            raw = json.dumps(manifest).encode()
            digest = hashlib.sha256(raw).digest()
            for path in (lab / "state", lab / "state/cache"):
                path.mkdir(mode=0o700, exist_ok=True)
            (lab / "state/cache" / digest.hex()).write_bytes(raw)
            binding = bytes(32) + digest
            target = bytes(32)
            if fault in ("staging-space", "install-space"):
                item = next(iter(manifest["artifacts"].values()))
                target = bytes.fromhex(item["algod_sha256"])
        # The current program keeps a kind byte at 112 in the permit, flags, version and
        # platform mask after the binding, and a flags byte and platform masks in the proposal.
        current = programs == "programs.json"
        for boxes in [changed["boxes"], *changed["faultBoxes"].values()]:
            for box in boxes:
                if box["role"] == "release":
                    box["name"] = base64.b64encode(b"t" + target).decode()
                    box["value"] = base64.b64encode(binding + (bytes(25) + (1).to_bytes(8, "big") if current else b"")).decode()
                elif box["role"] == "permit":
                    # The current program reads the permit layout of the proposal vectors.
                    record = base64.b64decode(vectors["proposals"]["permit"] if current else box["value"])
                    tail = record[96:112] + b"\0" + record[112:] if current else record[96:]
                    box["value"] = base64.b64encode(target + binding + tail).decode()
                elif box["role"] == "proposal":
                    box["name"] = base64.b64encode(b"p" + digest + (b"\0" if current else b"")).decode()
                    if current:
                        value = base64.b64decode(box["value"])
                        value += b"".join((1 << i).to_bytes(8, "big") for i in range((len(value) - 24) // 32))
                        box["value"] = base64.b64encode(value).decode()
        (lab / "case").write_text(json.dumps({"vector": changed, "fault": fault, "stalled": stalled, "time": int(time.time()),
                                              "programs": programs, "pending": pending}))
        (lab / "requests").write_text("")
        config = json.loads((lab / "base.json").read_text())
        config["mainnet_recovery"] = recovery
        config.update(overrides or {})
        (lab / "node.json").write_text(json.dumps(config))
        installed = (lab / "bin/algod").read_bytes()
        result = subprocess.run([root / "updater.sh", action, lab / "node.json"], text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90, check=False)
        msg = {"target": "Approved daemon already installed", "closed": "No currently authorized release",
               "preview": "Planned actions", "error": message}[expect]
        assert (result.returncode != 0) == (expect == "error") and msg.lower() in result.stdout.lower(), (name, result.stdout)
        requests = (lab / "requests").read_text()
        fallback = stalled or fault in ("catchup", "local-stale", "catchpoint", "zero-round")
        if fallback and recovery and action == "preview" and fault != "inventory-down":
            assert "first /versions" in requests and "second /versions" in requests, name
        else:
            assert "first " not in requests and "second " not in requests, name
        assert not (lab / "state/transaction.json").exists(), name
        assert (lab / "bin/algod").read_bytes() == installed, name
        print("PASS", name, "-", msg, flush=True)
        return result.stdout

    # The current program installs only a binary listed in the proposal p||manifest for the manifest's version.
    # The base proposal names 5.1.2 and the zero digest that every manifest case approves.
    def proposals():
        for case in vectors["proposals"]["cases"]:
            if case["name"] not in ("missing", "target_not_listed"):
                continue
            fixture = json.loads(json.dumps(vectors["base"]))
            if case["proposal"] is None:
                fixture["boxes"] = [b for b in fixture["boxes"] if b["role"] != "proposal"]
            else:
                next(b for b in fixture["boxes"] if b["role"] == "proposal")["value"] = case["proposal"]
            apply("preview-" + case["name"], fixture, action="preview", programs="programs.json",
                  expect="error", message="release proposal mismatch", manifest={"schema": 1, "artifacts": {
                      platform_key(): {"version": "5.1.2", "algod_sha256": "0" * 64}}})
        for version, message in (("5.1.3", "release proposal mismatch"),
                                 ("5.1.2", "asset or signature URL is outside the local release whitelist")):
            item = {"version": version, "channel": "stable", "algod_sha256": "0" * 64, "sha256": "1" * 64}
            manifest = {"schema": 1, "artifacts": {platform_key(): item}}
            apply("preview-" + version, vectors["base"], action="preview", manifest=manifest,
                  programs="programs.json", expect="preview" if version == "5.1.2" else "error", message=message)
            out = apply("proposal-" + version + "/" + action, vectors["base"], manifest=manifest,
                        action=action, programs="programs.json", expect="error", message=message, pending=True)
            # Every pending upgrade decision of the gate is shown by the poll.
            expected = next(c for c in vectors["upgrades"]["cases"] if c["name"] == "pending_all")["lines"]
            shown = [line for line in out.splitlines() if "upgrade" in line and ("pending" in line or "given up" in line)]
            assert [line.split(" ", 1)[1] for line in shown] == expected, out
            box = base64.b64encode(b"p" + hashlib.sha256(json.dumps(manifest).encode()).digest() + b"\0").decode()
            assert "local /v2/applications/1/box?name=b64:" + quote(box, safe="") in (lab / "requests").read_text(), version
            assert any(line.endswith("Stopped: " + message) for line in out.splitlines()), out
            assert (version == "5.1.2") != ("release proposal mismatch" in out), out
            assert not (lab / "state/work").exists(), version

    # Under apply, each pending decision is sent once as an UpgradePending event and
    # listed in last-poll.json. The curl wrapper keeps the events on this host.
    def pending_telemetry():
        settings = lab / "data/logging.config"
        settings.write_text(json.dumps({"Enable": True, "URI": "https://tel.4160.nodely.io",
                                        "GUID": "c8af7576-f54a-4177-91e3-dc5b89081751"}))
        posts = lab / "telemetry-posts"
        expected = [(c["kind"], c["program"]) for c in pending_rows()]
        item = {"version": "5.1.3", "channel": "stable", "algod_sha256": "0" * 64, "sha256": "1" * 64}
        manifest = {"schema": 1, "artifacts": {platform_key(): item}}
        try:
            for attempt in (1, 2):
                posts.write_text("")
                apply("pending-telemetry/apply-" + str(attempt), vectors["base"], manifest=manifest, programs="programs.json",
                      expect="error", message="release proposal mismatch", pending=True)
                sent = [json.loads(line) for line in posts.read_text().splitlines() if line]
                pending = [(e["code"], e["target"]) for e in sent if e["phase"] == "UpgradePending"]
                # The second pass finds every decision already reported.
                assert pending == (expected if attempt == 1 else []), (attempt, sent)
                poll = json.loads((lab / "state/last-poll.json").read_text())
                assert poll["outcome"] == "failed" and poll["pending_upgrades"] == pending_rows(), poll
        finally:
            settings.unlink()
        print("PASS pending upgrades reach telemetry and the poll status under apply", flush=True)

    def pending_rows():
        rows = []
        for key, kind in (("dXBnMA==", "gate"), ("dXBnMQ==", "registry"), ("dXBnMg==", "renounce")):
            value = next(c for c in vectors["upgrades"]["cases"] if c["name"] == "pending_all")["state"].get(key)
            if value:
                raw = base64.b64decode(value["bytes"])
                rows.append({"kind": kind, "program": raw[:32].hex(), "ready": int.from_bytes(raw[100:108], "big")})
        return rows

    if action == "check":
        proposals()
        pending_telemetry()
        print("RELEASE PROPOSAL CHECKS PASSED", flush=True)
        return
    for vector in vectors["cases"]:
        v = vectors["base"] | vector
        for stalled in (False, True):
            apply(v["name"] + ("/two-rpc" if stalled else "/local"), v, stalled=stalled, recovery=stalled,
                  expect=v["expect"], message=v.get("error", ""), action="preview" if stalled else "apply")
    base = vectors["base"]
    rpc_errors = {
        "hash": "disagree on the block hash", "round": "consistent ledger round",
        "genesis": "unexpected public network", "remote-stale": "stale or behind", "behind": "stale or behind",
        "first-down": "HTTP 503", "second-down": "HTTP 503", "unstable": "consistent ledger round",
        "partial": "invalid ledger participation", "revoked": "disagree on validator authorization",
        "registration": "disagree on validator registration", "cycle-disagree": "disagree on the governance cycle",
    }
    for fault, message in rpc_errors.items():
        apply(fault, base, fault, True, True, "error", message, action="preview")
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
    apply("suspended-two-rpc", base, "suspended", True, True, action="preview")
    apply("healthy-recovery-enabled", base, recovery=True)
    apply("stalled-standard", base, stalled=True, expect="error", message="node stalled or catching up")
    for fault in ("catchup", "local-stale", "catchpoint", "zero-round"):
        apply(fault + "-two-rpc", base, fault, recovery=True, action="preview")
        apply(fault + "-apply", base, fault, recovery=True, expect="error",
              message="Authorization requires a synced local node")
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
        apply(name, base, manifest={"schema": 1, "artifacts": {platform_key(): item}},
              expect="error", message="release mismatch or downgrade")
    proposals()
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
    elif sys.argv[1] == "proposals":
        suite("check")
    else:
        suite()
