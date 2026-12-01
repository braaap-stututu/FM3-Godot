"""Which track shaders still have no recipe (2026-12-01; norecipe.py + the disc 2 tracks + the one-texture opacity
shaders, e.g. rdline_diff_opac_2, the road decals that were drawn opaque). Meshes per shader, the tracks using it.

    python tools/research/norecipe2.py        (from frame-ir; numpy only; ~a minute a track)
"""
import collections
import glob
import os
import re
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import fm3_track  # noqa: E402
import fm3_families  # noqa: E402
import fm3_trackshader  # noqa: E402

roots = [os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', '..', 'work', 'assets', 'tracks')]
disc2 = r'G:\claude code projects\FM3-files\game\Media\Tracks'
dirs = sorted(glob.glob(os.path.join(roots[0], '*')))
dirs += [os.path.join(disc2, t, 'bin') for t in ('Amalfi', 'Nurburgring', 'NurburgringF1', 'FujimiKaido')]
need = collections.Counter()
where = collections.defaultdict(set)
samplers = {}
for tdir in dirs:
    t = os.path.basename(tdir) if os.path.basename(tdir) != 'bin' else os.path.basename(os.path.dirname(tdir))
    shdir = os.path.join(tdir, 'shaders', 'track')
    for p in glob.glob(os.path.join(tdir, '*.rmb.bin')):
        d = open(p, 'rb').read()
        try:
            m = fm3_track.parse(d)
        except Exception:
            continue
        sh = [x.decode() for x in re.findall(rb'shaders.track.([a-z0-9_]+)', d)]
        mats = m.get('materials') or []
        for me in m['meshes']:
            i = me.get('material_index', 99999)
            if i >= len(mats) or mats[i]['shader'] >= len(sh):
                continue
            s = sh[mats[i]['shader']]
            if s not in samplers:
                f = [x for x in glob.glob(os.path.join(shdir, '*.fxobj')) if os.path.basename(x)[:-6].lower() == s]
                n = 0
                if f:
                    cs = [c for c in fm3_trackshader.containers(open(f[0], 'rb').read()) if c['kind'] == 'ps']
                    for c in cs:
                        n = max(n, len([k for k in c['constants'] if k['set'] == 'sampler' and k['register'] not in (7, 11)]))
                samplers[s] = n
            if samplers[s] < 2 and 'opac' not in s:
                continue
            r = fm3_families.recipe(s, mats[i]['params'], me['stride'], mats[i]['slots'])
            if r is None:
                need[s] += 1
                where[s].add(t)
for s, n in need.most_common(60):
    print(n, s, samplers[s], sorted(where[s]))
