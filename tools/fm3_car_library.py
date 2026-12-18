"""fm3_car_library.py: every car as its own glTF from the game's files, no capture (PLAN-CARS phase 5 / LIVE.md stage A
item 5: cars attached by the stream's identity, on any track).

    python tools/fm3_car_library.py <car files dir> <wheel files dir> <gamedb.slt> <out dir> [car ...] [--damage-only]

<car files dir>/<car>/ = the car zip's contents (fm3_track_export.py --car-files), <wheel files dir>/<car>/ = its
stock wheel zip (--wheel-files). Writes per car <out>/<car>.gltf (+ .bin, <car>_tex/):
  - body: <car>_lod0.carbin, the main file's LOD 1 for the parts LOD 0 lacks (its 'race' / damage variants left out as
    in build_cars), in RAW car space (the viewer places the car's node with its streamed matrix: world = F (p M));
    nodes carbin_<car>_<material>_<n> as the grid export names them;
  - cockpit: cockpit_<car>_cockpit_<material>[-<part>]_<n> (needles and the steering wheel as their own nodes);
  - wheels: wheel_<car>_<k>_<material>_<n> in WHEEL space (k = 0 LF, 1 RF, 2 RR, 3 LR; the right side mirrored), rotors
    brake_<car>_<k>_rotor_<material>_<n>; the viewer places them with the streamed wheel matrices;
  - materials: the car zip's .xds textures (nodamage / lights / interior), car_materials.json's flat ones, and the paint:
    nodamage_lod0 x the colour (white here: the viewer sets the database colour from FM3N), with a metallic-roughness
    texture so the viewer gives it the paint shader;
  - <car>_colors.json: the database's Combo_Colors for the car {Sequence: [r, g, b, metallic]} (sRGB 0..1),
    <car>_carmaterials.json (glass parameters by node), <car>_needles.json (needle / steering turns, car space),
    <car>_lamps.json (the car's own lamp parameters against the defaults, fm3_track_export.lamp_params).
"""
import json
import os
import re
import sqlite3
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fir_read as fr  # noqa: E402
import fm3_car  # noqa: E402
import fm3_carbin  # noqa: E402
import fm3_tex  # noqa: E402
import fm3_track_export as tx  # noqa: E402
from fir_world import smooth_normals  # noqa: E402

# the lights texture's materials: the lamps and the reflectors (the CR-X's 'reflector' is the red CR-X VTEC panel between its
# tail lights, on lights_lod0; from nodamage it came out white)
LAMPS = tx.LAMP_MATERIALS
# The exterior model's own cabin (the main file's LOD 1 parts LOD 0 lacks: seats, interior, steering wheel), seen through
# the windows: the game shows it near black (the CR-X's rear glass 9/15/20); its baked brightness lit it grey.
CABIN_PARTS = {'interior', 'seatL', 'seatR', 'steering_wheel', 'dash', 'console'}
CABIN_DIM = float(os.environ.get('FM3_CABIN_DIM', '1.0'))
# (2026-12-18) more material names drawn as the paint: FM4's techniques that paint in the body colour (misc, body_3,
# plastic2, ...; fm4_car.py fills it from out/fm4mat/fm4_materials.json). Empty for FM3 cars.
PAINT_EXTRA = set()
# (2026-12-18) cockpit materials with a flat colour of their own: {name: {'color', 'metallic', 'roughness'}} (FM4's
# cockpit techniques that read no car texture: carbon fibre, black, chrome...; fm4_car.py fills it). Without it they
# took the interior texture, whose texels there are FM4's light-grey checker: the live cockpit drew light grey.
COCKPIT_FLAT = {}


