"""pgr4_track.py: a PGR4 city (Xbox 360) -> glTF for our Godot viewer: out/imports/world/pgr4_<city>.gltf (+ .bin, _tex/).

    python tools/pgr4_track.py [--city Macau] [--weather sunny] [--areas <disc>\\Game\\Areas] [--no-instances]
                               [--no-textures] [--out out/world]

Inputs (read only): <City>_<weather>.pak (STRM, SCNE) and <City>_<weather>.stream2. Formats: PGR4-IMPORT.md.
  - every mesh item of the .stream2 (pgr4_scne.items; blobs are XMem LZX, pgr4_lzx) is a STRM resource;
  - position = raw s16 xyz * f0[4] + f0[1:4] (f0 = the item's first 7 floats), UV0 = raw * f0[0] + f0[5:7];
  - the scene graph (pgr3_scne.parse(..., 'pgr4'): PGR3's SCNE reader with PGR4's few extra fields) gives the draws:
    each world draw item names its mesh resource, the strip index range it covers and its material (table, record);
    template instance nodes place a model (props in local space, 4x4 row-vector matrix) whose parts carry their own
    materials;
  - the material's first texture ref (slot, set resource) is the diffuse; layered materials (tables of references)
    use their first layer's (pgr3_scne.texrefs);
  - glTF = game with z negated (PGR4, as PGR3, is left-handed); triangles are turned to agree with the vertex normals.
Meshes are merged per 200 m tile, one primitive per material."""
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
import pgr3_scne  # noqa: E402
import pgr3_stream2  # noqa: E402
import pgr4_tex  # noqa: E402
from fm2_gltf import Gltf, vertex_normals  # noqa: E402
from pgr4_scne import decode, read_item, strip_to_list  # noqa: E402

DISC = r'G:\racing games\PGR4\PGR4\game\Game\Areas'
FRAME = os.path.dirname(HERE)
ITEM_RE = re.compile(rb'\x00\x08\x00[\x05\x06]\x00\x00\x00[\x01-\x08]....\x00\x00\x00[\x01-\x10]\x00[\x07\x09]\x00\x01\x00\x00',
                     re.S)
TILE = 200.0
MAX_SURF = 256  # (RenderingServer MAX_MESH_SURFACES: a glTF mesh is split into nodes of at most this many primitives)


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


