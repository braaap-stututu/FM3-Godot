"""FM3 track collision (Media\\Tracks\\<track>\\Ribbon_NN\\<track>_track_NN.col): read, and write from triangles.

Layout (big-endian; measured on FM3's own files 2026-12-17, the cell layout as FH1-ReImagined's tools/fm4_col.py
describes FM4's, which FM3 shares):

  file header (0x58 bytes)
    0x00 u32 nx, 0x04 u32 nz: the cell grid's size (ceil(extent / 100); not a constant: Sebring 14 x 12, CrownJewel
                       18 x 7: written as Sebring's, the game found no ground and the cars fell through, 2026-12-17)
    0x08 f32 x min, z min, x max, z max                (the triangles' bounds: the cell grid's origin)
    0x18 u32 0xc842, 0xc842                            (constant)
    0x20 f32 0.01, 0.01                                (constant)
    0x28 u32 file size, 0x2c u32 2 (version), 0x30 u32 0xABCD1234
    0x34 f32 100, 100  the cell size; 0x3c f32 8, 8  the margin each cell's box reaches past its square
    0x44 u32 0x2041, 0x2041 (constant); 0x4c u32 cells; 0x50 u32 0x54 (constant); 0x54 u32 the first cell's offset
  cell records (24 bytes each, from 0x58): number, cell index (iz x nx + ix, nx = ceil((x max - x min) / 100)),
    offset, size, 0, offset + size. Cells start at a 0x800 boundary and are padded to one.
  a cell (offsets from its start)
    0x00 u32 vertices, triangles, 0x40 (vertex offset), triangle offset; 0x10 u32 12, 12 (squares)
    0x18 f32 the box x0, z0, x1, z1 (the cell's 100 m square + 8 m margin); 0x28 f32 10, 10 (square size); 0x30 f32
    0.1, 0.1; 0x38 u32 the square table's offset; 0x3c 0
    vertices, 32 bytes: f32 x, y, z, u32 0, u32 normal (x: bits 0-10, z: bits 11-21, both signed / 1023; y: bits 22-31,
      signed / 511; up = 0x7fc00000: the mean of the faces at the vertex, vertices split at hard edges), 12 zero bytes
    triangles, 32 bytes: u32 flags (surface << 16; the surface is the entry's number in Media\\Physics\\surfaceTypes.xml:
      0 Asphalt, 2 Grass, 3 GuardRail, 4 ConcreteBarrier, 6 RumbleStrip, 9 Invisible, 23 Gravel, 24 Sand, 28 Concrete
      ...), u32 x3 the corners' vertex offsets, f32 x3 the face normal, u32 0
    squares: 12 x 12 u32 offsets (row = z), 0 = none; each list u16 count, u16 triangle numbers

Coordinates are the game's (x, height, z) = glTF (x, y, z) (FM3's .col and our FM3 scenes agree; checked on Sebring).

  python tools/fm3_col.py <in.col>                      summary
  python tools/fm3_col.py <in.col> --rebuild <out.col>  read and write again (the writer's check)
"""
import math
import struct
import sys

import numpy as np

SURFACES = ['Asphalt', 'Dirt', 'Grass', 'GuardRail', 'ConcreteBarrier', 'Asphault2', 'RumbleStrip', 'CarAluminum',
            'CarCarbonFiber', 'Invisible', 'Brick', 'RubberTire', 'RubberCone', 'Grasscrete', 'WireFence', 'Wood',
            'SafetyPlastic', 'CarPartAluminum', 'CarPartCarbonFiber', 'RubberTireSpringy', 'AsphaultNoPenalty',
            'Asphault2NoPenalty', 'HayBails', 'Gravel', 'Sand', 'SlowGrass', 'SlowAsphault', 'Quicksand', 'Concrete',
            'Concrete2', 'ConcreteNoPenalty', 'Concrete2NoPenalty', 'ConcreteSlow', 'Concrete2Slow', 'BrickNoPenalty',
            'BumpyAsphaltSlight', 'BumpyAsphaltModerate', 'BumpyAsphaltExtreme', 'BumpyConcreteSlight',
            'BumpyConcreteModerate', 'BumpyConcreteExtreme', 'CobblestoneBig', 'CobblestoneBig2', 'CobblestoneSmall',
            'CobblestoneSmall2', 'Shoulder', 'SpeedBump']
SURF = {n: i for i, n in enumerate(SURFACES)}
CELL, MARGIN, SQ, NSQ, ALIGN = 100.0, 8.0, 10.0, 12, 0x800


