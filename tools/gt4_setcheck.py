"""Check the course's texture-set rule (gt4_mdls.draws) against the running game.

Input: a GT4_VU1_RECORD file (gt4pc's src/hal/vu1.cpp: per recorded VU1 program u32 pc, u32 size of the VU
state, the state, 16 KB of VU1 data memory) made with GT4_NATIVE=0, and an EE RAM dump of the same race
(GT4_SHOT_RAM). The VU state's u32 232 is TOP. At TOP: positions (00..), GIF tag (C0), then at D9 a GIF tag
(A+D) and the GS registers the program sends first; TEX0_1 (register 06) among them is the texture of this
unit. The unit is found by its first three positions (raw words as the VIF wrote them), its shape and unit
texture number give the predicted Tex1 entry, whose TEX0 (relative to the set's first block) must agree with
the recorded TEX0 in every field but the addresses, and the address offset must be one constant per set.
Usage: python gt4_setcheck.py <vu1rec.bin> <ram.bin> [--sequential]
"""
import argparse
import collections
import struct
import sys

import numpy as np

import gt4_mdls
import gt4_track

RAM_BASE = gt4_track.RAM_BASE
VU_STATE = 944
REC = 8 + VU_STATE + 16384
TOP_WORD = 232
# TEX0 fields compared: TBW, PSM, TW, TH, TCC, TFX, CPSM, CSM, CSA (not TBP0 0-13, CBP 37-50, CLD 61-63)
FIELDS = ((14, 6), (20, 6), (26, 4), (30, 4), (34, 1), (35, 2), (51, 4), (55, 1), (56, 5))
MASK = sum(((1 << n) - 1) << s for s, n in FIELDS)
# VU1 program entries that send the GS registers at D9 (measured in a sequential recording of a Grand Canyon
# race: their block changed in 99 % of calls; at 1B38 1B88 1C28 1C78 1D18 1D68 1E08 1E58, the same programs
# entered past the send, never: 0 of 7400). Sparse recordings trust only these.
SEND = {0x1B10, 0x1B58, 0x1B60, 0x1BF8, 0x1C00, 0x1C48, 0x1C50, 0x1CE8, 0x1D38, 0x1D40, 0x1DD8, 0x1E28, 0x1E30}


def key_of(words):
    return tuple(int(x) & 0xFFFFFFFF for x in words.reshape(-1))


def unit_index(d, mdls):
    """{first three positions' raw words: [(shape, unit texture)]}"""
    idx = collections.defaultdict(list)
    for s in gt4_mdls.shapes(d, mdls, RAM_BASE):
        for u, tex in s.units:
            if u.n < 3:
                continue
            p = u.pos[:3]
            raw = p.astype(np.float32).view(np.uint32) if not u.pos_int else p.astype(np.int64).astype(np.uint32)
            idx[key_of(raw)].append((s.index, tex & 0xFF))
    return idx


def tex1_entries(d, mdls):
    """{(lod, set): [TEX0 of each entry]}"""
    w = struct.unpack_from('<20I', d, mdls)
    nlod = struct.unpack_from('<H', d, mdls + 0x1E)[0]
    lst = w[17] - RAM_BASE
    out = {}
    for lod in range(nlod):
        sets = struct.unpack_from('<I', d, lst + 4 * lod)[0] - RAM_BASE
        for k in range(6):
            t = struct.unpack_from('<I', d, sets + 4 * k)[0] - RAM_BASE
            if d[t:t + 4] != b'Tex1':
                break
            n = struct.unpack_from('<H', d, t + 0x14)[0]
            ent = struct.unpack_from('<I', d, t + 0x18)[0] - RAM_BASE
            out[(lod, k)] = [struct.unpack_from('<Q', d, ent + 0x28 * i)[0] for i in range(n)]
    return out


def recorded_tex0(data, top):
    """TEX0_1 from the A+D block at TOP + D9, or None."""
    q = top + 0xD9
    tag = data[q]
    nloop = int(tag[0]) & 0x7FFF
    if (int(tag[2]) & 0xF) != 0xE or not 0 < nloop < 16:
        return None
    for k in range(1, nloop + 1):
        r = data[q + k]
        if (int(r[2]) & 0xFF) == 0x06:
            return int(r[0]) | int(r[1]) << 32
    return None


