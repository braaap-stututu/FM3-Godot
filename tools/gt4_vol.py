"""GT4 (PS2, USA v1.01) GT4.VOL reader: the RoFS volume inside the ISO.

Layout (decoded 2026-12-16, see frame-ir/GT4-IMPORT.md):
  header  u32 magic 'RoFS' bitwise NOT (AD 90 B9 AC), u16 2, u16 2, u32 ?, u32 name table offset,
          u32 ?, then the root directory entry at 0x14.
  entry   u32 name_offset | type << 24 (names: bytes NOT-ed, ended by 0xFF)
          type 1 directory: u32 n, u32 child[n] (child[0] is the parent)
          type 0 file:      u32 sector, u32 size, u32 ?
          type 2 file:      u32 sector, u32 size, u32 stored size (compressed)
Usage: python gt4_vol.py <iso> list [prefix] | extract <path> <out>
"""
import struct
import sys
import zlib

ISO_DEFAULT = r'G:/claude code projects/GT4ReGPU/Gran Turismo 4 (USA, Canada) (v1.01).iso'


def iso_find(f, want):
    f.seek(16 * 2048)
    pvd = f.read(2048)
    ext, size = struct.unpack_from('<I', pvd, 156 + 2)[0], struct.unpack_from('<I', pvd, 156 + 10)[0]
    f.seek(ext * 2048)
    d = f.read(size)
    i = 0
    while i < len(d):
        L = d[i]
        if L == 0:
            i = (i // 2048 + 1) * 2048
            continue
        nl = d[i + 32]
        nm = d[i + 33:i + 33 + nl].decode('latin1').split(';')[0]
        if nm == want:
            return struct.unpack_from('<I', d, i + 2)[0] * 2048, struct.unpack_from('<I', d, i + 10)[0]
        i += L
    raise KeyError(want)


class Vol:
    def __init__(self, iso=ISO_DEFAULT):
        self.f = open(iso, 'rb')
        self.base, self.size = iso_find(self.f, 'GT4.VOL')
        self.f.seek(self.base)
        self.toc = self.f.read(0x400000)
        self.files = {}
        self._walk(0x14, '')

    def _name(self, o):
        e = self.toc.index(b'\xff', o)
        return bytes(~c & 0xff for c in self.toc[o:e]).decode('latin1')

    def _walk(self, o, path):
        w0 = struct.unpack_from('<I', self.toc, o)[0]
        t, nm = w0 >> 24, self._name(w0 & 0xffffff)
        if t == 1:
            n = struct.unpack_from('<I', self.toc, o + 4)[0]
            for c in struct.unpack_from('<%dI' % n, self.toc, o + 8)[1:]:
                self._walk(c, path + '/' + nm if nm != '.' else path)
        else:
            self.files[path + '/' + nm] = (t,) + struct.unpack_from('<3I', self.toc, o + 4)

    def raw(self, path):
        t, sec, size, stored = self.files[path]
        self.f.seek(self.base + sec * 2048)
        return self.f.read(stored if t == 2 else size)

    def read(self, path):
        t, sec, size, stored = self.files[path]
        r = self.raw(path)
        if t == 2:
            return decompress(r, size)
        return r


def decompress(r, size):
    """PDI deflate: u32 0xFFF7EEC5, u32 -size, raw deflate."""
    if r[:4] == b'\xc5\xee\xf7\xff':
        return zlib.decompressobj(-15).decompress(r[8:])
    raise ValueError('not a PDI deflate block')


if __name__ == '__main__':
    v = Vol()
    if sys.argv[1] == 'list':
        pre = sys.argv[2] if len(sys.argv) > 2 else ''
        for k, e in v.files.items():
            if k.startswith(pre):
                print(k, *e)
    elif sys.argv[1] == 'extract':
        open(sys.argv[3], 'wb').write(v.read(sys.argv[2]))
