"""The track's shade map (2026-12-01): the brightness of the track's own lightmap under any point, seen from above, for
the cars' sun term (the game's trackLightmapSampler, fetch 10 of the paint and cockpit shaders).

The game renders, each frame, the track surfaces around the player from above into a 256 x 256 target with their
lightmaps (a capture on CrownJewel's grid: draws #563-567, t7 = the track lightmaps, resolved to 150EA000), projects
it onto the cars (vc11-13) and remaps it by TrackSettings TrackLightMapParams DarkPoint / LightPoint (a smoothstep);
the paint takes min(that, its shadow) on the sun and the highlights. Here the same from the exported scene: every lit
surface facing up (normal y > 0.5) is sampled at <= half a cell and kept per cell in two layers (the highest surface
and the highest one at least LAYER_GAP below it: the road under a bridge keeps its own shade).

Output beside the scene: <scene>_shade.json {cell, tile, tiles: [[tx, tz], ...], dark, light} and <scene>_shade.bin:
per tile (in that order) tile x tile cells of u8 top value, u8 low value (the top one where there is no lower layer;
255 for a cell without a surface), i16 top height, i16 low height (decimetres, -32768 = none), each array whole in turn (values row-major z then x). Coordinates are the scene's (glTF) x / z.
"""
import json
import os

import numpy as np

LAYER_GAP = 2.5
NONE_H = -32768


def _samples(P, T, cell):
    """Barycentric sample points of the triangles T over vertices P: (vertex weights (s, 3), triangle index (s,))."""
    a, b, c = P[T[:, 0]], P[T[:, 1]], P[T[:, 2]]
    e = np.maximum.reduce([np.linalg.norm((b - a)[:, [0, 2]], axis=1), np.linalg.norm((c - b)[:, [0, 2]], axis=1),
                           np.linalg.norm((a - c)[:, [0, 2]], axis=1)])
    k = np.clip(np.ceil(e / (0.5 * cell)), 1, 192).astype(np.int64)
    ws, ti = [], []
    for kk in np.unique(k):
        idx = np.nonzero(k == kk)[0]
        if kk == 1:
            lat = np.array([[1 / 3, 1 / 3, 1 / 3]])
        else:
            i, j = np.meshgrid(np.arange(kk + 1), np.arange(kk + 1), indexing='ij')
            m = (i + j) <= kk
            u, v = i[m] / kk, j[m] / kk
            lat = np.stack([1 - u - v, u, v], 1)
        ws.append(np.tile(lat, (len(idx), 1)))
        ti.append(np.repeat(idx, len(lat)))
    return np.concatenate(ws), np.concatenate(ti)


