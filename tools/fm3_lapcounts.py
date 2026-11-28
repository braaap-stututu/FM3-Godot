r"""fm3_lapcounts.py: each track layout's lap counts from the game's database, for the viewer's HUD (2026-11-28).

    python tools/fm3_lapcounts.py <FM3-files\game\Media\DB\gamedb.slt> <out\world\lapcounts.json>

The game reads a race's lap total from its database: Free Play quick races `QuickRaceLapCount FROM Tracks`, career
races `NumLaps FROM Races` (strings in the executable). A layout is (Tracks.MediaName, Tracks.RibbonIndex), which the
viewer gets from the game's track packet. Writes {media name (lower case): {ribbon: {"quick": n, "career": [n, ...]}}}.
The viewer shows the career count when every career race on the layout has the same one, else the quick-race count
(the race's mode is not streamed: a Free Play race on a layout whose career races differ shows the career value).
"""
import json
import sqlite3
import sys


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    db, out = sys.argv[1:3]
    c = sqlite3.connect(db)
    res = {}
    for tid, media, ribbon, quick in c.execute('SELECT Id, MediaName, RibbonIndex, QuickRaceLapCount FROM Tracks'):
        if not media:
            continue
        career = sorted({r[0] for r in c.execute('SELECT NumLaps FROM Races WHERE TrackId=?', (tid,)) if r[0]})
        res.setdefault(media.lower(), {})[str(ribbon)] = {'quick': quick, 'career': career, 'track_id': tid}
    json.dump(res, open(out, 'w', newline='\n'), indent=1)
    print('%d layouts of %d tracks -> %s' % (sum(len(v) for v in res.values()), len(res), out))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
