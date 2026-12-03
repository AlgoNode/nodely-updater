"""Install only a prepared, local artifact. Commands and destinations are operator-controlled."""

import ctypes
import hashlib
import json
import os
import platform
import re
import shutil
import stat
import sys
import subprocess
import tempfile
from pathlib import Path

from artifacts import MIB, extract_tools, fetch, syncdir
from protocol import Refused, digest, require, sha


def run(*args, check=True, **kwargs):
    env = dict(
        os.environ,
        LC_ALL="C",
        DEBIAN_FRONTEND="noninteractive",
        HOMEBREW_NO_AUTO_UPDATE="1",
        HOMEBREW_NO_INSTALL_CLEANUP="1",
        HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK="1",
    )
    return subprocess.run(
        list(map(str, args)),
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        errors="replace",
        timeout=600,
        check=check,
        **kwargs,
    )


def output(*args):
    return run(*args).stdout.strip()


def pid_of(cfg):
    value = (Path(cfg["data_dir"]) / "algod.pid").read_text().strip()
    require(value.isascii() and value.isdigit() and int(value) > 1, "invalid algod.pid")
    return int(value)


def process_exe(pid):
    osname = platform.system()
    if osname == "Linux":
        return Path(os.readlink(f"/proc/{pid}/exe"))
    if osname == "Darwin":
        buf = ctypes.create_string_buffer(4096)
        size = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True).proc_pidpath(pid, buf, len(buf))
        if size <= 0:
            error = ctypes.get_errno()
            raise OSError(error, os.strerror(error))
        return Path(os.fsdecode(buf.value))
    return Path(
        output(
            "powershell.exe",
            "-NoProfile",
            "-NonInteractive",
            "-Command",
            f"(Get-Process -Id {int(pid)} -ErrorAction Stop).Path",
        )
    )


def running(cfg):
    exe = Path(cfg["binary_dir"]) / daemon()
    pid = pid_of(cfg)
    image = Path(f"/proc/{pid}/exe") if platform.system() == "Linux" else process_exe(pid)
    return exe.samefile(image)


def verify_listener(pid, port):
    """Bind the loopback API to the live daemon; require exclusive ownership of the port."""
    if platform.system() == "Linux":
        inodes = set()
        for filename in ("/proc/net/tcp", "/proc/net/tcp6"):
            table = Path(filename)
            if table.exists():
                for row in table.read_text().splitlines()[1:]:
                    fields = row.split()
                    if fields[3] == "0A" and int(fields[1].split(":")[1], 16) == port:
                        inodes.add("socket:[" + fields[9] + "]")
        require(inodes, "algod API port has no listener")
        for fd in Path(f"/proc/{pid}/fd").iterdir():
            try:
                inodes.discard(os.readlink(fd))
            except FileNotFoundError:
                continue
        require(not inodes, "API listener belongs to a different process")
    elif platform.system() == "Darwin":
        owners = output("/usr/sbin/lsof", "-nP", f"-iTCP:{port}", "-sTCP:LISTEN", "-Fp")
        require(set(owners.splitlines()) == {"p" + str(pid)}, "unexpected algod API listener")
    else:
        owners = output(
            "powershell.exe",
            "-NoProfile",
            "-NonInteractive",
            "-Command",
            f"(Get-NetTCPConnection -State Listen -LocalPort {port} -ErrorAction Stop).OwningProcess",
        )
        require(set(owners.splitlines()) == {str(pid)}, "unexpected algod API listener")


def daemon():
    return "algod.exe" if os.name == "nt" else "algod"


def goal_prefix(cfg):
    owner = Path(cfg["data_dir"]).stat().st_uid
    if owner == os.geteuid():
        return []
    require(
        platform.system() == "Linux" and cfg["adapter"] in ("deb", "rpm") and os.geteuid() == 0,
        "standalone goal must run as the data-directory owner",
    )
    import pwd

    require(
        owner == pwd.getpwnam("algorand").pw_uid and shutil.which("runuser"),
        "package goal controller requires the algorand service account and runuser",
    )
    return ["runuser", "-u", "algorand", "--"]


