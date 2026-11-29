#!/bin/bash
# Ф0.1: XST of the VexRiscv-SMP cluster alone (xc6slx25-2, speed): LUT / FF / RAMB16 / DSP48 and the XST Fmax estimate
#   xst_alone.sh [cluster name]   (work dir ../../../build/xst/<name>)
set -eu
D=$(cd "$(dirname "$0")" && pwd)
N=${1:-VexRiscvLitexSmpCluster_R0x40f00000Cc1_Iw32Is4096Iy1_Dw32Ds4096Dy1_ITs4DTs4_Ood_Wm_Hb1}
W=$(cd "$D/../../.." && pwd)/build/xst/$N
mkdir -p "$W/xst/projnav.tmp" && cd "$W"
printf 'verilog work "%s"\nverilog work "%s"\n' "$D/Ram_1w_1rs_Generic.v" "$D/$N.v" > c.prj
printf 'set -tmpdir "xst/projnav.tmp"\nset -xsthdpdir "xst"\nrun\n-ifn c.prj\n-ofn c\n-ofmt NGC\n-p xc6slx25-2-ftg256\n-top %s\n-opt_mode Speed\n-opt_level 2\n-iobuf NO\n-keep_hierarchy No\n' "$N" > c.xst
set --; set +u; source /opt/Xilinx/14.7/ISE_DS/settings64.sh > /dev/null; set -u
command -v xst > /dev/null || { echo "xst not found after settings64.sh"; exit 1; }
nice -n 19 xst -intstyle silent -ifn c.xst -ofn c.syr > /dev/null || { grep -E "^ERROR" c.syr | head; exit 1; }
grep -E "Number of Slice LUTs:|Number of Slice Registers:|Number of Block RAM/FIFO:|Number of DSP48A1s:|Maximum Frequency:" c.syr | sed 's/^ *//'
