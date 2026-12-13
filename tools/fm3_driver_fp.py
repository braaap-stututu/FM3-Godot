r"""fm3_driver_fp.py: the first-person driver's arms exactly as the game draws them in the in-car view (2026-11-28;
LIVE.md "The first-person arms").

    python tools/fm3_driver_fp.py <dump dir> <car anchors.json> <out dir>

The in-car arms are not Driver.skinbin (that is the driver seen in the other cars, vs 3fd7a3519ea31c8e): the player's
view draws a 40-byte-vertex mesh (8,227 vertices; the Granny Hands / DriverLOD0 model the game decompresses at load)
with four in-car-only skinning shaders (vs 56916c22af0dc846, 52849793850ea0d3, 0fe492477011ede7, 11a5ef0a6d894766: four bones a vertex,
a palette of 3 x float4 rows per bone at c60 + 3 x bone, already in world space), one flat material colour a draw
(pc46 / pc45: the dark glove and sleeve 0.051, greys 0.345 / 0.4). The dump dir comes from scratchpad armsdump.ps1 (a
REGPU_TRACE_VC capture of the frozen CrownJewel grid in the in-car view + the buffers read with peek through the
0xA0000000 mirror): cap.txt, vb.hex, ib_<draw>.hex. Here every vertex is skinned with that palette (the shader's
arithmetic emulated statement by statement), taken into the player car's space with the inverse of its world matrix
(a cockpit draw's c8-c11; not mirrored: the anchors are in that space); the vertices within 17 cm of the anchors' grips are
the hands (they turn with the wheel). Writes driver.gltf (driver_arms*, driver_hand_l, driver_hand_r) + driver.json
(mid = the grips' midpoint, as world_view.gd _attach_driver expects). Game data: the output stays in out/.
"""
import json
import os
import re
import struct
import sys

import numpy as np

NUM = r'-?(?:\d+\.?\d*(?:e[-+]?\d+)?|nan|inf)'
ARM_VS = {'56916c22af0dc846': 'dark', '52849793850ea0d3': 'grey_a', '0fe492477011ede7': 'logo', '11a5ef0a6d894766': 'red'}
LIGHT_K = float(os.environ.get('FM3_FP_LIGHT_K', '0.07'))
COLOUR_PC = {'dark': 46, 'grey_a': 45, 'logo': 45, 'red': 44}  # (each draw's base colour register, read 2026-11-28 ~17:00 with the
# index lists paired right: 56916c22 pc46 0.051 (the sleeves and the gloves' fingers), 52849793 pc45 0.345 (the gloves'
# backs, under the logo: the suede), 11a5ef0a pc44 (0.94, 0.26, 0.14): the red piping)
# (a gain per draw on top of LIGHT_K, fitted on the CR-X's in-car view: the suede backs' shader (ps 51168794) darkens its
# 0.345 well below our plain colour: the backs read ~40 in the game, 77 with 1.0; the sleeves / fingers 4.0 -> 12 on
# 2026-11-30 with today's cockpit light: glove regions |diff| 23.2 / 25.4 -> 17.3 / 21.4, 8 18.4 / 22.6, 16 17.7 / 21.1)
GAIN = {'grey_a': float(os.environ.get('FM3_FP_SUEDE_K', '0.3')), 'dark': float(os.environ.get('FM3_FP_DARK_K', '12.0'))}
# (the gloves' logo, 2026-11-28 ~16:55: draw vs 0fe492477011ede7 / ps 0d59116ec420c1ec writes its fetch slot 1 straight
# out, alpha-blended (blend 07060706), at UV1 (the vertex's dword 9): the Forza logo, 128 x 128 8888, the
# ApendagesLogo shader's logoSampler, not in the game's files by name: read from the running game by
# tools/research/armsdump.ps1 into <dump dir>/logo.hex. With it, the logo part is that texture, unlit and blended;
# without it, the old flat grey. The other draws' textures are normal maps (ApendagesNMLSampler = Driver.xds,
# fabric / suede / piping detail normals): their colour is the flat DiffuseColor, as here.)


