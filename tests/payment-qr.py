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
def check(matrix, link, size=45):
    assert len(matrix)==size and all(len(row)==size for row in matrix)
    width = size*6
    pixels = b"".join(b"".join((b"\x00" if ch==49 else b"\xff")*6 for ch in row)*6 for row in matrix)
    bind("image_set_size",None,ptr,c.c_uint,c.c_uint)(image,width,width)
    bind("image_set_data",None,ptr,c.c_char_p,c.c_ulong,ptr)(image,pixels,len(pixels),None)
    assert bind("scan_image",c.c_int,ptr,ptr)(scanner,image)==1
    symbol = bind("image_first_symbol",ptr,ptr)(image)
    assert bind("symbol_get_data",c.c_char_p,ptr)(symbol).decode()==link


address = "CIJBEEQSCIJBEEQSCIJBEEQSCIJBEEQSCIJBEEQSCIJBEEQSCIJOAFZZXQ"
for amount in (1, 131700, 3281300, 9999999999999999999):
    link = f"perawallet://{address}?amount={amount}"
    for command in (["awk", "-f", str(root / "lib/payment-qr.awk")],
                    ["pwsh", "-NoProfile", "-Command", ". ./lib/payment-qr.ps1; Get-PaymentQr ([Console]::ReadLine())"]):
        matrix = subprocess.check_output(command, input=(link+"\n").encode(), cwd=root).splitlines()
        check(matrix, link)
print("PASS ZBar decoded the exact destination and amount for both Pera QR encoders")

# Both Pera import screens accept space-separated words. Include the maximum
# payload size as well as a shorter phrase; these synthetic words hold no keys.
for phrase in (" ".join(["example"]*25), " ".join(["abstract"]*25)):
    for command in (["awk", "-v", "recovery=1", "-f", str(root / "lib/payment-qr.awk")],
                    ["pwsh", "-NoProfile", "-Command", ". ./lib/payment-qr.ps1; Get-PaymentQr ([Console]::ReadLine()) -Recovery"]):
        matrix = subprocess.check_output(command, input=(phrase+"\n").encode(), cwd=root).splitlines()
        check(matrix, phrase, 61)
print("PASS ZBar decoded the full 25-word recovery payload from both encoders")
