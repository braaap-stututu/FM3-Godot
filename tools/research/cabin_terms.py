"""The cabin's light, highlight and texture, the game's shader terms against ours, material by material (2026-12-12,
live_track.ps1 -Cabin with the variants id / d1 / d2 / d3):
    python tools/research/cabin_terms.py <out/live/tracks/name>
Reads <name>-c1..c3.png (the game: light / 2, highlight, texture x its scale), <name>-d1..d3-godot.png (ours, FM3_POST_VIEW=2
with FM3_CABIN_DBG=1..3) and the ID picture <name>-id-godot.png with its log."""
import re
import sys

import numpy as np
from PIL import Image

n = sys.argv[1]
W, H = 1280, 720


def pic(f):
    return np.asarray(Image.open(f).convert('RGB').resize((W, H), Image.NEAREST), float)


ids = {}
for line in open(n + '-id-godot.log', errors='replace'):
    m = re.search(r'cockpit id (\d+) (\d+) (\d+): (\S+) surface \d+ (\S+)', line)
    if m:
        ids[tuple(int(v) for v in m.groups()[:3])] = m[4].split('_cockpit_')[-1].rsplit('_', 1)[0]
idp = pic(n + '-id-godot.png').astype(int)
game = [pic('%s-c%d.png' % (n, t)) / 255 * (2, 1, 1)[t - 1] for t in (1, 2, 3)]
ours = [pic('%s-d%d-godot.png' % (n, t)) / 255 * (2, 1, 1)[t - 1] for t in (1, 2, 3)]
by = {}
for c, name in ids.items():
    by.setdefault(name, np.zeros((H, W), bool))
    by[name] |= (abs(idp - np.array(c)) <= (0, 3, 4)).all(2)  # (the windscreen's glass over it shifts green and blue a little)
print('%-34s %6s | %-31s | %-15s | %s' % ('material', 'pixels', 'light: game, ours, |diff|', 'highlight', 'texture'))
for name, m in sorted(by.items(), key=lambda kv: -kv[1].sum()):
    if m.sum() < 300:
        continue
    r = []
    for g, o in zip(game, ours):
        r.append('%.3f %.3f %.3f' % (g[m].mean(), o[m].mean(), abs(g[m].mean(1) - o[m].mean(1)).mean()))
    print('%-34s %6d | %s' % (name, m.sum(), ' | '.join(r)))
