#!/usr/bin/env python3
"""One hourly poll. See README.md for provisioning and recovery."""

import argparse
import contextlib
import json
import logging
import os
import platform
import re
import shutil
import stat
import subprocess
import sys
import time
from logging.handlers import RotatingFileHandler
from pathlib import Path
from urllib.parse import urlsplit

from artifacts import MIB, atomic_json, fetch, platform_key, syncdir
from install import (
    check_func,
    daemon,
    goal_prefix,
    install,
    output,
    pid_of,
    prepare,
    process_exe,
    running,
    service,
    verify_listener,
)
from protocol import Algod, Refused, require, sha


def log(msg):
    logging.getLogger("nodely").info(msg)
    print(time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), msg, flush=True)


@contextlib.contextmanager
def lock(state):
    with (state / "lock").open("a+b") as f:
        try:
            if os.name == "nt":
                import msvcrt

                f.seek(0)
                msvcrt.locking(f.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl

                fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError as exc:
            raise Refused("another poll holds the state lock") from exc
        yield


def verify_layout(cfg):
    data = Path(cfg["data_dir"])
    hostport = (data / "algod.net").read_text().strip()
    port = urlsplit("//" + hostport).port
    require(
        port and (cfg.get("follow_algod_port") is True or port == urlsplit(cfg["algod_url"]).port),
        "algod.net port differs from the configured API",
    )
    require(running(cfg), "algod.pid is running a different binary")
    verify_listener(pid_of(cfg), port)
    if cfg["controller"] == "goal" and os.name == "posix":
        goal_prefix(cfg)
    if platform.system() == "Linux":
        pid = pid_of(cfg)
        if cfg["controller"] in ("nodekit", "systemd"):
            unit = (
                "algorand.service"
                if cfg["controller"] == "nodekit"
                else cfg.get("unit", "algorand.service")
            )
            require(
                output("systemctl", "show", unit, "-p", "MainPID", "--value") == str(pid),
                "systemd unit MainPID differs from algod.pid",
            )
        for comm in Path("/proc").glob("[0-9]*/comm"):
            if comm.parent.name == str(pid):
                continue
            try:
                if comm.read_bytes().strip() == b"algod":
                    other = process_exe(int(comm.parent.name))
                    require(
                        other.resolve() != (Path(cfg["binary_dir"]) / daemon()).resolve(),
                        "another algod shares the installation",
                    )
            except (FileNotFoundError, ProcessLookupError):
                continue
    if platform.system() == "Darwin" and cfg["controller"] in ("launchd", "nodekit"):
        label = (
            "com.algorand.algod" if cfg["controller"] == "nodekit" else cfg.get("label", "func.algorand")
        )
        job = output("/bin/launchctl", "print", "system/" + label)
        require(
            re.search(r"^\s*pid = " + str(pid_of(cfg)) + r"\s*$", job, re.MULTILINE),
            "launch daemon PID differs from algod.pid",
        )
    if os.name == "nt":
        parent = output(
            "powershell.exe",
            "-NoProfile",
            "-NonInteractive",
            "-Command",
            f"(Get-CimInstance Win32_Process -Filter 'ProcessId={pid_of(cfg)}').ParentProcessId",
        )
        wrapper = output(
            "powershell.exe",
            "-NoProfile",
            "-NonInteractive",
            "-Command",
            """(Get-CimInstance Win32_Service -Filter "Name='Algorand Node'").ProcessId""",
        )
        require(
            wrapper.isdigit() and int(wrapper) > 0 and parent == wrapper,
            "algod is not a child of the FUNC Algorand Node service",
        )
    if cfg["adapter"] == "func":
        check_func(cfg)
    return port


def stopped(pid, binary):
    for _ in range(60):
        try:
            path = process_exe(pid)
        except (FileNotFoundError, ProcessLookupError, subprocess.CalledProcessError):
            return
        if not path.is_absolute() or path.resolve() != binary.resolve():
            return
        time.sleep(1)
    raise Refused("node did not stop")


def health(api, cfg, target, version, channel, old_round, timeout=120):
    deadline = time.monotonic() + timeout
    error = "waiting for next round"
    first_healthy = None
    while time.monotonic() < deadline:
        try:
            api.use_verified_port(verify_layout(cfg))
            rnd, build, active_channel = api.tip()
            if rnd > old_round and list(build) == version and channel == active_channel:
                if first_healthy is None:
                    first_healthy = rnd
                if rnd <= first_healthy:
                    time.sleep(1)
                    continue
                require(sha(Path(cfg["binary_dir"]) / daemon()) == target, "installed hash mismatch")
                return
        except (OSError, ValueError, Refused, subprocess.SubprocessError) as exc:
            error = str(exc)
        time.sleep(2)
    raise Refused("node health check failed: " + error)


def is_running(cfg):
    try:
        return running(cfg)
    except (OSError, ValueError, subprocess.SubprocessError):
        return False


def start_if_needed(cfg):
    if not is_running(cfg):
        service(cfg, "start")


def cleanup(state):
    (state / "transaction.json").unlink(missing_ok=True)
    syncdir(state)
    if (state / "work").exists():
        shutil.rmtree(state / "work")


def settle(state, api, cfg, tx):
    """Resume after interruption. Never roll back after a new daemon could have opened the ledger."""
    work = state / "work"
    binary = Path(cfg["binary_dir"]) / daemon()
    phase = tx["phase"]
    require(tx["identity"] == identity(cfg), "configuration changed during transaction")
    if phase == "swapping":
        require(
            not is_running(cfg), "node restarted during interrupted file swap; inspect before recovery"
        )
        install(cfg, tx["plan"], work, restore=True)
        tx["phase"] = "stopping"
        atomic_json(state / "transaction.json", tx)
        phase = "stopping"
    if phase == "package" and sha(binary) == tx["old_hash"]:
        # Lock contention can reject an install without changing any files. Only restart
        # the previous package after both its database state and payload verify clean.
        plan = tx["plan"]
        if plan["adapter"] == "deb":
            status = output("dpkg-query", "-W", "-f=${Status} ${Version}", "algorand")
            intact = (
                status == "install ok installed " + plan["old_package"]
                and not output("dpkg", "--audit")
                and not output("dpkg", "--verify", "algorand")
            )
        elif plan["adapter"] == "rpm":
            intact = output("rpm", "-q", "--qf", "%{VERSION}-%{RELEASE}", "algorand") == plan[
                "old_package"
            ] and not output("rpm", "-V", "algorand")
        else:
            intact = False
        if intact:
            phase = "stopping"
    if phase == "stopping":
        require(sha(binary) == tx["old_hash"], "unexpected binary before restart")
        start_if_needed(cfg)
        health(api, cfg, tx["old_hash"], tx["old_version"], tx["channel"], tx["round"])
        cleanup(state)
        log("Previous installation restored; the next poll will reevaluate authorization")
        return
    require(phase in ("package", "starting"), "unknown journal phase")
    require(
        sha(binary) == tx["target"],
        "package transaction incomplete; inspect package manager and journal",
    )
    if phase == "package":
        if tx["plan"]["adapter"] == "deb":
            require(
                output("dpkg-query", "-W", "-f=${Status}", "algorand") == "install ok installed"
                and not output("dpkg", "--audit"),
                "Debian package is partially configured",
            )
        if tx["plan"]["adapter"] == "rpm":
            require(
                output("rpm", "-q", "--qf", "%{VERSION}-%{RELEASE}", "algorand")
                == tx["package_version"],
                "RPM transaction incomplete",
            )
    start_if_needed(cfg)
    health(api, cfg, tx["target"], tx["version"], tx["channel"], tx["round"])
    cleanup(state)
    log("Verified the installed daemon, network, version and advancing ledger")


def identity(cfg):
    return {k: v for k, v in cfg.items() if k != "manifest_mirrors"}


def validate_cfg(cfg):
    combos = {
        "func": {"windows", "launchd", "systemd"},
        "archive": {"goal", "systemd", "launchd"},
        "deb": {"nodekit", "systemd", "goal"},
        "rpm": {"nodekit", "systemd", "goal"},
        "brew": {"nodekit", "goal", "launchd"},
    }
    require(cfg["controller"] in combos[cfg["adapter"]], "controller incompatible with adapter")
    osname = platform.system()
    kinds = {
        "Linux": {"deb", "rpm", "func", "archive"},
        "Darwin": {"brew", "func", "archive"},
        "Windows": {"func"},
    }
    require(cfg["adapter"] in kinds[osname], "adapter is unavailable on this OS")
    controllers = {
        "Linux": {"systemd", "nodekit", "goal"},
        "Darwin": {"nodekit", "launchd", "goal"},
        "Windows": {"windows"},
    }
    require(cfg["controller"] in controllers[osname], "controller is unavailable on this OS")
    for k in ("data_dir", "binary_dir", "state_dir", "token_file", "nodekit", "release_keyring"):
        if k in cfg:
            require(Path(cfg[k]).is_absolute(), f"{k} must be absolute")
    state = Path(cfg["state_dir"])
    state.mkdir(mode=0o700, parents=True, exist_ok=True)
    if os.name == "nt":
        # A SYSTEM scheduled task must never stage executable files in a directory
        # writable by ordinary desktop users. SIDs avoid localized account names.
        ps_path = str(state).replace("'", "''")
        audit = """
$ErrorActionPreference='Stop'
$p = Get-Item -LiteralPath 'PATH_LITERAL'
if ($p.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'state directory is a reparse point' }
$acl = Get-Acl -LiteralPath $p.FullName
$sid = [Security.Principal.SecurityIdentifier]
$trusted = @('S-1-5-18','S-1-5-32-544',[Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
if ($acl.GetOwner($sid).Value -notin $trusted) { throw 'untrusted state directory owner' }
foreach ($rule in $acl.GetAccessRules($true,$true,$sid)) {
  if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin $trusted) {
    throw 'protect state directory ACL; allow only SYSTEM, Administrators and updater identity'
  }
}
"""
        output(
            "powershell.exe",
            "-NoProfile",
            "-NonInteractive",
            "-Command",
            audit.replace("PATH_LITERAL", ps_path),
        )
    if os.name == "posix":
        st = state.lstat()
        require(
            stat.S_ISDIR(st.st_mode) and st.st_uid == os.geteuid() and st.st_mode & 0o077 == 0,
            "state_dir must be private, owned by updater and mode 0700",
        )
    if os.name == "posix" and os.geteuid() == 0:
        for key in ("state_dir", "binary_dir", "nodekit", "release_keyring"):
            if key not in cfg:
                continue
            path = Path(cfg[key])
            for chain in (path.absolute(), path.resolve(strict=True)):
                for entry in (chain, *chain.parents):
                    props = entry.stat()
                    require(
                        props.st_uid == 0
                        and (
                            not props.st_mode & 0o022
                            or (entry != chain and props.st_mode & stat.S_ISVTX)
                        ),
                        f"privileged updater requires a root-controlled path: {entry}",
                    )
    for key in ("data_dir", "binary_dir"):
        other = Path(cfg[key]).resolve()
        require(
            state.resolve() != other
            and state.resolve() not in other.parents
            and other not in state.resolve().parents,
            f"state_dir must be separate from {key}",
        )
    return state


def poll(cfg, apply=False):
    state = validate_cfg(cfg)
    with lock(state):
        marker = state / "nodely-state-v1"
        if not marker.exists():
            require(
                {p.name for p in state.iterdir()} <= {"cache", "lock"},
                "state_dir contains unrelated files; select a dedicated empty directory",
            )
            atomic_json(marker, {"format": 1})
        require(json.loads(marker.read_bytes()) == {"format": 1}, "unrecognized state directory")
        journal = state / "transaction.json"
        api = Algod(cfg)
        if journal.exists():
            require(apply, "interrupted transaction; run apply for recovery")
            settle(state, api, cfg, json.loads(journal.read_text()))
            return
        api.use_verified_port(verify_layout(cfg))
        gate, old_version, channel = api.decision()
        if gate is None:
            log("No currently authorized release")
            return
        target, binding = gate
        binary = Path(cfg["binary_dir"]) / daemon()
        old_hash = sha(binary)
        if old_hash == target:
            log("Approved daemon is already installed")
            return
        cache = state / "cache"
        cache.mkdir(exist_ok=True)
        manifest_sha = binding[64:]
        urls = [base.rstrip("/") + "/" + manifest_sha + ".json" for base in cfg["manifest_mirrors"]]
        manifest = json.loads(fetch(cache, manifest_sha, urls, MIB).read_bytes())
        require(manifest["schema"] == 1, "unknown manifest schema")
        item = manifest["artifacts"][platform_key(cfg["adapter"])]
        require(
            item["algod_sha256"] == target and item["channel"] == channel == "stable",
            "manifest target or release channel mismatch",
        )
        require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", item["version"]), "invalid release version")
        version = tuple(map(int, item["version"].split(".")))
        require(version > old_version, "downgrade or same-version replacement blocked")
        archive = fetch(cache, item["sha256"], item["urls"], 512 * MIB)
        work = state / "work"
        if work.exists():
            shutil.rmtree(work)
        work.mkdir()
        try:
            require(
                shutil.disk_usage(work).free >= archive.stat().st_size * 3 + 128 * MIB,
                "insufficient staging space",
            )
            plan = prepare(cfg, item, target, archive, work, cache)
            if not apply:
                log(f"Verified {item['version']} ({target}); ready to apply")
                return
            if cfg["adapter"] in ("archive", "func", "brew"):
                candidate = work / "files" / daemon()
                require(sha(candidate) == target, "staged daemon changed")
                candidate.chmod(0o700)
                banner = output(candidate, "-v").splitlines()
                require(
                    len(banner) >= 2 and banner[1].split()[0] == item["version"] + "." + channel,
                    "staged daemon build differs from the declared version/channel",
                )
            # Re-read after downloads, signature verification and backups.
            api.use_verified_port(verify_layout(cfg))
            rnd, _, _ = api.tip()
            require(
                api.decision() == (gate, old_version, channel), "authorization changed during staging"
            )
            require(sha(binary) == old_hash, "installed binary changed during staging")
            require(
                shutil.disk_usage(binary.parent).free >= max(archive.stat().st_size * 2, 128 * MIB),
                "insufficient installation space",
            )
            syncdir(work)
            pid = pid_of(cfg)
            tx = dict(
                phase="stopping",
                plan=plan,
                target=target,
                version=list(version),
                channel=channel,
                old_hash=old_hash,
                old_version=list(old_version),
                round=rnd,
                identity=identity(cfg),
                package_version=item.get("package_version"),
            )
            atomic_json(journal, tx)
            try:
                service(cfg, "stop")
                stopped(pid, binary)
                tx["phase"] = "swapping" if cfg["adapter"] in ("archive", "func") else "package"
                atomic_json(journal, tx)
                install(cfg, plan, work)
                require(sha(binary) == target, "installed executable differs from approved digest")
                tx["phase"] = "starting"
                atomic_json(journal, tx)
            except Exception:
                settle(state, api, cfg, json.loads(journal.read_text()))
                raise
            settle(state, api, cfg, tx)
        finally:
            if not journal.exists() and work.exists():
                shutil.rmtree(work)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["check", "apply"])
    parser.add_argument("config", type=Path)
    parser.add_argument("--log-file", type=Path, help="write a rotating log to this protected location")
    args = parser.parse_args()
    try:
        if args.log_file:
            handler = RotatingFileHandler(
                args.log_file, maxBytes=1024 * 1024, backupCount=3, encoding="utf-8"
            )
            handler.setFormatter(logging.Formatter("%(asctime)s %(message)s"))
            logger = logging.getLogger("nodely")
            logger.addHandler(handler)
            logger.setLevel(logging.INFO)
        poll(json.loads(args.config.read_text(encoding="utf-8-sig")), args.action == "apply")
    except Exception as exc:
        log(f"Stopped: {exc}")
        if isinstance(exc, subprocess.CalledProcessError):
            log((exc.stderr or exc.stdout or "")[-2000:])
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
