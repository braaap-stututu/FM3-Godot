"""pgr3_scne.py: the parts of PGR3's scene chunk (SCNE, in <city>_<weather>.pak) that the London export uses.

SCNE is a serialized, polymorphic object graph (class id u16 + version per object, values written unaligned, big-endian);
only these structures are read, found from the data (offsets are London_sunny's; the readers search for them):
  - material table: at 0xb8 (after u32 0x0e56 = 3670): 26-byte records
        u16 0x0144, u16 k, (u16 texture resource, u16 slot) x 3, u32 0, u16 m, u16 X, u8 a, u8 b
    the texture resources are STRM resource indices (texture sets in the .stream2); the slot-0 one is the diffuse.
  - template instances: 112-byte records  u32 type (3/4), u32 id, u16 1, u16 1, u16 2, f32 bbox[6], f32 radius,
        u16 template, u32 0, f32 matrix 4x4 (row vectors, translation in row 3): the mesh is STRM resource template + 1.
  - draw leaves with an explicit material: ..., u16 mesh, u16 ?, u16 1, u16 1, u16 1..4, f32 bbox[6], u8 1, u16 0x11,
        u16 2, ..., u16 0x0144 (| 0x8000), u16 material  (only ~150 of the ~4300 world meshes found this way)."""
import re
import struct

import numpy as np


def materials(d, at=0xb8, count=None):
    if count is None:
        count, = struct.unpack_from('>I', d, at - 4)
    out = []
    for i in range(count):
        v = struct.unpack_from('>8HIHHBB', d, at + 26 * i)
        out.append({'tex': [(v[2], v[3]), (v[4], v[5]), (v[6], v[7])], 'k': v[1], 'm': v[9], 'X': v[10]})
    return out


def template_instances(d, mesh_ok):
    """[(mesh resource, 4x4 row-vector matrix, bbox)] of the 112-byte instance records; mesh_ok(res) filters."""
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
    """{mesh resource: material index} from the draw leaves that name their material (class 0x0144)."""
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
