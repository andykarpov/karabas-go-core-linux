#!/usr/bin/env python3
"""Debugfs commands that bring an ext4 root image up to a buildroot rootfs.tar: new / changed files and symlinks
(by content / target), missing dirs; owner and mode from the tar. Nothing is deleted. Only /bin /etc /lib /sbin /usr
(the rest: user data, the image top level) are compared.
  rootdelta.py <old tree (debugfs rdump)> <rootfs.tar> <new tree (tar extracted)>  > cmds
Run `e2fsck -fy <image>` BEFORE the rdump: an image of a Linux that was not shut down cleanly has a journal to replay,
debugfs writes past it, and the replay at the next mount overwrites its changes (a new dir was lost so once).
"""
import os, stat, sys, tarfile
old, tarp, new = sys.argv[1:4]
ONLY = ("bin", "etc", "lib", "sbin", "usr")   # the dirs of the old tree (rdump)
out = []
n = {"dir": 0, "file": 0, "link": 0}
for m in tarfile.open(tarp):
    p = m.name.lstrip("./")
    if not p or "/" not in p and not m.isdir() or p.split("/")[0] not in ONLY or not (m.isfile() or m.issym() or m.isdir()):
        continue
    o = os.path.join(old, p)
    ip = "/" + p
    if m.isdir():
        if not os.path.isdir(o):
            out += [f'mkdir "{ip}"', f'sif "{ip}" mode 0{stat.S_IFDIR | m.mode:o}', f'sif "{ip}" uid {m.uid}', f'sif "{ip}" gid {m.gid}']
            n["dir"] += 1
        continue
    if m.issym():
        if os.path.islink(o) and os.readlink(o) == m.linkname:
            continue
        if os.path.lexists(o):
            out.append(f'rm "{ip}"')
        d, b = os.path.split(ip)
        out += [f'cd "{d or "/"}"', f'symlink "{b}" "{m.linkname}"', 'cd /']
        n["link"] += 1
        continue
    src = os.path.join(new, p)
    if os.path.isfile(o) and not os.path.islink(o):
        with open(o, "rb") as a, open(src, "rb") as b:
            if a.read() == b.read():
                continue
    if os.path.lexists(o):
        out.append(f'rm "{ip}"')
    d, b = os.path.split(ip)
    out += [f'cd "{d or "/"}"', f'write "{os.path.abspath(src)}" "{b}"', 'cd /',
            f'sif "{ip}" mode 0{stat.S_IFREG | m.mode:o}', f'sif "{ip}" uid {m.uid}', f'sif "{ip}" gid {m.gid}']
    n["file"] += 1
print("\n".join(out))
print(f"rootdelta: {n}", file=sys.stderr)
