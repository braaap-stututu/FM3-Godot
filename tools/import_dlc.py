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


ENV_TABLE, TRACK_TABLE = 0x09FA, 0xC992  # (the string tables' ids: a name column holds _&<table << 16 | key>)


def lsb2_add(data, new):
    """An LSB2 string table (FM3-FORMATS.md) with entries added: new = {key: text}. Section A (read by the game) is
    rebuilt: length, count, 6-byte entries (u16 key, u32 offset in UTF-16 units, sorted), FFFF + the text's length in
    units, the zero-terminated UTF-16BE texts, two zero bytes; sections B..D follow as they were (their offsets in
    the header shifted)."""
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
    for k, v in new.items():
        if k in texts:
            raise ValueError('string key %d is taken' % k)
        texts[k] = v
    keys = sorted(texts)
    body, offs, units = b'', {}, 0
    for k in keys:
        offs[k] = units
        b = texts[k].encode('utf-16-be') + b'\0\0'
        body += b
        units += len(b) // 2
    a = st.pack('>I', len(keys)) + b''.join(st.pack('>HI', k, offs[k]) for k in keys) + st.pack('>HI', 0xFFFF, units) + body
    a += b'\0\0'  # (the disc's tables end section A with two more zero bytes, aligned or not)
    a = st.pack('>I', 4 + len(a)) + a
    old_b = st.unpack_from('>I', data, 0x18)[0]
    delta = 0x24 + len(a) - old_b
    head = bytearray(data[:0x24])
    for off in (0x18, 0x1C, 0x20):
        v = st.unpack_from('>I', head, off)[0]
        if v:
            st.pack_into('>I', head, off, v + delta)
    return bytes(head) + a + data[old_b:]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--name', required=True, help='the track\'s name in the menus')
    ap.add_argument('--col', required=True, help='the collision (FM3 .col, game coordinates)')
    ap.add_argument('--ai', required=True, help='the folder with <ai-name>.geo / .seg / .irt (fm3_geo_gen.py)')
    ap.add_argument('--ai-name', required=True)
    ap.add_argument('--ribbon', type=int, default=20, help='CrownJewel\'s ribbon number for it (its own: 0-19)')
    ap.add_argument('--track-id', type=int, default=400)
    ap.add_argument('--env-id', type=int, default=100)
    ap.add_argument('--package', default='4D53084DFFFF0001', help='the package folder\'s name (16 hex digits)')
    ap.add_argument('--priority', type=int, default=97001, help='the database patches\' priority (unique per pack)')
    ap.add_argument('--grid', help='"back,right,yaw;..." (default: FM3\'s test grid spacing)')
    ap.add_argument('--laps', type=int, default=3)
    ap.add_argument('--location', default='Imported', help='the venue\'s place line (e.g. "London, England")')
    ap.add_argument('--layout', help='the layout\'s name (default: --name)')
    ap.add_argument('--plain-names', action='store_true', help='names as plain text in the rows (no string tables)')
    ap.add_argument('--string-priority', type=int, default=240, help='the name tables\' zip priority (Disc 2: 155-219)')
    ap.add_argument('--user', default=ii.USER)
    a = ap.parse_args()

    track, rb = 'CrownJewel', a.ribbon
    ainame = '%s_%02d' % (track, rb)
    files = {}  # zip member -> bytes

    # the collision (in the test slot's extent, with the floor below, as import_ingame)
    tmp = os.path.join(tempfile.gettempdir(), 'import_dlc_%d.col' % os.getpid())
    info = ii.convert_col(a.col, tmp, extent=ii.slot_extent('crownjewel14r'))
    files['media/Tracks/%s/Ribbon_%02d/%s_track_%02d.col' % (track, rb, track.lower(), rb)] = open(tmp, 'rb').read()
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
    for lv in ('Level1', 'Level2', 'Level3'):
        files['media/AI/Tracks/%s/%s.bin' % (lv, ainame)] = mlp_bytes(fm3_geo_gen.irt_fields(ainame, lengths, columns=2))
    files['media/AI/Tracks/SegmentProfiles/%s/Default.bin' % ainame] = mlp_bytes(
        [('matfSegmentData', 'float', 8, np.ones(8 * nseg, np.float32), nseg)])
    # an empty pit lane (the entrance / exit splines keep two far points, as import_ingame)
    base_pit = os.path.join(ii.FM3, 'AI', 'Tracks', 'CrownJewel_14_R.pit')
    far = {'pitentrancespline': [10000.0, -1000.0, 10000.0, 10001.0, -1000.0, 10000.0],
           'pitexitspline': [10010.0, -1000.0, 10000.0, 10011.0, -1000.0, 10000.0]}
    pit = [(f[0], f[1], 2 if f[0] in far else 0, np.array(far[f[0]], np.float32) if f[0] in far
            else np.zeros(0, np.float32), f[4]) if f[1] == 'float' else f for f in fm3_mlp.read(base_pit)]
    files['media/AI/Tracks/%s.pit' % ainame] = mlp_bytes(pit)

    # the ribbon's other files: CrownJewel 04's cameras and cube map, its visibility cells extended to the line, an
    # empty crowd and no cones
    tdir = os.path.join(ii.FM3, 'Tracks', track, 'Ribbon_%02d' % TEMPLATE_RIBBON)
    rdir = 'media/Tracks/%s/Ribbon_%02d/' % (track, rb)
    for fn in os.listdir(tdir):
        low = fn.lower()
        if low in ('preracecams.xml', 'tracksegcams.xml', 'staticcarcubemap.xpr'):
            files[rdir + fn] = open(os.path.join(tdir, fn), 'rb').read()
    files[rdir + 'CollObjs.xml'] = b'<?xml version="1.0" ?>\n<CollObjs>\n</CollObjs>\n'
    import struct
    files[rdir + '%s_track_%02d.crowd' % (track.lower(), rb)] = struct.pack('>3I', 2, 0, 0)
    nwp = len(fm3_mlp.as_dict(geo)['fWaypointX'])
    pvs = open(os.path.join(tdir, '%s_%02d.pvs' % (track.lower(), TEMPLATE_RIBBON)), 'rb').read()
    want = max(len(fm3_pvs.parse(pvs)['cells']), nwp // 25 + 16)
    files[rdir + '%s_%02d.pvs' % (track.lower(), rb)] = fm3_pvs.extend_cells(pvs, want)
    # the ribbon's own models: <track>out.000<NN>.rmb.bin in the track's bin, one per geometry ribbon (the Tracks row's
    # ReverseIndex; without one the game crashed loading, in the GPU command stream): Ribbon_04's, renamed
    # (the track's models come from Tracks\<track>\bin.zip, mounted at Tracks\<track>\bin\: this one goes in a zip
    # of its own mounted there too, as the track packs mount theirs: zipmount.xml)
    bdir = os.path.join(ii.FM3, 'Tracks', track, 'bin')
    binfiles = {} if os.path.exists(os.path.join(bdir, '%sout.%05d.rmb.bin' % (track.lower(), rb))) else {
        '%sout.%05d.rmb.bin' % (track.lower(), rb):
        open(os.path.join(bdir, '%sout.%05d.rmb.bin' % (track.lower(), TEMPLATE_RIBBON)), 'rb').read()}
    adir = os.path.join(ii.FM3, 'Audio', 'Tracks', track, 'Ribbon_%02d' % TEMPLATE_RIBBON)
    for fn in os.listdir(adir):
        files['media/Audio/Tracks/%s/Ribbon_%02d/%s' % (track, rb, fn.replace('%02d' % TEMPLATE_RIBBON, '%02d' % rb))] = \
            open(os.path.join(adir, fn), 'rb').read()

    # the database rows: a venue (Environments), its layout (Tracks), the grid (StartGridPositions)
    base_db = os.path.join(ii.FM3, 'db', 'gamedb.slt')
    b = sqlite3.connect(base_db)
    mdb = os.path.join(tempfile.gettempdir(), 'import_dlc_%d.slt' % os.getpid())
    if os.path.exists(mdb):
        os.remove(mdb)
    m = sqlite3.connect(mdb)
    for t in ('Environments', 'Tracks', 'StartGridPositions'):
        m.execute(b.execute("select sql from sqlite_master where type='table' and name=?", (t,)).fetchone()[0])
    env = list(b.execute('select * from Environments where Id=28').fetchone())  # (Test Facility: logos, country)
    ecols = [r[1] for r in b.execute('pragma table_info(Environments)')]
    ev = dict(zip(ecols, env))
    # names through the string tables (plain text shows blank in the menus): keys 0xF000 + 3 x the venue's number
    kb = 0xF000 + 3 * (a.env_id % 1000)
    ref = (lambda table, k: a.name) if a.plain_names else (lambda table, k: '_&%d' % ((table << 16) | k))  # noqa: E731
    ev.update(Id=a.env_id, Location=ref(ENV_TABLE, kb), DisplayName=ref(ENV_TABLE, kb + 1),
              ShortDisplayName=ref(ENV_TABLE, kb + 2))
    m.execute('insert into Environments values (%s)' % ','.join('?' * len(ecols)), [ev[c] for c in ecols])
    tcols = [r[1] for r in b.execute('pragma table_info(Tracks)')]
    tv = dict(zip(tcols, b.execute('select * from Tracks where id=?', (TEMPLATE_TRACK,)).fetchone()))
    g = fm3_mlp.as_dict(geo)
    W = np.c_[g['fWaypointX'], g['fWaypointY']].astype(float)
    length = int(round(float(np.linalg.norm(np.diff(np.vstack([W, W[:1]]), axis=0), axis=1).sum())))
    nturn = sum(1 for t in fm3_mlp.as_dict(seg)['iTurnType'] if int(t) != 0)
    tv.update(id=a.track_id, DisplayName=ref(TRACK_TABLE, kb), ShortDisplayName=ref(TRACK_TABLE, kb + 1), MediaName=track, RibbonIndex=rb,
              ReverseIndex=rb, Length=length, DefaultStartGridPositionsId=a.track_id, NumberOfTurns=nturn,
              StartLine=0.0, FinishLine=1.0, IsInstalled=1, IsPurchased=1, Active=1, ContentId=0,
              EnvironmentId=a.env_id, QuickRaceLapCount=a.laps, MPSortOrder=900 + a.track_id % 100,
              TrackType=1)  # (1 forward, 2 reverse: a reverse layout's files are <media>_<ribbon>_R.*)
    m.execute('insert into Tracks values (%s)' % ','.join('?' * len(tcols)), [tv[c] for c in tcols])
    gcols = [r[1] for r in b.execute('pragma table_info(StartGridPositions)')]
    gv = dict(zip(gcols, b.execute('select * from StartGridPositions where id=?', (tv_grid := 175,)).fetchone()))
    rows = [tuple(float(x) for x in r.split(',')) for r in a.grid.split(';')] if a.grid else ii.FM3_GRID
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
        for row in b.execute('select * from "%s" where "%s"=?' % (t, col), (TEMPLATE_TRACK,)).fetchall():
            row = list(row)
            row[cs.index(col)] = a.track_id
            m.execute('insert into "%s" values (%s)' % (t, ','.join('?' * len(cs))), row)
    m.commit()
    m.close()
    files['media/db/patch/%d_merge.slt' % a.priority] = open(mdb, 'rb').read()
    os.remove(mdb)

    # the name tables, every language: the disc's tables with these names added (a pack's StringTables zip replaces
    # whole tables at its priority: Disc 2's 0045 ships the disc's own, the same bytes)
    strfiles = {}
    st_root = os.path.join(ii.FM3, 'StringTables')
    for lang in sorted(os.listdir(st_root)):
        for table, add in (('Environments', {kb: a.location, kb + 1: a.name, kb + 2: a.name}),
                           ('Tracks', {kb: a.layout or a.name, kb + 1: a.layout or a.name})):
            f = os.path.join(st_root, lang, table + '.str')
            if os.path.exists(f):
                strfiles['%s/%s.str' % (lang, table)] = lsb2_add(open(f, 'rb').read(), add)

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
    with zipfile.ZipFile(os.path.join(zdir, zname), 'w', zipfile.ZIP_STORED) as z:
        for k in sorted(files):
            z.writestr(k, files[k])
    bname = '%sRibbon%02d_pri_70.zip' % (track, rb)
    if binfiles:
        with zipfile.ZipFile(os.path.join(zdir, bname), 'w', zipfile.ZIP_STORED) as z:
            for k in sorted(binfiles):
                z.writestr(k, binfiles[k])
    bmount = ('   <zip Name="%s" Mount="game:\\Media\\Tracks\\%s\\bin\\" AltRootPath="game:\\Media\\Tracks\\%s\\bin\\" '
              'ShouldCache="0" /> \n' % (bname, track, track)) if binfiles else ''
    sname = 'StringTables_pri_%d.zip' % a.string_priority
    with zipfile.ZipFile(os.path.join(zdir, sname), 'w', zipfile.ZIP_STORED) as z:
        for k in sorted(strfiles):
            z.writestr(k, strfiles[k])
    open(os.path.join(zdir, 'zipmount.xml'), 'w', newline='\r\n').write(
        '<?xml version="1.0" ?> \n<zipmount> \n   <zip Name="%s" Mount="game:\\Media\\StringTables\\"  /> \n%s</zipmount> \n'
        % (sname, bmount))
    open(os.path.join(zdir, 'stringtables.xml'), 'w', newline='\r\n').write(
        '<?xml version="1.0" ?> \n<stringtables> \n   <table Name="Environments" /> \n   <table Name="Tracks" /> \n</stringtables> \n')
    open(os.path.join(pkg, 'Media', 'LicenseMasks'), 'wb').close()
    open(pkg + '.title', 'wb').write(('Imported track: ' + a.name).encode('utf-16-le'))
    open(lic, 'wb').write(b'00000000\r\n')
    print('package: %s (%s, %d files, %.1f MB): venue %d "%s", track %d on %s Ribbon_%02d, %d m, %d segments' % (
        pkg, zname, len(files), sum(len(v) for v in files.values()) / 1e6, a.env_id, a.name, a.track_id, track, rb,
        length, nseg))


if __name__ == '__main__':
    main()
