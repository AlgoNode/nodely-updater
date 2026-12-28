"""Opt-in automated attestations and permissionless bookings. Called under autoattest.sh's state lock."""

import base64
import datetime
import hashlib
import http.client
import json
import os
import re
import subprocess
import sys
import tarfile
import tempfile
import time
from pathlib import Path
from urllib.parse import urlencode

env = os.environ
policy = json.loads(
    (Path(__file__).resolve().parents[1] / "release-sources.json").read_text()
)
sha = hashlib.sha256


def save(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, sort_keys=True, separators=(",", ":")) + "\n")
    tmp.replace(path)


def read(path):
    return json.loads(path.read_bytes())


def u64(n):
    return n.to_bytes(8, "big")


def number(b):
    return int.from_bytes(b, "big")


def b64(b):
    return base64.b64encode(b).decode()


def decode(s):
    return base64.b64decode(s, validate=True)


def chunks(data, size=32):
    if len(data) % size:
        raise ValueError("invalid record length")
    return [data[i : i + size] for i in range(0, len(data), size)]


def digest(b):
    return hashlib.new("sha512_256", b).digest()


def address(pk):
    return base64.b32encode(pk + digest(pk)[-4:]).decode().rstrip("=")


def account(app):
    return digest(b"appID" + u64(app))


def run(*args, timeout=120):
    result = subprocess.run(
        args,
        check=False,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        timeout=timeout,
    )
    if result.returncode:
        # Never log the stdout of algokey export (mnemonic).
        raise RuntimeError(f"{args[0]} {args[1]} failed: {result.stderr[-300:]!r}")
    return result.stdout


def fetch(url, dest, allow_removed=False, *, github=False):
    headers = []
    auth_file = env.get("AUTOATTEST_GITHUB_HEADER_FILE")
    if auth_file and github:
        if not url.startswith("https://api.github.com/repos/"):
            raise ValueError("refusing GitHub authorization for another origin")
        headers = ["--header", "@" + auth_file]
    code = run(
        "curl",
        "-qsS",
        "--globoff",
        "--proto",
        "=https",
        "--max-filesize",
        "8388608",
        "--max-time",
        "45",
        "--header",
        "Cache-Control: no-cache",
        *headers,
        "-o",
        dest,
        "-w",
        "%{http_code}",
        "--",
        url,
    )
    if allow_removed and code == b"404":
        return False
    if code != b"200":
        raise RuntimeError(f"release or mirror unavailable: HTTP {code!r}")
    return True


