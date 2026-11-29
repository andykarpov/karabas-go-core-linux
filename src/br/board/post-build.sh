#!/bin/sh
# buildroot post-build (karabas): a login on the screen console (tty1) besides the serial one (console)
set -e
T="$1"
grep -q '^tty1::' "$T/etc/inittab" || echo 'tty1::respawn:/sbin/getty -L tty1 0 linux' >> "$T/etc/inittab"
