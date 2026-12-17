"""fm2_track.py: a Forza Motorsport 2 track (Media\\tracks\\<Track>) as one glTF scene for our Godot viewer (2026-12-16).

    python tools/fm2_track.py [--media "G:\\racing games\\FM2\\game\\Media"] [--track LagunaSeca] [--ribbon 0]
                              [--work <work\\fm2\\<track>>] [--out <out\\imports\\world\\<track>_fm2.gltf>] [--max-tex 1024]

Reads the track's bin.zip (extracted once into the work folder: plain Deflate), its Ribbon_NN\\<track>_NN.pvs (FPVS
version 11: texture table and per-model texture lists) and every <track>out.NNNNN.rmb.bin (fm2_rmb.py). Writes
<out>.gltf / .bin and the base textures as PNG in <out>_tex. Geometry is grouped per base texture and lightmap page in
200 m tiles. Coordinates as our FM3 scenes: metres, glTF z = -game z (FM2 files: already so). Lightmaps (2026-12-16): each draw's .pvs lightmap
entry (own picture or a tile of the <Track>.stx.bin atlases), packed into lmpage_NN.png and written as occlusionTexture on
TEXCOORD_1, with <out>_track.json (DarkColor / LightColor): the viewer's --lit lights them as FM3's static world. No
shaders otherwise (one base texture per draw). Formats: FM2-IMPORT.md.
"""
import argparse
import collections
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
    # (2026-12-16) after the models: zero words, then u32 n + u32[n] texture-table indices: the sky model's own list
    # (Laguna Seca: 6, 770..775 = sky_cap, sky1..4 and the sun flare; the sky's 2d binds index it as a model's list)
    while o + 4 <= len(b) and struct.unpack_from('>I', b, o)[0] == 0:
        o += 4
    sky = []
    if o + 4 <= len(b):
        k = struct.unpack_from('>I', b, o)[0]
        if 0 < k < 64 and o + 4 + 4 * k <= len(b):
            sky = [i for i in struct.unpack_from('>%dI' % k, b, o + 4) if i < n]
    return {'textures': tex, 'models': models, 'sky': sky, 'version': struct.unpack_from('>I', b, 4)[0]}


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
    return base_bind(binds, tl, pvs, work)[0]


def base_bind(binds, tl, pvs, work):
    """The base colour texture id of a draw, or -1: the first bound texture whose .pvs entry is a whole texture
    (flags 0 / 1 / 4; 8 / 9 / 12 are lightmaps) with a file and a colour format (not DXT5A / DXN / L8: masks, normals).
    The bind's own kind word (low half) is not the base / lightmap switch: it varies by shader."""
    cands = []
    for k, _, tc in binds:
        if k >= len(tl):
            continue  # (the 0x..0002 binds' two first entries: global textures, 12 and 13)
        tid, _, fl = pvs['textures'][tl[k]]
        if fl in (0, 1, 4):
            f = tex_format(work, tid)
            if f is not None:
                # (2026-12-16) a tangent-space normal map (mean ~(0.5, 0.5, 1): the river's shader_water binds its wave
                # normals 0x59 first, the water colour 0x5b after: the river came out purple) is not a base either
                cands.append((f in (59, 49, 2) or is_normal_map(work, tid), len(cands), tid, tc))
    return (min(cands)[2], min(cands)[3]) if cands else (-1, 0)


def normal_bind(binds, tl, pvs, work):
    """The first bound whole texture that is a tangent-space normal map, or -1 (2026-12-17: the water's wave normals)."""
    for k, _, tc in binds:
        if k < len(tl):
            tid, _, fl = pvs['textures'][tl[k]]
            if fl in (0, 1, 4) and tex_format(work, tid) is not None and is_normal_map(work, tid):
                return tid
    return -1


def is_normal_map(work, tid):
    m = tex_mean(work, tid)
    return m is not None and m[2] > 0.85 and abs(m[0] - 0.5) < 0.08 and abs(m[1] - 0.5) < 0.08


def vs_coords(dr, tl, tid_kind, lm_kind):
    """(base UV or None, lightmap UV or None) from the draw's vertex program (fm2_rmb.uv_exports, 2026-12-16), or None.
    The binds' kinds (the low half of a 2d pair) are the shader's texture coordinates: the distinct kinds of the model's
    own binds (not the global shadow maps), in order, are the program's UV exports (fetched word x c255), in export
    order. Checked: the start bridge (kinds 1 / 2 = word 16 x 1/32768 its lightmap, word 20 x 1/8192 its banner texture)
    and model 5 (kind 0 = word 16, the lightmap in 0..1; kind 1 = word 20 x 1/4096, a texture repeating 7.6 times).
    The old reading took word 16 as the base and word 20 as the lightmap on every stride-24 draw."""
    ex = dr.get('uvx')
    if not ex:
        return None
    kinds = sorted({k for i, _, k in dr['tex'] if i < len(tl)})
    if len(kinds) != len(ex):
        return None
    by = {k: dr['raw'][w] * sc for k, (_, w, sc) in zip(kinds, ex) if w in dr['raw']}
    b = by.get(tid_kind) if tid_kind is not None else None
    lm = by.get(lm_kind) if lm_kind is not None else None
    return (b, lm) if (b is not None or lm is not None) else None


