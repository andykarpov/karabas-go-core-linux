# Linux for Karabas Go / Mini / Mini G

[Русская версия](README.ru.md)

Real Linux (with an MMU) on the Karabas Go board family (Xilinx Spartan-6 XC6SLX25): a VexRiscv-SMP soft CPU (RV32IMA, Sv32 MMU, 75 MHz, 8 KB 2-way caches) runs OpenSBI, Linux 6.12 and a buildroot userland (busybox, musl) and programs on the disk image (mc, vim, nano, less, htop, tmux, links, curl, wget, ssh) with a text console on the screen and on the USB serial port of the board, a USB keyboard, a root file system on an image file on the SD card, the clock of the board and a network over the Wi-Fi module of the board (ESP8266). The screen is a colour framebuffer (8 bits a pixel, 256 colours); there is no X / graphics desktop.

| Board | Video | Sound |
|---|---|---|
| Karabas Go | VGA | I2S DAC (PCM5102): the line in only |
| Karabas Mini | HDMI | HDMI, analog output (sigma-delta) |
| Karabas Mini G | HDMI | HDMI, I2S DAC |

Status: checked on Mini G (the boot, the screen and USB consoles, the keyboard, the root on the SD image and its files kept over a reset, the clock, the programs of the disk image, the network over the ESP8266: HTTP and HTTPS). The Go and Mini builds have not been run on a board yet.

