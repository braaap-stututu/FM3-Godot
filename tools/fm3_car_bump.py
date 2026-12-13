"""The cockpits' bump maps (2026-12-13): the second UV of every cockpit_bump_* mesh added to the built car library (TEXCOORD_2, which
Godot reads as CUSTOM0), and the normal maps as pictures. Once per PC, after fm3_car_library.py:

    python tools/fm3_car_bump.py <FM3-files>\\game\\Media\\Cars <out\\cars> [car ...]

The maps: Cars/Shared's <name>_NRM.xds, or the car's own <name>_nrm.xds (out/cars/<car>_tex/nrm_<name>.png, out/cars/nrm/<name>.png).
The vertex's second UV is the half-float pair at byte 12 (stride 40), as the cabin's vertex shader passes it on (o4.zw).
"""
import json
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fir_read as fr  # noqa: E402
import fm3_carbin  # noqa: E402
import fm3_tex  # noqa: E402

MAPS = ('leather', 'leather2', 'leather3', 'plastic', 'plastic2', 'plastic3', 'stitches')


def picture(src, dst):
    im = fm3_tex.load_xds(src)
    if im is None:
        return False
    im = np.asarray(im).astype(np.uint8).copy()
    im[..., 3] = 255
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    fr.write_png(dst, im.shape[1], im.shape[0], im.tobytes())
    return True


def find(d, name):
    return next((os.path.join(d, f) for f in os.listdir(d) if f.lower() == name.lower()), None)


def car_uv(car, cdir, gltf):
    """(meshes given their second UV, meshes not found)."""
    f = find(cdir, car + '_cockpit.carbin')
    if f is None:
        return 0, 0
    cb = fm3_carbin.parse(open(f, 'rb').read())
    secs = []
    for p in cb['parts']:
        if any(m['lod'] == 0 for m in p['meshes']):
            v = fm3_carbin.vertices(p, lod0=True)
            if v is not None and 'uv1' in v:
                secs.append((p['name'], (v['xyzw'][:, :3] * v['xyzw'][:, 3:4] + p['origin']).astype(np.float32), v['uv1'].astype(np.float32)))
    d = json.load(open(gltf))
    binf = os.path.join(os.path.dirname(gltf), d['buffers'][0]['uri'])
    size = d['buffers'][0]['byteLength']
    add, seen, n, miss, changed = [], {}, 0, 0, False
    with open(binf, 'rb') as h:
        for m in d['meshes']:
            if '_cockpit_bump' not in m['name']:
                continue
            for pr in m['primitives']:
                a = pr['attributes']
                if 'TEXCOORD_2' in a:
                    n += 1
                    continue
                ac = d['accessors'][a['POSITION']]
                bv = d['bufferViews'][ac['bufferView']]
                h.seek(bv.get('byteOffset', 0) + ac.get('byteOffset', 0))
                P = np.frombuffer(h.read(12 * ac['count']), '<f4').reshape(-1, 3)
                s = next((i for i, q in enumerate(secs) if len(q[1]) == len(P) and np.abs(np.nan_to_num(q[1]) - P).max() < 1e-3), None)
                if s is None:
                    miss += 1
                    continue
                if s not in seen:
                    u = np.nan_to_num(secs[s][2], nan=0.0, posinf=0.0, neginf=0.0)
                    d['bufferViews'].append({'buffer': 0, 'byteOffset': size, 'byteLength': u.nbytes, 'target': 34962})
                    d['accessors'].append({'bufferView': len(d['bufferViews']) - 1, 'componentType': 5126, 'count': len(u), 'type': 'VEC2'})
                    add.append(u.tobytes())
                    size += u.nbytes
                    seen[s] = len(d['accessors']) - 1
                a['TEXCOORD_2'] = seen[s]
                n += 1
                changed = True
    if changed:
        with open(binf, 'ab') as h:  # (its end is a multiple of four: floats and 32-bit indices only)
            h.truncate(d['buffers'][0]['byteLength'])
            h.seek(0, 2)
            h.write(b''.join(add))
        d['buffers'][0]['byteLength'] = size
        with open(gltf + '.tmp', 'w', newline='\n') as h:
            json.dump(d, h, separators=(',', ':'))
        os.replace(gltf + '.tmp', gltf)
    return n, miss


def main():
    cars, out = sys.argv[1:3]
    shared = os.path.join(cars, 'Shared')
    for m in MAPS:
        f = find(shared, m + '_NRM.xds')
        print(m, 'shared:', bool(f) and picture(f, os.path.join(out, 'nrm', m + '.png')))
    tot = [0, 0, 0, 0]
    for c in sys.argv[3:] or sorted(os.listdir(cars)):
        g = os.path.join(out, c + '.gltf')
        cdir = os.path.join(cars, c)
        if not os.path.exists(g) or not os.path.isdir(cdir):
            continue
        try:
            n, miss = car_uv(c, cdir, g)
        except Exception as e:  # (one odd file does not stop the rest)
            print(c, 'failed:', repr(e))
            continue
        own = 0
        for m in MAPS:
            f = find(cdir, m + '_nrm.xds')
            if f and picture(f, os.path.join(out, c + '_tex', 'nrm_%s.png' % m)):
                own += 1
        tot = [tot[0] + 1, tot[1] + n, tot[2] + miss, tot[3] + own]
        if miss or sys.argv[3:]:
            print(c, n, 'meshes,', miss, 'not found,', own, 'own maps')
    print('%d cars, %d bump meshes with their UV, %d not found, %d own maps' % tuple(tot))


if __name__ == '__main__':
    main()
