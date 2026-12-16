"""import_ao.py: bake the sky's visibility (ambient occlusion) per vertex into an imported track (2026-12-16, AO-BAKE.md).

    python tools/import_ao.py <scene.gltf> [--dirs N] [--res R] [--tile T] [--keep-backup] [--godot <exe>] [--strip]

The viewer lights an import with FM3's lightmap formula (godot/viewer/fm3_import.gdshaderinc): albedo x lerp(dark,
light, sky x ao + n.l x sun). ao is COLOR_0.r of a primitive whose material has extras {"fm3_ao": true}. This writes it:
for every vertex of every opaque, textured, lit primitive (not the sky dome, not cars, not alphaMode BLEND, not
KHR_materials_unlit) the cosine-weighted fraction of the upper hemisphere that the scene leaves open:
    ao = 1/N sum_d [n.d > 0 and nothing above the vertex along d]
with N directions d spread over the hemisphere cosine-weighted around +Y (a flat open plane = 1, an open wall = 0.5,
the floor of a closed box = 0). The occlusion test is a depth map per direction: godot/viewer/ao_depth.gd renders the
whole scene orthographically from each d (tiles of at most T x T texels of R m) and writes the maps; this script
projects every vertex (moved R/2 along its normal) into them and compares depths (bias R x (0.3 + 0.7 tan angle)).
Meshes used by several nodes get the mean over their instances.

COLOR_0 = (ao, ao, ao, 1) as VEC4 UNSIGNED_BYTE normalized, one bufferView (byteStride 4) appended to the .bin; the
materials of the primitives that got it get extras.fm3_ao = true. Primitives that already have COLOR_0 (baked vertex
light, e.g. Sega GT Online) are left alone, and so is every primitive whose material is shared with such a skipped
primitive (the flag is per material). Re-runnable: the glTF's extras.fm3_ao_bake records the .bin's byte range of
the bake, a second run (or --strip) removes it first. Coexists with tools/import_env.py (extras.fm3_env) either way
round: the bake's data and entries are put before import_env's trailing block (whose bin_len moves with it), so
import_env's own strip-and-append keeps working.
"""
import argparse
import json
import math
import os
import shutil
import subprocess
import sys
import time

import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TAG = 'fm3_ao_bake'
ENV_TAG = 'fm3_env'
COMP = {5120: np.int8, 5121: np.uint8, 5122: np.int16, 5123: np.uint16, 5125: np.uint32, 5126: np.float32}
NCOMP = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4, 'MAT4': 16}


def _al4(x):
    return (x + 3) & ~3


