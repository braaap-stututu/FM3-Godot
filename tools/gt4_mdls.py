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
