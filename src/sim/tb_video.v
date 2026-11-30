`timescale 1ns / 1ps
`default_nettype none
// Ф8: lx_sram + lx_video with a model of the board SRAM (2M x 16, 10 ns; 512K words here) and a short frame
// (4 visible rows of 640). The CPU side by Wishbone as the cluster does it: word and byte writes, a single read,
// a 16-beat line fill (CTI 010, each beat at the address it presents) from the middle of a line; the palette;
// the pixels of the rows (byte x of a line = pixel x, even x = MD[7:0]); YOFF with the wrap past line 1023;
// CTRL 0 = black.
//   iverilog -o /tmp/tb_video tb_video.v ../rtl/lx_sram.v ../rtl/lx_video.v && vvp /tmp/tb_video
module tb;
reg clk = 0, clk_pix = 0;
always #6.667 clk = ~clk;                       // 75 MHz
always #20 clk_pix = ~clk_pix;                  // 25 MHz
integer errors = 0;

// ---------------------------------------------------------------- the SRAM model
wire [20:0] MA;
wire [15:0] md_o, md_oe_n;
wire [1:0] MWR_N, MRD_N;
reg [15:0] mem [0:524287];
integer k;
initial for (k = 0; k < 524288; k = k + 1) mem[k] = 16'd0;
wire [15:0] rd_dat;
assign #10 rd_dat = mem[MA[18:0]];
wire sram_drive = (MWR_N == 2'b11) && (MRD_N != 2'b11);
wire [15:0] MD;
genvar g;
generate for (g = 0; g < 16; g = g + 1) begin : g_md
	assign MD[g] = !md_oe_n[g] ? md_o[g] : sram_drive ? rd_dat[g] : 1'bz;
end endgenerate
always @(posedge MWR_N[0]) if ($time > 0) mem[MA[18:0]][7:0] <= MD[7:0];
always @(posedge MWR_N[1]) if ($time > 0) mem[MA[18:0]][15:8] <= MD[15:8];
// a write must never see the chip drive (/OE low with /WE low is a write on these chips; check the fpga drives)
always @(negedge MWR_N[0]) if (md_oe_n[0]) begin $display("FAIL /WE low without data out"); errors = errors + 1; end

// ---------------------------------------------------------------- the design
reg s_cyc = 0, s_we = 0;
reg [3:0] s_sel = 4'hF;
reg [21:2] s_adr = 0;
reg [31:0] s_dat = 0;
wire [31:0] s_q;
wire s_ack;
reg v_cyc = 0, v_we = 0;
reg [9:0] v_adr = 0;
reg [31:0] v_dat = 0;
wire [31:0] v_q;
wire v_ack;
reg reset = 0, cpu_run = 1;
wire vid_req, vid_we, vid_busy;
wire [20:0] vid_adr;
wire [8:0] vid_len, vid_wa;
wire [15:0] vid_wd;
wire [23:0] rgb;
wire hs, vs, de;

lx_sram sram (
	.clk(clk),
	.wb_cyc(s_cyc), .wb_stb(s_cyc), .wb_we(s_we), .wb_sel(s_sel), .wb_adr(s_adr), .wb_dat_i(s_dat),
	.wb_dat_o(s_q), .wb_ack(s_ack),
	.vid_req(vid_req), .vid_adr(vid_adr), .vid_len(vid_len), .vid_we(vid_we), .vid_wa(vid_wa), .vid_wd(vid_wd),
	.vid_busy(vid_busy),
	.MA(MA), .MD_I(MD), .MD_O(md_o), .MD_OE_N(md_oe_n), .MWR_N(MWR_N), .MRD_N(MRD_N)
);
lx_video #(.PAL_FILE("../rtl/xterm256.hex"), .V_TOTAL(8), .V_VIS(4), .V_SYNC0(5), .V_SYNC1(6)) video (
	.clk_sys(clk), .reset(reset),
	.wb_cyc(v_cyc), .wb_stb(v_cyc), .wb_we(v_we), .wb_adr(v_adr), .wb_dat_i(v_dat), .wb_dat_o(v_q), .wb_ack(v_ack),
	.cpu_run(cpu_run),
	.vid_req(vid_req), .vid_adr(vid_adr), .vid_len(vid_len), .vid_we(vid_we), .vid_wa(vid_wa), .vid_wd(vid_wd),
	.clk_pix(clk_pix), .rgb(rgb), .hs(hs), .vs(vs), .de(de)
);

task sw(input [31:0] a, input [3:0] sel, input [31:0] d);   // SRAM write (byte address)
	begin
		@(posedge clk); s_cyc <= 1; s_we <= 1; s_adr <= a[21:2]; s_sel <= sel; s_dat <= d;
		@(posedge clk); while (!s_ack) @(posedge clk);
		s_cyc <= 0; s_we <= 0;
	end
