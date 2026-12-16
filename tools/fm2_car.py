"""fm2_car.py: a Forza Motorsport 2 car (Media\\cars\\<car>.zip) as glTF for our Godot viewer (2026-12-16).

    python tools/fm2_car.py [--media "G:\\racing games\\FM2\\game\\Media"] [--car acu_42_nsx_02] [--lod 1]
                            [--work <work\\fm2\\<car>>] [--out <out\\imports\\cars\\fm2_<car>.gltf>]

The zip (plain Deflate) is extracted once into the work folder. Writes <out>.gltf / .bin and the textures as PNG in
<out>_tex. Car space as our FM3 cars (out\\cars\\<CAR>.gltf: metres, x right, y up, the nose towards -z, the origin on
the centre line at the body's floor; no axis flip, as fm3_car.py). The body only: FM2 keeps the wheels, brakes and the
driver elsewhere (not in the car zip). Format notes: FM2-IMPORT.md.

.carbin (FM2, ModelSettings version 713 / 714; big-endian), as read here:
  parts      found by name: u32 length + ASCII name followed by the part's vertex-buffer header (u32 2, u32 1, u32 0,
             u32 60 = version, flags (1: data elsewhere), count 0, stride). Before the name: u32 713 / 714, f32 origin[3],
             min[3], max[3] (min = -max), ... Then u32 1, u32 mesh count, meshes
  mesh       u32 1, u32 3, material name (u32 length + ASCII), u32 primitive (6 = strip, 0xFFFF restart), u32 LOD (1..5),
             u32 3, u32 index count, u32 index size (2), indices (part-local)
  vertices   after the last part, two pools (u32 2, u32 1, u32 count, u32 stride 60, [u32 0xDECAF between them], data)
             holding every part's vertices back to back, 19,487 here (4,063 + 15,424); the parts' order in the pool
             is not the file's order: found by fitting each part's vertex range inside its bounds (unique on this car)
  vertex     60 bytes: 0 half4 position (car space = origin + xyz * w), 8 UV0 (2 x u16: (v - 32768) / 1310.72, i.e.
             signed normalised x 25, wrapped), 12 zero, 16 normal (11:11:10 signed, x in the low bits, as FM3's car
             vertex), 20 damage (11:11:10, 0x3FF = does not move, as FM3), 24..59 not decoded
"""
import argparse
import json
import os
import re
import sqlite3
import struct
import sys
import zipfile

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fm2_gltf  # noqa: E402
import fm3_tex  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, '..', '..'))
UV_SCALE = 1.0 / 1310.72

# material name -> (rgba, alpha mode) for the untextured ones (as fm3_car.py's FM3 export of the same car), or the
# texture file ('nodamage' / 'Lights') with an alpha mode
FLAT = {'frame': (0.03, 0.03, 0.032, 1), 'bumper_frame': (0.025, 0.025, 0.027, 1), 'black': (0.015, 0.015, 0.016, 1),
        'plastic2': (0.02, 0.02, 0.021, 1), 'chrome': (0.62, 0.62, 0.63, 1), 'rubber_trim': (0.007, 0.007, 0.007, 1),
        'weatherstrip': (0.02, 0.02, 0.02, 1), 'undercarriage': (0.03, 0.03, 0.03, 1),
        'black_glass': (0.01, 0.01, 0.012, 1), 'grille1': (0.02, 0.02, 0.02, 1)}
GLASS = {'window': (0.006, 0.016, 0.03, 0.5), 'glass': (0.006, 0.016, 0.03, 0.5),
         'detail_glass_clear': (0.9, 0.9, 0.9, 0.25), 'detail_glass_red': (0.6, 0.0, 0.0, 0.7),
         'detail_glass_amber': (0.8, 0.4, 0.0, 0.7)}
LIGHTS = ('tail_light', 'reverse_light', 'textured_reflector')
MASKED = ('badge', 'liveryBadge')


# FM2's database marks livery cars (Data_Car.HasLivery, the livery opaque over the whole body) with this colour: a
# placeholder that never shows
LIVERY_PLACEHOLDER = 0xFF0090


