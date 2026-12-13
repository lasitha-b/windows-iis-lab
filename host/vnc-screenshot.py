#!/usr/bin/env python3
"""Minimal VNC (RFB, no auth) screenshot to PNG, stdlib only: vnc-screenshot.py host port out.png
Used by `./lab screenshot` to see the headless Packer build VM. Moves the mouse first to wake the display."""
import socket, struct, sys, zlib
host, port, out = sys.argv[1], int(sys.argv[2]), sys.argv[3]
s = socket.create_connection((host, port), timeout=20)
def rx(n):
    b = b""
    while len(b) < n:
        c = s.recv(n - len(b))
        if not c: raise EOFError
        b += c
    return b
rx(12); s.sendall(b"RFB 003.008\n")
n = rx(1)[0]; types = rx(n)
if 1 not in types: sys.exit(f"no 'None' security type: {list(types)}")
s.sendall(b"\x01"); rx(4)
s.sendall(b"\x01")
w, h = struct.unpack(">HH", rx(4)); rx(16); rx(struct.unpack(">I", rx(4))[0])
# 32bpp, depth 24, little endian, true colour, max 255, shifts r16 g8 b0
s.sendall(struct.pack(">B3xBBBBHHHBBB3x", 0, 32, 24, 0, 1, 255, 255, 255, 16, 8, 0))
s.sendall(struct.pack(">BxHi", 2, 1, 0))
import time
for px in (100, 400, 200):
    s.sendall(struct.pack(">BBHH", 5, 0, px, px)); time.sleep(0.3)
time.sleep(3)
s.sendall(struct.pack(">BBHHHH", 3, 0, 0, 0, w, h))
fb = bytearray(w * h * 4)
while True:
    t = rx(1)[0]
    if t != 0: continue
    rx(1); nrect = struct.unpack(">H", rx(2))[0]
    for _ in range(nrect):
        x, y, rw, rh, enc = struct.unpack(">HHHHi", rx(12))
        if enc == -223:  # DesktopSize
            w, h = rw, rh; fb = bytearray(w * h * 4); continue
        data = rx(rw * rh * 4)
        for row in range(rh):
            o = ((y + row) * w + x) * 4
            fb[o:o + rw * 4] = data[row * rw * 4:(row + 1) * rw * 4]
    break
raw = bytearray()
for row in range(h):
    raw.append(0)
    line = fb[row * w * 4:(row + 1) * w * 4]
    for i in range(0, len(line), 4):
        raw += bytes((line[i + 2], line[i + 1], line[i]))
def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff)
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(bytes(raw), 6)) + chunk(b"IEND", b"")
open(out, "wb").write(png); print(f"{w}x{h} -> {out}")
