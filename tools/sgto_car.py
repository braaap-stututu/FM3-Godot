"""sgto_car.py: a Sega GT Online car (afs\\<car>.afs) as glTF for our Godot viewer (2026-12-16).

    python tools/sgto_car.py [--car jiotto_caspita] [--model 01a_all] [--paint 0.55,0.03,0.03]
                             [--out <out\\imports\\cars\\sgto_<car>.gltf>]

Reads the car's afs (the recomp's extracted copy, else the disc image), extracts its zips once into
work\\sgto\\<car>\\ and writes <out>.gltf / .bin and the textures as PNG in <out>_tex. --model picks the xmx
(<maker>_<car>_<model>.xmx): 01a_all = the whole car with its wheels in place (the default; the game's other files
split it: 01a_body / 02a_body / 03a_body (LODs), the wheels w01a_* (low) / w03a_* (high) in wheel space, the lamps
lh01a..04a, the number plate 'zekken', the shadow 'kage'). Car space as our FM3 cars (out\\cars\\<CAR>.gltf): metres,
x right, y up, the nose towards -z, the origin on the centre line at the ground. The game's car space has the nose
towards +z and decimetres: glTF = (-x, y, -z) x 0.1 (a half turn, no mirror). The paint is set by the game at run time (the body material is white with the environment cube
stages): --paint colours it. Formats: sgto_xmx.py, SGTO-IMPORT.md.
"""
import argparse
import collections
import glob
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import sgto_xmx as X  # noqa: E402
from sgto_track import Gltf  # noqa: E402

SCALE = 0.1  # decimetres -> metres
TURN = np.array([-1.0, 1.0, -1.0], np.float32)  # half a turn about y: the game's cars face +z, ours -z


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--car', default='jiotto_caspita')
    ap.add_argument('--model', default='01a_all')
    ap.add_argument('--paint', default='0.55,0.03,0.03')
    ap.add_argument('--max-tex', type=int, default=1024)
    ap.add_argument('--out', default=None)
    a = ap.parse_args()
    paint = tuple(float(v) for v in a.paint.split(',')) + (1.0,)
    out = a.out or os.path.join(X.ROOT, 'out', 'imports', 'cars', 'sgto_%s.gltf' % a.car)
    work = X.extract_afs(a.car)
    xdir = os.path.join(work, 'xmx_' + a.car)
    pdir = os.path.join(work, 'pic_' + a.car)
    cand = glob.glob(os.path.join(xdir, '*_%s.xmx' % a.model))
    if len(cand) != 1:
        sys.exit('model %s: %s' % (a.model, cand or sorted(os.listdir(xdir))))
    src = cand[0]
    names = X.pic_names(pdir)
    tex_rel = os.path.splitext(os.path.basename(out))[0] + '_tex'
    tex_dir = os.path.join(os.path.dirname(out), tex_rel)
    os.makedirs(tex_dir, exist_ok=True)

    G = Gltf()
    G.j['asset']['generator'] = 'frame-ir sgto import'
    mats, tex_alpha = {}, {}
    prims = collections.defaultdict(list)
    tris = 0
    agree_w = []

    def material(m):
        bs = X.base_stage(m)
        env = any(f & 0x0E00 for _, f, _ in m['stages'])
        diff = tuple(min(max(c, 0.0), 1.0) for c in m['diffuse'])
        tex = names[(bs[0] & 0xFFFFF) - 1] if bs and 0 < (bs[0] & 0xFFFFF) <= len(names) else None
        is_paint = tex is None and env and diff[3] >= 0.99 and min(diff[:3]) >= 0.99
        key = (tex, diff, is_paint, bool(m['flags'] & X.ALPHA_FLAGS))
        if key in mats:
            return mats[key]
        alpha, t = None, None
        if tex:
            if tex not in tex_alpha:
                rgba = X.decode_dds(open(os.path.join(pdir, tex), 'rb').read())
                png = os.path.splitext(tex)[0] + '.png'
                tex_alpha[tex] = (X.save_png(rgba, os.path.join(tex_dir, png), a.max_tex), png)
            alpha, png = tex_alpha[tex]
            if not m['flags'] & X.ALPHA_FLAGS:
                alpha = None
            t = G.image(tex, tex_rel + '/' + png)
        col = paint if is_paint else (diff if tex is None else (1.0, 1.0, 1.0, diff[3]))
        if col[3] < 0.99:
            alpha = 'BLEND'
        name = 'sgto_paint' if is_paint else 'sgto_' + (os.path.splitext(tex)[0] if tex else 'flat_%02x%02x%02x%02x' % tuple(
            int(c * 255) for c in diff))
        metallic, rough = (0.3, 0.25) if is_paint else (0.0, 0.1 if col[3] < 0.99 else 0.7)
        mats[key] = G.material(name, col, texture=t, alpha=alpha, double=alpha is not None, metallic=metallic,
                               rough=rough)
        return mats[key]

    for dr in X.load_xmx(src):
        if not len(dr['T']):
            continue
        T, agree = X.orient(dr['T'], dr['P'], dr['N'])
        if agree is not None:
            agree_w.append((agree, len(T)))
        P = X.to_gltf(dr['P']) * (SCALE * TURN)
        N = X.to_gltf(dr['N']) * TURN if dr['N'] is not None else None
        prims[material(dr['mat'])].append((P, N, dr['UV'], T))
        tris += len(T)

    out_prims = []
    lo, hi = np.full(3, np.inf), np.full(3, -np.inf)
    for mi, parts in prims.items():
        base, Ps, Ns, UVs, Ts = 0, [], [], [], []
        for P, N, UV, T in parts:
            Ps.append(P)
            Ns.append(N if N is not None else np.tile([[0, 1, 0]], (len(P), 1)).astype(np.float32))
            UVs.append(UV if UV is not None else np.zeros((len(P), 2), np.float32))
            Ts.append(T + base)
            base += len(P)
        P = np.concatenate(Ps)
        lo, hi = np.minimum(lo, P.min(0)), np.maximum(hi, P.max(0))
        out_prims.append((P, np.concatenate(Ns), None, np.concatenate(UVs), np.concatenate(Ts), mi))
    G.mesh_c('carbin_sgto_%s' % a.car, out_prims)
    G.save(out)
    tot = sum(w for _, w in agree_w)
    print('%s: %s, %d triangles, %d materials, %d textures' % (a.car, os.path.basename(src), tris, len(mats),
                                                                len(tex_alpha)))
    print('strip order agrees with the vertex normals: %.4f of %d triangles' % (
        sum(g * w for g, w in agree_w) / max(tot, 1), tot))
    print('bounds (m): %s .. %s' % (np.round(lo, 3).tolist(), np.round(hi, 3).tolist()))
    print('wrote', out)


if __name__ == '__main__':
    main()
