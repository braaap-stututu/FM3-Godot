"""GT4 MDLS model sets (cars in CAR4, courses in EE RAM): shapes, their VIF units, texture indices.

MDLS header (u32 words; decoded 2026-12-16 from CAR4 car files and a course in a RAM dump):
  0x00 'MDLS'  0x04 size  0x08 header size  0x0C base (0 in files, its own address once loaded)
  0x18 low u16: shape count   0x38 -> LOD / bounds table  0x3C -> shape pointer table  0x44 -> texture set
Pointers are relative to the MDLS in files and absolute EE addresses once loaded (base = word 0x0C).
Shape (16 bytes): u32 self, f32 position scale (0: float positions), u16 flags, u16 units, u16 verts,
  u16 ?; then per unit: u32 pointer (files: relative to the shape), u16 quadwords, u16 texture index (into the MDLS's Tex1 set).
"""
import struct

import numpy as np

import gt4_vif


class Shape:
    def __init__(self):
        self.index = 0
        self.scale = 0.0
        self.flags = 0
        self.units = []  # (Unit, texture index)


def shapes(buf, mdls, addr_base=None):
    """Shapes of the MDLS at buf offset mdls. addr_base: buffer offset of address 0 for absolute pointers
    (RAM dumps); None = pointers relative to the MDLS (files)."""
    w = struct.unpack_from('<20I', buf, mdls)
    n = w[6] & 0xFFFF
    loaded = w[3] != 0

    def at(p):
        return (p - addr_base) if loaded else mdls + p

    table = at(w[15])
    ptrs = struct.unpack_from('<%dI' % n, buf, table)
    out = []
    for i, p in enumerate(ptrs):
        o = at(p)
        s = Shape()
        s.index = i
        s.scale = struct.unpack_from('<f', buf, o + 4)[0]
        s.flags = struct.unpack_from('<H', buf, o + 8)[0]
        nu = struct.unpack_from('<H', buf, o + 10)[0]
        ents = [struct.unpack_from('<IHH', buf, o + 16 + 8 * k) for k in range(nu)]
        for up, qwc, tex in ents:
            uo = (up - addr_base) if loaded else o + up  # files: relative to the shape
            us = list(gt4_vif.scan(buf, uo, uo + qwc * 16))
            for u in us:
                s.units.append((u, tex))
        out.append(s)
    return out


def unit_positions(u, scale):
    return u.pos * scale if u.pos_int else u.pos


# ---- draw programs (decoded 2026-12-16 from ModelSet2___render, GT4ReGPU src/game/runtime/model_render.c) ----
# MDLS 0x16 u16: models (40 bytes each at word 0x38: byte 1 bounding points, +4 -> points, +0x18 -> program);
# 0x1E u16: texture LODs; 0x44 -> per texture LOD a list of Tex1. The program is bytecode: 43 s / 44 s16 select
# Tex1 number s of the list (the texture set the following shapes' unit texture numbers index), 4 n / 5 n16 draw
# shape n, 12 / 13 push / pop the matrix, 15 load, 16 M = N * M (N inline, row vectors: v' = v M), 17 translate
# in the matrix's frame, 18 scale, 19-22 rotations, 68-76 the same from the model's variables; 7 = LOD switch by
# distance (branch 0: nearest), 10 = bounds test (fall through: visible), 6 / 77 = switch on a callback / a
# variable, 8 / 9 jumps, 0 end. Operand sizes of the other opcodes from the same function.
OPERANDS = {2: 1, 3: 2, 4: 1, 5: 2, 53: 4, 52: 4, 43: 1, 44: 2, 33: 4, 8: 1, 9: 2, 89: 1, 90: 2, 14: 1, 15: 64, 16: 64,
            17: 12, 18: 12, 19: 16, 20: 4, 21: 4, 22: 4, 25: 1, 28: 2, 31: 1, 32: 2, 36: 4, 39: 4, 41: 1, 42: 1, 47: 1,
            49: 12, 51: 16, 50: 4, 54: 4, 40: 16, 55: 16, 68: 2, 69: 2, 70: 2, 72: 2, 73: 2, 74: 2, 75: 2, 76: 2, 65: 3,
            66: 3, 80: 1, 81: 2, 82: 16, 83: 16, 84: 8, 85: 8}


def _rotate(M, a, b, deg):
    r = np.radians(deg)
    s, c = np.sin(r), np.cos(r)
    x, y = M[a].copy(), M[b].copy()
    M[a] = c * x + s * y
    M[b] = c * y - s * x


