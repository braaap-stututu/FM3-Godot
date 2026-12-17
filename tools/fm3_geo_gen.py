"""Make FM3 AI files (.geo / .seg / .irt) for a track from its drivable surface and a rough lap (2026-12-17;
IMPORT-INGAME.md). For imports whose game has no Forza AI line (PGR3 / PGR4, GT4, Sega GT Online).

    python tools/fm3_geo_gen.py --col <track.col> --rough <rough.json> --out <dir>/<base> [--crc-from <a .geo>]
                                [--check <an FM3 .geo of the same layout>]

--rough: JSON [[x, z], ...] game coordinates, a closed lap in driving order, its first point at the start / finish line
         (any spacing; a route's points, a hand-drawn polyline, an old AI line). The line is refined on the surface.
--check: compare with FM3's own file of that layout (the generator's test: an FM3 track's own lap, roughened, and its
         collision give back FM3's line?).

What FM3's files hold (measured on FM3's own, FORZA-AILINES.md, IMPORT-INGAME.md):
  .geo  every 2 m: the centre (fWaypointX, fWaypointY = game x, z; fWaypointZ = height), fNormal = the left lateral
        vector scaled to the road's half width (x, z; vertical ~0), fLeftWallChi / fRightWallChi (the barriers, in
        half widths: + left, - right), fChiOptimal (the racing line, in half widths, within about +-0.8), fLeftCurbChi
        / fRightCurbChi (the kerbs' outer edges: +-1 where there are none). iCRC (6 words; copied from --crc-from),
        iLength = waypoints, iType 0.
  .seg  the lap cut into straights and corners: iStart / iApex / iEnd waypoints, iLength, fPeakCurvature (radians per
        waypoint, + = left), iTurnType (0 straight, -1 kink, 2 corner, 5 hairpin, 6 long sweeper ...)
  .irt  per segment, five alternative lines as offsets from the racing line (knots in percent of the segment, two
        floats a knot): all written as zero offsets (FM3's own column 5 is so), i.e. every car takes the racing line
"""
import argparse
import json
import math
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fm3_col  # noqa: E402
import fm3_mlp  # noqa: E402

ROAD = {0, 5, 20, 21, 26, 28, 29, 30, 31, 32, 33, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 46}  # asphalt, concrete,
# cobbles, bumpy, speed bumps (surfaceTypes.xml numbers, fm3_col.SURFACES)
KERB = {6}  # RumbleStrip
STEP = 2.0  # metres between waypoints
RES = 0.25  # raster metres


