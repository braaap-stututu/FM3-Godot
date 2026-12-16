"""fm2_track.py: a Forza Motorsport 2 track (Media\\tracks\\<Track>) as one glTF scene for our Godot viewer (2026-12-16).

    python tools/fm2_track.py [--media "G:\\racing games\\FM2\\game\\Media"] [--track LagunaSeca] [--ribbon 0]
                              [--work <work\\fm2\\<track>>] [--out <out\\world\\<track>_fm2.gltf>] [--max-tex 1024]

Reads the track's bin.zip (extracted once into the work folder: plain Deflate), its Ribbon_NN\\<track>_NN.pvs (FPVS
version 11: texture table and per-model texture lists) and every <track>out.NNNNN.rmb.bin (fm2_rmb.py). Writes
<out>.gltf / .bin and the base textures as PNG in <out>_tex. Geometry is grouped per base texture in 200 m tiles.
Coordinates as our FM3 scenes: metres, glTF z = -game z. No lightmaps, no shaders (base texture x white). Formats:
FM2-IMPORT.md.
"""
import argparse
import os
import struct
import sys
import zipfile

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fm2_gltf  # noqa: E402
import fm2_rmb  # noqa: E402
import fm3_tex  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, '..', '..'))  # the Godot folder (frame-ir's parent)
TILE = 200.0


def read_pvs(path):
    """FM2 .pvs (FPVS v11): {'textures': [(id, rect (sx, sy, ox, oy), flags)], 'models': [[texture table indices]]}.
    Header 'FPVS', u32 11, u32 ?, u32 ?, then visibility cells (not read: the texture table is found by its first
    records, (id, 0, 1.0, 1.0, 0, 0, flags) and (id, 1, ...)); u32 count + 28-byte texture records (u32 id = the
    _0x<id>.bix file, u32 index, f32 scale x / y, offset x / y, u32 flags: 4 = a whole texture, 8 / 9 / 12 = a lightmap
    rectangle in an atlas; their index field is not sequential); u32 model count + per model u32 n + u32[n] texture
    table indices + 52 bytes (u32 flags, f32[7] (1, 1, 1, 0, -0, -0, -0) on every model of Laguna Seca, 5 words)."""
    b = open(path, 'rb').read()
    if b[:4] != b'FPVS':
        raise ValueError('not an FPVS file')
    one = struct.pack('>ff', 1.0, 1.0)
    p, at = b.find(one), None
    while p >= 0:
        q = p - 8
        if q >= 4 and struct.unpack_from('>I', b, q + 4)[0] == 0 and struct.unpack_from('>I', b, q + 32)[0] == 1:
            at = q
            break
        p = b.find(one, p + 1)
    if at is None:
        raise ValueError('texture table not found')
    n = struct.unpack_from('>I', b, at - 4)[0]
    tex = []
    for i in range(n):
        tid, _, sx, sy, ox, oy, fl = struct.unpack_from('>II4fI', b, at + 28 * i)
        tex.append((tid, (sx, sy, ox, oy), fl))
    o = at + 28 * n
    nm = struct.unpack_from('>I', b, o)[0]
    o += 4
    models = []
    for _ in range(nm):
        k = struct.unpack_from('>I', b, o)[0]
        models.append(list(struct.unpack_from('>%dI' % k, b, o + 4)))
        o += 4 + 4 * k + 52
    return {'textures': tex, 'models': models, 'version': struct.unpack_from('>I', b, 4)[0]}


_FMT = {}


def tex_format(work, tid):
    """The Xenos format of texture <tid> (BIX header or CAFF record), or None without a file."""
    if tid not in _FMT:
        hdr, caff = (os.path.join(work, '_0x%08X%s' % (tid, s)) for s in ('.bix', '.bin'))
        f = None
        if os.path.exists(hdr):
            f = fm3_tex.bix_header(open(hdr, 'rb').read(64))['format']
        elif os.path.exists(caff):
            r = fm3_tex.load_caff_texture(caff)
            f = r[2]['format'] if r else None
        _FMT[tid] = f
    return _FMT[tid]


def base_texture(binds, tl, pvs, work):
    """The base colour texture id of a draw, or -1: the first bound texture whose .pvs entry is a whole texture
    (flags 0 / 1 / 4; 8 / 9 / 12 are lightmaps) with a file and a colour format (not DXT5A / DXN / L8: masks, normals).
    The bind's own kind word (low half) is not the base / lightmap switch: it varies by shader."""
    cands = []
    for k, _, _ in binds:
        if k >= len(tl):
            continue  # (the 0x..0002 binds' two first entries: global textures, 12 and 13)
        tid, _, fl = pvs['textures'][tl[k]]
        if fl in (0, 1, 4):
            f = tex_format(work, tid)
            if f is not None:
                cands.append((f in (59, 49, 2), len(cands), tid))
    return min(cands)[2] if cands else -1


def extract(zip_path, work):
    if os.path.isdir(work) and any(f.endswith('.rmb.bin') for f in os.listdir(work)):
        return
    os.makedirs(work, exist_ok=True)
    print('extracting %s -> %s' % (zip_path, work))
    with zipfile.ZipFile(zip_path) as z:
        z.extractall(work)


