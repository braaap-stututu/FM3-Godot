"""pgr3_scne.py: PGR3's scene chunk (SCNE, in <city>_<weather>.pak and inline in a car's .pak_hrd), read as the game reads it.

The whole chunk is a serialized object graph. The reader below follows the game's code (recompiled PPC in
PGR3ReGPU\\out\\ppc; every function named here is a `sub_` there). It parses London_sunny's SCNE (10,446,120 bytes)
to the exact end and the Joss Supercar's to its inline mesh list (PGR3-IMPORT.md, "SCNE").

Values are big-endian, unaligned. The reader keeps a version stack: the chunk's version word (London 5, cars 0), then
each object's version while it is read; some fields exist only above a version (`r.ver`).

sub_82285EC8 (scene):
  header (sub_822427A8):
    tables     u32 N, N x (u32 n; n > 0: decl = u32 m, m x (u16 type, u16 usage, u16 index); u32 count; count records
               of the decl's types, sizes TSZ) -- generic typed tables (sub_82242158 / sub_82237D50). Table 1 of a city
               = its materials (3,670 in London: u16 shader, 3 texture refs, ...), the car's table 0 = its materials.
               A texture ref (type 6) = (u16 slot in the set, u16 texture-set resource; 0 = the car's own set).
               A table ref (type 21) = (u32 table, u32 record).
    models     u32 n, n x object ref (class 1 / 2, sub_82205A80): parts = n x (ranges [(u32 index start, u16 count)],
               u16, u16, u16, [v > 0] u32), then material lists = n x (n x (u32 table, u32 record, u32, u32, [v > 1]
               u32), u32 mesh) -- list 0 = the parts' materials, its trailing u32 = the mesh (resource or inline index).
    l16        u32 n, n x sub_82204420
    l44        [v > 2] u32 n, n x sub_8223D6F8
    tables2    as tables (sub_82242348): London: the 66-byte matrix records, the lightmap atlas records, ...
    vdecls     u32 n, n x (u32 m, m x 10-byte D3D vertex elements) (sub_8222F9E0)
  graph (sub_822437F8, recursive): node = u16 a, u16 b, u16 c (case = c | b << 3, the 0x20 bit from a), bbox f32[6], then
    case 0: children | 1: object ref + children | 3: u32 + children | 9: object ref | 11: u32
    case 10: template instance (sub_82242DD0: u32, u16 model, u32 n x sub_82204420, f32 4x4 row-vector matrix,
             [v > 1] u32 x2) | 2: instance + children;  children = u32 n, n nodes.
  then u32 N inline mesh objects (sub_82231608; cars only).
Object ref (sub_8223A370) = u8 present, u16 class, u16 version; the class's reader is slot 5 of the vtable the factory
(sub_82158980) registers for it (sub_8222D790): 1 = model (sub_82205A80), 2 = model + u16 + u8 x2 (sub_82206058),
17 = draw item (sub_8224CF30).
Draw item (class 17): u32 index start, u16 count, u16 type, u16, u16, [v > 0] u32; material = (u32 table,
u32 record, u32, u32, [v > 1] u32); second (u32 table, u32 record, ...) (London: always table 3 / 2); u32 n, n x u16
resources: the mesh first, then the texture sets this draw streams (= its material's sets: checked, 1,919 of 2,020).
The draw covers strip indices [start, start + count) of the mesh (they tile each index buffer exactly)."""
import re
import struct

import numpy as np

# element type -> bytes (sub_82237D50's switch)
TSZ = {0: 2, 1: 4, 2: 2, 3: 4, 4: 4, 5: 4, 6: 4, 7: 8, 8: 8, 9: 12, 10: 16, 14: 4, 15: 4, 17: 8, 21: 8, 22: 4, 23: 4,
       24: 4}


class Reader:
    def __init__(self, d, p=0, version=5, game='pgr3'):
        self.d, self.p, self.vs, self.game = d, p, [version], game

    @property
    def ver(self):
        return self.vs[-1]

    def u8(self):
        self.p += 1
        return self.d[self.p - 1]

    def u16(self):
        self.p += 2
        return struct.unpack_from('>H', self.d, self.p - 2)[0]

    def u32(self):
        self.p += 4
        return struct.unpack_from('>I', self.d, self.p - 4)[0]

    def raw(self, n):
        self.p += n
        return self.d[self.p - n:self.p]


def _tables(r):
    out = []
    for _ in range(r.u32()):
        if r.u32() == 0:
            out.append(None)
            continue
        decl = [(r.u16(), r.u16(), r.u16()) for _ in range(r.u32())]
        size = sum(TSZ.get(t, 0) for t, u, i in decl)
        out.append({'decl': decl, 'size': size, 'recs': [r.raw(size) for _ in range(r.u32())]})
    return out


