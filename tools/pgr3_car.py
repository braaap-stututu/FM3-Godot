"""pgr3_car.py: a PGR3 car (Game/Cars/<car>.pak_hrd) -> out/imports/cars/pgr3_<car>.gltf (+ .bin, _tex/*.png).

    python tools/pgr3_car.py [--car Joss_Supercar] [--cars <disc>\\Game\\Cars]

.pak_hrd = the ENDI container (pgr3_pak) with SCNE + MISC. SCNE holds the same items as a city's .stream2, inline:
mesh items of kind 1 (one vertex stream; pgr3_stream2.read_mesh) and texture sets (read_texset). Positions are s16
x 1e-4 m (f0 = (1, 0, 0, 0, 1, 0, 0) in cars: the scale is the game's constant, found from the wheels: MISC's wheel
centres (+-0.749, 0.003, -1.194) / (+-0.765, 0.003, 1.367) = the tyre meshes' centres x 1e-4, radii 0.323 / 0.339 =
their half heights). Car space: front at -z (the windscreen, round headlamps and the smaller front tyres), as our FM3
cars; x is negated (PGR3 is left-handed; the dashboard then sits on the right: the Joss is right-hand drive).
Which texture a mesh uses is not decoded yet: flat colours by part (by size and place), textures written beside."""
import argparse
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fm2_gltf  # noqa: E402
import fm3_tex  # noqa: E402
import pgr3_london as L  # noqa: E402
import pgr3_pak  # noqa: E402
import pgr3_stream2 as s2  # noqa: E402

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCALE = 1e-4


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--cars', default=r'G:\claude code projects\PGR3ReGPU\game\disc\Game\Cars')
    ap.add_argument('--car', default='Joss_Supercar')
    ap.add_argument('--out', default=None)
    a = ap.parse_args()
    name = 'pgr3_' + a.car.lower()
    out = a.out or os.path.join(REPO, 'out', 'imports', 'cars', name + '.gltf')
    texdir = os.path.splitext(out)[0] + '_tex'
    os.makedirs(texdir, exist_ok=True)
    ch, _, _ = pgr3_pak.chunks(os.path.join(a.cars, a.car + '.pak_hrd'))
    d = ch['SCNE']
    misc = np.frombuffer(ch['MISC'][:64], '>f4').reshape(4, 4)
    print('MISC wheels (x, y, z, radius):', np.round(misc, 3).tolist())
    meshes = s2.meshes(d, kinds=(1, 2))
    # texture sets (written for reference)
    ntex = 0
    p = d.find(s2.VER + b'\0\0\0\0\0\0\0\0')
    while p >= 0:
        try:
            ts, e = s2.read_texset(d, p)
            for k, t in enumerate(ts):
                if t['data'] is not None and t['fmt'] in s2.TEX_FMT:
                    img = fm3_tex.decode(t['data'], t['w'], t['h'], s2.TEX_FMT[t['fmt']], 1)
                    if img is not None:
                        L.save_png(img, os.path.join(texdir, 't%06x_%d.png' % (p, k)))
                        ntex += 1
            p = d.find(s2.VER + b'\0\0\0\0\0\0\0\0', e)
        except Exception:
            p = d.find(s2.VER + b'\0\0\0\0\0\0\0\0', p + 4)
    g = fm2_gltf.Gltf()
    g.j['asset']['generator'] = 'frame-ir pgr3 import'
    mats = {
        'body': g.material('pgr3_body', (0.75, 0.08, 0.06, 1), metallic=0.3, rough=0.35),
        'tyre': g.material('pgr3_tyre', (0.05, 0.05, 0.05, 1), rough=0.9),
        'rim': g.material('pgr3_rim', (0.6, 0.6, 0.62, 1), metallic=0.8, rough=0.3),
        'glass': g.material('glass', (0.08, 0.1, 0.12, 0.55), alpha='BLEND', double=True, rough=0.1),
        'lamp': g.material('pgr3_lamp', (0.9, 0.9, 0.85, 1), rough=0.2),
        'trim': g.material('pgr3_trim', (0.12, 0.12, 0.12, 1), rough=0.6),
    }
    ntri = 0
    nodes = 0
    allP = []
    for i, m in enumerate(meshes):
        a16 = np.frombuffer(m['vb0'], '>i2').reshape(m['nv'], -1)[:, :3].astype(np.float64)
        P = a16 * SCALE
        N = L.normals(m)
        T = L.strip_tris(m['ib'])
        if len(T) == 0 or T.max() >= len(P):
            continue
        T = L.orient(P, T, N)
        size = np.ptp(P, 0)
        c = (P.min(0) + P.max(0)) / 2
        # parts by shape: tyres = round in y/z with a MISC wheel centre; glass = the big thin panels up top
        wheel = np.min(np.linalg.norm(misc[:, [0, 2]] - c[[0, 2]], axis=1)) < 0.12 and abs(c[1]) < 0.05
        if wheel:
            kind = 'tyre' if size[1] > 0.6 else 'rim'
        elif m['nv'] > 5000:
            kind = 'body'
        elif c[1] > 0.35 and size[1] > 0.15 and min(size) < 0.1 + max(size) * 0.0 and m['nv'] < 300 and size[2] > 0.5:
            kind = 'glass'
        elif abs(c[2]) > 1.45 and max(size) < 0.35:
            kind = 'lamp'
        else:
            kind = 'trim'
        P = P.astype(np.float32)
        P[:, 0] *= -1
        if N is None:
            N = fm2_gltf.vertex_normals(P, T)
        else:
            N = N.astype(np.float32)
            N[:, 0] *= -1
        T = T[:, [0, 2, 1]]
        UV = L.uv0(m)
        g.mesh('part_%02d_%s' % (i, kind), [(P, N, None if UV is None else UV.astype(np.float32), T, mats[kind])])
        ntri += len(T)
        nodes += 1
        allP.append(P)
    g.save(out)
    allP = np.concatenate(allP)
    print('wrote %s: %d parts (%d mesh items), %d triangles, %d textures written; bounds %s .. %s' % (
        out, nodes, len(meshes), ntri, ntex, np.round(allP.min(0), 3).tolist(), np.round(allP.max(0), 3).tolist()))


if __name__ == '__main__':
    main()
