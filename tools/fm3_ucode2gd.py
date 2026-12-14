"""fm3_ucode2gd.py: translate one of FM3's own shaders (Xenos microcode, shaders\\track\\<NAME>.fxobj) into a Godot shader
function (2026-12-13; made for the flags, whose vertex shader is a page of sines).

Every register component is followed symbolically: a plain number, or the name of a float already computed. Operations on
numbers are done here, so matrices given as identities and unused material switches vanish, and only what the asked
exports need is written out. Straight-line shaders only (no loops, jumps, predicates, relative addressing).

    from fm3_ucode2gd import translate
    body, outs = translate(words, kind='vs', consts={'c128': (1, 0, 0, 0), 'c3': 'vec4 name'}, fetches=[('POS',...), ...],
                           outputs={'p': (62, 'xyz')})
Semantics as tools/fir_vs.py (checked against it: selftest())."""
import math
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fir_xenos import CF_END, CF_EXEC, bits, decode_alu, parse  # noqa: E402

XYZW = 'xyzw'


def fl(v):
    v = float(v)
    if not math.isfinite(v):
        v = math.copysign(3.4e38, v) if not math.isnan(v) else 0.0
    s = repr(round(v, 9)) if abs(v) < 1e6 else '%.9g' % v
    if 'e' in s or '.' in s:
        return s
    return s + '.0'


class Gen:
    def __init__(self):
        self.stmts, self.names, self.cache = [], {}, {}  # (name, expression, names it uses)

    def new(self, expr, uses):
        if expr in self.cache:
            return self.cache[expr]
        n = 't%d' % len(self.stmts)
        self.stmts.append((n, expr, uses))
        self.cache[expr] = n
        return n

    def op(self, fmt, args, fn):
        """fmt with {0}, {1}...: folded when every argument is a number."""
        if all(isinstance(a, float) for a in args):
            try:
                return float(fn(*args))
            except (ValueError, ZeroDivisionError, OverflowError):
                return 0.0
        return self.new(fmt.format(*[fl(a) if isinstance(a, float) else a for a in args]), [a for a in args if isinstance(a, str)])

    def neg(self, a):
        return -a if isinstance(a, float) else self.op('(-{0})', [a], lambda x: -x)

    def add(self, a, b):
        if a == 0.0 and isinstance(a, float):
            return b
        if b == 0.0 and isinstance(b, float):
            return a
        return self.op('({0} + {1})', [a, b], lambda x, y: x + y)

    def sub(self, a, b):
        return self.add(a, self.neg(b)) if isinstance(b, float) or isinstance(a, float) and a == 0.0 else self.op('({0} - {1})', [a, b], lambda x, y: x - y)

    def mul(self, a, b):
        for x, y in ((a, b), (b, a)):
            if isinstance(x, float):
                if x == 0.0:
                    return 0.0
                if x == 1.0:
                    return y
                if x == -1.0:
                    return self.neg(y)
        return self.op('({0} * {1})', [a, b], lambda x, y: x * y)

    def mx(self, a, b):
        return a if a == b and type(a) is type(b) else self.op('max({0}, {1})', [a, b], max)

    def mn(self, a, b):
        return a if a == b and type(a) is type(b) else self.op('min({0}, {1})', [a, b], min)

    def sel(self, cmp_, c, a, b):
        f = {'==': lambda x: x == 0.0, '>': lambda x: x > 0.0, '>=': lambda x: x >= 0.0, '!=': lambda x: x != 0.0}[cmp_]
        if isinstance(c, float):
            return a if f(c) else b
        if type(a) is type(b) and a == b:
            return a
        return self.op('(%s %s 0.0 ? %s : %s)' % ('{0}', cmp_, '{1}', '{2}'), [c, a, b], lambda x, y, z: y if f(x) else z)

    def sat(self, a):
        return self.op('clamp({0}, 0.0, 1.0)', [a], lambda x: min(1.0, max(0.0, x)))


