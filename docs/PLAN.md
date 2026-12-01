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

### Изменение после Ф0.4 (2026-11-29, Claude): вариант «B с раскладкой LiteX»

- LiteDRAM (контроллер SDRAM LiteX) инициализирует SDRAM **программно** (`sdram_init()` в BIOS через DFII):
  без BIOS SoC Ф0.4 не стартовал бы. Вместо LiteDRAM берём **наш `mm_sdram`** (core-maximite / core-doom):
  сам инициализируется, Wishbone-слейв с burst-чтением строки кэша (CTI 010), проверен на платах, и в mm_soc
  к нему уже подключён загрузчик FL (байты с LD_READY, CPU в сбросе на время загрузки).
- Из LiteX берём только **кластер VexRiscv-SMP** (Verilog, сгенерирован sbt; внутри CPU + CLINT + PLIC, вся память
  через одну Wishbone-шину `peripheral`), вектор сброса 0x40f00000. Остальное — своё и маленькое:
  - декодер Wishbone: 0x40000000..0x41ffffff → mm_sdram (32 MB), 0xf0001000 → UART;
  - `kg_liteuart`: регистры как у liteuart LiteX (rxtx 0x00, txfull 0x04, rxempty 0x08, ev_status 0x0c,
    ev_pending 0x10, ev_enable 0x14, txempty 0x18, rxfull 0x1c; прерывание PLIC 1) — штатный драйвер ядра
    `litex,liteuart`; байты ↔ порт 0 kg_mcu2 (USB CDC), без последовательной линии;
  - DTS пишем руками из сгенерированного LiteX (`build/karabas_ms6/*.dts`): память, cpu (rv32ima, sv32,
    timebase = clk_sys), CLINT, PLIC, liteuart; bootargs `console=liteuart earlycon=liteuart,0xf0001000`.
- `mm_sdram` читает строку 32 B (16 полуслов); у кластера строка 64 B → параметр длины burst (32 полуслова).
- Частота: 75 MHz (VCO 750, как maximite: 25 MHz пиксели, 125 MHz HDMI), а не 80. timebase и делители — от 75.
- **Загрузка (решение пользователя 2026-11-29): файл на SD + автозагрузка.** В .kg (`roms`) только OpenSBI и
  dtb (килобайты); ядро — один файл `/linux/linux.img` на SD, пункт OSD `FL` с `"autoload": true` (как WAD в doom),
  сменить можно из OSD. Образ — ассет релиза, не в git. Мой план для формата: initramfs встроен в Image
  (CONFIG_INITRAMFS_SOURCE), тогда файл один и адрес initrd в DT не нужен.

## Фазы

- **Ф0 — замеры без железа** (ветка `f0-measure`):
  - Ф0.1 XST кластера VexRiscv-SMP на xc6slx25-2: LUT / RAMB16 / Fmax.
  - Ф0.2 buildroot: toolchain, ядро 6.12, OpenSBI, rootfs; размеры Image / initramfs.
  - Ф0.3 быстрый тест того же ядра и initramfs в `qemu-system-riscv32 -M virt -m 32M` без C / F / D
    (проверка ISA и того, что 32 MB хватает; DT и драйверы другие).
  - Ф0.4 LiteX-SoC под xc6slx25 (ISE): генерация Verilog, XST + PAR SoC без наших модулей, тайминги на 80 MHz.
  - ~~Ф0.5 загрузка Linux в Verilator~~ — пропущена (пользователь 2026-11-29: «сразу Ф1»); к симуляции
    возвращаемся, только если на плате не взлетит.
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

### Ф0.1 XST CPU (2026-11-29)

`src/rtl/vexriscv_smp/xst_alone.sh`, кластер `Cc1_Iw32Is4096Iy1_Dw32Ds4096Dy1_ITs4DTs4_Ood_Wm` один, xc6slx25-2,
Speed: **4866 LUT (32 %), 3630 FF, 4 RAMB16, 4 DSP48A1, оценка XST 91 MHz** (критический путь dataCache stageB →
CSR sstatus). LiteX для mini_spartan6 сам сгенерировал вариант `_Hb1` того же кластера (sbt).

### Ф0.2 buildroot (2026-11-29)

Buildroot 2026.02.3 + BR2_EXTERNAL linux-on-litex-vexriscv 25a4a02, defconfig `litex_vexriscv_defconfig` как есть
(у mini_spartan6 сгенерированный defconfig совпадает с ним) + фрагмент ядра `src/br/linux-qemu.fragment` (8250).
glibc 2.42, gcc 14.3, Linux 6.12, OpenSBI 1.3.1 (litex). Сборка 1 ч 25 мин (nice 19, -j3, хост загружен).

- Image **8.9 MB** (код 6.8 MB), rootfs.cpio.gz **5.1 MB** (11.1 MB распакованный: glibc 3.3 MB, libm 1.3 MB,
  openssl + pppd ~5 MB), fw_jump.bin 258 KB.

### Ф0.3 qemu (2026-11-29)

`src/tools/qemu_boot.sh`: `qemu-system-riscv32 -M virt`, CPU rv32ima (C / F / D / Zb* / Zfa выключены),
OpenSBI v1.6 generic rv32 (собран кросс-gcc buildroot: в Ubuntu только rv64, xPack bare-metal не умеет PIE).

- **Приглашение `login:` через 4 с** (TCG) — ISA и ядро годятся.
- В qemu ядро rv32 грузится на +4 MB (выравнивание), эти 4 MB Linux не видит, поэтому `-m 36M` ≈ наши 32 MB
  (у LiteX ядро с самого начала SDRAM, OpenSBI 512 KB сверху): Memory 17956K/32768K available, 14.4 MB reserved
  (ядро + initrd). Грузится, но initramfs 11 MB съедает почти всё.
- `-m 32M` в qemu (= 28 MB) — паника OOM при распаковке initramfs.
- Вывод: для 32 MB нужен тощий rootfs (musl или uclibc, без openssl / pppd, ~2–3 MB), ядро урезать под нашу
  плату (без liteeth / mmc / i2c / spi / pwm / hwmon, без SMP); в Ф3 root на SD освобождает память под initramfs.

