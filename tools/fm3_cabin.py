#!/usr/bin/env python3
"""The cabins' lighting values from the game's files (2026-12-12, STATIC-WORLD.md "The sun in the cabin"):
    python tools/fm3_cabin.py <FM3-files> [<more folders with cars, e.g. work/assets/cars>] out/cars
writes <out/cars>/cabin.json = {"materials": {material: {short name: value}}, "cars": {car: {"r": the cabin shadow map's
radius in metres, "m": {material: the car's own values}}}}.

The materials are Media/Cars/ShaderSettings/Normal.xml's cockpit_* entries, a car's shadersettings.xml over them. The radius:
the game's in-car shadow map covers 1.3165 m around the RSX's origin (outside views: twice that): 1.0614 x the half diagonal
of the body's bounds / 2, the factor fitted on that car."""
import glob
import json
import math
import os
import sys

from fm3_track_export import shader_settings

KEYS = {'CockpitSpecularPower': 'p1', 'CockpitSpecularPower2': 'p2', 'CockpitSpecularAmount': 'a1',
        'CockpitSpecularAmount2': 'a2', 'MinShadowValue': 'ms', 'MinDiffuse': 'md', 'UseDiffuseInsteadOfSH': 'ud',
        'GaugeEmissiveScale': 'em', 'CockpitPlasticPaintScale': 'ps', 'CockpitHeadlinerColor': 'hc',
        'CockpitBumpScale': 'bs', 'CockpitBumpBias': 'bb', 'CockpitNormalScale': 'ns', 'CockpitClothTextureScale': 'ct'}


def short(settings):
    out = {}
    for m, d in settings.items():
        if m.startswith('cockpit_'):
            v = {KEYS[k]: (x[0] if isinstance(x, list) else x) for k, x in d.items() if k in KEYS}
            if v:
                out[m] = v
    return out


def radius(gltf):
    g = json.load(open(gltf))
    lo, hi = [1e9] * 3, [-1e9] * 3
    for n in g['nodes']:
        if 'mesh' not in n or not n.get('name', '').startswith('carbin_'):
            continue
        t = n.get('translation', [0, 0, 0])
        for p in g['meshes'][n['mesh']]['primitives']:
            a = g['accessors'][p['attributes']['POSITION']]
            lo = [min(lo[i], a['min'][i] + t[i]) for i in range(3)]
            hi = [max(hi[i], a['max'][i] + t[i]) for i in range(3)]
    return 1.0614 * 0.25 * math.dist(lo, hi) if hi[0] > lo[0] else 0.0


def main():
    roots, out = sys.argv[1:-1], sys.argv[-1]
    own = {}
    glob_ = {}
    for root, _, names in (w for r in roots for w in os.walk(r)):
        low = {n.lower(): n for n in names}
        if 'shadersettings.xml' in low:
            own.setdefault(os.path.basename(root).lower(), short(shader_settings(os.path.join(root, low['shadersettings.xml']))))
        if 'normal.xml' in low and os.path.basename(root).lower() == 'shadersettings' and not glob_:
            glob_ = short(shader_settings(os.path.join(root, low['normal.xml'])))
    cars = {}
    for f in sorted(glob.glob(os.path.join(out, '*.gltf'))):
        c = os.path.basename(f)[:-5]
        r = radius(f)
        if r > 0.0:
            cars[c] = {'r': round(r, 4)}
            if own.get(c.lower()):
                cars[c]['m'] = own[c.lower()]
    with open(os.path.join(out, 'cabin.json'), 'w', newline='\n') as f:
        json.dump({'materials': glob_, 'cars': cars}, f)
    print('%d cabin materials, %d cars (%d with their own values) -> %s' % (len(glob_), len(cars), sum('m' in c for c in cars.values()), f.name))


if __name__ == '__main__':
    main()