def service(cfg, action):
    kind = cfg["controller"]
    require(action in ("start", "stop"), "invalid service action")
    if kind == "nodekit":
        try:
            run(cfg["nodekit"], action, "-d", cfg["data_dir"])
        except (OSError, subprocess.SubprocessError) as exc:
            print(
                f"NodeKit {action} failed ({type(exc).__name__}); using the same native service",
                file=sys.stderr,
            )
            if platform.system() == "Linux":
                run("systemctl", action, "algorand.service")
            else:
                prefix = [] if os.geteuid() == 0 else ["/usr/bin/sudo", "-n"]
                run(*prefix, "/bin/launchctl", action, "com.algorand.algod")
    elif kind == "systemd":
        run("systemctl", action, cfg.get("unit", "algorand.service"))
    elif kind == "launchd":
        label = cfg.get("label", "func.algorand")
        require(re.fullmatch(r"[a-zA-Z0-9.-]+", label), "invalid launchd label")
        if action == "start":
            run("launchctl", "bootstrap", "system", f"/Library/LaunchDaemons/{label}.plist")
        else:
            run("launchctl", "bootout", f"system/{label}")
    elif kind == "windows":
        # A constant command/script and service name; WaitForStatus waits for the SCM transition.
        cmd, state = ("Start", "Running") if action == "start" else ("Stop", "Stopped")
        run(
            "powershell.exe",
            "-NonInteractive",
            "-NoProfile",
            "-Command",
            f"$ErrorActionPreference='Stop'; $s=Get-Service -Name 'Algorand Node'; "
            f"$s.{cmd}(); $s.WaitForStatus('{state}',[TimeSpan]::FromSeconds(60))",
        )
    elif kind == "goal":
        run(*goal_prefix(cfg), Path(cfg["binary_dir"]) / "goal", "node", action, "-d", cfg["data_dir"])
    else:
        raise Refused("unknown service controller")


def check_func(cfg):
    root = Path(cfg["binary_dir"]).parent
    require(
        not (root / "algorand.json").exists(), "FUNC adopted a node; select its original package adapter"
    )
    settings = root / "node-update.json"
    if settings.exists():
        require(
            json.loads(settings.read_text()).get("mode") != "auto", "set FUNC node updates to notify"
        )
    # Both chains run the same installation. Refuse shared ownership, even if Voi is stopped.
    require(
        not any((root / p).exists() for p in ("voi", "voi.data")), "shared FUNC Voi binary directory"
    )
    if platform.system() == "Linux":
        require(
            output("systemctl", "show", "voi.service", "-p", "LoadState", "--value") != "loaded",
            "FUNC Voi service shares the binary directory",
        )
    elif platform.system() == "Darwin":
        require(not Path("/Library/LaunchDaemons/func.voi.plist").exists(), "FUNC Voi service present")
    elif os.name == "nt":
        require(
            not output(
                "powershell.exe",
                "-NoProfile",
                "-Command",
                "(Get-Service -Name 'Voi Node' -ErrorAction SilentlyContinue).Name; exit 0",
            ),
            "FUNC Voi service present",
        )


def signature(cfg, item, archive, cache):
    spec = item["signature"]
    sig = fetch(cache, spec["sha256"], spec["urls"], MIB)
    # A dedicated operator-provisioned binary keyring. Explicit status checks handle
    # tools that emit a successful mathematical signature for an expired signing key.
    verifier = shutil.which("gpgv") or shutil.which("gpgv2")
    require(verifier, "install gpgv or gpgv2")
    result = output(verifier, "--status-fd", "1", "--keyring", cfg["release_keyring"], sig, archive)
    codes = [line.split()[1] for line in result.splitlines() if line.startswith("[GNUPG:] ")]
    require(
        "VALIDSIG" in codes
        and not set(codes).intersection(
            {"EXPKEYSIG", "EXPSIG", "REVKEYSIG", "KEYEXPIRED", "SIGEXPIRED", "BADSIG", "ERRSIG"}
        ),
        "expired, revoked, or invalid release signature",
    )


