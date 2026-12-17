"""Put a track's collision and AI files into FM3 itself, as a mod variant (2026-12-17; IMPORT-INGAME.md).

The game drives on the .col (collision: the road, kerbs, grass, barriers) and races by the AI files (.geo: the line,
its width, walls and racing line; waypoint 0 is the start / finish line and the grid stands behind it; .seg: the
corners; .irt: the AI's lines per corner; .pit: the pit lane). The live mirror (Godot) draws the import's own scene, so
the game's own models of the replaced track do not matter for driving.

  python tools/import_ingame.py --variant <name> [--slot crownjewel14r] [--col <file.col>] [--ai <dir> --ai-name <base>]
                                [--roll N] [--user <FM3 user dir>]

Writes <user>\\mods\\imptrack@<variant>\\game\\Media\\... (used only with FM3_MOD_IMPTRACK=<variant>, through
bg_run.ps1 -Env; a profile played with it gets the flag in its mods.ini: tests use profile imptest).
  --slot   which FM3 layout's files are replaced (SLOTS below; crownjewel14r = the test grid, FM3_GRID_TEST)
  --col    the collision file to use (fm3_col.py writes them)
  --ai     a folder with <ai-name>.geo / .seg / .irt [/ .pit] (FM2 / FM3 / FM4 alike) to use
  --roll N move the start line N waypoints (2 m each) forwards: the .geo's waypoints, the .seg's corners and the .irt's
           per-corner lines turn together (a test of where the grid comes from, and how an import's start is set)
"""
import argparse
import math
import os
import shutil
import sqlite3
import struct
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fm3_col  # noqa: E402
import fm3_pvs  # noqa: E402
import fm3_mlp  # noqa: E402

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
USER = os.path.join(ROOT, '..', 'FM3-ReGPU recomp', 'out', 'user')
FM3 = os.path.join(ROOT, '..', 'FM3-files', 'game', 'Media')
# slot -> (track folder, ribbon, collision file name, AI base name, CollObjs ribbon, Tracks id) as the game opens them
# (FM3_TRACE_FILES) and as gamedb.slt names them (the test grid: Tracks 175 = CrownJewel RibbonIndex 14 (AI files,
# CollObjs) on ReverseIndex 4 (geometry, collision); its grid StartGridPositions 175 is shared with Tracks 176)
SLOTS = {'crownjewel14r': ('CrownJewel', 4, 'CrownJewel_track_04.col', 'CrownJewel_14_R', 14, 175),
         # (2026-12-17) the same race on CrownJewel's full layout's geometry (Ribbon 00: 1,721 x 1,224 m against Ribbon
         # 04's 1,721 x 630): the database's Tracks 175 gets ReverseIndex 0 (write_db), so the test grid loads Ribbon 00
         'crownjewel14r0': ('CrownJewel', 0, 'crownjewel_track_00.col', 'CrownJewel_14_R', 14, 175)}
# the geometry ribbon a slot's Tracks row is set to (ReverseIndex), where it is not the row's own
SLOT_GEOMETRY = {'crownjewel14r0': 0}
# FM4 surfaces FM3 lacks (FM4's surfaceTypes.xml: 0-46 are FM3's, then its own), as the nearest FM3 one; numbers past
# FM4's list too (Top Gear's 55: 1.6 km2 of ground round the airfield) become grass
FM4_SURF = {47: 0, 48: 9, 49: 12, 50: 0, 51: 12, 52: 12, 53: 4}
GEO_PER_WP = ('fWaypointX', 'fWaypointY', 'fWaypointZ', 'fNormalX', 'fNormalY', 'fNormalZ', 'fLeftWallChi',
              'fRightWallChi', 'fChiOptimal', 'fLeftCurbChi', 'fRightCurbChi')


def irt_blocks(ints, floats, nseg):
    """One .irt column's per-segment blocks: [(knots (n,), floats (2n,))]: ints are n then n knots (percent of the
    segment), floats two per knot."""
    out, i, f = [], 0, 0
    while i < len(ints):
        n = int(ints[i])
        out.append((ints[i + 1:i + 1 + n].copy(), floats[f:f + 2 * n].copy()))
        i += 1 + n
        f += 2 * n
    if len(out) != nseg or f != len(floats):
        raise ValueError('irt column: %d blocks for %d segments, %d of %d floats' % (len(out), nseg, f, len(floats)))
    return out


