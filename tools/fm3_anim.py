"""fm3_anim.py: FM3's surfaces that move in their vertex shader (flags, swinging flags and their poles, Ferris wheels) for the
viewer (2026-12-13).

The game draws them with anim_* shaders: the shape of the wave, the hub and speed of a wheel are the material's vertex
shader parameters (fm3_track: 'vparams', c3...), each instance's phase is its .pvs data_x (ModelData.x), the time
TimeGain.x in seconds. Their own vertex and pixel shaders are translated (fm3_ucode2gd.py) into Godot shader code when a
track is exported: out/world/anim/<shader>.gdshaderinc (generated from the game's files: not in git). Collector gathers the
meshes and instances; write() makes <scene>_anim.json / _anim.bin:

  json: [{"shader", "tex": [png per sampler slot or null], "vs": [[c3], ...], "ps": [[c0], ...], "two_sided": bool,
          "nv", "ni", "at": byte offset in the .bin, "streams": {"p", "n", "uv0", "uv1", "t", "b"}: which are there,
          "inst": [[layout mask, data_x, near, far, light (0..1, the lightmap at its place), 12 floats (basis x, y, z columns, origin)], ...]}]
  bin, per mesh: nv x 3 f32 positions, nv x 3 f32 normals, nv x 2 f32 uv0, uv1, nv x 3 f32 tangents, binormals, ni x u32
Positions and directions as in the files (the .pvs rotations carry the mirror between the game's space and Godot's). Meshes
with the same shader, textures, parameters and instances are one.
"""
import glob
import json
import os
import struct
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fm3_trackshader as ts  # noqa: E402
import fm3_ucode2gd as u2  # noqa: E402
from fir_xenos import CF_EXEC, bits, parse  # noqa: E402

PREFIXES = ('anim_flag', 'anim_ferris', 'add_anim_camera_flash')  # (the last: fm3_anim.gd's own shader, FLASH)


def wanted(shader):
    return shader.lower().startswith(PREFIXES)


def fetch_kinds(words):
    """The vertex fetches of a shader, in order: 'p' (the first), 2 (a UV) or 3 (a direction), by the components they fill."""
    w_, cfs = parse(words, full=True)
    out = []
    for lo, hi in cfs:
        if ((hi >> 12) & 0xF) not in CF_EXEC:
            continue
        addr, count, seq = lo & 0xFFF, (lo >> 12) & 7, (lo >> 16) & 0xFFF
        for k in range(count):
            w = w_[(addr + k) * 3:(addr + k) * 3 + 3]
            if (seq >> (2 * k)) & 1 and bits(w[0], 0, 5) == 0:
                n = sum(((bits(w[1], 0, 12) >> (3 * c)) & 7) < 4 for c in range(4))
                out.append('p' if not out else 2 if n == 2 else 3)
    return out


def streams(stride, kinds):
    """Which vertex data each fetch reads: the layout is position, normal (+12), the UVs (+16, +20, ...), tangent, binormal."""
    n3 = kinds.count(3)
    dirs = {1: ['n'], 2: ['t', 'b'], 3: ['n', 't', 'b']}.get(n3, [])
    uvs, out = 0, []
    for k in kinds:
        if k == 'p':
            out.append('p')
        elif k == 2:
            out.append('uv%d' % uvs)
            uvs += 1
        else:
            out.append(dirs.pop(0) if dirs else 'n')
    return out