def capture(path):
    """[{n, vs, ps, vc {reg: array4}, pc {...}, prim}] for every draw of the capture log."""
    draws, cur = [], None
    for line in open(path, encoding='utf-8', errors='replace'):
        m = re.search(r'draw #(\d+) vs ([0-9a-f]+) ps ([0-9a-f]+) prim (\d+)', line)
        if m:
            cur = {'n': int(m.group(1)), 'vs': m.group(2), 'ps': m.group(3), 'prim': int(m.group(4)), 'vc': {}, 'pc': {}}
            draws.append(cur)
            continue
        m = re.search(r'\b([vp]c)(\d+) = (.*)', line)
        if cur and m:
            v = re.findall(NUM, m.group(3))[:4]
            if len(v) == 4:
                cur[m.group(1)][int(m.group(2))] = np.array([float(x) for x in v])
    return draws


def skin(raw, vc):
    """World positions of every vertex, vs 56916c22af0dc846's arithmetic (the three arm shaders share it)."""
    n = len(raw)
    g = lambda k: vc.get(k % 256, np.zeros(4))  # noqa: E731
    table = np.array([g(i) for i in range(256)])
    h = raw[:, 0:8].copy().view('>f2').astype(np.float64).reshape(n, 4)
    r9 = h[:, :3]  # (fetch 32 with the 8-in-32 swap: r9 = (t.y, t.x, t.w) = the halves in memory order)
    r10 = raw[:, 8:12].astype(np.float64) / 255.0
    r0 = np.trunc(raw[:, 12:16].astype(np.float64))[:, [3, 0, 1, 2]]
    r11 = r0 * g(255)[2]

    def V(base, a):
        return table[(base + np.floor(a + 0.5).astype(int)) & 255][:, [0, 2, 1, 3]]

    a0 = r11[:, 3]
    r2 = r10[:, 2:3] * V(61, a0)
    r0 = r10[:, 2:3] * V(62, a0)
    a0 = r11[:, 1]
    r0 = r10[:, 0:1] * V(62, a0) + r0
    r3 = r10[:, 0:1] * V(61, a0) + r2
    a0 = r11[:, 3]
    r2 = r10[:, 2:3] * V(60, a0)
    a0 = r11[:, 2]
    r2 = r10[:, 1:2] * V(60, a0) + r2
    r8 = r10[:, 1:2] * V(61, a0) + r3
    r6 = r10[:, 1:2] * V(62, a0) + r0
    a0 = r11[:, 0]
    r4 = r10[:, 3:4] * V(61, a0)
    r3 = r10[:, 3:4] * V(62, a0)
    r0 = r10[:, 3:4] * V(60, a0)
    a0 = r11[:, 1]
    r2 = r10[:, 0:1] * V(60, a0) + r2
    r2[:, :3] += r0[:, :3]
    r6[:, :3] += r3[:, :3]
    r0[:, :3] = r8[:, :3] + r4[:, :3]
    dot = lambda a, b: a[:, 1] * b[:, 2] + a[:, 0] * b[:, 0] + a[:, 2] * b[:, 1]  # noqa: E731
    x = r0[:, 3] + r2[:, 3] + dot(r2, r9)
    y = dot(r0, r9) + r8[:, 3] + r4[:, 3]
    z = dot(r6, r9) + r6[:, 3] + r3[:, 3]
    # (the normal: element 4 through the same rows, rotation only)
    nrm = raw[:, 16:24].copy().view('>f2').astype(np.float64).reshape(n, 4)[:, :3]
    nx, ny, nz = dot(r2, nrm), dot(r0, nrm), dot(r6, nrm)
    return np.stack([x, y, z], 1), np.stack([nx, ny, nz], 1)


