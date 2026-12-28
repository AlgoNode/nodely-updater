"""Offline release classification, binary-only disclosure and booking decisions."""

import io
import os
import subprocess
import tarfile
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from autoattest import tiers


class KeeperGate:
    """One approved release and native level records; simulate() refuses each group for the given reason."""

    fee, round, sender, app = 1000, 100, "keeper", 1

    def __init__(self, data, levels, refusal):
        self.data, self.levels, self.refusal = data, levels, refusal
        self.state = {b"cycle": 0, b"delegation": 2, b"registry": 3, b"format": 5}
        self.reached = []

    def signer(self, _role):
        return b"k" * 32

    def get(self, _route):
        return {"amount": 10**9, "min-balance": 10**5}

    def boxes(self, prefix):
        release = b"a" * 64 + bytes([1]) + tiers.version_bytes("1.0.0") + tiers.u64(1)
        return {b"l": self.levels.items(), b"t": [(b"T" * 32, release)]}[prefix]

    def box(self, name, app=None):
        # A grant ID here is its owner's key reversed.
        return name[::-1] + b"d" * 64 + tiers.u64(10**9) + b"\1" if app == 2 else None

    def method(self, name, args, _refs, _fee):
        return args[-1] if name.startswith("bookAuto") else None

    def simulate(self, commands):
        self.reached.append(commands[-1])
        return {"failure-message": self.refusal(len(self.reached))}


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

    def test_duplicate_proposal_recognizes_different_digest_order_and_preserves_corrections(
        self,
    ):
        pair = [self.target, b"y" * 32]
        key = bytes.fromhex(self.manifest) + bytes([2])
        record = (
            tiers.version_bytes("2.0.0") + b"".join(pair) + tiers.u64(1) + tiers.u64(2)
        )
        self.gate.proposals = [(key, record)]
        arguments = (self.gate, "2.0.0", b"".join(reversed(pair)).hex())
        self.assertEqual(tiers.matching_proposal(*arguments, 2), self.manifest)
        self.assertEqual(tiers.matching_proposal(*arguments, 3), "")
        self.assertEqual(
            tiers.matching_proposal(self.gate, "2.0.0", self.target.hex(), 2), ""
        )
        self.gate.proposals = [(key, record[:-1])]
        with self.assertRaisesRegex(ValueError, "invalid proposal"):
            tiers.matching_proposal(*arguments, 2)

    def test_github_header_for_release_metadata_only(self):
        api = "https://api.github.com/repos/example/project/releases/tags/2.0.0"
        with (
            patch.dict(os.environ, AUTOATTEST_GITHUB_HEADER_FILE="/keys/github.header"),
            patch.object(tiers, "run", return_value=b"200") as curl,
        ):
            tiers.fetch(api, self.root / "tag", github=True)
            self.assertIn("@/keys/github.header", curl.call_args.args)
            tiers.fetch(api, self.root / "mirror")
            self.assertNotIn("@/keys/github.header", curl.call_args.args)
            with self.assertRaisesRegex(ValueError, "another origin"):
                tiers.fetch(
                    "https://mirror.invalid/", self.root / "foreign", github=True
                )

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

    def test_windows_rebuild_reads_the_go_algorand_statement(self):
        official = self.sd / "releases.json"
        self.sd = self.root / "func-windows"
        self.assertNotEqual(self.sd, official.parent)
        old = {"tag_name": "v1.0.0-stable", "draft": False, "prerelease": False}
        tiers.save(self.sd / "releases.json", [old])
        tiers.save(
            self.sd / "protocols/1.0.0.json",
            {"manifest": self.previous, "ids": {"d": [protocol]}},
        )
        tiers.save(self.sd / "done/1.0.0.json", {"manifest": self.previous})
        # The rebuild's own notes never count, whatever they say.
        self.assertEqual(self.classified_after_approval(), 2)
        stated = {
            "tag_name": "v2.0.0-stable",
            "draft": False,
            "prerelease": False,
            "body": "This release does not contain a protocol upgrade.",
        }
        for release, expected in (
            (stated, 0),
            (stated | {"body": "This release contains a protocol upgrade."}, 2),
            (stated | {"body": None}, 2),
            (stated | {"draft": True}, 2),
            (stated | {"tag_name": "v2.0.0-beta"}, 2),
        ):
            tiers.save(official, [release, old])
            self.assertEqual(self.flags(), expected, release)
        official.unlink()
        self.assertEqual(self.flags(), 2)
        # New protocol IDs in the binary keep the flag even with the statement.
        tiers.save(official, [stated, old])
        self.set_daemon(protocol + " " + protocol[:-1] + "b")
        self.assertEqual(self.flags(), 2)

    def classified_after_approval(self):
        record = bytes(32) + bytes.fromhex(self.previous) + bytes(1)
        record += tiers.version_bytes("1.0.0") + tiers.u64(1)
        self.gate.approved = [(self.target, record)]
        return self.flags()

    def test_binary_only_disclosure_and_inherited_critical(self):
        ver = tiers.version_bytes("2.0.0")
        value = ver + self.target + tiers.u64(1)
        self.gate.proposals = [(bytes(32) + bytes([5]), value)]
        self.gate.approved = [
            (self.target, bytes(64) + bytes([5]) + ver + tiers.u64(1))
        ]
        self.assertEqual(self.flags(), 3)
        with patch("time.time", return_value=0):
            self.assertFalse(tiers.source_status(self.gate, self.sd))
        self.assertTrue(tiers.source_status(self.gate, self.sd))
        self.gate.proposals.append((bytes(32) + bytes([3]), value))
        self.assertFalse(tiers.source_status(self.gate, self.sd))
        evidence = tiers.read(next((self.sd / "binary-only").iterdir()))
        self.assertTrue(evidence["source-published"] and evidence["same_digests"])

    def test_watch_three_unapproved_versions_and_recover_pending_sends(self):
        for i in range(1, 10):
            manifest = f"{i:064x}"
            target = bytes([i]) * 32
            row = {"manifest": manifest, "digests_hex": target.hex()}
            if i == 7:
                # Only one of the two digests has majority approval.
                row["digests_hex"] += self.target.hex()
            tiers.save(self.sd / f"done/5.0.{i}.json", row)
            if i != 6:
                tiers.save(self.sd / f"manifests/{manifest}.upstream.json", {})
            if i >= 7:
                self.gate.approved.append((target, bytes(97)))
        tiers.save(self.sd / "vote-pending/5.0.1.json", {"last_valid": 90})
        self.assertEqual(
            [p.stem for p in tiers.watch_list(self.gate, self.sd)],
            ["5.0.7", "5.0.5", "5.0.4", "5.0.1"],
        )

    def test_signature_recheck_separates_local_failures_from_negative_verdicts(self):
        asset = self.root / "node.tar.gz"
        sig = self.root / "node.tar.gz.sig"
        asset.write_bytes(b"fixture")
        sig.write_bytes(b"signature")
        item = {
            "urls": ["https://example.invalid/node.tar.gz"],
            "sha256": tiers.sha(asset.read_bytes()).hexdigest(),
            "signature": {"sha256": tiers.sha(sig.read_bytes()).hexdigest()},
        }
        with (
            patch.dict(os.environ, AUTOATTEST_KEYRING="ring"),
            patch.object(subprocess, "run") as verify,
        ):
            verify.return_value = subprocess.CompletedProcess(
                [], 0, b"[GNUPG:] VALIDSIG fake\n"
            )
            self.assertTrue(tiers.signatures_valid([item, item], self.root))
            verify.assert_called_once()
            self.assertEqual(verify.call_args.args[0][-2:], [sig, asset])
            for status in ("BADSIG", "EXPKEYSIG", "REVKEYSIG", "EXPSIG"):
                verify.return_value = subprocess.CompletedProcess(
                    [], 1, f"[GNUPG:] {status} fake\n".encode()
                )
                self.assertFalse(tiers.signatures_valid([item], self.root))
            verify.return_value = subprocess.CompletedProcess(
                [], 2, b"[GNUPG:] NO_PUBKEY ..."
            )
            with self.assertRaisesRegex(ValueError, "cannot verify"):
                tiers.signatures_valid([item], self.root)
            sig.write_bytes(b"local corruption")
            with self.assertRaisesRegex(ValueError, "cached file"):
                tiers.signatures_valid([item], self.root)

    def test_bad_signature_or_lost_digest_blocks_a_previous_vouch(self):
        url = "https://example.invalid/node.tar.gz"
        item = {
            "urls": [url],
            "sha256": self.previous,
            "algod_sha256": self.target.hex(),
        }
        local = self.root / "manifest"
        tiers.save(local, {"artifacts": {"archive": item}})
        m = tiers.sha(local.read_bytes()).digest()
        folder = self.sd / "manifests"
        folder.mkdir()
        local.rename(folder / (m.hex() + ".json"))
        record = {
            "tag_name": "v2.0.0-stable",
            "draft": False,
            "prerelease": False,
            "published_at": "2020-01-01T00:00:00Z",
            "assets": [
                {
                    "browser_download_url": url,
                    "state": "uploaded",
                    "digest": "sha256:" + self.previous,
                }
            ],
        }
        tiers.save(folder / (m.hex() + ".upstream.json"), record)
        done = self.sd / "done/2.0.0.json"
        tiers.save(
            done,
            {
                **self.build,
                "app": 42,
                "set": "algorand",
                "manifest": m.hex(),
                "digests_hex": self.target.hex(),
                "masks_hex": tiers.u64(1).hex(),
                "flags": 0,
            },
        )
        prefix = m + bytes([0, 1])
        boxes = {
            b"p" + m + bytes(1): tiers.version_bytes("2.0.0")
            + self.target
            + tiers.u64(1)
        }
        g = Mock(
            app=42,
            fee=1000,
            tmp=self.root,
            state={b"u" + tiers.u64(0): b"key", b"attesters": 0},
        )
        g.box.side_effect = boxes.get
        g.boxes.return_value = []
        g.signer.return_value = b"key"
        g.simulate.return_value = {}

        def send(path):
            tiers.save(path, {})
            boxes[b"e" + self.target] = prefix + bytes([1]) + tiers.u64(0)

        def fetch(address, dest, **kwargs):
            if dest.name == "current":
                tiers.save(dest, record)
            else:
                dest.write_bytes((folder / (m.hex() + ".json")).read_bytes())
            return True

        g.send.side_effect = send
        self.enterContext(
            patch.dict(
                os.environ,
                AUTOATTEST_MIRROR_URL="https://mirror.invalid",
                AUTOATTEST_KEYRING=str(done),
            )
        )
        self.enterContext(patch.object(tiers, "fetch", fetch))
        self.enterContext(patch.object(tiers, "publish_report"))
        self.enterContext(patch.object(tiers, "signatures_valid", return_value=False))
        with self.assertRaisesRegex(ValueError, "before attestation"):
            tiers.vote(g, self.sd, done)
        g.send.assert_not_called()
        for digest in ("sha256:" + self.previous, None):
            record["assets"][0]["digest"] = digest
            boxes[b"e" + self.target] = prefix + bytes(9)
            tiers.vote(g, self.sd, done)
            self.assertEqual(g.method.call_args.args[1][3], 2)
        self.assertEqual(g.send.call_count, 2)

    def test_conflicts_reset_on_rotation_but_marks_survive(self):
        manifest = bytes.fromhex(self.manifest)
        bundle = manifest + bytes([1])
        record = bundle + bytes([1, 0]) + tiers.u64(7)
        self.assertFalse(tiers.early_conflict(None, bundle, 7))
        self.assertFalse(tiers.early_conflict(record, bundle, 7))
        for changed in (manifest + bytes([2]), self.target + bytes([1])):
            self.assertTrue(tiers.early_conflict(record, changed, 7))
            self.assertFalse(tiers.early_conflict(record, changed, 8))
        for mark in (1, 2, 3):
            marked = bundle + bytes([1, mark]) + tiers.u64(7)
            self.assertTrue(tiers.early_conflict(marked, bundle, 8))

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

    def keeper_run(self, extra, refusal=lambda _n: "declined"):
        def level(owners):
            grants = b"".join(o[::-1] for o in owners)
            return b"n" + tiers.sha(b"".join(owners)).digest(), bytes([3, 0]) + bytes(
                97
            ) + grants

        healthy = [[bytes([i]) + b"o" * 31] for i in range(20)]
        levels = dict(level(owners) for owners in healthy + extra)
        gate = KeeperGate(self.root, levels, refusal)
        with patch.dict(os.environ, AUTOATTEST_STATE=str(self.root)):
            tiers.keeper(gate)
        self.assertLessEqual({owners[0] for owners in healthy}, set(gate.reached))
        return gate.reached

    def test_a_level_record_nobody_can_book_does_not_stop_the_keeper(self):
        # setLevel accepts any number of grants, also one account's grant repeated.
        one, two = b"p" * 32, b"q" * 32
        distinct = [bytes([200 + i]) * 32 for i in range(6)]
        for owners in ([one] * 6, distinct, [one, one], [two, one]):
            with self.subTest(owners=len(owners)):
                self.assertNotIn(b"".join(owners), self.keeper_run([owners]))
        self.assertIn(b"".join(distinct[:5]), self.keeper_run([distinct[:5]]))

    def test_one_refused_validator_does_not_end_the_release(self):
        for reason in ("node exceeds hourly capacity", "calendar full"):
            with self.subTest(reason):
                self.keeper_run([], lambda n, r=reason: r if n == 3 else "declined")

    def test_a_node_error_still_fails_the_keeper(self):
        def broken(_n):
            raise RuntimeError("goal clerk failed")

        with self.assertRaisesRegex(RuntimeError, "goal clerk failed"):
            self.keeper_run([], broken)


if __name__ == "__main__":
    unittest.main()