def shader_code(path):
    """The Godot code of one anim_*.fxobj: two functions, fm3_anim_vs and fm3_anim_ps."""
    cs = ts.containers(open(path, 'rb').read())
    vs = next(c for c in cs if c['kind'] == 'vs')
    pss = [c for c in cs if c['kind'] == 'ps' and len(c['words']) >= 30]
    # (the main view's variant: the one with TimeGain, sun highlight and fog included; the others are the cube's and mirror's)
    ps = next((c for c in pss if 'TimeGain' in [k['name'] for k in c['constants']]), pss[0])
    K = {0: (0.0, 0.0, 1.0, 1.0), 1: (1.0,) * 4, 2: (0.0,) * 4, 241: (0.0,) * 4, 249: ('fm3_time', 0.0, 0.0, 1.0),
         148: ('phase', 0.0, 0.0, 0.0), 243: (1.0, 0.0, 0.0, 'cam.x'), 244: (0.0, 1.0, 0.0, 'cam.y'), 245: (0.0, 0.0, 1.0, 'cam.z')}  # (241: no fog: the viewer's own after)
    for i in range(4):
        K[128 + i] = tuple(float(i == j) for j in range(4))  # (clip = the moved position in object space)
        K[136 + i] = K[140 + i] = tuple('w%d.%s' % (i, q) for q in 'xyz') + (('w%d.w' % i) if i < 3 else 1.0,) if i < 3 else (0.0, 0.0, 0.0, 1.0)
    for r in range(3, 8):
        K[r] = tuple('v%d.%s' % (r, q) for q in 'xyzw')
    K.update(vs['literals'])
    kinds = fetch_kinds(vs['words'])
    st = streams(0, kinds)
    src = {'p': ['p.x', 'p.y', 'p.z', 1.0], 'n': ['n.x', 'n.y', 'n.z', 0.0], 't': ['t.x', 't.y', 't.z', 0.0], 'b': ['b.x', 'b.y', 'b.z', 0.0]}
    fet = [src[s] if s in src else ['%s.x' % s, '%s.y' % s, 0.0, 1.0] for s in st]
    inter = {'e%d' % i: (i, 'xyzw') for i in range(6)}
    L, o = u2.translate(vs['words'], K, fetches=fet, outputs={'pos': (62, 'xyz'), **inter})
    # the interpolators the pixel shader reads
    Kp = {r: (0.0, 0.0, 1.0, 1.0) for r in range(120, 130)}
    for r in range(0, 4):
        Kp[r] = tuple('k%d.%s' % (r, q) for q in 'xyzw')
    Kp.update({221: ('amb.x', 'amb.y', 'amb.z', 1.0), 240: (1.0, 1.0, 1.0, 1.0), 250: ('sund.x', 'sund.y', 'sund.z', 0.0),
               251: (1.0,) * 4, 249: ('fm3_time', 0.0, 0.0, 1.0), 247: ('dark.x', 'dark.y', 'dark.z', 1.0), 248: ('lite.x', 'lite.y', 'lite.z', 1.0)})
    Kp.update(ps['literals'])
    samp = {k['register']: k['name'] for k in ps['constants'] if k['set'] == 'sampler'}

    def tex(s):
        n = samp.get(s, '').lower()
        if 'shadow' in n:
            return lambda uv: 'vec4(1.0)'
        if 'light_map' in n or 'lightmap' in n:
            return lambda uv: 'vec4(vec3(lm), 1.0)'  # (the light at the instance's place)
        if s > 4 or 'env' in n or 'cube' in n:
            return lambda uv: 'vec4(0.5, 0.5, 0.5, 1.0)'
        return lambda uv, s=s: 'texture(t%d_tex, %s)' % (s, uv)
    inp = {i: ['e%d.%s' % (i, q) for q in 'xyzw'] for i in range(6)}
    P, po = u2.translate(ps['words'], Kp, inputs=inp, textures={s: tex(s) for s in range(16)}, outputs={'c': (0, 'xyzw')})
    P = [ln.replace('inversesqrt(', 'fm3_rsq(').replace('texture(', 'texture(') for ln in P]
    L = [ln.replace('inversesqrt(', 'fm3_rsq(') for ln in L]
    used = [i for i in range(6) if any('e%d.' % i in ln for ln in P) or any('e%d.' % i in x for x in po['c'])]
    out = ['// generated by tools/fm3_anim.py from the game\'s %s: not in git' % os.path.basename(path),
           '// samplers: %s' % ', '.join('t%d %s' % kv for kv in sorted(samp.items())),
           '#define FM3_ANIM_USES %s' % ' '.join('e%d' % i for i in used),
           'float fm3_rsq(float x) {', '\treturn x <= 0.0 ? 0.0 : inversesqrt(x);', '}',
           'void fm3_anim_vs(vec3 p, vec3 n, vec2 uv0, vec2 uv1, vec2 uv2, vec3 t, vec3 b, float phase, float fm3_time, vec4 w0, vec4 w1, vec4 w2, vec3 cam, out vec3 pos'
           + ''.join(', out vec4 e%d' % i for i in range(6)) + ') {']
    out += ['\t' + ln for ln in L]
    out.append('\tpos = vec3(%s);' % ', '.join(o['pos']))
    out += ['\te%d = vec4(%s);' % (i, ', '.join(o['e%d' % i])) for i in range(6)]
    out += ['}', 'vec4 fm3_anim_ps(' + ', '.join('vec4 e%d' % i for i in range(6)) + ', vec3 amb, vec3 sund, vec3 dark, vec3 lite, float lm, float fm3_time) {']
    out += ['\t' + ln for ln in P]
    out += ['\treturn vec4(%s);' % ', '.join(po['c']), '}', '']
    return '\n'.join(out), st


