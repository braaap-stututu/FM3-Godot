"""import_env.py: give an imported track (out/imports/world/*.gltf) an FM3 track's sky and light (2026-12-16).

    python tools/import_env.py <import.gltf> --from <fm3 scene> [--keep-track-json] [--sun elev,azim]

FM3 tracks get their look from three things the imports lack: the sky dome (meshes named skydome_*, drawn with the
game's sky formula from their fm3_sky_* extras), the sun (a KHR_lights_punctual directional node, the shadows' and the
glare's direction) and <scene>_track.json (TrackSettings: DarkColor / LightColor for the baked light, ShadowColor, SH,
Tone = the exposure and tone curve, Fog, Sun = the glare). This copies all three from an FM3 scene in out/world
(--from silverstone) into the import: the dome's meshes, materials and textures are appended to the import's glTF and
.bin (the .bin grows by the dome's few hundred kB; a second run first removes what the first added), the sun node is
replaced, and <import>_track.json is written (--keep-track-json: only the keys the import's own file lacks).
--sun elev,azim (degrees) turns the sun (the glare's position too) away from the donor's.
Also marks the alpha-tested green materials as foliage (extras fm3_foliage: lit as FM3's tree cards, mark_foliage).
"""
import argparse
import json
import math
import os
import shutil
import sys

import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TAG = 'fm3_env'  # extras key on everything this tool adds


def _load(path):
    g = json.load(open(path, encoding='utf-8'))
    return g


def _strip_previous(g):
    """Remove the nodes / meshes / materials / textures / images a previous run added (marked TAG). Only trailing
    entries are added by this tool, so removing them keeps every other index valid."""
    def tagged(x):
        return isinstance(x, dict) and TAG in x.get('extras', {})
    for key in ('nodes', 'meshes', 'materials', 'textures', 'images', 'accessors', 'bufferViews', 'samplers'):
        lst = g.get(key, [])
        while lst and tagged(lst[-1]):
            lst.pop()
    for sc in g.get('scenes', []):
        sc['nodes'] = [n for n in sc['nodes'] if n < len(g['nodes'])]
    ext = g.get('extensions', {}).get('KHR_lights_punctual')
    if ext:
        ext['lights'] = [l for l in ext['lights'] if TAG not in l.get('extras', {})]
        if not ext['lights']:
            del g['extensions']['KHR_lights_punctual']
    if g.get('extras', {}).get(TAG):
        g['buffers'][0]['byteLength'] = g['extras'][TAG]['bin_len']


