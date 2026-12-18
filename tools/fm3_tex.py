"""fm3_tex.py: FM3 (Xbox 360) texture data -> RGBA8.

BIX0 track textures (`_0x<id>.bix` = header + mips, `_0x<id>_B.bix` = base level), worked out against captured fetch
constants: big-endian u32 magic 'BIX0', width, height, mip count, format word (low byte = Xenos format | endian << 6,
the same bits as the fetch constant's dword 1), mip-chain size, base-level size. Data is Xenos-tiled with the pitch =
width (aligned to 32 texels).

Untiling: Xenia's / ForzaStudio-EVO's XenosTiling (FM3-FORMATS.md). Endian 1 = swap bytes in 16-bit words, 2 = reverse
32-bit words, 3 = swap 16-bit halves of 32-bit words.
"""
import os
import struct

import numpy as np

# Xenos format -> (block size in texels, bytes per block, decoder name)
FORMATS = {18: (4, 8, 'dxt1'), 19: (4, 16, 'dxt3'), 20: (4, 16, 'dxt5'), 49: (4, 16, 'dxn'), 59: (4, 8, 'dxt5a'),
           6: (1, 4, 'argb8'), 2: (1, 1, 'l8'), 4: (1, 2, 'r5g6b5')}
# (FM4, 2026-12-16) formats only FM4's files need, added by enable_fm4() (fm4_car.py; fm3_track_export.py with an FM4 .pvs):
# kept out of FM3 runs, whose results must not change (FM3's menu scenes UIWhite... have format-54 cubes that were left
# undecoded until now). 54 = k_2_10_10_10_AS_16_16_16_16 (FM4 tracks' StaticCarCubemap_HDR); 51-53 = the DXT formats'
# _AS_16_16_16_16 variants (fetched at 16 bits a channel, the same blocks: every FM4 car / wheel .xds)
FM4_FORMATS = {54: (1, 4, 'a2b10g10r10'), 51: (4, 8, 'dxt1'), 52: (4, 16, 'dxt3'), 53: (4, 16, 'dxt5')}


FM4 = False  # (2026-12-16) True only in FM4 runs: every FM4-only reading below checks it, so FM3 exports never take those paths


def enable_fm4():
    global FM4
    FM4 = True
    FORMATS.update(FM4_FORMATS)


def bix_header(data):
    if data[:4] not in ((b'BIX0', b'BIX1') if FM4 else (b'BIX0',)):  # (BIX1: FM4, 2026-12-16; same header, a 0x7f byte more in the format word)
        return None
    w, h, mips, word, chain, base = struct.unpack_from('>6I', data, 4)
    return {'w': w, 'h': h, 'mips': mips, 'format': word & 63, 'endian': (word >> 6) & 3, 'chain': chain, 'base': base,
            'header_size': 28}


def swap(buf, endian):
    a = np.frombuffer(buf, dtype=np.uint8).copy()
    if endian == 1:
        a = a.reshape(-1, 2)[:, ::-1].ravel()
    elif endian == 2:
        a = a.reshape(-1, 4)[:, ::-1].ravel()
    elif endian == 3:
        a = a.reshape(-1, 2, 2)[:, ::-1, :].ravel()
    return a.tobytes()


def tiled_offsets(bw, bh, pitch_blocks, log2_bpb):
    """Byte offsets of each (x, y) block in Xenos tiled order (Xenia texture_address::Tiled2D)."""
    y, x = np.mgrid[0:bh, 0:bw].astype(np.int64)
    outer = (((y >> 5) * (pitch_blocks >> 5)) + (x >> 5)) << 6
    inner = (((y >> 1) & 7) << 3) | (x & 7)
    b = (outer | inner) << log2_bpb
    bank = (y >> 4) & 1
    pipe = ((x >> 3) & 3) ^ (((y >> 3) & 1) << 1)
    return (((y & 1) << 4) | (pipe << 6) | (bank << 11) | (b & 0xF) | (((b >> 4) & 1) << 5) | (((b >> 5) & 7) << 8)
            | ((b >> 8) << 12))


