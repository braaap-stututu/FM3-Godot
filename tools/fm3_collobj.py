"""The layouts' physics props (2026-11-30): cones from <layout>\\CollObjs.xml, drawn with the track's co_*.bin model.

CollObjs.xml (beside each Ribbon_NN's .pvs, or alone in the other Ribbon_NN folders): <ObjN PhysicsType="Cone"
GraphicsName="#k"> with <Pos x y z> and <Orientation> <XAxis/YAxis/ZAxis> (the game's track space, as the .pvs).
Types seen: Cone, BrakeMarker, LargeBoxBM, CatalunyaBarrier. The game moves them when hit (not streamed: drawn where
they start).

co_*.bin (e.g. co_orgcone.bin): a CAFF container ("CAFF21.11.05.0034"), 0x190-byte header, then the .gpu section
(its size at 0x60), .data (0x88), .stream (0xB4). The .gpu section starts with the vertex buffer, stride 20: position
3 x f32 BE, 4 bytes (packed normal?), UV 2 x f16; then a u16 BE triangle list, then shader microcode. The counts are
found by scanning (positions within 20 m and not denormal: the index words read as floats are; indices below
the vertex count). co_orgcone: 110 vertices, 89 triangles,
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
        if not all(np.isfinite(v) and abs(v) < 20 and (v == 0 or abs(v) > 1e-30) for v in (x, y, z)):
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


def load_uv(path, n):
    """The first n vertices' UV (bytes 16-19, two f16; the texture repeats: up to 2.4 x 1.8 on co_orgcone)."""
    d = open(path, 'rb').read()
    g = d[0x190:]
    uv = np.array([np.frombuffer(g[i * 20 + 16:i * 20 + 20], '>f2') for i in range(n)]).astype(np.float32)
    if not np.all(np.isfinite(uv)) or np.abs(uv).max() > 64:
        # (2026-12-04) the brake markers' UVs are unsigned 16-bit normalised, not half floats (RoadAtlanta's
        # co_brakemarker03: 7fd1 71f2 = NaN as f16, (0.499, 0.445) as u16: the '3' of the numeral strip): their boards
        # sampled garbage and came out black where the game's are white with blue numerals
        uv = np.array([np.frombuffer(g[i * 20 + 16:i * 20 + 20], '>u2') for i in range(n)]).astype(np.float32) / 65535.0
    return uv


def load_texture(path, n_vertices):
    """The model's own texture (2026-12-01), (h, w, 4) uint8 or None: the .data section's 'texture 04.05.05.0032'
    record (format word at +0x18, width / height at +0x24, as fm3_tex.load_caff_texture), its data in .gpu at the first
    4 KB boundary after the index buffer (co_orgcone: DXT1 64 x 128 at 0x1000, orange, a white band, the black base;
    LeMans' 64 x 64 green and orange cones too). The file names it _0x<id>.tga.bin, but no such file ships."""
    import re
    import fm3_tex
    d = open(path, 'rb').read()
    m = re.search(rb'texture\x0004\.05', d)
    if not m:
        return None
    word = struct.unpack_from('>I', d, m.start() + 0x18)[0]
    w, h = struct.unpack_from('>HH', d, m.start() + 0x24)
    g = d[0x190:0x190 + struct.unpack('>I', d[0x60:0x64])[0]]
    o = n_vertices * 20
    while o + 2 <= len(g) and struct.unpack('>H', g[o:o + 2])[0] < n_vertices:
        o += 2
    off = (o + 0xFFF) & ~0xFFF
    if not (0 < w <= 1024 and 0 < h <= 1024) or off >= len(g):
        return None
    # (2026-12-04) not always the first 4 KB boundary: RoadAtlanta's brake markers have it at the second (0x2000; the
    # first holds other data, decoded as two shifted rows of numerals with black bands): of the first four candidates,
    # the decode with the fewest black texels (cones / Laguna Seca's / Silverstone's markers keep 0x1000)
    best = None
    for cand in range(off, min(len(g), off + 0x4000), 0x1000):
        img = fm3_tex.decode(g[cand:cand + max(w * h, 4096)], w, h, word & 63, (word >> 6) & 3)
        if img is None:
            continue
        a = np.asarray(img, np.uint8)
        black = float((a[:, :, :3].max(2) < 8).mean())
        if best is None or black < best[0] - 0.02:
            best = (black, a)
    return None if best is None else best[1]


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


