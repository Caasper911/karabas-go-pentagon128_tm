// ts_sdram: the snapshot store of the timeshift core in the SDR SDRAM of the board (MT48LC16M16A2: 16 bits,
// 4 banks x 8192 rows x 512 columns, 32 MB = 16 M words), in clk_bus (28 MHz). Made from zx3d_sdram
// (karabas-go-core-zx3d: the same clock, the same timing checked on the Mini G), with bursts of 8 words.
//
// Every access is a burst of 8 words at an address with a[2:0] = 0 (never across a row): ACTIVE, then READ or
// WRITE with auto precharge. A byte write (bwr: the undo log of ts_engine) is a write burst at the column of the
// word itself (the burst wraps in its 8 words) with DQM masking all but one byte lane of the first word (bsel:
// 1 = the high byte), the byte bdata on both lanes; it takes no words from wdata (no wr_next). The word address: bank a[23:22], row a[21:9], column a[8:0]. Mode: CAS latency 2,
// burst 8, sequential.
// A request (req, we, addr) is held until start (one clock). A write takes its 8 words from wdata in the clocks
// of wr_next (combinational: the word of this clock goes out at its end, the source moves on at the same edge);
// a read gives its 8 words in the clocks of rd_valid (registered, rdata with it).
// Clock: SDR_CLK = clk inverted (the top: ODDR2 with D0 = 0, D1 = 1): the SDRAM takes commands, addresses and
// write data half a period after they are put out (on the rising edge of clk).
// Read capture: word i is valid at the pins from ~2.5 + i to ~3.5 + i clocks after the READ (CAS latency 2 on the
// SDRAM clock = the falling edges of clk, plus tAC and the delays of the pads), a narrow window at 28 MHz that
// depends on the placement. So the capture point is calibrated after the init: a burst of a known pattern is
// written at CAL_ADDR and read back with the 4 capture points (phase 0: the falling edge 2.5 + i clocks after the
// READ, 1: the rising edge 3 + i, 2: the falling edge 3.5 + i, 3: the rising edge 4 + i), for each byte lane
// apart (on the Mini G the lanes behave differently: one lane failed with the fixed capture of zx3d_sdram); the
// phase in the middle of the ones that read the pattern right is used per lane (cal_pass shows which did:
// bits 3..0 the low lane, 7..4 the high lane; ready only after it). All phases give word i at cnt = 4 + i.
// Refresh: one AUTO REFRESH every REFRESH_CLOCKS (8192 in 64 ms: 7.8 us), between bursts.
`default_nettype none

module ts_sdram #(
	parameter INIT_CLOCKS    = 15'd6000,   // > 200 us at 28 MHz
	parameter REFRESH_CLOCKS = 10'd200     // 7.1 us at 28 MHz (a burst may delay it by ~14 clocks)
) (
	input  wire        clk,
	input  wire        rst,
	output wire        ready,              // the init and the calibration are done
	output wire        idle,               // no burst in progress
	output reg  [7:0]  cal_pass,           // the capture phases that read the pattern right: high lane, low lane
	output wire        cal_ok,             // one of them did in each lane

	input  wire        req,
	input  wire        we,
	input  wire [23:0] addr,
	input  wire        bwr,                // a byte write (taken with the request)
	input  wire        bsel,
	input  wire [7:0]  bdata,
	output reg         start,
	input  wire [15:0] wdata,
	output wire        wr_next,
	output reg         rd_valid,
	output reg  [15:0] rdata,

	// SDRAM (the top makes the tristate of DQ and SDR_CLK)
	output reg  [12:0] sdr_a,
	output reg  [1:0]  sdr_ba,
	input  wire [15:0] sdr_dq_i,
	output reg  [15:0] sdr_dq_o,
	output reg         sdr_dq_oe,
	output reg  [1:0]  sdr_dqm,
	output wire        sdr_ras_n,
	output wire        sdr_cas_n,
	output wire        sdr_we_n
);
	localparam [2:0] CMD_NOP = 3'b111, CMD_ACTIVE = 3'b011, CMD_READ = 3'b101, CMD_WRITE = 3'b100,
	                 CMD_PRECHARGE = 3'b010, CMD_REFRESH = 3'b001, CMD_MODE = 3'b000;
	localparam [3:0] S_INIT = 4'd0, S_PRE = 4'd1, S_REF1 = 4'd2, S_REF2 = 4'd3, S_MODE = 4'd4, S_IDLE = 4'd5,
	                 S_ACT = 4'd6, S_WR = 4'd7, S_RD = 4'd8, S_WAIT = 4'd9, S_REF = 4'd10;

	(* fsm_extract = "no" *) reg [3:0] st;
	reg [2:0]  cmd;
	reg [14:0] cnt;
	reg [9:0]  rcnt;                       // clocks since the last refresh
	reg        rdue;
	reg        acc_we;
	reg [8:0]  acc_col;
	reg        acc_bwr, acc_bsel;
	reg [7:0]  acc_bdata;

	// calibration
	localparam [23:0] CAL_ADDR = 24'hFFFFF8;  // above the slots and the headers
	reg        cal_done;
	reg [2:0]  cal_step;                    // 0: write the pattern, 1..4: read with phase 0..3, 5: choose
	reg [1:0]  cal_bad;                      // per lane
	reg [1:0]  ph_lo, ph_hi;                 // the capture phases in use
	reg [15:0] dq_f;                         // DQ on the falling edge
	reg [15:0] dq_r_d, dq_f_d;               // DQ on the rising edge, dq_f, a clock later
	always @(negedge clk)
		dq_f <= sdr_dq_i;
	always @(posedge clk) begin
		dq_r_d <= sdr_dq_i;
		dq_f_d <= dq_f;
	end

	function [7:0] lane(input [1:0] p, input [7:0] f_d, input [7:0] r_d, input [7:0] f, input [7:0] r);
		case (p)
			2'd0: lane = f_d;                    // falling 2.5 + i, a clock later
			2'd1: lane = r_d;                    // rising 3 + i, a clock later
			2'd2: lane = f;                      // falling 3.5 + i
			default: lane = r;                   // rising 4 + i
		endcase
	endfunction

	function [15:0] pat(input [2:0] i);
		case (i)
			3'd0: pat = 16'h5A0F; 3'd1: pat = 16'hA5F0; 3'd2: pat = 16'hFFFF; 3'd3: pat = 16'h0000;
			3'd4: pat = 16'h1234; 3'd5: pat = 16'hEDCB; 3'd6: pat = 16'h8001; default: pat = 16'h7FFE;
		endcase
	endfunction

	wire        req_i  = cal_done ? req : (cal_step <= 3'd4);
	wire        we_i   = cal_done ? we : (cal_step == 3'd0);
	wire [23:0] addr_i = cal_done ? addr : CAL_ADDR;
	wire [15:0] wdata_i = cal_done ? wdata : pat((st == S_ACT) ? 3'd0 : cnt[2:0]);
	wire [1:0]  ph_t   = cal_step[1:0] - 2'd1;                 // calibration steps 1..4: phases 0..3
	wire [1:0]  pl     = cal_done ? ph_lo : ph_t;
	wire [1:0]  phh    = cal_done ? ph_hi : ph_t;
	wire [15:0] rd_word = {lane(phh, dq_f_d[15:8], dq_r_d[15:8], dq_f[15:8], sdr_dq_i[15:8]),
	                       lane(pl, dq_f_d[7:0], dq_r_d[7:0], dq_f[7:0], sdr_dq_i[7:0])};
	assign cal_ok = (cal_pass[3:0] != 4'd0) && (cal_pass[7:4] != 4'd0);
	wire [15:0] pexp = pat(cnt[2:0] - 3'd4);  // the pattern word expected in this clock of a read

	function [1:0] mid(input [3:0] p);       // the phase in the middle of the good ones
		if (p[0] && p[1] && p[2]) mid = 2'd1;
		else if (p[1] && p[2] && p[3]) mid = 2'd2;
		else if (p[1]) mid = 2'd1;
		else if (p[2]) mid = 2'd2;
		else if (p[0]) mid = 2'd0;
		else if (p[3]) mid = 2'd3;
		else mid = 2'd1;
	endfunction

	assign {sdr_ras_n, sdr_cas_n, sdr_we_n} = cmd;
	assign ready = cal_done;
	assign idle = (st == S_IDLE);
	assign wr_next = cal_done && !acc_bwr && (((st == S_ACT) && acc_we) || (st == S_WR));

	always @(posedge clk) begin
		cmd       <= CMD_NOP;
		start     <= 1'b0;
		rd_valid  <= 1'b0;
		sdr_dq_oe <= 1'b0;
		sdr_dqm   <= 2'b00;
		if (rcnt != 10'h3FF)
			rcnt <= rcnt + 1'b1;
		if (rcnt >= REFRESH_CLOCKS)
			rdue <= 1'b1;
		if (rst) begin
			st   <= S_INIT;
			cnt  <= 15'd0;
			rcnt <= 10'd0;
			rdue <= 1'b0;
			cal_done <= 1'b0;
			cal_step <= 3'd0;
			cal_pass <= 8'd0;
			ph_lo <= 2'd1;
			ph_hi <= 2'd1;
		end else case (st)
		S_INIT: begin
			cnt <= cnt + 1'b1;
			if (cnt == INIT_CLOCKS) begin
				cmd      <= CMD_PRECHARGE;
				sdr_a    <= 13'h0400;      // A10: all banks
				cnt      <= 15'd0;
				st       <= S_PRE;
			end
		end
		S_PRE, S_REF1, S_REF2: begin
			cnt <= cnt + 1'b1;
			if (cnt == 15'd4) begin
				cnt <= 15'd0;
				if (st != S_REF2)
					cmd <= CMD_REFRESH;
				st <= (st == S_PRE) ? S_REF1 : (st == S_REF1) ? S_REF2 : S_MODE;
			end
		end
		S_MODE: begin
			cmd    <= CMD_MODE;
			sdr_ba <= 2'b00;
			sdr_a  <= 13'b000_0_00_010_0_011;   // write burst = read burst, CAS latency 2, sequential, burst 8
			cnt    <= 15'd0;
			rcnt   <= 10'd0;
			rdue   <= 1'b0;
			st     <= S_WAIT;
		end
		S_IDLE:
			if (rdue) begin
				cmd  <= CMD_REFRESH;
				rcnt <= 10'd0;
				rdue <= 1'b0;
				cnt  <= 15'd0;
				st   <= S_REF;
			end else if (!cal_done && cal_step == 3'd5) begin
				// the phase in the middle of the good ones
				cal_done <= 1'b1;
				ph_lo <= mid(cal_pass[3:0]);
				ph_hi <= mid(cal_pass[7:4]);
			end else if (req_i) begin
				cmd     <= CMD_ACTIVE;
				sdr_ba  <= addr_i[23:22];
				sdr_a   <= addr_i[21:9];
				acc_we  <= we_i;
				acc_bwr <= cal_done && bwr;
				acc_bsel <= bsel;
				acc_bdata <= bdata;
				acc_col <= (cal_done && bwr) ? addr_i[8:0] : {addr_i[8:3], 3'b000};
				start   <= cal_done;
				cal_bad <= 2'b00;
				st      <= S_ACT;
			end
		S_ACT: begin                        // tRCD 20 ns < one clock
			cmd       <= acc_we ? CMD_WRITE : CMD_READ;
			sdr_a     <= {4'b0010, acc_col};      // A10: auto precharge
			sdr_dq_o  <= acc_bwr ? {acc_bdata, acc_bdata} : wdata_i;
			sdr_dqm   <= acc_bwr ? (acc_bsel ? 2'b01 : 2'b10) : 2'b00;
			sdr_dq_oe <= acc_we;
			cnt       <= 15'd1;
			st        <= acc_we ? S_WR : S_RD;
		end
		S_WR: begin                         // words 1..7
			sdr_dq_o  <= wdata_i;
			sdr_dqm   <= acc_bwr ? 2'b11 : 2'b00;      // a byte write: words 1..7 masked
			sdr_dq_oe <= 1'b1;
			cnt       <= cnt + 1'b1;
			if (cnt == 15'd7) begin
				cnt <= 15'd0;
				st  <= S_WAIT;              // tWR, then the auto precharge (tRP) before the next ACTIVE
				if (!cal_done)
					cal_step <= cal_step + 1'b1;
			end
		end
		S_RD: begin                         // word i at cnt = 4 + i (any phase, see above)
			cnt <= cnt + 1'b1;
			if (cnt >= 15'd4 && cnt < 15'd12) begin
				if (cal_done) begin
					rdata    <= rd_word;
					rd_valid <= 1'b1;
				end else begin
					if (rd_word[7:0] != pexp[7:0])
						cal_bad[0] <= 1'b1;
					if (rd_word[15:8] != pexp[15:8])
						cal_bad[1] <= 1'b1;
				end
			end
			if (cnt == 15'd12) begin
				cnt <= 15'd1;
				st  <= S_WAIT;
				if (!cal_done) begin
					cal_pass[ph_t] <= !cal_bad[0];
					cal_pass[4 + ph_t] <= !cal_bad[1];
					cal_step <= cal_step + 1'b1;
				end
			end
		end
		S_WAIT: begin
			cnt <= cnt + 1'b1;
			if (cnt == 15'd2)
				st <= S_IDLE;
		end
		S_REF: begin                        // tRFC 66 ns
			cnt <= cnt + 1'b1;
			if (cnt == 15'd2)
				st <= S_IDLE;
		end
		default: st <= S_IDLE;
		endcase
	end
endmodule

`default_nettype wire
