#!/usr/bin/env python3
"""fm3_track_export.py: a whole FM3 track from its own files as glTF, for the viewer.

    python fm3_track_export.py <extracted bin.zip dir> <out.gltf> [--camera-from world.gltf] [--texmap capmap_dir]
                               [--pvs <track>_NN.pvs]

--pvs: textures from the game's own files for every mesh. The .pvs model table lists each model's texture-table
entries (texture file id + atlas rectangle); the model file's shaders (names end in their texture count) take blocks
of the non-atlas entries in order, and the first of a block is the base texture (85 % right against a captured frame);
the atlas entry is the lightmap: a whole texture when _0x<id>.bix exists, otherwise the rectangle (applied to UV1, or UV0
without one) in the <track>.stx.bin atlas whose id is the largest atlas id <= the entry's id. .bix base levels decode with
tools/fm3_tex.py. Props (model space) are placed by the .pvs instances of that ribbon (layout): world = F (R^T p + pos)
with F = diag(1, 1, -1) and R the instance's 3x3 (origin instances carry R = F, i.e. identity); each instance's own
lightmap entry overrides the model's. Model files without instances are world-space track pieces and are drawn as is.

Track model files (.rmb.bin, tools/fm3_track.py) hold world-space vertices for the track itself (Ladera: all 1,914
files have an identity header matrix and their vertices are what the GPU draws). Meshes are merged per material (and
lightmap). --texmap: textures per material and lightmap placements per mesh, learned from a captured frame
(fir_world.py --material-map, then tools/fm3_track_texmap.py writing <capmap_dir>/track_materials.json); other materials
get stand-in colours by name. --camera-from copies the camera and sun nodes from a fir_world.py export.
"""
import glob
import json
import os
import shutil
import struct
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fm3_track  # noqa: E402
import fm3_tex  # noqa: E402
import fm3_pvs  # noqa: E402
import fm3_families  # noqa: E402
import fm3_trackshader  # noqa: E402
import fm3_car  # noqa: E402
import fm3_carbin  # noqa: E402
import fm3_collobj  # noqa: E402
import fm3_anim  # noqa: E402
import fm3_spec  # noqa: E402
import fm3_shademap  # noqa: E402
import fm3_bias  # noqa: E402
import fm3_road  # noqa: E402
import fm3_sun  # noqa: E402
import fir_read as fr  # noqa: E402
import fir_frame  # noqa: E402
import re  # noqa: E402
from fir_world import smooth_normals  # noqa: E402

COLOURS = [  # (substring of the lower-case material name, base colour)
    # (the layouts' cones, fm3_collobj.py: orange with a white band, colours by eye from the game's Nordschleife grid)
    ('prop_cone_white', (0.8, 0.8, 0.78)), ('prop_cone', (0.8, 0.22, 0.03)),
    # ('dark': the Nordschleife's plain-colour shell (clr_0) under the empty land inside the loop, 2026-11-30: as the
    # default grey it showed as white patches where it rises through the terrain; the colour is a guess from its name)
    ('dark', (0.06, 0.06, 0.05)),
    ('rdline', (0.85, 0.85, 0.82)), ('line', (0.85, 0.85, 0.82)), ('kerb', (0.75, 0.2, 0.15)), ('curb', (0.75, 0.2, 0.15)),
    ('road', (0.22, 0.22, 0.22)), ('asphalt', (0.22, 0.22, 0.22)), ('pit', (0.3, 0.3, 0.3)),
    ('grass', (0.28, 0.38, 0.16)), ('veg', (0.2, 0.32, 0.12)), ('tree', (0.18, 0.28, 0.1)), ('bush', (0.2, 0.3, 0.12)),
    ('rock', (0.48, 0.46, 0.43)), ('terr', (0.45, 0.4, 0.32)), ('dirt', (0.45, 0.37, 0.27)), ('sand', (0.65, 0.58, 0.45)),
    ('gravel', (0.55, 0.52, 0.47)), ('barr', (0.7, 0.7, 0.7)), ('wall', (0.65, 0.63, 0.6)), ('facility', (0.7, 0.68, 0.64)),
    ('build', (0.7, 0.68, 0.64)), ('roof', (0.5, 0.5, 0.52)), ('glass', (0.2, 0.25, 0.3)), ('water', (0.15, 0.3, 0.4)),
]


# clr_* track shaders (a plain colour: CLR_0's pixel shader outputs P[0].rgb unlit, + fog; its specular strength P[1].x
# is 0 on Fujimi's power lines): material name -> P[0].rgb, filled while reading the materials (2026-12-02: the power
# lines took the name table's 'line' white 0.85 where the game draws them 0.196)
CLR_FLAT = {}
LM_IMG_CACHE = {}  # (lightmap atlas PNGs read back for the one-texel decal check)


def colour_for(name):
    n = (name or '').lower()
    for key, c in COLOURS:
        if key in n:
            return c
    return (0.6, 0.6, 0.6)


def apply_uv(chan, a, b, me):
    if chan == 'world':
        return (np.c_[me['positions'], np.ones(len(me['positions']))] @ np.array(a).T).astype(np.float32)
    uv = me.get(chan)
    if uv is None:
        return None
    return (uv * np.array(a) + np.array(b)).astype(np.float32)


CARBIN_DIRS = []  # --carbins DIR[;DIR]: whole cars from their .carbin files instead of the captured draws
# --car-matrices <json> (2026-11-23): the game's car body matrices on the grid (tools/live_listen.py --save-cars, from
# FM3_LIVE): carbin car space goes to the world as F (p M) exactly (0.1 mm on the fitted cars), so every car is placed
# by its matrix, also the far ones whose captured low-detail draws are not in the carbin (no fit possible).
CAR_MATRICES = []
CAR_MATRIX_WHEELS = []  # per CAR_MATRICES entry: its four wheels' matrices as drawn (game space, row vectors) or []
WHEEL_DIRS = []  # --wheel-files DIR: <dir>/<car>/ = the car's stock wheel zip (Media\\Wheels\\<car>.zip, DLC packs)
WHEELS_BUILT = set()  # cars whose wheels were built from their wheel carbin (their captured wheel draws are dropped)
CAR_FILE_DIRS = []  # --car-files DIR[;DIR]: <dir>/<car>/ = the car zip's contents (_lod0, _cockpit, textures, ...)
LAMP_MATERIALS = ('tail_light', 'reverse_light', 'head_light', 'brake_light', 'signal', 'reflector', 'textured_reflector',
                  'white_brake')
CARMATS = {}  # car mesh node name -> its glass material's parameters (the game's shader settings), <out>_carmaterials.json
NEEDLES = {}  # node name -> gauge needle data (cockpit gauges), written beside the glTF as <out>_needles.json
CAR_GEOM = {}  # car -> (placed vertices sample): build_cars' cars, to drop their captured low-detail duplicates


CAR_FLAT = {k: v for k, v in json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'profiles', 'fm3',
                                                         'car_materials.json'))).items() if isinstance(v, dict) and not v.get('keep')}


def build_cars(ref, rbin, caps, capdir, copy_mat, add_view, accessors, meshes, nodes, materials_out, images=None,
               textures=None, tex_out=None):
    """Every car of the capture rebuilt from its .carbin (fm3_car.py): the stock parts (the captured variants, mirrored
    to the other side, else 'a'), placed by a rigid fit of the car's captured draws (carbin car space -> world), with
    the materials the capture gave each material name (UV0 is the captured texture coordinate). Returns the car names
    built (their captured body draws are then left out; wheels stay captured)."""
    fl = os.path.join(capdir, 'fetches.json') if capdir else None
    recs = dict(caps)
    if fl and os.path.exists(fl):
        for r in json.load(open(fl)):
            recs.setdefault(r['seq'], r)

    def world_of(n):
        p = ref['meshes'][n['mesh']]['primitives'][0]
        a = ref['accessors'][p['attributes']['POSITION']]
        v = ref['bufferViews'][a['bufferView']]
        P = np.frombuffer(rbin, np.float32, a['count'] * 3, v.get('byteOffset', 0) + a.get('byteOffset', 0)).reshape(-1, 3)
        M = np.array(n.get('matrix', np.eye(4).ravel())).reshape(4, 4).T
        return P.astype(np.float64) @ M[:3, :3].T + M[:3, 3], p.get('material')
    xds_tex, xds_mat = {}, {}

    def xds_texture(zdir, stem, opaque=False):
        """glTF texture index of <zdir>/<stem>.xds decoded to a PNG in tex_out (once), or None. opaque: alpha set to
        255 (a '_rgb' copy, for materials that use the colour where the alpha is 0: Godot's import fills fully
        transparent pixels with their neighbours' colour, the cockpit gauges' dark faces came out white)."""
        key = (zdir, stem, opaque)
        if key not in xds_tex:
            src = os.path.join(zdir, stem + '.xds')
            img = fm3_tex.load_xds(src) if os.path.exists(src) else None
            if img is None:
                xds_tex[key] = None
            else:
                os.makedirs(tex_out, exist_ok=True)
                name = f'car_{os.path.basename(zdir)}_{stem}{"_rgb" if opaque else ""}.png'
                if opaque:
                    img = img.copy()
                    img[..., 3] = 255
                fr.write_png(os.path.join(tex_out, name), img.shape[1], img.shape[0], np.ascontiguousarray(img).tobytes())
                images.append({'uri': os.path.basename(tex_out) + '/' + name})
                textures.append({'source': len(images) - 1, 'sampler': 0})
                xds_tex[key] = len(textures) - 1
        return xds_tex[key]

    def xds_material(zdir, stem, mname, cutout=False, opaque=False):
        key = (zdir, stem, mname, cutout, opaque)
        if key not in xds_mat:
            ti = xds_texture(zdir, stem, opaque)
            if ti is None:
                xds_mat[key] = None
            else:
                materials_out.append({'name': f'{mname}_{stem}', 'doubleSided': True, 'pbrMetallicRoughness': {
                    'baseColorTexture': {'index': ti}, 'metallicFactor': 0.0, 'roughnessFactor': 0.6},
                    **({'alphaMode': 'MASK', 'alphaCutoff': 0.5} if cutout else {})})
                xds_mat[key] = ('index', len(materials_out) - 1)
        return xds_mat[key]
    if images is None:
        xds_material = None  # noqa: F811 (no texture lists to add to)

    per_car = {}
    for n in ref['nodes']:
        mo = re.match(r'draw(\d+) ([a-z0-9_]+)\.([a-z0-9_]+)$', n.get('name', ''))
        if mo and 'mesh' in n:
            per_car.setdefault(mo.group(2), []).append((int(mo.group(1)), mo.group(3), n))
    built = set()
    for car, draws in per_car.items():
        path = next((os.path.join(d, car + '.carbin') for d in CARBIN_DIRS
                     if os.path.exists(os.path.join(d, car + '.carbin'))), None)
        if path is None:
            continue
        secs = fm3_car.parse(open(path, 'rb').read())
        by_ib = {}
        for si, sec in enumerate(secs):
            for sub in sec['subs']:
                by_ib.setdefault(sub['ib_hex'], (si, sub))
        X, Y, captured, mat_of = [], [], set(), {}
        for seq, matname, n in draws:
            r = recs.get(seq)
            hit = by_ib.get(r['ib']) if r else None
            if hit is None:
                continue
            si, sub = hit
            sec = secs[si]
            W, mat = world_of(n)
            vi = np.array(r['vindex'])
            if sec['offset'] is None or len(vi) != len(W) or vi.max() >= len(sec['local']):
                continue
            captured.add(sec['name'])
            if mat is not None:
                mat_of.setdefault((sec['name'], sub['material']), mat)
                votes = mat_of.setdefault(('*', sub['material']), {})
                votes[mat] = votes.get(mat, 0) + len(vi)
            if sec['name'].startswith(('headlight', 'trunk', 'hood', 'door')):
                continue  # (movable parts: not used for the fit)
            X.append(sec['local'][vi] + sec['offset'])
            Y.append(W)
        # The car's matrix (--car-matrices): the one nearest the centre of all its captured draws (within 4 m).
        placed_by = None
        best_wheels = []
        if CAR_MATRICES:
            centre = np.concatenate([world_of(n)[0] for _, _, n in draws]).mean(0)
            Fz = np.diag([1.0, 1.0, -1.0])
            best = min(CAR_MATRICES, key=lambda M: np.linalg.norm(Fz @ M[3, :3] - centre))
            best_wheels = next((w for M, w in zip(CAR_MATRICES, CAR_MATRIX_WHEELS) if M is best), [])
            if np.linalg.norm(Fz @ best[3, :3] - centre) < 4.0:
                R, t, err = Fz @ best[:3, :3].T, Fz @ best[3, :3], 0.0
                good = list(range(len(X)))
                placed_by = 'its game matrix'
        if placed_by is None:
            if not X:
                continue
            # robust: fit on the largest captured piece, keep the pieces it explains within 2 cm (some parts sit animated
            # or damage-deformed in the frame), refit on those
            good, err = [], 1.0
            for seed in sorted(range(len(X)), key=lambda i: -len(X[i]))[:12]:  # the seed piece that explains most pieces
                if len(X[seed]) < 4:
                    continue
                R, t, e = fm3_car.kabsch(X[seed], Y[seed])
                g_ = [i for i in range(len(X)) if np.abs(X[i] @ R.T + t - Y[i]).max() < 0.02]
                if sum(len(X[i]) for i in g_) > sum(len(X[i]) for i in good):
                    good, err = g_, e
            if not good:
                print(f'  {car}: largest captured piece is not rigid in the carbin ({err:.3f} m), kept the captured draws')
                continue
            R, t, err = fm3_car.kabsch(np.concatenate([X[i] for i in good]), np.concatenate([Y[i] for i in good]))
            if err > 0.05 or len(good) < max(3, len(X) // 3):
                print(f'  {car}: carbin fit error {err:.3f} m, kept the captured draws')
                continue
            placed_by = f'fit {err * 1000:.1f} mm over {len(good)} of {len(X)} captured pieces'
        elif X:
            fit_err = max(float(np.abs(X[i] @ R.T + t - Y[i]).max()) for i in range(len(X)))
            placed_by += f' (its {len(X)} matched captured pieces within {fit_err * 1000:.1f} mm)'
        keep = fm3_car.stock_parts(secs, captured)
        # the car's paint: the captured material with a metallic-roughness texture (fir_world writes one only for paint)
        paint = None
        for (sn, mn), v in mat_of.items():
            if sn == '*':
                for mi_, cnt_ in v.items():
                    if 'metallicRoughnessTexture' in ref['materials'][mi_].get('pbrMetallicRoughness', {}):
                        paint = mi_
        if paint is None:
            # A far car's paint is drawn by low-detail draws that match no carbin part: the asset match named them after
            # whatever carbin material they resembled (the PT Cruiser's body LOD as 'emblem', the Beetle's as 'frame'),
            # or not at all. The paint shader gives itself away: fir_world writes a metallic-roughness texture only for
            # paint. So: the paint material of this car's own captured draws, then of the unnamed ones in its box, by
            # vertex count.
            Rinv = np.linalg.inv(R)
            votes = {}
            cand = [n for _, _, n in draws] + [n for n in ref['nodes'] if 'mesh' in n and re.match(r'draw\d+$', n.get('name', ''))]
            for n in cand:
                Wn, mn = world_of(n)
                if mn is None or 'metallicRoughnessTexture' not in ref['materials'][mn].get('pbrMetallicRoughness', {}):
                    continue
                loc = (Wn - t) @ Rinv.T
                if np.all(np.abs(loc[:, 0]) < 1.3) and np.all(np.abs(loc[:, 2]) < 3.0) and np.all(np.abs(loc[:, 1]) < 2.0):
                    votes[mn] = votes.get(mn, 0) + len(Wn)
            if votes:
                paint = max(votes, key=votes.get)
                print(f'  {car}: paint from {votes[paint]} captured low-detail paint-shader vertices on it')
        # The geometry (PLAN-CARS phase 2, 2026-11-23): the car's high-detail <car>_lod0.carbin (its zip contents in a
        # --car-files folder), read structurally (fm3_carbin.py), with the main file's LOD 1 only for the parts LOD 0
        # lacks (cabin, seats, mirrors, hood, windscreen and side glass), never both for one part; the file's own normals.
        # Without the zip: the main file's LOD 1 as before (fm3_car.py), normals recomputed.
        geo, geo_from = secs, 'main file LOD 1'
        zdir = next((os.path.join(d, car) for d in CAR_FILE_DIRS if os.path.exists(os.path.join(d, car, car + '_lod0.carbin'))), None)
        if zdir:
            l0 = fm3_carbin.sections(fm3_carbin.parse(open(os.path.join(zdir, car + '_lod0.carbin'), 'rb').read()), 0)
            have = {s['name'] for s in l0}
            l1 = [s for s in fm3_carbin.sections(fm3_carbin.parse(open(path, 'rb').read()), 1) if s['name'] not in have]
            for s in l0:
                s['lod'] = 0
            for s in l1:
                s['lod'] = 1
            geo = l0 + l1
            geo_from = f'LOD 0 ({len(l0)} parts) + main file LOD 1 for {len(l1)} parts it lacks'
        groups = {}
        unmapped = {}  # material names with no material (glTF default: white): reported
        for sec in geo:
            if sec['name'] not in keep or sec['offset'] is None or sec['name'] == 'wheel':
                continue
            P = (sec['local'] + sec['offset']) @ R.T + t
            Nf = None
            if sec.get('normal') is not None:
                Nf = sec['normal'] @ R.T
                Nf /= np.maximum(np.linalg.norm(Nf, axis=1, keepdims=True), 1e-9)
            for sub in sec['subs']:
                tris = fm3_car.triangles(sub['indices'], sub['prim'], restart=sub.get('restart', 0xFFFF))
                if not len(tris) or tris.max() >= len(P):
                    print(f'  {car}: {sec["name"]}.{sub["material"]}: indices past its {len(P)} vertices, left out')
                    continue
                mname = sub['material'][:-5] if sub['material'].endswith('_lod0') else sub['material']
                m_ = mat_of.get((sec['name'], mname))
                if mname.startswith('mirror'):
                    m_ = ('flat', 'window')  # (mirror glass: dark opaque glass, glass_params' MIRROR_GLASS)
                if m_ is None and ('*', mname) in mat_of:
                    v_ = mat_of[('*', mname)]
                    m_ = max(v_, key=v_.get)  # the material most of this name's captured vertices had
                if m_ is None and mname in ('body', 'body_2') and paint is not None:
                    m_ = paint
                if m_ is None and mname in CAR_FLAT:
                    m_ = ('flat', mname)
                if m_ is None and zdir and xds_material is not None:
                    # The car's own texture (PLAN-CARS phase 3, first step): lamps on lights[_lod0].xds, the rest on
                    # nodamage[_lod0].xds (the baseSampler's 'nodamage'); _lod0 files for LOD 0 meshes.
                    lamp = mname.startswith(('head_light', 'tail_light', 'reverse_light', 'brake_light', 'signal'))
                    m_ = xds_material(zdir, ('lights' if lamp else 'nodamage') + ('_lod0' if sec.get('lod') == 0 else ''),
                                      mname, cutout=mname in ('emblem', 'badge'))
                if m_ is None:
                    unmapped[mname] = unmapped.get(mname, 0) + len(tris)
                # baked brightness (vertex byte 20, as the cockpit's): dark cabin seen through the glass, dark underside
                # and exhaust; used by plain materials only (paint and glass have their own shaders)
                lit = None
                # (not the lamps: they sit in the housings' dark cavities, but the game shows their reflectors bright
                # through the lenses)
                if sec.get('light') is not None and (not mname.startswith(LAMP_MATERIALS) or mname.startswith('tail_light')):
                    lit = np.clip(sec['light'] / 107.0, 0.0, 1.0) ** 2.2
                groups.setdefault((mname, m_), []).append((P, tris, sec['uv0'], Nf, lit, sec.get('env_sh')))
        mirrored = np.linalg.det(R) < 0
        normal_agree = []

        def emit(groups, prefix):
          for (matname, matidx), parts in groups.items():
            Pc = np.concatenate([q[0] for q in parts]).astype(np.float32)
            Uc = np.concatenate([q[2] for q in parts]).astype(np.float32)
            off, tl = 0, []
            for q in parts:
                tl.append((q[1][:, ::-1] if mirrored else q[1]) + off)
                off += len(q[0])
            T = np.concatenate(tl).astype(np.uint32)
            N = smooth_normals(Pc, T)
            if all(q[3] is not None for q in parts):
                # The file's normals (11:11:10 at byte 16): |cos| 0.965 per vertex against normals rebuilt from the
                # geometry on the CR-X's LOD 0, and pointing outwards; used as they are. (Rebuilt normals take their
                # sign from the strip winding, which alternates: no reference for the sign.)
                Nfile = np.concatenate([q[3] for q in parts])
                normal_agree.append(float(np.mean(np.abs(np.sum(Nfile * N, axis=1)))))
                N = Nfile
            prim = {'attributes': {}}
            attrs = [('POSITION', Pc, 'VEC3'), ('NORMAL', N.astype(np.float32), 'VEC3'), ('TEXCOORD_0', Uc, 'VEC2')]
            if all(len(q) > 4 and q[4] is not None for q in parts):
                lit = np.concatenate([q[4] for q in parts]).astype(np.float32)
                attrs.append(('COLOR_0', np.stack([lit, lit, lit, np.ones_like(lit)], axis=1), 'VEC4'))
            if all(len(q) > 5 and q[5] is not None for q in parts):
                # (the paint's reflection sky weight per vertex, fm3_carbin.env_sh: fm3_carpaint.gdshader reads UV2)
                attrs.append(('TEXCOORD_1', np.concatenate([q[5] for q in parts]).astype(np.float32), 'VEC2'))
            for attr, arr, typ in attrs:
                acc = {'bufferView': add_view(np.ascontiguousarray(arr).tobytes(), 34962), 'componentType': 5126,
                       'count': len(arr), 'type': typ}
                if attr == 'POSITION':
                    acc.update(min=Pc.min(0).tolist(), max=Pc.max(0).tolist())
                accessors.append(acc)
                prim['attributes'][attr] = len(accessors) - 1
            accessors.append({'bufferView': add_view(T.tobytes(), 34963), 'componentType': 5125, 'count': int(T.size),
                              'type': 'SCALAR'})
            prim['indices'] = len(accessors) - 1
            if isinstance(matidx, tuple) and matidx[0] == 'index':
                prim['material'] = matidx[1]  # (a car texture material, already in materials_out)
            elif isinstance(matidx, tuple):
                r_ = CAR_FLAT[matidx[1]]
                materials_out.append({'name': matidx[1], 'doubleSided': True, 'pbrMetallicRoughness': {
                    'baseColorFactor': list(r_.get('color', [0.5, 0.5, 0.5])) + [float(r_.get('alpha', 1.0))],
                    'metallicFactor': r_.get('metallic', 0.0), 'roughnessFactor': r_.get('roughness', 1.0)},
                    **({'alphaMode': 'BLEND'} if r_.get('alpha', 1.0) < 1.0 else {})})
                prim['material'] = len(materials_out) - 1
            elif matidx is not None:
                prim['material'] = copy_mat(matidx)
            meshes.append({'name': f'{car}.{matname}', 'primitives': [prim]})
            nodes.append({'mesh': len(meshes) - 1, 'name': f'{prefix}{car}_{matname}_{len(meshes) - 1}'})
        first_node = len(nodes)
        emit(groups, 'carbin_')
        # The cockpit (PLAN-CARS phase 4, 2026-11-23): <car>_cockpit.carbin, the in-car model (cabin with gauges,
        # seats, steering wheel, A-pillars, hood, mirrors, windscreen) in the same car space; nodes 'cockpit_<car>_...',
        # which the viewer shows instead of the car's body when the game's camera is a first-person one. Cabin
        # materials on the car's interior_lod0.xds (CockpitInteriorHiSampler), the outside pieces on nodamage_lod0,
        # paint and glass as on the body. (The race cage is an option, left out.)
        ckpath = os.path.join(zdir, car + '_cockpit.carbin') if zdir else None
        cockpit_parts = 0
        if ckpath and os.path.exists(ckpath) and xds_material is not None:
            cgroups = {}
            csecs = fm3_carbin.sections(fm3_carbin.parse(open(ckpath, 'rb').read()), 0)
            byname = {sec['name']: sec for sec in csecs}
            ticks = gauge_ticks(os.path.join(zdir, 'carattribs.xml'))
            ckits = fm3_car.kit_parts(byname)
            for sec in csecs:
                # (gauge needles come as <gauge>_min / _mid / _max parts, the same needle at parameter 0, 0.5 and 1;
                # the game shows one and turns it: _min is kept, as its own node, with its rotation (needle_turn))
                if sec['name'].endswith(('race', '_mid', '_max')) or sec['name'] in ckits:
                    continue
                needle = None
                if sec['name'] == 'steering_wheel':
                    needle = steering_turn((sec['local'] + sec['offset']) @ R.T + t,
                                           [(q['local'] + q['offset']) @ R.T + t for q in csecs
                                            if q['name'] in ('seatL', 'seatR')])
                    if needle is not None:
                        needle.update(gauge='steering', car=car)
                        turns = car_attrib(os.path.join(zdir, 'carattribs.xml'), 'SteeringWheelAngleOverride')
                        if turns:
                            needle['game_deg'] = 360.0 * turns  # (the CR-X's 0.206 = 74 deg; its in-car pictures: ~73)
                elif sec['name'].endswith('_min'):
                    gname = sec['name'][:-4]
                    mid, mx = byname.get(gname + '_mid'), byname.get(gname + '_max')
                    if mid is not None and mx is not None:
                        world = lambda q: (q['local'] + q['offset']) @ R.T + t  # noqa: E731
                        needle = needle_turn(world(sec), world(mid), world(mx))
                        if needle is not None:
                            needle.update(gauge=gname, car=car, ticks=ticks.get(gname, []))
                cockpit_parts += 1
                P = (sec['local'] + sec['offset']) @ R.T + t
                Nf = None
                if sec.get('normal') is not None:
                    Nf = sec['normal'] @ R.T
                    Nf /= np.maximum(np.linalg.norm(Nf, axis=1, keepdims=True), 1e-9)
                outside = sec['name'] in ('a_pillar', 'hooda', 'mirrorL', 'mirrorR')
                for sub in sec['subs']:
                    tris = fm3_car.triangles(sub['indices'], sub['prim'], restart=sub.get('restart', 0xFFFF))
                    if not len(tris) or tris.max() >= len(P):
                        continue
                    mname = sub['material']
                    if mname == 'glass' and sec['name'] == 'interior':
                        continue  # (the gauges' clear cover: through the window-glass shader it blacked the dials out)
                    if mname in ('body', 'body_2') and paint is not None:
                        m_ = paint
                    elif mname in CAR_FLAT and CAR_FLAT[mname].get('glass'):
                        m_ = ('flat', mname)
                    elif mname.startswith('mirror'):
                        m_ = ('flat', 'window')  # (the game's mirrors are render targets: dark reflective glass here)
                    else:
                        m_ = xds_material(zdir, 'nodamage_lod0' if outside else 'interior_lod0', 'cockpit_' + mname,
                                          cutout=mname in ('emblem', 'badge'),
                                          opaque='gauge' in mname)  # (dark faces, white markings, alpha 0)
                    # baked brightness (vertex byte 20) as a vertex colour: 107 = open sky (the hood's highest); linear
                    lit = None
                    if sec.get('light') is not None and not mname.startswith('gauge'):  # (gauges glow: GaugeEmissiveScale)
                        lit = np.clip(sec['light'] / 107.0, 0.0, 1.0) ** 2.2
                    gkey = 'cockpit_' + mname + (f'-{sec["name"]}' if needle is not None else '')
                    cgroups.setdefault((gkey, m_), []).append((P, tris, sec['uv0'], Nf, lit))
                    if needle is not None:
                        NEEDLES[gkey] = needle
            first = len(nodes)
            emit(cgroups, 'cockpit_')
            for nd in nodes[first:]:
                # (node names: cockpit_<car>_cockpit_<material>-<part>_<mesh>: the needle data under the node's name)
                key = next((k for k in NEEDLES if isinstance(NEEDLES[k], dict) and NEEDLES[k].get('car') == car
                            and nd['name'].startswith(f'cockpit_{car}_{k}_')), None)
                if key is not None:
                    NEEDLES[nd['name']] = NEEDLES.pop(key)
        # The game's glass parameters per mesh node (exterior and cockpit), for the viewer's glass shader
        settings = car_settings(zdir)
        for nd in nodes[first_node:]:
            nm = nd['name']
            for pre in ('carbin_' + car + '_', 'cockpit_' + car + '_cockpit_'):
                if nm.startswith(pre):
                    mname = nm[len(pre):].rsplit('_', 1)[0].split('-')[0]
                    gp = cockpit_glass_params(settings, mname) if pre.startswith('cockpit') else glass_params(settings, mname)
                    if gp is not None:
                        CARMATS[nm] = gp
                    break
        wheel_note = build_wheels(car, best_wheels, ref, copy_mat, xds_material, emit, zdir) if best_wheels else ''
        built.add(car)
        allp = np.concatenate([q[0] for parts in groups.values() for q in parts])
        CAR_GEOM[car] = allp[np.linspace(0, len(allp) - 1, min(6000, len(allp))).astype(int)]
        print(f'  {car}: {len(keep)} parts from the carbin ({geo_from}), placed by {placed_by}'
              + (f'; cockpit {cockpit_parts} parts' if cockpit_parts else '') + wheel_note
              + (f'; file normals vs rebuilt: mean |cos| {np.mean(normal_agree):.3f}' if normal_agree else '')
              + (f'; NO MATERIAL (white): {", ".join(f"{k} ({v} tris)" for k, v in sorted(unmapped.items()))}' if unmapped else ''))
    return built


def build_wheels(car, wheels, ref, copy_mat, xds_material, emit, zdir=None):
    """A car's four wheels from its stock wheel carbin (PLAN-CARS phase 2): LOD 0 (rims, spokes, the blurred rim; FM3's
    LOD 0 has no tyre) plus the tyre of LOD 1, each placed by the wheel's matrix as the game draws it (spin and steering
    included; world = F (p W) as the body). Materials: the captured wheel draws' by material name, else the wheel zip's
    textures (wheel_lod0.xds; the blurred rim wheel0_lod0.xds), the tyre a flat rubber. Nodes 'wheel_<car>_<k>_<material>_n'
    (the viewer follows each wheel's matrix and switches rim / blurred rim by speed)."""
    wdir = next((os.path.join(d, car) for d in WHEEL_DIRS if os.path.isdir(os.path.join(d, car))), None)
    path = None
    if wdir:
        for root_, _, files in os.walk(wdir):
            for f_ in files:
                if f_.lower() == car.lower() + '.carbin':  # (case-blind: as fm3_car_library.py, 2026-11-30)
                    path = os.path.join(root_, f_)
    if not path or len(wheels) != 4:
        return ''
    tex_dir = os.path.dirname(path)
    w = fm3_carbin.parse(open(path, 'rb').read())
    secs = [(s, False) for s in fm3_carbin.sections(w, 0)]
    secs += [(dict(s, subs=[u for u in s['subs'] if u['material'] in ('tire', 'tread', 'sidewall')]), True)
             for s in fm3_carbin.sections(w, 1)]
    # the captured wheel draws' materials by name (their textures as the game bound them)
    cap = {}
    for n in ref['nodes']:
        mo = re.match(r'draw\d+ wheel:([a-z0-9_]+)\.([A-Za-z0-9_]+)$', n.get('name', ''))
        if mo and mo.group(1) == car and 'mesh' in n:
            p0 = ref['meshes'][n['mesh']]['primitives'][0]
            if 'material' in p0:
                cap.setdefault(mo.group(2), p0['material'])
    Fz = np.diag([1.0, 1.0, -1.0])
    groups = {}
    for k, W in enumerate(wheels):
        R = Fz @ W[:3, :3].T
        t = Fz @ W[3, :3]
        # The wheel model's spoke face is at its -x; the four matrices all keep x along the car's +x (no mirror,
        # determinant +1), so on the car's right side the game must mirror the model elsewhere: mirrored here (checked
        # on the CR-X: the spoke face outboard on both sides). Order: 0 LF, 1 RF, 2 RR, 3 LR.
        side = np.diag([-1.0, 1.0, 1.0]) if k in (1, 2) else np.eye(3)
        for sec, lod1 in secs:
            P = ((sec['local'] + sec['offset']) @ side) @ R.T + t
            Nf = None
            if sec.get('normal') is not None:
                Nf = (sec['normal'] @ side) @ R.T
                Nf /= np.maximum(np.linalg.norm(Nf, axis=1, keepdims=True), 1e-9)
            for sub in sec['subs']:
                tris = fm3_car.triangles(sub['indices'], sub['prim'], restart=sub.get('restart', 0xFFFF))
                if not len(tris) or tris.max() >= len(P):
                    continue
                mname = sub['material']
                # (the wheel zip's own textures, not the captured draws' materials: those came as the track's blend
                # family or paint, past the viewer's rim handling: light grey spokes)
                if mname in ('tire', 'tread', 'sidewall'):
                    m_ = ('flat', 'tire')
                elif xds_material is not None:
                    m_ = xds_material(tex_dir, 'wheel0_lod0' if 'blur' in mname else 'wheel_lod0', 'wheel_' + mname,
                                      cutout='blur' in mname)
                else:
                    m_ = None
                lit = None if sec.get('light') is None else np.clip(sec['light'] / 107.0, 0.0, 1.0) ** 2.2
                groups.setdefault((f'{k}_{mname}', m_), []).append((P, tris, sec['uv0'], Nf, lit))
    emit(groups, 'wheel_')
    WHEELS_BUILT.add(car)
    # Brakes from the car zip (<car>_rotor{lf,rf,rr,lr}.carbin, _caliper..: each corner its own model, centred on the
    # wheel, axle along x): the rotor turns with the wheel (its matrix as drawn); the caliper does not spin: placed in
    # the wheel's frame without the spin (axle from the wheel matrix, up from the car's), nodes 'brake_..caliper..' that
    # the viewer moves with the body. Flat materials (no brake textures in the zips).
    nb = 0
    if zdir:
        corner = ['lf', 'rf', 'rr', 'lr']
        bgroups = {}
        for k, W in enumerate(wheels):
            R = Fz @ W[:3, :3].T
            t = Fz @ W[3, :3]
            x = W[0, :3] / np.linalg.norm(W[0, :3])
            up = np.array([0.0, 1.0, 0.0])
            y = up - x * float(up @ x)
            y /= np.linalg.norm(y)
            z = np.cross(x, y)
            Rc = Fz @ np.stack([x, y, z]).T
            for kind, Rk in (('rotor', R), ('caliper', Rc)):
                f_ = os.path.join(zdir, f'{car}_{kind}{corner[k]}.carbin')
                if not os.path.exists(f_):
                    continue
                b = fm3_carbin.parse(open(f_, 'rb').read())
                for sec in fm3_carbin.sections(b, 0) or fm3_carbin.sections(b, 1):
                    P = (sec['local'] + sec['offset']) @ Rk.T + t
                    Nf = None
                    if sec.get('normal') is not None:
                        Nf = sec['normal'] @ Rk.T
                        Nf /= np.maximum(np.linalg.norm(Nf, axis=1, keepdims=True), 1e-9)
                    for sub in sec['subs']:
                        tris = fm3_car.triangles(sub['indices'], sub['prim'], restart=sub.get('restart', 0xFFFF))
                        if not len(tris) or tris.max() >= len(P):
                            continue
                        mn = sub['material']
                        m_ = ('flat', mn) if mn in CAR_FLAT else ('flat', 'black')
                        bgroups.setdefault((f'{k}_{kind}_{mn}', m_), []).append((P, tris, sec['uv0'], Nf))
                        nb += 1
        if bgroups:
            emit(bgroups, 'brake_')
    return f'; wheels from {os.path.basename(path)} ({len(cap)} captured materials)' + (f', {nb} brake meshes' if nb else '')


def on_rebuilt_car(W):
    """True when a captured draw's vertices lie on a car rebuilt from its carbin (median distance under 3 cm): one of
    that car's own low-detail pieces, now duplicated by the carbin. Drivers and people sit further from the body."""
    if not CAR_GEOM or not len(W):
        return False
    c = W.mean(0)
    sample = W[np.linspace(0, len(W) - 1, min(60, len(W))).astype(int)]
    for P in CAR_GEOM.values():
        if np.linalg.norm(P.mean(0) - c) > 4.0:
            continue
        d = np.array([np.min(np.linalg.norm(P - q, axis=1)) for q in sample])
        if np.median(d) < 0.03:
            return True
    return False


def import_dynamic(ref_path, capdir, src, add_view, accessors, materials, images, textures, meshes, nodes, tex_out):
    """Copy the capture export's dynamic objects into this glTF: cars (nodes named after their car, fir_world.py's asset
    match) and every captured draw whose vertex data is not in the track's files (people, drivers, the crowd, flags)."""
    ref = json.load(open(ref_path))
    rbin = open(os.path.join(os.path.dirname(ref_path), ref['buffers'][0]['uri']), 'rb').read()
    caps = {c['seq']: c for c in json.load(open(os.path.join(capdir, 'materials.json')))} if capdir else {}
    blob = b''.join(open(f, 'rb').read() for f in glob.glob(os.path.join(src, '*.rmb.bin')))
    ref_dir = os.path.dirname(ref_path)
    acc_map, mat_map, tex_map = {}, {}, {}

    def copy_acc(i):
        if i not in acc_map:
            a = dict(ref['accessors'][i])
            v = ref['bufferViews'][a['bufferView']]
            n = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4, 'MAT4': 16}[a['type']]
            size = {5126: 4, 5125: 4, 5123: 2, 5121: 1}[a['componentType']]
            start = v.get('byteOffset', 0) + a.pop('byteOffset', 0)
            data = rbin[start:start + a['count'] * n * size]
            a['bufferView'] = add_view(data, v.get('target', 34962))
            accessors.append(a)
            acc_map[i] = len(accessors) - 1
        return acc_map[i]

    def copy_tex(t):
        if t not in tex_map:
            uri = ref['images'][ref['textures'][t]['source']]['uri']
            dst = os.path.join(tex_out, 'cap_' + os.path.basename(uri))
            os.makedirs(tex_out, exist_ok=True)
            src_ = os.path.join(ref_dir, uri)
            # (copied again when the capture export rewrote it: its names come from texture addresses, not the colours
            # composited in, so an old copy would otherwise stay, as the paint colours did until 2026-11-23)
            if not os.path.exists(dst) or os.path.getmtime(src_) > os.path.getmtime(dst):
                shutil.copyfile(src_, dst)
            images.append({'uri': os.path.basename(tex_out) + '/' + os.path.basename(dst)})
            textures.append({'source': len(images) - 1, 'sampler': 0})
            tex_map[t] = len(textures) - 1
        return tex_map[t]

    def copy_mat(i):
        if i not in mat_map:
            m = json.loads(json.dumps(ref['materials'][i]))
            pbr = m.get('pbrMetallicRoughness', {})
            for k in ('baseColorTexture', 'metallicRoughnessTexture'):
                if k in pbr:
                    pbr[k]['index'] = copy_tex(pbr[k]['index'])
            for k in ('occlusionTexture', 'normalTexture', 'emissiveTexture'):
                if k in m:
                    m[k]['index'] = copy_tex(m[k]['index'])
            materials.append(m)
            mat_map[i] = len(materials) - 1
        return mat_map[i]

    built = build_cars(ref, rbin, caps, capdir, copy_mat, add_view, accessors, meshes, nodes, materials, images, textures,
                       tex_out) if CARBIN_DIRS else set()
    count = len(built)
    dropped_dup = 0
    for n in ref['nodes']:
        if 'mesh' not in n:
            continue
        mo = re.match(r'draw(\d+)(.*)', n.get('name', ''))
        if not mo:
            continue
        car = bool(mo.group(2).strip())
        if car and mo.group(2).strip().split('.')[0] in built:
            continue  # rebuilt whole from its .carbin
        if car and mo.group(2).strip().startswith('wheel:') and mo.group(2).strip()[6:].split('.')[0] in WHEELS_BUILT:
            continue  # its wheels rebuilt from the wheel carbin
        rec = caps.get(int(mo.group(1)))
        if not car and (rec is None or blob.find(bytes.fromhex(rec['vb_head'])[:32]) >= 0):
            continue
        if not car and CAR_GEOM:
            p0 = ref['meshes'][n['mesh']]['primitives'][0]
            a0 = ref['accessors'][p0['attributes']['POSITION']]
            v0 = ref['bufferViews'][a0['bufferView']]
            P0 = np.frombuffer(rbin, np.float32, a0['count'] * 3, v0.get('byteOffset', 0) + a0.get('byteOffset', 0)).reshape(-1, 3)
            M0 = np.array(n.get('matrix', np.eye(4).ravel())).reshape(4, 4).T
            if on_rebuilt_car(P0.astype(np.float64) @ M0[:3, :3].T + M0[:3, 3]):
                dropped_dup += 1
                continue  # a rebuilt car's own low-detail piece
        prims = []
        for p in ref['meshes'][n['mesh']]['primitives']:
            q = {'attributes': {k: copy_acc(v) for k, v in p['attributes'].items()}}
            if 'indices' in p:
                q['indices'] = copy_acc(p['indices'])
            if 'material' in p:
                q['material'] = copy_mat(p['material'])
            if 'mode' in p:
                q['mode'] = p['mode']
            prims.append(q)
        meshes.append({'name': n.get('name'), 'primitives': prims})
        nd = {'mesh': len(meshes) - 1, 'name': n.get('name', '').replace(' ', '_').replace(':', '_')}
        for k in ('matrix', 'translation', 'rotation', 'scale'):
            if k in n:
                nd[k] = n[k]
        nodes.append(nd)
        count += 1
    if dropped_dup:
        print(f'  {dropped_dup} captured low-detail car pieces left out (their cars are rebuilt from the carbin)')
    return count


