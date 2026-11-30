# Linux for Karabas Go / Mini / Mini G

[Русская версия](README.ru.md)

Real Linux (with an MMU) on the Karabas Go board family (Xilinx Spartan-6 XC6SLX25): a VexRiscv-SMP soft CPU (RV32IMA, Sv32 MMU, 75 MHz, 4 KB caches) runs OpenSBI, Linux 6.12 and a buildroot userland (busybox, musl) and programs on the disk image (mc, vim, nano, less, htop, tmux, links, curl) with a text console on the screen and on the USB serial port of the board, a USB keyboard, a root file system on an image file on the SD card and the clock of the board. No graphics.

| Board | Video | Sound |
|---|---|---|
| Karabas Go | VGA | I2S DAC (PCM5102): the line in only |
| Karabas Mini | HDMI | HDMI, analog output (sigma-delta) |
| Karabas Mini G | HDMI | HDMI, I2S DAC |

Status: checked on Mini G (the boot, the screen and USB consoles, the keyboard, the root on the SD image and its files kept over a reset, the clock, the programs of the disk image). The Go and Mini builds have not been run on a board yet.

Contents: [Getting started](#getting-started) · [The disk](#the-disk) · [Consoles and keys](#consoles-and-keys) · [The clock](#the-clock) · [What is not there](#what-is-not-there) · [How the core works](#how-the-core-works) · [Building](#building) · [Licence and sources](#licence-and-sources)

## Getting started

1. From the GitHub release take `linux.kg`, `linux.img` and `root.img`.
2. Copy `linux.kg` to the root of the SD card, `linux.img` and `root.img` to the directory `/linux`.
3. Choose Linux in the core menu. The firmware loads `/linux/linux.img` (the kernel with a built-in RAM root, 6.5 MB: about 10 s), then the kernel log runs on the screen and `buildroot login:` comes up after about 20 s.
4. Log in as `root` (no password).

## The disk

- `/linux/root.img` (the OSD item **Disk**) is an ext4 image: when it is there, it becomes the root file system (`/dev/kgblk0`), and what is written to it stays on the SD card. Without it the system runs from RAM: busybox only there (vi, less and the other applets), nothing kept.
- Another image can be chosen in the OSD (`/linux/*.img`). A new empty one on Linux: `truncate -s 256M my.img && mkfs.ext4 my.img`, then copy the files of `root.img` into it, or use it as a second disk (mount it after choosing it).
- Writes are slow (about 100 KB/s: each sector goes through the firmware). Type `sync` before switching the board off or loading another core: the last seconds of writes may otherwise not be on the card yet (ext4 keeps the file system consistent anyway).
- The programs on `root.img` (256 MB, about 36 MB used): `mc`, `vim`, `nano`, `less`, `htop`, `tmux`, `links`, `curl` (HTTPS, mbedTLS), `mkfs.ext4` and the other e2fsprogs. The disk reads slowly (about 280 KB/s), so the first start of a program is long: mc about 8 s, vim about 15 s; the next start comes from the cache (mc 0.4 s).
- `kgroot=0` in the kernel command line (`src/dts/karabas.dts`) keeps the root in RAM even with an image.

## Consoles and keys

- The screen: 640 × 480, 80 × 30 characters, white on black (the Linux framebuffer console, tty1), with the USB keyboard of the board.
- The USB serial port of the board (on a Linux host the `-if02` port, any speed): the serial console (ttyLXU0) with its own login. The port of the board reconnects every few seconds under load: a terminal that reopens it is handier (`src/tools/serial_log.py` does that for logs).
- **Menu+F12** (the OSD item Reset): restarts OpenSBI and Linux; the kernel stays in memory, it is not loaded again.

## The clock

The time comes from the clock of the board at boot; `hwclock -w` writes the system time back to it. The clock of the board keeps local time, Linux takes it as UTC: `date` shows the right hours with "UTC".

## What is not there

- Graphics: the screen is a 1-bit text console.
- Network: the kernel has the sockets and TUN, there is no network device yet (the Wi-Fi module of the board is not used; a network over it is the next phase).
- Sound for Linux: the board passes its line in (Mini / Mini G: also the SAM2695 synth) to the outputs, Linux has no sound device.
- MIDI, tape: not used.

## How the core works

- `src/rtl/lx_soc.v`: the VexRiscv-SMP cluster of LiteX (CPU, CLINT, PLIC; generated once, `src/rtl/vexriscv_smp`), the bus, the SDRAM (`lx_sdram.v`, 32 MB), the loader of the firmware (OpenSBI and the DTB from the `.kg`, the kernel from the OSD item Kernel).
- `lx_uart.v` (the LiteX UART registers, bytes to the USB serial), `lx_fb.v` / `lx_video.v` (the frame, simple-framebuffer mono1), `lx_ps2.v` (the Altera PS/2 registers, the keyboard bytes of the firmware), `lx_blk.v` (the disk), `lx_rtc.v` (the clock).
- `src/dts/karabas.dts`: the device tree. `src/br`: the buildroot setup (`configure.sh`), the kernel config (`mkconfig.sh` → `linux.config`), the drivers `kgblk` and `rtc-karabas` (`drivers/`, `mkpatch.sh` → `linux-patches/`), `/init` of the RAM root (`board/post-build.sh`), the RAM root cut down to busybox (`board/post-fakeroot.sh`).
- `docs/PLAN.md` (Russian): the phases, the measurements, the decisions.

## Building

Needed: Xilinx ISE 14.7, Python 3, `dtc`; for the software buildroot 2026.02.3, the external tree of [linux-on-litex-vexriscv](https://github.com/litex-hub/linux-on-litex-vexriscv) (25a4a02) and its host packages; Verilator and the xPack riscv-none-elf-gcc for the tests.

```
src/br/configure.sh <buildroot> <output>        # then: make -C <buildroot> O=<output>
cd src
make rom image disk BR_OUT=<output>              # roms/ (OpenSBI, DTB), ../build/linux.img, ../build/root.img
make go mini minig                               # the bitstreams and linux.kg
```

Tests: `src/sim/run_sbi.sh` (Verilator: OpenSBI on the SoC RTL, 4 s), `src/tools/qemu_boot.sh` (the kernel and the RAM root in qemu-system-riscv32 with the ISA of the CPU), `src/tools/qemu_apps.py` (the programs of the disk image in qemu: versions, tmux, the mc and vim screens).

## Licence and sources

Our sources: GPL-3.0 (LICENSE). Imported parts keep their licences: VexRiscv MIT, LiteX and linux-on-litex-vexriscv BSD-2, the drivers in `src/br/drivers` GPL-2.0 (they are kernel code). The binaries of a release contain Linux and busybox (GPL-2.0), musl (MIT), OpenSBI (BSD-2), and `root.img` also the programs with their own licences (mc, nano GPL-3.0, vim Vim, curl curl, mbedTLS Apache-2.0 and others, the full list in `manifest.csv`): the complete sources with all patches are the `legal-info` archive of the same release (buildroot `make legal-info`).
