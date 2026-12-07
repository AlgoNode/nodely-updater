"""Decode the terminal matrix with the host's independent ZBar library (test only)."""
import ctypes as c
from ctypes.util import find_library
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1]
zbar = c.CDLL(find_library("zbar"))
ptr = c.c_void_p
def bind(name, result, *args):
    fn = getattr(zbar, "zbar_" + name)
    fn.restype, fn.argtypes = result, args
    return fn
scanner = bind("image_scanner_create", ptr)()
image = bind("image_create", ptr)()
bind("image_set_format", None, ptr, c.c_ulong)(image, int.from_bytes(b"Y800","little"))
for amount in (1, 3281300, 9999999999999999999):
    link = f"perawallet://{'A'*57}Q?amount={amount}"
    matrix = subprocess.check_output(["awk","-f",str(root/"lib/payment-qr.awk")],input=link.encode()).splitlines()
    assert len(matrix)==45 and all(len(row)==45 for row in matrix)
    width = 45*6
    pixels = b"".join(b"".join((b"\x00" if ch==49 else b"\xff")*6 for ch in row)*6 for row in matrix)
    bind("image_set_size",None,ptr,c.c_uint,c.c_uint)(image,width,width)
    bind("image_set_data",None,ptr,c.c_char_p,c.c_ulong,ptr)(image,pixels,len(pixels),None)
    assert bind("scan_image",c.c_int,ptr,ptr)(scanner,image)==1
    symbol = bind("image_first_symbol",ptr,ptr)(image)
    assert bind("symbol_get_data",c.c_char_p,ptr)(symbol).decode()==link
print("PASS Pera payment QR round trip for three amounts")