def car_attrib(path, name):
    """A float <name value="..."/> of carattribs.xml, or None."""
    if not os.path.exists(path):
        return None
    import xml.etree.ElementTree as ET
    e = ET.parse(path).getroot().find(name)
    return float(e.get('value')) if e is not None and e.get('value') else None


def track_crowds(ts_text):
    """TrackSettings <Crowds> dark / light colours ({'dark': [r, g, b], 'light': [r, g, b]}), or None."""
    mo = re.search(r'<Crowds ([^>]*)/>', ts_text)
    if not mo:
        return None
    at = dict(re.findall(r'(\w+)="([-0-9.e]+)"', mo.group(1)))
    try:
        return {k: [float(at['%s_%s' % (k, c)]) for c in 'xyz'] for k in ('dark', 'light')}
    except KeyError:
        return None


def track_fog(ts_text):
    """TrackSettings.xml <Fog>: the enabled settings [{angle, color, near, near_d, far, far_d}] (+ 'curve'), or None.

    The track shaders' fog (vertex shader, 2026-11-25): f = clamp(distance * c241.y + c241.z, 0, c241.w), the pixel
    shader lerps its colour to c242 FogColor by f: linear from NearDensity at Near to FarDensity at Far. Up to 8
    settings per track, each for a heading (Angle, degrees); the game blends them by the camera's heading."""
    import xml.etree.ElementTree as ET
    try:
        fog = ET.fromstring(ts_text).find('Fog')
    except ET.ParseError:
        return None
    if fog is None:
        return None
    out = []
    for s in fog:
        if not s.tag.startswith('Settings') or s.find('Enabled') is None or s.find('Enabled').get('value') != '1':
            continue
        c = s.find('Color')
        out.append({'angle': float(s.find('Angle').get('value')),
                    'color': [float(c.get(k)) for k in ('r', 'g', 'b')],
                    'near': float(s.find('Near').get('value')), 'near_d': float(s.find('NearDensity').get('value')),
                    'far': float(s.find('Far').get('value')), 'far_d': float(s.find('FarDensity').get('value'))})
    if not out:
        return None
    cv = fog.find('Curve')
    return {'curve': float(cv.get('value')) if cv is not None else 0.0, 'settings': out}


def track_bloom(ts_text):
    """The bloom's [bloomCutoff, bloomScale, bloomPersist] (2026-12-12, the bright pass's c4 and c1 / 60; FM3Post). A setting
    written twice: the last one counts (Motegi's bloomPersist 0 then 0.0109; the capture has 0.654 = 60 x 0.0109)."""
    v = [re.findall(r'<%s value="([-0-9.e]+)"' % k, ts_text) for k in ('bloomCutoff', 'bloomScale', 'bloomPersist')]
    return [float(x[-1]) for x in v] if all(v) else None


FM3_LIGHT_MEDIAN = 1.75  # FM3's tracks' LightColor, the median of 27 scenes (1.2 .. 2.3; LagunaSeca, LeMans, Mugello 1.75)
# Silverstone's exposure (FM3 Media\Tracks\Silverstone\TrackSettings.xml: ToneMappingLevels, TrackLumLimits, bloom*): a flat UK circuit
FM3_DONOR_TONE = {'dark': [0.0, 1.2, 178.600082, 0.0], 'light': [0.0, 1.0, 289.699371, 0.0], 'lum': [80.0, 140.0],
                  'bloom': [1.6, 1.999999, 0.0078]}
FM3_DONOR_ROAD = {'RoadSpec': [-0.102, 0.508, 0.198997, 1.464001], 'RoadGloss': [3.0, 23.0, 0.229, 0.674]}  # (Silverstone's)


def fm4_light(light_, ts_text):
    """(FM4 only, 2026-12-16) An FM4 TrackSettings' light in FM3's terms, in place. FM4's track shaders work in linear light and
    write sqrt(colour) (ROAD_BLND_DIFF_SPEC_TRILIN_3.fxobj and the others end in sqrt; textures fetched as gamma), then a filmic tone
    map (filmicTone, ToneMapAdaptiveExposure): no ToneMappingLevels / TrackLumLimits, so the viewer drew TopGear without FM3's
    exposure pass, and its colours are linear where FM3's are gamma. The values with an FM3 counterpart in the same units come out
    in FM3's range by a square root: SHTop 0.09-0.11 -> 0.30-0.33 (FM3 0.29-0.36), SHDir 0.64-0.70 -> 0.80-0.84 (FM3 0.8-0.93),
    LightAmbient 0.06-0.08 -> 0.24-0.28 (Silverstone 0.23-0.26), DarkColor 0.01-0.03 -> 0.10-0.17 (CrownJewel 0.14-0.18). LightColor
    (0.9; FM3 1.2 .. 2.3, applied before the exposure) has no such match: sqrt(0.9) x FM3's median 1.75 = 1.66, which puts TopGear's
    sun-lit ground (its lightmaps peak at 248-255) at 1.63, as FM3's (Silverstone 2.15 x 180 / 255 = 1.52, Sebring 1.77, Tsukuba 1.61).
    The exposure curves come from Silverstone (FM3_DONOR_TONE), the desaturation and delay from FM4's own file. The road's sun
    specular: FM4's RoadSpecular2 3.68 clipped 49 % of the runway white facing the sun (FM3's roads 1-11 %): Silverstone's."""
    import math
    sq = lambda v: [round(math.sqrt(max(float(x), 0.0)), 4) for x in v]
    for k in ('DarkColor', 'LightAmbient'):
        if k in light_:
            light_[k] = sq(light_[k])
    if 'LightColor' in light_:
        light_['LightColor'] = [round(math.sqrt(max(float(x), 0.0)) * FM3_LIGHT_MEDIAN, 4) for x in light_['LightColor']]
    if 'SH' in light_:
        light_['SH'] = {k: sq(v) for k, v in light_['SH'].items()}
    light_.update(json.loads(json.dumps(FM3_DONOR_ROAD)))
    def rgb(tag, dflt):
        m_ = re.search(r'<%s r="([-0-9.e]+)" g="([-0-9.e]+)" b="([-0-9.e]+)"' % tag, ts_text)
        return [float(v) for v in m_.groups()] if m_ else dflt
    ds = re.search(r'<DesaturateAmount value="([-0-9.e]+)"', ts_text)
    dl = re.search(r'<ToneMapeDelay val="([-0-9.e]+)"', ts_text)
    tone = json.loads(json.dumps(FM3_DONOR_TONE))
    tone.update({'desat': float(ds.group(1)) if ds else 0.9, 'delay': float(dl.group(1)) if dl else 0.03,
                 'tint': rgb('DesatPostMod', [1.0, 1.0, 1.0]), 'luma': rgb('DesatLuminosity', [0.2126, 0.7152, 0.0722]),
                 'cockpit_lum': [40.0, 140.0]})
    light_['Tone'] = tone
    light_['fm4_light'] = 'converted (fm3_track_export.fm4_light)'


def track_tone(ts_text):
    """TrackSettings' exposure values for the viewer (the game's final pass): {dark: [black, gamma, white, boost], light:
    [...], lum: [min, max], desat: DesaturateAmount, delay: ToneMapeDelay, tint: DesatPostMod, luma: DesatLuminosity},
    or None."""
    mo = re.search(r'<ToneMappingLevels ([^>]*)/>', ts_text)
    lm = re.search(r'<TrackLumLimits min="([-0-9.e]+)" max="([-0-9.e]+)"', ts_text)
    if not mo or not lm:
        return None
    a = {k: float(v) for k, v in re.findall(r'(\w+)="([-0-9.e]+)"', mo.group(1))}
    ds = re.search(r'<DesaturateAmount value="([-0-9.e]+)"', ts_text)
    # ToneMapeDelay: the luminance pass's blend a frame (MapleValley's 0.02 = the 2% measured in its capture; 2026-11-26)
    dl = re.search(r'<ToneMapeDelay val="([-0-9.e]+)"', ts_text)
    # the final pass multiplies the desaturated colour by DesatPostMod (its pc2; Tsukuba's blue 1.08; 2026-12-12)
    def rgb(tag, dflt):
        m_ = re.search(r'<%s r="([-0-9.e]+)" g="([-0-9.e]+)" b="([-0-9.e]+)"' % tag, ts_text)
        return [float(v) for v in m_.groups()] if m_ else dflt
    # TrackCockpitLumLimits: the adaptation's range in the in-car views (lower: the cabin is darker; 2026-11-27)
    cl = re.search(r'<TrackCockpitLumLimits min="([-0-9.e]+)" max="([-0-9.e]+)"', ts_text)
    try:
        return {'dark': [a['DarkCurveBlackPoint'], a['DarkCurveGamma'], a['DarkCurveWhitePoint'], a['DarkCurveBoost']],
                'light': [a['LightCurveBlackPoint'], a['LightCurveGamma'], a['LightCurveWhitePoint'], a['LightCurveBoost']],
                'lum': [float(lm.group(1)), float(lm.group(2))], 'desat': float(ds.group(1)) if ds else 1.0,
                'delay': float(dl.group(1)) if dl else 0.02,
                'bloom': track_bloom(ts_text),
                'tint': rgb('DesatPostMod', [1.0, 1.0, 1.0]), 'luma': rgb('DesatLuminosity', [0.2126, 0.7152, 0.0722]),
                'cockpit_lum': [float(cl.group(1)), float(cl.group(2))] if cl else [float(lm.group(1)), float(lm.group(2))]}
    except KeyError:
        return None


def shader_settings(path):
    """An FM3 ShaderSettings XML (Media\\Cars\\ShaderSettings\\Normal.xml, every car material's parameters; or a car
    zip's shadersettings.xml, its overrides): {material: {param: float or [r, g, b, a]}}."""
    out = {}
    if not path or not os.path.exists(path):
        return out
    import xml.etree.ElementTree as ET
    try:
        root = ET.parse(path).getroot()
    except ET.ParseError:
        return out
    def num(v):
        # (a few cars' files carry typos such as "14.6.0": the leading number, as the game's parser would read it)
        m_ = re.match(r'\s*[-+]?(\d+\.?\d*|\.\d+)([eE][-+]?\d+)?', str(v))
        return float(m_.group(0)) if m_ else 0.0
    for m in root:
        d = {}
        for e in m:
            if e.get('value') is not None:
                d[e.tag] = num(e.get('value'))
            elif e.get('r') is not None:
                d[e.tag] = [num(e.get(k, 0)) for k in 'rgba']
        out[m.tag] = d
    return out


_GLOBAL_SETTINGS = {}


