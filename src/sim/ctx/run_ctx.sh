#!/bin/bash
# The T80 context save / restore test (ISim): tb_ctx.v with ctx_test.asm.
#   sim/ctx/run_ctx.sh [TSTATES] [SEED] [GAP]     (defaults 300000 1 1500)
# Prints PASS / FAIL; the log is sim/ctx/work/sim.log.
set -e -o pipefail
cd "$(dirname "$0")"
case "$(uname -s)" in
MINGW*|MSYS*|CYGWIN*)
	XILINX_DIR=${XILINX_DIR:-/c/Xilinx/14.7/ISE_DS}
	export XILINX="$XILINX_DIR/ISE" PATH="$XILINX_DIR/ISE/bin/nt64:$XILINX_DIR/ISE/lib/nt64:$XILINX_DIR/common/bin/nt64:$XILINX_DIR/common/lib/nt64:$PATH"
	mkdir -p work/tmp
	export TEMP="$(cygpath -m "$PWD")/work/tmp" TMP="$(cygpath -m "$PWD")/work/tmp"
	export XILINXD_LICENSE_FILE=${XILINXD_LICENSE_FILE:-$(cygpath -m "$XILINX_DIR")/.xinstall/xilinx_ise.lic}
	EXE=./tb_ctx.exe ;;
*)
	source ${ISE_SETTINGS:-/opt/Xilinx/14.7/ISE_DS/settings64.sh} > /dev/null
	EXE=./tb_ctx ;;
esac
PY=${PYTHON:-python}
mkdir -p work
sjasmplus ctx_test.asm > /dev/null
$PY -c "
d = open('work/ctx_test.bin', 'rb').read()
open('work/ctx_test.hex', 'w').write('\n'.join('%02x' % b for b in d) + '\n')"
T=../../../rtl/t80se
{ for f in T80_Pack T80_Reg T80_MCode T80_ALU T80 T80s; do echo "vhdl work \"$T/$f.vhd\""; done
  echo 'verilog work "../tb_ctx.v"'; } > work/tb.prj
cd work
fuse -intstyle silent -prj tb.prj -o $EXE -generic_top TSTATES=${1:-300000} -generic_top SEED=${2:-1} \
	-generic_top GAP=${3:-1500} work.tb_ctx > fuse.log 2>&1 || { grep -E "ERROR" fuse.log | head -20; exit 1; }
printf 'run all\nquit\n' > run.tcl
$EXE -intstyle silent -tclbatch run.tcl > sim.log 2>&1 || true
grep -E "^tb_ctx" sim.log | tail -25
