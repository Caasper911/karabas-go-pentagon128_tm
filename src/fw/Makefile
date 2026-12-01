# The GUI program of the timeshift core (VexRiscv_Min of gui_soc: rv32i), xPack riscv-none-elf-gcc.
#   make          gui.bin (core.json: the ROM item at #400000) and gui_fw0..3.hex (the byte lanes of the RAM of
#                 gui_soc for the simulation, SIM = 1)
# (Windows: msys make has HOME=/home/<user>, so the xPack is also looked for in /c/Users/<user>/opt)
XPACK   ?= $(firstword $(wildcard $(HOME)/opt/xpack-riscv-none-elf-gcc-15.2.0-1/bin /c/Users/*/opt/xpack-riscv-none-elf-gcc-15.2.0-1/bin) $(HOME)/opt/xpack-riscv-none-elf-gcc-15.2.0-1/bin)
CROSS   := $(XPACK)/riscv-none-elf-
ifneq ($(filter MINGW% MSYS%,$(shell uname -s)),)
# msys make passes no TMP / LOCALAPPDATA / USERPROFILE to Windows programs (gcc fell back to C:/Windows)
export TMP := $(shell cygpath -w /tmp)
export TEMP := $(TMP)
export LOCALAPPDATA := $(shell cygpath -w -F 0x1c)
export USERPROFILE := $(shell cygpath -w -F 0x28)
endif
PYTHON  ?= python
CFLAGS  := -march=rv32i -mabi=ilp32 -Os -ffreestanding -fno-builtin -Wall -ffunction-sections -fdata-sections
LDFLAGS := -march=rv32i -mabi=ilp32 -nostdlib -nostartfiles -Wl,--gc-sections -T link.ld

all: gui.bin gui_fw0.hex

gui.elf: crt0.S font.S ../roms/font.bin gui.c mmio.h link.ld
	$(CROSS)gcc $(CFLAGS) $(LDFLAGS) crt0.S font.S gui.c -lgcc -o $@
	$(CROSS)size $@

gui.bin: gui.elf
	$(CROSS)objcopy -O binary $< $@

gui_fw0.hex: gui.bin mkhex4.py
	$(PYTHON) mkhex4.py gui.bin gui_fw

clean:
	rm -f gui.elf gui.bin gui_fw*.hex

# the panel drawn on the PC (host gcc): ../sim/out/panel_preview.png
preview: preview.c gui.c mmio.h ../roms/font.bin
	$(PYTHON) -c "d=open('../roms/font.bin','rb').read(); open('font_host.c','w').write('#include <stdint.h>\nconst uint8_t font[96][8] = {' + ','.join('{'+','.join(str(b) for b in d[i*8:i*8+8])+'}' for i in range(96)) + '};\n')"
	gcc -O1 -o preview.exe preview.c font_host.c
	./preview.exe
	$(PYTHON) ppm2png.py preview.ppm ../sim/out/panel_preview.png
