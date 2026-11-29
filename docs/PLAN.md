# Linux для Karabas Go / Mini / Mini G — план

## Цель

Настоящий Linux (ядро с MMU) на софт-CPU RISC-V в XC6SLX25, userland из buildroot (busybox, musl/uclibc),
текстовая консоль: сначала через USB CDC, потом на экране (HDMI / VGA) с USB-клавиатурой. Без GUI.

## Исходные данные (2026-11-29)

- Плата: XC6SLX25 (~15k LUT6, 52 RAMB16), SDRAM 32 MB (16 бит), SRAM 4 MB (асинхронная, своя шина),
  RP2040 (kg_mcu: клавиатура / мышь, файлы с SD через FL и img_sdc, RTC, USB CDC), ESP32 на Go и Mini G.
- **linux-on-litex-vexriscv** (litex-hub, BSD-2, 25a4a02 от 2026-11-23): Linux 6.12 + OpenSBI 1.3.1 (форк litex-hub,
  платформа `litex/vexriscv`) + buildroot на **VexRiscv-SMP**, вариант `linux` (rv32ima, без C и FPU, ABI ilp32).
  Требования README: 32 MB RAM и UART.
- Среди готовых плат есть **MiniSpartan6** (`scarabhardware_minispartan6`): Spartan-6 LX25 + SDRAM AS4C16M16 32 MB
  (16 бит, как у нас), sys_clk 80 MHz, GENSDRPHY 1:1, L2 2 KB, память по Wishbone. По сути это наша конфигурация.
  Для неё берётся готовый Verilog `VexRiscvLitexSmpCluster_Cc1_Iw32Is4096Iy1_Dw32Ds4096Dy1_ITs4DTs4_Ood_Wm`
  (pythondata-cpu-vexriscv_smp 0b753ec): 1 ядро, I$ / D$ 4 KB, TLB 4+4, вся память через шину `peripheral`
  (Wishbone), CLINT и PLIC внутри кластера. sbt не нужен.
- Карта загрузки (images/boot_ram0.json): Image 0x40000000, dtb 0x40ef0000, opensbi 0x40f00000,
  rootfs.cpio.gz 0x41000000 (main_ram = SDRAM с 0x40000000).
- Донор по плате: core-doom (VexRiscv + SDRAM с заполнением строк кэша, загрузка 15 MB через FL ~25 с = 0.6 MB/s,
  кадр в SRAM, сектора SD через img_sdc, `mktops.py` для Go / Mini).

## Решения (Claude, пока не подтверждены пользователем)

- **Вариант A (гибрид)**: SoC вокруг VexRiscv-SMP генерирует LiteX (CPU, контроллер SDRAM, CSR, UART, таймер) —
  **разово**, сгенерированный Verilog коммитится в репо; LiteX не участвует в `make minig`. Вокруг — наш top
  с kg_mcu, hdmi_tx, OSD. Если LiteX под ISE не пойдёт — вариант B (свой SoC), но с раскладкой CSR LiteX,
  чтобы подошли штатные драйверы ядра и DTS.
- Загрузка: Image + dtb + opensbi + initramfs через FL в SDRAM, CPU в сбросе до конца загрузки, затем старт
  с OpenSBI (LiteX BIOS не нужен или минимальный в ROM).
- Консоль: liteuart → kg_mcu → USB CDC. Экран: `simple-framebuffer` в SRAM + fbcon. Клавиатура: регистр,
  совместимый с `altera_ps2` (serio) → atkbd. Диск: свой маленький драйвер `kgblk` поверх img_sdc.
- Buildroot 2026.02.3 (LTS) + BR2_EXTERNAL из linux-on-litex-vexriscv, toolchain внутренний (готового rv32ima ilp32
  нет: Bootlin даёт только ilp32d с C).

## Фазы

- **Ф0 — замеры без железа** (ветка `f0-measure`):
  - Ф0.1 XST кластера VexRiscv-SMP на xc6slx25-2: LUT / RAMB16 / Fmax.
  - Ф0.2 buildroot: toolchain, ядро 6.12, OpenSBI, rootfs; размеры Image / initramfs.
  - Ф0.3 быстрый тест того же ядра и initramfs в `qemu-system-riscv32 -M virt -m 32M` без C / F / D
    (проверка ISA и того, что 32 MB хватает; DT и драйверы другие).
  - Ф0.4 LiteX-SoC под xc6slx25 (ISE): генерация Verilog, XST + PAR SoC без наших модулей, тайминги на 80 MHz.
  - Ф0.5 (по разрешению пользователя, долго) загрузка Linux в Verilator-симуляции SoC.
- **Ф1 — Mini G**: наш top (базовый набор плат: пики звука в MCU, tape in/out, MIDI_TX, ADC, FT_CLK_OUT всегда),
  загрузка через FL, shell по USB CDC. map -t 2.
- **Ф2 — экран и клавиатура**: simplefb в SRAM через hdmi_tx, fbcon, клавиатура PS/2 → atkbd, OSD поверх.
- **Ф3 — диск**: `kgblk` поверх img_sdc, постоянный ext4-root в файле-образе на SD.
- **Ф4 — RTC и прочее**: часы из kg_mcu; сеть через ESP32 (SLIP) на Go / Mini G — по желанию.
- **Ф5 — Go / Mini**, релиз.

## Лицензии

Ядро, busybox и buildroot — GPL: в .kg с ядром и rootfs нужны исходники / `make legal-info`. Решение по формату
релиза (бинарь rootfs в .kg или отдельный ассет) — за пользователем до первого релиза.

## Замеры Ф0

(заполняется)
