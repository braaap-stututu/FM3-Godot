"""pgr3_car.py: a PGR3 car (Game/Cars/<car>.pak_hrd) -> out/imports/cars/pgr3_<car>.gltf (+ .bin, _tex/*.png).

    python tools/pgr3_car.py [--car Joss_Supercar] [--cars <disc>\\Game\\Cars]

.pak_hrd = the ENDI container (pgr3_pak) with SCNE + MISC. SCNE holds the same items as a city's .stream2, inline:
mesh items of kind 1 (one vertex stream; pgr3_stream2.read_mesh) and texture sets (read_texset). Positions are s16
x 1e-4 m (f0 = (1, 0, 0, 0, 1, 0, 0) in cars: the scale is the game's constant, found from the wheels: MISC's wheel
centres (+-0.749, 0.003, -1.194) / (+-0.765, 0.003, 1.367) = the tyre meshes' centres x 1e-4, radii 0.323 / 0.339 =
their half heights). Car space: front at -z (the windscreen, round headlamps and the smaller front tyres), as our FM3
cars; x is negated (PGR3 is left-handed; the dashboard then sits on the right: the Joss is right-hand drive).
Parts and materials come from the scene graph (pgr3_scne.parse, version 0): every model node (class 2) names its mesh
(the index in SCNE's inline object list: 0 is the texture set, so mesh item = index - 1), its parts' strip index ranges
(range 0 = LOD 0, range 1 = LOD 1, in the same index buffer) and their materials: SCNE table 0, 107 records of
u16 0x96, 4 texture refs (u16 slot in the car's texture set, u16 0), 4 ARGB colours, u32, u32 shader class.
How the shader classes use the refs is read from which textures they name (PGR3-IMPORT.md, "Joss materials"):
  6 / 7: ref 0 = the diffuse texture (colour 0x07ffffff);   1: the body paint (white: the player's colour; drawn red);
  2 / 3 / 8: colour 0 = the diffuse colour, ref 2 a colour map or decal over it when it is not a normal map or the
  default (texture 1);   4: glass (colour 0, blended)."""
import argparse
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fm2_gltf  # noqa: E402
import fm3_tex  # noqa: E402
import pgr3_london as L  # noqa: E402
import pgr3_pak  # noqa: E402
import pgr3_scne  # noqa: E402
import pgr3_stream2 as s2  # noqa: E402

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCALE = 1e-4


PAINT = (0.75, 0.08, 0.06)  # (shader 1 = the body paint; its colour is the player's: the old flat red kept)


