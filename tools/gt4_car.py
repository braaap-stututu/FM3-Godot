"""GT4 car (car/packN/pkNNNN in GT4.VOL) -> glTF (out/imports/cars/gt4_<name>.gltf).

The pack's CAR4 block (PDI deflate, in the clear) holds MDLS model sets: the first is the body with
its LODs. The body's draw program (after the shape table) selects LODs with opcode 2B n and draws a
shape with 04 s; LOD 0 = the shapes drawn between 2B 00 and 2B 01. Positions are int16 x the shape's
scale (metres). Exported in car space: y up, front towards -z, as GT4's own (no mirror: logos read right).
Usage: python gt4_car.py <vol path car/pack1/pk0100> <name> [--tex N]
"""
import argparse
import os
import struct

import numpy as np

import fm2_gltf
import gt4_mdls
import gt4_tex
import gt4_unpack
import gt4_vif
import gt4_vol

HERE = os.path.dirname(os.path.abspath(__file__))
RAM_BASE = 0x600000
ROT = np.array([1.0, 1.0, 1.0])  # GT4 car space is glTF's (y up, front -z): the SUZUKI wing text reads right unmirrored


def lod0(c, mdls, n, base=None):
    """Shape indices of LOD 0 from the MDLS's first draw program; None if not found."""
    w = struct.unpack_from('<20I', c, mdls)
    table = (w[15] - base) if base is not None else mdls + w[15]
    prog = table + 4 * n
    p = c[prog:prog + 0x4000]
    a = p.find(b'\x2b\x00')
    b = p.find(b'\x2b\x01', a + 2)
    if a < 0 or b < 0:
        return None
    nxt = [p[i + 1] for i in range(b, b + 0x200) if p[i] == 0x04 and p[i + 1] >= 16][:1]
    lim = nxt[0] if nxt else n
    seg = p[a:b]
    out = []
    i = 0
    while i < len(seg) - 1:
        if seg[i] == 0x04 and 16 <= seg[i + 1] < lim:
            out.append(seg[i + 1])
            i += 2
            continue
        i += 1
    return sorted(set(out))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('pack', help='VOL path car/packN/pkNNNN, or a RAM dump (ram_<t>.bin) with --addr')
    ap.add_argument('name')
    ap.add_argument('--addr', type=lambda x: int(x, 0), help='EE address of the CAR4 in the RAM dump')
    ap.add_argument('--all', action='store_true', help='every shape, not LOD 0 only')
    ap.add_argument('--lift', type=float, default=0.33,
                    help='metres the origin goes up from the ground (FM3 cars: median 0.33, wheel centre)')
    a = ap.parse_args()
    if a.addr:
        car = open(a.pack, 'rb').read()
        base = RAM_BASE
        w = struct.unpack_from('<16I', car, a.addr - base)
        mdls = w[6] - base
    else:
        v = gt4_vol.Vol()
        r = v.raw('/' + a.pack.lstrip('/'))
        car = next(u for o, u in gt4_unpack.blocks(r) if u is not None and u[:4] == b'CAR4')
        base = None
        w = struct.unpack_from('<16I', car, 0)
        mdls = w[6]
    sh = gt4_mdls.shapes(car, mdls, base)
    keep = None if a.all else lod0(car, mdls, len(sh), base)
    print('shapes', len(sh), 'LOD 0:', keep)
    out = os.path.join(HERE, '..', 'out', 'imports', 'cars')
    texdir = os.path.join(out, 'gt4_%s_tex' % a.name)
    info = gt4_tex.export_set(car, mdls, base, texdir)
    g = fm2_gltf.Gltf()
    groups = {}
    for s in sh:
        if keep is not None and s.index not in keep:
            continue
        for u, tex in s.units:
            gr = groups.setdefault(tex & 0xFF, [[], [], [], [], 0])
            p = gt4_mdls.unit_positions(u, s.scale if s.scale else 1.0) * ROT - (0, a.lift, 0)
            gr[0].append(p)
            gr[1].append(u.uv if u.uv is not None else np.zeros((u.n, 2)))
            gr[2].append((u.col[:, :4] / 128.0).clip(0, 1) if u.col is not None and not u.col_signed
                         else np.ones((u.n, 4)))
            gr[3].append(gt4_vif.triangles(u, gr[4]))
            gr[4] += u.n
    prims = []
    allP = []
    for tex, (Ps, UVs, Cs, Ts, n) in sorted(groups.items()):
        ti = info.get(tex - 1)  # unit texture n = Tex1 entry n - 1 (0: none)
        if ti:
            m = g.material('t%02d' % tex, texture=g.image(tex, 'gt4_%s_tex/%s' % (a.name, ti['file'])),
                           alpha='MASK' if ti['alpha'] else None, double=True)
        else:
            m = g.material('t%02d' % tex, colour=(0.6, 0.6, 0.6, 1), double=True)
        P = np.concatenate(Ps)
        T = np.concatenate(Ts)
        prims.append((P, fm2_gltf.vertex_normals(P, T), np.concatenate(UVs), T, m))
        allP.append(P)
    g.mesh('gt4_%s' % a.name, prims)
    path = os.path.join(out, 'gt4_%s.gltf' % a.name)
    g.save(path)
    P = np.concatenate(allP)
    print('%d primitives, %d vertices, %d triangles; bounds %s .. %s' % (
        len(prims), len(P), sum(len(p[3]) for p in prims), np.round(P.min(0), 3), np.round(P.max(0), 3)))
    print(path)


if __name__ == '__main__':
    main()
