"""Split a GT4.VOL file into its sector-aligned PDI deflate blocks (the clear ones).

GT4's big files (crs/cNNNN courses, car/packN/pkNNNN cars) are runs of sector-aligned blocks, each
u32 0xFFF7EEC5, u32 -size, raw deflate. Some blocks (course headers) are not in that form and are
skipped (listed as 'opaque').
Usage: python gt4_unpack.py <vol path, e.g. car/pack1/pk0100> <out dir>
"""
import os
import re
import struct
import sys
import zlib

import gt4_vol

MAGIC = b'\xc5\xee\xf7\xff'


def blocks(r):
    """[(offset, bytes or None)] for every sector-aligned block of the stored file."""
    out = []
    p = 0
    opaque = None
    while p < len(r):
        if r[p:p + 4] == MAGIC:
            n = -struct.unpack_from('<i', r, p + 4)[0]
            d = zlib.decompressobj(-15)
            try:
                u = d.decompress(r[p + 8:p + 8 + n + 65536 + n // 2])
            except zlib.error:
                u = None
            if u is not None and len(u) == n:
                if opaque is not None:
                    out.append((opaque, None))
                    opaque = None
                out.append((p, u))
                used = len(r[p + 8:p + 8 + n + 65536 + n // 2]) - len(d.unused_data)
                p = (p + 8 + used + 2047) // 2048 * 2048
                continue
        if opaque is None:
            opaque = p
        p += 2048
    if opaque is not None:
        out.append((opaque, None))
    return out


def main():
    v = gt4_vol.Vol()
    name, outdir = "/" + sys.argv[1].lstrip("/"), sys.argv[2]
    os.makedirs(outdir, exist_ok=True)
    r = v.raw(name)
    for i, (off, u) in enumerate(blocks(r)):
        if u is None:
            print('%4d %8x opaque' % (i, off))
            continue
        tag = u[:4].decode('latin1') if u[:4].isalnum() else u[:4].hex()
        print('%4d %8x %8d %s' % (i, off, len(u), tag))
        open(os.path.join(outdir, '%04d_%s.bin' % (i, re.sub('[^A-Za-z0-9]', '_', tag))), 'wb').write(u)


if __name__ == '__main__':
    main()
