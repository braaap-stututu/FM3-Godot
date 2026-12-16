"""fm4_carbin.py: Forza Motorsport 4 .carbin files (cars, cockpits, brakes, wheels) read into fm3_carbin's shapes
(2026-12-16, FM4-IMPORT.md), so fm3_car_library.build makes their glTF unchanged (tools/fm4_car.py swaps this module in).

FM4's carbin is the FM4 / Forza Horizon 1 serializer layout (documented in FH1-ReImagined docs/modding/carbin-format.md,
the FM4 differences in its fm4_carbin.py converter; read as documentation, this reader is our own), not FM3's:

  u32 root            2 car model (+ 0x150 bytes CCarModelData), 3 wheel (+ 0x44 bytes), 1 part (calipers, rotors)
  CBaseCarModelData   u32 version 16, u32 ShaderVersion, u32 1 + u32 n + n x (u32 2 + 136 bytes) emitters,
                      u32 v + DriverControls (v 1: 0x60, 2: 0xd0, 3: 0x100 bytes), u32 StartLOD, u32 EndLOD,
                      15 x 36 bytes gauges, f32 x 2 (the SH compression: lo, range, as FM3's at 0x19C), u32,
                      u32 1 + u32 n + n strings (bone mapping)
  DrawLists           u32 4, u32 4, u32 n LODs, 2n lists (u32 count + count x (u16 section, u16 mesh)): see-through, opaque
  sections            u32 1, u32 count, sections; then 24 bytes (three empty arrays)
  section (v5)        u32 5, f32 x14 (centre[3], min[3], max[3] relative to the centre, 1.0, vec3, f32), glass shards
                      (u32 1, u32 1 + u32 n + 16n, u32 1 + u32 n + 2n), u8, u32, u32 1 (model part), name (u32 + ASCII),
                      VertexBuffer (LOD 1-5), u32 1 + u32 n meshes, VertexBuffer (LOD 0), u32 morph version, u8 HasMorphs,
                      VertexBuffer morph, VertexBuffer morph LOD 0
  VertexBuffer (v2)   u32 2, u32 count, u32 stride, data
  mesh                u32 3 (CCarMaterialData), u8 RemoveFromShadow, f32 x4 UV1 factors (offset u, scale u, offset v,
                      scale v), f32 x4 UV2 factors, f32 x8; u32 2 (CMesh), material name, u32 LOD, u32 primitive (6 strip /
                      4 list), u32 material index, u32 1 + f32 x12 UnpackingData, IndexBuffer (u32 3, u32 count, u32 format
                      2 / 4, indices), u32 mesh flags
  vertex (32 bytes)   s16 x4 position (snorm: car space = centre + xyz x w x |half extents|), u16 x2 UV1, u16 x2 UV2 (unorm, then
                      the mesh's factors), s16 x4 tangent-frame quaternion, s16 x4 SH0 (baked light transfer)
"""
import struct

import numpy as np

import fm3_carbin


class CarbinError(Exception):
    pass


class _R:
    def __init__(self, data):
        self.d, self.o = data, 0

    def u32(self):
        if self.o + 4 > len(self.d):
            raise CarbinError(f'read past the end at {self.o:#x}')
        v = struct.unpack_from('>I', self.d, self.o)[0]
        self.o += 4
        return v

    def f32(self, n):
        v = struct.unpack_from('>%df' % n, self.d, self.o)
        self.o += 4 * n
        return v

    def take(self, n):
        if n < 0 or self.o + n > len(self.d):
            raise CarbinError(f'read past the end at {self.o:#x} (+{n})')
        b = self.d[self.o:self.o + n]
        self.o += n
        return b

    def string(self):
        n = self.u32()
        if n > 4096:
            raise CarbinError(f'string length {n} at {self.o - 4:#x}')
        return self.take(n).decode('latin-1')

    def expect(self, v, what):
        got = self.u32()
        if got != v:
            raise CarbinError(f'{what}: {got} (expected {v}) at {self.o - 4:#x}')


def is_fm4(data):
    """FM4 file? Its CBaseCarModelData version 16 stands right after the root (part files) or after the root's block."""
    root = struct.unpack_from('>I', data, 0)[0]
    at = {1: 4, 2: 4 + 0x150, 3: 4 + 0x44}.get(root)
    return at is not None and len(data) > at + 4 and struct.unpack_from('>I', data, at)[0] == 16


def _vb(r):
    r.expect(2, 'vertex buffer version')
    count, stride = r.u32(), r.u32()
    return {'count': count, 'stride': stride, 'data': r.take(count * stride)}


