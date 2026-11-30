// tb_ctx: the T80 context save / restore test (ISim). Two T80s run ctx_test.asm, each in its own 64 KB RAM, with
// the same INT made from the real time (pulse of 32 T at the start of every FRAME T states, as the video makes it).
// A is the reference and never stops. B is frozen at instruction boundaries now and then (BOUND, CEN held low),
// its state is read (REG), the CPU is reset, loaded with junk (DIRSet), loaded with the saved state (DIRSet) and
// released so that its first T state (T0 of the reset) is at the same frame position as the frozen one minus one,
// FRAME * k T states later: the way the timeshift core restores a snapshot.
// Every bus transaction of both (memory / I/O / interrupt acknowledge, address, data, frame time) is compared: B's
// n-th must equal A's n-th, with B's time = A's time + the frames it lost. Any state not restored shows up.
`timescale 1ns / 1ps

module tb_ctx;
	parameter TSTATES = 300000;   // T states of A to run
	parameter FRAME   = 2000;     // T states between INTs
	parameter GAP     = 1500;     // mean T states between restores (random)
	parameter SEED    = 1;

	reg clk = 0;
	always #5 clk = ~clk;

	// one T state = 2 clocks
	reg ena = 0;
	always @(posedge clk) ena <= ~ena;

	integer rt = 0;                // real time: T states
	always @(posedge clk) if (ena) rt <= rt + 1;
	wire int_n = ((rt % FRAME) < 32) ? 1'b0 : 1'b1;

	reg reset_n = 0;
	initial begin
		#200 reset_n = 1;
	end

	// ------------------------------------------------------------------------- CPU A (reference)
	wire [15:0] a_a, b_a;
	wire [7:0]  a_do, b_do;
	reg  [7:0]  a_di, b_di;
	wire a_m1, a_mreq, a_iorq, a_rd, a_wr, b_m1, b_mreq, b_iorq, b_rd, b_wr;
	wire [228:0] a_reg, b_reg;
	wire a_bound, b_bound;

	T80s u_a (
		.RESET_n(reset_n), .CLK(clk), .CEN(ena), .WAIT_n(1'b1), .INT_n(int_n), .NMI_n(1'b1), .BUSRQ_n(1'b1),
		.M1_n(a_m1), .MREQ_n(a_mreq), .IORQ_n(a_iorq), .RD_n(a_rd), .WR_n(a_wr), .RFSH_n(), .HALT_n(), .BUSAK_n(),
		.OUT0(1'b1), .A(a_a), .DI(a_di), .DO(a_do), .REG(a_reg), .DIRSet(1'b0), .DIR(229'd0), .BOUND(a_bound)
	);

	// ------------------------------------------------------------------------- CPU B (frozen and restored)
	reg b_freeze = 0, b_rst = 0, b_dirset = 0;
	reg [228:0] b_dir;
	wire b_cen = ena & ~b_freeze;

	T80s u_b (
		.RESET_n(reset_n & ~b_rst), .CLK(clk), .CEN(b_cen), .WAIT_n(1'b1), .INT_n(int_n), .NMI_n(1'b1),
		.BUSRQ_n(1'b1), .M1_n(b_m1), .MREQ_n(b_mreq), .IORQ_n(b_iorq), .RD_n(b_rd), .WR_n(b_wr), .RFSH_n(),
		.HALT_n(), .BUSAK_n(), .OUT0(1'b1), .A(b_a), .DI(b_di), .DO(b_do), .REG(b_reg), .DIRSet(b_dirset),
		.DIR(b_dir), .BOUND(b_bound)
	);

	// ------------------------------------------------------------------------- memories, I/O
	reg [7:0] mem_a [0:65535];
	reg [7:0] mem_b [0:65535];
	integer i;
	initial begin
		for (i = 0; i < 65536; i = i + 1) begin
			mem_a[i] = 8'h00;
			mem_b[i] = 8'h00;
		end
		$readmemh("ctx_test.hex", mem_a);
		$readmemh("ctx_test.hex", mem_b);
	end

	function [7:0] io_rd(input [15:0] a);
		io_rd = a[7:0] ^ a[15:8] ^ 8'h5A;
	endfunction

	always @* begin
		if (!a_iorq && !a_m1) a_di = 8'hFF;                 // interrupt acknowledge: IM 2 vector byte
		else if (!a_iorq) a_di = io_rd(a_a);
		else a_di = mem_a[a_a];
	end
	always @* begin
		if (!b_iorq && !b_m1) b_di = 8'hFF;
		else if (!b_iorq) b_di = io_rd(b_a);
		else b_di = mem_b[b_a];
	end
	always @(posedge clk) begin
		if (!a_mreq && !a_wr) mem_a[a_a] <= a_do;
		if (!b_mreq && !b_wr) mem_b[b_a] <= b_do;
	end

	// ------------------------------------------------------------------------- transaction logs
	// a transaction = the first clock of RD_n or WR_n low: {time, kind, address, data}
	localparam LOGN = 1 << 21;
	reg [31:0] log_t [0:LOGN-1];
	reg [3:0]  log_k [0:LOGN-1];
	reg [15:0] log_a [0:LOGN-1];
	reg [7:0]  log_d [0:LOGN-1];
	integer na = 0, nb = 0, errors = 0, lag = 0, restores = 0, halts = 0;
	reg a_rd_r = 1, a_wr_r = 1, b_rd_r = 1, b_wr_r = 1;

	// data: of a write the CPU's byte, of a read the bus byte (taken at the end of the strobe: here at its start,
	// the memories are combinational)
	always @(posedge clk) begin
		a_rd_r <= a_rd;
		a_wr_r <= a_wr;
		b_rd_r <= b_rd;
		b_wr_r <= b_wr;
		if ((!a_rd && a_rd_r) || (!a_wr && a_wr_r)) begin
			log_t[na % LOGN] = rt;
			log_k[na % LOGN] = {a_m1, a_mreq, a_iorq, a_wr};
			log_a[na % LOGN] = a_a;
			log_d[na % LOGN] = !a_wr ? a_do : a_di;
			na = na + 1;
		end
		if ((!b_rd && b_rd_r) || (!b_wr && b_wr_r)) begin
			if (na - nb >= LOGN) begin
				$display("tb_ctx: ERROR the log of A overflowed (B %0d behind)", na - nb);
				errors = errors + 1;
				$finish;
			end else if (nb >= na) begin
				$display("tb_ctx: ERROR B ahead of A at %0d", nb);
				errors = errors + 1;
			end else if (log_t[nb % LOGN] + lag != rt || log_k[nb % LOGN] != {b_m1, b_mreq, b_iorq, b_wr} ||
			             log_a[nb % LOGN] != b_a || log_d[nb % LOGN] != (!b_wr ? b_do : b_di)) begin
				if (errors < 20)
					$display("tb_ctx: ERROR transaction %0d: A t %0d k %h a %h d %h, B t %0d (-lag %0d) k %h a %h d %h",
					         nb, log_t[nb % LOGN], log_k[nb % LOGN], log_a[nb % LOGN], log_d[nb % LOGN],
					         rt, rt - lag, {b_m1, b_mreq, b_iorq, b_wr}, b_a, !b_wr ? b_do : b_di);
				errors = errors + 1;
			end
			nb = nb + 1;
		end
	end

	// ------------------------------------------------------------------------- the restores of B
	// ena (the value after a clock edge) = 1: the next clock edge is a T state edge. The freeze is set in such a
	// clock when B is at a boundary (as the core does it between two T states).
	integer seed = SEED, next_at, pf, rel_at, k;
	reg [228:0] saved;
	initial begin
		next_at = 3000;
		@(posedge reset_n);
		forever begin
			@(posedge clk); #1;
			if (rt >= next_at && ena && b_bound) begin
				b_freeze = 1;
				pf = rt;                           // the frame position of the first suppressed T state
				@(posedge clk); #1;
				saved = b_reg;
				if (b_reg[212]) halts = halts + 1;
				b_rst = 1;                         // reset, junk, the saved state
				@(posedge clk); @(posedge clk); #1; b_rst = 0;
				@(posedge clk); #1;
				b_dir = {$random(seed), $random(seed), $random(seed), $random(seed), $random(seed), $random(seed),
				         $random(seed), $random(seed)};
				b_dirset = 1;
				@(posedge clk); #1; b_dir = saved;
				@(posedge clk); #1; b_dirset = 0;
				@(posedge clk); #1;
				if (b_reg !== saved) begin
					$display("tb_ctx: ERROR restore %0d: REG after DIRSet %h, saved %h", restores, b_reg, saved);
					errors = errors + 1;
				end
				$display("tb_ctx: restore %0d at t %0d nb %0d: PC %h SP %h AF %h HL %h halt %b iff %b%b im %0d", restores, pf, nb,
				         saved[79:64], saved[63:48], {saved[7:0], saved[15:8]}, saved[127:112], saved[212], saved[211], saved[210], saved[209:208]);
				// release: the first enabled T state (T0 of the reset) at frame position pf - 1, k frames later
				k = (rt - pf + 20 + FRAME - 1) / FRAME;
				if (k < 1) k = 1;
				rel_at = pf - 1 + k * FRAME;
				while (!(rt == rel_at && ena)) begin @(posedge clk); #1; end
				b_freeze = 0;
				lag = lag + k * FRAME;
				restores = restores + 1;
				next_at = rt + 200 + ({$random(seed)} % (2 * GAP));
			end
		end
	end

	// ------------------------------------------------------------------------- end
	always @(posedge clk) begin
		if (rt >= TSTATES + lag && ena) begin
			$display("tb_ctx: done: A %0d transactions, B %0d, %0d restores (%0d in HALT), interrupts %0d, errors %0d",
			         na, nb, restores, halts, {mem_a[16'hC101], mem_a[16'hC100]}, errors);
			if (errors == 0 && restores > 10 && nb > 1000)
				$display("tb_ctx: PASS");
			else
				$display("tb_ctx: FAIL");
			$finish;
		end
	end
endmodule