def roll(geo, seg, irt, k):
    """Move the start line k waypoints forwards (returns new field lists)."""
    n = len(fm3_mlp.as_dict(geo)['fWaypointX'])
    k %= n
    geo2 = [(nm, t, d, np.roll(v, -k) if nm in GEO_PER_WP else v, *rest) for nm, t, d, v, *rest in geo]
    s = fm3_mlp.as_dict(seg)
    st, ap, en = (np.asarray(s[x]) for x in ('iStart', 'iApex', 'iEnd'))
    # the segment that holds the new waypoint 0 is split in two? No: segments are kept whole; the order turns so the
    # first is the one whose start is nearest after the new start, and every index moves by -k (mod n)
    first = int(np.argmin((st - k) % n))
    order = np.roll(np.arange(len(st)), -first)

    def sh(a):
        return ((a - k) % n)[order]
    new = {'iStart': sh(st), 'iApex': sh(ap), 'iEnd': sh(en)}
    seg2 = []
    for nm, t, d, v, *rest in seg:
        if nm in new:
            v = new[nm]
        elif nm in ('iLength', 'fPeakCurvature', 'iTurnType'):
            v = np.asarray(v)[order]
        seg2.append((nm, t, d, v, *rest))
    irt2 = list(irt)
    if irt is not None:
        r = fm3_mlp.as_dict(irt)
        nseg = len(st)
        for c in range(1, int(r['m_iColumns'][0]) + 1):
            blocks = irt_blocks(r['line_int_%d' % c], r['line_float_%d' % c], nseg)
            blocks = [blocks[j] for j in order]
            ints = np.concatenate([np.r_[len(kn), kn] for kn, fl in blocks]).astype(np.int32)
            fls = np.concatenate([fl for kn, fl in blocks]).astype(np.float32)
            repl = {'line_int_%d' % c: ints, 'line_float_%d' % c: fls}
            # (a replaced field's count follows its new length: no count given)
            irt2 = [(f[0], f[1], f[2], repl[f[0]]) if f[0] in repl else f for f in irt2]
    return geo2, seg2, irt2


def slot_extent(slot):
    """The replaced layout's own collision bounds (x0, z0, x1, z1): the new grid covers them too (fm3_col.write)."""
    track, ribbon, colname = SLOTS[slot][:3]
    return fm3_col.read(os.path.join(FM3, 'Tracks', track, 'Ribbon_%02d' % ribbon, colname))['bounds']


def convert_col(src, dst, game='fm3', extent=None, offset=(0.0, 0.0)):
    """A .col through fm3_col (read, surfaces mapped for FM4, written in FM3's layout, its grid over extent too),
    moved by offset (dx, dz)."""
    P, S = fm3_col.triangles(fm3_col.read(src))
    P = P + np.array([offset[0], 0.0, offset[1]])
    if game == 'fm4':
        S = [FM4_SURF.get(int(x), int(x) if x < len(fm3_col.SURFACES) else 2) for x in S]
    S = np.asarray(S)
    if extent is not None:
        # a floor under everything (grass, 30 m below the lowest point, over the import and the replaced layout): the old
        # layout's crowd is set down on the collision, and with no ground under it the game hung after loading the
        # spectators (2026-12-17, Sega GT Online's oval; Top Gear's 1.6 km2 of ground had covered it). Out of the cars'
        # way: walls and banks stand between, and the floor lies far below the track.
        x0, z0 = min(P[:, :, 0].min(), extent[0]) - 50, min(P[:, :, 2].min(), extent[1]) - 50
        x1, z1 = max(P[:, :, 0].max(), extent[2]) + 50, max(P[:, :, 2].max(), extent[3]) + 50
        y = P[:, :, 1].min() - 30
        F = np.array([[[x0, y, z0], [x1, y, z1], [x1, y, z0]], [[x0, y, z0], [x0, y, z1], [x1, y, z1]]])
        FN = np.cross(F[:, 1] - F[:, 0], F[:, 2] - F[:, 0])
        F = np.where((FN[:, 1] < 0)[:, None, None], F[:, [0, 2, 1]], F)  # (facing up)
        P = np.concatenate([P, F])
        S = np.concatenate([S, [2, 2]])
    return fm3_col.write(dst, P, S, extent)