### Ф0.4 ISE SoC LiteX на xc6slx25-2 (2026-11-29)

`src/tools/ise_ref.sh` (XST, map -t 2, PAR, trce; деталь -3 → -2), SoC от `make.py` linux-on-litex.

- **mini_spartan6 как есть — не влезает**: 17 433 LUT (115 %), 44 RAMB16. Главное — BIOS-ROM 40 KB, который XST
  сделал распределённым ПЗУ (10101x32, ~5k LUT); плюс framebuffer LiteX и litesdcard. На -3 было бы то же —
  цель в linux-on-litex, видимо, давно не собиралась.
- **karabas_ms6** (патч `src/tools/linux-on-litex-karabas_ms6.patch` к boards.py): тот же SoC без ROM и
  встроенной SRAM, без framebuffer / sdcard, только UART; `cpu_reset_address` 0x40f00000 = сразу OpenSBI в SDRAM
  (fw_jump litex/vexriscv: FW_JUMP_ADDR 0x40000000, FW_JUMP_FDT_ADDR 0x40ef0000 — регистры от BIOS не нужны).
  Итог: **5 406 LUT (35 %), 5 400 FF, 2 305 slices (61 %), 5 RAMB16 + 16 RAMB8, 4 DSP; sys 80 MHz — тайминги
  сходятся на -2** (sys 12.123 из 12.5 ns, score 0). Сборка 5.5 мин.
- Значит, место под нашу обвязку (kg_mcu, hdmi_tx, OSD, видео из SRAM, PS/2, kgblk) есть: ~9.5k LUT. Запас по
  частоте маленький (0.38 ns): с обвязкой возможно придётся 75 MHz (VCO 750 от 50 MHz, как doom / maximite).
- Загрузка без BIOS: MCU кладёт Image / dtb / opensbi / initramfs по адресам boot.json и отпускает сброс CPU.

### Ф0.2b тощий rootfs (2026-11-29)

`src/br/configs/karabas_linux_defconfig` (upstream + musl 1.2.6, без pppd / openssl), сборка 1 ч 11 мин.

- rootfs.cpio **2.1 MB** (gz 1.15 MB) вместо 11.1 MB; Image тот же 8.9 MB (ядро ещё не урезано).
- qemu: `-m 36M` (= наши 32 MB) — Memory 21812K/32768K available, login за 3 с, после входа
  `free`: total 23.7 MB, **free 17.4 MB**, available 16.6 MB. Грузится даже `-m 32M` (= 28 MB).
- Вывод: 32 MB хватает с запасом; урезание ядра (Ф1) даст ещё ~2–3 MB.

## Итог Ф0

Linux на VexRiscv-SMP для LX25 реален: SoC без BIOS 35 % LUT и 80 MHz на -2, ядро + musl-rootfs работают на ISA
нашего CPU в 32 MB. Ф1 — по схеме «B с раскладкой LiteX» (выше), Mini G, загрузка файлом с SD.

## Ф1 — Mini G (2026-11-29, ветка f1-minig)

- RTL: `lx_soc.v` (кластер VexRiscv-SMP с вектором сброса 0x40f00000, декодер Wishbone, арбитр SDRAM CPU / загрузчик,
  сброс CPU до первой загрузки ядра), `lx_sdram.v` (mm_sdram с burst 64 B = 32 READ), `lx_uart.v` (регистры liteuart,
  события уровнем, байты ↔ порт 0 kg_mcu2), `lx_video.v` (640x480, тёмно-синее поле пока CPU работает), `lx_audio.v`
  (АЦП → DAC / HDMI, пики в MCU), `karabas_minig_top.v` (из core-maximite). DTS `src/dts/karabas.dts` (75 MHz).
- Быстрый тест `src/sim/run_sbi.sh` (4 с): OpenSBI в Verilator, dtb через загрузчик, заглушка получает a1 = 0x40ef0000.
  С настоящим ядром (`--pre build/linux.img@0`) за 31.6 M тактов (1.5 мин) доходит до `Memory: 21364K/32768K`.
- Сборка Mini G (map -t 2): **6 845 LUT (45 %), 2 937 slices (78 %), 6 RAMB16, 4 DSP, тайминги на 75 MHz сходятся.**
- Образ: initramfs встроен в Image (`BR2_TARGET_ROOTFS_INITRAMFS`), `make image` → `build/linux.img` 10.1 MB;
  linux.kg 1 MB (OpenSBI + dtb в roms).
- **Плата (Mini G, 2026-11-29): Linux грузится.** /linux/linux.img по автозагрузке FL, `buildroot login:` на USB CDC
  (-if02), вход root, `uname`: Linux 6.12.0 riscv32, cpuinfo rv32ima_zicsr_zifencei sv32, `free`: 23.2 MB total,
  17.6 MB free. dmesg: Run /init на 5.8 с, liteuart на прерывании (irq 12), clocksource riscv 75 MHz.
- Известное: USB CDC платы переподключается каждые несколько секунд (как у других ядер с активной SDRAM: sega,
  archie), байты при этом иногда теряются; `src/tools/serial_log.py` переоткрывает порт. Загрузочный лог до /init
  на консоль не попал (ядро грузилось до того, как подключился логгер; буфер порта 256 байт).

## Ф2 — экран и клавиатура (2026-11-30, ветка f2-screen)

- `lx_fb.v`: кадр 640x480x1 бит в BRAM (38400 байт, 4 байтовые дорожки), Wishbone-слейв на 0x50000000, второй порт
  для видео на clk_pix. Linux: `simple-framebuffer` формата `mono1` (FB_VISUAL_MONO10, 1 = белый) + fbcon на tty1.
  Порядок пикселей ядра little-endian: левый пиксель байта — бит 0 (сначала сделал бит 7 — на плате каждый символ был
  зеркальным, пользователь заметил «шрифты наизнанку»).
