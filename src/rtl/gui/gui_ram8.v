// gui_ram8: a byte lane of the GUI memories (block RAM, 2^AW x 8, two ports, each with its own clock).
// Port a: read / write (one write a clock, no reset of the array: XST block RAM); port b: read / write, the
// read only when enb (its output holds otherwise). INIT (simulation only, SIM = 1): a $readmemh file.
`default_nettype none

module gui_ram8 #(
	parameter AW = 12,
	parameter SIM = 0,
	parameter INIT = "none"
) (
	input  wire          clka,
	input  wire          wea,
	input  wire [AW-1:0] addra,
	input  wire [7:0]    dina,
	output reg  [7:0]    qa,
	input  wire          clkb,
	input  wire          enb,
	input  wire          web,
	input  wire [AW-1:0] addrb,
	input  wire [7:0]    dinb,
	output reg  [7:0]    qb
);
	reg [7:0] m [0:(1 << AW) - 1];

	generate if (SIM) begin : g_init
		integer i;
		initial begin
			for (i = 0; i < (1 << AW); i = i + 1)
				m[i] = 8'h00;
			$readmemh(INIT, m);
		end
	end endgenerate

	always @(posedge clka) begin
		if (wea)
			m[addra] <= dina;
		qa <= m[addra];
	end

	always @(posedge clkb)
		if (enb) begin
			if (web)
				m[addrb] <= dinb;
			qb <= m[addrb];
		end
endmodule

`default_nettype wire