def geo_frame(geo):
    """Waypoints (x, z), heights, unit tangents, unit left normals, cumulative distance from waypoint 0."""
    g = fm3_mlp.as_dict(geo)
    W = np.c_[g['fWaypointX'], g['fWaypointY']].astype(float)
    H = np.asarray(g['fWaypointZ'], float)
    N = np.c_[g['fNormalX'], g['fNormalY']].astype(float)
    N /= np.maximum(np.linalg.norm(N, axis=1, keepdims=True), 1e-9)
    T = np.roll(W, -1, 0) - np.roll(W, 1, 0)
    T /= np.maximum(np.linalg.norm(T, axis=1, keepdims=True), 1e-9)
    return W, H, T, N


def grid_positions(geo, rows):
    """FM3's absolute grid (StartGridPositions: Pos, Heading per slot) from rows (metres back from the start line,
    metres right of the centre line, yaw degrees), as FM4's database gives them, walking back along the AI line."""
    W, H, T, N = geo_frame(geo)
    n = len(W)
    seg = np.linalg.norm(np.roll(W, -1, 0) - W, axis=1)
    out = []
    for back, right, yaw in rows:
        # back along the lap from waypoint 0: waypoint n-1, n-2, ...
        i, left = 0, back
        while left > seg[(i - 1) % n]:
            left -= seg[(i - 1) % n]
            i -= 1
        a, b = W[i % n], W[(i - 1) % n]
        f = left / max(seg[(i - 1) % n], 1e-9)
        p = a + (b - a) * f
        h = H[i % n] + (H[(i - 1) % n] - H[i % n]) * f
        t = T[i % n]
        nl = N[i % n]
        p = p - nl * right
        y = math.radians(yaw)
        hd = np.array([t[0] * math.cos(y) - t[1] * math.sin(y), t[0] * math.sin(y) + t[1] * math.cos(y)])
        out.append((float(p[0]), float(h + 0.45), float(p[1]), float(hd[0]), 0.0, float(hd[1])))
    return out


FM3_GRID = [(8.6 + 6.1 * k, -2.2 if k % 2 else 2.2, 0.0) for k in range(12)]  # (FM3's own test grid, row 175: the
# first car 8.6 m behind the start line, 2.2 m right, then every 6.1 m, alternately left and right; within 0.3 m of row
# 175 built so from FM3's own line)


