"""Where does FM3 keep the car body's orientation at the logic rate (360 Hz)? (2026-12-17, LIVE.md "Orientation")

Reads an FM3_PHYS_REC recording made with FM3_PHYS_REC_PTRS=<n> (live_camera.cpp RecordPhysics: per logic step f64
time, the view (64), u32 physics object, u32 car, the drawn body (64 bytes, guest big-endian: 4 rows of 4 floats), the
physics object's 8 KB, the car object's 16 KB, then the physics object's next 24 KB, u32 n, n addresses, n x 2 KB).

    python tools/research/physorient.py <rec.bin> [--lag 2] [--top 40]

For every big-endian float of the step's blocks: how many steps it changes on, and its correlation with each element
of the drawn body's 3 x 3 rotation (rows 0-2, columns 0-2) at the steps the drawn body was rewritten, taken --lag steps
earlier (the drawn body is a copy of the physics state 2 steps old, LIVE.md 2026-12-16). Prints the offsets that follow
one element with |corr| > 0.98 and change on most steps; then groups them into 3 x 3 matrices / quaternions.
"""
import argparse
import struct

import numpy as np


def records(path):
    data = open(path, 'rb').read()
    o = 0
    out = []
    head = 8 + 64 + 8 + 64 + 8192 + 16384
    while o + head <= len(data):
        t = struct.unpack_from('<d', data, o)[0]
        body = data[o + 80:o + 144]
        blocks = [data[o + 144:o + 144 + 8192], data[o + 144 + 8192:o + head]]
        p = o + head
        names = ['phys', 'car']
        if p + 24576 + 4 <= len(data):
            ext = data[p:p + 24576]
            n = struct.unpack_from('<I', data, p + 24576)[0]
            if 0 < n <= 256:
                addrs = struct.unpack_from('<%dI' % n, data, p + 24580)
                q = p + 24580 + 4 * n
                blocks.append(ext)
                names.append('phys+8K')
                for k, a in enumerate(addrs):
                    blocks.append(data[q + 2048 * k:q + 2048 * (k + 1)])
                    names.append('ptr%02d@%08X' % (k, a))
                p = q + 2048 * n
        out.append((t, body, blocks, names))
        o = p
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('rec')
    ap.add_argument('--lag', type=int, default=2)
    ap.add_argument('--top', type=int, default=40)
    a = ap.parse_args()
    R = records(a.rec)
    names = R[0][3]
    sizes = [len(b) for b in R[0][2]]
    print('%d steps, blocks: %s' % (len(R), ', '.join('%s %d' % (n, s) for n, s in zip(names, sizes))))
    B = np.array([np.frombuffer(r[1], '>f4') for r in R], np.float64)  # (steps, 16) drawn body rows
    rows = B[:, :12].reshape(-1, 3, 4)[:, :, :3].reshape(-1, 9)
    key = np.r_[False, np.any(np.diff(rows, axis=0) != 0, axis=1)]
    key_i = np.nonzero(key)[0]
    key_i = key_i[key_i >= a.lag]
    print('drawn body rewritten on %d of %d steps' % (key.sum(), len(R)))
    Y = rows[key_i]  # (k, 9)
    Yc = (Y - Y.mean(0)) / np.maximum(Y.std(0), 1e-9)
    found = []
    for bi, (nm, sz) in enumerate(zip(names, sizes)):
        X = np.array([np.frombuffer(r[2][bi][:sz // 4 * 4], '>f4') for r in R], np.float64)
        X[~np.isfinite(X)] = 0
        X[np.abs(X) > 1e6] = 0
        ch = np.mean(np.diff(X, axis=0) != 0, axis=0)  # share of steps it changes on
        Xk = X[key_i - a.lag]
        sd = Xk.std(0)
        ok = (sd > 1e-6) & (np.abs(X).max(0) <= 1.5)
        if not ok.any():
            continue
        Xc = (Xk[:, ok] - Xk[:, ok].mean(0)) / sd[ok]
        C = Xc.T @ Yc / len(key_i)  # (cols, 9)
        best = np.argmax(np.abs(C), axis=1)
        bv = C[np.arange(len(best)), best]
        idx = np.nonzero(ok)[0]
        for j in np.nonzero(np.abs(bv) > 0.98)[0]:
            found.append((nm, int(idx[j]) * 4, int(best[j]), float(bv[j]), float(ch[idx[j]])))
    found.sort(key=lambda x: (-x[4], -abs(x[3])))
    print('offsets following a drawn rotation element (|corr| > 0.98), most often changing first:')
    for nm, off, el, c, chg in found[:a.top]:
        print('  %-14s +%-6d element r%dc%d corr %+.4f, changes on %.0f %% of steps' % (nm, off, el // 3, el % 3, c, chg * 100))
    # groups: 9 offsets within 64 bytes covering all elements = a matrix
    by_block = {}
    for nm, off, el, c, chg in found:
        by_block.setdefault(nm, []).append((off, el, c, chg))
    print('matrix / quaternion candidates (offsets within 48 bytes covering >= 6 elements):')
    for nm, lst in by_block.items():
        lst.sort()
        for i in range(len(lst)):
            grp = [x for x in lst if lst[i][0] <= x[0] < lst[i][0] + 48]
            els = {x[1] for x in grp}
            if len(els) >= 6 and (i == 0 or lst[i - 1][0] < lst[i][0] - 48):
                print('  %s +%d: elements %s, changes %.0f %%' % (nm, lst[i][0], sorted(els), 100 * np.median([x[3] for x in grp])))


if __name__ == '__main__':
    main()
