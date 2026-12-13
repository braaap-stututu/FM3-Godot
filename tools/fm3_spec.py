"""fm3_spec.py: the sun highlight of FM3's track shaders, measured from their own code (2026-12-13).

The main view's pixel shaders (the variant with TimeGain) of the *_spec_* family end in
  colour = texture x light + saturate(n.h)^P x A x gate(lightmap) x shadow
with A and P linear in the base texture (its alpha, or its red) and in the material's parameters. Instead of reading 60 shaders by
hand: the shader is run in numbers (fm3_ucode2gd with flat textures) with the light's colours at 0, the normal, view and sun
set for a known n.h, at a few texture values; what is left is the highlight.

    highlight(fxobj path, params) -> (a0, a1, a2, p0, p1) : A = a0 + a1 t.a + a2 t.r, P = p0 + p1 t.a, or None (no highlight, or
                                     one that needs more than the base texture)
"""
import math
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fm3_trackshader as ts  # noqa: E402
import fm3_ucode2gd as u2  # noqa: E402

_PS = {}
_FIT = {}


def main_ps(path):
    if path not in _PS:
        _PS[path] = None
        try:
            for c in ts.containers(open(path, 'rb').read()):
                names = [k['name'] for k in c['constants']]
                if c['kind'] == 'ps' and 'TimeGain' in names and 'sunDir' in names:
                    _PS[path] = c
                    break
        except OSError:
            pass
    return _PS[path]


def value(c, params, t, other, nh):
    """The highlight's red for the base texture t (4), every other colour texture `other`, at n.h."""
    K = {r: (0.0, 0.0, 1.0, 1.0) for r in range(110, 130)}
    for i in range(12):
        K[i] = tuple(params[i]) if i < len(params) else (0.0,) * 4
    K.update({247: (0.0,) * 4, 248: (0.0,) * 4, 221: (0.0,) * 4, 240: (1.0,) * 4, 242: (0.0,) * 4, 249: (0.0, 0.0, 0.0, 1.0),
              250: (0.0, 0.0, 1.0, 0.0), 251: (1.0,) * 4, 223: (0.0,) * 4, 224: (60.0, 10.0, 0.4, 0.65), 148: (0.0,) * 4})
    K[251] = (0.0, 0.0, 0.0, 1.0) if any(k['name'] == 'ambColor' for k in c['constants']) else K[251]
    K.update(c['literals'])
    names = {k['register']: k['name'].lower() for k in c['constants'] if k['set'] == 'sampler'}

    def tex(s):
        n = names.get(s, '')
        v = (1.0,) * 4 if 'shadow' in n or 'light_map' in n or 'lightmap' in n else tuple(t) if s == base else (0.0,) * 4 if 'cube' in n or 'env' in n else (other,) * 4

        def f(_):
            return v
        f.flat = True
        return f
    base = next((r for r, n in sorted(names.items()) if 'diffuse' in n), 0)
    a = math.acos(nh)
    inp = {0: [math.sin(a), 0.0, math.cos(a), 1.0], 1: [0.0, 0.0, 1.0, 1.0], 2: [0.0] * 4}
    for i in range(3, 8):
        inp[i] = [0.5, 0.5, 0.5, 0.5]
    _, o = u2.translate(c['words'], K, inputs=inp, textures={s: tex(s) for s in range(16)}, outputs={'c': (0, 'x')})
    return float(o['c'][0])


