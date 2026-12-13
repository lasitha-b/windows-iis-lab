#!/usr/bin/env python3
"""List the images inside a Windows install.wim read from stdin (stdlib only).

    7z x -so SERVER_EVAL.iso sources/install.wim | python3 wim-images.py [--check INDEX]

Reads the 208-byte WIM header, skips to the XML metadata resource and prints one
line per image:  <index>\t<EDITIONID>\t<INSTALLATIONTYPE>\t<display name>
With --check N, exits 0 only if image N is a Server Standard edition with the
"Server" (Desktop Experience) installation type.
"""
import struct
import sys
import xml.etree.ElementTree as ET


def read_exact(stream, n):
    buf = bytearray()
    while len(buf) < n:
        chunk = stream.read(min(n - len(buf), 1 << 20))
        if not chunk:
            raise EOFError("unexpected end of WIM stream")
        buf += chunk
    return bytes(buf)


def main():
    check = None
    if len(sys.argv) == 3 and sys.argv[1] == "--check":
        check = sys.argv[2]
    src = sys.stdin.buffer
    hdr = read_exact(src, 208)
    if hdr[:8] != b"MSWIM\0\0\0":
        sys.exit("not a WIM file (bad magic)")
    # rhXmlData RESHDR at 0x48: 7-byte size + 1-byte flags, 8-byte offset, 8-byte original size
    size = int.from_bytes(hdr[0x48:0x4F], "little")
    (offset,) = struct.unpack_from("<Q", hdr, 0x50)
    pos = 208
    while pos < offset:  # stream forward to the XML resource
        step = min(offset - pos, 1 << 22)
        read_exact(src, step)
        pos += step
    data = read_exact(src, size)
    root = ET.fromstring(data.decode("utf-16"))
    found = {}
    for img in root.findall("IMAGE"):
        idx = img.get("INDEX")
        win = img.find("WINDOWS")
        edition = win.findtext("EDITIONID", "") if win is not None else ""
        itype = win.findtext("INSTALLATIONTYPE", "") if win is not None else ""
        name = img.findtext("DISPLAYNAME") or img.findtext("NAME") or ""
        found[idx] = (edition, itype)
        print(f"{idx}\t{edition}\t{itype}\t{name}")
    if check is not None:
        edition, itype = found.get(check, ("", ""))
        ok = edition.startswith("ServerStandard") and itype == "Server"
        sys.exit(0 if ok else 3)


if __name__ == "__main__":
    main()
