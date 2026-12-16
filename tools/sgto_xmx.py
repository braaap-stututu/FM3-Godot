"""sgto_xmx.py: Sega GT Online (original Xbox, EU) file readers for the sgto import (sgto_track.py, sgto_car.py).
Formats and how they were verified: SGTO-IMPORT.md. Python + numpy (+ PIL for the textures). Little-endian throughout.

    AFS archive   (Sega) 'AFS\\0', u32 count, count x (u32 offset, u32 size), then (u32 offset, u32 size) of a name
                  table of count x 48 bytes (32-byte name, date words). Every entry here is a plain-Deflate zip:
                  pic_<x>.zip (DDS textures), xmx_<x>.zip (models), col_<x>.zip (collision), svi_<x>.zip (shadows).
    xiso          read_xiso(): the Xbox disc filesystem (as the recomp's tools\\export_all_textures.py reads it).
    .xmx model    see load_xmx().
    texture key   a material stage's u32 key = archive << 20 | (1 + index of the DDS in the pic zip's names sorted
                  byte-wise (uppercase first)); the archive number is per afs (course04 = 0x01f, jiotto_caspita = 0x087).
"""
import io
import os
import struct
import zipfile

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, '..'))  # frame-ir
SGTO = os.path.normpath(os.path.join(ROOT, '..', '..', 'sega GT online'))
AFS_DIR = os.path.join(SGTO, 'release', 'cache', 'xbox-utility', 'afs')  # the recomp's copy of the disc's afs\\
ISO = os.path.join(SGTO, 'Sega GT Online (Europe).xiso.iso')
WORK = os.path.join(ROOT, 'work', 'sgto')


# ---------------------------------------------------------------- archives

def read_xiso(iso_path):
    """{lower-case path: (sector, size)} of an Xbox disc image, and the image's base offset."""
    f = open(iso_path, 'rb')
    base = None
    for off in (0, 0x18300000, 0xFD90000):
        f.seek(off + 32 * 2048)
        if f.read(20) == b'MICROSOFT*XBOX*MEDIA':
            base = off
            break
    if base is None:
        raise RuntimeError('not an Xbox disc image: %s' % iso_path)
    root_sec, root_sz = struct.unpack('<II', f.read(8))
    files = {}

    def walk(sec, sz, prefix):
        f.seek(base + sec * 2048)
        buf = f.read(sz)
        todo, seen = [0], set()
        while todo:
            o = todo.pop()
            if o in seen or o + 14 > len(buf):
                continue
            seen.add(o)
            left, right, fsec, fsz, attr, nlen = struct.unpack_from('<HHIIBB', buf, o)
            if left == 0xFFFF and right == 0xFFFF and fsec == 0xFFFFFFFF:
                continue
            name = buf[o + 14:o + 14 + nlen].decode('ascii', 'replace')
            path = prefix + '/' + name if prefix else name
            if attr & 0x10:
                if fsec and fsz:
                    walk(fsec, fsz, path)
            else:
                files[path.lower()] = (fsec, fsz)
            for c in (left, right):
                if c and c != 0xFFFF:
                    todo.append(c * 4)

    walk(root_sec, root_sz, '')
    f.close()
    return files, base


def afs_bytes(name, afs_dir=AFS_DIR, iso=ISO):
    """The bytes of afs\\<name>.afs: from the recomp's extracted copy if present, else from the disc image."""
    p = os.path.join(afs_dir, name + '.afs')
    if os.path.isfile(p):
        return open(p, 'rb').read()
    files, base = read_xiso(iso)
    sec, sz = files['afs/%s.afs' % name.lower()]
    with open(iso, 'rb') as f:
        f.seek(base + sec * 2048)
        return f.read(sz)


def afs_entries(data):
    """[(name, bytes)] of an AFS archive."""
    if data[:3] != b'AFS':
        raise ValueError('not an AFS archive')
    cnt = struct.unpack_from('<I', data, 4)[0]
    dir_off = struct.unpack_from('<I', data, 8 + cnt * 8)[0]
    out = []
    for i in range(cnt):
        o, s = struct.unpack_from('<II', data, 8 + i * 8)
        name = data[dir_off + i * 48:dir_off + i * 48 + 32].split(b'\0')[0].decode('ascii', 'replace') \
            if dir_off else 'entry_%d' % i
        out.append((name, data[o:o + s]))
    return out