def highlight(path, params):
    key = (path, tuple(tuple(q) for q in params))
    if key in _FIT:
        return _FIT[key]
    _FIT[key] = None
    c = main_ps(path)
    if c is None:
        return None
    try:
        def A(r, a, other=0.5):
            return value(c, params, (r, r, r, a), other, 1.0)
        a00, a01, a10, a11, half = A(0, 0), A(0, 1), A(1, 0), A(1, 1), A(0.5, 0.5)
        a0, a1, a2 = a00, a01 - a00, a10 - a00
        if max(a00, a01, a10, a11) < 1e-3:
            return None
        if abs(a0 + a1 + a2 - a11) > 0.02 * max(1.0, a11) or abs(a0 + 0.5 * a1 + 0.5 * a2 - half) > 0.02 * max(1.0, a11):
            return None  # (not linear)
        if abs(A(1, 1, 0.0) - a11) > 1e-3 or abs(A(1, 1, 1.0) - a11) > 1e-3:
            return None  # (needs another texture)

        def P(a):
            r = 1.0
            top, at = value(c, params, (r, r, r, a), 0.5, 1.0), value(c, params, (r, r, r, a), 0.5, 0.98)
            return math.log(at / top) / math.log(0.98) if top > 1e-4 and at > 1e-12 else None
        p0, p1 = P(0.0), P(1.0)
        if p0 is None and p1 is None:
            return None
        p0, p1 = p0 if p0 is not None else p1, p1 if p1 is not None else p0
        _FIT[key] = tuple(round(v, 4) for v in (a0, a1, a2, p0, p1 - p0))
    except (ValueError, KeyError, IndexError, OverflowError):
        return None
    return _FIT[key]


_FIT2 = {}


def _probe(c, params, tx, vc, nh, uvlog=None, road=(0.0,) * 4):
    """The highlight's red with a colour per texture slot (tx: slot -> 4 values, the rest 1) and vertex values vc."""
    K = {r: (0.0, 0.0, 1.0, 1.0) for r in range(110, 130)}
    for i in range(12):
        K[i] = tuple(params[i]) if i < len(params) else (0.0,) * 4
    K.update({247: (0.0,) * 4, 248: (0.0,) * 4, 221: (0.0,) * 4, 240: (1.0,) * 4, 242: (0.0,) * 4, 249: (0.0, 0.0, 0.0, 1.0),
              250: (0.0, 0.0, 1.0, 0.0), 251: (1.0,) * 4, 223: road, 224: (60.0, 10.0, 0.4, 0.65), 148: (0.0,) * 4})
    if any(k['name'] == 'ambColor' for k in c['constants']):
        K[251] = (0.0, 0.0, 0.0, 1.0)
    K.update(c['literals'])

    def tex(s):
        def f(uv):
            if uvlog is not None and s not in uvlog:
                uvlog[s] = uv
            return tx.get(s, (1.0,) * 4)
        f.flat = uvlog is None
        return f
    a = math.acos(nh)
    inp = {0: [math.sin(a), 0.0, math.cos(a), 1.0], 1: [0.0, 0.0, 1.0, 1.0], 2: [0.0] * 4}
    for i in range(3, 8):
        inp[i] = [i + 0.13, i + 0.29, i + 0.41, i + 0.67] if uvlog is not None else list(vc)
    _, o = u2.translate(c['words'], K, inputs=inp, textures={s: tex(s) for s in range(16)}, outputs={'c': (0, 'x')})
    return float(o['c'][0]) if uvlog is None else 0.0


def highlight2(path, params):
    """The highlights of more than the base texture (2026-12-13), as {'k', 'p', 'p1', 'kind'} or None:
    kind 'mix': strength k x (the layers' alphas, mixed as their colours are): the blended verges and terrain;
    kind 'tex': strength k0 + k x the red of the texture in material slot 'slot', power p + p1 x that red, read at the base
    texture's own coordinates x 'scale'."""
    key = (path, tuple(tuple(q) for q in params))
    if key not in _FIT2:
        try:
            _FIT2[key] = _highlight2(path, params)
        except (ValueError, KeyError, IndexError, OverflowError, ZeroDivisionError):
            _FIT2[key] = None
    return _FIT2[key]


