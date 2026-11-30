#!/bin/sh
# buildroot post-fakeroot (karabas, Ф6): buildroot calls it with the tree of each file system.
# The initramfs (cpio, built into /linux/linux.img) keeps busybox, musl, /etc and /init only: the programs
# (mc, vim, ...) are in root.img (ext4) alone, so linux.img stays small and loads fast.
set -e
case "$1" in */cpio/target) ;; *) exit 0 ;; esac
cd "$1"
# no bash here: root logs in with /bin/sh (busybox ash; the disk root has bash, board/post-build.sh)
sed -i 's#^\(root:[^:]*:0:0:[^:]*:[^:]*:\).*#\1/bin/sh#' etc/passwd
# the big package data of /etc (mc skins, vim, ssl) is for the disk root
rm -rf etc/mc etc/ssl etc/vim etc/nanorc etc/htoprc
find . -type f \
	! -path './etc/*' ! -path './init' ! -path './bin/busybox' \
	! -path './lib/libc.so' ! -path './lib/libatomic.so*' -exec rm -f {} +
# links that now point nowhere (relative: resolved inside the tree), then empty dirs of /usr
find . -type l | while read -r l; do [ -e "$l" ] || rm -f "$l"; done
find ./usr ./lib -depth -type d -empty -delete 2>/dev/null || true
mkdir -p usr/bin usr/sbin usr/lib
# the applets that a package replaced in the full tree (vi -> vim, less, ...) go back to busybox
L=$(ls "$BUILD_DIR"/busybox-*/busybox.links)
while read -r a; do
	[ -e ".$a" ] || [ -L ".$a" ] && continue
	d=$(dirname "$a"); up=$(echo "${d#/}" | sed 's#[^/]*#..#g')
	ln -s "$up/bin/busybox" ".$a"
done < "$L"
