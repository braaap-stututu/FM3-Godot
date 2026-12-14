"""fm3_road.py: the road's asphalt as the game draws it (2026-12-14): python tools/fm3_road.py <...\\game\\Media\\Tracks> <out\\world> [Track ...]

One texture a track carries the flag 0x10 in the .pvs texture table: the asphalt's grain. The game never draws it as it is: it makes
its own 512 x 512 copy of it on the GPU (82800750 / 8279BD20, shaders RoadDetailRotateAndBlurRGB / ..Specular at load, RoadDetailBlur while
driving), in grey (luminance 0.2126, 0.7152, 0.0722), the more streaked along the way the car goes the faster it is:
  strips (64 angles over 180 degrees, 32 x 512): per channel k the mean of 724 samples from -amount[k] to +amount[k] of the picture's
  width along the angle, + contrast[k] x (mean >= threshold ? brightness x (highest - mean) : darkness x (lowest - mean));
  s = min(|v|^2 x 2.2369 / mph^2, 1); weights: sharp max(1 - 3 s, 0), strip k max(1 - 3 |s - (k + 1) / 3|, 0), between the two nearest angles.
Its mips are one bilinear sample of the full picture each (not averaged): the rough look far off. The alpha (the gloss) the same way.
Written here: "RoadTex" in <scene>_track.json (the picture's name and TrackSettings' Detail* values); godot/viewer/fm3_road.gd draws it.
"""
import glob
import json
import os
import sys
import xml.etree.ElementTree as ET

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fm3_pvs  # noqa: E402


def road(media, scene_tex):
    """{'png', 'bright', 'dark', 'threshold', 'amount', 'contrast', 'mph'} of a track, or None."""
    tid = None
    for p in sorted(glob.glob(os.path.join(media, 'Ribbon_*', '*.pvs')) + glob.glob(os.path.join(media, 'bin', '*.pvs')) + glob.glob(os.path.join(media, '*.pvs'))):
        try:
            v = fm3_pvs.parse(open(p, 'rb').read())
        except ValueError:
            continue
        tid = next((t['id'] for t in v['textures'] if t['flags'] & 0xF0 == 0x10), None)
        if tid is not None:
            break
    ts = os.path.join(media, 'TrackSettings.xml')
    png = next((f for f in ('bix_%05x.png' % tid, 'bin_%05x.png' % tid) if os.path.exists(os.path.join(scene_tex, f))), None) if tid is not None else None
    if png is None or not os.path.exists(ts):
        return None
    r = ET.parse(ts).getroot()

    def val(n, d):
        e = next(iter(r.iter(n)), None)
        return float(e.get('value')) if e is not None and e.get('value') else d
    return {'png': png, 'bright': val('DetailBrightness', 0.0), 'dark': val('DetailDarkness', 0.0), 'threshold': val('DetailContrastThreshold', 0.5),
            'amount': [val('DetailBlurAmount%d' % k, 0.06 * k) for k in (1, 2, 3)], 'contrast': [val('DetailBlurContrastAmount%d' % k, 1.0) for k in (1, 2, 3)],
            'mph': val('DetailBlurMPHForMaxBlur', 60.0)}


def main():
    root, world = sys.argv[1:3]
    for t in sys.argv[3:] or sorted(os.listdir(root)):
        f = os.path.join(world, t.lower() + '_track.json')
        if not os.path.exists(f):
            continue
        r = road(os.path.join(root, t), os.path.join(world, t.lower() + '_tex'))
        j = json.load(open(f, encoding='utf-8'))
        if r:
            j['RoadTex'] = r
            with open(f, 'w', encoding='utf-8', newline='\n') as h:
                json.dump(j, h, indent=1)
        print('%-16s %s' % (t, r))


if __name__ == '__main__':
    main()
