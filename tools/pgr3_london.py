"""pgr3_london.py: PGR3 London (or any city) from the game's files -> out/imports/world/pgr3_<city>.gltf (+ .bin, _tex/*.png).

    python tools/pgr3_london.py [--areas <disc>\\Game\\Areas] [--city London] [--weather sunny] [--out <gltf>]

Geometry: every mesh item of <city>_<weather>.stream2 (pgr3_stream2), triangle strips, positions = offset + s16 x
scale. Resources 1..~2600 are templates (props at y -50 round the origin): placed by the SCNE instance records
(pgr3_scne.template_instances); all other meshes are already in world space. glTF = game with z negated.
Materials: the diffuse texture of the material named by the draw leaf (few found, PGR3-IMPORT.md); others flat grey."""
import argparse
import collections
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fm2_gltf  # noqa: E402
import fm3_tex  # noqa: E402
import pgr3_pak  # noqa: E402
import pgr3_scne  # noqa: E402
import pgr3_stream2 as s2  # noqa: E402

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TEMPLATE_MAX = 2600  # resources below this are templates (London: 2,596 meshes, 2,227 of them at y -50 by the origin)
TILE = 200.0


def strip_tris(ib):
    """Triangle strip (0xFFFF = restart, in cars) -> triangles; degenerate ones dropped."""
    if (ib == 0xFFFF).any():
        cut = np.flatnonzero(ib == 0xFFFF)
        parts = np.split(ib, cut)
        ts = [strip_tris(p[1:] if k else p) for k, p in enumerate(parts)]
        ts = [t for t in ts if len(t)]
        return np.concatenate(ts) if ts else np.zeros((0, 3), np.int64)
    i = np.arange(len(ib) - 2)
    a, b, c = ib[i], ib[i + 1], ib[i + 2]
    odd = (i % 2) == 1
    t = np.stack([np.where(odd, b, a), np.where(odd, a, b), c], 1)
    keep = (t[:, 0] != t[:, 1]) & (t[:, 1] != t[:, 2]) & (t[:, 0] != t[:, 2])
    return t[keep]


SIZES = {7: 8, 22: 4, 6: 4, 4: 4, 24: 4, 1: 4, 8: 8}


def attrib(m, usage, index=0):
    """Byte offset of an element in VB0, or None."""
    off = 0
    for typ, use, idx in m['elems']:
        if use == usage and idx == index:
            return off, typ
        off += SIZES[typ]
    return None


def normals(m):
    a = attrib(m, 2, 0)
    if a is None or a[1] != 22:
        return None
    w = np.frombuffer(m['vb0'], np.uint8).reshape(m['nv'], -1)[:, a[0]:a[0] + 4].copy().view('>u4').ravel()
    w = w.astype(np.int64)

    def s10(v):
        v = v & 0x3ff
        return np.where(v >= 512, v - 1024, v) / 511.0
    n = np.stack([s10(w), s10(w >> 10), s10(w >> 20)], 1)
    return n / np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-9)


def uv0(m):
    """TEXCOORD0 (type 6 = s16 x2): raw x f0[0] + (f0[5], f0[6])."""
    a = attrib(m, 3, 0)
    if a is None:
        return None
    r = np.frombuffer(m['vb0'], np.uint8).reshape(m['nv'], -1)[:, a[0]:a[0] + 4].copy().view('>i2')
    return r.astype(np.float64) * m['f0'][0] + np.array(m['f0'][5:7])


def orient(P, T, N):
    """Flip the triangles whose face normal disagrees with their vertices' normals (strips of PGR3 do not keep one
    winding: 56/44 % against the decoded normals)."""
    if N is None or len(T) == 0:
        return T
    fn = np.cross(P[T[:, 1]] - P[T[:, 0]], P[T[:, 2]] - P[T[:, 0]])
    flip = (fn * N[T].sum(1)).sum(1) < 0
    T = T.copy()
    T[flip] = T[flip][:, [0, 2, 1]]
    return T


