#!/usr/bin/env python3
"""gui.bin as the 4 byte lanes of the RAM of gui_soc (4096 words) for $readmemh: PREFIX0.hex .. PREFIX3.hex.

    python mkhex4.py gui.bin gui_fw
"""
import sys

data = open(sys.argv[1], "rb").read()
assert len(data) <= 16384, "the program is bigger than 16 KB"
data += bytes(16384 - len(data))
for lane in range(4):
    with open("%s%d.hex" % (sys.argv[2], lane), "w") as f:
        f.write("\n".join("%02x" % data[4 * i + lane] for i in range(4096)) + "\n")