def _mesh(r):
    r.expect(3, 'material data version')
    m = {'remove_from_shadow': r.take(1)[0]}
    m['uv1_factors'] = r.f32(4)
    m['uv2_factors'] = r.f32(4)
    r.f32(8)
    r.expect(2, 'mesh version')
    m['material'] = r.string()
    m['lod'], m['prim'], m['material_index'] = r.u32(), r.u32(), r.u32()
    if m['prim'] not in (4, 6):
        raise CarbinError(f'mesh {m["material"]}: primitive {m["prim"]} at {r.o - 8:#x}')
    r.expect(1, 'unpacking data version')
    r.f32(12)
    r.expect(3, 'index buffer version')
    n, size = r.u32(), r.u32()
    size = 4 if size == 4 else 2
    m['indices'] = np.frombuffer(r.take(n * size), dtype='>u2' if size == 2 else '>u4').astype(np.uint32)
    m['restart'] = 0xFFFF if size == 2 else 0xFFFFFF
    m['flags'] = r.u32()
    return m


def _section(r):
    r.expect(5, 'section version')
    f = r.f32(14)
    p = {'origin': np.array(f[0:3]), 'min': np.array(f[3:6]), 'max': np.array(f[6:9])}
    r.expect(1, 'glass particles version')
    r.expect(1, 'shard vertex array version')
    p['shard_vertices'] = r.u32()
    r.take(16 * p['shard_vertices'])
    r.expect(1, 'shard index array version')
    p['shard_indices'] = r.u32()
    r.take(2 * p['shard_indices'])
    p['flag'] = r.take(1)[0]
    p['word'] = r.u32()
    r.expect(1, 'model part version')
    p['name'] = r.string()
    p['vb'] = _vb(r)
    r.expect(1, f'{p["name"]}: mesh array version')
    p['meshes'] = [_mesh(r) for _ in range(r.u32())]
    p['vb0'] = _vb(r)
    r.u32()
    p['has_morphs'] = r.take(1)[0]
    p['morph'] = _vb(r)
    p['morph0'] = _vb(r)
    return p


def parse(data):
    """The whole file in fm3_carbin.parse's shape: {'type', 'brake', 'see_through', 'opaque', 'parts', 'sh_factors'},
    each part with 'origin', 'min', 'max', 'name', 'vb', 'vb0', 'meshes' (+ 'uv1_factors' per mesh)."""
    r = _R(data)
    root = r.u32()
    if root not in (1, 2, 3):
        raise CarbinError(f'root {root}')
    r.take({1: 0, 2: 0x150, 3: 0x44}[root])
    r.expect(16, 'CBaseCarModelData version')
    r.u32()  # ShaderVersion
    r.expect(1, 'emitter array version')
    ne = r.u32()
    for _ in range(ne):
        r.expect(2, 'emitter version')
        r.take(136)
    dv = r.u32()
    if dv not in (1, 2, 3):
        raise CarbinError(f'driver controls version {dv}')
    r.take({1: 0x60, 2: 0xd0, 3: 0x100}[dv])
    start_lod, end_lod = r.u32(), r.u32()
    r.take(15 * 36)
    sh_factors = r.f32(2)
    r.u32()
    r.expect(1, 'bone mapping version')
    for _ in range(r.u32()):
        r.string()
    r.expect(4, 'draw lists')
    r.expect(4, 'draw lists')
    n = r.u32()
    if n > 16:
        raise CarbinError(f'{n} draw-list LODs')
    lists = []
    for _ in range(2 * n):
        c = r.u32()
        lists.append([r.u32() for _ in range(c)])
    r.expect(1, 'section array version')
    parts = [_section(r) for _ in range(r.u32())]
    trailer = r.take(24)
    if r.o != len(data):
        raise CarbinError(f'{len(data) - r.o} bytes left after the trailer')
    return {'type': root, 'brake': root == 1, 'emitters': ne, 'see_through': lists[:n], 'opaque': lists[n:],
            'parts': parts, 'trailer': trailer, 'sh_factors': sh_factors, 'lods': (start_lod, end_lod), 'fm4': True}


def quat_axes(q):
    """(n, 3, 3) rotation matrices (columns = the frame's x, y, z axes) of (n, 4) quaternions x, y, z, w."""
    q = q / np.maximum(np.linalg.norm(q, axis=1, keepdims=True), 1e-9)
    x, y, z, w = q[:, 0], q[:, 1], q[:, 2], q[:, 3]
    return np.stack([
        np.stack([1 - 2 * (y * y + z * z), 2 * (x * y + w * z), 2 * (x * z - w * y)], 1),
        np.stack([2 * (x * y - w * z), 1 - 2 * (x * x + z * z), 2 * (y * z + w * x)], 1),
        np.stack([2 * (x * z + w * y), 2 * (y * z - w * x), 1 - 2 * (x * x + y * y)], 1)], 2)


# Which axis of the tangent-frame quaternion (x, y, z, w) is the normal: the rotation's first column, sign +, fitted against
# the R8 body's face normals (2026-12-16: 99.2 % of vertices within cos 0.9, median cos 1.000; the other 11 conventions
# <= 28 %)
NORMAL_AXIS = (0, 1.0)