class Surface:
    """Top-down rasters of the road, the kerbs and the walls, and the road's height."""

    def __init__(self, P, S, pad=60.0):
        self.x0 = P[:, :, 0].min() - pad
        self.z0 = P[:, :, 2].min() - pad
        self.nx = int((P[:, :, 0].max() + pad - self.x0) / RES) + 1
        self.nz = int((P[:, :, 2].max() + pad - self.z0) / RES) + 1
        FN = np.cross(P[:, 1] - P[:, 0], P[:, 2] - P[:, 0])
        FN /= np.maximum(np.linalg.norm(FN, axis=1, keepdims=True), 1e-12)
        flat = np.abs(FN[:, 1]) > 0.5
        road = flat & np.isin(S, list(ROAD))
        kerb = flat & np.isin(S, list(KERB))
        wall = (~flat) | np.isin(S, [3, 4, 11, 14, 16, 19, 22])  # (every steep face: barriers and the invisible walls)
        self.road = self._raster(P[road])
        self.kerb = self._raster(P[kerb])
        self.wall = self._raster(P[wall], solid_thin=True)
        self.ground = self._raster(P[flat])  # (every flat face: FM3's walls are where this ends, or a steep face)
        self.H = np.full((self.nz, self.nx), np.nan, np.float32)
        self._raster(P[road | kerb], height=self.H)

    def _raster(self, P, solid_thin=False, height=None):
        m = np.zeros((self.nz, self.nx), bool)
        for t in P:
            xz = (t[:, [0, 2]] - [self.x0, self.z0]) / RES
            lo = np.floor(xz.min(0)).astype(int)
            hi = np.ceil(xz.max(0)).astype(int)
            lo = np.clip(lo, 0, [self.nx - 1, self.nz - 1])
            hi = np.clip(hi, 0, [self.nx - 1, self.nz - 1])
            if solid_thin and np.ptp(xz[:, 0]) * np.ptp(xz[:, 1]) < 4 or (hi - lo).prod() < 2:
                # (a wall seen from above is a line: mark the cells its footprint's edges cross)
                for a, b in ((0, 1), (1, 2), (2, 0)):
                    n = int(max(abs(xz[b] - xz[a]).max(), 1) * 2)
                    s = xz[a] + (xz[b] - xz[a]) * np.linspace(0, 1, n + 1)[:, None]
                    ix = np.clip(s[:, 0].astype(int), 0, self.nx - 1)
                    iz = np.clip(s[:, 1].astype(int), 0, self.nz - 1)
                    m[iz, ix] = True
                continue
            gx, gz = np.meshgrid(np.arange(lo[0], hi[0] + 1) + 0.5, np.arange(lo[1], hi[1] + 1) + 0.5)
            a, b, c = xz
            v0, v1 = c - a, b - a
            d00, d01, d11 = v0 @ v0, v0 @ v1, v1 @ v1
            den = d00 * d11 - d01 * d01
            if abs(den) < 1e-12:
                continue
            px, pz = gx - a[0], gz - a[1]
            d20 = px * v0[0] + pz * v0[1]
            d21 = px * v1[0] + pz * v1[1]
            u = (d11 * d20 - d01 * d21) / den
            v = (d00 * d21 - d01 * d20) / den
            inside = (u >= -0.02) & (v >= -0.02) & (u + v <= 1.02)
            m[lo[1]:hi[1] + 1, lo[0]:hi[0] + 1] |= inside
            if height is not None:
                h = t[0, 1] + u * (t[2, 1] - t[0, 1]) + v * (t[1, 1] - t[0, 1])
                blk = height[lo[1]:hi[1] + 1, lo[0]:hi[0] + 1]
                take = inside & (np.isnan(blk) | (h > blk))
                blk[take] = h[take]
        return m

    def sample(self, grid, pts):
        ix = ((pts[..., 0] - self.x0) / RES).astype(int)
        iz = ((pts[..., 1] - self.z0) / RES).astype(int)
        ok = (ix >= 0) & (ix < self.nx) & (iz >= 0) & (iz < self.nz)
        out = np.zeros(pts.shape[:-1], grid.dtype) if grid.dtype == bool else np.full(pts.shape[:-1], np.nan, grid.dtype)
        out[ok] = grid[iz[ok], ix[ok]]
        return out


def resample(L, step=STEP, closed=True):
    """A closed polyline every `step` metres from its first point."""
    P = np.vstack([L, L[:1]]) if closed else L
    d = np.r_[0, np.cumsum(np.linalg.norm(np.diff(P, axis=0), axis=1))]
    n = max(4, int(round(d[-1] / step)))
    s = np.linspace(0, d[-1], n + 1)[:-1] if closed else np.linspace(0, d[-1], n)
    return np.c_[np.interp(s, d, P[:, 0]), np.interp(s, d, P[:, 1])]


def smooth(a, k, closed=True):
    if k <= 1:
        return a
    w = np.ones(k) / k
    if closed:
        ext = np.concatenate([a[-k:], a, a[:k]])
        return np.apply_along_axis(lambda c: np.convolve(c, w, 'same'), 0, ext)[k:-k]
    return np.apply_along_axis(lambda c: np.convolve(c, w, 'same'), 0, a)


