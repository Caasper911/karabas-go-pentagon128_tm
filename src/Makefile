# Pentagon 128 TimeMachine core: Karabas Go, Mini, Mini rev.G: the ISE 14.7 command line flow of the Profi core.
#
#   make                 all boards one after the other: go, mini, minig (each: XST, MAP, PAR, bitgen, .kg)
#   make minig           one board (go / mini / minig)
#   make minig-xst       one step: minig-xst (.ngc), minig-impl (.bin), minig-core (.kg)
#   make minig-report    LUTs, slices, block RAMs and the timing result of the last build
#   make clean           the intermediate files (not the .bin / .kg files)
#
# Inputs: karabas_minig.prj (the sources; the shared modules as "../modules/rtl/..."), .xst, .ucf, .ut.
# MAP and PAR run under tools/limited.sh (35 min each, 15 min of a silent log: the build rule of the cores).

PART = xc6slx25-ftg256-2
BOARDS = go mini minig

SHELL = /bin/bash
.SHELLFLAGS = -e -o pipefail -c
.NOTPARALLEL:
.DEFAULT_GOAL := all

ifneq ($(filter MINGW% MSYS% CYGWIN%,$(shell uname -s)),)
# Windows: ISE nt64, the 32-bit bitgen (nt64 fails on Windows 10); msys make passes no TEMP / TMP /
# XILINXD_LICENSE_FILE / LOCALAPPDATA to its recipes
XILINX_DIR ?= /c/Xilinx/14.7/ISE_DS
ISE_BIN ?= $(XILINX_DIR)/ISE/bin/nt64
BITGEN_BIN ?= $(XILINX_DIR)/ISE/bin/nt
ISE_TMP := $(shell cygpath -m "$(CURDIR)")/xst/tmp
ISE_LIC ?= $(shell cygpath -m "$(XILINX_DIR)")/.xinstall/xilinx_ise.lic
ISE_ENV = mkdir -p xst/tmp; export TEMP="$(ISE_TMP)" TMP="$(ISE_TMP)" XILINXD_LICENSE_FILE="$(ISE_LIC)"
XIL = $(ISE_ENV) XILINX="$(XILINX_DIR)/ISE" PATH="$(ISE_BIN):$(XILINX_DIR)/ISE/lib/nt64:$(XILINX_DIR)/common/bin/nt64:$(XILINX_DIR)/common/lib/nt64:$$$$PATH";
XIL_BITGEN = $(ISE_ENV) XILINX="$(XILINX_DIR)/ISE" PATH="$(BITGEN_BIN):$(XILINX_DIR)/ISE/lib/nt:$(XILINX_DIR)/common/bin/nt:$(XILINX_DIR)/common/lib/nt:$$$$PATH";
export LOCALAPPDATA := $(shell cygpath -w -F 0x1c)
export USERPROFILE := $(shell cygpath -w -F 0x28)
else
ISE_SETTINGS ?= /opt/Xilinx/14.7/ISE_DS/settings64.sh
XIL = source $(ISE_SETTINGS) > /dev/null;
XIL_BITGEN = $(XIL)
endif

KG = p128tm.kg
JSON = core.json
PYTHON ?= python3
# make_core.py: a symlink to karabas-go-tools; without symlinks (git on Windows) a text file with its target
MAKE_CORE := $(shell test -L make_core.py || ! head -c 2 make_core.py | grep -q '\.\.' && echo make_core.py || cat make_core.py)
LIMITED = tools/limited.sh

# map / par options of the Mini G build of the Profi core (cost table 3)
MAP_T_minig ?= 4          # the table varies by build near full slices: run tools/par_multi.sh 4 5 (26112906: 5, 26112907: 4)
MAP_T_go ?= 4
MAP_T_mini ?= 4
MAP_minig = -logic_opt off -ol high -xe n -t $(MAP_T_minig) -xt 0 -register_duplication off -r 4 -global_opt off -mt 2 -detail -ir off -pr b -lc off -power off
PAR_minig = -ol high -xe n -mt 4
MAP_go = -logic_opt off -ol high -xe n -t $(MAP_T_go) -xt 0 -register_duplication off -r 4 -global_opt off -mt 2 -detail -ir off -pr b -lc off -power off
MAP_mini = -logic_opt off -ol high -xe n -t $(MAP_T_mini) -xt 0 -register_duplication off -r 4 -global_opt off -mt 2 -detail -ir off -pr b -lc off -power off
PAR_go = $(PAR_minig)
PAR_mini = $(PAR_minig)

