`timescale 1ns / 1ps
`default_nettype none
/*
 lx_video.v

 Ф8: 640x480 at 60 Hz (clk_pix 25 MHz, 800 x 525: h 640 + 16 + 96 + 48, v 480 + 10 + 2 + 33), 8 bits a pixel
 from the frame in the SRAM (lx_sram), through a palette of 256 colours (the Linux kgfb driver: PSEUDOCOLOR).
 Syncs high active (the OSD overlay wants them so; the top makes them negative for HDMI) and always present,
 de the 640x480 window; black while CTRL bit 0 is off or the CPU is held.

 The frame: lines of 640 bytes (320 halfwords) from SRAM byte 0, 1024 of them; screen row y shows frame line
 (YOFF + y) mod 1024 (fbcon scrolls by YOFF: ywrap). YOFF is taken at the fetch of row 0: a frame never changes
 it half way. Pixel x of a line = byte x = halfword x / 2, byte x & 1 (0 = the low byte, MD[7:0]).

 Registers (Wishbone, clk_sys, word addresses inside 0xf0006000..0xf0006fff):
   0x000 CTRL   bit 0: show the frame (0 after a reset of the CPU: black until the driver has cleared it)
   0x004 YOFF   the frame line of screen row 0 (0..1023)
   0x400 + 4n   colour n of the palette, 0x00RRGGBB (write only; after the configuration the xterm-256 colours)

 Fetch: row r is fetched while row r - 1 is shown (row 0 in the last line of the frame): a toggle with r to
 clk_sys, which asks lx_sram for the 320 halfwords of the line into line buffer r & 1 (one block RAM).
 Pipeline (clk_pix edges): E0 the counters -> the line buffer address, E1 the halfword, E2 the byte = the
 palette address, E3 the colour, E4 rgb; the syncs go through the same number of registers.
*/
module lx_video #(
	parameter PAL_FILE = "rtl/xterm256.hex",
	// the frame (a test bench may shorten it vertically)
	parameter H_TOTAL = 800, H_VIS = 640, H_SYNC0 = 656, H_SYNC1 = 752,
	parameter V_TOTAL = 525, V_VIS = 480, V_SYNC0 = 490, V_SYNC1 = 492
) (
	input wire clk_sys,
	input wire reset,                     // clk_sys: the reset of the CPU

	input wire wb_cyc,
	input wire wb_stb,
	input wire wb_we,
	input wire [9:0] wb_adr,              // word address
	input wire [31:0] wb_dat_i,
	output reg [31:0] wb_dat_o = 32'd0,
	output reg wb_ack = 1'b0,

	input wire cpu_run,                   // clk_sys

	output reg vid_req = 1'b0,
	output reg [20:0] vid_adr = 21'd0,
	output wire [8:0] vid_len,
	input wire vid_we,
	input wire [8:0] vid_wa,
	input wire [15:0] vid_wd,

	input wire clk_pix,
	output reg [23:0] rgb = 24'd0,
	output reg hs = 1'b0,
	output reg vs = 1'b0,
	output reg de = 1'b0
);

assign vid_len = 9'd320;

// ------------------------------------------------------------------ registers (clk_sys)

reg ctrl = 1'b0;
reg [9:0] yoff = 10'd0;
wire wb_req = wb_cyc & wb_stb & ~wb_ack;
wire pal_wr = wb_req & wb_we & (wb_adr[9:8] == 2'b01);

always @(posedge clk_sys) begin
	wb_ack <= wb_req;
	if (wb_req && wb_we && wb_adr == 10'd0) ctrl <= wb_dat_i[0];
	if (wb_req && wb_we && wb_adr == 10'd1) yoff <= wb_dat_i[9:0];
	wb_dat_o <= (wb_adr == 10'd0) ? { 31'd0, ctrl } : (wb_adr == 10'd1) ? { 22'd0, yoff } : 32'd0;
	if (reset) ctrl <= 1'b0;
end

// the palette: written with clk_sys, read with clk_pix
reg [23:0] pal [0:255];
initial $readmemh(PAL_FILE, pal);
always @(posedge clk_sys)
	if (pal_wr) pal[wb_adr[7:0]] <= wb_dat_i[23:0];

// the line buffer: two lines of 320 halfwords, written with clk_sys (lx_sram), read with clk_pix
reg [15:0] lbuf [0:1023];
reg buf_w = 1'b0;                     // the buffer of the row being fetched
always @(posedge clk_sys)
	if (vid_we) lbuf[{ buf_w, vid_wa }] <= vid_wd;

// ------------------------------------------------------------------ counters, fetch request (clk_pix)

reg [9:0] h = 10'd0, v = 10'd0;
reg req_t = 1'b0;                     // toggled for each row to fetch
reg [8:0] req_row = 9'd0;
always @(posedge clk_pix) begin
	if (h == H_TOTAL - 1) begin
		h <= 10'd0;
		v <= (v == V_TOTAL - 1) ? 10'd0 : v + 10'd1;
	end else
		h <= h + 10'd1;
	// row v + 1 at the start of row v; row 0 at the start of the last line of the frame
	if (h == 10'd0 && (v < V_VIS - 1 || v == V_TOTAL - 1)) begin
		req_row <= (v == V_TOTAL - 1) ? 9'd0 : v[8:0] + 9'd1;
		req_t <= ~req_t;
	end
end

// ------------------------------------------------------------------ fetch (clk_sys)

reg [1:0] req_s = 2'b00;
reg req_p = 1'b0;
reg [9:0] yoff_f = 10'd0;             // YOFF of the frame being fetched
wire [9:0] yo = (req_row == 9'd0) ? yoff : yoff_f;
wire [9:0] line = yo + { 1'b0, req_row };     // mod 1024
always @(posedge clk_sys) begin
	req_s <= { req_s[0], req_t };
	req_p <= req_s[1];
	vid_req <= 1'b0;
	if (req_s[1] != req_p) begin
		// req_row is stable: it changed with the toggle two clk_sys syncs ago
		yoff_f <= yo;
		buf_w <= req_row[0];
		vid_adr <= { 3'd0, line, 8'd0 } + { 5'd0, line, 6'd0 };   // line * 320
		vid_req <= 1'b1;
	end
end

// ------------------------------------------------------------------ pixels (clk_pix)

reg [1:0] show_s = 2'b00;
reg [9:0] la = 10'd0;
reg [15:0] lq = 16'd0;
reg [7:0] pa = 8'd0;
reg [23:0] pq = 24'd0;
reg b1 = 1'b0, b2 = 1'b0;
reg [3:0] de_p = 4'd0, hs_p = 4'd0, vs_p = 4'd0;
always @(posedge clk_pix) begin
	show_s <= { show_s[0], ctrl & cpu_run };
	// E0
	la <= { v[0], h[9:1] };
	b1 <= h[0];
	de_p[0] <= h < H_VIS && v < V_VIS;
	hs_p[0] <= h >= H_SYNC0 && h < H_SYNC1;
	vs_p[0] <= v >= V_SYNC0 && v < V_SYNC1;
	// E1
	lq <= lbuf[la];
	b2 <= b1;
	// E2
	pa <= b2 ? lq[15:8] : lq[7:0];
	// E3
	pq <= pal[pa];
	// E4
	de_p[3:1] <= de_p[2:0];
	hs_p[3:1] <= hs_p[2:0];
	vs_p[3:1] <= vs_p[2:0];
	de <= de_p[3];
	hs <= hs_p[3];
	vs <= vs_p[3];
	rgb <= (de_p[3] && show_s[1]) ? pq : 24'd0;
end

endmodule
