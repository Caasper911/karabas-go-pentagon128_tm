// tb_sys: the Pentagon 128 machine (pentagon128, SIM = 1: no MCU; the ROMs are preloaded in the SRAM model)
// boots the 128 ROM. Every pixel of the video output (RGB at clk_rgb) of frame FRAMES is written to
// work/frame.txt (one 9-bit RGB per line, hex, from the pixel after RGB_FRAME), and the SRAM page 5 to
// work/page5.hex: tools/frame2png.py makes the picture and checks the paper area against the page.
`timescale 1ns / 1ps

module tb_sys;
	parameter FRAMES = 60;

	reg clk50 = 0;
	always #10 clk50 = ~clk50;

	wire [20:0] ma;
	wire [7:0]  md, md_i;
	wire [1:0]  mwr_n, mrd_n;
	wire        clk_bus, areset, rgb_clk;
	wire [8:0]  rgb;
	wire        frame;

	// pentagon128 (SIM = 1) with the SRAM data bus split (ISim: no inout between Verilog and VHDL)
	pentagon128_sim u_dut (
		.CLK_50MHZ(clk50), .CLK_BUS(clk_bus), .ARESET(areset),
		.MA(ma), .MD_I(md_i), .MD_O(md), .MWR_N(mwr_n), .MRD_N(mrd_n),
		.RGB_CLK(rgb_clk), .RGB(rgb), .RGB_FRAME(frame)
	);

	sram_model u_sram (.a(ma), .d_in(md), .d_out(md_i), .oe_n(mrd_n[0]), .we_n(mwr_n[0]));

	// the first SRAM writes (a check of the write path into the model)
	integer nw = 0;
	always @(negedge mwr_n[0]) begin
		nw = nw + 1;
		if (nw <= 8 || nw % 100000 == 0)
			#8 $display("tb_sys: SRAM write %0d: a %h d %h at %0t", nw, ma, md, $time);
	end

	// progress every 2 ms of simulated time (a frame is 20.4 ms), a limit of FRAMES + 5 frames
	integer ms = 0;
	always begin
		#2000000;
		ms = ms + 2;
		$display("tb_sys: %0d ms: frames %0d, areset %b, SRAM a %h oe_n %b we_n %b", ms, nframe, areset, ma,
		         mrd_n[0], mwr_n[0]);
		if (ms > 21 * (FRAMES + 5)) begin
			$display("tb_sys: TIMEOUT");
			$finish;
		end
	end

	// the frame counter and the capture of frame FRAMES
	integer nframe = 0, npix = -1, f, i;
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
				f = $fopen("page45.hex", "w");     // pages 4 + 5: the 16 colour screen
				for (i = 0; i < 32768; i = i + 1)
					$fwrite(f, "%02x\n", u_sram.mem[21'h010000 + i]);
				$fclose(f);
				$display("tb_sys: frame %0d captured at %0t ns", nframe, $time);
				$finish;
			end
		end
		if (frame) begin
			nframe = nframe + 1;
			if (nframe % 10 == 0)
				$display("tb_sys: frame %0d at %0t ns", nframe, $time);
			if (nframe == FRAMES) begin
				f = $fopen("frame.txt", "w");
				npix = 0;
			end
		end
	end
endmodule
