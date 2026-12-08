"""Exercise operator output through a real PTY and keep machine stdout separate."""
import errno
import json
import os
import pty
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

root, config = map(Path, sys.argv[1:3])
configure = sys.argv[3:]


def terminal(args, capture_stdout=False, success=True, env=None, answer=None):
    master, slave = pty.openpty()
    try:
        with tempfile.TemporaryFile() as output:
            process = subprocess.Popen(
                args, stdin=slave, stdout=output if capture_stdout else slave, stderr=slave, env=env
            )
            os.close(slave)
            if answer is not None:
                os.write(master, answer.encode() + b"\n")
            chunks = []
            while True:
                try:
                    chunk = os.read(master, 8192)
                except OSError as error:
                    if error.errno != errno.EIO:
                        raise
                    break
                if not chunk:
                    break
                chunks.append(chunk)
            text = b"".join(chunks).decode()
            code = process.wait()
            if (code == 0) != success:
                if "--log-file" in args:
                    log = Path(args[args.index("--log-file") + 1])
                    if log.is_file():
                        text += log.read_text()
                raise AssertionError(f"Updater exited with {code}\n{text}")
            output.seek(0)
            return text, output.read().decode()
    finally:
        os.close(master)


def sequence(text, *tokens):
    for token in tokens:
        before, found, text = text.partition(token)
        assert found, (token, before)


updater = root / "updater.sh"
common = ("🔎", "🧰", "📂", "✅", "🔧", "📡")
decision = ("🔑", "⛓")
# Restrict only this child's PATH. jq must be named before the profile is read.
with tempfile.TemporaryDirectory() as path:
    for tool in ("dirname", "uname", "curl", "openssl", "tar", "gzip"):
        Path(path, tool).symlink_to(shutil.which(tool))
    status, _ = terminal([updater, "scheduler-preflight", config], success=False, env=dict(os.environ, PATH=path))
    sequence(status, "🔎", "🧰", "🛑", "missing required executable(s): jq")
# Exercise confirmation with a fake package manager; never install a host package.
with tempfile.TemporaryDirectory() as path:
    tools = Path(path)
    manager = tools / "apt-get"
    manager.write_text('#!/bin/bash\n[[ "$*" == "install jq" ]] || exit 1\n/bin/ln -s /bin/true "$FAKE_TOOLS/jq"\n')
    manager.chmod(0o755)
    sudo = tools / "sudo"
    sudo.write_text('#!/bin/bash\n[[ $1 == -- ]] && shift\nexec "$@"\n')
    sudo.chmod(0o755)
    probe = ["/bin/bash", "-c", 'source "$1"; os=Linux; terminal=true; offer_packages=true; die(){ exit 1; }; require_tools jq', "_", str(updater)]
    env = dict(os.environ, PATH=path, FAKE_TOOLS=path)
    assert subprocess.run(probe, env=env, input=b"yes\n", capture_output=True).returncode == 1
    assert not (tools / "jq").exists()
    text, _ = terminal(probe, success=False, env=env, answer="n")
    assert "install jq" in text and not (tools / "jq").exists()
    text, _ = terminal(probe, env=env, answer="yes")
    assert "install jq" in text and (tools / "jq").exists()
status, profile = terminal(configure, capture_stdout=True)
sequence(status, *common, *decision)
assert json.loads(profile) == {k:v for k,v in json.loads(config.read_text()).items() if k != "delegation_grants"}
status, selected = terminal([updater, "select-node"], capture_stdout=True)
assert Path(selected.strip()).samefile(config.parent / "conf/nodely-updater/node.json")
sequence(status, "🔎", "Local Algorand nodes", "Selected PID")
menu = [updater, "scheduler-preflight", "--onboard", config]
settings = Path(json.loads(config.read_text())["data_dir"]) / "logging.config"
original = settings.read_bytes()
down, up = "\x1b[B", "\x1b[A"
for answer in ("q", down + " " + down + down, down + " q"):
    terminal(menu, success=False, answer=answer)
    assert settings.read_bytes() == original
text, _ = terminal(menu, answer=up + up)
sequence(text, "Upgrade authorization", "Verified delegation for this node", "revoke-delegation with owner A", "authorize a new B", "Algod telemetry", "[x]", "Apply choices", "Cancel", "Scheduler preflight passed")
assert settings.read_bytes() == original
terminal(menu, answer="\t  \t")  # Toggle twice, preserve the existing public name.
assert settings.read_bytes() == original
for enabled in (False, True):
    terminal(menu, answer=down + " " + down)
    values = json.loads(settings.read_text())
    assert values["Enable"] is enabled
    assert values["GUID"] == json.loads(original)["GUID"]
    if enabled:
        assert values["Name"] == "anon"
settings.write_bytes(original)
r = subprocess.run(menu, stdin=subprocess.DEVNULL, capture_output=True)
assert r.returncode == 0 and b"NodeUp onboarding" not in r.stderr and settings.read_bytes() == original
enrollment = config.parent / "data/grant.active"
saved = enrollment.read_bytes()
enrollment.unlink()
try:
    status, _ = terminal([updater, "scheduler-preflight", config, "--force"], success=False)
    sequence(status, "no live delegation covers the selected node")
    state = config.parent / "state"
    state.mkdir(mode=0o700)
    journal = state / "transaction.json"
    journal.write_bytes(b'{"phase":"starting"}')
    profile_before = config.read_bytes()
    try:
        status, _ = terminal(menu, success=False)
        sequence(status, "apply must recover the interrupted transaction before enrollment")
        assert profile_before == config.read_bytes() and journal.read_bytes() == b'{"phase":"starting"}'
    finally:
        shutil.rmtree(state)
finally:
    enrollment.write_bytes(saved)
for args in (["apply", "--dry", config], ["--dry", config], ["scheduler-preflight", config]):
    status, _ = terminal([updater, *args])
    sequence(status, *common)
    if args[0] != "scheduler-preflight":
        sequence(status, *decision, "No currently authorized release")
assert not (config.parent / "state").exists()
sequence(terminal([updater, "check", config])[0], *common, *decision)
log = config.parent / "apply.log"
text, _ = terminal([updater, "apply", config, "--log-file", log])
assert not text.strip(), text
records = log.read_text().splitlines()
assert len(records) == 2 and "Telemetry:" in records[0] and "No currently authorized release" in records[1], records
assert all(line[:4].isdigit() and "🔎" not in line for line in records)
print("PASS terminal preflight, read-only dry routes, machine stdout and unattended apply log")
