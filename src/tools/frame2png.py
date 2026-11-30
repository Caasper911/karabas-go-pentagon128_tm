#!/usr/bin/env python3
"""The video output captured by sim/tb_sys.v as a PNG, and a check of the paper area against the SRAM page.

work/frame.txt: 448 x 320 pixels (9-bit RGB, hex) of one Pentagon frame, from the pixel after RGB_FRAME
(pentagon_video LOCK at hcnt 383, vcnt 255). work/page5.hex: the screen in the SRAM (6912 bytes) at the end.
The picture is put in place: left border 64, paper 256 x 192, right border 56; top border 64, bottom 48.
The paper area must be exactly the screen of the SRAM page (bitmap + attributes, no FLASH in the check:
FLASH cells may be inverted).

    python tools/frame2png.py sim/work/frame.txt sim/work/page5.hex out.png [--test]   -> exit 1 if a check fails

--test: the SRAM page must hold the pattern of sim/test.asm (bitmap L xor H, attribute L and #7F).
"""
import struct
import sys
import zlib

W, H = 448, 320
# the paper in the placed picture: measured in the simulation (2026-11-29, the same for 1 bpp and 16 colours: the
# video and the screen in the SRAM match point for point there) - 9 points and 1 line after the guess 64, 64
PX, PY = 73, 65


def png(path, w, h, rgb):
    raw = b"".join(b"\x00" + bytes(rgb[y * w * 3:(y + 1) * w * 3]) for y in range(h))

    def chunk(t, d):
        c = struct.pack(">I", len(d)) + t + d
        return c + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)

    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n")
        f.write(chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)))
        f.write(chunk(b"IDAT", zlib.compress(raw, 9)))
        f.write(chunk(b"IEND", b""))


def rgb9(c):
    """the 9-bit RGB of the core for colour c (I G R B): a colour bit is level 4, 6 with the brightness"""
    lvl = 6 if c & 8 else 4
    return ((lvl if c & 2 else 0) << 6) | ((lvl if c & 4 else 0) << 3) | (lvl if c & 1 else 0)


def check_c16(img, page_hex, out):
    """--c16: the paper must be the Pentagon 16c screen of pages 4 + 5 (page45.hex next to page_hex: 32768 bytes
    from page 4), and the top half the 16 bars of sim/c16.asm (colour x / 16)"""
    import os
    mem = [int(l, 16) for l in open(os.path.join(os.path.dirname(page_hex), "page45.hex")) if l.strip()]
    bad = bars = 0
    for y in range(192):
        for x in range(256):
            a = ((y >> 6) << 11) | ((y & 7) << 8) | (((y >> 3) & 7) << 5) | (x >> 3)
            k = (x & 7) >> 1                     # 0: page 4 #0000, 1: page 5 #0000, 2: page 4 #2000, 3: page 5 #2000
            b = mem[(k & 1) * 0x4000 + (k >> 1) * 0x2000 + a]
            c = ((b >> 3) & 7) | ((b >> 4) & 8) if x & 1 else (b & 7) | ((b >> 3) & 8)
            if img[y + PY][x + PX] != rgb9(c):
                bad += 1
            if "--bars" in sys.argv and y < 96 and c != x // 16:
                bars += 1
    print("frame2png: %s, paper vs the 16c screen of SRAM pages 4 + 5: %d pixels differ; bars: %d wrong" %
          (out, bad, bars))
    return 1 if bad or bars else 0


def main():
    frame_txt, page_hex, out = sys.argv[1:4]
    pix = [int(l, 16) for l in open(frame_txt) if l.strip()]
    if len(pix) != W * H:
        print("frame2png: %d pixels, want %d" % (len(pix), W * H))
        return 1
    # raster position of each captured pixel: the capture starts at h 384, v 255
    img = [[0] * W for _ in range(H)]
    for i, p in enumerate(pix):
        h = (384 + i) % W
        v = (255 + (384 + i) // W) % H
        img[(v + 64) % H][(h + 64) % W] = p
    # the picture without the blanking: x 0..375, y 0..303 (v 240..255 is the blank)
    cw, ch = 376, 304
    rgb = []
    for y in range(ch):
        for x in range(cw):
            p = img[y][x]
            r, g, b = (p >> 6) & 7, (p >> 3) & 7, p & 7
            rgb += [r * 255 // 7, g * 255 // 7, b * 255 // 7]
    png(out, cw, ch, rgb)
    # the check: paper pixel (x, y) at img[y + PY][x + PX]
    scr = [int(l, 16) for l in open(page_hex) if l.strip()]
    bad = 0
    if "--c16" in sys.argv:
        return check_c16(img, page_hex, out)
    for y in range(192):
        for x in range(256):
            byte = scr[((y >> 6) << 11) | ((y & 7) << 8) | (((y >> 3) & 7) << 5) | (x >> 3)]
            attr = scr[6144 + (y >> 3) * 32 + (x >> 3)]
            if attr & 0x80:
                continue
            on = (byte >> (7 - (x & 7))) & 1
            col = attr & 7 if on else (attr >> 3) & 7
            lvl = 6 if attr & 0x40 else 4
            want = ((lvl if col & 2 else 0) << 6) | ((lvl if col & 4 else 0) << 3) | (lvl if col & 1 else 0)
            if img[y + PY][x + PX] != want:
                bad += 1
    print("frame2png: %s, paper vs SRAM page 5: %d pixels differ" % (out, bad))
    if len(sys.argv) > 4 and sys.argv[4] == "--test":
        want = [((0x4000 + i) & 255) ^ ((0x4000 + i) >> 8) for i in range(6144)]
        want += [(0x5800 + i) & 0x7F for i in range(768)]
        wrong = sum(1 for a, b in zip(scr, want) if a != b)
        print("frame2png: SRAM page 5 vs the pattern of test.asm: %d bytes differ%s" %
              (wrong, " (#5AFF = #FF: a 7FFD page answered wrong)" if scr[6911] == 0xFF else ""))
        bad += wrong
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
