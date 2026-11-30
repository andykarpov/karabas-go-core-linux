#!/bin/bash
# The kernel patch of the core (src/br/linux-patches/0001-karabas-drivers.patch): the drivers of src/br/drivers
# (kgblk: the disk, rtc-karabas: the clock) with their Kconfig / Makefile lines, against the Linux release tarball
# with the patches of linux-on-litex-vexriscv that touch drivers/block or drivers/rtc (buildroot applies those first:
# 0019 LiteSATA changes drivers/block/Kconfig and Makefile).
#   mkpatch.sh <linux-6.12.tar.xz> <linux-on-litex-vexriscv/buildroot/patches/linux/6.12>
set -eu
T=$(cd "$(dirname "${1:?tarball}")" && pwd)/$(basename "$1")
LP=$(cd "${2:?litex patches dir}" && pwd)
D=$(cd "$(dirname "$0")" && pwd)
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
V=$(basename "$T" .tar.xz)
tar -C "$W" -xJf "$T" "$V/drivers/block" "$V/drivers/rtc"
for p in "$LP"/*.patch; do
	files=$(grep '^+++ b/' "$p" | sed 's#^+++ b/##; s#\t.*##')
	echo "$files" | grep -qvE '^drivers/(block|rtc)/' && continue
	patch -s -d "$W/$V" -p1 < "$p"
	echo "base: $(basename "$p")"
done
mkdir -p "$W/a/drivers" "$W/b/drivers"
for f in block/Kconfig block/Makefile rtc/Kconfig rtc/Makefile; do
	mkdir -p "$W/a/drivers/$(dirname $f)" "$W/b/drivers/$(dirname $f)"
	cp "$W/$V/drivers/$f" "$W/a/drivers/$f"; cp "$W/$V/drivers/$f" "$W/b/drivers/$f"
done
cp "$D/drivers/kgblk.c" "$W/b/drivers/block/"
cp "$D/drivers/rtc-karabas.c" "$W/b/drivers/rtc/"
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
ins(d + "/rtc/Makefile", "obj-$(CONFIG_RTC_DRV_GOLDFISH)	+= rtc-goldfish.o\n", "obj-$(CONFIG_RTC_DRV_KARABAS)	+= rtc-karabas.o\n", after=True)
EOP
mkdir -p "$D/linux-patches"
rm -f "$D"/linux-patches/*.patch
{ printf 'From: Claude <noreply@anthropic.com>\nSubject: [PATCH] karabas: kgblk (the disk) and rtc-karabas (the clock) of the Karabas Linux core\n\n---\n'
  cd "$W" && diff -Nur a b || true; } > "$D/linux-patches/0001-karabas-drivers.patch"
echo "$D/linux-patches/0001-karabas-drivers.patch: $(grep -c '^+++' "$D/linux-patches/0001-karabas-drivers.patch") files"
