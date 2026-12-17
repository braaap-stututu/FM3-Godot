"""fm2_rmb.py: Forza Motorsport 2 track models (<track>out.NNNNN.rmb.bin in the track's bin.zip), 2026-12-16.

A CAFF container ("CAFF21.11.05.0034", as FM3's): 0x190-byte header with section records of 0x28 bytes from 0x50
(name 8 bytes, size at +0x10), the sections' data back to back from 0x190 in record order: .gpu (vertex / index
buffers and shader microcode), .data (a serialized "rendergraph 30.06.06.0036" object: bounds, texture slots, D3D
resource objects, embedded shaders with their constant tables, material names, relocation lists), .stream (the draw
list). Empty models (1.5 KB) have no .gpu.

.stream: u32 header size (0x24) + 8 words, then commands: u16 size, u8 op, u8 0, payload (big-endian words):
    01  draw: u32 primitive (4 = triangle list, the only one used), u32 index count, u32 index buffer object (.data)
    2e  vertex buffer + shader: u32 patch, u32 vertex buffer object (.data offset; its u32 there = the stride),
        u32 0x10000 (the colour pass; 0 = a second, depth-only pass), u32 0, u32 shader object, ...
    2d  textures: u32 patch, u32 (n << 16 | m), then n + m pairs (u32 index into the model's .pvs texture list,
        u32 sampler << 16 | kind); kind 1 = a whole texture (the base colour), 0 = a lightmap (atlas) entry, 2 = other
    03 / 06  vertex / pixel shader constants (u32 0, u32 register << 16 | count, vec4s); 16 / 19 branches; 0c / 1a /
             0d / 08 render states
.data: the vertex buffer object at its offset: u32 stride, u32 self pointer, u32 .gpu offset, u32 size. The index buffer
    objects are empty in the file; their .gpu offset and size are in a relocation list (u32 object, u32 .gpu offset,
    u32 size, u32 1 = 16-bit indices), found here by searching for the object's offset with a size of count x 2.
    Positions are world-space (every model's matrix is identity; the .pvs has no placed instances).

Vertex layouts (big-endian, found from the data: normals by fitting against face normals, |cos| 0.83 for 10:10:10):
    12  position f32[3]
    16  position, UV0
    20  position, UV0 (12), UV1 = lightmap (16)
    24  position, normal (12, 10:10:10 signed, x in the low bits), UV0 (16), UV1 (20)
    28  position, colour? (12), normal (16), UV0 (20), UV1 (24)
    32  as 28 + 4 unknown bytes
  UVs are signed 16-bit pairs; scale UV_SCALE (see FM2-IMPORT.md: how it was chosen).
"""
import os
import re
import struct
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

UV_SCALE = 1.0 / 32768.0
LAYOUT = {12: (None, None, None), 16: (None, 12, None), 20: (None, 12, 16), 24: (12, 16, 20), 28: (16, 20, 24),
          32: (16, 20, 24)}  # stride -> (normal, uv0, uv1) byte offsets


def sections(d):
    """[(name, file offset, size)] of a CAFF file."""
    out, o, pos = [], 0x50, 0x190
    while o < 0x190 and d[o:o + 1] == b'.':
        name = d[o:o + 8].split(b'\0')[0].decode()
        size = struct.unpack_from('>I', d, o + 0x10)[0]
        out.append((name, pos, size))
        pos += size
        o += 0x28
    return out


def stream_ops(s):
    o = struct.unpack_from('>I', s, 0)[0]
    while o + 4 <= len(s):
        size, op, _ = struct.unpack_from('>HBB', s, o)
        if size < 4:
            break
        yield o, op, s[o + 4:o + size]
        o += size


