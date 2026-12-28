#!/usr/bin/env python3
"""Dump the structure of a FireAlpaca / MediBang .mdp file (header, XML, PAC chunks).

Independent of the Swift parser, so it still works on files the extensions reject.
Usage: python3 tools/mdp_inspect.py file.mdp
"""
import struct, sys, zlib

d = open(sys.argv[1], "rb").read()
magic, unk, xml_len, bin_len = struct.unpack_from("<8sIII", d, 0)
print(f"magic={magic!r} unk={unk} xml={xml_len} bin={bin_len} "
      f"(20+xml+bin={20 + xml_len + bin_len}, file={len(d)})")
print(d[20:20 + xml_len].decode("utf-8", "replace"))

off = 20 + xml_len
while off + 132 <= len(d) and d[off:off + 4] == b"PAC ":
    total, comp, dlen, raw = struct.unpack_from("<IIII", d, off + 4)
    name = d[off + 68:off + 132].split(b"\0")[0].decode()
    payload = d[off + total - dlen:off + total]
    info = ""
    if comp == 0 and len(payload) >= 8:  # tiled layer: tileCount, tileSize, then tiles
        n, ts = struct.unpack_from("<II", payload)
        p, sizes = 8, set()
        for _ in range(n):
            tx, ty, method, ln = struct.unpack_from("<IIII", payload, p)
            sizes.add(len(zlib.decompress(payload[p + 16:p + 16 + ln])))
            p += 16 + ln + (-ln) % 4
        info = f" tiles={n} tileSize={ts} bytesPerTile={sorted(sizes)} (32bpp={ts * ts * 4})"
    print(f"@{off:#x} PAC name={name!r} compression={comp} data={dlen} raw={raw}{info}")
    off += total
print(f"end @{off:#x}", "== EOF" if off == len(d) else f"!= EOF ({len(d):#x})")
