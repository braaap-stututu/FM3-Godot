"""fm3_fxobj.py: the constant tables inside FM3's shader effect files (Media\\Shaders\\Cars\\shaders_v11.fxobj), with
their parameters' defaults (PLAN-CARS.md phase 0: the window glass and paint parameters no car overrides in its
shadersettings.xml come from here).

Each shader in the effect carries a D3DX constant table (big-endian; no 'CTAB' tag in FM3's file): a 28-byte header
(u32 Size = 0x1C, Creator offset, Version (0xFFFF03xx pixel / 0xFFFE03xx vertex), Constants, ConstantInfo offset,
Flags, Target offset), then per constant 20 bytes: Name offset, u16 RegisterSet, u16 RegisterIndex, u16 RegisterCount,
u16 reserved, TypeInfo offset, DefaultValue offset (all offsets from the header). TypeInfo: u16 Class, Type, Rows,
Columns, Elements, StructMembers, u32 members offset. Defaults: Rows x 4 floats (each row padded to a vec4).

    python tools/fm3_fxobj.py <shaders_v11.fxobj> [name ...]   (every table's parameters, or the named ones' defaults)
"""
import struct
import sys

SETS = {0: 'bool', 1: 'int', 2: 'float', 3: 'sampler'}


def _cstr(d, o):
    e = d.find(b'\0', o)
    return d[o:e].decode('ascii', 'replace') if 0 <= o < len(d) and e > o else None


def tables(d):
    """Every constant table: [{'at', 'kind' ('ps'/'vs'), 'constants': [{name, set, register, count, class, type,
    rows, columns, elements, default (floats or None)}]}]."""
    out = []
    o = 0
    while True:
        o = d.find(b'\x00\x00\x00\x1c', o)
        if o < 0 or o + 28 > len(d):
            break
        size, creator, version, n, info, flags, target = struct.unpack_from('>7I', d, o)
        base = o
        o += 4
        if version >> 16 not in (0xFFFF, 0xFFFE) or not (0 < n < 512) or info >= 0x10000:
            continue
        consts = []
        ok = True
        for k in range(n):
            p = base + info + 20 * k
            if p + 20 > len(d):
                ok = False
                break
            name_o, rset, reg, cnt, _res, ti, dv = struct.unpack_from('>I4H2I', d, p)
            name = _cstr(d, base + name_o)
            if not name or not name.replace('_', 'a').replace('[', 'a').replace(']', 'a').isalnum() or ti == 0:
                ok = False
                break
            cls, typ, rows, cols, elems, members = struct.unpack_from('>6H', d, base + ti)
            default = None
            if dv:
                nf = 4 * max(rows, 1) * max(elems, 1)
                default = list(struct.unpack_from(f'>{nf}f', d, base + dv))
            consts.append({'name': name, 'set': SETS.get(rset, rset), 'register': reg, 'count': cnt, 'class': cls,
                           'type': typ, 'rows': rows, 'columns': cols, 'elements': elems, 'default': default})
        if ok and consts:
            out.append({'at': base, 'kind': 'ps' if version >> 16 == 0xFFFF else 'vs', 'constants': consts})
    return out


def _table_at(d, base):
    """One constant table at 'base' (the header's offset), in tables()'s form, or None."""
    if base + 28 > len(d):
        return None
    size, creator, version, n, info, flags, target = struct.unpack_from('>7I', d, base)
    if version >> 16 not in (0xFFFF, 0xFFFE) or not (0 < n < 512):
        return None
    consts = []
    for k in range(n):
        p = base + info + 20 * k
        if p + 20 > len(d):
            return None
        name_o, rset, reg, cnt, _res, ti, dv = struct.unpack_from('>I4H2I', d, p)
        name = _cstr(d, base + name_o)
        if not name or ti == 0 or base + ti + 12 > len(d):
            return None
        cls, typ, rows, cols, elems, members = struct.unpack_from('>6H', d, base + ti)
        default = None
        if dv and base + dv + 16 * max(rows, 1) * max(elems, 1) <= len(d):
            default = list(struct.unpack_from(f'>{4 * max(rows, 1) * max(elems, 1)}f', d, base + dv))
        consts.append({'name': name, 'set': SETS.get(rset, rset), 'register': reg, 'count': cnt, 'class': cls,
                       'type': typ, 'rows': rows, 'columns': cols, 'elements': elems, 'default': default})
    return {'at': base, 'kind': 'ps' if version >> 16 == 0xFFFF else 'vs', 'constants': consts}


