`timescale 1ns / 1ps
`default_nettype none
/*
 lx_fb.v

 Ф2: the frame of the text console: 640 x 480 x 1 bit in block RAM (38400 bytes, stride 80), the Linux
 simple-framebuffer "mono1" (FB_VISUAL_MONO10: 1 = white), at 0x50000000 for the CPU. Pixel order of the fb
 of a little-endian kernel (cfb, fb_be_math false): byte k = pixels 8k .. 8k+7, the leftmost in bit 0 (seen on
 the board 2026-11-29: bit 7 first mirrored every glyph).

 Four 8-bit lanes of 9600 entries (one per byte of a 32-bit word; 8K + 2K = 5 RAMB16 each): port A = the Wishbone slave
 on clk_sys (byte selects, ack one clock after the request; reads give the word), port B = the video on
 clk_pix (a word address in, the word one clock later).
*/
module lx_fb (
	input wire clk,

	input wire wb_cyc,
	input wire wb_stb,
	input wire wb_we,
	input wire [3:0] wb_sel,
	input wire [15:2] wb_adr,             // word address inside the 64 KB window (9600 words used)
	input wire [31:0] wb_dat_i,
	output wire [31:0] wb_dat_o,
	output reg wb_ack = 1'b0,

	input wire clk_pix,
	input wire [13:0] v_adr,              // word address 0..9599
	output wire [31:0] v_dat
);

wire wb_req = wb_cyc & wb_stb & ~wb_ack;
wire in_range = wb_adr < 14'd9600;

always @(posedge clk)
	wb_ack <= wb_req;

// each lane: words 0..8191 in an 8K x 8 memory (4 RAMB16), 8192..9599 in a 2K x 8 one (1 RAMB16): one 16K x 8
// memory of 9600 entries took 8 RAMB16 per lane (XST rounds the depth up to a power of two)
wire a_hi = wb_adr[15];                   // word address bit 13
wire b_hi = v_adr[13];
reg a_hi_q = 1'b0, b_hi_q = 1'b0;
always @(posedge clk) a_hi_q <= a_hi;
always @(posedge clk_pix) b_hi_q <= b_hi;

genvar i;
generate
	for (i = 0; i < 4; i = i + 1) begin : g_lane
		reg [7:0] lo [0:8191];
		reg [7:0] hi [0:2047];
		reg [7:0] a_lo = 8'd0, a_hq = 8'd0, b_lo = 8'd0, b_hq = 8'd0;
		always @(posedge clk) begin
			if (wb_req && wb_we && wb_sel[i] && in_range) begin
				if (a_hi) hi[wb_adr[12:2]] <= wb_dat_i[8*i+7:8*i];
				else lo[wb_adr[14:2]] <= wb_dat_i[8*i+7:8*i];
			end
			a_lo <= lo[wb_adr[14:2]];
			a_hq <= hi[wb_adr[12:2]];
		end
		always @(posedge clk_pix) begin
			b_lo <= lo[v_adr[12:0]];
			b_hq <= hi[v_adr[10:0]];
		end
		assign wb_dat_o[8*i+7:8*i] = a_hi_q ? a_hq : a_lo;
		assign v_dat[8*i+7:8*i] = b_hi_q ? b_hq : b_lo;
	end
endgenerate

endmodule
