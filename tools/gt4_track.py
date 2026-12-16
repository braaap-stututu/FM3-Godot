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
# which Tex1 of the course's set a shape uses, from its flags (low byte); see GT4-IMPORT.md
SET_OF = {}


def SETS(flags, top=0):
    """Heuristic (the draw program's own choice is not decoded): flags 0x25 -> set 2; otherwise set 0,
    unless the shape uses texture numbers past set 0's 38 entries, then set 1 (49 entries)."""
    if (flags & 0xFF) in SET_OF:
        return SET_OF[flags & 0xFF]
    return 1 if top > 38 else 0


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
    """{(tex, tile): [P, UV, C, T]} of the world shapes; the skipped shape indices."""
    groups = {}
    skipped = []
    for s in gt4_mdls.shapes(d, mdls, RAM_BASE):
        if not s.units:
            continue
        P = np.concatenate([gt4_mdls.unit_positions(u, s.scale) for u, t in s.units])
        if not np.isfinite(P).all() or not world_shape(P):
            skipped.append(s.index)
            continue
        top = max(t & 0xFF for u, t in s.units)
        for u, tex in s.units:
            p = gt4_mdls.unit_positions(u, s.scale) * FLIP
            c = (p.min(0) + p.max(0)) / 2
            key = (SETS(s.flags, top), tex & 0xFF, int(np.floor(c[0] / TILE)), int(np.floor(c[2] / TILE)))
            g = groups.setdefault(key, [[], [], [], [], 0])
            T = gt4_vif.triangles(u, g[4])
            uv = u.uv if u.uv is not None else np.zeros((u.n, 2))
            col = (u.col[:, :4] / 128.0).clip(0, 1) if u.col is not None and not u.col_signed else np.ones((u.n, 4))
            g[0].append(p)
            g[1].append(uv)
            g[2].append(col)
            g[3].append(T)
            g[4] += u.n
    return groups, skipped


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('ram')
    ap.add_argument('name')
    ap.add_argument('--mdls', type=lambda x: int(x, 0))
    ap.add_argument('--no-tex', action='store_true')
    ap.add_argument('--sets', default='37:2', help='shape flag low byte : Tex1 number, comma separated (overrides)')
    a = ap.parse_args()
    d = open(a.ram, 'rb').read()
    for kv in a.sets.split(','):
        k, v = kv.split(':')
        SET_OF[int(k)] = int(v)
    mdls = a.mdls - RAM_BASE if a.mdls else find_course(d)
    print('course MDLS at %08X' % (mdls + RAM_BASE))
    groups, skipped = collect(d, mdls)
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
            if ti:
                mats[mk] = g.material('s%d_t%02d' % mk, texture=g.image(mk, 'gt4_%s_tex/%s' % (a.name, ti['file'])),
                                      alpha='MASK' if ti['alpha'] else None, double=True)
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
    print('%d meshes, %d vertices, %d triangles; bounds %s .. %s; %d shapes skipped (props near the origin)' % (
        len(groups), nv, nt, np.round(allP.min(0), 1), np.round(allP.max(0), 1), len(skipped)))
    print(path)


if __name__ == '__main__':
    main()
