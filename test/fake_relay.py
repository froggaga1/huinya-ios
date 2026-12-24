"""Stands in for the mod on the server: one room, plays back a recorded test pattern to whoever watches."""
import socket, struct, sys, threading, time

data, records, at = open(sys.argv[1], "rb").read(), [], 0
while at < len(data):
    ms, n, kind = struct.unpack(">IIB", data[at:at + 9])
    records.append((ms, kind, data[at + 9:at + 9 + n]))
    at += 9 + n
start = next(d for _, k, d in records if k == 1)
media = [r for r in records if r[1] in (2, 3)]

def s(text):
    b = text.encode()
    return bytes([len(b)]) + b

def serve(c):
    lock, watching, stats = threading.Lock(), threading.Event(), {}
    def send(kind, payload):
        with lock:
            c.sendall(struct.pack(">HB", len(payload) + 1, kind) + payload)
    def read(n):
        b = b""
        while len(b) < n:
            d = c.recv(n - len(b))
            if not d: raise OSError
            b += d
        return b
    def play():
        watching.wait()
        for _ in range(3):
            t0, base = time.time(), media[0][0]
            for ms, kind, d in media:
                time.sleep(max(0, (ms - base) / 1000 - (time.time() - t0)))
                if not watching.is_set(): return
                send(0x86, b"\0\1" + bytes([kind]) + d)
        time.sleep(3)
        send(0x86, b"\0\1\0")
        print("stopped sharing", flush=True)
    try:
        assert read(4) == b"HUY1"
        while True:
            n, kind = struct.unpack(">HB", read(3))
            p = read(n - 1)
            if kind not in (2, 3): print("got", hex(kind), p[:40], flush=True)
            if kind == 1:
                send(0x81, s("TEST") + b"\0\2\1")
                send(0x83, b"\2" + b"\0\1\0" + s("Равиль") + b"\0\2\1" + s("iPhone"))
                time.sleep(1.5)
                send(0x86, b"\0\1\1" + start)
                threading.Thread(target=play, daemon=True).start()
            elif kind == 3: send(0x85, p)
            elif kind == 6: watching.set() if p[0] else watching.clear()
            elif kind == 2:
                stats["voice"] = stats.get("voice", 0) + 1
                if stats["voice"] % 100 == 1: print("voice packets", stats["voice"], flush=True)
    except OSError:
        print("gone", stats, flush=True)

l = socket.socket()
l.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
l.bind(("127.0.0.1", 25599))
l.listen()
while True:
    threading.Thread(target=serve, args=(l.accept()[0],), daemon=True).start()