class Gate:
    def __init__(self, path):
        self.data = Path(env["ALGORAND_DATA"])
        self.app = int(env["AUTOATTEST_APP_ID"])
        self.tmp = path
        self.host = (self.data / "algod.net").read_text().strip()
        self.token = (self.data / "algod.token").read_text().strip()
        self.round = self.get("status")["last-round"]
        self.fee = self.get("transactions/params")["min-fee"]
        if not 0 < self.fee <= 10000:
            raise ValueError("refusing abnormal minimum fee")
        state = self.get(f"applications/{self.app}")["params"]["global-state"]
        self.state = {
            decode(x["key"]): (
                x["value"]["uint"]
                if x["value"]["type"] == 2
                else decode(x["value"]["bytes"])
            )
            for x in state
        }
        if self.state[b"format"] not in (2, 3, 4, 5):
            raise ValueError("unsupported gate format")

    def get(self, route, optional=False):
        conn = http.client.HTTPConnection(self.host, timeout=30)
        try:
            conn.request(
                "GET", "/v2/" + route, headers={"X-Algo-API-Token": self.token}
            )
            r = conn.getresponse()
            if optional and r.status == 404:
                return None
            if r.status != 200:
                raise RuntimeError(f"algod {route}: {r.status}")
            return json.loads(r.read(16 * 1024 * 1024))
        finally:
            conn.close()

    def box(self, key, app=None):
        data = self.get(
            f"applications/{app or self.app}/box?"
            + urlencode({"name": "b64:" + b64(key)}),
            True,
        )
        return decode(data["value"]) if data else None

    def boxes(self, prefix):
        args = {
            "round": self.round,
            "include": "values",
            "limit": 1000,
            "prefix": "b64:" + b64(prefix),
        }
        seen = set()
        while True:
            page = self.get(f"applications/{self.app}/boxes?" + urlencode(args))
            if page["round"] != self.round:
                raise ValueError("box listing round changed")
            for item in page["boxes"]:
                name = decode(item["name"])
                if not name.startswith(prefix):
                    raise ValueError("wrong box prefix")
                yield name[1:], decode(item["value"])
            token = page.get("next-token")
            if not token:
                break
            if token in seen:
                raise ValueError("repeated page")
            seen.add(token)
            args["next"] = token

    def goal(self, *args):
        return run("goal", *args, "-k", self.data / "kmd", timeout=300)

    def signer(self, role):
        self.key = Path(env[role])
        if self.key.stat().st_mode & 0o077 or self.key.stat().st_size != 32:
            raise ValueError("signing key needs 32 bytes and owner-only permissions")
        pub = self.tmp / "address"
        run("algokey", "export", "-f", self.key, "-p", pub)
        self.sender = pub.read_text().strip()
        return base64.b32decode(self.sender + "======")[:32]

    def method(self, name, args, refs, fee):
        command = [
            "app",
            "method",
            "--from",
            self.sender,
            "--app-id",
            str(self.app),
            "--method",
            name,
            "--fee",
            str(fee),
        ]
        for a in args:
            command += ["--arg", json.dumps(b64(a)) if isinstance(a, bytes) else str(a)]
        return command + refs

    def simulate(self, commands):
        if not 1 <= len(commands) <= 16:
            raise ValueError("transaction group length")
        path = self.tmp / "group"
        raw = self.tmp / "txns"
        with raw.open("wb") as file:
            for cmd in commands:
                tx = self.tmp / "part"
                self.goal(*cmd, "--out", tx)
                file.write(tx.read_bytes())
        if len(commands) > 1:
            self.goal("clerk", "group", "-i", raw, "-o", path)
        else:
            raw.replace(path)
        result = self.tmp / "result"
        self.goal(
            "clerk", "simulate", "--allow-empty-signatures", "-t", path, "-o", result
        )
        return read(result)["txn-groups"][0]

    def send(self, pending):
        path = self.tmp / "group"
        last = max(
            map(int, re.findall(rb'"lv":\s*(\d+)', self.goal("clerk", "inspect", path)))
        )
        signed = self.tmp / "signed"
        run("algokey", "sign", "-k", self.key, "-t", path, "-o", signed)
        save(pending, {"last_valid": last})
        self.goal("clerk", "rawsend", "-f", signed)


def refs(*keys):
    return [arg for key in keys for arg in ("--box", "b64:" + b64(key))]


def pending_active(g, path):
    return path.exists() and read(path)["last_valid"] >= g.round


def assets(record):
    result = {}
    for item in record["assets"]:
        url = item["browser_download_url"]
        if (
            url in result
            or item["state"] != "uploaded"
            or not isinstance(item.get("digest"), str)
            or not re.fullmatch("sha256:[0-9a-f]{64}", item["digest"])
        ):
            raise ValueError("unverifiable release asset")
        result[url] = item["digest"][7:]
    if not result:
        raise ValueError("empty release")
    return result


