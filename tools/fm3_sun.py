r"""A track's sun glow (2026-12-13; STATIC-WORLD.md "The sun's glare"), written as "Sun" into <scene>_track.json beside the glTF:

    python tools/fm3_sun.py <FM3-files>\game\Media\Tracks <out\world> [track ...]

The layout's .pvs lists the glow among its movable instances: SKY_Sun* (the sphere an occlusion query counts) and SKY_SunFlare* (a
quad with the sun's rays), with their places round the camera (TrackSettings' SkyboxHeightOffset added to y, as the sky's) and the
quad's fixed rotation. TrackSettings' SunSize / SunAdjust are the terms of its size and strength (sub_82AF4AA8, read from the code).
Everything here is in our scenes' axes (z = -the game's).
"""
import glob
import json
import os
import re
import struct
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fir_read as fr  # noqa: E402
import fm3_pvs  # noqa: E402
import fm3_tex  # noqa: E402
import fm3_track  # noqa: E402

Z = np.array([1.0, 1.0, -1.0])


def movables(b, pv):
    """[(model, position, 3x3 with the model's axes as rows)] of the .pvs's movable list (fm3_collobj.dynamic_models has the same walk)."""
    sz = pv.get('inst_size', 56)  # (FM4's .pvs v27: 68-byte instances, the fields after data_x 12 bytes later)
    k = sz - 56
    if sz == 56:
        o = pv['end'] + sz
        for _ in range(2):
            o += 4 + 4 * struct.unpack_from('>I', b, o)[0]
        o += 80
        n = struct.unpack_from('>I', b, o)[0]
        o += 4
    else:
        o, n = fm3_pvs.fm4_movables_at(b, pv)
    if n > 100000 or o + sz * n > len(b):
        return []
    out = []
    for i in range(n):
        r = b[o + sz * i: o + sz * (i + 1)]
        out.append((struct.unpack_from('>H', r, 0)[0], np.array(struct.unpack_from('>3f', r, 26 + k)),
                    np.frombuffer(r[38 + k:56 + k], '>f2').astype(np.float64).reshape(3, 3)))
    return out


def sun(media, src, tex_out):
    """The track's "Sun" dictionary, or None (no glow in its layouts: Motegi...)."""
    pvs = sorted(glob.glob(os.path.join(media, 'Ribbon_*', '*.pvs')))
    ts = open(os.path.join(media, 'TrackSettings.xml'), errors='replace').read()
    num = lambda tag, a: float(re.search(r'<%s [^>]*\b%s="([-0-9.e]+)"' % (tag, a), ts).group(1))
    b = open(pvs[0], 'rb').read()
    pv = fm3_pvs.parse(b)
    found = {}
    for model, pos, rot in movables(b, pv):
        if model < len(pv['models']):
            sh = ' '.join(pv['shaders'][s] for s in pv['models'][model]['shaders'])
            if 'sun_contribution' in sh:
                found['sphere'] = (model, pos, rot)
            elif '\\flare_' in sh:
                found['flare'] = (model, pos, rot)
    if 'flare' not in found:
        return None
    rmb = {}
    for f in glob.glob(os.path.join(src, '*.rmb.bin')):
        m = re.search(r'out\.(\d+)\.rmb', f)
        if m:
            rmb[int(m.group(1))] = f
    model, pos, rot = found['flare']
    me = fm3_track.parse(open(rmb[model], 'rb').read())['meshes'][0]
    raw = np.frombuffer(me['raw'], np.uint8).reshape(-1, me['stride'])
    P = raw[:, :12].copy().view('>f4').reshape(-1, 3).astype(np.float64)
    UV = raw[:, 12:16].copy().view('>u2').reshape(-1, 2) / 65535.0
    # uv = A * (x, y, z, 1) over the quad's corners
    A = np.linalg.lstsq(np.concatenate([P, np.ones((len(P), 1))], 1), UV, rcond=None)[0].T
    up = np.array([0.0, num('SkyboxHeightOffset', 'value'), 0.0])
    tid = pv['textures'][pv['models'][model]['textures'][0]]['id']
    img, hp = None, os.path.join(src, '_0x%08X' % tid)
    if os.path.exists(hp + '.bix') and os.path.exists(hp + '_B.bix'):
        img = fm3_tex.load_bix(hp + '.bix', hp + '_B.bix')
    if img is None and os.path.exists(hp + '.bin'):
        got = fm3_tex.load_caff_texture(hp + '.bin')
        img = fm3_tex.decode_stx(*got) if got else None
    out = {'pos': ((pos + up) * Z).tolist(), 'axes': (rot * Z).tolist(), 'half': np.abs(P).max(0).tolist(), 'uv': A.tolist(),
           'size': [num('SunSize', 'min'), num('SunSize', 'max')],
           'decay': num('SunAdjust', 'decay'), 'brightness': num('SunAdjust', 'brightness'), 'scale': num('SunAdjust', 'scale')}
    if 'sphere' in found:
        m2, p2, _ = found['sphere']
        me2 = fm3_track.parse(open(rmb[m2], 'rb').read())['meshes'][0]
        r2 = np.frombuffer(me2['raw'], np.uint8).reshape(-1, me2['stride'])[:, :12].copy().view('>f4').reshape(-1, 3)
        out['sphere'] = ((p2 + up) * Z).tolist()
        out['radius'] = float(np.linalg.norm(r2, axis=1).max())
    if img is not None:
        os.makedirs(tex_out, exist_ok=True)
        img = np.asarray(img)
        fr.write_png(os.path.join(tex_out, 'sunflare.png'), img.shape[1], img.shape[0], img.astype(np.uint8).tobytes())
        out['texture'] = os.path.basename(tex_out) + '/sunflare.png'
    return out


def add(media, src, scene):
    """Writes the sun into <scene>_track.json (scene: the glTF without its ending)."""
    s = sun(media, src, scene + '_tex')
    p = scene + '_track.json'
    d = json.load(open(p)) if os.path.exists(p) else {}
    d.pop('Sun', None)
    if s:
        d['Sun'] = s
    with open(p, 'w', newline='') as f:
        json.dump(d, f)
    return s


def main():
    root, world = sys.argv[1:3]
    assets = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), 'work', 'assets')
    for t in sys.argv[3:] or sorted(os.listdir(root)):
        media, scene = os.path.join(root, t), os.path.join(world, t.lower())
        if not os.path.exists(scene + '.gltf') or not os.path.isdir(media):
            continue
        src = next((p for p in (os.path.join(assets, 'tracks', t.lower()), os.path.join(assets, t.lower()), os.path.join(media, 'bin'))
                    if os.path.isdir(p)), None)
        s = add(media, src, scene)
        if not s:
            print(t, 'no sun glow')
            continue
        d = np.linalg.norm(s['pos'])
        print('%-16s %.0f units, %.1f deg up, size %s decay %g brightness %g scale %g, half %s, sphere %s r %s, %s' % (
            t, d, np.degrees(np.arcsin(s['pos'][1] / d)), s['size'], s['decay'], s['brightness'], s['scale'], np.round(s['half'], 1),
            np.round(s.get('sphere', [0, 0, 0])), s.get('radius'), s.get('texture')))


if __name__ == '__main__':
    main()
