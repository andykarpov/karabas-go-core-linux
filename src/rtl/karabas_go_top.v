`timescale 1ns / 1ps
`default_nettype wire

/*
 Linux core for Karabas Go (VGA, PCM5102). Made by tools/mktops.py from karabas_minig_top.v
 (do not edit: change that one and run it): the same except the pins, the MCU link (MCU_SCK not
 on a clock pin), MIDI_CLK and the video: 24 bit RGB to the VGA DAC with its pixel clock on V_CLK
 (inverted clk_pix), the FT812 off that bus (FT_OE_N = 1), no HDMI. No ADC: the SAM2695 is heard on the
 analog output only. The floppy connector is not used (its outputs 0).
 lx_soc (VexRiscv-SMP + OpenSBI + Linux,
 docs/PLAN.md Ф1) with the board glue of karabas-go-modules. After the top of core-maximite.

 Clocks: one PLL, VCO 750 MHz (50 * 15): clk_sys 75 MHz (the SoC, the MCU link), clk_sdr 75 MHz at 225
 degrees (SDR_CLK through an ODDR2, as core-archie), clk_pix 25 MHz (640 x 480 at 60 Hz, the OSD, HDMI, the
 audio), clk_hdmi / clk_hdmi_n 125 MHz (the serialiser), clk_8 8.33 MHz (FT_CLK_OUT).

 Memory: everything in the SDRAM (lx_soc: Image at 0 from the FL item Kernel, the DTB and OpenSBI from the
 ROMs of the .kg); the frame of the text console in block RAM (lx_fb); the SRAM is unused.
 Video: lx_video (640 x 480 x 1 bit of lx_fb = the Linux simple-framebuffer, fbcon on tty1), the OSD of link v2
 over it, HDMI. Syncs negative.
 Clock: the DS1307 registers of kg_mcu2 (rtc_mode 1) <-> lx_rtc (rtc-karabas driver).
 Disk: slot 1 of the file mounter (OSD item Disk, /linux/root.img) <-> lx_blk (kgblk driver).
 Console: port 0 of kg_mcu2 (the USB serial) <-> lx_uart (liteuart registers, ttyLXU0); the keyboard: the PS/2
 set 2 bytes of kg_mcu2 (PS2_KIND 0; the XT bytes of each key, kind 1, are dropped) -> lx_ps2 (altera_ps2 + atkbd).
 The base set of the board: the ADC (PCM1808: the line in and the SAM2695) -> PCM5102 and HDMI (48 kHz),
 the peaks of the mix to the mcu (AUX), MIDI_TX idle (1: no MIDI device yet), FT_CLK_OUT 8.33 MHz.
 No tape: TAPE_OUT 0, no tape monitor.

 Soft switches (the index of the item in the osd of core.json): 0 Reset.
*/

module karabas_go_top (
	input wire CLK_50MHZ,

	inout wire UART_RX,
	inout wire UART_TX,
	inout wire UART_CTS,
	inout wire ESP_RESET_N,
	inout wire ESP_BOOT_N,

	output wire [20:0] MA,
	inout wire [15:0] MD,
	output wire [1:0] MWR_N,
	output wire [1:0] MRD_N,

	output wire [1:0] SDR_BA,
	output wire [12:0] SDR_A,
	output wire SDR_CLK,
	output wire [1:0] SDR_DQM,
	output wire SDR_WE_N,
	output wire SDR_CAS_N,
	output wire SDR_RAS_N,
	inout wire [15:0] SDR_DQ,

	output wire SD_CS_N,
	output wire SD_CLK,
	output wire SD_DI,
	input wire SD_DO,
	input wire SD_DET_N,

	output wire [7:0] VGA_R,
	output wire [7:0] VGA_G,
	output wire [7:0] VGA_B,
	output wire VGA_HS,
	output wire VGA_VS,
	output wire V_CLK,

	output wire FT_SPI_CS_N,
	output wire FT_SPI_SCK,
	input wire FT_SPI_MISO,
	output wire FT_SPI_MOSI,
	input wire FT_INT_N,
	input wire FT_CLK,
	output wire FT_OE_N,

	output wire [2:0] WA,
	output wire [1:0] WCS_N,
	output wire WRD_N,
	output wire WWR_N,
	output wire WRESET_N,
	inout wire [15:0] WD,

	input wire FDC_INDEX,
	output wire [1:0] FDC_DRIVE,
	output wire FDC_MOTOR,
	output wire FDC_DIR,
	output wire FDC_STEP,
	output wire FDC_WDATA,
	output wire FDC_WGATE,
	input wire FDC_TR00,
	input wire FDC_WPRT,
	input wire FDC_RDATA,
	output wire FDC_SIDE_N,

	output wire TAPE_OUT,
	input wire TAPE_IN,
	output wire BEEPER,

	output wire DAC_LRCK,
	output wire DAC_DAT,
	output wire DAC_BCK,
	output wire DAC_MUTE,

	input wire MCU_CS_N,
	input wire MCU_SCK,
	inout wire MCU_MOSI,
	output wire MCU_MISO,
	input wire MCU_SPI_FT_CS_N,
	input wire MCU_SPI_SD2_CS_N,
	inout wire [1:0] MCU_SPI_IO, // [0] INT of link v2 (firmware IO1, GPIO2), [1] unused (IO0, GPIO14)

	output wire MIDI_TX,
	output wire MIDI_CLK,
	output wire MIDI_RESET_N,

	output wire FLASH_CS_N,
	input wire FLASH_DO,
	output wire FLASH_DI,
	output wire FLASH_SCK,
	output wire FLASH_WP_N,
	output wire FLASH_HOLD_N
);