def tris(ib, prim):
    """Triangles of an index list (4 = list, 6 = strip with 0xFFFFFFFF or 0x00FFFFFF restarts: the logo's list uses
    the 24-bit one; a list with restarts is a strip whatever the log's prim says)."""
    restart = (ib == 0xFFFFFFFF) | (ib == 0x00FFFFFF)
    if prim == 4 and not restart.any():
        return ib[:len(ib) // 3 * 3].reshape(-1, 3)
    out, run = [], []
    for i in ib:
        if i == 0xFFFFFFFF or i == 0x00FFFFFF:
            run = []
            continue
        run.append(i)
        if len(run) >= 3:
            a, b, c = run[-3:]
            if a != b and b != c and a != c:
                out.append((a, b, c) if len(run) % 2 else (b, a, c))
    return np.array(out, np.int64).reshape(-1, 3)


def steer_main(dump, anchors, out, steer_dir):
    """--steer <dir of cap_<x>.txt>: the arms posed by the game's own steering animation (2026-11-30). A running race's
    captures at several held stick values (tools/research/armsteer_live.ps1: the frozen grid does not animate them);
    the mesh, its index lists and the logo from <dump> (the same Granny hands model on every car: 8,227 vertices, the
    same index lists). The stick-0 capture is the base pose, every other one a blend shape (positions and normals, in
    the car's space of its own capture); driver.json "steer" lists the targets' stick values in order. No hand parts:
    the poses already hold the steering (world_view.gd blends them by the streamed stick)."""
    import glob
    caps = {}
    for p in glob.glob(os.path.join(steer_dir, 'cap_*.txt')):
        caps[float(os.path.basename(p)[4:-4])] = capture(p)
    if 0.0 not in caps:
        raise SystemExit('no cap_0.txt in %s' % steer_dir)
    base_draws = capture(os.path.join(dump, 'cap.txt'))
    raw = np.frombuffer(bytes.fromhex(open(os.path.join(dump, 'vb.hex')).read()), np.uint8).reshape(-1, 40)
    uv0, uv1 = [raw[:, o_:o_ + 4].copy().view('>f2').astype(np.float64).reshape(-1, 2) for o_ in (32, 36)]  # (2026-12-13: the normal maps' UVs)
    logo_png = None
    if os.path.exists(os.path.join(dump, 'logo.hex')):
        import fm3_tex
        import fir_read as fr
        a = fm3_tex.decode(bytes.fromhex(open(os.path.join(dump, 'logo.hex')).read()), 128, 128, 6, 2, tiled=False)
        logo_png = os.path.join(out, 'logo.png')
        fr.write_png(logo_png, 128, 128, np.ascontiguousarray(a).tobytes())
    ib_by_vs = {}
    for d in base_draws:
        f = os.path.join(dump, 'ib_%d.hex' % d['n'])
        if d['vs'] in ARM_VS and os.path.exists(f) and d['vs'] not in ib_by_vs:
            hx = open(f).read().strip()
            ib_by_vs[d['vs']] = (np.frombuffer(bytes.fromhex(hx[:len(hx) // 8 * 8]), '>u4').astype(np.int64), d['prim'])
    order = sorted(k for k in caps if k != 0.0)

    def posed(draws, vs):
        d = next((x for x in draws if x['vs'] == vs), None)
        car = next((x for x in draws if x['vs'] == '6190a07aa58ac0a9'), None)
        if d is None or car is None:
            return None
        R = np.array([car['vc'][8][:3], car['vc'][9][:3], car['vc'][10][:3]])
        T = car['vc'][11][:3]
        P, N = skin(raw, d['vc'])
        return (P - T) @ R.T, N @ R.T, d
    parts, mats, targets = {}, {}, {}
    for vs, kind in ARM_VS.items():
        if vs not in ib_by_vs:
            continue
        b = posed(caps[0.0], vs)
        if b is None:
            continue
        Pc, Nc, d = b
        ib, prim = ib_by_vs[vs]
        tr = tris(ib, prim)
        tr = tr[(tr < len(raw)).all(1)]
        nm = 'driver_arms_' + kind
        col = d['pc'].get(COLOUR_PC[kind], np.array([0.3, 0.3, 0.3, 1]))[:3] * LIGHT_K * GAIN.get(kind, 1.0)
        if kind == 'logo' and logo_png:
            nn = Nc / np.maximum(np.linalg.norm(Nc, axis=1, keepdims=True), 1e-9)
            parts[nm] = (Pc + nn * 0.0005, Nc, tr, uv1)
            mats[nm] = 'logo.png'
        else:
            parts[nm] = (Pc, Nc, tr, uv0, uv1)
            mats[nm] = col
        tl = []
        for s in order:
            t = posed(caps[s], vs)
            if t is None:
                raise SystemExit('cap_%g.txt lacks draw %s' % (s, vs))
            tl.append((t[0] - Pc, t[1] - Nc))
        targets[nm] = tl
        print('%s: %d triangles; the poses move it up to %s m' % (nm, len(tr), ', '.join('%.3f' % np.abs(dp).max() for dp, _ in tl)))
    write_gltf(os.path.join(out, 'driver.gltf'), parts, mats, targets)
    an = json.load(open(anchors))
    gl, gr = np.array(an['grip_l']), np.array(an['grip_r'])
    json.dump({'mid': ((gl + gr) / 2).tolist(), 'hand_l': gl.tolist(), 'hand_r': gr.tolist(), 'steer': order,
               'own_pose': True, 'source': 'the game first-person arms, posed by its steering animation on this car '
               '(fm3_driver_fp.py --steer, %s)' % os.path.basename(os.path.normpath(steer_dir))},
              open(os.path.join(out, 'driver.json'), 'w', newline='\n'), indent=1)
    return 0


def main():
    if len(sys.argv) < 4:
        print(__doc__)
        return 2
    if '--steer' in sys.argv:
        i = sys.argv.index('--steer')
        steer_dir = sys.argv[i + 1]
        a = sys.argv[1:i] + sys.argv[i + 2:]
        os.makedirs(a[2], exist_ok=True)
        return steer_main(a[0], a[1], a[2], steer_dir)
    dump, anchors, out = sys.argv[1:4]
    os.makedirs(out, exist_ok=True)
    draws = capture(os.path.join(dump, 'cap.txt'))
    raw = np.frombuffer(bytes.fromhex(open(os.path.join(dump, 'vb.hex')).read()), np.uint8).reshape(-1, 40)
    uv0, uv1 = [raw[:, o_:o_ + 4].copy().view('>f2').astype(np.float64).reshape(-1, 2) for o_ in (32, 36)]  # (dwords 8, 9: the halves in memory order)
    logo_png = None
    if os.path.exists(os.path.join(dump, 'logo.hex')):
        import fm3_tex
        import fir_read as fr
        a = fm3_tex.decode(bytes.fromhex(open(os.path.join(dump, 'logo.hex')).read()), 128, 128, 6, 2, tiled=False)
        logo_png = os.path.join(out, 'logo.png')
        fr.write_png(logo_png, 128, 128, np.ascontiguousarray(a).tobytes())
    car = next(d for d in draws if d['vs'] == '6190a07aa58ac0a9')  # (a cockpit draw: c8-c11 = the player car's matrix)
    R = np.array([car['vc'][8][:3], car['vc'][9][:3], car['vc'][10][:3]])
    T = car['vc'][11][:3]
    an = json.load(open(anchors))
    gl, gr = np.array(an['grip_l']), np.array(an['grip_r'])
    parts, mats = {}, {}
    glove_c = []
    for d in draws:
        ibf = os.path.join(dump, 'ib_%d.hex' % d['n'])
        if d['vs'] not in ARM_VS or not os.path.exists(ibf):
            continue
        P, N = skin(raw, d['vc'])
        Pc = (P - T) @ R.T  # (row vectors: world = car @ R + T)
        Nc = N @ R.T
        # (no mirror: the anchors and the viewer's cockpit parts are in this space; the driver sits at +x)
        hx = open(ibf).read().strip()
        try:
            ib = np.frombuffer(bytes.fromhex(hx[:len(hx) // 8 * 8]), '>u4').astype(np.int64)  # (a partial read: its whole words)
        except ValueError:
            print('draw %d: index list unreadable: left out' % d['n'])
            continue
        tr = tris(ib, d['prim'])
        tr = tr[(tr < len(raw)).all(1)]
        # (x LIGHT_K: these meshes carry no baked brightness, which scales the viewer's cockpit light (gain 2.5) down for
        # the cockpit's own; fitted on the CR-X's gloves, 2026-11-28: 151 -> ~45 against the game's 45)
        col = d['pc'].get(COLOUR_PC[ARM_VS[d['vs']]], np.array([0.3, 0.3, 0.3, 1]))[:3] * LIGHT_K * GAIN.get(ARM_VS[d['vs']], 1.0)
        dl = np.linalg.norm(Pc - gl, axis=1)
        drr = np.linalg.norm(Pc - gr, axis=1)
        hand = np.where(dl < 0.17, 1, np.where(drr < 0.17, 2, 0))
        th = np.array([np.bincount(hand[t], minlength=3).argmax() for t in tr]) if len(tr) else np.zeros(0, int)
        if ARM_VS[d['vs']] == 'red':  # (the gloves' draw: their centres near each grip)
            u = np.unique(tr)
            for g_ in (gl, gr):
                m = np.linalg.norm(Pc[u] - g_, axis=1) < 0.17
                if m.any():
                    glove_c.append(Pc[u][m].mean(0))
        for k, nm in ((0, 'driver_arms_' + ARM_VS[d['vs']]), (1, 'driver_hand_l_' + ARM_VS[d['vs']]), (2, 'driver_hand_r_' + ARM_VS[d['vs']])):
            sel = tr[th == k]
            if len(sel):
                if ARM_VS[d['vs']] == 'logo' and logo_png:
                    # (half a millimetre out along the normal: the decal lies on the glove)
                    nn = Nc / np.maximum(np.linalg.norm(Nc, axis=1, keepdims=True), 1e-9)
                    parts[nm] = (Pc + nn * 0.0005, Nc, sel, uv1)
                    mats[nm] = 'logo.png'
                else:
                    parts[nm] = (Pc, Nc, sel, uv0, uv1)
                    mats[nm] = col
        print('draw %d %s: %d triangles, colour %s, hands %d / %d vertices, near the grips: min %.3f / %.3f m' % (
            d['n'], ARM_VS[d['vs']], len(tr), 'logo.png' if ARM_VS[d['vs']] == 'logo' and logo_png else np.round(col, 3), (hand == 1).sum(), (hand == 2).sum(), dl[np.unique(tr)].min(), drr[np.unique(tr)].min()))
    write_gltf(os.path.join(out, 'driver.gltf'), parts, mats)
    # (mid = this car's grips' midpoint: the arms are skinned in the game's own pose for this car, so they stay exactly
    # where it draws them, and on another car the viewer moves them by the difference of the grips. The first version
    # put the gloves' centre on the grips, an 8.5 cm shift fitted while the dump paired each draw with the next draw's
    # index list (armsdump.ps1, fixed 2026-11-28 ~17:00))
    mid = (gl + gr) / 2
    if glove_c:
        print('vertices of the piping draw near the grips: centre', np.round(np.mean(glove_c, axis=0), 3), 'grips', np.round(mid, 3))
    json.dump({'mid': mid.tolist(), 'hand_l': gl.tolist(), 'hand_r': gr.tolist(), 'spacing': float(np.linalg.norm(gl - gr)),
               'source': 'the game first-person arms, posed on the CR-X si grid (fm3_driver_fp.py)'},
              open(os.path.join(out, 'driver.json'), 'w', newline='\n'), indent=1)
    return 0


def write_gltf(path, parts, mats, targets=None):
    blob = bytearray()
    views, accs, meshes, nodes, materials = [], [], [], [], []

    def add(arr, comp, typ, target=None, mm=False):
        arr = np.ascontiguousarray(arr)
        while len(blob) % 4:
            blob.append(0)
        off = len(blob)
        blob.extend(arr.tobytes())
        v = {'buffer': 0, 'byteOffset': off, 'byteLength': arr.nbytes}
        if target:
            v['target'] = target
        views.append(v)
        a = {'bufferView': len(views) - 1, 'componentType': comp, 'count': len(arr), 'type': typ}
        if mm:
            a['min'] = arr.min(0).tolist()
            a['max'] = arr.max(0).tolist()
        accs.append(a)
        return len(accs) - 1

    images, textures = [], []
    for nm, part in parts.items():
        P, N, tr = part[:3]
        used = np.unique(tr)
        remap = np.full(len(P), -1, np.int64)
        remap[used] = np.arange(len(used))
        Nu = N[used] / np.maximum(np.linalg.norm(N[used], axis=1, keepdims=True), 1e-9)
        c = mats[nm]
        if isinstance(c, str):  # (a texture: unlit, alpha-blended)
            images.append({'uri': c})
            textures.append({'source': len(images) - 1})
            materials.append({'name': nm, 'pbrMetallicRoughness': {'baseColorTexture': {'index': len(textures) - 1},
                                                                   'metallicFactor': 0.0, 'roughnessFactor': 1.0},
                              'alphaMode': 'BLEND', 'doubleSided': True, 'extensions': {'KHR_materials_unlit': {}}})
        else:
            materials.append({'name': nm, 'pbrMetallicRoughness': {'baseColorFactor': [float(x) for x in c] + [1.0],
                                                                   'metallicFactor': 0.0, 'roughnessFactor': 0.7},
                              'doubleSided': True})
        prim = {'attributes': {'POSITION': add(P[used].astype(np.float32), 5126, 'VEC3', 34962, True),
                               'NORMAL': add(Nu.astype(np.float32), 5126, 'VEC3', 34962)},
                'indices': add(remap[tr].astype(np.uint32).ravel(), 5125, 'SCALAR', 34963), 'material': len(materials) - 1}
        if len(part) > 3:
            prim['attributes']['TEXCOORD_0'] = add(part[3][used].astype(np.float32), 5126, 'VEC2', 34962)
        if len(part) > 4:
            prim['attributes']['TEXCOORD_1'] = add(part[4][used].astype(np.float32), 5126, 'VEC2', 34962)
        mesh = {'name': nm, 'primitives': [prim]}
        if targets and targets.get(nm):
            # (blend shapes: position and normal offsets from the base pose, one per steering sample)
            prim['targets'] = [{'POSITION': add(dp[used].astype(np.float32), 5126, 'VEC3', 34962, True),
                                'NORMAL': add(dn[used].astype(np.float32), 5126, 'VEC3', 34962)} for dp, dn in targets[nm]]
            mesh['weights'] = [0.0] * len(targets[nm])
        meshes.append(mesh)
        nodes.append({'name': nm, 'mesh': len(meshes) - 1})
    g = {'asset': {'version': '2.0', 'generator': 'fm3_driver_fp.py'}, 'scene': 0,
         'scenes': [{'nodes': list(range(len(nodes)))}], 'nodes': nodes, 'meshes': meshes, 'materials': materials,
         'accessors': accs, 'bufferViews': views,
         **({'images': images, 'textures': textures, 'extensionsUsed': ['KHR_materials_unlit']} if images else {}),
         'buffers': [{'byteLength': len(blob), 'uri': os.path.basename(path)[:-5] + '.bin'}]}
    open(path[:-5] + '.bin', 'wb').write(bytes(blob))
    json.dump(g, open(path, 'w', newline='\n'))


if __name__ == '__main__':
    raise SystemExit(main())