def car_colours(db, car):
    """[(sequence, (r, g, b) 0..1, metallic)] from FM2's Media\\DB\\gamedb.slt (Data_Car.MediaName -> Combo_Colors, the
    same tables as FM3 / FM4; RGB = 0xRRGGBB, checked on the Ferraris: c00000 / ff0001 first)."""
    if not os.path.exists(db):
        return []
    c = sqlite3.connect('file:' + db + '?mode=ro', uri=True)
    try:
        row = c.execute('select Id from Data_Car where lower(MediaName) = lower(?)', (car,)).fetchone()
        if not row:
            return []
        return [(int(q), (((v >> 16) & 255) / 255.0, ((v >> 8) & 255) / 255.0, (v & 255) / 255.0), int(m), int(v))
                for q, v, m in c.execute('select Sequence, RGB, Metallic from Combo_Colors where Ordinal = ? '
                                         'order by Sequence', (row[0],))]
    finally:
        c.close()


def paint_over(img, rgb):
    """The body's albedo: nodamage's alpha is the livery / badge layer over the paint (0 = plain paint, as FM3's
    car_library paint_mat), here composited over the paint colour itself (the viewer has no paint shader for imports)."""
    a = img[..., 3:4].astype(np.float32) / 255.0
    paint = np.array(rgb, np.float32) * 255.0
    return np.clip(img[..., :3] * a + paint * (1.0 - a) + 0.5, 0, 255).astype(np.uint8)


def extract(zip_path, work):
    if os.path.isdir(work) and any(f.lower().endswith('.carbin') for f in os.listdir(work)):
        return
    os.makedirs(work, exist_ok=True)
    print('extracting %s -> %s' % (zip_path, work))
    with zipfile.ZipFile(zip_path) as z:
        z.extractall(work)


def strip_triangles(I, restart=0xFFFF):
    out = []
    run = []
    for v in list(I) + [restart]:
        if v == restart:
            for k in range(len(run) - 2):
                a, b, c = run[k], run[k + 1], run[k + 2]
                if k & 1:
                    a, b = b, a
                if a != b and b != c and a != c:
                    out.append((a, b, c))
            run = []
        else:
            run.append(int(v))
    return np.array(out, np.int64).reshape(-1, 3)


def find_headers(d):
    """Every part header: u32 713 / 714, then f32 origin[3], min[3], max[3] with min = -max, at any byte offset."""
    out = []
    for m in re.finditer(rb'\x00\x00\x02[\xc9\xca]', d):
        b = m.start()
        if b + 40 > len(d):
            continue
        f = np.array(struct.unpack_from('>9f', d, b + 4))
        if np.all(np.isfinite(f)) and np.abs(f).max() < 20 and np.all(f[6:9] > 0) and \
                np.allclose(f[3:6], -f[6:9], atol=1e-4):
            out.append(f)
    return out


def read_carbin(path):
    """{'parts': [{'name', 'origin', 'half', 'meshes': [(material, lod, prim, indices)], 'nv'}], 'pool': (n, 60) u8}."""
    d = open(path, 'rb').read()
    parts, last, heads = [], 0, None
    for m in re.finditer(rb'[A-Za-z][A-Za-z0-9_]{2,40}', d):
        s = m.start()
        if s < 4 or struct.unpack_from('>I', d, s - 4)[0] != len(m.group()):
            continue
        p = s + len(m.group())
        if p + 24 > len(d) or struct.unpack_from('>4I', d, p) != (2, 1, 0, 60):
            continue
        name = m.group().decode()
        # the part headers in file order (any alignment): the k-th part takes the k-th header. A part's header is not
        # always just before its name (chr_me412_05: the glass pieces' headers sit inside the previous parts' data)
        if heads is None:
            heads = find_headers(d)
        if len(parts) >= len(heads):
            raise ValueError('part %s: no header left' % name)
        head = heads[len(parts)]
        n_mesh = struct.unpack_from('>I', d, p + 20)[0]
        p += 24
        meshes = []
        for _ in range(n_mesh):
            _, _, L = struct.unpack_from('>3I', d, p)
            mat = d[p + 12:p + 12 + L].decode()
            p += 12 + L
            prim, lod, _, n, size = struct.unpack_from('>5I', d, p)
            p += 20
            meshes.append((mat, lod, prim, np.frombuffer(d[p:p + n * size], '>u2' if size == 2 else '>u4').astype(np.int64)))
            p += n * size
        restart = 0xFFFF
        nv = max(int(I[I != restart].max()) for *_, I in meshes) + 1
        parts.append({'name': name, 'origin': head[:3], 'half': head[6:9], 'meshes': meshes, 'nv': nv})
        last = p
    pool, o = [], last
    while o + 16 <= len(d):
        w = struct.unpack_from('>I', d, o)[0]
        if w == 0xDECAF:
            o += 4
            continue
        v, _, cnt, stride = struct.unpack_from('>4I', d, o)
        if v != 2 or stride != 60:
            break
        o += 16
        if struct.unpack_from('>I', d, o)[0] == 0xDECAF:
            o += 4
        pool.append(np.frombuffer(d[o:o + cnt * stride], np.uint8).reshape(cnt, stride))
        o += cnt * stride
    return {'parts': parts, 'pool': np.concatenate(pool), 'end': o, 'size': len(d)}


