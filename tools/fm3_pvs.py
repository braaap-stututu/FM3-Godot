"""fm3_pvs.py: FM3 track placement/visibility files (Media/Tracks/<track>/Ribbon_NN/<track>_NN.pvs), magic FPVS v24.

Worked out on Ladera (CrownJewel) with FM4's v27 reader (FH1-ReImagined tools/fm4_pvs.py) as the guide. Big-endian.
  header: 'FPVS', u32 version (24), u32 ?, u16 ribbon (layout number), u16 ?, then u32 cell count and cells
          (2026-12-05, FM4's layout without its second header word): u32 n + u16[n] instances, u32 n + u16[n] models
          (those of its instances), u32 n + u32[n] texture-table indices, u32 n + u8[n] texture flags. The cells are
          visibility sets along the layout (CrownJewel Ribbon_02: 58 cells, 379..966 of 3,681 instances each, in lap
          order); how the game picks the camera's cell is not decoded (not in this file's known part),
  texture table (found by its record-0 pattern): u32 count, records of 28 bytes:
          u32 texture file id (_0x<id>.bix), u32 index (sequential), f32 scale x, scale y, offset x, offset y (an atlas
          rectangle; 1, 1, 0, 0 for a whole texture), u32 flags
  shader names: u32 count, strings (u32 length + 'shaders\\track\\...')
  instances: u32 count, records of 56 bytes:
          u16 model, u32 flags, u32 lightmap (texture table index), u32, f32 ModelData.x (data_x), u16,
          u16[3] LOD distances (half),
          f32[3] position, u16[9] rotation 3x3 (half floats, row-major)
  models: u32 count, records: u32 n + u32[n] texture table indices, u32 m + u32[m] shader indices, f32[16] matrix,
          f32[4] extent. Model i is the track's <prefix>out.<i:05d>.rmb.bin.
"""
import struct

import numpy as np


def _half(u16s):
    return np.frombuffer(struct.pack('>%dH' % len(u16s), *u16s), dtype='>f2').astype(np.float64)


def parse(data):
    b = data
    if b[:4] != b'FPVS':
        raise ValueError('not an FPVS file')
    ver = struct.unpack_from('>I', b, 4)[0]
    # (FM4, 2026-12-16: version 27 has one header word more, the ribbon at 16 and the cell count at 20; its instance
    # records are 68 bytes (three f32 more after data_x). FM3's version 24 is read as before.)
    fm4 = ver >= 27
    inst_size = 68 if fm4 else 56
    out = {'version': ver, 'ribbon': struct.unpack_from('>H', b, 16 if fm4 else 12)[0], 'inst_size': inst_size}
    cells = []
    try:
        o = 24 if fm4 else 20
        for _ in range(struct.unpack_from('>I', b, o - 4)[0]):
            c = {}
            for key, f, w in (('instances', 'H', 2), ('models', 'H', 2), ('textures', 'I', 4), ('texture_flags', 'B', 1)):
                k = struct.unpack_from('>I', b, o)[0]
                c[key] = list(struct.unpack_from('>%d%s' % (k, f), b, o + 4))
                o += 4 + w * k
            cells.append(c)
    except struct.error:
        cells = []
    out['cells'] = cells
    # texture table: record 0 = (id, 0, 1.0, 1.0, 0, 0, flag), record 1 index 1, ...
    tex_at = None
    one = struct.pack('>ff', 1.0, 1.0)
    p = b.find(one)
    while p >= 0:
        q = p - 8
        if q >= 4 and struct.unpack_from('>I', b, q + 4)[0] == 0 and struct.unpack_from('>I', b, q + 28 + 4)[0] == 1 \
                and struct.unpack_from('>I', b, q + 56 + 4)[0] == 2:
            tex_at = q
            break
        p = b.find(one, p + 1)
    if tex_at is None:
        # (a scene with only one or two textures, e.g. the menus' UIWhite: the count before the table says so)
        p = b.find(one)
        while p >= 0:
            q = p - 8
            if q >= 8 and struct.unpack_from('>I', b, q + 4)[0] == 0 and 1 <= struct.unpack_from('>I', b, q - 4)[0] <= 2                     and (struct.unpack_from('>I', b, q - 4)[0] == 1 or struct.unpack_from('>I', b, q + 28 + 4)[0] == 1):
                tex_at = q
                break
            p = b.find(one, p + 1)
    if tex_at is None:
        raise ValueError('texture table not found')
    n = struct.unpack_from('>I', b, tex_at - 4)[0]
    tex = []
    for i in range(n):
        tid, idx, sx, sy, ox, oy, flags = struct.unpack_from('>II4fI', b, tex_at + 28 * i)
        tex.append({'id': tid, 'rect': (sx, sy, ox, oy), 'flags': flags})
    out['textures'] = tex
    o = tex_at + 28 * n
    ns = struct.unpack_from('>I', b, o)[0]
    o += 4
    shaders = []
    for _ in range(ns):
        L = struct.unpack_from('>I', b, o)[0]
        shaders.append(b[o + 4:o + 4 + L].decode('latin-1'))
        o += 4 + L
    out['shaders'] = shaders
    ni = struct.unpack_from('>I', b, o)[0]
    o += 4
    inst = []
    for i in range(ni):
        r = b[o + inst_size * i:o + inst_size * (i + 1)]
        k = 12 if fm4 else 0  # (FM4: f32 x4 instead of one f32 at 14)
        model, flags, lm, u1, u2 = struct.unpack_from('>HIIII', r, 0)
        lod = _half(struct.unpack_from('>3H', r, 20 + k))
        pos = struct.unpack_from('>3f', r, 26 + k)
        rot = _half(struct.unpack_from('>9H', r, 38 + k)).reshape(3, 3)
        # (u2 as a float: the instance's ModelData.x, e.g. diff_clr_spec_2's palette column 0..31: Sebring's EZ-up
        # tents 2..27 each, 2026-11-30; the flags' bits 9-13, taken for it before, are 4 or 5 on nearly all of them)
        data_x = struct.unpack_from('>f', r, 14)[0]
        inst.append({'model': model, 'flags': flags, 'lightmap': lm, 'lod': lod.tolist(), 'pos': pos, 'rot': rot,
                     'data_x': data_x})
    out['instances'] = inst
    o += inst_size * ni
    nm = struct.unpack_from('>I', b, o)[0]
    o += 4
    models = []
    for _ in range(nm):
        nt = struct.unpack_from('>I', b, o)[0]
        t = list(struct.unpack_from('>%dI' % nt, b, o + 4))
        o += 4 + 4 * nt
        nsh = struct.unpack_from('>I', b, o)[0]
        s = list(struct.unpack_from('>%dI' % nsh, b, o + 4))
        o += 4 + 4 * nsh
        M = np.array(struct.unpack_from('>16f', b, o)).reshape(4, 4)
        o += 64
        ext = struct.unpack_from('>4f', b, o)
        o += 16
        models.append({'textures': t, 'shaders': s, 'matrix': M, 'extent': ext})
    out['models'] = models
    out['end'] = o
    return out


