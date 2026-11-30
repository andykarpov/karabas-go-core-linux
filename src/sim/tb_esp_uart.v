`timescale 1ns / 1ps
`default_nettype none
// Ф7: lx_uart (AW 11) + lx_serial with txd looped to rxd. The CPU side by wishbone: DIV, bytes out and back
// in the order sent, RXEMPTY / pop, the irq, rx_hi (CTS) at 3/4 of the receive fifo, a glitch is no byte.
//   iverilog -o /tmp/tb_esp tb_esp_uart.v ../rtl/lx_uart.v ../rtl/lx_serial.v && vvp /tmp/tb_esp
module tb;
reg clk = 0;
always #6.667 clk = ~clk;                       // 75 MHz
reg reset = 1;
reg cyc = 0, we = 0;
reg [3:0] adr = 0;
reg [31:0] dat = 0;
wire [31:0] q;
wire ack, irq;
wire [7:0] tx_data, rx_data;
wire tx_wr, tx_busy, rx_wr, rx_hi, rx_err, txd;
wire [15:0] div;
reg glitch = 0;
wire rxd = txd & ~glitch;
integer errors = 0;

lx_uart #(.AW(11)) u (
	.clk(clk), .reset(reset), .wb_cyc(cyc), .wb_stb(cyc), .wb_we(we), .wb_adr(adr), .wb_dat_i(dat),
	.wb_dat_o(q), .wb_ack(ack), .irq(irq),
	.in_data(rx_data), .in_wr(rx_wr), .in_ready(), .out_data(tx_data), .out_wr(tx_wr), .out_full(tx_busy),
	.div(div), .rx_hi(rx_hi)
);
lx_serial s (
	.clk(clk), .div(div), .tx_data(tx_data), .tx_wr(tx_wr), .tx_busy(tx_busy), .txd(txd),
	.rxd(rxd), .rx_data(rx_data), .rx_wr(rx_wr), .rx_err(rx_err)
);

task wb(input w, input [3:0] a, input [31:0] d, output [31:0] r);
	begin
		@(posedge clk); cyc <= 1; we <= w; adr <= a; dat <= d;
		@(posedge clk); while (!ack) @(posedge clk);
		r = q; cyc <= 0; we <= 0;
		repeat (2) @(posedge clk);
	end
endtask

reg [31:0] r;
integer i, n;
initial begin
	repeat (4) @(posedge clk); reset <= 0;
	wb(0, 8, 0, r); if (r != 651) begin $display("FAIL DIV reset value %0d", r); errors = errors + 1; end
	wb(1, 8, 81, r); wb(0, 8, 0, r); if (r != 81) begin $display("FAIL DIV %0d", r); errors = errors + 1; end
	wb(1, 5, 2, r);                                         // EV_ENABLE RX
	// 300 bytes out, all back in order
	for (i = 0; i < 300; i = i + 1) begin
		wb(0, 1, 0, r); while (r[0]) wb(0, 1, 0, r);         // TXFULL
		wb(1, 0, (i * 37 + 5) & 255, r);
	end
	wb(0, 6, 0, r); while (!r[0]) wb(0, 6, 0, r);           // TXEMPTY
	wait (!tx_busy); repeat (2000) @(posedge clk);
	if (!irq) begin $display("FAIL no irq with bytes in"); errors = errors + 1; end
	n = 0;
	wb(0, 2, 0, r);
	while (!r[0]) begin
		wb(0, 0, 0, r);
		if (r[7:0] != ((n * 37 + 5) & 255)) begin $display("FAIL byte %0d: %02x", n, r[7:0]); errors = errors + 1; end
		n = n + 1;
		wb(1, 4, 2, r);                                    // pop
		wb(0, 2, 0, r);
	end
	if (n != 300) begin $display("FAIL got %0d of 300", n); errors = errors + 1; end
	if (irq) begin $display("FAIL irq while empty"); errors = errors + 1; end
	// a 1/4-bit low glitch on the line: no byte
	repeat (100) @(posedge clk); glitch <= 1; repeat (20) @(posedge clk); glitch <= 0; repeat (2000) @(posedge clk);
	wb(0, 2, 0, r); if (!r[0]) begin $display("FAIL a glitch made a byte"); errors = errors + 1; end
	// fill the receive fifo: rx_hi from 1536 bytes on
	for (i = 0; i < 1600; i = i + 1) begin
		wb(0, 1, 0, r); while (r[0]) wb(0, 1, 0, r);
		wb(1, 0, i & 255, r);
		if (i == 1400) begin
			wb(0, 6, 0, r); while (!r[0]) wb(0, 6, 0, r);
			wait (!tx_busy); repeat (2000) @(posedge clk);
			if (rx_hi) begin $display("FAIL rx_hi at 1401"); errors = errors + 1; end
		end
	end
	wb(0, 6, 0, r); while (!r[0]) wb(0, 6, 0, r);
	wait (!tx_busy); repeat (2000) @(posedge clk);
	if (!rx_hi) begin $display("FAIL no rx_hi at 1600"); errors = errors + 1; end
	// reset: DIV back to 651
	reset <= 1; repeat (3) @(posedge clk); reset <= 0;
	wb(0, 8, 0, r); if (r != 651) begin $display("FAIL DIV after reset %0d", r); errors = errors + 1; end
	if (errors == 0) $display("PASS tb_esp_uart (300 bytes looped at div 81, glitch, rx_hi, DIV reset)");
	else $display("FAILED: %0d", errors);
	$finish;
end
initial begin #200_000_000; $display("FAIL timeout"); $finish; end
endmodule