def assign_ranges(parts, pool):
    """Each part's start in the vertex pool: the order of the ranges in which every part's vertices lie inside its own
    bounds and the ranges cover the pool exactly (depth-first, parts tried in file order)."""
    H = pool[:, :8].copy().view('>f2').reshape(-1, 4).astype(np.float64)
    X = H[:, :3] * H[:, 3:4]
    total = len(X)
    sys.setrecursionlimit(max(1000, 4 * len(parts) + 100))

    def fits(p, s):
        x = X[s:s + p['nv']]
        return len(x) == p['nv'] and bool(np.all(np.abs(x) <= p['half'] * 1.02 + 2e-3))

    failed = set()

    def solve(s, left, order):
        if not left:
            return order if s == total else None
        if (s, left) in failed:
            return None
        tried = set()
        for i in sorted(left):
            # parts alike (same size and bounds: left / right pairs) are interchangeable here: try one of them
            sig = (parts[i]['nv'], tuple(np.round(parts[i]['half'], 4)), np.isnan(parts[i]['origin'][0]))
            if sig in tried:
                continue
            if fits(parts[i], s):
                tried.add(sig)
                r = solve(s + parts[i]['nv'], left - {i}, order + [i])
                if r:
                    return r
        failed.add((s, left))
        return None
    order = solve(0, frozenset(range(len(parts))), [])
    if order is None:
        raise ValueError('no order of the parts fits the vertex pool')
    s = 0
    for i in order:
        parts[i]['start'] = s
        s += parts[i]['nv']
    return order


