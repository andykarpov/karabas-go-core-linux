`timescale 1ns / 1ps
`default_nettype none
/*
 lx_serial.v

 The serial line of the second lx_uart (Ф7: the ESP8266 of the board): 8N1, LSB first, the bit time = div
 clocks of clk (75 MHz: 651 = 115200, 81 = 925926 for 921600, -0.5 %). No flow control of its own: the CTS
 to the ESP comes from the fill of the receive fifo (lx_uart rx_hi).

 Transmit: tx_wr loads a byte while !tx_busy (tx_busy follows tx_wr one clock later, as lx_uart expects of
 out_full). Receive: rxd through two flip-flops, a start bit is a low still low at half a bit, then the 8
 bits in the middle of their bit times; a byte with a bad stop bit is dropped (rx_err pulses).
*/
module lx_serial (
	input wire clk,
	input wire [15:0] div,

	input wire [7:0] tx_data,
	input wire tx_wr,
	output wire tx_busy,
	output reg txd = 1'b1,

	input wire rxd,
	output reg [7:0] rx_data = 8'd0,
	output reg rx_wr = 1'b0,
	output reg rx_err = 1'b0
);

// ---------------------------------------------------------------- transmit

reg [8:0] t_sh = 9'h1ff;        // the data bits and the stop bit, shifted out after the start bit
reg [3:0] t_n = 4'd0;           // bits left, 0 = idle
reg [15:0] t_cnt = 16'd0;
assign tx_busy = t_n != 4'd0;

always @(posedge clk) begin
	if (t_n == 4'd0) begin
		if (tx_wr) begin
			t_sh <= { 1'b1, tx_data };
			txd <= 1'b0;                                     // start bit
			t_n <= 4'd10;
			t_cnt <= div - 1'd1;
		end
	end else if (t_cnt != 16'd0)
		t_cnt <= t_cnt - 1'd1;
	else begin
		t_cnt <= div - 1'd1;
		t_n <= t_n - 1'd1;
		if (t_n != 4'd1) begin
			txd <= t_sh[0];
			t_sh <= { 1'b1, t_sh[8:1] };
		end else
			txd <= 1'b1;                                     // after the stop bit: idle
	end
end

// ---------------------------------------------------------------- receive

(* ASYNC_REG = "TRUE" *) reg [1:0] r_sync = 2'b11;
wire r_in = r_sync[1];
reg [3:0] r_n = 4'd0;           // 0 idle, 10 start bit, 9..2 data, 1 stop bit
reg [15:0] r_cnt = 16'd0;
reg [7:0] r_sh = 8'd0;

always @(posedge clk) begin
	r_sync <= { r_sync[0], rxd };
	rx_wr <= 1'b0;
	rx_err <= 1'b0;
	if (r_n == 4'd0) begin
		if (!r_in) begin
			r_n <= 4'd10;
			r_cnt <= { 1'b0, div[15:1] } - 1'd1;            // to the middle of the start bit
		end
	end else if (r_cnt != 16'd0)
		r_cnt <= r_cnt - 1'd1;
	else begin
		r_cnt <= div - 1'd1;
		r_n <= r_n - 1'd1;
		case (r_n)
		4'd10: if (r_in) r_n <= 4'd0;                         // a glitch, not a start bit
		4'd1: begin
				if (r_in) begin rx_data <= r_sh; rx_wr <= 1'b1; end
				else rx_err <= 1'b1;
			end
		default: r_sh <= { r_in, r_sh[7:1] };
		endcase
	end
end

endmodule
