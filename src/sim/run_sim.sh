#!/bin/bash
# System simulation (ISim) of the machine with the SRAM model; the video output of frame N becomes out/<mode>.png,
# its paper area checked against the screen in the SRAM.
#   sim/run_sim.sh test [N]   sim/test.asm in place of the 128 ROM: a known screen pattern and the 7FFD pages,
#                             also checked against the pattern (default N = 6; ~25 min)
#   sim/run_sim.sh zx3d [N]   the cube of src/module-zx3d/z80/cube.asm (-DZX3D_BLIT) at #8000, a ROM of DI, JP #8000:
#                             zx3d draws, FLIP at INT, zx3d_blit copies the frame into the screen (default N = 5)
#   sim/run_sim.sh c16 [N]    sim/c16.asm at #8000: #EFF7 = 1, zx3d FORMAT 1 (16 colour bars, triangles), FLIP,
#                             zx3d_blit into pages 4 + 5; the paper checked as the 16c screen (default N = 3)
#   sim/run_sim.sh vp [N]     sim/vp.asm: VIEWPORT 4 4 3 3 over the screen of the "CPU" (sim/vp_pattern.py: a frame
#                             of tiles outside, junk inside, preloaded): zx3d_blit must write only the window
#   sim/run_sim.sh vp16 [N]   the same in 16 colours (pages 4 + 5) (default N = 3 for both)
#   sim/run_sim.sh boot [N]   the 128 ROM boots (default N = 100: hours)
set -e -o pipefail
cd "$(dirname "$0")"
case "$(uname -s)" in
MINGW*|MSYS*|CYGWIN*)
	XILINX_DIR=${XILINX_DIR:-/c/Xilinx/14.7/ISE_DS}
	export XILINX="$XILINX_DIR/ISE" PATH="$XILINX_DIR/ISE/bin/nt64:$XILINX_DIR/ISE/lib/nt64:$XILINX_DIR/common/bin/nt64:$XILINX_DIR/common/lib/nt64:$PATH"
	mkdir -p work/tmp
	export TEMP="$(cygpath -m "$PWD")/work/tmp" TMP="$(cygpath -m "$PWD")/work/tmp"
	export XILINXD_LICENSE_FILE=${XILINXD_LICENSE_FILE:-$(cygpath -m "$XILINX_DIR")/.xinstall/xilinx_ise.lic}
	GLBL="$(cygpath -m "$XILINX")/verilog/src/glbl.v"
	EXE=./tb_sys.exe ;;
*)
	source ${ISE_SETTINGS:-/opt/Xilinx/14.7/ISE_DS/settings64.sh} > /dev/null
	GLBL="$XILINX/verilog/src/glbl.v"
	EXE=./tb_sys ;;
esac
PY=${PYTHON:-python}
mkdir -p work out
MODE=${1:-test}
case "$MODE" in
test) N=${2:-6}; sjasmplus test.asm --raw=work/test.bin > /dev/null
	$PY ../tools/mkhex.py ../core.json work/roms.hex 100000=work/test.bin ;;
zx3d) N=${2:-5}; (cd ../../module-zx3d/z80 && sjasmplus -DZX3D_BLIT cube.asm --raw=cube_p128.bin > /dev/null)
	$PY -c "open('work/stub.bin','wb').write(bytes([0xF3, 0xC3, 0x00, 0x80]))"   # DI; JP #8000
	$PY ../tools/mkhex.py ../core.json work/roms.hex 100000=work/stub.bin 8000=../../module-zx3d/z80/cube_p128.bin ;;
c16) N=${2:-3}; sjasmplus c16.asm --raw=work/c16.bin > /dev/null
	$PY -c "open('work/stub.bin','wb').write(bytes([0xF3, 0xC3, 0x00, 0x80]))"   # DI; JP #8000
	$PY ../tools/mkhex.py ../core.json work/roms.hex 100000=work/stub.bin 8000=work/c16.bin ;;
vp|vp16) N=${2:-3}; VPM=$([ $MODE = vp16 ] && echo c16 || echo mono)
	sjasmplus $([ $MODE = vp16 ] && echo -DC16) vp.asm --raw=work/vp.bin > /dev/null
	$PY vp_pattern.py make $VPM work/page4.bin work/page5.bin
	$PY -c "open('work/stub.bin','wb').write(bytes([0xF3, 0xC3, 0x00, 0x80]))"   # DI; JP #8000
	$PY ../tools/mkhex.py ../core.json work/roms.hex 100000=work/stub.bin 8000=work/vp.bin 10000=work/page4.bin 14000=work/page5.bin ;;
boot) N=${2:-100}; $PY ../tools/mkhex.py ../core.json work/roms.hex ;;
*) echo "usage: $0 test|zx3d|c16|vp|vp16|boot [frame]"; exit 2 ;;
esac
# the sources of the machine: karabas_minig.prj without the board top and the HDMI / OSD parts
grep -vE 'karabas_minig_top|hdmi|zhdmi|dvi|osd_overlay|kg_pcm5102|audio_samplerate|pll_reset' ../karabas_minig.prj 	| sed 's|"rtl/|"../../rtl/|; s|"\.\./\.\./modules/|"../../../../modules/|; s|"\.\./module-zx3d/|"../../../module-zx3d/|' > work/tb.prj
{ echo 'vhdl work "../pentagon128_sim.vhd"'; echo 'verilog work "../sram_model.v"'; echo 'verilog work "../tb_sys.v"'; echo "verilog work \"$GLBL\""; } >> work/tb.prj
cd work
fuse -intstyle silent -prj tb.prj -L unisims_ver -L unisim -o $EXE -generic_top FRAMES=$N work.tb_sys work.glbl > fuse.log 2>&1 || { grep -E "ERROR" fuse.log | head -20; exit 1; }
printf 'run all\nquit\n' > run.tcl
$EXE -intstyle silent -tclbatch run.tcl | tee sim.log | grep -E "^tb_sys" || true
cd ..
$PY ../tools/frame2png.py work/frame.txt work/page5.hex out/$MODE.png $([ $MODE = test ] && echo --test) $([ $MODE = c16 -o $MODE = vp16 ] && echo --c16) $([ $MODE = c16 ] && echo --bars)
case "$MODE" in vp|vp16) $PY vp_pattern.py check $VPM work/page45.hex ;; esac