# The water (2026-12-13): the sea, lakes and rivers and Fujimi's foam by their own shaders. {prefix: (stride, byte offsets)}
WATER = {'ocean_anim': (32, {'n': 12, 'uv': [16], 'c': 20, 't': 24, 'b': 28}), 'lake_anim': (36, {'n': 12, 'uv': [16, 20], 'c': 24, 't': 28, 'b': 32}),
         'river_anim': (40, {'n': 12, 'c': 16, 'uv': [20, 24], 't': 32, 'b': 36}), 'add_anim_foam': (20, {'uv': [12, 16]})}


def water(shader):
    return next((v for k, v in WATER.items() if shader.lower().startswith(k)), None)


def water_code(path):
    """The Godot code of a water shader: fm3_water_vs and fm3_water_ps (fm3_anim.gd WATER_T). With the game's own fog (its waves go
    by it), lightmap, vertex colour (the shore) and cube."""
    cs = ts.containers(open(path, 'rb').read())
    vs = next(c for c in cs if c['kind'] == 'vs')
    pss = [c for c in cs if c['kind'] == 'ps' and len(c['words']) >= 30]
    ps = next((c for c in pss if 'sunDir' in [k['name'] for k in c['constants']]), pss[0])
    K = {0: (0.0, 0.0, 1.0, 1.0), 1: (1.0,) * 4, 2: (0.0,) * 4, 241: (0.0, 'fogk.x', 'fogk.y', 'fogk.z'), 249: ('fm3_time', 0.0, 0.0, 1.0),
         243: (1.0, 0.0, 0.0, 'cam.x'), 244: (0.0, 1.0, 0.0, 'cam.y'), 245: (0.0, 0.0, 1.0, 'cam.z')}
    for i in range(4):
        K[128 + i] = tuple(float(i == j) for j in range(4))
        K[136 + i] = K[140 + i] = tuple('w%d.%s' % (i, q) for q in 'xyzw') if i < 3 else (0.0, 0.0, 0.0, 1.0)
    for r in range(3, 10):
        K[r] = tuple('v%d.%s' % (r, q) for q in 'xyzw')
    K.update(vs['literals'])
    w_, cfs = parse(vs['words'], full=True)
    src = {'p': ['p.x', 'p.y', 'p.z', 1.0], 'n': ['n.x', 'n.y', 'n.z', 0.0], 't': ['t.x', 't.y', 't.z', 0.0], 'b': ['b.x', 'b.y', 'b.z', 0.0], 'c': ['col.x', 'col.y', 'col.z', 'col.w']}
    num, st = [], []
    for lo, hi in cfs:
        if ((hi >> 12) & 0xF) in CF_EXEC:
            addr, count, seq = lo & 0xFFF, (lo >> 12) & 7, (lo >> 16) & 0xFFF
            for k in range(count):
                w = w_[(addr + k) * 3:(addr + k) * 3 + 3]
                if (seq >> (2 * k)) & 1 and bits(w[0], 0, 5) == 0:
                    num.append(sum(((bits(w[1], 0, 12) >> (3 * c)) & 7) < 4 for c in range(4)))
    dirs = {0: [], 2: ['t', 'b'], 3: ['n', 't', 'b']}[num[1:].count(3)]
    uvs = 0
    for i, q in enumerate(num):
        if i == 0 or q == 4:
            st.append('p' if i == 0 else 'c')
        elif q == 2:
            st.append('uv%d' % uvs)
            uvs += 1
        else:
            st.append(dirs.pop(0))
    fet = [src[s] if s in src else ['%s.x' % s, '%s.y' % s, 0.0, 1.0] for s in st]
    L, o = u2.translate(vs['words'], K, fetches=fet, outputs={'pos': (62, 'xyz'), **{'e%d' % i: (i, 'xyzw') for i in range(9)}})
    Kp = {r: (0.0, 0.0, 1.0, 1.0) for r in range(120, 130)}
    for r in range(0, 10):
        Kp[r] = tuple('k%d.%s' % (r, q) for q in 'xyzw')
    Kp.update({116: ('lmr.x', 'lmr.y', 'lmr.z', 'lmr.w'), 224: ('rgl.x', 'rgl.y', 'rgl.z', 'rgl.w'), 240: (1.0,) * 4, 250: ('sund.x', 'sund.y', 'sund.z', 0.0),
               251: (1.0,) * 4, 249: ('fm3_time', 0.0, 0.0, 1.0), 247: ('dark.x', 'dark.y', 'dark.z', 1.0), 248: ('lite.x', 'lite.y', 'lite.z', 1.0),
               242: ('fogc.x', 'fogc.y', 'fogc.z', 1.0)})
    Kp.update(ps['literals'])
    samp = {k['register']: k['name'] for k in ps['constants'] if k['set'] == 'sampler'}

    def tex(s):
        n = samp.get(s, '').lower()
        if 'shadow' in n:
            return lambda uv: 'vec4(1.0)'
        if 'cube' in n:
            f = lambda uv: 'fm3_cubeat(%s)' % uv
            f.three = True
            return f
        return lambda uv, s=s: 'texture(t%d_tex, %s)' % (s, uv)
    P, po = u2.translate(ps['words'], Kp, inputs={i: ['e%d.%s' % (i, q) for q in 'xyzw'] for i in range(9)}, textures={s: tex(s) for s in range(16)},
                         outputs={'c': (0, 'xyzw')}, cube=True)
    rsq = [[ln.replace('inversesqrt(', 'fm3_rsq(') for ln in X] for X in (L, P)]
    out = ['// generated by tools/fm3_anim.py from the game\'s %s: not in git' % os.path.basename(path),
           '// samplers: %s' % ', '.join('t%d %s' % kv for kv in sorted(samp.items())),
           'float fm3_rsq(float x) {', '\treturn x <= 0.0 ? 0.0 : inversesqrt(x);', '}',
           'void fm3_water_vs(vec3 p, vec3 n, vec2 uv0, vec2 uv1, vec4 col, vec3 t, vec3 b, float fm3_time, vec4 w0, vec4 w1, vec4 w2, vec3 cam, vec3 fogk, out vec3 pos'
           + ''.join(', out vec4 e%d' % i for i in range(9)) + ') {']
    out += ['\t' + ln for ln in rsq[0]]
    out.append('\tpos = vec3(%s);' % ', '.join(o['pos']))
    out += ['\te%d = vec4(%s);' % (i, ', '.join(o['e%d' % i])) for i in range(9)]
    out += ['}', 'vec4 fm3_water_ps(' + ', '.join('vec4 e%d' % i for i in range(9)) + ', vec3 sund, vec3 dark, vec3 lite, vec4 rgl, vec4 lmr, vec3 fogc, float fm3_time) {']
    out += ['\t' + ln for ln in rsq[1]]
    out += ['\treturn vec4(%s);' % ', '.join(po['c']), '}', '']
    return '\n'.join(out), st


