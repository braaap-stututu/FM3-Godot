"""sgto_track.py: a Sega GT Online course (afs\\courseNN.afs) as glTF for our Godot viewer (2026-12-16).

    python tools/sgto_track.py [--course course04] [--tile 200] [--out <out\\imports\\world\\sgto_<course>.gltf>]

Reads the course's afs (the recomp's extracted copy, else the disc image), extracts its zips once into
work\\sgto\\<course>\\, and writes <out>.gltf / .bin and the textures as PNG in <out>_tex. Every model of
xmx_<course>.zip is in world space (metres, y up, right-handed): glTF = game coordinates unchanged (sgto_xmx.to_gltf).
Meshes per base texture per --tile metres. A texture's alpha is used (MASK / BLEND) only on materials with the flag
bits 0x10040 (X.ALPHA_FLAGS), else it is ignored (window / gloss masks). Left out: the projected shadow decals (*_shadows_*), the sun
billboards, and the props kept in their own local space (*_parts_*, the helicopter): their placements were not found.
Formats: sgto_xmx.py, SGTO-IMPORT.md.
"""
import argparse
import collections
import os
import re
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fm2_gltf  # noqa: E402
import sgto_xmx as X  # noqa: E402

SKIP = re.compile(r'(_shadows_|_sun([._]|$)|_parts_|_heli_)', re.I)  # (the sun: cs04_amb_sun*, c13_ovl_sun: billboards)
SKY = re.compile(r'_sky([._]|$)', re.I)  # the sky dome's model file (cs04_amb_sky, c13_sky; its texture names vary: amsora_*)


class Gltf(fm2_gltf.Gltf):
    """fm2_gltf's writer with COLOR_0 (the courses' baked vertex light) on primitives."""

    def mesh_c(self, name, prims, parent=None):
        out = []
        for P, N, C, UV, T, mat in prims:
            attr = {'POSITION': self.accessor(P, 'position')}
            if N is not None:
                attr['NORMAL'] = self.accessor(N, 'normal')
            if C is not None:
                attr['COLOR_0'] = self.accessor(C, 'colour')
            if UV is not None:
                attr['TEXCOORD_0'] = self.accessor(UV, 'uv')
            out.append({'attributes': attr, 'indices': self.accessor(T, 'index'), 'material': mat, 'mode': 4})
        self.j['meshes'].append({'name': name, 'primitives': out})
        return self.node({'name': name, 'mesh': len(self.j['meshes']) - 1}, parent)