# Marker types -> their model files' prefix in the track folder (2026-12-01). A marker's texture is a strip of numerals
# (4 3 2 1, 100 200, ...) and each model's UVs pick one: co_brakemarker0N shows N (Nurburgring's 050 / 100 / 150 the
# same order), so a group of markers before a corner takes N = 3, 2, 1 in driving order (the AI line). The 'a' models
# (RoadAtlanta) hang the board off the other side of its post: used for the markers right of the line (a guess).
MARKERS = {'BrakeMarker': 'co_brakemarker', 'RoadAtlBM': 'co_brakemarker', 'MugelloBM': 'co_brakemarker',
           'NurbBM': 'co_brakemarker', 'SunsetBM': 'co_largeflatbm', 'NurbCylinder': 'co_brakecylinder',
           'SilvPole': 'co_pole'}
GROUP_GAP = 45  # AI line points (~4 m apart): markers closer than this along the line are one group
# Corner-warning boards (2026-12-04): Silverstone's SilvBM1 / SilvBM2 and its co_marker<shape>.bin models (easyleft,
# easyright, left, right, turnleft, hookright, jogleft, wobble; pit, fifty). No rule found in the files: each board
# shows the corner after it, read from the AI line over CORNER_AHEAD points (a heuristic; FM3_CORNER_SIGNS=0: none).
SIGNS = {'SilvBM1': 'co_marker', 'SilvBM2': 'co_marker'}
CORNER_AHEAD = 50  # AI line points (~200 m)


def corner_shape(L, k, n=CORNER_AHEAD):
    """The corner after AI line point k: ('easy' | '' | 'turn' | 'hook' | 'jog' | 'wobble', 'left' | 'right'), from the
    line's heading changes (the scene's x / z: a positive cross product turns right, as plan()'s side)."""
    m = len(L)
    pts = np.array([L[(k + j) % m] for j in range(n + 2)])
    t = np.diff(pts, axis=0)
    a = np.arctan2(t[:, 1], t[:, 0])
    d = (np.diff(a) + np.pi) % (2 * np.pi) - np.pi  # per step; sign: + = the cross product's sign
    cross_sign = np.sign(t[:-1, 0] * t[1:, 1] - t[:-1, 1] * t[1:, 0])
    d = np.abs(d) * cross_sign  # (+ right, - left)
    total = float(np.degrees(d.sum()))
    # direction changes: runs of the turn's sign with at least 20 degrees each
    runs, cur, acc = [], 0.0, 0.0
    for x in np.degrees(d):
        s = np.sign(x)
        if s != 0 and s != cur and abs(acc) >= 20:
            runs.append(acc)
            acc = 0.0
        if s != 0:
            cur = s
        acc += x
    if abs(acc) >= 20:
        runs.append(acc)
    side = 'right' if (runs[0] if runs else total) > 0 else 'left'
    if len(runs) >= 3:
        return 'wobble', side
    if len(runs) == 2:
        return 'jog', side
    a_ = abs(total)
    return ('easy' if a_ < 45 else '' if a_ < 120 else 'hook'), side


def sign_file(files, pre, shape, side):
    """The best co_marker<shape><side>.bin among files for a corner, else the nearest (same side first)."""
    names = {f.lower()[len(pre):-4]: f for f in files if f.lower().startswith(pre)}
    for want in ([shape + side, ('turn' + side) if shape == '' else None, side, 'easy' + side, 'turn' + side,
                  'hook' + side, 'jog' + side, shape] + list(names)):
        if want and want in names and want not in ('pit', 'fifty'):
            return names[want]
    return None


def graphics(xml_path):
    """Each object's GraphicsName number ('#12' -> 12; None without one), in the file's order (as objects())."""
    s = open(xml_path, errors='replace').read()
    return [int(m) if m else None for m in re.findall(r'<Obj\d+\s+PhysicsType="[^"]+"(?:\s+GraphicsName="#?(\d+)")?', s)]


