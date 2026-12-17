"""Forza's "MLPData" files (Media\\AI\\Tracks\\*.geo / .irt / .seg / .pit; FM2, FM3 and FM4 alike, FORZA-AILINES.md):
read and write, keeping the field order and types.

  MLPDataStart:\\n
  <name>:<type>:<count>:<dim>:<offset, right-aligned in 9>\\n   ... one line per field
  MLPDataEnd:\\n
  the fields' big-endian data back to back at those offsets (no padding; the first right after the header)

types: uint32, int32, int8, float, char (dim = the string's length, count 1).

  python tools/fm3_mlp.py <file> [<file> ...]   re-writes each file in memory and says whether the bytes are identical
"""
import re
import sys

import numpy as np

DT = {'float': '>f4', 'uint32': '>u4', 'int32': '>i4', 'int': '>i4', 'int8': 'i1', 'char': 'S1'}


def read(path):
    """[(name, type, dim, numpy array or bytes, count)] in file order (count: as the header says; some .pit fields
    have dim 0 and no data but count 3)."""
    b = open(path, 'rb').read()
    end = b.find(b'MLPDataEnd:')
    if not b.startswith(b'MLPDataStart:') or end < 0:
        raise ValueError('not an MLPData file: ' + path)
    out = []
    for line in b[:end].decode('latin1').splitlines()[1:]:
        m = re.match(r'(\w+):(\w+):(\d+):(\d+):\s*(\d+)', line.strip())
        if not m:
            continue
        name, typ, n, dim, off = m.group(1), m.group(2), int(m.group(3)), int(m.group(4)), int(m.group(5))
        if typ == 'char':
            out.append((name, typ, dim, b[off:off + n * dim], n))
        else:
            out.append((name, typ, dim, np.frombuffer(b, DT[typ], count=n * dim, offset=off).copy(), n))
    return out


def as_dict(fields):
    return {f[0]: f[3] for f in fields}


def write(path, fields):
    """fields: [(name, type, dim, values[, count])]; values: a sequence (cast to the type) or bytes for char; count
    (optional) overrides the header's count (else len / dim)."""
    datas = []
    for f in fields:
        name, typ, dim, v = f[:4]
        if typ == 'char':
            raw = bytes(v)
            n = f[4] if len(f) > 4 else max(1, len(raw) // max(dim, 1))
        else:
            arr = np.asarray(v).astype(DT[typ]).ravel()
            raw = arr.tobytes()
            n = len(arr) // max(dim, 1)
        if len(f) > 4:
            n = f[4]
        datas.append((name, typ, n, dim, raw))
    head = b'MLPDataStart:\n' + b''.join(b'%s:%s:%d:%d:%9d\n' % (nm.encode(), t.encode(), n, d, 0)
                                         for nm, t, n, d, raw in datas) + b'MLPDataEnd:\n'
    off = len(head)  # (the offsets are fixed width: the header's length does not depend on them)
    lines = []
    for nm, t, n, d, raw in datas:
        lines.append(b'%s:%s:%d:%d:%9d\n' % (nm.encode(), t.encode(), n, d, off))
        off += len(raw)
    out = b'MLPDataStart:\n' + b''.join(lines) + b'MLPDataEnd:\n' + b''.join(raw for *_, raw in datas)
    open(path, 'wb').write(out)
    return len(out)


if __name__ == '__main__':
    import os
    import tempfile
    same = 0
    for p in sys.argv[1:]:
        f = read(p)
        tmp = os.path.join(tempfile.gettempdir(), 'mlp_check.bin')
        write(tmp, f)
        a, b = open(p, 'rb').read(), open(tmp, 'rb').read()
        same += a == b
        if a != b:
            print('DIFFERS: %s (%d vs %d bytes)' % (p, len(a), len(b)))
    print('%d of %d identical' % (same, len(sys.argv) - 1))
