# Pentagon 128 TimeMachine (timeshift)

A Pentagon 128 core for Karabas Go, Mini and Mini rev.G that snapshots the whole machine into the SDRAM of
the board every period (OSD) and steps back / forward through the snapshots with Win + Left / Right (the OSD
triggers Back / Forward), with a timeline panel drawn by its own GUI computer. Made from
src/pentagon128 of ../karabas-go-core-zx3d (itself from karabas-go-core-profi): VHDL, SRAM only for the machine.
Kept: Pentagon 128 (128 KB), one AY / YM, DivMMC (esxDOS 0.9.0), USB keyboard, Kempston mouse, MCU link v2 OSD.

- Docs in Russian (README.md, docs/PLAN.md = state and checkboxes, docs/ARCHITECTURE.md); code, comments and
  commit messages in English. Keep the docs in step with every change.
- Layout: `modules/` = karabas-go-modules submodule (d3c2e42, as zx3d / Profi); `src/` = the core (rtl, sim, roms,
  core.json, Makefile, karabas_minig.prj with "../modules/..." paths); `src/make_core.py` = a text link to
  ../../karabas-go-tools/make_core/make_core.py.
- Build: `cd src && make` (go, mini, minig one after the other) or `make <board>` (MAP / PAR under tools/limited.sh:
  35 min, 15 min silent; tools/par_multi.sh for cost tables near full slices); bump "build" in core.json with every
  change. Output p128tm.kg (make_core --boards <board> keeps the other boards' bitstreams of the existing .kg).
- Boards: rtl/karabas_{go,mini,minig}_top.vhd. Go / Mini have the ports of the Profi core tops (their UCF pin lists
  come from karabas-go-core-profi, the timing part is ours, the same in all three). Go: no HDMI, the OSD picture
  to the VGA DAC (V_CLK = clk_bus inverted), PCM5102 sound, MCU INT on MCU_IO(0). Mini: HDMI, sigma-delta sound
  outputs (AUDIO_L / R; VHDL is not case sensitive: the mix signals are mix_l / mix_r), MCU INT on MCU_IO(1).
- Timeshift: rtl/timeshift/ts_engine.v (ring, freeze, copy, restore), ts_sdram.v (bursts of 8). The T80
  (rtl/t80se) has the MiSTer REG / DIRSet / DIR debug port, extended here with HALT and WZ, plus BOUND: the
  instruction boundary at which REG is the whole CPU state (no pending write-back of the previous instruction:
  T80 writes ALU / load results on the T1 edge of the next fetch). A restore = reset + DIRSet, released one
  T state before the frame position of the snapshot (T0 after a reset).
- Simulation (ISim, Windows ISE 14.7): `src/sim/ctx/run_ctx.sh [T] [SEED] [GAP]` (two T80s, the restored one must
  match the reference transaction for transaction, frame time included); `src/sim/run_ts.sh [FRAMES]` (whole
  machine with SRAM + SDRAM models: slot contents, restored state, timing of two restores of one slot;
  `run_ts.sh 4 1` the self-test, `run_ts.sh 10 0 1` the GUI with its program; WORK=dir for a second run at once).
  ISim: no Verilog hierarchical references into VHDL entities (the TB sees the engine through TS_DBG / TS_REG
  ports); inout between Verilog and VHDL does not pass values (pentagon128_sim.vhd splits the buses).
- GUI: rtl/gui/gui_soc.v = VexRiscv_Min (rv32i, pythondata-cpu-vexriscv 642ecfe) + 16 KB BRAM + a 256 x 64 x 4-bit
  overlay window (read with the HC_O / VC_O counters of pentagon_video) + registers (engine ring / goto / resume /
  hold, keyboard capture, MCU RTC, border, OSD). Its program src/fw (C, xPack riscv-none-elf-gcc, -march=rv32i)
  is a ROM item of core.json at #400000 (the MCU loader; memory.vhd writes the SRAM only below #200000):
  changing the GUI needs only `make` (the .kg), no FPGA build. `make -C fw preview` draws the panel on the PC
  (sim/out/panel_preview.png). The Spectrum Z80 is never used for the GUI (its state is the snapshot).
- Keys: the MCU keeps the keys of its hotkeys (Win + Left / Right) out of the keyboard report: the engine counts
  Back / Forward presses for the GUI (TS1); no key reaches the Spectrum while Win is held; F1..F12 never do.
- OSD switch indexes are fixed (pages of core.json only reorder): 1 unused (DivMMC is always on), 9 = Idle stop.
- sjasmplus: `--raw` ignores org gaps; the test programs use `device noslot64k` + `savebin`.