def translate(words, consts, fetches=None, inputs=None, textures=None, outputs=None, cube=False):
    """(list of GLSL lines, {name: [component expressions]}).

    consts: register number -> 4 values, each a number or an expression; fetches (vertex): one list of 4 expressions per
    vfetch, in the code's order; inputs (pixel): register -> 4 expressions; textures (pixel): slot -> function(u, v) giving
    a vec4 expression; outputs: name -> (export register, 'xyz')."""
    g = Gen()
    w_, cfs = parse(words, full=True)
    regs = {r: [float(x) if not isinstance(x, str) else x for x in v] for r, v in (inputs or {}).items()}
    exports, nfetch, ps = {}, 0, 0.0

    def reg(r):
        return regs.setdefault(r, [0.0] * 4)

    def con(r):
        return [x if isinstance(x, str) else float(x) for x in consts.get(r, (0.0,) * 4)]

    def read(s):
        if s['const'] and s['rel']:
            raise ValueError('relative constant')
        v = con(s['reg']) if s['const'] else reg(s['reg'])
        v = [v[s['swz'][c]] for c in range(4)]
        if s['abs']:
            v = [g.op('abs({0})', [x], abs) for x in v]
        return [g.neg(x) for x in v] if s['neg'] else v
    for lo, hi in cfs:
        op = (hi >> 12) & 0xF
        if op not in CF_EXEC:
            if op in (7, 8, 9, 10, 11):
                raise ValueError('control flow')
            continue
        addr, count, seq = lo & 0xFFF, (lo >> 12) & 7, (lo >> 16) & 0xFFF
        for k in range(count):
            w = w_[(addr + k) * 3:(addr + k) * 3 + 3]
            if (seq >> (2 * k)) & 1:
                opc, dest, dswz = bits(w[0], 0, 5), bits(w[0], 12, 6), bits(w[1], 0, 12)
                if opc == 0:
                    src, nfetch = fetches[nfetch], nfetch + 1
                elif opc == 1:
                    r, swz = reg(bits(w[0], 5, 6)), bits(w[0], 26, 6)
                    u, v = (r[(swz >> (2 * j)) & 3] for j in range(2))
                    slot = bits(w[0], 20, 5)
                    flat = textures[slot](None) if getattr(textures[slot], 'flat', False) else None
                    if flat is not None:  # (a texture of one colour: numbers, so that all can fold)
                        old = reg(dest)[:]
                        for c in range(4):
                            q = (dswz >> (3 * c)) & 7
                            old[c] = old[c] if q == 7 else 0.0 if q in (4, 6) else 1.0 if q == 5 else float(flat[q])
                        regs[dest] = old
                        continue
                    uv_ = (u, v, r[(swz >> 4) & 3]) if getattr(textures[slot], 'three', False) else (u, v)  # (a cube: the face too)
                    t = g.new(textures[slot]('vec%d(%s)' % (len(uv_), ', '.join(fl(x) if isinstance(x, float) else x for x in uv_))),
                              [x for x in uv_ if isinstance(x, str)])
                    g.names[t] = 'vec4'
                    src = [g.new('%s.%s' % (t, XYZW[c]), [t]) for c in range(4)]
                else:
                    continue
                old = reg(dest)[:]
                for c in range(4):
                    s = (dswz >> (3 * c)) & 7
                    old[c] = old[c] if s == 7 else 0.0 if s in (4, 6) else 1.0 if s == 5 else src[s] if isinstance(src[s], str) else float(src[s])
                regs[dest] = old
                continue
            a = decode_alu(w)
            if a['pred'] or (a['sdest_rel'] and a['smask'] and not a['export']):
                raise ValueError('predicate %d pred %s rel %s smask %x' % (addr + k, a['pred'], a['sdest_rel'], a['smask']))
            vop, sop = a['vop'], a['sop']
            A, B, C = (read(a['src'][j]) for j in range(3))
            res = [0.0] * 4
            if vop <= 14:
                for c in range(4):
                    x, y, z = A[c], B[c], C[c]
                    res[c] = (g.add(x, y) if vop == 0 else g.mul(x, y) if vop == 1 else g.mx(x, y) if vop == 2 else g.mn(x, y) if vop == 3
                              else g.sel('==', g.sub(x, y), 1.0, 0.0) if vop == 4 else g.sel('>', g.sub(x, y), 1.0, 0.0) if vop == 5
                              else g.sel('>=', g.sub(x, y), 1.0, 0.0) if vop == 6 else g.sel('!=', g.sub(x, y), 1.0, 0.0) if vop == 7
                              else g.op('fract({0})', [x], lambda p: p - math.floor(p)) if vop == 8
                              else g.op('trunc({0})', [x], math.trunc) if vop == 9 else g.op('floor({0})', [x], math.floor) if vop == 10
                              else g.add(g.mul(x, y), z) if vop == 11
                              else g.sel({12: '==', 13: '>=', 14: '>'}[vop], x, y, z))
            elif vop in (15, 16, 17):
                r = 0.0
                for c in range({15: 4, 16: 3, 17: 2}[vop]):
                    r = g.add(r, g.mul(A[c], B[c]))
                res = [g.add(r, C[2]) if vop == 17 else r] * 4
            elif vop == 18 and cube:
                # (cube: src0 = r.zzxy, src1 = r.yxzz; the caller's fm3_cubeop(direction) = tc, sc, 2 x the major axis, the face)
                d_ = (A[2], A[3], A[0])
                t = g.new('fm3_cubeop(vec3(%s))' % ', '.join(fl(x) if isinstance(x, float) else x for x in d_), [x for x in d_ if isinstance(x, str)])
                g.names[t] = 'vec4'
                res = [g.new('%s.%s' % (t, XYZW[c]), [t]) for c in range(4)]
            elif vop == 18:
                res = [0.5] * 4  # (cube: the face coordinates of an environment map the caller answers with a flat colour)
            elif a['vmask']:
                raise ValueError('vector op %d' % vop)
            S = read(a['src'][2])
            sA, sB = S[3], S[0]
            if sop == 50:
                sres = ps
            elif sop in (0, 1):
                sres = g.add(sA, sB if sop == 0 else ps)
            elif sop in (2, 3, 4):
                sres = g.mul(sA, sB if sop == 2 else ps)
            elif sop in (5, 6):
                sres = (g.mx if sop == 5 else g.mn)(sA, sB)
            elif sop in (7, 8, 9, 10):
                sres = g.sel({7: '==', 8: '>', 9: '>=', 10: '!='}[sop], sA, 1.0, 0.0)
            elif sop in (11, 12, 13):
                sres = g.op({11: 'fract({0})', 12: 'trunc({0})', 13: 'floor({0})'}[sop], [sA],
                            {11: lambda p: p - math.floor(p), 12: math.trunc, 13: math.floor}[sop])
            elif sop in (14, 15, 16, 17, 18, 19, 20, 21, 22, 40, 48, 49):
                fmt = {14: 'exp2({0})', 15: 'log2(max({0}, 1e-20))', 16: 'log2(max({0}, 1e-20))', 40: 'sqrt({0})', 48: 'sin({0})', 49: 'cos({0})'}.get(
                    sop, '(1.0 / {0})' if sop <= 19 else 'inversesqrt({0})')
                fn = {14: lambda p: 2.0 ** p, 15: math.log2, 16: math.log2, 40: math.sqrt, 48: math.sin, 49: math.cos}.get(
                    sop, (lambda p: 1.0 / p) if sop <= 19 else (lambda p: p ** -0.5))
                sres = g.op(fmt, [sA], fn)
            elif sop in (25, 26):
                sres = g.sub(sA, sB if sop == 25 else ps)
            elif 42 <= sop <= 47:
                rs, rr = a['s3_swz'], a['s3_reg']
                temp = (sop & 1) | (int(a['s3_temp']) << 1) | (rs & 0x3C)
                ca, tb = con(rr)[((rs >> 6) + 3) & 3], reg(temp & 63)[rs & 3]
                if a['src'][2]['neg']:
                    ca, tb = g.neg(ca), g.neg(tb)
                sres = g.mul(ca, tb) if sop <= 43 else g.add(ca, tb) if sop <= 45 else g.sub(ca, tb)
            else:
                raise ValueError('scalar op %d' % sop)
            if bits(w[0], 24, 1):
                res = [g.sat(x) for x in res]
            if bits(w[0], 25, 1):
                sres = g.sat(sres)
            ps = sres
            if a['export']:
                d = exports.setdefault(a['vdest'], [0.0] * 4)
                for c in range(4):
                    if (a['smask'] >> c) & 1:
                        d[c] = sres
                    if (a['vmask'] >> c) & 1:
                        d[c] = res[c] if not ((a['smask'] >> c) & 1) else 1.0  # (both: the constant 1)
                continue
            if a['vmask']:
                r = reg(a['vdest'])[:]
                for c in range(4):
                    if (a['vmask'] >> c) & 1:
                        r[c] = res[c]
                regs[a['vdest']] = r
            if a['smask']:
                r = reg(a['sdest'])[:]
                for c in range(4):
                    if (a['smask'] >> c) & 1:
                        r[c] = sres
                regs[a['sdest']] = r
        if op in CF_END:
            break
    outs = {n: [exports.get(r, [0.0] * 4)[XYZW.index(c)] for c in comps] for n, (r, comps) in (outputs or {}).items()}
    need, by = set(), {n: (e, u) for n, e, u in g.stmts}
    stack = [x for v in outs.values() for x in v if isinstance(x, str)]
    while stack:
        x = stack.pop()
        if x in need or x not in by:
            continue
        need.add(x)
        stack += by[x][1]
    lines = ['%s %s = %s;' % (g.names.get(n, 'float'), n, e) for n, e, _ in g.stmts if n in need]
    return lines, {n: [fl(x) if isinstance(x, float) else x for x in v] for n, v in outs.items()}


def evaluate(lines, outs, env):
    """The translated lines run in Python (a check), env: the input names' values."""
    import re
    ns = {'sin': math.sin, 'cos': math.cos, 'sqrt': math.sqrt, 'inversesqrt': lambda p: p ** -0.5, 'abs': abs, 'max': max, 'min': min,
          'fract': lambda p: p - math.floor(p), 'floor': math.floor, 'trunc': math.trunc, 'clamp': lambda x, a, b: min(b, max(a, x)), **env}
    for ln in lines:
        n, e = ln.rstrip(';').split(' = ', 1)
        e = re.sub(r'\((\S+) (==|>=|>|!=) 0\.0 \? (\S+) : (\S+)\)', r'(\3 if \1 \2 0.0 else \4)', e)
        ns[n.split()[1]] = eval(e, ns)
    return {k: [eval(x, ns) for x in v] for k, v in outs.items()}
