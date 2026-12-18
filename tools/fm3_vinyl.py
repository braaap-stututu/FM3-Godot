"""FM3's vinyl shapes (Media/Livery/vinyls/*.carbin, 800) as PNG masks for the Godot paint booth (2026-12-18).

    python tools/fm3_vinyl.py <Media/Livery/vinyls> out/booth/vinyls [--size 512]

A vinyl is a small flat mesh (decoded from the files): bounds, then per mesh a length-prefixed name ("A_01"), u32 2,
u32 vertex count, u32 stride (36: position xyz, uv, normal, u32 colour; some 72), the vertices, then index blocks
(u32 3 = triangle strip, u32 count, u32 2 = 16-bit, the indices; 0xFFFF restarts the strip). Each shape is drawn white
on transparent, fitted into the square with its aspect kept (4 x 4 samples a pixel). Game data: out/ only.
Writes <out>/<name>.png and <out>/index.json ({name: [w, h] of the shape's bounds}).
"""
import json
import os
import struct
import sys
import zlib

import numpy as np


def meshes(b):
    """[(positions (n, 2), triangles (m, 3))] of every mesh found in a vinyl file."""
    out = []
    p = 0
    while p < len(b) - 16:
        L = struct.unpack_from('>I', b, p)[0]
        if 1 <= L <= 48 and p + 4 + L + 12 <= len(b):
            nm = b[p + 4:p + 4 + L]
            if all(48 <= c < 123 for c in nm) and nm[:1].isalpha():
                two, nv, st = struct.unpack_from('>III', b, p + 4 + L)
                if two == 2 and 3 <= nv <= 200000 and st % 4 == 0 and 20 <= st <= 128 and p + 16 + L + nv * st <= len(b):
                    o = p + 16 + L
                    # (2026-12-18) the header's stride is the vertex size for plain shapes (A_01: 36), but text meshes
                    # (K_03 "Text01") hold 40-byte vertices starting 4 bytes on (a u32 1 first): read with 36 their
                    # positions came out NaN / 6e36 and the rasteriser filled the whole square. Take the first layout
                    # whose positions are all finite and sane.
                    P = None
                    for skip, st2 in ((0, st), (4, st + 4), (0, st + 4), (4, st)):
                        if o + skip + nv * st2 > len(b):
                            continue
                        Q = np.array([struct.unpack_from('>2f', b, o + skip + k * st2) for k in range(nv)], dtype=np.float64)
                        if np.isfinite(Q).all() and np.abs(Q).max() < 100.0:
                            P, o = Q, o + skip + nv * st2
                            break
                    if P is None:
                        p += 1
                        continue
                    tris = []
                    q = o
                    # the mesh's index blocks: until the next mesh's name record or the end
                    while q < len(b) - 12:
                        t, n, sz = struct.unpack_from('>III', b, q)
                        if t == 3 and sz == 2 and 3 <= n <= 20 * nv and q + 12 + 2 * n <= len(b):
                            idx = struct.unpack_from('>%dH' % n, b, q + 12)
                            ok = [x for x in idx if x != 0xFFFF]
                            if ok and max(ok) < nv:
                                strip = []
                                for x in idx + (0xFFFF,):
                                    if x == 0xFFFF:
                                        for k in range(len(strip) - 2):
                                            tris.append(strip[k:k + 3])
                                        strip = []
                                    else:
                                        strip.append(x)
                                q += 12 + 2 * n
                                continue
                        # stop at the next name record (another mesh)
                        L2 = struct.unpack_from('>I', b, q)[0]
                        if 1 <= L2 <= 48 and q + 4 + L2 + 12 <= len(b) and struct.unpack_from('>I', b, q + 4 + L2)[0] == 2 \
                                and all(48 <= c < 123 for c in b[q + 4:q + 4 + L2]):
                            break
                        q += 1
                    if tris:
                        out.append((P, np.array(tris, dtype=np.int64)))
                    p = q
                    continue
        p += 1
    return out


def raster(ms, size, ss=4):
    allp = np.concatenate([m[0] for m in ms])
    lo, hi = allp.min(0), allp.max(0)
    ext = float(max(hi - lo)) or 1.0
    n = size * ss
    img = np.zeros((n, n), np.uint8)
    off = (ext - (hi - lo)) / 2.0
    for P, T in ms:
        Q = (P - lo + off) / ext * (n - 1)
        Q[:, 1] = (n - 1) - Q[:, 1]
        for a, b_, c in T:
            p0, p1, p2 = Q[a], Q[b_], Q[c]
            x0, x1 = int(max(0, np.floor(min(p0[0], p1[0], p2[0])))), int(min(n - 1, np.ceil(max(p0[0], p1[0], p2[0]))))
            y0, y1 = int(max(0, np.floor(min(p0[1], p1[1], p2[1])))), int(min(n - 1, np.ceil(max(p0[1], p1[1], p2[1]))))
            if x1 < x0 or y1 < y0:
                continue
            xs, ys = np.meshgrid(np.arange(x0, x1 + 1) + 0.5, np.arange(y0, y1 + 1) + 0.5)
            d = (p1[1] - p2[1]) * (p0[0] - p2[0]) + (p2[0] - p1[0]) * (p0[1] - p2[1])
            if abs(d) < 1e-12:
                continue
            w0 = ((p1[1] - p2[1]) * (xs - p2[0]) + (p2[0] - p1[0]) * (ys - p2[1])) / d
            w1 = ((p2[1] - p0[1]) * (xs - p2[0]) + (p0[0] - p2[0]) * (ys - p2[1])) / d
            inside = (w0 >= 0) & (w1 >= 0) & (w0 + w1 <= 1)
            img[y0:y1 + 1, x0:x1 + 1][inside] = 255
    a = img.reshape(size, ss, size, ss).mean((1, 3)).astype(np.uint8)
    return a, (hi - lo).tolist()


def write_png(path, alpha):
    h, w = alpha.shape
    rgba = np.zeros((h, w, 4), np.uint8)
    rgba[..., :3] = 255
    rgba[..., 3] = alpha
    raw = b''.join(b'\x00' + rgba[y].tobytes() for y in range(h))

    def chunk(t, d):
        return struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d) & 0xffffffff)
    open(path, 'wb').write(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 6, 0, 0, 0))
                           + chunk(b'IDAT', zlib.compress(raw, 6)) + chunk(b'IEND', b''))


def main():
    a = sys.argv[1:]
    if len(a) < 2:
        print(__doc__)
        return 2
    src, dst = a[0], a[1]
    size = int(a[a.index('--size') + 1]) if '--size' in a else 512
    os.makedirs(dst, exist_ok=True)
    index, bad = {}, []
    for f in sorted(os.listdir(src)):
        if not f.lower().endswith('.carbin'):
            continue
        name = f[:-7].lower()
        try:
            ms = meshes(open(os.path.join(src, f), 'rb').read())
            if not ms:
                bad.append(name)
                continue
            alpha, ext = raster(ms, size)
            write_png(os.path.join(dst, name + '.png'), alpha)
            index[name] = ext
        except Exception as e:  # (a file this reader does not take yet)
            bad.append('%s (%s)' % (name, e))
    with open(os.path.join(dst, 'index.json'), 'w', newline='\n') as fo:
        json.dump(index, fo)
    print('%d vinyls -> %s; not read: %d %s' % (len(index), dst, len(bad), bad[:10]))
    return 0


if __name__ == '__main__':
    sys.exit(main())
