"""The Godot front end's data from FM3's own files (2026-12-18, MENUS.md "Godot-driven"):

    python tools/fm3_frontend_data.py <FM3 Media> out/menus [--dlc <user dlc dir>]

Writes out/menus/frontend.json: the venues as Free Play lists them (sorted by name): name, location, logo, flag,
the first layout's picture, layouts (name, length m, laps) from Media/DB/gamedb.slt (+ the installed DLC packages'
database patches when --dlc is given), names from the string tables (`_&<table << 16 | key>`: Environments 0x09FA,
Tracks 0xC992); pictures decoded to out/menus/tex (fm3_anark.tex_png). Game data: out/ only.
"""
import glob
import json
import os
import sqlite3
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fm3_anark  # noqa: E402

TABLES = {0x09FA: 'Environments', 0xC992: 'Tracks'}


def lsb2_keys(path):
    """{key: text} of an LSB2 string table's section A."""
    d = open(path, 'rb').read()
    n = struct.unpack_from('>I', d, 0x28)[0]
    ents = [struct.unpack_from('>HI', d, 0x2C + 6 * i) for i in range(n)]
    t0 = 0x2C + 6 * n + 6
    out = {}
    for k, o in ents:
        e = f = t0 + 2 * o
        while d[f:f + 2] != b'\0\0':
            f += 2
        out[k] = d[e:f].decode('utf-16-be')
    return out


def main():
    a = sys.argv[1:]
    if len(a) < 2:
        print(__doc__)
        return 2
    media, out = a[0], a[1]
    dlc = a[a.index('--dlc') + 1] if '--dlc' in a else None
    tabs = {}
    for t, name in TABLES.items():
        p = os.path.join(media, 'StringTables', 'EN', name + '.str')
        tabs[t] = lsb2_keys(p) if os.path.exists(p) else {}
    # the imports' names (import_dlc writes the merged tables into each package's overlay)
    if dlc:
        for pk in sorted(glob.glob(os.path.join(dlc, '*', 'import_names.json'))):
            j = json.load(open(pk))
            for k, v in j.get('env', {}).items():
                tabs[0x09FA][int(k)] = v
            for k, v in j.get('track', {}).items():
                tabs[0xC992][int(k)] = v

    def s(ref):
        if isinstance(ref, str) and ref.startswith('_&'):
            r = int(ref[2:])
            return tabs.get(r >> 16, {}).get(r & 0xFFFF, ref)
        return ref
    db = sqlite3.connect(os.path.join(media, 'DB', 'gamedb.slt'))
    dbs = [db]
    if dlc:
        for p in sorted(glob.glob(os.path.join(dlc, '*', 'Media', 'DLCZips', '*', 'media', 'db', 'patch', '*_merge.slt'))
                        + glob.glob(os.path.join(dlc, '*', 'Media', 'DLCZips', '*_merge.slt'))):
            try:
                dbs.append(sqlite3.connect(p))
            except sqlite3.Error:
                pass
    envs, tracks, flags = {}, {}, {}
    for d in dbs:
        try:
            for r in d.execute('select Id, Location, ImagePath, MediaName, DisplayName, ThumbImageName, CountryId from Environments'):
                envs.setdefault(r[0], r)
            for r in d.execute('select id, DisplayName, Length, EnvironmentId, Active, QuickRaceLapCount, RibbonIndex from Tracks'):
                tracks.setdefault(r[0], r)
            for r in d.execute('select CountryID, IconPath from List_Country'):
                flags.setdefault(r[0], r[1])
        except sqlite3.Error:
            pass
    tex_dir = os.path.join(out, 'tex')
    # the help bar's B button (the game binds it; the scenes only reference the A button)
    fm3_anark.tex_png('GAME:\\MEDIA\\UI\\TEXTURES\\UI4\\B_BUTTON_F3.TGA', media, tex_dir)
    venues = []
    for eid, loc, img, media_name, name, thumb, country in envs.values():
        lays = sorted([t for t in tracks.values() if t[3] == eid and t[4]], key=lambda t: t[6])
        if not lays:
            continue
        logo = fm3_anark.tex_png(img, media, tex_dir) if img else None
        flag = fm3_anark.tex_png(flags.get(country, ''), media, tex_dir) if flags.get(country) else None
        pic = fm3_anark.tex_png('GAME:\\MEDIA\\UI\\TEXTURES\\UI4\\Track_Images\\%s1.tga' % thumb, media, tex_dir) if thumb else None
        venues.append({'id': eid, 'media': media_name, 'name': s(name), 'location': s(loc), 'logo': logo, 'flag': flag,
                       'picture': pic, 'layouts': [{'id': t[0], 'name': s(t[1]), 'length': t[2], 'laps': t[5]} for t in lays]})
    venues.sort(key=lambda v: str(v['name']).lower())
    with open(os.path.join(out, 'frontend.json'), 'w', newline='\n') as f:
        json.dump({'venues': venues}, f, indent=1)
    print('%d venues -> %s' % (len(venues), os.path.join(out, 'frontend.json')))
    return 0


if __name__ == '__main__':
    sys.exit(main())
