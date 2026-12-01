#!/bin/sh
# buildroot post-build (karabas):
# - a login on the screen console (tty1) besides the serial one (console); no dropbear server (Ф7);
# - the shell (root.img): bash for root, /etc/profile.d/karabas.sh (colours, prompt, less / vim) for bash and ash;
#   the initramfs keeps /bin/sh (board/post-fakeroot.sh: no bash there);
# - /init of the initramfs (built into the Image): the root on the disk of the core (/dev/kgblk0 = the OSD item Disk,
#   /linux/root.img, ext4) when it is there, else the initramfs itself (the same buildroot rootfs, in RAM).
#   Kernel parameter kgroot=0: stay in the initramfs.
set -e
T="$1"
D=$(cd "$(dirname "$0")" && pwd)
# Ф10: the font of tty1 with Cyrillic and a Unicode table, the us / ru keymap (Ctrl+Shift); /init loads them
mkdir -p "$T/etc/kbd"
cp "$D/kbd/CyrSlav-VGA16.psf" "$T/etc/kbd/font.psf"
python3 "$D/../../tools/mkkmap.py" "$(ls -d "$BUILD_DIR"/linux-[0-9]*/ | head -1)drivers/tty/vt/defkeymap.c_shipped" \
	> "$T/etc/kbd/us-ru.kmap"
grep -q '^tty1::' "$T/etc/inittab" || echo 'tty1::respawn:/sbin/getty -L tty1 0 linux' >> "$T/etc/inittab"
# dropbear is here for its client (ssh, scp): no ssh server (the network of the ESP8266 takes no incoming links)
rm -f "$T/etc/init.d/S50dropbear"
if [ -x "$T/bin/bash" ]; then
	sed -i 's#^\(root:[^:]*:0:0:[^:]*:[^:]*:\).*#\1/bin/bash#' "$T/etc/passwd"
	grep -qx /bin/bash "$T/etc/shells" || echo /bin/bash >> "$T/etc/shells"
fi
# Ф11: no visible bell in bash (buildroot inputrc: bell-style visible): readline flashes the whole screen
# (ESC[?5h / ESC[?5l), fbcon redraws all 80 x 30 cells twice: a grey, slow screen at Backspace on an empty line
if grep -q '^set bell-style' "$T/etc/inputrc" 2>/dev/null; then
	sed -i 's/^set bell-style .*/set bell-style none/' "$T/etc/inputrc"
else
	echo 'set bell-style none' >> "$T/etc/inputrc"
fi
mkdir -p "$T/etc/profile.d" "$T/root"
cat > "$T/etc/profile.d/karabas.sh" <<'EOI'
# karabas (src/br/board/post-build.sh): colours, the prompt, pager and editor; for bash and the busybox ash
# UTF-8 (Ф10): musl, ncurses (mc, vim, less) take it from LANG; tty1 has a font with Cyrillic
export LANG=C.UTF-8
[ -x /usr/bin/less ] && export PAGER=less LESS=-R
[ -x /usr/bin/vim ] && export EDITOR=vim
alias ls='ls --color=auto'
alias ll='ls -l --color=auto'
alias la='ls -lA --color=auto'
if [ -n "$BASH_VERSION" ]; then
	HISTSIZE=1000
	HISTCONTROL=ignoredups
	shopt -s checkwinsize histappend
	# green user@host, blue path, the exit code of the last command in red when it is not 0
	__kg_prompt() {
		local r=$? s=
		[ $r -ne 0 ] && s="\[\e[1;31m\]$r\[\e[0m\] "
		PS1="$s\[\e[1;32m\]\u@\h\[\e[0m\]:\[\e[1;34m\]\w\[\e[0m\]\\$ "
	}
	PROMPT_COMMAND=__kg_prompt
fi
EOI
cat > "$T/root/.bashrc" <<'EOI'
# interactive bash that is not a login shell (bash typed in a shell): the same settings as a login
[ -r /etc/profile.d/karabas.sh ] && . /etc/profile.d/karabas.sh
EOI
mkdir -p "$T/newroot"
cat > "$T/init" <<'EOI'
#!/bin/sh
# karabas: the root on /dev/kgblk0 when it holds a file system, else this initramfs (src/br/board/post-build.sh)
/bin/mount -t devtmpfs devtmpfs /dev
/bin/mount -t proc proc /proc
exec 0</dev/console 1>/dev/console 2>/dev/console
# the boot logo keeps the top rows of tty1 out of the scroll region: fbcon then copies them (reads of the frame)
# at each line it scrolls, 149 lines/s instead of 407 (Ф9). A full scroll region again, the cursor to the bottom
# row; the logo scrolls away with the next lines.
printf '\033[r\033[999;1H' > /dev/tty1 2>/dev/null
# Ф10: UTF-8 on the screen: a font of 256 glyphs with a Unicode table (Latin, Cyrillic, box drawing) and the
# us / ru keymap, Ctrl+Shift toggles (src/tools/mkkmap.py). Both go to /dev/tty0 = tty1 now; the consoles opened
# later take the font of tty1, the keymap is one for all.
/usr/sbin/loadfont < /etc/kbd/font.psf 2>/dev/null
/sbin/loadkmap < /etc/kbd/us-ru.kmap 2>/dev/null
# Ф11: key repeat. The firmware sends a make code once per press (no typematic repeat): atkbd repeats in software
# (250 ms delay, ~30/s). The serio port binds to atkbd in a work queue: wait for it (up to 2 s).
/bin/mount -t sysfs sysfs /sys
n=0
while [ $n -lt 20 ]; do
	for f in /sys/bus/serio/devices/*/softrepeat; do [ -w "$f" ] && echo 1 > "$f" && n=99; done
	[ $n -lt 99 ] && sleep 0.1 && n=$((n + 1))
done
/bin/umount /sys
if ! grep -q 'kgroot=0' /proc/cmdline; then
	n=0
	while [ ! -b /dev/kgblk0 ] && [ $n -lt 20 ]; do sleep 0.1; n=$((n + 1)); done
	if [ -b /dev/kgblk0 ] && [ "$(cat /sys/block/kgblk0/size 2>/dev/null)" != "0" ] &&
	   /bin/mount -t ext4 -o rw,noatime /dev/kgblk0 /newroot 2>/dev/null; then
		if [ -x /newroot/sbin/init ]; then
			echo "kgblk0: the root on the disk image"
			/bin/umount /proc
			/bin/mount --move /dev /newroot/dev 2>/dev/null || /bin/umount /dev
			exec /sbin/switch_root /newroot /sbin/init
		fi
		/bin/umount /newroot
	fi
	echo "kgblk0: no root image, the root in RAM (initramfs)"
fi
/bin/umount /proc
exec /sbin/init
EOI
chmod +x "$T/init"