def vertices(part, lod0=False, uv_factors=None, sh_factors=None):
    """Decoded 32-byte vertices: xyz (car space, the part's centre not added), uv0 (raw, or with uv_factors), uv1 (raw),
    normal (from the quaternion), sh (n, 4) raw s16 / 32767."""
    vb = part['vb0'] if lod0 else part['vb']
    n, s = vb['count'], vb['stride']
    if not n:
        return None
    if s != 32:
        raise CarbinError(f'{part["name"]}: vertex stride {s}')
    raw = np.frombuffer(vb['data'], np.uint8).reshape(n, s)
    p = raw[:, 0:8].copy().view('>i2').astype(np.float64).reshape(n, 4) / 32767.0
    # (fitted 2026-12-16 on the R8's parts: x, y, z scaled by w, then by the length of the part's half-extent vector,
    # one scale for all three axes; every part's vertices then reach its bounds on each axis (ratio 0.998-1.000). FH1's
    # note "centre + xyz x half extents" bulged the car into an egg)
    half = (part['max'] - part['min']) / 2.0
    out = {'xyz': p[:, :3] * p[:, 3:4] * np.linalg.norm(half), 'w': p[:, 3]}
    uv = raw[:, 8:12].copy().view('>u2').astype(np.float64).reshape(n, 2) / 65535.0
    out['uv_raw'] = uv
    if uv_factors is not None:
        ou, su, ov, sv = uv_factors
        uv = np.stack([ou + uv[:, 0] * su, ov + uv[:, 1] * sv], 1)
    out['uv0'] = uv
    out['uv1'] = raw[:, 12:16].copy().view('>u2').astype(np.float64).reshape(n, 2) / 65535.0
    q = raw[:, 16:24].copy().view('>i2').astype(np.float64).reshape(n, 4) / 32767.0
    ax, sg = NORMAL_AXIS
    out['frame'] = quat_axes(q)
    out['normal'] = sg * out['frame'][:, :, ax]
    out['sh_raw'] = raw[:, 24:32].copy().view('>i2').astype(np.float64).reshape(n, 4) / 32767.0
    if sh_factors is not None:
        lo, rng = sh_factors
        out['sh'] = lo + (out['sh_raw'] + 1.0) * 0.5 * rng
    return out


def sections(car, lod):
    """fm3_carbin.sections for an FM4 file: one section per part and UV1 factors (FM4 keeps a UV transform per mesh, FM3
    per part), with name, offset (the part's centre), local, uv0, normal, light, subs, env_sh, sh4 (damage_dir None:
    FM4's damage is a morph buffer, not a per-vertex word)."""
    out = []
    for p in car['parts']:
        meshes = [m for m in p['meshes'] if m['lod'] == lod]
        if not meshes:
            continue
        groups = {}
        for m in meshes:
            groups.setdefault(tuple(round(x, 7) for x in m['uv1_factors']), []).append(m)
        for fac, ms in groups.items():
            v = vertices(p, lod0=(lod == 0), uv_factors=fac, sh_factors=car['sh_factors'])
            if v is None:
                continue
            sh = v['sh']
            # (the same terms as FM3's stride-40 SH at byte 20: env_sh / sh_transfer take its decompressed values)
            env = np.stack([sh[:, 0] * fm3_carbin.SH_DC / 2 + sh[:, 1] * fm3_carbin.SH_LIN,
                            sh[:, 0] * fm3_carbin.SH_DC / 2 - sh[:, 1] * fm3_carbin.SH_LIN], axis=1)
            out.append({'name': p['name'], 'offset': p['origin'], 'local': v['xyz'], 'uv0': v['uv0'],
                        # (fm3_car_library's brightness is FM3's vertex byte 20: the high byte of the same s16 SH term T0;
                        # taken the same way here: R8 body median 97, 95th percentile 107, as FM3 cars)
                        'normal': v['normal'],
                        'light': ((np.round(v['sh_raw'][:, 0] * 32767).astype(np.int64) >> 8) & 255).astype(np.float64),
                        'subs': [{'material': m['material'], 'prim': m['prim'], 'indices': m['indices'],
                                  'restart': m['restart']} for m in ms],
                        'env_sh': env, 'sh4': sh, 'damage_dir': None})
    return out


def main():
    import os
    import sys
    a = sys.argv[1:]
    files = []
    for x in a:
        files += [os.path.join(x, f) for f in sorted(os.listdir(x)) if f.lower().endswith('.carbin')] if os.path.isdir(x) else [x]
    ok = 0
    for f in files:
        try:
            c = parse(open(f, 'rb').read())
            nm = sum(len(p['meshes']) for p in c['parts'])
            print(f'{os.path.basename(f)}: root {c["type"]}, {len(c["parts"])} sections, {nm} meshes, LODs {c["lods"]}, '
                  f'SH factors {tuple(round(x, 4) for x in c["sh_factors"])}')
            ok += 1
        except (CarbinError, struct.error) as ex:
            print(f'{os.path.basename(f)}: {ex}')
    print(f'{ok} of {len(files)} files read to the last byte')


if __name__ == '__main__':
    main()