def lateral(C):
    """Unit left lateral vectors (FM3's convention: moving -z, left is +x)."""
    T = np.roll(C, -1, 0) - np.roll(C, 1, 0)
    T /= np.maximum(np.linalg.norm(T, axis=1, keepdims=True), 1e-9)
    return np.c_[-T[:, 1], T[:, 0]]


def profile(surf, C, N, reach=40.0):
    """Per waypoint: the road's extent across (left, right distances from C, metres; nan when C is off the road), the
    kerbs beyond it, the walls."""
    off = np.arange(-reach, reach + RES / 2, RES / 2)
    pts = C[:, None, :] + off[None, :, None] * N[:, None, :]
    road = surf.sample(surf.road, pts)
    kerb = surf.sample(surf.kerb, pts)
    wall = surf.sample(surf.wall, pts) | ~surf.sample(surf.ground, pts)
    mid = len(off) // 2
    L = np.full(len(C), np.nan)
    R = np.full(len(C), np.nan)
    KL = np.full(len(C), np.nan)
    KR = np.full(len(C), np.nan)
    WL = np.full(len(C), np.nan)
    WR = np.full(len(C), np.nan)
    for i in range(len(C)):
        r = road[i]
        if not r[mid]:
            near = np.nonzero(r)[0]
            if not len(near):
                continue
            c = near[np.argmin(np.abs(near - mid))]
            if abs(c - mid) * RES / 2 > 12:
                continue
        else:
            c = mid
        a = c
        while a + 1 < len(off) and r[a + 1]:
            a += 1
        b = c
        while b - 1 >= 0 and r[b - 1]:
            b -= 1
        L[i], R[i] = off[a], -off[b]
        ka = a
        while ka + 1 < len(off) and kerb[i, ka + 1]:
            ka += 1
        kb = b
        while kb - 1 >= 0 and kerb[i, kb - 1]:
            kb -= 1
        KL[i], KR[i] = off[ka], -off[kb]
        wl = np.nonzero(wall[i, a:])[0]
        wr = np.nonzero(wall[i, :b + 1][::-1])[0]
        WL[i] = off[a + wl[0]] if len(wl) else reach
        WR[i] = -off[b - wr[0]] if len(wr) else reach
    return L, R, KL, KR, WL, WR


def fill(a):
    """Gaps (nan) filled around the lap by interpolation."""
    a = a.copy()
    ok = ~np.isnan(a)
    if ok.all() or not ok.any():
        return np.nan_to_num(a)
    i = np.arange(len(a))
    a[~ok] = np.interp(i[~ok], i[ok], a[ok], period=len(a))
    return a


def racing_line(C, N, hw, lim=0.8, iters=400):
    """Chi of a smooth line within +-lim half widths: an elastic band pulled straight (each point moved across the
    track towards its neighbours' midpoint), as a stand-in for the AI's optimal line."""
    chi = np.zeros(len(C))
    Nu = N / np.maximum(np.linalg.norm(N, axis=1, keepdims=True), 1e-9)
    for _ in range(iters):
        P = C + (chi * hw)[:, None] * Nu
        mid = (np.roll(P, 1, 0) + np.roll(P, -1, 0)) / 2
        chi += 0.5 * ((mid - P) * Nu).sum(1) / np.maximum(hw, 0.5)
        chi = np.clip(chi, -lim, lim)
    return chi


def curvature(P):
    """Signed turn per waypoint (radians; + = left in (X, Y) = game (x, z))."""
    a, b, c = np.roll(P, 2, 0), P, np.roll(P, -2, 0)
    u, v = b - a, c - b
    cr = u[:, 0] * v[:, 1] - u[:, 1] * v[:, 0]
    k = 2 * cr / (np.linalg.norm(u, axis=1) * np.linalg.norm(v, axis=1) * np.linalg.norm(c - a, axis=1) + 1e-9)
    return k * STEP  # (1/m x 2 m: radians per waypoint, FM3's fPeakCurvature)


