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


if __name__ == '__main__':
    import collections
    import glob
    import re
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
