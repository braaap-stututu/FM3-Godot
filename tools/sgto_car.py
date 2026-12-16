"""sgto_car.py: a Sega GT Online car (afs\\<car>.afs) as glTF for our Godot viewer (2026-12-16).

    python tools/sgto_car.py [--car jiotto_caspita] [--model 01a_all] [--colour 0] [--paint r,g,b]
                             [--out <out\\imports\\cars\\sgto_<car>.gltf>]

Reads the car's afs (the recomp's extracted copy, else the disc image), extracts its zips once into
work\\sgto\\<car>\\ and writes <out>.gltf / .bin and the textures as PNG in <out>_tex. --model picks the xmx
(<maker>_<car>_<model>.xmx): 01a_all = the whole car with its wheels in place (the default; the game's other files
split it: 01a_body / 02a_body / 03a_body (LODs), the wheels w01a_* (low) / w03a_* (high) in wheel space, the lamps
lh01a..04a, the number plate 'zekken', the shadow 'kage'). Car space as our FM3 cars (out\\cars\\<CAR>.gltf): metres,
x right, y up, the nose towards -z, the origin on the centre line at the ground. The game's car space has the nose
towards +z and decimetres: glTF = (-x, y, -z) x 0.1 (a half turn, no mirror). The paint is set by the game at run time (the body material is white with the environment cube
stages): the default is the game's own factory colour (game_paint: the paint table in default.xbe), --paint overrides it.
Formats: sgto_xmx.py, SGTO-IMPORT.md.
"""
import argparse
import collections
import glob
import os
import struct
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import sgto_xmx as X  # noqa: E402
from sgto_track import Gltf  # noqa: E402

SCALE = 0.1  # decimetres -> metres
TURN = np.array([-1.0, 1.0, -1.0], np.float32)  # half a turn about y: the game's cars face +z, ours -z


XBE = os.path.join(X.SGTO, 'sega_gt_online_recompilation', 'original', 'default.xbe')
# the game's model id of a car (the index into its car tables; from the recomp's factory_paints_data.inc comments and
# its car descriptions: 41 = CASPITA). Others: --model-id.
# (the game's model numbers: the recomp's src/qol/factory_paints_data.inc names each paint slot "pid N (m=<model> c=<colour>)"
# with the maker's colour name, e.g. "Dome Silver Metallic ... m=18": search it for the car's maker)
MODEL_ID = {'jiotto_caspita': 41, 'dom_zero': 18}


def game_paint(model_id, colour=0, xbe=XBE):
    """(r, g, b) 0..1 of a car's factory colour from the game's own paint table in default.xbe (2026-12-16; read as the
    recomp's src/qol/factory_paints.cpp does at run time): u8 colour count at VA 0x40c648 + model, u32 pointer at
    0x40c388 + 4 x model to u16 paint ids, entries of 0x1c bytes at 0x406388 + id x 0x1c: +0 ambient, +4 diffuse,
    +8 specular (D3DCOLOR B, G, R, A), f32 power ... The diffuse is the paint. None if unreadable."""
    if not os.path.exists(xbe):
        return None
    x = open(xbe, 'rb').read()
    if x[:4] != b'XBEH':
        return None
    base = struct.unpack_from('<I', x, 0x104)[0]
    n, sh = struct.unpack_from('<II', x, 0x11c)
    secs = [struct.unpack_from('<5I', x, sh - base + i * 0x38)[1:5] for i in range(n)]

    def rd(va, k):
        for v, _, r, rs in secs:
            if v <= va and va + k <= v + rs:
                return x[r + va - v:r + va - v + k]
        raise KeyError(hex(va))
    try:
        if colour >= rd(0x40c648 + model_id, 1)[0]:
            return None
        lp = struct.unpack('<I', rd(0x40c388 + model_id * 4, 4))[0]
        pid = struct.unpack('<H', rd(lp + 2 * colour, 2))[0]
        e = rd(0x406388 + pid * 0x1c, 0x1c)
    except (KeyError, struct.error):
        return None
    return e[6] / 255.0, e[5] / 255.0, e[4] / 255.0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--car', default='jiotto_caspita')
    ap.add_argument('--model', default='01a_all')
    ap.add_argument('--paint', default=None, help='r,g,b 0..1 (default: the game\'s factory colour, else 0.55,0.03,0.03)')
    ap.add_argument('--colour', type=int, default=0, help="the car's factory colour index")
    ap.add_argument('--model-id', type=int, default=None, help="the game's model id (default: MODEL_ID by --car)")
    ap.add_argument('--max-tex', type=int, default=1024)
    ap.add_argument('--out', default=None)
    a = ap.parse_args()
    mid = a.model_id if a.model_id is not None else MODEL_ID.get(a.car)
    gp = game_paint(mid, a.colour) if (a.paint is None and mid is not None) else None
    paint = tuple(float(v) for v in (a.paint or '0.55,0.03,0.03').split(',')) if gp is None else gp
    print('paint %s (%s)' % (tuple(round(v, 3) for v in paint), 'the game\'s colour %d of model %s' % (a.colour, mid)
                                                               if gp else 'given / placeholder'))
    paint = tuple(paint) + (1.0,)
    out = a.out or os.path.join(X.ROOT, 'out', 'imports', 'cars', 'sgto_%s.gltf' % a.car)
    work = X.extract_afs(a.car)
    xdir = os.path.join(work, 'xmx_' + a.car)
    pdir = os.path.join(work, 'pic_' + a.car)
    cand = glob.glob(os.path.join(xdir, '*_%s.xmx' % a.model))
    if len(cand) > 1:
        # (dom_zero's archive holds dom_zero_01a_all and a near copy, dom_zoro_01a_all: the one named after the archive)
        own = [c for c in cand if os.path.basename(c).lower().startswith(a.car.lower() + '_')]
        cand = own if len(own) == 1 else cand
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
