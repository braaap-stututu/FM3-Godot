"""An import's FM3 collision (.col) from its own scene (2026-12-17; IMPORT-INGAME.md), for games whose collision we
do not read (Sega GT Online, GT4, PGR3 / PGR4 so far).

    python tools/import_col.py <scene.gltf> <out.col> [--road <regex>] [--json <out.json>]

Surfaces (FM3's surfaceTypes.xml numbers, fm3_col.SURFACES):
  road     materials whose base texture's file name matches --road (default import_views.ROAD: road / romen / asphalt
           / tarmac) and that lie flat (|n.y| > 0.5): 0 Asphalt
  ground   every other face lying flat: 2 Grass
  walls    steep faces (|n.y| <= 0.5): 4 ConcreteBarrier (buildings, barriers, banks)
  left out the sky (import_ao.is_sky), FM3's added environment (import_env), cars, foliage cards (extras fm3_foliage)
           and water (fm3_water: no ground there, the generator's walls stop at its edge)
Coordinates: the game's = (glTF x, y, -z) (the viewer mirrors the game's z, LIVE.md).
--json: the road / ground / wall triangle counts and the bounds, for the docs.
"""
import argparse
import json
import os
import re
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fm3_col  # noqa: E402
import import_ao  # noqa: E402
from import_views import ROAD  # noqa: E402

COMP = {5120: np.int8, 5121: np.uint8, 5122: np.int16, 5123: np.uint16, 5125: np.uint32, 5126: np.float32}
NCOMP = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4, 'MAT4': 16}
import_ao.COMP, import_ao.NCOMP = COMP, NCOMP


def scene_triangles(path, road=ROAD):
    """(P (m,3,3) game coordinates, surface (m,)) of the scene's collidable faces."""
    g = json.load(open(path, encoding='utf-8'))
    b = open(os.path.join(os.path.dirname(path), g['buffers'][0]['uri']), 'rb').read()
    rx = re.compile(road, re.I)
    imgs = g.get('images', [])
    texs = g.get('textures', [])

    def tex_name(m):
        ti = m.get('pbrMetallicRoughness', {}).get('baseColorTexture', {}).get('index')
        if ti is None or ti >= len(texs) or texs[ti].get('source') is None:
            return ''
        return os.path.basename(imgs[texs[ti]['source']].get('uri', ''))
    mats = g.get('materials', [])
    skip_mat = set()
    road_mat = set()
    for i, m in enumerate(mats):
        ex = m.get('extras', {})
        if ex.get('fm3_foliage') or ex.get('fm3_water') or ex.get('fm3_env') or 'KHR_materials_unlit' in m.get('extensions', {}):
            skip_mat.add(i)
        if rx.search(tex_name(m)) or rx.search(m.get('name', '')):
            road_mat.add(i)
    Ps, Ss = [], []
    for ni, M in import_ao.world_nodes(g):
        nd = g['nodes'][ni]
        if 'mesh' not in nd:
            continue
        name = nd.get('name', '')
        if import_ao.is_sky(name) or import_ao.is_car(name) or 'fm3_env' in nd.get('extras', {}):
            continue
        for pr in g['meshes'][nd['mesh']]['primitives']:
            if pr.get('mode', 4) != 4 or pr.get('material') in skip_mat or 'indices' not in pr:
                continue
            V = import_ao.read_accessor(g, b, pr['attributes']['POSITION']).astype(np.float64)
            V = V @ M[:3, :3].T + M[:3, 3]
            I = import_ao.read_accessor(g, b, pr['indices']).astype(np.int64).reshape(-1, 3)
            P = V[I]
            P[:, :, 2] *= -1  # (glTF -> the game's z)
            P = P[:, [0, 2, 1]]  # (the mirror turns the winding: corners swapped back)
            FN = np.cross(P[:, 1] - P[:, 0], P[:, 2] - P[:, 0])
            ny = FN[:, 1] / np.maximum(np.linalg.norm(FN, axis=1), 1e-12)
            flat = np.abs(ny) > 0.5
            S = np.where(flat, 0 if pr.get('material') in road_mat else 2, 4)
            Ps.append(P)
            Ss.append(S)
    return np.concatenate(Ps), np.concatenate(Ss)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('gltf')
    ap.add_argument('out')
    ap.add_argument('--road', default=ROAD)
    ap.add_argument('--json')
    a = ap.parse_args()
    P, S = scene_triangles(a.gltf, a.road)
    r = fm3_col.write(a.out, P, S)
    counts = {fm3_col.SURFACES[s]: int((S == s).sum()) for s in sorted(set(S.tolist()))}
    print('%s: %s; %s' % (a.out, r, counts))
    if a.json:
        json.dump({'surfaces': counts, 'col': r}, open(a.json, 'w', newline='\n'), indent=1)


if __name__ == '__main__':
    main()