def texture_table(pic_dir):
    names = X.pic_names(pic_dir)
    return {i + 1: n for i, n in enumerate(names)}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--course', default='course04')
    ap.add_argument('--tile', type=float, default=200.0)
    ap.add_argument('--max-tex', type=int, default=1024)
    ap.add_argument('--out', default=None)
    a = ap.parse_args()
    out = a.out or os.path.join(X.ROOT, 'out', 'imports', 'world', 'sgto_%s.gltf' % a.course)
    work = X.extract_afs(a.course)
    xdir = os.path.join(work, 'xmx_' + a.course)
    pdir = os.path.join(work, 'pic_' + a.course)
    tex_rel = os.path.splitext(os.path.basename(out))[0] + '_tex'
    tex_dir = os.path.join(os.path.dirname(out), tex_rel)
    os.makedirs(tex_dir, exist_ok=True)
    table = texture_table(pdir)

    files = sorted(f for f in os.listdir(xdir) if f.lower().endswith('.xmx'))
    used = [f for f in files if not SKIP.search(f)]
    print('%s: %d models, %d used, %d textures' % (a.course, len(files), len(used), len(table)))

    G = Gltf()
    G.j['asset']['generator'] = 'frame-ir sgto import'
    mats, tex_alpha = {}, {}
    sky_mats = set()
    archives = collections.Counter()
    groups = collections.defaultdict(list)  # (tile x, tile z, material) -> [(P, N, C, UV, T)]
    stats = collections.Counter()
    agree_w = []

    def material(m, prelit=False, sky=False):
        """prelit: the draw carries the game's baked vertex light (FVF 0x1c2): its own material, marked fm3_vlit so the
        viewer draws it as FM3's vertex-lit track shaders (texture x lerp(DarkColor, LightColor, vertex light));
        the lit draws (FVF 0x112, normals) are lit by the viewer (2026-12-17)"""
        bs = X.base_stage(m)
        diff = tuple(round(min(max(c, 0.0), 1.0), 3) for c in m['diffuse'])
        tex = None
        if bs:
            archives[bs[0] >> 20] += 1
            name = table.get(bs[0] & 0xFFFFF)
            if name:
                tex = name
        key = (tex, diff if tex is None else diff[3], bool(m['flags'] & X.ALPHA_FLAGS), prelit, sky)
        if key in mats:
            return mats[key]
        alpha = None
        t = None
        if tex:
            if tex not in tex_alpha:
                rgba = X.decode_dds(open(os.path.join(pdir, tex), 'rb').read())
                png = os.path.splitext(tex)[0] + '.png'
                tex_alpha[tex] = (X.save_png(rgba, os.path.join(tex_dir, png), a.max_tex), png)
            alpha, png = tex_alpha[tex]
            if not m['flags'] & X.ALPHA_FLAGS:
                alpha = None
            t = G.image(tex, tex_rel + '/' + png)
        col = (1.0, 1.0, 1.0, diff[3]) if tex else diff
        if col[3] < 0.99 and alpha is None:
            alpha = 'BLEND'
        mats[key] = G.material('sgto_' + (os.path.splitext(tex)[0] if tex else 'flat_%02x%02x%02x' % tuple(
            int(c * 255) for c in diff[:3])) + ('_vl' if prelit and not sky else ''), col, texture=t, alpha=alpha,
            double=alpha is not None, extras={'fm3_vlit': True, 'fm3_vlit_mod': 1.0} if prelit and not sky else None)
        if sky:  # the course's own sky dome: unlit (the viewer keeps nodes named skydome_* on the camera)
            sky_mats.add(mats[key])
            G.j['materials'][mats[key]]['extensions'] = {'KHR_materials_unlit': {}}
            if 'KHR_materials_unlit' not in G.j.setdefault('extensionsUsed', []):
                G.j['extensionsUsed'].append('KHR_materials_unlit')
        return mats[key]

    for f in used:
        for dr in X.load_xmx(os.path.join(xdir, f)):
            if not len(dr['T']):
                continue
            T, agree = X.orient(dr['T'], dr['P'], dr['N'])
            if agree is not None:
                agree_w.append((agree, len(T)))
            P = X.to_gltf(dr['P'])
            N = X.to_gltf(dr['N']) if dr['N'] is not None else None
            mi = material(dr['mat'], dr['C'] is not None, bool(SKY.search(f)))
            c = P[T].reshape(-1, 3).mean(0)
            key = (int(np.floor(c[0] / a.tile)), int(np.floor(c[2] / a.tile)), mi)
            groups[key].append((P, N, dr['C'], dr['UV'], T))
            stats['draws'] += 1
            stats['tris'] += len(T)
            stats['verts'] += len(P)
            stats['fvf_%x' % dr['fvf']] += 1

    lo, hi = np.full(3, np.inf), np.full(3, -np.inf)
    for (tx, tz, mi), parts in sorted(groups.items()):
        # one primitive per attribute set (vertex colour / normals present or not)
        by_fmt = collections.defaultdict(list)
        for p in parts:
            by_fmt[(p[1] is not None, p[2] is not None, p[3] is not None)].append(p)
        prims = []
        for (hn, hc, hu), ps in by_fmt.items():
            base = 0
            Ps, Ns, Cs, UVs, Ts = [], [], [], [], []
            for P, N, C, UV, T in ps:
                Ps.append(P)
                Ns.append(N)
                Cs.append(C)
                UVs.append(UV)
                Ts.append(T + base)
                base += len(P)
            P = np.concatenate(Ps)
            lo, hi = np.minimum(lo, P.min(0)), np.maximum(hi, P.max(0))
            prims.append((P, np.concatenate(Ns) if hn else None, np.concatenate(Cs) if hc else None,
                          np.concatenate(UVs) if hu else None, np.concatenate(Ts), mi))
        mname = G.j['materials'][mi]['name']
        G.mesh_c(('skydome_%s' % mname) if mi in sky_mats else 'tile_%d_%d_%s' % (tx, tz, mname), prims)
    G.save(out)
    tot = sum(w for _, w in agree_w)
    print('draws %d, triangles %d, vertices %d, %s' % (stats['draws'], stats['tris'], stats['verts'],
                                                       {k: v for k, v in stats.items() if k.startswith('fvf')}))
    print('materials %d, textures %d, meshes %d, texture archives %s' % (
        len(mats), len(tex_alpha), len(G.j['meshes']), {hex(k): v for k, v in archives.items()}))
    print('strip order agrees with the vertex normals: %.4f of %d triangles' % (
        sum(a_ * w for a_, w in agree_w) / max(tot, 1), tot))
    print('bounds (glTF, m): %s .. %s' % (np.round(lo, 1).tolist(), np.round(hi, 1).tolist()))
    print('wrote', out)


if __name__ == '__main__':
    main()