- `lx_video.v`: пиксели из lx_fb (конвейер 2 такта), белый E0E0E0 на чёрном, чёрный пока CPU в сбросе.
- `lx_ps2.v`: регистры Altera UP PS/2 (`altr,ps2-1.0`, драйвер altera_ps2 + atkbd), байты set 2 от kg_mcu2;
  ответы на команды atkbd (FF → FA AA, F2 → FA AB 83, ED / F3 / F0 с аргументом, EE эхо, прочие FA). PLIC 2.
- Ядро: фрагмент `src/br/linux-karabas.fragment` (VT, fbcon, шрифт 8x16, монохромный логотип, SERIO_ALTERA_PS2);
  getty на tty1 — `src/br/board/post-build.sh`; конфигурация buildroot одной командой `src/br/configure.sh`.
  bootargs `console=tty0 console=liteuart`: сообщения ядра на обе консоли, вход и с экрана, и по USB serial.
- Mini G: 7 095 LUT (47 %), 79 % slices, 38 RAMB16 (73 %: XST строит дорожку 9600x8 как 16K = 8 блоков; можно
  20, если разбить дорожку на 8K + 2K — когда понадобится место), тайминги на 75 MHz сходятся.
- **Плата (2026-11-30): консоль на HDMI, пингвин, вход root с USB-клавиатуры, `uname -a` — работает.**
  /init на 8.5 с (вывод на экран замедляет загрузку; без fbcon было 5.8 с).

## Ф3 — диск (2026-11-30, ветка f3-disk)

- `lx_blk.v` (из mm_blk core-maximite): Wishbone на 0xf0003000, буфер сектора 512 байт (kg_tdpram), LBA / CMD /
  STAT / SIZE / MOUNTS / IRQ_EN, прерывание по концу запроса (PLIC 3); образ — слот 1 файлового монтировщика
  kg_mcu2 (пункт OSD `F` «Disk», `/linux/root.img`; слот 0 у FL «Kernel», один номер на два пункта check_osd не даёт).
- Драйвер `kgblk` (`src/br/kgblk/kgblk.c`, в ядро — патчем `src/br/linux-patches/0001-block-kgblk-karabas-disk.patch`
  через BR2_LINUX_KERNEL_PATCH): bio-драйвер, сектор за сектором, ожидание по прерыванию, раз в 2 с проверяет размер
  образа (другой файл в OSD → новая ёмкость). `/dev/kgblk0`, DT `karabas,blk`.
- `/init` в initramfs (`src/br/board/post-build.sh`): ext4 на /dev/kgblk0 → `switch_root` на него, иначе корень в
  RAM (тот же rootfs); `kgroot=0` в bootargs — всегда RAM. Образ диска — `make disk` → `build/root.img`
  (rootfs.ext4 buildroot, 60 MB).
- lx_fb: дорожки 8K + 2K вместо 16K → 20 RAMB16 вместо 32. С 32 блоками при 82 % slices PAR застрял в фазе 4
  (снят); теперь: **7 644 LUT (50 %), 3 078 slices (81 %), 26 RAMB16, тайминги на 75 MHz сходятся.**
- **Плата (2026-11-30): корень на диске.** `EXT4-fs (kgblk0): mounted ... r/w`, `df`: /dev/kgblk0 51.1M на /;
  файл в /root пережил Reset ядра из OSD (журнал ext4 восстановился). Запись ~100 KB/s (dd 512 KB с fsync за 5 с).
  Reset (Menu+F12) перезапускает OpenSBI и ядро из SDRAM без повторной загрузки Image — работает.

## Решение по GPL (пользователь, 2026-11-30)

Исходники GPL — архив `make legal-info` buildroot (исходники ядра, busybox, musl, патчи, лицензии) ассетом релиза
рядом с linux.img / root.img.

## Ф4 — урезанное ядро и часы (2026-11-30, ветка f4-trim)

- Ядро из `tinyconfig` + `src/br/linux-min.fragment` → `src/br/linux.config` (`src/br/mkconfig.sh` проверяет, что
  каждая опция фрагмента вышла как задано); buildroot берёт его вместо linux.config linux-on-litex.
  EFI выключен (он включал RISCV_ISA_C). Код ядра 3.2 MB вместо 6.8, Image (с initramfs) 6.5 MB вместо 10.3.
- Initramfs без сжатия: gzip экономил 1 MB загрузки (~1.6 с), распаковка стоила ~1.3 с; проще без него.
- `initcall_debug` на плате: **`pty_init` 3.9 с** (256 пар старых BSD pty) → `# CONFIG_LEGACY_PTYS is not set`;
  проба невыровненного доступа 0.18 с → `RISCV_SLOW_UNALIGNED_ACCESS`. Вывод лога на экран стоит ~1.8 с (`quiet`
  даёт /init на 6.25 с против 8.06), лог оставлен.
- **Итог на плате: /init на 5.1 с (было 8.5 с с fbcon / 9.4 с первой урезанной сборки), свободно 22 MB из 27.6.**
- Часы: `lx_rtc.v` (регистры DS1307 kg_mcu2, `rtc_mode 1`, ENABLE_RTC + COALESCE) на 0xf0004000 и драйвер
  `rtc-karabas` (`src/br/drivers`); ядро ставит время при загрузке (`setting system clock to 2026-11-30T01:43:17`),
  `hwclock -w` пишет обратно. Часы платы — местное время, Linux считает его UTC (date показывает верные часы
  с пометкой UTC).
- Драйверы одним патчем: `src/br/mkpatch.sh` (база — архив ядра + патчи linux-on-litex для drivers/block|rtc:
  0019 LiteSATA меняет drivers/block/Makefile). mono1 в simplefb — патч linux-on-litex 0022 (не апстрим).
- DTS: убран reserved-memory для OpenSBI (OpenSBI сам добавляет mmode_resv0/1; было «OVERLAP DETECTED»).
- Mini G: 8 234 LUT (54 %), 3 288 slices (87 %), 26 RAMB16, тайминги на 75 MHz сходятся.

