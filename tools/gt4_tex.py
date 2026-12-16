"""GT4 Tex1 texture sets -> PNG, through a small emulation of PS2 GS memory.

Tex1 (decoded 2026-12-16): 'Tex1', 0, 0, u32 size, u32 ?, u16 textures, u16 uploads,
u32 -> texture entries (0x28 bytes: u64 GS TEX0, 3 x u64, u64 CLAMP), u32 -> uploads (
12 bytes: u32 -> data, u16 DBP, u16 DBW, u16 width, u16 height; PSMCT32 image transfers). Pointers are relative
to the Tex1 in files, absolute EE addresses in RAM. TBP0 / CBP of the entries are relative to the
set's first block, so the uploads are written at block 0 of an emulated GS memory and the textures
read back with the PS2's swizzles (PSMCT32, PSMCT16, PSMT8, PSMT4; CLUTs CSM1).
"""
import os
import struct

import numpy as np

BT32 = [[0, 1, 4, 5, 16, 17, 20, 21], [2, 3, 6, 7, 18, 19, 22, 23], [8, 9, 12, 13, 24, 25, 28, 29],
        [10, 11, 14, 15, 26, 27, 30, 31]]
CT32 = [[0, 1, 4, 5, 8, 9, 12, 13], [2, 3, 6, 7, 10, 11, 14, 15], [16, 17, 20, 21, 24, 25, 28, 29],
        [18, 19, 22, 23, 26, 27, 30, 31], [32, 33, 36, 37, 40, 41, 44, 45], [34, 35, 38, 39, 42, 43, 46, 47],
        [48, 49, 52, 53, 56, 57, 60, 61], [50, 51, 54, 55, 58, 59, 62, 63]]
BT16 = [[0, 2, 8, 10, 16, 18, 24, 26], [1, 3, 9, 11, 17, 19, 25, 27], [4, 6, 12, 14, 20, 22, 28, 30],
        [5, 7, 13, 15, 21, 23, 29, 31]]
BT8 = BT32
BT4 = [[0, 2, 8, 10], [1, 3, 9, 11], [4, 6, 12, 14], [5, 7, 13, 15], [16, 18, 24, 26], [17, 19, 25, 27],
       [20, 22, 28, 30], [21, 23, 29, 31]]
_C8 = [[0, 4, 16, 20, 32, 36, 48, 52, 2, 6, 18, 22, 34, 38, 50, 54],
       [8, 12, 24, 28, 40, 44, 56, 60, 10, 14, 26, 30, 42, 46, 58, 62],
       [33, 37, 49, 53, 1, 5, 17, 21, 35, 39, 51, 55, 3, 7, 19, 23],
       [41, 45, 57, 61, 9, 13, 25, 29, 43, 47, 59, 63, 11, 15, 27, 31]]
CT8 = []
for blk in range(4):
    for r in range(4):
        # odd columns: the even column's bytes with the two 32-byte halves exchanged (PCSX2 columnTable8;
        # checked 2026-12-16 against the game's own decoding, gt4_texcheck.py)
        CT8.append([(v ^ (32 if blk % 2 else 0)) + 64 * blk for v in _C8[r]])
_C4 = [[0, 8, 32, 40, 64, 72, 96, 104, 2, 10, 34, 42, 66, 74, 98, 106, 4, 12, 36, 44, 68, 76, 100, 108, 6, 14, 38, 46, 70, 78, 102, 110],
       [16, 24, 48, 56, 80, 88, 112, 120, 18, 26, 50, 58, 82, 90, 114, 122, 20, 28, 52, 60, 84, 92, 116, 124, 22, 30, 54, 62, 86, 94, 118, 126],
       [65, 73, 97, 105, 1, 9, 33, 41, 67, 75, 99, 107, 3, 11, 35, 43, 69, 77, 101, 109, 5, 13, 37, 45, 71, 79, 103, 111, 7, 15, 39, 47],
       [81, 89, 113, 121, 17, 25, 49, 57, 83, 91, 115, 123, 19, 27, 51, 59, 85, 93, 117, 125, 21, 29, 53, 61, 87, 95, 119, 127, 23, 31, 55, 63]]
