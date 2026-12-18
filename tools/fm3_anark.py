"""FM3's menu screens: Anark Gameface scenes (Media/UI/scenes/ui4/<name>.{fbf,bsg,bgf}).

Decoded from the files (ANARK-MENUS.md has the layouts). All big-endian.
  .fbf  the objects: layer, light, camera, models (rectangles), materials, images, texts, groups; then the meshes
  .bsg  the scene tree: parent, transform, bounds per node
  .bgf  the logic (states, timelines, events, data bindings): not decoded here yet

python fm3_anark.py <scene.fbf> [--dump]    prints what it parsed
python fm3_anark.py --check <dir>           parses every scene, reports leftovers
"""
import struct, sys, os, glob, json

TYPES = {0: 'group', 1: 'text', 2: 'camera', 3: 'layer', 4: 'model', 5: 'material', 6: 'light', 7: 'image'}


class R:
    def __init__(self, b, o=0):
        self.b, self.o = b, o

    def u32(self):
        v = struct.unpack_from('>I', self.b, self.o)[0]; self.o += 4; return v

    def i32(self):
        v = struct.unpack_from('>i', self.b, self.o)[0]; self.o += 4; return v

    def u16(self):
        v = struct.unpack_from('>H', self.b, self.o)[0]; self.o += 2; return v

    def u8(self):
        v = self.b[self.o]; self.o += 1; return v

    def f32(self, n=1):
        v = struct.unpack_from('>%df' % n, self.b, self.o); self.o += 4 * n
        return v[0] if n == 1 else list(v)

    def str(self):
        n = self.u32(); s = self.b[self.o:self.o + n]; self.o += n
        return s.decode('latin-1')

    def raw(self, n):
        s = self.b[self.o:self.o + n]; self.o += n; return s


def parse_fbf(path):
    b = open(path, 'rb').read()
    r = R(b)
    ver = r.u32(); n = r.u32()
    objs = []
    for _ in range(n):
        t = r.u32(); oid = r.u32(); name = r.str()
        o = {'type': TYPES.get(t, t), 'id': oid, 'name': name, 'at': r.o}
        if t == 3:      # layer
            o['raw'] = r.f32(6)
        elif t == 6:    # light
            o['kind'] = r.u32(); o['raw'] = r.f32(25)
        elif t == 2:    # camera
            o['raw'] = r.f32(16)
        elif t == 4:    # model
            o['mesh'] = r.u32(); o['raw'] = r.f32(1)
        elif t == 5:    # material
            o['diffuse'] = r.f32(4); o['emissive'] = r.f32(3); o['opacity'] = r.f32()
            o['raw'] = r.f32(9); o['owner'] = r.u32(); o['raw2'] = [r.u32() for _ in range(8)]
        elif t == 7:    # image
            o['owner'] = r.u32(); o['path'] = r.str(); o['raw'] = r.f32(24); o['raw2'] = [r.u32() for _ in range(5)]
        elif t == 1:    # text
            # u32, the literal text, a string-table reference ('main:IDS_...'; one of the two usually empty)
            o['a'] = r.u32(); o['literal'] = r.str(); o['ref'] = r.str()
            o['text'] = o['ref'] or o['literal']; o['b'] = 0
            o['wh'] = r.f32(2); o['font'] = r.str()
            o['size'] = r.u32(); o['raw2'] = [r.u32() for _ in range(7)]; o['last'] = r.u8()
        elif t == 0:    # group / frame / scene: no payload
            pass
        else:
            raise ValueError('%s: unknown object type %d at 0x%x' % (path, t, r.o))
        objs.append(o)
    geo_at = r.o
    meshes = parse_meshes(r)
    return {'version': ver, 'objects': objs, 'meshes': meshes, 'geo_at': geo_at, 'end': r.o, 'size': len(b)}


