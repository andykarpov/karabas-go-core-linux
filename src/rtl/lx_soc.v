`timescale 1ns / 1ps
`default_nettype none
/*
 lx_soc.v

 The Linux machine without the board glue (docs/PLAN.md Ф1): the VexRiscv-SMP cluster of LiteX (one rv32ima
 core with the Sv32 MMU, CLINT and PLIC inside, all memory through its one Wishbone bus), the SDRAM
 (lx_sdram), the console (lx_uart), the loader. One clock (clk, 75 MHz).

 Memory map = the one of LiteX / linux-on-litex-vexriscv (OpenSBI litex/vexriscv has the addresses built in):
   0x40000000 SDRAM 32 MB (cached: the cluster treats addresses with bit 31 set as IO)
     0x40000000 Image (the FL item, kind 2 slot 0: /linux/linux.img, initramfs built in)
     0x40ef0000 the DTB      (a ROM of the .kg, kind 0, address 0xef0000)
     0x40f00000 OpenSBI      (a ROM of the .kg, kind 0, address 0xf00000) = the reset vector of the cluster
   0x50000000 the SRAM of the board, 4 MB (lx_sram, Ф8): the frame of the screen, 640 x 1024 x 8 bits (kgfb driver)
   0xf0001000 UART (lx_uart, liteuart registers)
   0xf0002000 keyboard (lx_ps2, altera_ps2 registers, Ф2); PLIC source 2
   0xf0004000 clock (lx_rtc, Ф4: the DS1307 registers of kg_mcu2, rtc-karabas driver)
   0xf0003000 disk (lx_blk, Ф3: the image in slot 1 of the file mounter, kgblk driver); PLIC source 3
   0xf0006000 video (lx_video, Ф8: CTRL, YOFF, the palette)
   0xf0005000 UART of the ESP8266 (Ф7: lx_uart + lx_serial on the pins, fifos 2 KB, DIV at 0x20); PLIC source 4
   0xf0010000 CLINT (64 KB, in the cluster)
   0xf0c00000 PLIC (4 MB, in the cluster); source 1 = the UART
   anything else: acked, reads 0 (no bus hang)

 Loader (kg_mcu2 LD_*): a byte per SDRAM write (byte select), ld_ready low while one is pending; kind 0
 (the ROMs of the .kg) to the SDRAM offset LD_ADDR, kind 2 slot 0 (the kernel) to 0 + LD_ADDR. The CPU is
 held in reset while anything loads, until the SDRAM is up and until the kernel has been loaded once.
*/
module lx_soc #(
	parameter SDRAM_INIT_CLOCKS = 15'd16000
) (
	input wire clk,
	input wire reset,                     // the whole machine (PLL, the Reset item)

	// loader (kg_mcu2)
	input wire [1:0] ld_kind,
	input wire [7:0] ld_slot,
	input wire ld_active,
	input wire [31:0] ld_addr,
	input wire [7:0] ld_data,
	input wire ld_wr,
	output wire ld_ready,

	// console (port 0 of kg_mcu2)
	input wire [7:0] con_in_data,
	input wire con_in_wr,
	output wire con_in_ready,
	output wire [7:0] con_out_data,
	output wire con_out_wr,
	input wire con_out_full,

	// the ESP8266 serial line (UART_RX in, UART_TX out, UART_CTS out: 1 = stop sending)
	input wire esp_rxd,
	output wire esp_txd,
	output wire esp_cts,

	// keyboard (kg_mcu2 PS/2 set 2 bytes)
	input wire [7:0] kbd_code,
	input wire kbd_wr,

	// the disk (kg_mcu2 IMG, slot 1)
	input wire sdc_img_mounted,
	input wire [63:0] sdc_img_size,
	input wire img_wp,
	output wire sdc_rd,
	output wire sdc_wr,
	output wire [31:0] sdc_sector,
	input wire sdc_busy,
	input wire sdc_done,
	input wire sdc_error,
	input wire sdc_byte_in_strobe,
	input wire [8:0] sdc_byte_addr,
	input wire [7:0] sdc_byte_in_data,
	output wire [7:0] sdc_byte_out_data,

	// the clock (kg_mcu2 RTC, DS1307 registers)
	output wire [7:0] rtc_a,
	output wire [7:0] rtc_di,
	output wire rtc_cs,
	input wire [7:0] rtc_do,

	// the video (clk_pix): 640 x 480 of the frame in the SRAM, syncs high active
	input wire clk_pix,
	output wire [23:0] vid_rgb,
	output wire vid_hs,
	output wire vid_vs,
	output wire vid_de,

	// SRAM pins (the tristate of MD in the top)
	output wire [20:0] sram_a,
	input wire [15:0] sram_d_i,
	output wire [15:0] sram_d_o,
	output wire [15:0] sram_d_oe_n,
	output wire [1:0] sram_we_n,
	output wire [1:0] sram_oe_n,

	// state
	output wire cpu_run,
	output wire kernel_loaded,

	// SDRAM pins (the tristate in the top)
	output wire [12:0] sdr_a,
	output wire [1:0] sdr_ba,
	input wire [15:0] sdr_dq_i,
	output wire [15:0] sdr_dq_o,
	output wire [15:0] sdr_dq_oe_n,
	output wire [1:0] sdr_dqm,
	output wire sdr_ras_n,
	output wire sdr_cas_n,
	output wire sdr_we_n
);