def read_accessor(g, binmap, ai):
    acc = g['accessors'][ai]
    dt = np.dtype(COMP[acc['componentType']])
    nc = NCOMP[acc['type']]
    n = acc['count']
    if 'bufferView' not in acc:
        return np.zeros((n, nc), np.float32)
    bv = g['bufferViews'][acc['bufferView']]
    start = bv.get('byteOffset', 0) + acc.get('byteOffset', 0)
    stride = bv.get('byteStride', dt.itemsize * nc)
    if stride == dt.itemsize * nc:
        a = np.frombuffer(binmap, dt, n * nc, start).reshape(n, nc)
    else:
        a = np.lib.stride_tricks.as_strided(np.frombuffer(binmap, dt, (n - 1) * stride // dt.itemsize + nc, start),
                                            (n, nc), (stride, dt.itemsize))
    a = np.array(a)
    if acc.get('normalized'):
        a = a.astype(np.float32) / np.float32(np.iinfo(dt).max)
    return a


def node_matrix(nd):
    if 'matrix' in nd:
        return np.array(nd['matrix'], np.float64).reshape(4, 4).T
    M = np.eye(4)
    if 'scale' in nd:
        M = np.diag(list(nd['scale']) + [1.0])
    if 'rotation' in nd:
        x, y, z, w = nd['rotation']
        R = np.array([[1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
                      [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
                      [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)]])
        T = np.eye(4)
        T[:3, :3] = R
        M = T @ M
    if 'translation' in nd:
        T = np.eye(4)
        T[:3, 3] = nd['translation']
        M = T @ M
    return M


def world_nodes(g):
    """(node index, world matrix) of every node reachable from the scene."""
    out = []
    sc = g['scenes'][g.get('scene', 0)]
    stack = [(n, np.eye(4)) for n in sc['nodes']]
    while stack:
        n, P = stack.pop()
        M = P @ node_matrix(g['nodes'][n])
        out.append((n, M))
        for c in g['nodes'][n].get('children', []):
            stack.append((c, M))
    return out


def is_sky(name, extra=None):
    """The sky dome: FM3's (skydome_*, import_env.py's), the import's own renamed by import_env (ownskydome_*), or any
    node whose name has 'sky' in it (Sega GT Online's sgto_amb_sky01: a 3.9 km half sphere round the track) or matches
    --exclude. Neither occluder nor receiver."""
    import re
    return name.startswith('skydome_') or name.startswith('ownskydome_') or 'sky' in name.lower() or \
        (extra is not None and re.search(extra, name) is not None)


def is_car(name):
    import re
    return name.startswith('carbin_') or name.startswith('cockpit_') or 'wheel' in name.lower() or \
        re.search(r'draw\d+_[a-z]+_[a-z0-9]+_\d\d', name) is not None


# ---------------------------------------------------------------------------------------------------------- glTF edits

def reindex(g, acc_map, bv_map):
    """Apply old -> new index maps (None: removed) to every reference to accessors / bufferViews."""
    def A(i):
        return acc_map[i] if acc_map is not None else i

    def B(i):
        return bv_map[i] if bv_map is not None else i
    for m in g.get('meshes', []):
        for p in m['primitives']:
            p['attributes'] = {k: A(v) for k, v in p['attributes'].items() if A(v) is not None}
            if 'indices' in p:
                p['indices'] = A(p['indices'])
            for t in p.get('targets', []):
                for k in list(t):
                    t[k] = A(t[k])
    for s in g.get('skins', []):
        if 'inverseBindMatrices' in s:
            s['inverseBindMatrices'] = A(s['inverseBindMatrices'])
    for an in g.get('animations', []):
        for s in an.get('samplers', []):
            s['input'], s['output'] = A(s['input']), A(s['output'])
    for acc in g.get('accessors', []):
        if 'bufferView' in acc:
            acc['bufferView'] = B(acc['bufferView'])
        sp = acc.get('sparse')
        if sp:
            sp['indices']['bufferView'] = B(sp['indices']['bufferView'])
            sp['values']['bufferView'] = B(sp['values']['bufferView'])
    for im in g.get('images', []):
        if 'bufferView' in im:
            im['bufferView'] = B(im['bufferView'])


def tagged(x, tag):
    return isinstance(x, dict) and tag in x.get('extras', {})


def strip_ao(g, binpath):
    """Remove a previous bake: COLOR_0s, material flags, entries, its bytes (import_env's later bytes move down)."""
    info = g.get('extras', {}).get(TAG)
    if not info:
        return False
    for m in g['meshes']:
        for p in m['primitives']:
            c = p['attributes'].get('COLOR_0')
            if c is not None and tagged(g['accessors'][c], TAG):
                del p['attributes']['COLOR_0']
    for mi in info.get('materials', []):
        ex = g['materials'][mi].get('extras', {})
        ex.pop('fm3_ao', None)
        if not ex:
            g['materials'][mi].pop('extras', None)
    acc_keep = [i for i, a in enumerate(g['accessors']) if not tagged(a, TAG)]
    bv_keep = [i for i, b in enumerate(g['bufferViews']) if not tagged(b, TAG)]
    acc_map = [None] * len(g['accessors'])
    bv_map = [None] * len(g['bufferViews'])
    for new, old in enumerate(acc_keep):
        acc_map[old] = new
    for new, old in enumerate(bv_keep):
        bv_map[old] = new
    g['accessors'] = [g['accessors'][i] for i in acc_keep]
    g['bufferViews'] = [g['bufferViews'][i] for i in bv_keep]
    reindex(g, acc_map, bv_map)
    base, end = info['bin_len'], info['bin_end']
    L = g['buffers'][0]['byteLength']
    with open(binpath, 'r+b') as f:
        f.seek(end)
        tail = f.read(L - end) if L > end else b''
        f.truncate(base)
        f.seek(base)
        f.write(tail)
    for bv in g['bufferViews']:
        if bv.get('byteOffset', 0) >= end:
            bv['byteOffset'] -= end - base
    env = g.get('extras', {}).get(ENV_TAG)
    if env and env['bin_len'] >= end:
        env['bin_len'] -= end - base
    g['buffers'][0]['byteLength'] = base + len(tail)
    del g['extras'][TAG]
    return True


def insert_ao(g, binpath, colors, receivers, materials, meta):
    """colors: {POSITION accessor: (n, 4) uint8}; receivers: [(mesh, prim, POSITION accessor)]. The data goes before
    import_env's bytes, the entries before its trailing tagged block."""
    env = g.get('extras', {}).get(ENV_TAG)
    L = g['buffers'][0]['byteLength']
    base = env['bin_len'] if env else L
    start = _al4(base)
    blob = bytearray(start - base)
    offs = {}
    for ai in sorted(colors):
        offs[ai] = len(blob) - (start - base)
        blob += colors[ai].tobytes()
    R = _al4(len(blob))
    blob += bytes(R - len(blob))
    # list positions: before the trailing import_env entries
    def tail_start(lst):
        k = len(lst)
        while k > 0 and tagged(lst[k - 1], ENV_TAG):
            k -= 1
        return k
    ka, kb = tail_start(g['accessors']), tail_start(g['bufferViews'])
    nnew_a = len(colors)
    acc_map = [i if i < ka else i + nnew_a for i in range(len(g['accessors']))]
    bv_map = [i if i < kb else i + 1 for i in range(len(g['bufferViews']))]
    reindex(g, acc_map, bv_map)
    for bv in g['bufferViews']:
        if bv.get('byteOffset', 0) >= base:
            bv['byteOffset'] += R
    view = {'buffer': 0, 'byteOffset': start, 'byteLength': sum(c.nbytes for c in colors.values()),
            'byteStride': 4, 'target': 34962, 'extras': {TAG: True}}
    g['bufferViews'].insert(kb, view)
    new_acc = {}
    for j, ai in enumerate(sorted(colors)):
        new_acc[ai] = ka + j
        g['accessors'].insert(ka + j, {'bufferView': kb, 'byteOffset': offs[ai], 'componentType': 5121,
                                       'normalized': True, 'count': int(colors[ai].shape[0]), 'type': 'VEC4',
                                       'extras': {TAG: True}})
    for mi, pi, ai in receivers:
        g['meshes'][mi]['primitives'][pi]['attributes']['COLOR_0'] = new_acc[ai]
    for mi in materials:
        g['materials'][mi].setdefault('extras', {})['fm3_ao'] = True
    with open(binpath, 'r+b') as f:
        f.seek(base)
        tail = f.read(L - base) if L > base else b''
        f.truncate(base)
        f.seek(base)
        f.write(blob)
        f.write(tail)
    if env:
        env['bin_len'] += R
    g['buffers'][0]['byteLength'] = L + R
    meta.update({'bin_len': base, 'bin_end': base + R, 'materials': sorted(materials)})
    g.setdefault('extras', {})[TAG] = meta


# -------------------------------------------------------------------------------------------------------- the geometry

def select(g, exclude=None):
    """Receivers [(mesh, prim, POSITION accessor)], their materials, the instances {POSITION accessor: [(node world
    matrix, NORMAL accessor or None, [index accessors])]} and the occluders' AABB."""
    mats = g.get('materials', [])

    def eligible_mat(mi):
        if mi is None:
            return False
        m = mats[mi]
        return m.get('alphaMode', 'OPAQUE') != 'BLEND' and 'baseColorTexture' in m.get('pbrMetallicRoughness', {}) \
            and 'KHR_materials_unlit' not in m.get('extensions', {})
    users = {}  # material -> list of (mesh, prim, ok)
    excluded = []  # (glTF nodes that do not occlude: the sky)
    lo, hi = np.full(3, np.inf), np.full(3, -np.inf)
    wn = world_nodes(g)
    mesh_nodes = {}
    for n, M in wn:
        nd = g['nodes'][n]
        if 'mesh' not in nd:
            continue
        name = nd.get('name', '')
        sky = is_sky(name, exclude) or tagged(nd, ENV_TAG)
        car = is_car(name)
        mesh_nodes.setdefault(nd['mesh'], []).append((M, sky or car))
        if sky:
            excluded.append(n)
            continue
        for p in g['meshes'][nd['mesh']]['primitives']:
            acc = g['accessors'][p['attributes']['POSITION']]
            if 'min' in acc:
                c = np.array([[x, y, z, 1.0] for x in (acc['min'][0], acc['max'][0]) for y in (acc['min'][1], acc['max'][1])
                              for z in (acc['min'][2], acc['max'][2])]) @ M.T
                lo, hi = np.minimum(lo, c[:, :3].min(0)), np.maximum(hi, c[:, :3].max(0))
    for mi_, nodes in mesh_nodes.items():
        bad_node = any(b for _, b in nodes)
        for pi, p in enumerate(g['meshes'][mi_]['primitives']):
            ok = not bad_node and p.get('mode', 4) == 4 and 'COLOR_0' not in p['attributes'] \
                and eligible_mat(p.get('material'))
            if p.get('material') is not None:
                users.setdefault(p['material'], []).append((mi_, pi, ok))
    good_mats = {m for m, us in users.items() if all(ok for _, _, ok in us)}
    receivers = []
    inst = {}
    for m in sorted(good_mats):
        for mi_, pi, _ in users[m]:
            p = g['meshes'][mi_]['primitives'][pi]
            ai = p['attributes']['POSITION']
            receivers.append((mi_, pi, ai))
            e = inst.setdefault(ai, {'mats': [M for M, _ in mesh_nodes[mi_]], 'normal': p['attributes'].get('NORMAL'),
                                     'indices': []})
            if 'indices' in p:
                e['indices'].append(p['indices'])
    skipped = {m: us for m, us in users.items() if m not in good_mats}
    return receivers, good_mats, inst, (lo, hi), skipped, excluded


def gather(g, binmap, inst):
    """World positions and normals of every (accessor, instance), concatenated; and the slices."""
    P, N, slices = [], [], []
    k = 0
    for ai in sorted(inst):
        e = inst[ai]
        pos = read_accessor(g, binmap, ai).astype(np.float64)
        if e['normal'] is not None:
            nrm = read_accessor(g, binmap, e['normal']).astype(np.float64)
        else:  # area-weighted face normals of the primitives that use these positions
            nrm = np.zeros_like(pos)
            for ii in e['indices']:
                t = read_accessor(g, binmap, ii).reshape(-1, 3).astype(np.int64)
                fn = np.cross(pos[t[:, 1]] - pos[t[:, 0]], pos[t[:, 2]] - pos[t[:, 0]])
                for c in range(3):
                    np.add.at(nrm, t[:, c], fn)
        for M in e['mats']:
            wp = pos @ M[:3, :3].T + M[:3, 3]
            wnrm = nrm @ np.linalg.inv(M[:3, :3])  # (inverse transpose)
            ln = np.linalg.norm(wnrm, axis=1, keepdims=True)
            wnrm = np.where(ln > 1e-12, wnrm / np.maximum(ln, 1e-12), [0.0, 1.0, 0.0])
            P.append(wp.astype(np.float32))
            N.append(wnrm.astype(np.float32))
        n = pos.shape[0]
        slices.append((ai, k, n, len(e['mats'])))
        k += n * len(e['mats'])
    return np.concatenate(P), np.concatenate(N), slices


def directions(n):
    """n directions over the upper hemisphere, cosine-weighted around +Y (Fibonacci spiral on the unit disk)."""
    ga = math.pi * (3.0 - math.sqrt(5.0))
    out = []
    for i in range(n):
        r = math.sqrt((i + 0.5) / n)
        ph = i * ga
        out.append((r * math.cos(ph), math.sqrt(max(0.0, 1.0 - r * r)), r * math.sin(ph)))
    return np.array(out)


def frame(d):
    z = d / np.linalg.norm(d)
    ref = np.array([0.0, 0.0, 1.0]) if abs(z[1]) > 0.99 else np.array([0.0, 1.0, 0.0])
    x = np.cross(ref, z)
    x /= np.linalg.norm(x)
    y = np.cross(z, x)
    return x, y, z


def plan(dirs, lo, hi, rlo, rhi, res, tile):
    """Per direction: the map covers the receivers' footprint (an occluder of a vertex lies on the vertex's own ray,
    so it projects onto the same texel), its depth range every occluder."""
    corners = np.array([[x, y, z] for x in (lo[0], hi[0]) for y in (lo[1], hi[1]) for z in (lo[2], hi[2])])
    rc = np.array([[x, y, z] for x in (rlo[0], rhi[0]) for y in (rlo[1], rhi[1]) for z in (rlo[2], rhi[2])])
    jobs = []
    for di, d in enumerate(dirs):
        x, y, z = frame(d)
        cx, cy, cz = rc @ x, rc @ y, corners @ z
        cx = np.array([cx.min() - 2 * res, cx.max() + 2 * res])
        cy = np.array([cy.min() - 2 * res, cy.max() + 2 * res])
        cz = np.concatenate([cz, rc @ z])
        W = int(math.ceil((cx.max() - cx.min()) / res)) + 2
        H = int(math.ceil((cy.max() - cy.min()) / res)) + 2
        O = (cx.max() + cx.min()) / 2 * x + (cy.max() + cy.min()) / 2 * y + (cz.max() + 1.0) * z
        far = cz.max() - cz.min() + 2.0
        nx, ny = -(-W // tile), -(-H // tile)
        tiles = []
        for b in range(ny):
            j0, j1 = H * b // ny, H * (b + 1) // ny
            for a in range(nx):
                i0, i1 = W * a // nx, W * (a + 1) // nx
                o = O + ((i0 + i1) / 2 - W / 2) * res * x + (H / 2 - (j0 + j1) / 2) * res * y
                tiles.append({'name': 'd%02d_t%02d' % (di, len(tiles)), 'i0': i0, 'j0': j0, 'w': i1 - i0, 'h': j1 - j0,
                              'basis': [*x, *y, *z], 'origin': list(o), 'far': far})
        jobs.append({'d': d, 'x': x, 'y': y, 'z': z, 'O': O, 'W': W, 'H': H, 'far': far, 'tiles': tiles})
    return jobs


# ---------------------------------------------------------------------------------------------------------------- main

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('gltf')
    ap.add_argument('--dirs', type=int, default=48, help='directions over the hemisphere (default 48)')
    ap.add_argument('--res', type=float, default=0.4, help='depth map texel, m (default 0.4)')
    ap.add_argument('--tile', type=int, default=8192, help='largest depth map tile, texels (default 8192)')
    ap.add_argument('--max-pending', type=int, default=3, help='tiles Godot may write ahead (disk: w*h*8 bytes each)')
    ap.add_argument('--keep-backup', action='store_true', help='keep the .gltf as it was in <gltf>.pre_ao')
    ap.add_argument('--keep-maps', action='store_true', help='leave the depth maps (tmp folder) for inspection')
    ap.add_argument('--strip', action='store_true', help='only remove a previous bake')
    ap.add_argument('--exclude', default=None, help='regex: more node names that neither occlude nor receive')
    ap.add_argument('--godot', default=os.path.join(os.path.dirname(ROOT), 'Godot_v4.7.2-stable_win64.exe'))
    a = ap.parse_args()

    t_all = time.time()
    gp = os.path.abspath(a.gltf)
    g = json.load(open(gp, encoding='utf-8'))
    binpath = os.path.join(os.path.dirname(gp), g['buffers'][0]['uri'])
    if a.keep_backup:
        shutil.copyfile(gp, gp + '.pre_ao')
    if strip_ao(g, binpath):
        print('import_ao: the previous bake removed (.bin %d bytes)' % g['buffers'][0]['byteLength'])
    if a.strip:
        json.dump(g, open(gp, 'w', encoding='utf-8', newline='\n'))
        return
    # (the bake's own occluders are the stripped scene: Godot reads the glTF as written now)
    json.dump(g, open(gp, 'w', encoding='utf-8', newline='\n'))

    receivers, good_mats, inst, (lo, hi), skipped, excluded = select(g, a.exclude)
    binmap = np.memmap(binpath, np.uint8, 'r')
    P, N, slices = gather(g, binmap, inst)
    del binmap
    nv = P.shape[0]
    print('import_ao: %d primitives (%d materials) receive, %d vertices (%d accessors); skipped materials %d '
          '(%d primitives); scene %s .. %s' % (len(receivers), len(good_mats), nv, len(inst), len(skipped),
                                              sum(len(u) for u in skipped.values()), np.round(lo, 1), np.round(hi, 1)))
    rlo, rhi = P.min(0).astype(np.float64), P.max(0).astype(np.float64)
    print('import_ao: receivers %s .. %s; not occluding: %s' % (np.round(rlo, 1), np.round(rhi, 1), ', '.join(
        g['nodes'][n].get('name', str(n)) for n in excluded[:12]) + (' ...' if len(excluded) > 12 else '')))
    dirs = directions(a.dirs)
    jobs = plan(dirs, lo, hi, rlo, rhi, a.res, a.tile)
    ntiles = sum(len(j['tiles']) for j in jobs)
    npx = sum(t['w'] * t['h'] for j in jobs for t in j['tiles'])
    print('import_ao: %d directions, %d tiles, %.0f Mtexels (%.2f m)' % (a.dirs, ntiles, npx / 1e6, a.res))

    tmp = os.path.splitext(gp)[0] + '_ao_tmp'
    shutil.rmtree(tmp, ignore_errors=True)
    os.makedirs(tmp)
    job = {'gltf': gp.replace('\\', '/'), 'out_dir': tmp.replace('\\', '/'), 'max_pending': a.max_pending,
           'res': a.res, 'exclude_nodes': excluded, 'tiles': [{k: t[k] for k in ('name', 'basis', 'origin', 'w', 'h', 'far')}
                                   for j in jobs for t in j['tiles']]}
    jp = os.path.join(tmp, 'job.json')
    json.dump(job, open(jp, 'w', encoding='utf-8', newline='\n'))
    log = open(os.path.splitext(gp)[0] + '_ao_godot.log', 'w', encoding='utf-8', newline='\n')
    t_g = time.time()
    proc = subprocess.Popen([a.godot, '--path', os.path.join(ROOT, 'godot'), '-s', 'res://viewer/ao_depth.gd', '--',
                             '--job', jp], stdout=log, stderr=subprocess.STDOUT)

    vis = np.zeros(nv, np.uint16)
    t_proc = 0.0
    off = np.float32(0.5 * a.res)
    stats = []
    try:
        for di, jb in enumerate(jobs):
            d = jb['d'].astype(np.float32)
            ndd = N @ d
            Pp = P + N * off  # (moved along the normal)
            rel = Pp - jb['O'].astype(np.float32)
            u = rel @ jb['x'].astype(np.float32) / np.float32(a.res) + np.float32(jb['W'] / 2)
            v = np.float32(jb['H'] / 2) - rel @ jb['y'].astype(np.float32) / np.float32(a.res)
            depth = -(rel @ jb['z'].astype(np.float32))
            del rel, Pp
            ii = np.floor(u).astype(np.int32)
            jj = np.floor(v).astype(np.int32)
            del u, v
            cosv = np.clip(np.abs(ndd), 0.05, 1.0)
            tanv = np.minimum(np.sqrt(1.0 - cosv * cosv) / cosv, 5.0)
            bias = np.float32(a.res) * (0.3 + 0.7 * tanv)
            open_ = np.ones(nv, bool)
            selfmatch = []
            for t in jb['tiles']:
                f = os.path.join(tmp, t['name'] + '.raw')
                while not os.path.exists(f):
                    if proc.poll() is not None:
                        raise SystemExit('import_ao: Godot ended (%s) before %s; see the log' % (proc.returncode, f))
                    time.sleep(0.05)
                t0 = time.time()
                raw = np.fromfile(f, np.float16).reshape(t['h'], t['w'], 4)
                if not a.keep_maps:
                    os.remove(f)
                else:
                    os.rename(f, f[:-4] + '.kept')
                li, lj = ii - t['i0'], jj - t['j0']
                sel = np.flatnonzero((li >= 0) & (li < t['w']) & (lj >= 0) & (lj < t['h']))
                px = raw[lj[sel], li[sel]].astype(np.float32)  # (only the texels under the vertices are decoded)
                del raw
                b = np.rint(px[:, :3] * 255.0).astype(np.uint32)
                md = ((b[:, 0] << 16) | (b[:, 1] << 8) | b[:, 2]).astype(np.float32) * np.float32(jb['far'] / 16777215.0)
                md[px[:, 3] < 0.5] = np.inf  # (nothing there)
                open_[sel] = md >= depth[sel] - bias[sel]
                if di == 0:  # (the near-vertical direction: up-facing vertices should see themselves)
                    up = ndd[sel] > 0.9
                    if up.any():
                        selfmatch.append(np.abs(md[up] - depth[sel][up]))
                        selfmatch.append(np.abs(px[up, :3] * 255.0 - b[up]).max(1))
                t_proc += time.time() - t0
            vis += (open_ & (ndd > 0)).astype(np.uint16)
            if selfmatch:
                sm = np.concatenate(selfmatch[0::2])
                sm = sm[np.isfinite(sm)]
                q = np.concatenate(selfmatch[1::2])
                print('import_ao: check, up-facing vertices vs the first map: |depth - map| median %.3f m, 95%% %.3f m '
                      '(normal offset %.2f m); bytes off integers by %.4f at most' % (
                          np.median(sm), np.percentile(sm, 95), off, q.max()))
            if di % 8 == 7 or di == len(jobs) - 1:
                print('import_ao: direction %d / %d (%.0f s)' % (di + 1, len(jobs), time.time() - t_g))
            sys.stdout.flush()
        proc.wait()
    finally:
        if proc.poll() is None:
            proc.kill()
        log.close()
    t_godot = time.time() - t_g
    if not a.keep_maps:
        shutil.rmtree(tmp, ignore_errors=True)
    ao = vis.astype(np.float32) / a.dirs

    colors = {}
    for ai, k, n, ninst in slices:
        v = ao[k:k + n * ninst].reshape(ninst, n).mean(0)
        c = np.empty((n, 4), np.uint8)
        c[:, :3] = np.rint(v * 255.0)[:, None]
        c[:, 3] = 255
        colors[ai] = c
    # report: histogram, by facing
    h, _ = np.histogram(ao, bins=10, range=(0.0, 1.0 + 1e-6))
    ny_ = N[:, 1]
    rep = {'vertices': int(nv), 'mean': round(float(ao.mean()), 3),
           'hist_0.1': [round(float(x), 4) for x in h / max(nv, 1)],
           'mean_up_facing': round(float(ao[ny_ > 0.9].mean()), 3) if (ny_ > 0.9).any() else None,
           'mean_walls': round(float(ao[np.abs(ny_) < 0.3].mean()), 3) if (np.abs(ny_) < 0.3).any() else None,
           'mean_down_facing': round(float(ao[ny_ < -0.5].mean()), 3) if (ny_ < -0.5).any() else None}
    meta = {'dirs': a.dirs, 'res': a.res, 'stats': rep}
    insert_ao(g, binpath, colors, receivers, good_mats, meta)
    json.dump(g, open(gp, 'w', encoding='utf-8', newline='\n'))
    print('import_ao: histogram (0..1 in tenths, share of vertices) %s' % ' '.join('%.3f' % x for x in rep['hist_0.1']))
    print('import_ao: mean %.3f; up-facing (n.y > 0.9) %s, walls (|n.y| < 0.3) %s, down-facing %s' % (
        rep['mean'], rep['mean_up_facing'], rep['mean_walls'], rep['mean_down_facing']))
    print('import_ao: %s: %d COLOR_0 accessors (+%d bytes), %d materials flagged; Godot + test %.0f s (map decode + '
          'test %.0f s), total %.0f s; arrays %.0f MB' % (
              os.path.basename(gp), len(colors), g['extras'][TAG]['bin_end'] - g['extras'][TAG]['bin_len'],
              len(good_mats), t_godot, t_proc, time.time() - t_all, (P.nbytes + N.nbytes) / 1e6))


if __name__ == '__main__':
    main()