class Gltf:
    def __init__(self, tex_dir):
        self.nodes, self.meshes, self.materials, self.accessors, self.views = [], [], [], [], []
        self.images, self.textures, self.parts, self.offset = [], [], [], 0
        self.tex_dir = tex_dir
        self.tex_ids, self.mat_ids = {}, {}

    def view(self, data, target):
        pad = (-len(data)) % 4
        self.parts.append(data + b'\0' * pad)
        self.views.append({'buffer': 0, 'byteOffset': self.offset, 'byteLength': len(data), 'target': target})
        self.offset += len(data) + pad
        return len(self.views) - 1

    def acc(self, arr, kind, target=34962, minmax=False):
        if arr.dtype.kind == 'f':
            # (a few cars' files hold NaN vertices: as 'NaN' in the accessor's min / max the whole glTF was unreadable,
            # MIT_FTO_98, FER_250GTO_64, FER_GTO_84 never drawn live)
            arr = np.nan_to_num(arr, nan=0.0, posinf=0.0, neginf=0.0)
        a = {'bufferView': self.view(np.ascontiguousarray(arr).tobytes(), target),
             'componentType': 5125 if arr.dtype == np.uint32 else 5126, 'count': int(len(arr) if kind != 'SCALAR' else arr.size),
             'type': kind}
        if minmax:
            a.update(min=arr.min(0).tolist(), max=arr.max(0).tolist())
        self.accessors.append(a)
        return len(self.accessors) - 1

    def texture(self, img, name):
        if name not in self.tex_ids:
            os.makedirs(self.tex_dir, exist_ok=True)
            fr.write_png(os.path.join(self.tex_dir, name), img.shape[1], img.shape[0], np.ascontiguousarray(img).tobytes())
            self.images.append({'uri': os.path.basename(self.tex_dir) + '/' + name})
            self.textures.append({'source': len(self.images) - 1, 'sampler': 0})
            self.tex_ids[name] = len(self.textures) - 1
        return self.tex_ids[name]

    def material(self, key, mat):
        if key not in self.mat_ids:
            self.materials.append(mat)
            self.mat_ids[key] = len(self.materials) - 1
        return self.mat_ids[key]

    def mesh(self, node_name, P, T, U, N, lit, mat, flip=False, fz=False, U2=None):
        if not len(T):
            return
        # Raw car space, the file's winding (counter-clockwise = outside: its normals agree with the rebuilt ones on
        # 99.8% of the Mazda's paint vertices); flip reverses the triangles where the caller mirrored the vertices (the
        # right-side wheels). The viewer places the meshes with the streamed matrices as they are, mirrored or not
        # (Godot culls a mirrored node's faces itself). (Until 2026-11-24 the glTF mirror F was baked in here, triangles
        # reversed, and the viewer added x F to the matrix: the grid's car matrices are proper rotations, so the nodes
        # came out mirrored over reversed triangles and Godot drew the cars' back faces: a dark band across the Mazda's
        # trunk, its paint 41 against the captured copy's 55; the rest of the gap was the viewer's colour, world_view.gd
        # _vec4.)
        # fz: the glTF mirror F = diag(1, 1, -1) baked in (positions and normals z-mirrored, triangles reversed): wheels,
        # rotors and calipers, whose streamed matrices are mirrored (det -1 on the grid, where the body's is +1); the
        # viewer places them with matrix x F, a proper rotation (a mirrored node over this winding drew back faces: black
        # rims).
        if fz:
            P = P * np.array([1.0, 1.0, -1.0])
            if N is not None:
                N = N * np.array([1.0, 1.0, -1.0])
        if flip != fz:
            T = T[:, ::-1]
        P = P.astype(np.float32)
        prim = {'attributes': {'POSITION': self.acc(P, 'VEC3', minmax=True)}, 'material': mat}
        if N is None:
            N = smooth_normals(P, T)
        else:
            # (the file's 11:11:10 normals are not unit length: shorter ones lit the library cars too darkly)
            N = N / np.maximum(np.linalg.norm(N, axis=1, keepdims=True), 1e-9)
        prim['attributes']['NORMAL'] = self.acc(N.astype(np.float32), 'VEC3')
        prim['attributes']['TEXCOORD_0'] = self.acc(U.astype(np.float32), 'VEC2')
        if U2 is not None:
            # (the paint's reflection sky weight per vertex, fm3_carbin.env_sh: d = top x u + bottom x v,
            # fm3_carpaint.gdshader has_env_sh)
            prim['attributes']['TEXCOORD_1'] = self.acc(U2.astype(np.float32), 'VEC2')
        if lit is not None and lit.ndim == 2:
            # (the cockpit: T2 + 0.5, T3 + 0.5, the baked brightness, 0.5 = the marker; T0 / T1 are in TEXCOORD_1's
            # env_sh; fm3_cockpit.gdshader)
            prim['attributes']['COLOR_0'] = self.acc(lit.astype(np.float32), 'VEC4')
        elif lit is not None:
            lit = lit.astype(np.float32)
            prim['attributes']['COLOR_0'] = self.acc(np.stack([lit, lit, lit, np.ones_like(lit)], axis=1), 'VEC4')
        prim['indices'] = self.acc(T.astype(np.uint32).ravel(), 'SCALAR', 34963)
        self.meshes.append({'name': node_name, 'primitives': [prim]})
        self.nodes.append({'mesh': len(self.meshes) - 1, 'name': f'{node_name}_{len(self.meshes) - 1}'})

    def write(self, out):
        blob = b''.join(self.parts)
        g = {'asset': {'version': '2.0', 'generator': 'fm3_car_library.py'}, 'scene': 0,
             'scenes': [{'nodes': list(range(len(self.nodes)))}], 'nodes': self.nodes, 'meshes': self.meshes,
             'materials': self.materials, 'accessors': self.accessors, 'bufferViews': self.views,
             'buffers': [{'byteLength': len(blob), 'uri': os.path.basename(os.path.splitext(out)[0]) + '.bin'}]}
        if self.images:
            g.update(images=self.images, textures=self.textures, samplers=[{'wrapS': 10497, 'wrapT': 10497}])
        with open(os.path.splitext(out)[0] + '.bin', 'wb') as f:
            f.write(blob)
        with open(out, 'w') as f:
            json.dump(g, f)


