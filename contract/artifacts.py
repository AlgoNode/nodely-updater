"""Write or verify the pinned Puya output used by deployments and both clients."""
import argparse
import base64
import hashlib
import json
from pathlib import Path

def check_inner_transactions(teal):
    """Verify the complete field sequence of budget top-ups, registry reads, the bind call and the rent refund."""
    integer_constants = []
    byte_constants = []
    block = None
    budget = [
        ("pushbytes", "0x068101"), ("itxn_field", "ClearStateProgramPages"),
        ("pushbytes", "0x068101"), ("itxn_field", "ApprovalProgramPages"),
        ("pushint", "5"), ("itxn_field", "OnCompletion"),
        ("pushint", "6"), ("itxn_field", "TypeEnum"),
        ("pushint", "0"), ("itxn_field", "Fee"),
    ]
    registry = [
        ("frame_dig", "-1"), ("itob",), ("frame_dig", "-2"),
        ("itxn_field", "ApplicationArgs"), ("itxn_field", "ApplicationArgs"),
        ("itxn_field", "ApplicationID"), ("pushint", "6"), ("itxn_field", "TypeEnum"),
        ("pushint", "0"), ("itxn_field", "Fee"),
    ]
    grant = [
        ("pushbytes", '"delegation"'), ("app_global_get",),
        ("pushbytes", '"grant"'), ("itxn_field", "ApplicationArgs"),
        ("uncover", "2"), ("itxn_field", "ApplicationArgs"), ("itxn_field", "ApplicationID"),
        ("pushint", "6"), ("itxn_field", "TypeEnum"), ("pushint", "0"), ("itxn_field", "Fee"),
    ]
    # The gate's creation binds its own delegation registry, once.
    bind = [
        ("pushbytes", '"delegation"'), ("app_global_get",),
        ("pushbytes", '"bind"'), ("itxn_field", "ApplicationArgs"), ("itxn_field", "ApplicationID"),
        ("pushint", "6"), ("itxn_field", "TypeEnum"), ("pushint", "0"), ("itxn_field", "Fee"),
    ]
    # cancelBooking pays the receipt's payer (bytes 16..48) the box rent it paid (bytes 48..56).
    # The receipt (frame 2), padded so a 16-byte one pays 0 to the caller, is deleted
    # (frame 1) and its payer gets its rent: the only payment the gate sends.
    refund_source = [
        ("frame_dig", "2"), ("txn", "Sender"), ("concat",), ("pushint", "8"), ("bzero",), ("concat",),
        ("frame_dig", "1"), ("box_del",), ("pop",),
    ]
    rent_refund = [
        ("dup",), ("extract", "16", "32"), ("swap",), ("pushint", "48"), ("extract_uint64",),
        ("itxn_field", "Amount"), ("itxn_field", "Receiver"),
        ("pushint", "1"), ("itxn_field", "TypeEnum"), ("pushint", "0"), ("itxn_field", "Fee"),
    ]
    refunds = 0
    subroutine = None
    previous = []
    prefix = []
    registry_source = [("pushbytes", '"registry"'), ("app_global_get",), ("dup",), ("assert",)]
    selectors = {
        ("pushbytes", "0x7bbb6c8d"),  # getNodePoolAssignments
        ("pushbytes", "0x2fa22c4b"),  # getValidatorOwnerAndManager
    }
    for line in teal.decode().splitlines():
        fields = line.partition("//")[0].split()
        if not fields:
            continue
        op = fields[0]
        if op.endswith(":") and "@" not in op:
            subroutine = op[:-1]
        if op == "intcblock":
            integer_constants = fields[1:]
        elif op == "bytecblock":
            byte_constants = fields[1:]
        if op.startswith("intc_") or op == "intc":
            fields = ["pushint", integer_constants[int(op[5:] if "_" in op else fields[1])]]
        elif op.startswith("bytec_") or op == "bytec":
            fields = ["pushbytes", byte_constants[int(op[6:] if "_" in op else fields[1])]]
        if fields == ["callsub", "registryRead"]:
            if len(previous) < 2 or previous[-2] not in selectors or previous[-1][0] not in ("dig", "frame_dig", "swap"):
                raise SystemExit("Unexpected registry method selector")
        if op == "itxn_begin" and block is None:
            prefix = previous[-len(registry_source):]
            refund_prefix = previous[-len(refund_source):]
            block = []
        elif op == "itxn_submit":
            if block == rent_refund and subroutine == "cancelBooking" and refund_prefix == refund_source:
                refunds += 1
            elif block not in (budget, grant, bind) and (block != registry or prefix != registry_source):
                raise SystemExit("Unexpected inner transaction shape or destination")
            block = None
        elif block is not None:
            block.append(tuple(fields))
        elif op.startswith("itxn_"):
            raise SystemExit(f"Unexpected inner transaction operation: {op}")
        previous.append(tuple(fields))
    if block is not None:
        raise SystemExit("Unexpected inner transaction shape")
    if refunds > 1:
        raise SystemExit("Unexpected second rent refund")


