"""An imported track as an FM3 DLC package: a track of its own in the game's menus, nothing of the game replaced.

    python tools/import_dlc.py --name "PGR3 London" --col <track.col> --ai <dir> --ai-name <base> [--ribbon 20]
        [--track-id 400] [--env-id 100] [--package 4D53084DFFFF0001] [--grid "back,right,yaw;..."]

How FM3's own track packs do it (Disc 2's 0045 / 0060, IMPORT-INGAME.md "As DLC"): a package folder in the
recomp's <user>\\dlc\\<package> (+ <package>.title, the name in UTF-16 LE; + <package>.license, the mask as 8 hex
digits, written last: a finished install), whose Media\\DLCZips\\<x>_pri_<n>.zip overlays game:\\Media and carries
media/db/patch/<priority>_merge.slt, rows merged into the game database (INSERT .. SELECT * FROM filedb.<table>:
rows with new ids are added). A track is a Tracks row naming an environment (MediaName) and a ribbon: CrownJewel
already appears as three venues (Environments 4, 28, 29, all MediaName CrownJewel). So the import becomes a new
venue (an Environments row of its own) with one layout on a new ribbon of CrownJewel (Ribbon_20 ..), whose files
are the import's: the collision, the visibility cells (CrownJewel 04's, extended), the AI line and its per-segment
data, an empty crowd and cones; CrownJewel's models stay what the game draws (Godot draws the import's scene).
"""
import argparse
import io
import os
import shutil
import sqlite3
import sys
import tempfile
import zipfile

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fm3_mlp  # noqa: E402
import fm3_pvs  # noqa: E402
import fm3_geo_gen  # noqa: E402
import import_ingame as ii  # noqa: E402

TEMPLATE_RIBBON = 4  # (CrownJewel 04: the cameras, cube map, audio and visibility cells copied)
TEMPLATE_TRACK = 175  # (CrownJewel 14_R, the test grid's layout: the Tracks row's other columns)


def fm3_extra(extra, data_offset):
    """A central-directory extra block with FM3's field 0x1123 (4 bytes: the member data's absolute offset in the zip)
    set: FM3's own zips carry it on every member and the game reads the data from there (without it, members of our
    zips were read from the wrong place and the race load crashed, 2026-12-17); other fields kept."""
    import struct as st
    out, i = b'', 0
    while i + 4 <= len(extra):
        hid, sz = st.unpack_from('<HH', extra, i)
        if hid != 0x1123:
            out += extra[i:i + 4 + sz]
        i += 4 + sz
    return st.pack('<HHI', 0x1123, 4, data_offset) + out


