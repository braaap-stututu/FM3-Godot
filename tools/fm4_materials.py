"""fm4_materials.py: Forza Motorsport 4's car materials for Godot (2026-12-18, the user: "make godot have fm4 materials
available").

FM4 draws each car material name with its own technique, one effect file per material in Media\\Shaders\\Cars
(<material>.fxobj; CustomCarShaders.xml lists them). Each effect's pixel shader carries a D3DX constant table
(tools/fm3_fxobj.py) whose defaults are that material's values (DiffuseColor, ReflectionColor, SpecularColor,
Glossiness, FresnelIndex, BumpScale, BumpTile / UVTile, ...) and names its samplers; Media\\cars\\Shared.zip's
textures.xml maps each sampler to a file: %SHAREDCARFOLDER% (Shared.zip: carbon weave, leather / cloth / plastic /
stitching normal maps, grilles) or %CARFOLDER% (the car's own nodamage / interior / lights).

    python tools/fm4_materials.py [--media <FM4 Media>] [--shared <unpacked Shared.zip>] [--out out/fm4mat]

Writes <out>/fm4_materials.json {material: {"consts": {...}, "samplers": {sampler: {"file", "where", "role"}},
"godot": {...}}} and <out>/tex/<shared texture>.png. "godot" is the material in Godot's terms (godot/common/
fm4_material.gd builds it, godot/common/fm4_car.gdshader draws it):
  albedo       DiffuseColor (FM4's shaders work in linear light: kept linear, the shader takes it as such)
  metallic     1 for the metal families (chrome, brushed / bump / smooth / anodized metal, rims, rotors), else 0
  reflect      ReflectionColor (the cube's colour for metals; for paint-like coats the Fresnel's strength)
  roughness    from Glossiness (a Blinn-Phong exponent n: sqrt(2 / (n + 2))); chrome 0.05, coated (FresnelIndex) 0.12
  specular     SpecularColor's level (0.5 = Godot's default)
  normal       a shared normal map (the samplers named *Normal* / *NRM* / *Bump*), tiled BumpTile or UVTile times,
               BumpScale its strength
  detail       a shared colour texture tiled the same (carbon weave, cloth), multiplied over the albedo
  base         the car's own texture the material reads (nodamage / interior / lights), or "" (flat)
  alpha        < 1 for glass-like materials (DiffuseColor.a of the glass techniques)
The constants are the effect's defaults: the game may set some at run time (FM3's paint did); a per-car
shadersettings.xml overrides some (glass), which the library build reads as before.
"""
import json
import os
import re
import sys
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import fir_read as fr  # noqa: E402
import fm3_fxobj  # noqa: E402
import fm3_tex  # noqa: E402

REPO = os.path.dirname(HERE)
MEDIA = r'G:\claude code projects\ReGPU-V\work\fm4vk\game\Media'
METAL = re.compile(r'chrome|metal|aluminum|alumin|rim_|rotor|brake_(?!badge)|_cf$', re.I)
SKIP = re.compile(r'^(shaders_|DropShadow|CustomCarShaders)', re.I)
CAR_BASE = {  # sampler -> the car's own texture stem the library build already gives that part
    'baseSampler': 'nodamage', 'CockpitInteriorHiSampler': 'interior_lod0', 'LightsSampler': 'lights',
    'DamageLightsSampler': 'lights', 'Badge2Sampler': 'badge2', 'MetalSampler': 'metal'}


def textures_xml(path):
    """sampler -> [(file, searchPath, loadFlags)]"""
    out = {}
    root = ET.fromstring(open(path, 'rb').read().decode('utf-8', 'replace').replace('&', '&amp;').replace('&amp;amp;', '&amp;'))
    for s in root:
        out[s.tag] = [(t.get('value', ''), t.get('searchPath', ''), t.get('loadFlags', '')) for t in s if t.tag == 'Texture']
    return out


def role_of(sampler, file_):
    s = (sampler + ' ' + file_).lower()
    if 'nrm' in s or 'normal' in s or 'bump' in s:
        return 'normal'
    if 'ao' in sampler.lower() and 'sampler' in sampler.lower() and sampler.lower().startswith('cockpitao'):
        return 'ao'
    if 'cube' in s or 'env' in s or 'shadow' in s or 'lightmap' in s or 'dirt' in s:
        return 'env'
    return 'color'