def check_arity_table(spec, teal):
    """Check the dispatcher's compact length table against every ARC-56 method."""
    counts = bytearray(40)
    for method in spec["methods"]:
        signature = "{}({}){}".format(method["name"], ",".join(a["type"] for a in method["args"]),
                                      method["returns"]["type"])
        selector = hashlib.new("sha512_256", signature.encode()).digest()[:4]
        slot = int.from_bytes(selector, "big") % 3147 % len(counts)
        arity = len(method["args"]) + 1
        if counts[slot] not in (0, arity):
            raise SystemExit(f"Select a new arity table modulus for {signature}")
        counts[slot] = arity
    operations = [line.partition("//")[0].strip() for line in teal.splitlines()]
    lookup = ["txna ApplicationArgs 0", "btoi", "pushint 3147", "%", "pushint 40", "%",
              f"pushbytes 0x{counts.hex()}", "swap", "getbyte", "==", "assert"]
    if "\n".join(lookup) not in "\n".join(filter(None, operations)):
        raise SystemExit(f"Expected ABI argument counts: {counts.hex()}")


# Events the gate logs by hand (log, not emit), so Puya leaves them out of the ARC-56 file:
# name, argument types, the event they follow in the list, the methods that log them, and whether to prepend.
HAND_LOGGED = (
    ("PolicyChanged", ("uint64", "uint64", "uint64", "uint64", "uint64", "uint64"), "Vote", ("setPolicy",), False),
    ("VoteWithdrawn", ("uint64", "uint64"), "HoldEnded", ("withdrawVote",), False),
    ("Abstained", ("uint64", "uint64"), "VoteWithdrawn", ("abstain",), False),
    ("Rejected", ("uint64", "uint64", "byte[32]", "byte[32]", "uint8"), "Abstained", ("reject",), False),
    ("ReleaseApproved", ("uint64", "byte[32]", "byte[32]", "uint8"), "ReleaseProposed", ("approveRelease",), False),
    ("ReleaseRemoved", ("uint64", "byte[32]"), "ReleaseApproved", ("removeRelease",), False),
    ("GuardianChanged", ("uint64", "address"), "RosterChanged", ("rotateGuardian",), False),
    ("UpgradeDelayEnabled", ("uint64",), "GuardianChanged", ("enableUpgradeDelay",), False),
    ("UpgradeApproved", ("uint64", "uint64", "byte[32]", "byte[32]", "byte[32]", "uint8", "uint8", "uint8", "uint8", "uint64", "uint64"), "UpgradeDelayEnabled", ("approveUpgrade",), False),
    ("UpgradeCancelled", ("uint64", "uint64"), "UpgradeApproved", ("cancelUpgrade",), False),
    ("BootstrapChanged", ("uint64", "byte[32]", "byte[32]", "byte[64]"), "UpgradeCancelled", ("setBootstrap",), False),
    ("Upgraded", ("byte[32]", "byte[32]", "byte[32]", "uint8"), "UpgradeCancelled", ("upgrade",), True),
    ("GateOpened", ("address", "byte[32]", "uint64", "uint64"), "Resumed", ("bookNative", "bookAuto"), True),
    ("RetiGateOpened", ("uint64", "uint64", "byte[32]", "uint64"), "GateOpened", ("bookReti", "bookAuto"), True),
)


