"""Compare gt4_tex's decoding of the course's Tex1 sets with the textures the game's GS emulation made.

Input: a folder from a hidden run with GT4_PRIMLOG=<t> GT4_PRIMLOG_FRAMES=1 GT4_PRIMLOG_TEX=1 (gt4pc's
gs_renderer.cpp: gt4.log 'primlog:' lines with tbp / psm / size / 'tex N', the next line's CBP / CSA, and
primtex_<frame>_<N>.png, the texture as decoded there), and the RAM dump of a race on the same course.
Every course texture entry whose TEX0 (TBP, PSM, size, CBP, CSA) a logged run used is compared: mean
|difference| per channel of RGB (ours halved back: gt4_tex doubles texels as the GS's modulate does).
Usage: python gt4_texcheck.py <primlog folder> <ram.bin>
"""
import glob
import os
import re
import struct
import sys

import numpy as np
from PIL import Image

import gt4_tex
import gt4_track

RAM_BASE = gt4_track.RAM_BASE


def logged(folder):
    """{tex number: (tbp, psm, w, h, cbp, csa)} from gt4.log."""
    out = {}
    last = None
    for line in open(os.path.join(folder, 'gt4.log'), errors='replace'):
        m = re.search(r'primlog: .* tme 1 tbp (\d+) tbw (\d+) psm ([0-9A-F]+) tw (\d+) th (\d+) tex (-?\d+)', line)
        if m:
            last = (int(m[1]), int(m[3], 16), int(m[4]), int(m[5]), int(m[6]))
            continue
        m = re.search(r'tex0 cbp ([0-9A-F]+) cpsm [0-9A-F]+ csm \d csa (\d+)', line)
        if m and last:
            tbp, psm, w, h, n = last
            out[n] = (tbp, psm, w, h, int(m[1], 16), int(m[2]))
            last = None
    return out


def main():
    folder, ram = sys.argv[1], sys.argv[2]
    d = open(ram, 'rb').read()
    mdls = gt4_track.find_course(d)
    w = struct.unpack_from('<20I', d, mdls)
    lst = struct.unpack_from('<I', d, w[17] - RAM_BASE)[0] - RAM_BASE
    ours = {}
    for k in range(6):
        t = struct.unpack_from('<I', d, lst + 4 * k)[0] - RAM_BASE
        ents, _ = gt4_tex.tex1(d, t, RAM_BASE)
        imgs = gt4_tex.decode_set(d, t, RAM_BASE)
        for i, ((t0, _), (img, _)) in enumerate(zip(ents, imgs)):
            key = (t0 & 0x3FFF, (t0 >> 20) & 63, 1 << ((t0 >> 26) & 15), 1 << ((t0 >> 30) & 15),
                   (t0 >> 37) & 0x3FFF, (t0 >> 56) & 31)
            ours.setdefault(key, (k, i, img))
    frames = sorted(glob.glob(os.path.join(folder, 'primtex_*_*.png')))
    seen = set()
    rows = []
    for n, key in sorted(logged(folder).items()):
        if key not in ours or key in seen:
            continue
        f = [p for p in frames if p.endswith('_%d.png' % n)]
        if not f:
            continue
        seen.add(key)
        k, i, img = ours[key]
        g = np.asarray(Image.open(f[0]).convert('RGBA'), float)
        if img is None or g.shape[:2] != img.shape[:2]:
            rows.append((k, i, key, None, os.path.basename(f[0])))
            continue
        o = img[..., :3].astype(float) / 2
        diff = np.abs(np.minimum(g[..., :3], 127.5) - o).mean()
        rows.append((k, i, key, diff, os.path.basename(f[0])))
    for k, i, key, diff, f in rows:
        print('set %d entry %2d psm %X %dx%d: %s  (%s)' % (k, i, key[1], key[2], key[3],
                                                          'size differs' if diff is None else 'mean |diff| %.1f' % diff, f))


if __name__ == '__main__':
    main()
