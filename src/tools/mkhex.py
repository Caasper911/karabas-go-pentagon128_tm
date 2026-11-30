#!/usr/bin/env python3
"""The ROMs of core.json as a $readmemh file for the SRAM model (sim/sram_model.v): @address lines + bytes.

    python tools/mkhex.py core.json sim/work/roms.hex [ADDR=FILE ...]

ADDR=FILE (hex SRAM address): more images over the ROMs, e.g. 100000=test.bin (in place of ROM 0, the 128
editor) or 8000=cube_p128.bin (RAM page 2 = #8000 of the CPU).
"""
import json
import os
import sys


def main():
    core, out = sys.argv[1], sys.argv[2]
    extra = [a.split("=", 1) for a in sys.argv[3:]]
    base = os.path.dirname(os.path.abspath(core))
    with open(core) as f:
        roms = json.load(f)["roms"]
    # the images are laid over each other here and every address is written once: ISim's $readmemh did not let
    # a later block at the same address (the test ROM over ROM 0) replace the earlier one
    mem = {}
    images = [(r["address"], os.path.join(base, r["filename"])) for r in roms if r["address"] < 1 << 21]
    images += [(int(a, 16), fn) for a, fn in extra]
    for addr, fn in images:
        with open(fn, "rb") as f:
            for i, b in enumerate(f.read()):
                mem[addr + i] = b
    with open(out, "w") as o:
        prev = None
        line = []
        for a in sorted(mem):
            if a != prev + 1 if prev is not None else True:
                if line:
                    o.write(" ".join(line) + "\n")
                    line = []
                o.write("@%x\n" % a)
            line.append("%02x" % mem[a])
            if len(line) == 16:
                o.write(" ".join(line) + "\n")
                line = []
            prev = a
        if line:
            o.write(" ".join(line) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
