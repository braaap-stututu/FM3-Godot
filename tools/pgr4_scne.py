"""pgr4_scne.py: PGR4 (Xbox 360) geometry items, shared by cars (.pak_hrd SCNE) and tracks (.stream2 / scene .pak).

The container (ENDI/ENSW chunks) is PGR3's: pgr3_pak.walk. Geometry is stored as "items" that start with a blob version
word (0x00080005 in car SCNE, 0x00080006 in PGR4 .stream2), followed by (big-endian u32):

  kind  0: texture set   (u32 0, u32 0, u32 n textures, ...)  -> pgr4_tex.py
  kind  k>=1: mesh with k vertex streams:
        u32 nv, u32 ne, ne x (u16 type, u16 usage, u16 usage index), blob VB0, f32[7]
        (k-1) x [u32 nv, u32 ne, elements, blob VBi, f32[7]]
        blob IB (u16, triangle strips, 0xFFFF = restart), u32 0, u32 0
A blob is pgr3_stream2.blob: u32 count, u32 0, u32 raw size, u32 zlib size, zlib stream.

Vertex element types (bytes; sizes checked against every stride of Macau and the MX-5): 7 = s16 x4 (position xyz + a
part index in w on cars), 9 = f32 x3 (position, a few city meshes), 22 = 10:10:10 signed (x in the low bits; usage 2
index 0 normal, 1 / 2 tangent frame), 6 = s16 x2 (texcoord), 8 = f32 x2 (texcoord / other), 1 = u8 x4 (colour),
4 / 24 = 4 bytes (usage 5, other).
Decoding (f0 = the first stream's 7 floats): city position = raw * f0[4] + f0[1:4] (as PGR3); UV0 = raw * f0[0] +
f0[5:7]. Cars have f0 = (1, 0, 0, 0, 1, 0, 0): position = raw * a per-car scale (pgr4_car), UV = raw / 320.
Streams: a later stream without a position element is parallel to stream 0 (cities: the lightmap UV); one with a
position element appends vertices (car kind-2 items).
"""
import struct
import sys
import os
import zlib

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from pgr3_stream2 import blob  # noqa: E402  (u32 count, 0, raw, zsize, zlib)

VERS = (b'\x00\x08\x00\x05', b'\x00\x08\x00\x06')
TSIZE = {7: 8, 22: 4, 6: 4, 1: 4, 4: 4, 8: 8, 9: 12, 24: 4}  # (sizes checked against every stride of Macau + MX-5)


def blob_any(d, p):
    """A data blob: u32 count, u32 0, u32 raw size, u32 packed size, body. The body is zlib (78 xx: PGR3, PGR4 car
    SCNE) or XMem LZX (PGR4 .stream2, pgr4_lzx); an empty blob has raw 0 and packed 0."""
    cnt, z, raw, cs = struct.unpack_from('>4I', d, p)
    if cs == 0 and raw == 0 and z == 0:
        return cnt, b'', p + 16
    if z != 0 or cs > 0x1000000 or raw > 0x4000000 or p + 16 + cs > len(d):
        raise ValueError('not a blob at %#x' % p)
    body = d[p + 16:p + 16 + cs]
    if body[0] == 0x78:
        return blob(d, p)
    import pgr4_lzx
    return cnt, pgr4_lzx.decompress(body, raw), p + 16 + cs


def read_item(d, p):
    """Mesh item at p -> dict(kind, nv, streams=[(elems, vb bytes, f32[7])], ib u16 array, end)."""
    assert d[p:p + 4] in VERS, d[p:p + 4]
    kind, nv, ne = struct.unpack_from('>3I', d, p + 4)
    if kind < 1 or kind > 4 or ne == 0 or ne > 16 or nv == 0 or nv > 0x100000:
        raise ValueError('not a mesh item')
    q = p + 16
    streams = []
    for k in range(kind):
        if k:
            nv2, ne = struct.unpack_from('>2I', d, q)
            q += 8
            if ne == 0 or ne > 16:
                raise ValueError('bad stream')
        el = [struct.unpack_from('>3H', d, q + 6 * i) for i in range(ne)]
        q += 6 * ne
        cnt, vb, q = blob_any(d, q)
        f = struct.unpack_from('>7f', d, q)
        q += 28
        streams.append((el, vb, f))
    ni, ib, q = blob_any(d, q)
    return {'at': p, 'kind': kind, 'nv': nv, 'streams': streams, 'ib': np.frombuffer(ib, '>u2'), 'end': q + 8,
            'tail': d[q:q + 8]}