def signatures_valid(artifacts, directory):
    """Negative signature verdicts concern upstream. Local I/O errors only fail this pass."""
    seen = set()
    for item in artifacts:
        signature = item.get("signature")
        if not signature:
            continue
        name = item["urls"][0].split("/")[-1]
        if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._-]*", name):
            raise ValueError("invalid cached asset name")
        if name in seen:
            continue
        seen.add(name)
        artifact = directory / name
        sig = directory / (name + policy["signature_suffix"])
        for path, obj in ((artifact, item), (sig, signature)):
            with path.open("rb") as file:
                if hashlib.file_digest(file, "sha256").hexdigest() != obj["sha256"]:
                    raise ValueError(f"cached file differs from upstream: {path.name}")
        result = subprocess.run(
            [
                "gpgv",
                "--status-fd",
                "1",
                "--keyring",
                env["AUTOATTEST_KEYRING"],
                sig,
                artifact,
            ],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            timeout=120,
            check=False,
        )
        status = set(re.findall(rb"^\[GNUPG:\] (\w+)", result.stdout, re.MULTILINE))
        if status & {
            b"BADSIG",
            b"EXPKEYSIG",
            b"EXPSIG",
            b"REVKEYSIG",
            b"KEYEXPIRED",
            b"SIGEXPIRED",
        }:
            return False
        if (
            result.returncode
            or b"VALIDSIG" not in status
            or status & {b"ERRSIG", b"NO_PUBKEY"}
        ):
            raise ValueError(f"cannot verify cached signature: {name}")
    return True


def publish_report(g, report, mirror):
    dest = env.get("AUTOATTEST_PUBLISH_DIR")
    if dest:
        tmp = Path(dest) / ("." + report.name)
        tmp.write_bytes(report.read_bytes())
        tmp.chmod(0o644)
        tmp.replace(Path(dest) / report.name)
    if env.get("AUTOATTEST_PUBLISH_CMD"):
        run(env["AUTOATTEST_PUBLISH_CMD"], report, timeout=600)
    fetch(mirror + "/" + report.name, g.tmp / "mirror")
    if (g.tmp / "mirror").read_bytes() != report.read_bytes():
        raise ValueError("mirror report mismatch")


def version_bytes(version):
    return b"".join(u64(int(x)) for x in version.split("."))


def version_string(value):
    return ".".join(str(number(part)) for part in chunks(value, 8))


def matching_proposal(g, version, digests, flags):
    """A rebuilt manifest may have a different hash after loss of local state."""
    ver = version_bytes(version)
    expected = sorted(chunks(bytes.fromhex(digests)))
    for key, value in g.boxes(b"p"):
        if len(key) != 33 or value[:24] != ver or key[-1] != flags:
            continue
        count, rest = divmod(len(value) - 24, 40)
        if rest or not 1 <= count <= 8:
            raise ValueError("invalid proposal")
        if sorted(chunks(value[24 : 24 + 32 * count])) == expected:
            return key[:32].hex()
    return ""


def protocol_ids(manifest, directory):
    """Read archive members as data. Only trust bytes matching the built daemon hashes."""
    result = {}
    for entry in manifest["artifacts"].values():
        name = entry["urls"][0].split("/")[-1]
        target = entry["algod_sha256"]
        if not name.endswith(".tar.gz") or target in result:
            continue
        path = directory / name
        with tarfile.open(path, "r|gz") as archive:
            for member in archive:
                if member.name.removeprefix("./") not in ("bin/algod", "bin/algod.exe"):
                    continue
                if not member.isfile() or not 0 < member.size <= 512 * 1024 * 1024:
                    raise ValueError("invalid daemon archive member")
                data = archive.extractfile(member).read()
                if sha(data).hexdigest() != target:
                    raise ValueError("daemon digest changed during protocol scan")
                ids = sorted(
                    {
                        match.decode()
                        for match in re.findall(
                            rb"https://github\.com/algorandfoundation/specs/tree/[0-9a-f]{40}",
                            data,
                        )
                    }
                )
                if not ids:
                    raise ValueError("missing protocol IDs")
                result[target] = ids
                break
    if not result or set(result) != {
        a["algod_sha256"] for a in manifest["artifacts"].values()
    }:
        raise ValueError("cannot identify protocols for every distinct daemon")
    return result