def prepare_brew(item, archive, bindir):
    tap = Path(output("brew", "--repository", "algorandfoundation/node"))
    formula = tap / "Formula/algorand.rb"
    expected = digest(item["formula_sha256"])
    if sha(formula) != expected:
        commit = item["tap_commit"]
        require(re.fullmatch("[0-9a-f]{40}", commit), "invalid tap commit")
        require(
            not output("git", "-C", tap, "status", "--porcelain")
            and output("git", "-C", tap, "branch", "--show-current") == "main",
            "Homebrew tap has local changes or is not tracking main",
        )
        run(
            "git",
            "-C",
            tap,
            "fetch",
            "--no-tags",
            "https://github.com/algorandfoundation/homebrew-node.git",
            commit,
        )
        blob = subprocess.check_output(
            ["git", "-C", tap, "show", commit + ":Formula/algorand.rb"], timeout=30
        )
        require(hashlib.sha256(blob).hexdigest() == expected, "pinned tap contains a different formula")
        run("git", "-C", tap, "merge-base", "--is-ancestor", "HEAD", commit)
        run("git", "-C", tap, "merge", "--ff-only", commit)
    require(sha(formula) == expected, "Homebrew formula differs from approval")
    name = "algorandfoundation/node/algorand"
    meta = json.loads(output("brew", "info", "--json=v2", "--formula", name))["formulae"][0]
    stable = meta["urls"]["stable"]
    require(
        meta["versions"]["stable"] == item["version"]
        and stable["checksum"] == sha(archive)
        and bool(meta["installed"]),
        "Homebrew source/version mismatch",
    )
    require(
        (Path(output("brew", "--prefix", name)) / "bin/algod").samefile(bindir / daemon()),
        "wrong Homebrew installation",
    )
    cached = Path(output("brew", "--cache", "--build-from-source", name))
    # Seed the exact Homebrew download location from the verified mirror/cache.
    if not cached.exists() or sha(cached) != item["sha256"]:
        cached.parent.mkdir(parents=True, exist_ok=True)
        replace_file(archive, cached, 0o644)
    run("brew", "fetch", "--build-from-source", name)
    require(sha(cached) == item["sha256"], "Homebrew cache differs from approval")
    return {"adapter": "brew", "formula": str(formula), "formula_hash": item["formula_sha256"]}


def backup_tools(adapter, bindir, names, work):
    # Preserve the locally installed tool set and leave node data outside the transaction.
    installed = [n for n in names if (bindir / n).exists()]
    require(daemon() in installed, "missing installed daemon")
    backup = work / "backup"
    backup.mkdir()
    for name in installed:
        path = bindir / name
        require(
            path.is_file() and not path.is_symlink() and path.stat().st_nlink == 1,
            f"unsafe managed binary {path}",
        )
        st = path.stat()
        require(not (st.st_mode & (stat.S_ISUID | stat.S_ISGID)), "privileged file mode")
        if os.name == "posix":
            require(st.st_uid == os.geteuid(), "run as the binary owner")
        with path.open("rb") as src, (backup / name).open("xb") as dst:
            shutil.copyfileobj(src, dst)
            dst.flush()
            os.fsync(dst.fileno())
        shutil.copystat(path, backup / name)
    syncdir(backup)
    return {"adapter": adapter, "files": installed}


def preflight_deb(item, pkg, installed_path, target, work):
    require(
        output("dpkg-query", "-S", installed_path).split(": ")[0] == "algorand",
        "binary is not owned by algorand",
    )
    for field, expected in (
        ("Package", "algorand"),
        ("Version", item["package_version"]),
        ("Architecture", output("dpkg", "--print-architecture")),
    ):
        require(output("dpkg-deb", "-f", pkg, field) == expected, "Debian package identity mismatch")
    require(item["package_version"].split("-")[0] == item["version"], "DEB and algod versions differ")
    installed_ver = output("dpkg-query", "-W", "-f=${Version}", "algorand")
    run("dpkg", "--compare-versions", item["package_version"], "gt", installed_ver)
    require(not output("dpkg", "--audit"), "repair pending dpkg transactions")
    require("algorand" not in output("apt-mark", "showhold").splitlines(), "algorand is held")
    # Inspect the actual payload before a package maintainer script can start it.
    with tempfile.TemporaryDirectory(dir=work) as tree:
        run("dpkg-deb", "-x", pkg, tree)
        candidate = Path(tree) / str(installed_path).lstrip("/")
        require(
            candidate.is_file() and not candidate.is_symlink() and sha(candidate) == target,
            "Debian package algod is not approved",
        )
    simulation = output(
        "apt-get",
        "--simulate",
        "--no-download",
        "--no-remove",
        "--no-install-recommends",
        "install",
        pkg,
    )
    changes = [
        line.split()[1]
        for line in simulation.splitlines()
        if line.startswith(("Inst ", "Remv ", "Conf "))
    ]
    require(changes and set(changes) == {"algorand"}, "APT would change other packages")
    return installed_ver