## Ф5 — Go / Mini (2026-11-30, ветка f5-boards)

- Топы Go и Mini: `src/tools/mktops.py` делает их из топа Mini G (по образцу core-maximite: видео VGA на Go,
  HDMI + сигма-дельта на Mini, разводка ЦАП / АЦП / MIDI / FT_CLK_OUT своей платы). README на английском и русском.
- Mini: 8 061 LUT (53 %), 3 248 slices (86 %), 26 RAMB16, тайминги на 75 MHz сходятся с `-t 2`.
- Go: с `-t 2` PAR развёл, но не держал 75 MHz (−0.47 нс, один путь CPU: сумматор → dcache с сетью 8.8 нс через
  кристалл; PAR −ol high −xe c больше часа не улучшал), `-t 3` −0.71 нс (MulDiv). **`-t 4`: сходится**, 6 710 LUT
  (44 %), 2 220 slices (59 %); `MAP_T_go ?= 4` в Makefile.
- `linux.kg` с тремя платами: Mini G проверена на плате (загрузка, корень на `/linux/root.img`, вход на экране и по
  USB); Go и Mini на платах не запускались.
- legal-info для релиза: `README`, `buildroot.config`, `manifest.csv`, `licenses/`, `sources/` (исходники ядра с
  патчами linux-on-litex и нашим `0001-karabas-drivers.patch`, busybox, musl, gcc, OpenSBI) без host-sources, 248 MB.

## Решения пользователя (2026-11-30, после релиза 26113001)

- Порядок: **Ф6 — программы** (mc и прочее), **Ф7 — сеть**.
- Сеть — вариант А: прошивка ESP8266 остаётся стандартной AT (CRISS и настройка Wi-Fi в меню работают как
  раньше); в FPGA второй UART (`lx_uart`) на ESP, в Linux демон: `tun0` + tun2socks → SOCKS-сервер → `AT+CIPSTART`
  / `CIPSEND` (до 5 соединений, DNS через `AT+CIPDOMAIN`, без входящих). Скорость UART ESP поднимается до
  **921600 через `AT+UART_CUR`** (не сохраняется во flash ESP: после сброса снова 115200).

## Ф6 — программы (план)

- Два корня: `linux.img` — маленький initramfs (busybox, musl, `/init`, getty), всё остальное только в
  `root.img` (ext4, 256 MB). Без образа система работает из памяти с одним busybox.
  Как: buildroot без `BR2_TARGET_ROOTFS_INITRAMFS`; post-image собирает малое дерево из `target/` и перелинковывает
  ядро с `CONFIG_INITRAMFS_SOURCE` на него (то же, что делает сам buildroot для initramfs, но со своим списком).
- Пакеты: mc (glib2, slang), nano, vim, less, htop, tmux, links, dropbear (клиент), wget, libcurl (curl) с TLS,
  e2fsprogs. Проверка: размеры, свободная память, время запуска mc с образа.
- Замер на Mini G (2026-11-30, релиз 26113001): чтение `/dev/kgblk0` после `drop_caches` — 4 MB за 14.7 с, **~280 КБ/с**
  (~1.8 мс на сектор: посекторный обмен с прошивкой; FL грузит ~650 КБ/с). Холодный запуск mc с glib ≈ 10–15 с.
  Ускорение (несколько секторов на запрос, если IMG kg_mcu2 позволяет) — отдельным пунктом, если будет мешать.
- Ядро: добавлены `NETDEVICES` + `TUN` (для Ф7, чтобы не трогать конфиг дважды); pty / futex / epoll / inotify уже были.

### Ф6 — итог (2026-11-30)

- Сделано иначе, чем в плане: buildroot собирает обычный initramfs, а `board/post-fakeroot.sh` чистит только дерево
  cpio (`.../buildroot-fs/cpio/target`): остаются busybox, musl, `/etc`, `/init`, ссылки апплетов busybox (vi, less
  и др., которые в полном дереве заменены пакетами, восстанавливаются по `busybox.links`). Ext4 собирается из полного
  дерева. Одна сборка, один legal-info. vim / less требуют `BR2_PACKAGE_BUSYBOX_SHOW_OTHERS`.
- Пакеты: mc, vim, nano, less, htop, tmux, links, curl (mbedTLS, ca-certificates), e2fsprogs. dropbear — в Ф7.
- Размеры: `linux.img` 6.4 MB (встроенный cpio 1.97 MB), `root.img` 256 MB (занято 36 MB).
- qemu: `src/tools/qemu_apps.py` (полное дерево как внешний initrd, 256M) — 13 проверок, все проходят.
- Mini G (2026-11-30): загрузка с `root.img` 256 MB, после `drop_caches` время запуска (`--version`): mc 8.3 с
  (повторно 0.4 с), vim 14.9 с, curl 7.4 с, links 6.2 с, tmux 3.8 с, htop 1.4 с, nano 1.2 с. Память после входа:
  свободно 11.8 MB + кэш 13.5 MB (available 23.4 MB из 27.7). mc на экране (tty2, `openvt`) рисует рамки, выход по
  F10 с клавиатуры платы.
- Узкое место — чтение диска (~280 КБ/с): ускорение `lx_blk` / прошивки — в бэклог.

## Ф7 — сеть через ESP8266 (план)

Что на плате (Mini G, 2026-11-30, через `AT+KARABAS=esp` в меню загрузки):
- AT 1.7.6.0 (NONOS SDK 3.0.6), `UART_DEF` 115200,8,1,0,**2** (CTS), Wi-Fi уже подключён (настройка в меню прошивки),
  `AT+CIPDOMAIN` работает (~4 с, пока идёт — `busy p...` на другие команды), `CIPRECVMODE` поддерживается.
- Пины одинаковы на трёх платах: `UART_RX` (J4, вход от ESP), `UART_TX` (J6, к ESP), `UART_CTS` (L5, выход FPGA:
  1 = стоп, как в zifi: приёмный FIFO > 1792). RTS нет: поток FPGA → ESP без управления.
