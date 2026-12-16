"""pgr3_stream2.py: PGR3 .stream2 reader (textures and meshes, both streamed per zone).

A .stream2 is a sequence of items, each starting with the blob version u32 0x00080005 (big-endian):
  - texture set:  0x00080005, u32 0, u32 0, u32 n, then n texture records (see read_textures)
  - mesh:         0x00080005, u32 k (streams: 2 in the cities, 1 in cars), u32 nv, u32 ne, ne x (u16 type, u16 usage, u16 index), data blob (VB0),
                  f32 scale, f32 offset[3], f32 extra[3],
                  [k = 2: u32 nv, u32 1, (u16 6, u16 3, u16 1), data blob (VB1, 4 bytes per vertex), f32 x7,]
                  data blob (IB, u16),  u32 0, u32 0
  - empty:        0x00080005, u32 0, u32 0, u32 0
A data blob = u32 count, u32 0, u32 raw size, u32 compressed size, zlib stream (78 da).
STRM (in the scene .pak) lists 356 (offset, size) zones of the file."""
import struct
import zlib

import numpy as np

VER = b'\x00\x08\x00\x05'


def blob(d, p):
    cnt, z, raw, cs = struct.unpack_from('>4I', d, p)
    if z != 0 or cs == 0 or cs > 0x1000000 or d[p + 16] != 0x78:
        raise ValueError('not a blob at %#x' % p)
    out = zlib.decompress(d[p + 16:p + 16 + cs])
    assert len(out) == raw, (hex(p), len(out), raw)
    return cnt, out, p + 16 + cs


def read_mesh(d, p):
    """Mesh item at p (pointing at 0x00080005). Returns (dict, end) or raises."""
    assert d[p:p + 4] == VER
    kind, nv, ne = struct.unpack_from('>3I', d, p + 4)
    if kind not in (1, 2) or ne == 0 or ne > 16:
        raise ValueError('not a mesh')
    q = p + 16
    elems = [struct.unpack_from('>3H', d, q + 6 * i) for i in range(ne)]
    q += 6 * ne
    cnt, vb0, q = blob(d, q)
    assert cnt == nv
    f0 = struct.unpack_from('>7f', d, q)
    q += 28
    elems1, vb1, f1 = [], b'', None
    if kind == 2:  # (a second stream: the lightmap coordinate, type 6 usage 3 index 1)
        nv1, ne1 = struct.unpack_from('>2I', d, q)
        q += 8
        elems1 = [struct.unpack_from('>3H', d, q + 6 * i) for i in range(ne1)]
        q += 6 * ne1
        cnt, vb1, q = blob(d, q)
        f1 = struct.unpack_from('>7f', d, q)
        q += 28
    ni, ib, q = blob(d, q)
    tail = d[q:q + 8]
    return {'at': p, 'nv': nv, 'elems': elems, 'stride': len(vb0) // nv, 'vb0': vb0, 'f0': f0, 'elems1': elems1,
            'vb1': vb1, 'f1': f1, 'ib': np.frombuffer(ib, '>u2').astype(np.int64), 'tail': tail}, q + 8


def meshes(d, lo=0, hi=None, kinds=(2,)):
    """All mesh items in d[lo:hi], by scanning for the version word + kind (2 = two streams: the city; 1 = one: cars)."""
    hi = len(d) if hi is None else hi
    out = []
    for kind in kinds:
        tag = VER + struct.pack('>I', kind)
        p = d.find(tag, lo, hi)
        while p >= 0:
            try:
                m, e = read_mesh(d, p)
                out.append(m)
                p = d.find(tag, e, hi)
                continue
            except Exception:
                pass
            p = d.find(tag, p + 4, hi)
    out.sort(key=lambda m: m['at'])
    return out


def positions(m):
    """VB0 element 0 = (type 7, usage 1): s16 x4 big-endian (w = 6305 always); position = f0[1:4] + xyz * f0[4]."""
    a = np.frombuffer(m['vb0'], '>i2').reshape(m['nv'], -1)
    s = m['f0'][4]
    return a[:, :3].astype(np.float64) * s + np.array(m['f0'][1:4])


