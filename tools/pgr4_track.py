"""pgr4_track.py: a PGR4 city (Xbox 360) -> glTF for our Godot viewer: out/imports/world/pgr4_<city>.gltf (+ .bin, _tex/).

    python tools/pgr4_track.py [--city Macau] [--weather sunny] [--areas <disc>\\Game\\Areas] [--no-instances]
                               [--no-textures] [--out out/world]

Inputs (read only): <City>_<weather>.pak (STRM, SCNE) and <City>_<weather>.stream2. Formats: PGR4-IMPORT.md.
  - every mesh item of the .stream2 (pgr4_scne.items; blobs are XMem LZX, pgr4_lzx) is a STRM resource;
  - position = raw s16 xyz * f0[4] + f0[1:4] (f0 = the item's first 7 floats), UV0 = raw * f0[0] + f0[5:7];
  - resources 1..N are templates (props in local space), placed by SCNE's instance records (u16 template t ->
    resource t + 1, a 4x4 row-vector matrix); all others are already in world space;
  - glTF = game with z negated (PGR4, as PGR3, is left-handed); triangles are turned to agree with the vertex normals.
Meshes are merged per material per 200 m tile."""
import argparse
import bisect
import collections
import mmap
import os
import re
import struct
import sys
import time

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import pgr3_pak  # noqa: E402
import pgr3_stream2  # noqa: E402
from fm2_gltf import Gltf, vertex_normals  # noqa: E402
from pgr4_scne import decode, read_item, strip_to_list  # noqa: E402

DISC = r'G:\racing games\PGR4\PGR4\game\Game\Areas'
FRAME = os.path.dirname(HERE)
ITEM_RE = re.compile(rb'\x00\x08\x00[\x05\x06]\x00\x00\x00[\x01-\x08]....\x00\x00\x00[\x01-\x10]\x00[\x07\x09]\x00\x01\x00\x00',
                     re.S)
TILE = 200.0


def scan_items(path, zones):
    """{file offset: item} of every mesh item of a .stream2."""
    out = {}
    with open(path, 'rb') as f:
        m = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
        for mt in ITEM_RE.finditer(m):
            o = mt.start()
            try:
                it = read_item(m, o)
            except Exception:
                continue
            it['streams'] = [(e, bytes(v), fl) for e, v, fl in it['streams']]
            it['tail'] = bytes(it['tail'])
            it['zone'] = bisect.bisect_right(zones, o) - 1
            out[o] = it
        m.close()
    return out


def mesh_of(it):
    """(P game coords, N, UV0, T) of an item, in the item's own space (world for world meshes)."""
    v = decode(it)
    f = it['streams'][0][2]
    if 'pos' in v:
        P = v['pos'] * f[4] + np.array(f[1:4])
    else:
        P = v['pos9']
    T = strip_to_list(it['ib'])
    N = v.get('nrm')
    uv = v.get('uv0')
    if uv is not None and 'pos' in v:
        uv = uv * f[0] + np.array(f[5:7])
    return P, N, uv, T, v.get('col')


def instances(d, mesh_res):
    """SCNE instance records: [(resource, M 4x4 row vectors, bbox)]. u16 template t = the t-th mesh resource (in
    resource order: the template meshes come first; resource t + 1 as in PGR3 only up to the first non-mesh one). Found by their matrix (last column 0,0,0,1, an
    orthogonal 3x3 times a scale), preceded by f32 bbox[6], f32 radius, u16 template, u32 0."""
    out = []
    for al in range(4):
        n = (len(d) - al) // 4
        a = np.frombuffer(d[al:al + 4 * n], '>f4')
        with np.errstate(all='ignore'):
            i = np.arange(9, n - 16)
            m = (a[i + 3] == 0) & (a[i + 7] == 0) & (a[i + 11] == 0) & (a[i + 15] == 1)
        for k in np.flatnonzero(m):
            k = int(i[k])
            h = al + 4 * k
            if d[h - 4:h] != b'\0\0\0\0':
                continue
            M = a[k:k + 16].astype(np.float64).reshape(4, 4)
            R = M[:3, :3]
            s = np.cbrt(abs(np.linalg.det(R)))
            if not np.isfinite(M).all() or s < 1e-4 or not np.allclose(R @ R.T, np.eye(3) * s * s, atol=1e-2 * s * s):
                continue
            t, = struct.unpack_from('>H', d, h - 6)
            bb = np.array(struct.unpack_from('>6f', d, h - 34))
            if t < len(mesh_res):
                out.append((mesh_res[t], M, bb))
    return out


