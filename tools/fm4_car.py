"""fm4_car.py: a Forza Motorsport 4 car as our car-library glTF (2026-12-16, FM4-IMPORT.md).

    python tools/fm4_car.py [--media <FM4 Media>] [--car aud_r8v10_10]

Unpacks Media\\cars\\<car>.zip and Media\\wheels\\<car>.zip (tools\\fm3unzip: FM4's zips use the same LZX method 21) into
work\\fm4\\cars\\fm4_<car>\\ and work\\fm4\\wheelzips\\fm4_<car>\\ under FM3's file names (the brakes' _lod0 suffix dropped,
everything prefixed fm4_), then runs fm3_car_library.build on them with tools/fm4_carbin.py in place of fm3_carbin
(FM4's .carbin is another layout; the textures (.xds), carattribs.xml and shadersettings.xml are the same formats).
Writes out\\imports\\cars\\fm4_<car>.gltf (+ .bin, _tex, the side files) with nodes carbin_fm4_<car>_<material>_<n> (body),
cockpit_..., wheel_..., brake_... as FM3 library cars; the paint colours from FM4's own database (Data_Car /
Combo_Colors, same tables).
"""
import json
import os
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import fm3_carbin  # noqa: E402
import fm4_carbin  # noqa: E402
import fm3_car_library as lib  # noqa: E402

REPO = os.path.dirname(HERE)
MEDIA = r'G:\claude code projects\ReGPU-V\work\fm4vk\game\Media'


class _Carbin:
    """fm3_carbin's interface, dispatching each file to the FM4 reader when it is one (fm4_carbin.is_fm4)."""
    CarbinError = fm3_carbin.CarbinError

    @staticmethod
    def parse(data):
        return fm4_carbin.parse(data) if fm4_carbin.is_fm4(data) else fm3_carbin.parse(data)

    @staticmethod
    def sections(car, lod):
        return fm4_carbin.sections(car, lod) if car.get('fm4') else fm3_carbin.sections(car, lod)

    def __getattr__(self, k):
        return getattr(fm3_carbin, k)


def unpack(zip_path, dst):
    if os.path.isdir(dst) and os.listdir(dst):
        return
    exe = os.path.join(HERE, 'fm3unzip', 'fm3unzip.exe')
    subprocess.run([exe, zip_path, dst], check=True, stdout=subprocess.DEVNULL)


def stage(src, dst, car, name):
    """Copies src (an unpacked FM4 zip) to dst with FM3's names: <car>... -> <name>..., _caliperlf_lod0 -> _caliperlf."""
    os.makedirs(dst, exist_ok=True)
    for f in os.listdir(src):
        p = os.path.join(src, f)
        if os.path.isdir(p):
            if not os.path.exists(os.path.join(dst, f)):
                shutil.copytree(p, os.path.join(dst, f))
            continue
        g = f
        if g.lower().startswith(car.lower()):
            g = name + g[len(car):]
            g = re.sub(r'_(caliper|rotor)(lf|rf|lr|rr)_lod0\.carbin$', r'_\1\2.carbin', g, flags=re.I)
        shutil.copyfile(p, os.path.join(dst, g.lower() if g.lower().endswith('.carbin') else g))


