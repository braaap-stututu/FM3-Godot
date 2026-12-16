"""pgr3_london.py: PGR3 London (or any city) from the game's files -> out/imports/world/pgr3_<city>.gltf (+ .bin, _tex/*.png).

    python tools/pgr3_london.py [--areas <disc>\\Game\\Areas] [--city London] [--weather sunny] [--out <gltf>]

Geometry: every mesh item of <city>_<weather>.stream2 (pgr3_stream2), triangle strips, positions = offset + s16 x
scale. The scene graph (pgr3_scne.parse, the game's SCNE reader) gives the draws: each world draw item names its mesh,
the strip index range it covers and its material; template instance nodes place a model (props at y -50 round the
origin), whose parts carry their own materials. glTF = game with z negated.
Materials: the material's first texture ref (slot, set) = the diffuse (refs 2 / 3 are the normal map and a second map,
mostly the default set); alpha-tested when the decoded texture has cut-out alpha (> 1 % of texels under 128)."""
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
import pgr4_tex  # noqa: E402

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TEMPLATE_MAX = 2600  # resources below this are templates (London: 2,596 meshes, 2,227 of them at y -50 by the origin)
TILE = 200.0
MAX_SURF = 256  # (RenderingServer MAX_MESH_SURFACES: a glTF mesh is split into nodes of at most this many primitives)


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
    ap.add_argument('--maxtex', type=int, default=1024, help='largest texture side written (px)')
    a = ap.parse_args()
    name = 'pgr3_' + a.city.lower()
    out = a.out or os.path.join(REPO, 'out', 'imports', 'world', name + '.gltf')
    texdir = os.path.splitext(out)[0] + '_tex'
    os.makedirs(texdir, exist_ok=True)
    for f in os.listdir(texdir):
        if f.endswith('.png'):
            os.remove(os.path.join(texdir, f))
    base = os.path.join(a.areas, '%s_%s' % (a.city, a.weather))
    ch, lst, _ = pgr3_pak.chunks(base + '.pak')
    ver = {c[0]: c[1] for c in lst}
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
    scene = pgr3_scne.parse(scne, ver['SCNE'])
    assert scene['end'] == len(scne), 'SCNE parse ended at %#x of %#x' % (scene['end'], len(scne))
    draws = [x for x in pgr3_scne.draws(scene) if x['ids'] and x['ids'][0] in meshes and x['ids'][0] >= TEMPLATE_MAX]
    inst = [] if a.no_templates else pgr3_scne.instances(scene)
    print('SCNE: %d nodes, %d world draws, %d models, %d template instances' % (
        len(scene['nodes']), len(draws), len(scene['models']), len(inst)))

    g = fm2_gltf.Gltf()
    g.j['asset']['generator'] = 'frame-ir pgr3 import'
    grey = g.material('pgr3_grey', (0.62, 0.62, 0.6, 1), double=True)
    mat_ids = {}
    tex_cache = {}
    set_cache = {}

    def texture(slot, tset):
        key = (slot, tset)
        if key not in tex_cache:
            tex_cache[key] = None
            if tset not in set_cache:
                set_cache[tset] = s2.texture_sets(d, res[tset], zones) if 0 < tset < len(res) else None
            ts = set_cache[tset]
            if ts and slot < len(ts) and ts[slot]['data'] is not None and ts[slot]['fmt'] in s2.TEX_FMT:
                t = ts[slot]
                img = fm3_tex.decode(t['data'], t['w'], t['h'], s2.TEX_FMT[t['fmt']], 1)
                if img is not None:
                    fn = 'r%05d_%d.png' % (tset, slot)
                    alpha = save_png(img, os.path.join(texdir, fn), a.maxtex)
                    tex_cache[key] = (g.image(fn, os.path.basename(texdir) + '/' + fn), alpha)
        return tex_cache[key]

    textured = set()

    def material_of(mref):
        mref = tuple(mref)
        if mref not in mat_ids:
            sh = pgr3_scne.shader_of(scene, mref)
            refs = pgr3_scne.texrefs(scene, mref)
            tc = texture(*refs[0]) if refs else None
            ex = {'pgr_shader': sh}
            if tc is not None:
                mat_ids[mref] = g.material('pgr3_t%d_m%04d' % mref, texture=tc[0], alpha='MASK' if tc[1] else None,
                                           double=True, extras=ex)
                textured.add(mat_ids[mref])
            elif sh is None:
                mat_ids[mref] = grey
            else:
                # (no texture of its own: its own material, so the draws keep their identity; colour from the record
                # when it has one, else the old grey)
                col = pgr3_scne.colour_of(scene, mref)
                mat_ids[mref] = g.material('pgr3_t%d_m%04d' % mref, (0.62, 0.62, 0.6, 1) if col is None else
                                           (col[0], col[1], col[2], 1), double=True, extras=ex)
        return mat_ids[mref]

    groups = collections.defaultdict(list)
    stats = collections.Counter()

    def add(m, ib, M, mat, what):
        P = s2.positions(m)
        N = normals(m)
        if M is not None:
            P = P @ M[:3, :3] + M[3, :3]
            if N is not None:
                N = N @ M[:3, :3]
                N /= np.maximum(np.linalg.norm(N, axis=1, keepdims=True), 1e-9)
        T = strip_tris(ib)
        if len(T) == 0 or T.max() >= len(P) or np.abs(P).max() > 5000:
            return
        T = orient(P, T, N)
        UV = uv0(m) if mat in textured else None
        if mat in textured and UV is None:
            mat, UV = grey, None
        used = np.unique(T)  # (keep only this draw's vertices)
        remap = np.zeros(len(P), np.int64)
        remap[used] = np.arange(len(used))
        P, T = P[used], remap[T]
        N = None if N is None else N[used]
        UV = None if UV is None else UV[used]
        c = P.mean(0)
        groups[(int(c[0] // TILE), int(c[2] // TILE))].append((P, N, UV, T, mat))
        stats[what + ' draws'] += 1
        stats[what + ' tris'] += len(T)
        if mat in textured:
            stats[what + ' draws textured'] += 1
            stats[what + ' tris textured'] += len(T)

    for x in draws:
        m = meshes[x['ids'][0]]
        add(m, m['ib'][x['start']:x['start'] + x['count']], None, material_of(x['mat']), 'world')
    bad = 0
    for mi, M, bb in inst:
        if mi >= len(scene['models']) or scene['models'][mi] is None:
            stats['instances without a model'] += 1
            continue
        mesh, parts = pgr3_scne.model_parts(scene['models'][mi])
        if mesh not in meshes:
            stats['instances without a mesh'] += 1
            continue
        P = s2.positions(meshes[mesh]) @ M[:3, :3] + M[3, :3]
        if (P.min(0) < bb[:3] - 0.1).any() or (P.max(0) > bb[3:] + 0.1).any():
            bad += 1  # (the instance's box must hold the placed mesh)
            continue
        for s, cnt, mref in parts:
            add(meshes[mesh], meshes[mesh]['ib'][s:s + cnt], M, material_of(mref), 'template')
    print('%d template instances placed, %d outside their box' % (len(inst) - bad - stats['instances without a model']
                                                                  - stats['instances without a mesh'], bad))
    # water: the 0x139 shader's materials and what lies flat on them (pgr3_scne.water_materials); the viewer draws
    # materials with extras fm3_water and a normal map with its sea shader (the wave map is generated: the cities'
    # water names no texture)
    flat_parts = collections.defaultdict(list)
    for lst in groups.values():
        for P, N, UV, T, mat in lst:
            flat_parts[mat].append((P, T))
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
    nmesh = 0
    for (tx, tz), lst in sorted(groups.items()):
        bymat = collections.defaultdict(list)
        for P, N, UV, T, mat in lst:
            bymat[mat].append((P, N, UV, T))
        prims = []
        for mat, parts in sorted(bymat.items()):
            Ps, Ns, UVs, Ts, o = [], [], [], [], 0
            hasN = all(x[1] is not None for x in parts)
            hasUV = mat in textured and all(x[2] is not None for x in parts)
            for P, N, UV, T in parts:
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
            prims.append((P, N, UV, T, mat))
        for k in range(0, len(prims), MAX_SURF):  # (Godot meshes hold at most 256 surfaces: the rest were dropped)
            g.mesh('tile_%d_%d' % (tx, tz) + ('_%d' % (k // MAX_SURF) if k else ''), prims[k:k + MAX_SURF])
            nmesh += 1
    g.save(out)
    for w in ('world', 'template'):
        if stats[w + ' draws']:
            print('%s: %d draws, %d textured (%.1f %%); %d triangles, %d textured (%.1f %%)' % (
                w, stats[w + ' draws'], stats[w + ' draws textured'],
                100.0 * stats[w + ' draws textured'] / stats[w + ' draws'], stats[w + ' tris'],
                stats[w + ' tris textured'], 100.0 * stats[w + ' tris textured'] / stats[w + ' tris']))
    nd = stats['world draws'] + stats['template draws']
    nt = stats['world tris'] + stats['template tris']
    ntx = stats['world tris textured'] + stats['template tris textured']
    print('wrote %s: %d draws, %d tile meshes, %d triangles (%.1f %% textured), %d materials (%d textured), '
          '%d textures' % (out, nd, nmesh, nt, 100.0 * ntx / max(nt, 1), len(mat_ids),
                           sum(1 for v in mat_ids.values() if v in textured), sum(1 for v in tex_cache.values() if v)))


if __name__ == '__main__':
    main()
