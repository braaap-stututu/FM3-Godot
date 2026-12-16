"""GT4 VIF shape units: scan a buffer of VIF codes (as stored in GT4's MDLS model sets) and
rebuild each VU1 shape the way the VIF would have written it into VU1 data memory.

A unit (decoded 2026-12-16 from CAR4 / MDLS): optional UNPACK V3-32 at C0 (GIF tag), UNPACKs of
positions at 00 (V3-32 floats, or V3-16 / V4-16 integers), texture coordinates at 40 (V2-32 floats
or V2-16 4.12), colours or normals at 80 (V4-8 unsigned, or V3-8 signed normals), then STMASK and an
S-8 UNPACK at 40 with the mask writing only w: [40].w strips, [41+k].w 3 * triangles of strip k.
That last UNPACK ends a unit. Addresses carry FLG (TOP relative); we take them as 0-based.
"""
import struct

import numpy as np

VN_VL = {}
for vn in range(4):
    for vl in range(4):
        VN_VL[vn * 4 + vl] = (vn + 1, (32, 16, 8, 0)[vl])


class Unit:
    __slots__ = ('off', 'end', 'pos', 'pos_int', 'uv', 'uv_int', 'col', 'col_signed', 'strips', 'giftag', 'n')


def unpack_elems(buf, i, cmd, num, usn):
    vn, bits = VN_VL[cmd & 0xF]
    if bits == 0:  # V4-5
        n = num * 2
        raw = np.frombuffer(buf, np.uint16, num, i)
        out = np.stack([(raw & 31) << 3, ((raw >> 5) & 31) << 3, ((raw >> 10) & 31) << 3, (raw >> 15) * 128], 1)
        return out.astype(np.int64), (n + 3) // 4 * 4
    n = num * vn * bits // 8
    dt = {32: np.uint32 if usn else np.int32, 16: np.uint16 if usn else np.int16, 8: np.uint8 if usn else np.int8}[bits]
    a = np.frombuffer(buf, dt, num * vn, i).astype(np.int64).reshape(num, vn)
    return a, (n + 3) // 4 * 4


def scan(buf, start=0, end=None):
    """Yield Units found in buf[start:end]."""
    end = len(buf) if end is None else end
    mem = {}
    kind = {}
    mask = 0
    mode = 0
    i = start
    first = None
    while i + 4 <= end:
        imm, num, cmd = struct.unpack_from('<HBB', buf, i)
        c = cmd & 0x7F
        if c >= 0x60 and (imm & 0x8000) and (imm & 0x3FF) < 0x100 and num:
            addr = imm & 0x3FF
            usn = bool(imm & 0x4000)
            masked = bool(c & 0x10)
            try:
                vals, nbytes = unpack_elems(buf, i + 4, c, num, usn)
            except (ValueError, KeyError):
                i += 4
                continue
            if i + 4 + nbytes > end:
                break
            if first is None:
                first = i
            vn, bits = VN_VL[c & 0xF]
            for k in range(num):
                q = addr + k
                if masked:
                    # mask 0x3F3F3F3F: per element only w written (2 bits per field: 3 = protected)
                    old = mem.get(q, [0, 0, 0, 0])
                    v = list(old)
                    for f in range(4):
                        m = (mask >> (f * 2)) & 3
                        if m == 0:
                            v[f] = int(vals[k][0]) if vn == 1 else int(vals[k][min(f, vn - 1)])
                    mem[q] = v
                else:
                    v = [int(x) for x in vals[k]] + [0] * (4 - vn)
                    mem[q] = v
                    kind[q] = (bits, usn, vn)
            i += 4 + nbytes
            if masked and addr == 0x40:
                u = finish(mem, kind, first, i)
                if u is not None:
                    yield u
                mem, kind, first = {}, {}, None
            continue
        if c == 0x20:  # STMASK
            mask = struct.unpack_from('<I', buf, i + 4)[0]
            i += 8
            continue
        if c == 0x30 or c == 0x31:  # STROW / STCOL
            i += 20
            continue
        if c == 0x05:
            mode = imm & 3
        i += 4


def f32(v):
    return np.array(v, np.int64).astype(np.uint32).view(np.float32)


def finish(mem, kind, first, end):
    if 0x40 not in mem:
        return None
    ns = mem[0x40][3]
    if not 0 < ns < 32:
        return None
    strips = []
    for k in range(ns):
        t = mem.get(0x41 + k, [0, 0, 0, 0])[3]
        if t <= 0 or t % 3:
            return None
        strips.append(t // 3 + 2)
    n = sum(strips)
    if n > 64 or any(q not in mem for q in range(n)):
        return None
    u = Unit()
    u.off, u.end, u.n, u.strips = first, end, n, strips
    pk = kind.get(0, (32, False, 3))
    P = np.array([mem[q] for q in range(n)], np.int64)
    if pk[0] == 32:
        u.pos = f32(P[:, :3]).astype(np.float64)
        u.pos_int = False
    else:
        u.pos = P[:, :3].astype(np.float64)
        u.pos_int = True
    tk = kind.get(0x40)
    if tk is not None and all(q in mem for q in range(0x40, 0x40 + n)):
        T = np.array([mem[0x40 + q] for q in range(n)], np.int64)
        if tk[0] == 32:
            u.uv = f32(T[:, :2]).astype(np.float64)
            u.uv_int = False
        else:
            u.uv = T[:, :2] / 4096.0
            u.uv_int = True
    else:
        u.uv, u.uv_int = None, False
    ck = kind.get(0x80)
    if ck is not None and all(q in mem for q in range(0x80, 0x80 + n)):
        u.col = np.array([mem[0x80 + q] for q in range(n)], np.int64)
        u.col_signed = not ck[1]
    else:
        u.col, u.col_signed = None, False
    u.giftag = mem.get(0xC0)
    return u


def triangles(u, base=0):
    """Strip triangles (alternating winding), indices into the unit's vertices plus base."""
    tris = []
    s = 0
    for n in u.strips:
        for k in range(n - 2):
            a, b, c = s + k, s + k + 1, s + k + 2
            tris.append((a, b, c) if k % 2 == 0 else (b, a, c))
        s += n
    return np.array(tris, np.int64).reshape(-1, 3) + base
