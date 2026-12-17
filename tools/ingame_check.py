"""Check a race recorded in FM3 itself (tools/live/ingame_drive.ps1) against the track's AI line and collision.

    python tools/ingame_check.py <dir with grid.npz / cars.npz> --geo <file.geo> [--col <file.col>]

Prints, per car: the grid place (waypoint, metres behind the start line, chi = across the track in half-widths),
then over the race: the distance driven along the line (waypoints passed, laps), the largest |chi| (beyond the walls
= off the track), the car's height above the line (median, extremes: falling through the collision shows as a
large negative), and with --col the height above the collision under the car.
Coordinates: the stream's car matrices are the game's (x, height, z) = the .col's = the .geo's (X, Z, Y).
"""
import argparse
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fm3_mlp  # noqa: E402


def load_geo(p):
    g = fm3_mlp.as_dict(fm3_mlp.read(p))
    W = np.c_[g['fWaypointX'], g['fWaypointY']].astype(float)
    H = np.asarray(g['fWaypointZ'], float)
    N = np.c_[g['fNormalX'], g['fNormalY']].astype(float)
    return W, H, N, g


def locate(W, N, p):
    """Nearest waypoint, chi of point p (x, z)."""
    d = np.hypot(W[:, 0] - p[0], W[:, 1] - p[1])
    i = int(np.argmin(d))
    chi = float((p - W[i]) @ N[i] / max(N[i] @ N[i], 1e-9))
    return i, chi, float(d[i])


def col_height(cells, x, z):
    """Heights of the collision triangles under (x, z) (fm3_col.read cells)."""
    out = []
    for c in cells:
        b = c['box']
        if not (b[0] <= x <= b[2] and b[1] <= z <= b[3]):
            continue
        P = c['V'][c['T']]
        a, bb, cc = P[:, 0, [0, 2]], P[:, 1, [0, 2]], P[:, 2, [0, 2]]
        v0, v1, v2 = cc - a, bb - a, np.array([x, z]) - a
        d00, d01, d11 = (v0 * v0).sum(1), (v0 * v1).sum(1), (v1 * v1).sum(1)
        d20, d21 = (v2 * v0).sum(1), (v2 * v1).sum(1)
        den = d00 * d11 - d01 * d01
        ok = np.abs(den) > 1e-9
        den = np.where(ok, den, 1)
        u = (d11 * d20 - d01 * d21) / den
        v = (d00 * d21 - d01 * d20) / den
        hit = ok & (u >= 0) & (v >= 0) & (u + v <= 1)
        for i in np.nonzero(hit)[0]:
            out.append(P[i, 0, 1] + u[i] * (P[i, 2, 1] - P[i, 0, 1]) + v[i] * (P[i, 1, 1] - P[i, 0, 1]))
        break
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('dir')
    ap.add_argument('--geo', required=True)
    ap.add_argument('--col')
    a = ap.parse_args()
    W, H, N, g = load_geo(a.geo)
    n = len(W)
    cells = None
    if a.col:
        import fm3_col
        cells = fm3_col.read(a.col)['cells']
    gd = np.load(os.path.join(a.dir, 'grid.npz'))
    print('line: %d waypoints (%.0f m), start line at (%.1f, %.1f) height %.1f' % (n, 2 * n, *W[0], H[0]))
    print('grid:')
    for c in sorted(set(gd['car'])):
        p = gd['m'][gd['car'] == c][-1].reshape(4, 4)[3, :3]
        i, chi, d = locate(W, N, np.array([p[0], p[2]]))
        behind = ((-i) % n) * 2.0
        extra = ''
        if cells is not None:
            hs = col_height(cells, p[0], p[2])
            if hs:
                extra = ', %.2f m above the collision' % (p[1] - min(hs, key=lambda h: abs(h - p[1])))
        print('  car %08X: waypoint %d (%.1f m behind the start line, %.1f m off the line), chi %+.2f, %.2f m above '
              'the line%s' % (c, i, behind if behind < n else behind - 2 * n, d, chi, p[1] - H[i], extra))
    cd = np.load(os.path.join(a.dir, 'cars.npz'))
    print('race (%.0f s):' % (cd['t'].max() - cd['t'].min()))
    for c in sorted(set(cd['car'])):
        m = cd['m'][cd['car'] == c]
        t = cd['t'][cd['car'] == c]
        P = m.reshape(-1, 4, 4)[:, 3, :3]
        step = max(1, len(P) // 400)
        idx, chis, dh, off = [], [], [], []
        for p in P[::step]:
            i, chi, d = locate(W, N, np.array([p[0], p[2]]))
            idx.append(i)
            chis.append(chi)
            dh.append(p[1] - H[i])
            off.append(d)
        idx = np.array(idx)
        # (the path driven, and the start / finish line crossings: from the last tenth of the lap into the first)
        dist = float(np.linalg.norm(np.diff(P[::step], axis=0), axis=1).sum())
        cross = int(np.sum((idx[:-1] > 0.9 * n) & (idx[1:] < 0.1 * n)))
        moving = np.linalg.norm(np.diff(P[::step], axis=0), axis=1) / np.maximum(np.diff(t[::step]), 1e-3) > 1.0
        t_end = float(t[::step][1:][moving][-1] - t.min()) if moving.any() else 0.0
        chis = np.array(chis)
        dh = np.array(dh)
        extra = ''
        if cells is not None:
            ch = []
            for p in P[::step * 8]:
                hs = col_height(cells, p[0], p[2])
                if hs:
                    ch.append(p[1] - min(hs, key=lambda h: abs(h - p[1])))
            if ch:
                extra = '; above the collision median %.2f, min %.2f m (%d samples)' % (np.median(ch), min(ch), len(ch))
        print('  car %08X: %.0f m driven, %d start-line crossings, moving until %.0f s (%.0f km/h on average); |chi| '
              'median %.2f max %.2f; height above the line median %.2f, min %.2f, max %.2f%s' % (
                  c, dist, cross, t_end, dist / max(t_end, 1e-3) * 3.6, np.median(np.abs(chis)),
                  np.abs(chis).max(), np.median(dh), dh.min(), dh.max(), extra))


if __name__ == '__main__':
    main()