- Сброс ESP: Mini G — прошивка дёргает GPIO29 при каждой загрузке ядра и при OSD Reset (ядро без линии сброса);
  Go / Mini — `ESP_RESET_N` из FPGA: ядро Linux даёт импульс при старте (как меню загрузки). Значит
  `UART_CUR=921600` и `CIPMUX` / `CIPRECVMODE` не переживают смену ядра: CRISS и меню Wi-Fi не страдают.

Шаги:
1. AT-опыты через `AT+KARABAS=esp` на 115200 (без сборки): `CIPMUX=1`, пассивный приём (`CIPRECVMODE=1`,
   `+IPD,<id>,<len>` / `AT+CIPRECVDATA`), **данные читаются после закрытия соединения сервером** (иначе пассивный
   режим не годится), 5 соединений, форматы ответов.
2. RTL: `lx_uart` с параметром «настоящая линия»: RX/TX на пинах, делитель скорости в регистре (0x20), приёмный FIFO
   2 КБ в RAMB16, CTS при заполнении > 3/4. Второй экземпляр на шине (ttyLXU1), irq в PLIC. Go / Mini: импульс
   `ESP_RESET_N`. Ворота: Mini G влезает и сходится по времени.
3. Ядро: `SERIAL_LITEUART_MAX_PORTS` ≥ 2, алиасы `serial0` / `serial1` в DTS, патч liteuart: `set_termios` пишет
   делитель, если у узла есть `clock-frequency` (тогда `stty 921600` работает).
4. На плате: AT с `ttyLXU1` на 115200, затем `AT+UART_CUR=921600,8,1,0,2` и проверка целостности (поток с ПК,
   контрольные суммы) в обе стороны. Скорость — параметр демона: если 921600 теряет байты, берём меньше.
5. Демон `kgnet` (C, пакет buildroot): строго последовательный AT-движок, SOCKS5 (CONNECT, до 5 соединений,
   DNS через `CIPDOMAIN` с кэшем), пассивный приём по каждому соединению; при старте — поиск скорости (115200,
   затем рабочая), при выходе — `AT+RST`. `hev-socks5-tunnel` (tun0 → SOCKS5), маршрут по умолчанию, `resolv.conf`
   на локальный DNS (UDP 53 через тот же `CIPDOMAIN`, только A-записи).
6. dropbear (клиент ssh), wget / curl / links через tun0, init-скрипт `S40network`. README.

Шаг 1 сделан (2026-11-30, Mini G, через `AT+KARABAS=esp`, сервер на ПК отдаёт 3000 байт и закрывает):
- `CIPMUX=1` + `CIPRECVMODE=1`: ESP держит до **2920 байт** на соединение (2 MSS) и дальше окно закрыто — у каждого
  соединения свой контроль потока. `+IPD,<id>,<len>` — сколько всего лежит в буфере (уведомление, без данных);
  `AT+CIPRECVDATA=<id>,<n>` → `+CIPRECVDATA,<n>:<байты>\r\nOK`; `AT+CIPRECVLEN?` → `+CIPRECVLEN:a,b,c,d,e`.
- Закрытие сервером: `+IPD,0,952` и `0,CLOSED` приходят, когда буфер освобождается; **остаток читается после
  `CLOSED`** (3000 из 3000, байты верны). Чтение пустого — `ERROR`.
- 5 соединений одновременно — ок (`CIPSTATUS`). `CIPMUX=0` при открытых соединениях — `link is builded` / ERROR.
- `AT+RST` возвращает `UART_DEF` и `CIPMUX:0`.

Шаги 2–3, 5 (2026-11-30, ветка f7-net):
- RTL: `lx_serial.v` (8N1, делитель из `lx_uart` DIV 0x20, приём — выборка в середине бита, кривой стоп-бит —
  байт выброшен) + `lx_uart #(.AW(11))` на 0xf0005000, PLIC 4; FIFO 2 КБ в RAMB16 (XST: 2048x8 dual-port),
  CTS = приём ≥ 3/4. Go / Mini: `ESP_RESET_N` низкий 2^22 тактов при старте и по Reset. Тест
  `src/sim/tb_esp_uart.v` (iverilog, 5 с): петля 300 байт при div 81, помеха, CTS, DIV после сброса.
- Mini G: тайминги сходятся, 56 % LUT, **87 % слайсов** (было 81), 28 RAMB16.
- Go (`-t 4`): 6 737 LUT (44 %), 77 % слайсов; Mini: 8 511 LUT (56 %), **90 % слайсов**; оба сходятся на 75 MHz, на платах не запускались.
- Ядро: `SERIAL_LITEUART_MAX_PORTS=2`, `serial1` в DTS (`clock-frequency` 75 МГц), патч liteuart в
  `0001-karabas-drivers.patch` (mkpatch.sh): `set_termios` пишет DIV = clock / baud для узлов с clock-frequency.
- `src/br/external` (BR2_EXTERNAL KARABAS): `kgnet` (C, ~600 строк) и `hev-socks5-tunnel` 2.20.0 (MIT,
  релизный архив с подмодулями; riscv32 есть). hev с mapdns (198.18.0.2) отдаёт SOCKS имена — DNS не нужен.
  `S45kgnet`: kgnet → ждёт порт SOCKS → hev → `default dev tun0`, `resolv.conf`. dropbear только как клиент.
- `src/tools/kgnet_test.sh` + `fake_esp.py` (эмулятор AT 1.7 на pty, секунды): 1 МБ по имени, 5 загрузок разом,
  300 КБ эхо, плохое имя, SIGTERM → AT+RST — всё проходит.

Шаг 4 и первый запуск на Mini G (2026-11-30):
- `ttyLXU1` (irq 2, base_baud 4687500), `kgnet` поднимает модуль на **921600** (AT+RST → ready → Wi-Fi →
  CIPMUX/CIPRECVMODE → UART_CUR), S45kgnet → hev → `tun0` 198.18.0.1, `default dev tun0`, DNS 198.18.0.2.
