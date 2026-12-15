#!/usr/bin/env python3
"""App-ID minter client (B133).

  mint.py deploy  --approval minter.bin --clear clear.bin          create the minter, print its app ID
  mint.py fund    --app ID --amount MICROALGO                      pay the minter account
  mint.py once    --app ID --target N --approval P --clear C       one mint group now
  mint.py watch   --app ID --target N --approval P --clear C       mint when the counter is close

ALGOD_URL and ALGOD_TOKEN (X-Algo-API-Token), or ALGOD_TOKEN_FILE, name the node; MINTER_MNEMONIC
or MINTER_MNEMONIC_FILE is the owner key (never printed). A group is 16 app calls: the mint call and 15 pad calls that pool the budget for
up to 256 inner transactions. A group that cannot land the target exactly fails as a whole and
is never committed, so watch may submit every round while the target is in reach.
"""
import argparse
import os
import secrets
import sys
import time

from algosdk import logic, mnemonic, transaction
from algosdk.error import AlgodHTTPError
from algosdk.v2client import algod

PAD_CALLS = 15


def client():
    url = os.environ.get("ALGOD_URL", "http://127.0.0.1:8080")
    token = os.environ.get("ALGOD_TOKEN", "")
    if not token and os.environ.get("ALGOD_TOKEN_FILE"):
        with open(os.environ["ALGOD_TOKEN_FILE"]) as f:
            token = f.read().strip()
    return algod.AlgodClient(token, url, headers={"X-Algo-API-Token": token} if token else None)


def owner():
    words = os.environ.get("MINTER_MNEMONIC", "")
    if not words and os.environ.get("MINTER_MNEMONIC_FILE"):
        with open(os.environ["MINTER_MNEMONIC_FILE"]) as f:
            words = f.read().strip()
    sk = mnemonic.to_private_key(words)
    from algosdk.account import address_from_private_key
    return sk, address_from_private_key(sk)


def read(path):
    with open(path, "rb") as f:
        return f.read()


def send(c, txns):
    c.send_transactions(txns)
    return transaction.wait_for_confirmation(c, txns[0].get_txid(), 8)


def deploy(c, a):
    sk, addr = owner()
    sp = c.suggested_params()
    t = transaction.ApplicationCreateTxn(addr, sp, transaction.OnComplete.NoOpOC, read(a.approval), read(a.clear),
                                         transaction.StateSchema(0, 1), transaction.StateSchema(0, 0))
    r = send(c, [t.sign(sk)])
    app = r["application-index"]
    print(f"minter {app} address {logic.get_application_address(app)}")


def fund(c, a):
    sk, addr = owner()
    t = transaction.PaymentTxn(addr, c.suggested_params(), logic.get_application_address(a.app), a.amount)
    send(c, [t.sign(sk)])
    print(f"funded {logic.get_application_address(a.app)} with {a.amount}")


def group(c, a, approval, clear):
    sk, addr = owner()
    sp = c.suggested_params()
    sp.flat_fee, sp.fee = True, max(sp.min_fee, 1000)
    nonce = secrets.token_bytes(8)
    txns = [transaction.ApplicationNoOpTxn(addr, sp, a.app, [b"mint", a.target.to_bytes(8, "big"), approval, clear],
                                           note=nonce)]
    txns += [transaction.ApplicationNoOpTxn(addr, sp, a.app, [b"pad"], note=nonce + bytes([i])) for i in range(PAD_CALLS)]
    transaction.assign_group_id(txns)
    return [t.sign(sk) for t in txns]


def counter(c, rnd):
    hdr = c.algod_request("GET", f"/blocks/{rnd}", params={"format": "json", "header-only": "true"})
    return hdr["block"].get("tc", 0)


def holder(c, app_id):
    try:
        return c.application_info(app_id)["params"]["creator"]
    except AlgodHTTPError as e:
        if e.code == 404:
            return None
        raise


def once(c, a):
    approval, clear = read(a.approval), read(a.clear)
    txns = group(c, a, approval, clear)
    try:
        c.send_transactions(txns)
    except AlgodHTTPError as e:
        print(f"refused: {str(e)[:300]}")
        return 1
    r = transaction.wait_for_confirmation(c, txns[0].get_txid(), 8)
    print(f"confirmed in round {r['confirmed-round']}; {a.target} creator {holder(c, a.target)}")
    return 0


def watch(c, a):
    approval, clear = read(a.approval), read(a.clear)
    minter = logic.get_application_address(a.app)
    rnd = c.status()["last-round"]
    while True:
        tc = counter(c, rnd)
        gap = a.target - tc
        creator = holder(c, a.target)
        stamp = time.strftime("%Y-%m-%d %H:%M:%S")
        if creator is not None:
            ok = creator == minter
            print(f"{stamp} round {rnd}: {a.target} exists, creator {creator} ({'ours' if ok else 'NOT OURS'})", flush=True)
            return 0 if ok else 3
        if gap <= 0:
            print(f"{stamp} round {rnd}: counter {tc} passed {a.target}; missed", flush=True)
            return 2
        if gap <= a.window:
            for _ in range(a.copies):
                try:
                    txns = group(c, a, approval, clear)
                    c.send_transactions(txns)
                    print(f"{stamp} round {rnd}: gap {gap}, sent {txns[0].get_txid()}", flush=True)
                except AlgodHTTPError as e:
                    print(f"{stamp} round {rnd}: gap {gap}, refused: {str(e)[:200]}", flush=True)
        elif rnd % a.every == 0:
            print(f"{stamp} round {rnd}: counter {tc}, gap {gap}", flush=True)
        rnd = c.status_after_block(rnd)["last-round"]


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    s = p.add_subparsers(dest="cmd", required=True)
    d = s.add_parser("deploy"); d.add_argument("--approval", required=True); d.add_argument("--clear", required=True)
    f = s.add_parser("fund"); f.add_argument("--app", type=int, required=True); f.add_argument("--amount", type=int, required=True)
    for name in ("once", "watch"):
        m = s.add_parser(name)
        m.add_argument("--app", type=int, required=True)
        m.add_argument("--target", type=int, required=True)
        m.add_argument("--approval", required=True)
        m.add_argument("--clear", required=True)
        m.add_argument("--window", type=int, default=256, help="submit when target - counter <= this (the group reaches 2..256 past the counter)")
        m.add_argument("--copies", type=int, default=2, help="groups sent per round in the window")
        m.add_argument("--every", type=int, default=100, help="log the gap every N rounds")
    a = p.parse_args()
    c = client()
    sys.exit({"deploy": deploy, "fund": fund, "once": once, "watch": watch}[a.cmd](c, a) or 0)


if __name__ == "__main__":
    main()
