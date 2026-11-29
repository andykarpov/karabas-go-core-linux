`timescale 1ns / 1ps
`default_nettype none
/*
 lx_video.v

 640x480 at 60 Hz (clk_pix 25 MHz, 800 x 525: h 640 + 16 + 96 + 48, v 480 + 10 + 2 + 33) from the 1-bit frame of
 lx_fb (Ф2: the Linux text console, simple-framebuffer mono1): a 1 is FG, a 0 is BG; black while the CPU is held.
 Syncs high active (the OSD overlay wants them so; the top makes them negative for HDMI) and always present, de
 the 640x480 window.

 Pipeline (edges): E0 the word address of the counters (v * 20 + h / 32) is registered, E1 lx_fb registers the
 word, E2 the pixel (bit h[4:0] of the word: the fb of a little-endian kernel puts the leftmost pixel of a word in
 bit 0, i.e. bit 0 of the first byte);
 the position and the syncs go through two registers alike.
*/
module lx_video #(
	parameter [23:0] FG = 24'hE0E0E0,
	parameter [23:0] BG = 24'h000000
) (
	input wire clk_pix,
	input wire show,                      // clk_sys domain, slow: the CPU runs
	output reg [13:0] fb_adr = 14'd0,
	input wire [31:0] fb_dat,
	output reg [23:0] rgb = 24'd0,
	output reg hs = 1'b0,
	output reg vs = 1'b0,
	output reg de = 1'b0
);

reg [9:0] h = 10'd0, v = 10'd0;
reg show_s1 = 1'b0, show_s2 = 1'b0;

// the counters' decode after E0 (1) and E1 (2)
reg [4:0] p1 = 5'd0, p2 = 5'd0;
reg de1 = 1'b0, hs1 = 1'b0, vs1 = 1'b0, de2 = 1'b0, hs2 = 1'b0, vs2 = 1'b0;

wire [4:0] bit_n = p2;

always @(posedge clk_pix) begin
	show_s1 <= show;
	show_s2 <= show_s1;

	if (h == 10'd799) begin
		h <= 10'd0;
		v <= (v == 10'd524) ? 10'd0 : v + 10'd1;
	end else
		h <= h + 10'd1;

	// E0
	fb_adr <= { v[8:0], 4'b0000 } + { 2'b00, v[8:0], 2'b00 } + { 9'd0, h[9:5] };
	p1 <= h[4:0];
	de1 <= h < 10'd640 && v < 10'd480;
	hs1 <= h >= 10'd656 && h < 10'd752;
	vs1 <= v >= 10'd490 && v < 10'd492;

	// E1 (lx_fb registers the word of fb_adr)
	p2 <= p1;
	de2 <= de1;
	hs2 <= hs1;
	vs2 <= vs1;

	// E2: fb_dat = the word of the address registered at E0
	de <= de2;
	hs <= hs2;
	vs <= vs2;
	rgb <= (de2 && show_s2 && fb_dat[bit_n]) ? FG : BG;
end

endmodule
