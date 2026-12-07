"""Drive the Unix scheduler wizard on a private ledger. Fund only that ledger."""
import errno
import json
import os
from pathlib import Path
import pty
import select
import subprocess
import sys
import time

root, config, owner, delegate, expiry = sys.argv[1:]
config = Path(config)
assert Path(os.environ["ALGORAND_DATA"]).resolve() == Path(json.loads(config.read_text())["data_dir"]).resolve()
assert json.loads((Path(os.environ["ALGORAND_DATA"])/"genesis.json").read_text())["network"] == "f1qa"

def wizard(resume):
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
            until(b"approve upgrades (B): ")
            os.write(master, (delegate+"\n").encode())
            until(b"current round")
            os.write(master, (expiry+"\n").encode())
        until(b"Type yes to continue: ")
        os.write(master,b"yes\n")
        until(b"leave the note empty")
        files=list(config.parent.glob(config.name+".delegation-*.json"))
        assert len(files)==1
        req=json.loads(files[0].read_text())
        assert req["owner"]==owner and req["delegate"]==delegate
        assert owner.encode() in output and req["escrow"].encode() in output
        if not resume:
            return req
        result=subprocess.run(["goal", "clerk","send","-f",owner,"-t",req["escrow"],"-a",str(req["amount"]),"--noteb64",""],
                              check=True, capture_output=True)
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
first = wizard(False)
second = wizard(True)
assert first == second and len(json.loads(config.read_text())["delegation_grants"])==1
print("PASS interrupted private enrollment resumed with identical QR and settled from the selected local algod")
