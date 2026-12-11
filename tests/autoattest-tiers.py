"""Offline release classification, binary-only disclosure and booking decisions."""

import io
import os
import tarfile
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from autoattest import tiers


class Gate:
    def __init__(self):
        self.approved = []
        self.proposals = []

    def boxes(self, prefix):
        return {b"t": self.approved, b"p": self.proposals}[prefix]

    def get(self, route):
        assert route == "status"
        return {"last-version": protocol}


protocol = "https://github.com/algorandfoundation/specs/tree/" + "a" * 40


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.gate = Gate()
        self.sd = self.root / "algorand"
        self.proposal = self.root / "bundle.proposal.json"
        self.manifest = "11" * 32
        self.previous = "22" * 32
        self.target = b"x" * 32
        self.build = {
            "version": "2.0.0",
            "manifest": self.manifest,
            "masks": ["0000000000000001"],
        }
        tiers.save(self.proposal, self.build)
        tiers.save(
            self.sd / "releases.json",
            [{"tag_name": "v1.0.0-stable", "draft": False, "prerelease": False}],
        )
        tiers.save(
            self.root / (self.manifest + ".upstream.json"),
            {"body": "This release does not contain a protocol upgrade."},
        )
        self.set_daemon(protocol)
        self.enterContext(
            patch.dict(
                os.environ, AUTOATTEST_FILES=str(self.root), AUTOATTEST_FLAGS="auto"
            )
        )

    def set_daemon(self, contents):
        directory = self.root / "2.0.0"
        directory.mkdir(exist_ok=True)
        data = contents.encode()
        with tarfile.open(directory / "node.tar.gz", "w:gz") as archive:
            member = tarfile.TarInfo("bin/algod")
            member.size = len(data)
            archive.addfile(member, io.BytesIO(data))
        tiers.save(
            self.root / (self.manifest + ".json"),
            {
                "artifacts": {
                    "archive": {
                        "urls": ["https://example.invalid/node.tar.gz"],
                        "algod_sha256": tiers.sha(data).hexdigest(),
                    }
                }
            },
        )

    def flags(self):
        return tiers.classify(self.gate, self.sd, self.proposal, 0)

    def test_requires_both_baselines_and_current_protocol(self):
        self.assertEqual(self.flags(), 2)
        tiers.save(
            self.sd / "protocols/1.0.0.json",
            {"manifest": self.previous, "ids": {"d": [protocol]}},
        )
        tiers.save(self.sd / "done/1.0.0.json", {"manifest": self.previous})
        self.assertEqual(self.flags(), 2)
        record = (
            bytes(32)
            + bytes.fromhex(self.previous)
            + bytes(1)
            + tiers.version_bytes("1.0.0")
            + tiers.u64(1)
        )
        self.gate.approved = [(self.target, record)]
        self.assertEqual(self.flags(), 0)
        self.set_daemon(protocol + " " + protocol[:-1] + "b")
        self.assertEqual(self.flags(), 2)
        self.set_daemon(protocol[:-1] + "b")
        with self.assertRaisesRegex(ValueError, "current protocol"):
            self.flags()

    def test_embargo_disclosure_and_inherited_critical(self):
        ver = tiers.version_bytes("2.0.0")
        value = ver + self.target + tiers.u64(1)
        self.gate.proposals = [(bytes(32) + bytes([5]), value)]
        self.gate.approved = [
            (self.target, bytes(64) + bytes([5]) + ver + tiers.u64(1))
        ]
        self.assertEqual(self.flags(), 3)
        with patch("time.time", return_value=0):
            self.assertFalse(tiers.embargoes(self.gate, self.sd))
        self.assertTrue(tiers.embargoes(self.gate, self.sd))
        self.gate.proposals.append((bytes(32) + bytes([3]), value))
        self.assertFalse(tiers.embargoes(self.gate, self.sd))
        evidence = tiers.read(next((self.sd / "embargo").iterdir()))
        self.assertTrue(evidence["disclosed"] and evidence["same_digests"])

    def test_permit_confirmation_requires_kind_and_current_cycle(self):
        approval = b"i" * 32
        head = self.target + approval + bytes(40) + tiers.u64(2)
        self.assertTrue(tiers.matches_booking(head + b"\x03", self.target, approval, 2))
        self.assertFalse(
            tiers.matches_booking(head + b"\x03", self.target, approval, 4)
        )
        self.assertFalse(
            tiers.matches_booking(head + b"\x00", self.target, approval, 2)
        )

    def test_keeper_policy(self):
        for level, allowed in enumerate(
            (set(), {1, 3, 5, 7}, {0, 1, 3, 5, 7}, set(range(4)) | {5, 7})
        ):
            for flags in (0, 1, 2, 3, 5, 7):
                record = bytes([level, 0]) + bytes(97)
                release = (
                    b"x" * 64
                    + bytes([flags])
                    + tiers.version_bytes("1.0.0")
                    + tiers.u64(1)
                )
                self.assertEqual(
                    tiers.eligible(record, release, self.target, 0), flags in allowed
                )
                declined = record[:2] + self.target + record[34:]
                self.assertFalse(tiers.eligible(declined, release, self.target, 0))
                attempted = (
                    record[:34]
                    + release[:32]
                    + release[65:89]
                    + bytes(8)
                    + bytes([flags & 4])
                )
                self.assertFalse(tiers.eligible(attempted, release, self.target, 0))


if __name__ == "__main__":
    unittest.main()