// ------------------------------------------------------------------ unused

assign WA = 3'b000;
assign WCS_N = 2'b11;
assign WRD_N = 1'b1;
assign WWR_N = 1'b1;
assign WRESET_N = 1'b1;
assign WD = 16'bz;

assign ESP_BOOT_N = 1'bz;

assign TAPE_OUT = 1'b0;
assign FT_OE_N = 1'b1;     // the FT812 does not drive the video DAC
assign BEEPER = 1'b0;
assign DAC_MUTE = 1'b1;    // soft mute of the PCM5102: 1 = sound on

// the floppy connector is not used: its outputs 0 (the board inverts them: high = active)
assign FDC_DRIVE = 2'b00;
assign FDC_MOTOR = 1'b0;
assign FDC_DIR = 1'b0;
assign FDC_STEP = 1'b0;
assign FDC_WDATA = 1'b0;
assign FDC_WGATE = 1'b0;
assign FDC_SIDE_N = 1'b0;
assign MIDI_TX = 1'b1;

// the SRAM: unused (not selected)
assign MA = 21'd0;
assign MD = 16'bz;
assign MWR_N = 2'b11;
assign MRD_N = 2'b11;

// the flash chip (the SDRAM /CS is hard wired on Go): not selected
assign FLASH_CS_N = 1'b1;
assign FLASH_DI = 1'b1;
assign FLASH_SCK = 1'b0;
assign FLASH_WP_N = 1'b1;
assign FLASH_HOLD_N = 1'b1;

// ------------------------------------------------------------------ clocks

