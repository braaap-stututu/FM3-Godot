"""pgr4_car.py: a PGR4 car (.pak_hrd) -> glTF for our Godot viewer: out/imports/cars/pgr4_<car>.gltf (+ .bin, _tex/).

    python tools/pgr4_car.py [--car Mazda_MX5] [--cars <disc>\\Game\\Cars] [--out out/cars] [--lod 0|1]

The .pak_hrd holds SCNE (uncompressed) and MISC (wheels: x, y, z, radius each, then matrices). SCNE = a header
(materials, vertex declarations, draw nodes), one texture set item (pgr4_tex) and the mesh items (pgr4_scne):
  - materials: from 0x50, 42-byte records: u16 a, u16 0x96, u16 tex0, 0, u16 tex1, 0, u16 tex2, 0, u16 shader, 0,
    4 x ARGB colour, ...; tex = slot of the texture set (0 = none). Diffuse = tex0, else tex2 (tex0/tex2 pairs are
    clean / damaged lamps).
  - draw nodes, one per mesh item in item order: f32 bbox[6], u8 1, u16 2, u16 4, u32 N, N range records
    (u32 n, n x (u32 index start, u16 index count), 14 bytes): range k of LOD l = pair l; then u32 1, u32 N and
    N 20-byte material entries (u32 0, u16 0, u16 material, ...; an entry whose next word is 1 has 16 more bytes).
  - positions: s16 x scale; the scale is per car (the whole-car box of the header / the raw extent: 6.6e-5..7.2e-5).
glTF: car space, metres, y up, front at -z like out/cars (x negated: PGR4 is left-handed)."""
import argparse
import os
import struct
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import pgr3_pak  # noqa: E402
import pgr4_tex  # noqa: E402
from fm2_gltf import Gltf, vertex_normals  # noqa: E402
from pgr4_scne import decode, items, strip_to_list  # noqa: E402

DISC = r'G:\racing games\PGR4\PGR4\game\Game\Cars'
FRAME = os.path.dirname(HERE)


def bboxes(meta, lo=0):
    """[(offset, bbox)] of the f32 bbox[6] records of the header (found by shape)."""
    out = []
    o = lo
    while o < len(meta) - 24:
        f = struct.unpack_from('>6f', meta, o)
        if all(1e-3 < abs(x) < 8 or x == 0 for x in f) and all(f[i] <= f[i + 3] for i in range(3)) and \
                sum(x != 0 for x in f) >= 4:
            out.append((o, f))
            o += 24
        else:
            o += 1
    return out


def draw_nodes(meta, nmat):
    """[(bbox, [(lod0 (start, count), lod1 (start, count) or None)], [material])] in item order."""
    out = []
    for a, bb in bboxes(meta, 0x50):
        p = a + 24
        if p + 9 > len(meta) or meta[p] != 1:
            continue
        cls, ver, N = struct.unpack_from('>HHI', meta, p + 1)
        if cls != 2 or ver != 4 or not 0 < N < 64:
            continue
        q = p + 9
        try:
            ranges = []
            for i in range(N):
                n, = struct.unpack_from('>I', meta, q)
                if not 0 < n <= 4:
                    raise ValueError
                pr = [struct.unpack_from('>IH', meta, q + 4 + 6 * k) for k in range(n)]
                ranges.append((pr[0], pr[1] if n > 1 else None))
                q += 4 + 6 * n + 14
            one, M = struct.unpack_from('>II', meta, q)
            q += 8
            if M != N:
                raise ValueError
            mats = []
            for k in range(M):
                m, = struct.unpack_from('>H', meta, q + 6)
                flag, = struct.unpack_from('>H', meta, q + 10)
                mats.append(m if m < nmat else 0)
                q += 20 + (16 if flag == 1 else 0)
        except (ValueError, struct.error):
            continue
        out.append((bb, ranges, mats))
    return out