def segments(k):
    """Straights and corners: runs of |turn| above a threshold are corners (merged when close), the rest straights."""
    n = len(k)
    ks = smooth(k[:, None], 7)[:, 0]
    corner = np.abs(ks) > 0.006
    # rotate so that index 0 starts a straight (or the lap is one corner)
    if corner.all() or not corner.any():
        return [(0, n // 2, n, float(ks[np.argmax(np.abs(ks))]) if corner.any() else 0.0, 2 if corner.any() else 0)]
    s0 = int(np.nonzero(~corner)[0][0])
    runs = []
    i = 0
    while i < n:
        j = i
        c = corner[(s0 + i) % n]
        while j < n and corner[(s0 + j) % n] == c:
            j += 1
        runs.append([c, s0 + i, s0 + j])
        i = j
    # short straights between corners (< 10 m) join the corners around them
    out = []
    for c, a, b in runs:
        if out and (not c) and b - a < 5 and out[-1][0]:
            out[-1][2] = b
            continue
        if out and c and out[-1][0]:
            out[-1][2] = b
            continue
        out.append([c, a, b])
    segs = []
    for c, a, b in out:
        idx = np.arange(a, b) % n
        if c:
            ap = idx[np.argmax(np.abs(ks[idx]))]
            peak = float(ks[ap])
            L = b - a
            if abs(peak) > 0.06:
                tt = 5
            elif L > 100:
                tt = 6
            elif abs(peak) < 0.016:
                tt = -1
            else:
                tt = 2
            segs.append((a % n, int(ap), b % n, peak, tt))
        else:
            segs.append((a % n, int(idx[len(idx) // 2]), b % n, 0.0, 0))
    return segs


def generate(P, S, rough, crc=None, iters=4):
    surf = Surface(P, S)
    C = resample(np.asarray(rough, float))
    for it in range(iters):
        N = lateral(C)
        L, R, *_ = profile(surf, C, N)
        L, R = fill(L), fill(R)
        C = C + ((L - R) / 2)[:, None] * N  # to the middle of the road
        C = resample(smooth(C, 5))
    N = lateral(C)
    L, R, KL, KR, WL, WR = profile(surf, C, N)
    hw = smooth(fill((L + R) / 2)[:, None], 5)[:, 0]
    hw = np.maximum(hw, 2.0)
    KL, KR, WL, WR = (fill(x) for x in (KL, KR, WL, WR))
    H = surf.sample(surf.H, C)
    H = fill(H)
    chi = racing_line(C, N * hw[:, None], hw)
    Popt = C + (chi * hw)[:, None] * N
    k = curvature(Popt)
    n = len(C)
    geo = [('iCRC', 'uint32', 1, np.asarray(crc if crc is not None else [0] * 6, np.uint32)),
           ('iLength', 'int32', 1, [n]), ('iType', 'int8', 1, [0]),
           ('fWaypointX', 'float', 1, C[:, 0]), ('fWaypointY', 'float', 1, C[:, 1]), ('fWaypointZ', 'float', 1, H),
           ('fNormalX', 'float', 1, N[:, 0] * hw), ('fNormalY', 'float', 1, N[:, 1] * hw), ('fNormalZ', 'float', 1, np.zeros(n)),
           ('fLeftWallChi', 'float', 1, np.maximum(WL / hw, 1.0)), ('fRightWallChi', 'float', 1, -np.maximum(WR / hw, 1.0)),
           ('fChiOptimal', 'float', 1, chi),
           ('fLeftCurbChi', 'float', 1, np.maximum(KL / hw, 1.0)), ('fRightCurbChi', 'float', 1, -np.maximum(KR / hw, 1.0))]
    segs = segments(k)
    ns = len(segs)
    seg = [('iNumSegments', 'int32', 1, [ns]), ('iTrackLength', 'int32', 1, [n]),
           ('iStart', 'int32', 1, [s[0] for s in segs]), ('iApex', 'int32', 1, [s[1] for s in segs]),
           ('iEnd', 'int32', 1, [s[2] for s in segs]), ('iLength', 'int32', 1, [(s[2] - s[0]) % n or n for s in segs]),
           ('fPeakCurvature', 'float', 1, [s[3] for s in segs]), ('iTurnType', 'int32', 1, [s[4] for s in segs])]
    return geo, seg, {'C': C, 'hw': hw, 'chi': chi, 'H': H, 'WL': WL, 'WR': WR, 'KL': KL, 'KR': KR, 'segs': segs}


def irt_fields(name, nseg, columns=5):
    out = [('trackName', 'char', len(name), name.encode('latin1'), 1),
           ('m_iLastWrittenSegment', 'int32', 1, [nseg - 1]), ('m_iLastWrittenColumn', 'int32', 1, [columns - 1]),
           ('m_iColumns', 'int32', 1, [columns])]
    for c in range(1, columns + 1):
        out.append(('line_int_%d' % c, 'int32', 1, np.tile([2, 0, 100], nseg)))
        out.append(('line_float_%d' % c, 'float', 1, np.zeros(4 * nseg)))
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--col', required=True)
    ap.add_argument('--rough', required=True)
    ap.add_argument('--out', required=True, help='<dir>/<base>: writes <base>.geo / .seg / .irt')
    ap.add_argument('--crc-from')
    ap.add_argument('--check')
    a = ap.parse_args()
    P, S = fm3_col.triangles(fm3_col.read(a.col))
    rough = json.load(open(a.rough))
    crc = fm3_mlp.as_dict(fm3_mlp.read(a.crc_from))['iCRC'] if a.crc_from else None
    geo, seg, info = generate(P, S, rough, crc)
    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    base = os.path.basename(a.out)
    fm3_mlp.write(a.out + '.geo', geo)
    fm3_mlp.write(a.out + '.seg', seg)
    fm3_mlp.write(a.out + '.irt', irt_fields(base, len(info['segs'])))
    n = len(info['C'])
    print('%s: %d waypoints (%.0f m), half width median %.1f m, walls left / right median %.1f / %.1f m, %d segments '
          '(%d corners)' % (a.out, n, n * STEP, np.median(info['hw']), np.median(info['WL']), np.median(info['WR']),
                            len(info['segs']), sum(1 for s in info['segs'] if s[4] != 0)))
    if a.check:
        g = fm3_mlp.as_dict(fm3_mlp.read(a.check))
        W = np.c_[g['fWaypointX'], g['fWaypointY']].astype(float)
        hwr = np.hypot(g['fNormalX'], g['fNormalY'])
        d = np.array([np.min(np.hypot(*(W - c).T)) for c in info['C']])
        j = np.array([np.argmin(np.hypot(*(W - c).T)) for c in info['C']])
        print('check against %s (%d waypoints): centre off by median %.2f m, p95 %.2f m, max %.2f m' % (
            os.path.basename(a.check), len(W), np.median(d), np.percentile(d, 95), d.max()))
        print('  half width: ours median %.2f m, FM3 %.2f m; |diff| median %.2f m' % (
            np.median(info['hw']), np.median(hwr[j]), np.median(np.abs(info['hw'] - hwr[j]))))
        for nm, ours in (('fLeftWallChi', np.maximum(info['WL'] / info['hw'], 1)), ('fRightWallChi', -np.maximum(info['WR'] / info['hw'], 1)),
                         ('fLeftCurbChi', np.maximum(info['KL'] / info['hw'], 1)), ('fChiOptimal', info['chi'])):
            fm = np.asarray(g[nm], float)[j]
            print('  %s: ours median %.2f, FM3 %.2f; |diff| median %.2f, corr %.2f' % (
                nm, np.median(ours), np.median(fm), np.median(np.abs(ours - fm)),
                np.corrcoef(ours, fm)[0, 1] if np.std(ours) > 0 and np.std(fm) > 0 else float('nan')))
        print('  height: |diff| median %.3f m' % np.median(np.abs(info['H'] - np.asarray(g['fWaypointZ'], float)[j])))


if __name__ == '__main__':
    main()
