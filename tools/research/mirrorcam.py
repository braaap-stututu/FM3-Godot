"""mirrorcam.py <cap.txt>: the game's mirror camera against its main view, from a capture with REGPU_TRACE_VC=1
(mirrorcam.ps1; LIVE.md "The mirrors as the game draws them"). The track draws keep world -> clip in vc128-131 in both
passes; the rear pass is the 384 x 128 scissor. Prints both cameras, the mirror's offset in the main view's screen
axes (right, up, back; the main pass reaches the screen turned 180 deg) and the mirror draws' u ranges (c181-186)."""
import re
import sys

import numpy as np


def load(path):
    cur, d = None, {}
    for ln in open(path, encoding='utf-8', errors='replace'):
        m = re.search(r'draw #(\d+) vs (\w+) ps (\w+).*?scissor (\S+)', ln)
        if m:
            cur = int(m.group(1))
            d[cur] = {'vs': m.group(2)[:8], 'ps': m.group(3)[:8], 'sc': m.group(4), 'c': {}, 'line': ln}
            continue
        m = re.search(r'\s((?:pc|vc)\d+) = (.*)', ln)
        if m and cur is not None:
            vals = []
            for x in m.group(2).replace('(read)', '').split():
                try:
                    vals.append(float(x))
                except ValueError:
                    vals.append(float('nan'))
            d[cur]['c'][m.group(1)] = vals
    return d


def vp(dr):
    c = dr['c']
    if all(f'vc{i}' in c for i in range(128, 132)):
        return np.array([c[f'vc{i}'][:4] for i in range(128, 132)])


def cam(P):
    c = np.linalg.solve(P[[0, 1, 3], :3], -P[[0, 1, 3], 3])
    w = np.linalg.norm(P[3, :3])
    return c, P[3, :3] / w, P[0, :3] / np.linalg.norm(P[0, :3]), P[1, :3] / np.linalg.norm(P[1, :3]), \
        2 * np.degrees(np.arctan(w / np.linalg.norm(P[0, :3]))), 2 * np.degrees(np.arctan(w / np.linalg.norm(P[1, :3])))


def main():
    d = load(sys.argv[1])
    mir = [n for n in d if d[n]['sc'] == '0,0-384,128' and vp(d[n]) is not None and np.linalg.norm(vp(d[n])[3, :3]) > 0.5]
    main_ = [n for n in d if d[n]['sc'].startswith('0,0-1280,720') and vp(d[n]) is not None
             and np.linalg.norm(vp(d[n])[3, :3]) > 0.5 and d[n]['vs'] in {d[k]['vs'] for k in mir}]
    if not mir or not main_:
        print('no rear pass / main pass track draws with vc128-131')
        return 1
    cm, fm, rm, um, hm, vm = cam(vp(d[mir[0]]))
    c0, f0, r0, u0, h0, v0 = cam(vp(d[main_[0]]))
    print('main  pos', c0.round(3), 'fwd', f0.round(4), 'fov h %.2f v %.2f' % (h0, v0))
    print('rear  pos', cm.round(3), 'fwd', fm.round(4), 'fov h %.2f v %.2f' % (hm, vm), 'fwd . main fwd %.4f' % (fm @ f0))
    off = cm - c0
    # (the main pass is turned 180 deg on its way to the screen: screen right = -clip right, screen up = -clip up)
    print('offset in the main view (screen right, up, back): %.3f %.3f %.3f' % (-(off @ r0), -(off @ u0), -(off @ f0)))
    for n in sorted(d):
        if '384x128' in d[n]['line'] and d[n]['sc'].startswith('0,0-1280'):
            us = {k: v[0] for k, v in d[n]['c'].items() if k in ('pc181', 'pc182', 'pc183', 'pc184', 'pc185', 'pc186')}
            print('mirror draw', n, d[n]['ps'], us)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
