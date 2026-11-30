"""The layouts' physics props (2026-11-30): cones from <layout>\\CollObjs.xml, drawn with the track's co_*.bin model.

CollObjs.xml (beside each Ribbon_NN's .pvs, or alone in the other Ribbon_NN folders): <ObjN PhysicsType="Cone"
GraphicsName="#k"> with <Pos x y z> and <Orientation> <XAxis/YAxis/ZAxis> (the game's track space, as the .pvs).
Types seen: Cone, BrakeMarker, LargeBoxBM, CatalunyaBarrier. The game moves them when hit (not streamed: drawn where
they start).

co_*.bin (e.g. co_orgcone.bin): a CAFF container ("CAFF21.11.05.0034"), 0x190-byte header, then the .gpu section
(its size at 0x60), .data (0x88), .stream (0xB4). The .gpu section starts with the vertex buffer, stride 20: position
3 x f32 BE, 4 bytes (packed normal?), UV 2 x f16; then a u16 BE triangle list, then shader microcode. The counts are
found by scanning (positions within 5 m; indices below the vertex count). co_orgcone: 110 vertices, 89 triangles,
0.40 m wide, 0.83 m tall. The material (texture) is not decoded: drawn orange with a white band (the game's cones).

    python tools/fm3_collobj.py <co_*.bin>      (prints the mesh's counts and bounds)
"""
import os
import re
import struct
import sys

import numpy as np

# PhysicsType -> the model files tried, in order (in the track's folder)
MODELS = {'Cone': ('co_orgcone.bin', 'co_cone.bin', 'co_orangecone.bin'), 'SilvCone': ('co_cone.bin',),
          'MugelloCone': ('co_orgcone.bin',)}


def load_mesh(path):
    """(positions (n, 3) float, triangles (m, 3) int) of a co_*.bin, or None."""
    d = open(path, 'rb').read()
    if not d.startswith(b'CAFF') or len(d) < 0x190:
        return None
    gsize = struct.unpack('>I', d[0x60:0x64])[0]
    g = d[0x190:0x190 + gsize]
    n = 0
    while (n + 1) * 20 <= len(g):
        x, y, z = struct.unpack('>3f', g[n * 20:n * 20 + 12])
        if not all(np.isfinite(v) and abs(v) < 5 and (v == 0 or abs(v) > 1e-5) for v in (x, y, z)):
            break
        n += 1
    if n < 3:
        return None
    P = np.array([struct.unpack('>3f', g[i * 20:i * 20 + 12]) for i in range(n)], np.float64)
    o, idx = n * 20, []
    while o + 2 <= len(g):
        v = struct.unpack('>H', g[o:o + 2])[0]
        if v >= n:
            break
        idx.append(v)
        o += 2
    m = len(idx) // 3
    if m == 0:
        return None
    T = np.array(idx[:m * 3], np.int64).reshape(-1, 3)
    T = T[(T[:, 0] != T[:, 1]) & (T[:, 1] != T[:, 2]) & (T[:, 0] != T[:, 2])]
    return P, T


def objects(xml_path):
    """[(PhysicsType, position (3,), 3x3 with the X / Y / Z axes as columns)] from a CollObjs.xml."""
    s = open(xml_path, errors='replace').read()
    out = []
    num = r'"([-0-9.eE+]+)"'
    vec = r'x=%s\s+y=%s\s+z=%s' % (num, num, num)
    for m in re.finditer(r'<Obj\d+\s+PhysicsType="([^"]+)"[^>]*>(.*?)</Obj\d+>', s, re.S):
        body = m.group(2)
        p = re.search(r'<Pos\s+' + vec, body)
        ax = [re.search(r'<%s\s+' % a + vec, body) for a in ('XAxis', 'YAxis', 'ZAxis')]
        if not p or not all(ax):
            continue
        R = np.array([[float(a.group(i)) for i in (1, 2, 3)] for a in ax]).T
        out.append((m.group(1), np.array([float(p.group(i)) for i in (1, 2, 3)]), R))
    return out


def cone_parts(P, T, band=(0.42, 0.62)):
    """The cone's triangles split by height: (orange, white): the white band between band[0] and band[1] of its
    height (an approximation: the cone's texture is not decoded)."""
    h = P[:, 1].max() - P[:, 1].min()
    cy = (P[T].mean(1)[:, 1] - P[:, 1].min()) / max(h, 1e-6)
    w = (cy >= band[0]) & (cy <= band[1])
    return T[~w], T[w]


def main():
    r = load_mesh(sys.argv[1])
    if r is None:
        print('no mesh')
        return
    P, T = r
    print('%s: %d vertices, %d triangles, min %s max %s' % (os.path.basename(sys.argv[1]), len(P), len(T),
                                                           P.min(0).round(3), P.max(0).round(3)))


if __name__ == '__main__':
    main()
