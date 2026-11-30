`timescale 1ns / 1ps
`default_nettype none
/*
 lx_uart.v

 The console of the Linux SoC: the registers of the LiteX UART (liteuart, CSR data width 32: one
 register per word, the value in bits 7..0), so that OpenSBI (litex-uart) and Linux (drivers/tty/serial/
 liteuart.c, earlycon liteuart) work unchanged. No serial line: the bytes go to and come from port 0 of
 kg_mcu2 (the USB serial of the board).

 Registers (byte offset):
   00 RXTX       R: the first received byte (the fifo is not popped)   W: a byte to send (dropped if TXFULL)
   04 TXFULL     R: the send fifo is full
   08 RXEMPTY    R: nothing received
   0c EV_STATUS  R: bit 0 TX (the send fifo has room), bit 1 RX (a byte waits)
   10 EV_PENDING R: the same (level events)                           W: bit 1 = 1 pops the received byte
   14 EV_ENABLE  RW: bits 1..0
   18 TXEMPTY    R: the send fifo is empty
   1c RXFULL     R: the receive fifo is full
   20 DIV        RW: the bit time in clocks of the serial line (lx_serial, Ф7: the ESP8266); back to DIV0 at reset.
                 Not liteuart: the karabas patch of the liteuart driver writes it in set_termios when the node
                 has a clock-frequency (the console has none: its bytes go to the USB serial, no line)
 irq = EV_PENDING & EV_ENABLE (level, to the PLIC). The LiteX events are edge sources cleared by a write
 of EV_PENDING; the Linux driver only reads EV_PENDING for the irq and pops RX by the write, so level
 events behave the same for it (and need no edge logic).

 Wishbone slave (32 bit, one access at a time): ack one clock after the request.
*/
module lx_uart #(
	parameter AW = 6,                     // fifo depths 2^AW
	parameter [15:0] DIV0 = 16'd651       // 115200 at 75 MHz
) (
	input wire clk,
	input wire reset,

	input wire wb_cyc,
	input wire wb_stb,
	input wire wb_we,
	input wire [5:2] wb_adr,
	input wire [31:0] wb_dat_i,
	output reg [31:0] wb_dat_o = 32'd0,
	output reg wb_ack = 1'b0,
	output wire irq,

	// from the host (kg_mcu2 PORT_OUT, port 0)
	input wire [7:0] in_data,
	input wire in_wr,
	output wire in_ready,

	// to the host (kg_mcu2 PORT_IN, port 0)
	output reg [7:0] out_data = 8'd0,
	output reg out_wr = 1'b0,
	input wire out_full,

	// the serial line (lx_serial): its bit time, the receive fifo 3/4 full (the CTS to the other side)
	output reg [15:0] div = DIV0,
	output wire rx_hi
);

// ---------------------------------------------------------------- fifos

reg [7:0] rx_mem [0:(1<<AW)-1];
reg [7:0] tx_mem [0:(1<<AW)-1];
reg [7:0] rx_q = 8'd0;
reg [AW:0] rx_w = 0, rx_r = 0, tx_w = 0, tx_r = 0;

wire [AW:0] rx_n = rx_w - rx_r;
wire [AW:0] tx_n = tx_w - tx_r;
wire rx_empty = rx_n == 0;
wire rx_full = rx_n[AW];
wire tx_empty = tx_n == 0;
wire tx_full = tx_n[AW];

assign in_ready = ~rx_full;
assign rx_hi = rx_n[AW] | (rx_n[AW-1] & rx_n[AW-2]);

reg [1:0] ev_enable = 2'b00;
wire [1:0] ev_status = { ~rx_empty, ~tx_full };
assign irq = |(ev_status & ev_enable);

wire wb_req = wb_cyc & wb_stb & ~wb_ack;

// the memories by themselves (block RAM for the big fifos): the byte at the read pointer is in rx_q a clock
// later; a read of RXTX comes several clocks after the RXEMPTY read or the pop, so it is current
wire rx_put = in_wr & ~rx_full;
wire tx_put = wb_req & wb_we & (wb_adr == 4'd0) & ~tx_full;
wire tx_get = ~tx_empty & ~out_full & ~out_wr;
always @(posedge clk) begin
	if (rx_put) rx_mem[rx_w[AW-1:0]] <= in_data;
	rx_q <= rx_mem[rx_r[AW-1:0]];
end
always @(posedge clk) begin
	if (tx_put) tx_mem[tx_w[AW-1:0]] <= wb_dat_i[7:0];
	if (tx_get) out_data <= tx_mem[tx_r[AW-1:0]];
end

always @(posedge clk) begin
	wb_ack <= 1'b0;
	out_wr <= 1'b0;

	if (rx_put) rx_w <= rx_w + 1'd1;

	// to the host: one byte per two clocks at most (out_full follows a write one clock later)
	if (tx_get) begin
		out_wr <= 1'b1;
		tx_r <= tx_r + 1'd1;
	end

	if (wb_req) begin
		wb_ack <= 1'b1;
		wb_dat_o <= 32'd0;
		case (wb_adr)
		4'd0: if (wb_we) begin
				if (!tx_full) tx_w <= tx_w + 1'd1;
			end else
				wb_dat_o[7:0] <= rx_empty ? 8'd0 : rx_q;
		4'd1: wb_dat_o[0] <= tx_full;
		4'd2: wb_dat_o[0] <= rx_empty;
		4'd3: wb_dat_o[1:0] <= ev_status;
		4'd4: if (wb_we) begin
				if (wb_dat_i[1] && !rx_empty) rx_r <= rx_r + 1'd1;
			end else
				wb_dat_o[1:0] <= ev_status;
		4'd5: if (wb_we) ev_enable <= wb_dat_i[1:0]; else wb_dat_o[1:0] <= ev_enable;
		4'd6: wb_dat_o[0] <= tx_empty;
		4'd7: wb_dat_o[0] <= rx_full;
		4'd8: if (wb_we) div <= wb_dat_i[15:0]; else wb_dat_o[15:0] <= div;
		default: ;
		endcase
	end

	// reset (the CPU held): drop the unsent output; the input of the host stays queued
	if (reset) begin
		tx_r <= tx_w;
		out_wr <= 1'b0;
		ev_enable <= 2'b00;
		wb_ack <= 1'b0;
		div <= DIV0;
	end
end

endmodule
