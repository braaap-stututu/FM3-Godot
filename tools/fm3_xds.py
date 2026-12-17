"""FM3's UI textures (.xds, Media\\UI\\Textures.zip: track logos, minimaps, track pictures): read and write.

A 52-byte header (big-endian words; at 0x1C the Xenos texture fetch constant: tiled, pitch in 32-texel units;
0x20 = 0x86, k_8_8_8_8 with endian 8-in-32; 0x24 = (w - 1) | (h - 1) << 13), then the texels in the console's tiled
order, each stored A R G B. The layout as FM3-ReGPU's tools/glyphs/GlyphArt.cs writes the button icons.

    python tools/fm3_xds.py <in.xds> <out.png>         (decode)
"""
import struct
import sys

import numpy as np


def tiled_offset(x, y, pitch):
    outer = (((y >> 5) * (pitch >> 5)) + (x >> 5)) << 6
    inner = (((y >> 1) & 7) << 3) | (x & 7)
    b = (outer | inner) << 2
    bank = (y >> 4) & 1
    pipe = ((x >> 3) & 3) ^ (((y >> 3) & 1) << 1)
    return ((y & 1) << 4) | (pipe << 6) | (bank << 11) | (b & 0xF) | (((b >> 4) & 1) << 5) | (((b >> 5) & 7) << 8) | \
        ((b >> 8) << 12)


def _offsets(w, h, pitch):
    ys, xs = np.mgrid[0:h, 0:w]
    f = np.vectorize(tiled_offset, otypes=[np.int64])
    return f(xs, ys, pitch)


def read(data):
    """RGBA (h, w, 4) uint8 from an .xds of format k_8_8_8_8."""
    words = struct.unpack_from('>13I', data, 0)
    if words[8] & 0x3F != 6:
        raise ValueError('not k_8_8_8_8 (format word %08x)' % words[8])
    w = (words[9] & 0x1FFF) + 1
    h = ((words[9] >> 13) & 0x1FFF) + 1
    pitch = ((words[7] >> 22) & 0x1FF) * 32
    o = 52 + _offsets(w, h, pitch)
    b = np.frombuffer(data, np.uint8)
    a, r, g, bl = b[o], b[o + 1], b[o + 2], b[o + 3]
    return np.stack([r, g, bl, a], -1)


def write(rgba):
    """An .xds from RGBA (h, w, 4) uint8."""
    rgba = np.asarray(rgba, np.uint8)
    h, w = rgba.shape[:2]
    pitch = max(32, (w + 31) // 32 * 32)
    rows = max(32, (h + 31) // 32 * 32)
    f = bytearray(52 + pitch * rows * 4)
    struct.pack_into('>I', f, 0x00, 3)
    struct.pack_into('>I', f, 0x04, 1)
    struct.pack_into('>I', f, 0x14, 0xFFFF0000)
    struct.pack_into('>I', f, 0x18, 0xFFFF0000)
    struct.pack_into('>I', f, 0x1C, 0x80000002 | ((pitch // 32) << 22))
    struct.pack_into('>I', f, 0x20, 0x86)
    struct.pack_into('>I', f, 0x24, (w - 1) | ((h - 1) << 13))
    struct.pack_into('>I', f, 0x28, 0x00000C14)
    struct.pack_into('>I', f, 0x30, 0x00000A00)
    o = 52 + _offsets(w, h, pitch)
    b = np.frombuffer(f, np.uint8).copy()
    b[o] = rgba[..., 3]
    b[o + 1] = rgba[..., 0]
    b[o + 2] = rgba[..., 1]
    b[o + 3] = rgba[..., 2]
    return bytes(b)


if __name__ == '__main__':
    from PIL import Image
    Image.fromarray(read(open(sys.argv[1], 'rb').read()), 'RGBA').save(sys.argv[2])
