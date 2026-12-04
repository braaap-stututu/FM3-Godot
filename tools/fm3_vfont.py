"""fm3_vfont.py <Media/UI/Fonts> <out dir> [px_per_em] [--test "TEXT"]: FM3's HUD vector fonts as glyph atlases.

`*_vector_aa.dt` (2026-12-04, worked out from the files; the format family is the one shift-engine documents for
Forza Horizon 1's fonts): a CAFF container ('CAFF21.11.05.0034', .data size at 0x60, .gpu size at 0x88, sections
after the 0x190 header).
  .data: 'vfont\\0' '12.07.06.0035'; u32 at 0x1C = the metrics block P:
    P+0x14 vertex bytes, +0x18 vertex count, +0x1C index count, +0x20 f32 space width (em), +0x24 f32 (14.0),
    +0x28 f32, +0x30.. i32 font units (em 2048 at P+0x50: ascent +0x30, descent +0x34, cap height +0x38 ...);
    P+0x54: 40-byte glyph records: u32 code point, f32 advance (em), u32 flags, u32 vertex byte offset, u32 vertex
    count, u32 first index, u32 triangle count, f32 x offset (the mesh starts at x 0: drawn at pen + offset), f32 0,
    f32 1.
  .gpu: every glyph's vertices (4 big-endian half floats x, y, u, v; em, y up from the baseline), then all u16
    indices (a triangle list, relative to the glyph's first vertex).
Positions: |x|; the sign of x (the same on a triangle's three vertices) is the triangle's side s.
Coverage: inside where s * (u^2 - v) < 0 (curve triangles carry (-1, 1), (0, -1), (1, 1): the curve v = u^2; straight ones
u = 0, v >= 0; v = 0 on the anti-aliasing skirt's outer edge). Rasterized here with 4 x 4 samples a pixel.

Output per font: <out>/<name>.png (RGBA, white with the coverage as alpha) and <name>.json (px_per_em, ascent,
descent, space, glyphs: code -> [x, y, w, h, bearing_x, bearing_y, advance] in pixels; bearing_y from the baseline
up to the image's top). Game data: keep the output out of git (out/hud_fonts).
"""
import json
import os
import struct
import sys
import zlib

import numpy as np


def parse(path):
    d = open(path, 'rb').read()
    if d[:4] != b'CAFF':
        raise ValueError('not CAFF: %s' % path)
    dsize = struct.unpack_from('>I', d, 0x60)[0]
    data, gpu = d[0x190:0x190 + dsize], d[0x190 + dsize:]
    if not data.startswith(b'vfont'):
        raise ValueError('no vfont section: %s' % path)
    p = struct.unpack_from('>I', data, 0x1C)[0]
    vbytes, nvert, nidx = struct.unpack_from('>III', data, p + 0x14)
    space, _f14, _f = struct.unpack_from('>fff', data, p + 0x20)
    units = struct.unpack_from('>9i', data, p + 0x30)
    em = struct.unpack_from('>I', data, p + 0x50)[0] or 2048
    font = {'space': space, 'em': em, 'ascent': units[0] / em, 'descent': units[1] / em, 'units': units, 'glyphs': {}}
    o = p + 0x54
    while o + 40 <= len(data):
        code, adv, flags, voff, vcnt, i0, ntri, xo, z, one = struct.unpack_from('>IfIIIIIfff', data, o)
        if one != 1.0 or code > 0x10FFFF:
            break
        o += 40
        if vcnt == 0 or ntri == 0 or voff + vcnt * 8 > vbytes:
            font['glyphs'][code] = {'advance': adv, 'verts': None, 'tris': None, 'xo': xo}
            continue
        v = np.frombuffer(gpu[voff:voff + vcnt * 8], '>f2').reshape(-1, 4).astype(np.float64)
        if np.abs(v[:, 0]).max() - np.abs(v[:, 0]).min() > 4 * max(adv, 0.25) or np.abs(v[:, :2]).max() > 8:
            # (the space and no-break space carry a placeholder mesh far off the pen, x offset -23 em: drawn as nothing)
            font['glyphs'][code] = {'advance': adv, 'verts': None, 'tris': None, 'xo': xo}
            continue
        idx = np.frombuffer(gpu[vbytes + 2 * i0:vbytes + 2 * (i0 + 3 * ntri)], '>u2').reshape(-1, 3).astype(np.int64)
        font['glyphs'][code] = {'advance': adv, 'verts': v, 'tris': idx, 'xo': xo}
    return font