CT4 = []
for blk in range(4):
    for r in range(4):
        # odd columns: the halves exchanged (v ^ 64; was rows r +- 2, off by one nibble: rows 4-7 and 12-15
        # of every block wrong, gt4_texcheck.py)
        CT4.append([(v ^ (64 if blk % 2 else 0)) + 128 * blk for v in _C4[r]])
CT16 = []
for r in range(8):
    base = (r // 2) * 32
    row = [0, 2, 8, 10, 16, 18, 24, 26, 1, 3, 9, 11, 17, 19, 25, 27] if r % 2 == 0 else \
        [4, 6, 12, 14, 20, 22, 28, 30, 5, 7, 13, 15, 21, 23, 29, 31]
    CT16.append([v + base for v in row])


def addr32(bp, bw, x, y):
    page = (y // 32) * max(bw, 1) + x // 64
    blk = bp + page * 32 + np.array(BT32)[(y % 32) // 8, (x % 64) // 8]
    return blk * 64 + np.array(CT32)[y % 8, x % 8]  # word address


def addr16(bp, bw, x, y):  # halfword address
    page = (y // 64) * max(bw, 1) + x // 64
    blk = bp + page * 32 + np.array(BT16)[(y % 64) // 8, (x % 64) // 16]
    return blk * 128 + np.array(CT16)[y % 8, x % 16]


def addr8(bp, bw, x, y):  # byte address
    page = (y // 64) * max(bw // 2, 1) + x // 128
    blk = bp + page * 32 + np.array(BT8)[(y % 64) // 16, (x % 128) // 16]
    return blk * 256 + np.array(CT8)[y % 16, x % 16]


def addr4(bp, bw, x, y):  # nibble address
    page = (y // 128) * max(bw // 2, 1) + x // 128
    blk = bp + page * 32 + np.array(BT4)[(y % 128) // 16, (x % 128) // 32]
    return blk * 512 + np.array(CT4)[y % 16, x % 32]


class GS:
    def __init__(self):
        self.m = np.zeros(1 << 20, np.uint32)  # 4 MB

    def upload32(self, bp, bw, w, h, data):
        y, x = np.mgrid[0:h, 0:w]
        a = addr32(bp, bw, x, y) & 0xFFFFF
        self.m[a.ravel()] = np.frombuffer(data, np.uint32, w * h)

    def read(self, psm, bp, bw, w, h):
        y, x = np.mgrid[0:h, 0:w]
        b8 = self.m.view(np.uint8)
        if psm == 0x00:
            return self.m[addr32(bp, bw, x, y) & 0xFFFFF]
        if psm == 0x01:  # 24
            return self.m[addr32(bp, bw, x, y) & 0xFFFFF] | 0x80000000
        if psm in (0x02, 0x0A):
            v = self.m.view(np.uint16)[addr16(bp, bw, x, y) & 0x1FFFFF].astype(np.uint32)
            r, g, b, a = v & 31, (v >> 5) & 31, (v >> 10) & 31, v >> 15
            return (r << 3) | (g << 11) | (b << 19) | (a * 0x80 << 24)
        if psm == 0x13:
            return b8[addr8(bp, bw, x, y) & 0x3FFFFF]
        if psm == 0x14:
            n = addr4(bp, bw, x, y) & 0x7FFFFF
            return (b8[n >> 1] >> ((n & 1) * 4)) & 15
        if psm in (0x1B, 0x24, 0x2C):  # 8H, 4HL, 4HH
            v = self.m[addr32(bp, bw, x, y) & 0xFFFFF]
            return {0x1B: v >> 24, 0x24: (v >> 24) & 15, 0x2C: v >> 28}[psm]
        raise ValueError('psm %x' % psm)

    def clut(self, cbp, cpsm, n, csa):
        if n == 256:
            c = self.read(cpsm, cbp, 1, 16, 16).ravel()
            idx = np.arange(256)
            idx = (idx & ~0x18) | ((idx & 8) << 1) | ((idx & 16) >> 1)
            return c[idx]
        c = self.read(cpsm, cbp, 1, 8, 2).ravel()
        if csa:
            c = self.read(cpsm, cbp, 1, 16, 16).ravel()
            idx = np.arange(256)
            idx = (idx & ~0x18) | ((idx & 8) << 1) | ((idx & 16) >> 1)
            c = c[idx][csa * 16:csa * 16 + 16]
        return c


def tex1(buf, o, addr_base=None):
    """(entries [(TEX0, CLAMP)], uploads [(data_off, dbp, dbw, w, h)])."""
    h = struct.unpack_from('<8I', buf, o)
    n, nu = h[5] & 0xFFFF, h[5] >> 16
    at = (lambda p: p - addr_base) if addr_base is not None else (lambda p: o + p)
    eo, uo = at(h[6]), at(h[7])
    ents = [(struct.unpack_from('<Q', buf, eo + 0x28 * i)[0], struct.unpack_from('<Q', buf, eo + 0x28 * i + 0x20)[0])
            for i in range(n)]
    ups = []
    for i in range(nu):
        p, dbp, dbw, w, hh = struct.unpack_from('<IHHHH', buf, uo + 12 * i)
        ups.append((at(p), dbp, dbw, w, hh))
    return ents, ups


def decode_set(buf, o, addr_base=None):
    """[(RGBA uint8 image or None, has alpha)] per texture entry of the Tex1 at o."""
    ents, ups = tex1(buf, o, addr_base)
    gs = GS()
    for p, dbp, dbw, w, h in ups:
        gs.upload32(dbp, dbw, w, h, buf[p:p + w * h * 4])
    out = []
    for t0, clamp in ents:
        tbp, tbw, psm = t0 & 0x3FFF, (t0 >> 14) & 63, (t0 >> 20) & 63
        w, h = 1 << ((t0 >> 26) & 15), 1 << ((t0 >> 30) & 15)
        tcc = (t0 >> 34) & 1
        cbp, cpsm, csa = (t0 >> 37) & 0x3FFF, (t0 >> 51) & 15, (t0 >> 56) & 31
        try:
            v = gs.read(psm, tbp, tbw, w, h)
            if psm in (0x13, 0x1B):
                v = gs.clut(cbp, cpsm, 256, 0)[v]
            elif psm in (0x14, 0x24, 0x2C):
                v = gs.clut(cbp, cpsm, 16, csa)[v]
        except (ValueError, IndexError):
            out.append((None, False))
            continue
        img = np.zeros((h, w, 4), np.uint8)
        # the GS modulates texture x vertex colour / 128: 0x80 is 1.0, so the texels are doubled
        # (and the vertex colours, in the exporters, divided by 128); above 0x80 clips
        for k in range(3):
            img[..., k] = np.clip(((v >> (8 * k)) & 255).astype(np.int32) * 2, 0, 255)
        a = ((v >> 24) & 255).astype(np.int32) * 2
        img[..., 3] = np.clip(a, 0, 255) if tcc else 255
        out.append((img, bool(tcc) and (img[..., 3] < 250).any()))
    return out


def save_set(images, outdir, prefix=''):
    from PIL import Image
    os.makedirs(outdir, exist_ok=True)
    info = {}
    for i, (img, alpha) in enumerate(images):
        if img is None:
            continue
        im = Image.fromarray(img, 'RGBA')
        if max(im.size) > 1024:
            im.thumbnail((1024, 1024))
        name = '%s%02d.png' % (prefix, i)
        im.save(os.path.join(outdir, name))
        info[i] = {'file': name, 'alpha': alpha}
    return info


def export_set(buf, mdls, addr_base, outdir, which=0, prefix=''):
    """The MDLS's texture set, Tex1 number `which`, as PNGs; {index: {file, alpha}}."""
    w = struct.unpack_from('<20I', buf, mdls)
    at = (lambda p: p - addr_base) if w[3] else (lambda p: mdls + p)
    s = at(w[17])
    lst = at(struct.unpack_from('<I', buf, s)[0])
    t = at(struct.unpack_from('<I', buf, lst + 4 * which)[0])
    return save_set(decode_set(buf, t, addr_base if w[3] else None), outdir, prefix)
