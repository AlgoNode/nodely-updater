import base64
import hashlib
import io
import json
import os
import platform
import shutil
import socket
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch
from urllib.error import URLError

from artifacts import TLSRedirect, extract_tools, fetch
from install import signature, verify_listener
from protocol import Algod, NoRedirect, Refused, sha
from updater import lock, poll, settle


def fingerprint(data):
    return hashlib.sha256(data).hexdigest()


class Reply(io.BytesIO):
    def __init__(self, value, length=None):
        super().__init__(value)
        self.headers = {"Content-Length": str(len(value) if length is None else length)}


class Failures(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def test_partial_dns_corrupt_mirror_and_verified_offline_cache(self):
        good = b"approved data"
        urls = ["https://example.invalid/" + n for n in "abcd"]
        mirror = Mock()
        mirror.open.side_effect = [
            URLError(socket.gaierror()),
            Reply(b"app", 13),
            Reply(b"wrong"),
            Reply(good),
        ]
        pinned = fingerprint(good)
        self.assertEqual(fetch(self.root, pinned, urls, 100, mirror).read_bytes(), good)
        self.assertEqual([x.name for x in self.root.iterdir()], [pinned])
        fetch(self.root, pinned, urls, 100, mirror)
        self.assertEqual(mirror.open.call_count, 4)
        (self.root / pinned).write_bytes(b"bad cache")
        mirror.open.side_effect = URLError("DNS unavailable")
        with self.assertRaisesRegex(Refused, "all mirrors failed"):
            fetch(self.root, pinned, urls, 100, mirror)
        self.assertFalse(any(self.root.iterdir()))

    def test_oversize_and_downgrade_redirect(self):
        mirror = Mock()
        mirror.open.return_value = Reply(b"larger than limit")
        with self.assertRaises(Refused):
            fetch(self.root, fingerprint(b""), ["https://site.invalid"], 3, mirror)
        with self.assertRaises(Refused):
            TLSRedirect().redirect_request(None, None, 301, "", {}, "http://insecure.invalid")
        self.assertIsNone(NoRedirect().redirect_request())
        for url in ("http://10.1.1.1:8080", "http://localhost:8080", "https://127.0.0.1:1/path"):
            with self.assertRaises((Refused, ValueError)):
                Algod({"algod_url": url})

    def test_archive_rejects_traversal_links_and_duplicates(self):
        for names in (["../algod"], ["bin/algod", "bin/algod"], ["link"]):
            with self.subTest(names=names), tempfile.TemporaryDirectory(dir=self.root) as d:
                stage = Path(d)
                arch = stage / "release"
                with tarfile.open(arch, "w:gz") as t:
                    for name in names:
                        m = tarfile.TarInfo("bin/algod" if name == "link" else name)
                        if name == "link":
                            m.type = tarfile.SYMTYPE
                            m.linkname = "/etc/passwd"
                        else:
                            m.size = 1
                        t.addfile(m, io.BytesIO(b"x"))
                with self.assertRaises(Refused):
                    extract_tools(arch, stage)

    @unittest.skipUnless(platform.system() == "Linux", "Linux proc listener ownership test")
    def test_local_port_must_belong_to_expected_pid(self):
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            sock.listen()
            port = sock.getsockname()[1]
            verify_listener(os.getpid(), port)
            with subprocess.Popen([sys.executable, "-c", "import time; time.sleep(10)"]) as other:
                try:
                    with self.assertRaisesRegex(Refused, "different process"):
                        verify_listener(other.pid, port)
                finally:
                    other.terminate()

    def test_single_writer(self):
        with lock(self.root), self.assertRaises(Refused), lock(self.root):
            self.fail("overlapping transaction")

    def test_crash_mid_swap_restores_previous_files(self):
        work = self.root / "work"
        backup = work / "backup"
        backup.mkdir(parents=True)
        bindir = self.root / "bin"
        bindir.mkdir()
        (backup / "algod").write_bytes(b"old")
        (bindir / "algod").write_bytes(b"new")
        cfg = {"binary_dir": str(bindir)}
        tx = {
            "identity": cfg,
            "plan": {"adapter": "archive", "files": ["algod"]},
            "phase": "swapping",
            "old_hash": fingerprint(b"old"),
            "old_version": [1, 0, 0],
            "channel": "stable",
            "round": 12,
        }
        journal = self.root / "transaction.json"
        journal.write_text(json.dumps(tx))
        with (
            patch("updater.daemon", return_value="algod"),
            patch("updater.is_running", return_value=False),
            patch("updater.service") as svc,
            patch("updater.health") as health,
        ):
            settle(self.root, None, cfg, tx)
            svc.assert_called_once_with(cfg, "start")
            health.assert_called_once()
        self.assertEqual((bindir / "algod").read_bytes(), b"old")
        self.assertFalse(journal.exists())

    def test_gate_cancelled_during_stage_and_downgrade(self):
        state = self.root / "state"
        state.mkdir(mode=0o700)
        bindir = self.root / "bin"
        bindir.mkdir()
        (bindir / "algod").write_bytes(b"old node")
        blob = self.root / "package"
        blob.write_bytes(b"approved package")
        target = fingerprint(b"new node")
        item = {
            "version": "2.0.0",
            "algod_sha256": target,
            "channel": "stable",
            "sha256": sha(blob),
            "urls": ["https://example.invalid/release"],
        }
        index = self.root / "manifest"
        index.write_text(json.dumps({"schema": 1, "artifacts": {"linux-amd64-deb": item}}))
        gate = (target, "00" * 32 + sha(index))
        cfg = {
            "adapter": "deb",
            "binary_dir": str(bindir),
            "manifest_mirrors": ["https://example.invalid"],
        }
        with (
            patch("updater.validate_cfg", return_value=state),
            patch("updater.Algod") as client,
            patch("updater.verify_layout"),
            patch("updater.daemon", return_value="algod"),
            patch("updater.platform_key", return_value="linux-amd64-deb"),
            patch("updater.fetch", side_effect=[index, blob, index]),
            patch("updater.prepare"),
            patch("updater.service") as service,
        ):
            client.return_value.decision.side_effect = [
                (gate, (1, 0, 0), "stable"),
                (None, (1, 0, 0), "stable"),
                (gate, (3, 0, 0), "stable"),
            ]
            client.return_value.tip.return_value = (30, (1, 0, 0), "stable")
            with self.assertRaisesRegex(Refused, "authorization changed"):
                poll(cfg, apply=True)
            with self.assertRaisesRegex(Refused, "downgrade"):
                poll(cfg, apply=True)
            self.assertFalse((state / "transaction.json").exists())
            service.assert_not_called()

    def test_postactivation_mismatch_leaves_journal(self):
        (self.root / "algod").write_bytes(b"unexpected")
        cfg = {"binary_dir": str(self.root)}
        tx = {"identity": cfg, "phase": "starting", "target": "00" * 32}
        journal = self.root / "transaction.json"
        journal.write_text(json.dumps(tx))
        with patch("updater.daemon", return_value="algod"), self.assertRaises(Refused):
            settle(self.root, None, cfg, tx)
        self.assertTrue(journal.exists())

    @unittest.skipUnless(shutil.which("gpg") and shutil.which("gpgv"), "requires GnuPG")
    def test_expired_release_signer_with_mathematically_valid_signature(self):
        home = self.root / "gnupg"
        home.mkdir(mode=0o700)
        # A disposable key valid for one day in 2020, signed during that interval.
        gpg = [
            "gpg",
            "--homedir",
            str(home),
            "--batch",
            "--pinentry-mode",
            "loopback",
            "--passphrase",
            "",
            "--faked-system-time",
            "20200101T010000!",
        ]
        user = "Fixture <fixture@example.invalid>"
        subprocess.run(
            [*gpg, "--quick-gen-key", user, "ed25519", "sign", "1d"], capture_output=True, check=True
        )
        pkg = self.root / "blob"
        pkg.write_bytes(b"release")
        sig = self.root / "signature"
        subprocess.run([*gpg, "--output", sig, "--detach-sign", pkg], capture_output=True, check=True)
        ring = self.root / "keys.gpg"
        ring.write_bytes(subprocess.check_output([*gpg, "--export"], stderr=subprocess.DEVNULL))
        pinned = sha(sig)
        sig.rename(self.root / pinned)
        with self.assertRaises((Refused, subprocess.CalledProcessError)):
            signature(
                {"release_keyring": str(ring)},
                {"signature": {"sha256": pinned, "urls": []}},
                pkg,
                self.root,
            )


class GatePolicy(unittest.TestCase):
    creator = "creator"
    rnd = 20

    def addr(self, byte):
        payload = bytes([byte]) * 32
        check = hashlib.new("sha512_256", payload).digest()[-4:]
        return base64.b32encode(payload + check).decode().rstrip("=")

    def field(self, k, v):
        value = (
            {"type": 2, "uint": v}
            if isinstance(v, int)
            else {"type": 1, "bytes": base64.b64encode(v).decode()}
        )
        return {"key": base64.b64encode(k).decode(), "value": value}

    def setUp(self):
        self.api = Algod.__new__(Algod)
        self.api.cfg = {"app_id": 7, "creator": self.creator}
        self.api.tip = Mock(return_value=(20, (1, 0, 0), "stable"))
        self.one, self.two = self.addr(1), self.addr(2)
        self.target, self.bind = b"A" * 32, b"B" * 64
        self.end = 25
        self.last_key_round = 300
        self.revoke = False
        self.token_error = False
        self.api.get = Mock(side_effect=self.get)
        pr = patch.dict(
            "protocol.PROGRAMS",
            {"approval-program": fingerprint(b"code"), "clear-state-program": fingerprint(b"code")},
        )
        pr.start()
        self.addCleanup(pr.stop)

    def get(self, route, missing=False):
        if route == "/v2/status":
            return {"last-round": self.rnd}
        if route.endswith("/applications/7") and "accounts" not in route:
            data = {
                "creator": self.creator,
                "global-state": [] if self.revoke else [self.field(self.target, self.bind)],
            }
            data.update({k: "Y29kZQ==" for k in ("approval-program", "clear-state-program")})
            return {"params": data, "id": 7}
        if route == "/v2/participation":
            return [
                {
                    "address": acct,
                    "key": {"vote-first-valid": 10, "vote-last-valid": self.last_key_round},
                }
                for acct in (self.one, self.two, self.one)
            ]
        if self.two in route:
            if self.token_error:
                raise Refused("HTTP 403")
            return {}
        return {
            "round": 20,
            "app-local-state": {
                "id": 7,
                "key-value": [
                    self.field(b"target", self.target),
                    self.field(b"approval", self.bind),
                    self.field(b"until", self.end),
                ],
            },
        }

    def test_one_gate_for_two_accounts_and_duplicate_keys(self):
        self.assertEqual(self.api.decision()[0], (self.target.hex(), self.bind.hex()))
        self.assertEqual(sum(self.one in c.args[0] for c in self.api.get.call_args_list), 1)
        self.assertEqual(sum(self.two in c.args[0] for c in self.api.get.call_args_list), 1)

    def test_expiration_revocation_and_permission_denial(self):
        self.end = 19
        self.assertIsNone(self.api.decision()[0])
        self.end = 60
        self.last_key_round = 19
        self.assertIsNone(self.api.decision()[0])
        self.last_key_round = 30
        self.revoke = True
        self.assertIsNone(self.api.decision()[0])
        self.revoke = False
        self.token_error = True
        with self.assertRaises(Refused):
            self.api.decision()

    def test_inconsistent_rounds_and_wrong_creator(self):
        self.rnd = 21
        with self.assertRaises(Refused):
            self.api.decision()
        self.rnd = 20
        self.api.cfg["creator"] = "wrong"
        with self.assertRaises(Refused):
            self.api.decision()
