// tb_ts: the timeshift system test (ISim). The machine (pentagon128, SIM = 1, the snapshot period 1 frame) runs
// sim/ts_test.asm with the SRAM and SDRAM models. Timeshift is on for the first frames (a snapshot a frame), then
// off; then F9 (live: "now" is saved, the snapshot before it restored), F10 (forward to "now"), F9 (back again).
// Checks:
//   save:    the slot in the SDRAM = the RAM pages 0..7 in the SRAM, byte for byte (the CPU is still frozen), and
//            the CPU registers of the header = REG of the frozen CPU
//   restore: the SRAM = the slot after the copy; REG of the CPU = the header and #7FFD = the header after APPLY
//   timing:  the RAM 300000 clocks after the release of the two restores of the same slot is the same (the
//            restored machine runs the same way from the same frame position)
// The picture of the last frame: work/frame.txt -> out/ts.png.
`timescale 1ns / 1ps

module tb_ts;
	parameter FRAMES = 12;
	parameter TS_OFF = 4;          // frame: Timeshift off
	parameter K_BACK1 = 5;         // frames of the keys (in the middle of the frame)
	parameter K_FWD = 7;
	parameter K_BACK2 = 9;
	parameter RUN_CLOCKS = 300000; // the RAM compared this long after a release
	parameter SELFTEST = 0;        // 1: only the self-test: F10 in frame 2 (live), green expected, end at frame 4
	parameter GUITEST = 0;         // 1: the GUI: "Pause on rewind" on, F9 in frame 5 (the panel opens), Left in
	                               // frame 7 (the snapshot before), the picture of frame FRAMES (run_ts.sh 10 0 1)

	reg clk50 = 0;
	always #10 clk50 = ~clk50;

	wire [20:0] ma;
	wire [7:0]  md, md_i;
	wire [1:0]  mwr_n, mrd_n;
	wire        clk_bus, areset, rgb_clk;
	wire [8:0]  rgb;
	wire        frame;
	wire [12:0] sdr_a;
	wire [1:0]  sdr_ba;
	wire [15:0] sdr_dq_o, sdr_dq_i;
	wire        sdr_ras_n, sdr_cas_n, sdr_we_n;
	wire [63:0] dbg;
	wire [1:0]  sdr_dqm;
	wire [228:0] cpu_reg;
	reg         ts_on = 1, k_back = 0, k_fwd = 0;
	reg  [55:0] kbd = 56'd0;

	pentagon128_sim #(.TS_SIM_PERIOD(1)) u_dut (
		.CLK_50MHZ(clk50), .CLK_BUS(clk_bus), .ARESET(areset),
		.MA(ma), .MD_I(md_i), .MD_O(md), .MWR_N(mwr_n), .MRD_N(mrd_n),
		.SDR_A(sdr_a), .SDR_BA(sdr_ba), .SDR_DQ_I(sdr_dq_i), .SDR_DQ_O(sdr_dq_o), .SDR_RAS_N(sdr_ras_n),
		.SDR_CAS_N(sdr_cas_n), .SDR_WE_N(sdr_we_n), .SDR_DQM(sdr_dqm),
		.RGB_CLK(rgb_clk), .RGB(rgb), .RGB_FRAME(frame),
		.SIM_TS(ts_on), .SIM_BACK(k_back), .SIM_FWD(k_fwd), .SIM_KBD(kbd), .SIM_RWP(GUITEST != 0), .TS_DBG(dbg), .TS_REG(cpu_reg)
	);

	sram_model u_sram (.a(ma), .d_in(md), .d_out(md_i), .oe_n(mrd_n[0]), .we_n(mwr_n[0]));
	sdram_model u_sdram (.clk(clk_bus), .a(sdr_a), .ba(sdr_ba), .ras_n(sdr_ras_n), .cas_n(sdr_cas_n),
	                     .we_n(sdr_we_n), .dq_in(sdr_dq_o), .dqm(sdr_dqm), .dq_out(sdr_dq_i));

	wire [3:0] st = dbg[7:4];
	wire [7:0] pos = dbg[15:8];
	wire [7:0] count = dbg[23:16];
	wire [7:0] p7ffd = dbg[31:24];
	wire       freeze = dbg[2];
	wire [7:0] cal_pass = dbg[39:32];
	wire       test_show = dbg[40];
	wire [1:0] test_res = dbg[42:41];
	wire       t0 = dbg[43];
	wire [12:0] nlog = dbg[56:44];
	reg        test_show_r = 0;
	integer    tests = 0;
	always @(posedge clk_bus) begin
		test_show_r <= test_show;
		if (test_show && !test_show_r) begin
			tests = tests + 1;
			$display("tb_ts: self-test: result %b (00 = green), SDRAM calibration pass %b at %0t", test_res, cal_pass, $time);
			if (test_res != 2'b00 || cal_pass[3:0] == 4'd0 || cal_pass[7:4] == 4'd0) errors = errors + 1;
		end
	end
	localparam S_SAVE = 4'd5, S_LOAD = 4'd6, S_APPLY = 4'd7, S_REL = 4'd8, S_DONE = 4'd9, S_VERIFY = 4'd10,
	           S_UNDO = 4'd11, S_FIN = 4'd12;
	wire [7:0] jslot = SELFTEST ? 8'd254 : pos;   // the slot of the job (the self-test: the test slot)

	// the SDRAM model: slot s word i at {s[2:0], i}, header word w at {3'b111, s * 32 + w} (sdram_model.v)
	function [15:0] slot_word(input [7:0] s, input [15:0] i);
		slot_word = u_sdram.mem[{s[2:0], i}];
	endfunction
	function [15:0] hdr_word(input [7:0] s, input [4:0] w);
		hdr_word = u_sdram.mem[{3'b111, 3'b000, s, w}];
	endfunction

	integer errors = 0, saves = 0, restores = 0, releases = 0, i, nbad;
	reg [511:0] hdr;
	reg [228:0] reg_frozen;
	reg [3:0]   st_r = 0;
	reg         freeze_r = 0;
	reg [7:0]   ram_a [0:131071];
	reg [7:0]   rel_slot [0:7];

	task read_hdr(input [7:0] s);
		integer w;
		for (w = 0; w < 32; w = w + 1)
			hdr[16 * w +: 16] = hdr_word(s, w);
	endtask

	reg [7:0]   ram_t0 [0:131071];          // the RAM at T0 of an automatic snapshot
	reg         use_t0 = 0;
	reg [228:0] reg_t0;
	always @(posedge clk_bus)
		if (t0) begin
			#1;
			for (i = 0; i < 131072; i = i + 1)
				ram_t0[i] = u_sram.mem[i];
			reg_t0 = cpu_reg;
			use_t0 = 1;
		end
	function [7:0] ref_byte(input [16:0] x);
		ref_byte = use_t0 ? ram_t0[x] : u_sram.mem[x];
	endfunction

	task cmp_slot(input [7:0] s, input [80*8-1:0] what);
		begin
			nbad = 0;
			for (i = 0; i < 65536; i = i + 1)
				if (slot_word(s, i) !== {ref_byte(2 * i + 1), ref_byte(2 * i)}) begin
					if (nbad < 5)
						$display("tb_ts: ERROR %0s slot %0d word %h: SDRAM %h, %0s %h", what, s, i, slot_word(s, i),
						         use_t0 ? "RAM at T0" : "SRAM", {ref_byte(2 * i + 1), ref_byte(2 * i)});
					nbad = nbad + 1;
				end
			if (nbad) errors = errors + 1;
			$display("tb_ts: %0s slot %0d: %0d words differ", what, s, nbad);
		end
	endtask

	always @(posedge clk_bus) begin
		st_r <= st;
		freeze_r <= freeze;
		if (st == S_SAVE)
			reg_frozen <= use_t0 ? reg_t0 : cpu_reg;
		// a save done (S_FIN -> S_DONE or S_LOAD: pos = the slot just written; S_UNDO -> S_VERIFY: the test slot)
		if ((st_r == S_FIN && st != S_FIN) || (st_r == S_UNDO && st == S_VERIFY)) begin
			#1;
			saves = saves + 1;
			$display("tb_ts: save %0d: slot %0d, ring %0d, %0s, undo log %0d entries, at %0t", saves,
			         (st == S_VERIFY) ? 8'd254 : pos, count, use_t0 ? "CPU running" : "CPU frozen", nlog, $time);
			cmp_slot((st == S_VERIFY) ? 8'd254 : pos, "save");
			read_hdr((st == S_VERIFY) ? 8'd254 : pos);
			if (hdr[228:0] !== reg_frozen || hdr[511:496] !== 16'h5354) begin
				$display("tb_ts: ERROR save header: REG %h, header %h", reg_frozen, hdr[228:0]);
				errors = errors + 1;
			end
			$display("tb_ts:   PC %h SP %h halt %b iff1 %b im %0d 7FFD %h pf %0d", hdr[79:64], hdr[63:48], hdr[212], hdr[210],
			         hdr[209:208], hdr[239:232], hdr[416:400]);
			use_t0 = 0;
		end
		// a restore copied (S_LOAD -> S_APPLY)
		if (st_r == S_LOAD && st == S_APPLY) begin
			#1;
			restores = restores + 1;
			$display("tb_ts: restore %0d: slot %0d at %0t", restores, jslot, $time);
			cmp_slot(jslot, "restore");
			rel_slot[restores] = jslot;
		end
		// the restore applied (S_APPLY -> S_DONE): the CPU state, #7FFD
		if (st_r == S_APPLY && st != S_APPLY) begin
			#1;
			read_hdr(jslot);
			if (cpu_reg !== hdr[228:0] || p7ffd !== hdr[239:232]) begin
				$display("tb_ts: ERROR restore state: REG %h, header %h, 7FFD %h / %h", cpu_reg, hdr[228:0], p7ffd,
				         hdr[239:232]);
				errors = errors + 1;
			end else
				$display("tb_ts:   CPU and #7FFD = the header (PC %h)", hdr[79:64]);
		end
		// a release after a restore
		if (freeze_r && !freeze && st_r == S_REL)
			-> released;
	end

	event released;
	initial forever begin
		@(released);
		releases = releases + 1;
		$display("tb_ts: release %0d (slot %0d) at %0t", releases, rel_slot[releases], $time);
		repeat (RUN_CLOCKS) @(posedge clk_bus);
		#1;
		if (releases == 1)
			for (i = 0; i < 131072; i = i + 1)
				ram_a[i] = u_sram.mem[i];
		else if (rel_slot[releases] == rel_slot[1]) begin
			nbad = 0;
			for (i = 0; i < 131072; i = i + 1)
				if (ram_a[i] !== u_sram.mem[i]) begin
					if (nbad < 5)
						$display("tb_ts: ERROR timing: RAM %h after release 1: %h, after release %0d: %h", i, ram_a[i],
						         releases, u_sram.mem[i]);
					nbad = nbad + 1;
				end
			if (nbad) errors = errors + 1;
			$display("tb_ts: release %0d vs 1 (slot %0d), %0d clocks later: %0d bytes differ", releases,
			         rel_slot[1], RUN_CLOCKS, nbad);
		end
	end

	// frames, keys, the picture
	integer nframe = 0, npix = -1, f;
	initial f = 0;
	always @(posedge rgb_clk) begin
		if (npix >= 0) begin
			$fwrite(f, "%03x\n", rgb);
			npix = npix + 1;
			if (npix == 448 * 320) begin
				$fclose(f);
				f = $fopen("page5.hex", "w");
				for (i = 0; i < 6912; i = i + 1)
					$fwrite(f, "%02x\n", u_sram.mem[21'h014000 + i]);
				$fclose(f);
				$display("tb_ts: done: %0d saves, %0d restores, %0d releases, model errors %0d, errors %0d",
				         saves, restores, releases, u_sdram.errors, errors);
				if (GUITEST ? (errors == 0 && u_sdram.errors == 0 && restores == 2)
				  : SELFTEST ? (errors == 0 && u_sdram.errors == 0 && tests == 1 && restores == 1)
				             : (errors == 0 && u_sdram.errors == 0 && saves >= 4 && restores == 3 && releases == 3))
					$display("tb_ts: PASS");
				else
					$display("tb_ts: FAIL");
				$finish;
			end
		end
		if (frame) begin
			nframe = nframe + 1;
			$display("tb_ts: frame %0d at %0t ns: engine state %0d, ring %0d, pos %0d", nframe, $time, st, count, pos);
			if (nframe == TS_OFF) ts_on = 0;
			if (nframe == FRAMES) begin
				f = $fopen("frame.txt", "w");
				npix = 0;
			end
		end
	end

	// the keys: in the middle of their frames
	task key(input fwd);
		begin
			#10000000;
			if (fwd) k_fwd = 1; else k_back = 1;
			#1000;
			k_fwd = 0;
			k_back = 0;
			$display("tb_ts: key %0s at %0t", fwd ? "F10" : "F9", $time);
		end
	endtask
	initial if (GUITEST) begin
		wait (nframe == 5); key(0);
		wait (nframe == 7);
		#10000000;
		kbd = 56'h50 << 8;                       // Left: the key in KB_DAT0 (bits 15..8), held 2 frames (the
		#40000000;                               // GUI looks at the keys once a frame)
		kbd = 56'd0;
		$display("tb_ts: key Left at %0t", $time);
	end else if (SELFTEST) begin
		wait (nframe == 2); key(1);
	end else begin
		wait (nframe == K_BACK1); key(0);
		wait (nframe == K_FWD); key(1);
		wait (nframe == K_BACK2); key(0);
	end

	// a limit
	initial begin
		#((FRAMES + 3) * 21000000.0);
		$display("tb_ts: TIMEOUT");
		$display("tb_ts: FAIL");
		$finish;
	end
endmodule