def _matref(r):  # sub_82201850
    a = (r.u32(), r.u32(), r.u32(), r.u32())
    return a + ((r.u32(),) if r.ver > 1 else ())


def _matlist(r):  # sub_82204420
    lst = [_matref(r) for _ in range(r.u32())]
    return lst, r.u32()


def _part(r):  # sub_82204188
    if r.ver > 2:
        ranges = [(r.u32(), r.u16()) for _ in range(r.u32())]
    else:
        ranges = [(r.u32(), r.u16())]
    a = (r.u16(), r.u16(), r.u16())
    part = {'ranges': ranges, 'a': a, 'key': r.u32() if r.ver > 0 else None}
    if r.ver > 3:  # (PGR4's class 1 version 4: one more u32, 0 in Macau; found from the data)
        part['b'] = r.u32()
    return part


def _model(r):  # class 1
    parts = [_part(r) for _ in range(r.u32())]
    mats = [_matlist(r) for _ in range(r.u32())]
    return {'parts': parts, 'mats': mats}


def _model2(r):  # class 2
    m = _model(r)
    m['extra'] = (r.u16(), r.u8(), r.u8())
    return m


def _draw(r):  # class 17
    start, count, typ = r.u32(), r.u16(), r.u16()
    r.u16(), r.u16()
    key = r.u32() if r.ver > 0 else None
    if r.ver > 2:  # (PGR4's class 17 version 5: one more u32 here; found from the data)
        r.u32()
    mat, mat2 = _matref(r), _matref(r)
    ids = [r.u16() for _ in range(r.u32())]
    return {'start': start, 'count': count, 'type': typ, 'key': key, 'mat': mat[:2], 'mat2': mat2[:2], 'ids': ids}


CLASSES = {1: _model, 2: _model2, 17: _draw}


def _obj(r):
    if r.u8() == 0:
        return None
    cls, ver = r.u16(), r.u16()
    if cls not in CLASSES:
        raise ValueError('SCNE: class %d (version %d) at %#x has no reader here' % (cls, ver, r.p))
    r.vs.append(ver)
    o = CLASSES[cls](r)
    r.vs.pop()
    o['class'] = cls
    return o


def _instance(r):  # sub_82242DD0
    a, model = r.u32(), r.u16()
    lst = [_matlist(r) for _ in range(r.u32())]
    M = np.array(struct.unpack('>16f', r.raw(64))).reshape(4, 4)
    e = (r.u32(), r.u32()) if r.ver > 1 else None
    if r.game == 'pgr4':  # (PGR4: one more u32 at the end, 0 in Macau; found from the data)
        e += (r.u32(),)
    return {'model': model, 'M': M, 'mats': lst, 'a': a, 'e': e}


def _graph(r, nodes, depth=0):
    at = r.p
    a, b, c = r.u16(), r.u16(), r.u16()
    case = ((a & 7) << 5 | (c & 7) | (b << 3 & 0x18)) - 32
    bb = np.array(struct.unpack('>6f', r.raw(24)))
    x, kids = None, False
    if case == 0:
        kids = True
    elif case in (1, 9):
        x, kids = _obj(r), case == 1
    elif case in (3, 11):
        x, kids = r.u32(), case == 3
    elif case in (2, 10):
        x, kids = _instance(r), case == 2
    else:
        raise ValueError('SCNE: node case %d (%d, %d, %d) at %#x' % (case, a, b, c, r.p - 30))
    nodes.append({'case': case, 'depth': depth, 'bbox': bb, 'x': x, 'at': at})
    if kids:
        for _ in range(r.u32()):
            _graph(r, nodes, depth + 1)


def parse(d, version, game='pgr3'):
    """The scene: {'tables', 'models', 'tables2', 'vdecls', 'nodes', 'end'}; version = the SCNE chunk's word; game
    'pgr4' for PGR4's cities (the same reader with a few more fields, PGR4-IMPORT.md)."""
    r = Reader(d, 0, version, game)
    s = {'tables': _tables(r)}
    s['models'] = [_obj(r) for _ in range(r.u32())]
    s['l16'] = [_matlist(r) for _ in range(r.u32())]
    s['l44'] = []
    if r.ver > 2:  # sub_8223D6F8: u32, u32, u32 n x u32, u32 n x 3 u32, u32 n x 3 u32
        for _ in range(r.u32()):
            r.raw(8)
            r.raw(4 * r.u32())
            r.raw(12 * r.u32())
            r.raw(12 * r.u32())
    s['tables2'] = _tables(r)
    s['vdecls'] = [[(r.u16(), r.u16(), r.u16(), r.u8(), r.u16(), r.u8()) for _ in range(r.u32())]
                   for _ in range(r.u32())]
    s['nodes'] = []
    _graph(r, s['nodes'])
    s['end'] = r.p
    return s