def normal_like(img):
    m = img[:, :, :3].reshape(-1, 3).mean(0)
    return m[2] > 170 and 90 < m[0] < 170 and 90 < m[1] < 170


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--cars', default=r'G:\claude code projects\PGR3ReGPU\game\disc\Game\Cars')
    ap.add_argument('--car', default='Joss_Supercar')
    ap.add_argument('--out', default=None)
    ap.add_argument('--lod', type=int, default=0)
    a = ap.parse_args()
    name = 'pgr3_' + a.car.lower()
    out = a.out or os.path.join(REPO, 'out', 'imports', 'cars', name + '.gltf')
    texdir = os.path.splitext(out)[0] + '_tex'
    os.makedirs(texdir, exist_ok=True)
    ch, lst, _ = pgr3_pak.chunks(os.path.join(a.cars, a.car + '.pak_hrd'))
    ver = {c[0]: c[1] for c in lst}
    d = ch['SCNE']
    misc = np.frombuffer(ch['MISC'][:64], '>f4').reshape(4, 4)
    print('MISC wheels (x, y, z, radius):', np.round(misc, 3).tolist())
    scene = pgr3_scne.parse(d, ver['SCNE'])
    meshes = s2.meshes(d, kinds=(1, 2))
    # the car's texture set: the first inline object, right after the graph's u32 count
    p = d.find(s2.VER + b'\0\0\0\0\0\0\0\0', scene['end'])
    tset, _ = s2.read_texset(d, p)
    imgs = {}
    for k, t in enumerate(tset):
        if t['data'] is not None and t['fmt'] in s2.TEX_FMT:
            img = fm3_tex.decode(t['data'], t['w'], t['h'], s2.TEX_FMT[t['fmt']], 1)
            if img is not None:
                imgs[k] = img
                L.save_png(img, os.path.join(texdir, 't%06x_%d.png' % (p, k)))
    g = fm2_gltf.Gltf()
    g.j['asset']['generator'] = 'frame-ir pgr3 import'
    mat_ids = {}
    img_ids = {}

    def image(key, img):
        if key not in img_ids:
            fn = 'm_%s.png' % key
            alpha = L.save_png(img, os.path.join(texdir, fn))
            img_ids[key] = (g.image(fn, os.path.basename(texdir) + '/' + fn), alpha)
        return img_ids[key]

    def material_of(mref):
        if mref in mat_ids:
            return mat_ids[mref]
        f = pgr3_scne.fields(scene, *mref)
        refs = [v[0] for t, u, i, v in f if t == 6]
        cols = [v for t, u, i, v in f if t == 1]
        shader = cols[-1]
        c0 = [((cols[0] >> s_) & 255) / 255.0 for s_ in (16, 8, 0)]
        nm = 'pgr3_car_m%03d_s%d' % (mref[1], shader)
        if shader in (6, 7) and refs[0] in imgs:
            tx = image('t%d' % refs[0], imgs[refs[0]])
            m = g.material(nm, texture=tx[0], alpha='MASK' if tx[1] else None, rough=0.5)
        elif shader == 1:
            m = g.material(nm + '_paint', PAINT + (1,), metallic=0.3, rough=0.35)
        elif shader == 4:
            m = g.material(nm + '_glass', tuple(c0) + (0.45,), alpha='BLEND', double=True, rough=0.1)
        else:
            t2 = refs[2] if len(refs) > 2 else 1
            if t2 != 1 and t2 in imgs and not normal_like(imgs[t2]):
                img = imgs[t2].astype(np.float32)
                al = img[:, :, 3:4] / 255.0
                rgb = img[:, :, :3] * al + np.array(c0) * 255.0 * (1 - al)  # (a decal over colour 0)
                out_img = np.concatenate([rgb, np.full_like(al, 255.0)], 2).astype(np.uint8)
                tx = image('t%d_c%06x' % (t2, cols[0] & 0xffffff), out_img)
                m = g.material(nm, texture=tx[0], rough=0.5)
            else:
                m = g.material(nm, tuple(c0) + (1,), rough=0.6 if shader == 8 else 0.45)
        mat_ids[mref] = m
        return m

    ntri = 0
    nodes = 0
    allP = []
    models = [n['x'] for n in scene['nodes'] if n['case'] in (1, 9) and n['x'] and n['x']['class'] in (1, 2)]
    for mi, model in enumerate(models):
        mesh, parts = pgr3_scne.model_parts(model, a.lod)
        if mesh is None or not 0 < mesh <= len(meshes) or not parts:
            continue
        m = meshes[mesh - 1]
        a16 = np.frombuffer(m['vb0'], '>i2').reshape(m['nv'], -1)[:, :3].astype(np.float64)
        P = a16 * SCALE
        N = L.normals(m)
        UV = L.uv0(m)
        prims = []
        for st, cnt, mref in parts:
            T = L.strip_tris(m['ib'][st:st + cnt])
            if len(T) == 0 or T.max() >= len(P):
                continue
            T = L.orient(P, T, N)
            used = np.unique(T)
            remap = np.zeros(len(P), np.int64)
            remap[used] = np.arange(len(used))
            Pp = P[used].astype(np.float32)
            Pp[:, 0] *= -1
            Tp = remap[T][:, [0, 2, 1]]
            if N is None:
                Np = fm2_gltf.vertex_normals(Pp, Tp)
            else:
                Np = N[used].astype(np.float32)
                Np[:, 0] *= -1
            prims.append((Pp, Np, None if UV is None else UV[used].astype(np.float32), Tp, material_of(tuple(mref))))
            ntri += len(Tp)
            allP.append(Pp)
        if prims:
            g.mesh('model_%02d_mesh_%02d' % (mi, mesh - 1), prims)
            nodes += 1
    g.save(out)
    allP = np.concatenate(allP)
    print('wrote %s: %d models (%d mesh items), LOD %d: %d triangles, %d materials, %d textures; bounds %s .. %s' % (
        out, nodes, len(meshes), a.lod, ntri, len(mat_ids), len(imgs), np.round(allP.min(0), 3).tolist(),
        np.round(allP.max(0), 3).tolist()))


if __name__ == '__main__':
    main()
