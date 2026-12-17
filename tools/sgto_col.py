"""Sega GT Online course collision -> FM3 .col (2026-12-17; SGTO-IMPORT.md "Collision", IMPORT-INGAME.md).

    python tools/sgto_col.py --course course13 --out <file.col> [--json <lap.json>]

Input: the course archive's col_<course>_coli.zip (sgto_xmx.afs_bytes): one .col per piece of the course's collision
(course13: c13_ovl_road_coli_*, c13_ovl_kabe_coli_*: only the oval; the infield road course is scenery). The
*_kage.zip next to it (shadows) is not collision.

A piece (little-endian; offsets from byte 0x10, as the .xmx models):
  'LOCX' 'XOBX' u32 0 u32 size, 'ILOC', the piece's name (32 bytes) ...
  0xa0 u32 material count, u32 0x9c; material records every 0xa8 bytes from 0xa8 ('RTAM' before the first): the
       name (32 bytes) at +4, f32 bounds (min, max), then at name + 0x98: u32 vertex count, vertex offset, index count,
       index offset
  'XTRV' vertices, 20 bytes: f32 x, y, z, two words (not needed)
  'XDNI' u16 indices: a triangle list
Material names -> FM3 surfaces: *road* Asphalt, *kabe* (wall) ConcreteBarrier, *siba* (lawn) Grass, *jari* (gravel)
Gravel, *suna* (sand) Sand; others by slope (flat Grass, steep ConcreteBarrier).
Coordinates: SGTO's course space is our glTF's (sgto_track.py); the game's = (x, y, -z).
"""
import argparse
import io
import os
import re
import struct
import sys
import zipfile

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fm3_col  # noqa: E402
import sgto_xmx  # noqa: E402

SURF = [(r'road', 0), (r'kabe|wall|fence', 4), (r'siba|grass', 2), (r'jari|gravel', 23), (r'suna|sand', 24)]


def pieces(course):
    data = sgto_xmx.afs_bytes(course)
    for name, blob in sgto_xmx.afs_entries(data):
        if name.startswith('col_') and 'kage' not in name:
            z = zipfile.ZipFile(io.BytesIO(blob))
            for m in z.namelist():
                yield m, z.read(m)


def read_piece(b):
    """[(material name, triangles (n,3,3) in the course's space)]."""
    cnt = struct.unpack_from('<I', b, 0xa0)[0]
    out = []
    for k in range(cnt):
        nm_at = 0xac + 0xa8 * k
        name = b[nm_at:nm_at + 32].split(b'\0')[0].decode('latin1')
        vc, vo, ic, io_ = struct.unpack_from('<4I', b, nm_at + 0x98)
        V = np.frombuffer(b, '<f4', vc * 5, vo + 0x10).reshape(vc, 5)[:, :3].astype(np.float64)
        I = np.frombuffer(b, '<u2', ic, io_ + 0x10).astype(np.int64)
        I = I[:len(I) // 3 * 3].reshape(-1, 3)
        if len(I) and I.max() < vc:
            out.append((name, V[I]))
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--course', default='course13')
    ap.add_argument('--out', required=True)
    a = ap.parse_args()
    Ps, Ss, names = [], [], {}
    for m, b in pieces(a.course):
        for name, P in read_piece(b):
            P = P.copy()
            P[:, :, 2] *= -1  # (the course's space = glTF; the game's z is mirrored)
            P = P[:, [0, 2, 1]]  # (the mirror turns the winding)
            FN = np.cross(P[:, 1] - P[:, 0], P[:, 2] - P[:, 0])
            ny = FN[:, 1] / np.maximum(np.linalg.norm(FN, axis=1), 1e-12)
            s = next((v for rx, v in SURF if re.search(rx, name, re.I)), None)
            S = np.full(len(P), s) if s is not None else np.where(np.abs(ny) > 0.5, 2, 4)
            if s == 0:
                S = np.where(np.abs(ny) > 0.5, 0, 4)  # (a road piece's steep faces: kerb sides, walls)
            Ps.append(P)
            Ss.append(S)
            names[name] = names.get(name, 0) + len(P)
    P, S = np.concatenate(Ps), np.concatenate(Ss)
    r = fm3_col.write(a.out, P, S)
    print('%s: %s; materials %s; surfaces %s' % (a.out, r, names,
                                                  {fm3_col.SURFACES[s]: int((S == s).sum()) for s in sorted(set(S.tolist()))}))


if __name__ == '__main__':
    main()
