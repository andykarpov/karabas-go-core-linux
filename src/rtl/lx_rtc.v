`timescale 1ns / 1ps
`default_nettype none
/*
 lx_rtc.v

 Ф4: the clock of the board for Linux (the rtc-karabas driver, src/br/linux-patches): the DS1307 registers that
 kg_mcu2 keeps for the core (core.json rtc_mode 1, kg_l2_rtc: rtc_a -> rtc_do a clock later; a write = rtc_cs for a
 clock with rtc_a / rtc_di, sent to the mcu). After mm_blk.v of core-maximite (its clock registers).

 Wishbone slave at 0xf0004000: word i (byte offset 4 i, i = 0..63) = DS1307 register i (bits 7..0): 0 seconds,
 1 minutes, 2 hours, 3 day of the week, 4 date, 5 month, 6 year (BCD, the firmware's format). A read takes 3
 clocks (rtc_a, rtc_do, ack), a write 1.
*/
module lx_rtc (
	input wire clk,

	input wire wb_cyc,
	input wire wb_stb,
	input wire wb_we,
	input wire [7:2] wb_adr,
	input wire [7:0] wb_dat_i,
	output reg [31:0] wb_dat_o = 32'd0,
	output reg wb_ack = 1'b0,

	output reg [7:0] rtc_a = 8'd0,
	output reg [7:0] rtc_di = 8'd0,
	output reg rtc_cs = 1'b0,
	input wire [7:0] rtc_do
);

wire wb_req = wb_cyc & wb_stb & ~wb_ack;
reg [1:0] rd = 2'd0;

always @(posedge clk) begin
	wb_ack <= 1'b0;
	rtc_cs <= 1'b0;
	if (rd != 2'd0) begin
		rd <= rd - 2'd1;
		if (rd == 2'd1) begin
			wb_dat_o <= { 24'd0, rtc_do };
			wb_ack <= 1'b1;
		end
	end else if (wb_req) begin
		rtc_a <= { 2'b00, wb_adr };
		if (wb_we) begin
			rtc_di <= wb_dat_i;
			rtc_cs <= 1'b1;
			wb_ack <= 1'b1;
		end else
			rd <= 2'd2;
	end
end

endmodule
