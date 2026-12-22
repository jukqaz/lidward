#!/usr/bin/env python3
"""Pack an .iconset or recompress an existing .icns losslessly.

`iconutil -c icns` stores its PNGs with light compression. This runs
iconutil, then passes every PNG entry through Zopfli and rewrites the
container (type, big-endian length, data). Pixels and every other entry
(the small ARGB sizes, `info`) stay exactly as iconutil wrote them.

  python3 -m venv /tmp/zp && /tmp/zp/bin/pip install zopfli
  swift app/tools/make-icon.swift /tmp/icon           # writes AppIcon.iconset
  /tmp/zp/bin/python app/tools/pack-icon.py /tmp/icon/AppIcon.iconset \
      app/Lidward/Resources/AppIcon.icns
"""
import pathlib
import struct
import subprocess
import sys
import tempfile
from functools import cache

from zopfli.png import optimize

PNG = b"\x89PNG\r\n\x1a\n"


@cache
def pack_png(data):
    # The same pixels can occur at both 1x and 2x. Keep both icon entries.
    # Trying every PNG filter helps at small sizes only.
    width = struct.unpack_from(">I", data, 16)[0]
    return optimize(data, filter_strategies="01234mepb" if width <= 256 else None,
                    num_iterations=45, num_iterations_large=45)


def main():
    src, dst = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    if src.is_dir():
        with tempfile.TemporaryDirectory() as tmp:
            raw = pathlib.Path(tmp) / "raw.icns"
            subprocess.run(["iconutil", "-c", "icns", "-o", str(raw), str(src)], check=True)
            data = raw.read_bytes()
    else:
        data = src.read_bytes()
    if data[:8] != struct.pack(">4sI", b"icns", len(data)):
        raise ValueError("invalid icon header")
    body, i = b"", 8
    while i < len(data):
        ostype, size = struct.unpack_from(">4sI", data, i)
        if size < 8 or i + size > len(data):
            raise ValueError("invalid icon entry")
        payload = data[i + 8 : i + size]
        if payload.startswith(PNG):
            payload = min(payload, pack_png(payload), key=len)
        body += ostype + struct.pack(">I", len(payload) + 8) + payload
        i += size
    dst.write_bytes(b"icns" + struct.pack(">I", len(body) + 8) + body)
    print(f"{dst} ({len(data):,} -> {dst.stat().st_size:,} bytes)")


if __name__ == "__main__":
    main()
