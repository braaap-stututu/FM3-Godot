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


# the patched band's half width (m): London's cars that spun off left the route by up to 25 m (2026-12-17)
FILL_R = 26


def fl_flat(P):
    FN = np.cross(P[:, 1] - P[:, 0], P[:, 2] - P[:, 0])
    return np.abs(FN[:, 1]) / np.maximum(np.linalg.norm(FN, axis=1), 1e-12) > 0.5


def lap_heights(path):
    """The lap's heights, if the file has them (a .geo's fWaypointZ, pgr4_col --line's third column), else None."""
    if path.lower().endswith('.json'):
        import json
        a_ = np.asarray(json.load(open(path)), np.float64)
        return a_[:, 2] if a_.shape[1] >= 3 else None
    import fm3_mlp
    return np.asarray(fm3_mlp.as_dict(fm3_mlp.read(path))['fWaypointZ'], np.float64)


def lap_points(path):
    """A lap's (x, z) points in the game's frame: an FM3 .geo, or a JSON list (pgr4_col --line, fm3_geo_gen *_lap.json)."""
    if path.lower().endswith('.json'):
        import json
        return np.asarray(json.load(open(path)), np.float64)[:, :2]
    import fm3_mlp
    g = fm3_mlp.as_dict(fm3_mlp.read(path))
    return np.c_[g['fWaypointX'], g['fWaypointY']].astype(np.float64)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--areas', default=DISC)
    ap.add_argument('--city', default='Macau')
    ap.add_argument('--route', type=int, default=0)
    ap.add_argument('--png')
    ap.add_argument('--fm3')
    ap.add_argument('--line', help='PGR3: the route\'s own line (chunk AI<route>: 244-byte records, a position every 6 m, '
                    'the distance along the route at float 9, the street\'s edges at 54 / 55) to this JSON as the game\'s [x, z, height, half width] '
                    'of the street\'s middle, for fm3_geo_gen --rough --no-centre')
    ap.add_argument('--fill-gltf', help='with --fm3: the city\'s exported scene; its flat faces within FILL_R (26) m of the lap, where '
                    'the collision has no flat face, '
                    '(--fill-geo) are added as asphalt: the decoded route collision has holes (each block\'s tail is not '
                    'decoded; Macau\'s AI cars fell through two)')
    ap.add_argument('--fill-geo', help='the lap (.geo or a JSON [x, z] list, game coordinates) for --fill-gltf / --corridor')
    ap.add_argument('--corridor', type=float, default=0.0, help='with --fill-geo: only faces within this many metres of '
                    'the lap (a city\'s whole collision with the fill made 24 MB, and FM3 failed loading it; its own '
                    'largest .col is 17 MB)')
    a = ap.parse_args()
    ch = pgr3_pak.chunks(os.path.join(a.areas, a.city + '_game.pak'))[0]
    V, T, TS, E, ES = decode(ch['CL%02d' % a.route])
    print('%s CL%02d: %d vertices, %d triangles (%d distinct), %d edges' % (
        a.city, a.route, len(V), len(T), len(np.unique(np.sort(T, 1), axis=0)), len(E)))
    if a.line:
        import json
        b_ = ch['AI%02d' % a.route]
        f_ = np.frombuffer(b_[:len(b_) // 4 * 4], '<f4').astype(np.float64)
        pts, i_, last = [], 8, -1.0
        while i_ + 61 <= len(f_):
            dist = f_[i_ + 9]
            if pts and not (last < dist < last + 20):
                break
            # (the record: position, forward (3..5), lateral (6..8), distance (9), seven alternative lines of 6 floats
            # (lateral offset, ?, speed m/s, height, flag, ?), at 54 / 55 the street's two edges as lateral offsets:
            # the line's point moved to the middle between them, and the half width kept)
            e0, e1 = f_[i_ + 54], f_[i_ + 55]
            mid = f_[i_:i_ + 3] + f_[i_ + 6:i_ + 9] * (e0 + e1) / 2
            pts.append(np.r_[mid, abs(e1 - e0) / 2])
            last = dist
            i_ += 61
        Lp = np.array(pts)
        json.dump(np.round(Lp[:, [0, 2, 1, 3]], 3).tolist(), open(a.line, 'w', newline='\n'))  # (x, z, height, half width)
        print('%s: %d points, %.0f m, the ends %.1f m apart, half width median %.1f m' % (
            a.line, len(Lp), np.linalg.norm(np.diff(Lp[:, :3], axis=0), axis=1).sum(), np.linalg.norm(Lp[0, :3] - Lp[-1, :3]),
            np.median(Lp[:, 3])))
    if a.fm3:
        import fm3_col
        P = V[T]
        FN = np.cross(P[:, 1] - P[:, 0], P[:, 2] - P[:, 0])
        flat = np.abs(FN[:, 1]) / np.maximum(np.linalg.norm(FN, axis=1), 1e-12) > 0.5
        # (3 / 12: large flat triangles; on Macau's outer circuit they are the road itself, its gaps in 2 / 9: asphalt too)
        # (road: 2 / 9, 3 / 12, 5 / 13 and, flat, 0 / 8: London's largest surface, the streets; walls by slope)
        S = np.where(np.isin(TS, [2, 9, 3, 12, 5, 13, 0, 8]) & flat, 0, np.where(flat, 10, 4))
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
        # (PGR keeps every face twice, once per side: the surface codes come in pairs of equal counts, 2 / 9, 3 / 12,
        # 0 / 8, 5 / 13, 11 / 4, 10 / 1 on London's route 1, one facing up, one down; FM3 holds from the front only)
        # the flat faces facing down are the second copies: dropped; the steep ones, both kept, are two-sided walls
        # ... but not every down face has an up twin (dropping them all left 1 m cracks across London's streets, where
        # cars fell, 2026-12-17): turned up, then exact duplicates (same three corners) dropped
        P = np.where((flat_ & (ny < 0))[:, None, None], P[:, [0, 2, 1]], P)
        Rr = np.round(P, 3)
        o_ = np.argsort(Rr[:, :, 0] * 1e6 + Rr[:, :, 2] * 1e1 + Rr[:, :, 1] * 1e-4, axis=1)
        key = np.take_along_axis(Rr, o_[:, :, None], axis=1).reshape(len(P), 9)
        _, first = np.unique(key, axis=0, return_index=True)
        keep_ = np.zeros(len(P), bool)
        keep_[first] = True
        print('faces: %d, %d after dropping the two-sided twins' % (len(P), int(keep_.sum())))
        P, S = P[keep_], S[keep_]
        if a.fill_gltf and a.fill_geo:
            import import_col
            L = lap_points(a.fill_geo)
            Q, QS = import_col.scene_triangles(a.fill_gltf, r'^$')  # (game coordinates; no names: flat = 2, steep = 4)
            Q = Q[QS == 2]
            # every 2 m cell within FILL_R of the lap that the route collision does not cover (its flat faces rasterized,
            # fm3_geo_gen.Surface): the lowest of the scene's flat faces at the cell's centre, as a 2 m square (by cell, not
            # by the faces' centres: a city's road faces are large, their centres often over 12 m from the lap: London's
            # route 1 kept 28 % of its points over holes, 2026-12-17; the lowest: rooftops lie within 12 m too)
            import fm3_geo_gen
            sf_ = fm3_geo_gen.Surface(P, np.where(fl_flat(P), 0, 4))
            cells_ = set()
            for i in range(len(L)):
                for dx in range(-FILL_R // 2, FILL_R // 2 + 1):
                    for dz in range(-FILL_R // 2, FILL_R // 2 + 1):
                        cx, cz = L[i, 0] + 2 * dx, L[i, 1] + 2 * dz
                        if (2 * dx) ** 2 + (2 * dz) ** 2 <= FILL_R ** 2:
                            cells_.add((int(np.floor(cx / 2)), int(np.floor(cz / 2))))
            cells_ = np.array(sorted(cells_), np.int64)
            cen = cells_ * 2.0 + 1.0
            gx_ = ((cen[:, 0] - sf_.x0) / fm3_geo_gen.RES).astype(int)
            gz_ = ((cen[:, 1] - sf_.z0) / fm3_geo_gen.RES).astype(int)
            ok_ = (gx_ >= 0) & (gx_ < sf_.nx) & (gz_ >= 0) & (gz_ < sf_.nz)
            covered = np.zeros(len(cen), bool)
            covered[ok_] = sf_.ground[gz_[ok_], gx_[ok_]]
            # (covered only at the route's level: an overpass or roof above the street counted as cover and left London's
            # holes 9 m from the line, where two cars fell, 2026-12-17)
            LH = lap_heights(a.fill_geo)
            rh = None
            if LH is not None:
                rh = np.empty(len(cen))
                for c0 in range(0, len(cen), 4096):
                    dd = ((cen[c0:c0 + 4096, None, :] - L[None, :, :]) ** 2).sum(2)
                    rh[c0:c0 + 4096] = LH[dd.argmin(1)]
                hi_c = np.full(len(cen), np.nan)
                lo_c = np.full(len(cen), np.nan)
                hi_c[ok_] = sf_.H[gz_[ok_], gx_[ok_]]
                lo_c[ok_] = sf_.Hmin[gz_[ok_], gx_[ok_]]
                at_level = (np.abs(hi_c - rh) < 2.0) | (np.abs(lo_c - rh) < 2.0)
                covered &= at_level
            all_cells = {tuple(c_) for c_ in cells_.tolist()}
            cen, cells_ = cen[~covered], cells_[~covered]
            if rh is not None:
                rh = rh[~covered]
            # the scene's flat faces in 20 m buckets, then the faces over each open cell's centre
            lo_, hi_ = Q[:, :, [0, 2]].min(1), Q[:, :, [0, 2]].max(1)
            bk = {}
            for t_ in np.nonzero((hi_[:, 0] >= cen[:, 0].min() - 2) & (lo_[:, 0] <= cen[:, 0].max() + 2) &
                                 (hi_[:, 1] >= cen[:, 1].min() - 2) & (lo_[:, 1] <= cen[:, 1].max() + 2))[0]:
                for bx in range(int(lo_[t_, 0] // 20), int(hi_[t_, 0] // 20) + 1):
                    for bz in range(int(lo_[t_, 1] // 20), int(hi_[t_, 1] // 20) + 1):
                        bk.setdefault((bx, bz), []).append(t_)
            hh = np.full(len(cen), np.inf)
            bc = np.floor(cen / 20).astype(np.int64)
            order = np.lexsort((bc[:, 1], bc[:, 0]))
            keys_, starts = np.unique(bc[order], axis=0, return_index=True)
            ends = np.r_[starts[1:], len(order)]
            for (bx, bz), s0, s1 in zip(keys_, starts, ends):
                tl = bk.get((int(bx), int(bz)))
                if not tl:
                    continue
                ci_ = order[s0:s1]
                tq = Q[tl]                                  # (t, 3, 3)
                a_, b_, c_ = tq[:, 0, [0, 2]], tq[:, 1, [0, 2]], tq[:, 2, [0, 2]]
                v0, v1 = c_ - a_, b_ - a_
                v2 = cen[ci_][:, None, :] - a_[None]         # (c, t, 2)
                d00, d01, d11 = (v0 * v0).sum(1), (v0 * v1).sum(1), (v1 * v1).sum(1)
                d20, d21 = (v2 * v0).sum(2), (v2 * v1).sum(2)
                den = d00 * d11 - d01 * d01
                okd = np.abs(den) > 1e-12
                den = np.where(okd, den, 1)
                u_ = (d11 * d20 - d01 * d21) / den
                w_ = (d00 * d21 - d01 * d20) / den
                hit = okd & (u_ >= 0) & (w_ >= 0) & (u_ + w_ <= 1)
                h_ = tq[:, 0, 1] + u_ * (tq[:, 2, 1] - tq[:, 0, 1]) + w_ * (tq[:, 1, 1] - tq[:, 0, 1])
                if rh is None:
                    hh[ci_] = np.where(hit, h_, np.inf).min(1)     # the lowest (rooftops lie near the lap too)
                else:                                             # the face nearest the route's height
                    dh = np.where(hit, np.abs(h_ - rh[ci_][:, None]), np.inf)
                    pick = dh.argmin(1)
                    # (only within 3 m of the street: a roof 27 m above it was patched as a square, with no wall, and
                    # two of London's cars fell beside it, 2026-12-17)
                    hh[ci_] = np.where(dh.min(1) < 3.0, h_[np.arange(len(ci_)), pick], np.inf)
            hh[np.isinf(hh)] = np.nan
            have = ~np.isnan(hh)
            x0q, z0q, hq = cells_[have, 0] * 2.0, cells_[have, 1] * 2.0, hh[have]
            A = np.c_[x0q, hq, z0q]
            Bq = np.c_[x0q + 2, hq, z0q]
            Cq = np.c_[x0q + 2, hq, z0q + 2]
            Dq = np.c_[x0q, hq, z0q + 2]
            sq = np.concatenate([np.stack([A, Cq, Bq], 1), np.stack([A, Dq, Cq], 1)])
            Fn = np.cross(sq[:, 1] - sq[:, 0], sq[:, 2] - sq[:, 0])
            sq = np.where((Fn[:, 1] < 0)[:, None, None], sq[:, [0, 2, 1]], sq)
            P = np.concatenate([P, sq])
            S = np.concatenate([S, np.zeros(len(sq), S.dtype)])
            # walls where the band has no surface at all (a building's footprint: PGR3's route collision has no walls
            # for many of London's buildings, a car drove into one at 80 km/h and fell, 2026-12-17): 4 m, both sides,
            # on each side of such a cell that borders a cell with a surface
            if rh is not None:
                holes = {tuple(c_): rh[k_] for k_, c_ in enumerate(cells_.tolist()) if not have[k_]}
                W_ = []
                for (ix, iz), h0 in holes.items():
                    for dx, dz in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                        nb = (ix + dx, iz + dz)
                        if nb in holes or nb not in all_cells:
                            continue
                        if dx:
                            xe = (ix + (dx > 0)) * 2.0
                            e0, e1 = np.array([xe, iz * 2.0]), np.array([xe, iz * 2.0 + 2])
                        else:
                            ze = (iz + (dz > 0)) * 2.0
                            e0, e1 = np.array([ix * 2.0, ze]), np.array([ix * 2.0 + 2, ze])
                        lo, hi = h0 - 1.0, h0 + 3.0
                        q0, q1 = [e0[0], lo, e0[1]], [e1[0], lo, e1[1]]
                        q2, q3 = [e1[0], hi, e1[1]], [e0[0], hi, e0[1]]
                        W_ += [[q0, q1, q2], [q0, q2, q3], [q0, q2, q1], [q0, q3, q2]]
                if W_:
                    W_ = np.array(W_, np.float64)
                    P = np.concatenate([P, W_])
                    S = np.concatenate([S, np.full(len(W_), 4, S.dtype)])
                print('walls: %d cells without any surface in the band, %d wall faces' % (len(holes), len(W_)))
            print('filled from %s: %d open 2 m cells within %d m of the lap, %d with a scene surface (squares)' % (
                a.fill_gltf, len(cen), FILL_R, int(have.sum())))
        if a.corridor > 0 and a.fill_geo:
            L = lap_points(a.fill_geo)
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