def states_no_upgrade(sd, version, record):
    """The go-algorand notes of this version rule out a protocol upgrade.

    A rebuild (func-windows) has notes of its own, so its set reads the go-algorand
    release list the algorand set keeps beside it. No such release: not stated.
    """
    if sd.name != "algorand":
        path = sd.parent / "algorand" / "releases.json"
        record = next(
            (
                r
                for r in (read(path) if path.exists() else [])
                if r["tag_name"] == f"v{version}-stable"
                and not r["draft"]
                and not r["prerelease"]
            ),
            {},
        )
    return "This release does not contain a protocol upgrade" in (
        record.get("body") or ""
    )


def classify(g, sd, proposal, flags):
    build = read(proposal)
    version = build["version"]
    ver = version_bytes(version)
    coverage = sum(int(m, 16) for m in build["masks"])
    approved = [v for _, v in g.boxes(b"t") if number(v[89:]) & coverage]
    # The public disclosure of an approved binary-only release inherits critical.
    for release in approved:
        if release[65:89] == ver and release[64] & 4:
            flags |= 1
            if release[64] & 2:
                flags |= 2
    if env.get("AUTOATTEST_FLAGS") != "auto":
        return flags
    m = build["manifest"]
    record = read(proposal.parent / (m + ".upstream.json"))
    ids = protocol_ids(
        read(proposal.parent / (m + ".json")), Path(env["AUTOATTEST_FILES"]) / version
    )
    current = g.get("status")["last-version"]
    common = set.intersection(*(set(values) for values in ids.values()))
    if current not in common:
        raise ValueError("daemon does not support the network's current protocol")
    different = any(set(values) != common for values in ids.values())
    if different or not states_no_upgrade(sd, version, record):
        flags |= 2
    older = []
    for item in read(sd / "releases.json"):
        match = re.fullmatch(r"v([0-9]+\.[0-9]+\.[0-9]+)-stable", item["tag_name"])
        if match and not item["draft"] and not item["prerelease"]:
            old = version_bytes(match[1])
            if old < ver:
                older.append(old)
    # No proof of the previous release or the highest approval means consensus by default.
    previous = max(older, default=None)
    highest = max(approved, key=lambda v: v[65:89], default=None)
    for old in (previous, highest[65:89] if highest else None):
        proof = sd / "protocols" / (version_string(old) + ".json") if old else None
        if not proof or not proof.exists():
            flags |= 2
            continue
        parent = read(proof)
        if old == previous:
            done = sd / "done" / proof.name
            if not done.exists() or read(done)["manifest"] != parent["manifest"]:
                flags |= 2
        if (
            highest
            and old == highest[65:89]
            and highest[32:64].hex() != parent["manifest"]
        ):
            flags |= 2
        for baseline in parent["ids"].values():
            if not set(baseline) <= common:
                raise ValueError("previous protocol disappeared")
            if common != set(baseline):
                flags |= 2
    save(sd / "protocols" / (version + ".json"), {"manifest": m, "ids": ids})
    return flags


def source_status(g, sd):
    """Observe all binary-only bundles for this repository. Only a public proposal is disclosure."""
    mask = sum(
        1 << policy["platform_index"][name]
        for name, src in policy["platforms"].items()
        if src[0] == sd.name
    )
    bundles = []
    for name, value in g.boxes(b"p"):
        n = (len(value) - 24) // 40
        masks = chunks(value[24 + 32 * n :], 8)
        if any(number(m) & mask for m in masks):
            bundles.append((name, value[:24], value[24 : 24 + 32 * n]))
    overdue = False
    for name, ver, targets in bundles:
        if not name[-1] & 4:
            continue
        path = sd / "binary-only" / (name.hex() + ".json")
        row = (
            read(path)
            if path.exists()
            else {"first_seen": int(time.time()), "version": version_string(ver)}
        )
        public = [t for k, v, t in bundles if v == ver and not k[-1] & 4]
        if public:
            row["source-published"] = True
            row["same_digests"] = targets in public
        elif time.time() - row["first_seen"] > 86400 * int(
            env.get("AUTOATTEST_SOURCE_DELAY_DAYS") or 30
        ):
            print("source-overdue", row["version"])
            overdue = True
        save(path, row)
    alarm = sd / "source-overdue"
    if overdue:
        alarm.touch()
    else:
        alarm.unlink(missing_ok=True)
    return overdue