def extract_afs(name, work=WORK):
    """Extracts every zip of afs\\<name>.afs once into work\\<name>\\<zip stem>\\; the folder."""
    dst = os.path.join(work, name)
    stamp = os.path.join(dst, '.extracted')
    if os.path.isfile(stamp):
        return dst
    for ename, blob in afs_entries(afs_bytes(name)):
        sub = os.path.join(dst, os.path.splitext(ename)[0])
        os.makedirs(sub, exist_ok=True)
        if blob[:4] != b'PK\x03\x04':
            open(os.path.join(sub, ename), 'wb').write(blob)
            continue
        with zipfile.ZipFile(io.BytesIO(blob)) as z:
            names = []
            for info in z.infolist():
                open(os.path.join(sub, info.filename), 'wb').write(z.read(info))
                names.append(info.filename)
        with open(os.path.join(sub, '.zip_order.txt'), 'w', newline='\n') as f:
            f.write('\n'.join(names) + '\n')
    open(stamp, 'w').close()
    return dst


# ---------------------------------------------------------------- textures

def pic_names(pic_dir):
    """The pic zip's DDS names in key order (key low 20 bits - 1 = index)."""
    return sorted(n for n in os.listdir(pic_dir) if n.lower().endswith('.dds'))


def unswizzle(buf, w, h, bpp):
    """Xbox (Morton) swizzled texels -> linear rows."""
    a = np.frombuffer(buf[:w * h * bpp], np.uint8).reshape(w * h, bpp)
    xx, yy = np.meshgrid(np.arange(w, dtype=np.int64), np.arange(h, dtype=np.int64))
    idx = np.zeros_like(xx)
    bit, ob, mx, my = 1, 1, w, h
    while mx > 1 or my > 1:
        if mx > 1:
            idx |= np.where(xx & bit, ob, 0)
            ob <<= 1
            mx >>= 1
        if my > 1:
            idx |= np.where(yy & bit, ob, 0)
            ob <<= 1
            my >>= 1
        bit <<= 1
    return a[idx].reshape(h, w, bpp)


def decode_dds(raw):
    """RGBA uint8 array of the top mip of an Xbox DDS (DXT1/3/5 linear blocks; 32 / 16 bpp swizzled)."""
    from PIL import Image
    h, w = struct.unpack_from('<II', raw, 12)
    fourcc = raw[84:88]
    bpp = struct.unpack_from('<I', raw, 88)[0]
    if fourcc in (b'DXT1', b'DXT2', b'DXT3', b'DXT4', b'DXT5'):
        if fourcc in (b'DXT2', b'DXT4'):
            raw = raw[:84] + (b'DXT3' if fourcc == b'DXT2' else b'DXT5') + raw[88:]
        return np.asarray(Image.open(io.BytesIO(raw)).convert('RGBA'))
    data = raw[128:]
    if bpp == 32:
        a = unswizzle(data, w, h, 4) if w > 1 or h > 1 else np.frombuffer(data[:4], np.uint8).reshape(1, 1, 4)
        return a[..., [2, 1, 0, 3]].copy()
    if bpp == 8:
        a = unswizzle(data, w, h, 1)[..., 0]
        return np.dstack([a, a, a, np.full_like(a, 255)])
    if bpp == 16:
        px = unswizzle(data, w, h, 2).copy().view(np.uint16)[..., 0].astype(np.uint32)
        am = struct.unpack_from('<4I', raw, 92)[3]
        if am == 0xF000:
            r, g, b, a = ((px >> 8) & 15) * 17, ((px >> 4) & 15) * 17, (px & 15) * 17, ((px >> 12) & 15) * 17
        elif am == 0x8000:
            r, g, b = ((px >> 10) & 31) * 255 // 31, ((px >> 5) & 31) * 255 // 31, (px & 31) * 255 // 31
            a = np.where(px & 0x8000, 255, 0)
        else:
            r, g, b = ((px >> 11) & 31) * 255 // 31, ((px >> 5) & 63) * 255 // 63, (px & 31) * 255 // 31
            a = np.full_like(px, 255)
        return np.dstack([r, g, b, a]).astype(np.uint8)
    raise ValueError('DDS format %r / %d bpp' % (fourcc, bpp))