def decode_vertices(V, origin):
    H = V[:, :8].copy().view('>f2').reshape(-1, 4).astype(np.float64)
    P = origin + H[:, :3] * H[:, 3:4]
    uv = (V[:, 8:12].copy().view('>u2').reshape(-1, 2).astype(np.float64) - 32768.0) * UV_SCALE
    q = V[:, 16:20].copy().view('>u4').ravel().astype(np.int64)

    def sx(v, b):
        return np.where(v >= (1 << (b - 1)), v - (1 << b), v)
    N = np.stack([sx(q & 2047, 11) / 1023.0, sx((q >> 11) & 2047, 11) / 1023.0, sx(q >> 22, 10) / 511.0], 1)
    N /= np.maximum(np.linalg.norm(N, axis=1, keepdims=True), 1e-9)
    return P, N, uv


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--media', default=r'G:\racing games\FM2\game\Media')
    ap.add_argument('--car', default='acu_42_nsx_02')
    ap.add_argument('--lod', type=int, default=1, help='1 (the most detailed in the file) .. 5')
    ap.add_argument('--colour', type=int, default=0,
                    help="the factory colour (Combo_Colors.Sequence; 0 = the first)")
    ap.add_argument('--paint', help="r,g,b 0..1: the body's paint instead of the database's")
    ap.add_argument('--work')
    ap.add_argument('--out')
    a = ap.parse_args()
    work = a.work or os.path.join(ROOT, 'work', 'fm2', a.car.lower())
    out = a.out or os.path.join(ROOT, 'frame-ir', 'out', 'imports', 'cars', 'fm2_' + a.car.lower() + '.gltf')
    extract(os.path.join(a.media, 'cars', a.car + '.zip'), work)
    cb = next(f for f in os.listdir(work) if f.lower().endswith('.carbin'))
    car = read_carbin(os.path.join(work, cb))
    print('%s: %d parts, %d vertices, read to %d of %d bytes' % (cb, len(car['parts']), len(car['pool']), car['end'],
                                                                  car['size']))
    order = assign_ranges(car['parts'], car['pool'])
    print('pool order:', ' '.join(car['parts'][i]['name'] for i in order))

    G = fm2_gltf.Gltf()
    tex_dir = os.path.splitext(out)[0] + '_tex'
    os.makedirs(tex_dir, exist_ok=True)
    rel = os.path.basename(tex_dir)
    from PIL import Image
    tex = {}
    cols = car_colours(os.path.join(a.media, 'DB', 'gamedb.slt'), a.car)
    with open(os.path.splitext(out)[0] + '_colors.json', 'w', newline='\n') as f:
        json.dump({q: list(rgb) + [m] for q, rgb, m, _ in cols}, f, indent=1)
    pick = next((c for c in cols if c[0] == a.colour), cols[0] if cols else None)
    paint, metal = (0.5, 0.5, 0.5), 0
    if a.paint:
        paint = tuple(float(x) for x in a.paint.split(','))
    elif pick:
        paint, metal = pick[1], pick[2]
        if pick[3] == LIVERY_PLACEHOLDER:
            print('colour %d is the livery placeholder (#%06x): the livery covers the body' % (pick[0], pick[3]))
            paint = (1.0, 1.0, 1.0)
    print('paint: %s metallic %d (%d colours in the database)' % (tuple(round(x, 3) for x in paint), metal, len(cols)))
    for name in ('nodamage', 'Lights'):
        f = next((x for x in os.listdir(work) if x.lower() == name.lower() + '.xds'), None)
        if f:
            img = np.asarray(fm3_tex.load_xds(os.path.join(work, f)), np.uint8)
            Image.fromarray(img).save(os.path.join(tex_dir, name.lower() + '.png'))
            tex[name] = G.image(name, rel + '/' + name.lower() + '.png')
            if name == 'nodamage' and img.shape[2] == 4:
                Image.fromarray(paint_over(img, paint)).save(os.path.join(tex_dir, 'body_paint.png'))
                tex['body'] = G.image('body', rel + '/body_paint.png')
    mats = {}

    def material(mname):
        if mname not in mats:
            if mname in ('body', 'body_2') and 'body' in tex:
                # the paint (database colour) under the livery layer; metallic paints a little glossier
                mats[mname] = G.material(mname + '_paint', texture=tex['body'], rough=0.3 if metal else 0.4,
                                         metallic=0.3 if metal else 0.0)
            elif mname in GLASS:
                mats[mname] = G.material(mname, GLASS[mname], alpha='BLEND', double=True, rough=0.05)
            elif mname in FLAT:
                mats[mname] = G.material(mname, FLAT[mname], rough=0.3 if mname == 'chrome' else 0.6,
                                         metallic=1.0 if mname == 'chrome' else 0.0)
            elif mname in LIGHTS and 'Lights' in tex:
                mats[mname] = G.material(mname + '_lights', texture=tex['Lights'])
            else:
                mats[mname] = G.material(mname + '_nodamage', texture=tex.get('nodamage'),
                                         alpha='MASK' if mname in MASKED else None, rough=0.4)
        return mats[mname]

    root = G.node({'name': 'fm2_' + a.car.lower()})
    stats = {'parts': 0, 'meshes': 0, 'tris': 0}
    agree = []
    for p in car['parts']:
        V = car['pool'][p['start']:p['start'] + p['nv']]
        P, N, uv = decode_vertices(V, p['origin'])
        prims = []
        for mname, lod, prim, I in p['meshes']:
            if lod != a.lod:
                continue
            T = strip_triangles(I) if prim == 6 else I[:len(I) // 3 * 3].reshape(-1, 3)
            if len(T) == 0:
                continue
            # (the strips' own order already gives glTF's counter-clockwise fronts: their face normals agree with the
            # stored ones, checked below; reversed they disagree on 99 %)
            used = np.unique(T)
            fn = fm2_gltf.vertex_normals(P, T)
            agree.append(float(np.sign((fn[used] * N[used]).sum(1)).mean()))
            prims.append((P, N, uv, T, material(mname)))
            stats['meshes'] += 1
            stats['tris'] += len(T)
        if prims:
            # one primitive per material: the part's vertices are shared, so each carries the whole part buffer
            G.mesh(p['name'], prims, parent=root)
            stats['parts'] += 1
    G.save(out)
    print(stats, 'face normals agree with the stored ones: %.2f (mean sign, 1 = all)' % np.mean(agree))
    allP = np.concatenate([decode_vertices(car['pool'][p['start']:p['start'] + p['nv']], p['origin'])[0]
                           for p in car['parts']])
    print('wrote %s; bounds %s .. %s' % (out, allP.min(0).round(3), allP.max(0).round(3)))


if __name__ == '__main__':
    main()
