#!/usr/bin/env python3
"""Ф6: the programs of root.img on the kernel of the core, in qemu-system-riscv32 (rv32ima, as qemu_boot.sh).

The full buildroot tree (images/rootfs.tar) goes in as an external initrd on top of the small built-in one,
kgroot=0 keeps the root in RAM (256 MB in qemu: the tree does not fit the 32 MB of the board in RAM).
Logs in as root, runs every program once (versions, a tmux session = ptys, mc / vim / htop start on a terminal)
and prints PASS / FAIL per check.

  qemu_apps.py [images dir] [opensbi fw_dynamic.bin]
"""
import os, subprocess, sys, tempfile, time
import pexpect

IMG = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/Downloads/linux-fpga/br-musl/images")
FW = sys.argv[2] if len(sys.argv) > 2 else os.path.expanduser(
    "~/Downloads/linux-fpga/opensbi-qemu/build/platform/generic/firmware/fw_dynamic.bin")

tmp = tempfile.mkdtemp(prefix="qemu_apps.")
initrd = os.path.join(tmp, "full.cpio")
# root-owned files and the device nodes of the tar need fakeroot for the cpio
subprocess.run(["fakeroot", "sh", "-c",
                f"mkdir {tmp}/t && tar -xf {IMG}/rootfs.tar -C {tmp}/t && cd {tmp}/t && "
                f"find . | cpio -o -H newc --quiet > {initrd} && cd / && rm -rf {tmp}/t"], check=True)

cmd = ["qemu-system-riscv32", "-M", "virt", "-m", "256M", "-smp", "1", "-nographic",
       "-cpu", "rv32,c=off,f=off,d=off,zba=off,zbb=off,zbc=off,zbs=off,zfa=off",
       "-bios", FW, "-kernel", f"{IMG}/Image", "-initrd", initrd,
       "-append", "console=ttyS0 earlycon kgroot=0"]
q = pexpect.spawn(cmd[0], cmd[1:], encoding="latin-1", timeout=120)
q.logfile_read = open(os.path.join(tmp, "console.log"), "w")
fails = 0


def check(name, send, expect, timeout=30):
    global fails
    q.sendline(send)
    i = q.expect([expect, pexpect.TIMEOUT], timeout=timeout)
    print(("PASS " if i == 0 else "FAIL ") + name, flush=True)
    fails += i != 0


t0 = time.time()
q.expect("login:")
print(f"login prompt after {time.time() - t0:.0f} s")
q.sendline("root")
q.expect("# ")
q.sendline("export TERM=linux; stty rows 30 cols 80")
q.expect("# ")
check("mc", "mc --version | head -1", "GNU Midnight Commander")
check("vim", "vim --version | head -1", "VIM - Vi IMproved")
check("nano", "nano --version | head -1", "GNU nano")
check("less", "less --version | head -1", "less [0-9]")
check("htop", "htop --version", "htop [0-9]")
check("tmux", "tmux -V", "tmux [0-9]")
check("links", "links -version", "Links [0-9]")
check("curl", "curl --version | head -1", "curl [0-9].*mbedTLS")
check("curl CA bundle", "grep -q /etc/ssl/certs/ca-certificates.crt /usr/lib/libcurl.so.4 && echo CA-$((1+1))", "CA-2")
check("links TLS", "links -dump https://127.0.0.1:1/ 2>&1 | head -1", "Connection refused")
check("wget TLS", "wget --version | grep -q +ssl/openssl && echo WT-$((2+3))", "WT-5")
check("ssh", "ssh -V 2>&1 | tail -1", "Dropbear v[0-9]")
check("kgnet", "kgnet -h 2>&1", r"\[-d /dev/ttyLXU1\]")
check("hev-socks5-tunnel", "hev-socks5-tunnel 2>&1", "Version: 2")
check("mkfs.ext4","mkfs.ext4 -V 2>&1 | head -1", "mke2fs [0-9]")
# Ф10: UTF-8 and Cyrillic (the font loads on a framebuffer only: here just the file; the keymap loads on any VT)
check("LANG", "printf 'LANG=%s\\n' \"$LANG\"", "LANG=C.UTF-8")
check("no visible bell", "bind -v | grep bell-style", "bell-style none")
check("key repeat in /init", "grep -c softrepeat /init 2>/dev/null || echo 0", r"[1-9]")
check("console font","od -An -tx1 -N4 /etc/kbd/font.psf", "36 04 02 10")
# busybox dumpkmap reads back the fixed tables 0-2, 4-6, 8-10, 12 (a table the map lacks: K_NOSUCHMAP, K_HOLEs;
# key 0 = K_HOLE of a table that loadkmap allocated, not one of the kernel defkeymap: K_ALLOCATED): its md5
# against the same cut of our map
def kmap_dump_md5():
    import hashlib, struct
    d = open(f"{IMG}/../target/etc/kbd/us-ru.kmap", "rb").read()
    t, off = {}, 263
    for i in range(256):
        if d[7 + i]:
            t[i] = d[off:off + 256]; off += 256
    fl = b"\1\1\1\0\1\1\1\0\1\1\1\0\1"
    out = b"bkeymap" + fl + bytes(256 - len(fl))
    for i in range(13):
        if fl[i]:
            v = t.get(i, struct.pack("<128H", 0x027f, *[0x0200] * 127))
            if i not in (0, 1, 2, 4, 5, 8, 12) and v[:2] == b"\0\2":
                v = b"\x7e\2" + v[2:]
            out += v
    return hashlib.md5(out).hexdigest()


check("keymap us / ru", "/sbin/loadkmap < /etc/kbd/us-ru.kmap && /bin/dumpkmap | md5sum | sed 's/^/KM:/'",
      "KM:" + kmap_dump_md5())
u = lambda t: t.encode().decode("latin-1")  # the console is read as latin-1: UTF-8 bytes as they are
# busybox counts characters by UTF-8 only with UNICODE_SUPPORT (else 8 bytes = 8 characters)
check("busybox UTF-8", u("printf файл | wc -m | sed 's/^ */N:/'"), r"N:4\r")
check("tmux session (ptys)", "tmux new -d -s t 'sleep 30'; tmux ls", "t: 1 windows")
# full-screen programs on the console: they must draw and quit on their keys
q.sendline("mc")
i = q.expect(["Left", pexpect.TIMEOUT], timeout=60)
print(("PASS " if i == 0 else "FAIL ") + "mc screen", flush=True); fails += i != 0
q.send("\x1b0")  # Esc 0 = F10, quit
q.expect("# ", timeout=30)
q.sendline("vim -u NONE /tmp/x")
i = q.expect(["/tmp/x", pexpect.TIMEOUT], timeout=30)
print(("PASS " if i == 0 else "FAIL ") + "vim screen", flush=True); fails += i != 0
q.send("\x1b:q!\r")
q.expect("# ", timeout=30)
check("free memory", "free | grep Mem", "Mem:")
q.terminate(force=True)
print(f"console log: {tmp}/console.log")
print("ALL PASS" if fails == 0 else f"{fails} FAILED")
sys.exit(1 if fails else 0)