def preflight_rpm(item, pkg, installed_path, target):
    require(
        output("rpm", "-qf", "--qf", "%{NAME}", installed_path) == "algorand",
        "binary is not RPM-owned by algorand",
    )
    installed_ver = output("rpm", "-q", "--qf", "%{VERSION}-%{RELEASE}", "algorand")
    ident = output("rpm", "-qp", "--qf", "%{NAME} %{VERSION}-%{RELEASE} %{ARCH} %{FILEDIGESTALGO}", pkg)
    require(
        ident == f"algorand {item['package_version']} {platform.machine()} 8", "RPM identity mismatch"
    )
    require(
        output("rpm", "-qp", "--qf", "%{VERSION}", pkg) == item["version"],
        "RPM and algod versions differ",
    )
    files = output("rpm", "-qp", "--qf", "[%{FILENAMES} %{FILEDIGESTS}\\n]", pkg)
    require(f"{installed_path} {target}" in files.splitlines(), "RPM algod is not approved")
    # Require the distro keyring to recognize the embedded signature as well.
    sig = output("rpmkeys", "--checksig", "--verbose", pkg)
    require(re.search(r"Signature.*: OK", sig, re.IGNORECASE), "RPM lacks a trusted signature")
    run("rpm", "-U", "--test", pkg)
    return installed_ver


def prepare(cfg, item, target, archive, work, cache):
    adapter = cfg["adapter"]
    bindir = Path(cfg["binary_dir"])
    if adapter in ("deb", "rpm") or "signature" in item or cfg.get("require_signature"):
        signature(cfg, item, archive, cache)
    if adapter in ("func", "archive", "brew"):
        stage = work / "files"
        stage.mkdir()
        names = extract_tools(archive, stage, windows=os.name == "nt")
        require(sha(stage / daemon()) == target, "archive algod is not the validator's target")
        if adapter == "brew":
            return prepare_brew(item, archive, bindir)
        if adapter == "func":
            check_func(cfg)
        return backup_tools(adapter, bindir, names, work)
    require(platform.system() == "Linux" and adapter in ("deb", "rpm"), "unsupported package adapter")
    pkg = work / ("algorand." + adapter)
    os.link(archive, pkg)
    installed_path = bindir / daemon()
    require(installed_path == Path("/usr/bin/algod"), "expected official package path /usr/bin/algod")
    if adapter == "deb":
        installed_ver = preflight_deb(item, pkg, installed_path, target, work)
    else:
        installed_ver = preflight_rpm(item, pkg, installed_path, target)
    return {"adapter": adapter, "old_package": installed_ver}


def replace_file(src, dst, mode):
    with tempfile.NamedTemporaryFile(dir=dst.parent, delete=False) as f:
        tmp = Path(f.name)
        try:
            with src.open("rb") as inp:
                shutil.copyfileobj(inp, f)
            f.flush()
            os.fsync(f.fileno())
        except BaseException:
            f.close()
            tmp.unlink(missing_ok=True)
            raise
    try:
        os.chmod(tmp, stat.S_IMODE(mode))
        if os.name == "posix" and dst.exists():
            st = dst.stat()
            if tmp.stat().st_gid != st.st_gid:
                os.chown(tmp, -1, st.st_gid)
        os.replace(tmp, dst)
        syncdir(dst.parent)
    finally:
        tmp.unlink(missing_ok=True)


def install(cfg, plan, work, restore=False):
    adapter = plan["adapter"]
    if adapter in ("archive", "func"):
        root = Path(cfg["binary_dir"])
        for name in plan["files"]:
            src = work / ("backup" if restore else "files") / name
            if restore and (root / name).is_file() and sha(root / name) == sha(src):
                continue
            replace_file(src, root / name, (work / "backup" / name).stat().st_mode)
    elif adapter == "deb":
        # dpkg processes only this verified file. apt simulation already checked dependencies.
        run("dpkg", "--refuse-downgrade", "--force-confold", "--install", work / "algorand.deb")
    elif adapter == "rpm":
        run("rpm", "-U", work / "algorand.rpm")
    elif adapter == "brew":
        require(sha(plan["formula"]) == plan["formula_hash"], "formula changed while staging")
        run("brew", "upgrade", "--build-from-source", "--formula", "algorandfoundation/node/algorand")