- hev 2.20 открывает только `AF_INET6`-сокеты, а IPv6 в ядре нет: патч пакета `0001-ipv4-only-kernel.patch`
  (откат на AF_INET, v4-mapped адрес разворачивается).
- Ошибка kgnet: `avail` уменьшался по окончании ответа CIPRECVDATA, а `+IPD` с новым итогом приходит раньше →
  недосчёт, модуль с полным буфером молчит, 270 Б/с. Исправлено: вычитание при разборе заголовка
  `+CIPRECVDATA,n:` (в порядке потока) + `AT+CIPRECVLEN?` раз в секунду при простое. fake_esp.py теперь шлёт
  `+IPD` перед ответом чтения, как модуль: старый kgnet на нём падает, новый проходит.
- Результат: http://example.com 200 через tun0; **1 МБ с ПК за 22.6 с (46 КБ/с), sha256 совпал** — 921600 без
  потерь. Свободно ~22 МБ.
- HTTPS через curl: «The certificate is not correctly signed by the trusted CA» на всех сайтах. Причина: buildroot
  задаёт libcurl путь к CA только для openssl / wolfssl, с mbedTLS curl собран без него (`CURL_CA_BUNDLE ''`).
  Найдено запуском curl платы на ПК (`qemu-riscv32 -L target`): с `--cacert` 200, без — та же ошибка.
  Исправлено в `src/br/external/external.mk` (`--with-ca-bundle=/etc/ssl/certs/ca-certificates.crt`). На плате
  example.com / github.com / google.com — 200 за 17-26 с (рукопожатие TLS на 75 МГц).
- Плата: `links -dump http://` и `wget` busybox (HTTP) работают; `ssh -T git@github.com` доходит до входа («No auth methods»). links собран без TLS (в buildroot TLS для links — только OpenSSL).
- Отладка без консоли: `curl --data-binary @файл http://<ПК>:18090/` на приёмник ПК — через ту же сеть ESP.

## TLS для links и wget (после релиза 26113002)

- OpenSSL 3 (`BR2_PACKAGE_OPENSSL`): links в buildroot берёт TLS только из него; GNU wget 1.25 (`BR2_PACKAGE_WGET`,
  `+ssl/openssl`) вместо апплета busybox. curl остаётся на mbedTLS. Только на `root.img`: корень в памяти
  (post-fakeroot) по-прежнему busybox, `linux.img` не вырос. На диске +7 МБ (libcrypto 4,7 МБ, libssl 1 МБ, wget).
- Mini G: `links -dump https://example.com` и `wget https://github.com` (537 КБ, 40 КБ/с) работают;
  expired.badssl.com — links «Invalid certificate», wget код 5. Свободно 22,5 МБ ОЗУ.
- Перенос на карту без копирования 256 МБ: `src/tools/rootdelta.py` (debugfs rdump образа с карты → сравнение с
  rootfs.tar → команды debugfs для новых / изменённых файлов), проверен на копии образа побайтно.
- kgnet: `KGNET_LICENSE_FILES` (LICENSE репозитория как COPYING) — legal-info без предупреждения.
- `qemu_apps.py`: проверки links TLS и wget TLS.


## xterm-256color на консоли USB (шаг A перед Ф8)

- getty консоли USB: `BR2_TARGET_GENERIC_GETTY_TERM="xterm-256color"` (было vt100; terminfo в образе уже есть, ставит
  ncurses). tty1 остаётся `linux`. Mini G: `TERM=xterm-256color`, vim `t_Co=256`.
- bash 5.2 — оболочка root на `root.img` (post-build.sh; корень в памяти — ash: post-fakeroot возвращает /bin/sh),
  `/etc/profile.d/karabas.sh` для bash и ash: подсказка (зелёный user@host, синий путь, код ошибки красным),
  алиасы ls / ll / la с цветом, PAGER less, EDITOR vim, история. Имя машины `karabas`. Mini G: всё так.

## Ф8 — цветной экран: кадр в SRAM (2026-11-30 — 12-01, ветка f8-color)

Решение пользователя: шаг A (xterm-256color на USB), затем Ф8; терминал на 256 цветов на экране (шаг C) — потом.

- SRAM платы (4 МБ, 2M x 16, 10 нс, асинхронная) до сих пор не использовалась (все три платы). Контроллер —
  `lx_sram.v` из `mm_sram.v` core-maximite (тот же VexRiscv на 75 МГц, проверен на плате): порт CPU (Wishbone,
  полуслово за 2 такта на чтение, 3 на запись) и порт видео (строка полусловами, кусками по 32 между запросами
  CPU); без DMA. Окно 0x50000000..0x503fffff (вместо lx_fb), констрейнты TS_SRAM_OUT / TS_SRAM_IN как у maximite.
- Кадр 640 x 480, 8 бит на точку (байт = индекс палитры), строка 640 байт, виртуальная высота 1024 строки
  (640 КБ): экранная строка y = строка кадра (YOFF + y) mod 1024 — fbcon прокручивает сменой YOFF (ywrap), без
  перерисовки. Видео: 320 полуслов на строку (~27 % времени SRAM), строка y читается, пока показывается y − 1,
  в буфер на две строки (1 RAMB16); палитра 256 x 24 бита (RAMB16, пишется с clk_sys, читается с clk_pix),
  после сброса — палитра xterm-256.
- Регистры `lx_vctl` на 0xf0006000: 0x00 CTRL (бит 0 — показ кадра; до драйвера экран чёрный), 0x04 YOFF,
  0x400 + 4 n — цвет n палитры (0x00RRGGBB).
- Linux: свой драйвер `kgfb` (src/br/drivers, патч через mkpatch.sh): PSEUDOCOLOR 8 бит, setcolreg → палитра,
  pan_display (FBINFO_HWACCEL_YWRAP) → YOFF, рисование — FB_IOMEM helpers. fbcon на tty1 — 16 цветов (предел
  VT ядра). simple-framebuffer и lx_fb (20 RAMB16) уходят.
