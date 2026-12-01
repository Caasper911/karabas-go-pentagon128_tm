# Pentagon 128 TimeMachine (timeshift)

A Pentagon 128 core for Karabas Go Mini rev.G (Go / Mini later) that snapshots the whole machine into the SDRAM of
the board every period (OSD) and steps back / forward through the snapshots with F9 / F10. Made from
src/pentagon128 of ../karabas-go-core-zx3d (itself from karabas-go-core-profi): VHDL, SRAM only for the machine.
Kept: Pentagon 128 (128 KB), one AY / YM, DivMMC (esxDOS 0.9.0), USB keyboard, Kempston mouse, MCU link v2 OSD.

- Docs in Russian (README.md, docs/PLAN.md = state and checkboxes, docs/ARCHITECTURE.md); code, comments and
  commit messages in English. Keep the docs in step with every change.
- Layout: `modules/` = karabas-go-modules submodule (d3c2e42, as zx3d / Profi); `src/` = the core (rtl, sim, roms,
  core.json, Makefile, karabas_minig.prj with "../modules/..." paths); `src/make_core.py` = a text link to
  ../../karabas-go-tools/make_core/make_core.py.
- Build: `cd src && make minig` (MAP / PAR under tools/limited.sh: 35 min, 15 min silent; tools/par_multi.sh for
  cost tables near full slices); bump "build" in core.json with every change. Output p128tm.kg.
- Timeshift: rtl/timeshift/ts_engine.v (ring, freeze, copy, restore), ts_sdram.v (bursts of 8). The T80
  (rtl/t80se) has the MiSTer REG / DIRSet / DIR debug port, extended here with HALT and WZ, plus BOUND: the
  instruction boundary at which REG is the whole CPU state (no pending write-back of the previous instruction:
  T80 writes ALU / load results on the T1 edge of the next fetch). A restore = reset + DIRSet, released one
  T state before the frame position of the snapshot (T0 after a reset).
- Simulation (ISim, Windows ISE 14.7): `src/sim/ctx/run_ctx.sh [T] [SEED] [GAP]` (two T80s, the restored one must
  match the reference transaction for transaction, frame time included); `src/sim/run_ts.sh [FRAMES]` (whole
  machine with SRAM + SDRAM models: slot contents, restored state, timing of two restores of one slot).
  ISim: no Verilog hierarchical references into VHDL entities (the TB sees the engine through TS_DBG / TS_REG
  ports); inout between Verilog and VHDL does not pass values (pentagon128_sim.vhd splits the buses).
- sjasmplus: `--raw` ignores org gaps; the test programs use `device noslot64k` + `savebin`.
