#!/bin/bash
# Configure a buildroot output dir for the Linux core: karabas_linux_defconfig + the paths of this repo
# (the kernel config, kernel patches, post-build script) that a defconfig cannot hold relative to itself.
# The kernel config: src/br/linux.config (Ф4: tinyconfig + linux-min.fragment, made by mkconfig.sh), not the one of
# linux-on-litex-vexriscv.
#   configure.sh <buildroot dir> <output dir>      then: nice -n 19 make -C <buildroot dir> O=<output dir>
# The external trees: linux-on-litex-vexriscv/buildroot next to the buildroot dir (see docs/PLAN.md Ф0.2) and
# src/br/external (Ф7: kgnet, hev-socks5-tunnel).
set -eu
BR=$(cd "${1:?buildroot dir}" && pwd); O=$(mkdir -p "${2:?output dir}" && cd "$2" && pwd)
D=$(cd "$(dirname "$0")" && pwd)
EXT=${BR_EXTERNAL_DIR:-$BR/../linux-on-litex-vexriscv/buildroot}
make -s -C "$BR" O="$O" BR2_EXTERNAL="$EXT:$D/external" BR2_DEFCONFIG="$D/configs/karabas_linux_defconfig" defconfig
cat >> "$O/.config" <<EOC
BR2_LINUX_KERNEL_USE_CUSTOM_CONFIG=y
BR2_LINUX_KERNEL_CUSTOM_CONFIG_FILE="$D/linux.config"
BR2_LINUX_KERNEL_CONFIG_FRAGMENT_FILES=""
BR2_ROOTFS_POST_BUILD_SCRIPT="$D/board/post-build.sh"
BR2_ROOTFS_POST_FAKEROOT_SCRIPT="$D/board/post-fakeroot.sh"
BR2_LINUX_KERNEL_PATCH="$D/linux-patches"
BR2_PACKAGE_BUSYBOX_CONFIG_FRAGMENT_FILES="$D/busybox.fragment"
EOC
make -s -C "$BR" O="$O" olddefconfig 2>&1 | grep -v "override: reassigning" || true
grep -E '^BR2_(LINUX_KERNEL_PATCH|PACKAGE_BUSYBOX_CONFIG_FRAGMENT_FILES|LINUX_KERNEL_CUSTOM_CONFIG_FILE|LINUX_KERNEL_CONFIG_FRAGMENT_FILES|ROOTFS_POST_BUILD_SCRIPT|ROOTFS_POST_FAKEROOT_SCRIPT|TOOLCHAIN_BUILDROOT_MUSL|TARGET_ROOTFS_INITRAMFS)=' "$O/.config"
