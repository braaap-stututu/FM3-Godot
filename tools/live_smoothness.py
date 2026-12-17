"""How smooth the live viewer's motion was: reads world_view.gd --live-log <csv> (time, camera xyz, followed car xyz).

    python tools/live_smoothness.py [--window S] <csv> [<csv> ...]

--window S also reports every S seconds of the run on its own line.

Per file, over the frames where the camera moved overall (the race running):
  frozen frames     viewer frames that show no camera motion (the same game frame twice: judder)
  step jitter       |step(i) - step(i-1)| / mean step: the distance moved per shown frame, as seen at a fixed refresh
                    (what the eye sees; steady motion: near 0)
  speed jitter      |speed(i) - speed(i-1)| / mean speed, speed = step / the logged frame time (includes the viewer's
                    own scheduling noise in the times)
  car shake         change of the car-to-camera offset per viewer frame, cm (median, p95): for a camera that follows the car
  car motion change the change of that per-frame offset change (a second difference), cm: steady motion = 0 for any camera,
                    also a still one the car drives past (the post-race camera's "car shake" of ~10-15 cm is its motion)
"""
import sys

import numpy as np


def load(path):
    # (whole lines only: the viewer may be stopped in the middle of one)
    rows = [l.split(',') for l in open(path).read().splitlines()]
    # (7 columns; 13 since 2026-12-17: + the followed car's forward and up axes)
    n = 13 if any(len(r) == 13 for r in rows) else 7
    return np.array([[float(x) for x in r] for r in rows if len(r) == n and all(r)], dtype=np.float64).reshape(-1, n)


def report(path, d=None):
    if d is None:
        d = load(path)
    if len(d) < 30:
        print(f'{path}: {len(d)} frames, too few')
        return
    t, cam, car = d[:, 0], d[:, 1:4], d[:, 4:7]
    step = np.linalg.norm(np.diff(cam, axis=0), axis=1)
    dt = np.diff(t)
    speed = step / np.maximum(dt, 1e-6)
    moving = speed > 1.0  # m/s (frames of a running race)
    # keep the stretch where the race runs (from the first to the last moving frame)
    idx = np.nonzero(moving)[0]
    if len(idx) < 30:
        print(f'{path}: the camera hardly moved')
        return
    a, b = idx[0], idx[-1]
    sp, st, dtt = speed[a:b + 1], step[a:b + 1], dt[a:b + 1]
    frozen = int(np.sum(st < 1e-5))
    mean = float(np.mean(sp))
    jit = np.abs(np.diff(sp)) / mean * 100
    # What the eye sees at a fixed refresh: how much the distance moved changes from one shown frame to the next
    # (independent of the logged times, which carry the viewer's own scheduling noise).
    stj = np.abs(np.diff(st)) / max(float(np.mean(st)), 1e-9) * 100
    off = car[a:b + 2] - cam[a:b + 2]
    shake = np.linalg.norm(np.diff(off, axis=0), axis=1) * 100
    # (2026-12-17) the car's motion as seen from the camera, for any camera: how much the car-to-camera offset's change
    # per frame changes (a second difference, scaled to the median frame time): 0 for steady motion, also when the
    # camera stands still and the car drives past (the post-race camera), which "car shake" counts as shake
    vv = np.diff(off, axis=0) / np.maximum(np.diff(t[a:b + 2]), 1e-6)[:, None]
    seen = np.linalg.norm(np.diff(vv, axis=0), axis=1) * float(np.median(dtt)) * 100
    print(f'{path}: {b - a + 1} frames at {1 / np.median(dtt):.0f} fps, mean speed {mean:.1f} m/s; frozen frames {frozen} '
          f'({100 * frozen / (b - a + 1):.1f}%); step jitter median {np.median(stj):.1f}%, p95 {np.percentile(stj, 95):.1f}%; '
          f'speed jitter median {np.median(jit):.1f}%, p95 {np.percentile(jit, 95):.1f}%; '
          f'car shake median {np.median(shake):.2f} cm, p95 {np.percentile(shake, 95):.2f} cm; car motion change (any camera) '
          f'median {np.median(seen):.3f} cm, p95 {np.percentile(seen, 95):.3f}, p99 {np.percentile(seen, 99):.3f} cm')
    if d.shape[1] >= 13:
        # (2026-12-17) the car body's turning as shown: the angle its forward / up axis turns per viewer frame, and how
        # much that changes from one frame to the next (steady turning: near 0; old rows held then caught up: spikes)
        for nm, sl in (('forward', slice(7, 10)), ('up', slice(10, 13))):
            v = d[a:b + 2, sl]
            v = v / np.maximum(np.linalg.norm(v, axis=1, keepdims=True), 1e-9)
            ang = np.degrees(np.arccos(np.clip(np.sum(v[1:] * v[:-1], axis=1), -1, 1)))
            jj = np.abs(np.diff(ang))
            print(f'    car {nm} axis: turn per frame median {np.median(ang):.3f} deg; its change frame to frame median '
                  f'{np.median(jj):.4f} deg, p95 {np.percentile(jj, 95):.4f}, p99 {np.percentile(jj, 99):.4f} deg; '
                  f'frames without a turn {100 * np.mean(ang < 1e-4):.1f}%')


args = sys.argv[1:]
window = 0.0
if args[:1] == ['--window']:
    window, args = float(args[1]), args[2:]
for p in args:
    report(p)
    if window > 0:
        d = load(p)
        t0 = d[0, 0]
        k = 0
        while t0 + k * window < d[-1, 0]:
            part = d[(d[:, 0] >= t0 + k * window) & (d[:, 0] < t0 + (k + 1) * window)]
            report(f'  {k * window:4.0f}-{(k + 1) * window:3.0f} s', part)
            k += 1
