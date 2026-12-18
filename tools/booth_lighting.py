"""booth_lighting.py: every exported track's lighting for the paint booth's lighting menu (2026-12-18, the user: "set
the paint booth lighting to the lighting presets of the games tracks").

    python tools/booth_lighting.py [out/world] [out/booth/lighting.json]

Per track (out/world/<scene>_track.json, the exporter's reading of the game's TrackSettings, and the scene glTF's
'sun' node, the game's sun direction): the sun's direction (towards the light, glTF / Godot space), the game's
LightColor (the sun), ShadowColor / LightAmbient (the light in the shade), the sky's SH top / bottom terms (the
ambient from above / below) and the fog colour (the horizon).
"""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)


def sun_of(gltf):
    g = json.load(open(gltf))
    for n in g.get('nodes', []):
        if 'KHR_lights_punctual' in n.get('extensions', {}) and 'matrix' in n:
            m = n['matrix']  # column-major; a light shines along its -Z
            z = m[8:11]
            return [round(-z[0], 5), round(-z[1], 5), round(-z[2], 5)]
    return None


def main():
    world = sys.argv[1] if len(sys.argv) > 1 else os.path.join(REPO, 'out', 'world')
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(REPO, 'out', 'booth', 'lighting.json')
    res = {}
    for f in sorted(os.listdir(world)):
        if not f.endswith('_track.json'):
            continue
        scene = f[:-len('_track.json')]
        gl = os.path.join(world, scene + '.gltf')
        if not os.path.exists(gl):
            continue
        t = json.load(open(os.path.join(world, f)))
        fwd = sun_of(gl)
        if fwd is None:
            continue
        fog = (t.get('Fog') or {}).get('settings') or [{}]
        sh = t.get('SH') or {}
        res[scene] = {'sun_forward': fwd, 'sun': t.get('LightColor'), 'shadow': t.get('ShadowColor'),
                      'ambient': t.get('LightAmbient'), 'sky_top': sh.get('top'), 'sky_bottom': sh.get('bottom'),
                      'fog': fog[0].get('color')}
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, 'w', newline='\n') as fh:
        json.dump(res, fh, indent=1)
    print(f'{len(res)} track lightings -> {out}')


if __name__ == '__main__':
    main()
