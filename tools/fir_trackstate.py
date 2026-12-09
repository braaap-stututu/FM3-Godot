"""fir_trackstate.py: how FM3 draws each track material, from a frame capture (2026-12-09; LIVE.md "FM3's cull state
and car shadows per track material"). Each captured draw is matched to the track files by its index buffer; per mesh
the main pass (the draw with the most textures) gives the cull bits (PA_SU_SC_MODE_CNTL 0x2205 & 7: bit 0 front,
bit 1 back) and the bound texture slots (t11 = the cars' shadow map), and RB_COLORCONTROL.

    python tools/fir_trackstate.py <capture.fir> <work/assets/<track> with *.rmb.bin> <out.json>

Prints the draws' cull counts per shader name ("cull/face": draws); out.json holds per_shader and per mesh
(file:section:material) the shader, cull set, main-pass cull, texture slots, the subsection header words and RB_COLORCONTROL.
"""

import collections
import glob
import json
import os
import re
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fir_read  # noqa: E402
import fm3_track  # noqa: E402

cap_path, src_dir, out = sys.argv[1:4]

cap = fir_read.Capture(cap_path)  # (its draws carry 'sc' = PA_SU_SC_MODE_CNTL and 'cc' = RB_COLORCONTROL)
print('frames', len(cap.frames), 'errors', len(cap.errors))
f0 = cap.frames[0]
draws = cap.draws(f0)
print('draws', len(draws))
by_ib = collections.defaultdict(list)
for d in draws:
    for b in d['bufs']:
        kind, slot, addr, nbytes, endian, pad, lo, hi = b
        if kind == 0:
            dat = cap.data.get((0, lo, hi))
            if dat:
                by_ib[dat['bytes']].append(d)
print('distinct index buffers', len(by_ib))

per_shader = collections.defaultdict(collections.Counter)
per_mat = {}
nmatch = 0
for path in sorted(glob.glob(os.path.join(src_dir, '*.rmb.bin'))):
    data = open(path, 'rb').read()
    try:
        model = fm3_track.parse(data)
    except Exception:
        continue
    mats = model.get('materials') or []
    shaders = [x.decode() for x in re.findall(rb'shaders\\track\\([a-z0-9_]+)', data)]
    for me in model['meshes']:
        if me.get('indices') is None or me.get('material_index') is None or me['material_index'] >= len(mats):
            continue
        ib = data[me['index_offset']:me['index_offset'] + len(me['indices']) * me['index_size']]
        ds = by_ib.get(ib)
        if not ds:
            continue
        nmatch += 1
        mt = mats[me['material_index']]
        sh = shaders[mt['shader']] if mt['shader'] < len(shaders) else '?'
        for d in ds:
            cull = d['sc'] & 3  # bit0 cull front, bit1 cull back
            face = (d['sc'] >> 2) & 1
            per_shader[sh][(cull, face)] += 1
        key = os.path.basename(path) + ':' + str(me['name']) + ':' + str(me['material'])
        main = max(ds, key=lambda d: len(d['texs']))
        io = me['index_offset']
        hdr = struct.unpack_from('>19I', data, io - 76)
        tail = struct.unpack_from('>I', data, io + len(me['indices']) * me['index_size'])[0]
        per_mat[key] = {'shader': sh, 'cull': sorted({(d['sc'] & 7) for d in ds}), 'main': main['sc'] & 7,
                        'ntex': len(main['texs']), 'slots': sorted({t[0] for t in main['texs']}), 'hdr': list(hdr), 'tail': tail, 'cc': main['cc']}
print('matched meshes', nmatch)
res = {sh: {'%d/%d' % k: v for k, v in c.items()} for sh, c in sorted(per_shader.items())}
for sh, c in res.items():
    print('%-40s %s' % (sh, c))
json.dump({'per_shader': res, 'per_material': per_mat}, open(out, 'w'), indent=1)
