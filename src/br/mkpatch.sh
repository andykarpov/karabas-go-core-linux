#!/bin/bash
# The kernel patch of the core (src/br/linux-patches/0001-karabas-drivers.patch): the drivers of src/br/drivers
# (kgblk: the disk, rtc-karabas: the clock, Ф8 kgfb: the screen) with their Kconfig / Makefile lines, and the speed of the liteuart
# (Ф7: the ESP8266 port), against the Linux release tarball with the patches of linux-on-litex-vexriscv that touch
# drivers/block, drivers/rtc or the liteuart (buildroot applies those first: 0019 LiteSATA changes
# drivers/block/Kconfig and Makefile, 0021 the liteuart rx irqs).
#   mkpatch.sh <linux-6.12.tar.xz> <linux-on-litex-vexriscv/buildroot/patches/linux/6.12>
set -eu
T=$(cd "$(dirname "${1:?tarball}")" && pwd)/$(basename "$1")
LP=$(cd "${2:?litex patches dir}" && pwd)
D=$(cd "$(dirname "$0")" && pwd)
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
V=$(basename "$T" .tar.xz)
tar -C "$W" -xJf "$T" "$V/drivers/block" "$V/drivers/rtc" "$V/drivers/tty/serial/liteuart.c" \
	"$V/drivers/video/fbdev/Kconfig" "$V/drivers/video/fbdev/Makefile"
for p in "$LP"/*.patch; do
	files=$(grep '^+++ b/' "$p" | sed 's#^+++ b/##; s#\t.*##')
	echo "$files" | grep -qvE '^drivers/(block/|rtc/|tty/serial/liteuart\.c$)' && continue
	patch -s -d "$W/$V" -p1 < "$p"
	echo "base: $(basename "$p")"
done
mkdir -p "$W/a/drivers" "$W/b/drivers"
for f in block/Kconfig block/Makefile rtc/Kconfig rtc/Makefile tty/serial/liteuart.c \
	video/fbdev/Kconfig video/fbdev/Makefile; do
	mkdir -p "$W/a/drivers/$(dirname $f)" "$W/b/drivers/$(dirname $f)"
	cp "$W/$V/drivers/$f" "$W/a/drivers/$f"; cp "$W/$V/drivers/$f" "$W/b/drivers/$f"
done
cp "$D/drivers/kgblk.c" "$W/b/drivers/block/"
cp "$D/drivers/rtc-karabas.c" "$W/b/drivers/rtc/"
mkdir -p "$W/b/drivers/video/fbdev"
cp "$D/drivers/kgfb.c" "$W/b/drivers/video/fbdev/"
python3 - "$W/b/drivers" <<'EOP'
import sys
d = sys.argv[1]
def ins(path, anchor, text, after=False):
    s = open(path).read()
    assert anchor in s, (path, anchor)
    s = s.replace(anchor, anchor + text if after else text + anchor, 1)
    open(path, "w").write(s)
ins(d + "/block/Kconfig", "config N64CART", """config BLK_DEV_KARABAS
	tristate "Karabas Linux core disk (an image file on the SD card)"
	depends on OF
	help
	  The disk of the Karabas Go / Mini / Mini G Linux core
	  (karabas-go-core-linux): an image file on the SD card of the board,
	  read and written sector by sector through the board firmware.

""")
ins(d + "/block/Makefile", "obj-$(CONFIG_N64CART)		+= n64cart.o\n", "obj-$(CONFIG_BLK_DEV_KARABAS)	+= kgblk.o\n", after=True)
ins(d + "/rtc/Kconfig", "config RTC_DRV_GOLDFISH", """config RTC_DRV_KARABAS
	tristate "Karabas Linux core clock"
	depends on OF && HAS_IOMEM
	help
	  The clock of the Karabas Go / Mini / Mini G board for its Linux core
	  (karabas-go-core-linux): the DS1307 registers the board firmware
	  keeps for the core.

""")
# liteuart: a node with clock-frequency has a bit time register (DIV at 0x20, lx_uart of the core: the ESP8266
# port); set_termios writes clock / baud there. The console (no clock-frequency) stays as it was.
u = d + "/tty/serial/liteuart.c"
ins(u, "\n/* events */", "#define OFF_DIV\t\t0x20\t/* karabas: the bit time in clocks (nodes with clock-frequency) */\n")
s = open(u).read()
a = """	baud = uart_get_baud_rate(port, new, old, 0, 460800);
"""
assert s.count(a) == 1
s = s.replace(a, """	if (port->uartclk) {
		/* karabas: a real line (lx_serial), the clock divided by the bit time */
		baud = uart_get_baud_rate(port, new, old, 1200, port->uartclk / 16);
		writel(DIV_ROUND_CLOSEST(port->uartclk, baud), port->membase + OFF_DIV);
	} else
		baud = uart_get_baud_rate(port, new, old, 0, 460800);
""")
open(u, "w").write(s)
ins(u, "	/* values not from device tree */", """	/* karabas: the clock of the bit time register (optional) */
	of_property_read_u32(pdev->dev.of_node, "clock-frequency", &port->uartclk);

""")
ins(d + "/video/fbdev/Kconfig", "config FB_GOLDFISH", """config FB_KARABAS
	tristate "Karabas Linux core screen"
	depends on FB && OF && HAS_IOMEM
	select FB_IOMEM_HELPERS
	help
	  The screen of the Karabas Go / Mini / Mini G Linux core
	  (karabas-go-core-linux): 640x480, 8 bits a pixel through a palette
	  of 256 colours, the frame in the SRAM of the board, scrolled by
	  its start line (ywrap).

""")
ins(d + "/video/fbdev/Makefile", "obj-$(CONFIG_FB_GOLDFISH)         += goldfishfb.o\n", "obj-$(CONFIG_FB_KARABAS)          += kgfb.o\n", after=True)
ins(d + "/rtc/Makefile", "obj-$(CONFIG_RTC_DRV_GOLDFISH)	+= rtc-goldfish.o\n", "obj-$(CONFIG_RTC_DRV_KARABAS)	+= rtc-karabas.o\n", after=True)
EOP
mkdir -p "$D/linux-patches"
rm -f "$D"/linux-patches/*.patch
{ printf 'From: Claude <noreply@anthropic.com>\nSubject: [PATCH] karabas: kgblk (the disk), rtc-karabas (the clock), kgfb (the screen), the liteuart speed of the Karabas Linux core\n\n---\n'
  cd "$W" && diff -Nur a b || true; } > "$D/linux-patches/0001-karabas-drivers.patch"
echo "$D/linux-patches/0001-karabas-drivers.patch: $(grep -c '^+++' "$D/linux-patches/0001-karabas-drivers.patch") files"
