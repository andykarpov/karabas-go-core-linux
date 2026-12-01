#!/usr/bin/env python3
# The keymap of tty1 (Ф10): the default keymap of the kernel (us) plus the ru layer (ЙЦУКЕН), as a binary map for
# busybox loadkmap ("bkeymap", 256 flags, then 128 values a defined table: the values of the KDSKBENT ioctl).
#   mkkmap.py <linux>/drivers/tty/vt/defkeymap.c_shipped > karabas.kmap
# Tables (bits of the kernel shift state): 1 Shift, 2 AltGr = the ru layer, 4 Ctrl, 8 Alt, 64 CtrlL = CapsLock.
# - Ctrl+Shift toggles ru / us: Shift under Ctrl and Ctrl under Shift are AltGr_Lock (the lock of bit 2). A key
#   gives the lock only in the tables where it is not held itself, so its release never sees another action.
# - Right Alt is Alt (no AltGr key: bit 2 is the layer). Ctrl and Alt tables of ru = those of us (Ctrl+C, Alt+F1).
# - CapsLock is CtrlL_Lock: the tables with bit 64 have the case of the letters swapped. The kernel applies Caps_Lock
#   to Latin-1 letters only (KT_LETTER), so Cyrillic needs these tables (as console-setup's ckbcomp does). The
#   CapsLock LED then stays off.
import re
import struct
import sys

src = open(sys.argv[1]).read()


def table(name):
    m = re.search(r"\b%s\[NR_KEYS\]\s*=\s*\{(.*?)\};" % name, src, re.S)
    v = [int(x, 16) for x in re.findall(r"0x[0-9a-f]+", m.group(1))]
    assert len(v) == 128, (name, len(v))
    return v


# values as the kernel keeps them (defkeymap.c): < 0xf000 Unicode, else 0xf000 | type << 8 | value
T = {0: table("plain_map"), 1: table("shift_map"), 4: table("ctrl_map"), 5: table("shift_ctrl_map"),
     8: table("alt_map"), 12: table("ctrl_alt_map")}
ALT, ALTGR, CTRL, SHIFT = 0xf703, 0xf701, 0xf702, 0xf700
ALTGR_LOCK, CTRLL_LOCK = 0xfa01, 0xfa06
for t in T.values():
    t[100] = ALT if t[100] == ALTGR else t[100]

lat = lambda c: 0xf000 | ord(c)
RU = {}  # keycode: (plain, shift)
for kc, s in ((2, "!"), (3, '"'), (4, "№"), (5, ";"), (6, "%"), (7, ":"), (8, "?"), (9, "*")):
    RU[kc] = (T[0][kc], ord(s) if s == "№" else lat(s))
for row, kc0 in (("йцукенгшщзхъ", 16), ("фывапролджэ", 30), ("ячсмитьбю", 44)):
    for i, c in enumerate(row):
        RU[kc0 + i] = (ord(c), ord(c.upper()))
RU[41] = (ord("ё"), ord("Ё"))
RU[43] = (lat("\\"), lat("/"))
RU[53] = (lat("."), lat(","))

T[2] = list(T[0])
T[3] = list(T[1])
for kc, (p, s) in RU.items():
    T[2][kc], T[3][kc] = p, s
for t in (4, 5, 8, 12):
    T[t | 2] = list(T[t])
for t in (4, 6):
    T[t][42] = T[t][54] = ALTGR_LOCK
for t in (1, 3):
    T[t][29] = T[t][97] = ALTGR_LOCK


def letter(v):
    return (v >> 8) == 0xfb or (v < 0xf000 and chr(v).isalpha())


for lo, hi in ((0, 1), (2, 3)):
    a, b = list(T[lo]), list(T[hi])
    for kc in range(128):
        if letter(T[lo][kc]) and letter(T[hi][kc]):
            a[kc], b[kc] = T[hi][kc], T[lo][kc]
    T[lo | 64], T[hi | 64] = a, b
for t in (4, 5, 6, 7, 8, 10, 12, 14):
    T[t | 64] = list(T[t])
for t in T.values():
    t[58] = CTRLL_LOCK

out = bytearray(b"bkeymap")
out += bytes(1 if i in T else 0 for i in range(256))
for i in sorted(T):
    out += struct.pack("<128H", *[v ^ 0xf000 for v in T[i]])
sys.stdout.buffer.write(out)