def orient(P, T, N):
    """Turn triangles whose face normal disagrees with the mean of their vertex normals."""
    if N is None or not len(T):
        return T
    fn = np.cross(P[T[:, 1]] - P[T[:, 0]], P[T[:, 2]] - P[T[:, 0]])
    vn = N[T[:, 0]] + N[T[:, 1]] + N[T[:, 2]]
    flip = (fn * vn).sum(1) < 0
    T = T.copy()
    T[flip] = T[flip][:, [0, 2, 1]]
    return T


def load_city(areas, city, weather, with_instances=True):
    """[(P game coords, N, UV0, T, resource)] of every world mesh and placed template; and the scene .pak's chunks."""
    t0 = time.time()
    base = os.path.join(areas, '%s_%s' % (city, weather))
    ch, _, _ = pgr3_pak.chunks(base + '.pak')
    zones, res = pgr3_stream2.read_strm(ch['STRM'])
    items = scan_items(base + '.stream2', zones)
    at_res = {}
    for r, recs in enumerate(res):
        for (z, off, st, sz) in recs:
            if zones[z] + off in items:
                at_res[r] = items[zones[z] + off]
    print('%d mesh items, %d mesh resources (%.1f s)' % (len(items), len(at_res), time.time() - t0))

    inst = [] if not with_instances else instances(ch['SCNE'], sorted(at_res))
    templ = set(r for r, M, bb in inst)
    # (a template must lie in its record's box; the few that do not are dropped)
    cache = {}

    def mesh(r):
        if r not in cache:
            P, N, uv, T, col = mesh_of(at_res[r])
            if N is None:
                N = vertex_normals(P, T)
            cache[r] = (P, N, uv, T)
        return cache[r]

    draws = []  # (P world game coords, N, uv, T, key)
    for r, it in sorted(at_res.items()):
        if r in templ:
            continue
        P, N, uv, T = mesh(r)
        if len(T):
            draws.append((P, N, uv, T, r))
    nworld = len(draws)
    bad = 0
    for r, M, bb in inst:
        if r not in at_res:
            bad += 1
            continue
        P, N, uv, T = mesh(r)
        W = np.c_[P, np.ones(len(P))] @ M
        W = W[:, :3]
        if (W.min(0) < bb[:3] - 0.1).any() or (W.max(0) > bb[3:] + 0.1).any():
            bad += 1
            continue
        NW = N @ np.linalg.inv(M[:3, :3]).T  # (row vectors: n' = n R^-T)
        NW /= np.maximum(np.linalg.norm(NW, axis=1, keepdims=True), 1e-9)
        if len(T):
            draws.append((W, NW, uv, T, r))
    print('%d world meshes + %d template instances (%d records dropped) (%.1f s)' % (
        nworld, len(draws) - nworld, bad, time.time() - t0))
    return draws, ch


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--areas', default=DISC)
    ap.add_argument('--city', default='Macau')
    ap.add_argument('--weather', default='sunny')
    ap.add_argument('--out', default=os.path.join(FRAME, 'out', 'imports', 'world'))
    ap.add_argument('--no-instances', action='store_true')
    ap.add_argument('--no-textures', action='store_true')
    a = ap.parse_args()
    t0 = time.time()
    draws, ch = load_city(a.areas, a.city, a.weather, not a.no_instances)
    g = Gltf()
    g.j['asset']['generator'] = 'frame-ir pgr4_track'
    grey = g.material('pgr4_grey', (0.6, 0.6, 0.58, 1), double=True)
    tiles = collections.defaultdict(list)
    for P, N, uv, T, r in draws:
        c = P.mean(0)
        tiles[(int(c[0] // TILE), int(c[2] // TILE), grey)].append((P, N, uv, T))
    ntri = 0
    lo = np.full(3, 1e9)
    hi = -lo
    for (tx, tz, mat), parts in sorted(tiles.items()):
        Ps, Ns, Ts = [], [], []
        n = 0
        for P, N, uv, T in parts:
            P = P * np.array([1, 1, -1])
            N = N * np.array([1, 1, -1])
            T = orient(P, T[:, [0, 2, 1]], N)
            Ps.append(P)
            Ns.append(N)
            Ts.append(T + n)
            n += len(P)
        P = np.concatenate(Ps)
        lo = np.minimum(lo, P.min(0))
        hi = np.maximum(hi, P.max(0))
        T = np.concatenate(Ts)
        ntri += len(T)
        g.mesh('tile_%d_%d_m%d' % (tx, tz, mat), [(P, np.concatenate(Ns).astype(np.float32), None, T, mat)])
    os.makedirs(a.out, exist_ok=True)
    out = os.path.join(a.out, 'pgr4_%s.gltf' % a.city.lower())
    g.save(out)
    print('wrote %s: %d draws, %d glTF meshes, %d triangles; bounds %s .. %s (%.1f s)' % (
        out, len(draws), len(tiles), ntri, lo.round(1), hi.round(1), time.time() - t0))


if __name__ == '__main__':
    main()