# <car>_damage.bin (2026-11-27): the body meshes' crash-damage directions (fm3_carbin.damage_dir), for the viewer to
# move the vertices by the car's damage lattice ("FM3D"): 'FM3d', u32 version 3, u32 groups; per group (one part's
# vertices, shared by its meshes): u32 meshes, u32 mesh index (glTF, = the node's _<n> suffix) x meshes, u32 vertices,
# u32 sizes, u32 x sizes (the part's vertex buffer sizes in bytes: LOD 0 and the main file's LOD 1-5), f32 x 3 x vertices
# positions (as in the glTF), f32 x 3 x vertices directions (zero for parts that do not dent; every body part is
# listed, parts can come off). (The positions: Godot's glTF import drops each mesh's unused vertices, so the viewer matches by position.)
DAMAGE_ONLY = False


def write_damage(path, groups):
    groups = list(groups)  # (every body part, also those with no damage direction: parts can come off, FM3P)
    with open(path, 'wb') as f:
        f.write(b'FM3d' + np.array([3, len(groups)], '<u4').tobytes())
        for sec, meshes in groups:
            d = np.nan_to_num(sec['damage_dir']).astype('<f4')
            pos = np.nan_to_num((sec['local'] + sec['offset']).astype(np.float32)).astype('<f4')
            sz = list(sec.get('part_sizes', []))
            f.write(np.array([len(meshes)] + meshes + [len(d), len(sz)] + sz, '<u4').tobytes())
            f.write(pos.tobytes())
            f.write(d.tobytes())


# Disc 2's database patches (the packages' media\db\patch\*_merge.slt, extracted by add_cars.ps1 to
# workssets\dlc_db): its cars' Data_Car and Combo_Colors rows (FOR_FusionSport_10 is only in 4064_merge.slt)
EXTRA_DBS = []


def car_colors(db, media):
    """{Sequence: [r, g, b, metallic]} for a car (Data_Car.MediaName, any case) from Combo_Colors (the game's database,
    then Disc 2's merge databases in EXTRA_DBS)."""
    for d in [db] + EXTRA_DBS:
        out = _car_colors(d, media)
        if out:
            return out
    return {}


def _car_colors(db, media):
    if not db or not os.path.exists(db):
        return {}
    c = sqlite3.connect('file:' + db + '?mode=ro', uri=True)
    try:
        row = c.execute('select Id from Data_Car where lower(MediaName) = lower(?)', (media,)).fetchone()
    except sqlite3.Error:
        return {}
    if not row:
        return {}
    out = {}
    for seq, rgb, met in c.execute('select Sequence, RGB, Metallic from Combo_Colors where Ordinal = ? order by Sequence', (row[0],)):
        out[int(seq)] = [((rgb >> 16) & 255) / 255.0, ((rgb >> 8) & 255) / 255.0, (rgb & 255) / 255.0, int(met)]
    return out


