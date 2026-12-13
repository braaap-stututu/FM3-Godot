"""Record the loose track objects of FM3's live stream ("FM3O", FM3-ReGPU recomp src/hooks/live_camera.cpp SendProps).

    python tools/live_props.py [--port 7342] [--seconds 60] [--out <file.json>]

Prints one line per object that moved (index, type, how far, when first and last) and the packet counts; --out keeps every entry:
[[time, index, type, start (12 f32), now (12 f32)], ...].
"""
import argparse
import collections
import json
import socket
import struct
import time


def entries(b):
    """(header dict, [(index, type, start, now)]) of an FM3O datagram, or None."""
    if len(b) < 32 or b[:4] != b'FM3O':
        return None
    ver, seq, total, count, flags, t = struct.unpack_from('<5Id', b, 4)
    if ver != 1 or len(b) != 32 + 104 * count:
        return None
    es = []
    for i in range(count):
        v = struct.unpack_from('<2I24f', b, 32 + 104 * i)
        es.append((v[0], v[1], v[2:14], v[14:26]))
    return {'seq': seq, 'total': total, 'flags': flags, 'time': t}, es


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--port', type=int, default=7342)
    ap.add_argument('--seconds', type=float, default=60)
    ap.add_argument('--out')
    a = ap.parse_args()
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 1 << 22)
    s.bind(('127.0.0.1', a.port))
    s.settimeout(0.5)
    end, kinds, rows, objs, total = time.time() + a.seconds, collections.Counter(), [], {}, 0
    while time.time() < end:
        try:
            b = s.recv(65536)
        except socket.timeout:
            continue
        kinds[b[:4].decode('latin-1')] += 1
        r = entries(b)
        if not r:
            continue
        h, es = r
        total = h['total']
        for i, ty, st, now in es:
            rows.append([h['time'], i, ty, st, now])
            o = objs.setdefault(i, {'type': ty, 'first': h['time'], 'start': st, 'max': 0.0})
            o['last'], o['now'] = h['time'], now
            o['max'] = max(o['max'], sum((x - y) ** 2 for x, y in zip(st[:3], now[:3])) ** 0.5)
    print('packets', dict(kinds), 'objects', total, 'moved', len(objs))
    for i, o in sorted(objs.items()):
        print('object %d type %d at %.2f %.2f %.2f: moved %.2f m at most, up axis y %.2f, %.2f s' % (
            i, o['type'], *o['start'][:3], o['max'], o['now'][7], o['last'] - o['first']))
    if a.out:
        json.dump(rows, open(a.out, 'w', newline='\n'))


if __name__ == '__main__':
    main()