class Collector:
    def __init__(self, src, out, bix_png):
        self.src, self.out, self.bix_png = src, out, bix_png
        self.items, self.codes = {}, {}

    def code(self, shader):
        if shader not in self.codes:
            self.codes[shader] = None
            f = next((x for x in glob.glob(os.path.join(self.src, 'shaders', 'track', '*.fxobj'))
                      if os.path.basename(x)[:-6].lower() == shader), None)
            if f:
                try:
                    txt, st = water_code(f) if water(shader) else shader_code(f)
                    d = os.path.join(os.path.dirname(os.path.abspath(self.out)), 'anim')
                    os.makedirs(d, exist_ok=True)
                    with open(os.path.join(d, shader + '.gdshaderinc'), 'w', newline='\n') as h:
                        h.write(txt)
                    self.codes[shader] = st
                except (ValueError, StopIteration, KeyError, IndexError) as e:
                    print('anim: %s not translated: %s' % (shader, e))
        return self.codes[shader]

    def add(self, shader, me, tris, material, tex_ids, places, F):
        """One mesh with its placements (exporter tuples: basis, origin, .., .., mask, .., lod range, data_x); False when its
        shader has no translation (the mesh then goes the usual way)."""
        shader = shader.lower()
        flash = shader.startswith('add_anim_camera_flash')
        if not flash and self.code(shader) is None:
            return False
        raw = np.frombuffer(me['raw'], np.uint8).reshape(-1, me['stride'])
        n, stride = len(raw), me['stride']
        if flash and stride != 16:
            return False

        def uv(o):
            q = raw[:, o:o + 4].copy().view('>u2').reshape(n, 2).astype(np.float64) / 65535.0
            return q * np.array(me.get('uv_tile', (1.0, 1.0))) + np.array(me.get('uv_offset', (0.0, 0.0)))

        def direction(o):
            w = raw[:, o:o + 4].copy().view('>u4').ravel().astype(np.int64)

            def s10(v):
                v = v & 0x3FF
                return np.where(v >= 512, v - 1024, v) / 511.0
            return np.stack([s10(w), s10(w >> 10), s10(w >> 20)], axis=1)
        nuv = {20: 1, 24: 2, 28: 1, 32: 2, 36: 3}.get(stride, 1)  # (28: one UV, tangent, binormal)
        uvs = [uv(12)] if flash else [uv(16 + 4 * i) for i in range(nuv)]
        to = 16 + 4 * nuv
        T = direction(to) if to + 4 <= stride else np.zeros((n, 3))
        B = direction(to + 4) if to + 8 <= stride else np.zeros((n, 3))
        used, inv = np.unique(np.asarray(tris).reshape(-1), return_inverse=True)
        rows = []
        for A, b, lm, _, mask, _, rng, dx in places:
            M = np.asarray(A)  # (the .pvs rotations hold the z mirror: object space is Godot's handedness already)
            near, far = (float(rng[0]), min(float(rng[1]), 1e9)) if rng is not None and not isinstance(rng[0], str) else (0.0, 1e9)
            rows.append([int(mask), float(dx), near, far, round(float(lm), 4)] + [float(v) for v in M.T.ravel()] + [float(v) for v in b])
        key = len(self.items)  # (2026-12-13: not id(me): addresses are used again for the next file's meshes, whose flags replaced each other)
        self.items[key] = {'shader': shader, 'tex': [self.bix_png(t) if t is not None else None for t in tex_ids[:5]],
                           'vs': [[float(v) for v in q] for q in material['vparams']], 'ps': [[float(v) for v in q] for q in material['params']],
                           'two_sided': '_2sd' in shader, 'nv': len(used), 'ni': len(inv), 'inst': rows,
                           'arrays': [me['positions'][used], np.zeros((len(used), 3)) if flash else np.asarray(me['normals'])[used], uvs[0][used],
                                      uvs[min(1, nuv - 1)][used], T[used], B[used]],
                           'index': inv.reshape(-1, 3)[:, ::-1].ravel()}  # (Godot's front faces run the other way round than glTF's)
        return True

    def add_water(self, shader, me, tris, material, texs, col, lm, lm_rect, A, b, mask):
        """One water mesh at one place: texs = its pictures by sampler slot (the cube's six faces in slot 0), lm the lightmap's picture."""
        shader = shader.lower()
        stride, at = water(shader)
        if me['stride'] != stride or self.code(shader) is None:
            return False
        raw = np.frombuffer(me['raw'], np.uint8).reshape(-1, stride)
        n = len(raw)

        def direction(o):
            w = raw[:, o:o + 4].copy().view('>u4').ravel().astype(np.int64)
            return np.stack([np.where((v & 0x3FF) >= 512, (v & 0x3FF) - 1024, v & 0x3FF) / 511.0 for v in (w, w >> 10, w >> 20)], axis=1)

        def uv(o):
            q = raw[:, o:o + 4].copy().view('>u2').reshape(n, 2).astype(np.float64) / 65535.0
            return q * np.array(me.get('uv_tile', (1.0, 1.0))) + np.array(me.get('uv_offset', (0.0, 0.0)))
        z = np.zeros((n, 3))
        uvs = [uv(o) for o in at['uv']]
        used, inv = np.unique(np.asarray(tris).reshape(-1), return_inverse=True)
        M = np.asarray(A)
        arrs = [me['positions'], direction(at['n']) if 'n' in at else z, uvs[0], uvs[-1], direction(at['t']) if 't' in at else z,
                direction(at['b']) if 'b' in at else z, col if col is not None else np.ones((n, 4))]
        self.items[len(self.items)] = {
            'shader': shader, 'water': True, 'tex': list(texs), 'lm': lm, 'lm_rect': [float(v) for v in lm_rect],
            'vs': [[float(v) for v in q] for q in material['vparams']], 'ps': [[float(v) for v in q] for q in material['params']], 'two_sided': True,
            'nv': len(used), 'ni': len(inv), 'inst': [[int(mask), 0.0, 0.0, 1e9, 1.0] + [float(v) for v in M.T.ravel()] + [float(v) for v in b]],
            'arrays': [np.asarray(a)[used] for a in arrs], 'index': inv.reshape(-1, 3)[:, ::-1].ravel()}
        return True

    def write(self):
        base = os.path.splitext(self.out)[0]
        if not self.items:
            for f in (base + '_anim.json', base + '_anim.bin'):
                if os.path.exists(f):
                    os.remove(f)
            return 0
        merged = {}
        for it in self.items.values():
            k = json.dumps([it.get(q) for q in ('shader', 'tex', 'vs', 'ps', 'two_sided', 'inst', 'lm', 'lm_rect')])
            if k in merged:
                o = merged[k]
                o['index'] = np.concatenate([o['index'], it['index'] + o['nv']])
                o['arrays'] = [np.concatenate([a, b]) for a, b in zip(o['arrays'], it['arrays'])]
                o['nv'] += it['nv']
                o['ni'] += it['ni']
            else:
                merged[k] = it
        self.items = merged
        js, at = [], 0
        with open(base + '_anim.bin', 'wb') as h:
            for it in self.items.values():
                arrs, idx = it.pop('arrays'), it.pop('index')
                it['at'] = at
                for a in arrs:
                    h.write(a.astype('<f4').tobytes())
                    at += a.size * 4
                h.write(idx.astype('<u4').tobytes())
                at += idx.size * 4
                js.append(it)
        with open(base + '_anim.json', 'w', newline='\n') as h:
            json.dump(js, h, separators=(',', ':'))
        return sum(len(i['inst']) for i in js)


if __name__ == '__main__':
    print(shader_code(sys.argv[1])[0])
