#!/bin/bash
# The timeshift system test (ISim): tb_ts.v with sim/ts_test.asm (see tb_ts.v): snapshots a frame, F9, F10, F9;
# the slots, the restored state and the timing of the restored machine checked. ~1 hour.
#   sim/run_ts.sh [FRAMES] [SELFTEST] [GUITEST]   (default 12 0 0; the self-test: run_ts.sh 4 1;
#                                                the GUI: run_ts.sh 10 0 1 -> out/ts.png shows the panel)
#   ->  PASS / FAIL, out/ts.png, work/ts.log
set -e -o pipefail
cd "$(dirname "$0")"
case "$(uname -s)" in
MINGW*|MSYS*|CYGWIN*)
	XILINX_DIR=${XILINX_DIR:-/c/Xilinx/14.7/ISE_DS}
	export XILINX="$XILINX_DIR/ISE" PATH="$XILINX_DIR/ISE/bin/nt64:$XILINX_DIR/ISE/lib/nt64:$XILINX_DIR/common/bin/nt64:$XILINX_DIR/common/lib/nt64:$PATH"
	mkdir -p ${WORK:-work}/tmp
	export TEMP="$(cygpath -m "$PWD")/${WORK:-work}/tmp" TMP="$(cygpath -m "$PWD")/${WORK:-work}/tmp"
	export XILINXD_LICENSE_FILE=${XILINXD_LICENSE_FILE:-$(cygpath -m "$XILINX_DIR")/.xinstall/xilinx_ise.lic}
	GLBL="$(cygpath -m "$XILINX")/verilog/src/glbl.v"
	EXE=./tb_ts.exe ;;
*)
	source ${ISE_SETTINGS:-/opt/Xilinx/14.7/ISE_DS/settings64.sh} > /dev/null
	GLBL="$XILINX/verilog/src/glbl.v"
	EXE=./tb_ts ;;
esac
PY=${PYTHON:-python}
W=${WORK:-work}
mkdir -p $W out
sjasmplus ts_test.asm > /dev/null
make -s -C ../fw PYTHON=$PY > /dev/null && cp ../fw/gui_fw?.hex $W/
$PY ../tools/mkhex.py ../core.json $W/roms.hex 100000=work/ts_rom.bin 8000=work/ts_ram.bin
# the sources of the machine: karabas_minig.prj without the board top and the HDMI / OSD / DAC parts
grep -vE 'karabas_minig_top|hdmi|zhdmi|dvi|osd_overlay|kg_pcm5102|audio_samplerate|pll_reset' ../karabas_minig.prj \
	| sed 's|"rtl/|"../../rtl/|; s|"\.\./modules/|"../../../modules/|' > $W/tb_ts.prj
{ echo 'vhdl work "../pentagon128_sim.vhd"'; echo 'verilog work "../sram_model.v"'; echo 'verilog work "../sdram_model.v"'
  echo 'verilog work "../tb_ts.v"'; echo "verilog work \"$GLBL\""; } >> $W/tb_ts.prj
cd $W
fuse -intstyle silent -prj tb_ts.prj -L unisims_ver -L unisim -o $EXE -generic_top FRAMES=${1:-12} -generic_top SELFTEST=${2:-0} -generic_top GUITEST=${3:-0} work.tb_ts work.glbl \
	> fuse_ts.log 2>&1 || { grep -E "ERROR" fuse_ts.log | head -20; exit 1; }
printf 'run all\nquit\n' > run.tcl
$EXE -intstyle silent -tclbatch run.tcl > ts.log 2>&1 || true
grep -E "^tb_ts" ts.log | grep -vE "^tb_ts: frame" | tail -40
cd ..
$PY ../tools/frame2png.py $W/frame.txt $W/page5.hex out/ts.png > /dev/null 2>&1 || true
