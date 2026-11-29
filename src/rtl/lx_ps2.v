`timescale 1ns / 1ps
`default_nettype none
/*
 lx_ps2.v

 Ф2: the keyboard of the Linux SoC: the registers of the Altera University Program PS/2 core
 (drivers/input/serio/altera_ps2.c, DT "altr,ps2-1.0"), so that serio + atkbd take it unchanged. No PS/2 wire:
 the set 2 bytes come from kg_mcu2 (PS2_CODE, PS2_KIND 0: the firmware turns the USB keyboard into them), and
 the commands atkbd sends to the keyboard are answered here as a keyboard would (there is none to send them to).

 Registers (byte offset, 32 bit):
   00 DATA     R: { RAVAIL[15:0] (bytes waiting, this one included), RVALID (bit 15), 7'd0, the byte } and the byte
                  is taken; 0 when nothing waits (the driver reads until bits 31..16 are 0)
               W: a command byte to the keyboard (bits 7..0)
   04 CONTROL  RW: bit 0 RE (the receive interrupt enable); R bit 8 RI = RE and a byte waiting
 irq = RE and a byte waiting (level, to the PLIC).

 Answers (bytes into the receive fifo, after the keys already in it):
   FF reset: FA AA    F2 get id: FA AB 83    EE echo: EE    ED / F3 (with an argument): FA, FA for the argument
   F0 scancode set: FA, then for the argument: FA, and 02 more if it was 00 (the query)    anything else: FA
*/
module lx_ps2 #(
	parameter AW = 6
) (
	input wire clk,
	input wire reset,

	input wire wb_cyc,
	input wire wb_stb,
	input wire wb_we,
	input wire [2:2] wb_adr,
	input wire [7:0] wb_dat_i,
	output reg [31:0] wb_dat_o = 32'd0,
	output reg wb_ack = 1'b0,
	output wire irq,

	input wire [7:0] kbd_code,
	input wire kbd_wr
);

reg [7:0] mem [0:(1<<AW)-1];
reg [AW:0] w = 0, r = 0;
wire [AW:0] n = w - r;
wire empty = n == 0;
wire full = n[AW];

reg re = 1'b0;
assign irq = re & ~empty;

// the answers: up to 3 bytes queued here, pushed one per clock when no key byte arrives at that clock
reg [23:0] ans = 24'd0;
reg [1:0] ans_n = 2'd0;
reg [1:0] arg = 2'd0;                     // 1: the next byte is an argument (ED / F3), 2: of F0

wire wb_req = wb_cyc & wb_stb & ~wb_ack;

always @(posedge clk) begin
	wb_ack <= 1'b0;

	if (kbd_wr && !full) begin
		mem[w[AW-1:0]] <= kbd_code;
		w <= w + 1'd1;
	end else if (ans_n != 2'd0 && !full) begin
		mem[w[AW-1:0]] <= ans[23:16];
		w <= w + 1'd1;
		ans <= { ans[15:0], 8'd0 };
		ans_n <= ans_n - 2'd1;
	end

	if (wb_req) begin
		wb_ack <= 1'b1;
		wb_dat_o <= 32'd0;
		if (!wb_adr[2]) begin
			if (wb_we) begin
				if (arg == 2'd1) begin
					ans <= { 8'hFA, 16'd0 }; ans_n <= 2'd1; arg <= 2'd0;
				end else if (arg == 2'd2) begin
					if (wb_dat_i == 8'h00) begin ans <= { 8'hFA, 8'h02, 8'd0 }; ans_n <= 2'd2; end
					else begin ans <= { 8'hFA, 16'd0 }; ans_n <= 2'd1; end
					arg <= 2'd0;
				end else case (wb_dat_i)
					8'hFF: begin ans <= { 8'hFA, 8'hAA, 8'd0 }; ans_n <= 2'd2; end
					8'hF2: begin ans <= { 8'hFA, 8'hAB, 8'h83 }; ans_n <= 2'd3; end
					8'hEE: begin ans <= { 8'hEE, 16'd0 }; ans_n <= 2'd1; end
					8'hED, 8'hF3: begin ans <= { 8'hFA, 16'd0 }; ans_n <= 2'd1; arg <= 2'd1; end
					8'hF0: begin ans <= { 8'hFA, 16'd0 }; ans_n <= 2'd1; arg <= 2'd2; end
					default: begin ans <= { 8'hFA, 16'd0 }; ans_n <= 2'd1; end
				endcase
			end else if (!empty) begin
				wb_dat_o <= { {(15-AW){1'b0}}, n, 1'b1, 7'd0, mem[r[AW-1:0]] };
				r <= r + 1'd1;
			end
		end else begin
			if (wb_we) re <= wb_dat_i[0];
			else wb_dat_o <= { 23'd0, re & ~empty, 7'd0, re };
		end
	end

	if (reset) begin
		re <= 1'b0;
		ans_n <= 2'd0;
		arg <= 2'd0;
		r <= w;
		wb_ack <= 1'b0;
	end
end

endmodule
