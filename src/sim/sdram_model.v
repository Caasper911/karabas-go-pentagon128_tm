// sdram_model: a behavioural SDR SDRAM (MT48LC16M16A2 commands; CAS latency and burst length 1 / 2 / 4 / 8 from
// the mode register, sequential bursts in the column), on the inverted clock of the controller (its edges = the
// falling edges of clk). Made from sdram_model.v of karabas-go-core-zx3d (burst 1 only there).
// A read word is driven from the edge CL (+ i) after the READ until the next edge only, so a controller that takes
// it one clock early or late reads 16'hDEAD. Write words: the WRITE edge and the BL - 1 edges after it. Checks:
// a command during a write burst, a READ / WRITE to a bank without a row. Writes honour DQM (byte masks).
// The memory: 2^19 words: address bits 18..0, but #FFxxxx (the snapshot headers of the timeshift core) goes to
// #7xxxx: slots 0..6 of 128 KB and the headers fit.
`timescale 1ns / 1ps
`default_nettype none

module sdram_model (
	input  wire        clk,               // the clock of the controller (SDR_CLK = ~clk)
	input  wire [12:0] a,
	input  wire [1:0]  ba,
	input  wire        ras_n,
	input  wire        cas_n,
	input  wire        we_n,
	input  wire [15:0] dq_in,             // from the controller (when it drives)
	input  wire [1:0]  dqm,               // write byte masks (1 = the byte is not written)
	output reg  [15:0] dq_out
);
	localparam AW = 19;
	reg [15:0] mem [0:(1 << AW) - 1];
	reg [12:0] row [0:3];
	reg [3:0]  open_r;
	reg [2:0]  cl;
	reg [3:0]  bl;
	reg [23:0] wa;                        // the write burst: address of word 0, words left, index
	reg [3:0]  wleft, wi;
	reg [23:0] ra [0:15];                 // the reads in flight: the word due at edge n (shifted each edge)
	reg [15:0] rdue;
	integer    i, errors;

	initial begin
		cl = 3'd2;
		bl = 4'd1;
		rdue = 16'd0;
		wleft = 4'd0;
		open_r = 4'd0;
		errors = 0;
		dq_out = 16'hDEAD;
		for (i = 0; i < (1 << AW); i = i + 1)
			mem[i] = 16'h0000;
	end

	wire [2:0]  cmd = {ras_n, cas_n, we_n};
	wire [23:0] col_addr = {ba, row[ba], a[8:0]};

	function [AW-1:0] idx(input [23:0] x);
		idx = (x[23:16] == 8'hFF) ? {3'b111, x[15:0]} : x[AW-1:0];
	endfunction

	function [23:0] seq(input [23:0] base, input [3:0] n);   // word n of a sequential burst of bl
		seq = (bl == 4'd1) ? base : {base[23:3], (base[2:0] & ~(bl[2:0] - 3'd1)) | ((base[2:0] + n[2:0]) & (bl[2:0] - 3'd1))};
	endfunction

	task wmask(input [AW-1:0] x);
		mem[x] <= {dqm[1] ? mem[x][15:8] : dq_in[15:8], dqm[0] ? mem[x][7:0] : dq_in[7:0]};
	endtask

	always @(negedge clk) begin
		dq_out <= rdue[0] ? mem[idx(ra[0])] : 16'hDEAD;
		rdue <= rdue >> 1;
		for (i = 0; i < 15; i = i + 1)
			ra[i] <= ra[i + 1];
		if (wleft != 0) begin
			if (cmd != 3'b111) begin
				$display("sdram_model: ERROR command %b during a write burst at %0t", cmd, $time);
				errors = errors + 1;
			end
			wmask(idx(seq(wa, wi)));
			wi <= wi + 1'b1;
			wleft <= wleft - 1'b1;
		end
		case (cmd)
		3'b000: begin                                        // LOAD MODE
			cl <= a[6:4];
			bl <= (a[2:0] == 3'd0) ? 4'd1 : (a[2:0] == 3'd1) ? 4'd2 : (a[2:0] == 3'd2) ? 4'd4 : 4'd8;
		end
		3'b011: begin row[ba] <= a; open_r[ba] <= 1'b1; end  // ACTIVE
		3'b010: if (a[10]) open_r <= 4'd0; else open_r[ba] <= 1'b0;   // PRECHARGE
		3'b101: begin                                        // READ
			if (!open_r[ba]) begin
				$display("sdram_model: ERROR READ of a closed bank at %0t", $time);
				errors = errors + 1;
			end
			for (i = 0; i < 8; i = i + 1)
				if (i < bl) begin
					rdue[cl - 1 + i] <= 1'b1;
					ra[cl - 1 + i] <= seq(col_addr, i);
				end
			if (a[10]) open_r[ba] <= 1'b0;
		end
		3'b100: begin                                        // WRITE
			if (!open_r[ba]) begin
				$display("sdram_model: ERROR WRITE of a closed bank at %0t", $time);
				errors = errors + 1;
			end
			wmask(idx(col_addr));
			wa <= col_addr;
			wi <= 4'd1;
			wleft <= bl - 1'b1;
			if (a[10]) open_r[ba] <= 1'b0;
		end
		default: ;
		endcase
	end
endmodule

`default_nettype wire