def pick(tex):
    """The in-race file of a sampler: one not limited to the showroom (SuperLOD), else the showroom one."""
    for f, where, flags in tex:
        if 'SuperLOD' not in flags.replace('!SuperLOD', ''):
            return f, where
    return (tex[0][0], tex[0][1]) if tex else (None, None)


def godot_of(name, consts, samplers):
    def c(k, d=None):
        v = consts.get(k)
        return v if v is not None else d
    dif = c('DiffuseColor') or c('BlackColor') or c('StitchColor') or [0.5, 0.5, 0.5, 1.0]
    if c('BlackColor'):
        dif = list(c('BlackColor'))
    refl = c('ReflectionColor', [0.0, 0.0, 0.0, 1.0])
    spec = c('SpecularColor')
    gloss = c('Glossiness') or c('SpecularPower') or c('CockpitSpecularPower2') or c('CockpitSpecularPower')
    fres = c('FresnelIndex')
    metal = bool(METAL.search(name)) and 'carbon' not in name.lower()
    if 'chrome' in name.lower():
        rough = 0.05
    elif gloss:
        rough = (2.0 / (float(gloss[0]) + 2.0)) ** 0.5
    elif fres:
        rough = 0.12
    else:
        rough = 0.6
    glass = c('GlassColor')
    g = {'albedo': [round(x, 4) for x in (glass or dif)[:3]],
         'alpha': round(glass[3], 4) if glass else (round(dif[3], 4) if 'glass' in name.lower() else 1.0),
         'metallic': 1.0 if metal else 0.0, 'reflect': [round(x, 4) for x in refl[:3]], 'roughness': round(rough, 3),
         'specular': round(min(1.0, 0.5 * (sum(spec[:3]) / 3.0) / 0.32), 3) if spec else 0.5,
         'coat': 1.0 if fres and not metal else 0.0, 'normal': '', 'normal_scale': 1.0, 'detail': '', 'tile': 1.0,
         'base': ''}
    if metal and 'chrome' in name.lower():
        g['albedo'] = g['reflect']  # (chrome: the colour is all reflection; DiffuseColor is ~0)
    tile = c('BumpTile') or c('UVTile')
    if tile:
        g['tile'] = round(float(tile[0]), 3)
    if c('BumpScale'):
        g['normal_scale'] = round(float(c('BumpScale')[0]), 3)
    # FM4 paints these in the body colour (the technique reads the car's nodamage and carries a paint colour / scale):
    # the library builds them as paint (fm4_car.py), the viewer's paint path draws them
    g['paint'] = bool('baseSampler' in samplers and (c('PaintColor') is not None or c('PaintScale') is not None))
    # (2026-12-18, live: black_glass drew light grey) a technique with no colour of its own and no texture to read is
    # black with its reflections (black_glass: env samplers and a specular only)
    has_colour = any(c(k) is not None for k in ('DiffuseColor', 'BlackColor', 'StitchColor', 'GlassColor', 'TintColor'))
    has_tex = any(e and e.get('where') in ('car', 'shared') and e.get('role') in ('color', 'normal') for e in samplers.values())
    if not has_colour and not has_tex and not metal:
        g['albedo'] = [0.01, 0.01, 0.01]
    own = [s for s in samplers if s in CAR_BASE]
    if own:
        g['base'] = samplers[own[0]]['file']
    for s, e in samplers.items():
        if e['where'] == 'car' and not g['base'] and 'ao' not in s.lower() and 'occ' not in (e['file'] or ''):
            g['base'] = e['file']
        elif e['where'] == 'shared' and e.get('png'):
            if e['role'] == 'normal' and not g['normal']:
                g['normal'] = e['png']
            elif e['role'] == 'color' and not g['detail']:
                g['detail'] = e['png']
    return g


