r"""cockpit_parts.py: each cockpit material's mean brightness in the game's in-car picture and in Godot's (2026-12-04
night), from an ID render (world_view FM3_COCKPIT_ID=1: each cockpit surface one flat colour, its log lines
"cockpit id r g b: <mesh> surface <s> <material> <texture>").

    python tools/research/cockpit_parts.py <id.png> <id viewer log> <game.png> <godot.png> [<godot2.png> ...]

Prints per material (pixels >= 0.2% of the frame): its share of the frame, the game's mean and each picture's mean
(0..255, the mean of r, g, b), as in LIVE.md's part tables.
"""
import os
import re
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from lmcompare import read_png  # noqa: E402  (any PNG filter, (h, w, 3) float)


def main():
    if len(sys.argv) < 5:
        print(__doc__)
        return 2
    idimg = read_png(sys.argv[1]).astype(np.int32)
    ids = {}
    for line in open(sys.argv[2], errors='replace'):
        m = re.search(r'cockpit id (\d+) (\d+) (\d+): (\S+) surface \d+ (\S+)', line)
        if m:
            ids[(int(m.group(1)), int(m.group(2)), int(m.group(3)))] = m.group(5) or m.group(4)
    pics = [read_png(p) for p in sys.argv[3:]]
    h, w = idimg.shape[:2]
    for i, p in enumerate(pics):
        if p.shape[:2] != (h, w):  # (nearest resample to the ID picture's size)
            ys = (np.arange(h) * p.shape[0] // h)
            xs = (np.arange(w) * p.shape[1] // w)
            pics[i] = p[ys][:, xs]
    names = [os.path.basename(p) for p in sys.argv[3:]]
    print('%-34s %6s  ' % ('material', 'share') + '  '.join('%8s' % n[-14:-4] for n in names))
    by_mat = {}
    for col, mat in ids.items():
        mask = np.all(idimg == np.array(col), axis=2)  # (exact: unique colours, FM3_NO_EXPOSURE=1)
        by_mat[mat] = by_mat.get(mat, np.zeros((h, w), bool)) | mask
    for mat, mask in sorted(by_mat.items(), key=lambda kv: -kv[1].sum()):
        n = int(mask.sum())
        if n < 0.002 * h * w:
            continue
        print('%-34s %5.1f%%  ' % (mat[:34], 100.0 * n / (h * w)) + '  '.join('%8.1f' % p[mask].mean() for p in pics))


if __name__ == '__main__':
    sys.exit(main())
