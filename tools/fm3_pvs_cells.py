"""fm3_pvs_cells.py: the game's visibility cells for the viewer (2026-12-06, the PVS experiment; LIVE.md).

    python tools/fm3_pvs_cells.py <scene.gltf> <Media/Tracks/<Track>> <out/world/ailines.json> [--radius 25]
        [--spread 1] [--max-spread 3] [--no-order] [--order-spread 2] [--behind-m 400]

Reads <scene>_pvsnodes.json and <scene>_pvsboxes.json (fm3_track_export.py: per glTF node, per layout, the .pvs
instances it holds, "always" for world-space files and crowds; per layout, each instance's x / z box from its placed
geometry) and each layout's .pvs cells (fm3_pvs.py: per cell the instances visible from it), and writes
<scene>_pvs.json for world_view.gd (FM3_PVS=1):
  {"nodes": [names], "layouts": {"<NN>": {"points": [[x, z], ...], "cell": [key per point, -1 = off], "keys": [[cell,
   spread], ...], "hide": [[node indices] per key]}}}
The .pvs does not say where a cell is (FM3-FORMATS.md, Visibility cells). The cells follow the lap, so each point of the
layout's AI line (fm3_ailines.py, glTF x / z) gets the cell holding the most of the instances whose boxes are within
--radius m of it (instances in every cell left aside), widened by neighbours (--spread .. --max-spread, the lap wraps)
until the range holds every one of them; a point no range covers is off (all shown). An object's levels of detail are
instances at one place and the exporter keeps the nearest only, while a far cell lists the far level: each instance
counts as seen in every cell that lists any level at its place (without that, far buildings went missing). hide[key]:
the layout's nodes none of whose instances that range sees. By default the cells are one pass round the lap (each
point's cell the previous one's or 1..2 further, the sequence holding the most of the near instances); a point whose
near instances no range of its cell holds (a layout passing the same hill twice: CrownJewel 02, 300 of 721 points)
takes its cell +-2 (--order-spread): checked in pictures, what is near and not in the cell is not seen from there.
--no-order: each point on its own, and such points off.
Each range also keeps the cells covering --behind-m metres of the lap behind it, at most 1/12 of the cells (the mirrors,
a look back: Le Mans' long straights lost a far row of trees in a backward view without it).
"""
import glob
import json
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fm3_pvs  # noqa: E402