- Проверки: tb (iverilog) lx_sram + видео с моделью SRAM: запись CPU, палитра, пиксели строки, YOFF;
  run_sbi.sh с моделью SRAM в tb_soc.cpp; на плате — цвета `ls --color`, mc, прокрутка, скорость вывода.
- Риск: Mini 90 % слайсов (контроллер SRAM ~ +200 слайсов, минус логика lx_fb).
- Итог сборок: Mini G 56 % LUT / 87 % slices, Mini 56 % / 88 % (map -t 4: с -t 2 роутер встал на setup 3484 на 2 ч),
  Go 46 % / 68 %; 9 RAMB16 + 7 RAMB8; тайминги везде сошлись.
- Mini G (12-01): `fb0: 640x480, 8 bpp, 1024 lines (ywrap)`, консоль 80x30 в цвете, `ls --color`, mc — в цвете;
  прокрутка — сменой YOFF (pan +16 на строку). Скорость: 300 строк на tty1 за 2,7 с (~110 строк/с): CPU пишет
  и читает SRAM ~1,9 МБ/с (~39 тактов на слово, путь CPU → периферия; сама SRAM 4–6), очистка новой строки
  (10 КБ) ~5 мс. Ускорение (запись без ожидания, заливка строки в железе) — потом, если нужно.
- Новый linux.kg требует linux.img того же релиза (DTB в .kg: karabas,fb вместо simple-framebuffer).

## Ф9 — скорость консоли (2026-12-01, ветка f9-speed)

Пользователь: «ускорить неплохо было бы, сейчас сильно тормознутое оно».

- Замеры Ф8 (Mini G, `fbt` / `fbt2`: mmap /dev/fb0, pwrite / pread, вывод на tty1): fb пишется 13–24 МБ/с, но
  tty1 даёт 12 000 символов/с и 118 полных строк/с, а без fbcon (vtcon1 отвязан) — 8 500 символов/с: время уходит
  в путь tty / vt ядра, CPU с кэшами по 4 КБ (direct mapped), а не в запись кадра. Сим `sim/bench_sram.S`:
  запись слова в SRAM 12 тактов, чтение ~20 (заполнение строки), запись в SDRAM 8, регистр IO 6 / 18.
- Кластер VexRiscv заново (sbt, VexRiscvLitexSmpClusterCmdGen, те же опции): I / D кэши 8 КБ, 2-way. RAMB16 13
  из 52. Mini G 59 % LUT / 90 % slices; map -t 2 — роутер 11 ч и −6 нс (регистр через весь кристалл), -t 2..8:
  одна цепь канала MCU на 0,2–1 нс, сошлось только с -t 1 (MAP_T_minig = 1). Mini 87 % (-t 4), Go 79 % (-t 4) —
  сошлись сразу.
- Логотип: fbcon держит строки пингвина вне области прокрутки (vc_top = logo_lines) и при каждой строке копирует
  их чтением кадра — скролл 149 строк/с вместо 407. `clear` не помогает (в 6.12 csi_J не зовёт con_clear);
  `/init` пишет на tty1 `ESC [r` (вся область, курсор вниз): пингвин уезжает вверх с сообщениями загрузки.
  Только linux.img (initramfs), root.img прежний.
- Mini G (12-01), сразу после загрузки: символы на tty1 12 024 → 17 668 /с, полные строки 118 → 189 /с, скролл
  407 /с; без fbcon 8 515 → 32 750 символов/с (×3,8). Дальше — отрисовка глифов (половина времени на экране).
- Новый linux.kg требует linux.img того же релиза (только из-за сброса области прокрутки; без него работает, но
  скролл медленный).

## Ф10 — консоль: глифы, UTF-8 и кириллица (2026-12-01, ветка f10-glyphs, выпущено 26120103)

Пользователь (12-01): ssh с tty1 Mini G на ПК и claude cli работают сносно; нужны UTF-8 и кириллица на экране.

1. Глифы: свой `kgfb_imageblit` (глиф шириной 8 точек — два слова на байт по таблице 16 цветов), остальное в cfb.
   Параметр модуля `blit` для замера: 0 — cfb_imageblit, 1 — без глифов (предел), 2 — kgfb.
   Замер (Mini G, 12-01, одно ядро, `fbt2`, символы/с на tty1): 0 — 17 100; 2 — 17 674 (+3 %, кадр верный);
   1 (глифы не рисуются вовсе) — 21 410; fbcon отвязан — 32 750. Значит, рисование глифов — не узкое место:
   время уходит в код vt + fbcon на CPU (без RVC, 75 МГц, кэши 8 КБ). Даже идеальный блиттер дал бы ≤ +25 %.
2. UTF-8 на tty1. Что уже есть: ядро — `CONSOLE_TRANSLATIONS=y`, VT по умолчанию в UTF-8 (`vt.default_utf8=1`);
   busybox — `loadfont` (PSF2) и `loadkmap`; ncurses с wchar; musl — UTF-8 при любом `LANG`, кроме C / POSIX.
   Нет: шрифта с кириллицей и таблицей Unicode (встроенный VGA 8x16 — только cp437), `UNICODE_SUPPORT` в busybox
   (ash и ls на корне в памяти режут не-ASCII), `LANG` в профиле.
   - Шрифт: 8x16, **256 глифов** (512 у fbcon отнимают бит цвета: 8 цветов текста вместо 16), латиница +
     кириллица + псевдографика (рамки mc) с таблицей Unicode. Кандидаты: из консольных шрифтов kbd (`cyr-sun16`,
     `UniCyr_8x16`) или Terminus `ter-*16n` (OFL); выбор — по виду на плате. Файл PSF (~5–9 КБ) в initramfs,
     `/init` грузит его на tty1 (`loadfont < … > /dev/tty1`) до getty.
   - busybox: `UNICODE_SUPPORT` (+ `FEATURE_CHECK_UNICODE_IN_ENV`), фрагмент конфигурации в src/br.
   - `/etc/profile.d/karabas.sh`: `LANG=C.UTF-8` (mc, vim, less, bash, ash).
   - Ввод: раскладка ru для PS/2 (`loadkmap`, двоичная карта из `ru.map` kbd через `loadkeys -b`). Переключение
     рус / лат — **Ctrl+Shift** (пользователь, 12-01): в карте Shift при нажатом Ctrl (и Ctrl при нажатом Shift)
     — `AltGr_Lock` (русская таблица — AltGr), обе Ctrl / обе Shift. Индикатор раскладки — светодиод
     (ScrollLock) или OSD, если просто. Можно отдельным шагом после вывода.
   - Проверки: qemu_apps.py (LANG, шрифт грузится), на плате — кириллица в `ls`, mc, vim, ssh + claude на ПК.