wire [5:0] pll_clk;
wire pll_locked;
kg_pll #(
	.CLKIN_PERIOD(20.0),
	.CLKFBOUT_MULT(15),      // VCO 750 MHz
	.CLKOUT0_DIVIDE(10),     // clk_sys 75 MHz
	.CLKOUT1_DIVIDE(10),     // clk_sdr 75 MHz, 225 degrees
	.CLKOUT1_PHASE(225.0),
	.CLKOUT2_DIVIDE(30),     // clk_pix 25 MHz
	.CLKOUT3_DIVIDE(6),      // clk_hdmi 125 MHz
	.CLKOUT4_DIVIDE(6),      // clk_hdmi_n 125 MHz, 180 degrees
	.CLKOUT4_PHASE(180.0),
	.CLKOUT5_DIVIDE(90)      // clk_8 8.33 MHz
) pll (
	.clk_in(CLK_50MHZ),
	.rst(1'b0),
	.clk_out(pll_clk),
	.locked(pll_locked)
);
wire clk_sys = pll_clk[0];
wire clk_sdr = pll_clk[1];
wire clk_pix = pll_clk[2];
wire clk_hdmi = pll_clk[3];
wire clk_hdmi_n = pll_clk[4];
wire clk_8 = pll_clk[5];

(* KEEP = "TRUE" *) wire areset_async = ~pll_locked;
wire areset, areset_pix;
kg_sync #(.W(1), .STAGES(2), .INIT(1'b1)) sync_areset (.clk(clk_sys), .d(areset_async), .q(areset));
kg_sync #(.W(1), .STAGES(2), .INIT(1'b1)) sync_areset_pix (.clk(clk_pix), .d(areset_async), .q(areset_pix));

// the pixel clock of the VGA DAC, inverted: the DAC latches on the rising V_CLK, mid-pixel of the
// VGA_* IOB flip-flops on the rising clk_pix (no FT_CLK_OUT on Go: the FT812 has its crystal)
ODDR2 oddr_v_clk (.Q(V_CLK), .C0(clk_pix), .C1(~clk_pix), .CE(1'b1), .D0(1'b0), .D1(1'b1), .R(1'b0), .S(1'b0));
ODDR2 oddr_sdr_clk (.Q(SDR_CLK), .C0(clk_sdr), .C1(~clk_sdr), .CE(1'b1), .D0(1'b1), .D1(1'b0), .R(1'b0), .S(1'b0));

// the SAM2695 synth: out of reset, its clock 12 MHz (clk_pix * 12 / 25 by a DCM: the outputs of the
// PLL are taken)
wire clk_midi;
kg_dcm #(.CLKIN_PERIOD(40.0), .CLKFX_MULTIPLY(12), .CLKFX_DIVIDE(25)) dcm_midi (
	.clk_in(clk_pix), .rst(areset_async), .clk_fx(clk_midi), .clk_fx180(), .clk_0(), .locked()
);
ODDR2 oddr_midi_clk (.Q(MIDI_CLK), .C0(clk_midi), .C1(~clk_midi), .CE(1'b1), .D0(1'b1), .D1(1'b0), .R(1'b0), .S(1'b0));
assign MIDI_RESET_N = 1'b1;

// ------------------------------------------------------------------ MCU

// MCU_SCK is not on a clock pin before rev.G (CLOCK_DEDICATED_ROUTE = FALSE in the ucf)
wire mcu_sck = MCU_SCK, mcu_sck_ibufg = MCU_SCK;

wire mcu_int;
assign MCU_SPI_IO[0] = mcu_int;   // INT of link v2 on N9 (IO1 of the firmware)
assign MCU_SPI_IO[1] = 1'bz;

wire [7:0] ps2_code;
wire ps2_kind, ps2_wr;
wire [1:0] ld_kind;
wire [7:0] ld_slot;
wire [7:0] ld_data;
wire [31:0] ld_addr;
wire ld_active, ld_wr, ld_ready;
wire [8*1-1:0] sw;
wire dvi_only;
wire ft_cs_n, ft_mosi, ft_spi_on, sd2_cs_n, sd2_mosi;
wire [15:0] dbg_addr;
reg [15:0] dbg_data = 16'd0;
wire osd_wr, osd_en, osd_zoom;
wire [11:0] osd_waddr;
wire [7:0] osd_wdata;
wire [23:0] osd_fg, osd_bg;
wire [1:0] osd_alpha, osd_place;
wire [4:0] osd_px, osd_ph;
wire [3:0] osd_py;
wire [5:0] osd_pw;
wire [31:0] port_out_data;
wire [3:0] port_out_wr, port_in_full;
wire con_in_ready, con_out_wr;
wire [7:0] con_out_data;
wire [23:0] matrix_cmd;
wire matrix_cmd_wr;
// the disk (lx_blk): slot 1 of the file mounter
wire [7:0] sdc_img_mounted, img_wp, sdc_byte_in_data, sdc_byte_out_data;
wire [63:0] sdc_img_size;
wire [31:0] sdc_sector;
wire [8:0] sdc_byte_addr;
wire sdc_rd, sdc_wr, sdc_busy, sdc_done, sdc_error, sdc_byte_in_strobe;
// the clock (lx_rtc)
wire [7:0] rtc_a, rtc_di, rtc_do;
wire rtc_cs;

kg_mcu2 #(
	.SW_N(1),
	.CS_FILTER(3),
	.CAPS(16'h0010),     // bit 4: the core drives LD_READY
	.ENABLE_OSD(1),
	.ENABLE_IMG(1),      // slot 1: the disk image (lx_blk, kgblk), OSD item Disk (slot 0 is the FL item Kernel)
	.IMG_OUT_LATENCY(2), // the sector buffer of lx_blk
	.ENABLE_RTC(1),      // the DS1307 registers (core.json rtc_mode 1) for lx_rtc / rtc-karabas
	.RTC_SEND_LIMIT(64),
	.RTC_COALESCE(1),
	.ENABLE_PORTS(4'b0001), // port 0: the USB serial = the console
	.PORT_IN_AW(8),      // 256 bytes to the host (the boot log goes out at the CPU's pace)
	.ENABLE_AUX(1),      // MATRIX_CMD: the audio peaks; DEBUG_*: the state of the core
	.ENABLE_FT(1),
	.ENABLE_SD2(1)
) mcu (
	.CLK(clk_sys),
	.N_RESET(~areset),

	.MCU_SCK(mcu_sck),
	.MCU_MOSI(MCU_MOSI),
	.MCU_MISO(MCU_MISO),
	.MCU_SS(MCU_CS_N),
	.MCU_INT(mcu_int),
	.MCU_SPI_FT_SS(MCU_SPI_FT_CS_N),
	.MCU_SPI_SD2_SS(MCU_SPI_SD2_CS_N),

	.SW(sw), .SW_WR(), .SW_INDEX(), .SW_VALUE(), .HW_ID(), .DVI_ONLY(dvi_only), .CORE_BUILD(), .FW_BUILD(),
	.BUSY(), .BTNS(), .RELOAD_REQ(1'b0), .RELOAD_CORE(8'd0),

	.KBD(), .KBD_WR(),
	.PS2_CODE(ps2_code), .PS2_KIND(ps2_kind), .PS2_WR(ps2_wr),
	.MS_X(), .MS_Y(), .MS_Z(), .MS_B(), .MS_WR(),
	.JOY_L(), .JOY_R(), .JOY_WR(),
	.PS2_CMD(16'h0000), .PS2_CMD_WR(1'b0),

	.LD_KIND(ld_kind), .LD_SLOT(ld_slot), .LD_SIZE(), .LD_EXT(), .LD_START(), .LD_ACTIVE(ld_active), .LD_END(),
	.LD_ADDR(ld_addr), .LD_DATA(ld_data), .LD_WR(ld_wr), .LD_READY(ld_ready),

	.OSD_WR(osd_wr), .OSD_WADDR(osd_waddr), .OSD_WDATA(osd_wdata), .OSD_EN(osd_en),
	.OSD_FG(osd_fg), .OSD_BG(osd_bg), .OSD_ALPHA(osd_alpha), .OSD_PX(osd_px), .OSD_PY(osd_py),
	.OSD_PW(osd_pw), .OSD_PH(osd_ph), .OSD_PLACE(osd_place), .OSD_ZOOM(osd_zoom),

	.SDC_IMG_MOUNTED(sdc_img_mounted), .SDC_IMG_SIZE(sdc_img_size), .SDC_RD({ 6'd0, sdc_rd, 1'b0 }), .SDC_WR({ 6'd0, sdc_wr, 1'b0 }),
	.SDC_SECTOR(sdc_sector), .SDC_BUSY(sdc_busy), .SDC_DONE(sdc_done), .SDC_ERROR(sdc_error), .SDC_SLOT(),
	.SDC_BYTE_IN_STROBE(sdc_byte_in_strobe), .SDC_BYTE_ADDR(sdc_byte_addr), .SDC_BYTE_IN_DATA(sdc_byte_in_data),
	.SDC_BYTE_OUT_DATA(sdc_byte_out_data), .IMG_WP(img_wp), .IMG_PHYS_WR(), .IMG_PHYS(), .IMG_FLUSH(),
	.FDD_CHNG_WR(), .FDD_CHNG(),
	.BK_MOUNT(1'b0), .BK_FLUSHED(), .BK_SLOT(3'd1), .BK_SIZE(32'd0), .BK_KIND(8'd0), .BK_RESULT(),
	.FDD_CHNG_REQ(1'b0), .FDD_CHNG_DS(2'd0), .IMG_ACTIVE(),
	.PORT_OUT_DATA(port_out_data), .PORT_OUT_WR(port_out_wr), .PORT_OUT_READY({ 3'b111, con_in_ready }),
	.PORT_IN_DATA({ 24'd0, con_out_data }), .PORT_IN_WR({ 3'd0, con_out_wr }),
	.PORT_CFG(128'd0), .PORT_IN_FULL(port_in_full), .PORT_STAT(), .PORT_STAT_WR(),
	.RTC_A(rtc_a), .RTC_DI(rtc_di), .RTC_CS(rtc_cs), .RTC_WR_N(~rtc_cs), .MATRIX_CMD(matrix_cmd), .MATRIX_CMD_WR(matrix_cmd_wr),
	.DEBUG_ADDR(dbg_addr), .DEBUG_DATA(dbg_data), .RTC_DO(rtc_do),

	.FT_SPI_ON(ft_spi_on), .FT_VGA_ON(), .FT_RESET(), .FT_SCK(), .FT_MOSI(ft_mosi), .FT_MISO(FT_SPI_MISO),
	.FT_CS_N(ft_cs_n),
	.SD2_SCK(), .SD2_MOSI(sd2_mosi), .SD2_MISO(SD_DO), .SD2_CS_N(sd2_cs_n)
);

assign FT_SPI_CS_N = ft_spi_on ? ft_cs_n : 1'b1;
assign FT_SPI_SCK = ft_spi_on ? mcu_sck_ibufg : 1'b1;
assign FT_SPI_MOSI = ft_spi_on ? ft_mosi : 1'b1;
assign SD_CS_N = sd2_cs_n;
assign SD_DI = sd2_mosi;
assign SD_CLK = mcu_sck_ibufg;

wire sw_reset = sw[0*8];

// ------------------------------------------------------------------ the SoC

wire [15:0] sdr_dq_o, sdr_dq_oe_n;
genvar gi;
generate
	for (gi = 0; gi < 16; gi = gi + 1) begin : g_io
		assign SDR_DQ[gi] = sdr_dq_oe_n[gi] ? 1'bz : sdr_dq_o[gi];
	end
endgenerate

wire cpu_run, kernel_loaded;
wire [13:0] fb_vadr;
wire [31:0] fb_vdat;

// the ESP8266 (Ф7): the second UART of the SoC on its pins (UART_RX from the module, UART_TX to it, UART_CTS:
// 1 = the module stops sending)
wire esp_txd, esp_cts;
assign UART_RX = 1'bz;
assign UART_TX = esp_txd;
assign UART_CTS = esp_cts;
// the module back to its stored settings (115200, CIPMUX 0) at the start and at the Reset item: ESP_RESET_N low
// for 2^22 clocks (56 ms), then Z (the pull-up of the board), as the boot core. ESP_BOOT_N stays Z (boot from flash).
// The Mini G has no ESP_RESET_N: the firmware resets the module at every core load and at the Reset item.
reg [22:0] esp_rst_cnt = 23'd0;
always @(posedge clk_sys)
	if (areset | sw_reset) esp_rst_cnt <= 23'd0;
	else if (!esp_rst_cnt[22]) esp_rst_cnt <= esp_rst_cnt + 1'd1;
assign ESP_RESET_N = esp_rst_cnt[22] ? 1'bz : 1'b0;

lx_soc soc (
	.clk(clk_sys),
	.reset(areset | sw_reset),
	.ld_kind(ld_kind), .ld_slot(ld_slot), .ld_active(ld_active), .ld_addr(ld_addr), .ld_data(ld_data), .ld_wr(ld_wr),
	.ld_ready(ld_ready),
	.con_in_data(port_out_data[7:0]), .con_in_wr(port_out_wr[0]), .con_in_ready(con_in_ready),
	.con_out_data(con_out_data), .con_out_wr(con_out_wr), .con_out_full(port_in_full[0]),
	.sdc_img_mounted(sdc_img_mounted[1]), .sdc_img_size(sdc_img_size), .img_wp(img_wp[1]), .sdc_rd(sdc_rd), .sdc_wr(sdc_wr),
	.sdc_sector(sdc_sector), .sdc_busy(sdc_busy), .sdc_done(sdc_done), .sdc_error(sdc_error),
	.sdc_byte_in_strobe(sdc_byte_in_strobe), .sdc_byte_addr(sdc_byte_addr), .sdc_byte_in_data(sdc_byte_in_data),
	.sdc_byte_out_data(sdc_byte_out_data),
	.rtc_a(rtc_a), .rtc_di(rtc_di), .rtc_cs(rtc_cs), .rtc_do(rtc_do),
	.esp_rxd(UART_RX), .esp_txd(esp_txd), .esp_cts(esp_cts),
	.kbd_code(ps2_code), .kbd_wr(ps2_wr & ~ps2_kind),   // set 2 bytes only (the firmware sends XT bytes too)
	.clk_pix(clk_pix), .fb_vadr(fb_vadr), .fb_vdat(fb_vdat),
	.cpu_run(cpu_run), .kernel_loaded(kernel_loaded),
	.sdr_a(SDR_A), .sdr_ba(SDR_BA), .sdr_dq_i(SDR_DQ), .sdr_dq_o(sdr_dq_o), .sdr_dq_oe_n(sdr_dq_oe_n),
	.sdr_dqm(SDR_DQM), .sdr_ras_n(SDR_RAS_N), .sdr_cas_n(SDR_CAS_N), .sdr_we_n(SDR_WE_N)
);

// ------------------------------------------------------------------ video

wire [23:0] vid_rgb;
wire vid_hs, vid_vs, vid_de;
lx_video video (
	.clk_pix(clk_pix), .show(cpu_run), .fb_adr(fb_vadr), .fb_dat(fb_vdat),
	.rgb(vid_rgb), .hs(vid_hs), .vs(vid_vs), .de(vid_de)
);

wire [23:0] osd_rgb;
wire osd_hs, osd_vs, osd_de;
kg_l2_osd_overlay osd (
	.wclk(clk_sys),
	.osd_wr(osd_wr), .osd_waddr(osd_waddr), .osd_wdata(osd_wdata), .osd_en(osd_en),
	.osd_fg(osd_fg), .osd_bg(osd_bg), .osd_alpha(osd_alpha), .osd_px(osd_px), .osd_py(osd_py),
	.osd_pw(osd_pw), .osd_ph(osd_ph), .osd_place(osd_place), .osd_zoom(osd_zoom),
	.icon_on(8'd0), .icon_act(8'd0),
	.clk(clk_pix),
	.rgb_i(vid_rgb), .hs_i(vid_hs), .vs_i(vid_vs), .de_i(vid_de),
	.rgb_o(osd_rgb), .hs_o(osd_hs), .vs_o(osd_vs), .de_o(osd_de)
);

// ------------------------------------------------------------------ audio

wire signed [15:0] snd_l, snd_r;
lx_audio audio (
	.clk_a(clk_pix),
	.reset(areset_pix),
	.adc_bck(),
	.adc_lrck(),
	.adc_dout(1'b0),
	.adc_gain(3'd4),
	.pcm_l(16'sd0), .pcm_r(16'sd0), .pcm_t(1'b0),
	.snd_l(snd_l),
	.snd_r(snd_r)
);
// the peaks of the mix to the mcu (the LED matrix / FT level meters), in clk_sys of kg_mcu2: snd_* are
// registers of clk_pix of the same PLL (25 / 75 MHz, related: the paths are timed)
audio_peaks #(.PERIOD_BITS(20)) peaks (.clk(clk_sys), .audio_l(snd_l), .audio_r(snd_r), .cmd_wr(matrix_cmd_wr), .cmd(matrix_cmd));

kg_pcm5102 #(.DIV_BITS(2)) dac (  // bck 3.1 MHz
	.clk(clk_pix),
	.reset(areset_pix),
	.left(snd_l),
	.right(snd_r),
	.din(DAC_DAT),
	.bck(DAC_BCK),
	.lrck(DAC_LRCK)
);

// ------------------------------------------------------------------ VGA

// 640 x 480 at 60 Hz: negative syncs as on HDMI, black outside de (the DAC has no blank input); the
// OSD output is registered with them
reg vga_hs = 1'b1, vga_vs = 1'b1;
reg [23:0] vga_rgb = 24'd0;
always @(posedge clk_pix) begin
	vga_hs <= ~osd_hs;
	vga_vs <= ~osd_vs;
	vga_rgb <= osd_de ? osd_rgb : 24'd0;
end
assign VGA_R = vga_rgb[23:16];
assign VGA_G = vga_rgb[15:8];
assign VGA_B = vga_rgb[7:0];
assign VGA_HS = vga_hs;
assign VGA_VS = vga_vs;

// ------------------------------------------------------------------ debug

// DEBUG_ADDR: { cpu_run, kernel_loaded, 6'd0, the last console byte out }; DEBUG_DATA: 0
reg [7:0] last_out = 8'd0;
assign dbg_addr = { cpu_run, kernel_loaded, 6'd0, last_out };
always @(posedge clk_sys)
	if (con_out_wr) last_out <= con_out_data;

endmodule
