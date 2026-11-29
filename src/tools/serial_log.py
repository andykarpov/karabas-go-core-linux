#!/usr/bin/env python3
"""Read the console of the Linux core (USB serial of the board, port 0 of kg_mcu2 = CDC -if02) for a time,
reopening the port after the USB resets of the board, append everything to a file; optionally send lines.

  serial_log.py OUT SECONDS [--port P] [--send "text\\n" --after S]... [--until TEXT]
"""
import argparse, os, sys, termios, time, glob

ap = argparse.ArgumentParser()
ap.add_argument("out")
ap.add_argument("seconds", type=float)
ap.add_argument("--port", default=None)
ap.add_argument("--send", action="append", default=[])
ap.add_argument("--after", action="append", type=float, default=[])
ap.add_argument("--until", default=None)
a = ap.parse_args()

def port():
    if a.port:
        return a.port
    p = glob.glob("/dev/serial/by-id/usb-Karabas_*-if02")
    return p[0] if p else None

sends = sorted(zip(a.after, [s.encode().decode("unicode_escape").encode("latin-1") for s in a.send]))
start = time.time()
data = b""
fd = None
opens = 0
with open(a.out, "ab") as out:
    while time.time() - start < a.seconds:
        if fd is None:
            p = port()
            try:
                fd = os.open(p, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK) if p else None
            except OSError:
                fd = None
            if fd is None:
                time.sleep(0.05)
                continue
            opens += 1
            try:
                at = termios.tcgetattr(fd)
                at[0] = 0; at[1] = 0; at[3] = 0
                at[2] = termios.CS8 | termios.CREAD | termios.CLOCAL
                termios.tcsetattr(fd, termios.TCSANOW, at)
            except termios.error:
                pass
        try:
            while sends and time.time() - start >= sends[0][0]:
                os.write(fd, sends.pop(0)[1])
            b = os.read(fd, 4096)
            if b:
                out.write(b); out.flush(); data += b
                if a.until and a.until.encode() in data:
                    break
            else:
                time.sleep(0.01)
        except BlockingIOError:
            time.sleep(0.01)
        except OSError:
            try:
                os.close(fd)
            except OSError:
                pass
            fd = None
print("%d bytes, port opened %d times, %.0f s" % (len(data), opens, time.time() - start), file=sys.stderr)
