"""pgr4_routecheck.py: check a PGR4 city export: the route points of <City>_game.pak (RT00..RT12) against the surface.

    python tools/pgr4_routecheck.py [--city Macau] [--weather sunny] [--areas <disc>\\Game\\Areas]

Route records in RTnn (big-endian): u8 1, u16 class (0x13 start / 0x1e node), u16 1, f32 x, y, z (game coordinates).
For every point: the nearest world / template triangle surface straight below or above it (within -10..+10 m) and how
far; printed as a distribution. Uses pgr4_track.load_city (the same meshes as the glTF, in game coordinates)."""
import argparse
import os
import re
import struct
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import pgr3_pak  # noqa: E402
import pgr4_track  # noqa: E402


def route_points(game_pak):
    ch, _, _ = pgr3_pak.chunks(game_pak)
    out = []
    for tag, body in sorted(ch.items()):
        if not tag.startswith('RT'):
            continue
        for m in re.finditer(rb'\x01\x00[\x13\x1e]\x00\x01', body):
            x, y, z = struct.unpack_from('>3f', body, m.start() + 5)
            if np.isfinite([x, y, z]).all() and max(abs(x), abs(z)) < 20000 and (abs(x) > 1 or abs(z) > 1):
                out.append((tag, x, y, z))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--areas', default=pgr4_track.DISC)
    ap.add_argument('--city', default='Macau')
    ap.add_argument('--weather', default='sunny')
    a = ap.parse_args()
    pts = route_points(os.path.join(a.areas, a.city + '_game.pak'))
    print('%d route points' % len(pts))
    Q = np.array([p[1:] for p in pts])
    draws, _ = pgr4_track.load_city(a.areas, a.city, a.weather)
    # triangles near any route point (xz within 40 m), then per point a vertical ray test
    tris = []
    for P, N, uv, T, r in draws:
        lo, hi = P.min(0), P.max(0)
        near = (Q[:, 0] > lo[0] - 1) & (Q[:, 0] < hi[0] + 1) & (Q[:, 2] > lo[2] - 1) & (Q[:, 2] < hi[2] + 1)
        if near.any():
            tris.append(P[T])
    A = np.concatenate(tris)
    print('%d candidate triangles' % len(A))
    dist = []
    for (tag, x, y, z) in pts:
        a0, a1, a2 = A[:, 0], A[:, 1], A[:, 2]
        m = (np.minimum(np.minimum(a0[:, 0], a1[:, 0]), a2[:, 0]) <= x) & \
            (np.maximum(np.maximum(a0[:, 0], a1[:, 0]), a2[:, 0]) >= x) & \
            (np.minimum(np.minimum(a0[:, 2], a1[:, 2]), a2[:, 2]) <= z) & \
            (np.maximum(np.maximum(a0[:, 2], a1[:, 2]), a2[:, 2]) >= z)
        best = None
        for t in A[m]:
            # barycentric in xz
            v0, v1 = t[1] - t[0], t[2] - t[0]
            det = v0[0] * v1[2] - v0[2] * v1[0]
            if abs(det) < 1e-9:
                continue
            px, pz = x - t[0][0], z - t[0][2]
            u = (px * v1[2] - pz * v1[0]) / det
            v = (v0[0] * pz - v0[2] * px) / det
            if u < -1e-6 or v < -1e-6 or u + v > 1 + 1e-6:
                continue
            h = t[0][1] + u * v0[1] + v * v1[1]
            dy = y - h
            if -10 <= dy <= 10 and (best is None or abs(dy) < abs(best)):
                best = dy
        dist.append(best)
    got = np.array([d for d in dist if d is not None])
    print('%d of %d points have a surface within 10 m above/below' % (len(got), len(dist)))
    if len(got):
        print('point height above the surface: median %.2f m; 10/50/90 %% of |d|: %s m; within 0.5 m: %d, within 2 m: %d' % (
            np.median(got), np.round(np.percentile(np.abs(got), [10, 50, 90]), 2), (np.abs(got) < 0.5).sum(),
            (np.abs(got) < 2).sum()))
    for tag in sorted(set(p[0] for p in pts)):
        g = [d for p, d in zip(pts, dist) if p[0] == tag and d is not None]
        if g:
            print('  %s: %d points, d %.2f .. %.2f' % (tag, len(g), min(g), max(g)))


if __name__ == '__main__':
    main()
