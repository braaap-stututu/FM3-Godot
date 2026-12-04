"""captex_decode.py <tex-name.txt> [slot] [--px x,y ...]: decode a texture captex.ps1 read from the running game.

The .txt holds the capture's draw line (" t<slot>=<fmt> <w>x<h>@<addr> ... [d0 d1 d2 d3 d4 d5]"), the .bin beside it
the raw tiled bytes. Writes tex-<name>.png (RGBA) and prints the mean of each 32-texel column band plus any --px texels
(2026-12-04: the decals' one-texel light in the lightmap atlas's right column).
"""
import os
import re
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import numpy as np
import fm3_tex


def main():
    txt = sys.argv[1]
    slot = sys.argv[2] if len(sys.argv) > 2 and not sys.argv[2].startswith('--') else '7'
    px = []
    if '--px' in sys.argv:
        px = [tuple(int(v) for v in a.split(',')) for a in sys.argv[sys.argv.index('--px') + 1:]]
    line = open(txt).read()
    m = re.search(r' t%s=(\S+) (\d+)x(\d+)@([0-9A-F]{8}) .*?\[([0-9A-F]{8}) ([0-9A-F]{8}) ([0-9A-F]{8}) ([0-9A-F]{8})' % slot, line)
    if not m:
        sys.exit('no t%s fetch in %s' % (slot, txt))
    w, h = int(m.group(2)), int(m.group(3))
    d1 = int(m.group(6), 16)
    fmt, endian = d1 & 0x3F, (d1 >> 6) & 3
    tiled = bool(int(m.group(5), 16) & (1 << 31)) or True  # (the tracks' textures are tiled)
    data = open(txt[:-4] + '.bin', 'rb').read()
    img = fm3_tex.decode(data, w, h, fmt, endian, tiled=tiled)
    if img is None:
        sys.exit('format %d not supported' % fmt)
    out = txt[:-4] + '.png'
    sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'live'))
    try:
        from PIL import Image  # noqa
        Image.fromarray(img).save(out)
    except ImportError:
        import zlib, struct
        raw = b''.join(b'\0' + img[y].tobytes() for y in range(h))
        def chunk(t, d):
            return struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d) & 0xffffffff)
        open(out, 'wb').write(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 6, 0, 0, 0))
                              + chunk(b'IDAT', zlib.compress(raw, 6)) + chunk(b'IEND', b''))
    print('%s: fmt %d endian %d %d x %d -> %s' % (os.path.basename(txt), fmt, endian, w, h, out))
    for x0 in range(0, w, 32):
        band = img[:, x0:x0 + 32, :3].reshape(-1, 3)
        print('  columns %3d-%3d mean %s, non-black %.1f%%' % (x0, x0 + 31, band.mean(0).round(1),
                                                             100.0 * (band.max(1) > 8).mean()))
    for x, y in px:
        print('  texel (%d, %d) = %s' % (x, y, img[y, x].tolist()))


if __name__ == '__main__':
    main()