def build(car, cdir, wdir, db, outdir):
    zdir = os.path.join(cdir, car)
    lod0 = os.path.join(zdir, car + '_lod0.carbin')
    if not os.path.exists(lod0):
        return f'{car}: no {car}_lod0.carbin'
    g = Gltf(os.path.join(outdir, car + '_tex'))
    xds_cache = {}

    def xds_mat(stem, mname, cutout=False, opaque=False):
        key = ('xds', stem, mname, cutout, opaque)
        if key in g.mat_ids:
            return g.mat_ids[key]
        if stem not in xds_cache:
            p = os.path.join(zdir, stem + '.xds')
            xds_cache[stem] = fm3_tex.load_xds(p) if os.path.exists(p) else None
        img = xds_cache[stem]
        if img is None:
            return flat_mat('black')
        if opaque:
            img = img.copy()
            img[..., 3] = 255
        ti = g.texture(img, f'{stem}{"_rgb" if opaque else ""}.png')
        return g.material(key, {'name': f'{mname}_{stem}', 'doubleSided': True, 'pbrMetallicRoughness': {
            'baseColorTexture': {'index': ti}, 'metallicFactor': 0.0, 'roughnessFactor': 0.6},
            **({'alphaMode': 'MASK', 'alphaCutoff': 0.5} if cutout else {})})

    def flat_mat(name):
        r_ = tx.CAR_FLAT.get(name, tx.CAR_FLAT['black'])
        mat = {'name': name, 'doubleSided': True, 'pbrMetallicRoughness': {
            'baseColorFactor': list(r_.get('color', [0.5, 0.5, 0.5])) + [float(r_.get('alpha', 1.0))],
            'metallicFactor': r_.get('metallic', 0.0), 'roughnessFactor': r_.get('roughness', 1.0)}}
        if r_.get('alpha', 1.0) < 1.0:
            mat['alphaMode'] = 'BLEND'
        return g.material(('flat', name), mat)

    def paint_mat():
        if ('paint',) in g.mat_ids:
            return g.mat_ids[('paint',)]
        p = os.path.join(zdir, 'nodamage_lod0.xds')
        img = fm3_tex.load_xds(p) if os.path.exists(p) else np.full((4, 4, 4), 255, np.uint8)
        # The zip's nodamage is the livery / badge layer over the paint (its alpha; 0 over plain paint). Godot zeroes
        # the colour of fully transparent pixels on loading, which made the library paint black: composited over white
        # here, alpha 255, so the viewer's paint colour x this = the colour on plain paint, the badges over it.
        a_ = img[..., 3:4].astype(np.float32) / 255.0
        over = np.concatenate([np.clip(img[..., :3] * a_ + 255.0 * (1.0 - a_), 0, 255).astype(np.uint8),
                               np.full(img.shape[:2] + (1,), 255, np.uint8)], axis=2)
        ti = g.texture(over, 'paint_over_white.png')
        # (the metallic-roughness texture only marks it as paint for the viewer, as fir_world.py's paint does)
        return g.material(('paint',), {'name': 'paint', 'doubleSided': True, 'pbrMetallicRoughness': {
            'baseColorTexture': {'index': ti}, 'metallicRoughnessTexture': {'index': ti}, 'baseColorFactor': [1, 1, 1, 1],
            'metallicFactor': 0.0, 'roughnessFactor': 1.0}})

    def material_for(mname, lod, cockpit=False, outside=False):
        if mname in ('body', 'body_2') or (not cockpit and mname in PAINT_EXTRA):
            return paint_mat()
        if mname.startswith('mirror'):
            return flat_mat('window')
        if mname in tx.CAR_FLAT and not tx.CAR_FLAT[mname].get('keep'):
            return flat_mat(mname)
        if cockpit and mname in COCKPIT_FLAT:
            f_ = COCKPIT_FLAT[mname]
            return g.material(('cflat', mname), {'name': 'cockpit_flat_' + mname, 'doubleSided': True, 'pbrMetallicRoughness': {
                'baseColorFactor': list(f_['color']) + [1.0], 'metallicFactor': f_['metallic'], 'roughnessFactor': f_['roughness']}})
        if cockpit:
            return xds_mat('nodamage_lod0' if outside else 'interior_lod0', 'cockpit_' + mname,
                           cutout=mname in ('emblem', 'badge'), opaque='gauge' in mname)
        lamp = mname.startswith(LAMPS)
        return xds_mat(('lights' if lamp else 'nodamage') + ('_lod0' if lod == 0 else ''), mname,
                       cutout=mname in ('emblem', 'badge'))

    def lit_of(sec, mname, cockpit=False):
        # (cockpit=True: no lamps in a cockpit; its 'reflector' is the warning-lamp panel, which the game lights like the
        # leather and the metal (ps 09716012e9f6b3e1: texture x (the vertex light + the sun through the shadow, floor
        # MinShadowValue 0.25)); left unlit as a lamp it fell back to the old light and glowed, 111 against the game's
        # 3.6 on the CR-X's panel, 2026-11-30)
        if sec.get('light') is None or mname.startswith('gauge') or (not cockpit and mname.startswith(tx.LAMP_MATERIALS) and not mname.startswith('tail_light')):
            return None
        k = CABIN_DIM if sec['name'] in CABIN_PARTS else 1.0
        return k * np.clip(sec['light'] / 107.0, 0.0, 1.0) ** 2.2

    def add(prefix, sec, P, Nf, mname, mat, lit, flip=False, fz=False):
        for sub in sec['subs']:
            if sub['material'] != mname and not (sub['material'].endswith('_lod0') and sub['material'][:-5] == mname):
                continue
            tris = fm3_car.triangles(sub['indices'], sub['prim'], restart=sub.get('restart', 0xFFFF))
            if len(tris) and tris.max() < len(P):
                g.mesh(prefix, P, tris, sec['uv0'], Nf, lit, mat, flip, fz, U2=sec.get('env_sh'))
                if prefix.startswith('carbin_') and sec.get('damage_dir') is not None and len(g.meshes) == len(g.nodes):
                    dmg.setdefault(id(sec), [sec, []])[1].append(len(g.meshes) - 1)

    settings = tx.car_settings(zdir)
    carmats, needles = {}, {}
    dmg = {}  # id(section) -> [section, [mesh index, ...]]: the body meshes' crash-damage directions (<car>_damage.bin)
    # body: LOD 0 + main LOD 1 for parts LOD 0 lacks; parts as build_cars keeps them (stock: the 'a' variants and
    # unlettered parts; 'race' / lettered alternates left out)
    c0 = fm3_carbin.parse(open(lod0, 'rb').read())
    l0 = fm3_carbin.sections(c0, 0)
    main = os.path.join(zdir, car + '.carbin')
    have = {s['name'] for s in l0}
    l1 = []
    cmain = None
    if os.path.exists(main):
        cmain = fm3_carbin.parse(open(main, 'rb').read())
        l1 = [s for s in fm3_carbin.sections(cmain, 1) if s['name'] not in have]
    # every vertex buffer size a part can be drawn with (its LOD 0 buffer, the main file's LOD 1-5 one): the game reports
    # the buffers still on a car after a crash by size ("FM3P", <car>_damage.bin v3)
    part_sizes = {}
    for cc in (c0, cmain):
        for pp in (cc['parts'] if cc else []):
            for kk in ('vb0', 'vb'):
                vb = pp.get(kk)
                if vb and vb['count']:
                    part_sizes.setdefault(pp['name'], set()).add(vb['count'] * vb['stride'])
    for s in l0:
        s['lod'] = 0
    for s in l1:
        s['lod'] = 1

    kits = fm3_car.kit_parts(s_['name'] for s_ in l0 + l1)

    def stock(name):
        if name in kits:
            return False
        if name == 'rollcage':
            return True  # (five Viper Competition Coupes' own cage: not a lettered part)
        m = re.match(r'^(.*?)([a-g]|race)$', name)
        return m is None or m.group(2) == 'a'
    # (2026-12-12) Two states of one part in the file (38 cars: headlightLup / headlightLdown; a few wings, vents): both were
    # drawn, pop-up headlights open and shut at once. The game races with them down: the raised ones left out.
    names_ = {s_['name'].lower() for s_ in l0 + l1}

    def raised(name):
        n_ = name.lower()
        return n_.endswith('up') and (n_[:-2] + 'down' in names_ or n_[:-2] in names_)
    nb = 0
    for sec in l0 + l1:
        if sec['name'] == 'wheel' or not stock(sec['name']) or raised(sec['name']):
            continue
        P = sec['local'] + sec['offset']
        for mname in sorted({(u['material'][:-5] if u['material'].endswith('_lod0') else u['material']) for u in sec['subs']}):
            node = f'carbin_{car}_{mname}'
            add(node, sec, P, sec.get('normal'), mname, material_for(mname, sec['lod']), lit_of(sec, mname))
            gp = tx.glass_params(settings, mname)
            if gp is not None:
                carmats[f'{node}_{len(g.meshes) - 1}'] = gp
            nb += 1
    # cockpit
    ck = os.path.join(zdir, car + '_cockpit.carbin')
    if os.path.exists(ck):
        csecs = fm3_carbin.sections(fm3_carbin.parse(open(ck, 'rb').read()), 0)
        byname = {s['name']: s for s in csecs}
        ticks = tx.gauge_ticks(os.path.join(zdir, 'carattribs.xml'))
        turns = tx.car_attrib(os.path.join(zdir, 'carattribs.xml'), 'SteeringWheelAngleOverride')
        ckits = fm3_car.kit_parts(byname)
        for sec in csecs:
            if sec['name'].endswith(('race', '_mid', '_max')) or sec['name'] in ckits:
                continue
            P = sec['local'] + sec['offset']
            needle = None
            if sec['name'] == 'steering_wheel':
                needle = tx.steering_turn(P, [q['local'] + q['offset'] for q in csecs if q['name'] in ('seatL', 'seatR')])
                if needle is not None:
                    needle.update(gauge='steering', car=car)
                    if turns:
                        needle['game_deg'] = 360.0 * turns
            elif sec['name'].endswith('_min'):
                gname = sec['name'][:-4]
                mid, mx = byname.get(gname + '_mid'), byname.get(gname + '_max')
                if mid is not None and mx is not None:
                    needle = tx.needle_turn(P, mid['local'] + mid['offset'], mx['local'] + mx['offset'])
                    if needle is not None:
                        needle.update(gauge=gname, car=car, ticks=ticks.get(gname, []))
            outside = sec['name'] in ('a_pillar', 'hooda', 'mirrorL', 'mirrorR')
            for mname in sorted({u['material'] for u in sec['subs']}):
                if mname == 'glass' and sec['name'] == 'interior':
                    continue
                node = f'cockpit_{car}_cockpit_{mname}' + (f'-{sec["name"]}' if needle is not None else '')
                lit = None if mname.startswith('gauge') else lit_of(sec, mname, cockpit=True)
                if lit is None and mname in ('gauge_emissive', 'gauge_needle') and sec.get('sh4') is not None:
                    # (2026-11-28: the game lights the gauge faces like the dash, texture x the cabin light (ps
                    # 417907f8a8ea8a43): their transfer too, a neutral brightness 1 for the old light)
                    lit = np.ones(len(sec['sh4']))
                if lit is not None and sec.get('sh4') is not None and sec.get('env_sh') is not None:
                    t4 = sec['sh4']
                    lit = np.stack([np.clip(t4[:, 2] + 0.5, 0, 1), np.clip(t4[:, 3] + 0.5, 0, 1), lit, np.full(len(lit), 0.5)], axis=1)
                add(node, sec, P, sec.get('normal'), mname, material_for(mname, 0, cockpit=True, outside=outside), lit)
                full = f'{node}_{len(g.meshes) - 1}'
                if needle is not None:
                    needles[full] = needle
                gp = tx.cockpit_glass_params(settings, mname)
                if gp is not None:
                    carmats[full] = gp
    # wheels (wheel space) and rotors
    wpath = None
    for root_, _, files in os.walk(os.path.join(wdir, car)) if wdir else []:
        for f_ in files:
            # (case-blind: the wheel zips hold lowercase names, the car folders are named in mixed case, e.g.
            # MIT_EclipseGTS_03\mit_eclipsegts_03.carbin; a case-sensitive match left every library car without wheels
            # on the first PC's folders, 2026-11-30)
            if f_.lower() == car.lower() + '.carbin':
                wpath = os.path.join(root_, f_)
    mo_ = re.match(r'^([A-Za-z0-9]+)_\d+_(.+)$', car)
    if not wpath and wdir and mo_ and os.path.isdir(wdir):
        # (a numbered race car without a wheel zip of its own, e.g. ACU_26_ARX01b_08: its sibling's with another
        # number, ACU_15_ARX01b_08; 19 of the 57 wheel-less cars, 2026-11-30)
        for d_ in sorted(os.listdir(wdir)):
            mo2 = re.match(r'^%s_\d+_%s$' % (re.escape(mo_.group(1)), re.escape(mo_.group(2))), d_, re.I)
            if mo2 and not wpath:
                for root_, _, files in os.walk(os.path.join(wdir, d_)):
                    for f_ in files:
                        if f_.lower() == d_.lower() + '.carbin':
                            wpath = os.path.join(root_, f_)
    mo3 = re.match(r'^([A-Za-z0-9]+)_(?:\d+_)?(.+?)_[A-Za-z0-9]+$', car)
    if not wpath and wdir and mo3 and os.path.isdir(wdir):
        # (then the same make and model in another number / year: AST_008_DBR9_08 -> AST_007_DBR9_06,
        # DOD_57_ViperGTSR_00 -> DOD_1_ViperGTSR_02; 30 of the remaining 38, 2026-11-30)
        for d_ in sorted(os.listdir(wdir)):
            if not wpath and re.match(r'^%s_(?:\d+_)?%s_[A-Za-z0-9]+$' % (re.escape(mo3.group(1)), re.escape(mo3.group(2))), d_, re.I):
                for root_, _, files in os.walk(os.path.join(wdir, d_)):
                    for f_ in files:
                        if f_.lower() == d_.lower() + '.carbin':
                            wpath = os.path.join(root_, f_)
    if not wpath and wdir and mo3 and os.path.isdir(wdir):
        # (last: the same make, the model without an 'IE' edition suffix (CHE_Aveo5IE_09 -> CHE_Aveo5_09), else the
        # longest shared start of the model name, 3+ letters (PAN_50_LMP01_02 -> PAN_11_LMP_03, SAL_11_S7R_02 ->
        # SAL_2_S7_03, PEU_1_207_DLC -> PEU_207...): the remaining 8 cars, 2026-11-30)
        make_, model_ = mo3.group(1).lower(), mo3.group(2).lower()
        model_ie = model_[:-2] if model_.endswith('ie') else model_
        best = (0, None)
        for d_ in sorted(os.listdir(wdir)):
            mo4 = re.match(r'^([A-Za-z0-9]+)_(?:\d+_)?(.+?)_[A-Za-z0-9]+$', d_)
            if not mo4 or mo4.group(1).lower() != make_ or not os.path.exists(os.path.join(wdir, d_, d_.lower() + '.carbin')):
                continue
            m2 = mo4.group(2).lower()
            score = 100 if m2 == model_ie else len(os.path.commonprefix([m2, model_ie]))
            whole = model_ie.startswith(m2) or m2.startswith(model_ie)  # (S7 in S7R: 2 letters will do then)
            if (score >= 3 or (whole and score >= 2)) and score > best[0]:
                best = (score, os.path.join(wdir, d_, d_.lower() + '.carbin'))
        wpath = best[1]
    nw = 0
    if wpath:
        wtex = os.path.dirname(wpath)
        w = fm3_carbin.parse(open(wpath, 'rb').read())
        wsecs = [(s, False) for s in fm3_carbin.sections(w, 0)]
        wsecs += [(dict(s, subs=[u for u in s['subs'] if u['material'] in ('tire', 'tread', 'sidewall')]), True)
                  for s in fm3_carbin.sections(w, 1)]
        wimg = {}

        def wheel_mat(mname):
            if mname in ('tire', 'tread', 'sidewall'):
                return flat_mat('tire')
            stem = 'wheel0_lod0' if 'blur' in mname else 'wheel_lod0'
            key = ('wheel', stem, mname)
            if key not in g.mat_ids:
                if stem not in wimg:
                    p = os.path.join(wtex, stem + '.xds')
                    wimg[stem] = fm3_tex.load_xds(p) if os.path.exists(p) else None
                if wimg[stem] is None:
                    return flat_mat('black')
                ti = g.texture(wimg[stem], f'wheel_{stem}.png')
                g.material(key, {'name': f'wheel_{mname}_{stem}', 'doubleSided': True, 'pbrMetallicRoughness': {
                    'baseColorTexture': {'index': ti}, 'metallicFactor': 0.0, 'roughnessFactor': 0.6},
                    **({'alphaMode': 'MASK', 'alphaCutoff': 0.5} if 'blur' in mname else {})})
            return g.mat_ids[key]
        corner = ['lf', 'rf', 'rr', 'lr']
        for k in range(4):
            side = np.diag([-1.0, 1.0, 1.0]) if k in (1, 2) else np.eye(3)
            for sec, _ in wsecs:
                P = (sec['local'] + sec['offset']) @ side
                Nf = None if sec.get('normal') is None else sec['normal'] @ side
                lit = None if sec.get('light') is None else np.clip(sec['light'] / 107.0, 0.0, 1.0) ** 2.2
                for mname in sorted({u['material'] for u in sec['subs']}):
                    add(f'wheel_{car}_{k}_{mname}', sec, P, Nf, mname, wheel_mat(mname), lit, flip=k in (1, 2), fz=True)
                    nw += 1
            # rotors and calipers: each corner its own model, centred on the wheel, axle along x (wheel space); the
            # viewer turns the rotor with the wheel and keeps the caliper on the wheel's axle without the spin
            for kind in ('rotor', 'caliper'):
                rp = os.path.join(zdir, f'{car}_{kind}{corner[k]}.carbin')
                if not os.path.exists(rp):
                    continue
                b = fm3_carbin.parse(open(rp, 'rb').read())
                for sec in fm3_carbin.sections(b, 0) or fm3_carbin.sections(b, 1):
                    P = sec['local'] + sec['offset']
                    for mname in sorted({u['material'] for u in sec['subs']}):
                        # (their pictures are in the car's own nodamage texture: the CR-X's disc at uv 0.83-0.99 /
                        # 0.01-0.17, alpha 255 there; flat grey before, the user's photo-mode shots 2026-12-05)
                        bm_ = xds_mat('nodamage_lod0', 'brake_' + mname) if os.path.exists(os.path.join(zdir, 'nodamage_lod0.xds'))                             else flat_mat(mname if mname in tx.CAR_FLAT else 'black')
                        add(f'brake_{car}_{k}_{kind}_{mname}', sec, P, sec.get('normal'), mname, bm_, None, fz=True)
    out = os.path.join(outdir, car + '.gltf')
    for sec_, _m in dmg.values():
        sec_['part_sizes'] = sorted(part_sizes.get(sec_['name'], set()))
    write_damage(os.path.join(outdir, car + '_damage.bin'), dmg.values())
    if DAMAGE_ONLY:
        return f'{car}: damage directions of {sum(len(m) for _, m in dmg.values())} meshes'
    g.write(out)
    for suffix, data in (('_colors.json', car_colors(db, car)), ('_carmaterials.json', carmats), ('_needles.json', needles),
                         ('_lamps.json', tx.lamp_params(zdir))):
        with open(os.path.join(outdir, car + suffix), 'w', newline='\n') as f:
            json.dump(data, f, indent=1)
    return f'{car}: {len(g.meshes)} meshes ({nb} body groups, {nw} wheel groups), {len(needles)} needles, ' \
           f'{len(car_colors(db, car))} colours -> {out}'


