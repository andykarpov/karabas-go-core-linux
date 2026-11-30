`timescale 1ns / 1ps
`default_nettype none
/*
 lx_sram.v

 Ф8: the SRAM of the board (two 2M x 8 chips = one 2M x 16, 10 ns, asynchronous; MD[7:0] / MWR_N[0] / MRD_N[0]
 the low byte) as the frame of the screen, at the CPU clock (clk, 75 MHz). After mm_sram.v of core-maximite
 (the pin timing, the video port), without its DMA and its line fills:

 - CPU, a Wishbone slave: every beat on its own at the address the bus presents (a line fill of the cluster
   is 16 beats of incrementing addresses, as lx_fb / lx_sdram take it): a read of a word = its two halfwords
   (2 clocks each), acked a clock after the second; a write = the halfword(s) of the lanes in wb_sel (3 clocks
   each), acked after the last. Byte address 4w + b = halfword 2w + b[1], its byte b[0] (0 = MD[7:0]): the
   little-endian bytes of a word land in address order, a byte of the frame is a pixel.
 - video: vid_req (a pulse) asks vid_len halfwords from halfword address vid_adr; they come out as vid_we /
   vid_wa (0..vid_len-1) / vid_wd. Served VID_CHUNK halfwords at a time, alternating with CPU beats, so the
   CPU waits a little only. vid_busy until done.

 Read: a halfword in two clocks (26.7 ns at 75 MHz): MA from an IOB flip-flop, held two clocks, MD into an IOB
 flip-flop at the end of the second (clock to pad + 10 ns + pad to flip-flop: TS_SRAM_OUT / TS_SRAM_IN of the
 ucf). Write: a halfword in three clocks: MA and MD out with /OE off, /WE of the lanes low, /WE high (address
 and data held a clock around /WE).
*/
module lx_sram #(
	parameter [5:0] VID_CHUNK = 6'd32
) (
	input wire clk,

	// CPU (byte address inside the 4 MB)
	input wire wb_cyc,
	input wire wb_stb,
	input wire wb_we,
	input wire [3:0] wb_sel,
	input wire [21:2] wb_adr,
	input wire [31:0] wb_dat_i,
	output reg [31:0] wb_dat_o = 32'd0,
	output reg wb_ack = 1'b0,

	// video
	input wire vid_req,
	input wire [20:0] vid_adr,
	input wire [8:0] vid_len,
	output reg vid_we = 1'b0,
	output reg [8:0] vid_wa = 9'd0,
	output reg [15:0] vid_wd = 16'd0,
	output wire vid_busy,

	// pins (the top makes the tristate of MD)
	output wire [20:0] MA,
	input wire [15:0] MD_I,
	output wire [15:0] MD_O,
	output wire [15:0] MD_OE_N,
	output wire [1:0] MWR_N,
	output wire [1:0] MRD_N
);

(* IOB = "TRUE" *) reg [20:0] ma_r = 21'd0;
(* IOB = "TRUE" *) reg [1:0] mwr_r = 2'b11;
(* IOB = "TRUE" *) reg [1:0] mrd_r = 2'b00;
(* IOB = "TRUE" *) reg [15:0] md_out = 16'd0;
(* IOB = "TRUE", equivalent_register_removal = "no" *) reg [15:0] md_oe_n = 16'hFFFF;
(* IOB = "TRUE" *) reg [15:0] md_in = 16'd0;

assign MA = ma_r;
assign MWR_N = mwr_r;
assign MRD_N = mrd_r;
assign MD_O = md_out;
assign MD_OE_N = md_oe_n;

localparam [2:0] S_IDLE = 3'd0, S_RD = 3'd1, S_W1 = 3'd2, S_W2 = 3'd3, S_W3 = 3'd4, S_VID = 3'd5;

reg [2:0] st = S_IDLE;
wire wb_req = wb_cyc & wb_stb & ~wb_ack;
reg [21:2] q_adr = 20'd0;
reg [31:0] q_dat = 32'd0;
reg [3:0] q_sel = 4'd0;
reg q_hi = 1'b0;                  // write: the halfword being written
reg [1:0] rd_n = 2'd0;            // read: halfwords done
reg ph = 1'b0;                    // read: the second clock of a halfword
reg [15:0] lo_half = 16'd0;