def save_png(rgba, path, max_size=1024):
    """Writes RGB or RGBA (when > 1 % of texels have alpha < 128); returns 'MASK' / 'BLEND' / None by the alpha."""
    from PIL import Image
    im = Image.fromarray(rgba, 'RGBA')
    if max(im.size) > max_size:
        s = max_size / max(im.size)
        im = im.resize((max(1, int(im.width * s)), max(1, int(im.height * s))), Image.LANCZOS)
    a = rgba[..., 3]
    alpha = None
    if (a < 128).mean() > 0.01:
        alpha = 'MASK'
    elif (a < 250).mean() > 0.05:
        alpha = 'BLEND'
    (im if alpha else im.convert('RGB')).save(path)
    return alpha


# ---------------------------------------------------------------- models

FVF_XYZ, FVF_NORMAL, FVF_DIFFUSE, FVF_SPECULAR = 0x002, 0x010, 0x040, 0x080
MAT_SIZE = 0xE8   # bytes per material record
DRAW_SIZE = 0x48  # bytes per draw record


def unpack_normals(w):
    """Xbox NORMPACKED3: x 11 bits, y 11 bits, z 10 bits, each signed."""
    w = w.astype(np.int64)
    x = ((w & 0x7FF) ^ 0x400) - 0x400
    y = (((w >> 11) & 0x7FF) ^ 0x400) - 0x400
    z = (((w >> 22) & 0x3FF) ^ 0x200) - 0x200
    n = np.stack([x / 1023.0, y / 1023.0, z / 511.0], 1)
    return (n / np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-9)).astype(np.float32)


def strip_to_tris(s):
    """Triangle strip (D3D order: odd triangles swapped) -> triangle list, degenerates dropped."""
    s = np.asarray(s, np.int64)
    if len(s) < 3:
        return np.zeros((0, 3), np.int64)
    a, b, c = s[:-2], s[1:-1], s[2:]
    odd = (np.arange(len(a)) & 1).astype(bool)
    t = np.stack([np.where(odd, b, a), np.where(odd, a, b), c], 1)
    keep = (t[:, 0] != t[:, 1]) & (t[:, 1] != t[:, 2]) & (t[:, 0] != t[:, 2])
    return t[keep]