def build(groups, tex_out, out_base, read_rgba, dark=0.3, light=0.5, cell=0.5, tile=64, lines=None, near=100.0):  # (0.5 m cells since 2026-12-14: the light edges run across the cars, per pixel)
    """groups: the exporter's {(name, base png, lightmap png, family): [(P, T, uv, luv, rec, ex), ...]} (lightmaps not
    yet in atlas pages); read_rgba(path) -> (h, w, 4) uint8 or None. Writes <out_base>_shade.json / .bin.
    Kept: the tiles with any cell darker than LightPoint (a missing tile reads as fully lit, the viewer's default) and,
    with lines (the track's AI lines, (n, 2) x / z each), within `near` m of one (cars drive there): Autopark 155 ->
    a few MB, the Nordschleife 114."""
    imgs = {}
    keys, hs, vs = [], [], []
    for key, parts in groups.items():
        lm = key[2]
        if lm is None or key[0].endswith('#sky'):
            continue
        if lm not in imgs:
            imgs[lm] = read_rgba(os.path.join(tex_out, lm))
        img = imgs[lm]
        if img is None:
            continue
        lum = img[..., :3].astype(np.float32).mean(2)
        ih, iw = lum.shape
        for q in parts:
            P, T, luv = q[0], q[1], q[3]
            if luv is None or len(T) == 0:
                continue
            T = np.asarray(T).reshape(-1, 3)
            a, b, c = P[T[:, 0]], P[T[:, 1]], P[T[:, 2]]
            n = np.cross(b - a, c - a)
            nl = np.linalg.norm(n, axis=1)
            up = np.abs(n[:, 1]) > 0.5 * np.maximum(nl, 1e-9)
            if not up.any():
                continue
            Tu = T[up]
            w, ti = _samples(P, Tu, cell)
            tri = Tu[ti]
            pos = (w[:, :, None] * P[tri]).sum(1)
            uv = (w[:, :, None] * luv[tri]).sum(1) % 1.0
            px = np.clip((uv[:, 0] * iw).astype(np.int64), 0, iw - 1)
            py = np.clip((uv[:, 1] * ih).astype(np.int64), 0, ih - 1)
            cx = np.floor(pos[:, 0] / cell).astype(np.int64)
            cz = np.floor(pos[:, 2] / cell).astype(np.int64)
            hb = np.floor(pos[:, 1] / LAYER_GAP).astype(np.int64)
            # reduce within the part: one sample per (cell, height bucket), the highest, the bucket's mean value
            k3 = (cx + (1 << 20)) * (1 << 21) * (1 << 12) + (cz + (1 << 20)) * (1 << 12) + (hb + 2048)
            order = np.argsort(k3, kind='stable')
            k3s = k3[order]
            first = np.r_[True, k3s[1:] != k3s[:-1]]
            gid = np.cumsum(first) - 1
            val = lum[py, px][order]
            hh = pos[:, 1][order]
            ng = gid[-1] + 1
            vsum = np.bincount(gid, val, ng)
            cnt = np.bincount(gid, None, ng)
            hmax = np.full(ng, -1e9)
            np.maximum.at(hmax, gid, hh)
            keys.append(k3s[first])
            hs.append(hmax)
            vs.append(vsum / cnt)
    if not keys:
        print('shade map: no lit surfaces')
        return None
    k3 = np.concatenate(keys)
    h = np.concatenate(hs)
    v = np.concatenate(vs)
    ck = k3 // (1 << 12)  # the cell
    # per cell: the highest sample, then the highest at least LAYER_GAP below it
    order = np.lexsort((-h, ck))
    ck, h, v = ck[order], h[order], v[order]
    first = np.r_[True, ck[1:] != ck[:-1]]
    gid = np.cumsum(first) - 1
    top_h = h[first]
    top_v = v[first]
    cells = ck[first]
    below = h < top_h[gid] - LAYER_GAP
    low_h = np.full(len(cells), np.nan)
    low_v = np.zeros(len(cells))
    bi = np.nonzero(below)[0]
    if len(bi):
        g2 = gid[bi]
        f2 = np.r_[True, g2[1:] != g2[:-1]]  # (sorted by height within a cell: the first below is the highest)
        low_h[g2[f2]] = h[bi[f2]]
        low_v[g2[f2]] = v[bi[f2]]
    cx = cells // (1 << 21) - (1 << 20)
    cz = cells % (1 << 21) - (1 << 20)
    tx, tz = np.floor_divide(cx, tile), np.floor_divide(cz, tile)
    tkey = tx * (1 << 24) + tz
    # (the tiles worth keeping: some shade in them (below LightPoint, either layer), near an AI line when given)
    shade_c = (top_v < light * 255.0) | (~np.isnan(low_h) & (low_v < light * 255.0))
    keep_t = np.unique(tkey[shade_c])
    if lines:
        L = np.concatenate([np.asarray(l_, np.float64).reshape(-1, 2) for l_ in lines if len(l_)])
        kt_x, kt_z = np.floor_divide(keep_t, 1 << 24), keep_t % (1 << 24)
        kt_x = np.where(kt_z >= (1 << 23), kt_x + 1, kt_x)
        kt_z = np.where(kt_z >= (1 << 23), kt_z - (1 << 24), kt_z)
        cxz = np.stack([(kt_x + 0.5) * tile * cell, (kt_z + 0.5) * tile * cell], 1)
        ok = np.zeros(len(keep_t), bool)
        for i0 in range(0, len(L), 2048):
            seg = L[i0:i0 + 2048]
            d2 = ((cxz[:, None, :] - seg[None, :, :]) ** 2).sum(2).min(1)
            ok |= d2 < (near + tile * cell) ** 2
        keep_t = keep_t[ok]
    sel = np.isin(tkey, keep_t)
    n_all = len(cells)
    cells, top_h, top_v, low_h, low_v = cells[sel], top_h[sel], top_v[sel], low_h[sel], low_v[sel]
    cx, cz, tx, tz, tkey = cx[sel], cz[sel], tx[sel], tz[sel], tkey[sel]
    if not len(cells):
        print('shade map: no shade near the track')
        return None
    tiles, tinv = np.unique(tkey, return_inverse=True)
    nt = len(tiles)
    lx, lz = cx - tx * tile, cz - tz * tile
    li = tinv * tile * tile + lz * tile + lx
    tv = np.full(nt * tile * tile, 255, np.uint8)  # (cells without a surface: open, as a missing tile)
    lv = np.full(nt * tile * tile, 255, np.uint8)
    th = np.full(nt * tile * tile, NONE_H, np.int16)
    lh = np.full(nt * tile * tile, NONE_H, np.int16)
    tv[li] = np.clip(np.round(top_v), 0, 255).astype(np.uint8)
    th[li] = np.clip(np.round(top_h * 10), -32767, 32767).astype(np.int16)
    has = ~np.isnan(low_h)
    lv[li] = tv[li]  # (no lower layer: the top one, so a window read from the low array is right everywhere)
    lv[li[has]] = np.clip(np.round(low_v[has]), 0, 255).astype(np.uint8)
    lh[li[has]] = np.clip(np.round(low_h[has] * 10), -32767, 32767).astype(np.int16)
    blob = bytearray()
    T2 = tile * tile
    for t in range(nt):
        s = slice(t * T2, (t + 1) * T2)
        blob += tv[s].tobytes() + lv[s].tobytes() + th[s].astype('<i2').tobytes() + lh[s].astype('<i2').tobytes()
    ttx, ttz = tiles // (1 << 24), tiles % (1 << 24)
    ttx = np.where(ttz >= (1 << 23), ttx + 1, ttx)
    ttz = np.where(ttz >= (1 << 23), ttz - (1 << 24), ttz)
    with open(out_base + '_shade.bin', 'wb') as f:
        f.write(bytes(blob))
    with open(out_base + '_shade.json', 'w', newline='\n') as f:
        json.dump({'cell': cell, 'tile': tile, 'dark': dark, 'light': light, 'layer_gap': LAYER_GAP,
                   'tiles': [[int(a), int(b)] for a, b in zip(ttx, ttz)]}, f)
    print(f'shade map: {len(cells)} of {n_all} cells ({int(has.sum())} with a lower layer) in {nt} tiles of {tile} m, '
          f'{len(blob) // 1024} KB')
    return out_base + '_shade.json'


