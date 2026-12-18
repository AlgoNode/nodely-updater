"""Check the rejecting AVM instruction against the expected source assertion."""
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile


def source_line(mappings, pc):
    # Algod emits a source-map v3 segment per bytecode instruction, indexed by PC.
    line = 0
    alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    segments = mappings.split(";")
    if pc >= len(segments) or not segments[pc]:
        raise ValueError(f"No mapped instruction at {pc}")
    for segment in segments[:pc + 1]:
        if not segment:
            continue
        fields = []
        number = shift = 0
        for char in segment:
            digit = alphabet.index(char)
            number |= (digit & 31) << shift
            if digit & 32:
                shift += 5
            else:
                fields.append(-(number >> 1) if number & 1 else number >> 1)
                number = shift = 0
        line += fields[2]
    return line


def verify(log, expected, programs):
    error = Path(log).read_text()
    # An inner application can refuse before the caller returns. The first
    # Details entry identifies the program and PC which actually refused.
    assertion_error = r"assert failed pc=\d+"
    unavailable_round = r"round \d+ is not available\. It's outside \[[^]]+\]"
    match = re.search(
        rf"(?:logic eval error: (?:{assertion_error}|{unavailable_round})|"
        rf"rejected by logic err={assertion_error})\. Details: (?:app=(\d+), )?pc=(\d+)",
        error,
    )
    if not match:
        raise SystemExit(error)
    program = Path(programs[match[1] or "lsig"])
    with tempfile.TemporaryDirectory() as work:
        binary = Path(work) / "compiled"
        subprocess.run(["goal", "clerk", "compile", "-m", "-o", binary, program],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        mappings = json.loads(binary.with_suffix(".map").read_text())["mappings"]
    line = source_line(mappings, int(match[2]))
    lines = program.read_text().splitlines()
    start = line
    while start > 0:
        prev = lines[start - 1].strip()
        if prev.startswith("assert") or re.match(r"// .*\.algo\.ts:\d", prev):
            break
        start -= 1
    assertion = " ".join(s.strip() for s in lines[start:line + 1] if s.strip())
    # A disassembled program (goal clerk compile -D) has no comments: "ops:A;B" expects the
    # refusing assert to follow exactly these instructions.
    if expected.startswith("ops:"):
        ops = expected[4:].split(";")
        found = [s.strip() for s in lines[line - len(ops):line]] + [lines[line].strip()]
        if found != ops + ["assert"]:
            raise SystemExit(f"Expected {ops} before the assert, got {program.name}:{line + 1} {found}")
        return
    if expected not in assertion:
        raise SystemExit(f"Expected {expected!r}, got {program.name}:{line + 1} {assertion}")


if __name__ == "__main__":
    verify(sys.argv[1], sys.argv[2], dict(arg.split("=", 1) for arg in sys.argv[3:]))
