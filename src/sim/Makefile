# Ф1 Verilator testbench of lx_soc (tb_soc.cpp): obj_soc/tb_soc
RTL := ../rtl/lx_soc.v ../rtl/lx_sdram.v ../rtl/lx_uart.v ../rtl/lx_serial.v ../rtl/lx_sram.v ../rtl/lx_video.v ../rtl/lx_ps2.v ../rtl/lx_blk.v ../rtl/lx_rtc.v ../../modules/rtl/mem/kg_tdpram.v \
	../rtl/vexriscv_smp/VexRiscvLitexSmpCluster_R0x40f00000Cc1_Iw32Is8192Iy2_Dw32Ds8192Dy2_ITs4DTs4_Ood_Wm_Hb1.v \
	../rtl/vexriscv_smp/Ram_1w_1rs_Generic.v

obj_soc/tb_soc: tb_soc.cpp $(RTL)
	nice -n 19 verilator --cc --exe --build -j 3 -O3 -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN \
	  --top-module lx_soc -Mdir obj_soc -o tb_soc tb_soc.cpp $(RTL) > obj_soc.log 2>&1 || { tail -30 obj_soc.log; exit 1; }

clean:
	rm -rf obj_soc obj_soc.log