def load_city(areas, city, weather, with_instances=True, with_scene=False):
    """[(P game coords, N, UV0, T, material (table, record) or None)] of every world draw and placed template part;
    and the scene .pak's chunks (and the parsed scene, with_scene)."""
    t0 = time.time()
    base = os.path.join(areas, '%s_%s' % (city, weather))
    ch, lst, _ = pgr3_pak.chunks(base + '.pak')
    ver = {c[0]: c[1] for c in lst}
    zones, res = pgr3_stream2.read_strm(ch['STRM'])
    items = scan_items(base + '.stream2', zones)
    at_res = {}
    for r, recs in enumerate(res):
        for (z, off, st, sz) in recs:
            if zones[z] + off in items:
                at_res[r] = items[zones[z] + off]
    print('%d mesh items, %d mesh resources (%.1f s)' % (len(items), len(at_res), time.time() - t0))
    scene = pgr3_scne.parse(ch['SCNE'], ver['SCNE'], 'pgr4')
    assert scene['end'] == len(ch['SCNE']), 'SCNE parse ended at %#x of %#x' % (scene['end'], len(ch['SCNE']))
    cache = {}

    def mesh(r):
        if r not in cache:
            it = at_res[r]
            v = decode(it)
            f = it['streams'][0][2]
            P = v['pos'] * f[4] + np.array(f[1:4]) if 'pos' in v else v['pos9']
            uv = v.get('uv0')
            if uv is not None and 'pos' in v:
                uv = uv * f[0] + np.array(f[5:7])
            cache[r] = (P, v.get('nrm'), uv, it['ib'])
        return cache[r]

    def part(r, lo, n):
        """(P, N, uv, T) of strip indices [lo, lo + n) of mesh r, only the vertices it uses."""
        P, N, uv, ib = mesh(r)
        T = strip_to_list(ib, lo, n)
        if not len(T) or T.max() >= len(P):
            return None
        used = np.unique(T)
        remap = np.zeros(len(P), np.int64)
        remap[used] = np.arange(len(used))
        P, T = P[used], remap[T]
        N = vertex_normals(P, T) if N is None else N[used]
        return P, N, None if uv is None else uv[used], T

    draws = []  # (P world game coords, N, uv, T, material)
    for x in pgr3_scne.draws(scene):
        if not x['ids'] or x['ids'][0] not in at_res:
            continue
        q = part(x['ids'][0], x['start'], x['count'])
        if q is not None:
            draws.append(q + (tuple(x['mat']),))
    nworld = len(draws)
    bad = nomodel = 0
    ninst = 0
    for mi, M, bb in (pgr3_scne.instances(scene) if with_instances else []):
        model = scene['models'][mi] if mi < len(scene['models']) else None
        r, parts = pgr3_scne.model_parts(model) if model else (None, [])
        if r not in at_res:
            nomodel += 1
            continue
        P = mesh(r)[0]
        W = np.c_[P, np.ones(len(P))] @ M
        if (W[:, :3].min(0) < bb[:3] - 0.1).any() or (W[:, :3].max(0) > bb[3:] + 0.1).any():
            bad += 1  # (the instance's box must hold the placed mesh)
            continue
        ninst += 1
        Ninv = np.linalg.inv(M[:3, :3]).T  # (row vectors: n' = n R^-T)
        for lo, n, mref in parts:
            q = part(r, lo, n)
            if q is None:
                continue
            P, N, uv, T = q
            W = (np.c_[P, np.ones(len(P))] @ M)[:, :3]
            NW = N @ Ninv
            NW /= np.maximum(np.linalg.norm(NW, axis=1, keepdims=True), 1e-9)
            draws.append((W, NW, uv, T, tuple(mref)))
    print('%d world draws + %d template parts of %d instances (%d outside their box, %d without a model / mesh) '
          '(%.1f s)' % (nworld, len(draws) - nworld, ninst, bad, nomodel, time.time() - t0))
    if with_scene:
        return draws, ch, scene, (base, zones, res)
    return draws, ch


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--areas', default=DISC)
    ap.add_argument('--city', default='Macau')
    ap.add_argument('--weather', default='sunny')
    ap.add_argument('--out', default=os.path.join(FRAME, 'out', 'imports', 'world'))
    ap.add_argument('--no-instances', action='store_true')
    ap.add_argument('--no-textures', action='store_true')
    ap.add_argument('--maxtex', type=int, default=1024, help='largest texture side written (px)')
    a = ap.parse_args()
    t0 = time.time()
    draws, ch, scene, (base, zones, res) = load_city(a.areas, a.city, a.weather, not a.no_instances, True)
    os.makedirs(a.out, exist_ok=True)
    name = 'pgr4_%s' % a.city.lower()
    texdir = os.path.join(a.out, name + '_tex')
    os.makedirs(texdir, exist_ok=True)
    g = Gltf()
    g.j['asset']['generator'] = 'frame-ir pgr4_track'
    grey = g.material('pgr4_grey', (0.6, 0.6, 0.58, 1), double=True)
    f = open(base + '.stream2', 'rb')
    m = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
    tex_cache, mat_ids = {}, {}

    def texture(slot, tset):
        if (slot, tset) not in tex_cache:
            tex_cache[(slot, tset)] = None
            t = pgr4_tex.best_slot(m, res[tset], zones, slot) if 0 < tset < len(res) else None
            img = pgr4_tex.image(t)
            if img is not None:
                fn = 'r%05d_%d.png' % (tset, slot)
                alpha = (img[:, :, 3] < 128).mean() > 0.01
                if not alpha:
                    img = img.copy()
                    img[:, :, 3] = 255
                pgr4_tex.save_png(img, os.path.join(texdir, fn), a.maxtex)
                tex_cache[(slot, tset)] = (g.image(fn, os.path.basename(texdir) + '/' + fn), alpha)
        return tex_cache[(slot, tset)]

    textured = set()

    def material_of(mref):
        if a.no_textures or mref is None:
            return grey
        if mref not in mat_ids:
            sh = pgr3_scne.shader_of(scene, mref)
            refs = pgr3_scne.texrefs(scene, mref)
            tc = texture(*refs[0]) if refs else None
            ex = {'pgr_shader': sh}
            if tc is not None:
                mat_ids[mref] = g.material('pgr4_t%d_m%04d' % mref, texture=tc[0], alpha='MASK' if tc[1] else None,
                                           double=True, extras=ex)
                textured.add(mat_ids[mref])
            elif sh is None:
                mat_ids[mref] = grey
            else:
                # (no texture of its own: its own material, so the draws keep their identity; colour from the record
                # when it has one, else the old grey)
                col = pgr3_scne.colour_of(scene, mref)
                mat_ids[mref] = g.material('pgr4_t%d_m%04d' % mref, (0.6, 0.6, 0.58, 1) if col is None else
                                           (col[0], col[1], col[2], 1), double=True, extras=ex)
        return mat_ids[mref]

    tiles = collections.defaultdict(lambda: collections.defaultdict(list))
    ntex = ntri = 0
    why = collections.Counter()  # (untextured triangles by reason, 2026-12-17)
    notex = collections.Counter()  # (the materials behind them: printed below)
    for P, N, uv, T, mref in draws:
        mat = material_of(mref)
        if mat in textured and uv is None:
            mat = grey
            why['textured material, no UV decoded'] += len(T)
        elif mat not in textured:
            why['no texture' if mref is not None else 'no material'] += len(T)
            notex[mref] += len(T)
        c = P.mean(0)
        tiles[(int(c[0] // TILE), int(c[2] // TILE))][mat].append((P, N, uv, T))
        ntri += len(T)
        ntex += len(T) if mat in textured else 0
    # water: the 0x139 shader's materials and what lies flat on them (pgr3_scne.water_materials); the viewer draws
    # materials with extras fm3_water and a normal map with its sea shader (the wave map is generated: the cities'
    # water names no texture)
    flat_parts = collections.defaultdict(list)
    for bymat in tiles.values():
        for mat, parts in bymat.items():
            flat_parts[mat] += [(q[0], q[3]) for q in parts]
    water = pgr3_scne.water_materials(flat_parts, {mm for mm in set(mat_ids.values()) if mm != grey and
                                                   g.j['materials'][mm].get('extras', {}).get('pgr_shader') ==
                                                   pgr3_scne.WATER_SHADER})
    if water:
        pgr4_tex.wave_normal(os.path.join(texdir, 'water_normal.png'))
        wn = g.image('water_normal.png', os.path.basename(texdir) + '/water_normal.png')
        for mm in sorted(water):
            g.j['materials'][mm]['normalTexture'] = {'index': wn}
            g.j['materials'][mm]['extras'] = dict(g.j['materials'][mm].get('extras', {}), fm3_water=True)
        print('water: %d materials (%s)' % (len(water), ', '.join(g.j['materials'][mm]['name'] for mm in sorted(water))))
    lo = np.full(3, 1e9)
    hi = -lo
    for (tx, tz), bymat in sorted(tiles.items()):
        prims = []
        for mat, parts in sorted(bymat.items()):
            Ps, Ns, UVs, Ts = [], [], [], []
            n = 0
            for P, N, uv, T in parts:
                P = P * np.array([1, 1, -1])
                N = N * np.array([1, 1, -1])
                T = orient(P, T[:, [0, 2, 1]], N)
                Ps.append(P)
                Ns.append(N)
                UVs.append(uv)
                Ts.append(T + n)
                n += len(P)
            P = np.concatenate(Ps)
            lo = np.minimum(lo, P.min(0))
            hi = np.maximum(hi, P.max(0))
            UV = np.concatenate(UVs).astype(np.float32) if mat in textured else None
            prims.append((P.astype(np.float32), np.concatenate(Ns).astype(np.float32), UV, np.concatenate(Ts), mat))
        for k in range(0, len(prims), MAX_SURF):  # (Godot meshes hold at most 256 surfaces: the rest were dropped)
            g.mesh('tile_%d_%d' % (tx, tz) + ('_%d' % (k // MAX_SURF) if k else ''), prims[k:k + MAX_SURF])
    m.close()
    f.close()
    out = os.path.join(a.out, name + '.gltf')
    g.save(out)
    print('untextured triangles by reason:', dict(why))
    for mref, n in notex.most_common(6):
        print('  untextured material %s: %d triangles, shader %s, texture refs %s' % (
            mref, n, pgr3_scne.shader_of(scene, mref) if mref else None, pgr3_scne.texrefs(scene, mref) if mref else None))
    print('wrote %s: %d draws, %d tile meshes, %d triangles (%d textured, %.1f %%), %d materials (%d textured), '
          '%d textures; bounds %s .. %s (%.1f s)' % (
              out, len(draws), len(tiles), ntri, ntex, 100.0 * ntex / max(ntri, 1), len(mat_ids),
              sum(1 for v in mat_ids.values() if v in textured), sum(1 for v in tex_cache.values() if v), lo.round(1),
              hi.round(1), time.time() - t0))


if __name__ == '__main__':
    main()
