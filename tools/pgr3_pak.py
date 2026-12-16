"""pgr3_pak.py: PGR3 (Xbox 360) container walker for .pak / .pak_hrd / .gm3 (magic ENDI / ENSW).

Layout (ASSET-EXTRACTION.md 1): 4-byte magic, 8 bytes, then chunks: tag[4], u32 LE, u32 LE size (bit 31 = zlib body).
Payloads are big-endian. `python pgr3_pak.py <file> [outdir]` lists the chunks (and writes them inflated to outdir)."""
import os
import struct
import sys
import zlib


def walk(data):
    """[(tag, word, raw_size, compressed, body_bytes_inflated, file_offset)]"""
    magic = data[:4]
    assert magic in (b'ENDI', b'ENSW'), magic
    p = 12
    out = []
    while p + 12 <= len(data):
        tag = data[p:p + 4].decode('latin1')
        word, size = struct.unpack_from('<II', data, p + 4)
        comp = bool(size & 0x80000000)
        size &= 0x7FFFFFFF
        body = data[p + 12:p + 12 + size]
        if comp:
            body = zlib.decompress(body)
        out.append((tag, word, size, comp, body, p))
        p += 12 + size
    return out, p


def chunks(path):
    with open(path, 'rb') as f:
        data = f.read()
    ch, end = walk(data)
    return {c[0]: c[4] for c in ch}, ch, data


if __name__ == '__main__':
    with open(sys.argv[1], 'rb') as f:
        data = f.read()
    print('magic', data[:4], 'hdr', data[4:12].hex())
    ch, end = walk(data)
    for tag, word, size, comp, body, off in ch:
        print(f'{tag} @{off:#x} word {word:#x} size {size} {"z" if comp else " "} -> {len(body)} head {body[:16].hex()}')
    print('end', end, 'file', len(data))
    if len(sys.argv) > 2:
        os.makedirs(sys.argv[2], exist_ok=True)
        for tag, word, size, comp, body, off in ch:
            with open(os.path.join(sys.argv[2], tag.strip('\x00 ') + '.bin'), 'wb') as f:
                f.write(body)