def fm4_movables_at(b, pv):
    """FM4 (.pvs v27, 2026-12-16): (offset, count) of the movable instance list (68-byte records). After the model
    table: three vec u16 (FH1's "always", "models_a", "models_b"; TopGear: [ffff, 05d0, 05d1], [ffff, 0f, 10], [0f, 10]),
    then u32 count + records. FM3's walk (one instance record, one model record) does not apply."""
    o = pv['end']
    for _ in range(3):
        o += 4 + 2 * struct.unpack_from('>I', b, o)[0]
    return o + 4, struct.unpack_from('>I', b, o)[0]


def union_cell(data):
    """(cell bytes, cell-list bytes) of one cell holding every instance of every cell (models, texture indices and flags
    merged; each instance's list value the largest it has in any cell)."""
    pv = parse(data)
    cells = pv['cells']
    inst = {}
    models, texs = set(), {}
    b = data
    tot = sum(len(c['instances']) for c in cells)
    lists_at = len(b) - (4 * len(cells) + 2 * tot)
    o = lists_at
    for c in cells:
        n = struct.unpack_from('>I', b, o)[0]
        vals = struct.unpack_from('>%dH' % n, b, o + 4)
        o += 4 + 2 * n
        for i_, v in zip(c['instances'], vals):
            inst[i_] = max(inst.get(i_, 0), v)
        models.update(c['models'])
        for t_, f_ in zip(c['textures'], c['texture_flags']):
            texs[t_] = max(texs.get(t_, 0), f_)
    ii = sorted(inst)
    mm = sorted(models)
    tt = sorted(texs)
    cell = (struct.pack('>I', len(ii)) + struct.pack('>%dH' % len(ii), *ii) + struct.pack('>I', len(mm)) +
            struct.pack('>%dH' % len(mm), *mm) + struct.pack('>I', len(tt)) + struct.pack('>%dI' % len(tt), *tt) +
            struct.pack('>I', len(tt)) + bytes(texs[t_] for t_ in tt))
    lst = struct.pack('>I', len(ii)) + struct.pack('>%dH' % len(ii), *(inst[i_] for i_ in ii))
    return cell, lst


def extend_cells(data, n_cells, union=True):
    """A v24 .pvs with at least n_cells visibility cells: the last cell copied on, in both of the file's cell sections
    (the cells after the header, and the per-cell lists at the end: u32 count, then per cell u32 n + n x u16, after the
    name prefix, two bytes and an empty name vector). (2026-12-17, IMPORT-INGAME.md: the game indexes the cells by lap
    section of the AI line, about one per 25 waypoints; an import's longer line read past the replaced layout's cells
    and hung loading.)"""
    b = data
    pv = parse(b)
    cells = pv['cells']
    n0 = len(cells)
    if n_cells <= n0:
        return bytes(b)
    o = 20
    starts = []
    for c in cells:
        starts.append(o)
        o += 4 + 2 * len(c['instances']) + 4 + 2 * len(c['models']) + 4 + 4 * len(c['textures']) + 4 + len(c['texture_flags'])
    cells_end = o
    last_cell = b[starts[-1]:cells_end]
    # the cell lists: the count n0 right before them; find it from the end (the lists' size is known)
    tot = sum(len(c['instances']) for c in cells)
    lists_bytes = 4 * n0 + 2 * tot
    cnt_at = len(b) - lists_bytes - 4
    if struct.unpack_from('>I', b, cnt_at)[0] != n0:
        raise ValueError('cell lists not where expected')
    last_list = b[len(b) - (4 + 2 * len(cells[-1]['instances'])):]
    if union:
        # (2026-12-17) the added cells hold every instance (all cells merged), not a copy of the last: with copies of
        # CrownJewel's last section the AI cars crawled at Top Gear's and Hockenheim's own places (the game seems to judge
        # a car's surroundings by its cell; centred on CrownJewel's area they raced)
        last_cell, last_list = union_cell(b)
    extra = n_cells - n0
    out = bytearray(b[:16]) + struct.pack('>I', n_cells) + b[20:cells_end] + last_cell * extra
    out += b[cells_end:cnt_at] + struct.pack('>I', n_cells) + b[cnt_at + 4:] + last_list * extra
    return bytes(out)