def sample(json_path, P):
    """The shade map's lightmap value (0..1) at points P (n, 3) in the scene's x / y / z (2026-12-04, the decals' light):
    the cell's top layer, or its lower one when the point lies below the top by more than half LAYER_GAP; 1 where the
    map has no tile (open ground: the map keeps only tiles with some shade)."""
    meta = json.load(open(json_path))
    cell, tile = float(meta['cell']), int(meta['tile'])
    blob = np.fromfile(json_path[:-len('.json')] + '.bin', np.uint8)
    T2 = tile * tile
    per = T2 * 6  # (u8 top, u8 low, i16 top height, i16 low height)
    index = {(int(a), int(b)): i for i, (a, b) in enumerate(meta['tiles'])}
    P = np.asarray(P, np.float64)
    out = np.ones(len(P), np.float32)
    cx = np.floor(P[:, 0] / cell).astype(np.int64)
    cz = np.floor(P[:, 2] / cell).astype(np.int64)
    tx, tz = np.floor_divide(cx, tile), np.floor_divide(cz, tile)
    for (a, b), i in index.items():
        m = (tx == a) & (tz == b)
        if not m.any():
            continue
        base = i * per
        tv = blob[base:base + T2]
        lv = blob[base + T2:base + 2 * T2]
        th = blob[base + 2 * T2:base + 4 * T2].view('<i2')
        li = (cz[m] - b * tile) * tile + (cx[m] - a * tile)
        top_h = th[li].astype(np.float64) / 10.0
        use_low = (th[li] != NONE_H) & (P[m, 1] < top_h - LAYER_GAP / 2)
        v = np.where(use_low, lv[li], tv[li]).astype(np.float32)
        out[m] = np.where(v >= 255, 1.0, v / 255.0)
    return out
