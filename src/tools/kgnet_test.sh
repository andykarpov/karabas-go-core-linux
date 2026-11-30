#!/bin/bash
# Ф7: kgnet on the PC against fake_esp.py (seconds): a 1 MB download through SOCKS5 by name, 5 at once, a 6th
# refused while 5 are open is not checked (hev limits sessions), an upload of 300 KB to an echo server and back.
#   kgnet_test.sh <kgnet binary built for the PC>
set -u
K=${1:?kgnet binary}
T=$(mktemp -d); trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$T"' EXIT
D=$(cd "$(dirname "$0")" && pwd)
head -c 1048576 /dev/urandom > "$T/big.bin"
(cd "$T" && exec python3 -m http.server 18080 --bind 127.0.0.1 >/dev/null 2>&1) &
python3 - <<'EOF' &
import socket, threading
ls = socket.socket(); ls.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); ls.bind(("127.0.0.1", 18081)); ls.listen(4)
def echo(c):
    while True:
        d = c.recv(65536)
        if not d: break
        c.sendall(d)
    c.close()
while True:
    c, _ = ls.accept(); threading.Thread(target=echo, args=(c,), daemon=True).start()
EOF
python3 -u "$D/fake_esp.py" > "$T/pty" &
sleep 0.5
P=$(head -1 "$T/pty")
"$K" -d "$P" -p 11080 ${V:-} 2> "$T/kgnet.log" &
KP=$!
for i in $(seq 50); do grep -q "SOCKS5 on" "$T/kgnet.log" && break; sleep 0.1; done
fails=0
check() { if [ "$2" = 0 ]; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }

t0=$(date +%s.%N)
curl -s --socks5-hostname 127.0.0.1:11080 http://localhost:18080/big.bin -o "$T/got.bin"
cmp -s "$T/big.bin" "$T/got.bin"; check "1 MB by name ($(echo "$(date +%s.%N) - $t0" | bc | cut -c1-4) s)" $?

for i in 1 2 3 4 5; do
	curl -s --socks5-hostname 127.0.0.1:11080 http://localhost:18080/big.bin -o "$T/p$i.bin" &
done
wait $(jobs -p | tail -5) 2>/dev/null
ok=0; for i in 1 2 3 4 5; do cmp -s "$T/big.bin" "$T/p$i.bin" || ok=1; done
check "5 downloads at once" $ok

python3 - <<'EOF'
import os, socket, struct, sys
s = socket.create_connection(("127.0.0.1", 11080))
s.sendall(b"\x05\x01\x00"); assert s.recv(2) == b"\x05\x00"
s.sendall(b"\x05\x01\x00\x01" + socket.inet_aton("127.0.0.1") + struct.pack(">H", 18081))
r = s.recv(10); assert r[1] == 0, r
data = os.urandom(300000); got = b""
s.setblocking(False)
import select
sent = 0
while len(got) < len(data):
    w = [s] if sent < len(data) else []
    rr, ww, _ = select.select([s], w, [], 10)
    if not rr and not ww: break
    if ww: sent += s.send(data[sent:sent + 4096])
    if rr:
        d = s.recv(65536)
        if not d: break
        got += d
print("PASS upload 300 KB echoed" if got == data else f"FAIL upload: {len(got)} of {len(data)}")
EOF
[ $? = 0 ] || fails=$((fails + 1))

python3 - <<'EOF'
import socket, struct
s = socket.create_connection(("127.0.0.1", 11080))
s.sendall(b"\x05\x01\x00"); s.recv(2)
s.sendall(b"\x05\x01\x00\x03\x0bnonexistent" + struct.pack(">H", 80))
r = s.recv(10)
print("PASS bad name refused" if r and r[1] != 0 else f"FAIL bad name: {r!r}")
EOF
kill -TERM $KP 2>/dev/null; sleep 0.5
grep -q "stopping" "$T/kgnet.log"; check "SIGTERM -> AT+RST" $?
[ $fails = 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; tail -20 "$T/kgnet.log"; }
exit $fails
