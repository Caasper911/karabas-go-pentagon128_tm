// sram_model: the IS61WV20488BLL-10 (2 M x 8 used, the low byte lane of the board), asynchronous.
// Read: the data 10 ns after the address. Write: at the fall of /WE (see below).
// The data bus is split (d_in from the FPGA, d_out to it): pentagon128_sim.vhd resolves the bus in VHDL.
`timescale 1ns / 1ps

module sram_model (
	input  wire [20:0] a,
	input  wire [7:0]  d_in,
	output wire [7:0]  d_out,
	input  wire        oe_n,
	input  wire        we_n
);
	reg [7:0] mem [0:2097151];

	integer i;
	initial begin
		for (i = 0; i < 2097152; i = i + 1)
			mem[i] = 8'h00;
		$readmemh("roms.hex", mem);   // in sim/work, where the simulation runs
	end

	assign #10 d_out = mem[a];

	// the write at the fall of /WE (the middle of the clock of the write, ODDR2): the address and the data are
	// stable since the start of the clock. Write-through while /WE was low raced at the end: MD went to Z a
	// delta before /WE (through the ODDR2 model) went high, and Z was written.
	always @(negedge we_n)
		mem[a] <= d_in;
endmodule