def main():
    scene, track_dir, ail = sys.argv[1], sys.argv[2], sys.argv[3]
    radius = float(sys.argv[sys.argv.index('--radius') + 1]) if '--radius' in sys.argv else 25.0
    spread = int(sys.argv[sys.argv.index('--spread') + 1]) if '--spread' in sys.argv else 1
    max_spread = int(sys.argv[sys.argv.index('--max-spread') + 1]) if '--max-spread' in sys.argv else 3
    order = '--no-order' not in sys.argv
    behind_m = float(sys.argv[sys.argv.index('--behind-m') + 1]) if '--behind-m' in sys.argv else 400.0
    order_spread = int(sys.argv[sys.argv.index('--order-spread') + 1]) if '--order-spread' in sys.argv else 2
    base = os.path.splitext(scene)[0]
    pn = json.load(open(base + '_pvsnodes.json'))
    bx = json.load(open(base + '_pvsboxes.json'))
    names = sorted(pn)
    lines = json.load(open(ail))
    track = os.path.basename(os.path.normpath(track_dir)).lower()
    out = {'nodes': names, 'radius': radius, 'spread': spread, 'behind_m': behind_m, 'layouts': {}}
    for f in sorted(glob.glob(os.path.join(track_dir, 'Ribbon_*', '*.pvs'))):
        lay = int(os.path.basename(os.path.dirname(f)).split('_')[1])
        line = lines.get('%s_%02d' % (track, lay))
        if line is None:
            print('layout %02d: no AI line, left out' % lay)
            continue
        p = fm3_pvs.parse(open(f, 'rb').read())
        ins = p['instances']
        C = len(p['cells'])
        if C < 3:
            print('layout %02d: %d cells, left out' % (lay, C))
            continue
        M = np.zeros((C, len(ins)), bool)
        for c, cell in enumerate(p['cells']):
            M[c, cell['instances']] = True
        # An object's levels of detail are instances at one place (flags bits 12-13); the exporter keeps the nearest
        # only, but a far cell lists the far level: each instance counts as seen where any level at its place is.
        place = {}
        for k, i in enumerate(ins):
            place.setdefault(tuple(round(float(x), 1) for x in i['pos']), []).append(k)
        n_lod = 0
        for ks in place.values():
            if len(ks) > 1 and len(set((ins[k]['flags'] >> 12) & 3 for k in ks)) > 1 and np.abs(ins[ks[0]]['pos']).sum() > 1e-3:
                u = M[:, ks].any(1)
                M[:, ks] = u[:, None]
                n_lod += 1
        boxes = bx.get(str(lay), {})
        B = np.full((len(ins), 4), np.nan)
        for k, b in boxes.items():
            B[int(k)] = b
        use = ~np.isnan(B[:, 0]) & ~M.all(0)
        A = np.array(line, float)
        # (the cells' share of the lap behind the camera kept as well: what the mirrors and a look back see; Le Mans' long
        # straights lost a far row of trees in a backward view without it)
        lap_m = float(np.hypot(*np.diff(A, axis=0).T).sum())
        behind = min(int(np.ceil(C * behind_m / max(lap_m, 1.0))), max(1, C // 12))  # (at most 1/12 of the lap: short laps)
        N = len(A)
        F = np.zeros((N, C))
        NEAR = []
        for i, q in enumerate(A):
            dx = np.maximum(np.maximum(B[:, 0] - q[0], q[0] - B[:, 2]), 0.0)
            dz = np.maximum(np.maximum(B[:, 1] - q[1], q[1] - B[:, 3]), 0.0)
            near = np.nonzero(use & (np.hypot(dx, dz) < radius))[0]
            NEAR.append(near)
            if len(near):
                F[i] = M[:, near].mean(1)
        if order:
            # (--order) the cells as one pass round the lap: each point's cell the previous one's or 1..2 further,
            # the sequence holding the most of the points' near instances (dynamic programming)
            best = np.full((N, C), -1e9)
            back = np.zeros((N, C), int)
            best[0] = F[0]
            for i in range(1, N):
                for st in (0, 1, 2):
                    pr = np.roll(best[i - 1], st)
                    bt = pr > best[i]
                    best[i] = np.where(bt, pr, best[i])
                    back[i] = np.where(bt, (np.arange(C) - st) % C, back[i])
                best[i] += F[i]
            c = int(best[-1].argmax())
            path = [c]
            for i in range(N - 1, 0, -1):
                c = int(back[i][c])
                path.append(c)
            path = path[::-1]
        keys, key_of, cell_of, n_off, n_trust = [], {}, [], 0, 0
        for i in range(N):
            near = NEAR[i]
            if len(near) == 0 and not order:
                cell_of.append(cell_of[-1] if cell_of else -1)
                continue
            b = path[i] if order else int(F[i].argmax())
            k = None
            for sp in range(spread, max_spread + 1):
                if len(near) == 0 or M[[(b + d) % C for d in range(-sp, sp + 1)]][:, near].any(0).all():
                    k = (b, sp)
                    break
            if k is None and order:
                k = (b, order_spread)  # (the lap's order trusted: what is near and not seen from there is behind something)
                n_trust += 1
            if k is None:
                n_off += 1
                cell_of.append(-1)
                continue
            if k not in key_of:
                key_of[k] = len(keys)
                keys.append(k)
            cell_of.append(key_of[k])
        hide = []
        for b, sp in keys:
            vis = M[[(b + d) % C for d in range(-sp - behind, sp + 1)]].any(0)  # (+ --behind cells: what a mirror sees)
            h = []
            for k, nm in enumerate(names):
                e = pn[nm]
                if 'always' in e or str(lay) not in e:
                    continue
                if not vis[e[str(lay)]].any():
                    h.append(k)
            hide.append(h)
        n_lay = sum(1 for nm in names if str(lay) in pn[nm] and 'always' not in pn[nm])
        hp = [len(hide[c]) if c >= 0 else 0 for c in cell_of]
        print('layout %02d: %d cells, %d line points (%d with PVS off: no cell range covers what is near; %d by the lap order), %d of its nodes '
              'by instances; hidden per point median %d (%d..%d); cell ranges %s' % (
                  lay, C, len(A), n_off, n_trust, n_lay, np.median(hp), min(hp), max(hp),
                  sorted(set(sp for _, sp in keys))))
        print('  (%d cells behind kept: up to %.0f m of a %.0f m lap, at most 1/12 of its cells)' % (behind, behind_m, lap_m))
        out['layouts'][str(lay)] = {'points': np.round(A, 2).tolist(), 'cell': cell_of, 'keys': keys, 'hide': hide}
    with open(base + '_pvs.json', 'w', newline='\n') as fo:
        json.dump(out, fo)
    print('wrote', base + '_pvs.json')


if __name__ == '__main__':
    main()
