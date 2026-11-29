`timescale 1ns / 1ps
`default_nettype none
/*
 lx_video.v

 Ф1: the video timing only: 640x480 at 60 Hz (clk_pix 25 MHz, 800 x 525: h 640 + 16 + 96 + 48, v 480 + 10 + 2
 + 33), a dark blue field while the CPU runs (black before), for the OSD of link v2 over it. Syncs high active
 (the OSD overlay wants them so; the top makes them negative for HDMI) and always present, de the 640x480
 window. Ф2 puts the text console (simplefb in the SRAM) here.
*/
module lx_video (
	input wire clk_pix,
	input wire show,                      // clk_sys domain, slow: the CPU runs
	output reg [23:0] rgb = 24'd0,
	output reg hs = 1'b0,
	output reg vs = 1'b0,
	output reg de = 1'b0
);

reg [9:0] h = 10'd0, v = 10'd0;
reg show_s1 = 1'b0, show_s2 = 1'b0;

always @(posedge clk_pix) begin
	show_s1 <= show;
	show_s2 <= show_s1;

	if (h == 10'd799) begin
		h <= 10'd0;
		v <= (v == 10'd524) ? 10'd0 : v + 10'd1;
	end else
		h <= h + 10'd1;

	de <= h < 10'd640 && v < 10'd480;
	hs <= h >= 10'd656 && h < 10'd752;
	vs <= v >= 10'd490 && v < 10'd492;
	rgb <= (h < 10'd640 && v < 10'd480 && show_s2) ? 24'h000040 : 24'd0;
end

endmodule