// ------------------------------------------------------------------ reset / loader

wire sdram_ready;
reg kernel_ok = 1'b0;
reg cpu_reset = 1'b1;
assign cpu_run = ~cpu_reset;
assign kernel_loaded = kernel_ok;

wire ld_kernel = ld_kind == 2'd2 && ld_slot == 8'd0;
reg ld_kernel_seen = 1'b0;

always @(posedge clk) begin
	cpu_reset <= reset | ld_active | ~sdram_ready | ~kernel_ok;
	// the kernel counts as loaded at the end of a kind 2 slot 0 load
	if (ld_active && ld_kernel) ld_kernel_seen <= 1'b1;
	if (!ld_active && ld_kernel_seen) begin
		ld_kernel_seen <= 1'b0;
		kernel_ok <= 1'b1;
	end
end

reg ld_pend = 1'b0;
reg [24:0] ld_a = 25'd0;
reg [7:0] ld_d = 8'd0;
assign ld_ready = ~ld_pend;

// ------------------------------------------------------------------ the cluster

wire p_cyc, p_stb, p_we;
wire [29:0] p_adr;
wire [31:0] p_dat_o;
wire [3:0] p_sel;
wire [2:0] p_cti;
reg [31:0] p_dat_i;
reg p_ack;

wire c_ack, pl_ack;
wire [31:0] c_dat, pl_dat;
wire uart_irq, ps2_irq, blk_irq, esp_irq;