def mark_foliage(g, base_dir):
    """Mark the foliage among the alpha-tested materials (extras fm3_foliage: the viewer lights them as FM3's tree cards,
    fm3_import.gdshaderinc): the opaque texels' mean colour green-dominant (G above R and B by 4 %) and not grey
    (saturation > 0.12). Leafless or autumn trees are missed; green fences / signs would be taken (none seen)."""
    from PIL import Image
    n = 0
    for m in g['materials']:
        t = m.get('pbrMetallicRoughness', {}).get('baseColorTexture')
        ex = m.setdefault('extras', {})
        ex.pop('fm3_foliage', None)
        if not t or m.get('alphaMode') != 'MASK':
            continue
        try:
            im = Image.open(os.path.join(base_dir, g['images'][g['textures'][t['index']]['source']]['uri']))
            a = np.asarray(im.convert('RGBA').resize((32, 32)), np.float32) / 255
        except (OSError, KeyError, IndexError):
            continue
        op = a[..., 3] > 0.5
        if op.sum() < 20:
            continue
        r, gg, b = a[..., :3][op].mean(0)
        sat = (max(r, gg, b) - min(r, gg, b)) / max(max(r, gg, b), 1e-3)
        if gg > 1.04 * r and gg > 1.04 * b and sat > 0.12:
            ex['fm3_foliage'] = True
            n += 1
    return n


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('gltf')
    ap.add_argument('--from', dest='donor', required=True, help='FM3 scene name in out/world (silverstone, amalfi ...)')
    ap.add_argument('--keep-track-json', action='store_true')
    ap.add_argument('--sun', default=None, help='elev,azim degrees (default: the donor\'s sun)')
    ap.add_argument('--no-sky', action='store_true', help='keep the import\'s own sky (only the light and track.json)')
    ap.add_argument('--keep-sun', action='store_true',
                    help='keep the import\'s own sun node (its baked light agrees with it; the donor\'s glare is left out)')
    ap.add_argument('--gain', type=float, default=None, help='ImportAlbedoGain (default: computed, see below)')
    ap.add_argument('--water-plane', type=float, default=None,
                    help='height (glTF y): add a stand-in water quad under the whole import (its water is not in the files)')
    ap.add_argument('--water-col', default='0.20,0.24,0.25', help='the stand-in water\'s colour, gamma r,g,b')
    ap.add_argument('--water-refl', default='0.46,0.53,0.56',
                    help='its reflection colour at grazing angles, gamma r,g,b (FM3\'s open sea: 0.62,0.80,0.82)')
    a = ap.parse_args()

    ip = os.path.abspath(a.gltf)
    dp = os.path.join(ROOT, 'out', 'world', a.donor + '.gltf')
    g = _load(ip)
    d = _load(dp)
    _strip_previous(g)
    ibin = os.path.join(os.path.dirname(ip), g['buffers'][0]['uri'])
    bin_len = g['buffers'][0]['byteLength']
    g.setdefault('extras', {})[TAG] = {'donor': a.donor, 'bin_len': bin_len}
    dbin = open(os.path.join(os.path.dirname(dp), d['buffers'][0]['uri']), 'rb').read()
    tex_dir = os.path.splitext(os.path.basename(ip))[0] + '_tex'
    os.makedirs(os.path.join(os.path.dirname(ip), tex_dir), exist_ok=True)
    out = bytearray()

    def tag(x):
        x.setdefault('extras', {})[TAG] = True
        return x

    def copy_accessor(ai):
        acc = dict(d['accessors'][ai])
        bv = d['bufferViews'][acc['bufferView']]
        comp = {5120: 1, 5121: 1, 5122: 2, 5123: 2, 5125: 4, 5126: 4}[acc['componentType']]
        ncomp = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4, 'MAT4': 16}[acc['type']]
        stride = bv.get('byteStride', comp * ncomp)
        start = bv.get('byteOffset', 0) + acc.get('byteOffset', 0)
        n = acc['count']
        raw = b''.join(dbin[start + i * stride:start + i * stride + comp * ncomp] for i in range(n)) \
            if stride != comp * ncomp else dbin[start:start + n * comp * ncomp]
        while (bin_len + len(out)) % 4:
            out.append(0)
        view = tag({'buffer': 0, 'byteOffset': bin_len + len(out), 'byteLength': len(raw)})
        if bv.get('target'):
            view['target'] = bv['target']
        out.extend(raw)
        g['bufferViews'].append(view)
        acc['bufferView'] = len(g['bufferViews']) - 1
        acc.pop('byteOffset', None)
        g['accessors'].append(tag(acc))
        return len(g['accessors']) - 1

    img_map, tex_map, mat_map = {}, {}, {}

    def copy_texture(ti):
        if ti in tex_map:
            return tex_map[ti]
        t = dict(d['textures'][ti])
        si = t['source']
        if si not in img_map:
            im = dict(d['images'][si])
            src = os.path.join(os.path.dirname(dp), im['uri'])
            name = 'env_' + a.donor + '_' + os.path.basename(im['uri'])
            shutil.copyfile(src, os.path.join(os.path.dirname(ip), tex_dir, name))
            im['uri'] = tex_dir + '/' + name
            g.setdefault('images', []).append(tag(im))
            img_map[si] = len(g['images']) - 1
        t['source'] = img_map[si]
        if 'sampler' in t:
            g.setdefault('samplers', []).append(tag(dict(d['samplers'][t['sampler']])))
            t['sampler'] = len(g['samplers']) - 1
        g.setdefault('textures', []).append(tag(t))
        tex_map[ti] = len(g['textures']) - 1
        return tex_map[ti]

    def copy_material(mi):
        if mi in mat_map:
            return mat_map[mi]
        m = json.loads(json.dumps(d['materials'][mi]))
        pb = m.get('pbrMetallicRoughness', {})
        if 'baseColorTexture' in pb:
            pb['baseColorTexture']['index'] = copy_texture(pb['baseColorTexture']['index'])
        m.setdefault('extras', {})[TAG] = True
        g['materials'].append(m)
        mat_map[mi] = len(g['materials']) - 1
        return mat_map[mi]

    root_nodes = g['scenes'][g.get('scene', 0)]['nodes']
    if not a.no_sky:
        # the import's own sky dome (if any) is replaced: its nodes are renamed so the viewer no longer keeps them
        # on the camera, and hidden by a zero scale
        for n in g['nodes']:
            if n.get('name', '').startswith('skydome_') and TAG not in n.get('extras', {}):
                n['name'] = 'own' + n['name']
                n['scale'] = [0.0, 0.0, 0.0]
        nsky = 0
        for n in d['nodes']:
            if not n.get('name', '').startswith('skydome_'):
                continue
            mesh = json.loads(json.dumps(d['meshes'][n['mesh']]))
            for p in mesh['primitives']:
                p['attributes'] = {k: copy_accessor(v) for k, v in p['attributes'].items()}
                p['indices'] = copy_accessor(p['indices'])
                p['material'] = copy_material(p['material'])
            g['meshes'].append(tag(mesh))
            nn = tag({'name': n['name'], 'mesh': len(g['meshes']) - 1, 'translation': [0.0, 0.0, 0.0]})
            g['nodes'].append(nn)
            root_nodes.append(len(g['nodes']) - 1)
            nsky += 1
    nwater = 0
    if a.water_plane is not None:
        # a stand-in water surface (--water-plane height): one quad under the whole import, drawn by the viewer's sea
        # shader (extras fm3_water, waves in world space, so no UVs). For imports whose water is not in the files we
        # read (PGR4 St Petersburg: no 0x139 material, nothing under the Neva and the canals, banks down to y 98);
        # where the import has ground, the ground hides the plane.
        lo, hi = np.full(3, 1e9), np.full(3, -1e9)
        for n in g['nodes']:
            if 'mesh' not in n or TAG in n.get('extras', {}) or n.get('name', '').startswith(('skydome_', 'ownskydome_')):
                continue
            t = np.array(n.get('translation', [0.0, 0.0, 0.0]))
            for p in g['meshes'][n['mesh']]['primitives']:
                acc = g['accessors'][p['attributes']['POSITION']]
                if 'min' in acc:
                    lo = np.minimum(lo, np.array(acc['min']) + t)
                    hi = np.maximum(hi, np.array(acc['max']) + t)
        y = a.water_plane
        P = np.array([[lo[0], y, lo[2]], [hi[0], y, lo[2]], [hi[0], y, hi[2]], [lo[0], y, hi[2]]], dtype=np.float32)
        N = np.tile(np.array([0, 1, 0], dtype=np.float32), (4, 1))
        idx = np.array([0, 2, 1, 0, 3, 2], dtype=np.uint32)  # counter-clockwise seen from above (+y)

        def put(raw, target):
            while (bin_len + len(out)) % 4:
                out.append(0)
            g['bufferViews'].append(tag({'buffer': 0, 'byteOffset': bin_len + len(out), 'byteLength': len(raw),
                                         'target': target}))
            out.extend(raw)
            return len(g['bufferViews']) - 1
        g['accessors'].append(tag({'bufferView': put(P.tobytes(), 34962), 'componentType': 5126, 'count': 4,
                                   'type': 'VEC3', 'min': P.min(0).tolist(), 'max': P.max(0).tolist()}))
        pa = len(g['accessors']) - 1
        g['accessors'].append(tag({'bufferView': put(N.tobytes(), 34962), 'componentType': 5126, 'count': 4, 'type': 'VEC3'}))
        na = len(g['accessors']) - 1
        g['accessors'].append(tag({'bufferView': put(idx.tobytes(), 34963), 'componentType': 5125, 'count': 6, 'type': 'SCALAR'}))
        ia = len(g['accessors']) - 1
        import pgr4_tex  # (the generated tileable wave normal map, as the PGR cities' water)
        wpath = os.path.join(os.path.dirname(ip), tex_dir, 'env_water_normal.png')
        pgr4_tex.wave_normal(wpath)
        g.setdefault('images', []).append(tag({'uri': tex_dir + '/env_water_normal.png'}))
        g.setdefault('textures', []).append(tag({'source': len(g['images']) - 1}))
        col = [float(c) for c in a.water_col.split(',')]
        g['materials'].append(tag({'name': 'env_water_plane', 'normalTexture': {'index': len(g['textures']) - 1},
                                   'pbrMetallicRoughness': {'baseColorFactor': col + [1.0], 'metallicFactor': 0.0},
                                   'extras': {'fm3_water': True, 'fm3_water_col': col,
                                              'fm3_water_refl': [float(c) for c in a.water_refl.split(',')]}}))
        g['materials'][-1]['extras'][TAG] = True
        g['meshes'].append(tag({'name': 'env_water_plane', 'primitives': [
            {'attributes': {'POSITION': pa, 'NORMAL': na}, 'indices': ia, 'material': len(g['materials']) - 1}]}))
        g['nodes'].append(tag({'name': 'env_water_plane', 'mesh': len(g['meshes']) - 1}))
        root_nodes.append(len(g['nodes']) - 1)
        nwater = 1
    own_sun = a.keep_sun and any('KHR_lights_punctual' in n.get('extensions', {}) for n in g['nodes'] if TAG not in n.get('extras', {}))
    if not own_sun:
        # the sun: the donor's directional light node (its matrix), or --sun
        sun_d = next((n for n in d['nodes'] if 'KHR_lights_punctual' in n.get('extensions', {})), None)
        light = dict(d['extensions']['KHR_lights_punctual']['lights'][sun_d['extensions']['KHR_lights_punctual']['light']])
        for n in g['nodes']:  # the import's own suns go
            if 'KHR_lights_punctual' in n.get('extensions', {}):
                del n['extensions']['KHR_lights_punctual']
        g.setdefault('extensions', {}).setdefault('KHR_lights_punctual', {'lights': []})
        g['extensions']['KHR_lights_punctual']['lights'].append(tag(light))
        li = len(g['extensions']['KHR_lights_punctual']['lights']) - 1
        M = np.array(sun_d['matrix'], dtype=float).reshape(4, 4).T  # column-major
        if a.sun:
            el, az = (math.radians(float(x)) for x in a.sun.split(','))
            fwd = -np.array([math.cos(el) * math.sin(az), math.sin(el), math.cos(el) * math.cos(az)])  # light travels
            z = -fwd
            x = np.cross([0, 1, 0], z)
            x /= np.linalg.norm(x)
            y = np.cross(z, x)
            M = np.eye(4)
            M[:3, 0], M[:3, 1], M[:3, 2] = x, y, z
        g['nodes'].append(tag({'name': 'sun', 'matrix': M.T.reshape(-1).tolist(),
                               'extensions': {'KHR_lights_punctual': {'light': li}}}))
        root_nodes.append(len(g['nodes']) - 1)
    for k in ('KHR_lights_punctual', 'KHR_materials_unlit'):
        if k not in g.setdefault('extensionsUsed', []):
            g['extensionsUsed'].append(k)

    # the .bin: cut back to the import's own data, then the dome appended
    with open(ibin, 'r+b') as f:
        f.truncate(bin_len)
        f.seek(bin_len)
        f.write(out)
    g['buffers'][0]['byteLength'] = bin_len + len(out)
    nfol = mark_foliage(g, os.path.dirname(ip))
    json.dump(g, open(ip, 'w', encoding='utf-8', newline='\n'))

    # track.json: the donor's TrackSettings (the glare's texture copied beside the import)
    tj = json.load(open(os.path.join(ROOT, 'out', 'world', a.donor + '_track.json'), encoding='utf-8'))
    if 'Sun' in tj and 'texture' in tj['Sun']:
        src = os.path.join(ROOT, 'out', 'world', tj['Sun']['texture'])
        name = 'env_' + a.donor + '_' + os.path.basename(src)
        shutil.copyfile(src, os.path.join(os.path.dirname(ip), tex_dir, name))
        tj['Sun']['texture'] = tex_dir + '/' + name
        if a.sun or own_sun:
            tj.pop('Sun')  # (the glare's billboard sits where the donor's sun was)
    if 'RoadTex' in tj:
        tj.pop('RoadTex')  # (the donor's road texture: FM3 road shaders only)
    own = os.path.splitext(ip)[0] + '_track.json'
    if a.keep_track_json and os.path.exists(own):
        mine = json.load(open(own, encoding='utf-8'))
        for k, v in tj.items():
            mine.setdefault(k, v)
        tj = mine
    tj['env_from'] = a.donor
    # ImportAlbedoGain (--gain, optional): a factor on the import's albedo in FM3's light. Not computed: a gain that put
    # the sunlit ground at the import's own game's brightness (1 / (LightColor x min(1, LightAmbient + sin(sun elev))))
    # left London at mean 55 and Macau at 88 on screen where FM3's own tracks show 94-158 with 5-19 % of pixels clipped
    # (Sebring, Silverstone, Laguna Seca: clipping is part of FM3's look); without it 73 / 136 (2026-12-17).
    if a.gain is not None:
        tj['ImportAlbedoGain'] = a.gain
    json.dump(tj, open(own, 'w', encoding='utf-8', newline='\n'), indent=1)
    print('%s: sky dome %s, sun %s, track.json from %s (+%d bytes in the .bin), %d foliage materials%s' % (
        os.path.basename(ip), 'kept' if a.no_sky else '%d meshes' % nsky, a.sun or 'the donor\'s', a.donor, len(out), nfol,
        ', water plane at y %g' % a.water_plane if nwater else ''))


if __name__ == '__main__':
    main()