def save_png(img, path, maxsize=1024):
    from PIL import Image
    im = Image.fromarray(img)
    if max(im.size) > maxsize:
        s = maxsize / max(im.size)
        im = im.resize((max(1, int(im.size[0] * s)), max(1, int(im.size[1] * s))), Image.LANCZOS)
    alpha = np.asarray(im)[:, :, 3]
    if (alpha < 128).mean() > 0.01:
        im.save(path)
        return True
    im.convert('RGB').save(path)
    return False


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--areas', default=r'G:\claude code projects\PGR3ReGPU\game\disc\Game\Areas')
    ap.add_argument('--city', default='London')
    ap.add_argument('--weather', default='sunny')
    ap.add_argument('--out', default=None)
    ap.add_argument('--no-templates', action='store_true')
    a = ap.parse_args()
    name = 'pgr3_' + a.city.lower()
    out = a.out or os.path.join(REPO, 'out', 'imports', 'world', name + '.gltf')
    texdir = os.path.splitext(out)[0] + '_tex'
    os.makedirs(texdir, exist_ok=True)
    base = os.path.join(a.areas, '%s_%s' % (a.city, a.weather))
    ch, _, _ = pgr3_pak.chunks(base + '.pak')
    scne, strm = ch['SCNE'], ch['STRM']
    with open(base + '.stream2', 'rb') as f:
        d = f.read()
    zones, res = s2.read_strm(strm)
    loc = {}
    for i, r in enumerate(res):
        for z, off, size, size2 in r:
            if size > 0x14:
                loc[zones[z] + off] = i
    meshes = {}
    for m in s2.meshes(d):
        if m['at'] in loc:
            meshes[loc[m['at']]] = m
    print('%d meshes (%d vertices, %d strip indices)' % (len(meshes), sum(m['nv'] for m in meshes.values()),
                                                       sum(len(m['ib']) for m in meshes.values())))
    mats = pgr3_scne.materials(scne)
    leaf = pgr3_scne.leaf_materials(scne, lambda r: r in meshes and r >= TEMPLATE_MAX, len(mats))
    inst = [] if a.no_templates else pgr3_scne.template_instances(scne, lambda r: r in meshes and r < TEMPLATE_MAX)
    print('%d materials, %d meshes with a named material, %d template instances' % (len(mats), len(leaf), len(inst)))

    g = fm2_gltf.Gltf()
    g.j['asset']['generator'] = 'frame-ir pgr3 import'
    grey = g.material('pgr3_grey', (0.62, 0.62, 0.6, 1), double=True)
    mat_ids = {}
    tex_cache = {}

    def material_of(mi):
        if mi in mat_ids:
            return mat_ids[mi]
        texres = [t for t, slot in mats[mi]['tex'] if slot == 0] or [mats[mi]['tex'][0][0]]
        tr = texres[0]
        if tr not in tex_cache:
            tex_cache[tr] = None
            ts = s2.texture_sets(d, res[tr], zones) if tr < len(res) else None
            if ts and ts[0]['data'] is not None and ts[0]['fmt'] in s2.TEX_FMT:
                t = ts[0]
                img = fm3_tex.decode(t['data'], t['w'], t['h'], s2.TEX_FMT[t['fmt']], 1)
                if img is not None:
                    fn = 'r%05d.png' % tr
                    alpha = save_png(img, os.path.join(texdir, fn))
                    tex_cache[tr] = (g.image(fn, os.path.basename(texdir) + '/' + fn), alpha)
        tc = tex_cache[tr]
        if tc is None:
            mat_ids[mi] = grey
        else:
            mat_ids[mi] = g.material('pgr3_m%04d' % mi, texture=tc[0], alpha='MASK' if tc[1] else None, double=True)
        return mat_ids[mi]

    groups = collections.defaultdict(list)
    ntri = 0
    placed = 0

    def add(m, M=None, mat=grey):
        nonlocal ntri, placed
        P = s2.positions(m)
        N = normals(m)
        if M is not None:
            P = P @ M[:3, :3] + M[3, :3]
            if N is not None:
                N = N @ M[:3, :3]
                N /= np.maximum(np.linalg.norm(N, axis=1, keepdims=True), 1e-9)
        T = strip_tris(m['ib'])
        if len(T) == 0 or T.max() >= len(P) or np.abs(P).max() > 5000:
            return
        T = orient(P, T, N)
        UV = uv0(m) if mat != grey else None
        c = P.mean(0)
        groups[(int(c[0] // TILE), int(c[2] // TILE), mat)].append((P, N, UV, T))
        ntri += len(T)
        placed += 1

    for r, m in sorted(meshes.items()):
        if r < TEMPLATE_MAX:
            continue
        add(m, None, material_of(leaf[r]) if r in leaf else grey)
    bad = 0
    for r, M, bb in inst:
        P = s2.positions(meshes[r]) @ M[:3, :3] + M[3, :3]
        if (P.min(0) < bb[:3] - 0.1).any() or (P.max(0) > bb[3:] + 0.1).any():
            bad += 1  # (the instance's box must hold the placed mesh: 94 % do, with ~2 m to spare)
            continue
        add(meshes[r], M)
    print('%d template instances placed, %d rejected' % (len(inst) - bad, bad))
    nmesh = 0
    for (tx, tz, mat), lst in sorted(groups.items()):
        Ps, Ns, UVs, Ts, o = [], [], [], [], 0
        hasN = all(x[1] is not None for x in lst)
        hasUV = all(x[2] is not None for x in lst)
        for P, N, UV, T in lst:
            Ps.append(P)
            Ns.append(N)
            UVs.append(UV)
            Ts.append(T + o)
            o += len(P)
        P = np.concatenate(Ps).astype(np.float32)
        T = np.concatenate(Ts)
        N = np.concatenate(Ns).astype(np.float32) if hasN else fm2_gltf.vertex_normals(P, T)
        P[:, 2] *= -1
        N[:, 2] *= -1
        T = T[:, [0, 2, 1]]  # (z negated: keep the fronts)
        UV = np.concatenate(UVs).astype(np.float32) if hasUV else None
        g.mesh('tile_%d_%d_m%d' % (tx, tz, mat), [(P, N, UV, T, mat)])
        nmesh += 1
    g.save(out)
    allP = None
    print('wrote %s: %d draws, %d glTF meshes, %d triangles, %d textured materials' % (
        out, placed, nmesh, ntri, sum(1 for v in mat_ids.values() if v != grey)))


if __name__ == '__main__':
    main()