class Draw:
    __slots__ = ('model', 'shape', 'texset', 'matrix', 'external', 'depth')


def draws(buf, mdls, addr_base=None, variables=True):
    """Every shape drawn by the MDLS's models along the path the game takes nearest the camera (LOD branch 0,
    bounds visible, callback switches 0; variable switches from the model set's own variables when variables
    and the buffer is a RAM dump, else 0): [Draw] with the Tex1 number in force (-1 none; external sets 80 / 81
    give external = slot), the model matrix (4x4, row vectors, relative to the model set) and the matrix
    stack depth."""
    w = struct.unpack_from('<20I', buf, mdls)
    loaded = w[3] != 0

    def at(p):
        return (p - addr_base) if loaded else mdls + p

    nmod = struct.unpack_from('<H', buf, mdls + 0x16)[0]
    vars_ = None
    if loaded and variables:
        arg = struct.unpack_from('<I', buf, mdls + 0x7C)[0]
        if arg:
            vars_ = at(struct.unpack_from('<I', buf, at(arg) + 4)[0])
    u16 = lambda o: struct.unpack_from('<H', buf, o)[0]
    s16 = lambda o: struct.unpack_from('<h', buf, o)[0]
    f32 = lambda o, n=1: struct.unpack_from('<%df' % n, buf, o)
    out = []
    for i in range(nmod):
        e = at(w[14]) + 40 * i
        pp = struct.unpack_from('<I', buf, e + 0x18)[0]
        if not pp:
            continue
        pc = at(pp)
        M = np.eye(4)
        stack = []
        tset, ext = -1, None
        for _ in range(100000):
            op = buf[pc]
            pc += 1
            if op == 0:
                break
            if op in (43, 44):
                tset, ext = (buf[pc] if op == 43 else u16(pc)), None
            elif op in (80, 81):
                ext = buf[pc] if op == 80 else s16(pc)
            elif op in (4, 5, 53):
                for s in ([buf[pc]] if op == 4 else [u16(pc)]):
                    dr = Draw()
                    dr.model, dr.shape, dr.texset, dr.matrix, dr.external = i, s, tset, M.copy(), ext
                    dr.depth = len(stack)  # pushed matrices (cars: the lamps, placed by the game's own code)
                    out.append(dr)
            elif op == 12:
                stack.append(M.copy())
            elif op == 13:
                M = stack.pop() if stack else np.eye(4)
            elif op in (15, 16, 68):
                N = np.array(f32(pc if op != 68 else vars_ + 4 * u16(pc), 16)).reshape(4, 4) if (op != 68 or vars_) \
                    else np.eye(4)
                M = N if op == 15 else N @ M
            elif op in (17, 69):
                x, y, z = f32(pc if op == 17 else vars_ + 4 * u16(pc), 3) if (op == 17 or vars_) else (0, 0, 0)
                M[3] = x * M[0] + y * M[1] + z * M[2] + M[3]
            elif op in (18, 70):
                k = f32(pc if op == 18 else vars_ + 4 * u16(pc), 3) if (op == 18 or vars_) else (1, 1, 1)
                for r in range(3):
                    M[r] *= k[r]
            elif op in (20, 21, 22, 73, 74, 75):
                deg = f32(pc if op < 70 else vars_ + 4 * u16(pc))[0] if (op < 70 or vars_) else 0.0
                a, b = {20: (1, 2), 21: (2, 0), 22: (0, 1), 73: (1, 2), 74: (2, 0), 75: (0, 1)}[op]
                _rotate(M, a, b, deg)
            elif op in (19, 72):
                pass  # rotation about an axis (model_4A75D8): not met in the course
            if op == 8:
                pc += struct.unpack_from('<b', buf, pc)[0]
            elif op == 9:
                pc += s16(pc)
            elif op == 10:
                n = buf[pc]
                pc += 1 + 12 * n + 2  # visible: fall through
            elif op == 6:
                n = buf[pc + 2]
                pc += 3
                pc += s16(pc) if n else 0  # callback 0
            elif op == 77:
                v = struct.unpack_from('<i', buf, vars_ + 4 * u16(pc))[0] if vars_ else 0
                n = buf[pc + 2]
                pc += 3
                if 0 <= v < n:
                    pc += 2 * v
                    pc += s16(pc)
                else:
                    pc += 2 * n
            elif op == 7:
                pc += 16
                n = buf[pc]
                pc += 1
                pc += s16(pc)  # LOD 0
            else:
                pc += OPERANDS.get(op, 0)
    return out