def unpack_normal(w):
    def sx(v, b):
        return v - (1 << b) if v >= (1 << (b - 1)) else v
    return (sx(w & 0x7ff, 11) / 1023.0, sx((w >> 22) & 0x3ff, 10) / 511.0, sx((w >> 11) & 0x7ff, 11) / 1023.0)


def pack_normal(n):
    x, y, z = n
    m = math.sqrt(x * x + y * y + z * z) or 1.0
    qx = max(-1023, min(1023, int(round(x / m * 1023))))
    qz = max(-1023, min(1023, int(round(z / m * 1023))))
    qy = max(-511, min(511, int(round(y / m * 511))))
    return ((qy & 0x3ff) << 22) | ((qz & 0x7ff) << 11) | (qx & 0x7ff)


def read(path):
    """{'bounds': (x0, z0, x1, z1), 'cells': [{'index', 'box', 'V' (n,3), 'VN' words, 'T' (m,3) vertex numbers,
    'flags', 'N' (m,3), 'squares': [list of triangle numbers or None] x 144}], 'raw': bytes}."""
    d = open(path, 'rb').read()
    if struct.unpack_from('>I', d, 0x30)[0] != 0xABCD1234:
        raise ValueError('not a track .col')
    bounds = struct.unpack_from('>4f', d, 8)
    n = struct.unpack_from('>I', d, 0x4c)[0]
    cells = []
    for i in range(n):
        k, ci, off, size, z, end = struct.unpack_from('>6I', d, 0x58 + 24 * i)
        c = d[off:off + size]
        nv, nt, hs, toff = struct.unpack_from('>4I', c, 0)
        gx, gz = struct.unpack_from('>2I', c, 0x10)
        box = struct.unpack_from('>4f', c, 0x18)
        goff = struct.unpack_from('>I', c, 0x38)[0]
        V = np.frombuffer(c, '>f4', nv * 8, hs).reshape(nv, 8)[:, :3].astype(np.float64)
        VN = np.frombuffer(c, '>u4', nv * 8, hs).reshape(nv, 8)[:, 4].astype(np.uint32)
        Tr = np.frombuffer(c, '>u4', nt * 8, toff).reshape(nt, 8)
        T = ((Tr[:, 1:4].astype(np.int64) - hs) // 32)
        N = np.frombuffer(c, '>f4', nt * 8, toff).reshape(nt, 8)[:, 4:7].astype(np.float64)
        sq = []
        for s in range(gx * gz):
            o = struct.unpack_from('>I', c, goff + 4 * s)[0]
            if o:
                cnt = struct.unpack_from('>H', c, o)[0]
                sq.append(list(struct.unpack_from('>%dH' % cnt, c, o + 2)))
            else:
                sq.append(None)
        cells.append({'index': ci, 'box': box, 'V': V, 'VN': VN, 'T': T, 'flags': Tr[:, 0].astype(np.uint32), 'N': N,
                      'squares': sq, 'grid': (gx, gz)})
    return {'bounds': bounds, 'cells': cells, 'raw': d}


def triangles(col):
    """All triangles of a read .col, de-duplicated across cells: (P (m,3,3), surface (m,))."""
    seen, P, S = set(), [], []
    for c in col['cells']:
        for t, f in zip(c['T'], c['flags']):
            p = c['V'][t]
            key = tuple(np.round(p, 3).ravel())
            if key in seen:
                continue
            seen.add(key)
            P.append(p)
            S.append((int(f) >> 16) & 0xff)
    return np.array(P), np.array(S, dtype=np.int64)


def _overlap(tri, bx0, bz0, bx1, bz1):
    """Triangle (3 x (x, z)) against an axis-aligned square, separating axes."""
    xs, zs = tri[:, 0], tri[:, 1]
    if xs.max() < bx0 or xs.min() > bx1 or zs.max() < bz0 or zs.min() > bz1:
        return False
    box = np.array([(bx0, bz0), (bx1, bz0), (bx1, bz1), (bx0, bz1)])
    for i in range(3):
        a, c = tri[i], tri[(i + 1) % 3]
        nrm = np.array([c[1] - a[1], a[0] - c[0]])
        tp, bp = tri @ nrm, box @ nrm
        if tp.max() < bp.min() or bp.max() < tp.min():
            return False
    return True


def _cell_bytes(box, P, S):
    """One cell from its triangles (P (m,3,3) game coordinates, S surfaces)."""
    nt = len(P)
    if nt > 65535:
        # (the squares' lists hold u16 triangle numbers: a cell (100 m + 8 m margin) holds at most 65,535; a whole
        # city's render mesh is denser than that, 2026-12-17: use the game's own collision, or thin the faces)
        raise ValueError('a collision cell at %s would hold %d triangles (at most 65,535)' % (tuple(round(x) for x in box), nt))
    FN = np.cross(P[:, 1] - P[:, 0], P[:, 2] - P[:, 0])
    L = np.linalg.norm(FN, axis=1, keepdims=True)
    FN = FN / np.maximum(L, 1e-12)
    # vertices: one per (position, smoothing group): a corner's normal is the mean of the faces at its position that
    # face within 45 degrees of its own (FM3: the mean of the faces at the vertex, split at hard edges)
    pos_key = {}
    faces_at = []
    exact = []
    corner_pos = np.zeros((nt, 3), dtype=np.int64)
    for i in range(nt):
        for j in range(3):
            k = tuple(np.round(P[i, j], 4))
            if k not in pos_key:
                pos_key[k] = len(faces_at)
                faces_at.append([])
                exact.append(tuple(float(x) for x in P[i, j]))  # (written exactly: the key only joins equal corners)
            corner_pos[i, j] = pos_key[k]
            faces_at[pos_key[k]].append(i)
    positions = exact
    verts, vindex = [], {}
    corner = np.zeros((nt, 3), dtype=np.int64)
    for i in range(nt):
        for j in range(3):
            pk = corner_pos[i, j]
            group = [f for f in faces_at[pk] if float(FN[f] @ FN[i]) > 0.707]
            n = FN[group].sum(0)
            word = pack_normal(n if np.linalg.norm(n) > 1e-9 else FN[i])
            key = (pk, word)
            if key not in vindex:
                vindex[key] = len(verts)
                verts.append((positions[pk], word))
            corner[i, j] = vindex[key]
    nv = len(verts)
    hs = 0x40
    toff = hs + 32 * nv
    goff = toff + 32 * nt
    lists_at = goff + 4 * NSQ * NSQ
    x0, z0 = box[0], box[1]
    sq_lists = [[] for _ in range(NSQ * NSQ)]
    P2 = P[:, :, [0, 2]]
    for i in range(nt):
        tri = P2[i]
        c0 = max(0, int((tri[:, 0].min() - x0) // SQ))
        c1 = min(NSQ - 1, int((tri[:, 0].max() - x0) // SQ))
        r0 = max(0, int((tri[:, 1].min() - z0) // SQ))
        r1 = min(NSQ - 1, int((tri[:, 1].max() - z0) // SQ))
        for r in range(r0, r1 + 1):
            for cc in range(c0, c1 + 1):
                bx, bz = x0 + cc * SQ, z0 + r * SQ
                if _overlap(tri, bx, bz, bx + SQ, bz + SQ):
                    sq_lists[r * NSQ + cc].append(i)
    out = bytearray(lists_at)
    struct.pack_into('>4I2I4f4f2I', out, 0, nv, nt, hs, toff, NSQ, NSQ, *box, SQ, SQ, 1 / SQ, 1 / SQ, goff, 0)
    for i, (p, w) in enumerate(verts):
        struct.pack_into('>3fII', out, hs + 32 * i, p[0], p[1], p[2], 0, w)
    for i in range(nt):
        struct.pack_into('>4I3fI', out, toff + 32 * i, (int(S[i]) & 0xff) << 16,
                         *[hs + 32 * int(v) for v in corner[i]], *FN[i], 0)
    for s, lst in enumerate(sq_lists):
        if lst:
            struct.pack_into('>I', out, goff + 4 * s, len(out))
            out += struct.pack('>H%dH' % len(lst), len(lst), *lst)
    out += bytes(-len(out) % ALIGN)
    return bytes(out)


def write(path, P, S, extent=None):
    """A .col from triangles P (m,3,3) in game coordinates (x, height, z) and their surfaces S (m,). extent (x0, z0, x1,
    z1): the grid's bounds reach at least this far (an import in another track's place: the game looks up the old
    track's objects, its crowd and props, in the grid; outside it the lookup reads past its tables and crashes, 2026-12-17
    Sega GT Online's oval in CrownJewel's place)."""
    P = np.asarray(P, dtype=np.float64)
    S = np.asarray(S, dtype=np.int64)
    area = 0.5 * np.linalg.norm(np.cross(P[:, 1] - P[:, 0], P[:, 2] - P[:, 0]), axis=1)
    keep = area > 1e-4
    P, S = P[keep], S[keep]
    x0, z0 = P[:, :, 0].min(), P[:, :, 2].min()
    x1, z1 = P[:, :, 0].max(), P[:, :, 2].max()
    if extent is not None:
        x0, z0, x1, z1 = min(x0, extent[0]), min(z0, extent[1]), max(x1, extent[2]), max(z1, extent[3])
    nx, nz = max(1, math.ceil((x1 - x0) / CELL)), max(1, math.ceil((z1 - z0) / CELL))
    # triangles into the cells whose box (square + margin) they overlap: candidates by bounding box, then exact
    tmin = P[:, :, [0, 2]].min(1)
    tmax = P[:, :, [0, 2]].max(1)
    cand = {}
    ix0 = np.floor((tmin[:, 0] - MARGIN - x0) / CELL).astype(int).clip(0, nx - 1)
    ix1 = np.floor((tmax[:, 0] + MARGIN - x0) / CELL).astype(int).clip(0, nx - 1)
    iz0 = np.floor((tmin[:, 1] - MARGIN - z0) / CELL).astype(int).clip(0, nz - 1)
    iz1 = np.floor((tmax[:, 1] + MARGIN - z0) / CELL).astype(int).clip(0, nz - 1)
    for i in range(len(P)):
        for iz in range(iz0[i], iz1[i] + 1):
            for ix in range(ix0[i], ix1[i] + 1):
                cand.setdefault(iz * nx + ix, []).append(i)
    cells = []
    for ci in sorted(cand):
        iz, ix = divmod(ci, nx)
        box = (x0 + ix * CELL - MARGIN, z0 + iz * CELL - MARGIN, x0 + (ix + 1) * CELL + MARGIN, z0 + (iz + 1) * CELL + MARGIN)
        sel = [i for i in cand[ci] if _overlap(P[i][:, [0, 2]], *box)]
        if sel:
            cells.append((ci, _cell_bytes(box, P[sel], S[sel])))
    n = len(cells)
    start = (0x58 + 24 * n + ALIGN - 1) // ALIGN * ALIGN
    head = bytearray(start)
    out = bytearray()
    recs = []
    for k, (ci, b) in enumerate(cells):
        off = start + len(out)
        recs.append((k, ci, off, len(b), 0, off + len(b)))
        out += b
    size = start + len(out)
    struct.pack_into('>2I4f2I2f2I', head, 0, nx, nz, x0, z0, x1, z1, 0xc842, 0xc842, 0.01, 0.01, size, 2)
    struct.pack_into('>I2f2f2I3I', head, 0x30, 0xABCD1234, CELL, CELL, MARGIN, MARGIN, 0x2041, 0x2041, n, 0x54, start)
    for i, r in enumerate(recs):
        struct.pack_into('>6I', head, 0x58 + 24 * i, *r)
    open(path, 'wb').write(bytes(head) + bytes(out))
    return {'cells': n, 'triangles': int(len(P)), 'bytes': size, 'grid': (nx, nz)}


def summary(col):
    nt = sum(len(c['T']) for c in col['cells'])
    surf = {}
    for c in col['cells']:
        for f in c['flags']:
            s = (int(f) >> 16) & 0xff
            surf[s] = surf.get(s, 0) + 1
    print('bounds %.1f %.1f .. %.1f %.1f, %d cells, %d triangles (with repeats across cells)' % (
        *col['bounds'], len(col['cells']), nt))
    for s, k in sorted(surf.items(), key=lambda x: -x[1]):
        print('  %3d %-22s %d' % (s, SURFACES[s] if s < len(SURFACES) else '?', k))


if __name__ == '__main__':
    col = read(sys.argv[1])
    summary(col)
    if len(sys.argv) > 3 and sys.argv[2] == '--rebuild':
        P, S = triangles(col)
        print(write(sys.argv[3], P, S))
        new = read(sys.argv[3])
        old_cells = {c['index']: c for c in col['cells']}
        same_n = sum(1 for c in new['cells'] if c['index'] in old_cells and len(c['T']) == len(old_cells[c['index']]['T']))
        print('rebuilt: %d cells (old %d), %d with the same triangle count; bounds %s vs %s' % (
            len(new['cells']), len(col['cells']), same_n, tuple(round(x, 2) for x in new['bounds']),
            tuple(round(x, 2) for x in col['bounds'])))
        # squares: the same triangle sets (as rounded positions) per cell / square
        diff = tot = 0
        for c in new['cells']:
            o = old_cells.get(c['index'])
            if o is None:
                continue
            for s in range(NSQ * NSQ):
                a = {tuple(np.round(c['V'][c['T'][t]], 2).ravel()) for t in (c['squares'][s] or [])}
                b = {tuple(np.round(o['V'][o['T'][t]], 2).ravel()) for t in (o['squares'][s] or [])}
                tot += 1
                diff += a != b
        print('squares with a different triangle set: %d of %d' % (diff, tot))
        nv_old = sum(len(c['V']) for c in col['cells'])
        nv_new = sum(len(c['V']) for c in new['cells'])
        print('vertices %d (old %d)' % (nv_new, nv_old))
