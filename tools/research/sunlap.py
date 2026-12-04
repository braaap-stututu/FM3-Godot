"""sunlap.py: turn FM3's camera toward the sun during an AI-driven lap and capture a frame where the game draws its sun
glow (2026-12-04; the grids never show it unoccluded: LIVE.md "The sun glow"). Run by sunlap.ps1 (it boots the game
with FM3_AI_PLAYER, FM3_LIVE, the constants traced, and picks the bumper view); this script then:

  - reads the live camera stream (UDP 7342, live_listen.py's packets) for the player view's forward direction,
  - turns the right stick (the debug server's `env FM3_LOOK_STICK x,y`, TCP 7341) so the view faces the sun's bearing
    (the stick's angle a looks a degrees around the car; the error is fed back, its sign learned),
  - when the sun is within --tol degrees of the view's centre line and inside its height, captures a frame (`capture`,
    `wait 3`) and reads the game log's occlusion query ("answer passed N covered M"): N > 0 = the glow is drawn.

    python sunlap.py --sun <x,y,z ShadowLightDirection> --log <fm3.log> --out <dir> [--seconds 300] [--tol 6]

Writes <out>/sunlap-<k>.log (the capture's lines) and sunlap-<k>.png (the game's picture) for each capture, and prints
each query's result. Stops at the first frame with samples passed, or after --seconds.
"""
import argparse
import math
import os
import re
import socket
import struct
import time

import numpy as np

FMT = '<4sIII16ffId'


class Debug:
    def __init__(self, port=7341):
        self.s = socket.create_connection(('127.0.0.1', port), timeout=90)
        self.f = self.s.makefile('rw', newline='\n')

    def cmd(self, c):
        self.f.write(c + '\n')
        self.f.flush()
        return self.f.readline().strip()


