"""Replay recorded loose-object moves (tools/live_props.py --out) to a viewer, without the game: a still camera ("FM3V", looking
from --eye to --at, game space) at 60 frames a second and the recorded "FM3O" entries on their own times.

    python tools/live_props_replay.py <props.json> --eye x,y,z --at x,y,z [--seconds 30] [--hold s] [--track TestTrackinfield --ribbon 00]
(--hold: after s seconds of the recording, stay at that moment)
"""
import argparse
import json
import socket
import struct
import time

import numpy as np


def view(eye, at):
    e, a = np.array(eye), np.array(at)
    f = (a - e) / np.linalg.norm(a - e)
    r = np.cross([0, 1, 0], f)
    r /= np.linalg.norm(r)
    u = np.cross(f, r)
    m = np.zeros((4, 4))
    m[:3, 0], m[:3, 1], m[:3, 2] = r, u, f
    m[3] = [-e @ r, -e @ u, -e @ f, 1]
    return m.ravel()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('json')
    ap.add_argument('--eye', required=True)
    ap.add_argument('--at', required=True)
    ap.add_argument('--seconds', type=float, default=30)
    ap.add_argument('--hold', type=float, default=1e9)
    ap.add_argument('--port', type=int, default=7342)
    ap.add_argument('--track', default='TestTrackinfield')
    ap.add_argument('--ribbon', default='00')
    a = ap.parse_args()
    rows = json.load(open(a.json))
    t0, s = rows[0][0], socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    to = ('127.0.0.1', a.port)
    v = view([float(x) for x in a.eye.split(',')], [float(x) for x in a.at.split(',')])
    start, k, seq, cur, full = time.perf_counter(), 0, 0, {}, 0.0
    while (now := time.perf_counter() - start) < a.seconds:
        seq += 1
        s.sendto(struct.pack('<4sIII16ffId', b'FM3V', 1, seq, 1, *v, 0.85, 0x82001C74, now), to)
        new = {}
        while k < len(rows) and rows[k][0] - t0 <= min(now - 1.0, a.hold):
            cur[rows[k][1]] = new[rows[k][1]] = rows[k]
            k += 1
        fl = now - full >= 0.5
        if fl:
            new, full = cur, now
            s.sendto(struct.pack('<4sI32s8sd', b'FM3T', 1, a.track.encode(), a.ribbon.encode(), now), to)
        if new or fl:
            b = struct.pack('<4s5Id', b'FM3O', 1, seq, 45, len(new), 3 if fl else 0, now)
            for r in new.values():
                b += struct.pack('<2I24f', r[1], r[2], *r[3], *r[4])
            s.sendto(b, to)
        time.sleep(max(0.0, seq / 60 - (time.perf_counter() - start)))


if __name__ == '__main__':
    main()