def raster(g, ppe, ss=4, pad=2):
    """A glyph's coverage image (h, w) float in 0..1 and its box (x0, y1) in em (left, top)."""
    v, t = g['verts'].copy(), g['tris']
    sign = np.where(v[:, 0] < 0, -1.0, 1.0)  # (the x's sign, the same on a triangle's three vertices: its side)
    v[:, 0] = np.abs(v[:, 0])
    x0, x1 = v[:, 0].min(), v[:, 0].max()
    y0, y1 = v[:, 1].min(), v[:, 1].max()
    W = int(np.ceil((x1 - x0) * ppe)) + 2 * pad
    H = int(np.ceil((y1 - y0) * ppe)) + 2 * pad
    S = ppe * ss
    hi = np.zeros((H * ss, W * ss), bool)
    ox, oy = x0 - pad / ppe, y1 + pad / ppe  # the image's top left in em
    for tri in t:
        p = v[tri]
        px = (p[:, 0] - ox) * S - 0.5
        py = (oy - p[:, 1]) * S - 0.5
        bx0, bx1 = max(int(np.floor(px.min())), 0), min(int(np.ceil(px.max())), W * ss - 1)
        by0, by1 = max(int(np.floor(py.min())), 0), min(int(np.ceil(py.max())), H * ss - 1)
        if bx1 < bx0 or by1 < by0:
            continue
        yy, xx = np.mgrid[by0:by1 + 1, bx0:bx1 + 1].astype(np.float64)
        d = (py[1] - py[2]) * (px[0] - px[2]) + (px[2] - px[1]) * (py[0] - py[2])
        if abs(d) < 1e-12:
            continue
        l0 = ((py[1] - py[2]) * (xx - px[2]) + (px[2] - px[1]) * (yy - py[2])) / d
        l1 = ((py[2] - py[0]) * (xx - px[2]) + (px[0] - px[2]) * (yy - py[2])) / d
        l2 = 1 - l0 - l1
        e = -1e-6
        m = (l0 >= e) & (l1 >= e) & (l2 >= e)
        u = l0 * p[0, 2] + l1 * p[1, 2] + l2 * p[2, 2]
        w = l0 * p[0, 3] + l1 * p[1, 3] + l2 * p[2, 3]
        m &= sign[tri[0]] * (u * u - w) < 0
        hi[by0:by1 + 1, bx0:bx1 + 1] |= m
    cov = hi.reshape(H, ss, W, ss).mean((1, 3))
    return cov, ox, oy


def write_png(path, img):
    h, w = img.shape[:2]
    raw = b''.join(b'\0' + img[y].tobytes() for y in range(h))

    def chunk(t, c):
        return struct.pack('>I', len(c)) + t + c + struct.pack('>I', zlib.crc32(t + c) & 0xffffffff)
    with open(path, 'wb') as f:
        f.write(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 6, 0, 0, 0))
                + chunk(b'IDAT', zlib.compress(raw, 6)) + chunk(b'IEND', b''))


