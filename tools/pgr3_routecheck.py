"""pgr3_routecheck.py: do the route points of <city>_game.pak (RTnn: records 01 0003 0002 + f32 x, y, z, big-endian)
lie on the exported world geometry? For each point: the height of the highest triangle under it (xz) within -3..+2 m."""
import glob
import os
import re
import struct
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pgr3_london as L  # noqa: E402
import pgr3_pak  # noqa: E402
import pgr3_stream2 as s2  # noqa: E402


def route_points(game_pak):
    ch, _, _ = pgr3_pak.chunks(game_pak)
    out = []
    for tag, body in ch.items():
        if re.match(r'RT\d\d', tag):
            for m in re.finditer(rb'\x01\x00\x03\x00\x02', body):
                x, y, z = struct.unpack_from('>3f', body, m.end())
                if abs(x) + abs(z) > 1:
                    out.append((tag, x, y, z))
    return out


def main():
    areas = sys.argv[1] if len(sys.argv) > 1 else r'G:\claude code projects\PGR3ReGPU\game\disc\Game\Areas'
    city = sys.argv[2] if len(sys.argv) > 2 else 'London'  # (2026-12-17: any city, e.g. Tokyo)
    pts = route_points(os.path.join(areas, city + '_game.pak'))
    ch, _, _ = pgr3_pak.chunks(os.path.join(areas, city + '_sunny.pak'))
    zones, res = s2.read_strm(ch['STRM'])
    with open(os.path.join(areas, city + '_sunny.stream2'), 'rb') as f:
        d = f.read()
    tris = []
    for m in s2.meshes(d):
        P = s2.positions(m)
        c = (P.min(0) + P.max(0)) / 2
        if c[1] < -30 and abs(c[0]) < 120 and abs(c[2]) < 120:
            continue
        T = L.strip_tris(m['ib'])
        if len(T) and T.max() < len(P):
            tris.append(P[T])
    A = np.concatenate(tris)
    lo, hi = A.min(1), A.max(1)
    res_ = []
    for tag, x, y, z in pts:
        sel = (lo[:, 0] <= x) & (hi[:, 0] >= x) & (lo[:, 2] <= z) & (hi[:, 2] >= z)
        best = None
        for t in A[sel]:
            (x0, y0, z0), (x1, y1, z1), (x2, y2, z2) = t
            den = (z1 - z2) * (x0 - x2) + (x2 - x1) * (z0 - z2)
            if abs(den) < 1e-9:
                continue
            a = ((z1 - z2) * (x - x2) + (x2 - x1) * (z - z2)) / den
            b = ((z2 - z0) * (x - x2) + (x0 - x2) * (z - z2)) / den
            c = 1 - a - b
            if min(a, b, c) < -1e-6:
                continue
            h = a * y0 + b * y1 + c * y2
            if y - 3 <= h <= y + 2 and (best is None or h > best):
                best = h
        res_.append(None if best is None else y - best)
        print('%s (%8.1f %6.2f %8.1f): %s' % (tag, x, y, z, 'no surface' if best is None else 'surface %.2f m below' % (y - best)))
    v = np.array([r for r in res_ if r is not None])
    print('%d points, %d on a surface; height above it: median %.2f, 90%% %.2f m' % (len(res_), len(v), np.median(v),
                                                                                   np.percentile(v, 90)))


if __name__ == '__main__':
    main()