def lzx_stored(data):
    """Xbox LZX (zip method 21) that only wraps the bytes: per 32 KB frame a chunk (u16 big-endian size) holding one
    uncompressed block (in the first chunk the E8-translation bit, 0; block type 3 and its 24-bit length, padded to 16
    bits; the repeat offsets R0-R2 as 3 x u32 1; the bytes; a pad byte after an odd length), as src/lzx.cpp decodes
    it. The game's zip reader reads FM3's LZX members, but not stored members of the size ours have."""
    import struct as st
    out = bytearray()
    first = True
    for at in range(0, max(len(data), 1), 0x8000):
        frame = data[at:at + 0x8000]
        bits, nbits = 0, 0
        if first:
            bits, nbits = 0, 1  # (no E8 translation)
            first = False
        bits = (bits << 3) | 3
        nbits += 3
        bits = (bits << 24) | len(frame)
        nbits += 24
        pad = (-nbits) % 16
        bits <<= pad
        nbits += pad
        words = b''.join(st.pack('<H', (bits >> (nbits - 16 * (k + 1))) & 0xFFFF) for k in range(nbits // 16))
        chunk = words + st.pack('<3I', 1, 1, 1) + frame + (b'\0' if len(frame) & 1 else b'')
        out += st.pack('>H', len(chunk)) + chunk
    return bytes(out)


def write_zip(path, members, lzx=False):
    """A zip as FM3's: version 10, the 0x1123 data-offset field in the central directory; stored members (method 0),
    or with lzx, method 21 (lzx_stored)."""
    import struct as st
    import zlib
    out = io.BytesIO()
    central = io.BytesIO()
    for name in sorted(members):
        data = members[name]
        nb = name.encode('latin1')
        crc = zlib.crc32(data) & 0xFFFFFFFF
        body, meth = (lzx_stored(data), 21) if lzx else (data, 0)
        off = out.tell()
        out.write(st.pack('<IHHHHHIIIHH', 0x04034B50, 10, 0, meth, 0, 0x21, crc, len(body), len(data), len(nb), 0))
        out.write(nb)
        out.write(body)
        ex = fm3_extra(b'', off + 30 + len(nb))
        central.write(st.pack('<IHHHHHHIIIHHHHHII', 0x02014B50, 10, 10, 0, meth, 0, 0x21, crc, len(body), len(data),
                              len(nb), len(ex), 0, 0, 0, 0, off))
        central.write(nb + ex)
    cd = central.getvalue()
    start = out.tell()
    out.write(cd)
    out.write(st.pack('<IHHHHIIH', 0x06054B50, 0, 0, len(members), len(members), len(cd), start, 0))
    open(path, 'wb').write(out.getvalue())


def zip_rename(src, dst, rename):
    """Copy a zip with its members renamed (rename(name) -> new name), the compressed data copied as it is (FM3's
    members are LZX, method 21, which Python cannot decompress): local headers rewritten, the central directory rebuilt."""
    import struct as st
    d = open(src, 'rb').read()
    e = d.rfind(b'PK\x05\x06')
    nent, cdsize, cdoff = st.unpack_from('<HII', d, e + 10)
    out = io.BytesIO()
    central = io.BytesIO()
    p = cdoff
    for _ in range(nent):
        (sig, vmade, vneed, flag, meth, mt, md, crc, csz, usz, nl, xl, cl, disk, iattr, eattr,
         loff) = st.unpack_from('<IHHHHHHIIIHHHHHII', d, p)
        name = d[p + 46:p + 46 + nl]
        extra = d[p + 46 + nl:p + 46 + nl + xl]
        comment = d[p + 46 + nl + xl:p + 46 + nl + xl + cl]
        p += 46 + nl + xl + cl
        lnl, lxl = st.unpack_from('<HH', d, loff + 26)
        data = d[loff + 30 + lnl + lxl:loff + 30 + lnl + lxl + csz]
        new = rename(name.decode('latin1')).encode('latin1')
        off = out.tell()
        extra = fm3_extra(extra, off + 30 + len(new))
        out.write(st.pack('<IHHHHHIIIHH', 0x04034B50, vneed, flag & ~0x08, meth, mt, md, crc, csz, usz, len(new), 0))
        out.write(new)
        out.write(data)
        central.write(st.pack('<IHHHHHHIIIHHHHHII', 0x02014B50, vmade, vneed, flag & ~0x08, meth, mt, md, crc, csz, usz,
                              len(new), len(extra), len(comment), disk, iattr, eattr, off))
        central.write(new + extra + comment)
    cd = central.getvalue()
    start = out.tell()
    out.write(cd)
    out.write(st.pack('<IHHHHIIH', 0x06054B50, 0, 0, nent, nent, len(cd), start, 0))
    open(dst, 'wb').write(out.getvalue())
    return nent


ENV_TABLE, TRACK_TABLE = 0x09FA, 0xC992


def write_names(dlc):
    """The name tables, every language, with every installed import's names (each package's import_names.json),
    written into every import package's overlay (the recomp's zip overlay applies packages in name order and a later
    one's table replaces an earlier one's: so each carries all). Returns how many packages."""
    import json
    pkgs, env, trk = [], {}, {}
    for d in sorted(os.listdir(dlc)):
        f = os.path.join(dlc, d, 'import_names.json')
        if os.path.exists(f) and os.path.exists(os.path.join(dlc, d + '.license')):
            n = json.load(open(f, encoding='utf-8'))
            env.update({int(k): v for k, v in n['env'].items()})
            trk.update({int(k): v for k, v in n['track'].items()})
            pkgs.append(os.path.join(dlc, d))
    st_root = os.path.join(ii.FM3, 'StringTables')
    tables = {}
    for lang in sorted(os.listdir(st_root)):
        for table, add in (('Environments', env), ('Tracks', trk)):
            f = os.path.join(st_root, lang, table + '.str')
            if os.path.exists(f):
                tables[(lang, table)] = lsb2_add(open(f, 'rb').read(), add)
    for p in pkgs:
        for (lang, table), data in tables.items():
            lp = os.path.join(p, 'overlay', 'game', 'media', 'stringtables', lang.lower() + '.zip', table + '.str')
            os.makedirs(os.path.dirname(lp), exist_ok=True)
            open(lp, 'wb').write(data)
    return len(pkgs)


def _font(size, bold=True):
    from PIL import ImageFont
    for f in (('arialbd.ttf' if bold else 'arial.ttf'), 'DejaVuSans-Bold.ttf'):
        try:
            return ImageFont.truetype(f, size)
        except OSError:
            pass
    return ImageFont.load_default()


def _fit_text(draw, text, w, h, bold=True):
    size = h
    while size > 6:
        f = _font(size, bold)
        l, t, r, b_ = draw.textbbox((0, 0), text, font=f)
        if r - l <= w and b_ - t <= h:
            return f, (l, t, r, b_)
        size -= 1
    f = _font(6, bold)
    return f, draw.textbbox((0, 0), text, font=f)


def ui_images(media, name, location, geo, picture=None):
    """The menus' pictures for a venue (as FM3's own, measured on Mugello's: 8888 .xds, Media\\UI\\Textures.zip):
    the logo (Track_Logos 220 x 184, Track_Logos_SM 132 x 68: the name on white, the place under it), the minimap
    (Mini_Track_Ribbons 220 x 184, _SM 132 x 68: the AI line's centre as a dark band on white, the start marked) and
    the track pictures (Track_Images <media>1-3, 500 x 160: --picture, else the name on a grey band)."""
    from PIL import Image, ImageDraw
    import fm3_xds
    out = {}

    def logo(w, h):
        im = Image.new('RGBA', (w, h), (255, 255, 255, 255))
        d = ImageDraw.Draw(im)
        f, (l, t, r, b_) = _fit_text(d, name, int(w * 0.9), int(h * 0.42))
        y0 = int(h * 0.30)
        d.text(((w - (r - l)) / 2 - l, y0 - t), name, font=f, fill=(196, 24, 44, 255))
        f2, (l2, t2, r2, b2) = _fit_text(d, location, int(w * 0.9), int(h * 0.14), bold=False)
        d.text(((w - (r2 - l2)) / 2 - l2, y0 + (b_ - t) + h * 0.06 - t2), location, font=f2, fill=(70, 70, 70, 255))
        return im

    def minimap(w, h):
        P = np.c_[geo['fWaypointX'], geo['fWaypointY']].astype(float)
        P[:, 1] = -P[:, 1]  # (the game's z points the other way on screen: north up as the game's map)
        lo, hi = P.min(0), P.max(0)
        pad = 0.1
        sc = min(w * (1 - 2 * pad) / max(hi[0] - lo[0], 1e-6), h * (1 - 2 * pad) / max(hi[1] - lo[1], 1e-6))
        Q = (P - (lo + hi) / 2) * sc + np.array([w / 2, h / 2])
        S = 4
        im = Image.new('RGBA', (w * S, h * S), (255, 255, 255, 255))
        d = ImageDraw.Draw(im)
        pts = [tuple(q * S) for q in Q] + [tuple(Q[0] * S)]
        wd = max(3, int(min(w, h) / 18)) * S
        d.line(pts, fill=(59, 75, 69, 255), width=wd, joint='curve')
        d.line(pts, fill=(150, 160, 156, 255), width=max(1, wd // 3), joint='curve')
        t = Q[min(3, len(Q) - 1)] - Q[0]
        t = t / (np.linalg.norm(t) + 1e-9)
        nrm = np.array([-t[1], t[0]]) * wd * 0.9 / S
        d.line([tuple((Q[0] - nrm) * S), tuple((Q[0] + nrm) * S)], fill=(255, 255, 255, 255), width=max(2, wd // 3))
        return im.resize((w, h), Image.LANCZOS)

    if picture and os.path.exists(picture):
        src = Image.open(picture).convert('RGBA')
        r = max(500 / src.width, 160 / src.height)
        src = src.resize((int(src.width * r + 0.5), int(src.height * r + 0.5)), Image.LANCZOS)
        x0, y0 = (src.width - 500) // 2, (src.height - 160) // 2
        pic = src.crop((x0, y0, x0 + 500, y0 + 160))
    else:
        pic = Image.new('RGBA', (500, 160), (110, 118, 124, 255))
        d = ImageDraw.Draw(pic)
        f, (l, t, r, b_) = _fit_text(d, name, 440, 60)
        d.text(((500 - (r - l)) / 2 - l, (160 - (b_ - t)) / 2 - t), name, font=f, fill=(255, 255, 255, 255))
    U = 'UI4/Logos/'
    out[U + 'Track_Logos/L_TRK_%s.xds' % media] = fm3_xds.write(np.asarray(logo(220, 184)))
    out[U + 'Track_Logos_SM/L_TRK_%s.xds' % media] = fm3_xds.write(np.asarray(logo(132, 68)))
    out[U + 'Mini_Track_Ribbons/RIB_%s1.xds' % media] = fm3_xds.write(np.asarray(minimap(220, 184)))
    out[U + 'Mini_Track_Ribbons_SM/RIB_%s1.xds' % media] = fm3_xds.write(np.asarray(minimap(132, 68)))
    for k in (1, 2, 3):
        out['UI4/Track_Images/%s%d.xds' % (media, k)] = fm3_xds.write(np.asarray(pic))
    return out  # (the string tables' ids: a name column holds _&<table << 16 | key>)


def lsb2_add(data, new):
    """An LSB2 string table (FM3-FORMATS.md) with entries added: new = {key: text}. All three sections rebuilt:
    A (u32 length, u32 count, per key sorted: u16 key, u32 offset in UTF-16 units; FFFF + the texts' length; the
    zero-terminated UTF-16BE texts; two zero bytes), B (u32 length, u32 count, per key sorted: u16 key, u16 1-based
    index of its identifier name, u32 the name's offset; the zero-terminated ASCII names in index order) and D (u32
    length, u32 count, the keys in name order). A new key's name is IDS_Imp_<key>, after the disc's. (With A alone
    extended, as at first, the names did not resolve and the venue was hidden, 2026-12-17.) Every disc table
    round-trips byte for byte with nothing added."""
    import struct as st
    n = st.unpack_from('>I', data, 0x28)[0]
    ents = [st.unpack_from('>HI', data, 0x2C + 6 * i) for i in range(n)]
    t0 = 0x2C + 6 * n + 6
    texts = {}
    for k, o in ents:
        e = t0 + 2 * o
        f = e
        while data[f:f + 2] != b'\0\0':
            f += 2
        texts[k] = data[e:f].decode('utf-16-be')
    b_off, c_off, d_off = st.unpack_from('>3I', data, 0x18)
    blen, bn = st.unpack_from('>2I', data, b_off)
    bents = [st.unpack_from('>HHI', data, b_off + 8 + 8 * i) for i in range(bn)]
    tb = b_off + 8 + 8 * bn
    names = data[tb:b_off + blen].split(b'\0')[:-1]
    ident = {k: names[ix - 1] for k, ix, _ in bents}
    order = [k for k, ix, _ in sorted(bents, key=lambda e: e[1])]
    tail = data[d_off + st.unpack_from('>I', data, d_off)[0]:]
    for k, v in new.items():
        if k in texts:
            raise ValueError('string key %d is taken' % k)
        texts[k] = v
        ident[k] = ('IDS_Imp_%d' % k).encode('ascii')
        order.append(k)
    keys = sorted(texts)
    body, offs, units = b'', {}, 0
    for k in keys:
        offs[k] = units
        b = texts[k].encode('utf-16-be') + b'\0\0'
        body += b
        units += len(b) // 2
    a = st.pack('>I', len(keys)) + b''.join(st.pack('>HI', k, offs[k]) for k in keys) + st.pack('>HI', 0xFFFF, units) + body
    a += b'\0\0'
    a = st.pack('>I', 4 + len(a)) + a
    index = {k: i + 1 for i, k in enumerate(order)}
    nbytes, noff, pos = b'', {}, 0
    for k in order:
        noff[k] = pos
        nbytes += ident[k] + b'\0'
        pos += len(ident[k]) + 1
    bsec = st.pack('>I', len(keys)) + b''.join(st.pack('>HHI', k, index[k], noff[k]) for k in keys) + nbytes
    bsec = st.pack('>I', 4 + len(bsec)) + bsec
    dsec = st.pack('>I', len(order)) + b''.join(st.pack('>H', k) for k in order)
    dsec = st.pack('>I', 4 + len(dsec)) + dsec
    head = bytearray(data[:0x24])
    nb = 0x24 + len(a)
    st.pack_into('>3I', head, 0x18, nb, 0 if not c_off else c_off, nb + len(bsec))
    return bytes(head) + a + bsec + dsec + tail

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--name', required=True, help='the track\'s name in the menus')
    ap.add_argument('--col', required=True, help='the collision (FM3 .col, game coordinates)')
    ap.add_argument('--ai', required=True, help='the folder with <ai-name>.geo / .seg / .irt (fm3_geo_gen.py)')
    ap.add_argument('--ai-name', required=True)
    ap.add_argument('--ribbon', type=int, default=20, help='CrownJewel\'s ribbon number for it (its own: 0-19)')
    ap.add_argument('--index', type=int, default=1, help='the import\'s number (1, 2, ...): package 4D53084DFFFF<nnnn>, '
                    'venue 99 + n, track 399 + n, patch priority 97000 + n (each import its own)')
    ap.add_argument('--track-id', type=int)
    ap.add_argument('--env-id', type=int)
    ap.add_argument('--package', help='the package folder\'s name (16 hex digits)')
    ap.add_argument('--priority', type=int, help='the database patches\' priority (unique per pack)')
    ap.add_argument('--game', default='fm3', choices=['fm3', 'fm4'], help='the --col file\'s game (FM4: surfaces mapped)')
    ap.add_argument('--grid-fm4', type=int, help='an FM4 Tracks id: its grid rows from FM4\'s database')
    ap.add_argument('--fm4-db', default=r'G:\claude code projects\ReGPU-V\work\fm4vk\game\Media\db\gamedb.slt')
    ap.add_argument('--picture', help='the track picture (any image; 500 x 160 in the menus), e.g. a render of the import')
    ap.add_argument('--grid', help='"back,right,yaw;..." (default: FM3\'s test grid spacing)')
    ap.add_argument('--laps', type=int, default=3)
    ap.add_argument('--location', default='Imported', help='the venue\'s place line (e.g. "London, England")')
    ap.add_argument('--layout', help='the layout\'s name (default: --name)')
    ap.add_argument('--plain-names', action='store_true', help='names as plain text in the rows (no string tables)')
    ap.add_argument('--string-priority', type=int, default=240, help='the name tables\' zip priority (Disc 2: 155-219)')
    ap.add_argument('--host', help='an environment of its own: a copy of this one\'s models etc. under --media (e.g. Mugello, '
                    'the smallest: 68 MB); without it, a new ribbon of CrownJewel (crashes loading, IMPORT-INGAME.md)')
    ap.add_argument('--media', help='with --host: the new environment\'s media name (as long as the host\'s: Mugello -> 7)')
    ap.add_argument('--game-root', default=os.path.join(ii.ROOT, '..', 'FM3-ReGPU recomp', 'reference',
                                                         'rexglue recomp reference', 'hl360-forza3', 'game', 'disc1'),
                    help='the game\'s disc folder (the track model zips: media\\tracks\\<name>\\bin.zip)')
    ap.add_argument('--country-from', help='the flag: the country of this environment (media name, e.g. Silverstone)')
    ap.add_argument('--user', default=ii.USER)
    a = ap.parse_args()
    a.track_id = a.track_id or 399 + a.index
    a.env_id = a.env_id or 99 + a.index
    a.package = a.package or '4D53084DFFFF%04d' % a.index
    a.priority = a.priority or 97000 + a.index

    b = sqlite3.connect(os.path.join(ii.FM3, 'db', 'gamedb.slt'))
    if a.host:
        if not a.media or len(a.media) != len(a.host):
            raise SystemExit('--media: a name as long as --host (%d characters)' % len(a.host))
        track, rb, host, hrb = a.media, 0, a.host, 0
        tmpl_track = b.execute('select min(id) from Tracks where MediaName=? and RibbonIndex=0 and TrackType<2',
                               (host,)).fetchone()[0]
        tmpl_env = b.execute('select EnvironmentId from Tracks where id=?', (tmpl_track,)).fetchone()[0]
    else:
        track, rb, host, hrb = 'CrownJewel', a.ribbon, 'CrownJewel', TEMPLATE_RIBBON
        tmpl_track, tmpl_env = TEMPLATE_TRACK, 28
    tmpl_grid = b.execute('select DefaultStartGridPositionsId from Tracks where id=?', (tmpl_track,)).fetchone()[0]
    ainame = '%s_%02d' % (track, rb)

    def find(folder, name):
        for f in os.listdir(folder):
            if f.lower() == name.lower():
                return os.path.join(folder, f)
        raise FileNotFoundError(os.path.join(folder, name))
    files = {}  # zip member -> bytes

    # the collision (in the test slot's extent, with the floor below, as import_ingame)
    tmp = os.path.join(tempfile.gettempdir(), 'import_dlc_%d.col' % os.getpid())
    info = ii.convert_col(a.col, tmp, game=a.game, extent=ii.slot_extent('crownjewel14r'))
    files['media/Tracks/%s/Ribbon_%02d/%s_track_%02d.col' % (track, rb, track, rb)] = open(tmp, 'rb').read()
    os.remove(tmp)
    print('collision:', info)

    # the AI line and its per-segment data (IMPORT-INGAME.md: without Level / SegmentProfiles sized for the line the
    # race AI's throttle turned NaN past the template's segments)
    src = lambda ext: os.path.join(a.ai, a.ai_name + ext)  # noqa: E731
    geo = fm3_mlp.read(src('.geo'))
    seg = fm3_mlp.read(src('.seg'))
    irt = fm3_mlp.read(src('.irt'))
    nm = ainame.encode('latin1')
    irt = [('trackName', 'char', len(nm), nm, 1) if f[0] == 'trackName' else f for f in irt]

    def mlp_bytes(fields):
        t = os.path.join(tempfile.gettempdir(), 'import_dlc_%d.mlp' % os.getpid())
        fm3_mlp.write(t, fields)
        b = open(t, 'rb').read()
        os.remove(t)
        return b
    for ext, f in (('.geo', geo), ('.seg', seg), ('.irt', irt)):
        files['media/AI/Tracks/%s%s' % (ainame, ext)] = mlp_bytes(f)
    lengths = fm3_mlp.as_dict(seg)['iLength']
    nseg = len(lengths)
    # (the source's own where it has them: an FM4 layout's Level1-3 and SegmentProfiles; else made for this line)
    for lv in ('Level1', 'Level2', 'Level3'):
        own = os.path.join(a.ai, lv, a.ai_name + '.bin')
        files['media/AI/Tracks/%s/%s.bin' % (lv, ainame)] = open(own, 'rb').read() if os.path.exists(own) else \
            mlp_bytes(fm3_geo_gen.irt_fields(ainame, lengths, columns=2))
    own = os.path.join(a.ai, 'SegmentProfiles', a.ai_name, 'Default.bin')
    files['media/AI/Tracks/SegmentProfiles/%s/Default.bin' % ainame] = open(own, 'rb').read() if os.path.exists(own) \
        else mlp_bytes([('matfSegmentData', 'float', 8, np.ones(8 * nseg, np.float32), nseg)])
    # an empty pit lane (the entrance / exit splines keep two far points, as import_ingame)
    base_pit = os.path.join(ii.FM3, 'AI', 'Tracks', 'CrownJewel_14_R.pit')
    far = {'pitentrancespline': [10000.0, -1000.0, 10000.0, 10001.0, -1000.0, 10000.0],
           'pitexitspline': [10010.0, -1000.0, 10000.0, 10011.0, -1000.0, 10000.0]}
    pit = [(f[0], f[1], 2 if f[0] in far else 0, np.array(far[f[0]], np.float32) if f[0] in far
            else np.zeros(0, np.float32), f[4]) if f[1] == 'float' else f for f in fm3_mlp.read(base_pit)]
    files['media/AI/Tracks/%s.pit' % ainame] = mlp_bytes(pit)

    # the ribbon's other files: CrownJewel 04's cameras and cube map, its visibility cells extended to the line, an
    # empty crowd and no cones
    tdir = os.path.join(ii.FM3, 'Tracks', host, 'Ribbon_%02d' % hrb)
    rdir = 'media/Tracks/%s/Ribbon_%02d/' % (track, rb)
    for fn in os.listdir(tdir):
        low = fn.lower()
        if low in ('preracecams.xml', 'tracksegcams.xml', 'staticcarcubemap.xpr'):
            files[rdir + fn] = open(os.path.join(tdir, fn), 'rb').read()
    files[rdir + 'CollObjs.xml'] = b'<?xml version="1.0" ?>\n<CollObjs>\n</CollObjs>\n'
    import struct
    files[rdir + '%s_track_%02d.crowd' % (track, rb)] = struct.pack('>3I', 2, 0, 0)
    nwp = len(fm3_mlp.as_dict(geo)['fWaypointX'])
    pvs = open(find(tdir, '%s_%02d.pvs' % (host, hrb)), 'rb').read()
    want = max(len(fm3_pvs.parse(pvs)['cells']), nwp // 25 + 16)
    pvs = fm3_pvs.extend_cells(pvs, want)
    if a.host:
        # (the visibility file names the models' object set: "<host>out", length-prefixed; the models were renamed)
        pvs = pvs.replace((host + 'out').encode('latin1'), (track + 'out').encode('latin1'))
    files[rdir + '%s_%02d.pvs' % (track, rb)] = pvs
    # the ribbon's own models: <track>out.000<NN>.rmb.bin in the track's bin, one per geometry ribbon (the Tracks row's
    # ReverseIndex; without one the game crashed loading, in the GPU command stream): Ribbon_04's, renamed
    # (the track's models come from Tracks\<track>\bin.zip, mounted at Tracks\<track>\bin\: this one goes in a zip
    # of its own mounted there too, as the track packs mount theirs: zipmount.xml)
    bdir = os.path.join(ii.FM3, 'Tracks', host, 'bin')
    binfiles = {}
    if not a.host and not os.path.exists(os.path.join(bdir, '%sout.%05d.rmb.bin' % (track.lower(), rb))):
        binfiles['%sout.%05d.rmb.bin' % (track.lower(), rb)] = \
            open(os.path.join(bdir, '%sout.%05d.rmb.bin' % (track.lower(), TEMPLATE_RIBBON)), 'rb').read()
    adir = os.path.join(ii.FM3, 'Audio', 'Tracks', host, 'Ribbon_%02d' % hrb)
    for fn in os.listdir(adir):
        out_fn = fn.replace('%02d' % hrb, '%02d' % rb)
        out_fn = out_fn[:len(host)].replace(out_fn[:len(host)], track) + out_fn[len(host):] \
            if out_fn.lower().startswith(host.lower()) else out_fn
        files['media/Audio/Tracks/%s/Ribbon_%02d/%s' % (track, rb, out_fn)] = open(os.path.join(adir, fn), 'rb').read()
    if a.host:
        # the environment's own files (a race on Mugello opens these: FM3_TRACE_FILES, 2026-12-17): settings, cube map,
        # cones and brake markers, the audio bank; the models' zip comes below, renamed
        hdir = os.path.join(ii.FM3, 'Tracks', host)
        for fn in os.listdir(hdir):
            if os.path.isfile(os.path.join(hdir, fn)):
                files['media/Tracks/%s/%s' % (track, fn)] = open(os.path.join(hdir, fn), 'rb').read()
        hadir = os.path.join(ii.FM3, 'Audio', 'Tracks', host)
        for fn in os.listdir(hadir):
            if os.path.isfile(os.path.join(hadir, fn)):
                # (the bank keeps its name: the ribbon's audio file names it, soundbank="<host>")
                files['media/Audio/Tracks/%s/%s' % (track, fn)] = open(os.path.join(hadir, fn), 'rb').read()

    # the database rows: a venue (Environments), its layout (Tracks), the grid (StartGridPositions)
    mdb = os.path.join(tempfile.gettempdir(), 'import_dlc_%d.slt' % os.getpid())
    if os.path.exists(mdb):
        os.remove(mdb)
    m = sqlite3.connect(mdb)
    for t in ('Environments', 'Tracks', 'StartGridPositions'):
        m.execute(b.execute("select sql from sqlite_master where type='table' and name=?", (t,)).fetchone()[0])
    env = list(b.execute('select * from Environments where Id=?', (tmpl_env,)).fetchone())  # (logos, country)
    ecols = [r[1] for r in b.execute('pragma table_info(Environments)')]
    ev = dict(zip(ecols, env))
    # names through the string tables (plain text shows blank in the menus): keys 0xF000 + 3 x the venue's number
    kb = 0xF000 + 3 * (a.env_id % 1000)
    ref = (lambda table, k: a.name) if a.plain_names else (lambda table, k: '_&%d' % ((table << 16) | k))  # noqa: E731
    if a.country_from:
        ev['CountryId'] = b.execute('select CountryId from Environments where MediaName=?', (a.country_from,)).fetchone()[0]
    if a.host:
        # (the menus' pictures: ui_images, below; the rows name them as .tga, the game opens the .xds)
        ev.update(ImagePath='GAME:\\Media\\UI\\Textures\\UI4\\Logos\\Track_Logos\\L_TRK_%s.tga' % track,
                  ThumbImageName=track)
    ev.update(Id=a.env_id, MediaName=track, Location=ref(ENV_TABLE, kb), DisplayName=ref(ENV_TABLE, kb + 1),
              ShortDisplayName=ref(ENV_TABLE, kb + 2))
    m.execute('insert into Environments values (%s)' % ','.join('?' * len(ecols)), [ev[c] for c in ecols])
    tcols = [r[1] for r in b.execute('pragma table_info(Tracks)')]
    tv = dict(zip(tcols, b.execute('select * from Tracks where id=?', (tmpl_track,)).fetchone()))
    g = fm3_mlp.as_dict(geo)
    W = np.c_[g['fWaypointX'], g['fWaypointY']].astype(float)
    length = int(round(float(np.linalg.norm(np.diff(np.vstack([W, W[:1]]), axis=0), axis=1).sum())))
    nturn = sum(1 for t in fm3_mlp.as_dict(seg)['iTurnType'] if int(t) != 0)
    tv.update(id=a.track_id, DisplayName=ref(TRACK_TABLE, kb), ShortDisplayName=ref(TRACK_TABLE, kb + 1), MediaName=track, RibbonIndex=rb,
              ReverseIndex=rb, Length=length, DefaultStartGridPositionsId=a.track_id, NumberOfTurns=nturn,
              StartLine=0.0, FinishLine=1.0, IsInstalled=1, IsPurchased=1, Active=1, ContentId=0,
              EnvironmentId=a.env_id, QuickRaceLapCount=a.laps, MPSortOrder=900 + a.track_id % 100,
              TrackType=1 if tv['TrackType'] == 2 else tv['TrackType'])  # (2 reverse: <media>_<ribbon>_R.* files)
    if a.host:
        ui = 'GAME:\\Media\\UI\\Textures\\UI4\\Logos\\'
        tv.update(Logo=ui + 'Track_Logos\\L_TRK_%s.tga' % track, LogoSmall=ui + 'Track_Logos_SM\\L_TRK_%s.tga' % track,
                  MiniRibbonPath=ui + 'Mini_Track_Ribbons\\RIB_%s1.tga' % track)
    m.execute('insert into Tracks values (%s)' % ','.join('?' * len(tcols)), [tv[c] for c in tcols])
    gcols = [r[1] for r in b.execute('pragma table_info(StartGridPositions)')]
    gv = dict(zip(gcols, b.execute('select * from StartGridPositions where id=?', (tmpl_grid,)).fetchone()))
    rows = [tuple(float(x) for x in r.split(',')) for r in a.grid.split(';')] if a.grid else ii.FM3_GRID
    if a.grid_fm4 is not None:
        c4 = sqlite3.connect(a.fm4_db)
        rows = [tuple(r) for r in c4.execute(
            'select MetersBackFromStartLine, MetersRightOfCenterLine, Yaw from StartGridPositions where id=(select '
            'DefaultStartGridPositionsId from Tracks where id=?) order by StartIndex', (a.grid_fm4,))][:12]
    for k, (x, y, z, hx, hy, hz) in enumerate(ii.grid_positions(geo, rows)[:12]):
        for nm_, v in zip(('PosX', 'PosY', 'PosZ', 'HeadingX', 'HeadingY', 'HeadingZ'), (x, y, z, hx, hy, hz)):
            if '%s%d' % (nm_, k) in gv:
                gv['%s%d' % (nm_, k)] = v
    gv[gcols[0]] = a.track_id
    m.execute('insert into StartGridPositions values (%s)' % ','.join('?' * len(gcols)), [gv[c] for c in gcols])
    # the layout's other rows, as the template's (Disc 2's track packs merge them too): the lap's split points, the
    # drift scoring points, the AI's start merges (without them the game crashed loading the race)
    for t, col in (('SplitPoints', 'TrackId'), ('GraffitiPoints', 'TrackId'), ('TrackStartingMerges', 'Tracks_id')):
        m.execute(b.execute("select sql from sqlite_master where type='table' and name=?", (t,)).fetchone()[0])
        cs = [r[1] for r in b.execute('pragma table_info("%s")' % t)]
        for row in b.execute('select * from "%s" where "%s"=?' % (t, col), (tmpl_track,)).fetchall():
            row = list(row)
            row[cs.index(col)] = a.track_id
            m.execute('insert into "%s" values (%s)' % (t, ','.join('?' * len(cs))), row)
    m.commit()
    m.close()
    files['media/db/patch/%d_merge.slt' % a.priority] = open(mdb, 'rb').read()
    os.remove(mdb)

    # the names (written below: every import package carries the tables with every import's names, write_names)
    names = {'env': {str(kb): a.location, str(kb + 1): a.name, str(kb + 2): a.name},
             'track': {str(kb): a.layout or a.name, str(kb + 1): a.layout or a.name}}

    # the package
    dlc = os.path.join(a.user, 'dlc')
    pkg = os.path.join(dlc, a.package)
    lic = pkg + '.license'
    if os.path.exists(lic):
        os.remove(lic)  # (unfinished until written again, last)
    if os.path.isdir(pkg):
        shutil.rmtree(pkg)
    zdir = os.path.join(pkg, 'Media', 'DLCZips')
    os.makedirs(zdir)
    zname = '%s_pri_70.zip' % a.package[-4:]
    # (the zip holds only the database patch, which the recomp unpacks from it; every other file goes loose, below:
    # read from a zip of ours by the game's own zip reader they crashed the race load, whatever they held, 2026-12-17)
    write_zip(os.path.join(zdir, zname), {k: v for k, v in files.items() if k.startswith('media/db/patch/')})
    # (the files loose in the folder named after the zip: the game looks there first for every file (as for the
    # database patches), and a loose file is read by the recomp's file system, not the game's zip reader)
    for k, v in files.items():
        if k.startswith('media/db/patch/'):
            continue
        lp = os.path.join(zdir, os.path.splitext(zname)[0], *k.split('/'))
        os.makedirs(os.path.dirname(lp), exist_ok=True)
        open(lp, 'wb').write(v)
    bname = '%sRibbon%02d_pri_70.zip' % (track, rb)
    if a.host:
        bname = '%s_pri_65.zip' % track
        hb = os.path.join(a.game_root, 'media', 'tracks', host.lower(), 'bin.zip')
        n_ = zip_rename(hb, os.path.join(zdir, bname), lambda x: (track + x[len(host):]) if x.lower().startswith(host.lower()) else x)
        print('models: %s -> %s (%d members, %.1f MB)' % (hb, bname, n_, os.path.getsize(os.path.join(zdir, bname)) / 1e6))
        binfiles = {None: None}  # (mounted below)
    elif binfiles:
        write_zip(os.path.join(zdir, bname), binfiles)
    bmount = ('   <zip Name="%s" Mount="game:\\Media\\Tracks\\%s\\bin\\" AltRootPath="game:\\Media\\Tracks\\%s\\bin\\" '
              'ShouldCache="0" /> \n' % (bname, track, track)) if binfiles else ''
    import json
    json.dump(names, open(os.path.join(pkg, 'import_names.json'), 'w', encoding='utf-8', newline='\n'), indent=1)
    # the menus' pictures: logo, minimap, track pictures, into the game's UI\Textures.zip through the overlay
    for member, data in ui_images(track, a.name, a.location, fm3_mlp.as_dict(geo), a.picture).items():
        lp = os.path.join(pkg, 'overlay', 'game', 'media', 'ui', 'textures.zip', *member.split('/'))
        os.makedirs(os.path.dirname(lp), exist_ok=True)
        open(lp, 'wb').write(data)
    open(os.path.join(zdir, 'zipmount.xml'), 'w', newline='\r\n').write(
        '<?xml version="1.0" ?> \n<zipmount> \n%s</zipmount> \n' % bmount)
    open(os.path.join(pkg, 'Media', 'LicenseMasks'), 'wb').close()
    open(pkg + '.title', 'wb').write(('Imported track: ' + a.name).encode('utf-16-le'))
    open(lic, 'wb').write(b'00000000\r\n')
    if not a.plain_names:
        print('names: %d import package(s) carry every import\'s names' % write_names(dlc))
    print('package: %s (%s, %d files, %.1f MB): venue %d "%s", track %d on %s Ribbon_%02d, %d m, %d segments' % (
        pkg, zname, len(files), sum(len(v) for v in files.values()) / 1e6, a.env_id, a.name, a.track_id, track, rb,
        length, nseg))


if __name__ == '__main__':
    main()