def car_settings(zdir):
    """The game's material parameters for one car: Media\\Cars\\ShaderSettings\\Normal.xml (a copy in
    <car files>/../shadersettings/, or the game's own beside the cars when <car files> is FM3-files' Media\\Cars) with
    the car's own shadersettings.xml over it. Without Normal.xml every car's glass and lamps fall back to defaults
    (the in-car windscreen at ~60% brightness, 2026-11-29 after a restore that lacked the copy): a loud warning."""
    if not _GLOBAL_SETTINGS and CAR_FILE_DIRS:
        cars = os.path.abspath(CAR_FILE_DIRS[0])
        for p in (os.path.join(os.path.dirname(cars), 'shadersettings', 'Normal.xml'),
                  os.path.join(cars, 'ShaderSettings', 'Normal.xml')):
            if os.path.exists(p):
                _GLOBAL_SETTINGS.update(shader_settings(p) or {})
                break
        else:
            print('WARNING: no ShaderSettings Normal.xml beside %s: car glass and lamps fall back to defaults' % cars,
                  file=sys.stderr)
        _GLOBAL_SETTINGS.setdefault('', {})
    merged = {k: dict(v) for k, v in _GLOBAL_SETTINGS.items()}
    for k, v in shader_settings(os.path.join(zdir, 'shadersettings.xml') if zdir else None).items():
        merged.setdefault(k, {}).update(v)
    return merged


GLASS_PARAMS = {'GlassColor': 'glass_color', 'GlassMaxOpacity': 'max_opacity', 'FresnelMin': 'fresnel_min',
                'FresnelMax': 'fresnel_max', 'FresnelScale': 'fresnel_scale', 'FresnelPower': 'fresnel_power',
                'CubeScale': 'cube_scale', 'SpecularAmount': 'spec_amount', 'SpecularPower': 'spec_power',
                'SpecularColor': 'spec_color'}
# The game's mirrors are render targets (what is behind): here a dark, opaque, reflective glass.
MIRROR_GLASS = {'glass_color': [0.01, 0.012, 0.015, 1.0], 'max_opacity': 1.0, 'fresnel_min': 0.3, 'fresnel_max': 1.0,
                'fresnel_power': 1.5, 'spec_amount': 0.0}


def glass_params(settings, mname):
    """The glass shader's parameters for a car material from the game's settings (only materials with a GlassColor),
    or the mirror stand-in; None otherwise."""
    if mname.startswith('mirror'):
        return dict(MIRROR_GLASS)
    g = settings.get(mname) or settings.get(mname[:-5] if mname.endswith('_lod0') else mname)
    if not g or 'GlassColor' not in g:
        return None
    return {GLASS_PARAMS[k]: v for k, v in g.items() if k in GLASS_PARAMS}


LAMP_MATERIALS = ('reflector', 'textured_reflector', 'tail_light', 'tail_light2', 'tail_light_2', 'brake_light',
                  'reverse_light')


def lamp_params(zdir):
    """A car's lamp parameters against the shared defaults (Media\\Cars\\ShaderSettings\\Normal.xml), for the viewer's
    lamp materials (2026-11-26): {material: {cube: CubeScale / the default's, fresnel_min / _max /
    _scale / _power: the car's own, glow: BrakeColor or ReverseLightColor rgb / the default's r}}. 393 of the cars carry
    their own shadersettings.xml; 124 change the tail lamps' BrakeColor (75 values, 2.6 .. 15 against the default 3.6 /
    lod0 7), ~120 the reverse lamps', 14 the textured reflectors' (the RSX: Fresnel min 2.11 > max 0.86, power 7). The
    glow takes the car's _lod0 entry when it has its own (the library draws LOD 0), else the plain one."""
    merged = car_settings(zdir)
    own = shader_settings(os.path.join(zdir, 'shadersettings.xml') if zdir else None)
    out = {}
    for m in LAMP_MATERIALS:
        d = merged.get(m)
        base = _GLOBAL_SETTINGS.get(m) or _GLOBAL_SETTINGS.get('tail_light' if m.startswith(('tail', 'brake')) else m, {})
        if not d:
            continue
        e = {}
        # (CubeMultiplier, set by 10 cars, is no constant of any shader in shaders_v11.fxobj: the game ignores it)
        e['cube'] = float(d.get('CubeScale', base.get('CubeScale', 1.0))) / max(float(base.get('CubeScale', 1.0)), 1e-6)
        for k, n in (('FresnelMin', 'fresnel_min'), ('FresnelMax', 'fresnel_max'), ('FresnelScale', 'fresnel_scale'),
                     ('FresnelPower', 'fresnel_power'), ('SpecularAmount', 'spec_amount'), ('SpecularPower', 'spec_power'),
                     ('CubeScale', 'cube_scale')):
            if k in d:
                e[n] = float(d[k])
        ck = 'ReverseLightColor' if m.startswith('reverse') else 'BrakeColor'
        for key in ((m + '_lod0', m + '_LOD0') if (m + '_lod0') in own or (m + '_LOD0') in own else ()) + (m,):
            src = own.get(key) if key != m else d
            if src and ck in src:
                ref = (_GLOBAL_SETTINGS.get(key.lower()) or _GLOBAL_SETTINGS.get(m) or {}).get(ck) or base.get(ck)
                if ref and ref[0] > 0:
                    e['glow'] = [max(float(c), 0.0) / ref[0] for c in src[ck][:3]]
                break
        out[m] = e
    return out


def cockpit_glass_params(settings, mname):
    """The glass shader's parameters for a cockpit mesh. The cockpit's own windows ('window', 'glass': the glass the
    driver looks through) take ShaderSettings' cockpit_glass, which has a specular highlight only (no GlassColor,
    Fresnel or opacity): clear glass with highlights. With the exterior window's settings (dark, alpha >= 0.4) the
    in-car view of the capture-free CrownJewel was ~60% of the game's brightness through the windscreen (sky 123 vs
    209, 2026-11-24)."""
    if ('cockpit_' + mname) in settings:
        return glass_params(settings, 'cockpit_' + mname)
    g = settings.get('cockpit_glass')
    if g is not None and (mname.startswith('window') or mname == 'glass'):
        p = {GLASS_PARAMS[k]: v for k, v in g.items() if k in GLASS_PARAMS}
        p.update(fresnel_min=0.0, fresnel_max=0.0, max_opacity=0.0, glass_color=[0.0, 0.0, 0.0, 0.0])
        return p
    return glass_params(settings, mname)


def gauge_ticks(path):
    """carattribs.xml's <Gauges>: {'speed' | 'tach' | 'fuel' | 'boost': [[param, value], ...]}; param 0..1 is the needle
    from its _min to its _max part, value in the game's units (speed m/s, tach rpm)."""
    out = {}
    if not os.path.exists(path):
        return out
    import xml.etree.ElementTree as ET
    g = ET.parse(path).getroot().find('Gauges')
    for e in (list(g) if g is not None else []):
        out[e.tag.lower()] = [[float(k.get('Param')), float(k.get('Value'))] for k in e.findall('TickMark')]
    return out


def steering_turn(P, seats):
    """The cockpit steering wheel's turn: pivot = the middle of its bounds, axis = the normal of its plane (the
    smallest spread of its vertices) pointing towards the nearer seat (the driver); turning right is clockwise seen from
    there, a negative angle about this axis. None without seats."""
    if len(P) < 8 or not seats:
        return None
    pivot = (P.min(0) + P.max(0)) / 2
    _, _, Vt = np.linalg.svd(P - P.mean(0), full_matrices=False)
    axis = Vt[2]
    seat = min((q.mean(0) for q in seats), key=lambda c: float(np.linalg.norm(c - pivot)))
    if float((seat - pivot) @ axis) < 0:
        axis = -axis
    return {'pivot': pivot.tolist(), 'axis': axis.tolist()}


def needle_turn(a, m, b):
    """A gauge needle's turn from its three poses (vertices of the _min, _mid, _max parts, same order): pivot, unit axis
    and the angles (radians) to _mid and _max about it; when they are not one rigid rotation vertex for vertex (the
    poses' meshes differ by a few vertices: the GT40, the Mini's speedometer), from the circle through the three poses'
    centroids (needle_turn_circle); None when that fails too."""
    if not (len(a) == len(m) == len(b)) or len(a) < 3:
        return needle_turn_circle(a, m, b)
    sl = needle_slide(a, m, b)
    if sl is not None:
        return sl
    r = _needle_turn_rigid(a, m, b)
    return r if r is not None else needle_turn_circle(a, m, b)


def needle_slide(a, m, b):
    """A pointer that slides instead of turning (2026-12-18: the Datsun 510's fuel gauge, its three poses one
    translation apart vertex for vertex, 10.9 mm a step): the moves to _mid and _max (car space) as 'slide_mid' /
    'slide_max', with a dummy pivot / axis / zero angles for readers that expect them; None if the poses are not pure
    translations."""
    a, m, b = (np.asarray(x, dtype=np.float64) for x in (a, m, b))
    d1, d2 = m - a, b - a
    if d1.std(axis=0).max() > 1e-5 or d2.std(axis=0).max() > 1e-5 or np.linalg.norm(d2.mean(axis=0)) < 1e-4:
        return None
    c = a.mean(axis=0)
    return {'pivot': [float(x) for x in c], 'axis': [0.0, 0.0, 1.0], 'mid': 0.0, 'max': 0.0,
            'slide_mid': [float(x) for x in d1.mean(axis=0)], 'slide_max': [float(x) for x in d2.mean(axis=0)]}


def needle_turn_circle(a, m, b):
    """A needle's pivot, axis and angles from the circle through its three poses' centroids (2026-12-18): the axis
    is the circle's normal, signed so min -> mid -> max turns the shorter total way; None if the centroids lie (nearly)
    on a line or too close to the pivot to tell (a needle balanced about its pivot)."""
    if len(a) < 3 or len(m) < 3 or len(b) < 3:
        return None
    r = _circle_turn(*(np.asarray(x).mean(0) for x in (a, m, b)))
    if r is None:
        # a needle balanced about its pivot: its tip (the vertex farthest from its centroid) instead
        def tip(x):
            x = np.asarray(x)
            return x[int(np.argmax(np.linalg.norm(x - x.mean(0), axis=1)))]
        r = _circle_turn(tip(a), tip(m), tip(b))
    return r


def _circle_turn(p0, p1, p2):
    u, v = p1 - p0, p2 - p0
    n = np.cross(u, v)
    nn = float(np.linalg.norm(n))
    if nn < 1e-9:
        return None
    n /= nn
    # circumcentre in the plane
    uu, vv, uv = u @ u, v @ v, u @ v
    d = 2.0 * (uu * vv - uv * uv)
    if abs(d) < 1e-12:
        return None
    s, t = (vv * (uu - uv)) / d, (uu * (vv - uv)) / d
    c = p0 + s * u + t * v
    rad = float(np.linalg.norm(p0 - c))
    if rad < 2e-3 or rad > 0.2:
        return None

    def ang(x, y, ax):
        x, y = x - c, y - c
        return float(np.arctan2(np.cross(x, y) @ ax, x @ y)) % (2 * np.pi)
    best = None
    for ax in (n, -n):
        a1, a2 = ang(p0, p1, ax), ang(p1, p2, ax)
        if best is None or a1 + a2 < best[1] + best[2]:
            best = (ax, a1, a2)
    ax, a1, a2 = best
    if a1 + a2 >= 2 * np.pi:
        return None
    return {'pivot': c.tolist(), 'axis': ax.tolist(), 'mid': a1, 'max': a1 + a2}


def _needle_turn_rigid(a, m, b):

    def rigid(A, B):
        ca, cb = A.mean(0), B.mean(0)
        U, _, Vt = np.linalg.svd((A - ca).T @ (B - cb))
        Rm = Vt.T @ np.diag([1, 1, np.sign(np.linalg.det(Vt.T @ U.T))]) @ U.T
        return Rm, cb - Rm @ ca

    def axis_angle(Rm):
        ax = np.array([Rm[2, 1] - Rm[1, 2], Rm[0, 2] - Rm[2, 0], Rm[1, 0] - Rm[0, 1]])
        return ax / max(np.linalg.norm(ax), 1e-12), float(np.arccos(np.clip((np.trace(Rm) - 1) / 2, -1, 1)))
    R1, t1 = rigid(a, m)
    R2, _ = rigid(m, b)
    ax1, an1 = axis_angle(R1)
    ax2, an2 = axis_angle(R2)
    if abs(float(ax1 @ ax2)) < 0.99 or np.abs(a @ R1.T + t1 - m).max() > 1e-3:
        return None
    pivot = np.linalg.lstsq(np.eye(3) - R1, t1, rcond=None)[0]
    pivot += ax1 * float((a.mean(0) - pivot) @ ax1)  # (the point of the axis level with the needle, not the least-norm one)
    return {'pivot': pivot.tolist(), 'axis': ax1.tolist(), 'mid': an1, 'max': an1 + an2 * float(np.sign(ax1 @ ax2))}


def _read_rgba_png(path):
    """An RGBA PNG as written by fir_read.write_png (8-bit RGBA, filter 0 on every row), else None."""
    import zlib
    try:
        d = open(path, 'rb').read()
    except OSError:
        return None
    if d[:8] != b'\x89PNG\r\n\x1a\n':
        return None
    i, idat, w = 8, b'', 0
    while i < len(d):
        n = struct.unpack('>I', d[i:i + 4])[0]
        t = d[i + 4:i + 8]
        c = d[i + 8:i + 8 + n]
        if t == b'IHDR':
            w, h, bd, ct = struct.unpack('>IIBB', c[:10])
            if bd != 8 or ct != 6:
                return None
        elif t == b'IDAT':
            idat += c
        i += 12 + n
    raw = np.frombuffer(zlib.decompress(idat), np.uint8).reshape(h, 1 + 4 * w)
    if np.any(raw[:, 0] != 0):
        return None
    return raw[:, 1:].reshape(h, w, 4)


def atlas_lightmaps(groups, tex_out, page=4096, pad=4):
    """Lightmaps packed into atlas pages, so the groups that differ only by their lightmap merge into one mesh (2026-11-27,
    the viewer's optimization: it is bound by Godot's draw calls on the CPU, one per group; groups are keyed (shader,
    base texture, lightmap, parameters), and the lightmap split them: CrownJewel 2,449 groups, 1,743 without it,
    RoadAtlanta 4,448 -> 722). A lightmap goes into a page when every part using it keeps its lightmap UVs in 0..1 (no
    tiling; up to 0.01 past the edge is clamped); it is copied with `pad` pixels of its own edge around it (filtering and the first mips do not bleed into a
    neighbour); shelf packing, tallest first. Pages: lmpage_NN.png in tex_out. --no-lm-atlas: off."""
    uses = {}
    for key, parts in groups.items():
        lm = key[2]
        if lm is None:
            continue
        ok = all(q[3] is not None and len(q[3]) and float(q[3].min()) >= -0.01 and float(q[3].max()) <= 1.01 for q in parts)
        uses[lm] = uses.get(lm, True) and ok
    imgs = {}
    for lm, ok in uses.items():
        if not ok:
            continue
        img = _read_rgba_png(os.path.join(tex_out, lm))
        if img is not None and img.shape[0] + 2 * pad <= page and img.shape[1] + 2 * pad <= page:
            imgs[lm] = img
    if not imgs:
        return groups
    # shelf packing
    order = sorted(imgs, key=lambda k: (-imgs[k].shape[0], -imgs[k].shape[1], k))
    place, pages, x, y, shelf = {}, [0], 0, 0, 0
    for k in order:
        h, w = imgs[k].shape[0] + 2 * pad, imgs[k].shape[1] + 2 * pad
        if x + w > page:
            x, y, shelf = 0, y + shelf, 0
        if y + h > page:
            pages.append(0)
            x, y, shelf = 0, 0, 0
        place[k] = (len(pages) - 1, x, y)
        x += w
        shelf = max(shelf, h)
    canvases = [np.zeros((page, page, 4), np.uint8) for _ in pages]
    for k, (pg, px, py) in place.items():
        img = imgs[k]
        padded = np.pad(img, ((pad, pad), (pad, pad), (0, 0)), mode='edge')
        canvases[pg][py:py + padded.shape[0], px:px + padded.shape[1]] = padded
    names = []
    for i, cv in enumerate(canvases):
        nm = 'lmpage_%02d.png' % i
        used = int(max((py + imgs[k].shape[0] + 2 * pad for k, (pg, px, py) in place.items() if pg == i), default=0))
        cv = np.ascontiguousarray(cv[:max(used, 1)])  # (the page's used rows only)
        fr.write_png(os.path.join(tex_out, nm), page, cv.shape[0], cv.tobytes())
        names.append((nm, cv.shape[0]))
    out = {}
    for key, parts in groups.items():
        lm = key[2]
        if lm not in place:
            out.setdefault(key, []).extend(parts)
            continue
        pg, px, py = place[lm]
        h, w = imgs[lm].shape[:2]
        ph = names[pg][1]
        sc = np.array([w / page, h / ph], np.float32)
        of = np.array([(px + pad) / page, (py + pad) / ph], np.float32)
        nk = (key[0], key[1], names[pg][0], key[3])
        for q in parts:
            # (UVs up to 0.01 past the edge, rounding at the lightmap's border: clamped to it)
            out.setdefault(nk, []).append((q[0], q[1], q[2], (np.clip(q[3], 0.0, 1.0) * sc + of).astype(np.float32)) + tuple(q[4:]))
    print(f'lightmap atlas: {len(place)} of {len(uses)} lightmaps in {len(pages)} page(s) of {page}; groups {len(groups)} -> {len(out)}')
    return out


PART_PVS, PVS_NODES, INST_BOX = {}, {}, {}  # (2026-12-06, the PVS: node -> .pvs instances; per layout, instance -> x / z box)

# (2026-12-09) The track's groups split into square cells of this many metres (FM3_EXPORT_CELL; 0 = one group per
# material over the whole track, as before). Each view drew every triangle of a group it saw anywhere: the Nordschleife
# triple frame ~37 M primitives (the 6.8 M-triangle scene in each of the screens and cube faces), GPU-bound on geometry.
# A part's triangles go to the cell of their centroid (x, z), its vertices compacted per cell; '#C<x>_<z>' joins the
# group key (stripped from the material name).
# Live, in-car (2026-12-09, separate boots): Nordschleife triple 133 (none) / 178 (256 m) / 203 (512) / 210 (1024) fps
# median; CrownJewel triple 246 / 265 / 280 / 294, single 394 / 410 / 433 / 427. Default 1024 m.
EXPORT_CELL = float(os.environ.get('FM3_EXPORT_CELL', '1024') or 0)

# (2026-12-09 night) FM3's levels of detail. A .pvs instance's flags bits 12-13 are its level (0 the near model; Sebring:
# 0 = 348 triangles, 1 = 36, 2 = 24 for one tree) and its u16[3] distances the switches between them, in metres (-1 =
# always; NaN = none): level k from d[k-1] to d[k]. Level 3 pairs with level 0 only (Sebring 790 of them: 88 -> 54,
# 304 -> 64 triangles) and is taken as the next one after it. An object = the instances at one position. Ranges follow the
# levels the object has: the first from 0, each next from the previous one's switch, **the last to infinity** (the
# game may drop an object past its last distance; not verified, so nothing vanishes). The '#R<begin>_<end>' group key
# (extras fm3_range, game metres at 720p; the viewer scales them by its resolution and sets visibility ranges, which
# Godot measures to each mesh's box centre); ranged groups use cells sized to their switch distance (lod_cell) and are
# widened by that cell's half diagonal both ways, so the levels overlap rather than leave a gap.
# **Off by default (FM3_EXPORT_LOD=1 on):** measured live on Sebring at triple (2026-12-09 night, same boot, FM3_LOD_TOGGLE,
# paired medians over ~80 periods): pictures identical from the track (offline 0.0), triangles -16 % (5.2 -> 4.4 M a
# frame) but draws +20 % (5,381 -> 6,446) and fps -3.7 %; with cells of half the switch distance (FM3_LOD_CELL_DIV=2)
# -4 %. Draws bound the frame, not triangles; worth trying again with a GPU-driven / merged track renderer.
EXPORT_LOD = os.environ.get('FM3_EXPORT_LOD', '0') == '1'


# (2026-12-13) The grain laid by world x / z: the shaders pass the game's own (vs o5), whose z is ours mirrored. FM3_EXPORT_XZ=0: ours as is
XZ = np.array([1.0, 1.0 if os.environ.get('FM3_EXPORT_XZ') == '0' else -1.0])


def lod_key(i):
    """An instance's switch distances, comparable (None: always drawn)."""
    d = [float(x) for x in i.get('lod', [-1, -1, -1])]
    return (None, None, None) if any(x < 0 for x in d if x == x) or all(x != x for x in d) else tuple(-1.0 if x != x else x for x in d)


def lod_ranges(instances):
    """{id(instance): (begin, end) | 'never'} for the instances drawn by distance."""
    by_pos = {}
    for i in instances:
        d = [float(x) for x in i.get('lod', [-1, -1, -1])]
        if any(x < 0 for x in d if x == x) or all(x != x for x in d):
            continue  # (-1: always drawn)
        by_pos.setdefault(tuple(round(float(x), 1) for x in i['pos']), []).append(i)
    out = {}
    inf = float('inf')
    for lst in by_pos.values():
        levels = sorted(set((i['flags'] >> 12) & 3 for i in lst))
        d = [float(x) if float(x) == float(x) else inf for x in lst[0]['lod']]
        if len(levels) < 2:
            continue  # (one level: drawn always, as before)
        bounds = {}
        b = 0.0
        for n, lv in enumerate(levels):
            e = inf if n == len(levels) - 1 else d[min(lv, 2)]
            bounds[lv] = 'never' if b == inf else (b, e)
            b = e
        for i in lst:
            out[id(i)] = bounds[(i['flags'] >> 12) & 3]
    return out


def lod_cell(rng):
    """The cell size (m) of a ranged group: about a quarter of the switch distance it must place."""
    b, e = rng
    p = e if e != float('inf') else b
    return max(32.0, min(EXPORT_CELL or 1024.0, p / float(os.environ.get('FM3_LOD_CELL_DIV', '4'))))


def compact_part(part):
    """The part with only the vertices its triangles use (2026-12-12). A model's meshes share one vertex buffer, and every
    mesh kept all of it: 63 % of CrownJewel's vertices were referenced by nothing (12.2 M stored, 4.6 M used), and each
    mesh's bounding box (Godot's culling, the PVS boxes) was the whole model's. FM3_EXPORT_COMPACT=0: as before."""
    P, T = part[0], part[1]
    if len(T) == 0 or os.environ.get('FM3_EXPORT_COMPACT') == '0':
        return part
    used, inv = np.unique(T.reshape(-1), return_inverse=True)
    n = len(P)
    if len(used) == n:
        return part

    def sl(a):
        return a[used] if isinstance(a, np.ndarray) and a.ndim >= 1 and len(a) == n else a
    ex = part[5]
    Pn = P[used]
    KEEP_P.append(Pn)  # (PART_PVS is keyed by id(): the arrays must stay alive)
    if id(P) in PART_PVS:
        PART_PVS[id(Pn)] = PART_PVS.pop(id(P))  # (P is freed: its id may come back as another array)
    return (Pn, inv.reshape(T.shape), sl(part[2]), sl(part[3]), part[4],
            {k: sl(v) for k, v in ex.items()} if isinstance(ex, dict) else ex)


KEEP_P = []


