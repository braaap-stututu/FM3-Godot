"""fm3_car_chrome.py: the cars whose shadersettings.xml change their chrome (2026-12-13), for world_view.gd _car_chrome_material.

    python tools/fm3_car_chrome.py <Media/Cars dir> <out/cars dir>      (once per PC, with the car library)

Writes <out/cars>/chrome.json: {car: {"chrome" / "chrome_2" / "chrome_3": {cube_scale, sh_lerp, refl_shadow, min_diffuse,
use_diffuse}}}, fm3_chrome.gdshader's names; every other car has ShaderSettings/Normal.xml's values, which the viewer holds.
"""
import glob
import json
import os
import sys
import xml.etree.ElementTree as ET

NAMES = {'CubeScale': 'cube_scale', 'ChromeUseSHLerp': 'sh_lerp', 'ChromeMaxReflectionShadowAmt': 'refl_shadow',
         'MinDiffuse': 'min_diffuse', 'UseDiffuseInsteadOfSH': 'use_diffuse'}


def main():
    cars, out = sys.argv[1:3]
    res = {}
    for f in sorted(glob.glob(os.path.join(cars, '*', 'shadersettings.xml'))):
        try:
            root = ET.parse(f).getroot()
        except ET.ParseError:
            continue
        for e in root.iter():
            if e.tag in ('chrome', 'chrome_2', 'chrome_3'):
                v = {NAMES[c.tag]: float(c.attrib['value']) for c in e if c.tag in NAMES and 'value' in c.attrib}
                if v:
                    res.setdefault(os.path.basename(os.path.dirname(f)), {})[e.tag] = v
    with open(os.path.join(out, 'chrome.json'), 'w', newline='\n') as f:
        json.dump(res, f, indent=1)
    print(len(res), 'cars with chrome of their own')


if __name__ == '__main__':
    main()
