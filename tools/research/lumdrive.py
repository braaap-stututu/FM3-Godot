"""lumdrive.py <log of lumdrive.ps1> <shot prefix> <scene>_track.json [cockpit]: the game's W / L against its scene's mean, over time."""
import json, re, sys
import numpy as np
from PIL import Image
t = json.load(open(sys.argv[3]))['Tone']
lim = t['cockpit_lum' if len(sys.argv) > 4 else 'lum']
sim = None; last = None
for m in re.finditer(r'shot (\d+) ([\d.]+)', open(sys.argv[1], errors='replace').read().replace('\0', '')):
    try:
        a = np.asarray(Image.open('%s%s.png' % (sys.argv[2], m[1])).convert('RGB'), float) / 255
    except OSError:
        continue
    h, w = a.shape[:2]
    o = a[int(h * .95):-4, int(w * .97):-4].mean() / 4  # (the patch lands bottom right)
    W = 0.1 / o
    d, l = t['dark'][2] / 255, t['light'][2] / 255
    k = (W + 0.0006 - d) / (l - d)
    L = (lim[0] + k * (lim[1] - lim[0])) / 255
    b = a[:int(h * .9)]
    mean = float((b @ [.2126, .7152, .0722]).mean() * 4)
    s = float(m[2])
    sim = mean if sim is None else sim + (1 - (1 - t['delay']) ** ((s - last) * 60)) * (mean - sim)
    last = s
    print('%6.2f s  scene %.3f  W %.3f  k %5.2f  L %.3f  simulated %.3f' % (s, mean, W, k, L, sim))