// byte address = { p_adr, 2'b00 }
wire s_sd = p_adr[29:23] == 7'b0100000;             // 0x40000000..0x41ffffff
wire s_fb = p_adr[29:20] == (32'h50000000 >> 22);    // 0x50000000..0x503fffff (the SRAM)
wire s_uart = p_adr[29:6] == (32'hf0001000 >> 8);    // 0xf0001000..0xf00010ff
wire s_ps2 = p_adr[29:6] == (32'hf0002000 >> 8);     // 0xf0002000..0xf00020ff
wire s_blk = p_adr[29:10] == (32'hf0003000 >> 12);   // 0xf0003000..0xf0003fff
wire s_rtc = p_adr[29:6] == (32'hf0004000 >> 8);     // 0xf0004000..0xf00040ff
wire s_esp = p_adr[29:6] == (32'hf0005000 >> 8);     // 0xf0005000..0xf00050ff
wire s_vid = p_adr[29:10] == (32'hf0006000 >> 12);   // 0xf0006000..0xf0006fff
wire s_clint = p_adr[29:14] == (32'hf0010000 >> 16); // 0xf0010000..0xf001ffff
wire s_plic = p_adr[29:20] == (32'hf0c00000 >> 22);  // 0xf0c00000..0xf0ffffff
wire p_req = p_cyc & p_stb;

VexRiscvLitexSmpCluster_R0x40f00000Cc1_Iw32Is8192Iy2_Dw32Ds8192Dy2_ITs4DTs4_Ood_Wm_Hb1 cpu (
	.debugCd_external_clk(clk),
	.debugCd_external_reset(cpu_reset),
	.interrupts({ 27'd0, esp_irq, blk_irq, ps2_irq, uart_irq, 1'b0 }),
	.debugPort_tdi(1'b0), .debugPort_enable(1'b0), .debugPort_capture(1'b0), .debugPort_shift(1'b0),
	.debugPort_update(1'b0), .debugPort_reset(1'b0), .debugPort_tdo(), .jtag_clk(1'b0),
	.clintWishbone_CYC(p_cyc & s_clint), .clintWishbone_STB(p_stb & s_clint), .clintWishbone_ACK(c_ack),
	.clintWishbone_WE(p_we), .clintWishbone_ADR(p_adr[13:0]), .clintWishbone_DAT_MISO(c_dat),
	.clintWishbone_DAT_MOSI(p_dat_o),
	.plicWishbone_CYC(p_cyc & s_plic), .plicWishbone_STB(p_stb & s_plic), .plicWishbone_ACK(pl_ack),
	.plicWishbone_WE(p_we), .plicWishbone_ADR(p_adr[19:0]), .plicWishbone_DAT_MISO(pl_dat),
	.plicWishbone_DAT_MOSI(p_dat_o),
	.peripheral_CYC(p_cyc), .peripheral_STB(p_stb), .peripheral_ACK(p_ack), .peripheral_WE(p_we),
	.peripheral_ADR(p_adr), .peripheral_DAT_MISO(p_dat_i), .peripheral_DAT_MOSI(p_dat_o),
	.peripheral_SEL(p_sel), .peripheral_ERR(1'b0), .peripheral_CTI(p_cti), .peripheral_BTE()
);

// ------------------------------------------------------------------ SDRAM and its owner

localparam O_NONE = 2'd0, O_CPU = 2'd1, O_LD = 2'd2;
reg [1:0] own = O_NONE;
wire sd_ack;
wire [31:0] sd_dat;
reg sd_cyc, sd_we;
reg [3:0] sd_sel;
reg [24:2] sd_adr;
reg [2:0] sd_cti;
reg [31:0] sd_wdat;

always @(*) begin
	sd_cyc = 1'b0; sd_we = 1'b0; sd_sel = 4'hF; sd_adr = 23'd0; sd_cti = 3'd0; sd_wdat = 32'd0;
	case (own)
	O_CPU: begin sd_cyc = p_req & s_sd; sd_we = p_we; sd_sel = p_sel; sd_adr = p_adr[22:0]; sd_cti = p_cti; sd_wdat = p_dat_o; end
	O_LD: begin sd_cyc = ld_pend; sd_we = 1'b1; sd_sel = 4'b0001 << ld_a[1:0]; sd_adr = ld_a[24:2]; sd_cti = 3'd0; sd_wdat = {4{ld_d}}; end
	default: ;
	endcase
end

// the owner: the loader while the CPU is in reset; else the CPU, kept to the last ack of a burst
always @(posedge clk) begin
	if (cpu_reset) begin
		own <= ld_pend ? O_LD : O_NONE;
		if (own == O_LD && sd_ack) own <= O_NONE;
	end else if (own == O_NONE) begin
		if (p_req && s_sd) own <= O_CPU;
	end else if (sd_ack && sd_cti != 3'b010)
		own <= O_NONE;
end

always @(posedge clk) begin
	if (ld_wr && !ld_pend) begin
		ld_pend <= 1'b1;
		ld_a <= (ld_kind == 2'd0) ? ld_addr[24:0] : ld_addr[24:0];   // kind 2 slot 0: the kernel at 0
		ld_d <= ld_data;
	end
	if (own == O_LD && sd_ack) ld_pend <= 1'b0;
end

lx_sdram #(.INIT_CLOCKS(SDRAM_INIT_CLOCKS)) sdram (
	.clk(clk),
	.reset(reset),
	.ready(sdram_ready),
	.wb_cyc(sd_cyc), .wb_stb(sd_cyc), .wb_we(sd_we), .wb_sel(sd_sel), .wb_adr(sd_adr), .wb_cti(sd_cti),
	.wb_dat_i(sd_wdat), .wb_dat_o(sd_dat), .wb_ack(sd_ack),
	.sdr_a(sdr_a), .sdr_ba(sdr_ba), .sdr_dq_i(sdr_dq_i), .sdr_dq_o(sdr_dq_o), .sdr_dq_oe_n(sdr_dq_oe_n),
	.sdr_dqm(sdr_dqm), .sdr_ras_n(sdr_ras_n), .sdr_cas_n(sdr_cas_n), .sdr_we_n(sdr_we_n)
);

// ------------------------------------------------------------------ UART

wire u_ack;
wire [31:0] u_dat;
lx_uart uart (
	.clk(clk),
	.reset(cpu_reset),
	.wb_cyc(p_cyc & s_uart), .wb_stb(p_stb & s_uart), .wb_we(p_we), .wb_adr(p_adr[3:0]),
	.wb_dat_i(p_dat_o), .wb_dat_o(u_dat), .wb_ack(u_ack), .irq(uart_irq),
	.in_data(con_in_data), .in_wr(con_in_wr), .in_ready(con_in_ready),
	.out_data(con_out_data), .out_wr(con_out_wr), .out_full(con_out_full),
	.div(), .rx_hi()
);

// ------------------------------------------------------------------ UART of the ESP8266

wire e_ack;
wire [31:0] e_dat;
wire [15:0] esp_div;
wire [7:0] esp_tx_data, esp_rx_data;
wire esp_tx_wr, esp_tx_busy, esp_rx_wr, esp_rx_hi;
lx_uart #(.AW(11)) uart_esp (
	.clk(clk),
	.reset(cpu_reset),
	.wb_cyc(p_cyc & s_esp), .wb_stb(p_stb & s_esp), .wb_we(p_we), .wb_adr(p_adr[3:0]),
	.wb_dat_i(p_dat_o), .wb_dat_o(e_dat), .wb_ack(e_ack), .irq(esp_irq),
	.in_data(esp_rx_data), .in_wr(esp_rx_wr), .in_ready(),
	.out_data(esp_tx_data), .out_wr(esp_tx_wr), .out_full(esp_tx_busy),
	.div(esp_div), .rx_hi(esp_rx_hi)
);
lx_serial serial_esp (
	.clk(clk), .div(esp_div),
	.tx_data(esp_tx_data), .tx_wr(esp_tx_wr), .tx_busy(esp_tx_busy), .txd(esp_txd),
	.rxd(esp_rxd), .rx_data(esp_rx_data), .rx_wr(esp_rx_wr), .rx_err()
);
assign esp_cts = esp_rx_hi;

// ------------------------------------------------------------------ the frame (SRAM), the video, the keyboard

wire f_ack, v_ack, k_ack;
wire [31:0] f_dat, v_dat, k_dat;
wire vid_req, vid_we;
wire [20:0] vid_adr;
wire [8:0] vid_len, vid_wa;
wire [15:0] vid_wd;
lx_sram sram (
	.clk(clk),
	.wb_cyc(p_cyc & s_fb & ~cpu_reset), .wb_stb(p_stb & s_fb & ~cpu_reset), .wb_we(p_we), .wb_sel(p_sel),
	.wb_adr(p_adr[19:0]), .wb_dat_i(p_dat_o), .wb_dat_o(f_dat), .wb_ack(f_ack),
	.vid_req(vid_req), .vid_adr(vid_adr), .vid_len(vid_len), .vid_we(vid_we), .vid_wa(vid_wa), .vid_wd(vid_wd),
	.vid_busy(),
	.MA(sram_a), .MD_I(sram_d_i), .MD_O(sram_d_o), .MD_OE_N(sram_d_oe_n), .MWR_N(sram_we_n), .MRD_N(sram_oe_n)
);
lx_video video (
	.clk_sys(clk), .reset(cpu_reset),
	.wb_cyc(p_cyc & s_vid & ~cpu_reset), .wb_stb(p_stb & s_vid & ~cpu_reset), .wb_we(p_we), .wb_adr(p_adr[9:0]),
	.wb_dat_i(p_dat_o), .wb_dat_o(v_dat), .wb_ack(v_ack),
	.cpu_run(~cpu_reset),
	.vid_req(vid_req), .vid_adr(vid_adr), .vid_len(vid_len), .vid_we(vid_we), .vid_wa(vid_wa), .vid_wd(vid_wd),
	.clk_pix(clk_pix), .rgb(vid_rgb), .hs(vid_hs), .vs(vid_vs), .de(vid_de)
);

lx_ps2 ps2 (
	.clk(clk),
	.reset(cpu_reset),
	.wb_cyc(p_cyc & s_ps2), .wb_stb(p_stb & s_ps2), .wb_we(p_we), .wb_adr(p_adr[0]),
	.wb_dat_i(p_dat_o[7:0]), .wb_dat_o(k_dat), .wb_ack(k_ack), .irq(ps2_irq),
	.kbd_code(kbd_code), .kbd_wr(kbd_wr)
);

// ------------------------------------------------------------------ the disk

wire b_ack;
wire [31:0] b_dat;
lx_blk blk (
	.clk(clk),
	.reset(cpu_reset),
	.wb_cyc(p_cyc & s_blk), .wb_stb(p_stb & s_blk), .wb_we(p_we), .wb_sel(p_sel), .wb_adr(p_adr[9:0]),
	.wb_dat_i(p_dat_o), .wb_dat_o(b_dat), .wb_ack(b_ack), .irq(blk_irq),
	.sdc_img_mounted(sdc_img_mounted), .sdc_img_size(sdc_img_size), .img_wp(img_wp), .sdc_rd(sdc_rd), .sdc_wr(sdc_wr),
	.sdc_sector(sdc_sector), .sdc_busy(sdc_busy), .sdc_done(sdc_done), .sdc_error(sdc_error),
	.sdc_byte_in_strobe(sdc_byte_in_strobe), .sdc_byte_addr(sdc_byte_addr), .sdc_byte_in_data(sdc_byte_in_data),
	.sdc_byte_out_data(sdc_byte_out_data)
);

// ------------------------------------------------------------------ the clock

wire r_ack;
wire [31:0] r_dat;
lx_rtc rtc (
	.clk(clk),
	.wb_cyc(p_cyc & s_rtc & ~cpu_reset), .wb_stb(p_stb & s_rtc & ~cpu_reset), .wb_we(p_we), .wb_adr(p_adr[5:0]),
	.wb_dat_i(p_dat_o[7:0]), .wb_dat_o(r_dat), .wb_ack(r_ack),
	.rtc_a(rtc_a), .rtc_di(rtc_di), .rtc_cs(rtc_cs), .rtc_do(rtc_do)
);

// ------------------------------------------------------------------ the rest of the bus: ack, 0

reg z_ack = 1'b0;
wire s_none = ~(s_sd | s_fb | s_vid | s_uart | s_ps2 | s_blk | s_rtc | s_esp | s_clint | s_plic);
always @(posedge clk)
	z_ack <= p_req & s_none & ~z_ack & ~cpu_reset;

always @(*) begin
	p_ack = 1'b0; p_dat_i = 32'd0;
	if (s_sd) begin p_ack = (own == O_CPU) & sd_ack; p_dat_i = sd_dat; end
	else if (s_fb) begin p_ack = f_ack; p_dat_i = f_dat; end
	else if (s_vid) begin p_ack = v_ack; p_dat_i = v_dat; end
	else if (s_uart) begin p_ack = u_ack; p_dat_i = u_dat; end
	else if (s_ps2) begin p_ack = k_ack; p_dat_i = k_dat; end
	else if (s_blk) begin p_ack = b_ack; p_dat_i = b_dat; end
	else if (s_rtc) begin p_ack = r_ack; p_dat_i = r_dat; end
	else if (s_esp) begin p_ack = e_ack; p_dat_i = e_dat; end
	else if (s_clint) begin p_ack = c_ack; p_dat_i = c_dat; end
	else if (s_plic) begin p_ack = pl_ack; p_dat_i = pl_dat; end
	else p_ack = z_ack;
end

endmodule