def declare_hand_logged(arc56, teal):
    """Add the hand-logged events to the ARC-56 description, after checking that the program logs their selectors."""
    spec = json.loads(arc56)
    constants = teal.decode()
    check_arity_table(spec, constants)
    abi_methods = {method["name"] for method in spec["methods"]}
    for name, types, after, methods, prepend in HAND_LOGGED:
        signature = f"{name}({','.join(types)})"
        missing = set(methods) - abi_methods
        if missing:
            raise SystemExit(f"Unknown ARC-56 methods for {signature}: {sorted(missing)}")
        selector = "0x" + hashlib.new("sha512_256", signature.encode()).hexdigest()[:8]
        if f'// method "{signature}"' not in constants or selector not in constants:
            raise SystemExit(f"Hand-logged event not in the program: {signature}")
        if any(event["name"] == name for event in spec["events"]):
            raise SystemExit(f"Event declared twice: {name}")
        event = {"name": name, "args": [{"type": t, "name": f"field{i + 1}"} for i, t in enumerate(types)]}
        names = [e["name"] for e in spec["events"]]
        spec["events"].insert(names.index(after) + 1, event)
        for method in spec["methods"]:
            if method["name"] in methods:
                listed = method.setdefault("events", [])
                if prepend:
                    at = 0
                    while at < len(listed) and listed[at]["name"] in [h[0] for h in HAND_LOGGED if h[4]]:
                        at += 1
                    listed.insert(at, event)
                else:
                    listed.append(event)
    return (json.dumps(spec, indent=4)).encode()


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--check", action="store_true")
args = parser.parse_args()
contract = Path(__file__).resolve().parent
root = contract.parent
out = contract / "out"
outputs = {}
# Format 5 creates and upgrades to 4 extra pages (create asserts it); AVM 13 allows up to 7.
if sum((out / f"Updater.{name}.bin").stat().st_size for name in ("approval", "clear")) > 5 * 2048:
    raise SystemExit("Gate exceeds the four-extra-page program allocation")
# The immutable program that preceded upgradable contracts was never deployed and has no pin.
pins = {"fixed-reserve-calendar-approval-program": "fb57e9e8a1f195bf85959e9b6b2d22c8e6024e075cd3fae7f2780e387742a0ff",
        "v0.5.1-approval-program": "45af55aa24b0d25aafed01da6399632726cb337986fe90cb9d593e0ec72896e9",
        "v0.5.0-approval-program": "19b6adc445abc5dd48776bb956920f5b293da11738cb581e29a3e39d0b7c7ff4",
        "v0.5.2-approval-program": "675dc67be92dd264f8b60ed9d91e9ef6a0d5663a69c09b50156f489899e50e1d"}
fixtures = {}
for name, field in (("approval", "approval-program"), ("clear", "clear-state-program")):
    binary = (out / f"Updater.{name}.bin").read_bytes()
    pins[field] = hashlib.sha256(binary).hexdigest()
    fixtures[field] = base64.b64encode(binary).decode()
    teal = (out / f"Updater.{name}.teal").read_bytes()
    check_inner_transactions(teal)
    outputs[contract / f"{name}.teal"] = teal
outputs[contract / "Updater.arc56.json"] = declare_hand_logged((out / "Updater.arc56.json").read_bytes(),
                                                              (out / "Updater.approval.teal").read_bytes())
for path, data in ((root / "lib/contract-pins.json", pins),
                   (root / "tests/fixtures/programs.json", fixtures)):
    outputs[path] = (json.dumps(data, indent=2) + "\n").encode()
# immutable-approval-program: the registry before upgrades, deployed on testnet (781261050).
registry_pins = {"v0.5.0-approval-program": "9c1c876ef4f9bb642094322c94055441f8820973fecf4cdf91958beba0eccf46",
                 "immutable-approval-program": "5dc93fc3d854ad7bf260ef58341ea54df6e4040d056d7e4c52472674380a717d",
                 "v0.5.8-approval-program": "1b7df5474a43baa1621da1b7dd564be6119d7fc5ab27686ed7ff5a7b31aa19fa"}
for name, field in (("approval", "approval-program"), ("clear", "clear-state-program")):
    binary = (out / f"DelegationRegistry.{name}.bin").read_bytes()
    registry_pins[field] = hashlib.sha256(binary).hexdigest()
    teal = (out / f"DelegationRegistry.{name}.teal").read_bytes()
    check_inner_transactions(teal)
    outputs[contract / "delegation" / f"{name}.teal"] = teal
outputs[root / "lib/delegation-pins.json"] = (json.dumps(registry_pins, indent=2) + "\n").encode()
for path, content in outputs.items():
    if args.check:
        if path.read_bytes() != content:
            raise SystemExit(f"Different compiler output: {path}")
    else:
        path.write_bytes(content)
