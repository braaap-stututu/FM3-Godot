"""frame_log.py: the hitches and the camera's steadiness from world_view.gd's frame log (FM3_FRAME_LOG=<csv>, 2026-12-20).

    python tools/frame_log.py <csv> [<csv> ...] [--slow 1.6] [--list 12]

Frames: the time between frame starts, where the slow ones (over --slow x the median) spent it (script, draw, the rest = present /
engine / waiting) and how regularly they come. Clock: how far the moment shown moves each frame against the time that passed.
Camera: what the eye follows in the cockpit is mostly its turning. Per frame the turn and the move; "jerk" = the change from one
frame's to the next's beyond the race's own (a second difference, as a fixed refresh shows it), in pixels at the picture's centre
(2560 wide, 51 degrees high) for the turn, and in mm for the move.
"""
import os
import sys

import numpy as np

PX_PER_RAD = 1440 / 2 / np.tan(np.radians(51.3) / 2)


def pct(v, ps=(50, 95, 99, 99.9)):
    return ' / '.join(f'{np.percentile(v, p):.3g}' for p in ps)


def main():
    a = sys.argv[1:]
    opt = lambda k, d: float(a[a.index(k) + 1]) if k in a else d  # noqa: E731
    slow_k, nlist = opt('--slow', 1.6), int(opt('--list', 12))
    files = [x for i, x in enumerate(a) if not x.startswith('--') and (i == 0 or not a[i - 1].startswith('--'))]
    for f in files:
        d = np.loadtxt(f, delimiter=',')
        d = d[d[:, 31] > 0.5] if (d[:, 31] > 0.5).mean() > 0.5 else d  # (the in-car frames, when most are)
        t, script, pre, post, npk = d[:, 0], d[:, 1], d[:, 2], d[:, 3], d[:, 4]
        now, off, delay, newest = d[:, 6], d[:, 7], d[:, 8], d[:, 9]
        cam, bx, by, bz = d[:, 10:13], d[:, 13:16], d[:, 16:19], d[:, 19:22]
        dt = np.diff(t) * 1000
        med = np.median(dt)
        # this frame's draw is in the next row (recorded before it happened)
        draw = np.clip((post[1:] - pre[1:]) * 1000, 0, None)
        rest = dt - script[:-1] - draw
        print(f'== {f}: {len(d)} frames, {t[-1] - t[0]:.1f} s, median {med:.2f} ms ({1000 / med:.0f} fps)')
        print(f'frame ms p50/95/99/99.9 {pct(dt)} max {dt.max():.1f};  script {pct(script)};  draw {pct(draw)};  rest {pct(rest)}')
        s = np.nonzero(dt > slow_k * med)[0]
        big = {'script': 0, 'draw': 0, 'rest': 0}
        base = (np.median(script), np.median(draw), np.median(rest))
        for i in s:
            x = (script[i] - base[0], draw[i] - base[1], rest[i] - base[2])
            big[('script', 'draw', 'rest')[int(np.argmax(x))]] += 1
        sec = t[-1] - t[0]
        print(f'slow frames (> {slow_k} x): {len(s)} = {len(s) / sec:.1f} a second; mostly in {big}; over 10 ms: {(dt > 10).sum()}, over 20: {(dt > 20).sum()}')
        if len(s) > 5:
            gaps = np.diff(t[s]) * 1000
            h, e = np.histogram(gaps, bins=np.arange(0, 1050, 10))
            print('  gaps between them, ms:', ', '.join(f'{e[k]:.0f}+ x{h[k]}' for k in np.argsort(-h)[:5] if h[k]))
        if os.path.exists(f + '.gpu.csv'):
            # (<csv>.gpu.csv: Godot's own render times, the card's some frames late, so as distributions)
            g = np.loadtxt(f + '.gpu.csv', delimiter=',', ndmin=2)
            if len(g):
                setup, mcpu, mgpu, ocpu, ogpu, dc, ob, pr, nv = (g[:, k] for k in range(1, 10))
                print(f'render ms p50/95/99: setup {pct(setup, (50, 95, 99))}; main view cpu {pct(mcpu, (50, 95, 99))} gpu {pct(mgpu, (50, 95, 99))}; '
                      f'other views ({np.median(nv):.0f}) cpu {pct(ocpu, (50, 95, 99))} gpu {pct(ogpu, (50, 95, 99))}')
                gpu = mgpu + ogpu
                print(f'  the card {np.median(gpu):.2f} ms a frame against a frame of {med:.2f} = {np.median(gpu) / med:.0%} busy; '
                      f'draw calls {pct(dc, (50, 95))}, objects {pct(ob, (50, 95))}, primitives {np.median(pr) / 1e6:.2f} M')
        notes = {}
        if os.path.exists(f + '.slow.txt'):
            for l in open(f + '.slow.txt'):
                if ' ' in l:
                    notes[round(float(l.split()[0]), 4)] = l.split(': ', 1)[-1].strip()
        for i in s[np.argsort(-dt[s])][:nlist]:
            print(f'   {t[i] - t[0]:6.2f} s {dt[i]:6.1f} ms: script {script[i]:.1f} draw {draw[i]:.1f} rest {rest[i]:.1f} packets {npk[i]:.0f}  {notes.get(round(t[i], 4), "")[:150]}')
        shown = now - off - delay
        ds = np.diff(shown) * 1000
        do = np.diff(off) * 1000
        print(f'the moment shown moves a frame: p1/50/99 {pct(ds, (1, 50, 99))} ms; change frame to frame (median, p95, p99) {pct(np.abs(np.diff(ds)), (50, 95, 99))} ms; of it the clock estimate {pct(np.abs(do), (50, 95, 99))} ms; backwards {(ds < 0).sum()}')
        print(f'past the newest step: {pct((shown - newest) * 1000, (1, 50, 99))} ms')
        # the turn from frame to frame in the camera's own axes: yaw (about y), pitch (about x)
        yaw = np.einsum('ij,ij->i', bz[1:], bx[:-1]) * PX_PER_RAD
        pitch = np.einsum('ij,ij->i', bz[1:], by[:-1]) * PX_PER_RAD
        ok = (dt[1:] < 3 * med) & (dt[:-1] < 3 * med)
        jy, jp = np.abs(np.diff(yaw))[ok], np.abs(np.diff(pitch))[ok]
        print(f'camera turn jerk, pixels a frame: yaw p50/95/99/99.9 {pct(jy)}; pitch {pct(jp)}  (turn itself yaw {pct(np.abs(yaw), (50, 95))})')
        mv = np.diff(cam, axis=0)
        st = np.linalg.norm(mv, axis=1)
        jm = np.linalg.norm(np.diff(mv, axis=0), axis=1)[ok] * 1000
        print(f'camera move {np.median(st) * 1000:.0f} mm a frame, jerk mm {pct(jm)} = {np.percentile(jm, 95) / max(np.median(st) * 1000, 1e-6):.1%} at p95; standing frames {(st < 1e-5).mean():.2%}')


if __name__ == '__main__':
    main()
