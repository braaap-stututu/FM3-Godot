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
  .irt  per segment, five alternative lines as offsets from the racing line (knots: waypoint offsets inside the
        segment, 0 .. length - 1; two floats a knot): all written as zero offsets (FM3's own column 5 is so), i.e. every car takes the racing line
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
        self.Hmin = np.full((self.nz, self.nx), np.nan, np.float32)
        self._raster(P[road | kerb], height=self.H, low=self.Hmin)
        # (2026-12-17) spots where roads lie on two levels (a bridge over a road): a lap found top-down may switch
        # level there (Macau: 37 height jumps over 0.5 m), so the lap finders keep out of them
        self.multi = np.nan_to_num(self.H - self.Hmin) > 3.0

    def _raster(self, P, solid_thin=False, height=None, low=None):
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
                if low is not None:
                    lb = low[lo[1]:hi[1] + 1, lo[0]:hi[0] + 1]
                    tk = inside & (np.isnan(lb) | (h < lb))
                    lb[tk] = h[tk]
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


def segments(k, min_len=20):
    """Straights and corners, as FM3 cuts a lap: runs of |turn| above a threshold are corners, the rest straights;
    no segment shorter than min_len waypoints (FM3's shortest is 22; 6-11 waypoint pieces left every AI car stopped
    off the track after them, 2026-12-17): a short one joins the segment before it. Turn types by FM3's peaks
    (all FM3 layouts: -1 kink median 0.014, 2 corner 0.035, 5 hairpin 0.072, 6 long sweeper)."""
    n = len(k)
    ks = smooth(k[:, None], 9)[:, 0]
    corner = np.abs(ks) > 0.006
    if corner.all() or not corner.any():
        return [(0, n // 2, 0, float(ks[np.argmax(np.abs(ks))]) if corner.any() else 0.0, 2 if corner.any() else 0)]
    s0 = int(np.nonzero(~corner)[0][0])
    runs = []
    i = 0
    while i < n:
        j = i
        c = corner[(s0 + i) % n]
        while j < n and corner[(s0 + j) % n] == c:
            j += 1
        runs.append([bool(c), s0 + i, s0 + j])
        i = j
    # join: a piece shorter than min_len into the one before it (the longer one's kind wins)
    changed = True
    while changed and len(runs) > 2:
        changed = False
        q = min(range(len(runs)), key=lambda r: runs[r][2] - runs[r][1])
        if runs[q][2] - runs[q][1] >= min_len:
            break
        p_ = q - 1 if q > 0 else 1
        lo, hi = sorted((p_, q))
        c = runs[lo][0] if runs[lo][2] - runs[lo][1] >= runs[hi][2] - runs[hi][1] else runs[hi][0]
        runs[lo] = [c, runs[lo][1], runs[hi][2]]
        del runs[hi]
        changed = True
    segs = []
    for c, a, b in runs:
        idx = np.arange(a, b) % n
        ap = int(idx[np.argmax(np.abs(ks[idx]))])
        peak = float(ks[ap])
        if not c or abs(peak) < 0.006:
            segs.append((a % n, int(idx[len(idx) // 2]), b % n, 0.0, 0))
            continue
        L = b - a
        if abs(peak) > 0.06:
            tt = 5
        elif L > 100:
            tt = 6
        elif abs(peak) < 0.022:
            tt = -1
        else:
            tt = 2
        segs.append((a % n, ap, b % n, peak, tt))
    # (2026-12-17) no straight right after a straight: FM3's own lines have 4 such pairs in 6,516 segments; the generated
    # ones had 4 per city (corner pieces too gentle to be corners), and on PGR3's Tokyo and London the AI cars braked hard
    # on a straight before such a pair and their physics went NaN there (the car gone from the race): merged into one
    def _len(a, b):
        return (b - a) % n or n
    merged = True
    while merged and len(segs) > 1:
        merged = False
        for i in range(len(segs)):
            j = (i + 1) % len(segs)
            if i != j and segs[i][4] == 0 and segs[j][4] == 0:
                a, b = segs[i][0], segs[j][2]
                L = _len(a, b)
                segs[i] = (a, (a + L // 2) % n, b, 0.0, 0)
                del segs[j]
                if j < i:  # (the wrap: the first segment joined the last; keep the list in lap order)
                    segs.insert(0, segs.pop())
                merged = True
                break
    return segs

def _neighbours(m):
    """The 8 neighbours P2..P9 (Zhang-Suen order: N, NE, E, SE, S, SW, W, NW) of every cell."""
    p = np.pad(m, 1)
    return [p[:-2, 1:-1], p[:-2, 2:], p[1:-1, 2:], p[2:, 2:], p[2:, 1:-1], p[2:, :-2], p[1:-1, :-2], p[:-2, :-2]]


def thin(m):
    """Zhang-Suen thinning (vectorized): the road's centre lines, one cell wide."""
    m = m.copy()
    while True:
        changed = False
        for step in (0, 1):
            P = [x.astype(np.int8) for x in _neighbours(m)]
            B = sum(P)
            A = sum(((P[k] == 0) & (P[(k + 1) % 8] == 1)).astype(np.int8) for k in range(8))
            if step == 0:
                c1 = P[0] * P[2] * P[4] == 0
                c2 = P[2] * P[4] * P[6] == 0
            else:
                c1 = P[0] * P[2] * P[6] == 0
                c2 = P[0] * P[4] * P[6] == 0
            rm = m & (B >= 2) & (B <= 6) & (A == 1) & c1 & c2
            if rm.any():
                m &= ~rm
                changed = True
        if not changed:
            return m


def outer_lap(surf, cell=2.0):
    """The road network's outer loop: the road at `cell` metres, holes closed, thinned to centre lines, spurs pruned;
    then from the westmost centre-line cell, always the sharpest right turn (the right-hand rule round the network's
    outside), until back at the start heading the same way. For a street network (a city's collision) where
    auto_lap's walk ends in a junction's knot. Returns (x, z) points."""
    k = max(1, int(round(cell / RES)))
    nz, nx = surf.road.shape[0] // k, surf.road.shape[1] // k
    # (2026-12-17) walls cut out of the road first: a route's collision closes side streets with barriers across
    # them (PGR4 Macau); a lap through them sent every AI car into a barrier
    w_ = (surf.wall | surf.multi)[:nz * k, :nx * k].reshape(nz, k, nx, k).any(axis=(1, 3))
    m = (surf.road | surf.kerb)[:nz * k, :nx * k].reshape(nz, k, nx, k).any(axis=(1, 3)) & ~w_
    for _ in range(2):
        m = m | np.logical_or.reduce(_neighbours(m))
    for _ in range(2):
        m = m & np.logical_and.reduce(_neighbours(m))
    sk = thin(m)
    while True:
        cnt = sum(x.astype(np.int8) for x in _neighbours(sk))
        ends = sk & (cnt <= 1)
        if not ends.any():
            break
        sk &= ~ends
    # the largest connected piece only (a city's collision has small closed loops of its own: islands, roundabouts)
    pts = set(zip(*np.nonzero(sk)))
    if not pts:
        raise ValueError('no loop in the road surface')
    seen, best = set(), []
    for p0 in pts:
        if p0 in seen:
            continue
        comp, stack = [], [p0]
        seen.add(p0)
        while stack:
            q_ = stack.pop()
            comp.append(q_)
            for dz in (-1, 0, 1):
                for dx in (-1, 0, 1):
                    r_ = (q_[0] + dz, q_[1] + dx)
                    if r_ in pts and r_ not in seen:
                        seen.add(r_)
                        stack.append(r_)
        if len(comp) > len(best):
            best = comp
    sk = np.zeros_like(sk)
    for q_ in best:
        sk[q_] = True
    rs, cs = np.nonzero(sk)
    i0 = int(np.argmin(cs))
    start = (int(rs[i0]), int(cs[i0]))
    dirs = [(-1, 0), (-1, 1), (0, 1), (1, 1), (1, 0), (1, -1), (0, -1), (-1, -1)]  # clockwise (rows down = +z)
    d = 0  # heading north
    path = [start]
    q = start
    for _ in range(4 * len(rs) + 10):
        # from the direction just right of reversed, sweep: the first skeleton neighbour clockwise from "back"
        for t in range(1, 9):
            nd = (d + 4 + t) % 8  # (start right behind and turn clockwise: the rightmost way on)
            r = (q[0] + dirs[nd][0], q[1] + dirs[nd][1])
            if 0 <= r[0] < sk.shape[0] and 0 <= r[1] < sk.shape[1] and sk[r]:
                break
        else:
            break
        d = nd
        q = r
        if q == start and len(path) > 8:
            break
        path.append(q)
    P = np.array([[surf.x0 + (c + 0.5) * k * RES, surf.z0 + (r + 0.5) * k * RES] for r, c in path])
    return smooth(P, 9)


def auto_lap(surf, cell=1.0, start=None, reverse=False):
    """A rough lap from the road raster alone: the road at `cell` metres, holes closed, thinned to centre lines, spurs
    pruned until only loops remain, the largest loop followed (at junctions the straightest way on). Its first point:
    the nearest to `start` (x, z), else the middle of the longest straight. reverse: the other way round."""
    k = max(1, int(round(cell / RES)))
    nz, nx = surf.road.shape[0] // k, surf.road.shape[1] // k
    # (2026-12-17) walls cut out of the road first: a route's collision closes side streets with barriers across
    # them (PGR4 Macau); a lap through them sent every AI car into a barrier
    # (the road as it is: walls are not cut out here; an oval's outer wall at the asphalt's edge broke the loop)
    m = (surf.road | surf.kerb)[:nz * k, :nx * k].reshape(nz, k, nx, k).any(axis=(1, 3))
    for _ in range(2):  # closing: small gaps between road pieces
        nb = _neighbours(m)
        m = m | np.logical_or.reduce(nb)
    for _ in range(2):
        nb = _neighbours(m)
        m = m & np.logical_and.reduce(nb)
    sk = thin(m)
    while True:  # prune spurs: cells with one neighbour, repeatedly
        cnt = sum(x.astype(np.int8) for x in _neighbours(sk))
        ends = sk & (cnt <= 1)
        if not ends.any():
            break
        sk &= ~ends
    pts = set(zip(*np.nonzero(sk)))
    if not pts:
        raise ValueError('no loop in the road surface')
    # the largest connected piece
    seen, best = set(), []
    for p0 in pts:
        if p0 in seen:
            continue
        comp, stack = [], [p0]
        seen.add(p0)
        while stack:
            q = stack.pop()
            comp.append(q)
            for dz in (-1, 0, 1):
                for dx in (-1, 0, 1):
                    r = (q[0] + dz, q[1] + dx)
                    if r in pts and r not in seen:
                        seen.add(r)
                        stack.append(r)
        if len(comp) > len(best):
            best = comp
    comp = set(best)
    # follow it: from a cell with two neighbours, always the unvisited neighbour that turns least
    start_c = next(q for q in best if sum((q[0] + dz, q[1] + dx) in comp for dz in (-1, 0, 1) for dx in (-1, 0, 1)
                                          if (dz, dx) != (0, 0)) == 2)
    path = [start_c]
    used = {start_c}
    d = None
    while True:
        q = path[-1]
        cand = [(q[0] + dz, q[1] + dx) for dz in (-1, 0, 1) for dx in (-1, 0, 1) if (dz, dx) != (0, 0)]
        cand = [r for r in cand if r in comp and r not in used]
        if not cand:
            break
        if d is None:
            nxt = cand[0]
        else:
            nxt = max(cand, key=lambda r: ((r[0] - q[0]) * d[0] + (r[1] - q[1]) * d[1]) /
                      max(np.hypot(r[0] - q[0], r[1] - q[1]), 1e-9))
        d = (nxt[0] - q[0], nxt[1] - q[1])
        path.append(nxt)
        used.add(nxt)
    P = np.array([[surf.x0 + (c + 0.5) * k * RES, surf.z0 + (r + 0.5) * k * RES] for r, c in path])
    P = smooth(P, 9)
    if reverse:
        P = P[::-1]
    return np.roll(P, -straight_start(P, start), 0)


def straight_start(P, start=None):
    """The index of a lap's start / finish line: nearest `start` (x, z), else the middle of the longest straight (the
    grid stands behind it: in a bend the cars started facing every way, 2026-12-17 Macau)."""
    if start is not None:
        return int(np.argmin(np.hypot(*(P - np.asarray(start, float)).T)))
    R = resample(P, 4.0)
    kk = np.abs(curvature(R)) / STEP * 4.0
    straight = smooth(kk[:, None], 15)[:, 0] < 0.01
    best_len, best_mid, run = 0, 0, 0
    for i in range(2 * len(R)):
        if straight[i % len(R)]:
            run += 1
            if run > best_len and run <= len(R):
                best_len, best_mid = run, (i - run // 2) % len(R)
        else:
            run = 0
    return int(np.argmin(np.hypot(*(P - R[best_mid]).T)))


def despike(C, limit=8.0, rounds=60):
    """Smooth the line where one step turns more than `limit` degrees, until none does (a kink makes the AI's
    curvature and corners nonsense)."""
    for _ in range(rounds):
        T = np.roll(C, -1, 0) - C
        a = np.degrees(np.arctan2(T[:, 1], T[:, 0]))
        da = np.abs((np.roll(a, -1) - a + 180) % 360 - 180)
        bad = np.nonzero(da > limit)[0]
        if not len(bad):
            break
        n = len(C)
        for i in bad:
            idx = np.arange(i - 4, i + 6) % n
            C[idx] = smooth(C, 5)[idx]
        C = resample(C)
    return C


def continuous_heights(P, S, C, H0):
    """The line's height at each waypoint: of all the drivable surfaces under it, the one nearest the previous
    waypoint's (around the lap, from the waypoint with a single surface): where a road passes under a bridge the
    top-down raster's highest surface jumped onto the bridge (Macau: 9 -> 13 m in 8 m; the AI cars fell through,
    2026-12-17). H0: the raster's heights (where no surface is found)."""
    FN = np.cross(P[:, 1] - P[:, 0], P[:, 2] - P[:, 0])
    flat = np.abs(FN[:, 1]) / np.maximum(np.linalg.norm(FN, axis=1), 1e-12) > 0.5
    T = P[flat & np.isin(S, list(ROAD | KERB))]
    if not len(T):
        return H0
    lo, hi = T[:, :, [0, 2]].min(1), T[:, :, [0, 2]].max(1)
    cell = 20.0
    buckets = {}
    for i in range(len(T)):
        for bx in range(int(lo[i, 0] // cell), int(hi[i, 0] // cell) + 1):
            for bz in range(int(lo[i, 1] // cell), int(hi[i, 1] // cell) + 1):
                buckets.setdefault((bx, bz), []).append(i)

    def under(x, z):
        out = []
        for i in buckets.get((int(x // cell), int(z // cell)), []):
            t = T[i]
            a, b, c = t[0, [0, 2]], t[1, [0, 2]], t[2, [0, 2]]
            v0, v1, v2 = c - a, b - a, np.array([x, z]) - a
            d00, d01, d11, d20, d21 = v0 @ v0, v0 @ v1, v1 @ v1, v2 @ v0, v2 @ v1
            den = d00 * d11 - d01 * d01
            if abs(den) < 1e-12:
                continue
            u, v = (d11 * d20 - d01 * d21) / den, (d00 * d21 - d01 * d20) / den
            if u >= -1e-4 and v >= -1e-4 and u + v <= 1 + 1e-4:
                out.append(t[0, 1] + u * (t[2, 1] - t[0, 1]) + v * (t[1, 1] - t[0, 1]))
        return out
    cand = [under(x, z) for x, z in C]
    n = len(C)
    single = [i for i in range(n) if len(cand[i]) == 1]
    i0 = single[0] if single else 0
    H = H0.copy()
    prev = cand[i0][0] if cand[i0] else H0[i0]
    for k in range(n):
        i = (i0 + k) % n
        if cand[i]:
            H[i] = min(cand[i], key=lambda h: abs(h - prev))
        else:
            H[i] = prev  # (a hole: carried on)
        prev = H[i]
    return H


def generate(P, S, rough, crc=None, iters=8, start=None, reverse=False, turn=None, centre=True):
    surf = Surface(P, S)
    if isinstance(rough, str) and rough == 'outer':
        rough = outer_lap(surf)
        if reverse:
            rough = rough[::-1]
        rough = np.roll(rough, -straight_start(rough, start), 0)
    if rough is None:
        rough = auto_lap(surf, start=start, reverse=reverse)
        if turn is not None:
            # (the lap's total turning: + = anticlockwise = left turns, in the game's (x, z), FM3's sign)
            total = float(curvature(resample(rough, 4.0)).sum())
            if (turn == 'left') != (total > 0):
                rough = np.roll(rough[::-1], 1, 0)
    rough = np.asarray(rough, float)
    own_h = None
    if not centre and rough.shape[1] >= 3:
        # (a game's own line with its heights (PGR3's routes): those are the line's heights, the collision has
        # surfaces at several levels along a city route)
        closed = np.vstack([rough, rough[:1]])
        d_ = np.r_[0, np.cumsum(np.linalg.norm(np.diff(closed[:, :2], axis=0), axis=1))]
        own_h = (d_, closed[:, 2], closed[:, 3] if rough.shape[1] >= 4 else None)
    C = resample(rough[:, :2])
    for it in range(iters if centre else 0):  # (centre=False: a game's own line kept as the centre, PGR3's routes)
        N = lateral(C)
        L, R, *_ = profile(surf, C, N)
        L, R = fill(L), fill(R)
        # towards the middle of the road, at most 1.5 m a pass: a whole step at once jumped onto a crossing road at
        # junctions (CrownJewel: a 162 degree fold, 2026-12-17)
        C = C + np.clip((L - R) / 2, -1.5, 1.5)[:, None] * N
        C = resample(smooth(C, 5))
    C = despike(C)
    N = lateral(C)
    L, R, KL, KR, WL, WR = profile(surf, C, N)
    hw = smooth(fill((L + R) / 2)[:, None], 5)[:, 0]
    if own_h is not None and own_h[2] is not None:
        # (the game's own half width: a city's pavements and squares measure as road, London's 18 m, 2026-12-17)
        dc_ = np.r_[0, np.cumsum(np.linalg.norm(np.diff(C, axis=0), axis=1))]
        hw = np.interp(dc_ * own_h[0][-1] / max(dc_[-1] + np.linalg.norm(C[-1] - C[0]), 1e-9), own_h[0], own_h[2])
    hw = np.maximum(hw, 2.0)
    KL, KR, WL, WR = (fill(x) for x in (KL, KR, WL, WR))
    # (2026-12-17) the walls as the nearest over +-3 waypoints: patched collision (2 m cells) gave walls that zigzag
    # every waypoint (Tokyo: 2.9 / 4.0 half widths alternating); FM3's own wall lines are smooth
    def _near(x, r=3):
        return np.min(np.stack([np.roll(x, k) for k in range(-r, r + 1)]), axis=0)
    WL, WR, KL, KR = _near(WL), _near(WR), _near(KL), _near(KR)  # (the kerbs too: the walls are at least kerb + 0.25)
    H = continuous_heights(P, S, C, fill(surf.sample(surf.H, C)))
    if own_h is not None:
        dc = np.r_[0, np.cumsum(np.linalg.norm(np.diff(C, axis=0), axis=1))]
        H = np.interp(dc * own_h[0][-1] / max(dc[-1] + np.linalg.norm(C[-1] - C[0]), 1e-9), own_h[0], own_h[1])
    chi = racing_line(C, N * hw[:, None], hw)
    k = curvature(smooth(C, 9))  # (the centre line's turn: FM3's peaks are those of a smoothed line, not the racing line's)
    n = len(C)
    geo = [('iCRC', 'uint32', 1, np.asarray(crc if crc is not None else [0] * 6, np.uint32)),
           ('iLength', 'int32', 1, [n]), ('iType', 'int8', 1, [0]),
           ('fWaypointX', 'float', 1, C[:, 0]), ('fWaypointY', 'float', 1, C[:, 1]), ('fWaypointZ', 'float', 1, H),
           ('fNormalX', 'float', 1, N[:, 0] * hw), ('fNormalY', 'float', 1, N[:, 1] * hw), ('fNormalZ', 'float', 1, np.zeros(n)),
           # (walls at least 0.25 half widths beyond the kerbs: Sega GT Online's oval has its outer wall at the asphalt's
           # edge, wall chi = kerb chi = -1 nearly all round, and the game hung loading such a line, 2026-12-17)
           ('fLeftWallChi', 'float', 1, np.maximum(WL / hw, np.maximum(KL / hw, 1.0) + 0.25)),
           ('fRightWallChi', 'float', 1, -np.maximum(WR / hw, np.maximum(KR / hw, 1.0) + 0.25)),
           ('fChiOptimal', 'float', 1, chi),
           ('fLeftCurbChi', 'float', 1, np.maximum(KL / hw, 1.0)), ('fRightCurbChi', 'float', 1, -np.maximum(KR / hw, 1.0))]
    segs = segments(k)
    ns = len(segs)
    seg = [('iNumSegments', 'int32', 1, [ns]), ('iTrackLength', 'int32', 1, [n]),
           ('iStart', 'int32', 1, [s[0] for s in segs]), ('iApex', 'int32', 1, [s[1] for s in segs]),
           ('iEnd', 'int32', 1, [s[2] for s in segs]), ('iLength', 'int32', 1, [(s[2] - s[0]) % n or n for s in segs]),
           ('fPeakCurvature', 'float', 1, [s[3] for s in segs]), ('iTurnType', 'int32', 1, [s[4] for s in segs])]
    return geo, seg, {'C': C, 'hw': hw, 'chi': chi, 'H': H, 'WL': WL, 'WR': WR, 'KL': KL, 'KR': KR, 'segs': segs}


def irt_fields(name, lengths, columns=5, starts=None, chi=None):
    """lengths: the segments' iLength. Each segment's knots are waypoint offsets inside it, 0 .. length - 1 (all 23,120
    blocks of 80 FM3 layouts; written as 0 and 100 at first, the AI took 300 ms a frame and the game hung, 2026-12-17)."""
    nseg = len(lengths)
    out = [('trackName', 'char', len(name), name.encode('latin1'), 1),
           ('m_iLastWrittenSegment', 'int32', 1, [nseg - 1]), ('m_iLastWrittenColumn', 'int32', 1, [columns - 1]),
           ('m_iColumns', 'int32', 1, [columns])]
    # (2026-12-17) the alternative lines' offsets all 0 (FM3's column 5 always is; columns 1-4 spread about +-0.8 half
    # widths). Tried on PGR3 Tokyo against the AI cars' NaN deaths (IMPORT-INGAME.md): fixed offsets +-0.2 / +-0.4 from
    # the optimal line: no NaN in that run but cars stuck and reset; lines placed at -0.6 / -0.3 / +0.3 / +0.6 across
    # the road: NaN again and the cars far off the line (chi median up to 1.8): the floats' meaning is not that. Zeros
    # keep the cars on the optimal line.
    for c in range(1, columns + 1):
        out.append(('line_int_%d' % c, 'int32', 1, np.concatenate([[2, 0, max(1, int(L) - 1)] for L in lengths])))
        out.append(('line_float_%d' % c, 'float', 1, np.zeros(4 * nseg)))
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--col', required=True)
    ap.add_argument('--rough', required=True, help='a JSON lap, "auto" (auto_lap: the largest loop of a circuit) or "outer" (outer_lap: a street '
                    'network\'s outer loop)')
    ap.add_argument('--start', help='x,z (game): the start / finish line nearest this point (with --rough auto)')
    ap.add_argument('--reverse', action='store_true', help='with --rough auto: the other way round')
    ap.add_argument('--turn', choices=['left', 'right'], help='with --rough auto: the direction whose turns are mostly '
                    'this way (an oval run anticlockwise: left)')
    ap.add_argument('--out', required=True, help='<dir>/<base>: writes <base>.geo / .seg / .irt')
    ap.add_argument('--crc-from')
    ap.add_argument('--no-centre', action='store_true', help='keep --rough as the centre (a game\'s own route line): '
                    'only widths, walls, kerbs and heights measured')
    ap.add_argument('--check')
    a = ap.parse_args()
    P, S = fm3_col.triangles(fm3_col.read(a.col))
    rough = None if a.rough == 'auto' else 'outer' if a.rough == 'outer' else json.load(open(a.rough))
    crc = fm3_mlp.as_dict(fm3_mlp.read(a.crc_from))['iCRC'] if a.crc_from else None
    start = [float(x) for x in a.start.split(',')] if a.start else None
    geo, seg, info = generate(P, S, rough, crc, start=start, reverse=a.reverse, turn=a.turn, centre=not a.no_centre)
    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    json.dump(np.round(info['C'], 2).tolist(), open(a.out + '_lap.json', 'w', newline='\n'))
    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    base = os.path.basename(a.out)
    fm3_mlp.write(a.out + '.geo', geo)
    fm3_mlp.write(a.out + '.seg', seg)
    sd_ = fm3_mlp.as_dict(seg)
    fm3_mlp.write(a.out + '.irt', irt_fields(base, sd_['iLength'], starts=sd_['iStart'], chi=info['chi']))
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