reg vid_pend = 1'b0;
reg [20:0] v_adr = 21'd0;
reg [8:0] v_left = 9'd0;
reg [8:0] v_n = 9'd0;
reg [5:0] v_run = 6'd0;
reg v_ph = 1'b0;
reg cpu_last = 1'b0;              // the last transaction was the CPU's: video next if pending
assign vid_busy = vid_pend;

always @(posedge clk) begin
	wb_ack <= 1'b0;
	vid_we <= 1'b0;
	md_in <= MD_I;
	if (vid_req && !vid_pend && vid_len != 9'd0) begin
		vid_pend <= 1'b1;
		v_adr <= vid_adr;
		v_left <= vid_len;
		v_n <= 9'd0;
	end

	case (st)
	S_IDLE: begin
		md_oe_n <= 16'hFFFF;
		mrd_r <= 2'b00;
		if (vid_pend && (cpu_last || !wb_req)) begin
			cpu_last <= 1'b0;
			ma_r <= v_adr;
			v_ph <= 1'b0;
			v_run <= VID_CHUNK;
			st <= S_VID;
		end else if (wb_req) begin
			cpu_last <= 1'b1;
			q_adr <= wb_adr;
			q_dat <= wb_dat_i;
			q_sel <= wb_sel;
			if (wb_we) begin
				if (wb_sel[1:0] != 2'b00) begin
					q_hi <= 1'b0;
					ma_r <= { wb_adr[21:2], 1'b0 };
					md_out <= wb_dat_i[15:0];
				end else begin
					q_hi <= 1'b1;
					ma_r <= { wb_adr[21:2], 1'b1 };
					md_out <= wb_dat_i[31:16];
				end
				md_oe_n <= 16'h0000;
				mrd_r <= 2'b11;
				st <= S_W1;
			end else begin
				ma_r <= { wb_adr[21:2], 1'b0 };
				rd_n <= 2'd0;
				ph <= 1'b0;
				st <= S_RD;
			end
		end
	end

	// a halfword every two clocks: the address of halfword rd_n is out (ph 0, 1); md_in takes it at the end of
	// ph 1 and is used a clock later (ph 0 of the next one)
	S_RD: begin
		ph <= ~ph;
		if (ph) begin
			rd_n <= rd_n + 2'd1;
			if (rd_n == 2'd0) ma_r <= { q_adr, 1'b1 };
		end
		if (!ph && rd_n == 2'd1) lo_half <= md_in;
		if (!ph && rd_n == 2'd2) begin
			wb_dat_o <= { md_in, lo_half };
			wb_ack <= 1'b1;
			st <= S_IDLE;
		end
	end

	S_W1: begin
		mwr_r <= q_hi ? ~q_sel[3:2] : ~q_sel[1:0];
		st <= S_W2;
	end
	S_W2: begin
		mwr_r <= 2'b11;
		st <= S_W3;
	end
	S_W3: begin
		// the address and data held a clock after /WE; then the high half if it has lanes
		if (!q_hi && q_sel[3:2] != 2'b00) begin
			q_hi <= 1'b1;
			ma_r <= { q_adr, 1'b1 };
			md_out <= q_dat[31:16];
			st <= S_W1;
		end else begin
			wb_ack <= 1'b1;
			md_oe_n <= 16'hFFFF;
			mrd_r <= 2'b00;
			st <= S_IDLE;
		end
	end

	// video: a halfword every two clocks, as S_RD
	S_VID: begin
		v_ph <= ~v_ph;
		if (v_ph) begin
			v_adr <= v_adr + 21'd1;
			v_left <= v_left - 9'd1;
			v_run <= v_run - 6'd1;
			ma_r <= v_adr + 21'd1;
		end
		if (!v_ph && v_run != VID_CHUNK) begin
			vid_we <= 1'b1;
			vid_wa <= v_n;
			vid_wd <= md_in;
			v_n <= v_n + 9'd1;
			if (v_left == 9'd0) vid_pend <= 1'b0;
			if (v_left == 9'd0 || v_run == 6'd0) st <= S_IDLE;
		end
	end
	default: st <= S_IDLE;
	endcase
end

endmodule