Contents: [Getting started](#getting-started) · [The disk](#the-disk) · [Consoles and keys](#consoles-and-keys) · [The clock](#the-clock) · [The network](#the-network) · [What is not there](#what-is-not-there) · [How the core works](#how-the-core-works) · [Building](#building) · [Licence and sources](#licence-and-sources)

## Getting started

1. From the GitHub release take `linux.kg`, `linux.img` and `root.img`.
2. Copy `linux.kg` to the root of the SD card, `linux.img` and `root.img` to the directory `/linux`.
3. Choose Linux in the core menu. The firmware loads `/linux/linux.img` (the kernel with a built-in RAM root, 6.5 MB: about 10 s), then the kernel log runs on the screen and `karabas login:` comes up after about 20 s.
4. Log in as `root` (no password; the machine is `karabas`). The shell is bash with a colour prompt (the exit code of the last command in red) and a colour `ls`, `less` and `vim` by default: `/etc/profile.d/karabas.sh`. The RAM root (no `root.img`) has the busybox ash.

## The disk

- `/linux/root.img` (the OSD item **Disk**) is an ext4 image: when it is there, it becomes the root file system (`/dev/kgblk0`), and what is written to it stays on the SD card. Without it the system runs from RAM: busybox only there (vi, less and the other applets), nothing kept.
- Another image can be chosen in the OSD (`/linux/*.img`). A new empty one on Linux: `truncate -s 256M my.img && mkfs.ext4 my.img`, then copy the files of `root.img` into it, or use it as a second disk (mount it after choosing it).
- Writes are slow (about 100 KB/s: each sector goes through the firmware). Type `sync` before switching the board off or loading another core: the last seconds of writes may otherwise not be on the card yet (ext4 keeps the file system consistent anyway).
- The programs on `root.img` (256 MB, about 45 MB used): `mc`, `vim`, `nano`, `less`, `htop`, `tmux`, `links`, `curl` (HTTPS, mbedTLS), `wget` (GNU, HTTPS with OpenSSL), `ssh`, `mkfs.ext4` and the other e2fsprogs. The disk reads slowly (about 280 KB/s), so the first start of a program is long: mc about 8 s, vim about 15 s; the next start comes from the cache (mc 0.4 s).
- `kgroot=0` in the kernel command line (`src/dts/karabas.dts`) keeps the root in RAM even with an image.

## Consoles and keys

- The screen: 640 × 480, 80 × 30 characters in 16 colours (the Linux framebuffer console, tty1: `ls`, the bash prompt, mc and vim in colour), with the USB keyboard of the board (key repeat by the kernel; no visible bell). The frame (8 bits a pixel through a palette of 256 colours, `/dev/fb0`) is in the SRAM of the board; the console scrolls by moving the start line of the frame. A new `linux.kg` needs the `linux.img` of the same release (the device tree is in the `.kg`).
- UTF-8 and Cyrillic on the screen console: an 8 × 16 font of 256 glyphs with a Unicode table (CyrSlav-VGA16: Latin, Cyrillic, box drawing for mc), `LANG=C.UTF-8`. The keyboard has a us / ru layout: **Ctrl+Shift** switches it, CapsLock works in both. The font and the layout are in `linux.img`, the UTF-8 busybox and `LANG` in `root.img`: take both from the same release.
- The USB serial port of the board (on a Linux host the `-if02` port, any speed): the serial console (ttyLXU0) with its own login, `TERM=xterm-256color`: mc, htop and vim draw in 256 colours (the terminal on the PC must be xterm-compatible; else `export TERM=vt100`). The port of the board reconnects every few seconds under load: a terminal that reopens it is handier (`src/tools/serial_log.py` does that for logs).
- **Menu+F12** (the OSD item Reset): restarts OpenSBI and Linux; the kernel stays in memory, it is not loaded again.

## The clock

The time comes from the clock of the board at boot; `hwclock -w` writes the system time back to it. The clock of the board keeps local time, Linux takes it as UTC: `date` shows the right hours with "UTC".

## The network

The network needs `root.img` (the RAM root has none). The Wi-Fi module of the board (an ESP8266 with its stock AT firmware) joins the network set up in the boot menu (**Setup → Wi-Fi**): nothing to set up in Linux.

- At boot `/etc/init.d/S45kgnet` starts `kgnet` (it resets the module, moves its port to 921600 baud and serves SOCKS5 on 127.0.0.1:1080) and `hev-socks5-tunnel` (the `tun0` interface, the default route through it). When the network is ready (a few seconds after the boot), `network: up` comes on the console.
- The module resolves the names itself: the Linux DNS points to an address of the tunnel (198.18.0.2), `nslookup` and `ping` tell nothing.
- Outgoing TCP connections only, 5 at most at a time; no incoming connections, no UDP (but DNS).
- Speed: about 45 KB/s down. An HTTPS handshake takes 15–25 s (the crypto at 75 MHz).
- Programs: `curl`, `links`, `wget` (all with HTTP and HTTPS, the certificates checked against `/etc/ssl/certs`), `ssh` / `scp` (the dropbear client; no server). The RAM root (no `root.img`) has the busybox `wget` only, without HTTPS.
- `/etc/default/kgnet`: `KGNET_ARGS="-b 115200"` for another speed of the module port, `-v` for a verbose log. Logs: `/var/log/kgnet.log`, `/var/log/hev.log`. Restart: `/etc/init.d/S45kgnet restart`.
- Stopping the network resets the module, so the Wi-Fi menu and the other cores work with it as usual after Linux.

## What is not there

- Graphics: the text console has the 16 colours of the Linux VT (programs may draw on `/dev/fb0` in 256); a 256-colour terminal on the screen is a later step.
- Incoming connections and UDP (but DNS): the network goes through the AT commands of the module, see [The network](#the-network).
- Sound for Linux: the board passes its line in (Mini / Mini G: also the SAM2695 synth) to the outputs, Linux has no sound device.
- MIDI, tape: not used.

## How the core works

- `src/rtl/lx_soc.v`: the VexRiscv-SMP cluster of LiteX (CPU, CLINT, PLIC; generated once, `src/rtl/vexriscv_smp`), the bus, the SDRAM (`lx_sdram.v`, 32 MB), the loader of the firmware (OpenSBI and the DTB from the `.kg`, the kernel from the OSD item Kernel).
- `lx_uart.v` (the LiteX UART registers, bytes to the USB serial), `lx_sram.v` / `lx_video.v` (the frame in the board SRAM, 8 bpp, palette, start line: the `kgfb` driver), `lx_ps2.v` (the Altera PS/2 registers, the keyboard bytes of the firmware), `lx_blk.v` (the disk), `lx_rtc.v` (the clock); a second `lx_uart` with `lx_serial.v` (8N1, the speed in a register) is the port of the Wi-Fi module (ttyLXU1), its CTS comes from the fill of the receive FIFO.
- `src/dts/karabas.dts`: the device tree. `src/br`: the buildroot setup (`configure.sh`), the kernel config (`mkconfig.sh` → `linux.config`), the drivers `kgblk` and `rtc-karabas` (`drivers/`, `mkpatch.sh` → `linux-patches/`), `/init` of the RAM root (`board/post-build.sh`), the RAM root cut down to busybox (`board/post-fakeroot.sh`), our packages (`external/`: `kgnet`, SOCKS5 over the AT commands of the ESP8266, and `hev-socks5-tunnel`).
- `docs/PLAN.md` (Russian): the phases, the measurements, the decisions.

## Building

Needed: Xilinx ISE 14.7, Python 3, `dtc`; for the software buildroot 2026.02.3, the external tree of [linux-on-litex-vexriscv](https://github.com/litex-hub/linux-on-litex-vexriscv) (25a4a02) and its host packages; Verilator and the xPack riscv-none-elf-gcc for the tests.

```
src/br/configure.sh <buildroot> <output>        # then: make -C <buildroot> O=<output>
cd src
make rom image disk BR_OUT=<output>              # roms/ (OpenSBI, DTB), ../build/linux.img, ../build/root.img
make go mini minig                               # the bitstreams and linux.kg
```

Tests: `src/sim/run_sbi.sh` (Verilator: OpenSBI on the SoC RTL, 4 s), `src/tools/qemu_boot.sh` (the kernel and the RAM root in qemu-system-riscv32 with the ISA of the CPU), `src/tools/qemu_apps.py` (the programs of the disk image in qemu: versions, tmux, the mc and vim screens), `src/tools/kgnet_test.sh` (kgnet on the PC against the module emulator `fake_esp.py`: downloads, 5 links, upload), `src/sim/tb_esp_uart.v` (iverilog: the module UART), `src/sim/tb_video.v` (iverilog: the SRAM controller and the video with a model of the SRAM).

## Licence and sources

Our sources: GPL-3.0 (LICENSE). Imported parts keep their licences: VexRiscv MIT, LiteX and linux-on-litex-vexriscv BSD-2, the drivers in `src/br/drivers` GPL-2.0 (they are kernel code). The binaries of a release contain Linux and busybox (GPL-2.0), musl (MIT), OpenSBI (BSD-2), and `root.img` also the programs with their own licences (mc, nano GPL-3.0, vim Vim, curl curl, wget GPL-3.0, mbedTLS and OpenSSL Apache-2.0, dropbear and hev-socks5-tunnel MIT and others, the full list in `manifest.csv`): the complete sources with all patches are the `legal-info` archive of the same release (buildroot `make legal-info`).
