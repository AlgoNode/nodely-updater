"""Write or verify the pinned Puya output used by deployments and both clients."""
import argparse
import base64
import hashlib
import json
from pathlib import Path

def check_inner_transactions(teal):
    """Only Puya's straight-line, caller-funded opcode-budget transaction is allowed."""
    integer_constants = []
    byte_constants = []
    block = None
    expected = [
        ("pushbytes", "0x068101"), ("itxn_field", "ClearStateProgramPages"),
        ("pushbytes", "0x068101"), ("itxn_field", "ApprovalProgramPages"),
        ("pushint", "5"), ("itxn_field", "OnCompletion"),
        ("pushint", "6"), ("itxn_field", "TypeEnum"),
        ("pushint", "0"), ("itxn_field", "Fee"),
    ]
    for line in teal.decode().splitlines():
        fields = line.partition("//")[0].split()
        if not fields:
            continue
        op = fields[0]
        if op == "intcblock":
            integer_constants = fields[1:]
        elif op == "bytecblock":
            byte_constants = fields[1:]
        elif op == "itxn_begin" and block is None:
            block = []
        elif op == "itxn_submit" and block == expected:
            block = None
        elif block is not None:
            if op.startswith("intc_") or op == "intc":
                fields = ["pushint", integer_constants[int(op[5:] if "_" in op else fields[1])]]
            elif op.startswith("bytec_") or op == "bytec":
                fields = ["pushbytes", byte_constants[int(op[6:] if "_" in op else fields[1])]]
            block.append(tuple(fields))
        elif op.startswith("itxn_"):
            raise SystemExit(f"Unexpected inner transaction operation: {op}")
    if block is not None:
        raise SystemExit("Unexpected inner transaction shape")


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--check", action="store_true")
args = parser.parse_args()
contract = Path(__file__).resolve().parent
root = contract.parent
out = contract / "out"
outputs = {}
pins = {}
fixtures = {}
for name, field in (("approval", "approval-program"), ("clear", "clear-state-program")):
    binary = (out / f"Updater.{name}.bin").read_bytes()
    pins[field] = hashlib.sha256(binary).hexdigest()
    fixtures[field] = base64.b64encode(binary).decode()
    teal = (out / f"Updater.{name}.teal").read_bytes()
    check_inner_transactions(teal)
    outputs[contract / f"{name}.teal"] = teal
outputs[contract / "Updater.arc56.json"] = (out / "Updater.arc56.json").read_bytes()
for path, data in ((root / "lib/contract-pins.json", pins),
                   (root / "tests/fixtures/programs.json", fixtures)):
    outputs[path] = (json.dumps(data, indent=2) + "\n").encode()
for path, content in outputs.items():
    if args.check:
        if path.read_bytes() != content:
            raise SystemExit(f"Different compiler output: {path}")
    else:
        path.write_bytes(content)