def materials(meta, n):
    out = []
    for i in range(n):
        o = 0x50 + 42 * i
        a, k, t0, _, t1, _, t2, _, sh, _ = struct.unpack_from('>10H', meta, o)
        c = meta[o + 20:o + 24]
        out.append({'tex': [t0, t1, t2], 'shader': sh, 'argb': c.hex()})
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--cars', default=DISC)
    ap.add_argument('--car', default='Mazda_MX5')
    ap.add_argument('--out', default=os.path.join(FRAME, 'out', 'imports', 'cars'))
    ap.add_argument('--lod', type=int, default=0)
    a = ap.parse_args()
    ch, _, _ = pgr3_pak.chunks(os.path.join(a.cars, a.car + '.pak_hrd'))
    d = ch['SCNE']
    nmat, = struct.unpack_from('>I', d, 4)
    its = items(d)
    first = min(it['at'] for it in its)
    meta = d[:d.find(b'\x00\x08\x00\x05', 0x50)]
    mats = materials(meta, nmat)
    nodes = draw_nodes(meta, nmat)
    # scale: the whole-car box (the largest box symmetric in x) over the raw extent
    raw = np.concatenate([decode(it)['pos'] for it in its])
    boxes = [bb for o, bb in bboxes(meta, 0x50) if abs(bb[0] + bb[3]) < 1e-3 and bb[3] > 0.3]
    car = max(boxes, key=lambda b: (b[3] - b[0]) * (b[4] - b[1]) * (b[5] - b[2]))
    ext = raw.max(0) - raw.min(0)
    sc = np.array([(car[3] - car[0]) / ext[0], (car[4] - car[1]) / ext[1], (car[5] - car[2]) / ext[2]])
    scale = float(np.median(sc))
    print('%s: %d items, %d draw nodes, %d materials; scale %.5e (axes %s)' % (
        a.car, len(its), len(nodes), nmat, scale, np.round(sc / scale, 4)))

    name = 'pgr4_' + a.car.lower()
    os.makedirs(a.out, exist_ok=True)
    texdir = os.path.join(a.out, name + '_tex')
    os.makedirs(texdir, exist_ok=True)
    g = Gltf()
    g.j['asset']['generator'] = 'frame-ir pgr4_car'
    slots = []
    for p, ts in pgr4_tex.texsets(d, 0, first):
        slots = ts
        break
    texidx = {}
    for i, t in enumerate(slots):
        img = pgr4_tex.image(t)
        if img is None:
            continue
        fn = 't%02d.png' % i
        pgr4_tex.save_png(img, os.path.join(texdir, fn))
        texidx[i] = (g.image(i, name + '_tex/' + fn), bool((img[:, :, 3] < 250).any()))
    gm = {}

    def gmat(mi):
        if mi not in gm:
            m = mats[mi]
            t = m['tex'][0] or m['tex'][2]
            c = bytes.fromhex(m['argb'])
            if t in texidx:
                ti, alpha = texidx[t]
                gm[mi] = g.material('pgr4_m%02d_t%02d' % (mi, t), texture=ti, alpha='BLEND' if alpha else None,
                                    double=True, extras={'pgr4': m})
            else:
                gm[mi] = g.material('pgr4_m%02d' % mi, (c[1] / 255, c[2] / 255, c[3] / 255, 1), double=True,
                                    extras={'pgr4': m})
        return gm[mi]

    ntri = 0
    flip = np.array([-1.0, 1, 1])
    lo = np.full(3, 1e9)
    hi = -lo
    for i, it in enumerate(its):
        v = decode(it)
        P = v['pos'] * scale * flip
        N = v['nrm'] * flip if 'nrm' in v else None
        UV = v["uv0"] / 320.0 if 'uv0' in v else None
        prims = []
        # (the node of an item: the one whose box is the item's; 71 nodes for 73 items on the MX-5)
        node = None
        for nd in nodes:
            if np.abs(np.r_[v['pos'].min(0), v['pos'].max(0)] * scale - np.array(nd[0])).max() < 0.01:
                node = nd
                break
        if node is None:
            T = strip_to_list(it['ib'])
            groups = [(T, 0)]
        else:
            groups = []
            for (r0, r1), mi in zip(node[1], node[2]):
                r = r0 if a.lod == 0 or r1 is None else r1
                T = strip_to_list(it['ib'], r[0], r[1])
                groups.append((T, mi))
        for T, mi in groups:
            if not len(T):
                continue
            T = T[:, [0, 2, 1]]  # (x negated)
            if N is not None:
                fn = np.cross(P[T[:, 1]] - P[T[:, 0]], P[T[:, 2]] - P[T[:, 0]])
                vn = N[T[:, 0]] + N[T[:, 1]] + N[T[:, 2]]
                bad = (fn * vn).sum(1) < 0
                T[bad] = T[bad][:, [0, 2, 1]]
            prims.append((P, N if N is not None else vertex_normals(P, T), UV, T, gmat(mi)))
            ntri += len(T)
        if prims:
            g.mesh('item%02d' % i, prims)
            lo = np.minimum(lo, P.min(0))
            hi = np.maximum(hi, P.max(0))
    out = os.path.join(a.out, name + '.gltf')
    g.save(out)
    print('wrote %s: %d triangles (LOD %d), %d materials, %d textures; bounds %s .. %s' % (
        out, ntri, a.lod, len(gm), len(texidx), lo.round(3), hi.round(3)))


if __name__ == '__main__':
    main()