def fields(scene, table, rec):
    """A table record as [(type, usage, index, value)]: type 6 -> (slot, set), 21 -> (table, record), 0 -> u16,
    1 / 4 -> u32 (1 = colours in cars), others raw bytes."""
    t = scene['tables'][table]
    b = t['recs'][rec]
    out, p = [], 0
    for typ, use, idx in t['decl']:
        n = TSZ.get(typ, 0)
        if typ == 6:
            v = struct.unpack_from('>HH', b, p)
        elif typ == 21:
            v = struct.unpack_from('>II', b, p)
        elif typ == 0:
            v, = struct.unpack_from('>H', b, p)
        elif typ in (1, 4):
            v, = struct.unpack_from('>I', b, p)
        else:
            v = b[p:p + n]
        out.append((typ, use, idx, v))
        p += n
    return out


WATER_SHADER = 0x139  # (313: London's table 7, Macau's table 12; see shader_of / PGR3-IMPORT.md "Water")


def shader_of(scene, mref):
    """The u16 shader id that starts a material record (table, record), or None when the ref is out of range."""
    table, rec = mref
    if table >= len(scene['tables']) or scene['tables'][table] is None or rec >= len(scene['tables'][table]['recs']):
        return None
    f = fields(scene, table, rec)
    return f[0][3] if f and f[0][0] == 0 else None


def colour_of(scene, mref):
    """A material's own RGBA (the 16-byte type-10 field of the 0x139 records: f32 x4, Macau's sea 0.196 0.204 0.169
    0.96), or None when it has none or it is all zero (London's)."""
    table, rec = mref
    if shader_of(scene, mref) is None:
        return None
    for typ, use, idx, v in fields(scene, table, rec):
        if typ == 10 and len(v) == 16:
            c = struct.unpack('>4f', v)
            if any(c) and all(0 <= x <= 4 for x in c):
                return c
    return None


def water_materials(parts, water, below=0.2, above=0.5):
    """The glTF materials to draw as water: every material of the 0x139 water shader (`water`: material ids), plus
    materials lying flat on a water surface: all their triangles horizontal (|n.y| > 0.99) and either at least 90 % of
    their triangles' centres over a water triangle within -below..+above m, or every vertex within 0.15 m of the
    height of a level water material whose xz box holds their centre (London's two textured patches under the Thames
    bridges, 0.1 m above the river, where the river mesh has holes; not the lawns beside a pond, 0.6 m apart).
    parts: {material: [(P game coords, T)]}."""
    def tris(lst):
        return np.concatenate([p[t] for p, t in lst if len(t)]) if any(len(t) for p, t in lst) else np.zeros((0, 3, 3))
    W = [tris(parts[m]) for m in water if m in parts]
    W = np.concatenate(W) if W else np.zeros((0, 3, 3))
    out = set(water)
    if not len(W):
        return out
    a, b, c = W[:, 0, [0, 2]], W[:, 1, [0, 2]], W[:, 2, [0, 2]]
    den = (b[:, 1] - c[:, 1]) * (a[:, 0] - c[:, 0]) + (c[:, 0] - b[:, 0]) * (a[:, 1] - c[:, 1])
    den = np.where(np.abs(den) < 1e-12, 1e-12, den)
    wy = W[:, :, 1].mean(1)
    levels = []  # (height, xz min, xz max) of the level water materials
    for m in water:
        if m in parts:
            X = tris(parts[m])
            if len(X) and np.ptp(X[:, :, 1]) < 0.1:
                levels.append((X[:, :, 1].mean(), X[:, :, [0, 2]].reshape(-1, 2).min(0), X[:, :, [0, 2]].reshape(-1, 2).max(0)))
    for m, lst in parts.items():
        if m in out:
            continue
        X = tris(lst)
        if not len(X) or len(X) > 20000:
            continue
        n = np.cross(X[:, 1] - X[:, 0], X[:, 2] - X[:, 0])
        ar = np.linalg.norm(n, axis=1)
        ok = ar > 1e-9
        if not ok.any() or not (np.abs(n[ok, 1]) > 0.99 * ar[ok]).all():
            continue
        q = X[:, :, [0, 2]].mean(1)
        y = X[:, :, 1].mean(1)
        cm = q.mean(0)
        if any(np.abs(X[:, :, 1] - h).max() <= 0.15 and (lo <= cm).all() and (cm <= hi).all() for h, lo, hi in levels):
            out.add(m)
            continue
        l1 = ((b[None, :, 1] - c[None, :, 1]) * (q[:, None, 0] - c[None, :, 0]) +
              (c[None, :, 0] - b[None, :, 0]) * (q[:, None, 1] - c[None, :, 1])) / den[None]
        l2 = ((c[None, :, 1] - a[None, :, 1]) * (q[:, None, 0] - c[None, :, 0]) +
              (a[None, :, 0] - c[None, :, 0]) * (q[:, None, 1] - c[None, :, 1])) / den[None]
        inside = (l1 >= 0) & (l2 >= 0) & (l1 + l2 <= 1)
        dy = y[:, None] - wy[None]
        on = (inside & (dy >= -below) & (dy <= above)).any(1)
        if on.mean() >= 0.9:
            out.add(m)
    return out