def items(d, lo=0, hi=None):
    """All mesh items in d[lo:hi] (scan for the version word, try to parse)."""
    hi = len(d) if hi is None else hi
    out = []
    p = lo
    while True:
        cands = [x for x in (d.find(v, p, hi) for v in VERS) if x >= 0]
        if not cands:
            break
        p = min(cands)
        try:
            it = read_item(d, p)
            out.append(it)
            p = it['end']
            continue
        except Exception:
            pass
        p += 4
    return out


def decode(it):
    """Vertex arrays of all streams, concatenated (a kind-k item's index buffer counts the vertices of stream 0, then
    stream 1, ...; the streams differ in format, e.g. stream 1 adds tangents). Missing attributes are filled with 0."""
    parts = []
    for k in range(it['kind']):
        p = decode_stream(it, k)
        if not p['n']:
            continue
        if parts and 'pos' not in p and p['n'] == parts[0]['n']:
            parts[0].update({kk: v for kk, v in p.items() if kk != 'n'})  # parallel stream (track: lightmap UV)
        else:
            parts.append(p)  # appended vertices (car kind-2 items)
    keys = set().union(*[set(p) for p in parts]) - {'n'}
    out = {}
    for k in keys:
        ref = next(p[k] for p in parts if k in p)
        out[k] = np.concatenate([p[k] if k in p else np.zeros((p['n'],) + ref.shape[1:], ref.dtype) for p in parts])
    return out


def decode_stream(it, stream=0):
    """Vertex arrays of a stream: dict usage -> array. 'pos' raw s16 xyz (float), 'part' (w), 'nrm' (unit),
    'uv0'/'uv1' raw s16 (float), 'col' u8 x4."""
    el, vb, f = it['streams'][stream]
    if not vb:
        return {'n': 0}
    nv = it['nv'] if stream == 0 else len(vb) // sum(TSIZE[e[0]] for e in el)
    if not any(e[0] == 7 for e in el) and len(vb) == it['nv'] * sum(TSIZE[e[0]] for e in el):
        nv = it['nv']
    stride = len(vb) // nv
    a = np.frombuffer(vb, np.uint8).reshape(nv, stride)
    out = {}
    off = 0
    for (t, usage, idx) in el:
        n = TSIZE.get(t)
        if n is None:
            raise ValueError('unknown element type %d' % t)
        raw = a[:, off:off + n].copy()
        if t == 7:
            s = raw.view('>i2').astype(np.float64)
            if usage == 1:
                out['pos'] = s[:, :3]
                out['part'] = s[:, 3].astype(np.int32)
        elif t == 22:
            w = raw.view('>u4')[:, 0]
            c = [((((w >> sh) & 1023).astype(np.int32) ^ 512) - 512) / 511.0 for sh in (0, 10, 20)]
            v = np.stack(c, 1)
            out[{0: 'nrm', 1: 'tan', 2: 'bin'}.get(idx, 'n%d' % idx) if usage == 2 else 'u%d_%d' % (usage, idx)] = v
        elif t == 6:
            out['uv%d' % idx if usage == 3 else 'u%d_%d' % (usage, idx)] = raw.view('>i2').astype(np.float64)
        elif t == 8:
            out['uv%d' % idx if usage == 3 else 'f8_%d_%d' % (usage, idx)] = raw.view('>f4').astype(np.float64)
        elif t == 9:
            out['pos9' if usage == 1 else 'f%d_%d' % (usage, idx)] = raw.view('>f4').astype(np.float64)
        elif t == 1:
            out['col' if usage == 4 else 'c%d_%d' % (usage, idx)] = raw
        else:
            out['t%d_u%d_%d' % (t, usage, idx)] = raw
        off += n
    assert off == stride, (el, stride)
    out['n'] = nv
    return out


def strip_to_list(ib, lo=0, n=None):
    """Triangle strips (0xFFFF restarts) -> (m, 3) triangle list, degenerate triangles dropped, winding alternated."""
    ib = np.asarray(ib[lo:] if n is None else ib[lo:lo + n]).astype(np.int64)
    tris = []
    cut = np.flatnonzero(ib == 0xFFFF)
    starts = np.concatenate([[0], cut + 1])
    ends = np.concatenate([cut, [len(ib)]])
    for s, e in zip(starts, ends):
        st = ib[s:e]
        if len(st) < 3:
            continue
        a, b, c = st[:-2], st[1:-1], st[2:]
        odd = (np.arange(len(a)) & 1).astype(bool)
        t = np.stack([a, np.where(odd, c, b), np.where(odd, b, c)], 1)
        good = (a != b) & (b != c) & (a != c)
        tris.append(t[good])
    return np.concatenate(tris) if tris else np.zeros((0, 3), np.int64)