# Texture formats seen in stream2 texture records (fmt word) -> Xenos format numbers of fm3_tex
TEX_FMT = {4: 18, 7: 20, 10: 49}


def read_texset(d, p):
    """Texture-set item at p: 0x00080005, u32 0, u32 0, u32 n, then n records:
    u8 1, u32 w, u32 h, u32 W, u32 H, u16 fmt, i32 mips (-1: no data here); with data: u32 0 / -1, u32 0x80000000,
    u32 1, u32 raw, u32 0, u32 raw, u32 compressed, zlib (raw = Xenos-tiled mip chain, base level first).
    Returns ([dict], end)."""
    assert d[p:p + 4] == VER
    a, b, n = struct.unpack_from('>3I', d, p + 4)
    if a != 0 or b != 0 or n > 255:
        raise ValueError('not a texture set')
    q = p + 16
    out = []
    for i in range(n):
        if d[q] == 0 and q + 1 < len(d) and d[q + 1] in (0, 1):
            # (an empty slot is one 0 byte: London's shared template set 18950 starts with two, the slots the
            # materials name as "no texture")
            out.append({'w': 0, 'h': 0, 'W': 0, 'H': 0, 'fmt': 0, 'mips': -1, 'data': None})
            q += 1
            continue
        if d[q] != 1:
            if out and any(t['data'] is not None for t in out):
                break  # (the Joss's 43-record set ends 4 bytes before the first mesh: kept what was read)
            raise ValueError('bad texture record at %#x' % q)
        w, h, W, H = struct.unpack_from('>4I', d, q + 1)
        fmt, = struct.unpack_from('>H', d, q + 17)
        mips, = struct.unpack_from('>i', d, q + 19)
        q += 23
        t = {'w': w, 'h': h, 'W': W, 'H': H, 'fmt': fmt, 'mips': mips, 'data': None}
        if mips != -1:
            x, flag = struct.unpack_from('>iI', d, q)
            one, raw, z, raw2, cs = struct.unpack_from('>5I', d, q + 8)
            q += 28
            t['data'] = zlib.decompress(d[q:q + cs])
            q += cs
            if i + 1 < n and d[q] != 1:
                # (cars: a few bytes after a texture's data, 1 on the Joss; the next record is found by its shape)
                for k in range(1, 9):
                    w2, h2 = struct.unpack_from('>II', d, q + k + 1)
                    if d[q + k] == 1 and 0 < w2 <= 4096 and 0 < h2 <= 4096:
                        q += k
                        break
        out.append(t)
    return out, q


def texture_sets(d, res, zone_starts):
    """Best (largest) version of every texture slot of a resource: [dict] or None. res = STRM records of it."""
    best = None
    for z, off, size, size2 in res:
        if size <= 0x14:
            continue
        try:
            ts, _ = read_texset(d, zone_starts[z] + off)
        except Exception:
            continue
        if best is None or len(ts) != len(best):
            best = ts if best is None or len(ts) > len(best) else best
            continue
        best = [t if (t['data'] is not None and (b['data'] is None or t['w'] * t['h'] > b['w'] * b['h'])) else b
                for t, b in zip(ts, best)]
    return best


def read_strm(s):
    """STRM chunk: u32 n zones, n x (u32 offset, u32 size) into the .stream2; u32 resource count, then per resource u32 k
    and k records (u32 zone, u32 offset in zone, u32 stored size, u32 size): where its item is (one per streaming level).
    Returns (zone_starts, resources)."""
    n, = struct.unpack_from('>I', s, 0)
    zones = [struct.unpack_from('>II', s, 4 + 8 * i)[0] for i in range(n)]
    p = 4 + 8 * n
    cnt, = struct.unpack_from('>I', s, p)
    p += 4
    res = []
    for r in range(cnt):
        k, = struct.unpack_from('>I', s, p)
        p += 4
        res.append([struct.unpack_from('>4I', s, p + 16 * i) for i in range(k)])
        p += 16 * k
    return zones, res
