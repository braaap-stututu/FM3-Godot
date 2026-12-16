"""A race car's wheel placements, measured in a VU1 recording (GT4_VU1_RECORD, every program, GT4_NATIVE=0).

The CAR4's wheel MDLS (word 11 of the CAR4: a normalised wheel, radius 1.70, x 0..1.08) is placed by the game's
own code, not by a draw program, and the spec database that sizes it is not decoded. But every VU1 call carries
its clip matrix (C1..C4: model x view x projection, the int16 positions' scale folded in), so a wheel call's
matrix times the inverse of the body's (shape 16) last call in the same view gives the wheel in car space:
P = S_wheel^-1 (M_wheel M_body^-1) S_body. Prints per wheel position, scale (radius = 1.70 x scale) and the
--wheels argument for gt4_car.py.
Usage: python gt4_wheels.py <vu1rec.bin> <ram.bin> <CAR4 EE address>
"""
import struct
import sys

import numpy as np

import gt4_mdls
import gt4_setcheck as C

RAM_BASE = 0x600000
BODY = (6, 16)  # CAR4 word 6 (the body MDLS), its LOD 0 shell
WHEEL = 11      # CAR4 word 11: the wheel MDLS


def main():
    rec, ram, car = sys.argv[1], sys.argv[2], int(sys.argv[3], 0)
    d = open(ram, 'rb').read()
    w = struct.unpack_from('<16I', d, car - RAM_BASE)
    idx, scale = {}, {}
    for k in (BODY[0], WHEEL):
        for s in gt4_mdls.shapes(d, w[k] - RAM_BASE, RAM_BASE):
            scale[(k, s.index)] = s.scale or 1.0
            for u, t in s.units:
                if u.n >= 3:
                    p = u.pos[:3]
                    raw = p.astype(np.int64).astype(np.uint32) if u.pos_int else p.astype(np.float32).view(np.uint32)
                    idx.setdefault(C.key_of(raw), (k, s.index))
    body = None
    found = []
    for pc, top, data, t0 in C.records(rec, True):
        h = idx.get(C.key_of(data[top:top + 3, :3]))
        if not h:
            continue
        M = data.view(np.float32)[top + 0xC1:top + 0xC5].astype(np.float64)
        if h == BODY:
            body = M
            continue
        if h[0] != WHEEL or body is None:
            continue
        P = np.diag([1 / scale[h]] * 3 + [1]) @ M @ np.linalg.inv(body) @ np.diag([scale[BODY]] * 3 + [1])
        s = np.linalg.norm(P[0, :3])
        if not 0.05 < s < 1.0:
            continue  # another car's body came between
        found.append((np.round(P[3, :3], 3), round(s, 3)))
    corners = {}
    for t, s in found:
        corners.setdefault((t[0] > 0, t[2] > 0), []).append((t, s))
    for (right, rear), v in sorted(corners.items()):
        t = np.mean([x[0] for x in v], 0)
        s = np.mean([x[1] for x in v])
        print('%s %s: centre %s, scale %.3f (radius %.3f m), %d calls' % ('rear' if rear else 'front',
              'right' if right else 'left', np.round(t, 3), s, 1.699 * s, len(v)))
    arg = []
    for rear in (False, True):
        v = [x for (r, b), xs in corners.items() if b == rear for x in xs]
        if v:
            arg.append('%.3f,%.3f,%.3f,%.3f' % (np.mean([abs(x[0][0]) for x in v]), np.mean([x[0][1] for x in v]),
                                                np.mean([x[0][2] for x in v]), np.mean([x[1] for x in v])))
    print('--wheels "%s"' % ';'.join(arg))


if __name__ == '__main__':
    main()