3. Лицензия шрифта — в legal-info (kbd GPL / Terminus OFL).

Сделано (12-01, сборка, до платы):
- `blit` убран: `kgfb_imageblit` — единственный путь (+3 %).
- Шрифт `src/br/board/kbd/CyrSlav-VGA16.psf` (console-setup, глифы u_vga16.bdf, лицензия MIT-типа — в `kbd/README`):
  PSF1, 256 глифов 8x16, таблица Unicode; есть кириллица (рус / укр / бел), рамки, ░▒█, стрелки, «», №, €.
  Вид — как встроенный VGA 8x16. В `/etc/kbd/font.psf`, `/init` грузит `loadfont` (на /dev/tty0 = tty1; консоли,
  открытые позже, берут шрифт и таблицу Unicode у tty1).
- Раскладка: `ckbcomp` + `loadkeys -b` на ПК не собирают карту (kbd ПК не знает keysym `number_acronym`) →
  свой `src/tools/mkkmap.py`: из `defkeymap.c_shipped` ядра (us) + слой ru (ЙЦУКЕН, как XKB ru) → двоичная карта
  busybox `loadkmap` (`/etc/kbd/us-ru.kmap`, 6,4 КБ, делает post-build.sh). Слой ru — бит AltGr; правый Alt — Alt.
  Ctrl+Shift: Shift в таблицах Ctrl (4, 6) и Ctrl в таблицах Shift (1, 3) — `AltGr_Lock`; клавиша даёт замок только
  там, где не нажата сама, — отпускание всегда видит своё действие (Shift не залипает). Таблицы Ctrl / Alt у ru — как
  у us (Ctrl+C, Alt+F1). CapsLock: ядро применяет Caps_Lock только к латинице Latin-1, поэтому CapsLock = `CtrlL_Lock`
  и таблицы с битом 64 — те же с переставленным регистром букв (как у ckbcomp); светодиод CapsLock не горит.
- busybox: `src/br/busybox.fragment` (`UNICODE_SUPPORT`, без проверки LANG, `LAST_SUPPORTED_WCHAR=0`),
  `configure.sh` ставит `BR2_PACKAGE_BUSYBOX_CONFIG_FRAGMENT_FILES`. `LANG=C.UTF-8` в `profile.d/karabas.sh`.
- qemu_apps.py: LANG, файл шрифта, карта (`loadkmap` → `dumpkmap` совпадает с файлом), имена с кириллицей в `ls -q`.

Плата (Mini G, 12-01, linux.kg 26120102 без изменений, новые linux.img + root.img):
- tty1: кириллица (рус / укр / бел), №«»€, рамки, ░▒█, стрелки, äöü; `ls -l` с русскими именами, `LANG=C.UTF-8`;
  mc в UTF-8 — рамки целые, кириллица в путях и именах. `▓` (U+2593) в шрифте нет — знак-заменитель.
- Ввод (пользователь у платы): Ctrl+Shift переключает рус / лат, CapsLock в обеих, Ctrl+C в ru, F10 в mc — работают.
  Ромб (битый UTF-8) в начале — mc был запущен на tty1 поверх getty: два читателя делили байты одной буквы;
  после входа не повторялось.
- Шрифт и карта — в initramfs (`linux.img`), busybox с UNICODE и `LANG` — на `root.img`: в релизе нужны оба.
- Обновление root.img на карте дельтой: если Linux не был остановлен чисто, в образе невоспроизведённый журнал ext4,
  и debugfs пишет мимо него → сначала `e2fsck -fy` (воспроизводит журнал), потом дельта, потом `e2fsck -fn`.

## Ф11 — клавиатура: автоповтор, без визуального звонка (2026-12-01, ветка f11-input, выпущено 26120104)

Пользователь (12-01, после 26120103): нет автоповтора клавиш; Backspace на пустой строке заливает экран серым и
тормозит. Решение пользователя: обе правки, `root.img` в релизе — новый.

- Автоповтор: прошивка шлёт код нажатия один раз (без typematic-повтора PS/2) → повтор в ядре: атрибут atkbd
  `softrepeat` (sysfs, пишется на лету) — `/init` монтирует sysfs, ждёт привязки serio к atkbd (до 2 с) и пишет 1.
  Задержка 250 мс, ~30 /с (умолчания input). Только `linux.img`.
- Звонок: `/etc/inputrc` buildroot — `set bell-style visible`; readline мигает всем экраном (`ESC[?5h` / `ESC[?5l`,
  fbcon перерисовывает 80 × 30 дважды) → `set bell-style none` (post-build.sh). Это `root.img` (и initramfs).

Плата (Mini G, 12-01, новые linux.img + дельта root.img): удержание `a` на `login:` (AT hold 2 с) — ~50 символов,
Backspace удержанием стирает их; `input1` в логе на 3,2 с — переподключение atkbd с softrepeat. Backspace на пустой
строке bash на tty1 — 60 кадров по 0,1 с без изменения яркости (вспышки нет). Выпуск 26120104: linux.kg прежний
(26120102), новые linux.img и чистый root.img, legal-info тот же (пакеты не менялись).