def write_db(src, dst, slot, geo, rows):
    """gamedb.slt: a copy of src with the slot's grid, lap length and pit zones set for this track."""
    track, ribbon, colname, ainame, collribbon, tid = SLOTS[slot]
    shutil.copyfile(src, dst)
    c = sqlite3.connect(dst)
    gid = c.execute('select DefaultStartGridPositionsId from Tracks where id=?', (tid,)).fetchone()[0]
    pos = grid_positions(geo, rows)
    sets, vals = [], []
    for k, (x, y, z, hx, hy, hz) in enumerate(pos[:12]):
        for nm, v in zip(('PosX', 'PosY', 'PosZ', 'HeadingX', 'HeadingY', 'HeadingZ'), (x, y, z, hx, hy, hz)):
            sets.append('%s%d=?' % (nm, k))
            vals.append(v)
    c.execute('update StartGridPositions set %s where id=?' % ', '.join(sets), vals + [gid])
    W, *_ = geo_frame(geo)
    length = int(round(float(np.linalg.norm(np.roll(W, -1, 0) - W, axis=1).sum())))
    c.execute('update Tracks set Length=?, StartLine=0.0, FinishLine=1.0 where id=?', (length, tid))
    if slot in SLOT_GEOMETRY:
        c.execute('update Tracks set ReverseIndex=? where id=?', (SLOT_GEOMETRY[slot], tid))
    c.execute('delete from TrackPittingZones where Tracks_id=?', (tid,))  # (no pit lane: the .pit is left out too)
    c.commit()
    c.close()
    return gid, length, pos


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--variant', required=True)
    ap.add_argument('--slot', default='crownjewel14r', choices=sorted(SLOTS))
    ap.add_argument('--col')
    ap.add_argument('--ai')
    ap.add_argument('--ai-name')
    ap.add_argument('--roll', type=int, default=0)
    ap.add_argument('--offset', default='0,0', help='dx,dz (game metres; default 0,0), or auto (centred on the slot): the import moved into the replaced layout\'s '
                    'area (collision, AI line and grid together; the viewer shows the scene moved the same: '
                    'FM3_SCENE_OFFSET)')
    ap.add_argument('--col-from', help='a .col to convert into FM3\'s layout (with --game)')
    ap.add_argument('--game', default='fm3', choices=['fm3', 'fm4'], help='the --col-from file\'s game (FM4: surfaces mapped)')
    ap.add_argument('--db', action='store_true', help='write gamedb.slt: the grid from the AI line, the length, no pits')
    ap.add_argument('--db-from', default=os.path.join(FM3, 'DB', 'gamedb.slt'))
    ap.add_argument('--grid-fm4', type=int, help='an FM4 Tracks id: its grid rows from FM4\'s database (--fm4-db)')
    ap.add_argument('--fm4-db', default=r'G:\claude code projects\ReGPU-V\work\fm4vk\game\Media\db\gamedb.slt')
    ap.add_argument('--grid', help='"back,right,yaw;..." (FM4 database rows); default FM3\'s own test grid shape')
    ap.add_argument('--no-pit', action='store_true', help='leave the slot\'s .pit out (FM3 then has no pit lane file)')
    ap.add_argument('--collobjs-empty', action='store_true', help='an empty CollObjs.xml (no cones of the old track)')
    ap.add_argument('--no-pvs-cells', dest='pvs_cells', action='store_false',
                    help='leave the slot\'s .pvs as it is (by default its cells are extended for the line)')
    ap.add_argument('--crowd-empty', action='store_true', help='an empty .crowd (version 2, no cells, no people): the old '
                    'track\'s spectators are not set down on the import (Sega GT Online\'s oval hung the game loading them)')
    ap.add_argument('--user', default=USER)
    a = ap.parse_args()
    track, ribbon, colname, ainame, collribbon, tid = SLOTS[a.slot]
    if a.offset == 'auto':
        # (2026-12-17) the import's collision centred on the replaced layout's: Sega GT Online's oval at its own place
        # (reaching 430 m past CrownJewel's area) hung the game loading (sub_8284D710, a search over the old track's
        # regions); moved into the area it raced
        src = a.col_from or a.col
        b = fm3_col.read(src)['bounds']
        e = slot_extent(a.slot)
        off = ((e[0] + e[2]) / 2 - (b[0] + b[2]) / 2, (e[1] + e[3]) / 2 - (b[1] + b[3]) / 2)
        print('offset (auto): %.1f, %.1f (the import %.0f x %.0f m, the slot %.0f x %.0f m)' % (
            off[0], off[1], b[2] - b[0], b[3] - b[1], e[2] - e[0], e[3] - e[1]))
    else:
        off = tuple(float(x) for x in a.offset.split(','))
    mod = os.path.join(a.user, 'mods', 'imptrack@' + a.variant)
    if os.path.isdir(mod):
        shutil.rmtree(mod)  # (a variant folder this tool made: rebuilt whole)
    game = os.path.join(mod, 'game', 'Media')
    if a.col or a.col_from:
        d = os.path.join(game, 'Tracks', track, 'Ribbon_%02d' % ribbon)
        os.makedirs(d, exist_ok=True)
        # (every collision is rewritten with its grid over the replaced layout's area too: slot_extent)
        r = convert_col(a.col_from or a.col, os.path.join(d, colname), a.game if a.col_from else 'fm3', slot_extent(a.slot), off)
        print('collision: %s (%s) -> %s: %s' % (a.col_from or a.col, a.game if a.col_from else 'fm3', colname, r))
    if a.crowd_empty:
        d = os.path.join(game, 'Tracks', track, 'Ribbon_%02d' % ribbon)
        os.makedirs(d, exist_ok=True)
        open(os.path.join(d, colname.replace('.col', '.crowd')), 'wb').write(struct.pack('>3I', 2, 0, 0))
    if a.collobjs_empty:
        d = os.path.join(game, 'Tracks', track, 'Ribbon_%02d' % collribbon)
        os.makedirs(d, exist_ok=True)
        open(os.path.join(d, 'CollObjs.xml'), 'w', newline='\n').write('<?xml version="1.0" ?>\n<CollObjs>\n</CollObjs>\n')
    src_dir = a.ai or (os.path.join(FM3, 'AI', 'Tracks') if a.roll else None)
    if src_dir:
        base = a.ai_name or ainame
        d = os.path.join(game, 'AI', 'Tracks')
        os.makedirs(d, exist_ok=True)

        def find(ext):
            for f in os.listdir(src_dir):
                if f.lower() == (base + ext).lower():
                    return os.path.join(src_dir, f)
            return None
        geo, seg, irt = (fm3_mlp.read(find(e)) if find(e) else None for e in ('.geo', '.seg', '.irt'))
        if a.roll:
            geo, seg, irt = roll(geo, seg, irt, a.roll)
        if off != (0.0, 0.0):
            geo = [(f[0], f[1], f[2], np.asarray(f[3], np.float64) + (off[0] if f[0] == 'fWaypointX' else off[1]), *f[4:])
                   if f[0] in ('fWaypointX', 'fWaypointY') else f for f in geo]
        if irt is not None:
            # (the .irt names its layout: FM3's own say their file's name, e.g. CrownJewel_14_R; written as the slot's)
            nm = ainame.encode('latin1')
            irt = [('trackName', 'char', len(nm), nm, 1) if f[0] == 'trackName' else f for f in irt]
        for ext, f in (('.geo', geo), ('.seg', seg), ('.irt', irt)):
            if f is not None:
                fm3_mlp.write(os.path.join(d, ainame + ext), f)
        # (2026-12-17) the layout's per-segment AI data beside the line: Level1-3/<layout>.bin (the .irt's format, one
        # per difficulty, 2 columns) and SegmentProfiles/<layout>/Default.bin (matfSegmentData, 8 floats a segment).
        # Left out, the game read the replaced layout's, sized for its 13 segments: on lines with more, the race AI's
        # throttle turned NaN in the segments past 13 (PGR3 Tokyo / London: every AI car died there, one after another,
        # IMPORT-INGAME.md). The source's own files where it has them (an FM4 layout), else made for this line.
        nseg_ = len(fm3_mlp.as_dict(seg)['iLength']) if seg is not None else 0
        if nseg_:
            import fm3_geo_gen
            lengths_ = fm3_mlp.as_dict(seg)['iLength']
            for lv in ('Level1', 'Level2', 'Level3'):
                src_lv = os.path.join(src_dir, lv, base + '.bin')
                os.makedirs(os.path.join(d, lv), exist_ok=True)
                dst_lv = os.path.join(d, lv, ainame + '.bin')
                if os.path.exists(src_lv):
                    shutil.copyfile(src_lv, dst_lv)
                else:
                    fm3_mlp.write(dst_lv, fm3_geo_gen.irt_fields(ainame, lengths_, columns=2))
            src_sp = os.path.join(src_dir, 'SegmentProfiles', base, 'Default.bin')
            os.makedirs(os.path.join(d, 'SegmentProfiles', ainame), exist_ok=True)
            dst_sp = os.path.join(d, 'SegmentProfiles', ainame, 'Default.bin')
            if os.path.exists(src_sp):
                shutil.copyfile(src_sp, dst_sp)
            else:
                # (1.0 throughout: FM3's non-zero rows hold values about 1.0, e.g. CrownJewel_14_R 0.4-1.03; with
                # every row 0 the AI cars crawled at 3-8 km/h, Tokyo 2026-12-17)
                fm3_mlp.write(dst_sp, [('matfSegmentData', 'float', 8, np.ones(8 * nseg_, np.float32), nseg_)])
            print('AI per segment: Level1-3 and SegmentProfiles for %d segments' % nseg_)
        pit = find('.pit')
        if pit and not a.no_pit:
            shutil.copyfile(pit, os.path.join(d, ainame + '.pit'))
        elif a.no_pit:
            # (2026-12-17) an empty pit lane in the slot's own .pit layout (every spline 3 x 0 points, as FM3's own
            # pitparkin9 fields): left out, the game read the replaced layout's .pit, whose splines lie in the old track
            base_pit = os.path.join(FM3, 'AI', 'Tracks', ainame + '.pit')
            if os.path.exists(base_pit):
                # (the entrance and exit splines keep two points, far from any track: FM3's own files always have them
                # (6 floats), only park-in / park-out splines are ever empty; left empty, the game read past them and the
                # race AI's throttle sometimes turned NaN, the car's physics with it, 2026-12-17, IMPORT-INGAME.md)
                far = {'pitentrancespline': [10000.0, -1000.0, 10000.0, 10001.0, -1000.0, 10000.0],
                       'pitexitspline': [10010.0, -1000.0, 10000.0, 10011.0, -1000.0, 10000.0]}
                empty = [(f[0], f[1], 2 if f[0] in far else 0, np.array(far[f[0]], np.float32) if f[0] in far
                          else np.zeros(0, np.float32), f[4]) if f[1] == 'float' else f for f in fm3_mlp.read(base_pit)]
                fm3_mlp.write(os.path.join(d, ainame + '.pit'), empty)
                print('pit: empty (%d splines)' % sum(1 for f in empty if f[1] == 'float'))
        print('AI: %s (%s) -> %s%s' % (base, src_dir, os.path.join(d, ainame),
                                      ', start moved %d waypoints' % a.roll if a.roll else ''))
        # (2026-12-17) the slot's visibility cells, enough for this line: the game picks the cell by the line's lap
        # section (~25 waypoints each) and read past the replaced layout's cells (25 on CrownJewel 04: Hockenheim's
        # 2,300 waypoints asked for cell 67 and hung loading, IMPORT-INGAME.md)
        if a.pvs_cells:
            nwp = len(fm3_mlp.as_dict(geo)['fWaypointX'])
            pvs_src = os.path.join(FM3, 'Tracks', track, 'Ribbon_%02d' % ribbon, '%s_%02d.pvs' % (track, ribbon))
            if os.path.exists(pvs_src):
                data = open(pvs_src, 'rb').read()
                want = max(len(fm3_pvs.parse(data)['cells']), nwp // 25 + 16)
                pd_ = os.path.join(game, 'Tracks', track, 'Ribbon_%02d' % ribbon)
                os.makedirs(pd_, exist_ok=True)
                open(os.path.join(pd_, '%s_%02d.pvs' % (track, ribbon)), 'wb').write(fm3_pvs.extend_cells(data, want))
                print('pvs: %d visibility cells (the line: %d waypoints)' % (want, nwp))
        if a.db:
            rows = [tuple(float(x) for x in r.split(',')) for r in a.grid.split(';')] if a.grid else FM3_GRID
            if a.grid_fm4 is not None:
                c4 = sqlite3.connect(a.fm4_db)
                rows = [tuple(r) for r in c4.execute(
                    'select MetersBackFromStartLine, MetersRightOfCenterLine, Yaw from StartGridPositions where id=(select '
                    'DefaultStartGridPositionsId from Tracks where id=?) order by StartIndex', (a.grid_fm4,))][:12]
            dbd = os.path.join(game, 'DB')
            os.makedirs(dbd, exist_ok=True)
            gid, length, pos = write_db(a.db_from, os.path.join(dbd, 'gamedb.slt'), a.slot, geo, rows)
            print('database: grid %d (%d places, the first at %.1f %.1f %.1f), length %d m, no pit zone' % (
                gid, len(pos), pos[0][0], pos[0][1], pos[0][2], length))
    print('mod: %s (FM3_MOD_IMPTRACK=%s)' % (mod, a.variant))


if __name__ == '__main__':
    main()
