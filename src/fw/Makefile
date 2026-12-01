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

gui.elf: crt0.S gui.c mmio.h link.ld
	$(CROSS)gcc $(CFLAGS) $(LDFLAGS) crt0.S gui.c -lgcc -o $@
	$(CROSS)size $@

gui.bin: gui.elf
	$(CROSS)objcopy -O binary $< $@

gui_fw0.hex: gui.bin mkhex4.py
	$(PYTHON) mkhex4.py gui.bin gui_fw

clean:
	rm -f gui.elf gui.bin gui_fw*.hex
