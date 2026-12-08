"""Verify ownership against real loopback sockets on Linux and macOS."""
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
if len(sys.argv)>1:
    address, port, target, correct, platform = sys.argv[1:]
    listener = socket.socket(socket.AF_INET6 if ":" in address else socket.AF_INET)
    if address == "::":
        listener.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
    listener.bind((address, int(port)))
    listener.listen()
    os.dup2(listener.fileno(),8,inheritable=True)
    port = listener.getsockname()[1]
    command = """
        set -eu -o pipefail; source lib/install.sh
        os=$4
        if [[ $(uname -s) == Linux && $os == Darwin ]]; then
            function /usr/sbin/lsof { command lsof "$@"; }
        fi
        die() { echo "$*" >&2; exit 1; }
        sleep 30 & holder=$!
        exec 8>&-
        trap 'kill "$holder" 2>/dev/null || :' EXIT
        owner=$holder; if [[ $3 == wrong ]]; then owner=1; fi
        verify_api_listener "$owner" "$1" "$2"
    """
    os.execvp("bash", ["bash", "-c", command, "_", str(port), target, correct, platform])

def verify(address, target, *, neighbor=None, correct=True, accept=True):
    port = 0
    with socket.socket(socket.AF_INET6 if neighbor and ":" in neighbor else socket.AF_INET) as other:
        if neighbor:
            other.bind((neighbor, 0))
            other.listen()
            port = other.getsockname()[1]
        platforms=[os.uname().sysname]
        if platforms==["Linux"] and shutil.which("lsof"):
            platforms.append("Darwin")
        for platform in platforms:
            args = [sys.executable, __file__, address, str(port), target, "correct" if correct else "wrong", platform]
            result = subprocess.run(args,cwd=root,capture_output=True)
            assert (result.returncode==0)==accept, (platform,address,target,neighbor,result.stderr)

verify("127.0.0.1","127.0.0.1",neighbor="::1")
verify("::1","[::1]",neighbor="127.0.0.1")
verify("0.0.0.0","127.0.0.1",neighbor="::1")
verify("::","[::1]",neighbor="127.0.0.1")
verify("127.0.0.1","[::1]",neighbor="::1",accept=False)
verify("127.0.0.1","127.0.0.1",correct=False,accept=False)
if sys.platform.startswith("linux"):
    verify("127.0.0.1","127.0.0.1",neighbor="127.0.0.2")
print("PASS selected TCP endpoint with independent IPv4, IPv6 and wildcard listeners")
