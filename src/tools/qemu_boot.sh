#!/bin/bash
# Ф0.3: boot the buildroot Image + rootfs.cpio.gz in qemu-system-riscv32 -M virt, 32 MB, rv32ima only (no C / F / D),
# as on VexRiscv-SMP "linux". Passes when the getty "login:" prompt shows up (timeout 120 s).
#   qemu_boot.sh [images dir] [opensbi fw_dynamic.bin]
# Interactive: QEMU_INTERACTIVE=1 qemu_boot.sh  (Ctrl-A X quits)
set -eu
IMG=${1:-$HOME/Downloads/linux-fpga/br-musl/images}
FW=${2:-$HOME/Downloads/linux-fpga/opensbi-qemu/build/platform/generic/firmware/fw_dynamic.bin}
Q=(qemu-system-riscv32 -M virt -m ${QEMU_MEM:-32M} -smp 1 -nographic
   -cpu rv32,c=off,f=off,d=off,zba=off,zbb=off,zbc=off,zbs=off,zfa=off
   -bios "$FW" -kernel "$IMG/Image" -initrd "$IMG/rootfs.cpio.gz"
   -append "console=ttyS0 earlycon root=/dev/ram0")
if [ "${QEMU_INTERACTIVE:-0}" = 1 ]; then exec "${Q[@]}"; fi
LOG=$(mktemp); trap 'rm -f "$LOG"' EXIT
start=$(date +%s)
timeout 120 "${Q[@]}" < /dev/null > "$LOG" 2>&1 & pid=$!
while kill -0 $pid 2> /dev/null; do
  if grep -q "login:" "$LOG"; then
    kill $pid; echo "PASS: login prompt after $(( $(date +%s) - start )) s"
    grep -E "Linux version|Memory:|Freeing unused kernel" "$LOG"; exit 0
  fi
  sleep 0.5
done
echo "FAIL: no login prompt"; tail -30 "$LOG"; exit 1