def main():
    a = sys.argv[1:]
    media = a[a.index('--media') + 1] if '--media' in a else MEDIA
    car = a[a.index('--car') + 1] if '--car' in a else 'aud_r8v10_10'
    # --name: the library name (default fm4_<car>); the stream's FM3N name (e.g. FER_599GTO_11 for an EVO port) with
    # --out out/cars puts FM4's own model (and its FM4 material names) where the live viewer loads that car
    name = a[a.index('--name') + 1] if '--name' in a else 'fm4_' + car.lower()
    work = os.path.join(REPO, 'work', 'fm4')
    raw_c, raw_w = os.path.join(work, 'cars', car), os.path.join(work, 'wheelzips', car)
    unpack(os.path.join(media, 'cars', car + '.zip'), raw_c)
    wz = os.path.join(media, 'wheels', car + '.zip')
    if os.path.exists(wz):
        unpack(wz, raw_w)
    cdir, wdir = os.path.join(work, 'staged', 'cars'), os.path.join(work, 'staged', 'wheels')
    stage(raw_c, os.path.join(cdir, name), car, name)
    # --cockpit-from <dir>: the cockpit model from an FM3-format copy of the car (an EVO port's: the game races that
    # one, with FM3's material names the viewer's cockpit shading is matched to; FM4's own drew light grey live)
    if '--cockpit-from' in a:
        src = a[a.index('--cockpit-from') + 1]
        cp = [f for f in os.listdir(src) if f.lower().endswith('_cockpit.carbin')]
        if cp:
            shutil.copyfile(os.path.join(src, cp[0]), os.path.join(cdir, name, name.lower() + '_cockpit.carbin'))
            print('cockpit from', os.path.join(src, cp[0]))
    if os.path.isdir(raw_w):
        stage(raw_w, os.path.join(wdir, name), car, name)
    out = a[a.index('--out') + 1] if '--out' in a else os.path.join(REPO, 'out', 'imports', 'cars')
    os.makedirs(out, exist_ok=True)
    lib.fm3_carbin = _Carbin()
    # FM4's own body-colour techniques (misc, body_3, plastic2, bumper_frame, ...: tools/fm4_materials.py "paint") as paint
    fm = os.path.join(REPO, 'out', 'fm4mat', 'fm4_materials.json')
    if os.path.exists(fm):
        # (the body model's only: FM4's wheel / brake techniques carry a paint scale too, for painted rims and calipers)
        lib.PAINT_EXTRA |= {k for k, v in json.load(open(fm)).items() if v['godot'].get('paint')
                            and not re.search(r'rim|hub|caliper|rotor|blur|brake|zonly|engine|cockpit|cage', k, re.I)}
        # the cockpit's flat FM4 materials (no car texture read): their colour (FM4 linear -> glTF's linear factor), metal,
        # gloss. Off by default (2026-12-18, live): with the car's cabin values (fm3_cabin.py) and bump UVs (fm3_car_bump.py)
        # the viewer's cabin shading of the interior texture matches the game; FM4's flat carbon (0.2) drew the steering
        # wheel light grey. --cockpit-flat turns it on.
        tab = json.load(open(fm)) if '--cockpit-flat' in a else {}
        # The cockpit's carbon fibre as the game draws it: FM3's cockpit_carbon_fiber technique reads no interior texture,
        # only its shared carbon texture and CarbonFiberDiffuseColor 0.2 (shaders_v11, fm3_fxobj.techniques), a gamma-space
        # value like all of FM3's car constants: 0.2 gamma = 0.033 linear in the glTF. The FM4 interior texture under the
        # carbon parts is a light checker (FM4's own carbon ignores it too): the steering wheel drew light grey (live 74.7
        # against the game's 35.7). (FM3's own library cars still take the interior texture there: dark on theirs.)
        lib.COCKPIT_FLAT['carbon_fiber'] = {'color': [0.0331, 0.0331, 0.0331], 'metallic': 0.0, 'roughness': 0.35}
        for k, v in tab.items():
            gd = v['godot']
            nm = k[len('cockpit_'):] if k.startswith('cockpit_') else k
            if re.search(r'gauge|grille|glass|window|mirror|light', nm, re.I):
                continue  # (the dash screen, grilles, glass and lamps keep their own paths)
            if not k.startswith('cockpit_') and 'cockpit_' + nm in tab:
                continue  # (in the cockpit model a material takes its cockpit_ technique)
            if not gd.get('base') and not gd.get('paint'):
                if k.startswith('cockpit_') or nm not in lib.COCKPIT_FLAT:
                    lib.COCKPIT_FLAT[nm] = {'color': [min(1.0, max(0.0, x)) for x in gd['albedo']], 'metallic': gd['metallic'],
                                            'roughness': gd['roughness']}
        print('FM4 paint techniques:', ', '.join(sorted(lib.PAINT_EXTRA & {'misc', 'body_3', 'plastic2', 'bumper_frame', 'undercarriage', 'weatherstrip', 'frame', 'interior'})))
    lib.fm3_tex.enable_fm4()  # (the cars' .xds formats 51-53)
    # (2026-12-18) FM4's colour textures are stored for the Xbox 360's gamma curve, FM3's (and the viewers' shaders) in
    # sRGB: converted as they load (normal maps left as they are); live, the cockpit drew light grey without it
    _load = lib.fm3_tex.load_xds

    def load_fm3_colours(path):
        img = _load(path)
        n = os.path.basename(path).lower()
        if img is None or 'nrm' in n or 'normal' in n:
            return img
        return lib.fm3_tex.fm4_to_fm3_colour(img)
    lib.fm3_tex.load_xds = load_fm3_colours
    lib.tx.CAR_FILE_DIRS[:] = [cdir]
    db = os.path.join(media, 'db', 'gamedb.slt')
    print(lib.build(name, cdir, wdir, None, out))
    cols = lib.car_colors(db, car)  # (FM4's database by the real media name)
    with open(os.path.join(out, name + '_colors.json'), 'w', newline='\n') as f:
        json.dump(cols, f, indent=1)
    print(f'{len(cols)} colours from {db}')
    # the marker the viewer and the booth read: this model's material names are FM4's (godot/viewer/fm4_material.gd)
    with open(os.path.join(out, name + '_fm4.json'), 'w', newline='\n') as f:
        json.dump({'fm4_car': car, 'materials': 'fm4'}, f)
    body_only(os.path.join(out, name + '.gltf'))


def body_only(path):
    """<name>_body.gltf beside the glTF: the same buffer, only the carbin_* nodes (the body in car space), for the live
    viewer's FM3_CAR_SWAP (world_view.gd _swap_body moves every mesh of the model it loads into the body's place, so the
    wheel_ / brake_ nodes (wheel space) and the cockpit would land at the car's origin)."""
    g = json.load(open(path))
    keep = [i for i, n in enumerate(g['nodes']) if n.get('name', '').startswith('carbin_')]
    g['nodes'] = [g['nodes'][i] for i in keep]
    g['scenes'] = [{'nodes': list(range(len(keep)))}]
    g['scene'] = 0
    out = path[:-5] + '_body.gltf'
    with open(out, 'w', newline='\n') as f:
        json.dump(g, f)
    print(f'{len(keep)} body nodes -> {out}')


if __name__ == '__main__':
    main()