def split_cells(part, cell):
    """[(cell key suffix, part)]: the part's triangles by the cell of their centroid, each with only its vertices."""
    P, T = part[0], part[1]
    if len(T) == 0:
        return [('', part)]
    c = P[T].mean(axis=1)
    cx = np.floor(c[:, 0] / cell).astype(np.int64)
    cz = np.floor(c[:, 2] / cell).astype(np.int64)
    if cx.min() == cx.max() and cz.min() == cz.max():
        return [('#C%d_%d' % (cx[0], cz[0]), part)]
    out = []
    keys = cx * 1000003 + cz
    for k in np.unique(keys):
        sel = keys == k
        Ts = T[sel]
        used, inv = np.unique(Ts.reshape(-1), return_inverse=True)
        Tn = inv.reshape(Ts.shape)
        n = len(P)

        def sl(a):
            return a[used] if isinstance(a, np.ndarray) and a.ndim >= 1 and len(a) == n else a
        ex = part[5]
        exn = {kk: sl(vv) for kk, vv in ex.items()} if isinstance(ex, dict) else ex
        Pn = P[used]
        if id(P) in PART_PVS:
            PART_PVS[id(Pn)] = PART_PVS[id(P)]
        i0 = np.nonzero(sel)[0][0]
        out.append(('#C%d_%d' % (cx[i0], cz[i0]), (Pn, Tn, sl(part[2]), sl(part[3]), part[4], exn)))
    return out


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    src, out = sys.argv[1], sys.argv[2]
    texmap, lmmap, texmesh, capdir = {}, {}, {}, None
    if '--texmap' in sys.argv:
        capdir = sys.argv[sys.argv.index('--texmap') + 1]
        tm = json.load(open(os.path.join(capdir, 'track_materials.json')))
        texmap = {k: v for k, v in tm['materials'].items() if v['err'] < 0.02}
        lmmap = {k: v for k, v in tm['lightmaps'].items() if v.get('lm_err', 1) < 0.02}
        texmesh = {k: v for k, v in tm.get('meshes', {}).items() if v['err'] < 0.02}
    tex_out = os.path.splitext(out)[0] + '_tex'
    pv, by_model = None, {}
    F = np.diag([1.0, 1.0, -1.0])
    if '--pvs' in sys.argv:
        pvs_path_ = os.path.abspath(sys.argv[sys.argv.index('--pvs') + 1])
        pv = fm3_pvs.parse(open(pvs_path_, 'rb').read())
        if pv['version'] >= 27:
            fm3_tex.enable_fm4()  # (an FM4 track, FM4-IMPORT.md: its car cube's format)
        # Layouts as overlays (2026-12-04 night, PLAN-NEXT): every Ribbon_NN of the track places the same models (one
        # model table, one texture table: checked on NewYork, LeMans, CrownJewel) with its own instance list (LeMans 00
        # 7,520 instances, 01 16,507; CrownJewel 00 and 06 share 472) and its own lightmap per instance (NewYork 01: a
        # separate bake). The scene holds the union: each instance once, with the mask of the layouts that place it
        # (bit NN = Ribbon_NN; same model, position, rotation, lightmap entry and palette column = the same instance);
        # the groups split by mask, the material's extras say it (fm3_layouts), and the viewer shows the race's layout
        # only. --pvs names the default layout. FM3_LAYOUTS=0: that layout only, as before.
        LAYOUTS, LAYOUT_DIRS = {}, {}
        mr0_ = re.search(r'Ribbon_(\d+)', pvs_path_)
        DEFAULT_LAYOUT = int(mr0_.group(1)) if mr0_ else 0
        if mr0_ and os.environ.get('FM3_LAYOUTS') != '0':
            for f_ in sorted(glob.glob(os.path.join(os.path.dirname(os.path.dirname(pvs_path_)), 'Ribbon_*', '*.pvs'))):
                n_ = int(re.search(r'Ribbon_(\d+)', f_).group(1))
                try:
                    lp_ = pv if os.path.normcase(os.path.abspath(f_)) == os.path.normcase(pvs_path_) \
                        else fm3_pvs.parse(open(f_, 'rb').read())
                except (struct.error, ValueError) as e_:
                    # (2026-12-18: FM4 Alps' reverse layouts 03-05 do not parse yet: left out, the others kept)
                    print('layout %d left out: %s does not parse (%s)' % (n_, os.path.basename(f_), str(e_)[:60]))
                    continue
                LAYOUT_DIRS[n_] = os.path.dirname(os.path.abspath(f_))
                LAYOUTS[n_] = lp_
        if len(LAYOUTS) < 2:
            LAYOUTS, LAYOUT_DIRS = {DEFAULT_LAYOUT: pv}, {DEFAULT_LAYOUT: os.path.dirname(pvs_path_)}
        ALL_MASK = sum(1 << n_ for n_ in LAYOUTS)
        union_ = {}  # key -> [instance, mask] per occurrence
        # (2026-12-05) The instance flags' bits 12-13 are its level of detail (0 nearest; the .pvs LOD distances, e.g. a
        # tree's 300 / 450 / 600 m): a level-1 / -2 instance standing where a level-0 one does is that object's
        # farther model (NewYork 444 of 480, Sebring 4,011 of 4,051), and the game draws one level by distance. All were
        # drawn at once: New York's maple crowns were hidden behind their own billboard LODs. Those are left out (the
        # near model everywhere); a level > 0 instance alone stays. FM3_LOD_ALL=1: every level as before.
        # (2026-12-09 night) With finite distances (not -1) the levels are drawn by distance as the game does
        # (FM3_EXPORT_LOD=0: the near model everywhere, as before): see lod_ranges.
        lod_dropped = 0
        lod_never = 0
        lod_ranged = 0
        for n_, p_ in sorted(LAYOUTS.items(), key=lambda kv: (kv[0] != DEFAULT_LAYOUT, kv[0])):
            seen_ = {}
            idx_ = {id(i): k for k, i in enumerate(p_['instances'])}  # (its index in this layout's .pvs: _pvsnodes.json)
            lod0_ = set(tuple(round(float(x), 1) for x in i['pos']) for i in p_['instances'] if (i['flags'] >> 12) & 3 == 0)
            # (2026-12-12) World-space pieces all stand at (0, 0, 0): there the near model is one with the same distances.
            lodw_ = set(lod_key(i) for i in p_['instances'] if (i['flags'] >> 12) & 3 == 0 and not np.any(i['pos']))
            rng_ = lod_ranges(p_['instances']) if EXPORT_LOD else {}
            for i in p_['instances']:
                oid_ = id(i)
                r_ = rng_.get(oid_)
                if r_ == 'never':
                    lod_never += 1
                    continue
                if r_ is not None:
                    lod_ranged += 1
                    i = dict(i, lod_rng=r_)
                elif (i['flags'] >> 12) & 3 and os.environ.get('FM3_LOD_ALL') != '1' and not np.any(i['pos']) \
                        and os.environ.get('FM3_EXPORT_WORLDLOD') != '0':
                    if lod_key(i) in lodw_ and lod_key(i)[0] is not None:
                        if (i['flags'] >> 12) & 3 < 3 or i['lod'][0] <= 0:
                            lod_dropped += 1
                            continue
                        # (level 3: the model beyond the first distance; LeMans' and Amalfi's horizon cards BGmatte / Matte,
                        # their near model a dummy under the ground)
                        i = dict(i, beyond=int(i['lod'][0]))
                elif (i['flags'] >> 12) & 3 and os.environ.get('FM3_LOD_ALL') != '1' \
                        and tuple(round(float(x), 1) for x in i['pos']) in lod0_:
                    lod_dropped += 1
                    continue
                e_ = p_['textures'][i['lightmap']] if i['lightmap'] < len(p_['textures']) else None
                k_ = (i['model'], tuple(round(float(x), 2) for x in i['pos']), tuple(np.round(i['rot'], 3).ravel()),
                      (e_['id'], e_['rect']) if e_ else None, round(float(i.get('data_x', 0.0)), 3), i['flags'] >> 9 & 31)
                j_ = seen_.get(k_, 0)
                seen_[k_] = j_ + 1
                lst_ = union_.setdefault(k_, [])
                if j_ < len(lst_):
                    lst_[j_][1] |= 1 << n_
                    lst_[j_][0]['pvs_ix'][n_] = idx_[oid_]
                else:
                    lst_.append([dict(i, lightmap_entry=e_, pvs_ix={n_: idx_[oid_]}), 1 << n_])
        for lst_ in union_.values():
            for i, m_ in lst_:
                by_model.setdefault(i['model'], []).append(dict(i, layouts=m_))
        if lod_dropped:
            print(f'farther LOD instances left out (a level-0 one at the same place): {lod_dropped}')
        if lod_ranged or lod_never:
            print(f'levels of detail: {lod_ranged} instances drawn by distance, {lod_never} never reached (left out)')
        if len(LAYOUTS) > 1:
            n_part = sum(1 for lst_ in union_.values() for _, m_ in lst_ if m_ != ALL_MASK)
            print(f'layouts {sorted(LAYOUTS)} (default {DEFAULT_LAYOUT}): {sum(len(v) for v in union_.values())} instances, '
                  f'{n_part} in only some layouts')
    else:
        LAYOUTS, LAYOUT_DIRS, DEFAULT_LAYOUT, ALL_MASK = {}, {}, 0, 1

    def lay_suffix(mask):
        return f'#L{mask:x}' if mask != ALL_MASK else ''

    def per_layout(pattern):
        # A file of each layout's folder (CollObjs.xml, *.crowd): [(path, mask)], layouts with the same bytes together.
        found = {}
        for n_, d_ in sorted(LAYOUT_DIRS.items()):
            f_ = next(iter(sorted(glob.glob(os.path.join(d_, pattern)))), None)
            if f_:
                b_ = open(f_, 'rb').read()
                if b_ in found:
                    found[b_][1] |= 1 << n_
                else:
                    found[b_] = [f_, 1 << n_]
        return [tuple(v) for v in found.values()]
    bix_cache = {}
    # the track's own shader files (shaders/track/<NAME>.fxobj), by lower-case name
    shader_files = {os.path.basename(f_)[:-6].lower(): f_ for f_ in glob.glob(os.path.join(src, 'shaders', 'track', '*.fxobj'))}

    def write_bct(name, bc):
        # The texture's own compressed levels beside its PNG (2026-12-13, fm3_tex.bc_of; world_view.gd _load_bct): the game's
        # mips are ~2 darker a level and keep their one-bit alpha. FM3_EXPORT_BCT=0: none
        p_ = os.path.join(tex_out, name[:-4] + '.bct')
        if bc and os.environ.get('FM3_EXPORT_BCT') != '0':
            with open(p_, 'wb') as f_:
                f_.write(bc)
        elif os.path.exists(p_):
            os.remove(p_)

    def bix_png(tid):
        # Decode _0x<tid>.bix (+ _B) to a PNG in tex_out; the file name, or None.
        if tid in bix_cache:
            return bix_cache[tid]
        name = None
        hp = os.path.join(src, '_0x%08X.bix' % tid)
        bp = os.path.join(src, '_0x%08X_B.bix' % tid)
        if os.path.exists(hp) and os.path.exists(bp):
            hdr = fm3_tex.bix_header(open(hp, 'rb').read(64))
            base = open(bp, 'rb').read()
            if hdr and len(base) >= hdr['base']:
                img = fm3_tex.decode(base[:hdr['base']], hdr['w'], hdr['h'], hdr['format'], hdr['endian'])
                if img is not None:
                    os.makedirs(tex_out, exist_ok=True)
                    name = 'bix_%05x.png' % tid
                    fr.write_png(os.path.join(tex_out, name), img.shape[1], img.shape[0], img.tobytes())
                    write_bct(name, fm3_tex.bc_of(base, 0, hdr, hdr['mips'], (open(hp, 'rb').read(), hdr['header_size'])))
        if name is None and os.path.exists(os.path.join(src, '_0x%08X.bin' % tid)):
            # a texture in its own CAFF container (no .bix pair; 290 on CrownJewel): its full size, where the .stx
            # stream holds a smaller copy (the grandstand canopy: 64 x 64 vs 32 x 32)
            got = fm3_tex.load_caff_texture(os.path.join(src, '_0x%08X.bin' % tid))
            img = fm3_tex.decode_stx(*got) if got else None
            if img is not None:
                os.makedirs(tex_out, exist_ok=True)
                name = 'bin_%05x.png' % tid
                fr.write_png(os.path.join(tex_out, name), img.shape[1], img.shape[0], img.tobytes())
                write_bct(name, fm3_tex.bc_of(got[0], got[1]['gpu'], got[2], got[2]['mips']))
        if name is None and stx is not None and tid in stx['stream']:
            # textures without a .bix live only in the stx (77 on Ladera, some full size: the grass tufts' cards)
            img = fm3_tex.decode_stx(stx_data, stx, stx['stream'][tid])
            if img is not None:
                os.makedirs(tex_out, exist_ok=True)
                name = 'stx_%05x.png' % tid
                fr.write_png(os.path.join(tex_out, name), img.shape[1], img.shape[0], img.tobytes())
                e_ = stx['stream'][tid]
                write_bct(name, fm3_tex.bc_of(stx_data, stx['gpu'] + e_['offset'], e_, e_['mips']))
        bix_cache[tid] = name
        return name

    def palette_colours(tid):
        # A 32 x 1 palette texture's colours (0..1, gamma space as stored), or None.
        png = bix_png(tid)
        if not png:
            return None
        w_, h_, px_ = fir_frame.read_png(os.path.join(tex_out, png))
        a_ = np.frombuffer(bytes(px_), np.uint8).reshape(h_, w_, -1)
        return [(a_[0, min(w_ - 1, (i * w_) // 32), :3] / 255.0).tolist() for i in range(32)]

    def red_alpha_png(png):
        # A copy of a decoded texture whose alpha is its red channel (road lines); the file name.
        key = ('red_alpha', png)
        if key not in bix_cache:
            src_ = os.path.join(tex_out, png)
            if not os.path.exists(src_) and capdir and os.path.exists(os.path.join(capdir, png)):
                src_ = os.path.join(capdir, png)  # (a capture texture, not copied yet)
            w_, h_, px_ = fir_frame.read_png(src_)
            a_ = np.frombuffer(bytes(px_), np.uint8).reshape(h_, w_, -1)
            rgba = np.empty((h_, w_, 4), np.uint8)
            rgba[:, :, :3] = a_[:, :, :3]
            rgba[:, :, 3] = a_[:, :, 0]
            name_ = 'ra_' + png
            fr.write_png(os.path.join(tex_out, name_), w_, h_, rgba.tobytes())
            bix_cache[key] = name_
        return bix_cache[key]

    def mask_alpha_png(png, mask_png):
        # A copy of a road line's picture whose alpha is its red channel scaled by its mask texture's level
        # (rdline_blnd_spec_opac_3's material slot 2); the file name. CrownJewel's masks equal the picture's grey (red_alpha_png
        # gives the same), Catalunya's grid boxes are fainter: mask red 0.49 under a 0.79 picture.
        key = ('mask_alpha', png, mask_png)
        if key not in bix_cache:
            w_, h_, px_ = fir_frame.read_png(os.path.join(tex_out, png))
            a_ = np.frombuffer(bytes(px_), np.uint8).reshape(h_, w_, -1)
            mw, mh, mpx = fir_frame.read_png(os.path.join(tex_out, mask_png))
            m_ = np.frombuffer(bytes(mpx), np.uint8).reshape(mh, mw, -1)[:, :, 0]
            # (the mask's outline does not sit pixel for pixel on the picture's: used directly it thinned the paint,
            # Catalunya's boxes p99 62 vs the game's 95; so the picture's own shape (its red), scaled by the mask's level
            # over the picture's: p95 of each where painted)
            red = a_[:, :, 0].astype(np.float32)
            lvl_m = np.percentile(m_[m_ > 8], 95) if (m_ > 8).any() else 255.0
            lvl_r = np.percentile(red[red > 8], 95) if (red > 8).any() else 255.0
            k_ = min(1.0, float(lvl_m) / max(1.0, float(lvl_r)))
            rgba = np.empty((h_, w_, 4), np.uint8)
            rgba[:, :, :3] = a_[:, :, :3]
            rgba[:, :, 3] = np.clip(red * k_ + 0.5, 0, 255).astype(np.uint8)
            name_ = 'ma_' + png[:-4] + '_' + mask_png
            fr.write_png(os.path.join(tex_out, name_), w_, h_, rgba.tobytes())
            bix_cache[key] = name_
        return bix_cache[key]

    stx_path = glob.glob(os.path.join(src, '*.stx.bin'))
    stx = fm3_tex.load_stx(stx_path[0]) if (pv is not None and stx_path) else None
    stx_data = open(stx_path[0], 'rb').read() if stx else None
    # (2026-12-12: which atlas holds an entry, from the tiles' order and places: several atlases fill at the same time, and the
    # largest id <= the entry's gave 50-190 tiles a track an empty place (black trees on LeMans) and others a wrong one.
    # FM3_EXPORT_ATLAS=0: as before)
    stx_where = {}
    if stx and os.environ.get('FM3_EXPORT_ATLAS') != '0':
        stx_where = fm3_tex.stx_assign(stx, [t_ for l_ in (LAYOUTS.values() if LAYOUTS else [pv]) for t_ in l_['textures']], stx_data)
        print(f'lightmap atlases: {len(stx_where)} entries placed, '
              f'{sum(1 for i_, a_ in stx_where.items() if a_ != fm3_tex.stx_atlas_of(stx, i_))} not in the one opened last before them')

    def cube_png(tid, smallest=64):
        # (2026-12-13) a reflective material's own cube (material slot 1, Cube_MapSampler): its six faces (D3D order) as one 3 x 2
        # picture, from the .stx stream (256 x 256 DXT5 or 8888, the faces one after the other, 4 KiB aligned); the file name, or None.
        # The viewer's fm3_cube reads it
        if stx is None or tid not in stx['stream']:
            return None
        if ('cube', tid) not in bix_cache:
            e_ = stx['stream'][tid]
            bs_, bpb_ = fm3_tex.FORMATS.get(e_['format'], (4, 16, ''))[:2]
            f_ = (max(32, (e_['w'] + bs_ - 1) // bs_) * max(32, (e_['h'] + bs_ - 1) // bs_) * bpb_ + 4095) // 4096 * 4096
            o_ = stx['gpu'] + e_['offset']
            name = None
            if e_['w'] == e_['h'] and e_['w'] >= smallest and o_ + 6 * f_ <= len(stx_data):
                im_ = [fm3_tex.decode(stx_data[o_ + k_ * f_: o_ + (k_ + 1) * f_], e_['w'], e_['h'], e_['format'], e_['endian']) for k_ in range(6)]
                if all(i_ is not None for i_ in im_):
                    a_ = np.concatenate([np.concatenate([np.asarray(i_, np.uint8) for i_ in im_[r_:r_ + 3]], 1) for r_ in (0, 3)], 0).copy()
                    a_[..., 3] = 255
                    os.makedirs(tex_out, exist_ok=True)
                    name = 'cube_%05x.png' % tid
                    fr.write_png(os.path.join(tex_out, name), a_.shape[1], a_.shape[0], a_.tobytes())
            bix_cache[('cube', tid)] = name
        return bix_cache[('cube', tid)]

    def atlas_png(piece_id):
        # The stx lightmap atlas holding a .pvs atlas entry, as a PNG in tex_out; the file name, or None.
        a = (stx_where.get(piece_id) or fm3_tex.stx_atlas_of(stx, piece_id)) if stx else None
        if a is None:
            return None
        key = ('atlas', a)
        if key not in bix_cache:
            img = fm3_tex.decode_stx(stx_data, stx, stx['atlases'][a])
            name = None
            if img is not None:
                os.makedirs(tex_out, exist_ok=True)
                name = 'lmatlas_%05x.png' % a
                fr.write_png(os.path.join(tex_out, name), img.shape[1], img.shape[0], img.tobytes())
                e_ = stx['atlases'][a]
                write_bct(name, fm3_tex.bc_of(stx_data, stx['gpu'] + e_['offset'], e_, e_['mips']))
            bix_cache[key] = name
        return bix_cache[key]

    # Sky dome: FM3 centres it on the camera, lowered by SkyboxHeightOffset. Its vertices are written around the camera
    # (the height offset only), its nodes named 'skydome_...' at the camera (--camera-from's, else 0): the viewer keeps
    # them on its camera (world_view.gd), so the sky follows a flying or live camera on every track.
    sky_origin = np.zeros(3)
    fm4_sky_index = 1  # (FM4 TrackSettings.xml SkyboxIndex)
    sky_height = np.zeros(3)
    shadow_dir = None  # TrackSettings.xml ShadowLightDirection (game space): the sun of a capture-free scene
    tlm_dl = [0.3, 0.5]  # TrackSettings.xml TrackLightMapParams DarkPoint / LightPoint (the shade map's remap)
    crowd_shade = [1.0, 1.0, 1.0]  # TrackSettings <Crowds> dark_x/y/z: the crowd under the stands' roofs
    # The sky's brightness: TrackSettings skyScale (the game's sky shader scale; CrownJewel 1, where the unlit dome matched
    # the game within 6%). The per-track exposure is the viewer's final pass, for the sky as for everything else.
    sky_gain = 1.0
    sky_alpha_gain = 0.0
    if '--camera-from' in sys.argv:
        ref_ = json.load(open(sys.argv[sys.argv.index('--camera-from') + 1]))
        for n_ in ref_['nodes']:
            if 'camera' in n_ and 'matrix' in n_:
                sky_origin = np.array(n_['matrix'][12:15], float)
    if pv is not None:
        ts = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(sys.argv[sys.argv.index('--pvs') + 1]))),
                          'TrackSettings.xml')
        if os.path.exists(ts):
            ts_text = open(ts, errors='replace').read()
            mo = re.search(r'SkyboxHeightOffset value="([-0-9.]+)"', ts_text)
            if mo:
                sky_height = np.array([0.0, float(mo.group(1)), 0.0])
            # (FM4, 2026-12-16: the track's sky domes are numbered models SKY_<track>_Skydome_NNN; this picks one)
            mo = re.search(r'<SkyboxIndex value="(\d+)"', ts_text)
            if mo:
                fm4_sky_index = int(mo.group(1))
            mo = re.search(r'<Crowds [^>]*dark_x="([-0-9.]+)" dark_y="([-0-9.]+)" dark_z="([-0-9.]+)"', ts_text)
            if mo:
                crowd_shade = [float(mo.group(k)) for k in (1, 2, 3)]
            mo = re.search(r'LightCurveWhitePoint="([-0-9.e]+)"', ts_text)
            mo2 = re.search(r'<skyScale value="([-0-9.e]+)"', ts_text)
            # (2026-11-25: skyScale only. The white point's 275 / W was the exposure, which the viewer's final pass
            # (fm3_exposure.gdshader) now applies to the whole picture: Motegi's sky came out 1.19x the game's, 275 / 229.6)
            sky_gain = float(mo2.group(1)) if mo2 else 1.0
            # (2026-12-02) and skyGain: the sky shader's colour = texture.rgb x (skyScale + skyGain x texture.a)
            mo3 = re.search(r'<skyGain value="([-0-9.e]+)"', ts_text)
            sky_alpha_gain = float(mo3.group(1)) if mo3 else 0.0
            mo = re.search(r'<ShadowLightDirection x="([-0-9.e]+)" y="([-0-9.e]+)" z="([-0-9.e]+)"', ts_text)
            if mo:
                shadow_dir = np.array([float(mo.group(k)) for k in (1, 2, 3)])
            # The static world's light (fm3_baked / fm3_blend: albedo x lerp(c247, c248, lightmap)): c247 / c248 are this
            # track's DarkColor / LightColor (CrownJewel 0.14,0.14,0.18 / 1.58,1.57,1.5, the viewer's defaults); a side file
            # the viewer reads beside the glTF
            light_ = {}
            # (+ ShadowColor: the colour a dynamic object's sun shadow darkens the track to, per track; 2026-11-26)
            for tag in ('DarkColor', 'LightColor', 'ShadowColor', 'LightAmbient'):  # (LightAmbient: the surfaces lit at run time)
                mo = re.search(r'<%s r="([-0-9.e]+)" g="([-0-9.e]+)" b="([-0-9.e]+)"' % tag, ts_text)
                if mo:
                    light_[tag] = [float(mo.group(k)) for k in (1, 2, 3)]
            # the road's sun specular (the road shaders' shadowed variants: c223 = RoadSpecular, RoadSpecular2, RoadSkid,
            # RoadSkid2, c224 = RoadGlossiness, RoadGlossiness2, RoadLightmapDarkPoint, RoadLightmapLightPoint: read
            # from a live capture of MapleValley's road draws, 2026-11-24)
            mo = re.search(r'<RoadSpecular ([^>]*)/>', ts_text)
            if mo:
                at_ = dict(re.findall(r'(\w+)="([-0-9.e]+)"', mo.group(1)))
                try:
                    light_['RoadSpec'] = [float(at_[k]) for k in ('RoadSpecular', 'RoadSpecular2', 'RoadSkid', 'RoadSkid2')]
                    light_['RoadGloss'] = [float(at_[k]) for k in ('RoadGlossiness', 'RoadGlossiness2', 'RoadLightmapDarkPoint',
                                                                   'RoadLightmapLightPoint')]
                except KeyError:
                    pass
            # the game's exposure (its final pass, decoded 2026-11-25; LIVE.md "Other tracks"): ToneMappingLevels' dark / light
            # curves, TrackLumLimits, DesaturateAmount; the viewer applies them relative to CrownJewel's
            tone_ = track_tone(ts_text)
            if tone_:
                light_['Tone'] = tone_
            # the cars' light (2026-11-25): the paint shader's sun colour c179 = SHDir (Motegi's capture: 0.8 = SHDirRed..),
            # its vertex SH sky from SHTop / SHBottom; the viewer scales its CrownJewel-fitted car light by these
            mo = re.search(r'<SHLighting ([^>]*)/>', ts_text)
            if mo:
                at_ = dict(re.findall(r'(\w+)="([-0-9.e]+)"', mo.group(1)))
                try:
                    light_['SH'] = {k.lower(): [float(at_['SH%s%s' % (k, c)]) for c in ('Red', 'Green', 'Blue')]
                                    for k in ('Top', 'Bottom', 'Dir')}
                except KeyError:
                    pass
                try:
                    # (2026-11-30) the cockpit's own sky (its draws' vertex SH: SHCockpitTop / Bottom) and the sun's scale
                    # (CockpitDirectionalScalar = the cockpit pixel shaders' c209); their sun colour is SHDir (c179)
                    light_['SHCockpit'] = {k.lower(): [float(at_['SHCockpit%s%s' % (k, c)]) for c in ('Red', 'Green', 'Blue')]
                                           for k in ('Top', 'Bottom')}
                    light_['SHCockpit']['scalar'] = float(at_.get('CockpitDirectionalScalar', 1.5))
                    # (2026-12-12) and its own directional light (SHCockpitDir, its angles in degrees): 8 tracks have one
                    light_['SHCockpit']['dir'] = [float(at_.get('SHCockpitDir' + c, 0)) for c in ('Red', 'Green', 'Blue')]
                    light_['SHCockpit']['angles'] = [float(at_.get('SHCockpitDir' + c, 0)) for c in ('Theta', 'Phi')]
                except KeyError:
                    pass
            m_tlm = re.search(r'<TrackLightMapParams\s+DarkPoint="([-0-9.]+)"\s+LightPoint="([-0-9.]+)"', ts_text)
            if m_tlm:
                tlm_dl[:] = [float(m_tlm.group(1)), float(m_tlm.group(2))]
                light_['TrackLightMap'] = list(tlm_dl)
            fog_ = track_fog(ts_text)
            if fog_:
                light_['Fog'] = fog_
            # the 3D people's light (2026-11-27): the game's crowd pixel shader b32f44c528968ecc is
            # albedo x (dark + (light - dark) x saturate(n.l)) with TrackSettings <Crowds> dark / light
            cr_ = track_crowds(ts_text)
            if cr_:
                light_['Crowds'] = cr_
            # the sun's glare (2026-12-13, fm3_sun.py: its place, quad, texture and SunSize / SunAdjust)
            try:
                sun_ = fm3_sun.sun(os.path.dirname(ts), src, os.path.splitext(out)[0] + '_tex')
            except Exception as e_:  # (a scene without it is still a scene)
                sun_ = None
                print('no sun glare:', repr(e_))
            if sun_:
                light_['Sun'] = sun_
            try:
                road_ = fm3_road.road(os.path.dirname(ts), os.path.splitext(out)[0] + '_tex')  # (the asphalt: fm3_road.gd)
            except Exception as e_:
                road_ = None
                print('no road texture:', repr(e_))
            if road_:
                light_['RoadTex'] = road_
            if fm3_tex.FM4 and light_ and 'Tone' not in light_:
                fm4_light(light_, ts_text)
            if light_:
                with open(os.path.splitext(out)[0] + '_track.json', 'w', newline='') as f_:
                    json.dump(light_, f_)
    uv_fixed, uv_differs = {}, {}
    n_specs = {}  # (shader -> meshes with a sun highlight)
    ANIM = fm3_anim.Collector(src, out, bix_png)  # (flags, Ferris wheels)
    sky_cam = sky_origin.copy()
    fm4_sky_left = 0
    families_used = {}
    groups = {}
    nfiles = textured = lit = from_files = placed = unplaced = 0
    for path in sorted(glob.glob(os.path.join(src, '*.rmb.bin'))):
        data = open(path, 'rb').read()
        model = fm3_track.parse(data)
        nfiles += 1
        is_sky = os.path.basename(path).endswith('out.sky.rmb.bin')
        # (FM4, 2026-12-16; model files of version 6, FM3's are 4) the sky domes are ordinary numbered models named
        # SKY_<track>_Skydome_NNN, one per TrackSettings SkyboxIndex (TopGear: 001 and 002, both placed by the .pvs: drawn
        # together they striped the sky). The one of the track's SkyboxIndex is the sky dome (textures from its own .pvs
        # entries), the others are left out.
        fm4_sky = None
        if not is_sky and data[:4] == b'\0\0\0\x06' and model['meshes']:
            # (2026-12-17: Hockenheim names them SKY_HOCK_001 / 002; SKY_SunSphere_001 / SKY_SunFlare_001 are not domes)
            mo_sky = re.match(r'^SKY_(?!Sun)(?:.*_)?(\d+)$', model['meshes'][0]['name'] or '')
            if mo_sky:
                if int(mo_sky.group(1)) != fm4_sky_index:
                    fm4_sky_left += 1
                    continue
                is_sky = fm4_sky = True
        if is_sky:
            # The sky dome: 16-byte vertices are position + u16 UV pair; FM3 centres it on the camera, lowered by the
            # track's SkyboxHeightOffset (TrackSettings.xml), and draws it unlit behind everything.
            for me_ in model['meshes']:
                raw_ = np.frombuffer(me_['raw'], np.uint8).reshape(-1, me_['stride'])
                me_['uv0'] = raw_[:, 12:16].copy().view('>u2').reshape(-1, 2) / 65535.0
                me_['normals'] = None
        file_tex, file_lm, mesh_tex, mesh_lm, mesh_mat = {}, None, {}, {}, {}
        file_texs = {}  # (each material's whole texture block, in shader-slot order: the sea's wave normals)
        mm = re.search(r'out\.(\d+)\.rmb', path)
        if pv is not None and mm and int(mm.group(1)) < len(pv['models']):
            mid = int(mm.group(1))
            entries = [pv['textures'][t] for t in pv['models'][mid]['textures'] if t < len(pv['textures'])]
            plain = [e['id'] for e in entries if e['rect'] == (1.0, 1.0, 0.0, 0.0)]
            atlas = [e for e in entries if e['rect'] != (1.0, 1.0, 0.0, 0.0)]
            shaders = [x.decode() for x in re.findall(rb'shaders\\track\\([a-z0-9_]+)', data)]
            counts = []
            for sh in shaders:
                mt = re.search(r'_(\d)(?:_|$)', sh)
                counts.append(int(mt.group(1)) if mt else 1)
            starts = np.cumsum([0] + counts[:-1]).tolist()
            order = []
            for me_ in model['meshes']:
                if me_['material'] not in order:
                    order.append(me_['material'])
            for k, mat_name in enumerate(order):
                if k < len(starts) and starts[k] < len(plain):
                    sh_k = shaders[k] if k < len(shaders) else ''
                    # (anim_flag_diff_spec_bump_2_nolm, Catalunya's 102 flags: its first texture is the cloth's wrinkle
                    # map (grey), the second the flag's picture)
                    j = starts[k] + (1 if sh_k.startswith('anim_flag') and starts[k] + 1 < len(plain) else 0)
                    file_tex[mat_name] = (plain[j], sh_k)
                    file_texs[mat_name] = plain[starts[k]:starts[k] + (counts[k] if k < len(counts) else 1)]
            if atlas:
                file_lm = atlas[0]
            # The file's own material table (fm3_track._parse_materials): slot 0 = base texture, slot 7 = lightmap,
            # both indices into this model's .pvs texture list; overrides the shader-block guess above.
            texl = pv['models'][mid]['textures']
            for me_ in model['meshes']:
                mats_ = model.get('materials')
                if not mats_ or me_.get('material_index', 99999) >= len(mats_):
                    continue
                mt_ = mats_[me_['material_index']]
                sl = mt_['slots']
                shn = shaders[mt_['shader']] if mt_['shader'] < len(shaders) else ''
                mesh_mat[me_['index_offset']] = (shn, mt_, texl)
                if shn.startswith('clr_') and mt_.get('params') and me_.get('material'):
                    CLR_FLAT[me_['material']] = [float(v) for v in mt_['params'][0][:3]]
                if os.environ.get('FM3_DEBUG_MAT') and os.environ['FM3_DEBUG_MAT'].lower() in ((me_['material'] or '') + ' ' + shn).lower():
                    # (debugging aid: a material's shader, parameters and per-slot texture ids)
                    print('mat', os.path.basename(path), me_['material'], shn, 'stride', me_.get('stride'), [list(map(float, q)) for q in mt_['params']],
                          ['%x' % pv['textures'][texl[s]]['id'] if 0 <= s < len(texl) else None for s in sl])
                # (FM4, model files of version 6, 2026-12-16: shldr_diff_spec_decal_mult_norm_5's slot 0 is a speckle mask
                # the shader multiplies over slot 1, the concrete: TopGear's aprons came out white with black dots)
                b0 = 1 if data[:4] == b'\0\0\0\x06' and 'decal_mult' in shn and len(sl) > 1 and 0 <= sl[1] < len(texl) else 0
                if sl and 0 <= sl[b0] < len(texl):
                    mesh_tex[me_['index_offset']] = (pv['textures'][texl[sl[b0]]]['id'], shn)
                if len(sl) > 7 and 0 <= sl[7] < len(texl):
                    mesh_lm[me_['index_offset']] = pv['textures'][texl[sl[7]]]
        if is_sky and not fm4_sky and pv is not None and model.get('materials'):
            # The sky dome's textures: its material slots 0..n-1 (one per sky mesh) are the last n of the .pvs texture
            # entries with flags 1, in id order (streamed from the .stx; no .pvs model lists them). Checked on
            # CrownJewel against the captured sky: sky1..4 = ids 3509 / 3510 / 3507 / 3508, mean |diff| 3.5-6 (sky5 the
            # zenith cap, sky6 the landscape below the horizon, both drawn too); AmalfiGP, Suzuka, NewYork and LeMans
            # have 5 such entries for 5 sky meshes.
            n_sky = len(model['materials'])
            ones = sorted(t['id'] for t in pv['textures'] if t['flags'] == 1)
            if len(ones) >= n_sky:
                for me_ in model['meshes']:
                    sl = model['materials'][me_['material_index']]['slots']
                    if sl and 0 <= sl[0] < n_sky:
                        mesh_tex[me_['index_offset']] = (ones[len(ones) - n_sky + sl[0]], 'sky_diff_1')
        # Placements: (3x3, translation, lightmap entry or None); world-space files once, as they are.
        places = [(np.eye(3), np.zeros(3), None, 0, ALL_MASK, None, None)]
        if is_sky:
            places = [(np.eye(3), sky_height, None, 0, ALL_MASK, None, None)]
        # (2026-12-13) the sun glow is placed by the game's code, not by a layout: kept (dropped with the others on 12-12)
        flare_ = pv is not None and mm and int(mm.group(1)) < len(pv['models']) and any(
            'track\\flare_' in pv['shaders'][s_] for s_ in pv['models'][int(mm.group(1))]['shaders'])
        if pv is not None and mm and int(mm.group(1)) not in by_model and not flare_ and os.environ.get('FM3_EXPORT_UNPLACED') != '1':
            # (2026-12-12) No layout places this file (the cones' models), or only as a farther level left out above: it was
            # taken for a world-space piece and drawn for good, at the origin (LeMans 192 files, its horizon cards in the
            # middle of the track). World-space pieces are instances too, at (0, 0, 0).
            unplaced += 1
            continue
        if pv is not None and mm and int(mm.group(1)) in by_model:
            places = []
            for ins in by_model[int(mm.group(1))]:
                e = ins['lightmap_entry'] if 'lightmap_entry' in ins else (
                    pv['textures'][ins['lightmap']] if ins['lightmap'] < len(pv['textures']) else None)
                # (the 4th: the instance's palette column, its data_x (ModelData.x, fm3_pvs; 2026-11-30 late: the flags'
                # bits 9-13 before, FM3_PAL_FLAGS=1), diff_clr_spec_2's palette u, see below)
                dx_ = ins.get('data_x', 0.0)
                pal_i = (ins['flags'] >> 9) & 31 if (os.environ.get('FM3_PAL_FLAGS') == '1' or not (0 <= dx_ < 32))                     else int(dx_)
                places.append((F @ ins['rot'].T, F @ np.array(ins['pos']), e if (e and e['rect'][0] < 0.9) else None,
                               pal_i, ins.get('layouts', ALL_MASK), ins.get('pvs_ix'), ins.get('lod_rng') or (('beyond', ins['beyond']) if ins.get('beyond') else None)))
            placed += len(places)
        for me in model['meshes']:
            if me['indices'] is None:
                continue
            tris = np.array(fm3_track.triangles(me), dtype=np.int64)
            if not len(tris):
                continue
            P0 = me['positions']
            if not np.all(np.isfinite(P0)):
                continue
            name = me['material'] or 'unnamed'
            # (files without a material table, AmalfiGP's sea: the shader from the file's shader blocks, file_tex)
            shader_ = (mesh_mat.get(me['index_offset']) or ('',))[0] or (file_tex.get(name) or ('', ''))[1]
            if (me['name'] or '').upper().startswith('OCCLUD') or name.upper().startswith('OCCLUD'):
                continue  # occlusion geometry (RoadAmerica's OCCLUD_RdAm_*, Sebring, Mugello): never drawn, a grey wall
            if shader_.startswith('clr_0') and float(np.max(np.ptp(P0[:, [0, 2]], axis=0))) > 2000.0:
                # (2026-11-30) a plain-colour shell over the whole track (the Nordschleife's 'dark': 482 vertices, 7.7 x 6.7
                # km, 256-603 m high): it lies over the verges beside the road (an ID render from the live grid camera:
                # the brown verge left of the start was this mesh, not the grass), so the game does not draw it there:
                # left out (smaller clr_0 meshes stay)
                continue
            if (me['name'] or '').startswith('LGHT_') or shader_.startswith('sun_contribution'):
                # light volumes/cookies (no material); and the sun sphere (SKY_Sun_001, sun_contribution: 2026-12-03, a
                # MapleValley capture: the game draws it only inside an occlusion query, with the sky's pixel shader, to
                # measure how much of the sun shows: never seen; it was a grey 33 m ball at the world's origin here)
                continue
            is_flare = shader_.startswith('flare_')
            if is_flare:
                # the sun glow (SKY_SunFlare_*, flare_diff_opac_rgba, a 1847-unit quad round the origin, stride 16: its
                # UV a u16 pair at byte 12 as the sky's): the game draws it additive, no depth test, with a matrix the CPU
                # builds each frame (a billboard at the sun, sized by the occlusion answer); the viewer does that
                # (world_view.gd, nodes 'sunflare_...'). FM3_SUNFLARE=0 leaves it out as before.
                if os.environ.get('FM3_SUNFLARE') == '0' or me['stride'] != 16:
                    continue
                raw_ = np.frombuffer(me['raw'], np.uint8).reshape(-1, me['stride'])
                me = dict(me, uv0=raw_[:, 12:16].copy().view('>u2').reshape(-1, 2) / 65535.0, normals=None)
            if fm3_anim.water(shader_) and pv is not None and os.environ.get('FM3_EXPORT_WATER') != '0' and mesh_mat.get(me['index_offset']) is not None:
                # (2026-12-13) the sea, lakes, rivers and their foam by their own shaders (fm3_anim.water_code), beside the flags in
                # <scene>_anim.json. FM3_EXPORT_WATER=0: the fitted sea and glossy lakes as before
                _, mt_, texl_ = mesh_mat[me['index_offset']]
                ids_ = [pv['textures'][texl_[k]]['id'] if 0 <= k < len(texl_) else None for k in mt_['slots'][:5]]
                txs_ = [None if t_ is None else (cube_png(t_, 8) if k_ == 0 and not shader_.startswith('add_') else bix_png(t_)) for k_, t_ in enumerate(ids_)]
                cl_ = fm3_track.vertex_colour(me, fm3_anim.water(shader_)[1]['c']) if 'c' in fm3_anim.water(shader_)[1] else None
                ok_ = bool(places) and all(t_ is not None for t_, i_ in zip(txs_, ids_) if i_ is not None)
                if not ok_:
                    print('water: %s in %s: pictures %s of %s' % (shader_, os.path.basename(path), txs_, ['%x' % i_ if i_ is not None else None for i_ in ids_]))
                for q_ in places if ok_ else []:
                    lp_, lr_ = None, (0.0, 0.0, 1.0, 1.0)
                    le_ = q_[2] or mesh_lm.get(me['index_offset']) or file_lm
                    if le_:
                        lp_ = bix_png(le_['id'])
                        if lp_ is None:
                            lp_ = atlas_png(le_['id'])
                            sx, sy, ox, oy = le_['rect']
                            lr_ = (ox, oy, sx, sy)
                    ok_ = ANIM.add_water(shader_, me, tris, mt_, txs_, cl_, lp_, lr_, q_[0], q_[1], q_[4]) and ok_
                if ok_:
                    continue
            if fm3_anim.wanted(shader_) and pv is not None and mm and os.environ.get('FM3_EXPORT_ANIM') != '0' \
                    and mesh_mat.get(me['index_offset']) is not None:
                # (2026-12-13) flags, flagpoles, Ferris wheels: moved by their own vertex shader (fm3_anim.py: a side file the
                # viewer draws as instances with their phases). FM3_EXPORT_ANIM=0: still, as before
                _, mt_, texl_ = mesh_mat[me['index_offset']]
                ids_ = [pv['textures'][texl_[k]]['id'] if 0 <= k < len(texl_) else None for k in mt_['slots']]
                ins_ = by_model.get(int(mm.group(1)), [])
                pl_ = []
                for q_, i_ in zip(places, ins_):
                    lm_ = 1.0
                    if 'nolm' not in shader_ and q_[2] is not None:
                        # (the lightmap at the instance's place, one value: a flag's own unwrap holds little more)
                        ap_ = bix_png(q_[2]['id']) or atlas_png(q_[2]['id'])
                        if ap_:
                            if ap_ not in LM_IMG_CACHE:
                                LM_IMG_CACHE[ap_] = _read_rgba_png(os.path.join(tex_out, ap_))
                            im_ = LM_IMG_CACHE[ap_]
                            sx, sy, ox, oy = q_[2]['rect']
                            if bix_png(q_[2]['id']):
                                sx, sy, ox, oy = 1.0, 1.0, 0.0, 0.0
                            h_, w_ = im_.shape[:2]
                            c_ = im_[int(oy * h_):max(int(oy * h_) + 1, int((oy + sy) * h_)), int(ox * w_):max(int(ox * w_) + 1, int((ox + sx) * w_)), :3]
                            lm_ = float(c_.mean()) / 255.0 if c_.size else 1.0
                    pl_.append((q_[0], q_[1], lm_, None, q_[4], None, q_[6], i_.get('data_x', 0.0)))
                if pl_ and ANIM.add(shader_, me, tris, mt_, ids_, pl_, F):
                    continue
            if shader_.startswith('tree_') and me['stride'] == 24:
                # tree card shaders read UV0 at byte 12 (where other layouts keep the normal): 12 of 13 captured draws
                me = dict(me, uv0=fm3_track.uv_pair(me, 12))
                if 'vclr' in shader_:
                    # (tree_diff_opac_vclr_2_2sd_notanfade: byte 12 is its vertex colour (as UVs: -4.2 .. 4.3), bytes 16 and
                    # 20 the two 0..1 UVs (texture, lightmap): 2026-11-30, CrownJewel's 5 meshes of it)
                    me = dict(me, uv0=fm3_track.uv_pair(me, 16), uv1=fm3_track.uv_pair(me, 20))
                else:
                    # and the lightmap's UV at byte 16 (0..1 over the whole model; byte 12 is 0..1 per card): without
                    # it the lightmap took UV0 and each card spanned the whole lightmap: CrownJewel's hill cypresses
                    # (shrub, tree_diff_opac_2_2sd) near black where the game's are lit (2026-11-30; byte 20 is
                    # something else, -38 .. 14 on RoadAtlanta).
                    me = dict(me, uv1=fm3_track.uv_pair(me, 16))
                    if os.environ.get('FM3_TREE_UV16') == '1':  # (test: the texture's UV at byte 16, the lightmap's at 12)
                        me = dict(me, uv0=fm3_track.uv_pair(me, 16), uv1=fm3_track.uv_pair(me, 12))
                    if os.environ.get('FM3_TREE_RAWUV') == '1':  # (test: byte 12 without the mesh's UV tile / offset)
                        raw_t = np.frombuffer(me['raw'], np.uint8).reshape(-1, me['stride'])
                        me = dict(me, uv0=raw_t[:, 12:16].copy().view('>u2').reshape(-1, 2).astype(np.float64) / 65535.0)
                    if os.environ.get('FM3_TREE_UFLIP') == '1':  # (test: u mirrored)
                        me = dict(me, uv0=me['uv0'] * np.array([-1.0, 1.0]) + np.array([1.0, 0.0]))
                    if os.environ.get('FM3_TREE_VFLIP') == '1':  # (test: v mirrored)
                        me = dict(me, uv0=me['uv0'] * np.array([1.0, -1.0]) + np.array([0.0, 1.0]))
                    u12 = me['uv0']
                    if len(u12) and (float(np.ptp(u12[:, 0])) < 0.01 or float(u12.min()) < -0.1 or float(u12.max()) > 1.1):
                        # (byte 12 not a UV but the vclr layout's vertex colour: AmalfiGP's palm fronds (PalmLeaves_3,
                        # Palm_leaf1, tree_* without vclr in our material match) had u stuck at 1.0 and were cut away
                        # entirely; bytes 16 / 20 are their 0..1 UVs, 2026-11-30)
                        u16, u20 = fm3_track.uv_pair(me, 16), fm3_track.uv_pair(me, 20)
                        if u16.min() > -0.1 and u16.max() < 1.1 and u20.min() > -0.1 and u20.max() < 1.1:
                            me = dict(me, uv0=u16, uv1=u20)
            elif shader_ == 'tree_diff_opac_vclr_2_2sd_nofade' and me['stride'] == 20:
                me = dict(me, uv0=fm3_track.uv_pair(me, 16), uv1=None)  # (Autopark's cacti: their light per vertex at byte 12, below)
            if shader_.startswith('treecard_') and me['stride'] == 20 and os.environ.get('FM3_TREECARD_UV') != '16':
                # treecard_* (treecard_diff_opac_2_2sd: Fujimi's hillside card walls): the texture's UV at byte 12, the
                # lightmap's at byte 16. With byte 16 for both, each card's cut-out spread over the whole wall: square
                # blocks of forest on the hills (2026-11-30, gone in a render from the live grid camera; FM3_TREECARD_UV=16
                # as before)
                me = dict(me, uv0=fm3_track.uv_pair(me, 12), uv1=fm3_track.uv_pair(me, 16))
            if shader_ == 'diff_opac_vert_2' and me['stride'] >= 28:
                me = dict(me, uv0=fm3_track.uv_pair(me, 16), uv1=fm3_track.uv_pair(me, 20))  # (its colour is at byte 24)
            elif 'nolm_vclr' in shader_ and me['stride'] == 20:
                me = dict(me, uv0=fm3_track.uv_pair(me, 12), uv1=None)  # (its light per vertex at byte 16, see below)
            elif '_vert' in shader_ and me['stride'] >= 28:
                # *_vert_* shaders (barr_shad_diff_spec_vert_1: MapleValley's Castrol barriers; diff_spec_vert_1): their vertex
                # shader fetches position, normal (12), a vertex colour (16), then the texture's UV (20) and the lightmap's
                # (24); read as UV0, the colour at 16 smeared the banners into a plain wall
                me = dict(me, uv0=fm3_track.uv_pair(me, 20), uv1=fm3_track.uv_pair(me, 24))
            if shader_.startswith('anim_diff_scroll') and me['stride'] == 20:
                # scrolling signs (anim_diff_scrollu_glow_1: NewYork's LED ticker, a 512 x 32 text strip): the texture's UV
                # at byte 12 (0..1), byte 16 the lightmap's (as UV0 the text was a smear); the scroll by time is left out
                me = dict(me, uv0=fm3_track.uv_pair(me, 12), uv1=fm3_track.uv_pair(me, 16))
            if shader_.startswith('bush_') and me['stride'] == 20:
                # tree walls (bush_diff_opac_2_2sd, Suzuka's Treewall): as the grass cards, the texture's UV at byte 12
                # (0.06..1 across, repeating along the wall), byte 16 the 0..1 lightmap over the whole 300-600 m wall
                me = dict(me, uv0=fm3_track.uv_pair(me, 12), uv1=fm3_track.uv_pair(me, 16))
            if shader_.startswith('grass_') and me['stride'] == 20:
                # grass tuft cards: UV0 at byte 12 (0..1 across each card), the lightmap at 16
                u12 = fm3_track.uv_pair(me, 12)
                if np.ptp(u12[:, 0]) > 0.9 and np.ptp(u12[:, 1]) > 0.9:
                    me = dict(me, uv0=u12, uv1=fm3_track.uv_pair(me, 16))
            if os.environ.get('FM3_EXPORT_UVCODE') != '0' and shader_files.get(shader_) and me.get('uv0') is not None:
                # (2026-12-13) the shader's own vertex and pixel code says which bytes feed which texture (fm3_trackshader.uv_bytes):
                # the rules above missed the grass tufts whose texture strip is not the full 0..1 (the whole texture squeezed flat
                # into every card, its light from a wrong place: 1 of 17,000 meshes looked at by eye). FM3_EXPORT_UVCODE=0: the rules
                ub_ = fm3_trackshader.uv_bytes(shader_files[shader_])
                if ub_ and ub_[1] == me['stride']:
                    by_ = {n_.lower(): o_ for o_, n_ in ub_[0].values()}
                    db_ = next((o_ for n_, o_ in by_.items() if n_.startswith('diffuse')), None)
                    lb_ = by_.get('light_mapsampler')
                    n0_ = fm3_track.uv_pair(me, db_) if db_ is not None and 12 <= db_ < me['stride'] else me['uv0']
                    n1_ = fm3_track.uv_pair(me, lb_) if lb_ is not None and 12 <= lb_ < me['stride'] else me.get('uv1')
                    ch_ = (not np.allclose(n0_, me['uv0'], atol=1e-4), n1_ is not None and (me.get('uv1') is None or not np.allclose(n1_, me['uv1'], atol=1e-4)))
                    if any(ch_):
                        uv_fixed[(shader_, me['stride'], ch_)] = uv_fixed.get((shader_, me['stride'], ch_), 0) + 1
                        me = dict(me, uv0=n0_, uv1=n1_)
            # Captured texture for this very mesh, else the game files' own, else a capture of the same material name.
            rec = texmesh.get(f"{os.path.basename(path)}@{me['index_offset']}")
            uv = apply_uv(rec['chan'], rec['a'], rec['b'], me) if rec else None
            base_png = rec['base'] if uv is not None else None
            ft = mesh_tex.get(me['index_offset']) or file_tex.get(name)
            if uv is None and ft and me.get('uv0') is not None:
                tid_ = ft[0]
                mm_b = mesh_mat.get(me['index_offset'])
                tb_ = fm3_trackshader.simple_terms(shader_files[ft[1]]) if shader_files.get(ft[1]) else {}
                if tb_.get('base_slot') and mm_b and tb_['base_slot'] < len(mm_b[1]['slots']):
                    # the base texture in another slot (diff_spec_opac_refl_3 & co: slot 0 is the SPEC mask, the diffuse
                    # is slot 2: 828 meshes drew their specular mask as colour)
                    sl_b = mm_b[1]['slots'][tb_['base_slot']]
                    if 0 <= sl_b < len(mm_b[2]):
                        tid_ = pv['textures'][mm_b[2][sl_b]]['id']
                png = bix_png(tid_)
                if png:
                    sh = ft[1]
                    # grass_* cards are soft decals (flat tuft shadows, upright tufts): alpha-blended; other opac: cut out
                    rec = {'factor': [1, 1, 1, 1], 'blend': 'BLEND' if sh.startswith('grass') else
                           ('MASK' if ('opac' in sh or 'tree' in sh) else False)}
                    rec['bias'] = fm3_bias.one(sh)
                    if 'clampv' in sh:
                        rec['clampv'] = True
                    if 'clampv' not in sh and os.environ.get('FM3_A2C_THIN') != '1' or sh.startswith(('chain', 'tree', 'bush')):
                        # alpha-to-coverage in the viewer (fm3_baked_cut) on the cut-outs but the *_clampv_* cards,
                        # whose mid alpha it drew translucent (Fujimi's mountain cards: grey wedges in the sky,
                        # 2026-12-02; live, one boot: coverage on every cut-out 21.1 / 19.1 / 18.4, on chain / tree /
                        # bush only 17.5 / 15.9 / 14.8, while the GP's fences (diff_opac_*) want it: there every
                        # cut-out 20.0 vs 20.2). FM3_A2C_THIN=1: chain / tree / bush only
                        rec['a2c'] = True
                    # the game's own cut-out of each shader (2026-12-12, RB_COLORCONTROL in three captures, the pixel shaders
                    # named by their hashes): alpha to mask on one sample a pixel, the threshold 1 - offset / 4: offsets
                    # 2222 = a plain test at half (bush, treecard, diff_spec_opac, diff_opac_2, barr_shad ...), 3112 =
                    # whole from 0.75 (tree, chain, diff_opac_2_2sd / clampv), 3102 = the alpha itself (grass)
                    if rec['blend'] == 'MASK':
                        rec['cov'] = 75 if sh.startswith(('chain', 'tree_')) or sh in ('diff_opac_2_2sd', 'diff_opac_clampv_2') else 50
                    if sh in ('tree_diff_opac_2_2sd', 'tree_diff_opac_vclr_2_2sd') and os.environ.get('FM3_TREEFADE') != '0':
                        # (only these two carry the fade (their vertex shaders' literals 0.4226 / 3.5151); not
                        # tree_diff_opac_2 (one-sided) nor the *_nofade / *_notanfade ones)
                        # (2026-12-05) tree_diff_opac_2_2sd's vertex shader (fm3_trackshader.py --vs): alpha x a factor
                        # from how squarely the card faces the camera, k = 3.5151 (|n.v| - cos 65 deg), 1.2 k (1 + 0.0066 d):
                        # edge-on cards fade out, facing ones are boosted (New York's maple crowns: their leaves' alpha
                        # averages 0.125 where sampled, so ours showed bare branches). The viewer applies it
                        # (extras fm3_treefade); FM3_TREEFADE=0 off
                        rec['treefade'] = True
                    # (2026-12-13, every *opac* shader's vertex code read: three have a factor on the alpha. 1: trees by angle and
                    # distance, 2: by distance alone, 3: the chain fences', by angle and distance. draw_frag.glsl fade_factor)
                    if os.environ.get('FM3_TREEFADE') != '0':
                        if sh in ('tree_diff_opac_2_2sd', 'tree_diff_opac_vclr_2_2sd', 'bush_diff_opac_2_2sd_fade', 'tree_diff_opac_2_2sd_fade'):
                            rec['fade'] = 1
                        elif sh in ('tree_diff_opac_2', 'tree_diff_opac_vclr_2_2sd_notanfade', 'bush_diff_opac_2_2sd_lod', 'treecard_diff_opac_2_2sd_fade'):
                            rec['fade'] = 2
                        elif sh.startswith('chain_'):
                            rec['fade'] = 3
                    if sh.startswith('rdline_blnd_spec_opac'):
                        # Road lines (rdline_blnd_spec_opac_3 only, the shader analysed; captured ps 94e08de1): the game blends the line over the
                        # asphalt by a mask texture (material slot 2, the line's own picture: its red channel = the
                        # line texture's grey, ~0.72 in the paint, 0 around it); the line texture's alpha is 255
                        # everywhere. Baked here as the line with alpha = its red channel, blended: cut out opaque,
                        # the CrownJewel grid boxes were 254 (clipped) where the game's are 188. Blended alone they
                        # stayed clipped (the game's line shader lights them less than a plain lightmapped surface), so
                        # a colour factor fitted on the live CrownJewel grid: 0.5 / 0.6 / 0.7 -> start-box line p95
                        # 134 / 159 / 185 (game 188), whole frame 20.3/20.0/18.4, 20.4/20.2/18.5, 20.7/20.4/18.7
                        # (opaque white: 21.2/21.0/19.3); 0.6 between the two measures.
                        mm_l = mesh_mat.get(me['index_offset'])
                        sl_l = mm_l[1]['slots'] if mm_l else []
                        mpng = (bix_png(pv['textures'][mm_l[2][sl_l[2]]]['id'])
                                if (mm_l and len(sl_l) > 2 and 0 <= sl_l[2] < len(mm_l[2])) else None)
                        png = mask_alpha_png(png, mpng) if mpng else red_alpha_png(png)
                        rec = {'factor': [0.6, 0.6, 0.6, 1], 'blend': 'BLEND'}
                    if sh.startswith('rdline_diff_opac'):
                        # Road lines without a mask (rdline_diff_opac_2, Motegi's white lines; disassembled 2026-11-26):
                        # texture x P[0].z x lerp(c247, c248, lightmap), opacity = the texture's alpha. Cut out at full
                        # brightness before, Motegi's edge lines were solid white where the game's are dimmed (0.6) and worn.
                        mm_r = mesh_mat.get(me['index_offset'])
                        pr_r = mm_r[1].get('params') if mm_r else None
                        g_r = float(pr_r[0][2]) if pr_r and len(pr_r[0]) > 2 and 0.0 < float(pr_r[0][2]) < 4.0 else 1.0
                        rec = {'factor': [g_r, g_r, g_r, 1], 'blend': 'BLEND'}
                    uv, base_png = me['uv0'].astype(np.float32), png
                    mm_p = mesh_mat.get(me['index_offset'])
                    terms = fm3_trackshader.simple_terms(shader_files.get(sh, '')) if shader_files.get(sh) else {}
                    pr_ = mm_p[1].get('params') if mm_p else None
                    if pr_ and not sh.startswith(('rdline_', 'anim_')):  # (anim_*: c120 x c0 is a scroll by time, not a scale: NewYork's LED ticker came out smeared)
                        # The base texture's terms from the shader's own code (tools/fm3_trackshader.py): UV0 x P[k].xy (the
                        # TextureMap uvOS scale; diff_spec_ovly_2's canopy burlap 15 x 15: unscaled, big grey blotches) and
                        # the colour x P[k].c (diff_spec_1 & co: P[0].z, e.g. 0.8-0.9)
                        if terms.get('uv0') is not None and terms['uv0'] < len(pr_):
                            cc_ = terms.get('uv0_comp', [0, 1])
                            uv = uv * np.array([pr_[terms['uv0']][cc_[0]], pr_[terms['uv0']][cc_[1]]], np.float32)
                        if terms.get('gain') and terms['gain'][0] < len(pr_):
                            g_ = float(pr_[terms['gain'][0]][terms['gain'][1]])
                            if 0.0 < g_ < 4.0:
                                rec = dict(rec, factor=[rec['factor'][0] * g_, rec['factor'][1] * g_, rec['factor'][2] * g_,
                                                        rec['factor'][3]])
                    from_files += 1
            if uv is None and texmap.get(name):
                rec = texmap[name]
                uv = apply_uv(rec['chan'], rec['a'], rec['b'], me)
                base_png = rec['base'] if uv is not None else None
            if base_png and name == 'crowds' and rec is not None:
                # the crowd cards: the game shades its crowd by TrackSettings' Crowds dark / light colours; the stands sit
                # under their roofs (CrownJewel stand crowd 42 in the game, 57 unshaded here)
                rec = dict(rec, factor=crowd_shade + [1.0])
            if base_png and shader_.startswith('rdline_blnd_spec_opac') and not base_png.startswith(('ra_', 'ma_')):
                # (a captured road line too: the same line picture, blended and dimmed as above)
                base_png = red_alpha_png(base_png)
                rec = dict(rec, factor=[0.6, 0.6, 0.6, 1], blend='BLEND')
            # FM3 shader families (fm3_families.py): multi-texture terrain, road, paint, curbs, from the files; they replace
            # the capture's single (composited) texture too, so the area the frame saw looks like the rest of the track.
            fam, fam_ex = None, None
            if shader_.startswith(('lake_', 'ocean_')):
                # Animated reflective water (lake_anim_norm_opac_refl_5; the sea: ocean_anim_norm_refl_5, AmalfiGP, whose
                # base slot holds a small reflection snapshot, pale cyan as a texture): a dark glossy surface reflecting
                # the sky. (The sea's colour not fitted against the game yet.)
                rec = {'factor': [0.06, 0.09, 0.09, 0.92], 'blend': 'BLEND', 'roughness': 0.05, 'water': True}
                if shader_.startswith('ocean_') and os.environ.get('FM3_SEA_OLD') != '1':
                    # the sea (OCEAN_ANIM_NORM_REFL_5 disassembled, 2026-11-30): the colour is its CubeMap slot (the pale
                    # cyan snapshot) by the reflected view, wave normals from NormalMapA, + the sun's specular; the
                    # game's AmalfiGP sea measures ~(116, 155, 157) on screen where ours, dark and mirror-like, was
                    # ~(85, 87, 68): a turquoise, rougher surface (the colour fitted to that measurement)
                    rec = dict(rec, factor=[0.30, 0.62, 0.66, 0.97], roughness=0.35)
                uv, base_png = None, None
                if shader_.startswith('ocean_') and os.environ.get('FM3_SEA_WAVES') != '0':
                    # (2026-12-01) its waves: NormalMapA (the material's slot 1) at the mesh's UV, scrolled by the viewer
                    # (the game scrolls two copies by TimeGain); FM3_SEA_WAVES=0: flat
                    tx_ = file_texs.get(name) or []
                    if os.environ.get('FM3_DEBUG_MAT', '').lower() == 'ocean':
                        print('ocean', os.path.basename(path), name, me['stride'], ['%x' % t for t in tx_],
                              None if me.get('uv0') is None else (me['uv0'].min(0).tolist(), me['uv0'].max(0).tolist()))
                    npng_ = bix_png(tx_[1]) if len(tx_) > 1 else None
                    if npng_:
                        # (its own UV spans ~0.01 per mesh: the game scales it in the vertex shader; here world x / z,
                        # one wave tile per 6 m, FM3_SEA_TILE)
                        rec = dict(rec, normal_png=npng_)
                        uv = (P0[:, [0, 2]] / float(os.environ.get('FM3_SEA_TILE', '6'))).astype(np.float32)
            mm_ = None if shader_.startswith(('lake_', 'ocean_')) else mesh_mat.get(me['index_offset'])
            if mm_ is not None:
                r_ = fm3_families.recipe(mm_[0], mm_[1]['params'], me['stride'], mm_[1]['slots'])
                captured = texmesh.get(f"{os.path.basename(path)}@{me['index_offset']}") is not None
                r2_ = fm3_families.reflective(mm_[0], mm_[1]['params'], me['stride'], mm_[1]['slots'], r_) if os.environ.get('FM3_EXPORT_CUBES') != '0' else None
                cube_ = None
                if r2_ is not None:  # (with its own cube: the 'refl2' recipe, else as before)
                    s1_ = mm_[1]['slots'][1]
                    cube_ = cube_png(pv['textures'][mm_[2][s1_]]['id']) if 0 <= s1_ < len(mm_[2]) else None
                    if cube_ is not None:
                        r_ = r2_
                if r_ is not None:  # (everywhere, captured or not: no seam where the captured frame's view ends)
                    texl_ = mm_[2]
                    pngs = [bix_png(pv['textures'][texl_[sl]]['id']) if 0 <= sl < len(texl_) else None for sl in r_['slots']]
                    if all(pngs):
                        def uv_src(o, me=me):
                            if o == 'uv1':  # (the mesh's lightmap UV, wherever its stride keeps it)
                                return me['uv1'] if me.get('uv1') is not None else me['uv0']
                            return me['positions'][:, [0, 2]] * XZ if o == 'xz' else fm3_track.uv_pair(me, o)
                        base_png, uv = pngs[0], uv_src(r_['src0']).astype(np.float32)
                        ub_ = fm3_trackshader.uv_bytes(shader_files[mm_[0]]) if shader_files.get(mm_[0]) else None
                        if ub_ and ub_[1] == me['stride']:  # (the recipe's bytes against the shader's code: reported only)
                            sl_ = mm_[1]['slots']
                            want_ = [8 if o_ == 'xz' else o_ for o_ in (r_['src0'], r_['src1'], r_['mask'])]
                            have_ = [ub_[0].get(sl_.index(q_), (None, ''))[0] if q_ in sl_ else None for q_ in r_['slots'][:3]]
                            lb_ = next((o_ for o_, n_ in ub_[0].values() if n_.lower().startswith('light_map')), None)
                            bad_ = [(k_, w_, h_) for k_, w_, h_ in zip('012L', want_ + [r_['lm']], have_ + [None] * (3 - len(have_)) + [lb_])
                                    if w_ is not None and h_ is not None and w_ != h_ and w_ != 'uv1']
                            if bad_:
                                uv_differs[(mm_[0], r_['mode'], str(bad_))] = uv_differs.get((mm_[0], r_['mode'], str(bad_)), 0) + 1
                        fam = dict(r_, tex=pngs, slots=None, bias=fm3_bias.of(mm_[0], mm_[1]['slots'], r_['slots']))  # (the game's sharpness of each)
                        if r_['mode'] == 'refl2':
                            fam['tex'] = [pngs[0], pngs[1], cube_, pngs[0]] + pngs[2:3]
                            fam['bias'] = [fam['bias'][0], fam['bias'][1], 0.0, fam['bias'][0]]
                        if r_['mode'] == 'palette' or r_.get('palette_slot') is not None:
                            fam.pop('palette_slot', None)
                            p2_ = fam.pop('palette2_slot', None)
                            pal2_ = palette_colours(pv['textures'][texl_[p2_]]['id']) if p2_ is not None and 0 <= p2_ < len(texl_) else None
                            ps_ = r_.get('palette_slot', -1)
                            pal_ = palette_colours(pv['textures'][texl_[ps_]]['id']) if 0 <= ps_ < len(texl_) else None
                        fam_ex = {'uv2': uv_src(r_['src1']).astype(np.float32),
                                  'uv3': (uv_src(r_['mask']) if r_['mask'] is not None else uv_src(r_['src1'])).astype(np.float32),
                                  'col': fm3_track.vertex_colour(me, r_.get('vclr_at', 20)) if r_['vclr'] else None,
                                  'lmsrc': uv_src(r_['lm']) if r_['lm'] is not None else None}
                        rec = {'factor': [1, 1, 1, 1], 'blend': False}
                        families_used[r_['mode']] = families_used.get(r_['mode'], 0) + 1
            for M3, t, inst_lm, pal_idx, lay_mask, pvs_i, lod_rng in places:
                P = (P0 @ M3.T + t).astype(np.float32)
                PART_PVS[id(P)] = pvs_i  # ({layout: its .pvs instance index}; None world-space: <scene>_pvsnodes.json)
                if pvs_i and len(P):
                    lo_, hi_ = P.min(0), P.max(0)
                    for ln_, k_ in pvs_i.items():
                        b_ = INST_BOX.setdefault(ln_, {}).get(k_)
                        INST_BOX[ln_][k_] = [float(lo_[0]), float(lo_[2]), float(hi_[0]), float(hi_[2])] if b_ is None else [
                            min(b_[0], float(lo_[0])), min(b_[1], float(lo_[2])), max(b_[2], float(hi_[0])), max(b_[3], float(hi_[2]))]
                luv = lm_png = None
                tuft_shade = False  # (the same for grass tufts and cards, which have no blend recipe)
                clr0 = None  # (clr_0, disassembled 2026-12-12: the plain colour P[0], no light (+ a highlight): cables, wires, roofs)
                if shader_.startswith('clr_0') and uv is None and fam is None:
                    pm_ = mesh_mat.get(me['index_offset'])
                    if pm_ and pm_[1]['params']:
                        # (FM4 only, 2026-12-16: FM4's shaders work in linear light and write sqrt(colour) (fm4_light): its plain colours
                        # are linear. TopGear's road patches and car park, clr_0 P[0] = 0.107 / 0.102 / 0.093, drew black (27 of 255) on
                        # the runway beside asphalt of ~70; as gamma 0.33 (84 of 255))
                        c0_ = [int(round(min(1.0, max(0.0, float(v_)) ** (0.5 if fm3_tex.FM4 else 1.0)) * 255)) for v_ in pm_[1]['params'][0][:3]]
                        clr0 = 'clr_%02x%02x%02x.png' % tuple(c0_)
                        if ('clr0', clr0) not in bix_cache:
                            os.makedirs(tex_out, exist_ok=True)
                            fr.write_png(os.path.join(tex_out, clr0), 4, 4, bytes(c0_ + [255]) * 16)
                            bix_cache[('clr0', clr0)] = clr0
                        base_png, uv = clr0, np.full((len(P), 2), 0.5, np.float32)
                        rec = {'factor': [1, 1, 1, 1], 'blend': False}
                decal_drop = False  # (a decal whose one-texel lightmap is black in the file: lit from the shade map below)
                if len(places) == 1 and inst_lm is None:  # captured lightmap fits are per file mesh (world-space)
                    lmr = lmmap.get(f"{os.path.basename(path)}@{me['index_offset']}")
                    luv = apply_uv(lmr['lm_chan'], lmr['lm_a'], lmr['lm_b'], me) if (lmr and uv is not None) else None
                    lm_png = lmr['lightmap'] if luv is not None else None
                lm_e = inst_lm or mesh_lm.get(me['index_offset']) or file_lm
                ft_sh = (mesh_tex.get(me['index_offset']) or file_tex.get(name) or ('', ''))[1]
                if fam is not None:
                    luv = lm_png = None  # (captured lightmap fits are for the single-texture path)
                if luv is None and uv is not None and lm_e is not None and 'nolm' not in ft_sh and name != 'crowds':
                    src_uv = me.get('uv1') if me.get('uv1') is not None else me.get('uv0')
                    if fam_ex is not None and fam_ex['lmsrc'] is not None:
                        src_uv = fam_ex['lmsrc']
                    # An entry with its own .bix is a whole lightmap (rectangle unused); else a slot in an stx atlas.
                    own = bix_png(lm_e['id']) if src_uv is not None else None
                    png = own or (atlas_png(lm_e['id']) if src_uv is not None else None)
                    if own:
                        luv, lm_png = src_uv.astype(np.float32), own
                    elif png:
                        sx, sy, ox, oy = lm_e['rect']
                        luv, lm_png = (src_uv * np.array([sx, sy]) + np.array([ox, oy])).astype(np.float32), png
                        if fm3_tex.FM4 and len(src_uv) and (float(np.median(src_uv)) < -0.5 or float(np.median(src_uv)) > 1.5):
                            # (FM4 only, 2026-12-17) lightmap UVs far outside 0..1 for an atlas rect (Hockenheim's 'asphalt':
                            # -5.05..-4.77): FM4 moves them per mesh (uvOffsetScale c0, Light_Map_uvOS c116) with values not
                            # found in the files; placed as they are they read the atlas's black border (3.5 / 255 on
                            # screen). No lightmap then: the track's full light (as a dropped decal), FM4-IMPORT.md
                            luv = lm_png = None
                        if sx <= 2.0 / 512 and sy <= 2.0 / 512 and os.environ.get('FM3_LM_TEXEL_CENTRE') != '0':
                            # (2026-12-03) a one- or two-texel rect (road decals: Mugello's grid lines, c116 = (0.967,
                            # 0.217, 1/512, 1/512) in a capture: one light value for the whole line): every vertex at the
                            # rect's centre; spread over it, bilinear filtering and the mips pulled in the black
                            # neighbours (the lines drawn black where the game's are white)
                            luv = np.tile(np.array([ox + sx / 2, oy + sy / 2], np.float32), (len(src_uv), 1))
                            # ... but that texel is often in the atlas's empty right column (x 480-511 on Mugello's
                            # 512 x 512: black in the file's atlas; the game's runtime atlas has the decals' light there,
                            # its source not found): then no lightmap, and the blend shader lights the decal at the
                            # track's full light (modes 13 / 14 / 17 without one)
                            if png not in LM_IMG_CACHE:
                                LM_IMG_CACHE[png] = _read_rgba_png(os.path.join(tex_out, png))
                            lmi = LM_IMG_CACHE[png]
                            if lmi is not None:
                                tx = min(int((ox + sx / 2) * lmi.shape[1]), lmi.shape[1] - 1)
                                ty = min(int((oy + sy / 2) * lmi.shape[0]), lmi.shape[0] - 1)
                                if int(lmi[ty, tx, :3].max()) == 0:
                                    luv = lm_png = None
                                    decal_drop = True
                                    if fam is None and uv is not None and ft_sh.startswith(('grass', 'diff')):
                                        tuft_shade = True
                if os.environ.get('FM3_EXPORT_LMDUMP') and luv is not None and lm_png and re.match(os.environ['FM3_EXPORT_LMDUMP'], name):
                    # (diagnosis: the light each part of the named materials gets from the files, one line a part)
                    if lm_png not in LM_IMG_CACHE:
                        LM_IMG_CACHE[lm_png] = _read_rgba_png(os.path.join(tex_out, lm_png))
                    li_ = LM_IMG_CACHE[lm_png]
                    if li_ is not None:
                        c_ = li_[np.clip((luv[:, 1] * li_.shape[0]).astype(int), 0, li_.shape[0] - 1),
                                 np.clip((luv[:, 0] * li_.shape[1]).astype(int), 0, li_.shape[1] - 1), :3]
                        s1_ = me.get('uv1') if me.get('uv1') is not None else me.get('uv0')
                        print('lmdump', name, ft_sh, 'stride', me['stride'], 'verts', len(luv), 'lm', lm_png, 'own' if inst_lm else 'model', 'id %x' % lm_e['id'],
                              'rect', [round(float(v) * 512, 2) for v in lm_e['rect']], 'uv1', np.round(s1_.min(0), 3), np.round(s1_.max(0), 3), 'light', round(float(c_.mean()) / 255, 3),
                              'at', np.round(P.mean(0)).tolist(), 'file', os.path.basename(path), me['index_offset'])
                fam_k = fam
                if fam is not None and (fam['mode'] == 'palette' or (fam['mode'] == 'refl2' and fam['rot'][3] == 1.0)):
                    # diff_clr_spec_2 / barr_shad_diff_clr_spec_2 (disassembled): the palette (material slot 2, 32 x 1) at
                    # u = ModelData.x / 32, a per-instance row (the .pvs instance flags' bits 9-13: Silverstone's tyre
                    # walls 4, 5, 8, 16, 24; world-space pieces 0)
                    c_ = pal_[pal_idx] if pal_ else [1.0, 1.0, 1.0]
                    fam_k = dict(fam, tint1=[round(float(v), 4) for v in c_])
                    if pal2_:  # (two colours: the second with the mask's red, draw_frag mode 15, rot4.w)
                        fam_k['rot'] = [round(float(v), 4) for v in pal2_[pal_idx][:3]] + [1.0]
                if is_flare:
                    luv = lm_png = None
                    fam_k = None
                # FM3's cull state (2026-12-09, the CrownJewel grid capture's PA_SU_SC_MODE_CNTL per track draw, main
                # pass: 378 of 427 matched meshes cull back faces): its *_2sd shaders and diff_spec_ovly_2 (the
                # grandstand's burlap) draw two-sided, every other track shader one-sided. '#1s' marks a one-sided
                # group (glTF doubleSided false; the viewer's track shaders then cull back faces). FM3_EXPORT_CULL=0: all
                # two-sided as before.
                one_sided = (bool(ft_sh) and '_2sd' not in ft_sh and 'ovly' not in ft_sh and not is_flare
                             and os.environ.get('FM3_EXPORT_CULL') != '0')
                # Which track shaders take the cars' shadow (2026-12-09, the same capture: the main pass binds the car
                # shadow map, t11, for road*, rdline*, rdedg*, shldr*, barr_shad* (most of their draws) and almost never
                # for terr*, tree*, the diff_* walls, cards and fences): '#cs' marks them (extras fm3_cshadow); the
                # viewer leaves the sun's shadow out of the others (shadows_disabled). FM3_EXPORT_CSHADOW=0: no marks.
                # (2026-12-13: read from every pixel shader of every track (a fetch of t11 in any variant): these prefixes, and the grass,
                # the road's details (rddet*) and the pieces lit per vertex (*_nolm); none of the rest)
                cshadow = ((ft_sh.lower().startswith(('road', 'rdline', 'rdedg', 'shldr', 'barr', 'rddet', 'grass')) or '_nolm' in ft_sh.lower())
                           and os.environ.get('FM3_EXPORT_CSHADOW') != '0')
                rng_k = ''
                if lod_rng is not None and lod_rng[0] == 'beyond':
                    rng_k = '#B%d' % lod_rng[1]
                elif lod_rng is not None and not is_sky and not is_flare:
                    hd_ = 0.71 * lod_cell(lod_rng)  # (the cell's half diagonal: see lod_ranges)
                    rng_k = '#R%d_%s' % (int(max(0.0, lod_rng[0] - hd_)) if lod_rng[0] > 0 else 0,
                                         'inf' if lod_rng[1] == float('inf') else str(int(lod_rng[1] + hd_ + 0.999)))
                # (2026-12-13) the sun's highlight, measured from the shader's own code (fm3_spec.py): of the base texture alone
                # ('spec': A = a0 + a1 t.a + a2 t.r, power p0 + p1 t.a), or of the mixed layers' alphas or a specular texture ('hl');
                # with the file's normals. FM3_EXPORT_SPEC=0: none, as before
                sp_ = hl_ = None
                if uv is not None and not is_sky and not is_flare and me.get('normals') is not None and mesh_mat.get(me['index_offset']) is not None \
                        and os.environ.get('FM3_EXPORT_SPEC') != '0':
                    _, mt_h, tl_h = mesh_mat[me['index_offset']]
                    fx_h, md_h = shader_files.get(ft_sh.lower(), ''), (fam_k or {}).get('mode')
                    if fam_k is None or md_h == 'palette':
                        sp_ = fm3_spec.highlight(fx_h, mt_h['params'])
                    if sp_ is None and os.environ.get('FM3_EXPORT_SPEC') != '1':
                        hr_ = fm3_spec.highlight_road(fx_h, mt_h['params']) if fam_k is not None else None
                        hl_ = hr_ or fm3_spec.highlight2(fx_h, mt_h['params'])
                        if hr_ is not None:
                            if md_h not in {'line': ('rdline2', 'rdline3'), 'skid': ('skid4',), 'noskid': ('ovly', 'edgeovly')}.get(hr_['kind'], ('blend',)):
                                hl_ = None
                            elif hr_.get('slot') is not None:
                                sl_h = mt_h['slots'][hr_['slot']]
                                png_h = bix_png(pv['textures'][tl_h[sl_h]]['id']) if 0 <= sl_h < len(tl_h) else None
                                hl_ = dict(hr_, png=png_h, scale=list(fam_k['scale0'])) if png_h else None
                        elif hl_ and hl_['kind'] == 'mix' and md_h not in ('blend', 'mix', 'dualmix', 'shldr5', 'mul2', 'vclr2uv', 'skid4', 'vclrmix', 'blend3', 'terr4'):
                            hl_ = None
                        elif hl_ and hl_['kind'] == 'tex':
                            sl_h = mt_h['slots'][hl_['slot']] if hl_['slot'] < len(mt_h['slots']) else -1
                            png_h = bix_png(pv['textures'][tl_h[sl_h]]['id']) if 0 <= sl_h < len(tl_h) else None
                            s0_h = fam_k['scale0'] if fam_k is not None and md_h not in ('refl', 'refl2') else [1.0, 1.0]
                            hl_ = dict(hl_, png=png_h, scale=[round(a_ * b_, 5) for a_, b_ in zip(hl_['scale'], s0_h)]) \
                                if png_h and (md_h in (None, 'palette', 'rdline3', 'refl') or (md_h == 'refl2' and hl_['slot'] == 0)) else None
                    if sp_ is not None or hl_ is not None:
                        n_specs[ft_sh.lower()] = n_specs.get(ft_sh.lower(), 0) + 1
                        add_h = {'spec': list(sp_)} if sp_ is not None else {'hl': hl_}
                        if fam_k is not None:
                            fam_k = dict(fam_k, **add_h)
                        elif rec is not None:
                            rec = dict(rec, **add_h)
                key = (name + ('#1s' if one_sided else '') + ('#cs' if cshadow else '') + ('#sky' if is_sky else '#flare' if is_flare else '') + rng_k + (f'#L{lay_mask:x}' if lay_mask != ALL_MASK else ''),
                       base_png, lm_png,
                       json.dumps(fam_k, sort_keys=True) if fam_k else None)
                textured += uv is not None
                lit += luv is not None
                ex = None
                if fam_ex is not None:
                    ex = dict(fam_ex)
                    if fam['src0'] == 'xz':  # world-space grain: the placed position
                        uv = (P[:, [0, 2]] * XZ).astype(np.float32)
                    if fam.get('src1') == 'xz':  # (the second layer at world x / z: LeMans' high road edges)
                        ex['uv2'] = (P[:, [0, 2]] * XZ).astype(np.float32)
                    if decal_drop and os.environ.get('FM3_DECAL_SHADE') != '0':
                        ex['decal_shade'] = True
                elif 'nolm' in ft_sh.lower() and me['stride'] == 24 and uv is not None and not is_sky and luv is None:
                    # *_nolm shaders (e.g. barr_shad_diff_spec_nolm_1, CrownJewel's pit wall; disassembled 2026-11-26):
                    # no lightmap; the light is baked per vertex, an ARGB8 colour at byte 20 (A = 255), and the pixel
                    # shader draws texture x lerp(DarkColor c247, LightColor c248, that colour). Drawn by Godot's own
                    # lighting before, the pit wall was greyer and darker than the game's.
                    ex = {'vlight': fm3_track.vertex_colour(me, 20)[:, :3].astype(np.float32)}
                elif 'nolm_vclr' in ft_sh.lower() and me['stride'] == 20 and uv is not None and not is_sky and luv is None:
                    # (2026-12-12, diff_nolm_vclr_1 & co, disassembled: position, UV, then the light: CrownJewel's and Autopark's
                    # grandstands, unlit before)
                    ex = {'vlight': fm3_track.vertex_colour(me, 16)[:, :3].astype(np.float32)}
                elif ft_sh.lower() in ('barr_shad_diff_spec_vert_1', 'diff_spec_vert_1') and me['stride'] >= 28 and luv is not None:
                    # (2026-12-12, disassembled: the texture x a colour per vertex at byte 16 x the lightmap: MapleValley's concrete
                    # walls are tan, ours were white)
                    ex = {'vtint': fm3_track.vertex_colour(me, 16)[:, :3].astype(np.float32)}
                elif tuft_shade:
                    ex = {'decal_shade': True, 'vlight': np.ones((len(uv), 3), np.float32)}
                elif ft_sh.lower() == 'tree_diff_opac_vclr_2_2sd_nofade' and me['stride'] == 20 and uv is not None and luv is None:
                    # (2026-12-12, disassembled: the texture x the colour per vertex, no lightmap and no Dark / LightColor: Autopark's
                    # cacti, black before) As the vertex light for which lerp(DarkColor, LightColor, v) = that colour
                    d_, l_ = (np.array(light_.get(k_, v_), np.float32)[:3] for k_, v_ in (('DarkColor', [0.14, 0.14, 0.18]), ('LightColor', [1.58, 1.57, 1.5])))
                    vc_ = fm3_track.vertex_colour(me, 12)[:, :3]
                    if os.environ.get('FM3_EXPORT_UNLIT'):
                        print('cactus', key[0], vc_.min(0), vc_.mean(0), vc_.max(0), uv.min(0), uv.max(0))
                    ex = {'vlight': np.clip((vc_ - d_) / np.maximum(l_ - d_, 1e-3), 0.0, 1.0).astype(np.float32)}
                elif (clr0 or ft_sh.lower() == 'diff_opac_2_nolm') and uv is not None and not is_sky and luv is None:
                    # (2026-12-12, disassembled: the texture written straight out, no light at all: LeMans' and Amalfi's horizon
                    # cards, black under the viewer's own light) As a vertex light for which lerp(DarkColor, LightColor, v) = 1
                    v_ = [(1.0 - a_) / (b_ - a_) if b_ > a_ else 1.0
                          for a_, b_ in zip(light_.get('DarkColor', [0.14, 0.14, 0.18]), light_.get('LightColor', [1.58, 1.57, 1.5]))]
                    ex = {'vlight': np.tile(np.clip(np.array(v_, np.float32), 0.0, 1.0), (len(uv), 1))}
                elif ft_sh.lower() in ('diff_spec_1_nolm', 'diff_1_nolm', 'diff_1_2sd_nolm', 'diff_spec_1_2sd_nolm') and me.get('normals') is not None \
                        and uv is not None and luv is None and ex is None and not is_sky and shadow_dir is not None \
                        and os.environ.get('FM3_EXPORT_RTLIT') != '0':
                    # (2026-12-13, disassembled: the texture x (LightAmbient + saturate(n.l)), the sun at 1: the flagpoles, 10-160 a
                    # track, lit by Godot before) They stand still: as the vertex light for which lerp(DarkColor, LightColor, v) is that
                    n_ = np.asarray(me['normals'], np.float64) @ np.asarray(M3).T
                    n_ /= np.maximum(np.linalg.norm(n_, axis=1, keepdims=True), 1e-9)
                    l_ = np.clip(n_ @ (np.array([-1.0, -1.0, 1.0]) * shadow_dir / np.linalg.norm(shadow_dir)), 0.0, 1.0)[:, None] \
                        + np.array(light_.get('LightAmbient', [0.5, 0.5, 0.57]))
                    d_, b_ = (np.array(light_.get(k_, v_), np.float64)[:3] for k_, v_ in (('DarkColor', [0.14, 0.14, 0.18]), ('LightColor', [1.58, 1.57, 1.5])))
                    ex = {'vlight': np.clip((l_ - d_) / np.maximum(b_ - d_, 1e-3), 0.0, 1.0).astype(np.float32)}
                if os.environ.get('FM3_EXPORT_UNLIT') and luv is None and ex is None and not is_sky:
                    # (what no baked light reaches: left to the viewer's own sun and sky; one line a mesh)
                    print('unlit: %s shader %s stride %d textures %s places %d' % (
                        key[0], ft_sh, me['stride'], (rec or {}).get('texture', (rec or {}).get('png')), len(places)))
                # (2026-12-09) A mirrored placement (det < 0: the .pvs rotations carry det -1 by the file's convention, F
                # makes them proper; the few with det +1 are real mirror images: RoadAmerica 26, RoadAtlanta 17, Tsukuba 16,
                # NurburgringF1 7, ...) gets its triangles' winding reversed: with back faces culled (the '#1s' groups) it
                # drew inside out, and its smoothed normals pointed inwards. FM3_EXPORT_MIRROR_WIND=0: as before.
                if sp_ is not None or hl_ is not None:
                    nw_ = np.asarray(me['normals'], np.float64) @ np.asarray(M3).T
                    ex = dict(ex or {}, fnormal=nw_.astype(np.float32))
                tris_p = tris[:, ::-1] if (np.linalg.det(M3) < 0 and os.environ.get('FM3_EXPORT_MIRROR_WIND') != '0') else tris
                if rec is not None and ft_sh.lower().startswith('anim_diff_') and mesh_mat.get(me['index_offset']) is not None \
                        and os.environ.get('FM3_EXPORT_ANIM') != '0':
                    # (2026-12-13, disassembled: the moving signs, fm3_sign.gdshader: turns a second u, v, columns, rows, seconds
                    # through the columns, the rows, the start, the glow)
                    P_ = [v_ for q_ in mesh_mat[me['index_offset']][1]['params'] for v_ in q_] + [0.0] * 8
                    inv_ = [1.0 / v_ if v_ else 0.0 for v_ in P_]
                    sh_s = ft_sh.lower()
                    sign_ = {'anim_diff_scrollu_1': [inv_[0], 0, 0, 0, 1, 1, 0, 0], 'anim_diff_scrollu_glow_1': [inv_[1], 0, 0, 0, 1, 1, 0, P_[0]],
                             'anim_diff_scrollv_glow_1': [0, inv_[1], 0, 0, 1, 1, 0, P_[0]],
                             'anim_diff_scrolluv_glow_1': [inv_[1], inv_[2], 0, 0, 1, 1, 0, P_[0]],
                             'anim_diff_filmstripuv_1': [0, 0, P_[2], P_[4], P_[1] * P_[2], P_[3] * P_[4], P_[0], 0],
                             'anim_diff_filmstripuv_glow_1': [0, 0, P_[3], P_[5], P_[2] * P_[3], P_[4] * P_[5], P_[1], P_[0]]}.get(sh_s)
                    if sign_ and all(v_ for v_ in sign_[4:6]):
                        rec = dict(rec, sign=[round(float(v_), 6) for v_ in sign_])
                        print('sign:', name, sh_s, rec['sign'], 'uv', np.round(uv.min(0), 2).tolist(), np.round(uv.max(0), 2).tolist() if uv is not None else None)
                part_ = compact_part((P, tris_p, uv, luv, rec if (uv is not None or (rec or {}).get('water')) else None, ex))
                if (EXPORT_CELL > 0 or rng_k) and not is_sky and not is_flare and '#B' not in rng_k:
                    for ck_, sub_ in split_cells(part_, lod_cell(lod_rng) if rng_k else EXPORT_CELL):
                        # (the cell before the '#L<mask>' layouts suffix, which the shade map and materials read at the end)
                        kn_ = re.sub(r'(#L[0-9a-f]+)?$', lambda m_, c_=ck_: c_ + (m_.group(1) or ''), key[0], count=1)
                        groups.setdefault((kn_,) + key[1:], []).append(sub_)
                else:
                    groups.setdefault(key, []).append(part_)

    bin_parts, views, accessors, meshes, nodes, materials, images, textures = [], [], [], [], [], [], [], []
    img_ids = {}
    offset = 0

    def add_view(data, target):
        nonlocal offset
        pad = (-len(data)) % 4
        bin_parts.append(data + b'\0' * pad)
        views.append({'buffer': 0, 'byteOffset': offset, 'byteLength': len(data), 'target': target})
        offset += len(data) + pad
        return len(views) - 1

    def image(png, sampler=0):
        # (sampler 1 = clamp to edge: the sky dome's panels; with repeat, filtering blended in the opposite edge: a light
        # seam line down the sky where two panels meet)
        if (png, sampler) not in img_ids:
            os.makedirs(tex_out, exist_ok=True)
            if capdir and os.path.exists(os.path.join(capdir, png)):  # (capture textures may change under the same name)
                shutil.copyfile(os.path.join(capdir, png), os.path.join(tex_out, png))
            images.append({'uri': os.path.basename(tex_out) + '/' + png})
            textures.append({'source': len(images) - 1, 'sampler': sampler})
            img_ids[(png, sampler)] = len(textures) - 1
        return img_ids[(png, sampler)]

    # The crowd (the layout's <track>_track_NN.crowd beside its .pvs, PLAN-CARS): header version, cell count, people
    # count (u32 BE); per cell 52 bytes: row start, end, middle (3 floats each), half length, 0, first person, count;
    # per person 16 bytes: u16 figure (low byte 0..14; +256 a second set), 6 zero bytes, the offset from its cell's
    # middle as three half floats, the facing angle as a half float (radians). CrownJewel Ribbon_04: 95 cells, 2627
    # people, every one within a few metres of its cell's row. Drawn as upright cards from the 'crowds' sprite sheet
    # (seven seated figures; the game draws 3D people near the camera and sprites past SpriteDistance): crowd_people.
    crowd_png = next((k[1] for k in groups if k[0].split('#')[0] == 'crowds' and k[1]), None)
    crowd_files = per_layout('*.crowd') if '--pvs' in sys.argv else []  # (each layout's own crowd)
    # Tracks without a 'crowds' sheet of their own (LeMans, Suzuka, Motegi, ...): the game's shared spectator sprites,
    # Media\Spectators.zip sprites.xds (2048 x 1024: 32 people in a 4 x 8 grid, each 8 views of 64 x 128 px: four standing,
    # four seated; the eighth is seated, facing front)
    shared_sprites = False
    if crowd_files and not crowd_png and '--pvs' in sys.argv:
        media_ = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(
            sys.argv[sys.argv.index('--pvs') + 1])))))
        spz = os.path.join(media_, 'Spectators.zip')
        if os.path.exists(spz):
            import subprocess
            import tempfile
            unzip = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'fm3unzip', 'fm3unzip.exe')
            with tempfile.TemporaryDirectory() as td:
                subprocess.run([unzip, spz, td, 'sprites.xds'], capture_output=True)
                img = fm3_tex.load_xds(os.path.join(td, 'sprites.xds')) if os.path.exists(os.path.join(td, 'sprites.xds')) else None
            if img is not None:
                os.makedirs(tex_out, exist_ok=True)
                crowd_png = 'spectator_sprites.png'
                fr.write_png(os.path.join(tex_out, crowd_png), img.shape[1], img.shape[0], np.ascontiguousarray(img).tobytes())
                shared_sprites = True
    # (not with --dynamic-from: a captured scene has the frame's own people)
    for crowd_file, cmask in (crowd_files if crowd_png and '--no-crowd' not in sys.argv and '--dynamic-from' not in sys.argv else []):
        cd = open(crowd_file, 'rb').read()
        _ver, ncell, npeople = struct.unpack('>3I', cd[:12])
        mids = np.zeros((npeople, 3))
        for c in range(ncell):
            v = struct.unpack('>10f3I', cd[12 + 52 * c: 12 + 52 * c + 52])
            mids[v[11]:v[11] + v[12]] = v[6:9]
        R_ = np.frombuffer(cd[12 + 52 * ncell: 12 + 52 * ncell + 16 * npeople], np.uint8).reshape(-1, 16)
        fig = R_[:, 0:2].copy().view('>u2').ravel() & 0xFF
        pos = mids + R_[:, 8:14].copy().view('>f2').reshape(-1, 3).astype(np.float64)
        ang = R_[:, 14:16].copy().view('>f2').ravel().astype(np.float64)
        hw, ht = 0.37, 1.3  # (a seated figure: the sheet's cells are 73 x 128 px)
        if shared_sprites:
            hw, ht = 0.45, 1.8  # (a whole person's 64 x 128 px cell: a standing figure's height)
        right = np.stack([np.cos(ang), np.zeros_like(ang), -np.sin(ang)], 1)
        corners = []
        for sx, sy in ((-1, 0), (1, 0), (1, 1), (-1, 1)):
            corners.append(pos + right * (sx * hw) + np.array([0.0, sy * ht, 0.0]))
        # (no F: the cells lie where the track's own 'crowds' cards are in the glTF, z 96..472 on CrownJewel; with F
        # they landed on the far side of the complex)
        Pq = np.stack(corners, 1).reshape(-1, 3)
        if shared_sprites:
            who = (R_[:, 0:2].copy().view('>u2').ravel().astype(np.int64) + np.arange(npeople) * 7) % 32
            u0 = ((who % 4) * 8 + 7) / 32.0
            u1 = u0 + 1 / 32.0
            vt, vb = (who // 4) / 8.0, (who // 4 + 1) / 8.0
        else:
            col = fig % 7
            u0, u1 = col / 7.0, (col + 1) / 7.0
            vt, vb = np.zeros_like(u0), np.ones_like(u0)
        Uq = np.stack([np.stack([u0, vb], 1), np.stack([u1, vb], 1),
                       np.stack([u1, vt], 1), np.stack([u0, vt], 1)], 1).reshape(-1, 2)
        b4 = np.arange(npeople) * 4
        Tq = np.concatenate([np.stack([b4, b4 + 1, b4 + 2], 1), np.stack([b4, b4 + 2, b4 + 3], 1)])
        groups.setdefault(('crowd_people' + lay_suffix(cmask), crowd_png, None, None), []).append(
            (Pq.astype(np.float32), Tq.astype(np.int64), Uq.astype(np.float32), None,
             {'factor': crowd_shade + [1.0], 'blend': 'MASK'}, None))
        print(f'crowd: {npeople} people in {ncell} cells from {os.path.basename(crowd_file)}')

    if n_specs:
        print('texture coordinates by the shader code:', uv_fixed, 'recipes that differ from it:', uv_differs)
        print('sun highlights:', dict(sorted(n_specs.items(), key=lambda kv: -kv[1])[:12]))
    n_anim_ = ANIM.write()
    if n_anim_:
        print(f'animated: {n_anim_} instances of {len(ANIM.items)} meshes ({", ".join(sorted(k for k, v in ANIM.codes.items() if v))})')

    # The layout's props (CollObjs.xml beside the .pvs, the track's co_*.bin models; fm3_collobj.py; 2026-11-30, the
    # markers and the models' own textures 2026-12-01): where the game places them at the start (it moves them when hit;
    # not streamed). FM3_PROPS=0 leaves them out, FM3_PROP_TEX=0 draws the cones orange / white without their texture.
    if '--pvs' in sys.argv and os.environ.get('FM3_PROPS', '1') != '0':
        n_props, kinds = 0, {}
        # (2026-12-13) Every type with the game's own model: the .pvs's movable instances (fm3_collobj.dynamic_models), named
        # by each object's GraphicsName: Catalunya's barriers, LeMans' cylinders, the turn boxes (no model found before) and
        # the numbers on the markers (guessed from the AI line before). <scene>_props.json: per layout, per object of
        # CollObjs.xml (the game's own order: the stream's index), its copies [[mesh name, copy], ...]; a mesh holds its
        # copies one after the other, so the viewer can move one. FM3_PROP_RMB=0: the co_*.bin models, as before.
        prop_rmb, prop_json, prop_copies = {}, {}, {}

        def prop_model(mid):
            if mid not in prop_rmb:
                fs_ = glob.glob(os.path.join(src, '*out.%05d.rmb.bin' % mid))
                parts_ = []
                if fs_:
                    d_ = open(fs_[0], 'rb').read()
                    mo_ = fm3_track.parse(d_)
                    shs_ = [x.decode() for x in re.findall(rb'shaders\\track\\([a-z0-9_]+)', d_)]
                    tl_ = pv['models'][mid]['textures']
                    for me_ in mo_['meshes']:
                        if me_['indices'] is None or not mo_.get('materials') or me_.get('uv0') is None:
                            continue
                        mt_ = mo_['materials'][me_['material_index']]
                        sh_ = shs_[mt_['shader']] if mt_['shader'] < len(shs_) else ''
                        tr_ = np.array(fm3_track.triangles(me_), dtype=np.int64)
                        if not len(tr_) or sh_.startswith(('sun_', 'flare_')):
                            continue
                        sl_ = [pv['textures'][tl_[k]]['id'] for k in mt_['slots'] if 0 <= k < len(tl_)]
                        # (object space is Godot's handedness already, as every .pvs model's: the .pvs rotation is the XML's with
                        # its third axis turned round; without it the brake boards showed their backs, 2026-12-13)
                        z_ = np.array([1.0, 1.0, -1.0])
                        part_ = compact_part((np.asarray(me_['positions'], np.float64) * z_, tr_, np.asarray(me_['uv0'], np.float32),
                                              None, None, {'fnormal': np.asarray(me_['normals'], np.float64) * z_}))
                        nm_ = re.sub(r'[^a-z0-9]+', '_', (me_['material'] or 'x').lower())
                        parts_.append((nm_, sh_, part_[0], part_[1], part_[2], part_[5]['fnormal'], bix_png(sl_[0]) if sl_ else None, sl_,
                                       [list(map(float, q)) for q in mt_['params']]))
                prop_rmb[mid] = parts_
            return prop_rmb[mid]

        def prop_painted(png, sl, col):
            # (diff_clr_spec_2_nolm, disassembled: texture x lerp(texture, the palette's colour of this instance, the mask's
            # alpha): Catalunya's red and white barriers. One texture a colour)
            key = ('prop_painted', png, col)
            if key not in bix_cache:
                mpng, pal = bix_png(sl[1]), palette_colours(sl[2])
                w_, h_, px_ = fir_frame.read_png(os.path.join(tex_out, png))
                a_ = np.frombuffer(bytes(px_), np.uint8).reshape(h_, w_, -1).astype(np.float32) / 255.0
                name_ = png
                if mpng and pal:
                    mw, mh, mpx = fir_frame.read_png(os.path.join(tex_out, mpng))
                    m_ = np.frombuffer(bytes(mpx), np.uint8).reshape(mh, mw, -1)[:, :, 3].astype(np.float32) / 255.0
                    m_ = m_[(np.arange(h_) * mh) // h_][:, (np.arange(w_) * mw) // w_][:, :, None]
                    rgba = np.ones((h_, w_, 4), np.float32)
                    rgba[:, :, :3] = a_[:, :, :3] * (a_[:, :, :3] * (1 - m_) + np.array(pal[col], np.float32) * m_)
                    name_ = 'pc%d_%s' % (col, png)
                    fr.write_png(os.path.join(tex_out, name_), w_, h_, (np.clip(rgba, 0, 1) * 255 + 0.5).astype(np.uint8).tobytes())
                bix_cache[key] = name_
            return bix_cache[key]

        for co_xml, pmask in (per_layout('CollObjs.xml') if os.environ.get('FM3_PROP_RMB') != '0' else []):
            pvs_ = sorted(glob.glob(os.path.join(os.path.dirname(co_xml), '*.pvs')))
            dyn_ = fm3_collobj.dynamic_models(pvs_[0]) if pvs_ else []
            obs_, gfx_ = fm3_collobj.objects(co_xml), fm3_collobj.graphics(co_xml)
            if not dyn_ or len(gfx_) != len(obs_):
                continue
            rows_ = []
            for (ptype, pos, R), k_ in zip(obs_, gfx_):
                row_ = []
                mid_, col_ = dyn_[k_] if k_ is not None and k_ < len(dyn_) else (None, 0.0)
                for nm_, sh_, Pm, Tm, Um, Nm, png_, sl_, par_ in (prop_model(mid_) if mid_ is not None else []):
                    if png_ is None:
                        continue
                    if sh_.startswith('diff_clr_') and len(sl_) >= 3:
                        png_ = prop_painted(png_, sl_, int(col_) if 0 <= col_ < 32 else 0)
                        nm_ += '_c%d' % int(col_)
                    mat_ = {'factor': [1, 1, 1, 1], 'blend': 'MASK' if 'opac' in sh_ else False,
                            'rt': [round(v, 4) for v in par_[0][2:4]] if par_ else [0.0, 1.0]}  # (P[0].zw: the sun highlight's strength, power)
                    gname_ = 'prop_%02d_%s_m%x' % (mid_, nm_, pmask)
                    copy_ = prop_copies.get(gname_, 0)
                    prop_copies[gname_] = copy_ + 1
                    Pw = ((Pm @ R.T + pos) @ F.T).astype(np.float32)
                    groups.setdefault((gname_ + lay_suffix(pmask), png_, None, None), []).append(
                        (Pw, Tm, Um, None, mat_, {'fnormal': ((Nm @ R.T) @ F.T).astype(np.float32)}))  # (the file's own normals: lit at run time)
                    row_.append([gname_, copy_])
                rows_.append(row_)
                n_props += bool(row_)
                kinds[ptype + ('' if row_ else ' (no model)')] = kinds.get(ptype + ('' if row_ else ' (no model)'), 0) + 1
            for n_ in range(64):
                if pmask >> n_ & 1:
                    prop_json[str(n_)] = rows_
        if prop_json:
            with open(os.path.splitext(out)[0] + '_props.json', 'w', newline='\n') as f_:
                json.dump(prop_json, f_, separators=(',', ':'))
            print(f'props: {n_props} with the game\'s models {kinds}')
        n_props, kinds = 0, {}
        for co_xml, pmask in (per_layout('CollObjs.xml') if not prop_json else []):  # (each layout's own props)
            pvs_dir = os.path.dirname(co_xml)
            line_ = None
            ail_ = os.path.join(os.path.dirname(os.path.abspath(out)), 'ailines.json')
            mr_ = re.search(r'Ribbon_(\d+)', pvs_dir)
            if os.path.exists(ail_) and mr_:
                key_ = os.path.basename(os.path.dirname(pvs_dir)).lower() + '_' + mr_.group(1)
                line_ = json.load(open(ail_)).get(key_)
            meshes_ = {}
            for file_, pos, R, ptype in fm3_collobj.plan(co_xml, os.path.dirname(pvs_dir), line_):
                if file_ is None:
                    continue
                if file_ not in meshes_:
                    mesh_ = fm3_collobj.load_mesh(file_)
                    png_ = None
                    if mesh_ is not None and os.environ.get('FM3_PROP_TEX') != '0':
                        img_ = fm3_collobj.load_texture(file_, len(mesh_[0]))
                        if img_ is not None:
                            png_ = 'prop_' + os.path.basename(os.path.dirname(pvs_dir)).lower() + '_' + os.path.basename(file_)[:-4] + '.png'
                            os.makedirs(tex_out, exist_ok=True)
                            fr.write_png(os.path.join(tex_out, png_), img_.shape[1], img_.shape[0], np.ascontiguousarray(img_).tobytes())
                            mesh_ = mesh_ + (fm3_collobj.load_uv(file_, len(mesh_[0])),)
                    meshes_[file_] = (mesh_, png_)
                mesh_, png_ = meshes_[file_]
                if mesh_ is None:
                    continue
                Pm, Tm = mesh_[0], mesh_[1]
                Pw = ((Pm @ R.T + pos) @ F.T).astype(np.float32)
                kinds[os.path.basename(file_)] = kinds.get(os.path.basename(file_), 0) + 1
                n_props += 1
                if png_ is not None:
                    groups.setdefault(('prop_' + os.path.basename(file_)[:-4].lower() + lay_suffix(pmask), png_, None, None), []).append(
                        (Pw, Tm.astype(np.int64), mesh_[2], None, {'factor': [1, 1, 1, 1], 'blend': False}, None))
                    continue
                if ptype in fm3_collobj.MODELS:
                    for nm_, Tp in zip(('prop_cone', 'prop_cone_white'), fm3_collobj.cone_parts(Pm, Tm)):
                        if len(Tp):
                            groups.setdefault((nm_ + lay_suffix(pmask), None, None, None), []).append((Pw, Tp.astype(np.int64), None, None, None, None))
        print(f'props: {n_props} from CollObjs.xml {kinds}')

    # the shade map under the cars (fm3_shademap.py, 2026-12-01; FM3_SHADEMAP=0 none): before the atlas, each group
    # still on its own lightmap
    if os.environ.get('FM3_SHADEMAP') != '0':
        lines_ = None
        ail_s = os.path.join(os.path.dirname(os.path.abspath(out)), 'ailines.json')
        if '--pvs' in sys.argv and os.path.exists(ail_s):
            tr_ = os.path.basename(os.path.dirname(os.path.dirname(os.path.abspath(sys.argv[sys.argv.index('--pvs') + 1])))).lower()
            lines_ = [v_ for k_, v_ in json.load(open(ail_s)).items() if k_.rsplit('_', 2)[0] == tr_ or k_.split('_')[0] == tr_]
        # (layouts: one map per layout from its own groups, <scene>_shade.json the default's, <scene>_L<NN>_shade.json
        # the others'; the viewer loads the race's. FM3_SHADE_LAYOUTS=default: the default's only)
        def gmask(k_):
            m_ = re.search(r'#L([0-9a-f]+)$', k_[0])
            return int(m_.group(1), 16) if m_ else ALL_MASK
        shade_maps_ = {}
        for n_ in sorted(LAYOUT_DIRS or {DEFAULT_LAYOUT: None}, key=lambda v: (v != DEFAULT_LAYOUT, v)):
            if n_ != DEFAULT_LAYOUT and os.environ.get('FM3_SHADE_LAYOUTS') == 'default':
                continue
            # (farther levels of detail out: the near model stands at the same place)
            g_ = {k_: v_ for k_, v_ in groups.items() if gmask(k_) >> n_ & 1 and not re.search(r'#R[1-9]|#B', k_[0])}
            j_ = fm3_shademap.build(g_, tex_out, os.path.splitext(out)[0] + ('' if n_ == DEFAULT_LAYOUT else f'_L{n_:02d}'),
                                    _read_rgba_png, tlm_dl[0], tlm_dl[1], lines=lines_)
            if j_:
                shade_maps_[n_] = j_
        shade_json_ = shade_maps_.get(DEFAULT_LAYOUT)
        # (2026-12-04) the decals without a lightmap (their one texel black in the file: the game fills the atlas's empty
        # column at load, from the surface under them): the shade map's value at each vertex, as their light
        if shade_json_:
            n_dec = 0
            for k_, parts_ in groups.items():
                gm_ = gmask(k_)
                # (the map of a layout that has this decal: the default's when it does)
                sj_ = shade_json_ if gm_ >> DEFAULT_LAYOUT & 1 else next(
                    (shade_maps_[n_] for n_ in sorted(shade_maps_) if gm_ >> n_ & 1), shade_json_)
                for q_ in parts_:
                    if q_[5] is not None and q_[5].get('decal_shade'):
                        dl_ = fm3_shademap.sample(sj_, q_[0])
                        if 'vlight' in q_[5]:
                            q_[5]['vlight'] = np.repeat(np.asarray(dl_, np.float32).reshape(-1, 1), 3, axis=1)
                        else:
                            q_[5]['dlight'] = dl_
                        n_dec += 1
            if n_dec:
                print(f'decals lit from the shade map: {n_dec} parts')
    if '--no-lm-atlas' not in sys.argv:
        groups = atlas_lightmaps(groups, tex_out)
    nv = nt = 0
    for (name, base, lm, famj), parts in sorted(groups.items(), key=lambda kv: str(kv[0])):
        P = np.concatenate([q[0] for q in parts])
        off, tl = 0, []
        for q in parts:
            tl.append(q[1] + off)
            off += len(q[0])
        T = np.concatenate(tl).astype(np.uint32)
        if len(P) == 0 or len(T) == 0:
            continue  # (an empty group: the menus' UIWhite has one)
        N = smooth_normals(P, T)
        if all(isinstance(q[5], dict) and 'fnormal' in q[5] for q in parts):
            N = np.concatenate([q[5]['fnormal'] for q in parts]).astype(np.float32)
        rec = parts[0][4]
        name = re.sub(r'#C-?\d+_-?\d+', '', name)  # (the spatial cell, FM3_EXPORT_CELL)
        rng_m = re.search(r'#R(\d+)_(\d+|inf)', name)  # (drawn by distance: lod_ranges)
        if rng_m:
            name = name[:rng_m.start()] + name[rng_m.end():]
        bey_m = re.search(r'#B(\d+)', name)  # (drawn only farther than this from the camera: extras fm3_beyond)
        if bey_m:
            name = name[:bey_m.start()] + name[bey_m.end():]
        pbr = {'baseColorFactor': (list(colour_for(name)) + [1.0]) if base is None else list(rec.get('factor', [1, 1, 1, 1])),
               'metallicFactor': 0.0, 'roughnessFactor': 1.0}
        lay_m = re.search(r'#L([0-9a-f]+)$', name)  # (the layouts that place this group, when not all of them)
        if lay_m:
            name = name[:lay_m.start()]
        sky = name.endswith('#sky')
        flare = name.endswith('#flare')
        one_sided = '#1s' in name
        cshadow = '#cs' in name
        name = name.replace('#sky', '').replace('#flare', '').replace('#1s', '').replace('#cs', '')
        mat = {'name': name, 'pbrMetallicRoughness': pbr, 'doubleSided': not one_sided}
        if cshadow:
            mat['extras'] = {'fm3_cshadow': True}
        if flare:
            # (the viewer gives it its own additive material: world_view.gd _setup_sunflare)
            mat['extensions'] = {'KHR_materials_unlit': {}}
            mat['alphaMode'] = 'BLEND'
            mat['extras'] = {'fm3_sunflare': True}
        if base is None and name in CLR_FLAT and os.environ.get('FM3_CLR_FLAT') != '0':
            # (the game's value is gamma space, glTF factors linear)
            pbr['baseColorFactor'] = [round(((c + 0.055) / 1.055) ** 2.4 if c > 0.04045 else c / 12.92, 5)
                                      for c in CLR_FLAT[name]] + [1.0]
            mat['extensions'] = {'KHR_materials_unlit': {}}
        if rec and rec.get('spec') and not famj:
            mat['extras'] = dict(mat.get('extras', {}), fm3_spec=rec['spec'])
        hl_ = json.loads(famj).get('hl') if famj else (rec or {}).get('hl')
        if hl_:
            hl_ = dict(hl_)
            if hl_.get('png'):
                image(hl_['png'])
                hl_['tex'] = os.path.basename(tex_out) + '/' + hl_.pop('png')
            mat['extras'] = dict(mat.get('extras', {}), fm3_hl=hl_)
        if rec and rec.get('sign'):
            mat['extras'] = dict(mat.get('extras', {}), fm3_sign=rec['sign'])
        if rec and rec.get('rt'):
            mat['extras'] = dict(mat.get('extras', {}), fm3_rt=rec['rt'])
        if rec and rec.get('water'):
            pbr.update(baseColorFactor=rec['factor'], roughnessFactor=rec['roughness'])
            mat['alphaMode'] = 'BLEND'
        if sky:
            mat['extensions'] = {'KHR_materials_unlit': {}}
            sg_ = sky_gain
            if fm3_tex.FM4 and base is not None:
                # (2026-12-17) FM4's sky shader (SKY_DIFF_1.fxobj) works in linear light and ends in sqrt per channel:
                # colour = sqrt(texture x SkyScale (+ the sun's gain)). Drawn as FM3's (gamma, texture x scale) the dome
                # came out dark and saturated (0.40 against FM3's 0.07-0.13): the texture written as its square root,
                # the scale as sqrt(SkyScale)
                from PIL import Image
                im_ = np.asarray(Image.open(os.path.join(tex_out, base)).convert('RGBA'), np.float32) / 255.0
                im_[..., :3] = np.sqrt(im_[..., :3])
                base = os.path.splitext(base)[0] + '_fm4sky.png'
                Image.fromarray((im_ * 255.0 + 0.5).astype(np.uint8)).save(os.path.join(tex_out, base))
                sg_ = sky_gain ** 0.5
            if abs(sg_ - 1.0) > 1e-3:
                mat['extras'] = {'fm3_sky_gain': round(sg_, 4)}
            # the game's sky formula (fm3_sky.gdshader): skyScale and skyGain, both always written
            mat['extras'] = dict(mat.get('extras', {}), fm3_sky_scale=round(sg_, 4),
                                 fm3_sky_alpha=round(sky_alpha_gain, 4))
            lm = None
        prim = {'attributes': {}}
        accessors.append({'bufferView': add_view(P.tobytes(), 34962), 'componentType': 5126, 'count': len(P), 'type': 'VEC3',
                          'min': P.min(0).tolist(), 'max': P.max(0).tolist()})
        prim['attributes']['POSITION'] = len(accessors) - 1
        accessors.append({'bufferView': add_view(N.tobytes(), 34962), 'componentType': 5126, 'count': len(N), 'type': 'VEC3'})
        prim['attributes']['NORMAL'] = len(accessors) - 1
        if base is not None:
            U = np.ascontiguousarray(np.concatenate([q[2] for q in parts]).astype(np.float32))
            accessors.append({'bufferView': add_view(U.tobytes(), 34962), 'componentType': 5126, 'count': len(U), 'type': 'VEC2'})
            prim['attributes']['TEXCOORD_0'] = len(accessors) - 1
            pbr['baseColorTexture'] = {'index': image(base, 1 if sky else 0)}
            blend = rec.get('blend')
            if blend in ('MASK', 'BLEND', True):
                mat['alphaMode'] = 'MASK' if blend == 'MASK' else 'BLEND'
                if mat['alphaMode'] == 'MASK':
                    mat['alphaCutoff'] = 0.5
            if rec.get('clampv'):
                # *_clampv_* shaders sample V clamped (2026-12-02: Fujimi's mountain cards, diff_opac_clampv_2)
                mat['extras'] = dict(mat.get('extras', {}), fm3_clampv=True)
            if rec.get('a2c'):
                mat['extras'] = dict(mat.get('extras', {}), fm3_a2c=True)
            if rec.get('bias') is not None:
                mat['extras'] = dict(mat.get('extras', {}), fm3_bias=rec['bias'])
            if rec.get('cov'):
                mat['extras'] = dict(mat.get('extras', {}), fm3_cov=rec['cov'])
            if rec.get('fade'):
                mat['extras'] = dict(mat.get('extras', {}), fm3_fade=rec['fade'])
            if rec.get('treefade'):
                mat['extras'] = dict(mat.get('extras', {}), fm3_treefade=True)
        if base is None and rec and rec.get('water') and rec.get('normal_png') and all(q[2] is not None for q in parts):
            # the sea's waves (2026-12-01): its normal map at the mesh's UV; the viewer scrolls it (extras fm3_water)
            U = np.ascontiguousarray(np.concatenate([q[2] for q in parts]).astype(np.float32))
            accessors.append({'bufferView': add_view(U.tobytes(), 34962), 'componentType': 5126, 'count': len(U), 'type': 'VEC2'})
            prim['attributes']['TEXCOORD_0'] = len(accessors) - 1
            mat['normalTexture'] = {'index': image(rec['normal_png'])}
            mat['extras'] = dict(mat.get('extras', {}), fm3_water=True)
        if lm is not None:
            L = np.ascontiguousarray(np.concatenate([q[3] for q in parts]).astype(np.float32))
            accessors.append({'bufferView': add_view(L.tobytes(), 34962), 'componentType': 5126, 'count': len(L), 'type': 'VEC2'})
            prim['attributes']['TEXCOORD_1'] = len(accessors) - 1
            mat['occlusionTexture'] = {'index': image(lm), 'texCoord': 1}
        if not famj and all(q[5] is not None and 'vlight' in q[5] for q in parts):
            # (the per-vertex light of *_nolm shaders, see above: COLOR_0, drawn by fm3_baked.gdshader use_vlight)
            C = np.concatenate([q[5]['vlight'] for q in parts])
            C = np.ascontiguousarray(np.concatenate([C, np.ones((len(C), 1), np.float32)], axis=1).astype(np.float32))
            accessors.append({'bufferView': add_view(C.tobytes(), 34962), 'componentType': 5126, 'count': len(C), 'type': 'VEC4'})
            prim['attributes']['COLOR_0'] = len(accessors) - 1
            mat['extras'] = dict(mat.get('extras', {}), fm3_vlit=True)
        if not famj and any(q[5] is not None and 'vtint' in q[5] for q in parts):
            C = np.concatenate([q[5]['vtint'] if q[5] is not None and 'vtint' in q[5] else np.ones((len(q[0]), 3), np.float32) for q in parts])
            C = np.ascontiguousarray(np.concatenate([C, np.ones((len(C), 1), np.float32)], axis=1).astype(np.float32))
            accessors.append({'bufferView': add_view(C.tobytes(), 34962), 'componentType': 5126, 'count': len(C), 'type': 'VEC4'})
            prim['attributes']['COLOR_0'] = len(accessors) - 1
            mat['extras'] = dict(mat.get('extras', {}), fm3_vtint=True)
        if famj:
            fam = json.loads(famj)
            fam.pop('hl', None)
            for attr, k in (('TEXCOORD_2', 'uv2'), ('TEXCOORD_3', 'uv3')):
                A = np.ascontiguousarray(np.concatenate([q[5][k] for q in parts]).astype(np.float32))
                accessors.append({'bufferView': add_view(A.tobytes(), 34962), 'componentType': 5126, 'count': len(A),
                                  'type': 'VEC2'})
                prim['attributes'][attr] = len(accessors) - 1
            if not fam['vclr'] and all(q[5] is not None and 'dlight' in q[5] for q in parts):
                # (the decals' light from the shade map: COLOR_0, fm3_blend's use_dlight)
                dl = np.concatenate([q[5]['dlight'] for q in parts]).astype(np.float32)
                C = np.ascontiguousarray(np.stack([dl, dl, dl, np.ones_like(dl)], axis=1))
                accessors.append({'bufferView': add_view(C.tobytes(), 34962), 'componentType': 5126, 'count': len(C),
                                  'type': 'VEC4'})
                prim['attributes']['COLOR_0'] = len(accessors) - 1
                fam['dlight'] = True
            if fam['vclr']:
                C = np.ascontiguousarray(np.concatenate([q[5]['col'] for q in parts]).astype(np.float32))
                accessors.append({'bufferView': add_view(C.tobytes(), 34962), 'componentType': 5126, 'count': len(C),
                                  'type': 'VEC4'})
                prim['attributes']['COLOR_0'] = len(accessors) - 1
            if fm3_tex.FM4 and fam.get('mode') == 'road1' and len(fam['tex']) > 1:
                # (2026-12-17) FM4's road_blnd_2 is FM3's (g x P0 + v x (g + P2 - g x P0)) in linear light, its result square-
                # rooted at the end: the colour texture comes out as stored, but the blend value v (a plain number map) counts
                # as sqrt(v). Hockenheim's asphalt (v 0.44) drew near black. The value map written as its square root.
                vpng = os.path.splitext(fam['tex'][1])[0] + '_fm4v.png'
                if not os.path.exists(os.path.join(tex_out, vpng)):
                    from PIL import Image
                    im_ = np.asarray(Image.open(os.path.join(tex_out, fam['tex'][1])).convert('RGBA'), np.float32) / 255.0
                    im_[..., :3] = np.sqrt(im_[..., :3])
                    Image.fromarray((im_ * 255.0 + 0.5).astype(np.uint8)).save(os.path.join(tex_out, vpng))
                fam['tex'][1] = vpng
                # and the tints: P0 multiplies the grain (sqrt(P0)); P2 is added to it in linear light: sqrt(g^2 + P2) - g at the
                # grain's mean g (Hockenheim's asphalt P0 0.038 drew black where the value map is 0)
                from PIL import Image
                gm_ = float(np.asarray(Image.open(os.path.join(tex_out, fam['tex'][0])).convert('RGB'), np.float32).mean() / 255.0)
                fam['tint0'] = [round(max(c, 0.0) ** 0.5, 5) for c in fam['tint0']]
                fam['tint1'] = [round((gm_ * gm_ + max(c, 0.0)) ** 0.5 - gm_, 5) for c in fam['tint1']]
            for png in fam['tex']:
                image(png)
            fam['tex'] = [os.path.basename(tex_out) + '/' + png for png in fam['tex']]
            mat['extras'] = dict(mat.get('extras', {}), fm3=fam)
        if lay_m:
            mat['extras'] = dict(mat.get('extras', {}), fm3_layouts=int(lay_m.group(1), 16))
        if bey_m:
            mat['extras'] = dict(mat.get('extras', {}), fm3_beyond=int(bey_m.group(1)))
        if rng_m:
            mat['extras'] = dict(mat.get('extras', {}), fm3_range=[int(rng_m.group(1)),
                                                                     -1 if rng_m.group(2) == 'inf' else int(rng_m.group(2))])
        materials.append(mat)
        accessors.append({'bufferView': add_view(T.tobytes(), 34963), 'componentType': 5125, 'count': int(T.size), 'type': 'SCALAR'})
        prim['indices'] = len(accessors) - 1
        prim['material'] = len(materials) - 1
        meshes.append({'name': name, 'primitives': [prim]})
        if sky:
            nodes.append({'mesh': len(meshes) - 1, 'name': f'skydome_{name}__{len(meshes) - 1}', 'translation': sky_cam.tolist()})
        elif flare:
            nodes.append({'mesh': len(meshes) - 1, 'name': f'sunflare_{name}__{len(meshes) - 1}'})
        else:
            nodes.append({'mesh': len(meshes) - 1, 'name': f'{name}__{len(meshes) - 1}'})  # unique (Godot renames duplicates)
            # (the PVS: per layout the .pvs instances of its parts; "always" when a part is not an instance: world-space files,
            # crowds; a layout absent = the node is not in that layout)
            pv_ = {}
            for q in parts:
                ix_ = PART_PVS.get(id(q[0]))
                if ix_ is None:
                    pv_['always'] = 1
                    break
                for ln_, k_ in ix_.items():
                    pv_.setdefault(str(ln_), set()).add(k_)
            PVS_NODES[nodes[-1]['name']] = {k_: (sorted(v_) if k_ != 'always' else 1) for k_, v_ in pv_.items()}
        nv += len(P)
        nt += len(T)
    if pv is not None:
        # the layout's static environment cube (window glass, car paint): envcube_0..5.png next to the textures
        cube_path = os.path.join(os.path.dirname(os.path.abspath(sys.argv[sys.argv.index('--pvs') + 1])),
                                 'staticcarcubemap.xpr')
        if not os.path.exists(cube_path):  # (most tracks keep one cube for all layouts, in the track's folder)
            cube_path = os.path.join(os.path.dirname(os.path.dirname(cube_path)), 'staticcarcubemap.xpr')
        faces = fm3_tex.load_xpr_cube(cube_path) if os.path.exists(cube_path) else None
        if faces:
            os.makedirs(tex_out, exist_ok=True)
            for k, img in enumerate(faces):
                img = img.copy()
                img[..., 3] = 255
                fr.write_png(os.path.join(tex_out, 'envcube_%d.png' % k), img.shape[1], img.shape[0], img.tobytes())
            # the cube's own scale: the game reads it with the exponent adjust in its fetch constant (dword 3 bits 13-18):
            # 1 (x2) on every race track but CrownJewel (0, x1), 3 (x8) in the menu scenes (2026-11-25)
            d3 = struct.unpack_from('>I', open(cube_path, 'rb').read(), 0x64)[0]
            exp_ = ((d3 >> 13) & 63) - (64 if (d3 >> 13) & 32 else 0)
            with open(os.path.join(tex_out, 'envcube.json'), 'w', newline='') as f_:
                json.dump({'gain': 2.0 ** exp_, 'source': os.path.basename(os.path.dirname(cube_path))}, f_)
    if '--carbins' in sys.argv:
        CARBIN_DIRS.extend(sys.argv[sys.argv.index('--carbins') + 1].split(';'))
    if '--car-files' in sys.argv:
        CAR_FILE_DIRS.extend(sys.argv[sys.argv.index('--car-files') + 1].split(';'))
    if '--car-matrices' in sys.argv:
        for c in json.load(open(sys.argv[sys.argv.index('--car-matrices') + 1]))['cars']:
            CAR_MATRICES.append(np.array(c['matrix'], dtype=np.float64).reshape(4, 4))
            CAR_MATRIX_WHEELS.append([np.array(w, dtype=np.float64).reshape(4, 4) for w in c.get('wheels', [])])
    if '--wheel-files' in sys.argv:
        WHEEL_DIRS.extend(sys.argv[sys.argv.index('--wheel-files') + 1].split(';'))
    if '--dynamic-from' in sys.argv:
        ndyn = import_dynamic(sys.argv[sys.argv.index('--dynamic-from') + 1], capdir, src, add_view, accessors, materials,
                              images, textures, meshes, nodes, tex_out)
        print(f'dynamic objects from the capture (cars, people, crowd): {ndyn} nodes')
    print(f'meshes textured: {textured} ({from_files} from the game files), with lightmaps: {lit}; '
          f'props placed by .pvs instances: {placed}; files no layout places: {unplaced}; shader families: {families_used}')

    gltf = {'asset': {'version': '2.0', 'generator': 'frame-ir fm3_track_export.py'}, 'scene': 0, 'nodes': nodes,
            'meshes': meshes, 'materials': materials, 'accessors': accessors, 'bufferViews': views}
    if any('extensions' in m for m in materials):
        gltf['extensionsUsed'] = ['KHR_materials_unlit']
    if images:
        gltf.update(images=images, textures=textures, samplers=[{'wrapS': 10497, 'wrapT': 10497}, {'wrapS': 33071, 'wrapT': 33071}])
    if '--camera-from' in sys.argv:
        ref = json.load(open(sys.argv[sys.argv.index('--camera-from') + 1]))
        for n in ref['nodes']:
            if 'camera' in n or n.get('name') == 'sun':
                nodes.append(dict(n))
        gltf['cameras'] = ref.get('cameras', [])
        if 'KHR_lights_punctual' in ref.get('extensions', {}):
            gltf['extensions'] = {'KHR_lights_punctual': ref['extensions']['KHR_lights_punctual']}
            gltf['extensionsUsed'] = gltf.get('extensionsUsed', []) + ['KHR_lights_punctual']
    else:
        # Capture-free (PLAN-CARS phase 5): a camera from --camera-at x,y,z:tx,ty,tz (glTF space), else above the middle
        # of the track's placed objects (the .pvs instances), looking down at it; the viewer needs one (--fly from it).
        eye = target = None
        if '--camera-at' in sys.argv:
            e_, t_ = sys.argv[sys.argv.index('--camera-at') + 1].split(':')
            eye, target = np.array([float(x) for x in e_.split(',')]), np.array([float(x) for x in t_.split(',')])
        else:
            # the middle of everything exported (the accessors' bounds), seen from above and to the side
            # (the median of the meshes' centres: the sky dome and the horizon planes span kilometres)
            c_ = np.array([(np.array(a_['min']) + np.array(a_['max'])) / 2 for a_ in accessors
                           if 'min' in a_ and len(a_['min']) == 3])
            target = np.median(c_, axis=0)
            spread = np.percentile(np.linalg.norm(c_ - target, axis=1), 60)
            eye = target + np.array([0.0, 0.5, 0.9]) * spread
        if eye is not None:
            fwd = target - eye
            fwd /= np.linalg.norm(fwd)
            right = np.cross(fwd, [0.0, 1.0, 0.0])
            right /= np.linalg.norm(right)
            up = np.cross(right, fwd)
            M_ = np.eye(4)
            M_[:3, 0], M_[:3, 1], M_[:3, 2], M_[:3, 3] = right, up, -fwd, eye
            gltf['cameras'] = [{'type': 'perspective', 'perspective': {'yfov': 0.9250, 'aspectRatio': 16 / 9,
                                                                       'znear': 0.3, 'zfar': 20000.0}}]
            nodes.append({'name': 'capture_camera', 'camera': 0, 'matrix': M_.T.ravel().tolist()})
            print(f'camera at {np.round(eye, 1).tolist()} looking at {np.round(target, 1).tolist()} (no capture)')
        if shadow_dir is not None and np.linalg.norm(shadow_dir) > 1e-6:
            # The sun from TrackSettings.xml's ShadowLightDirection (the direction the light travels, game space), as
            # fir_world.py writes the captured one: the node's +Z points at the sun, game -> glTF by F. CrownJewel's
            # (0.714145, -0.680362, -0.164636) is exactly the captured grid's sun; without it the viewer's default sun
            # lit the capture-free grid from the other side (the silver Mazda's back half as bright: 24.8 vs 45.8).
            z = np.diag([1.0, 1.0, -1.0]) @ (-shadow_dir / np.linalg.norm(shadow_dir))
            x = np.cross([0.0, 1.0, 0.0], z)
            x /= np.linalg.norm(x)
            y = np.cross(z, x)
            L = np.eye(4)
            L[:3, 0], L[:3, 1], L[:3, 2] = x, y, z
            nodes.append({'extensions': {'KHR_lights_punctual': {'light': 0}}, 'matrix': L.T.ravel().tolist(), 'name': 'sun'})
            gltf['extensions'] = {'KHR_lights_punctual': {'lights': [{'type': 'directional', 'color': [1.0, 0.95, 0.86],
                                                                       'intensity': 3.0, 'name': 'sun'}]}}
            gltf['extensionsUsed'] = gltf.get('extensionsUsed', []) + ['KHR_lights_punctual']
            print(f'sun from TrackSettings.xml: ShadowLightDirection {shadow_dir.tolist()}')
    gltf['scenes'] = [{'nodes': list(range(len(nodes)))}]
    blob = b''.join(bin_parts)
    gltf['buffers'] = [{'byteLength': len(blob), 'uri': os.path.basename(os.path.splitext(out)[0]) + '.bin'}]
    with open(os.path.splitext(out)[0] + '.bin', 'wb') as f:
        f.write(blob)
    with open(out, 'w') as f:
        json.dump(gltf, f)
    # the layouts this scene holds (the viewer shows one: the race's, else the default; materials' extras fm3_layouts)
    lay_json_ = os.path.splitext(out)[0] + '_layouts.json'
    if len(LAYOUTS) > 1:
        with open(lay_json_, 'w', newline='\n') as f:
            json.dump({'default': DEFAULT_LAYOUT, 'layouts': sorted(LAYOUTS)}, f)
    elif os.path.exists(lay_json_):
        os.remove(lay_json_)
    if PVS_NODES:
        with open(os.path.splitext(out)[0] + '_pvsnodes.json', 'w', newline='\n') as f:
            json.dump(PVS_NODES, f)
        with open(os.path.splitext(out)[0] + '_pvsboxes.json', 'w', newline='\n') as f:
            json.dump({str(ln_): {str(k_): [round(v_, 2) for v_ in b_] for k_, b_ in bs_.items()} for ln_, bs_ in INST_BOX.items()}, f)
    with open(os.path.splitext(out)[0] + '_needles.json', 'w', newline='\n') as f:
        json.dump(NEEDLES, f, indent=1)
    with open(os.path.splitext(out)[0] + '_carmaterials.json', 'w', newline='\n') as f:
        json.dump(CARMATS, f, indent=1)
    tj_ = os.path.splitext(out)[0] + '_track.json'
    if fm3_tex.FM4 and pv is not None and os.path.exists(tj_):
        # (FM4 only, 2026-12-16) the asphalt as FM3 draws it (fm3_road.gd: the game's grey, speed-streaked copy, "RoadTex"): FM3's
        # scenes get it from fm3_road.py's pass over the finished scenes; here at the end, when the grain's picture is written
        tjd_ = json.load(open(tj_))
        if 'RoadTex' not in tjd_:
            try:
                road_ = fm3_road.road(os.path.dirname(ts), os.path.splitext(out)[0] + '_tex')
            except Exception as e_:
                road_ = None
                print('no road texture:', repr(e_))
            if road_:
                tjd_['RoadTex'] = road_
                with open(tj_, 'w', newline='\n') as f:
                    json.dump(tjd_, f)
    print(f'{nfiles} model files -> {len(meshes)} meshes, {nv} vertices, {nt} triangles, {len(blob) / 1e6:.0f} MB: {out}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