def terrain_blend(binds, tl, pvs, work):
    """The terrain shader's layers (OuterTerrain*, 4 samplers; its pixel shader disassembled, 2026-12-16): sampler 0 the
    lightmap and sampler 1 a one-channel mask, both at UV1, sampler 2 layer A at c_place2d_1 x UV0, sampler 3 layer B
    at c_place2d_2 x UV0; colour = 2 x lerp(dark, light, lightmap) x lerp(B, A, mask). (mask id, A id, B id) or None."""
    by = {}
    for k, smp, tc in binds:
        if k < len(tl):
            by[smp] = pvs['textures'][tl[k]]
    if sorted(by) != [0, 1, 2, 3] or by[0][2] not in LM_FLAGS or by[1][2] not in (0, 1, 4):
        return None
    if tex_format(work, by[1][0]) not in (59, 2) or tex_format(work, by[2][0]) in (None, 59, 49, 2) \
            or tex_format(work, by[3][0]) in (None, 59, 49, 2):
        return None
    return by[1][0], by[2][0], by[3][0]


OPAQUE = 1 << 60  # (a group key's texture id flag: a draw without the alpha test, fm2_rmb 'atest')
ROAD_PLANAR = 0.3  # (the road shaders' world-planar place2d matrix: u = 0.3 x + 0.5, v = -0.3 z + 0.5, a 3.3 m repeat)


def road_grain(binds, tl, pvs, work, tid):
    """The asphalt grain of a road draw (2026-12-16), or None. FM2's road shaders (shader_Road_* / Shoulder_* /
    Rumblestrip_*; their pixel shader disassembled from the .gpu: s_sampler2..6 + the shadow maps) bind: the two global
    textures (s0 / s1 = s_shadowMapFar0 / Near0: the 'globals 12 / 13' are the sun's shadow maps, not the grain), the
    lightmap, a near-flat colour texture (0x10f / 0xbe, 32 / 128 px, std ~2), right after it the grain (0xbf: a 512 px
    DXT5A noise, .pvs flags 20), a rubber mask at UV0 (the racing line's dark streaks) and a second noise (0xc1).
    The colour is colour x grain (mad r1 = t_colour x t_grain); the grain is read at a world-planar place2d matrix in
    the model's .data, rows (0.3, 0, 0, 0.5), (0, 0, -0.3, 0.5) on the position. The grain is the bind whose sampler
    follows the colour's, flags 20 and one channel (DXT5A); concrete barriers that also bind it have another base."""
    smp = None
    for k, s_, _ in binds:
        if k < len(tl) and pvs['textures'][tl[k]][0] == tid:
            smp = s_
            break
    if smp is None:
        return None
    for k, s_, _ in binds:
        if k < len(tl) and s_ == smp + 1:
            gid, _, fl = pvs['textures'][tl[k]]
            if fl == 20 and tex_format(work, gid) == 59:
                return gid
    return None