def parse_meshes(r):
    """Mesh table: n vertex descriptors (0x60 each), index descriptors (ibytes in all, 0x24 each), then the data."""
    nm = r.u32(); ibytes = r.u32(); total = r.u32()
    vds = []
    for _ in range(nm):
        w0 = [r.u32() for _ in range(4)]
        bmin = r.f32(4); bmax = r.f32(4)
        w = [r.u32() for _ in range(12)]
        vds.append({'nverts': w0[0], 'w1': w0[1], 'w23': w0[2:4], 'bmin': bmin[:3], 'bmax': bmax[:3],
                    'w': w, 'voff': w[6] & ~3, 'vflags': w[6] & 3, 'decl': w[7], 'ioff_desc': w[8]})
    ids = []
    for _ in range(ibytes // 0x24):
        w = [r.u32() for _ in range(9)]
        ids.append({'count': w[0], 'fmt': w[1], 'w': w, 'off': w[7], 'size': w[8]})
    base = r.o
    data = r.raw(total)
    meshes = []
    for v in vds:
        ix = ids[v['ioff_desc'] // 0x24]
        vbytes = ix['off'] - v['voff'] if ix['off'] > v['voff'] else None
        stride = vbytes // v['nverts'] if vbytes and v['nverts'] else 0
        m = {'nverts': v['nverts'], 'decl': v['decl'], 'stride': stride, 'bmin': v['bmin'], 'bmax': v['bmax'],
             'nidx': ix['count'], 'ifmt': ix['fmt'], 'vflags': v['vflags'], 'w': v['w'], 'iw': ix['w']}
        if stride:
            fl = stride // 4
            vals = struct.unpack_from('>%df' % (fl * v['nverts']), data, v['voff'])
            m['verts'] = [list(vals[i * fl:(i + 1) * fl]) for i in range(v['nverts'])]
        isz = 2 if ix['size'] == ix['count'] * 2 else 4
        m['idx'] = list(struct.unpack_from('>%d%s' % (ix['count'], 'H' if isz == 2 else 'I'), data, ix['off']))
        meshes.append(m)
    return {'n': nm, 'meshes': meshes, 'base': base, 'total': total}


# Anark property names (the runtime's own list; a key is (type tag << 27) | (hash(name) & 0x7ffffff)).
PROP_NAMES = """timeoffset endtime opacity position.x position.y position.z rotation.x rotation.y rotation.z scale.x scale.y
scale.z pivot.x pivot.y pivot.z rotationorder orientation clipnear clipfar fognear fogfar fogcolor.r fogcolor.g fogcolor.b
fogcolor.a fogenable orthographic source outerconeangle brightness linearfade expfade lightdiffuse.r lightdiffuse.g
lightdiffuse.b lightspecular.r lightspecular.g lightspecular.b lightambient.r lightambient.g lightambient.b emissivepower
specularpower diffuse.r diffuse.g diffuse.b diffuse.a ambient.r ambient.g ambient.b specular.r specular.g specular.b
specularenable rotationuv positionu positionv scaleu scalev pivotu pivotv tilingmodehorz tilingmodevert layercolor.r
layercolor.g layercolor.b layercolor.a layerwidth layerheight transparent BehaviorScripts AKCustomObjType boxwidth
textcolor.r textcolor.g textcolor.b textcolor.a tracking vertalign leading renderstyle textstring backcolor.r backcolor.g
backcolor.b backcolor.a vertscroll texttype usebackcolor wordwrap horzscroll horzalign boxheight font size fov priority
emissive.r emissive.g emissive.b _AKContractClass name visible""".split()


# The dashboards' contract slots (names from the executable; MENUS.md "Digital dashboards")
DASH_SLOTS = []
for _g in ('SPEED', 'TACH', 'GEAR', 'FUEL', 'BOOST', 'OIL_PRESSURE', 'OIL_TEMP', 'WATER_TEMP', 'G_ACCEL_X', 'G_ACCEL_Y',
           'GEARED_RPM'):
    DASH_SLOTS += ['BOOLEAN_ANALOG_%s_EXISTS' % _g, 'BOOLEAN_TEXT_%s_EXISTS' % _g, 'CONTROL_PROGRESS_BAR_%s' % _g,
                   'TEXT_%s' % _g, 'LONG_MAX_%s' % _g, 'LONG_MIN_%s' % _g, 'FLOAT_MAX_%s' % _g, 'FLOAT_MIN_%s' % _g,
                   'LIST_%s_UNIT' % _g]
DASH_SLOTS += ['BOOLEAN_ANALOG_GEARED_RPM_TACH_EXISTS', 'CONTROL_GEARED_RPM_PROGRESS_BAR', 'BOOLEAN_PROGRESS_BAR_GEAR_EXISTS',
               'CONTROL_PROGRESS_BAR_GEAR', 'BOOLEAN_ODOMETER_EXISTS', 'TEXT_ODOMETER', 'BOOLEAN_TRIPMETER_EXISTS',
               'TEXT_TRIPMETER', 'BOOLEAN_TEXT_CURRENT_LAP_TIME_EXISTS', 'TEXT_CURRENT_LAP_TIME',
               'BOOLEAN_TEXT_LAST_LAP_TIME_EXISTS', 'TEXT_LAST_LAP_TIME', 'BOOLEAN_TEXT_BEST_LAP_TIME_EXISTS',
               'TEXT_BEST_LAP_TIME', 'BOOLEAN_TEXT_RACE_POSITION_EXISTS', 'TEXT_RACE_POSITION', 'TEXT_MAX_RACE_POSITION',
               'BOOLEAN_TEXT_CURRENT_LAP_EXISTS', 'TEXT_CURRENT_LAP', 'TEXT_MAX_LAPS', 'BOOLEAN_ABS_EXISTS',
               'CONTROL_COCKPIT_LIGHT_ABS', 'BOOLEAN_STM_EXISTS', 'CONTROL_COCKPIT_LIGHT_STM', 'BOOLEAN_TCS_EXISTS',
               'CONTROL_COCKPIT_LIGHT_TCS', 'BOOLEAN_SHIFT_EXISTS', 'CONTROL_SHIFT_LIGHTS', 'BOOLEAN_CLOCK_EXISTS',
               'TEXT_CLOCK', 'BOOLEAN_TEXT_EXTERNAL_TEMP_EXISTS', 'TEXT_EXTERNAL_TEMP', 'LIST_EXTERNAL_TEMP_UNITS',
               'BOOLEAN_TEXT_G_ACCEL_EXISTS', 'TEXT_G_ACCEL', 'LIST_TACH_UNIT', 'LIST_SPEED_UNIT', 'LIST_BOOST_UNIT',
               'FLOAT_MAX_FUEL', 'FLOAT_MIN_BOOST', 'FLOAT_MAX_BOOST', 'LONG_MAX_SPEED', 'LONG_MAX_TACH', 'LONG_MIN_GEAR',
               'LONG_MAX_GEAR']


def akhash(s):
    h = 0
    for c in s.encode('latin-1'):
        h = ((h + c) * 65599) & 0xffffffff
    return h


_PN = {akhash(n) & 0x7ffffff: n for n in PROP_NAMES + DASH_SLOTS}


def keyname(k, extra=None):
    n = _PN.get(k & 0x7ffffff)
    if n is None and extra:
        n = extra.get(k & 0x7ffffff)
    return n or '?%07x' % (k & 0x7ffffff)


def parse_bgf(path, names=()):
    """The logic: header, strings, per-object master properties, animation tracks; the rest kept raw (for now).
    names: extra strings (the scene's object names) to resolve keys with."""
    b = open(path, 'rb').read()
    r = R(b)
    extra = {akhash(n) & 0x7ffffff: n for n in names}
    r.o = 0x10
    h = {'ver': r.u16(), 'z': r.u32(), 'w': r.u16(), 'h': r.u16(), 'b': r.u8(), 'A': r.u32(), 'b2': r.u8(),
         'fps': r.u32(), 'nobj': r.u32()}
    h['C'] = [r.u32() for _ in range(18)]
    h['C2'] = [r.u32() for _ in range(6)]
    sb = r.u32(); s0 = r.o
    strs = []
    while r.o < s0 + sb:
        strs.append(r.str())
    for s in strs:
        extra.setdefault(akhash(s) & 0x7ffffff, s)
    # objects: name key, parent (record index), id, kind, flag; a component (kind 7) has 9 more bytes and no
    # property list here; others: u32 count, (key, value) pairs
    s1 = r.u32(); e1 = r.o + s1
    objs = []
    while r.o < e1:
        o = {'key': r.u32()}
        o['name'] = keyname(o['key'], extra)
        o['parent'] = r.i32(); o['id'] = r.u32(); o['kind'] = r.u8(); o['flag'] = r.u8()
        if o['kind'] == 7:   # component: u8, u32 (its duration), then the property list as below
            o['comp'] = [r.u8(), r.u32()]
        n = r.u32()
        o['props'] = {}
        o['raw_props'] = {}
        if True:
            for _ in range(n):
                k = r.u32(); v = r.u32()
                o['props'][keyname(k, extra)] = _val(k, v, strs)
                o['raw_props'][keyname(k, extra)] = v
        objs.append(o)
    assert r.o == e1, (path, r.o, e1)
    # animation tracks: u32 ntracks, u32 ngroups?, u32 nids, ids, u32 bytes, tracks
    ib = r.u32(); i0 = r.o
    ta = {'lists': {}}   # per component id: a list of ids (its slides' entries)
    while r.o < i0 + ib:
        cid = r.u32()
        ta['lists'][cid] = [r.u32() for _ in range(r.u32())]
    assert r.o == i0 + ib, (path, 'ids', r.o, i0 + ib)
    tb = r.u32(); t0 = r.o
    tracks = []
    while r.o < t0 + tb:
        t = {'obj': r.u32(), 'key': r.u32()}
        t['prop'] = keyname(t['key'], extra)
        t['mode'] = r.u8(); t['m2'] = r.u8(); n = r.u16()
        t['keys'] = []
        for _ in range(n):
            tm = r.u32(); v = r.f32(); a = r.u32(); c1 = r.f32(); b_ = r.u32(); c2 = r.f32()
            t['keys'].append([tm, v, c1, c2, a, b_])
        tracks.append(t)
    assert r.o == t0 + tb, (path, r.o, t0 + tb)
    # actions: per owner record: u32 record, u32 n events; event: u32 key, u32 n commands; command: u32 target record,
    # u32, u32 command key (COMMAND_GOTOSLIDENAME / COMMAND_SETPROPERTY / ...), u32 argument key (slide or property
    # name), u32 value. Commands are numbered in file order; a slide makes them live (MENUS.md).
    ab = r.u32(); a0 = r.o; actions_raw = b[a0:a0 + ab]
    commands = []
    while r.o < a0 + ab:
        owner = r.u32()
        for _ in range(r.u32()):
            ek = r.u32()
            for _ in range(r.u32()):
                c = [r.u32() for _ in range(5)]
                cmd = {'owner': owner, 'event': keyname(ek, extra), 'target': c[0], 'w1': c[1],
                       'cmd': _CMDS.get(c[2] & 0x7ffffff, '?%07x' % (c[2] & 0x7ffffff)), 'arg': keyname(c[3], extra)}
                if cmd['cmd'] == 'setproperty':
                    cmd['value'] = _val(c[3], c[4], strs)
                else:
                    cmd['value'] = c[4]
                commands.append(cmd)
    assert r.o == a0 + ab, (path, 'actions')
    gap = r.u32(); gap_raw = r.raw(gap)
    # slides: per component (kind 7, in record order), comp[0] slides; each: name[20], u8 flags, u32 start,
    # u32 end, u32 n (entries + 1), u32, u8, u32, u32 nact + nact x 4 bytes (u8 on, u8, u16 action index), then
    # n - 1 entries: u32 record index, u8, u32 nprops + (key, value), u32 ntracks + (u16 active, u16 track index)
    sb2 = r.u32(); s20 = r.o
    slides = []
    nsl = sum(o['comp'][0] for o in objs if o['kind'] == 7)
    if True:
        for _ in range(nsl):
            sl = {'comp': None, 'name': r.raw(20).split(b'\0')[0].decode('latin-1'), 'flags': r.u8(),
                  'start': r.u32(), 'end': r.u32()}
            n = r.u32()
            sl['a'] = r.u32(); sl['b'] = r.u8(); sl['c'] = r.u32()
            sl['actions'] = [tuple(r.raw(4)) for _ in range(r.u32())]   # (on, ?, u16 command index)
            ents = {}
            for _ in range(n - 1):
                ix = r.u32(); f = r.u8()
                props = {}
                for _ in range(r.u32()):
                    k = r.u32(); v = r.u32()
                    props[keyname(k, extra)] = _val(k, v, strs)
                trs = [(r.u16(), r.u16()) for _ in range(r.u32())]
                ents[ix] = {'f': f, 'props': props, 'tracks': trs}
            sl['entries'] = ents
            slides.append(sl)
    assert r.o == s20 + sb2, (path, 'slides', r.o, s20 + sb2)
    # a component's slides: its Master Slide and the ones after it; the component is the record just before the
    # lowest record index its entries name
    # each record's nearest component above it
    up = []
    for i, o in enumerate(objs):
        j = o['parent']
        while j >= 0 and objs[j]['kind'] != 7:
            j = objs[j]['parent']
        up.append(j)
    groups = []
    for sl in slides:
        if sl['name'] == 'Master Slide' or not groups:
            groups.append([])
        groups[-1].append(sl)
    for gr in groups:
        votes = {}
        for sl in gr:
            for ix in sl['entries']:
                if 0 <= ix < len(up) and up[ix] >= 0:
                    votes[up[ix]] = votes.get(up[ix], 0) + 1
        comp = max(votes, key=votes.get) if votes else None
        for sl in gr:
            sl['comp'] = comp
    sn = {akhash(sl['name']) & 0x7ffffff: sl['name'] for sl in slides}
    for c in commands:
        for k in ('arg', 'event'):
            if c[k].startswith('?') and int(c[k][1:], 16) in sn:
                c[k] = sn[int(c[k][1:], 16)]
    return {'header': h, 'strings': strs, 'objects': objs, 'tracks': tracks, 'track_hdr': ta, 'actions_raw': actions_raw,
            'commands': commands,
            'slides': slides, 'rest_at': r.o, 'size': len(b), 'raw': b}


_FLOATS = {akhash(n) & 0x7ffffff for n in PROP_NAMES if n not in (
    'timeoffset', 'endtime', 'rotationorder', 'orientation', 'priority', 'renderstyle', 'texttype', 'horzalign',
    'vertalign', 'tilingmodehorz', 'tilingmodevert', 'AKCustomObjType', '_AKContractClass', 'transparent', 'fogenable',
    'orthographic', 'specularenable', 'usebackcolor', 'wordwrap', 'textstring', 'font', 'source', 'BehaviorScripts',
    'name', 'visible')}


_CMDS = {akhash(n) & 0x7ffffff: n[8:].lower() for n in (
    'COMMAND_GOTOSLIDENAME', 'COMMAND_SETPROPERTY', 'COMMAND_GOTOSLIDE', 'COMMAND_PLAY', 'COMMAND_PAUSE',
    'COMMAND_FIREEVENT', 'COMMAND_GOTOTIME', 'COMMAND_GOTONEXTSLIDE', 'COMMAND_GOTOPREVSLIDE', 'COMMAND_TOGGLEPLAY')}


def _val(k, v, strs):
    tag = k >> 27
    if tag == 3 or (k & 0x7ffffff) in _FLOATS:
        return struct.unpack('>f', struct.pack('>I', v))[0]
    if tag == 5:
        return strs[v] if v < len(strs) else v
    if tag == 4:
        return bool(v)
    return v


def parse_bsg(path):
    b = open(path, 'rb').read()
    r = R(b)
    ver = r.u32(); h1 = r.u32(); magic = r.raw(8)
    h = [r.u32() for _ in range(4)]
    h2 = r.u32(); n = r.u32(); nres = r.u32(); nbytes = r.u32()
    start = r.o
    nodes = []
    for _ in range(n):
        o0 = r.o
        nd = {'parent': r.i32(), 'id': r.u32(), 'kind': r.u8(), 'pad': r.raw(3).hex(),
              'pos': r.f32(3), 'rot': r.f32(3), 'scale': r.f32(3), 'pivot': r.f32(3),
              'bmin': r.f32(3), 'bmax': r.f32(3), 'opacity': r.f32(), 'flags': r.raw(8).hex()}
        assert r.o - o0 == 96
        nodes.append(nd)
    assert r.o - start == nbytes, (r.o - start, nbytes)
    rbytes = r.u32()
    res = []
    for _ in range(nres):
        res.append((r.u32(), r.u8()))
    return {'version': ver, 'h1': h1, 'magic': magic, 'h': h, 'h2': h2, 'nodes': nodes, 'res': res,
            'rbytes': rbytes, 'left': len(b) - r.o}


_STR = {}


def strings(media, lang='EN'):
    """{table (lower): {IDS name: text}} from Media/StringTables/<lang>/*.str (LSB2, FM3-FORMATS.md)."""
    if lang in _STR:
        return _STR[lang]
    out = {}
    d = os.path.join(media, 'StringTables', lang)
    for f in os.listdir(d):
        if not f.lower().endswith('.str'):
            continue
        data = open(os.path.join(d, f), 'rb').read()
        n = struct.unpack_from('>I', data, 0x28)[0]
        ents = [struct.unpack_from('>HI', data, 0x2C + 6 * i) for i in range(n)]
        t0 = 0x2C + 6 * n + 6
        texts = {}
        for k, o in ents:
            e = f2 = t0 + 2 * o
            while data[f2:f2 + 2] != b'\0\0':
                f2 += 2
            texts[k] = data[e:f2].decode('utf-16-be')
        b_off = struct.unpack_from('>I', data, 0x18)[0]
        blen, bn = struct.unpack_from('>2I', data, b_off)
        bents = [struct.unpack_from('>HHI', data, b_off + 8 + 8 * i) for i in range(bn)]
        tb = b_off + 8 + 8 * bn
        names = data[tb:b_off + blen].split(b'\0')
        tab = {}
        for k, ix, _ in bents:
            if k in texts and ix - 1 < len(names):
                tab[names[ix - 1].decode('latin-1').lower()] = texts[k]
        out[f[:-4].lower()] = tab
    _STR[lang] = out
    return out


def resolve_text(s, media):
    """'Main:IDS_Saving_Content' -> the English text; anything else as is."""
    if ':' in s:
        t, k = s.split(':', 1)
        v = strings(media).get(t.lower(), {}).get(k.lower())
        if v is not None:
            return v
    return s


def tex_png(game_path, media, out_tex):
    """GAME:\\MEDIA\\UI\\TEXTURES\\UI4\\X.TGA -> <out_tex>/ui4/x.png (decoded once); the relative png path or None."""
    import numpy as np
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import fm3_tex
    from fm3_hud_textures import write_png
    p = game_path.replace('\\', '/')
    i = p.upper().find('/UI/TEXTURES/')
    if i < 0:
        return None
    rel = p[i + len('/UI/TEXTURES/'):]
    rel = os.path.splitext(rel)[0]
    dst = os.path.join(out_tex, rel.lower() + '.png')
    if os.path.exists(dst):
        return rel.lower() + '.png'
    # case-insensitive walk to the .xds
    cur = os.path.join(media, 'UI', 'Textures')
    parts = (rel + '.xds').split('/')
    for k, part in enumerate(parts):
        hit = None
        if os.path.isdir(cur):
            for e in os.listdir(cur):
                if e.lower() == part.lower():
                    hit = e; break
        if hit is None:
            return None
        cur = os.path.join(cur, hit)
    try:
        a = fm3_tex.load_xds(cur)
    except Exception as e:
        print('  texture not decoded: %s (%s)' % (cur, e))
        return None
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    write_png(dst, np.ascontiguousarray(a.astype(np.uint8)))
    return rel.lower() + '.png'


_OWNED = {}


def _slide_owned(lg, comp):
    """The tracks some slide of the component owns (listed there with flag 1)."""
    key = (id(lg), comp)
    if key not in _OWNED:
        own = set()
        for sl in lg['slides']:
            if sl['comp'] == comp and sl['name'] != 'Master Slide':
                for e in sl['entries'].values():
                    own.update(t[1] for t in e['tracks'] if t[0] == 1)
        _OWNED[key] = own
    return _OWNED[key]


def export(fbf, media, out_dir):
    """One scene -> <out_dir>/scenes/<name>.json (+ textures in <out_dir>/tex)."""
    s = parse_fbf(fbf)
    g = parse_bsg(fbf[:-4] + '.bsg')
    name = os.path.splitext(os.path.basename(fbf))[0]
    byid = {o['id']: o for o in s['objects']}
    mat_of = {o['owner']: o for o in s['objects'] if o['type'] == 'material'}
    img_of = {o['owner']: o for o in s['objects'] if o['type'] == 'image'}
    out_tex = os.path.join(out_dir, 'tex')
    nodes = []
    for nd in g['nodes']:
        o = byid.get(nd['id'], {})
        e = {k: nd[k] for k in ('parent', 'id', 'kind', 'pos', 'rot', 'scale', 'pivot', 'opacity', 'bmin', 'bmax', 'flags')}
        e['name'] = o.get('name', '')
        e['type'] = o.get('type', '')
        if o.get('type') == 'model':
            e['mesh'] = o['mesh']
            m = mat_of.get(o['id'])
            if m:
                e['material'] = {k: m[k] for k in ('diffuse', 'emissive', 'opacity', 'raw', 'raw2', 'name')}
                im = img_of.get(m['id'])
                if im:
                    e['texture'] = tex_png(im['path'], media, out_tex)
                    e['tex_raw'] = im['raw']; e['tex_raw2'] = im['raw2']; e['tex_path'] = im['path']
        elif o.get('type') == 'text':
            e['text_src'] = o['text']; e['text'] = resolve_text(o['text'], media)
            e['font'] = o['font']; e['size'] = o['size']; e['wh'] = o['wh']; e['text_raw'] = [o['a'], o['b']] + o['raw2'] + [o['last']]
        elif o.get('type') in ('camera', 'layer', 'light'):
            e['raw'] = o['raw']
        nodes.append(e)
    meshes = [{'verts': m.get('verts', []), 'idx': m['idx']} for m in s['meshes']['meshes']]
    # the logic: records (master properties), animation tracks, slides
    lg = parse_bgf(fbf[:-4] + '.bgf', [o['name'] for o in s['objects']])

    def clean(p):
        out = {}
        for k, v in p.items():
            if isinstance(v, str) and k == 'textstring':
                v = resolve_text(v, media)
            out[k] = v
        return out
    logic = {
        'records': [{'name': o['name'], 'parent': o['parent'], 'id': o['id'], 'kind': o['kind'],
                     'comp': o.get('comp'), 'props': clean(o['props'])} for o in lg['objects']],
        'tracks': [{'obj': t['obj'], 'prop': t['prop'], 'keys': [k[:4] for k in t['keys']]} for t in lg['tracks']],
        'slides': [{'comp': sl['comp'], 'name': sl['name'], 'flags': sl['flags'], 'end': sl['end'],
                    'acts': [a[2] * 256 + a[3] for a in sl['actions'] if a[0]],
                    'entries': {str(ix): {'props': clean(e['props']),
                                          'tracks': [t[1] for t in e['tracks'] if not t[0] & 0x100],
                                          'acts': [t[1] for t in e['tracks'] if t[0] & 0x100],
                                          # the Master Slide's own tracks (flag 0 there, flag 1 on no other slide):
                                          # they play on every slide of the component
                                          'own': [t[1] for t in e['tracks'] if t[0] == 0 and t[1] not in _slide_owned(lg, sl['comp'])]
                                          if sl['name'] == 'Master Slide' else []}
                                for ix, e in sl['entries'].items()}} for sl in lg['slides']],
        'commands': [{k: (resolve_text(v, media) if k == 'value' and isinstance(v, str) else v) for k, v in c.items()}
                     for c in lg['commands']],
        'strings': lg['strings'], 'size': [lg['header']['w'], lg['header']['h']],
    }
    # the screen's contract (its first UIContract): slot -> value; TEXT_ / CONTROL_ slots name an object path
    for o in lg['objects']:
        if o['kind'] == 8 and o['parent'] == 0:
            ct = {}
            for k, v in o['raw_props'].items():
                if k.startswith(('TEXT_', 'CONTROL_')):
                    ct[k] = lg['strings'][v] if v < len(lg['strings']) else v
                elif k.startswith('FLOAT_'):
                    ct[k] = struct.unpack('>f', struct.pack('>I', v))[0]
                elif k.startswith(('LONG_', 'LIST_', 'BOOLEAN_')):
                    ct[k] = v
            logic['contract'] = ct
            break
    os.makedirs(os.path.join(out_dir, 'scenes'), exist_ok=True)
    with open(os.path.join(out_dir, 'scenes', name + '.json'), 'w', newline='\n') as f:
        json.dump({'name': name, 'nodes': nodes, 'meshes': meshes, 'logic': logic}, f)
    return name, len(nodes)


def main():
    a = sys.argv[1:]
    if a and a[0] == '--export-dashes':
        # --export-dashes <Media> <out dir> <DigitalGauges dir> [...more dirs]: every Dash_<car>/dash_<car>.fbf ->
        # <out>/scenes/dash_<car>.json (+ textures in <out>/tex)
        media, out = a[1], a[2]
        n = 0
        for d in a[3:]:
            for f in sorted(glob.glob(os.path.join(d, 'Dash_*', '*.fbf'))):
                try:
                    export(f, media, out)
                    n += 1
                except Exception as e:
                    print('%s: not exported (%s)' % (f, e))
        print('%d dashes -> %s' % (n, out))
        return
    if a and a[0] == '--export':
        # --export <Media> <out dir> [scene names...]  (all scenes when none given)
        media, out = a[1], a[2]
        d = os.path.join(media, 'UI', 'scenes', 'ui4')
        names = a[3:] or [os.path.splitext(f)[0] for f in sorted(os.listdir(d)) if f.endswith('.fbf')]
        for n in names:
            print('%s: %d nodes' % export(os.path.join(d, n + '.fbf'), media, out))
        return
    if a and a[0] == '--check':
        bad = 0
        for f in sorted(glob.glob(os.path.join(a[1], '*.fbf'))):
            try:
                s = parse_fbf(f)
                ms = s['meshes']['meshes']
                st = sorted(set((m['decl'], m['stride'], m['ifmt'], m['vflags']) for m in ms))
                badi = sum(1 for m in ms if m['idx'] and max(m['idx']) >= m['nverts'])
                left = s['size'] - s['end']
                g = parse_bsg(f[:-4] + '.bsg')
                ids = {o['id'] for o in s['objects']}
                miss = sum(1 for nd in g['nodes'] if nd['id'] not in ids)
                print('%-40s objs %4d meshes %4d left %d badidx %d | bsg nodes %4d res %3d left %d h %s %s miss %d' % (
                      os.path.basename(f), len(s['objects']), len(ms), left, badi, len(g['nodes']), len(g['res']),
                      g['left'], g['h'], g['h2'], miss))
            except Exception as e:
                bad += 1; print('%-40s FAIL %s' % (os.path.basename(f), e))
        print('failed', bad)
        return
    s = parse_fbf(a[0])
    for o in s['objects']:
        print(o)
    print(s['meshes'])


if __name__ == '__main__':
    main()