def techniques(d):
    """An effect's techniques -> the constant tables of their passes' pixel shaders (2026-12-18; the layout as
    ForzaStudio EVO's ShaderTextures.cs reads it: a marker word 0xA3D70141 in the first 16 KB, names counted from
    marker + 0x0C, pass blocks from marker + 0x1C; shader blobs start with 0x102A1101 (vertex) / 0x102A1100 (pixel),
    their constant table at blob + u32(blob + 0x10) + 4; a technique record is 5 dwords (name ref, pass count, -, -,
    first pass ref), a pass record 5 dwords (name ref, 0, pass block ref, -, -); a pass block ends with FFFFFFFF, the
    vertex shader ref, the pixel shader ref (each pointing into its blob's first 16 bytes)).
    Returns {technique: [pixel table, ...]} (tables as tables() gives them)."""
    U = lambda o: struct.unpack_from('>I', d, o)[0]  # noqa: E731
    marker = next((o for o in range(0x10, min(0x4000, len(d) - 4), 4) if U(o) == 0xA3D70141), -1)
    if marker < 0:
        return {}
    name_base, block_base = marker + 0x0C, marker + 0x1C
    vs, ps, ps_tab = [], [], []
    for o in range(0, len(d) - 0x28, 4):
        m = U(o)
        if m not in (0x102A1101, 0x102A1100):
            continue
        t = o + U(o + 0x10) + 4
        if t < 0 or t + 20 > len(d) or (U(t + 8) >> 16) < 0xFFFE:
            continue
        if m == 0x102A1101:
            vs.append(o)
        else:
            ps.append(o)
            ps_tab.append(t)

    def name(ref):
        p = ref + name_base
        if p <= 0 or p >= len(d) or d[p - 1] != 0:
            return None
        e = p
        while e < len(d) and d[e] != 0:
            if d[e] < 0x21 or d[e] > 0x7E or e - p > 64:
                return None
            e += 1
        return d[p:e].decode('ascii') if e > p else None

    def find(starts, addr):
        for i, s_ in enumerate(starts):
            if s_ <= addr < s_ + 16:
                return i
        return -1

    def pass_ps(block):
        b = block + block_base
        if block == 0 or b < 0 or b + 0x100 > len(d):
            return -2
        for o in range(b, b + 0x100, 4):
            if U(o) != 0xFFFFFFFF:
                continue
            v = find(vs, U(o + 4) + block_base)
            px = find(ps, U(o + 8) + block_base)
            if v < 0 and px < 0:
                continue
            return px
        return -2

    stop = vs[0] if vs else len(d)
    out = {}
    o = marker
    while o + 20 <= stop:
        nm = name(U(o))
        if nm is None:
            o += 4
            continue
        passes = U(o + 4)
        first = U(o + 16) + name_base
        if not (1 <= passes <= 8) or first < marker or first + 20 * passes > stop:
            o += 4
            continue
        tabs, ok = [], True
        for k in range(passes):
            r = first + 20 * k
            px = pass_ps(U(r + 8)) if name(U(r)) is not None and U(r + 4) == 0 else -2
            if px == -2:
                ok = False
                break
            if px >= 0:
                t = _table_at(d, ps_tab[px])
                if t:
                    tabs.append(t)
        if ok:
            out.setdefault(nm, tabs)
            o += 20
        else:
            o += 4
    return out


def main():
    d = open(sys.argv[1], 'rb').read()
    want = sys.argv[2:]
    ts = tables(d)
    print(f'{len(ts)} constant tables ({sum(t["kind"] == "ps" for t in ts)} pixel, {sum(t["kind"] == "vs" for t in ts)} vertex)')
    seen = {}
    for t in ts:
        for c in t['constants']:
            if want and c['name'] not in want:
                continue
            val = None if c['default'] is None else tuple(round(x, 4) for x in c['default'][:max(c['columns'], 1)])
            seen.setdefault((c['name'], val), []).append((t['at'], c['set'], c['register']))
    for (name, val), where in sorted(seen.items(), key=lambda kv: kv[0][0]):
        print(f'{name:28s} default {val}  in {len(where)} tables (first at {where[0][0]:#x}, {where[0][1]} c{where[0][2]})')


if __name__ == '__main__':
    raise SystemExit(main())