def camera(view):
    v = np.array(view, np.float64).reshape(4, 4)
    right, up, fwd = v[:3, 0], v[:3, 1], v[:3, 2]
    c = -(right * v[3, 0] + up * v[3, 1] + fwd * v[3, 2])
    return c, right, up, fwd


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--sun', required=True)
    ap.add_argument('--log', required=True)
    ap.add_argument('--out', required=True)
    ap.add_argument('--seconds', type=float, default=300)
    ap.add_argument('--tol', type=float, default=6.0)
    ap.add_argument('--port', type=int, default=7342)
    ap.add_argument('--min_frac', type=float, default=0.06)
    a = ap.parse_args()
    to_sun = -np.array([float(x) for x in a.sun.split(',')])
    to_sun /= np.linalg.norm(to_sun)
    os.makedirs(a.out, exist_ok=True)
    u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    u.bind(('127.0.0.1', a.port))
    u.settimeout(1.0)
    dbg = Debug()
    size = struct.calcsize(FMT)
    stick, sign, last_err = 0.0, 1.0, None
    counts = {}
    t0 = time.time()
    caps = 0
    next_turn = 0.0
    cooldown = 0.0
    next_status = 0.0
    while time.time() - t0 < a.seconds:
        try:
            pkt = u.recv(4096)
        except socket.timeout:
            continue
        if len(pkt) < size:
            continue
        if pkt[:4] != b'FM3C':
            continue  # (the camera packets only: FM3W / FM3K / the cars' packets share the port)
        magic, ver, seq, director, *rest = struct.unpack(FMT, pkt[:size])
        if ver != 1:
            continue
        view, fov = rest[:16], rest[16]
        counts[director] = counts.get(director, 0) + 1
        if director != max(counts, key=counts.get):
            continue  # (the player view: the most frequent director)
        c, right, up, fwd = camera(view)
        # (which way the camera looks)
        look = fwd  # (+fwd: a capture with -fwd faced away from the sun, the hills lit from the front)
        hz = np.array([look[0], 0.0, look[2]])
        sz = np.array([to_sun[0], 0.0, to_sun[2]])
        hz /= max(np.linalg.norm(hz), 1e-9)
        sz /= max(np.linalg.norm(sz), 1e-9)
        err = math.degrees(math.atan2(np.cross(hz, sz)[1], float(hz @ sz)))  # (bearing of the sun from the view, deg)
        el_sun = math.degrees(math.asin(max(-1.0, min(1.0, to_sun[1]))))
        el_cam = math.degrees(math.asin(max(-1.0, min(1.0, look[1]))))
        half_v = math.degrees(fov) / 2 if fov < 3.2 else fov / 2  # (radians or degrees)
        now = time.time() - t0
        if now >= next_status:
            print('t %.0f s: camera packets %s, sun %.1f deg off the view (elevation sun %.1f, camera %.1f, half height %.1f), '
                  'stick %.0f deg, sign %+.0f' % (now, counts, err, el_sun, el_cam, half_v, stick, sign), flush=True)
            next_status = now + 5
        if abs(err) < a.tol and abs(el_sun - el_cam) < half_v - 2 and now > cooldown:
            caps += 1
            # (2026-12-04 night) the stream's camera at the capture (game space, the view looks along +fwd), to render
            # ours from it: sunlap-<k>.cam.json
            import json
            json.dump({'pos': c.tolist(), 'right': right.tolist(), 'up': up.tolist(), 'fwd': fwd.tolist(), 'fov': fov,
                       'view': list(view)}, open(os.path.join(a.out, 'sunlap-%d.cam.json' % caps), 'w'))
            before = sum(1 for _ in open(a.log, errors='replace'))
            dbg.cmd('env FM3_FREEZE_TIME 1')
            time.sleep(1.5)
            dbg.cmd('shot %s' % os.path.join(a.out, 'sunlap-%d.png' % caps))
            dbg.cmd('capture')
            dbg.cmd('wait 3')
            time.sleep(4)
            lines = open(a.log, errors='replace').read().splitlines()[before:]
            open(os.path.join(a.out, 'sunlap-%d.log' % caps), 'w').write('\n'.join(lines))
            q = [l for l in lines if 'occlusion query' in l and 'answer passed' in l]
            res = [(int(m.group(1)), int(m.group(2))) for l in q
                   for m in [re.search(r'answer passed (\d+) covered (\d+)', l)] if m]
            print('t %.0f s: capture %d, sun %.1f deg off the view, %.1f deg above its centre; queries %s' % (
                now, caps, err, el_sun - el_cam, res), flush=True)
            # (the game draws its glow only above 5% of the sun visible: the glow's c1.x; stop above --min_frac)
            if any(c_ > 0 and p_ / c_ >= a.min_frac for p_, c_ in res):
                print('the sun glow is drawn in capture %d' % caps, flush=True)
                # (2026-12-04 night) still frozen: two more captures of the same moment with longer waits (the glow's
                # draw follows the previous frame's query; the first such capture ended mid-frame, 1,540 draws)
                for extra in ('b', 'c'):
                    before = sum(1 for _ in open(a.log, errors='replace'))
                    dbg.cmd('capture')
                    dbg.cmd('wait 8')
                    time.sleep(10)
                    lines = open(a.log, errors='replace').read().splitlines()[before:]
                    open(os.path.join(a.out, 'sunlap-%d%s.log' % (caps, extra)), 'w').write('\n'.join(lines))
                    print('  capture %d%s: %d lines' % (caps, extra, len(lines)), flush=True)
                dbg.cmd('env FM3_FREEZE_TIME 0')
                break
            dbg.cmd('env FM3_FREEZE_TIME 0')
            cooldown = time.time() - t0 + 8
            continue
        if now >= next_turn:
            # (feedback: move the stick by the error; learn the sign if the error grows)
            if last_err is not None and abs(err) > abs(last_err) + 5 and abs(last_err) > 10:
                sign = -sign
            last_err = err
            stick = (stick + sign * err * 0.8 + 180) % 360 - 180
            r = math.radians(stick)
            dbg.cmd('env FM3_LOOK_STICK %d,%d' % (int(32767 * math.sin(r)), int(32767 * math.cos(r))))
            next_turn = now + 0.5
    print('done: %d captures in %.0f s' % (caps, time.time() - t0), flush=True)


if __name__ == '__main__':
    main()