def save_texture(work, tid, tex_dir, max_size):
    """Decode _0x<id>.bix (+ _B.bix) or the CAFF _0x<id>.bin to <tex_dir>/<id>.png: (file name, has alpha) or None."""
    from PIL import Image
    name = '%08x.png' % tid
    dst = os.path.join(tex_dir, name)
    hdr, base, caff = (os.path.join(work, '_0x%08X%s' % (tid, s)) for s in ('.bix', '_B.bix', '.bin'))
    a = None
    try:
        if os.path.exists(hdr):
            a = fm3_tex.load_bix(hdr, base if os.path.exists(base) else None)
        elif os.path.exists(caff):
            r = fm3_tex.load_caff_texture(caff)
            a = fm3_tex.decode_stx(*r) if r else None
    except Exception as e:  # (an undecoded format: the material stays a flat colour)
        print('texture %x: %s' % (tid, e))
        a = None
    if a is None:
        return None
    a = np.asarray(a, np.uint8)
    alpha = bool((a[:, :, 3] < 128).mean() > 0.01)
    img = Image.fromarray(a, 'RGBA' if alpha else None) if alpha else Image.fromarray(a[:, :, :3])
    while max(img.size) > max_size:
        img = img.resize((max(img.size[0] // 2, 1), max(img.size[1] // 2, 1)), Image.LANCZOS)
    img.save(dst)
    return name, alpha, a[:, :, :3].reshape(-1, 3).mean(0) / 255.0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--media', default=r'G:\racing games\FM2\game\Media')
    ap.add_argument('--track', default='LagunaSeca')
    ap.add_argument('--ribbon', type=int, default=0)
    ap.add_argument('--work')
    ap.add_argument('--out')
    ap.add_argument('--max-tex', type=int, default=1024)
    ap.add_argument('--uv-scale', type=float, help='override fm2_rmb.UV_SCALE (tests)')
    a = ap.parse_args()
    if a.uv_scale:
        fm2_rmb.UV_SCALE = a.uv_scale
    tdir = os.path.join(a.media, 'tracks', a.track)
    work = a.work or os.path.join(ROOT, 'work', 'fm2', a.track.lower())
    out = a.out or os.path.join(ROOT, 'frame-ir', 'out', 'world', a.track.lower() + '_fm2.gltf')
    extract(os.path.join(tdir, 'bin.zip'), work)
    rib = os.path.join(tdir, 'Ribbon_%02d' % a.ribbon)
    pvs = read_pvs(next(os.path.join(rib, f) for f in os.listdir(rib) if f.lower().endswith('.pvs')))
    print('pvs v%d: %d textures, %d models' % (pvs['version'], len(pvs['textures']), len(pvs['models'])))
    prefix = next(f for f in os.listdir(work) if f.endswith('.00000.rmb.bin'))[:-len('00000.rmb.bin')]

    groups = {}  # (tile x, tile z, texture id or -1) -> [(P, N, UV, T)]
    stats = {'models': 0, 'draws': 0, 'tris': 0, 'skipped': 0, 'notex': 0}
    for mi, tl in enumerate(pvs['models']):
        path = os.path.join(work, '%s%05d.rmb.bin' % (prefix, mi))
        if not os.path.exists(path):
            continue
        m = fm2_rmb.load(path)
        if not m:
            continue
        stats['models'] += 1
        for dr in m['draws']:
            tid = base_texture(dr['tex'], tl, pvs, work)
            if tid < 0:
                stats['notex'] += 1
            P = dr['P'].astype(np.float64) * np.array([1, 1, -1])
            T = dr['T'][:, ::-1]  # (z mirrored: the game's clockwise fronts become glTF's counter-clockwise ones)
            T = T[(T[:, 0] != T[:, 1]) & (T[:, 1] != T[:, 2]) & (T[:, 0] != T[:, 2])]
            if len(T) == 0:
                continue
            # (the packed normals at byte 12 / 16 agree with the faces only in part, |cos| 0.83: rebuilt from the faces)
            N = fm2_gltf.vertex_normals(P, T)
            c = P[T].reshape(-1, 3).mean(0)
            key = (int(np.floor(c[0] / TILE)), int(np.floor(c[2] / TILE)), tid)
            groups.setdefault(key, []).append((P, N, dr['uv0'], T))
            stats['draws'] += 1
            stats['tris'] += len(T)
    print(stats)

    G = fm2_gltf.Gltf()
    tex_dir = os.path.splitext(out)[0] + '_tex'
    os.makedirs(tex_dir, exist_ok=True)
    rel = os.path.basename(tex_dir)
    mats = {}
    for tid in sorted({k[2] for k in groups}):
        r = save_texture(work, tid, tex_dir, a.max_tex) if tid >= 0 else None
        if r is None:
            mats[tid] = G.material('fm2_%x_flat' % (tid & 0xFFFFFFFF), (0.5, 0.5, 0.5, 1))
            continue
        name, alpha, mean = r
        mats[tid] = G.material('fm2_%08x' % tid, texture=G.image(tid, rel + '/' + name),
                               alpha='MASK' if alpha else None, double=alpha)
    root = G.node({'name': a.track.lower() + '_fm2'})
    for key in sorted(groups):
        parts = groups[key]
        Ps, Ns, UVs, Ts, n = [], [], [], [], 0
        for P, N, UV, T in parts:
            Ps.append(P)
            Ns.append(N)
            UVs.append(UV if UV is not None else np.zeros((len(P), 2)))
            Ts.append(T + n)
            n += len(P)
        G.mesh('tile_%d_%d_%x' % (key[0], key[1], key[2] & 0xFFFFFFFF),
               [(np.concatenate(Ps), np.concatenate(Ns), np.concatenate(UVs), np.concatenate(Ts), mats[key[2]])],
               parent=root)
    G.save(out)
    allP = np.concatenate([p[0] for v in groups.values() for p in v])
    print('wrote %s: %d meshes, %d materials; bounds %s .. %s' % (out, len(groups), len(mats), allP.min(0).round(1),
                                                               allP.max(0).round(1)))


if __name__ == '__main__':
    main()