endtask
task sr(input [31:0] a, output [31:0] r);
	begin
		@(posedge clk); s_cyc <= 1; s_we <= 0; s_adr <= a[21:2]; s_sel <= 4'hF;
		@(posedge clk); while (!s_ack) @(posedge clk);
		r = s_q; s_cyc <= 0;
	end
endtask
task vw(input [9:0] a, input [31:0] d);                   // register write (word address)
	begin
		@(posedge clk); v_cyc <= 1; v_we <= 1; v_adr <= a; v_dat <= d;
		@(posedge clk); while (!v_ack) @(posedge clk);
		v_cyc <= 0; v_we <= 0;
	end
endtask

// ---------------------------------------------------------------- capture of the first 8 pixels of each row
reg [23:0] cap [0:3][0:7];
integer row = -1, x = 0;
reg de_q = 0;
always @(posedge clk_pix) begin
	de_q <= de;
	if (vs) row = -1;
	if (de && !de_q) begin row = row + 1; x = 0; end
	if (de) begin
		if (x < 8 && row >= 0 && row < 4) cap[row][x] = rgb;
		x = x + 1;
	end
end
task frames(input integer n);
	integer i;
	begin for (i = 0; i < n; i = i + 1) begin @(posedge vs); end @(negedge vs); end
endtask
task chk(input integer r, input integer xx, input [23:0] c, input [8*24-1:0] what);
	if (cap[r][xx] !== c) begin
		$display("FAIL %0s: row %0d x %0d = %06x, not %06x", what, r, xx, cap[r][xx], c); errors = errors + 1;
	end
endtask

reg [31:0] r;
integer i;
initial begin
	repeat (4) @(posedge clk);
	// line 1: pixels 0..3 = 0, 1, 2, 3 (a word); pixel 5 = AA (a byte lane 1 write); line 0: pixel 1 = 1
	sw(640, 4'hF, 32'h03020100);
	sw(644, 4'b0010, 32'h0000AA00);
	sw(0, 4'b0010, 32'h00000100);
	sr(640, r); if (r !== 32'h03020100) begin $display("FAIL read 640: %08x", r); errors = errors + 1; end
	sr(644, r); if (r !== 32'h0000AA00) begin $display("FAIL read 644: %08x", r); errors = errors + 1; end
	// a line fill of 16 beats from byte 2600 (the middle of line 4): each beat at the address it presents
	for (i = 0; i < 16; i = i + 1) sw(2600 + 4 * i, 4'hF, 32'hC0DE0000 + i);
	@(posedge clk); s_cyc <= 1; s_we <= 0; s_sel <= 4'hF; s_adr <= 2600 >> 2;
	for (i = 0; i < 16; i = i + 1) begin
		@(posedge clk); while (!s_ack) @(posedge clk);
		if (s_q !== 32'hC0DE0000 + i) begin $display("FAIL fill beat %0d: %08x", i, s_q); errors = errors + 1; end
		s_adr <= s_adr + 1;
	end
	s_cyc <= 0;
	// palette 1 and AA, show
	vw(10'h101, 32'h112233);
	vw(10'h1AA, 32'hABCDEF);
	vw(0, 1);
	frames(2);
	chk(1, 0, 24'h000000, "line 1 x 0");
	chk(1, 1, 24'h112233, "line 1 x 1 (pal 1)");
	chk(1, 2, 24'h00cd00, "line 1 x 2 (xterm 2)");
	chk(1, 3, 24'hcdcd00, "line 1 x 3 (xterm 3)");
	chk(1, 4, 24'h000000, "line 1 x 4");
	chk(1, 5, 24'hABCDEF, "line 1 x 5 (byte lane 1)");
	chk(0, 1, 24'h112233, "line 0 x 1");
	chk(0, 0, 24'h000000, "line 0 x 0");
	// YOFF 1: row 0 = line 1
	vw(1, 1);
	frames(2);
	chk(0, 1, 24'h112233, "yoff 1: row 0 x 1");
	chk(0, 5, 24'hABCDEF, "yoff 1: row 0 x 5");
	// YOFF 1023: row 1 = line 0, row 2 = line 1
	vw(1, 1023);
	frames(2);
	chk(1, 1, 24'h112233, "yoff 1023: row 1 x 1");
	chk(2, 5, 24'hABCDEF, "yoff 1023: row 2 x 5");
	// CTRL 0: black; the CPU reset clears CTRL
	vw(1, 0);
	reset <= 1; @(posedge clk); reset <= 0;
	frames(2);
	chk(1, 1, 24'h000000, "after reset: black");
	vw(0, 1);
	if (errors == 0) $display("PASS tb_video (SRAM word / byte writes, reads, 16-beat fill, palette, pixels, YOFF wrap, CTRL)");
	else $display("FAILED: %0d", errors);
	$finish;
end
initial begin #20_000_000; $display("FAIL timeout"); $finish; end
endmodule
