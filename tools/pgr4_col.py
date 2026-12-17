"""PGR4 route collision (<City>_game.pak, chunks CL00..CL12): read (2026-12-17; IMPORT-INGAME.md "PGR4").

    python tools/pgr4_col.py [--city Macau] [--route 0] [--png <top view.png>] [--fm3 <out.col>]

--fm3: FM3 collision (fm3_col.write): the route's triangles (surface 2 / 9 -> Asphalt, 3 / 12 (pavements, large
open ground) -> Brick, steep -> ConcreteBarrier, others by slope) and its barrier edges raised 2 m into walls
(ConcreteBarrier); the game's (x, y, z) = PGR4's (x, y, -z) (our glTF frame mirrored, as every import).

Layout (little-endian, as PGR3's RI / AI / CL):
  u32 chunk size, u32 vertex count, u32 4, f32 origin x, origin z, f32 16 (cell), 1/16
  u32 x 256: block offsets (from the chunk's start)
  the vertices: f32 x, y, z (from byte 1052; they end where block 0 starts)
  256 blocks, each a run of sub-blocks:
    u32 size, u16, u16, u32 triangles, u32 edges, u32 edges2, u32 0    (size = 24 + 16 tris + 12 (edges + edges2))
    triangles, 16 bytes: three (u16 index bits 0-15, u16 (flag << 8) | index bits 16-23), u32 0xffffffff;
      the first corner's flag is the surface (2 / 9: the road's two kinds, small triangles; 3 / 12: large flat
      pavements / ground; 8: steep, kerbs and walls)
    edges, 12 bytes: u32 index | flag << 24, u32 index, u32 surface (12 / 13 / 14 / 15): the barrier lines
  then a tail per block (not decoded: a lookup grid?)
Macau CL00: 2,448 sub-blocks, 90,291 distinct triangles, 12,459 edges (60 km), 60,808 of 67,043 vertices used. CL00
is the whole street network (every route's streets), not only route 0's: the route's own path is elsewhere (RT).
"""
import argparse
import os
import struct
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pgr3_pak  # noqa: E402

DISC = r'G:\racing games\PGR4\PGR4\game\Game\Areas'


def decode(b):
    """(V (n,3), T (m,3) vertex numbers, surface (m,), E (k,2) edge vertex numbers, edge surface (k,))."""
    nv = struct.unpack_from('<I', b, 4)[0]
    tab = np.frombuffer(b, '<u4', 256, 28)
    V = np.frombuffer(b, '<f4', nv * 3, 1052).reshape(-1, 3).astype(np.float64)
    ends = list(tab[1:]) + [len(b)]
    T, TS, E, ES = [], [], [], []
    for j in range(256):
        o, end = int(tab[j]), int(ends[j])
        while o + 24 <= end:
            sz, _, _, n, e1, e2 = struct.unpack_from('<IHHIII', b, o)
            if sz < 24 or o + sz > end or 24 + 16 * n + 12 * (e1 + e2) != sz:
                break  # (the block's tail)
            R = np.frombuffer(b, '<u2', 8 * n, o + 24).reshape(n, 8).astype(np.int64)
            T.append(np.stack([R[:, 2 * k] | ((R[:, 2 * k + 1] & 0xff) << 16) for k in range(3)], 1))
            TS.append(R[:, 1] >> 8)
            Q = np.frombuffer(b, '<u4', 3 * (e1 + e2), o + 24 + 16 * n).reshape(-1, 3).astype(np.int64)
            E.append(Q[:, :2] & 0xffffff)
            ES.append(Q[:, 2])
            o += sz
    return V, np.concatenate(T), np.concatenate(TS), np.concatenate(E), np.concatenate(ES)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--areas', default=DISC)
    ap.add_argument('--city', default='Macau')
    ap.add_argument('--route', type=int, default=0)
    ap.add_argument('--png')
    ap.add_argument('--fm3')
    a = ap.parse_args()
    ch = pgr3_pak.chunks(os.path.join(a.areas, a.city + '_game.pak'))[0]
    V, T, TS, E, ES = decode(ch['CL%02d' % a.route])
    print('%s CL%02d: %d vertices, %d triangles (%d distinct), %d edges' % (
        a.city, a.route, len(V), len(T), len(np.unique(np.sort(T, 1), axis=0)), len(E)))
    if a.fm3:
        import fm3_col
        P = V[T]
        FN = np.cross(P[:, 1] - P[:, 0], P[:, 2] - P[:, 0])
        flat = np.abs(FN[:, 1]) / np.maximum(np.linalg.norm(FN, axis=1), 1e-12) > 0.5
        # (3 / 12: large flat triangles; on Macau's outer circuit they are the road itself, its gaps in 2 / 9: asphalt too)
        S = np.where(np.isin(TS, [2, 9, 3, 12]), 0, np.where(flat, 10, 4))
        S = np.where(flat, S, 4)
        a0, a1 = V[E[:, 0]], V[E[:, 1]]
        up = np.array([0.0, 2.0, 0.0])
        W1 = np.stack([a0, a1, a1 + up], 1)
        W2 = np.stack([a0, a1 + up, a0 + up], 1)
        P = np.concatenate([P, W1, W2])
        S = np.concatenate([S, np.full(2 * len(E), 4)])
        keep = np.linalg.norm(np.cross(P[:, 1] - P[:, 0], P[:, 2] - P[:, 0]), axis=1) > 1e-4
        P, S = P[keep].copy(), S[keep]
        P[:, :, 2] *= -1  # (to the game's z)
        P = P[:, [0, 2, 1]]  # (the mirror turns the winding)
        print('%s: %s' % (a.fm3, fm3_col.write(a.fm3, P, S)))
    if a.png:
        from PIL import Image, ImageDraw
        x0, z0 = V[:, 0].min(), V[:, 2].min()
        s = 1600 / max(np.ptp(V[:, 0]), np.ptp(V[:, 2]))
        im = Image.new('RGB', (int(np.ptp(V[:, 0]) * s) + 1, int(np.ptp(V[:, 2]) * s) + 1))
        dr = ImageDraw.Draw(im)
        col = {2: (150, 150, 150), 9: (90, 90, 200), 12: (60, 110, 60), 3: (120, 100, 60), 8: (220, 220, 40)}
        for t, sv in zip(T, TS):
            dr.polygon([((q[0] - x0) * s, (q[2] - z0) * s) for q in V[t]], fill=col.get(int(sv), (255, 255, 255)))
        for e in E:
            dr.line([((q[0] - x0) * s, (q[2] - z0) * s) for q in V[e]], fill=(255, 0, 0))
        im.save(a.png)


if __name__ == '__main__':
    main()