def place_matrices(D):
    """The texture placement matrices in a model's .data, in file order (see load)."""
    f = np.frombuffer(D[:len(D) // 4 * 4], '>f4')
    u = np.frombuffer(D[:len(D) // 4 * 4], '>u4')
    out, i = [], 0
    while i + 16 <= len(f):
        m = f[i:i + 16].reshape(4, 4).astype(np.float64)
        z = m[[0, 0, 1, 1, 2, 2, 3, 3, 3], [1, 2, 0, 2, 0, 1, 0, 1, 2]]
        if u[i] != 0 and not z.any() and m[3, 3] == 1 and m[1, 1] != 0 and abs(m[0, 0]) < 1 and abs(m[1, 1]) < 1:
            out.append(m)
            i += 16
        else:
            i += 1
    return out


# Vertex shaders (2026-12-16, FM2-IMPORT.md "Texture coordinates from the vertex shaders"): the .gpu ends with the
# models' shader microcode (after the vertex / index buffers). A vertex program starts 16-aligned, right after its literal
# constants (c255 = the vec4 just before the code, big-endian floats), with an exec clause whose first fetch is the position
# (fmt 57 = 32_32_32_FLOAT, offset 0). The UV words are fetched as integers (16_16, not normalised) and scaled by a c255
# component into an export: e.g. the start bridge's shader e1 = word 16 x 1/32768 (its lightmap), e2 = word 20 x 1/8192
# (the base texture, 4 x the old reading's scale).
_RX_FETCH = re.compile(r'^\s+(\d+) vfetch r(\d+)\.\w+ <- r\d+\.\w const (\d+) fmt (\d+) stride (\d+) off (\d+)')
_RX_MUL = re.compile(r'^\s+\d+ mul e(\d+)\.\w+ = (-?)r(\d+)\.(\w+), (-?)c(\d+)\.(\w+), ')
_RX_DEST = re.compile(r'^\s+\d+ (?:\(p\d\) )?\w+ r(\d+)\.')


def vertex_programs(g, start):
    """[(offset, disassembly)] of the main vertex programs in g[start:] (those with more than the position fetch)."""
    import fir_disasm
    import fir_xenos
    out = []
    o = (start + 15) & ~15
    while o + 0x30 <= len(g):
        head = list(struct.unpack_from('<3I', g, o))
        try:
            _, cfs = fir_xenos.parse(head)
        except Exception:
            cfs = []
        if not cfs or ((cfs[0][1] >> 12) & 15) not in (1, 2) or not ((cfs[0][0] >> 12) & 7) or (cfs[0][0] & 0xFFF) > 64:
            o += 16
            continue
        words = list(struct.unpack_from('<%dI' % (min(0x600, len(g) - o) // 4), g, o))
        try:
            L = fir_disasm.disasm(words)
        except Exception:
            o += 16
            continue
        f = [m for m in (_RX_FETCH.match(x) for x in L) if m]
        if f and L[0].startswith('cf0 exec') and f[0].group(4) == '57' and f[0].group(6) == '0':
            if len(f) > 1:
                out.append((o, L))
            o += 16
            continue
        o += 16
    return out


def uv_exports(L, g, o):
    """[(export, vertex byte offset, scale)] of a program's exports = a fetched 16_16 word x a c255 literal, by export."""
    lit = struct.unpack_from('>4f', g, o - 16) if o >= 16 else None
    reg, out = {}, {}
    for x in L:
        m = _RX_FETCH.match(x)
        if m:
            reg[int(m.group(2))] = (int(m.group(6)) * 4, m.group(4))
            continue
        m = _RX_MUL.match(x)
        if m and lit:
            r, c, sw = int(m.group(3)), int(m.group(6)), m.group(7)
            if c == 255 and r in reg and reg[r][1] == '25' and len(set(sw)) == 1 and not m.group(2) and not m.group(5):
                out[int(m.group(1))] = (reg[r][0], float(lit['xyzw'.index(sw[0])]))
            continue
        m = _RX_DEST.match(x)
        if m:
            reg.pop(int(m.group(1)), None)
    return [(e,) + out[e] for e in sorted(out)]


def vs_headers(D):
    """.data offsets of the main vertex shader headers (0x102a11xx followed by vs_3_0; 0x102a1101 = the depth pass)."""
    out = []
    for m in re.finditer(rb'\x10\x2a\x11', D):
        o = m.start()
        if o % 4:
            continue
        magic = struct.unpack_from('>I', D, o)[0]
        n = D.find(b's_3_0', o)
        if n > 0 and D[n - 1:n] == b'v' and magic != 0x102a1101:
            out.append(o)
    return out


def load(path):
    """{'draws': [{'stride', 'P' (n,3), 'N' (n,3) or None, 'uv0', 'uv1' (n,2) or None, 'T' (m,3), 'tex' [(index,
    sampler, k)], 'place' {VS register: (scale u, offset u, scale v, offset v) on uv0}}], 'names': material names} or None
    (an empty model). k = the texture coordinate the sampler reads (the pixel shader's interpolator: 0 = UV1 on
    lightmapped shaders, 1 = c_place2d_1 x UV0, 2 = c_place2d_2 x UV0 on the terrain). 'atest': the alpha test is on
    for the draw (stream op 0c, render state 0x150 = 1, 0x154 = 0x97 its reference; 2026-12-16: the fences and flags set
    it, the start bridge and the pagoda's body do not, though their DXT5 textures carry a low alpha: not an opacity)."""
    d = open(path, 'rb').read()
    S = {n: (p, s) for n, p, s in sections(d)}
    if '.stream' not in S or '.gpu' not in S or '.data' not in S:
        return None
    g = d[S['.gpu'][0]:S['.gpu'][0] + S['.gpu'][1]]
    D = d[S['.data'][0]:S['.data'][0] + S['.data'][1]]
    st = d[S['.stream'][0]:S['.stream'][0] + S['.stream'][1]]
    W = np.frombuffer(D[:len(D) // 4 * 4], '>u4')

    def vreloc(ptr, stride):
        for i in np.nonzero(W == ptr)[0]:
            if i + 2 < len(W):
                off, size = int(W[i + 1]), int(W[i + 2])
                if size > 0 and size % stride == 0 and off + size <= len(g):
                    return off, size
        return None

    def ireloc(ptr, count):
        for i in np.nonzero(W == ptr)[0]:
            if i + 3 < len(W):
                off, size, fmt = int(W[i + 1]), int(W[i + 2]), int(W[i + 3])
                if fmt in (0, 1) and off + size <= len(g) and size == count * (2 if fmt == 1 else 4):
                    return off, size, fmt
        return None

    # Texture placement (2026-12-16): op 05 loads VS constants from .data (u32 patch, u32 register << 16 | count): the
    # terrain shaders' c_place2d_1_Mtx (c36) / c_place2d_2_Mtx (c72), 4 x 4 rows (scale u, 0, 0, offset u), (0, scale v, 0,
    # offset v), (0, 0, s, 0), (0, 0, 0, 1) applied to the raw s16 UV0 (OuterTerrain: 1/256 - 0.5 and 3/1024 - 1: the
    # ground textures repeat every ~15 m). The patch's target is not decoded: the matrices of that shape in .data are
    # taken in stream order, only when their count equals the number of 05 ops (most models; else none are used).
    ops05 = [struct.unpack_from('>2I', p) for _, op, p in stream_ops(st) if op == 0x05 and len(p) >= 8]
    mats = place_matrices(D) if ops05 else []
    if len(mats) != len(ops05):
        mats = []
    place, k05 = {}, 0
    draws, vb, tex, atest, rs = [], None, [], False, {}
    shader, buf_end = None, 0
    for o, op, p in stream_ops(st):
        if op == 0x05 and len(p) >= 8:
            reg = struct.unpack_from('>I', p, 4)[0] >> 16
            if k05 < len(mats):
                m_ = mats[k05]
                place[reg] = (float(m_[0, 0]) / UV_SCALE, float(m_[0, 3]), float(m_[1, 1]) / UV_SCALE, float(m_[1, 3]))
            k05 += 1
            continue
        w = struct.unpack('>%dI' % (len(p) // 4), p)
        if op == 0x0c and len(w) >= 2:
            for k_ in range(0, len(w) - 1, 2):
                rs[w[k_]] = w[k_ + 1]  # (every render state the stream sets, as (state, value) pairs; 'rs' per draw)
        if op == 0x0c and len(w) >= 2 and w[0] == 0x150:
            atest = bool(w[1])  # (render state 0x150 = alpha test on; 0x154 its reference, 0x97; see load's doc)
        if op == 0x2e and len(w) > 2 and w[2] == 0x10000:
            vb = w[1]
            shader = w[4] if len(w) > 4 else None
        elif op == 0x2d:
            n = (w[1] >> 16) + (w[1] & 0xFFFF)
            t = [(w[2 + 2 * k], w[3 + 2 * k] >> 16, w[3 + 2 * k] & 0xFFFF) for k in range(n)]
            # (a draw can follow two branches binding different sets, e.g. the roads' full set and a lightmap-only
            # one: the longest set seen since the last draw is kept)
            if len(t) > len(tex):
                tex = t
        elif op == 0x01 and vb is None:
            tex, place = [], {}
        elif op == 0x01 and vb is not None:
            stride = int(W[vb // 4])
            off, size = int(W[vb // 4 + 2]), int(W[vb // 4 + 3])  # (the object's own .gpu offset and size)
            vr = (off, size) if size > 0 and size % stride == 0 and off + size <= len(g) else vreloc(vb + 4, stride)
            ir = ireloc(w[2], w[1])
            if vr is None or ir is None or stride not in LAYOUT or w[0] != 4:
                continue
            V = np.frombuffer(g[vr[0]:vr[0] + vr[1]], np.uint8).reshape(-1, stride)
            I = np.frombuffer(g[ir[0]:ir[0] + ir[1]], '>u2' if ir[2] == 1 else '>u4').astype(np.int64)
            I = I[:len(I) // 3 * 3]
            if len(I) == 0 or I.max() >= len(V):
                continue
            no, uo, lo = LAYOUT[stride]
            P = V[:, :12].copy().view('>f4').reshape(-1, 3).astype(np.float32)
            N = None
            if no is not None:
                q = V[:, no:no + 4].copy().view('>u4').ravel().astype(np.int64)

                def sx(v, b):
                    return np.where(v >= (1 << (b - 1)), v - (1 << b), v)
                N = np.stack([sx(q & 1023, 10), sx((q >> 10) & 1023, 10), sx((q >> 20) & 1023, 10)], 1) / 511.0
                N = (N / np.maximum(np.linalg.norm(N, axis=1, keepdims=True), 1e-6)).astype(np.float32)
            uv0 = V[:, uo:uo + 4].copy().view('>i2').reshape(-1, 2) * UV_SCALE if uo is not None else None
            uv1 = V[:, lo:lo + 4].copy().view('>i2').reshape(-1, 2) * UV_SCALE if lo is not None else None
            # (2026-12-16) the word at 12 as an s16 pair: on the terrain shaders (stride 24) it is the lightmap coordinate,
            # not a normal (fm2_track.lightmap_source; checked against FM3's Laguna Seca lightmaps)
            w12 = V[:, 12:16].copy().view('>i2').reshape(-1, 2) * UV_SCALE if stride >= 16 else None
            buf_end = max(buf_end, vr[0] + vr[1], ir[0] + ir[1])
            # (the raw signed 16-bit pairs of every word after the position, for the vertex shaders' scales: uv_words)
            raw = {k: V[:, k:k + 4].copy().view('>i2').reshape(-1, 2).astype(np.float64) for k in range(12, stride, 4)}
            draws.append({'stride': stride, 'P': P, 'N': N, 'uv0': uv0, 'uv1': uv1, 'w12': w12, 'T': I.reshape(-1, 3),
                          'tex': tex, 'place': place, 'atest': atest, 'rs': dict(rs), 'shader': shader, 'raw': raw, 'uvx': None})
            tex, place = [], {}
    # each draw's vertex program: its shader object (op 2e) is followed in .data by its vertex shader header; the main
    # programs in .gpu come in the headers' order (checked: same count, else none are used)
    heads = vs_headers(D)
    if draws and heads:
        progs = vertex_programs(g, buf_end)
        if len(progs) == len(heads):
            ex = [uv_exports(L, g, o) for o, L in progs]
            for dr in draws:
                k = next((i for i, h in enumerate(heads) if dr['shader'] is not None and h > dr['shader']), None)
                if k is not None:
                    dr['uvx'] = ex[k]
    names = [m.decode() for m in re.findall(rb'shader_[ -~]+', D)]
    return {'draws': draws, 'names': names}