def dynamic_models(pvs_path):
    """The .pvs's list of movable instances (2026-12-13): [(model index, data_x)] by number, or []. It stands after the models: one
    instance-like record (model 0xffff), one model record, u32 count, 56-byte instances. A layout's CollObjs.xml names
    each object's entry (GraphicsName="#k"), and its model is the track's own <prefix>out.<model:05d>.rmb.bin (models
    0, 1, ... of the .pvs, with their textures): checked on every object of every layout (positions equal)."""
    import fm3_pvs
    b = open(pvs_path, 'rb').read()
    try:
        pv = fm3_pvs.parse(b)
        sz = pv.get('inst_size', 56)  # (FM4's .pvs v27: 68-byte instances)
        if sz == 56:
            o = pv['end'] + sz
            for _ in range(2):
                o += 4 + 4 * struct.unpack_from('>I', b, o)[0]
            o += 80
            n = struct.unpack_from('>I', b, o)[0]
            o += 4
        else:
            o, n = fm3_pvs.fm4_movables_at(b, pv)
        if n > 100000 or o + sz * n > len(b):
            return []
        return [(struct.unpack_from('>H', b, o + sz * i)[0], struct.unpack_from('>f', b, o + sz * i + 14)[0]) for i in range(n)]
    except (struct.error, ValueError):
        return []


def plan(xml_path, track_dir, line=None):
    """[(model file, position (3,), axes (3, 3), PhysicsType)] for a layout's CollObjs.xml: cones by MODELS, markers by
    MARKERS numbered along the AI line (line: (n, 2) points in the scene's x / z = game x / -z), or None for a type
    without a model in track_dir."""
    objs = objects(xml_path)
    out = []
    files = sorted(f for f in os.listdir(track_dir) if f.lower().startswith('co_') and f.lower().endswith('.bin'))
    marks = {}
    for i, (ptype, pos, R) in enumerate(objs):
        if ptype in MODELS:
            fs = [os.path.join(track_dir, f) for f in MODELS[ptype] if os.path.exists(os.path.join(track_dir, f))]
            if not fs and os.environ.get('FM3_CONE_FALLBACK') != '0':
                # (2026-12-02) tracks without a cone model of their own (FujimiKaido, CrownJewel: the game still draws
                # their layouts' cones): another track's, the first in name order that has one (each track's file
                # differs slightly; the shape and colours are the same orange cone)
                up = os.path.dirname(os.path.abspath(track_dir))
                for t in sorted(os.listdir(up)):
                    fs = [os.path.join(up, t, f) for f in MODELS[ptype] if os.path.exists(os.path.join(up, t, f))]
                    if fs:
                        break
            out.append((fs[0] if fs else None, pos, R, ptype))
        elif ptype in MARKERS:
            marks.setdefault(ptype, []).append(len(out))
            out.append((None, pos, R, ptype))
        elif ptype in SIGNS and line is not None and len(line) > 2 and os.environ.get('FM3_CORNER_SIGNS') != '0':
            L = np.asarray(line, np.float64)
            k = int(np.argmin(np.linalg.norm(L - np.array([pos[0], -pos[2]]), axis=1)))
            shape, side = corner_shape(L, k)
            f = sign_file(files, SIGNS[ptype], shape, side)
            out.append((os.path.join(track_dir, f) if f else None, pos, R, ptype))
        else:
            out.append((None, pos, R, ptype))
    for ptype, idx in marks.items():
        pre = MARKERS[ptype]
        plain = [f for f in files if f.lower().startswith(pre) and not f.lower()[:-4].endswith('a')]
        alt = [f for f in files if f.lower().startswith(pre) and f.lower()[:-4].endswith('a')]
        if not plain:
            continue
        num = {i: 1 for i in idx}
        side = {i: -1.0 for i in idx}
        if line is not None and len(line) > 2:
            L = np.asarray(line, np.float64)
            at = {}
            for i in idx:
                p = np.array([out[i][1][0], -out[i][1][2]])
                k = int(np.argmin(np.linalg.norm(L - p, axis=1)))
                t = L[(k + 1) % len(L)] - L[k]
                d = p - L[k]
                at[i] = k
                side[i] = float(np.sign(t[0] * d[1] - t[1] * d[0]))
            order = sorted(idx, key=lambda i: at[i])
            groups, cur = [], [order[0]]
            for a, b in zip(order, order[1:]):
                if at[b] - at[a] <= GROUP_GAP:
                    cur.append(b)
                else:
                    groups.append(cur)
                    cur = [b]
            groups.append(cur)
            if len(groups) > 1 and (at[groups[0][0]] + len(L) - at[groups[-1][-1]]) <= GROUP_GAP:
                groups[0] = groups[-1] + groups[0]  # (a group across the line's start)
                groups.pop()
            for g in groups:
                for k, i in enumerate(g):
                    num[i] = len(g) - k
        for i in idx:
            pool = alt if (side[i] > 0 and alt) else plain
            f = pool[min(num[i], len(pool)) - 1]
            out[i] = (os.path.join(track_dir, f), out[i][1], out[i][2], ptype)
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
