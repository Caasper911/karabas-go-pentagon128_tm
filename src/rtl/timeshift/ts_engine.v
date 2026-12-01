// ts_engine: the timeshift of the Pentagon 128 core. Snapshots of the machine (RAM pages 0..7, the CPU, the ports,
// the AY) in a ring of slots in the SDRAM, taken every PERIOD (OSD) and stepped through with F9 / F10.
//
// The moment of a snapshot (T0) is an instruction boundary of the CPU (BOUND of T80): its state is then all on REG.
// An automatic snapshot does not stop the CPU: at T0 (a clock between two T states) the CPU, port and AY state is
// latched (ctx_snap) and the RAM is copied while the CPU runs on. Every CPU write to RAM pages 0..7 until the copy
// has read the last byte is logged with the byte it overwrites (the undo log: the old byte is read from the SRAM
// in a free clock between WR_n going low and the write itself, ~7 clocks later); after the copy the log is played
// back newest first into the slot (byte writes to the SDRAM), so every byte ends up as it was at T0. A log
// overflow (more than LOG_N writes during the ~6 ms copy) drops the snapshot.
// F9 ("now" before a restore) and the self-test freeze the CPU at the boundary instead (freeze: its clock enable
// held low), they restore right after. A restore holds the CPU in reset while the slot is copied back, loads the registers (DIRSet)
// and the ports, and lets the CPU run again at the frame position of the snapshot: the first T state (T0 of the
// reset) at position pf - 1, so the program sees the same INT timing as when the snapshot was taken.
//
// The frame position: tcnt counts the T states (ENA_CPU) from the start of the INT pulse (71680 a frame).
//
// SDRAM (word addresses, ts_sdram): slot s (0..254) = 64 K words (the RAM, byte 2i + 1 in the high byte of word i)
// at s << 16; its header = 32 words at #FF0000 + s * 32: the bits of ctx (below), word w = ctx[16w + 15 : 16w].
// The copy streams 32 + 65536 words through a FIFO of 32 words: SRAM side one byte per free SRAM clock (DMA of
// memory.vhd), SDRAM side bursts of 8 words.
//
// The ring: slots oldest .. newest (circular, up to SLOTS = 254; slot 254 is the self-test), pos = the slot of the last snapshot taken or restored.
// live = the machine runs on from pos (a snapshot was taken there, not restored), i.e. its state now is newer than
// any slot.
//   automatic (timer):  save to pos + 1 (the slots after it are dropped: newest = pos + 1), live = 1
//   F9 (back):          live: save "now" to pos + 1, restore pos (the snapshot before "now");
//                       else: restore pos - 1 (if pos is not the oldest); live = 0
//   F10 (forward):      not live and pos is not the newest: restore pos + 1; live = 0
//   GUI goto slot s:    restore s (live: "now" saved to pos + 1 first, as F9)
//   F10, live:          the self-test: save to slot SLOTS (not in the ring), read it back and compare with the
//                       SRAM and the live state (test_res), restore it; the top shows test_res on the border
// After a snapshot or a restore the timer starts again. "Idle stop": after IDLE_N automatic snapshots without
// keyboard / mouse input no more are taken (the history before stays); the first input takes one at once.
// Pause (OSD) freezes the CPU at a boundary too: F9 / F10
// work in the pause (the screen shows the restored RAM), the CPU runs again when the pause is off.
//
// ctx (the header of a snapshot, 512 bits):
//   228..0    REG of T80: A F A' F' I R SP PC BC DE HL IX BC' DE' HL' IY IM IFF1 IFF2 HALT WZ (see T80.vhd)
//   239..232  #7FFD   247..240 #FE   255..248 #E3 (DivMMC)   256 SD CS of DivMMC
//   271..264  the AY register select   399..272 AY registers 0..15
//   416..400  pf: the frame position of the snapshot (T states from the INT)
//   511..496  #5354 ("TS")
`default_nettype none

module ts_engine #(
	parameter FRAME_T = 71680,   // T states a frame (Pentagon 50 Hz)
	parameter WINDOW  = 8192,    // automatic snapshots: frozen before this frame position
	parameter SLOTS   = 254,     // ring slots (0 .. SLOTS - 1); slot SLOTS: the self-test
	parameter SIM_PERIOD = 0,    // > 0: the period in frames (simulation), not from the OSD
	parameter LOG_N   = 8192,    // undo log entries (block RAM: LOG_N x 25 bits)
	parameter IDLE_N  = 30       // "Idle stop": automatic snapshots without input before they stop (~12 % of the ring)
) (
	input  wire         clk,
	input  wire         rst,                 // power-on, the loader: the ring is empty
	input  wire         mreset,              // the machine is in reset: no work, the CPU not held

	// the CPU
	input  wire         ena_cpu,             // the T state enable of the machine (1 clock of 8)
	output reg          freeze,              // hold the CPU (its CEN = ena_cpu & ~freeze)
	output reg          cpu_rst,             // reset the CPU (restore)
	output reg          cpu_dirset,
	output wire [228:0] cpu_dir,
	input  wire         cpu_bound,
	input  wire [228:0] cpu_reg,
	input  wire         cpu_mreq_n,          // the CPU bus: its writes are logged during a copy
	input  wire         cpu_wr_n,
	input  wire [15:0]  cpu_a,
	input  wire         int_n,               // the INT of the video

	// the state of the machine for a snapshot, its loading
	input  wire [7:0]   p7ffd,
	input  wire [7:0]   pfe,
	input  wire [7:0]   pe3,
	input  wire         sd_cs_n,
	input  wire [7:0]   ay_addr,
	input  wire [127:0] ay_regs,
	input  wire         div_mapped,          // DivMMC ROM / RAM paged in (automap, mapcond or conmem): no snapshot
	output reg          ld_ports,            // one clock: load the ports below
	output wire [7:0]   ld_7ffd,
	output wire [7:0]   ld_fe,
	output wire [7:0]   ld_e3,
	output wire         ld_sd_cs_n,
	output reg          ay_own,              // the AY bus is the engine's (BDIR, BC, DI below)
	output reg          ay_bdir,
	output reg          ay_bc,
	output reg  [7:0]   ay_di,

	// OSD
	input  wire         ts_on,               // automatic snapshots
	input  wire [2:0]   ts_period,           // 0.2 0.5 1 2 5 10 30 60 s
	input  wire         key_back,            // F9 (OSD trigger)
	input  wire         key_fwd,             // F10
	input  wire         pause,
	input  wire         idle_stop,           // OSD "Idle stop": no automatic snapshots after IDLE_N of them without input
	input  wire         activity,            // a clock: keyboard / mouse input
	output wire         idle,                // the automatic snapshots are stopped (no input)
	output wire         frozen,              // the CPU is held now (the GUI takes the keyboard only then)
	input  wire         rw_pause,            // OSD "Pause on rewind": hold the CPU while F9 / F10 are being pressed
	output wire         hold,                // the CPU is held by the pause, rw_pause or the GUI (mute the sound)

	// the GUI (gui_soc)
	input  wire         gui_goto,            // a clock: restore slot gui_slot (live: "now" is saved first)
	input  wire [7:0]   gui_slot,
	input  wire         gui_resume,          // a clock: end the hold of F9 / F10 now
	input  wire         gui_hold,            // hold the CPU (as the pause) while the GUI is open
	output wire [7:0]   st_oldest,
	output wire [7:0]   st_newest,
	output wire         st_empty,
	output wire         st_live,
	output reg  [7:0]   snap_cnt,            // snapshots added to the ring (a counter)
	output reg  [7:0]   snap_slot,           // the slot of the last one
	output reg  [7:0]   key_cnt,             // Back / Forward presses (a counter: the GUI does not see the hotkeys)

	// the SRAM (memory.vhd DMA)
	output wire         dma_req,
	output wire         dma_we,
	output wire [16:0]  dma_a,
	output wire [7:0]   dma_d,
	input  wire         dma_ack,
	input  wire [7:0]   dma_q,

	// the SDRAM (ts_sdram)
	input  wire         sd_ready,
	input  wire         sd_idle,
	output reg          sd_req,
	output reg          sd_we,
	output wire [23:0]  sd_addr,
	output wire         sd_bwr,              // a byte write (the undo log)
	output wire         sd_bsel,
	output wire [7:0]   sd_bdata,
	input  wire         sd_start,
	output wire [15:0]  sd_wdata,
	input  wire         sd_wr_next,
	input  wire         sd_rd_valid,
	input  wire [15:0]  sd_rdata,

	output wire         busy,                // a snapshot or a restore in progress
	output reg  [1:0]   test_res,            // self-test (F10 in a live machine): bit 0 RAM, bit 1 header differ
	output wire         test_show,           // the result is to be shown (~2 s)
	output wire [3:0]   dbg_st,
	output reg          dbg_t0,              // the clock of T0 of an automatic snapshot (simulation)
	output wire [12:0]  dbg_log,             // undo log entries of the last snapshot
	output wire [7:0]   dbg_pos,
	output wire [7:0]   dbg_count
);
	localparam [7:0]  SLOTS8  = SLOTS;
	localparam [16:0] FRAME17 = FRAME_T;

	// ------------------------------------------------------------------------------------ frame position, timer
	reg [16:0] tcnt;
	reg        int_r, int_start;
	reg [11:0] fcnt;                         // frames since the last snapshot / restore
	reg        due;
	reg [11:0] period_f;
	reg [5:0]  idle_n;                       // automatic snapshots since the last input
	reg [3:0]  frz_n;                        // frames waited for T0 (S_FRZ)
	assign frozen = freeze;
	assign idle = idle_stop && (idle_n >= IDLE_N);

	always @* case (ts_period)
		3'd0: period_f = 12'd10;
		3'd1: period_f = 12'd25;
		3'd2: period_f = 12'd50;
		3'd3: period_f = 12'd100;
		3'd4: period_f = 12'd250;
		3'd5: period_f = 12'd500;
		3'd6: period_f = 12'd1500;
		default: period_f = 12'd3000;
	endcase
	wire [11:0] period_x = (SIM_PERIOD != 0) ? SIM_PERIOD : period_f;

	// ------------------------------------------------------------------------------------ ring
	reg [7:0] oldest, newest, pos;
	reg       empty, live;

	function [7:0] inc(input [7:0] x);
		inc = (x == SLOTS - 1) ? 8'd0 : x + 1'b1;
	endfunction
	function [7:0] dec(input [7:0] x);
		dec = (x == 8'd0) ? SLOTS - 1 : x - 1'b1;
	endfunction

	assign dbg_pos = pos;
	assign dbg_count = empty ? 8'd0 : (newest >= oldest ? newest - oldest + 1'b1 : newest + SLOTS8 - oldest + 1'b1);

	// ------------------------------------------------------------------------------------ keys
	reg back_r, fwd_r, back_p, fwd_p;
	// "Pause on rewind": every F9 / F10 holds the CPU for HOLD_F more frames; it runs again (from the frame position
	// of the restored snapshot) when no key came for that long. paused = the OSD pause or this hold.
	localparam [7:0] HOLD_F = 8'd150;        // 3 s
	reg [7:0] hold_f;
	wire      paused = pause | (hold_f != 8'd0) | gui_hold;
	assign hold = paused;
	reg       goto_p;
	reg [7:0] goto_s;
	// slot s holds a snapshot of the ring
	wire      goto_ok = !empty && ((newest >= oldest) ? (goto_s >= oldest && goto_s <= newest)
	                                                  : (goto_s >= oldest || goto_s <= newest));
	assign st_oldest = oldest;
	assign st_newest = newest;
	assign st_empty = empty;
	assign st_live = live;

	// ------------------------------------------------------------------------------------ main FSM
	localparam [3:0] S_RESET = 4'd0, S_IDLE = 4'd1, S_FRZ = 4'd2, S_PF = 4'd3, S_START = 4'd4, S_SAVE = 4'd5,
	                 S_LOAD = 4'd6, S_APPLY = 4'd7, S_REL = 4'd8, S_DONE = 4'd9, S_VERIFY = 4'd10, S_UNDO = 4'd11,
	                 S_FIN = 4'd12;
	localparam [2:0] OP_PAUSE = 3'd0, OP_AUTO = 3'd1, OP_BACK = 3'd2, OP_FWD = 3'd3, OP_TEST = 3'd4, OP_GOTO = 3'd5;
	localparam [7:0] TEST_SLOT = SLOTS;

	(* fsm_extract = "no" *) reg [3:0] st;
	reg [2:0]  op;
	reg [6:0]  show_f;                       // frames the test result is still shown
	reg        win;                          // freeze only in the window of the frame
	reg        save_now;                     // OP_BACK: save first
	reg [7:0]  slot;                         // of the job
	reg [7:0]  ld_slot;                      // OP_BACK with save_now: restore this one after the save
	reg [16:0] pf;                           // the frame position of the freeze (of the snapshot)
	reg [16:0] rel_t;                        // release the freeze in the T state with tcnt = rel_t (restore)
	reg        rel_pending;
	reg [6:0]  ap;                           // APPLY step
	wire [6:0] api = ap - 7'd8;              // AY step: register api[4:1], api[0] = 0 select, 1 data
	reg [511:0] ctx_reg;                     // the header read back

	assign busy = (st != S_IDLE) && (st != S_RESET);
	assign test_show = (show_f != 7'd0);
	assign dbg_st = st;

	// the live state as the header, latched at T0 (ctx_snap; pf is put in when known)
	wire [511:0] ctx_live = {16'h5354, 79'd0, 17'd0, ay_regs, ay_addr, 7'd0, sd_cs_n, pe3, pfe, p7ffd, 3'd0, cpu_reg};
	reg  [511:0] ctx_snap;
	wire [511:0] ctx_hdr = {ctx_snap[511:417], pf, ctx_snap[399:0]};

	// ------------------------------------------------------------------------------------ the undo log
	reg [24:0]  logm [0:LOG_N-1];            // {byte address in pages 0..7 (17 bits), the old byte}
	reg [24:0]  logq;
	reg [12:0]  lw;                          // entries
	reg [12:0]  lr;                          // the entry being played back
	reg         log_on, log_ovf;
	reg         u_sel;                       // the DMA port reads the old byte of a CPU write this clock
	reg [16:0]  u_a;
	reg         wr_seen;
	reg [1:0]   up;                          // play back step
	wire [2:0]  cpu_page = (cpu_a[15:14] == 2'b01) ? 3'd5 : (cpu_a[15:14] == 2'b10) ? 3'd2 : p7ffd[2:0];
	wire        cpu_ramwr = !cpu_mreq_n && !cpu_wr_n && (cpu_a[15:14] != 2'b00);
	reg [12:0]  lw_last;                     // entries of the last snapshot (simulation)
	assign dbg_log = lw_last;

	// the copy side of the DMA port (c_*) and the undo reads (u_sel) on it
	reg         c_req, c_we;
	reg  [16:0] c_a;
	reg  [7:0]  c_d;
	assign dma_req = u_sel | c_req;
	assign dma_we  = u_sel ? 1'b0 : c_we;
	assign dma_a   = u_sel ? u_a : c_a;
	assign dma_d   = c_d;
	wire        c_ack = dma_ack & !u_sel;

	always @(posedge clk) begin
		if (u_sel && dma_ack && log_on && !log_ovf)
			logm[lw] <= {u_a, dma_q};
		logq <= logm[lr];
	end

	assign cpu_dir    = ctx_reg[228:0];
	assign ld_7ffd    = ctx_reg[239:232];
	assign ld_fe      = ctx_reg[247:240];
	assign ld_e3      = ctx_reg[255:248];
	assign ld_sd_cs_n = ctx_reg[256];
	wire [16:0] ctx_pf = ctx_reg[416:400];

	// ------------------------------------------------------------------------------------ the copy
	// FIFO 32 x 16 (LUT RAM: one write a clock, no reset of the array)
	reg [15:0] fifo [0:31];
	reg [5:0]  wp, rp;
	wire [5:0] fcount = wp - rp;            // words in (a push is written in the clock after it is decided)
	wire [5:0] fcount_p = fcount + push;    // with the push in flight
	wire [15:0] fhead = fifo[rp[4:0]];
	wire [4:0] rp1 = rp[4:0] + 1'b1;
	wire [15:0] fnext = fifo[rp1];
	reg        push;
	reg [15:0] push_d;

	always @(posedge clk)
		if (push)
			fifo[wp[4:0]] <= push_d;

	reg        job_we;                       // 1: SRAM -> SDRAM (save), 0: SDRAM -> SRAM (restore)
	reg [13:0] bi;                           // SDRAM bursts issued (4 header + 8192 RAM)
	reg [3:0]  bwords;                       // words of the burst in progress (0 = none)
	reg [16:0] wi;                           // words of the SRAM side (32 header + 65536 RAM)
	reg        hb;                           // the byte of the word on the SRAM side
	reg [7:0]  lo;

	wire [13:0] bi_ram = bi - 14'd4;
	assign sd_addr = (st == S_UNDO) ? {slot, logq[24:9]} :                         // a logged byte (its word)
	                 (bi < 14'd4) ? {8'hFF, 3'b000, slot, bi[1:0], 3'b000} :   // header: #FF0000 + s * 32
	                                {slot, bi_ram[12:0], 3'b000};
	assign sd_bwr = (st == S_UNDO);
	assign sd_bsel = logq[8];
	assign sd_bdata = logq[7:0];
	assign sd_wdata = fhead;
	wire [16:0] wi_ram = wi - 17'd32;
	wire [16:0] wi_ram1 = wi - 17'd31;      // of the next word
	wire        sram_side_done = (wi == 17'd65568);
	wire        sdram_side_done = (bi == 14'd8196) && (bwords == 4'd0);
	wire [15:0] ctx_word = ctx_hdr[{wi[4:0], 4'b0000} +: 16];

	// ------------------------------------------------------------------------------------ restore release time
	wire [16:0] rel_calc = (ctx_pf >= 17'd2) ? ctx_pf - 17'd2 : ctx_pf + FRAME17 - 17'd2;

	integer k;

	always @(posedge clk) begin
		// frame position: tcnt of a T state = T states since the start of the INT pulse
		int_r <= int_n;
		if (int_r && !int_n)
			int_start <= 1'b1;
		if (ena_cpu) begin
			if (int_start) begin
				tcnt <= 17'd0;
				int_start <= 1'b0;
			end else
				tcnt <= tcnt + 1'b1;
		end

		// keys: rising edges, one of each kept until handled
		back_r <= key_back;
		fwd_r  <= key_fwd;
		if (key_back && !back_r) back_p <= 1'b1;
		if (key_fwd && !fwd_r)   fwd_p <= 1'b1;
		if ((key_back && !back_r) || (key_fwd && !fwd_r))
			key_cnt <= key_cnt + 1'b1;
		if (int_r && !int_n && hold_f != 8'd0)
			hold_f <= hold_f - 1'b1;
		if (rw_pause && ((key_back && !back_r) || (key_fwd && !fwd_r)))
			hold_f <= HOLD_F;
		if (!rw_pause || gui_resume)
			hold_f <= 8'd0;
		if (gui_goto) begin
			goto_p <= 1'b1;
			goto_s <= gui_slot;
		end

		if (int_r && !int_n && show_f != 7'd0)
			show_f <= show_f - 1'b1;

		// timer: frames with the CPU running
		if (int_r && !int_n && !freeze && !mreset && ts_on) begin
			if (fcnt + 1'b1 >= period_x) begin
				due  <= !idle;                   // "Idle stop": none while no input came
				fcnt <= 12'd0;
			end else
				fcnt <= fcnt + 1'b1;
		end
		if (activity) begin
			if (idle && ts_on)
				due <= 1'b1;                     // back from a stop: the state of this moment at once
			idle_n <= 6'd0;
		end
		if (!ts_on)
			due <= 1'b0;

		push        <= 1'b0;
		ld_ports    <= 1'b0;
		cpu_dirset  <= 1'b0;
		dbg_t0      <= 1'b0;

		// the undo log: a CPU write to RAM (WR_n low a T state before the write clock) -> read its old byte
		if (!cpu_ramwr)
			wr_seen <= 1'b0;
		if (log_on && cpu_ramwr && !wr_seen) begin
			wr_seen <= 1'b1;
			u_sel <= 1'b1;
			u_a <= {cpu_page, cpu_a[13:0]};
		end
		if (u_sel && dma_ack) begin
			u_sel <= 1'b0;
			if (lw == LOG_N - 1)
				log_ovf <= 1'b1;
			else if (log_on && !log_ovf)
				lw <= lw + 1'b1;
		end

		if (rst) begin
			st <= S_RESET;
			freeze <= 1'b0;
			cpu_rst <= 1'b0;
			ay_own <= 1'b0;
			c_req <= 1'b0;
			u_sel <= 1'b0;
			log_on <= 1'b0;
			sd_req <= 1'b0;
			empty <= 1'b1;
			live <= 1'b1;
			oldest <= 8'd0; newest <= 8'd0; pos <= 8'd0;
			back_p <= 1'b0; fwd_p <= 1'b0; due <= 1'b0; fcnt <= 12'd0;
			goto_p <= 1'b0;
			snap_cnt <= 8'd0;
			snap_slot <= 8'd0;
			idle_n <= 6'd0;
			rel_pending <= 1'b0;
			int_start <= 1'b0;
			tcnt <= 17'd0;
			show_f <= 7'd0;
			test_res <= 2'b00;
			hold_f <= 8'd0;
		end else if (mreset) begin
			// the machine is reset: drop any work (a slot being written is not added to the ring)
			st <= (st == S_RESET) ? S_RESET : S_IDLE;
			freeze <= 1'b0;
			cpu_rst <= 1'b0;
			ay_own <= 1'b0;
			c_req <= 1'b0;
			u_sel <= 1'b0;
			log_on <= 1'b0;
			sd_req <= 1'b0;
			live <= 1'b1;
			rel_pending <= 1'b0;
			back_p <= 1'b0; fwd_p <= 1'b0;
			goto_p <= 1'b0;
			fcnt <= 12'd0;
		end else case (st)
		S_RESET:
			if (sd_ready)
				st <= S_IDLE;

		S_IDLE: begin
			frz_n <= 4'd0;
			if (!sd_idle) begin
				// a burst of an aborted job still runs: wait
			end else if (back_p || fwd_p || goto_p || (due && !paused)) begin
				save_now <= 1'b0;
				if (goto_p && !back_p && !fwd_p) begin
					goto_p <= 1'b0;
					op <= OP_GOTO;
					win <= 1'b0;
					if (goto_ok && !(goto_s == pos && !live)) begin
						save_now <= live;
						st <= freeze ? S_START : S_FRZ;
					end
				end else if (back_p) begin
					back_p <= 1'b0;
					op <= OP_BACK;
					if (empty || (!live && pos == oldest))
						st <= S_IDLE;                      // nothing older
					else begin
						save_now <= live;
						st <= freeze ? S_START : S_FRZ;
					end
					win <= 1'b0;
				end else if (fwd_p) begin
					fwd_p <= 1'b0;
					op <= OP_FWD;
					win <= 1'b0;
					if (!empty && !live && pos != newest)
						st <= freeze ? S_START : S_FRZ;
					else if (live) begin
						// nothing ahead: the self-test (save to the test slot, read it back and compare, restore it)
						op <= OP_TEST;
						st <= freeze ? S_START : S_FRZ;
					end
				end else begin
					due <= 1'b0;
					op <= OP_AUTO;
					win <= 1'b0;
					st <= S_FRZ;
				end
			end else if (paused && !freeze) begin
				op <= OP_PAUSE;
				win <= 1'b0;
				st <= S_FRZ;
			end else if (!paused && freeze) begin
				if (rel_pending)
					st <= S_REL;
				else
					freeze <= 1'b0;                        // paused off
			end
		end

		S_FRZ:
			// T0: a clock between two T states, at a boundary, not with DivMMC paged in. An automatic snapshot
			// latches the state and starts the undo log, the CPU runs on; the others freeze the CPU here.
			if (!ena_cpu && cpu_bound && !div_mapped && (!win || (int_n && tcnt < WINDOW))) begin
				if (op == OP_AUTO) begin
					ctx_snap <= ctx_live;
					log_on <= 1'b1;
					log_ovf <= 1'b0;
					lw <= 13'd0;
					wr_seen <= 1'b0;
					dbg_t0 <= 1'b1;
				end else
					freeze <= 1'b1;
				st <= S_PF;
			end else if (op == OP_PAUSE && !paused)
				st <= S_IDLE;
			else if (op != OP_PAUSE && frz_n == 4'd10) begin
				// no moment in 10 frames (DivMMC paged in: esxDOS runs; or a very long instruction): give up; an
				// automatic snapshot waits for the next period, F9 / F10 / goto end with their hold
				hold_f <= 8'd0;
				st <= S_IDLE;
			end else if (int_r && !int_n)
				frz_n <= frz_n + 1'b1;

		S_PF:
			// the first T state after T0 (held, or run by an automatic snapshot): the frame position of the state
			if (ena_cpu) begin
				pf <= tcnt;
				st <= (op == OP_PAUSE) ? S_IDLE : S_START;
			end

		S_START: begin
			rp <= 6'd0; wp <= 6'd0; bi <= 14'd0; bwords <= 4'd0; wi <= 17'd0; hb <= 1'b0;
			c_req <= 1'b0;
			if (op != OP_AUTO) begin
				// the CPU is frozen: the state now is T0, nothing to log
				ctx_snap <= ctx_live;
				lw <= 13'd0;
				log_ovf <= 1'b0;
			end
			if (op == OP_TEST) begin
				job_we <= 1'b1;
				slot <= TEST_SLOT;
				st <= S_SAVE;
			end else if (op == OP_AUTO || save_now) begin
				job_we <= 1'b1;
				slot <= empty ? 8'd0 : inc(pos);
				ld_slot <= (op == OP_GOTO) ? goto_s : pos;
				st <= S_SAVE;
			end else begin
				job_we <= 1'b0;
				slot <= (op == OP_GOTO) ? goto_s : (op == OP_BACK) ? dec(pos) : inc(pos);
				cpu_rst <= 1'b1;
				st <= S_LOAD;
			end
		end

		S_SAVE: begin
			// SRAM side: the header words, then the RAM (two DMA reads a word; a word is started only with room
			// for it in the FIFO)
			if (wi < 17'd32) begin
				if (fcount_p < 6'd32) begin
					push <= 1'b1;
					push_d <= ctx_word;
					wi <= wi + 1'b1;
				end
			end else if (!sram_side_done) begin
				if (!c_req) begin
					if (fcount_p <= 6'd30) begin
						c_req <= 1'b1;
						c_we <= 1'b0;
						c_a <= {wi_ram[15:0], 1'b0};
						hb <= 1'b0;
					end
				end else if (c_ack) begin
					if (!hb) begin
						lo <= dma_q;
						hb <= 1'b1;
						c_a <= {wi_ram[15:0], 1'b1};
					end else begin
						push <= 1'b1;
						push_d <= {dma_q, lo};
						hb <= 1'b0;
						wi <= wi + 1'b1;
						c_a <= {wi_ram1[15:0], 1'b0};
						c_req <= (fcount_p <= 6'd29) && (wi != 17'd65567);
					end
				end
			end
			// SDRAM side: a burst when 8 words are in
			if (sd_req && sd_start) begin
				sd_req <= 1'b0;
				bi <= bi + 1'b1;
				bwords <= 4'd8;
			end else if (!sd_req && bwords == 4'd0 && bi != 14'd8196 && fcount >= 6'd8) begin
				sd_req <= 1'b1;
				sd_we <= 1'b1;
			end
			if (sd_wr_next) begin
				rp <= rp + 1'b1;
				// start comes in the clock of the first word (ACT): 8 - 1 left then
				bwords <= (sd_req && sd_start) ? 4'd7 : bwords - 1'b1;
			end
			if (sram_side_done)
				log_on <= 1'b0;                    // the copy has read every byte: later writes do not matter
			if (sram_side_done && sdram_side_done && !sd_req && sd_idle && !u_sel) begin
				lr <= lw - 1'b1;
				lw_last <= lw;
				up <= 2'd0;
				st <= S_UNDO;
			end
		end

		S_UNDO:
			// the undo log played back newest first: entry lr (logq a clock after lr is set), a byte write each
			if (lw == 13'd0 || log_ovf) begin
				if (op == OP_TEST) begin
					rp <= 6'd0; wp <= 6'd0; bi <= 14'd0; bwords <= 4'd0; wi <= 17'd0; hb <= 1'b0;
					test_res <= 2'b00;
					st <= S_VERIFY;
				end else
					st <= S_FIN;
			end else case (up)
				2'd0: up <= 2'd1;                                  // logq <= logm[lr]
				2'd1: begin sd_req <= 1'b1; sd_we <= 1'b1; up <= 2'd2; end
				default:
					if (sd_start) begin
						sd_req <= 1'b0;
						up <= 2'd0;
						if (lr == 13'd0)
							lw <= 13'd0;                           // done (the next clock leaves)
						else
							lr <= lr - 1'b1;
					end
			endcase

		S_FIN:
			// the slot is complete (a burst may still be in the SDRAM: the next job waits for sd_idle)
			if (sd_idle) begin
				if (log_ovf)
					st <= S_DONE;                      // too many writes during the copy: no snapshot
				else begin
					if (empty) begin
						oldest <= slot;
						empty <= 1'b0;
					end else if (slot == oldest)
						oldest <= inc(oldest);
					newest <= slot;
					pos <= slot;
					fcnt <= 12'd0;
					snap_cnt <= snap_cnt + 1'b1;
					snap_slot <= slot;
					if (op == OP_AUTO && idle_n != 6'h3F && !activity)
						idle_n <= idle_n + 1'b1;
					if (op == OP_BACK || op == OP_GOTO) begin
						// "now" saved: restore the one before it
						live <= 1'b0;
						rp <= 6'd0; wp <= 6'd0; bi <= 14'd0; bwords <= 4'd0; wi <= 17'd0; hb <= 1'b0;
						job_we <= 1'b0;
						slot <= ld_slot;
						cpu_rst <= 1'b1;
						st <= S_LOAD;
					end else begin
						live <= 1'b1;
						st <= S_DONE;
					end
				end
			end

		S_VERIFY: begin
			// the test slot read back and compared: the header with the live state (the CPU is still frozen),
			// the RAM with the SRAM (two DMA reads a word)
			if (sd_req && sd_start) begin
				sd_req <= 1'b0;
				bi <= bi + 1'b1;
				bwords <= 4'd8;
			end else if (!sd_req && bwords == 4'd0 && bi != 14'd8196 && fcount_p <= 6'd24) begin
				sd_req <= 1'b1;
				sd_we <= 1'b0;
			end
			if (sd_rd_valid) begin
				push <= 1'b1;
				push_d <= sd_rdata;
				bwords <= bwords - 1'b1;
			end
			if (wi < 17'd32) begin
				if (fcount != 6'd0) begin
					if (fhead != ctx_word)
						test_res[1] <= 1'b1;
					rp <= rp + 1'b1;
					wi <= wi + 1'b1;
				end
			end else if (!sram_side_done) begin
				if (!c_req) begin
					if (fcount != 6'd0) begin
						c_req <= 1'b1;
						c_we <= 1'b0;
						c_a <= {wi_ram[15:0], 1'b0};
						hb <= 1'b0;
					end
				end else if (c_ack) begin
					if (!hb) begin
						lo <= dma_q;
						hb <= 1'b1;
						c_a <= {wi_ram[15:0], 1'b1};
					end else begin
						if ({dma_q, lo} != fhead)
							test_res[0] <= 1'b1;
						hb <= 1'b0;
						rp <= rp + 1'b1;
						wi <= wi + 1'b1;
						c_a <= {wi_ram1[15:0], 1'b0};
						c_req <= (fcount >= 6'd2) && (wi != 17'd65567);
					end
				end
			end
			if (sram_side_done && sdram_side_done && !sd_req) begin
				// then restore it, as F9 would
				c_req <= 1'b0;
				rp <= 6'd0; wp <= 6'd0; bi <= 14'd0; bwords <= 4'd0; wi <= 17'd0; hb <= 1'b0;
				job_we <= 1'b0;
				cpu_rst <= 1'b1;
				st <= S_LOAD;
			end
		end

		S_LOAD: begin
			// SDRAM side: a burst when 8 words fit
			if (sd_req && sd_start) begin
				sd_req <= 1'b0;
				bi <= bi + 1'b1;
				bwords <= 4'd8;
			end else if (!sd_req && bwords == 4'd0 && bi != 14'd8196 && fcount_p <= 6'd24) begin
				sd_req <= 1'b1;
				sd_we <= 1'b0;
			end
			if (sd_rd_valid) begin
				push <= 1'b1;
				push_d <= sd_rdata;
				bwords <= bwords - 1'b1;
			end
			// SRAM side: the header words into ctx_reg, then the RAM (two DMA writes a word)
			if (wi < 17'd32) begin
				if (fcount != 6'd0) begin
					for (k = 0; k < 32; k = k + 1)
						if (wi[4:0] == k)
							ctx_reg[16 * k +: 16] <= fhead;
					rp <= rp + 1'b1;
					wi <= wi + 1'b1;
				end
			end else if (!sram_side_done) begin
				if (!c_req) begin
					if (fcount != 6'd0) begin
						c_req <= 1'b1;
						c_we <= 1'b1;
						c_a <= {wi_ram[15:0], 1'b0};
						c_d <= fhead[7:0];
						hb <= 1'b0;
					end
				end else if (c_ack) begin
					if (!hb) begin
						hb <= 1'b1;
						c_a <= {wi_ram[15:0], 1'b1};
						c_d <= fhead[15:8];
					end else begin
						hb <= 1'b0;
						rp <= rp + 1'b1;
						wi <= wi + 1'b1;
						c_a <= {wi_ram1[15:0], 1'b0};
						c_d <= fnext[7:0];
						c_req <= (fcount >= 6'd2) && (wi != 17'd65567);
					end
				end
			end
			if (sram_side_done && sdram_side_done && !sd_req) begin
				c_req <= 1'b0;
				if (op != OP_TEST) begin
					pos <= slot;
					live <= 1'b0;
				end
				fcnt <= 12'd0;
				ap <= 7'd0;
				st <= S_APPLY;
			end
		end

		S_APPLY: begin
			// 0: reset off (the CPU sees it 2 clocks later), 4: the registers, 5: the ports,
			// 8..39: the AY (select i, write i), 40: the AY select, 41: done
			ap <= ap + 1'b1;
			if (ap == 7'd0)
				cpu_rst <= 1'b0;
			if (ap == 7'd4)
				cpu_dirset <= 1'b1;
			if (ap == 7'd5)
				ld_ports <= 1'b1;
			if (ap >= 7'd8 && ap < 7'd40) begin
				ay_own <= 1'b1;
				ay_bdir <= 1'b1;
				ay_bc <= ~api[0];
				ay_di <= api[0] ? ctx_reg[272 + 8 * api[4:1] +: 8] : {4'd0, api[4:1]};
			end
			if (ap == 7'd40) begin
				ay_bc <= 1'b1;
				ay_di <= ctx_reg[271:264];
			end
			if (ap == 7'd41) begin
				ay_own <= 1'b0;
				ay_bdir <= 1'b0;
				ay_bc <= 1'b0;
				rel_t <= rel_calc;
				rel_pending <= 1'b1;
				if (op == OP_TEST)
					show_f <= 7'd100;
				st <= S_DONE;
			end
		end

		S_REL:
			// the restored CPU runs from the frame position of its snapshot
			if (paused)
				st <= S_IDLE;
			else if (ena_cpu && tcnt == rel_t) begin
				freeze <= 1'b0;
				rel_pending <= 1'b0;
				st <= S_IDLE;
			end

		S_DONE: begin
			fcnt <= 12'd0;
			if (rel_pending)
				st <= paused ? S_IDLE : S_REL;
			else begin
				if (!paused)
					freeze <= 1'b0;
				st <= S_IDLE;
			end
		end

		default: st <= S_IDLE;
		endcase

		// the FIFO write pointer (push is registered: the word goes in the clock after)
		if (push)
			wp <= wp + 1'b1;
	end
endmodule

`default_nettype wire
