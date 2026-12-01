// gui_soc: the GUI computer of the timeshift core. A VexRiscv (VexRiscv_Min: rv32i, no caches, wishbone) at
// clk_bus with its own 16 KB of block RAM (the program, loaded by the MCU loader from core.json), an overlay
// window drawn over the Spectrum picture (256 x 64 points, 4 bits a point, its own 8 KB of block RAM) and
// registers to the timeshift engine, the USB keyboard, the RTC of the MCU and a frame counter. The Spectrum
// machine, its RAM and its CPU are never touched: the GUI works while the machine is frozen or restored.
//
// Memory map of the CPU (byte addresses; src/fw/mmio.h):
//   0x00000000  RAM 16 KB (the program from 0: reset vector 0)
//   0x80000000  registers (words):
//     00 R  ID "TSGU"                         04 R  FRAMES: INT edges since reset
//     08 R  CYCLES: clk_bus clocks since reset
//     10 R  KBD0: { key 3, key 2, key 1, modifiers }   14 R  KBD1: { 0, key 6, key 5, key 4 } (USB boot report)
//     18 R  BORDER: the border colour of the machine (bits 2..0: G R B)
//     1C R  OSD: the OSD switches of the GUI (bit 0: Timeline always)
//     20 R  TS0: { pos, newest, oldest, 0, idle, held, busy, on, live, empty }  (bits 31..24, 23..16, 15..8, 5..0;
//           idle: the automatic snapshots stopped by "Idle stop"; bit 6 frozen: the CPU of the machine is held now)
//     24 R  TS1: { 0, Back / Forward presses (counter), last snapshot slot, snapshots done (8-bit counter) }
//     30 W  CMD: bit 8 = restore slot [7:0] (goto), bit 9 = resume (end the hold of F9 / F10 now)
//     34 RW CTRL: bit 0 overlay on, bit 1 keyboard captured (no keys to the Spectrum), bit 2 hold the CPU of
//           the machine (as the pause)
//     38 RW OVL: bits 8..0 the first line of the window (VCNT of pentagon_video: paper 0..191, top border
//           256..319), bits 22..16 its height (lines, up to 64)
//     40 W  RTC_A: the RTC register to read       40 R  RTC_DO: its value (MC146818 layout, kg_l2_rtc)
//   0x80010000  the window: 64 lines x 32 words, word = 8 points of 4 bits (point 0 in bits 3..0);
//               colour 0 = transparent, 1..15 = the ZX colours (bit 0 B, 1 R, 2 G, 3 bright; 8 = black)
//
// The window is read in clk_v (the 7 MHz pixel clock of pentagon_video) from its counters: hc = { 0, the
// character column (6 bits), the point in it (3 bits) }, vc = { the character row (6 bits), the line in it }.
// The 32 columns over the paper (hc column 0..31) are the window's; a column word is read at point 7 of the
// column before (enb), and the points come out registered at the same clock edges as the RGB of
// pentagon_video (ovl_hit / ovl_ix: the top muxes them over the picture).
`default_nettype none

module gui_soc #(
	parameter SIM = 0                       // 1: the program from sim/work gui_fw{0..3}.hex (no loader)
) (
	input  wire        clk,
	input  wire        rst,                 // the CPU is held in reset (the loader may write)
	input  wire        ld_wr,               // the loader: a byte of the program
	input  wire [13:0] ld_a,
	input  wire [7:0]  ld_d,

	// video
	input  wire        clk_v,
	input  wire [9:0]  hc,
	input  wire [8:0]  vc,
	output reg         ovl_hit,
	output reg  [3:0]  ovl_ix,

	// the machine
	input  wire [55:0] kbd,
	input  wire [2:0]  border,              // the border colour of the machine (#FE bits 2..0)
	input  wire [7:0]  osd,                 // OSD switches for the GUI: bit 0 "Timeline always"
	input  wire        int_n,
	input  wire [7:0]  ts_oldest,
	input  wire [7:0]  ts_newest,
	input  wire [7:0]  ts_pos,
	input  wire        ts_empty,
	input  wire        ts_live,
	input  wire        ts_on,
	input  wire        ts_busy,
	input  wire        ts_held,
	input  wire        ts_idle,
	input  wire        ts_frozen,
	input  wire [7:0]  ts_snap_cnt,
	input  wire [7:0]  ts_snap_slot,
	input  wire [7:0]  ts_key_cnt,
	output reg         ts_goto,
	output reg  [7:0]  ts_goto_slot,
	output reg         ts_resume,
	output wire        gui_hold,
	output wire        kbd_capture,

	// RTC
	output reg  [7:0]  rtc_a,
	input  wire [7:0]  rtc_do
);
	// ------------------------------------------------------------------ CPU
	wire        i_cyc, i_stb, d_cyc, d_stb, d_we;
	wire [29:0] i_adr, d_adr;
	wire [31:0] d_dat_o;
	wire [3:0]  d_sel;
	reg  [31:0] d_dat_i;
	wire [31:0] i_dat_i;
	reg         i_ack = 1'b0, d_ack = 1'b0;

	VexRiscv cpu (
		.externalResetVector(32'h00000000),
		.timerInterrupt(1'b0),
		.softwareInterrupt(1'b0),
		.externalInterruptArray(32'd0),
		.iBusWishbone_CYC(i_cyc), .iBusWishbone_STB(i_stb), .iBusWishbone_ACK(i_ack), .iBusWishbone_WE(),
		.iBusWishbone_ADR(i_adr), .iBusWishbone_DAT_MISO(i_dat_i), .iBusWishbone_DAT_MOSI(), .iBusWishbone_SEL(),
		.iBusWishbone_ERR(1'b0), .iBusWishbone_CTI(), .iBusWishbone_BTE(),
		.dBusWishbone_CYC(d_cyc), .dBusWishbone_STB(d_stb), .dBusWishbone_ACK(d_ack), .dBusWishbone_WE(d_we),
		.dBusWishbone_ADR(d_adr), .dBusWishbone_DAT_MISO(d_dat_i), .dBusWishbone_DAT_MOSI(d_dat_o),
		.dBusWishbone_SEL(d_sel), .dBusWishbone_ERR(1'b0), .dBusWishbone_CTI(), .dBusWishbone_BTE(),
		.clk(clk),
		.reset(rst)
	);

	wire i_req = i_cyc & i_stb & ~i_ack;
	wire d_req = d_cyc & d_stb & ~d_ack;
	wire d_ram = ~d_adr[29];                 // 0x00000000
	wire d_fb  = d_adr[29] & d_adr[14];      // 0x80010000
	wire d_io  = d_adr[29] & ~d_adr[14];     // 0x80000000

	// ------------------------------------------------------------------ RAM: port a = the instructions (and the
	// loader in reset), port b = the data
	wire [31:0] ram_qb;
	genvar g;
	generate for (g = 0; g < 4; g = g + 1) begin : g_ram
		gui_ram8 #(.AW(12), .SIM(SIM), .INIT(g == 0 ? "gui_fw0.hex" : g == 1 ? "gui_fw1.hex" :
		                                     g == 2 ? "gui_fw2.hex" : "gui_fw3.hex")) u_ram (
			.clka(clk), .wea(rst & ld_wr & (ld_a[1:0] == g)),
			.addra(rst ? ld_a[13:2] : i_adr[11:0]), .dina(ld_d), .qa(i_dat_i[8 * g +: 8]),
			.clkb(clk), .enb(1'b1), .web(d_req & d_ram & d_we & d_sel[g]), .addrb(d_adr[11:0]),
			.dinb(d_dat_o[8 * g +: 8]), .qb(ram_qb[8 * g +: 8])
		);
	end endgenerate

	// ------------------------------------------------------------------ the window: port a = the CPU, port b = the
	// video (read)
	wire [31:0] fb_qa, fb_qb;
	reg  [5:0]  vline;                       // the line in the window (combinational below)
	reg         vin;
	wire [5:0]  hcol = hc[8:3];
	generate for (g = 0; g < 4; g = g + 1) begin : g_fb
		gui_ram8 #(.AW(11)) u_fb (
			.clka(clk), .wea(d_req & d_fb & d_we & d_sel[g]), .addra(d_adr[10:0]), .dina(d_dat_o[8 * g +: 8]),
			.qa(fb_qa[8 * g +: 8]),
			.clkb(clk_v), .enb(hc[2:0] == 3'd7), .web(1'b0), .addrb({vline, hcol[4:0]}), .dinb(8'd0),
			.qb(fb_qb[8 * g +: 8])
		);
	end endgenerate

	// ------------------------------------------------------------------ registers
	reg  [31:0] frames = 32'd0, cycles = 32'd0;
	reg  [7:0]  ctrl = 8'd0;
	reg  [8:0]  ovl_y = 9'd286;
	reg  [6:0]  ovl_h = 7'd32;
	reg         int_r = 1'b1;
	reg         d_fbr, d_ior;                // the read of the last data access: from the window / registers
	reg  [31:0] io_q;

	assign gui_hold = ctrl[2];
	assign kbd_capture = ctrl[1];

	always @(posedge clk) begin
		cycles <= cycles + 1'b1;
		int_r <= int_n;
		if (int_r && !int_n)
			frames <= frames + 1'b1;

		ts_goto <= 1'b0;
		ts_resume <= 1'b0;
		i_ack <= i_req;
		d_ack <= d_req;
		if (d_req) begin
			d_fbr <= d_fb;
			d_ior <= d_io;
		end

		if (d_req && d_io) begin
			case (d_adr[5:0])
			6'h00: io_q <= 32'h54534755;
			6'h01: io_q <= frames;
			6'h02: io_q <= cycles;
			6'h04: io_q <= kbd[31:0];
			6'h05: io_q <= {8'd0, kbd[55:32]};
			6'h06: io_q <= {29'd0, border};
			6'h07: io_q <= {24'd0, osd};
			6'h08: io_q <= {ts_pos, ts_newest, ts_oldest, 1'b0, ts_frozen, ts_idle, ts_held, ts_busy, ts_on, ts_live, ts_empty};
			6'h09: io_q <= {8'd0, ts_key_cnt, ts_snap_slot, ts_snap_cnt};
			6'h0D: io_q <= {24'd0, ctrl};
			6'h0E: io_q <= {9'd0, ovl_h, 7'd0, ovl_y};
			6'h10: io_q <= {24'd0, rtc_do};
			default: io_q <= 32'd0;
			endcase
			if (d_we) begin
				case (d_adr[5:0])
				6'h0C: begin
					ts_goto <= d_dat_o[8];
					ts_goto_slot <= d_dat_o[7:0];
					ts_resume <= d_dat_o[9];
				end
				6'h0D: ctrl <= d_dat_o[7:0];
				6'h0E: begin
					ovl_y <= d_dat_o[8:0];
					ovl_h <= d_dat_o[22:16];
				end
				6'h10: rtc_a <= d_dat_o[7:0];
				default: ;
				endcase
			end
		end
		if (rst) begin
			ctrl <= 8'd0;
			i_ack <= 1'b0;
			d_ack <= 1'b0;
		end
	end

	always @* begin
		if (d_ior)
			d_dat_i = io_q;
		else if (d_fbr)
			d_dat_i = fb_qa;
		else
			d_dat_i = ram_qb;
	end

	// ------------------------------------------------------------------ the window over the picture (clk_v)
	// the line in the window: vc - ovl_y, modulo the 320 lines of the frame
	reg [8:0] vdiff;
	always @* begin
		vdiff = (vc >= ovl_y) ? vc - ovl_y : vc + 9'd320 - ovl_y;   // < 320 + 320: 9 bits are enough as vc, ovl_y < 320
		vin = (vdiff < {2'b00, ovl_h});
		vline = vdiff[5:0];
	end

	reg cell_on = 1'b0;
	always @(posedge clk_v) begin
		// at point 7 the word of the next column is read (enb): it is shown from the next clock on
		if (hc[2:0] == 3'd7)
			cell_on <= ctrl[0] && vin && (hcol[5] == 1'b0);
		ovl_ix <= fb_qb[4 * hc[2:0] +: 4];
		ovl_hit <= cell_on && (fb_qb[4 * hc[2:0] +: 4] != 4'd0);
	end
endmodule

`default_nettype wire
