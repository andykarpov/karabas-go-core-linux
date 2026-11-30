`timescale 1ns / 1ps
`default_nettype none
/*
 lx_blk.v

 Ф3: the disk of the Linux SoC (the kgblk driver, src/br/linux-patches): an image file on the SD card in slot 1 of
 the file mounter of kg_mcu2 (kg_l2_img; the OSD item Disk, /linux/root.img). After mm_blk.v of core-maximite.
 The CPU moves the sectors through a buffer of 512 bytes, one request at a time.

 Wishbone slave, 4 KB window at 0xf0003000 (word registers; ack one clock after the request, two for the buffer):
   000 RW LBA
   004 W  CMD: bit 0 read (the sector into the buffer), bit 1 write (the buffer to the sector); taken when not busy
   008 R  STAT: bit 0 busy, bit 1 the last request failed, bit 2 done (set at the end of a request, cleared by a
          read of STAT or by CMD)
   00c R  SIZE: the sectors of the image (0 = none mounted)
   010 R  MOUNTS: bits 7..0 a count of the mounts, bit 8 write protected
   014 RW IRQ_EN: bit 0 the interrupt on done
   800..9ff the sector buffer (word i = bytes 4i..4i+3, little endian)
 irq = IRQ_EN and done (level, PLIC source 3).
*/
module lx_blk (
	input wire clk,
	input wire reset,                     // the CPU held

	input wire wb_cyc,
	input wire wb_stb,
	input wire wb_we,
	input wire [3:0] wb_sel,
	input wire [11:2] wb_adr,
	input wire [31:0] wb_dat_i,
	output reg [31:0] wb_dat_o = 32'd0,
	output reg wb_ack = 1'b0,
	output wire irq,

	// kg_mcu2 IMG, slot 1
	input wire sdc_img_mounted,
	input wire [63:0] sdc_img_size,
	input wire img_wp,
	output reg sdc_rd = 1'b0,
	output reg sdc_wr = 1'b0,
	output reg [31:0] sdc_sector = 32'd0,
	input wire sdc_busy,
	input wire sdc_done,
	input wire sdc_error,
	input wire sdc_byte_in_strobe,
	input wire [8:0] sdc_byte_addr,
	input wire [7:0] sdc_byte_in_data,
	output wire [7:0] sdc_byte_out_data   // 2 clocks after sdc_byte_addr (IMG_OUT_LATENCY 2)
);

reg busy = 1'b0, err = 1'b0, taken = 1'b0, done = 1'b0, irq_en = 1'b0;
reg [31:0] size = 32'd0;
reg [7:0] cnt = 8'd0;
assign irq = irq_en & done;

wire buf_sel = wb_adr[11];                // 0x800..0xfff (the buffer repeats above 0x9ff)
wire wb_req = wb_cyc & wb_stb & ~wb_ack;
reg buf_rd = 1'b0;                        // a buffer read: the word comes a clock later
wire [31:0] buf_q;

always @(posedge clk) begin
	wb_ack <= 1'b0;
	buf_rd <= 1'b0;

	if (sdc_img_mounted) begin size <= sdc_img_size[40:9]; cnt <= cnt + 8'd1; end
	// a request: rd / wr held until kg_l2_img takes it (busy up), the end with done
	if (busy && sdc_busy && !taken) begin taken <= 1'b1; sdc_rd <= 1'b0; sdc_wr <= 1'b0; end
	if (busy && taken && sdc_done) begin busy <= 1'b0; err <= sdc_error; done <= 1'b1; end

	if (buf_rd) begin
		wb_ack <= 1'b1;
		wb_dat_o <= buf_q;
	end else if (wb_req && buf_sel) begin
		if (wb_we) wb_ack <= 1'b1; else buf_rd <= 1'b1;
	end else if (wb_req) begin
		wb_ack <= 1'b1;
		wb_dat_o <= 32'd0;
		case (wb_adr[4:2])
		3'd0: if (wb_we) sdc_sector <= wb_dat_i; else wb_dat_o <= sdc_sector;
		3'd1: if (wb_we && !busy && wb_dat_i[1:0] != 2'b00) begin
				busy <= 1'b1;
				taken <= 1'b0;
				done <= 1'b0;
				sdc_rd <= wb_dat_i[0];
				sdc_wr <= ~wb_dat_i[0];
			end
		3'd2: if (!wb_we) begin wb_dat_o <= { 29'd0, done, err, busy }; done <= 1'b0; end
		3'd3: wb_dat_o <= size;
		3'd4: wb_dat_o <= { 23'd0, img_wp, cnt };
		3'd5: if (wb_we) irq_en <= wb_dat_i[0]; else wb_dat_o <= { 31'd0, irq_en };
		default: ;
		endcase
	end

	if (reset) begin
		irq_en <= 1'b0;
		done <= 1'b0;
		wb_ack <= 1'b0;
		buf_rd <= 1'b0;
	end
end

// the sector buffer: port a the CPU (words), port b kg_l2_img (a byte lane of a word)
wire [31:0] q_b;
reg [1:0] lane = 2'd0;
always @(posedge clk) lane <= sdc_byte_addr[1:0];
kg_tdpram #(.DW(32), .AW(7), .WE_W(4)) sbuf (
	.clka(clk), .ena(1'b1), .wea((wb_req && buf_sel && wb_we && !buf_rd) ? wb_sel : 4'b0000), .addra(wb_adr[8:2]),
	.dina(wb_dat_i), .douta(buf_q),
	.clkb(clk), .enb(1'b1), .web(sdc_byte_in_strobe ? 4'b0001 << sdc_byte_addr[1:0] : 4'b0000),
	.addrb(sdc_byte_addr[8:2]), .dinb({4{sdc_byte_in_data}}), .doutb(q_b));
// doutb a clock after the address, the lane of that address: 2 clocks from sdc_byte_addr to the byte
assign sdc_byte_out_data = lane == 2'd0 ? q_b[7:0] : lane == 2'd1 ? q_b[15:8] : lane == 2'd2 ? q_b[23:16] : q_b[31:24];

endmodule