def records(rec, sequential):
    """Yield (pc, top, data, TEX0 in force or None). Sequential recordings (every program, GT4_VU1_RECORD
    every = 1): a register block only counts when it changed since the last program on the same buffer (the
    programs entered past their register send leave the old block there), and the TEX0 in force is the
    last one sent. Sparse recordings: the block at TOP as it is."""
    last_block = {}
    in_force = None
    with open(rec, 'rb') as f:
        while True:
            b = f.read(REC)
            if len(b) < REC:
                break
            pc = struct.unpack_from('<I', b)[0]
            top = struct.unpack_from('<I', b, 8 + TOP_WORD * 4)[0]
            data = np.frombuffer(b, np.uint32, 4096, 8 + VU_STATE).reshape(-1, 4)
            if top > 1024 - 0xE0:
                continue
            t0 = recorded_tex0(data, top)
            if not sequential and pc not in SEND:
                t0 = None
            if sequential:
                blk = data[top + 0xD9:top + 0xD9 + 16].tobytes()
                if blk != last_block.get(top) and t0 is not None:
                    in_force = t0
                last_block[top] = blk
                t0 = in_force
            yield pc, top, data, t0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('rec')
    ap.add_argument('ram')
    ap.add_argument('--verbose', action='store_true')
    ap.add_argument('--sequential', action='store_true', help='the recording holds every program (every = 1)')
    a = ap.parse_args()
    d = open(a.ram, 'rb').read()
    mdls = gt4_track.find_course(d)
    idx = unit_index(d, mdls)
    ents = tex1_entries(d, mdls)
    rule = {}
    for dr in gt4_mdls.draws(d, mdls, RAM_BASE):
        rule.setdefault(dr.shape, dr.texset)
    heur = {}
    for s in gt4_mdls.shapes(d, mdls, RAM_BASE):
        if s.units:
            heur[s.index] = 2 if (s.flags & 0xFF) == 0x25 else (1 if max(t & 0xFF for u, t in s.units) > 38 else 0)
    full = ~(7 << 61) & ((1 << 64) - 1)  # all of TEX0 but CLD
    entry_of = collections.defaultdict(list)
    for ls, e in ents.items():
        for i, t in enumerate(e):
            entry_of[t & full].append((ls, i))
    stats = collections.Counter()
    by_pc = collections.defaultdict(collections.Counter)
    lods = collections.Counter()
    ok_shapes, bad_shapes = set(), set()
    per_set = collections.Counter()
    for pc, top, data, t0 in records(a.rec, a.sequential):
        stats['records'] += 1
        hits = idx.get(key_of(data[top:top + 3, :3]))
        if not hits:
            continue
        stats['course units'] += 1
        hits = [h for h in set(hits) if h[1]]
        if not hits:
            stats['untextured'] += 1
            continue
        if t0 is None:
            stats['no TEX0 known'] += 1
            continue
        cand = entry_of.get(t0 & full, [])
        if not cand:
            stats['TEX0 not a course texture'] += 1
            by_pc[pc]['not course'] += 1
            continue
        stats['checked'] += 1
        good = [(ls, h) for h in hits for ls, i in cand if ls[1] == rule.get(h[0]) and i == h[1] - 1]
        if good:
            stats['agree'] += 1
            by_pc[pc]['agree'] += 1
            lods[good[0][0][0]] += 1
            ok_shapes.add(good[0][1][0])
            per_set[good[0][0][1]] += 1
        else:
            stats['disagree'] += 1
            by_pc[pc]['disagree'] += 1
            if a.verbose:
                print('  disagree: pc %X shape %s predicted set %s; recorded TEX0 %016X = %s' % (
                    pc, hits, [rule.get(h[0]) for h in hits], t0, cand))
            bad_shapes.update(h[0] for h in hits)
        if any(ls[1] == heur.get(h[0]) and i == h[1] - 1 for h in hits for ls, i in cand):
            stats['old heuristic agrees'] += 1
    print(dict(stats))
    print('distinct shapes: agree %d, disagree %d (never agreeing)' % (len(ok_shapes), len(bad_shapes - ok_shapes)))
    print('agreeing draws per set %s, per texture LOD %s' % (sorted(per_set.items()), sorted(lods.items())))
    print('by program: ' + ', '.join('%X %s' % (p, dict(c)) for p, c in sorted(by_pc.items())))


if __name__ == '__main__':
    main()
