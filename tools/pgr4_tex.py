"""pgr4_tex.py: PGR4 texture-set items (car SCNE and .stream2) -> RGBA arrays / PNG.

Texture set item: blob version (0x00080005 car / 0x00080006 stream2), u32 0, u32 0, u32 n, then n slots:
  u8 0                     = empty slot
  u8 1, u32 w, u32 h, u32 W, u32 H, u16 fmt, i32 mips, u32 0,
     if mips != -1: u32 0x80000000, blob (u32 1, u32 raw, u32 0, u32 raw, u32 packed, body: zlib or XMem LZX)
The data is the Xenos-tiled mip chain, base level first (fmt 4 = DXT1, 7 = DXT5, 10 = DXN as PGR3: pgr3_stream2.TEX_FMT).
This is PGR3's record (pgr3_stream2.read_texset) plus the empty-slot byte and the u32 after mips on records without data.
"""
import os
import struct
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import fm3_tex  # noqa: E402
from pgr3_stream2 import TEX_FMT  # noqa: E402
from pgr4_scne import VERS  # noqa: E402

FMT = dict(TEX_FMT)
FMT.update({2: 26, 6: 19, 5: 19})  # (guesses for formats not seen in PGR3; decoded only if fm3_tex knows them)


def read_texset(d, p, data=True, only=None):
    """Texture set at p -> ([slot dict or None], end). Slot: w, h, W, H, fmt, mips, data (bytes or None).
    only = a slot index: decompress only that slot's data."""
    assert d[p:p + 4] in VERS
    a, b, n = struct.unpack_from('>3I', d, p + 4)
    if a or b or n > 1024:  # (St Petersburg's city-wide set 18051 has 397 slots: at 256 its textures were lost, 79 % grey)
        raise ValueError('not a texture set')
    q = p + 16
    out = []
    for i in range(n):
        flag = d[q]
        if flag == 0:
            out.append(None)
            q += 1
            continue
        if flag != 1:
            raise ValueError('bad texture slot at %#x' % q)
        w, h, W, H = struct.unpack_from('>4I', d, q + 1)
        fmt, = struct.unpack_from('>H', d, q + 17)
        mips, = struct.unpack_from('>i', d, q + 19)
        q += 23
        t = {'w': w, 'h': h, 'W': W, 'H': H, 'fmt': fmt, 'mips': mips, 'data': None}
        x, = struct.unpack_from('>I', d, q)
        if mips != -1 or (x == 0 and d[q + 4] in (0, 1)):
            q += 4  # (a record without data: the u32 0 is there in some sets, absent in others, e.g. Macau's 16262)
        if mips != -1:
            flag2, one, raw, z, raw2, cs = struct.unpack_from('>6I', d, q)
            q += 24
            if data and (only is None or only == i):
                body = d[q:q + cs]
                if body[0] == 0x78 and d[p + 3] == 5:  # (0x00080005 items: zlib; 0x00080006: LZX, which can start 0x78)
                    import zlib
                    t['data'] = zlib.decompress(body)
                else:
                    import pgr4_lzx
                    t['data'] = pgr4_lzx.decompress(body, raw)
            q += cs
        out.append(t)
    return out, q


def texsets(d, lo=0, hi=None):
    """[(offset, slots)] of every texture set item in d[lo:hi]."""
    hi = len(d) if hi is None else hi
    out = []
    p = lo
    while True:
        cands = [x for x in (d.find(v + b'\0\0\0\0\0\0\0\0', p, hi) for v in VERS) if x >= 0]
        if not cands:
            break
        p = min(cands)
        try:
            ts, e = read_texset(d, p)
            if any(t is not None for t in ts):
                out.append((p, ts))
            p = max(e, p + 4)
        except Exception:
            p += 4
    return out


def best_slot(d, levels, zones, slot):
    """The largest stored version (with data) of a texture-set slot over a STRM resource's levels
    [(zone, offset, stored size, size)]: slot dict with data, or None (levels that do not decode are skipped)."""
    cands = []
    for z, off, st, sz in levels:
        if st <= 0x14:
            continue
        try:
            ts, _ = read_texset(d, zones[z] + off, data=False)
        except Exception:
            continue
        if slot < len(ts) and ts[slot] is not None and ts[slot]['mips'] != -1:
            cands.append((ts[slot]['w'] * ts[slot]['h'], zones[z] + off))
    for size, p in sorted(cands, reverse=True):
        try:
            ts, _ = read_texset(d, p, only=slot)
            return ts[slot]
        except Exception:
            continue
    return None


def image(t):
    """RGBA (h, w, 4) of a slot's base level, or None."""
    if t is None or t['data'] is None or t['fmt'] not in FMT:
        return None
    return fm3_tex.decode(t['data'], t['w'], t['h'], FMT[t['fmt']], 1)


def save_png(img, path, maxsize=1024):
    from PIL import Image
    im = Image.fromarray(img, 'RGBA')
    if max(im.size) > maxsize:
        f = maxsize / max(im.size)
        im = im.resize((max(1, int(im.size[0] * f)), max(1, int(im.size[1] * f))), Image.LANCZOS)
    im.save(path)


def wave_normal(path, n=256, seed=3):
    """A tileable wave normal map (PNG, tangent space, 0.5 + 0.5 n): the cities' water (shader 0x139) names no texture
    of its own (both its texture-table refs are -1; the game's water normals are not in the city files), and the
    viewer's water shader needs one. Generated: a height field of random low-frequency waves (whole periods across the
    tile, so it repeats seamlessly), its gradient as the normal."""
    from PIL import Image
    rng = np.random.default_rng(seed)
    y, x = np.mgrid[0:n, 0:n] / n * 2 * np.pi
    h = np.zeros((n, n))
    for _ in range(80):
        kx, ky = rng.integers(-12, 13, 2)
        if kx == 0 and ky == 0:
            continue
        amp = 1.0 / np.hypot(kx, ky) ** 2.0
        h += amp * np.sin(kx * x + ky * y + rng.uniform(0, 2 * np.pi))
    gx = (np.roll(h, -1, 1) - np.roll(h, 1, 1)) * n / (4 * np.pi)
    gy = (np.roll(h, -1, 0) - np.roll(h, 1, 0)) * n / (4 * np.pi)
    v = np.stack([-gx, -gy, np.ones_like(h) * 3.0], 2)
    v /= np.linalg.norm(v, axis=2, keepdims=True)
    Image.fromarray(np.clip((v * 0.5 + 0.5) * 255 + 0.5, 0, 255).astype(np.uint8), 'RGB').save(path)
