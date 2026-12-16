"""GT4 course -> glTF (out/imports/world/gt4_<name>.gltf), from an EE RAM dump of a race (GT4_SHOT_RAM).

GT4's course files on the disc (crs/cNNNN in GT4.VOL) start with a block that is neither PDI deflate
nor plain (encrypted or another packer, see GT4-IMPORT.md), so the course comes from RAM: the game has
it unpacked there as an MDLS whose shapes hold world-space float positions. Shapes are exported by
texture, grouped into 128 m tiles; shapes near the origin (props placed by matrices we have not
decoded) are left out.
Usage: python gt4_track.py <ram.bin> <name> [--mdls 0xADDR] [--no-tex]
"""
import argparse
import os
import re
import struct

import numpy as np

import fm2_gltf
import gt4_mdls
import gt4_vif

RAM_BASE = 0x600000   # GT4_SHOT_RAM dumps EE RAM from 0x600000
TILE = 128.0
HERE = os.path.dirname(os.path.abspath(__file__))
# GT4 -> glTF: no mirror (GT4's axes are glTF's: logos and banners read right, GT4-IMPORT.md)
FLIP = np.array([1.0, 1.0, 1.0])
def find_course(d):
    """The largest MDLS in the dump (the course)."""
    best = None
    for m in re.finditer(b'MDLS', d):
        o = m.start()
        size, hdr, base = struct.unpack_from('<III', d, o + 4)
        if base != o + RAM_BASE:
            continue
        if best is None or size > best[1]:
            best = (o, size)
    return best[0]


def world_shape(P):
    c = (P.min(0) + P.max(0)) / 2
    e = P.max(0) - P.min(0)
    return np.hypot(c[0], c[2]) > 30 or max(e[0], e[2]) > 30


