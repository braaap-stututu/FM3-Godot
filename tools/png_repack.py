"""png_repack.py: PNGs saved without compression, packed (2026-12-19; the test screenshots of the recomp: 81 GB).

    python tools/png_repack.py <folder or file> [...] [--workers 5] [--dry]

ReGPU's png.cpp wrote stored deflate blocks until 2026-12-19: a 2560 x 1440 screenshot took 14.7 MB. Only such files are
touched (size at least 99 % of the raw pixels), and those with a fast zlib header (its lightly compressed ones since). The decompressed stream stays byte for byte the same (filter 0 rows included: fm3_shaders.py
and fm3_track_export.py read only those), the other chunks are copied as they are; the new file is read back and checked
against the old stream before it takes the old one's place, with its times. Links to other folders are not followed.
"""
import concurrent.futures as cf
import os
import struct
import sys
import time
import zlib

CHANNELS = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}
SIG = b'\x89PNG\r\n\x1a\n'


def uncompressed(path, size):
    if size < 20000:
        return False
    with open(path, 'rb') as f:
        x = f.read(43)
    if len(x) < 29 or x[:8] != SIG or x[12:16] != b'IHDR':
        return False
    w, h, depth, ct = struct.unpack('>IIBB', x[16:26])
    if len(x) == 43 and x[37:41] == b'IDAT' and x[41:43] == b'\x78\x01':
        return True  # (a fast zlib stream: png.cpp's since 2026-12-19, at 5-70 % of the raw size)
    return ct in CHANNELS and size >= 0.99 * (w * h * CHANNELS[ct] * depth // 8)


def chunks(d):
    """[(type, data)] of a whole PNG; ValueError for anything that is not one, cut short or with a wrong CRC."""
    if d[:8] != SIG:
        raise ValueError('not a PNG')
    o, out = 8, []
    while o < len(d):
        if o + 12 > len(d):
            raise ValueError('cut short')
        n = struct.unpack_from('>I', d, o)[0]
        t, c = d[o + 4:o + 8], d[o + 8:o + 8 + n]
        if o + 12 + n > len(d) or zlib.crc32(t + c) != struct.unpack_from('>I', d, o + 8 + n)[0]:
            raise ValueError('cut short or damaged')
        out.append((t, c))
        o += 12 + n
    if not out or out[-1][0] != b'IEND':
        raise ValueError('no end')
    return out


def stream(cs):
    return zlib.decompress(b''.join(c for t, c in cs if t == b'IDAT'))


def repack(path):
    """(old size, new size, error)"""
    tmp = path + '.repack.tmp'
    try:
        st = os.stat(path)
        with open(path, 'rb') as f:
            cs = chunks(f.read())
        raw = stream(cs)
        z = zlib.compress(raw, 6)
        out, done = [SIG], False
        for t, c in cs:
            if t == b'IDAT':
                if done:
                    continue
                c, done = z, True
            out.append(struct.pack('>I', len(c)) + t + c + struct.pack('>I', zlib.crc32(t + c)))
        new = b''.join(out)
        if len(new) > 0.95 * st.st_size:
            return st.st_size, st.st_size, None
        with open(tmp, 'wb') as f:
            f.write(new)
            f.flush()
            os.fsync(f.fileno())
        with open(tmp, 'rb') as f:
            back = chunks(f.read())
        rest = lambda k: [x for x in k if x[0] != b'IDAT']  # noqa: E731
        if stream(back) != raw or rest(back) != rest(cs):
            raise ValueError('the check failed')
        now = os.stat(path)
        if (now.st_size, now.st_mtime_ns) != (st.st_size, st.st_mtime_ns):
            raise ValueError('changed meanwhile')
        os.utime(tmp, ns=(st.st_atime_ns, st.st_mtime_ns))
        os.replace(tmp, path)
        return st.st_size, len(new), None
    except Exception as e:  # noqa: BLE001 (the old file stays)
        try:
            os.remove(tmp)
        except OSError:
            pass
        return 0, 0, f'{path}: {e}'


def find(root):
    if os.path.isfile(root):
        yield root
        return
    for dp, dn, fn in os.walk(root):
        dn[:] = [d for d in dn if not os.path.isjunction(os.path.join(dp, d)) and not os.path.islink(os.path.join(dp, d))]
        for f in fn:
            if f.lower().endswith('.png'):
                yield os.path.join(dp, f)


def main():
    a = sys.argv[1:]
    workers = int(a[a.index('--workers') + 1]) if '--workers' in a else 5
    if '--workers' in a:
        del a[a.index('--workers'):a.index('--workers') + 2]
    dry = '--dry' in a
    roots = [x for x in a if not x.startswith('--')]
    t0, todo, total, bad = time.time(), [], 0, []
    for r in roots:
        for p in find(r):
            try:
                s = os.path.getsize(p)
                if time.time() - os.path.getmtime(p) > 600 and uncompressed(p, s):
                    todo.append(p)
                    total += s
            except OSError as e:
                bad.append(f'{p}: {e}')
    print(f'{len(todo)} uncompressed PNGs, {total / 2**30:.2f} GB', flush=True)
    if dry or not todo:
        return
    old = new = n = 0
    with cf.ProcessPoolExecutor(workers) as ex:
        for o, s, e in ex.map(repack, todo, chunksize=8):
            n += 1
            old, new = old + o, new + s
            if e:
                bad.append(e)
            if n % 2000 == 0:
                print(f'{n} / {len(todo)}: {old / 2**30:.1f} -> {new / 2**30:.1f} GB, {time.time() - t0:.0f} s', flush=True)
    print(f'done: {n - len(bad)} files, {old / 2**30:.2f} -> {new / 2**30:.2f} GB in {time.time() - t0:.0f} s; {len(bad)} left as they were')
    for b in bad[:20]:
        print('  ', b)


if __name__ == '__main__':
    main()