def main():
    a = sys.argv[1:]
    if len(a) < 4:
        print(__doc__)
        return 2
    global DAMAGE_ONLY
    if '--damage-only' in a:
        # (only <car>_damage.bin: the meshes are built as always, so their indices match the existing glTF; no
        # textures written)
        a.remove('--damage-only')
        DAMAGE_ONLY = True
        Gltf.texture = lambda self, img, name: 0
    cdir, wdir, db, outdir = a[:4]
    tx.CAR_FILE_DIRS[:] = [cdir]
    import glob
    EXTRA_DBS[:] = sorted(glob.glob(os.path.join(os.path.dirname(os.path.abspath(cdir)), 'dlc_db', '**', '*.slt'), recursive=True))
    os.makedirs(outdir, exist_ok=True)
    cars = a[4:] or sorted(d for d in os.listdir(cdir) if os.path.isdir(os.path.join(cdir, d)))
    bad = []
    for car in cars:
        try:
            print(build(car, cdir, wdir, db, outdir), flush=True)
        except Exception as ex:  # (one broken car must not stop a whole-library build)
            bad.append(car)
            print(f'{car}: FAILED {type(ex).__name__}: {ex}', flush=True)
    if bad:
        print(f'{len(bad)} failed: {" ".join(bad)}')
    return 1 if bad else 0


if __name__ == '__main__':
    raise SystemExit(main())
