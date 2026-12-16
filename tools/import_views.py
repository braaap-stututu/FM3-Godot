"""import_views.py: check cameras along an import's road, for tools/import_finish.ps1 -Views (2026-12-17).

    python tools/import_views.py <scene.gltf> [--n 8] [--road road] [--height 2.2]
    python tools/import_views.py <scene.gltf> --ai <Media/AI/Tracks/<track>_NN.geo> [--n 8]   (Forza tracks)

Finds the road surfaces (materials whose base texture's file name matches --road, a regex, default ROAD), samples
them, keeps points with road 15-60 m ahead and behind along the road's own direction (not the dead ends of side
roads at the world's edge, which a first picker found on Sega GT's course 4), spreads --n of them over the track
(farthest-point sampling) and prints a -Views string: name:eye:target, the eye --height above the road, looking 50 m
along it (alternate directions). Large scenes are sampled (200,000 points), so the run takes seconds.
"""
import argparse
import json
import os
import re

import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

ROAD = r'road|romen|asphalt|tarmac'  # (romen: Japanese "road surface", Sega GT Online's ame_romen_*)


def road_triangles(path, pattern):
    g = json.load(open(path, encoding='utf-8'))
    b = open(os.path.join(os.path.dirname(path), g['buffers'][0]['uri']), 'rb').read()
    rx = re.compile(pattern, re.I)
    road_img = {i for i, im in enumerate(g.get('images', [])) if rx.search(os.path.basename(im.get('uri', '')))}
    road_tex = {i for i, t in enumerate(g.get('textures', [])) if t['source'] in road_img}
    road_mat = {i for i, m in enumerate(g['materials'])
                if m.get('pbrMetallicRoughness', {}).get('baseColorTexture', {}).get('index') in road_tex}
    tris = []
    for n in g['nodes']:
        if 'mesh' not in n:
            continue
        M = np.array(n['matrix'], float).reshape(4, 4).T if 'matrix' in n else None
        t = np.array(n.get('translation', [0, 0, 0]), float)
        for pr in g['meshes'][n['mesh']]['primitives']:
            if pr.get('material') not in road_mat:
                continue
            a = g['accessors'][pr['attributes']['POSITION']]
            bv = g['bufferViews'][a['bufferView']]
            st = bv.get('byteStride', 12)
            raw = np.frombuffer(b, np.uint8, a['count'] * st, bv.get('byteOffset', 0) + a.get('byteOffset', 0))
            v = raw.reshape(-1, st)[:, :12].copy().view(np.float32).astype(float)
            v = v @ M[:3, :3].T + M[:3, 3] if M is not None else v + t
            ia = g['accessors'][pr['indices']]
            ib = g['bufferViews'][ia['bufferView']]
            dt = {5121: np.uint8, 5123: np.uint16, 5125: np.uint32}[ia['componentType']]
            T = np.frombuffer(b, dt, ia['count'], ib.get('byteOffset', 0) + ia.get('byteOffset', 0)).reshape(-1, 3)
            tris.append(v[T])
    return np.concatenate(tris) if tris else np.zeros((0, 3, 3))


def views(path, n=8, pattern=ROAD, height=2.2, seed=1):
    Tr = road_triangles(path, pattern)
    if not len(Tr):
        raise SystemExit('no road surfaces (no texture file name matches %r): use --road' % pattern)
    rng = np.random.default_rng(seed)
    ar = 0.5 * np.linalg.norm(np.cross(Tr[:, 1] - Tr[:, 0], Tr[:, 2] - Tr[:, 0]), axis=1)
    k = rng.choice(len(Tr), 200000, p=ar / ar.sum())
    r1, r2 = rng.random((2, len(k)))
    s = np.sqrt(r1)
    P = Tr[k, 0] * (1 - s)[:, None] + Tr[k, 1] * (s * (1 - r2))[:, None] + Tr[k, 2] * (s * r2)[:, None]
    cell = {}
    for q in P:
        cell.setdefault((int(q[0] // 2), int(q[2] // 2)), q[1])

    def has(x, z):
        return any((int(x // 2) + i, int(z // 2) + j) in cell for i in (-1, 0, 1) for j in (-1, 0, 1))

    C = np.array([[x * 2 + 1, y, z * 2 + 1] for (x, z), y in cell.items()])
    good = []
    for c in C[rng.choice(len(C), min(6000, len(C)), replace=False)]:
        near = C[np.hypot(C[:, 0] - c[0], C[:, 2] - c[2]) < 20]
        if len(near) < 20:
            continue
        q = near[:, [0, 2]] - near[:, [0, 2]].mean(0)
        w, V = np.linalg.eigh(q.T @ q)
        if w[-1] < 3 * w[0]:
            continue  # (no clear direction: a plaza, a car park)
        d = V[:, -1]
        if all(has(c[0] + d[0] * t * u, c[2] + d[1] * t * u) for t in (15, 30, 45, 60) for u in (1, -1)):
            good.append((c, d))
    if not good:
        raise SystemExit('no road stretch of 120 m found')
    G = np.array([c for c, _ in good])
    sel = [0]
    dist = np.hypot(G[:, 0] - G[0, 0], G[:, 2] - G[0, 2])
    for _ in range(min(n, len(G)) - 1):
        i = int(np.argmax(dist))
        sel.append(i)
        dist = np.minimum(dist, np.hypot(G[:, 0] - G[i, 0], G[:, 2] - G[i, 2]))
    out = []
    for j, i in enumerate(sel):
        c, d = good[i]
        if j % 2:
            d = -d
        ya = cell.get((int((c[0] + d[0] * 50) // 2), int((c[2] + d[1] * 50) // 2)), c[1])
        out.append('v%02d:%.1f,%.1f,%.1f:%.1f,%.1f,%.1f' % (j, c[0], c[1] + height, c[2], c[0] + d[0] * 50, ya + 1.5,
                                                         c[2] + d[1] * 50))
    return ';'.join(out)


def views_ai(geo, n=8, height=2.2):
    """Cameras on a Forza AI line (FM2 / FM3 / FM4 share the file, FORZA-AILINES.md): n points spread along it, the eye
    --height above the line, looking 50 m (25 waypoints) ahead. glTF = (X, height Z, -Y)."""
    from fm3_ailines import read_mlp
    f = read_mlp(geo)
    P = np.c_[f['fWaypointX'], f['fWaypointZ'], -f['fWaypointY']].astype(float)
    out = []
    for j, i in enumerate(np.linspace(0, len(P) - 1, n, endpoint=False).astype(int)):
        e, t = P[i], P[(i + 25) % len(P)]
        out.append('v%02d:%.1f,%.1f,%.1f:%.1f,%.1f,%.1f' % (j, e[0], e[1] + height, e[2], t[0], t[1] + 1.0, t[2]))
    return ';'.join(out)


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('gltf')
    ap.add_argument('--n', type=int, default=8)
    ap.add_argument('--road', default=ROAD)
    ap.add_argument('--height', type=float, default=2.2)
    ap.add_argument('--ai', default=None, help='a Forza AI line (.geo): cameras along it instead of the road textures')
    a = ap.parse_args()
    print(views_ai(a.ai, a.n, a.height) if a.ai else views(a.gltf, a.n, a.road, a.height))
