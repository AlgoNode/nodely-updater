"""Generate disposable delegates through both selectors without recording recovery words."""
import os
from pathlib import Path
import pty
import re
import select
import shutil
import subprocess
import tempfile
import time

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory() as work:
    for name in ("goal", "algokey"):
        Path(work, name + ".exe").symlink_to(shutil.which(name))
    env = dict(os.environ, QA_WORK=work)
    scripts = {
        "bash": ["bash", "-c", """
            set -eu -o pipefail
            source lib/booking.sh; source lib/delegation.sh
            die() { echo "$*" >&2; exit 1; }
            root=$PWD; bin=$(dirname "$(type -P algokey)")
            select_delegation_address
        """],
        "PowerShell": ["pwsh", "-NoProfile", "-Command", """
            $ErrorActionPreference='Stop'
            . ./lib/windows.ps1; . ./lib/delegation.ps1
            $cfg=@{binary_dir=$env:QA_WORK; data_dir=$env:QA_WORK}
            $terminal=$true
            function Read-Host([string]$Prompt) {
                [Console]::WriteLine($Prompt)
                return [Console]::ReadLine()
            }
            Read-DelegateAddress $env:QA_WORK
        """],
    }
    for client, cmd in scripts.items():
        for choice, confirm in (("1", True), ("2", True), ("2", False)):
            master, slave = pty.openpty()
            proc = subprocess.Popen(cmd, stdin=slave, stdout=slave, stderr=slave, env=env, cwd=root)
            os.close(slave)
            try:
                def read_until(marker):
                    raw = bytearray()
                    end = time.monotonic() + 15
                    while marker not in raw:
                        if time.monotonic() > end or not select.select([master], [], [], 1)[0]:
                            if proc.poll() is not None or time.monotonic() > end:
                                raise AssertionError(f"{client} failed before {marker!r}")
                            continue
                        raw.extend(os.read(master, 8192))
                    return raw

                read_until(b"Choose 1, 2 or 3")
                os.write(master, (choice+"\n").encode())
                private = read_until(b"confirm the backup")
                assert re.search(rb"(?m)^[a-z]{1,8}(?: [a-z]{1,8}){24}\r?$", private)
                assert (b"Import Quantum account" if choice=="1" else b"Algo25") in private
                address = re.search(rb"Delegate \(B\) ([A-Z2-7]{58})", private).group(1)
                del private
                os.write(master, (address if confirm else b"incorrect")+b"\n")
                assert (proc.wait(timeout=10)==0)==confirm, client
                print(f"PASS {client} {'confirmed' if confirm else 'refused mismatched'} generated {'Falcon-1024' if choice=='1' else 'Ed25519'} delegate")
            finally:
                proc.kill()
                proc.wait()
                os.close(master)