# The shaders whose highlight takes the track's road settings (RoadSpecularParams) too (2026-12-13, probed): kind, the number the
# renderer reads the strength's texture by, the channel of the skid map
ROAD_KINDS = {
    'rdline_blnd_diff_opac_2': ('line', 0, 0), 'rdline_blnd_diff_spec_opac_3': ('line', 1, 0), 'rdline_blnd_spec_opac_3': ('line', 2, 0),
    'rdline_blnd_spec_opac_alph_3': ('line', 0, 1), 'shldr_blnd_skid_spec_4': ('skid', 0, 0),
    'rdedg_blnd_diff_spec_low_3': ('edgelow', 0, 0), 'rdedg_blnd_diff_spec_low_4': ('edgelow', 0, 0), 'rdedg_blnd_diff_spec_decal_low_6': ('edgelow', 0, 0),
    'rdedg_blnd_diff_spec_high_4': ('edgehigh', 0, 0), 'rdedg_blnd_diff_spec_decal_high_6': ('edgehigh', 0, 0),
    'rdedg_ovly_blnd_diff_spec_3': ('noskid', 0, 0), 'shldr_diff_spec_ovly_vendor_2': ('noskid', 0, 0), 'road_diff_spec_ovly_blur_detailscale_2': ('noskid', 0, 0)}


def highlight_road(path, params):
    """{'kind', 'k', 'p', 'p1', 'src', 'ch', ['slot']} of a shader in ROAD_KINDS (world_view.gd _highlight2), or None.
    line: strength k s + skid (skid = the road's, lerp(RoadSkid2, RoadSkid, the map) in 0..1), power p; skid: the same with s the
    layers' alphas mixed and the power p + p1 x the strength; edgelow / edgehigh: the road's highlight on one layer (its amount by the
    layer's alpha, + RoadSkid), k x the alpha at power p on the other, mixed as the layers are; noskid: the road's without skid."""
    key = ('road', path, tuple(tuple(q) for q in params))
    if key in _FIT2:
        return _FIT2[key]
    _FIT2[key] = None
    kind = ROAD_KINDS.get(os.path.basename(path)[:-6].lower())
    c = main_ps(path) if kind else None
    if c is None:
        return None
    half = (0.5,) * 4
    every = [k['register'] for k in c['constants'] if k['set'] == 'sampler' and 'shadow' not in k['name'].lower() and 'light' not in k['name'].lower()]

    def at(v, nh=1.0, road=(0.0,) * 4):
        return _probe(c, params, {r: (v,) * 4 for r in every}, half, nh, None, road)

    def power(v, road=(0.0,) * 4):
        a = at(v, 1.0, road)
        return math.log(at(v, 0.98, road) / a) / math.log(0.98) if a > 1e-5 else None
    out = {'kind': kind[0], 'k': 0.0, 'p': 10.0, 'p1': 0.0, 'src': kind[1], 'ch': kind[2]}
    try:
        if kind[0] in ('line', 'skid'):
            sk = (0.0, 0.0, 1.0, 1.0)
            out['k'] = round(at(1.0), 4)
            out['p'] = round(power(0.0, sk), 2)  # (strength 1: the skid alone)
            if kind[0] == 'skid':
                p0 = power(1.0)
                out['p1'] = round((out['p'] - p0) / (1.0 - out['k']), 2) if p0 else 0.0
                out['p'] = round(out['p'] - out['p1'], 2)
            if kind[1] == 2:
                out['slot'] = 2
        elif kind[0] != 'noskid':
            # (the mask at 1 / 0 leaves the shoulder alone: its strength at alpha 1, its power)
            m = next(k['register'] for k in c['constants'] if k['set'] == 'sampler' and 'value' in k['name'].lower())
            dec = [k['register'] for k in c['constants'] if k['set'] == 'sampler' and 'decal' in k['name'].lower()]
            tx = {r: (1.0,) * 4 for r in every}
            tx[m] = (1.0 if kind[0] == 'edgelow' else 0.0,) * 4
            tx.update({r: (0.0,) * 4 for r in dec})
            a, b = _probe(c, params, tx, half, 1.0), _probe(c, params, tx, half, 0.98)
            out['k'] = round(a, 4)
            out['p'] = round(math.log(b / a) / math.log(0.98), 2) if a > 1e-5 else 10.0
        _FIT2[key] = out
    except (ValueError, KeyError, IndexError, OverflowError, ZeroDivisionError, StopIteration, TypeError):
        pass
    return _FIT2[key]