def texrefs(scene, mref, depth=0):
    """The texture refs [(slot, set)] of a material (table, record); a material with no texture of its own (layered
    tables of references, London's 0x140 / 0x141 shaders) gives its first referenced layer's."""
    table, rec = mref
    if depth > 4 or table >= len(scene['tables']) or scene['tables'][table] is None or \
            rec >= len(scene['tables'][table]['recs']):
        return []
    f = fields(scene, table, rec)
    tex = [v for typ, u, i, v in f if typ == 6]
    if tex:
        return tex
    for typ, u, i, v in f:
        if typ == 21:
            t = texrefs(scene, v, depth + 1)
            if t:
                return t
    return []


def draws(scene):
    """[(class-17 draw dict + 'bbox')] of every graph node holding a draw item."""
    out = []
    for n in scene['nodes']:
        x = n['x']
        if n['case'] in (1, 9) and x is not None and x['class'] == 17:
            out.append(dict(x, bbox=n['bbox']))
    return out


def instances(scene):
    """[(model index, 4x4 row-vector matrix, bbox)] of the template instance nodes (cases 10 / 2)."""
    return [(n['x']['model'], n['x']['M'], n['bbox']) for n in scene['nodes'] if n['case'] in (2, 10)]


def model_parts(model, lod=0):
    """(mesh, [(index start, count, material (table, record))]) of a class 1 / 2 model: part i uses material list 0's
    entry i; the list's trailing u32 is the mesh (city: STRM resource; car: index of the inline mesh)."""
    if not model['mats']:
        return None, []
    mats, mesh = model['mats'][0]
    parts = []
    for p, m in zip(model['parts'], mats):
        if lod < len(p['ranges']):
            s, c = p['ranges'][lod]
            parts.append((s, c, m[:2]))
    return mesh, parts


# ---- the earlier pattern readers (kept for reference / old callers) ----

def materials(d, at=0xb8, count=None):
    """Old reader of London's material table (misaligned by 2 bytes: the records are u16 shader, 3 x (u16 slot,
    u16 set), ...). Use parse() + texrefs()."""
    if count is None:
        count, = struct.unpack_from('>I', d, at - 4)
    out = []
    for i in range(count):
        v = struct.unpack_from('>8HIHHBB', d, at + 26 * i)
        out.append({'tex': [(v[2], v[3]), (v[4], v[5]), (v[6], v[7])], 'k': v[1], 'm': v[9], 'X': v[10]})
    return out


def template_instances(d, mesh_ok):
    """[(mesh resource, 4x4 row-vector matrix, bbox)] of the 112-byte instance records found by pattern (old; the
    mesh = model + 1 is wrong for models from 2,434 on: use parse() + instances() + model_parts())."""
    out = []
    for m in re.finditer(rb'\x00\x01\x00\x01\x00\x02', d):
        p = m.start()
        typ, iid = struct.unpack_from('>II', d, p - 8)
        if typ > 255 or d[p + 36:p + 40] != b'\0\0\0\0':
            continue
        bb = np.array(struct.unpack_from('>7f', d, p + 6))
        u, = struct.unpack_from('>H', d, p + 34)
        M = np.array(struct.unpack_from('>16f', d, p + 40)).reshape(4, 4)
        if not np.isfinite(M).all() or abs(M[3, 3] - 1) > 1e-6 or M[0, 3] != 0 or not mesh_ok(u + 1):
            continue
        out.append((u + 1, M, bb[:6]))
    return out


def leaf_materials(d, mesh_ok, nmat, start=0x17574):
    """Old pattern search (assigned the material to the previous draw's mesh). Use parse() + draws()."""
    out = {}
    for m in re.finditer(rb'[\x01\x81]\x44', d):
        p = m.start()
        if p < start:
            continue
        mat, = struct.unpack_from('>H', d, p + 2)
        if mat >= nmat:
            continue
        for back in range(6, 160):
            mesh, lm = struct.unpack_from('>HH', d, p - back)
            if mesh_ok(mesh) and 0x4a00 <= lm < 0x5400:
                out.setdefault(mesh, mat)
                break
    return out
