`timescale 1ns / 1ps
`default_nettype none
/*
 lx_fb.v

 Ф2: the frame of the text console: 640 x 480 x 1 bit in block RAM (38400 bytes, stride 80), the Linux
 simple-framebuffer "mono1" (FB_VISUAL_MONO10: 1 = white), at 0x50000000 for the CPU. Pixel order of the fb
 of a little-endian kernel (cfb, fb_be_math false): byte k = pixels 8k .. 8k+7, the leftmost in bit 0 (seen on
 the board 2026-11-29: bit 7 first mirrored every glyph).

 Four 8-bit lanes of 9600 entries (one per byte of a 32-bit word; 5 RAMB16 each): port A = the Wishbone slave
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

genvar i;
generate
	for (i = 0; i < 4; i = i + 1) begin : g_lane
		reg [7:0] mem [0:9599];
		reg [7:0] a_q = 8'd0, b_q = 8'd0;
		always @(posedge clk) begin
			if (wb_req && wb_we && wb_sel[i] && in_range)
				mem[wb_adr] <= wb_dat_i[8*i+7:8*i];
			a_q <= mem[wb_adr];
		end
		always @(posedge clk_pix)
			b_q <= mem[v_adr];
		assign wb_dat_o[8*i+7:8*i] = a_q;
		assign v_dat[8*i+7:8*i] = b_q;
	end
endgenerate

endmodule
