"""PGR4 route collision (<City>_game.pak, chunks CL00..CL12): read (2026-12-17; IMPORT-INGAME.md "PGR4").

    python tools/pgr4_col.py [--city Macau] [--route 0] [--png <top view.png>] [--fm3 <out.col>]

--fm3: FM3 collision (fm3_col.write): the route's triangles (surface 2 / 9 / 3 / 12 -> Asphalt (3 / 12 are road too
on Macau's outer circuit), steep -> ConcreteBarrier (two-sided), others flat -> Brick; flat faces turned up); the
edges are not used (not barriers: they lie across the roads); the game's (x, y, z) = the chunk's (x + ox, y, z + oz),
its origin from the header (= our glTF (x, y, -z), as every import).

Layout (little-endian, as PGR3's RI / AI / CL):
  u32 chunk size, u32 vertex count, u32 4, f32 origin x, origin z (the vertices are local to it), f32 16 (cell), 1/16
  u32 x 256: block offsets (from the chunk's start)
  the vertices: f32 x, y, z (from byte 1052; they end where block 0 starts)
  256 blocks, each a run of sub-blocks:
    u32 size, u16, u16, u32 triangles, u32 edges, u32 edges2, u32 0    (size = 24 + 16 tris + 12 (edges + edges2))
    triangles, 16 bytes: three (u16 index bits 0-15, u16 (flag << 8) | index bits 16-23), u32 0xffffffff;
      the first corner's flag is the surface (2 / 9: the road's two kinds, small triangles; 3 / 12: large flat
      pavements / ground; 8: steep, kerbs and walls)
    edges, 12 bytes: u32 index | flag << 24, u32 index, u32 surface (12 / 13 / 14 / 15): lines, ~2 m long (not
      barriers: they lie across the roads; lane or surface boundaries?)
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
    ap.add_argument('--fill-gltf', help='with --fm3: the city\'s exported scene; its flat faces within 12 m of the lap, where '
                    'the collision has no flat face, '
                    '(--fill-geo) are added as asphalt: the decoded route collision has holes (each block\'s tail is not '
                    'decoded; Macau\'s AI cars fell through two)')
    ap.add_argument('--fill-geo', help='the lap (.geo, game coordinates) for --fill-gltf / --corridor')
    ap.add_argument('--corridor', type=float, default=0.0, help='with --fill-geo: only faces within this many metres of '
                    'the lap (a city\'s whole collision with the fill made 24 MB, and FM3 failed loading it; its own '
                    'largest .col is 17 MB)')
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
        # (2026-12-17: the edges are not barriers: all four kinds lie across the road along any lap, ~2,900 times on
        # Macau's; raised into walls they stopped every AI car. Left out: the walls are the steep faces.)
        keep = np.linalg.norm(np.cross(P[:, 1] - P[:, 0], P[:, 2] - P[:, 0]), axis=1) > 1e-4
        P, S = P[keep].copy(), S[keep]
        # (to the game's frame: the chunk's coordinates are local to its origin (header f32 x, z at 12 / 16); checked
        # against the exported scene (glTF = (x + ox, y, -(z + oz)): 68 of 72 road points within 0.3 m of its
        # surface), so the game's (glTF x, y, -glTF z) = (x + ox, y, z + oz): no mirror)
        ox, oz = struct.unpack_from('<2f', ch['CL%02d' % a.route], 12)
        P = P + np.array([ox, 0.0, oz])
        # (2026-12-17) PGR's faces come wound either way (Macau CL00: half the flat ones face down), FM3's collision
        # holds only from the front (the cars fell through Macau's streets): flat faces turned up, steep ones and the
        # walls made two-sided
        FN = np.cross(P[:, 1] - P[:, 0], P[:, 2] - P[:, 0])
        ny = FN[:, 1] / np.maximum(np.linalg.norm(FN, axis=1), 1e-12)
        flat_ = np.abs(ny) > 0.5
        P = np.where((flat_ & (ny < 0))[:, None, None], P[:, [0, 2, 1]], P)
        P = np.concatenate([P, P[~flat_][:, [0, 2, 1]]])
        S = np.concatenate([S, S[~flat_]])
        if a.fill_gltf and a.fill_geo:
            import import_col
            import fm3_mlp
            g = fm3_mlp.as_dict(fm3_mlp.read(a.fill_geo))
            L = np.c_[g['fWaypointX'], g['fWaypointY']].astype(np.float64)
            Q, QS = import_col.scene_triangles(a.fill_gltf, r'^$')  # (game coordinates; no names: flat = 2, steep = 4)
            Q = Q[QS == 2]
            c = Q[:, :, [0, 2]].mean(1)
            near = np.zeros(len(Q), bool)
            for i in range(0, len(L), 4):
                near |= np.hypot(c[:, 0] - L[i, 0], c[:, 1] - L[i, 1]) < 12
            # only where the route collision has no flat face (a 1 m coverage grid of its flat faces, grown by a cell):
            # the scene's road is dense (1.77 M faces within 25 m of Macau's lap; a collision cell holds 65,535)
            FN_ = np.cross(P[:, 1] - P[:, 0], P[:, 2] - P[:, 0])
            fl_ = np.abs(FN_[:, 1]) / np.maximum(np.linalg.norm(FN_, axis=1), 1e-12) > 0.5
            x0_, z0_ = min(P[:, :, 0].min(), c[:, 0].min()) - 2, min(P[:, :, 2].min(), c[:, 1].min()) - 2
            nx_ = int(max(P[:, :, 0].max(), c[:, 0].max()) - x0_) + 3
            nz_ = int(max(P[:, :, 2].max(), c[:, 1].max()) - z0_) + 3
            cov = np.zeros((nz_, nx_), bool)
            for t in P[fl_]:
                ix0, ix1 = int(t[:, 0].min() - x0_), int(t[:, 0].max() - x0_) + 1
                iz0, iz1 = int(t[:, 2].min() - z0_), int(t[:, 2].max() - z0_) + 1
                if (ix1 - ix0) * (iz1 - iz0) <= 400:
                    cov[iz0:iz1, ix0:ix1] = True
                else:  # (a large face: its corners and centre)
                    for q in np.vstack([t, t.mean(0)[None]]):
                        cov[int(q[2] - z0_), int(q[0] - x0_)] = True
            ci = ((c[:, 1] - z0_).astype(int), (c[:, 0] - x0_).astype(int))
            near &= ~cov[ci]
            # (as 2 m squares at the scene's mean height there, not the scene's own faces: those are fine-grained
            # (124,680 on Macau's lap) and made the collision too large for FM3)
            F = Q[near]
            fc = F.mean(1)
            key = np.floor(fc[:, [0, 2]] / 2.0).astype(np.int64)
            uk, inv = np.unique(key, axis=0, return_inverse=True)
            hh = np.bincount(inv.ravel(), fc[:, 1]) / np.bincount(inv.ravel())
            x0q, z0q = uk[:, 0] * 2.0, uk[:, 1] * 2.0
            A = np.c_[x0q, hh, z0q]
            Bq = np.c_[x0q + 2, hh, z0q]
            Cq = np.c_[x0q + 2, hh, z0q + 2]
            Dq = np.c_[x0q, hh, z0q + 2]
            sq = np.concatenate([np.stack([A, Cq, Bq], 1), np.stack([A, Dq, Cq], 1)])
            Fn = np.cross(sq[:, 1] - sq[:, 0], sq[:, 2] - sq[:, 0])
            sq = np.where((Fn[:, 1] < 0)[:, None, None], sq[:, [0, 2, 1]], sq)
            P = np.concatenate([P, sq])
            S = np.concatenate([S, np.zeros(len(sq), S.dtype)])
            print('  as %d squares of 2 m' % len(uk))
            print('filled from %s: %d flat faces within 12 m of the lap where the route collision has none' % (a.fill_gltf, int(near.sum())))
        if a.corridor > 0 and a.fill_geo:
            import fm3_mlp
            g = fm3_mlp.as_dict(fm3_mlp.read(a.fill_geo))
            L = np.c_[g['fWaypointX'], g['fWaypointY']].astype(np.float64)
            c = P[:, :, [0, 2]].mean(1)
            near = np.zeros(len(P), bool)
            for i in range(0, len(L), 4):
                near |= np.hypot(c[:, 0] - L[i, 0], c[:, 1] - L[i, 1]) < a.corridor
            P, S = P[near], S[near]
            print('corridor %.0f m: %d faces kept' % (a.corridor, len(P)))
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
