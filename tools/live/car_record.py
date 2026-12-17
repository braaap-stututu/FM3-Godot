"""Record every car's matrix from FM3's live stream (FM3_LIVE) to an .npz, for checking a track in the game itself:
where the grid stands, whether the cars sit on the collision, the line they drive (tools/live/ingame_drive.ps1).

    python tools/live/car_record.py --seconds 60 --out <file.npz> [--port 7342]

Output arrays: t (packet time, s), car (u32 id), m (n, 16) the car's matrix as sent (row-major 4 x 4, translation in
m[12:15], the stream's coordinates: glTF / Godot's, as the live viewer uses them), cam_t, cam_m (the drawn camera).
"""
import argparse
import socket
import struct
import time

import numpy as np

CAM = '<4sIII16ffId'
CAR = '<4sIII16f2Id'


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--port', type=int, default=7342)
    ap.add_argument('--seconds', type=float, default=60.0)
    ap.add_argument('--out', required=True)
    a = ap.parse_args()
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4 << 20)
    s.bind(('127.0.0.1', a.port))
    s.settimeout(0.25)
    T, C, M, CT, CM = [], [], [], [], []
    end = time.time() + a.seconds
    while time.time() < end:
        try:
            data, _ = s.recvfrom(65536)
        except socket.timeout:
            continue
        if len(data) != 96:
            continue
        if data[:4] == b'FM3K':
            _, _, seq, car, *rest = struct.unpack(CAR, data)
            T.append(rest[-1])
            C.append(car)
            M.append(rest[:16])
        elif data[:4] == b'FM3V':
            _, _, seq, director, *rest = struct.unpack(CAM, data)
            CT.append(rest[18])
            CM.append(rest[:16])
    np.savez(a.out, t=np.array(T), car=np.array(C, dtype=np.uint32), m=np.array(M, dtype=np.float32),
             cam_t=np.array(CT), cam_m=np.array(CM, dtype=np.float32))
    print('%s: %d car packets, %d cars, %d camera packets' % (a.out, len(T), len(set(C)), len(CT)))


if __name__ == '__main__':
    main()