def save_road_texture(work, tid, grain, tex_dir, max_size):
    """colour x grain (road_grain) as <colour>_<grain>.png: the near-flat colour at its mean, the grain at 512 px."""
    from PIL import Image
    mc = tex_mean(work, tid)
    g = load_lightmap(('own', grain), work, None, None)
    if mc is None or g is None:
        return None
    a = np.clip(np.rint(g[:, :, None].astype(np.float64) * mc[None, None, :]), 0, 255).astype(np.uint8)
    img = Image.fromarray(a)
    while max(img.size) > max_size:
        img = img.resize((max(img.size[0] // 2, 1), max(img.size[1] // 2, 1)), Image.LANCZOS)
    name = '%08x_%08x.png' % (tid, grain)
    img.save(os.path.join(tex_dir, name))
    return name, False, a.reshape(-1, 3).mean(0) / 255.0


LM_FLAGS = (8, 9, 12)  # .pvs texture-table flags of a lightmap entry (12: own .bix, 8: own CAFF .bin, 9: atlas only)


def assign_atlases(stx, pvs):
    """{lightmap entry id: stx atlas id} (2026-12-16). Every lightmap entry has a tile in one of the track's .stx atlases
    (`_0x<id>_a`, 512 x 512 DXT5A, named after their first tile): its rectangle in the .pvs record, 32 x 32 or 32 x 16
    texels in a 48-texel grid (8 texels of padding round each), (|scale x|, scale y, offset x, offset y) x 512; the
    scale x is negative but the tile is not mirrored (checked against the 1,394 entries that also have their own file:
    the tile = their picture box-filtered, mean |diff| 2.9 of 255). Several atlases fill at once (the 32 x 16 tiles go to
    the bottom rows of older atlases), so "the newest atlas <= the id" is wrong for 194 of them; as fm3_tex.stx_assign:
    the entries in id order, each into an atlas opened before it where its rectangle is free, following the last tile of
    its size most closely (row by row), ties to the older atlas: 1,217 of the 1,219 own-file entries checked right."""
    ids = sorted(stx['atlases'])
    ents = {}
    for tid, (sx, sy, ox, oy), fl in pvs['textures']:
        if fl in LM_FLAGS and tid not in ents:
            ents[tid] = (round(ox * 512), round(oy * 512), max(round(abs(sx) * 512), 1), max(round(abs(sy) * 512), 1))
    taken, last, out = {a: [] for a in ids}, {}, {}
    for i in sorted(ents):
        X, Y, w, h = ents[i]
        pos, best = Y * 512 + X, None
        for a in ids:
            if a > i:
                break
            if any(X < x1 and x0 < X + w and Y < y1 and y0 < Y + h for x0, y0, x1, y1 in taken[a]):
                continue
            l_ = last.get((a, w, h))
            gap = pos - l_ if l_ is not None and pos > l_ else 1 << 20
            if i == a:
                gap = -1
            if best is None or (gap, a) < best[0]:
                best = ((gap, a), a)
        if best is not None:
            out[i] = best[1]
            taken[best[1]].append((X, Y, X + w, Y + h))
            last[(best[1], w, h)] = pos
    return out


def lightmap_of(binds, tl, pvs, work, where):
    """The lightmap of a draw: (key, entry) or (None, None). Every lit draw binds one entry with flags 8 / 9 / 12. Key
    ('own', id) when the entry has its own picture (_0x<id>.bix or .bin: up to 512 x 512, UV1 as is), else ('atlas',
    atlas id) for its tile in the .stx atlas."""
    for k, _, _ in binds:
        if k >= len(tl):
            continue
        e = pvs['textures'][tl[k]]
        if e[2] not in LM_FLAGS:
            continue
        if any(os.path.exists(os.path.join(work, '_0x%08X%s' % (e[0], s))) for s in ('.bix', '.bin')):
            return ('own', e[0]), e
        if e[0] in where:
            return ('atlas', where[e[0]]), e
    return None, None


def lightmap_source(dr, key):
    """Which vertex word holds a draw's lightmap coordinate (2026-12-16): 'w12' or 'uv1' (the word at 20 on stride 24).
    Laguna Seca's terrain (the OuterTerrain shaders, 138 of their 174 stride-24 draws; 121 others) keep it in the word at
    12 (fm2_rmb read it as a 10:10:10 normal): as an s16 pair it spans 0..1 in both axes. Checked against FM3's own
    lightmaps of the same world (out/world/lagunaseca.gltf sampled at the same points, 2 m cells): the correlation of
    the lightmap value per draw, median over the draws with their own lightmap whose word 12 spans 0..1, is 0.72 at word
    12 against 0.00 at word 20 (atlas-tile draws at word 20: 0.56; the u-mirror / v-flip / swap / abs variants of word 20
    all stayed under 0.1). Rule: an own lightmap on stride 24 whose word 12 lies in 0..1 and spans more than 0.3 in u
    and v. The dark / smeared rectangles on the terrain were these draws sampling their lightmap at word 20."""
    w = dr.get('w12')
    if key is None or key[0] != 'own' or dr['stride'] != 24 or w is None:
        return 'uv1'
    q = w[np.unique(dr['T'])]
    if q.min() >= -0.01 and q.max() <= 1.01 and np.ptp(q, 0).min() > 0.3:
        return 'w12'
    return 'uv1'


def lightmap_uv(key, entry, uv1):
    """UV1 in the lightmap picture of key: as is for an own picture; in the atlas tile (offset + |scale| x UV, clamped to
    the tile's padding) for an atlas tile; one- / two-texel rectangles (27 entries: decals) at their centre."""
    if key[0] == 'own':
        return uv1.astype(np.float32)
    sx, sy, ox, oy = entry[1]
    sx, sy = abs(sx), abs(sy)
    if sx <= 2.0 / 512 and sy <= 2.0 / 512:
        return np.tile(np.array([ox + sx / 2, oy + sy / 2], np.float32), (len(uv1), 1))
    m = 8.0 / 512  # (the tile's padding)
    u = np.clip(ox + sx * uv1[:, 0], ox - m, ox + sx + m)
    v = np.clip(oy + sy * uv1[:, 1], oy - m, oy + sy + m)
    return np.stack([u, v], 1).astype(np.float32)


LIGHT = {}  # TrackSettings.xml's DarkColor / LightColor (track_light)
_MEAN = {}


def tex_mean(work, tid):
    """A texture's mean colour (0..1, gamma space as stored), or None."""
    if tid not in _MEAN:
        hdr, base, caff = (os.path.join(work, '_0x%08X%s' % (tid, s)) for s in ('.bix', '_B.bix', '.bin'))
        a = None
        if os.path.exists(hdr):
            a = fm3_tex.load_bix(hdr, base if os.path.exists(base) else None)
        elif os.path.exists(caff):
            r = fm3_tex.load_caff_texture(caff)
            a = fm3_tex.decode_stx(*r) if r else None
        _MEAN[tid] = None if a is None else np.asarray(a, np.float64)[:, :, :3].reshape(-1, 3).mean(0) / 255.0
    return _MEAN[tid]


def blend_lightmap(key, work):
    """The terrain's second layer folded into its lightmap (2026-12-16; the viewer's fm3_baked has one albedo texture):
    ('blend', lightmap id, mask id, A, B) -> an RGB lightmap at the mask's size (at most 512) whose light x layer A
    gives the game's 2 x lit x lerp(B, A, mask) with B at its mean colour: per channel x = (lit x r - dark) / (light -
    dark), lit = lerp(dark, light, lightmap), r = lerp(mean B, mean A, mask) / mean A. A keeps its own detail; where
    the mask picks B the ground takes B's colour but A's grain."""
    from PIL import Image
    lm = load_lightmap(('own', key[1]), work, None, None)
    mk = load_lightmap(('own', key[2]), work, None, None)
    ma, mb = tex_mean(work, key[3]), tex_mean(work, key[4])
    if lm is None or mk is None or ma is None or mb is None or 'DarkColor' not in LIGHT:
        return lm
    h, w = mk.shape
    while max(h, w) > 512:
        h, w = max(h // 2, 1), max(w // 2, 1)
    lm = np.asarray(Image.fromarray(lm).resize((w, h), Image.BILINEAR), np.float64) / 255.0
    mk = np.asarray(Image.fromarray(mk).resize((w, h), Image.BILINEAR), np.float64) / 255.0
    d, l = np.array(LIGHT['DarkColor']), np.array(LIGHT['LightColor'])
    r = (mk[:, :, None] * ma + (1 - mk[:, :, None]) * mb) / np.maximum(ma, 1e-3)
    lit = d + (l - d) * lm[:, :, None]
    x = (lit * r - d) / (l - d)
    return np.clip(np.rint(x * 255), 0, 255).astype(np.uint8)


def load_lightmap(key, work, stx, stx_data):
    """The lightmap picture (h, w) uint8 (one channel: DXT5A) or (h, w, 3) for a terrain blend (blend_lightmap), or None."""
    if key[0] == 'blend':
        return blend_lightmap(key, work)
    try:
        if key[0] == 'atlas':
            a = fm3_tex.decode_stx(stx_data, stx, stx['atlases'][key[1]])
        else:
            hdr, base, caff = (os.path.join(work, '_0x%08X%s' % (key[1], s)) for s in ('.bix', '_B.bix', '.bin'))
            if os.path.exists(hdr):
                a = fm3_tex.load_bix(hdr, base if os.path.exists(base) else None)
            else:
                r = fm3_tex.load_caff_texture(caff)
                a = fm3_tex.decode_stx(*r) if r else None
    except Exception as e:
        print('lightmap %s: %s' % (key, e))
        return None
    return None if a is None else np.asarray(a, np.uint8)[:, :, 0]


def rgb(img):
    return img if img.ndim == 3 else np.repeat(img[:, :, None], 3, 2)


def pack_lightmaps(uses, work, stx, stx_data, tex_dir, page=4096, pad=4):
    """The lightmaps into pages (lmpage_NN.png, grey as RGB; shelf packing, tallest first, `pad` texels of their own edge
    round each), as fm3_track_export.atlas_lightmaps: {key: (file name, scale (2), offset (2))}. A lightmap whose UVs
    leave 0..1 (own pictures used tiled: UV1 down to -0.9 on a quarter of them, continuous across 0, so the game wraps)
    gets its own file instead (lm_<id>.png, scale 1, offset 0, the sampler repeats)."""
    from PIL import Image
    imgs, out = {}, {}
    for key, ok in sorted(uses.items()):
        img = load_lightmap(key, work, stx, stx_data)
        if img is None:
            continue
        if ok or key[0] == 'atlas':
            imgs[key] = img
        else:
            name = 'lm_%s.png' % '_'.join('%x' % v for v in key[1:])
            Image.fromarray(rgb(img)).save(os.path.join(tex_dir, name))
            out[key] = (name, np.ones(2, np.float32), np.zeros(2, np.float32))
    order = sorted(imgs, key=lambda k: (-imgs[k].shape[0], -imgs[k].shape[1], k))
    place, pages, x, y, shelf = {}, [0], 0, 0, 0
    imgs = {k: rgb(v) for k, v in imgs.items()}
    for k in order:
        h, w = imgs[k].shape[0] + 2 * pad, imgs[k].shape[1] + 2 * pad
        if x + w > page:
            x, y, shelf = 0, y + shelf, 0
        if y + h > page:
            pages.append(0)
            x, y, shelf = 0, 0, 0
        place[k] = (len(pages) - 1, x, y)
        x += w
        shelf = max(shelf, h)
    for i in range(len(pages)):
        mine = {k: v for k, v in place.items() if v[0] == i}
        ph = max(py + imgs[k].shape[0] + 2 * pad for k, (_, _, py) in mine.items())
        ph = 1 << int(np.ceil(np.log2(ph)))  # (a power of two: mips and block compression in the viewer)
        cv = np.zeros((ph, page, 3), np.uint8)
        for k, (_, px, py) in mine.items():
            p_ = np.pad(imgs[k], ((pad, pad), (pad, pad), (0, 0)), mode='edge')
            cv[py:py + p_.shape[0], px:px + p_.shape[1]] = p_
        name = 'lmpage_%02d.png' % i
        Image.fromarray(cv).save(os.path.join(tex_dir, name))
        for k, (_, px, py) in mine.items():
            h, w = imgs[k].shape[:2]
            out[k] = (name, np.array([w / page, h / ph], np.float32), np.array([(px + pad) / page, (py + pad) / ph], np.float32))
    print('lightmaps: %d in %d page(s) of %d, %d on their own (tiled)' % (len(place), len(pages), page, len(out) - len(place)))
    return out


def track_light(tdir, out=None):
    """TrackSettings.xml's DarkColor and LightColor (into LIGHT); with out, <out>_track.json for the viewer (fm3_baked's
    ambient / sun) with both doubled: FM2's lightmapped pixel shaders (disassembled from the models' .gpu with
    fir_disasm, 2026-12-16) compute 2 x albedo x lerp(c_lightMapDarkColour c184, c_lightMapLightColour c185, lightmap),
    where FM3's static world has no factor 2."""
    import json
    import xml.etree.ElementTree as ET
    p = os.path.join(tdir, 'TrackSettings.xml')
    if not os.path.exists(p):
        return
    r = ET.parse(p).getroot()
    t = {}
    for k in ('DarkColor', 'LightColor'):
        e = r.find(k)
        if e is not None:
            t[k] = [round(float(e.get(c)), 6) for c in 'rgb']
    LIGHT.update(t)
    if out:
        with open(os.path.splitext(out)[0] + '_track.json', 'w', newline='\n') as f:
            json.dump({k: [round(2 * v, 6) for v in c] for k, c in t.items()}, f)
        print('track light (x 2)', t)


def export_sky(G, work, prefix, pvs, tdir, tex_dir, rel):
    """The sky dome (2026-12-16): <prefix>sky.rmb.bin, as FM3's (fm3_track_export.py). Five draws of one 16-byte vertex
    buffer (position f32[3], UV u16 pair at 12 / 16384: 0..1; fm2_rmb reads it as s16 / 32768, so x 2): sky_cap and
    sky1..4 (a 1294 m wide dome round the origin, -75..337 m), each binding entry k of the .pvs's sky list (read_pvs
    'sky': Laguna Seca b1d = the cap, b1e..b21 = the four panels of the panorama, DXT5; b22 the sun flare's star, a
    one-channel quad: not exported, as the stride-12 draw: the sun's occlusion query). Written as FM3's: nodes
    'skydome_<k>' at the origin (the viewer keeps them on its camera), the vertices raised by TrackSettings
    SkyboxHeightOffset, unlit materials with the textures' alpha (RGBA, not a cut-out) and extras fm3_sky_scale /
    fm3_sky_alpha (TrackSettings skyGain: the sky formula texture x (scale + gain x alpha); FM2 has no skyScale: 1),
    sampled clamped (the panels' edges)."""
    import re
    from PIL import Image
    path = os.path.join(work, prefix + 'sky.rmb.bin')
    m = fm2_rmb.load(path) if os.path.exists(path) and pvs.get('sky') else None
    if not m:
        print('sky: none')
        return
    ts = os.path.join(tdir, 'TrackSettings.xml')
    txt = open(ts, errors='replace').read() if os.path.exists(ts) else ''
    mo = re.search(r'SkyboxHeightOffset value="([-0-9.e]+)"', txt)
    lift = float(mo.group(1)) if mo else 0.0
    mo = re.search(r'<skyGain value="([-0-9.e]+)"', txt)
    gain = float(mo.group(1)) if mo else 0.0
    mo = re.search(r'<skyScale value="([-0-9.e]+)"', txt)
    scale = float(mo.group(1)) if mo else 1.0
    G.j['samplers'].append({'magFilter': 9729, 'minFilter': 9987, 'wrapS': 33071, 'wrapT': 33071})
    clamp = len(G.j['samplers']) - 1
    n = 0
    for dr in m['draws']:
        if dr['stride'] != 16 or len(dr['tex']) != 1 or dr['uv0'] is None:
            continue
        k = dr['tex'][0][0]
        if k >= len(pvs['sky']):
            continue
        tid = pvs['textures'][pvs['sky'][k]][0]
        if tex_format(work, tid) in (None, 59, 49, 2):
            continue
        hdr, base = (os.path.join(work, '_0x%08X%s' % (tid, s_)) for s_ in ('.bix', '_B.bix'))
        if not os.path.exists(hdr):
            continue
        img = Image.fromarray(np.asarray(fm3_tex.load_bix(hdr, base if os.path.exists(base) else None), np.uint8), 'RGBA')
        name = 'sky_%08x.png' % tid
        img.save(os.path.join(tex_dir, name))
        G.j['images'].append({'uri': rel + '/' + name})
        G.j['textures'].append({'source': len(G.j['images']) - 1, 'sampler': clamp})
        mat = G.material('fm2_sky_%08x' % tid, texture=len(G.j['textures']) - 1, double=True,
                         extras={'fm3_sky_scale': round(scale, 4), 'fm3_sky_alpha': round(gain, 4)})
        G.j['materials'][mat]['extensions'] = {'KHR_materials_unlit': {}}
        G.j.setdefault('extensionsUsed', [])
        if 'KHR_materials_unlit' not in G.j['extensionsUsed']:
            G.j['extensionsUsed'].append('KHR_materials_unlit')
        T = dr['T']
        used = np.unique(T)
        remap = np.zeros(len(dr['P']), np.int64)
        remap[used] = np.arange(len(used))
        P = dr['P'][used].astype(np.float32) + np.array([0, lift, 0], np.float32)
        UV = (dr['uv0'][used] * 2.0).astype(np.float32)
        G.mesh('skydome_%d' % k, [(P, None, UV, remap[T], mat)])
        n += 1
    print('sky: %d dome meshes (height +%.1f m, scale %.2f, gain %.2f)' % (n, lift, scale, gain))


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
    ap.add_argument('--no-lightmaps', action='store_true', help='as before 2026-12-16: base textures only')
    ap.add_argument('--no-blend', action='store_true', help='terrain: layer A only (no second layer in the lightmap)')
    ap.add_argument('--no-place', action='store_true', help='terrain: UV0 as is (no c_place2d tiling)')
    ap.add_argument('--alpha-any', action='store_true', help='cut-outs by the texture alpha alone (before 2026-12-16)')
    ap.add_argument('--lm-word20', action='store_true', help='lightmaps always at the word at 20 (before 2026-12-16)')
    ap.add_argument('--no-road', action='store_true', help='roads: their flat colour texture only (no grain)')
    ap.add_argument('--no-sky', action='store_true', help='no sky dome')
    ap.add_argument('--no-vs', action='store_true',
                    help='texture coordinates by the vertex layout only (before 2026-12-16: not by the vertex programs)')
    ap.add_argument('--uv-scale', type=float, help='override fm2_rmb.UV_SCALE (tests)')
    a = ap.parse_args()
    if a.uv_scale:
        fm2_rmb.UV_SCALE = a.uv_scale
    tdir = os.path.join(a.media, 'tracks', a.track)
    work = a.work or os.path.join(ROOT, 'work', 'fm2', a.track.lower())
    out = a.out or os.path.join(ROOT, 'frame-ir', 'out', 'imports', 'world', a.track.lower() + '_fm2.gltf')
    extract(os.path.join(tdir, 'bin.zip'), work)
    rib = os.path.join(tdir, 'Ribbon_%02d' % a.ribbon)
    pvs = read_pvs(next(os.path.join(rib, f) for f in os.listdir(rib) if f.lower().endswith('.pvs')))
    print('pvs v%d: %d textures, %d models' % (pvs['version'], len(pvs['textures']), len(pvs['models'])))
    prefix = next(f for f in os.listdir(work) if f.endswith('.00000.rmb.bin'))[:-len('00000.rmb.bin')]
    stx_path = next((os.path.join(work, f) for f in os.listdir(work) if f.lower().endswith('.stx.bin')), None)
    stx = fm3_tex.load_stx(stx_path) if stx_path and not a.no_lightmaps else None
    stx_data = open(stx_path, 'rb').read() if stx else None
    where = assign_atlases(stx, pvs) if stx else {}

    groups = {}  # (tile x, tile z, texture id or -1, lightmap key or None) -> [(P, N, UV, T, lightmap UV or None)]
    uses = {}  # lightmap key -> its UVs stay in 0..1 (packable)
    stats = {'models': 0, 'draws': 0, 'tris': 0, 'skipped': 0, 'notex': 0, 'lit': 0, 'black lm': 0, 'blended': 0,
             'placed': 0, 'placed by texture': 0, 'road': 0, 'lm at word 12': 0, 'base by vs': 0, 'lm by vs': 0}
    seen_place = {}
    lm_cache = {}
    waves = {}  # base texture -> Counter of the normal maps bound with it (the water: shader_water, FM2-IMPORT.md)
    track_light(tdir)
    for mi, tl in enumerate(pvs['models']):
        path = os.path.join(work, '%s%05d.rmb.bin' % (prefix, mi))
        if not os.path.exists(path):
            continue
        m = fm2_rmb.load(path)
        if not m:
            continue
        stats['models'] += 1
        for dr in m['draws']:
            tid, tc = base_bind(dr['tex'], tl, pvs, work)
            # (the water: a model of shader_water (Laguna Seca: one, model 38), its wave normal map bound before the colour;
            # other shaders bind normal maps too (bump: the grey 0x1, 11,600 triangles), so the shader's name decides)
            nm_ = normal_bind(dr['tex'], tl, pvs, work) if tid >= 0 and any('water' in n_.lower() for n_ in m['names']) else -1
            if nm_ >= 0:
                waves.setdefault(tid, collections.Counter())[nm_] += 1
            if tid < 0:
                stats['notex'] += 1
            # (2026-12-16) FM2's model files hold z already as glTF has it (= -game z, FM3's convention): FM2's and FM3's AI lines
            # (Media/AI/Tracks/lagunaseca_00.geo) are the same points to the millimetre, and unflipped the track's surface lies on
            # FM3's line at its height (median 0.01 m); flipped (as before) the scene was mirrored and a live race ran in the
            # paddock. Neither flipped nor rewound: the faces keep their sense.
            P = dr['P'].astype(np.float64)
            T = dr['T']
            T = T[(T[:, 0] != T[:, 1]) & (T[:, 1] != T[:, 2]) & (T[:, 0] != T[:, 2])]
            if len(T) == 0:
                continue
            # (the packed normals at byte 12 / 16 agree with the faces only in part, |cos| 0.83: rebuilt from the faces)
            N = fm2_gltf.vertex_normals(P, T)
            uv = dr['uv0']
            pl = dr['place'].get({1: 36, 2: 72}.get(tc, -1)) if not a.no_place else None
            lk0, le0 = lightmap_of(dr['tex'], tl, pvs, work, where) if stx else (None, None)
            lm_kind = next((k for i, _, k in dr['tex'] if i < len(tl) and le0 is not None and
                            pvs['textures'][tl[i]] is le0), None) if lk0 is not None else None
            vc = vs_coords(dr, tl, tc if tid >= 0 else None, lm_kind) if not a.no_vs else None
            if vc and vc[0] is not None and not dr['place']:
                uv, pl = vc[0], None
                stats['base by vs'] += 1
            gr = road_grain(dr['tex'], tl, pvs, work, tid) if (tid >= 0 and not a.no_road) else None
            if gr is not None:
                # (a road: colour x grain at the world-planar 3.3 m repeat, tid = (grain << 32) | colour)
                uv = np.stack([ROAD_PLANAR * P[:, 0] + 0.5, -ROAD_PLANAR * P[:, 2] + 0.5], 1)
                tid, pl, tc = (gr << 32) | tid, None, 0
                stats['road'] += 1
            if uv is not None and pl is not None:
                uv = uv * np.array([pl[0], pl[2]]) + np.array([pl[1], pl[3]])  # (the terrain's tiling)
                stats['placed'] += 1
                seen_place.setdefault((tid, tc), []).append(pl)
            pend = (tid, tc) if (uv is not None and pl is None and tc in (1, 2) and not a.no_place and
                                 not (vc and vc[0] is not None)) else None
            lk, le = lk0, le0
            src = dr['uv1'] if dr['uv1'] is not None else dr['uv0']
            if vc and vc[1] is not None and not dr['place']:
                src = vc[1]
                stats['lm by vs'] += 1
            elif lk is not None and lightmap_source(dr, lk) == 'w12' and not a.lm_word20:
                src = dr['w12']
                stats['lm at word 12'] += 1
            luv = None
            if lk is not None and src is not None:
                luv = lightmap_uv(lk, le, src)
                vi = np.unique(T)
                if lk not in lm_cache:
                    lm_cache[lk] = load_lightmap(lk, work, stx, stx_data)
                im = lm_cache[lk]
                if im is not None:
                    q = luv[vi]
                    y_ = np.clip((np.mod(q[:, 1], 1) * im.shape[0]).astype(int), 0, im.shape[0] - 1)
                    x_ = np.clip((np.mod(q[:, 0], 1) * im.shape[1]).astype(int), 0, im.shape[1] - 1)
                    if float(im[y_, x_].mean()) < 4:
                        # (a black lightmap: the river's shader (stride 32, 5 textures) does not light by it)
                        lk = luv = None
                        stats['black lm'] += 1
            if lk is not None:
                tb = terrain_blend(dr['tex'], tl, pvs, work) if (lk[0] == 'own' and not a.no_blend) else None
                if tb is not None and tb[1] == tid:
                    lk = ('blend', lk[1]) + tb
                    stats['blended'] += 1
                used = luv[np.unique(T)]
                uses[lk] = uses.get(lk, True) and float(used.min()) >= -0.05 and float(used.max()) <= 1.05
                stats['lit'] += 1
            # (2026-12-17) alpha blending is an opacity too: render states 0x48 / 0x4c (the 360's source / destination
            # blend) = 6 / 7 = SRCALPHA / INVSRCALPHA: the reeds (shader_reeds, texture 0x47a) blend without the alpha
            # test and were drawn as opaque blocks on the lake; they keep their texture's alpha as a cut-out
            blended = dr.get('rs', {}).get(0x48) == 6 and dr.get('rs', {}).get(0x4c) == 7
            if not dr.get('atest') and not blended and tid >= 0 and not a.alpha_any:
                tid |= OPAQUE  # (no alpha test: the texture's alpha is not an opacity; drawn opaque)
            c = P[T].reshape(-1, 3).mean(0)
            key = (int(np.floor(c[0] / TILE)), int(np.floor(c[2] / TILE)), tid, lk)
            groups.setdefault(key, []).append([P, N, uv, T, luv, pend])
            stats['draws'] += 1
            stats['tris'] += len(T)
    # Draws whose placement matrices were not matched (their model's .data has other matrices of that shape too): the
    # tiling the same texture has elsewhere (the commonest), else none.
    for parts in groups.values():
        for q in parts:
            if q[5] is not None:
                c_ = seen_place.get(q[5])
                if c_:
                    pl = max(set(c_), key=c_.count)
                    q[2] = q[2] * np.array([pl[0], pl[2]]) + np.array([pl[1], pl[3]])
                    stats['placed by texture'] += 1
            del q[5:]
    print(stats)

    G = fm2_gltf.Gltf()
    tex_dir = os.path.splitext(out)[0] + '_tex'
    os.makedirs(tex_dir, exist_ok=True)
    rel = os.path.basename(tex_dir)
    lmap = pack_lightmaps(uses, work, stx, stx_data, tex_dir) if uses else {}
    if lmap:
        track_light(tdir, out)
    lm_cache.clear()
    # (groups that differ only by a lightmap packed into the same page merge)
    merged = {}
    for (tx, tz, tid, lk), parts in groups.items():
        lm = lmap.get(lk)
        for P, N, UV, T, luv in parts:
            if lm is not None:
                own_tiled = lm[0].startswith('lm_')
                luv = luv if own_tiled else (np.clip(luv, 0.0, 1.0) * lm[1] + lm[2]).astype(np.float32)
            merged.setdefault((tx, tz, tid, lm[0] if lm else None), []).append((P, N, UV, T, luv if lm else None))
    base = {}
    saved = {}
    for tid in sorted({k[2] for k in merged}):
        t_, g_ = tid & 0xFFFFFFFF, (tid >> 32) & 0xFFFFFF
        if tid < 0:
            base[tid] = None
        elif (t_, g_) in saved:
            base[tid] = saved[(t_, g_)]
        else:
            base[tid] = saved[(t_, g_)] = save_road_texture(work, t_, g_, tex_dir, a.max_tex) if g_ \
                else save_texture(work, t_, tex_dir, a.max_tex)
    mats = {}
    nwater = 0
    for tid, lmn in sorted({(k[2], k[3]) for k in merged}, key=lambda q: (q[0], q[1] or '')):
        lt = G.image(('lm', lmn), rel + '/' + lmn) if lmn else None
        r = base[tid]
        if r is None:
            mats[(tid, lmn)] = G.material('fm2_%x_flat' % (tid & 0xFFFFFFFF), (0.5, 0.5, 0.5, 1), lightmap=lt)
            continue
        name, alpha, mean = r
        alpha = alpha and not tid & OPAQUE
        wv = waves.get(tid & 0xFFFFFFFF) if not (tid >> 32) & 0xFFFFFF else None
        if wv:
            # (2026-12-17) the water (shader_water: its wave normal map bound before the colour): FM3's sea shader in the
            # viewer (extras fm3_water + the normal map), not a lit ground texture (the lake came out light teal)
            nmt = wv.most_common(1)[0][0]
            nr = save_texture(work, nmt, tex_dir, a.max_tex)
            wc = [round(float(c), 3) for c in mean[:3]] if mean is not None else None
            m_ = G.material('fm2_%08x_water' % (tid & 0xFFFFFFFF), texture=G.image(tid & ~OPAQUE, rel + '/' + name),
                            lightmap=lt, extras={'fm3_water': True, **({'fm3_water_col': wc} if wc else {})})
            if nr:
                G.j['materials'][m_]['normalTexture'] = {'index': G.image(('n', nmt), rel + '/' + nr[0])}
            mats[(tid, lmn)] = m_
            nwater += 1
            continue
        mats[(tid, lmn)] = G.material(('fm2_%08x' % (tid & 0xFFFFFFFF)) + ('_road' if (tid >> 32) & 0xFFFFFF else '') + ('_' + os.path.splitext(lmn)[0] if lmn else ''),
                                      texture=G.image(tid & ~OPAQUE, rel + '/' + name), alpha='MASK' if alpha else None,
                                      double=alpha, lightmap=lt)
    print('water materials: %d (wave normal maps %s)' % (nwater, sorted('%x' % k for v in waves.values() for k in v)))
    root = G.node({'name': a.track.lower() + '_fm2'})
    for key in sorted(merged, key=lambda k: (k[0], k[1], k[2], k[3] or '')):
        parts = merged[key]
        lit = key[3] is not None
        Ps, Ns, UVs, Ts, Ls, n = [], [], [], [], [], 0
        for P, N, UV, T, luv in parts:
            Ps.append(P)
            Ns.append(N)
            UVs.append(UV if UV is not None else np.zeros((len(P), 2)))
            Ls.append(luv if luv is not None else np.zeros((len(P), 2), np.float32))
            Ts.append(T + n)
            n += len(P)
        G.mesh('tile_%d_%d_%x%s%s' % (key[0], key[1], key[2] & 0xFFFFFFFF, '_road' if (key[2] >> 32) & 0xFFFFFF else '',
                                      ('_' + os.path.splitext(key[3])[0]) if lit else ''),
               [(np.concatenate(Ps), np.concatenate(Ns), np.concatenate(UVs), np.concatenate(Ts), mats[(key[2], key[3])],
                 np.concatenate(Ls) if lit else None)], parent=root)
    if not a.no_sky:
        export_sky(G, work, prefix, pvs, tdir, tex_dir, rel)
    G.save(out)
    allP = np.concatenate([p[0] for v in groups.values() for p in v])
    print('wrote %s: %d meshes, %d materials; bounds %s .. %s' % (out, len(merged), len(mats), allP.min(0).round(1),
                                                               allP.max(0).round(1)))


if __name__ == '__main__':
    main()
