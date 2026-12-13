"""The first-person arms' normal maps, read from the running game's memory (work/glovecap.ps1; the game unpacks them from Hands.gr2 at
load): python tools/fm3_driver_maps.py <dir of the .hex files> <out\\cars\\driver_fp>. Files <pixel shader>-t<slot>-<w>x<h>-<address>.hex,
plain (not tiled) A8R8G8B8: the arms' own map (its alpha: the creases), the fabric's, the suede's and the piping's. Game data: out/ only."""
import glob
import os
import re
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fir_read as fr  # noqa: E402

WANT = {('51168794', 0): 'arms', ('d9ffc007', 1): 'fabric', ('51168794', 1): 'suede', ('386338ae', 0): 'piping'}


def main():
    src, out = sys.argv[1:3]
    for f in sorted(glob.glob(os.path.join(src, '*.hex'))):
        m = re.match(r'(\w{8})-t(\d)-(\d+)x(\d+)-', os.path.basename(f))
        nm = WANT.get((m[1], int(m[2]))) if m else None
        if nm is None:
            continue
        w, h = int(m[3]), int(m[4])
        a = np.frombuffer(bytes.fromhex(open(f).read().strip()), np.uint8)[:w * h * 4].reshape(h, w, 4)
        fr.write_png(os.path.join(out, nm + '.png'), w, h, np.ascontiguousarray(a[..., [1, 2, 3, 0]]).tobytes())
        print(nm, w, h, a.reshape(-1, 4).mean(0).round(1))


if __name__ == '__main__':
    main()