def _565(c):
    r = ((c >> 11) & 31) * 255 // 31
    g = ((c >> 5) & 63) * 255 // 63
    b = (c & 31) * 255 // 31
    return np.stack([r, g, b], -1).astype(np.int32)


def _dxt_colour(blk, dxt1):
    c0 = blk[:, 0].astype(np.int32) | (blk[:, 1].astype(np.int32) << 8)
    c1 = blk[:, 2].astype(np.int32) | (blk[:, 3].astype(np.int32) << 8)
    p0, p1 = _565(c0), _565(c1)
    four = (c0 > c1) | (not dxt1)
    p2 = np.where(four[:, None], (2 * p0 + p1) // 3, (p0 + p1) // 2)
    p3 = np.where(four[:, None], (p0 + 2 * p1) // 3, 0)
    pal = np.stack([p0, p1, p2, p3], 1)
    a3 = np.where(four, 255, 0)
    bits = blk[:, 4].astype(np.int64) | (blk[:, 5].astype(np.int64) << 8) | (blk[:, 6].astype(np.int64) << 16) | (blk[:, 7].astype(np.int64) << 24)
    idx = (bits[:, None] >> (2 * np.arange(16))) & 3
    rgb = np.take_along_axis(pal, idx[:, :, None].repeat(3, 2), 1)
    alpha = np.where(idx == 3, a3[:, None], 255) if dxt1 else np.full(idx.shape, 255)
    return rgb, alpha


def _dxt5_alpha(blk):
    a0, a1 = blk[:, 0].astype(np.int32), blk[:, 1].astype(np.int32)
    bits = np.zeros(len(blk), np.int64)
    for k in range(6):
        bits |= blk[:, 2 + k].astype(np.int64) << (8 * k)
    idx = (bits[:, None] >> (3 * np.arange(16))) & 7
    eight = a0 > a1
    pal = np.zeros((len(blk), 8), np.int32)
    pal[:, 0], pal[:, 1] = a0, a1
    for i in range(1, 7):
        pal[:, i + 1] = np.where(eight, ((7 - i) * a0 + i * a1) // 7, 0)
    for i in range(1, 5):
        pal[:, i + 1] = np.where(eight, pal[:, i + 1], ((5 - i) * a0 + i * a1) // 5)
    pal[:, 6] = np.where(eight, pal[:, 6], 0)
    pal[:, 7] = np.where(eight, pal[:, 7], 255)
    return np.take_along_axis(pal, idx, 1)


def decode(data, w, h, fmt, endian, tiled=True, pitch=None):
    """RGBA8 (h, w, 4) uint8, or None for an unsupported format."""
    if fmt not in FORMATS:
        return None
    bs, bpb, kind = FORMATS[fmt]
    pitch = pitch or w
    bw, bh = (w + bs - 1) // bs, (h + bs - 1) // bs
    pb = max(32, ((pitch + bs - 1) // bs + 31) // 32 * 32)
    hb = (bh + 31) // 32 * 32
    raw = swap(bytes(data), endian)
    if tiled:
        offs = tiled_offsets(bw, bh, pb, int(np.log2(bpb)))
    else:
        y, x = np.mgrid[0:bh, 0:bw]
        offs = (y * pb + x) * bpb
    need = int(offs.max()) + bpb
    if len(raw) < need:
        raw = raw + bytes(need - len(raw))
    arr = np.frombuffer(raw, np.uint8)
    blocks = arr[(offs.ravel()[:, None] + np.arange(bpb)[None, :])]
    n = len(blocks)
    if kind in ('dxt1', 'dxt3', 'dxt5'):
        colour = blocks if kind == 'dxt1' else blocks[:, 8:]
        rgb, alpha = _dxt_colour(colour, kind == 'dxt1')
        if kind == 'dxt5':
            alpha = _dxt5_alpha(blocks[:, :8])
        elif kind == 'dxt3':
            nib = np.zeros((n, 16), np.int32)
            for i in range(8):
                nib[:, 2 * i] = (blocks[:, i] & 15) * 17
                nib[:, 2 * i + 1] = (blocks[:, i] >> 4) * 17
            alpha = nib
        px = np.concatenate([rgb, alpha[:, :, None]], 2)
    elif kind == 'dxt5a':
        a = _dxt5_alpha(blocks)
        px = np.stack([a, a, a, a], 2)  # (2026-12-13: the one channel in all four, the alpha too: the console's swizzle)
    elif kind == 'dxn':
        x_, y_ = _dxt5_alpha(blocks[:, :8]), _dxt5_alpha(blocks[:, 8:])
        px = np.stack([x_, y_, np.full_like(x_, 255), np.full_like(x_, 255)], 2)
    elif kind == 'argb8':
        b = blocks.astype(np.int32)  # A R G B after the swap
        if endian == 2:
            # (32-bit reversed; the tracks' 32 x 1 colour palettes, e.g. Silverstone 0x7: read as A R G B they came out
            # with alpha = a colour channel: bright blue walls. The bytes are B G R A. (2026-11-30 evening they were taken
            # for R G B A from the Nurburgring GP's tent, but that tent's palette column was misread then (the flags'
            # bits, not the instance's ModelData.x, fm3_pvs data_x); with the right column Sebring's eight pit tents
            # read as R G B came out with red and blue swapped against the game, every one (teal as yellow, purple as
            # red, brown as blue); as B G R they match. FM3_PAL_SWAP=1: the R G B A reading)
            px = (np.stack([b[:, 0], b[:, 1], b[:, 2], b[:, 3]], 1) if os.environ.get('FM3_PAL_SWAP') == '1'
                  else np.stack([b[:, 2], b[:, 1], b[:, 0], b[:, 3]], 1))[:, None, :]
        else:
            px = np.stack([b[:, 1], b[:, 2], b[:, 3], b[:, 0]], 1)[:, None, :]
    elif kind == 'a2b10g10r10':
        # (after the swap the dwords are little-endian: R bits 0-9, G 10-19, B 20-29, A 30-31; HDR scale not applied:
        # 0..1023 -> 0..255)
        wd = blocks.copy().view('<u4').ravel().astype(np.int64)
        px = np.stack([(wd & 1023) * 255 // 1023, (wd >> 10 & 1023) * 255 // 1023, (wd >> 20 & 1023) * 255 // 1023,
                       np.full_like(wd, 255)], 1)[:, None, :]
    elif kind == 'l8':
        b = blocks[:, 0].astype(np.int32)
        px = np.stack([b, b, b, np.full_like(b, 255)], 1)[:, None, :]
    else:  # r5g6b5
        c = blocks[:, 0].astype(np.int32) << 8 | blocks[:, 1].astype(np.int32)
        px = np.concatenate([_565(c), np.full((n, 1), 255)], 1)[:, None, :]
    px = px.reshape(bh, bw, bs, bs, 4) if bs > 1 else px.reshape(bh, bw, 1, 1, 4)
    img = px.transpose(0, 2, 1, 3, 4).reshape(bh * bs, bw * bs, 4)[:h, :w]
    return np.clip(img, 0, 255).astype(np.uint8)


def _blocks(raw, w, h, bs, bpb, x0=0, y0=0):
    """The linear blocks of one tiled surface w x h (already byte-swapped), from block (x0, y0) of its 32-block tiles."""
    bw, bh = (w + bs - 1) // bs, (h + bs - 1) // bs
    pb = (x0 + bw + 31) // 32 * 32
    offs = tiled_offsets(x0 + bw, y0 + bh, pb, int(np.log2(bpb)))[y0:, x0:]
    if int(offs.max()) + bpb > len(raw):
        return None
    return np.frombuffer(raw, np.uint8)[(offs.ravel()[:, None] + np.arange(bpb)[None, :])].tobytes()


def packed_base(w, h, fmt, mips):
    """(x, y) in texels of the largest level of a texture 16 texels or less across, or None: the console keeps all its levels in one
    page, this one at an offset too (2026-12-13: 65 track textures, thin strips: signs, poles, lamps, were read from the page's start:
    small copies and black)."""
    if mips < 2 or min(w, h) > 16 or FORMATS.get(fmt, (0, 0, ''))[2] not in ('dxt1', 'dxt3', 'dxt5', 'dxt5a'):
        return None
    return (0, 16) if w > h else (16, 0)


def mip_levels(base, chain, w, h, fmt, endian, mips):
    """The texture's own levels as linear blocks, [level 0, level 1, ...] (2026-12-13). The chain: each level tiled like a base level
    of its size (padded to 32 x 32 blocks, whole 4 KB pages), from 16 texels on all in one page (Xenia GetPackedMipOffset)."""
    bs, bpb, _ = FORMATS[fmt]
    pk = packed_base(w, h, fmt, mips)
    if pk:
        chain = base  # (every level in the base's page)
    out = [_blocks(swap(bytes(base), endian), w, h, bs, bpb, *((pk[0] // bs, pk[1] // bs) if pk else (0, 0)))]
    if out[0] is None:
        return None
    raw, o = swap(bytes(chain), endian), 0
    lw, lh = int(np.ceil(np.log2(w))), int(np.ceil(np.log2(h)))
    first = max(1, min(lw, lh) - 4)  # (the first level in the packed page)
    for m in range(1, mips):
        mw, mh = max(w >> m, 1), max(h >> m, 1)
        x = y = 0
        if min(lw, lh) - m < 4 or m >= first and min(mw, mh) <= 16:
            pb = max(0, min(lw, lh) - 4)
            k = m - pb
            if k < 3:
                x, y = (0, 16 >> k) if lw > lh else (16 >> k, 0)
            else:
                d = (1 << (max(lw, lh) - pb)) >> (k - 2)
                x, y = (d, 0) if lw > lh else (0, d)
            lv = _blocks(raw[o:], mw, mh, bs, bpb, x // bs, y // bs)
        else:
            lv = _blocks(raw[o:], mw, mh, bs, bpb)
            o += (max(32, ((mw + bs - 1) // bs + 31) // 32 * 32) * max(32, ((mh + bs - 1) // bs + 31) // 32 * 32) * bpb + 4095) // 4096 * 4096
        if lv is None:
            break
        out.append(lv)
    return out


BC_KINDS = {'dxt1': 1, 'dxt3': 3, 'dxt5': 5, 'dxt5a': 4}  # (4: one channel, read as grey)


def bc_file(levels, w, h, fmt):
    """The viewer's texture file (.bct): 'BCT1', u32 kind (1 / 3 / 5 = DXT, 4 = one channel, BC4), width, height, levels; then their blocks."""
    return b'BCT1' + struct.pack('<4I', BC_KINDS[FORMATS[fmt][2]], w, h, len(levels)) + b''.join(levels)


def _linear(blocks, w, h, fmt):
    """RGBA of a level's linear blocks."""
    bs, bpb, kind = FORMATS[fmt]
    b = np.frombuffer(blocks, np.uint8).reshape(-1, bpb)
    bw, bh = (w + 3) // 4, (h + 3) // 4
    if kind == 'dxt5a':
        a = _dxt5_alpha(b)
        return np.stack([a, a, a, a], 2).reshape(bh, bw, 4, 4, 4).transpose(0, 2, 1, 3, 4).reshape(bh * 4, bw * 4, 4)[:h, :w]
    rgb, a = _dxt_colour(b if kind == 'dxt1' else b[:, 8:], kind == 'dxt1')
    if kind == 'dxt5':
        a = _dxt5_alpha(b[:, :8])
    elif kind == 'dxt3':
        a = np.stack([((b[:, i // 2] >> (4 * (i & 1))) & 15).astype(np.int32) * 17 for i in range(16)], 1)
    return np.concatenate([rgb, a[:, :, None]], 2).reshape(bh, bw, 4, 4, 4).transpose(0, 2, 1, 3, 4).reshape(bh * 4, bw * 4, 4)[:h, :w]


def _flat_blocks(img, fmt):
    """img (h, w, 4) as blocks of one colour each: for levels the file does not have (a few texels, or far past its last)."""
    kind = FORMATS[fmt][2]
    h, w = img.shape[:2]
    bh, bw = (h + 3) // 4, (w + 3) // 4
    p = np.pad(img, ((0, bh * 4 - h), (0, bw * 4 - w), (0, 0)), mode='edge').reshape(bh, 4, bw, 4, 4).mean((1, 3)).reshape(-1, 4)
    out = b''
    for r, g, b, a in p:
        c = int(r * 31 / 255 + 0.5) << 11 | int(g * 63 / 255 + 0.5) << 5 | int(b * 31 / 255 + 0.5)
        al = int(a + 0.5)
        if kind == 'dxt5a':
            out += struct.pack('<BB6x', int(r + 0.5), int(r + 0.5))
            continue
        out += (struct.pack('<BB6x', al, al) if kind == 'dxt5' else bytes([(al >> 4) * 17] * 8) if kind == 'dxt3' else b'')
        out += struct.pack('<HHI', c, c, 0xFFFFFFFF if kind == 'dxt1' and al < 128 else 0)
    return out


def bc_of(data, at, ent, mips, chain_at=None):
    """The .bct file of a texture at data[at:] (its chain behind its base level's whole pages, or at chain_at in (data, offset)), or
    None: not a DXT format, not a power of two, or no levels of its own (the viewer then makes its own from the PNG)."""
    w, h, fmt = ent['w'], ent['h'], ent['format']
    if FORMATS.get(fmt, (0, 0, ''))[2] not in BC_KINDS or w & (w - 1) or h & (h - 1) or w < 4 or h < 4 or mips < 2:
        return None
    bs, bpb, _ = FORMATS[fmt]
    size = max(32, w // bs) * max(32, h // bs) * bpb * (2 if packed_base(w, h, fmt, mips) else 1)
    cd, co = chain_at or (data, at + (size + 4095) // 4096 * 4096)
    lv = mip_levels(data[at:at + size], cd[co:co + 2 * size + 65536], w, h, fmt, ent['endian'], mips)
    if not lv or len(lv) < 2:
        return None
    while max(w >> (len(lv) - 1), h >> (len(lv) - 1)) > 1:
        m = len(lv)
        pw, ph, mw, mh = max(w >> (m - 1), 1), max(h >> (m - 1), 1), max(w >> m, 1), max(h >> m, 1)
        im = _linear(lv[-1], pw, ph, fmt).astype(np.float64)
        lv.append(_flat_blocks(im.reshape(mh, ph // mh, mw, pw // mw, 4).mean((1, 3)), fmt))
    return bc_file(lv, w, h, fmt)


def load_bix(path_header, path_base=None):
    """The base level of a BIX texture as RGBA8, or None."""
    hdr = bix_header(open(path_header, 'rb').read(64))
    if hdr is None:
        return None
    base = open(path_base, 'rb').read() if path_base else b''
    return decode(base[:hdr['base']], hdr['w'], hdr['h'], hdr['format'], hdr['endian'])


def xds_header(data):
    """A car texture (.xds, in the car / wheel zips: nodamage[_lod0], lights[_lod0], interior_lod0, ..., 2026-11-23):
    0x34 bytes of header holding a Xenos texture fetch constant at 0x1C (6 big-endian dwords), then the data. dword 0
    bit 31 = tiled, bits 22-30 = pitch / 32; dword 1 low 6 bits = format, bits 6-7 = endian; dword 2 = width - 1 (bits
    0-12), height - 1 (13-25). Car colour textures are sRGB values without the gamma flag (FM3-FORMATS.md)."""
    d0, d1, d2 = struct.unpack_from('>3I', data, 0x1C)
    return {'w': (d2 & 0x1FFF) + 1, 'h': ((d2 >> 13) & 0x1FFF) + 1, 'format': d1 & 63, 'endian': (d1 >> 6) & 3,
            'tiled': bool(d0 >> 31), 'pitch': ((d0 >> 22) & 0x1FF) * 32, 'data_at': 0x34}


def load_xds(path):
    """The base level of a car .xds texture as RGBA8 (h, w, 4), or None."""
    data = open(path, 'rb').read()
    h = xds_header(data)
    return decode(data[h['data_at']:], h['w'], h['h'], h['format'], h['endian'], tiled=h['tiled'], pitch=h['pitch'] or None)


def load_stx(path):
    r"""A track's <track>.stx.bin (CAFF container): the lightmap atlases (`_0x<id>_a`) and the low-resolution stream
    copies of the .bix textures (`_0x<id>_s`).

    CAFF header 0x190 bytes ('CAFF21.11.05.0034', u32 at 0x14 count, .data size at 0x60, .gpu size at 0x88), then
    .data, then .gpu. In .data: one 128-byte record per texture ('texture\0' '04.05.05.0032', u32 format word as
    BIX0, ..., u16 width, u16 height at +0x24, ..., u8 mip count at +0x30), the source file names
    ('...\compiled\_0x<id>_s.bin' / '_a.bin'), then a 28-byte table per texture whose words 5 and 6 give the GPU
    offset: (w5 & 0xFFFF) << 16 | w6 >> 16.

    Returns {'atlases': {id: entry}, 'stream': {id: entry}} with entry = {'w', 'h', 'format', 'endian', 'mips', 'offset'};
    use decode_stx(path_bytes, entry) for the pixels."""
    import re
    b = open(path, 'rb').read()
    if b[:4] != b'CAFF':
        raise ValueError('not a CAFF file')
    dsize = struct.unpack_from('>I', b, 0x60)[0]
    d = b[0x190:0x190 + dsize]
    recs = [m.start() for m in re.finditer(rb'texture\x0004\.05', d)]
    names = [m.group(1).decode() for m in re.finditer(rb'_0x([0-9A-Fa-f]{8}_[as])\.bin\x00', d)]
    if len(names) != len(recs):
        raise ValueError('stx: %d records, %d names' % (len(recs), len(names)))
    table = d.find(b'\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00\x74')
    out = {'atlases': {}, 'stream': {}, 'gpu': 0x190 + dsize}
    for i, (r, n) in enumerate(zip(recs, names)):
        word = struct.unpack_from('>I', d, r + 0x18)[0]
        w, h = struct.unpack_from('>HH', d, r + 0x24)
        w5, w6 = struct.unpack_from('>II', d, table + 28 * i + 20)
        ent = {'w': w, 'h': h, 'format': word & 63, 'endian': (word >> 6) & 3, 'mips': d[r + 0x30],
               'offset': ((w5 & 0xFFFF) << 16) | (w6 >> 16)}
        out['atlases' if n.endswith('_a') else 'stream'][int(n[:8], 16)] = ent
    regular = sum(d[table + 28 * i + 12:table + 28 * i + 16] == b'\x00\x00\x00\x74' for i in range(len(recs)))
    if FM4 and recs and regular < 0.9 * len(recs):
        # (FM4, 2026-12-16) the table is not 28-byte records there (TopGear: 276 of 565 records in step, FM3's .stx 99 %+):
        # its entries vary in length (14-byte 0x0070 entries between). It is a fix-up stream; the textures with GPU data have u16 0x74, u16 0x105, u32 object (texture
        # i + 1), u32 GPU offset, u32 size, then a 0x020c entry. Their offsets from that; the rest (small stream copies,
        # 373 of 565 on TopGear, no such entry) from their records (below); atlases with neither are dropped.
        # (2026-12-16, later) The other textures (the small stream copies) carry their own addresses in the record: u32 base
        # at +0x28, u32 mip chain at +0x2C (the fix-up ones hold 0 / 0xFFFFFFFF there), counted from the end of the
        # fix-up textures' data (TopGear: 0x3BB000; the last copy ends 0x1000 before the .gpu section's end, 0x8D3000).
        # Checked against the .bix of the same id (box-filtered to 32 x 32): median |diff| 8.4 over 320 copies (115 with the
        # 28-byte reading). The grass tufts' and tree walls' whole lightmaps (0x164, 0x28f, 0x292, 0x293) were black there.
        gpu = {}
        for m in re.finditer(rb'\x00\x74\x01\x05(.{4})(.{4})(.{4})(?=\x02\x0c|\Z)', d[table:], re.S):
            i_, o_, s_ = struct.unpack('>3I', m.group(1) + m.group(2) + m.group(3))
            gpu[i_] = (o_, s_)
        origin = max((o_ + s_ for o_, s_ in gpu.values()), default=0)
        for i, (r, n) in enumerate(zip(recs, names)):
            base_, mip_ = struct.unpack_from('>II', d, r + 0x28)
            if i + 1 in gpu:
                out['atlases' if n.endswith('_a') else 'stream'][int(n[:8], 16)]['offset'] = gpu[i + 1][0]
            elif mip_ != 0xFFFFFFFF:
                out['atlases' if n.endswith('_a') else 'stream'][int(n[:8], 16)]['offset'] = origin + base_
            elif n.endswith('_a'):
                out['atlases'].pop(int(n[:8], 16), None)
    return out


def load_caff_texture(path):
    r"""One texture in its own CAFF container (a track's _0x<id>.bin, where the texture has no .bix pair: 290 on
    CrownJewel, e.g. the grandstand canopy's burlap, whose .stx stream copy is 32 x 32): (data, stx-like dict, entry)
    for decode_stx, or None. Record as in load_stx (format word at +0x18, width / height at +0x24); the GPU data
    follows the .data section, at offset 0."""
    import re
    b = open(path, 'rb').read()
    if b[:4] != b'CAFF':
        return None
    dsize = struct.unpack_from('>I', b, 0x60)[0]
    d = b[0x190:0x190 + dsize]
    m = re.search(rb'texture\x0004\.05', d)
    if not m:
        return None
    r = m.start()
    word = struct.unpack_from('>I', d, r + 0x18)[0]
    w, h = struct.unpack_from('>HH', d, r + 0x24)
    return b, {'gpu': 0x190 + dsize}, {'w': w, 'h': h, 'format': word & 63, 'endian': (word >> 6) & 3, 'mips': d[r + 0x30], 'offset': 0}


def decode_stx(data, stx, ent):
    """Pixels of one stx entry (data = the whole .stx.bin)."""
    o = stx['gpu'] + ent['offset']
    bs, bpb, _ = FORMATS.get(ent['format'], (4, 16, ''))
    size = max(32, (ent['w'] + bs - 1) // bs) * max(32, (ent['h'] + bs - 1) // bs) * bpb
    pk = packed_base(ent['w'], ent['h'], ent['format'], ent.get('mips', 1))
    if pk:
        b = _blocks(swap(bytes(data[o:o + 2 * size]), ent['endian']), ent['w'], ent['h'], bs, bpb, pk[0] // bs, pk[1] // bs)
        if b is not None:
            return _linear(b, ent['w'], ent['h'], ent['format']).astype(np.uint8)
    return decode(data[o:o + size], ent['w'], ent['h'], ent['format'], ent['endian'])


def stx_atlas_of(stx, piece_id):
    """The lightmap atlas holding a .pvs atlas entry: the largest atlas id <= the entry's id, among the DXT1 atlases
    (Ladera's one DXT5 atlas, 0x28f, never matched a captured lightmap; entries in its id range belong to the DXT1 atlas
    before it, as the capture shows for the distant matte terrain)."""
    ids = sorted(a for a, e in stx['atlases'].items() if e['format'] == 18)
    best = None
    for a in ids:
        if a <= piece_id:
            best = a
    return best


def stx_assign(stx, textures, data=None):
    """{entry id: atlas id} for a .pvs texture table (or several, joined), 2026-12-12. Several atlases are filled at the same
    time (LeMans: 0x54f gets slots 0-17, then 0x581 opens for three tiles while 0x54f goes on with 18-99), so "the largest
    atlas id <= the entry's id" (stx_atlas_of) read ~100 of LeMans' tree lightmaps from 0x581's empty part: black trees.
    Here each entry, in id order, goes to the atlas (opened before it) where its rectangle is free and follows the last one
    of its size most closely (the tiles of one size are laid out row by row); ties: the newer atlas. With data (the whole
    .stx.bin) an atlas whose picture is empty there comes after every one that has something."""
    ids = sorted(stx['atlases'])
    ents = {}
    for e in textures:
        sx, sy, ox, oy = e['rect']
        if sx < 0.5 and sy < 0.5 and e['id'] not in ents:
            ents[e['id']] = e['rect']
    taken = {a: [] for a in ids}
    last = {}  # (atlas, w, h) -> the position of its last tile of that size
    img = {a: decode_stx(data, stx, stx['atlases'][a]) for a in ids} if data is not None else {}
    out = {}
    for i in sorted(ents):
        sx, sy, ox, oy = (round(v * 512) for v in ents[i])
        w, h = max(sx, 1), max(sy, 1)
        pos = oy * 512 + ox
        best = None
        for a in ids:
            if a > i:
                break
            if max(w, h) <= 2 and stx['atlases'][a]['format'] == 59:
                continue  # (one light value for a whole decal or tuft: the DXT5A atlases' unused part is a grey checker there)
            if any(ox < x1 and x0 < ox + w and oy < y1 and y0 < oy + h for x0, y0, x1, y1 in taken[a]):
                continue
            l = last.get((a, w, h))
            gap = pos - l if l is not None and pos > l else 1 << 20  # (its first tile of this size, or behind the last one)
            if i == a:
                gap = -1  # (the atlas is named after its first tile)
            im = img.get(a)
            empty = im is not None and int(im[oy:oy + h, ox:ox + w, :3].max(initial=0)) == 0
            if best is None or (empty, gap, -a) < best[0]:
                best = ((empty, gap, -a), a)
        if best is None:
            continue
        a = best[1]
        out[i] = a
        taken[a].append((ox, oy, ox + w, oy + h))
        last[(a, w, h)] = pos
    return out


def load_xpr_cube(path):
    """A track's staticcarcubemap.xpr (XPR2: 'XPR2', u32 header size, u32 data size, u32 count, entries 'TXCM' + offsets
    + name, then a D3D texture header whose last 6 dwords are the fetch constant; data from header size + 12): the
    static environment cube the game reflects in car paint and window glass. Faces (D3D order +X, -X, +Y, -Y, +Z, -Z)
    as six RGBA8 images, or None. Ladera: 256 x 256 DXT5, endian 1, tiled, faces every 64 KiB."""
    b = open(path, 'rb').read()
    if b[:4] != b'XPR2' or b[16:20] != b'TXCM':
        return None
    hdr = struct.unpack_from('>I', b, 4)[0]
    data = b[hdr + 12:]
    d0, d1, d2 = struct.unpack_from('>3I', b, 0x58)
    fmt, endian = d1 & 63, (d1 >> 6) & 3
    w, h = (d2 & 0x1FFF) + 1, ((d2 >> 13) & 0x1FFF) + 1
    if fmt not in FORMATS:
        return None
    bs, bpb, _ = FORMATS[fmt]
    face = max(32, (w + bs - 1) // bs) * max(32, (h + bs - 1) // bs) * bpb
    face = (face + 4095) // 4096 * 4096
    return [decode(data[k * face:(k + 1) * face], w, h, fmt, endian) for k in range(6)]


def fm4_to_fm3_colour(img):
    """(2026-12-18) An FM4 colour texture's RGB in FM3's colour space. FM4 stores colour textures for the Xbox 360's
    piecewise-linear gamma (fetched with the gamma flag), FM3 plain sRGB: FM4 = PWL^-1(sRGB -> linear(FM3)), alpha
    unchanged (ForzaStudio EVO's CarPort ConvertMotorsport3Texture notes, measured on the Supra in both games). Here
    the inverse: PWL (linear, 8-bit scale: g < 64: g / 4; < 96: 16 + (g - 64) / 2; < 192: 32 + (g - 96); else
    128 + (g - 192) * 127 / 63), then linear -> sRGB. Normal maps are linear in both games: not for them."""
    import numpy as _np
    g = _np.arange(256, dtype=_np.float64)
    lin = _np.where(g < 64, g / 4.0, _np.where(g < 96, 16 + (g - 64) / 2.0, _np.where(g < 192, 32 + (g - 96), 128 + (g - 192) * 127.0 / 63.0))) / 255.0
    srgb = _np.where(lin <= 0.0031308, lin * 12.92, 1.055 * _np.power(lin, 1 / 2.4) - 0.055)
    lut = _np.clip(_np.round(srgb * 255.0), 0, 255).astype(_np.uint8)
    out = img.copy()
    out[..., :3] = lut[img[..., :3]]
    return out
