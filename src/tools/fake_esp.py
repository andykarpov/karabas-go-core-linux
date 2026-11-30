#!/usr/bin/env python3
"""Ф7: a fake ESP8266 (AT 1.7, as measured on the Mini G: docs/PLAN.md Ф7 step 1) on a pty, for kgnet on the PC.

CIPMUX=1 + CIPRECVMODE=1 over real sockets: up to 2920 bytes per link kept (the socket is not read further:
TCP window), +IPD,<id>,<total> when data comes, <id>,CLOSED at the remote close (the rest still readable),
CIPRECVDATA (new data counted by a +IPD before its reply, as the module does) / CIPRECVLEN? / CIPSEND (> prompt,
Recv N bytes, SEND OK) / CIPCLOSE / CIPSTATUS / RST (ready, WIFI GOT IP).
Prints the pty name on its first line.  fake_esp.py [--slow seconds per AT command]
"""
import os, pty, select, socket, sys, time, tty

slow = float(sys.argv[sys.argv.index("--slow") + 1]) if "--slow" in sys.argv else 0.0
m, s = pty.openpty()
tty.setraw(s)
print(os.ttyname(s), flush=True)
BUF = 2920
links = {}            # id -> dict(sock, buf, closed)
inbuf = b""
send_wait = None      # (id, n) after the > prompt
echo = True


def out(b):
    if isinstance(b, str):
        b = b.encode()
    os.write(m, b)


def line_cmd(c):
    global echo, send_wait
    if echo:
        out(c + "\r\n")
    if slow:
        time.sleep(slow)
    u = c.upper()
    if u == "AT" or u.startswith("AT+UART_CUR") or u in ("AT+CIPMUX=1", "AT+CIPRECVMODE=1"):
        out("\r\nOK\r\n")
    elif u == "ATE0":
        echo = False; out("\r\nOK\r\n")
    elif u == "AT+RST":
        out("\r\nOK\r\n")
        for i in list(links):
            links.pop(i)["sock"].close()
        time.sleep(0.2)
        out(b"\x00\xff garbage at 74880\r\n\r\nready\r\nWIFI CONNECTED\r\nWIFI GOT IP\r\n")
        echo = True
    elif u == "AT+CIPSTATUS":
        out("STATUS:2\r\n")
        for i, l in links.items():
            out(f'+CIPSTATUS:{i},"TCP","x",0,0,0\r\n')
        out("\r\nOK\r\n")
    elif u.startswith("AT+CIPSTART="):
        a = c[12:].split(",")
        i, host, port = int(a[0]), a[2].strip('"'), int(a[3])
        if i in links:
            out("ALREADY CONNECTED\r\n\r\nERROR\r\n"); return
        try:
            so = socket.create_connection((host, port), timeout=5)
        except OSError:
            out("DNS Fail\r\n\r\nERROR\r\n" if not host[0].isdigit() else "\r\nERROR\r\n" + f"{i},CLOSED\r\n")
            return
        so.setblocking(False)
        links[i] = dict(sock=so, buf=b"", closed=False)
        out(f"{i},CONNECT\r\n\r\nOK\r\n")
    elif u.startswith("AT+CIPSEND="):
        i, n = map(int, c[11:].split(","))
        if i not in links or links[i]["closed"]:
            out("link is not valid\r\n\r\nERROR\r\n"); return
        send_wait = (i, n)
        out("\r\nOK\r\n> ")
    elif u.startswith("AT+CIPRECVDATA="):
        i, n = map(int, c[15:].split(","))
        l = links.get(i)
        if not l or not l["buf"]:
            out("\r\nERROR\r\n"); return
        # as the module does: new data counted (+IPD with the total) before the reply of this read
        if not l["closed"] and len(l["buf"]) < BUF:
            try:
                d = l["sock"].recv(BUF - len(l["buf"]))
                if d:
                    l["buf"] += d; out(f"+IPD,{i},{len(l['buf'])}\r\n")
            except BlockingIOError:
                pass
        d, l["buf"] = l["buf"][:n], l["buf"][n:]
        out(f"\r\n+CIPRECVDATA,{len(d)}:".encode() + d + b"\r\nOK\r\n")
        if l["closed"] and not l["buf"]:
            links.pop(i)
    elif u == "AT+CIPRECVLEN?":
        out("+CIPRECVLEN:" + ",".join(str(len(links[i]["buf"])) if i in links else "0" for i in range(5)) + "\r\n\r\nOK\r\n")
    elif u.startswith("AT+CIPCLOSE="):
        i = int(c[12:])
        l = links.pop(i, None)
        if not l:
            out("\r\nERROR\r\n"); return
        l["sock"].close()
        out(f"{i},CLOSED\r\n\r\nOK\r\n")
    else:
        out("\r\nERROR\r\n")


while True:
    rl = [m] + [l["sock"] for l in links.values() if not l["closed"] and len(l["buf"]) < BUF]
    r, _, _ = select.select(rl, [], [], 0.05)
    for f in r:
        if f == m:
            inbuf += os.read(m, 4096)
        else:
            for i, l in list(links.items()):
                if l["sock"] is f:
                    try:
                        d = f.recv(BUF - len(l["buf"]))
                    except BlockingIOError:
                        continue
                    if d:
                        l["buf"] += d
                        out(f"+IPD,{i},{len(l['buf'])}\r\n")
                    else:
                        l["closed"] = True
                        f.close()
                        out(f"{i},CLOSED\r\n")
                        if not l["buf"]:
                            links.pop(i)
    while True:
        if send_wait:
            i, n = send_wait
            if len(inbuf) < n:
                break
            d, inbuf = inbuf[:n], inbuf[n:]
            send_wait = None
            try:
                links[i]["sock"].setblocking(True); links[i]["sock"].sendall(d); links[i]["sock"].setblocking(False)
                out(f"\r\nRecv {n} bytes\r\n\r\nSEND OK\r\n")
            except (OSError, KeyError):
                out("\r\nSEND FAIL\r\n")
            continue
        k = inbuf.find(b"\r\n")
        if k < 0:
            break
        c, inbuf = inbuf[:k].decode("latin-1").strip(), inbuf[k + 2:]
        if c:
            line_cmd(c)