def early_conflict(record, bundle, generation):
    """Marks survive rotation. Only the current roster can disagree on a bundle."""
    return bool(
        record
        and (
            record[34] or (number(record[35:]) == generation and record[:33] != bundle)
        )
    )


def watch_list(g, sd):
    """The newest three unapproved versions with build evidence, plus unresolved sends."""
    approved = {target for target, _ in g.boxes(b"t")}
    recent = sorted(
        (sd / "done").glob("*.json"),
        key=lambda f: tuple(map(int, f.stem.split("."))),
        reverse=True,
    )
    remaining = 3
    for path in recent:
        pending = sd / "vote-pending" / path.name
        if not remaining and not pending.exists():
            continue
        row = read(path)
        if not (sd / "manifests" / (row["manifest"] + ".upstream.json")).exists():
            continue
        targets = chunks(bytes.fromhex(row["digests_hex"]))
        if remaining and any(t not in approved for t in targets):
            remaining -= 1
            yield path
        elif pending.exists():
            yield path


def vote(g, sd, done):
    row = read(done)
    version = row["version"]
    flags = row["flags"]
    m = row["manifest"]
    manifest = bytes.fromhex(m)
    original = sd / "manifests" / (m + ".upstream.json")
    if not original.exists():
        print(f"no stored build evidence for {version}, skipping")
        return
    if row["app"] != g.app or flags not in range(4):
        raise ValueError("foreign gate or binary-only proposal")
    pk = g.signer("AUTOATTEST_KEYFILE")
    slot = next(i for i in range(5) if g.state.get(b"u" + u64(i)) == pk)
    pkey = b"p" + manifest + bytes([flags])
    targets = chunks(bytes.fromhex(row["digests_hex"]))
    expected = (
        version_bytes(version) + b"".join(targets) + bytes.fromhex(row["masks_hex"])
    )
    if g.box(pkey) != expected:
        raise ValueError("proposal does not match local build")
    local = sd / "manifests" / (m + ".json")
    if sha(local.read_bytes()).digest() != manifest:
        raise ValueError("manifest changed")
    mirror = env["AUTOATTEST_MIRROR_URL"].rstrip("/")
    fetch(mirror + "/" + local.name, g.tmp / "mirror")
    if (g.tmp / "mirror").read_bytes() != local.read_bytes():
        raise ValueError("mirror manifest mismatch")
    record = read(original)
    slug = policy["repositories"][row["set"]]["slug"]
    url = policy["release_api"].replace("{repo}", slug).replace("{version}", version)
    tag = url.split("/")[-1]
    if (
        record["tag_name"] != tag
        or record["draft"] is not False
        or record["prerelease"] is not False
    ):
        raise ValueError("unpublished build")
    baseline = assets(record)
    artifacts = read(local)["artifacts"].values()
    if sorted({a["algod_sha256"] for a in artifacts}) != [t.hex() for t in targets]:
        raise ValueError("manifest digest list mismatch")
    for item in artifacts:
        for obj in [item] + ([item["signature"]] if "signature" in item else []):
            if not any(baseline.get(u) == obj["sha256"] for u in obj["urls"]):
                raise ValueError("build is not bound to upstream asset digests")
    stamp = datetime.datetime.fromisoformat(record["published_at"])
    if time.time() - stamp.timestamp() < int(env.get("AUTOATTEST_SETTLE") or 1800):
        print(f"waiting for release to settle version={version}")
        return
    evidence = sd / "protocols" / (version + ".json")
    report = sd / "reports" / (m + ".report.json")
    if not report.exists():
        save(
            report,
            {
                "release": record,
                "protocols": read(evidence)["ids"] if evidence.exists() else {},
                "manifest": m,
                "digests": [d.hex() for d in targets],
                "keyring": sha(
                    Path(env["AUTOATTEST_KEYRING"]).read_bytes()
                ).hexdigest(),
                "flags": flags,
            },
        )
    report_hash = sha(report.read_bytes()).digest()
    marker = sd / "votes" / (version + ".json")
    pending = sd / "vote-pending" / (version + ".json")
    generation = g.state[b"attesters"]

    def vouched(e):
        return (
            e
            and e[:33] == pkey[1:]
            and e[33] & (1 << slot)
            and e[34] == 0
            and number(e[35:]) == generation
        )

    records = {t: g.box(b"e" + t) for t in targets}
    if all(vouched(e) for e in records.values()):
        save(marker, {"generation": generation, "report": report_hash.hex()})
        pending.unlink(missing_ok=True)
    if pending_active(g, pending):
        print("vote pending", version)
        return
    if any(early_conflict(e, pkey[1:], generation) for e in records.values()):
        print("early path closed or conflicting", version)
        return
    if all(g.box(b"t" + t) for t in targets):
        return
    for name, value in g.boxes(b"p"):
        if name[-1] & 4 and set(targets).intersection(
            chunks(value[24 : 24 + 32 * ((len(value) - 24) // 40)])
        ):
            print("binary-only digest", version)
            return

    def changed():
        current = g.tmp / "current"
        if not fetch(url, current, allow_removed=True, github=True):
            return True
        fresh = read(current)
        if any(
            fresh.get(k) != record[k]
            for k in ("tag_name", "draft", "prerelease", "published_at")
        ):
            return True
        try:
            return assets(fresh) != baseline
        except ValueError:
            # A formerly uploaded asset lost its usable digest or was withdrawn.
            return True

    record_changed = changed()
    concern = record_changed or not signatures_valid(
        artifacts, Path(env["AUTOATTEST_FILES"]) / version
    )
    if concern and not marker.exists():
        raise ValueError("upstream release changed before attestation")
    if not concern and all(vouched(e) for e in records.values()):
        return
    publish_report(g, report, mirror)
    commands = []
    for target, e in records.items():
        if not concern and vouched(e):
            continue
        if not e:
            commands.append(
                [
                    "clerk",
                    "send",
                    "-f",
                    g.sender,
                    "-t",
                    address(account(g.app)),
                    "-a",
                    "32900",
                    "--fee",
                    str(g.fee),
                ]
            )
        commands.append(
            g.method(
                "attestRelease(byte[32],byte[32],uint8,uint8,byte[32])void",
                [target, manifest, flags, 2 if concern else 3, report_hash],
                refs(pkey, b"e" + target),
                2 * g.fee,
            )
        )
    simulation = g.simulate(commands)
    if simulation.get("failure-message"):
        raise ValueError(simulation["failure-message"])
    if changed() != record_changed:
        raise ValueError("upstream changed during simulation")
    g.send(pending)
    for t in targets:
        e = g.box(b"e" + t)
        if not (e and (e[34] if concern else vouched(e))):
            raise ValueError("vote unconfirmed")
    save(
        marker,
        {"generation": generation, "report": report_hash.hex(), "concern": concern},
    )
    pending.unlink()
    print("concern" if concern else "vouched", version, m)


def eligible(level, release, target, cycle):
    flags = release[64]
    if level[0] not in range(1, 4) or level[1] >= 64:
        return False
    if not ((0xFBA0 >> (4 * level[0] + (flags & 3))) & 1):
        return False
    if level[2:34] == target or not (number(release[89:]) & (1 << level[1])):
        return False
    # Match the contract's strict order, including public disclosure in the same cycle.
    # No automatic retry of the same approval without evidence of a missed window.
    return level[34:66] == bytes(32) or (level[66:98], flags & 4) < (
        release[65:89] + u64(cycle),
        level[98] & 4,
    )


def booking(g, key, level, target):
    registry = g.state[b"delegation"]
    grants = chunks(level[99:])
    # Anyone can publish a level record, and only its own delegate can remove it. One that cannot be
    # booked is skipped here; it must never stop the pass for the other validators.
    if (len(level) - 99) % 32 or not 1 <= len(grants) <= 5:
        print("keeper skipping level: unsupported grant list", key.hex())
        return None
    access = ["--access", "--foreign-app", str(registry)] + refs(
        key, b"b" + key, b"calendar", b"l" + key, b"t" + target
    )
    owners = []
    for grant in grants:
        record = g.box(grant, registry)
        if not record or len(record) != 105 or record[104] != 1:
            return None
        if number(record[96:104]) < g.round + 34000:
            print("grant-expiring", key.hex())
            return None
        owners.append(record[:32])
        access += ["--box", f"{registry},b64:{b64(grant)}"]
    slots = bytes(24)
    validator = node = 0
    if key[:1] == b"n":
        members = b"".join(owners)
        # setLevel stores unsorted or repeated members; bookAuto refuses them.
        if key[1:] != sha(members).digest() or owners != sorted(set(owners)):
            print("keeper skipping level: unsupported members", key.hex())
            return None
        accounts = owners
        markers = [b"m" + pk for pk in accounts]
    elif key[:1] == b"r" and len(key) == 17:
        reti = g.state[b"registry"]
        name = b"v" + key[1:9]
        validator, node = number(key[1:9]), number(key[9:])
        record = g.box(name, reti)
        if (
            not record
            or len(record) < 232
            or not 1 <= node <= 8
            or record[8:40] != owners[0]
        ):
            return None
        access += ["--foreign-app", str(reti), "--box", f"{reti},b64:{b64(name)}"]
        start = (node - 1) * 24
        slots = record[-192:][start : start + 24]
        accounts = [account(number(part)) for part in chunks(slots, 8) if number(part)]
        members = b""
        markers = [b"m" + key]
    else:
        print("keeper skipping level: unknown validator key", key.hex())
        return None
    for pk in accounts:
        access += ["--app-account", address(pk)]
    commands = []
    if g.state[b"format"] >= 3:
        if len(markers) > 3:
            commands.append(
                g.method("resources()void", [], ["--access"] + refs(*markers), g.fee)
            )
        else:
            access += refs(*markers)

    def group(fee):
        return commands + [
            g.method(
                "bookAuto(byte[32],uint64,uint64,byte[24],byte[])void",
                [target, validator, node, slots, members],
                access,
                fee,
            )
        ]

    return group


def inner_count(tx):
    return sum(1 + inner_count(inner) for inner in tx.get("inner-txns", []))


def matches_booking(permit, target, approval, cycle):
    # A pause and resume invalidates the old permit even when the approval ID is unchanged.
    return bool(
        permit
        and len(permit) > 112
        and permit[:64] == target + approval
        and permit[104:112] == u64(cycle)
        and permit[112] == 3
    )


def keeper(g):
    pk = g.signer("AUTOATTEST_KEEPER_KEYFILE")
    attester = g.data / "attester.pub"
    if attester.exists() and g.sender == attester.read_text().strip():
        raise ValueError("keeper and attester must use separate keys")
    if any(
        v == pk
        for k, v in g.state.items()
        if k == b"guardian" or (len(k) == 9 and k[:1] in (b"a", b"u"))
    ):
        raise ValueError("keeper cannot have a gate role")
    cycle = g.state[b"cycle"]
    if cycle % 2:
        print("keeper paused")
        return
    root = Path(env["AUTOATTEST_STATE"]) / "keeper" / str(g.app)
    budget = int(env.get("AUTOATTEST_KEEPER_MAX_FEES") or 100000)
    if not 0 < budget <= 10**9:
        raise ValueError("invalid keeper fee limit")
    balance = g.get(f"accounts/{g.sender}?exclude=all")
    available = balance["amount"] - balance["min-balance"]
    if available < 30 * g.fee:
        raise ValueError("keeper-low-funds")
    levels = dict(g.boxes(b"l"))
    releases = list(g.boxes(b"t"))
    # Newest applicable critical first, then newest ordinary. Never replace a
    # booking with a second booking for this validator during the same pass.
    releases.sort(
        key=lambda pair: (pair[1][64] & 1, pair[1][65:89], -(pair[1][64] & 4), pair[0]),
        reverse=True,
    )
    for target, release in releases:
        if len(target) != 32 or len(release) != 97:
            raise ValueError("invalid release")
        approval = release[:32]
        for key in sorted(levels, key=lambda k: sha(approval + k).digest()):
            level = levels[key]
            pending = root / (approval.hex() + "-" + key.hex() + ".json")
            # Skip unqualified pairs before making an extra algod request per validator.
            if not pending.exists() and not eligible(level, release, target, cycle):
                continue
            permit = g.box(key)
            if matches_booking(permit, target, approval, cycle):
                pending.unlink(missing_ok=True)
                continue
            if pending_active(g, pending):
                del levels[key]
                continue
            if not eligible(level, release, target, cycle):
                continue
            group = booking(g, key, level, target)
            if not group:
                continue
            result = g.simulate(group(30 * g.fee))
            if error := result.get("failure-message"):
                # A refusal is this validator's own: a smaller one may still fit the calendar.
                print("keeper simulation declined", key.hex(), error[:150])
                continue
            inners = sum(inner_count(r["txn-result"]) for r in result["txn-results"])
            commands = group((2 + inners) * g.fee)
            cost = (1 + len(commands) + inners) * g.fee
            if cost > budget:
                print("keeper fee limit reached")
                return
            if cost > available:
                raise ValueError("keeper-low-funds")
            # Re-simulate the exact group at the actual fee. A failed simulation never signs.
            if g.simulate(commands).get("failure-message"):
                print("keeper final simulation declined", key.hex())
                continue
            g.send(pending)
            budget -= cost
            available -= cost
            permit = g.box(key)
            if not matches_booking(permit, target, approval, cycle):
                raise ValueError("automatic booking unconfirmed")
            pending.unlink()
            del levels[key]
            print("keeper booked", key.hex(), target.hex(), "fees", cost)


def main():
    os.umask(0o077)
    with tempfile.TemporaryDirectory() as tmp:
        if sys.argv[1] == "gate-account":
            print(address(account(int(env["AUTOATTEST_APP_ID"]))))
        elif sys.argv[1] == "matching-proposal":
            print(
                matching_proposal(
                    Gate(Path(tmp)), sys.argv[2], sys.argv[3], int(sys.argv[4])
                )
            )
        elif sys.argv[1] == "flags":
            print(
                classify(
                    Gate(Path(tmp)),
                    Path(sys.argv[2]),
                    Path(sys.argv[3]),
                    int(sys.argv[4]),
                )
            )
        elif sys.argv[1] == "vote":
            sd = Path(sys.argv[2])
            gate = Gate(Path(tmp))
            overdue = source_status(gate, sd)
            bad = False
            for done in watch_list(gate, sd):
                try:
                    vote(Gate(Path(tmp)), sd, done)
                except (
                    ValueError,
                    RuntimeError,
                    StopIteration,
                    OSError,
                    KeyError,
                ) as exc:
                    print("attestation failed", done.stem, repr(exc), file=sys.stderr)
                    bad = True
            if bad or overdue:
                raise SystemExit(1)
        elif sys.argv[1] == "keeper":
            keeper(Gate(Path(tmp)))
        else:
            raise ValueError("unknown tier pass")


if __name__ == "__main__":
    main()
