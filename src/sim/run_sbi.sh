#!/bin/bash
# Ф1 fast test (~4 s): lx_soc boots OpenSBI (preloaded at 0xf00000), the DTB goes through the loader, the stub
# (src/sim/stub.S, instead of the Image) prints the DTB address it got from OpenSBI.
#   run_sbi.sh [fw_jump.bin]
set -eu
cd "$(dirname "$0")"
FW=${1:-$HOME/Downloads/linux-fpga/br-musl/images/fw_jump.bin}
B=../../build; mkdir -p $B
export PATH=$HOME/opt/xpack-riscv-none-elf-gcc-15.2.0-1/bin:$PATH
riscv-none-elf-gcc -march=rv32ima_zicsr -mabi=ilp32 -nostdlib -Ttext=0x40000000 -o $B/stub.elf stub.S
riscv-none-elf-objcopy -O binary $B/stub.elf $B/stub.bin
dtc -q -O dtb -o $B/karabas.dtb ../dts/karabas.dts
make -s
obj_soc/tb_soc --pre "$FW@0xf00000" --pre $B/stub.bin@0 --ld 0:0:$B/karabas.dtb@0xef0000 --kernel-pre \
  --max 30 --stop "STUB a1=40ef0000" | tail -3