INCLUDES = $(wildcard ../modules/rtl/mcu/*.vh)

# the GUI program (src/fw: xPack riscv-none-elf-gcc), a ROM item of core.json
fw/gui.bin: $(wildcard fw/*.c fw/*.h fw/*.S fw/link.ld fw/Makefile) roms/font.bin
	$(MAKE) -C fw PYTHON=$(PYTHON)

.PHONY: all clean $(BOARDS) $(BOARDS:=-xst) $(BOARDS:=-impl) $(BOARDS:=-core) $(BOARDS:=-report)

all: $(BOARDS)

define board
SRC_$(1) := $$(shell sed -n 's/^[a-z]* work "\(.*\)"/\1/p' karabas_$(1).prj)

karabas_$(1).ngc: karabas_$(1).prj karabas_$(1).xst $$(SRC_$(1)) $(INCLUDES)
	mkdir -p xst/projnav.tmp
	$(XIL) xst -intstyle ise -ifn karabas_$(1).xst -ofn karabas_$(1).syr > xst.log || { grep -E "^ERROR" karabas_$(1).syr | head -20; exit 1; }

karabas_$(1).bin: karabas_$(1).ngc karabas_$(1).ucf karabas_$(1).ut
	$(XIL) ngdbuild -intstyle ise -dd _ngo -nt timestamp -uc karabas_$(1).ucf -p $(PART) karabas_$(1).ngc karabas_$(1).ngd > ngdbuild.log || { grep -E "^ERROR" ngdbuild.log | head -20; exit 1; }
	$(XIL) $(LIMITED) map.log map -intstyle ise -p $(PART) -w $(MAP_$(1)) -o karabas_$(1)_map.ncd karabas_$(1).ngd karabas_$(1).pcf
	$(XIL) $(LIMITED) par.log par -w -intstyle ise $(PAR_$(1)) karabas_$(1)_map.ncd karabas_$(1).ncd karabas_$(1).pcf
	$(XIL) trce -intstyle ise -v 3 -s 2 -n 3 -fastpaths -xml karabas_$(1).twx karabas_$(1).ncd -o karabas_$(1).twr karabas_$(1).pcf -ucf karabas_$(1).ucf > trce.log
	@grep -q "All constraints were met" karabas_$(1).par || { echo "timing not met: see karabas_$(1).twr"; exit 1; }
	$(XIL_BITGEN) bitgen -intstyle ise -f karabas_$(1).ut karabas_$(1).ncd > bitgen.log

kg_$(1).stamp: karabas_$(1).bin $(JSON) $$(wildcard roms/*) fw/gui.bin
	$(PYTHON) $(MAKE_CORE) $(JSON) $(KG) --boards $(1)
	touch $$@

$(1): kg_$(1).stamp
$(1)-xst: karabas_$(1).ngc
$(1)-impl: karabas_$(1).bin
$(1)-core: kg_$(1).stamp
$(1)-report:
	@grep -E "Number of (Slice Registers|Slice LUTs|occupied Slices|RAMB16BWERs|RAMB8BWERs|DSP48A1s):" karabas_$(1)_map.mrp
	@grep -E "constraints? (was|were) met|constraints? not met|Timing Score" karabas_$(1).par | sort -u
endef

$(foreach b,$(BOARDS),$(eval $(call board,$(b))))

clean:
	rm -f kg_*.stamp xst.log ngdbuild.log map.log par.log trce.log bitgen.log
	rm -rf xst _ngo _xmsgs xlnx_auto_0_xdb iseconfig
	rm -f $(foreach b,$(BOARDS),$(addprefix karabas_$(b),.ngc .ngd .ngr .syr .lso .bld .pcf .ncd _map.ncd _map.ngm \
		_map.map _map.mrp _map.xrpt .par .pad _pad.csv _pad.txt .twr .twx .unroutes .xpi .ptwx .bgn .bit .drc \
		_bitgen.xwbt _summary.xml _usage.xml _xst.xrpt _ngdbuild.xrpt _par.xrpt _guide.ncd))
