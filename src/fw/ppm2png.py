#!/usr/bin/env python3
"""A binary PPM (P6) as a PNG: python ppm2png.py in.ppm out.png"""
import struct, sys, zlib
d = open(sys.argv[1], "rb").read()
hdr, px = d.split(b"\n", 1)
w, h = int(hdr.split()[1]), int(hdr.split()[2])
raw = b"".join(b"\x00" + px[y * w * 3:(y + 1) * w * 3] for y in range(h))
def ch(t, x):
    c = struct.pack(">I", len(x)) + t + x
    return c + struct.pack(">I", zlib.crc32(t + x) & 0xffffffff)
open(sys.argv[2], "wb").write(b"\x89PNG\r\n\x1a\n" + ch(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) +
                              ch(b"IDAT", zlib.compress(raw)) + ch(b"IEND", b""))