def load_xmx(path):
    """One .xmx model ('LDMX' 'XOBX' u32 0x00050000 u32 size; every offset below is from file offset 0x10):
        0x10 'LEDM' model header: +0x1c f32 centre[3], f32 radius? ; +0x28 u32 material count, +0x2c u32 offset of the
             material records (after 'RTAM'), +0x30 u32 total vertices, +0x34 u32 ?
        material records, 0xE8 bytes each: +4 u32 flags (0x99xx), +0xc f32 centre[3], +0x1c ARGB, ARGB, ARGB, f32 power,
             +0x34 f32 diffuse RGBA, ambient RGBA, specular RGBA, emissive RGBA, f32 power, +0x78 u32 draw count,
             u32 draw offset, u32 ?, u32 ?, u32 stage count?, u32 0, then 4 stages x 5 words (u32 texture key, u32 stage
             flags (0x8000 | wrap / filter bits; 0x0e00 bits = environment / specular cube stages), f32, 0, 0)
        'MNXT' (empty here), 'VPRG' draw records 0x48 bytes: +0 u32 0x18c / 0x180 / 0x10c / 0x100, +8 u32 vertex count,
             +0x10 u32 vertex offset, +0x28 u32 FVF, +0x2c u32 stride, +0x40 u32 index offset, +0x44 u32 index count
        'XTRV' vertex data, 'XDNI' u16 indices (triangle strips).
    FVF 0x112 (24 bytes): position f32[3], normal NORMPACKED3, UV f32[2]; 0x1c2 (28): position, diffuse ARGB,
    specular ARGB, UV. Returns a list of draws: dict(P, N, C, UV, T, mat) in the file's own (D3D, left-handed) space."""
    d = open(path, 'rb').read()
    if d[:8] != b'LDMXXOBX':
        raise ValueError('not an xmx: %s' % path)
    nmat, moff = struct.unpack_from('<II', d, 0x38)
    draws = []
    for i in range(nmat):
        mo = 0x10 + moff + i * MAT_SIZE
        w = struct.unpack_from('<58I', d, mo)
        f = struct.unpack_from('<58f', d, mo)
        stages = []
        for s in range(4):
            key, flags = w[36 + s * 5], w[37 + s * 5]
            if key:
                stages.append((key, flags, f[38 + s * 5]))
        mat = {'index': i, 'flags': w[1], 'argb': w[7:10], 'diffuse': f[13:17], 'ambient': f[17:21],
               'specular': f[21:25], 'emissive': f[25:29], 'power': f[29], 'stages': stages}
        for k in range(w[30]):
            r = struct.unpack_from('<18I', d, 0x10 + w[31] + k * DRAW_SIZE)
            nv, vo, fvf, st, io_, ni = r[2], r[4], r[10], r[11], r[16], r[17]
            raw = np.frombuffer(d, np.uint8, nv * st, 0x10 + vo).reshape(nv, st)
            P = raw[:, 0:12].copy().view(np.float32).reshape(nv, 3)
            o = 12
            N = C = None
            if fvf & FVF_NORMAL:
                N = unpack_normals(raw[:, o:o + 4].copy().view(np.uint32)[:, 0])
                o += 4
            if fvf & FVF_DIFFUSE:
                C = raw[:, o:o + 4][:, [2, 1, 0, 3]].astype(np.float32) / 255.0  # BGRA bytes
                o += 4
            if fvf & FVF_SPECULAR:
                o += 4
            UV = raw[:, o:o + 8].copy().view(np.float32).reshape(nv, 2) if (fvf >> 8) & 0xF else None
            idx = np.frombuffer(d, np.uint16, ni, 0x10 + io_)
            draws.append({'P': P, 'N': N, 'C': C, 'UV': UV, 'T': strip_to_tris(idx), 'mat': mat, 'fvf': fvf,
                          'mode': r[0]})
    return draws


ALPHA_FLAGS = 0x10040  # material flag bits under which a texture's alpha is transparency (course04: 0x99x0 / 0x1990x)


def base_stage(mat):
    """The material's base texture stage (key, flags) or None: the first stage that is not an environment /
    specular cube stage (flag bits 0x0e00) and has the 0x8000 'texture' bit."""
    for key, flags, _ in mat['stages']:
        if flags & 0x8000 and not flags & 0x0E00 and key >> 20:
            return key, flags
    return None


def to_gltf(P):
    """Game space -> glTF: unchanged. The game's space is right-handed, y up (the signs' text reads the right way round
    with no axis flip; with z negated, as for a D3D left-handed space, it read mirrored): metres on the courses,
    decimetres on the cars (sgto_car.py scales and turns them)."""
    return P.astype(np.float32).copy()


def orient(T, P, N):
    """Triangles of a strip (strip_to_tris order: counter-clockwise fronts in the game's right-handed space, as glTF).
    Where vertex normals exist, each triangle is flipped to agree with them (a few strips start on the other parity);
    the fraction that agreed with the strip order is returned too."""
    T = T.copy()
    if N is None or not len(T):
        return T, None
    Pg, Ng = to_gltf(P), to_gltf(N)
    fn = np.cross(Pg[T[:, 1]] - Pg[T[:, 0]], Pg[T[:, 2]] - Pg[T[:, 0]])
    vn = Ng[T[:, 0]] + Ng[T[:, 1]] + Ng[T[:, 2]]
    dot = (fn * vn).sum(1)
    bad = dot < 0
    agree = float((dot >= 0).mean())
    T[bad] = T[bad][:, ::-1]
    return T, agree
