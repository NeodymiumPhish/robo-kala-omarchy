#!/usr/bin/env python3
"""Keep a single Authenticode signature in a PE/COFF image.

The TW220 firmware (Qualcomm 2023 UEFI) only checks the FIRST signature in
the certificate table. openSUSE's shim carries three: Microsoft UEFI CA 2011,
Microsoft UEFI CA 2023, openSUSE. The TW220 db trusts only the 2023 CA, so
the firmware rejects the stock shim silently. Removing signatures does not
change the Authenticode hash (the certificate table is excluded from it), so
the remaining Microsoft signature stays valid.

Usage: shim-keep-signature.py <in.efi> <out.efi> <index>   (index from 0)
"""
import struct
import sys

src, dst, keep = sys.argv[1], sys.argv[2], int(sys.argv[3])
d = bytearray(open(src, 'rb').read())
pe = struct.unpack_from('<I', d, 0x3c)[0]
if d[pe:pe + 4] != b'PE\0\0':
    sys.exit('not a PE image')
opt = pe + 24
magic = struct.unpack_from('<H', d, opt)[0]
sec_off = opt + (112 if magic == 0x20b else 96) + 4 * 8   # data directory 4
addr, size = struct.unpack_from('<II', d, sec_off)
if addr + size != len(d):
    sys.exit('certificate table is not at the end of the file')
certs, o = [], addr
while o < addr + size:
    ln = struct.unpack_from('<I', d, o)[0]
    certs.append(bytes(d[o:o + ln]))
    o += (ln + 7) & ~7
if not 0 <= keep < len(certs):
    sys.exit(f'only {len(certs)} signatures')
c = certs[keep]
pad = (-len(c)) % 8
out = d[:addr] + c + b'\0' * pad
struct.pack_into('<II', out, sec_off, addr, len(c) + pad)
open(dst, 'wb').write(out)
print(f'{src}: {len(certs)} signatures, kept #{keep + 1} ({len(c)} bytes)')