def collect(d, mdls):
    """{(set, tex, tile): [P, UV, C, T, n]} of every shape the course's draw programs draw (gt4_mdls.draws:
    the Tex1 the program selected before the shape, the model matrix it built: props placed); the drawn
    shapes and the instances (draws with a matrix)."""
    groups = {}
    sh = {s.index: s for s in gt4_mdls.shapes(d, mdls, RAM_BASE)}
    drawn, placed = set(), 0
    for dr in gt4_mdls.draws(d, mdls, RAM_BASE):
        s = sh.get(dr.shape)
        if s is None or not s.units or dr.texset < 0:
            continue
        ident = np.allclose(dr.matrix, np.eye(4))
        placed += not ident
        drawn.add(dr.shape)
        for u, tex in s.units:
            p = gt4_mdls.unit_positions(u, s.scale)
            if not np.isfinite(p).all():
                continue
            if not ident:
                p = p @ dr.matrix[:3, :3] + dr.matrix[3, :3]  # row vectors: v' = v M
            p = p * FLIP
            c = (p.min(0) + p.max(0)) / 2
            key = (dr.texset, tex & 0xFF, int(np.floor(c[0] / TILE)), int(np.floor(c[2] / TILE)))
            g = groups.setdefault(key, [[], [], [], [], 0])
            T = gt4_vif.triangles(u, g[4])
            uv = u.uv if u.uv is not None else np.zeros((u.n, 2))
            col = (u.col[:, :4] / 128.0).clip(0, 1) if u.col is not None and not u.col_signed else np.ones((u.n, 4))
            g[0].append(p)
            g[1].append(uv)
            g[2].append(col)
            g[3].append(T)
            g[4] += u.n
    return groups, drawn, placed


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('ram')
    ap.add_argument('name')
    ap.add_argument('--mdls', type=lambda x: int(x, 0))
    ap.add_argument('--no-tex', action='store_true')
    ap.add_argument('--additive', default='4,2:5',
                    help='Tex1 numbers (or set:unit texture) the game blends additively (Grand Canyon: set 4, its light '
                         'flares: ALPHA 0x8000000048 recorded; 2:5 the same glow texture in set 2, not recorded) '
                         'in a VU1 recording, gt4_setcheck.py); written as a cut-out of their bright core')
    a = ap.parse_args()
    additive = {tuple(int(v) for v in x.split(':')) if ':' in x else int(x) for x in a.additive.split(',') if x != ''}
    d = open(a.ram, 'rb').read()
    mdls = a.mdls - RAM_BASE if a.mdls else find_course(d)
    print('course MDLS at %08X' % (mdls + RAM_BASE))
    groups, drawn, placed = collect(d, mdls)
    out = os.path.join(HERE, '..', 'out', 'imports', 'world')
    os.makedirs(out, exist_ok=True)
    path = os.path.join(out, 'gt4_%s.gltf' % a.name)
    texinfo = {}
    if not a.no_tex:
        import gt4_tex
        for k in sorted(set(key[0] for key in groups)):
            texinfo[k] = gt4_tex.export_set(d, mdls, RAM_BASE, os.path.join(out, 'gt4_%s_tex' % a.name), k,
                                            prefix='s%d_' % k)
    g = fm2_gltf.Gltf()
    mats = {}
    nv = nt = 0
    for (ts, tex, tx, tz), (Ps, UVs, Cs, Ts, n) in sorted(groups.items()):
        mk = (ts, tex)
        if mk not in mats:
            ti = texinfo.get(ts, {}).get(tex - 1)  # unit texture n = Tex1 entry n - 1 (0: none)
            if ti and (ts in additive or mk in additive):
                from PIL import Image
                texdir = os.path.join(out, 'gt4_%s_tex' % a.name)
                im = np.array(Image.open(os.path.join(texdir, ti['file'])).convert('RGBA'))
                # (Cs - 0) As + Cd: a glow on black. glTF has no additive mode and the viewer's lit path drew
                # BLEND by brightness as a dark square: a cut-out of the bright core instead
                im[..., 3] = np.where(im[..., :3].max(2) >= 64, 255, 0)
                name = ti['file'].replace('.png', '_add.png')
                Image.fromarray(im).save(os.path.join(texdir, name))
                mats[mk] = g.material('s%d_t%02d' % mk, texture=g.image(mk, 'gt4_%s_tex/%s' % (a.name, name)),
                                      alpha='MASK', double=True)
            elif ti:
                # the PS2's baked vertex light (COLOR_0 = colour / 128, texels already doubled): FM3's vertex-lit track
                # shader (IMPORTING.md, 2026-12-17). fm3_vlit_mod 1.5 measured against the game's frame_80 from its own
                # camera (hill 82 -> 125, game 121; ground 69 -> 113, game 100; at 1.0 FM3's exposure left it dark)
                mats[mk] = g.material('s%d_t%02d' % mk, texture=g.image(mk, 'gt4_%s_tex/%s' % (a.name, ti['file'])),
                                      alpha='MASK' if ti['alpha'] else None, double=True,
                                      extras={'fm3_vlit': True, 'fm3_vlit_mod': 1.5})
            else:
                rng = np.random.default_rng(tex)
                mats[mk] = g.material('s%d_t%02d' % mk, colour=tuple(rng.uniform(0.3, 0.9, 3)) + (1,), double=True)
        tex = mk
        P = np.concatenate(Ps)
        T = np.concatenate(Ts)
        N = fm2_gltf.vertex_normals(P, T)
        UV = np.concatenate(UVs)
        g.mesh('s%d_t%02d_%d_%d' % (ts, tex[1], tx, tz), [(P, N, UV, T, mats[tex])])
        cacc = g.accessor(np.concatenate(Cs), 'colour')
        g.j['meshes'][-1]['primitives'][0]['attributes']['COLOR_0'] = cacc
        nv += len(P)
        nt += len(T)
    g.save(path)
    allP = np.concatenate([np.concatenate(v[0]) for v in groups.values()])
    print('%d meshes, %d vertices, %d triangles; bounds %s .. %s; %d shapes drawn (%d placed instances)' % (
        len(groups), nv, nt, np.round(allP.min(0), 1), np.round(allP.max(0), 1), len(drawn), placed))
    print(path)


if __name__ == '__main__':
    main()
