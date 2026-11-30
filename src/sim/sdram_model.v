// sdram_model: a behavioural SDR SDRAM for Verilator (MT48LC16M16A2 commands, CAS latency from the mode
// register), on the inverted clock of zx3d_sdram (its edges = the falling edges of clk). A read word is driven
// from the edge CL after the READ until the next edge only, so a controller that takes it one clock early or late
// reads 16'hDEAD. The memory: 2^AW words (the address bits above are dropped).
`default_nettype none

module sdram_model #(
	parameter AW = 16
) (
	input  wire        clk,               // the clock of the controller (SDR_CLK = ~clk)
	input  wire [12:0] a,
	input  wire [1:0]  ba,
	input  wire        ras_n,
	input  wire        cas_n,
	input  wire        we_n,
	input  wire [15:0] dq_in,             // from the controller (when it drives)
	output reg  [15:0] dq_out
);
	reg [15:0] mem [0:(1 << AW) - 1];
	reg [12:0] row [0:3];
	reg [2:0]  cl;
	reg [23:0] rd_addr [0:3];            // reads in flight, by the edge they are due
	reg [3:0]  rd_due;
	integer    i;

	initial begin
		cl = 3'd2;
		rd_due = 4'd0;
		dq_out = 16'hDEAD;
		for (i = 0; i < (1 << AW); i = i + 1)
			mem[i] = 16'h0000;
	end

	wire [2:0]  cmd = {ras_n, cas_n, we_n};
	wire [23:0] col_addr = {ba, row[ba], a[8:0]};

	always @(negedge clk) begin
		// the word of a READ CL edges ago, for this period only
		dq_out <= rd_due[0] ? mem[rd_addr[0][AW-1:0]] : 16'hDEAD;
		rd_due <= rd_due >> 1;
		rd_addr[0] <= rd_addr[1];
		rd_addr[1] <= rd_addr[2];
		rd_addr[2] <= rd_addr[3];
		case (cmd)
		3'b000: cl <= a[6:4];                                // LOAD MODE
		3'b011: row[ba] <= a;                                // ACTIVE
		3'b101: begin                                        // READ
			rd_due[cl - 1] <= 1'b1;
			rd_addr[cl - 1] <= col_addr;
		end
		3'b100: mem[col_addr[AW-1:0]] <= dq_in;              // WRITE
		default: ;
		endcase
	end
endmodule

`default_nettype wire