def _highlight2(path, params):
    c = main_ps(path)
    if c is None:
        return None
    sm = {k['register']: k['name'].lower() for k in c['constants'] if k['set'] == 'sampler'}
    sm = {r: n for r, n in sm.items() if 'shadow' not in n and 'light' not in n}
    half = (0.5,) * 4

    def at(v, nh=1.0, vc=half):
        return _probe(c, params, {r: v.get(r, (0.4,) * 4) for r in sm}, vc, nh)
    base = at({})
    sens = {}
    for r in sm:
        for ch in range(4):
            d = (at({r: tuple(0.9 if i == ch else 0.4 for i in range(4))}) - base) / 0.5
            if abs(d) > 1e-3:
                sens[(r, ch)] = d
    k = sum(sens.values())
    k0 = base - 0.4 * k  # (a part of the strength whatever the textures say: the palette props)
    if not sens or k < 0.02 or k0 < -0.02 * k or abs(at({}, vc=(1.0,) * 4) - base) > 0.02 * k:
        return None

    def power(v):
        one = {r: (v,) * 4 for r in sm}
        return math.log(at(one, 0.98) / at(one)) / math.log(0.98)
    p = [power(v) for v in (0.25, 0.5, 1.0)]
    if len(sens) == 1 and 'spec' in sm[next(iter(sens))[0]]:
        (r, ch), = sens
        base_r = next((q for q, n in sorted(sm.items()) if 'diffuse' in n), None)
        if ch != 0 or base_r is None or max(p) > 400:
            return None
        log = {}
        _probe(c, params, {}, half, 1.0, log)
        uv = {q: [float(x) for x in re.findall(r'-?[0-9.]+(?:e-?[0-9]+)?', log[q][5:] if log[q].startswith('vec2(') else log[q])] for q in (r, base_r)}
        u, b = uv[r], uv[base_r]
        # (the same interpolator: its two values' ratio 0.13 : 0.29 above a whole number, so the scales are round)
        sc = [u[0] / b[0], u[1] / b[1]]
        p1 = (p[2] - p[0]) / 0.75
        return {'kind': 'tex', 'slot': r, 'k': round(k, 4), 'k0': round(max(k0, 0.0), 4), 'p': round(p[0] - 0.25 * p1, 2), 'p1': round(p1, 2), 'scale': [round(v, 5) for v in sc]}
    if k0 <= 0.02 * k and all(ch == 3 and ('blend_a' in sm[r] or 'blend_b' in sm[r] or 'blend_c' in sm[r] or 'diffuse_' in sm[r]) and d > 0 for (r, ch), d in sens.items()):
        return {'kind': 'mix', 'k': round(k, 4), 'p': round(p[1], 2), 'p1': 0.0}
    return None


if __name__ == '__main__':
    import collections
    import glob
    import fm3_track
    n = collections.defaultdict(collections.Counter)
    root = sys.argv[1]
    for f in glob.glob(os.path.join(root, '*.rmb.bin')):
        d = open(f, 'rb').read()
        m = fm3_track.parse(d)
        sh = [x.decode() for x in re.findall(rb'shaders\\track\\([A-Za-z0-9_]+)', d)]
        for q in m.get('materials') or []:
            s = sh[q['shader']]
            p = [x for x in glob.glob(os.path.join(root, 'shaders', 'track', '*.fxobj')) if os.path.basename(x)[:-6].lower() == s]
            n[s][highlight(p[0], q['params']) if p else 'no file'] += 1
    for s, c in sorted(n.items(), key=lambda kv: -sum(kv[1].values())):
        print(sum(c.values()), s, c.most_common(3))
