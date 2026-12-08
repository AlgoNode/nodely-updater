"""Drive the Unix scheduler wizard on a private ledger. Fund only that ledger."""
import errno
import json
import os
from pathlib import Path
import pty
import select
import shutil
import subprocess
import sys
import time

root, config, owner, delegate, expiry = sys.argv[1:6]
config = Path(config)
assert Path(os.environ["ALGORAND_DATA"]).resolve() == Path(json.loads(config.read_text())["data_dir"]).resolve()
assert json.loads((Path(os.environ["ALGORAND_DATA"])/"genesis.json").read_text())["network"] == "f1qa"

def wizard(config, resume, funded=False, prepaid=False):
    master, slave = pty.openpty()
    process = subprocess.Popen([root+"/updater.sh", "scheduler-preflight", "--onboard", str(config)],
                               stdin=slave, stdout=slave, stderr=slave)
    os.close(slave)
    output = bytearray()
    position = 0

    def until(marker):
        nonlocal position
        deadline = time.monotonic() + 60
        while marker not in output[position:]:
            if time.monotonic() >= deadline:
                raise TimeoutError(marker)
            if select.select([master], [], [], 1)[0]:
                try:
                    output.extend(os.read(master, 8192))
                except OSError as err:
                    if err.errno == errno.EIO:
                        raise AssertionError(output.decode(errors="replace")) from err
                    raise
        position = output.index(marker, position)+len(marker)

    try:
        if resume:
            until(b"Resuming the saved public request")
        else:
            until(b"Choose 1, 2 or 3: ")
            os.write(master, b"3\n")
            until(b"approve upgrades (B): ")
            os.write(master, (delegate+"\n").encode())
            until(b"current round")
            os.write(master, (expiry+"\n").encode())
        until(b"Type yes to continue: ")
        os.write(master,b"yes\n")
        if funded:
            until(b"Escrow already funded")
            until(b"no matching payment in the proof window")
            assert process.wait(timeout=10) != 0
            assert b"Destination (D)" not in output
            return
        if prepaid:
            until(b"Escrow already funded")
            until(b"Apply choices")
            assert b"Destination (D)" not in output
            os.write(master,b"\t\t\n")
            until(b"Scheduler preflight passed")
            assert process.wait(timeout=10)==0
            return
        until(b"leave the note empty")
        files=list(config.parent.glob(config.name+".delegation-*.json"))
        assert len(files)==1
        req=json.loads(files[0].read_text())
        assert req["owner"]==owner and req["delegate"]==delegate
        assert owner.encode() in output and req["escrow"].encode() in output
        if not resume:
            return req
        send(owner, req["escrow"], req["amount"])
        until(b"Apply choices")
        os.write(master,b"\t\t\n")
        until(b"Scheduler preflight passed")
        assert process.wait(timeout=10)==0
        return req
    finally:
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
        os.close(master)
def send(sender, receiver, amount):
    subprocess.run(["goal", "clerk", "send", "-f", sender, "-t", receiver, "-a", str(amount),
                    "--noteb64", ""], check=True, capture_output=True)

def auto_enroll(config, expiry):
    mnemonic = config.with_name(config.name + ".mnemonic")
    master, slave = pty.openpty()
    process = subprocess.Popen([root+"/updater.sh", "enroll", str(config), "--delegate", "ed25519",
                                "--expiry", expiry, "--assume-yes", "--mnemonic-out", str(mnemonic)],
                               stdin=slave, stdout=slave, stderr=slave)
    os.close(slave)
    output = bytearray()
    position = 0

    def until(marker):
        nonlocal position
        deadline = time.monotonic() + 120
        while marker not in output[position:]:
            if time.monotonic() >= deadline:
                raise TimeoutError(marker)
            if select.select([master], [], [], 1)[0]:
                try:
                    output.extend(os.read(master, 8192))
                except OSError as err:
                    if err.errno == errno.EIO:
                        raise AssertionError(output.decode(errors="replace")) from err
                    raise
        position = output.index(marker, position)+len(marker)

    try:
        until(b"leave the note empty")
        files = list(config.parent.glob(config.name+".delegation-*.json"))
        assert len(files) == 1
        request = json.loads(files[0].read_text())
        assert request["owner"] == owner and request["escrow"].encode() in output
        send(owner, request["escrow"], request["amount"])
        until(b"Verified delegated authority")
        assert process.wait(timeout=120) == 0
        words = mnemonic.read_text().split()
        assert len(words) == 25
        grants = json.loads(config.read_text())["delegation_grants"]
        assert len(grants) == 1
        print("PASS non-interactive enrollment printed the request, settled after funding and stored one grant")
    finally:
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
        os.close(master)

if sys.argv[6:] == ["auto"]:
    auto_enroll(config, sys.argv[5])
    sys.exit(0)

if sys.argv[6:] == ["prepay"]:
    fresh=wizard(config,False)
    send(owner,fresh["escrow"],fresh["amount"])
    wizard(config,True,prepaid=True)
    sys.exit(0)

wrong_profile = config.with_name("wrong-wallet.json")
shutil.copyfile(config, wrong_profile)
request = wizard(wrong_profile, False)
wrong_sender = subprocess.check_output(["goal", "account", "new"], text=True).split()[-1]
send(owner, wrong_sender, request["amount"] + 200000)
send(wrong_sender, request["escrow"], request["amount"])
before = wrong_profile.read_bytes()
wizard(wrong_profile, True, funded=True)
assert wrong_profile.read_bytes() == before
assert json.loads(next(config.parent.glob("wrong-wallet.json.delegation-*.json")).read_text()) == request
print("PASS wrong-wallet funding refused without a second QR or a profile change")

first = wizard(config, False)
second = wizard(config, True)
assert first == second and len(json.loads(config.read_text())["delegation_grants"])==1
print("PASS interrupted private enrollment resumed with identical QR and settled from the selected local algod")