def build_atlas(font, ppe, width=2048):
    items = []
    for code, g in sorted(font['glyphs'].items()):
        if g['verts'] is None:
            continue
        cov, ox, oy = raster(g, ppe)
        items.append((code, cov, ox, oy))
    # shelf packing, tallest first
    items.sort(key=lambda it: -it[1].shape[0])
    x = y = shelf = 0
    place = {}
    for code, cov, ox, oy in items:
        h, w = cov.shape
        if x + w > width:
            x, y, shelf = 0, y + shelf + 1, 0
        place[code] = (x, y, w, h, ox, oy, cov)
        x += w + 1
        shelf = max(shelf, h)
    H = y + shelf + 1
    atlas = np.zeros((H, width, 4), np.uint8)
    atlas[:, :, :3] = 255
    meta = {'px_per_em': ppe, 'ascent': font['ascent'] * ppe, 'descent': font['descent'] * ppe,
            'space': font['space'] * ppe, 'glyphs': {}}
    for code, (x, y, w, h, ox, oy, cov) in place.items():
        atlas[y:y + h, x:x + w, 3] = np.clip(cov * 255 + 0.5, 0, 255).astype(np.uint8)
        g = font['glyphs'][code]
        meta['glyphs'][str(code)] = [x, y, w, h, round((ox + g['xo']) * ppe, 2), round(oy * ppe, 2),
                                     round(g['advance'] * ppe, 2)]
    for code, g in font['glyphs'].items():
        if g['verts'] is None:
            meta['glyphs'][str(code)] = [0, 0, 0, 0, 0, 0, round(g['advance'] * ppe, 2)]
    return atlas, meta


def test_string(font, text, ppe):
    """The text set with the fonts' advances (for checking the placement): coverage image."""
    pen, ims = 0.0, []
    a, dsc = font['ascent'], font['descent']
    H = int(np.ceil((a + dsc) * ppe)) + 8
    W = int(np.ceil(sum(font['glyphs'].get(ord(c), {'advance': font['space']})['advance'] for c in text) * ppe)) + 16
    out = np.zeros((H, W))
    for c in text:
        g = font['glyphs'].get(ord(c))
        if g is None:
            pen += font['space']
            continue
        if g['verts'] is not None:
            cov, ox, oy = raster(g, ppe)
            X = int(round((pen + ox + g['xo']) * ppe)) + 8
            Y = int(round((a - oy) * ppe)) + 4
            h, w = cov.shape
            ys, xs = slice(max(Y, 0), min(Y + h, H)), slice(max(X, 0), min(X + w, W))
            out[ys, xs] = np.maximum(out[ys, xs], cov[ys.start - Y:ys.stop - Y, xs.start - X:xs.stop - X])
        pen += g['advance']
    return out


def main():
    src, dst = sys.argv[1], sys.argv[2]
    ppe = float(sys.argv[3]) if len(sys.argv) > 3 and not sys.argv[3].startswith('--') else 96.0  # (--only a,b: those fonts)
    os.makedirs(dst, exist_ok=True)
    test = sys.argv[sys.argv.index('--test') + 1] if '--test' in sys.argv else None
    for fn in sorted(os.listdir(src)):
        if not fn.endswith('_vector_aa.dt'):
            continue
        if '--only' in sys.argv and fn[:-len('_vector_aa.dt')] not in sys.argv[sys.argv.index('--only') + 1].split(','):
            continue
        name = fn[:-len('_vector_aa.dt')]
        font = parse(os.path.join(src, fn))
        if test:
            img = test_string(font, test, ppe)
            rgba = np.zeros(img.shape + (4,), np.uint8)
            rgba[:, :, :3] = 255
            rgba[:, :, 3] = 255
            rgba[:, :, :3] = (255 - img[:, :, None] * 255).astype(np.uint8)
            write_png(os.path.join(dst, '%s_test.png' % name), rgba)
            continue
        atlas, meta = build_atlas(font, ppe)
        write_png(os.path.join(dst, name + '.png'), atlas)
        with open(os.path.join(dst, name + '.json'), 'w', newline='\n') as f:
            json.dump(meta, f)
        print('%s: %d glyphs, atlas %d x %d' % (name, len(meta['glyphs']), atlas.shape[1], atlas.shape[0]))


if __name__ == '__main__':
    main()
