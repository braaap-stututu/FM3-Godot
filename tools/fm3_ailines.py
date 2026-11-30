"""fm3_ailines.py: every track layout's AI line (the race line's waypoints) as the HUD map's outline (2026-11-30).

    python tools/fm3_ailines.py <FM3-files\\game\\Media\\AI\\Tracks> out\\world\\ailines.json

Media/AI/Tracks/<track>_<NN>.geo (NN = the layout, as Ribbon_NN) is an "MLPData" file: a text header of
name:type:count:?:offset lines between MLPDataStart: and MLPDataEnd:, then big-endian arrays at those byte offsets:
fWaypointX / Y / Z (the game's x, its z, the height; one point every 2 m along the track, the loop closed),
fNormalX..Z, fLeftWallChi / fRightWallChi, fChiOptimal, fLeftCurbChi / fRightCurbChi (offsets across the track; the
racing line is presumably the centre line + chi x the normal: not used yet). CrownJewel layout 04: 613 points,
1,223 m, starting at the grid. Output: {"<track>_<NN>": [[x, z], ...]} in the viewer's glTF space (z mirrored:
(X, -Y)), every 2nd point (4 m).
"""
import glob
import json
import os
import re
import sys

import numpy as np


def read_mlp(path):
    b = open(path, 'rb').read()
    end = b.find(b'MLPDataEnd:')
    if not b.startswith(b'MLPDataStart:') or end < 0:
        return None
    fields = {}
    for line in b[:end].decode('latin1').splitlines()[1:]:
        m = re.match(r'(\w+):(\w+):(\d+):\d+:\s*(\d+)', line.strip())
        if m:
            name, typ, n, off = m.group(1), m.group(2), int(m.group(3)), int(m.group(4))
            dt = {'float': '>f4', 'uint32': '>u4', 'int32': '>i4', 'int8': 'i1'}.get(typ)
            if dt:
                fields[name] = np.frombuffer(b, dt, count=n, offset=off)
    return fields


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    out = {}
    for p in sorted(glob.glob(os.path.join(sys.argv[1], '*.geo'))):
        f = read_mlp(p)
        if not f or 'fWaypointX' not in f:
            continue
        x, y = f['fWaypointX'], f['fWaypointY']
        pts = np.c_[x, -y][::2]
        out[os.path.splitext(os.path.basename(p))[0].lower()] = np.round(pts, 1).tolist()
    with open(sys.argv[2], 'w', newline='\n') as fo:
        json.dump(out, fo)
    print(f'{len(out)} layouts -> {sys.argv[2]}')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
