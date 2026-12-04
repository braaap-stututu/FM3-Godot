"""lmcompare.py <tex-name.png> <track tex folder> [...]: a lightmap read from the running game (captex.ps1 +
captex_decode.py) against the exported textures of that track: finds the file texture of the same size that matches
best (correlation), then fits runtime = a * file + b per channel (texels where the runtime is below white) and prints
the means and percentiles (2026-12-04: New York's road lightmap is lifted at load, ~+0.1, Ladera's is not).
"""
import glob
import os
import struct
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'live'))
import numpy as np


def read_png(path):
    import zlib
    data = open(path, 'rb').read()
    w, h = struct.unpack('>II', data[16:24])
    depth, ctype = data[24], data[25]
    i, idat = 8, b''
    while i < len(data):
        n = struct.unpack('>I', data[i:i + 4])[0]
        if data[i + 4:i + 8] == b'IDAT':
            idat += data[i + 8:i + 8 + n]
        i += 12 + n
    ch = {6: 4, 2: 3, 0: 1}[ctype]
    raw = zlib.decompress(idat)
    stride = w * ch
    out = np.zeros((h, stride), np.int32)
    prev = np.zeros(stride, np.int32)
    p = 0
    for y in range(h):
        f = raw[p]
        line = np.frombuffer(raw[p + 1:p + 1 + stride], np.uint8).astype(np.int32)
        p += 1 + stride
        if f == 0:
            cur = line
        elif f == 2:
            cur = (line + prev) & 255
        else:  # (sub / average / paeth: per byte)
            cur = np.zeros(stride, np.int32)
            for x in range(stride):
                a = cur[x - ch] if x >= ch else 0
                b = prev[x]
                c = prev[x - ch] if x >= ch else 0
                if f == 1:
                    pr = a
                elif f == 3:
                    pr = (a + b) // 2
                else:
                    pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                    pr = a if pa <= pb and pa <= pc else (b if pb <= pc else c)
                cur[x] = (line[x] + pr) & 255
        out[y] = cur
        prev = cur
    img = out.reshape(h, w, ch).astype(np.float64)
    return img[:, :, :3] if ch >= 3 else np.repeat(img, 3, 2)


def png_size(path):
    with open(path, 'rb') as fh:
        return struct.unpack('>II', fh.read(24)[16:24])


def main():
    rt = read_png(sys.argv[1])
    h, w = rt.shape[:2]
    best = None
    for folder in sys.argv[2:]:
        for p in glob.glob(os.path.join(folder, '*.png')):
            if png_size(p) != (w, h):
                continue
            f = read_png(p)
            c = np.corrcoef(f.mean(2).ravel(), rt.mean(2).ravel())[0, 1]
            if best is None or c > best[0]:
                best = (c, p, f)
    if best is None:
        sys.exit('no %d x %d texture in %s' % (w, h, sys.argv[2:]))
    c, p, f = best
    print('%s: best file %s (corr %.3f), mean |d| %.1f' % (os.path.basename(sys.argv[1]), os.path.basename(p), c,
                                                         np.abs(f - rt).mean()))
    print('  file mean %s  runtime mean %s' % (f.mean((0, 1)).round(1), rt.mean((0, 1)).round(1)))
    for ch in range(3):
        x, y = f[:, :, ch].ravel() / 255, rt[:, :, ch].ravel() / 255
        m = y < 0.995
        a, b = np.linalg.lstsq(np.stack([x[m], np.ones(m.sum())], 1), y[m], rcond=None)[0]
        print('  ch%d: runtime = %.3f * file + %.3f  (%.1f%% white in runtime, %.1f%% in file)' % (
            ch, a, b, 100 * (~m).mean(), 100 * (x >= 0.995).mean()))
    for q in (5, 25, 50, 75, 95):
        print('  p%-2d file %s runtime %s' % (q, np.percentile(f.reshape(-1, 3), q, 0).round(0),
                                            np.percentile(rt.reshape(-1, 3), q, 0).round(0)))


if __name__ == '__main__':
    main()
