"""import_albedo.py: how bright a scene's textures are, weighted by the surface they cover (2026-12-17).

    python tools/import_albedo.py <scene.gltf> [...]

FM3 authors its track textures for its lighting, which doubles them (lerp(DarkColor, LightColor ~2, lightmap ~0.7 in
the sun)); other games author for a lighting that adds up to ~1 at most. The ratio of the two medians is the gain an
import's albedo needs under FM3's formula (tools/import_env.py writes it as ImportAlbedoGain). Prints the area-weighted
percentiles of the opaque textured materials' mean luminance (gamma values, 0..1).
"""
import json
import os
import sys

import numpy as np
from PIL import Image


def albedo_stats(path, sample=600):
    g = json.load(open(path, encoding='utf-8'))
    b = open(os.path.join(os.path.dirname(path), g['buffers'][0]['uri']), 'rb').read()
    lum_cache, w, v = {}, [], []
    mats = g.get('materials', [])
    for n in g['nodes']:
        if 'mesh' not in n or 'sky' in n.get('name', '').lower():
            continue
        for pr in g['meshes'][n['mesh']]['primitives']:
            m = mats[pr['material']] if 'material' in pr else {}
            t = m.get('pbrMetallicRoughness', {}).get('baseColorTexture')
            if not t or m.get('alphaMode') == 'BLEND':
                continue
            ti = t['index']
            if ti not in lum_cache:
                try:
                    im = Image.open(os.path.join(os.path.dirname(path), g['images'][g['textures'][ti]['source']]['uri']))
                    a = np.asarray(im.convert('RGBA').resize((32, 32)), np.float32) / 255
                    op = a[..., 3] > 0.5
                    lum_cache[ti] = float((a[..., :3][op] @ [0.2126, 0.7152, 0.0722]).mean()) if op.any() else None
                except (OSError, KeyError):
                    lum_cache[ti] = None
            if lum_cache[ti] is None:
                continue
            ia = g['accessors'][pr['indices']]
            w.append(ia['count'])  # (triangles as the weight: cheaper than areas, close enough for a median)
            v.append(lum_cache[ti])
    w, v = np.array(w, float), np.array(v)
    o = np.argsort(v)
    c = np.cumsum(w[o]) / w.sum()
    return {p: float(v[o][np.searchsorted(c, p / 100)]) for p in (25, 50, 75)}


if __name__ == '__main__':
    for p in sys.argv[1:]:
        print(os.path.basename(p), {k: round(x, 3) for k, x in albedo_stats(p).items()})