def main():
    a = sys.argv[1:]
    media = a[a.index('--media') + 1] if '--media' in a else MEDIA
    shared = a[a.index('--shared') + 1] if '--shared' in a else os.path.join(REPO, '..', 'work', 'fm4', 'shared')
    out = a[a.index('--out') + 1] if '--out' in a else os.path.join(REPO, 'out', 'fm4mat')
    os.makedirs(os.path.join(out, 'tex'), exist_ok=True)
    fm3_tex.enable_fm4()
    texs = textures_xml(os.path.join(shared, 'textures.xml'))
    sdir = os.path.join(media, 'Shaders', 'Cars')
    lower = {f.lower(): f for f in os.listdir(shared)}
    pngs = {}
    means = {}  # png -> its mean level (a detail texture multiplies the colour by texel / mean)
    mats = {}
    # the shared effect's techniques (body, black, frame, window, cockpit_leather, ...), then the one-material effects
    # (CustomCarShaders.xml: carbon_fiber, chrome, the cockpit / engine / rim / brake families) over them
    jobs = [(k, v) for k, v in fm3_fxobj.techniques(open(os.path.join(sdir, 'shaders_v16.fxobj'), 'rb').read()).items()
            if not re.search(r'(_packed|_debug|shadow|_zonly|_depth)', k, re.I)]
    for f in sorted(os.listdir(sdir)):
        if f.endswith('.fxobj') and not SKIP.match(f):
            jobs.append((f[:-6], [t for t in fm3_fxobj.tables(open(os.path.join(sdir, f), 'rb').read()) if t['kind'] == 'ps']))
    for name, ps in jobs:
        if not ps:
            continue
        consts, samplers = {}, {}
        for t in ps:
            for cst in t['constants']:
                if cst['set'] == 'sampler':
                    samplers[cst['name']] = None
                elif cst['default'] is not None:
                    consts.setdefault(cst['name'], [round(x, 5) for x in cst['default'][:max(cst['columns'], 1)]])
        for s in list(samplers):
            if s in CAR_BASE:
                samplers[s] = {'file': CAR_BASE[s], 'where': 'car', 'role': 'color'}
                continue
            fil, where = pick(texs.get(s, []))
            if not fil:
                samplers[s] = {'file': None, 'where': 'engine', 'role': role_of(s, '')}
                continue
            if where == '%CARFOLDER%':
                samplers[s] = {'file': os.path.splitext(fil)[0].lower(), 'where': 'car', 'role': role_of(s, fil)}
                continue
            e = {'file': fil, 'where': 'shared', 'role': role_of(s, fil)}
            src = lower.get(fil.lower())
            if src and src.lower().endswith('.xds') and e['role'] in ('normal', 'color'):
                if src not in pngs:
                    img = fm3_tex.load_xds(os.path.join(shared, src))
                    if img is not None and e['role'] == 'color':
                        img = fm3_tex.fm4_to_fm3_colour(img)  # (FM4's gamma curve -> sRGB, as the car textures)
                    pngs[src] = None
                    if img is not None:
                        pn = os.path.splitext(src)[0] + '.png'
                        fr.write_png(os.path.join(out, 'tex', pn), img.shape[1], img.shape[0], img.tobytes())
                        pngs[src] = pn
                        means[pn] = float(img[..., :3].mean()) / 255.0
                e['png'] = pngs[src]
            samplers[s] = e
        g = godot_of(name, consts, samplers)
        if g['detail']:
            g['detail_gain'] = round(1.0 / max(means.get(g['detail'], 0.5), 0.05), 3)
        mats[name] = {'consts': consts, 'samplers': samplers, 'godot': g}
    with open(os.path.join(out, 'fm4_materials.json'), 'w', newline='\n') as fh:
        json.dump(mats, fh, indent=1)
    n_tex = sum(1 for v in pngs.values() if v)
    print(f'{len(mats)} FM4 car materials, {n_tex} shared textures -> {out}')
    for k in ('carbon_fiber', 'chrome', 'cockpit_bump_leather', 'cockpit_suede_headliner', 'brushed_metal', 'lights_glass'):
        if k in mats:
            print(' ', k, json.dumps(mats[k]['godot']))


if __name__ == '__main__':
    main()
