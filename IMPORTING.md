# Importing tracks and cars from other games (the general how-to)

How a track or car from another game (FM2, FM4, PGR3, PGR4, GT4, Sega GT Online so far) becomes a glTF that the
viewer draws in FM3's look. Per-game details (formats, commands, numbers) are in `<GAME>-IMPORT.md`; this file is
the common recipe and the lessons that make the next game faster.

## The pipeline (any game)

1. **Export** with the game's tool (`tools/<game>_track.py`, `<game>_car.py`, ...) to `out/imports/world/<scene>.gltf`
   (+ `.bin`, `<scene>_tex/`) and `out/imports/cars/`. Imports never go to `out/world` / `out/cars` (FM3's car passes
   glob those) and FM3 code paths are only touched behind a game check (FM4: `fm3_tex.FM4`); after any change to an
   `fm3_*` tool, re-export FM3's Tsukuba and check it is byte-identical.
2. **FM3 environment**: `python tools/import_env.py <scene.gltf> --from <FM3 scene> [--no-sky] [--sun elev,azim]
   [--gain g]` copies an FM3 track's sky dome, sun and TrackSettings (`<scene>_track.json`, marked `env_from`), marks
   the green cut-outs as foliage and computes `ImportAlbedoGain`. Rerun after every re-export (it is idempotent).
3. **Sky occlusion**: `python tools/import_ao.py <scene.gltf>` through `tools/bg_run.ps1` (it starts Godot): a GPU bake
   of each vertex's open sky into COLOR_0 (AO-BAKE.md). Skips primitives that already have vertex colours.
4. **Check pictures** through `bg_run.ps1` (`world_view.gd --lit --look-from ... --look-at ...`), from the game's own
   cameras or route points, and against the game's own screenshots where there are any.

`tools/import_finish.ps1` runs steps 2-4 in one go (hidden, low priority):

    & .\tools\import_finish.ps1 -Gltf out\imports\world\<scene>.gltf -From <FM3 scene> [-EnvArgs '--no-sky --sun 9.4,-136.5']
        [-NoAo] [-Views 'name:x,y,z:x,y,z;name2:...']

The pictures go to `out/imports/world/<scene>_look_<name>.png`; logs to `work/finish/`.

## How the viewer draws an import (FM3's techniques)

With `env_from` in the scene's `_track.json` (`world_view.gd` `_import_look`; `FM3_IMPORT_LOOK=0` = off):
- **Opaque surfaces** (`fm3_import.gdshaderinc`): FM3's lightmap formula with the lightmap made up per pixel:
  `albedo x gain x lerp(DarkColor, LightColor, min(1, LightAmbient x ao + n.l x sun visibility))` in gamma space. The
  sun's visibility is Godot's shadow map, the import's own buildings casting (FM3's track has its shadows baked; an
  import has none). FM3's lightmaps are 8-bit, so the sum stops at 1 (Amalfi's / Suzuka's sunlit p90-p99 = 1.00).
- **No albedo gain by default** (`--gain g` / `FM3_IMPORT_GAIN` exist): FM3's textures are not darker than other
  games' (median texture luminance Silverstone 0.38, Suzuka 0.72, New York 0.68 vs Sega GT 0.47, PGR 0.41-0.43), and
  FM3's own frames clip: 5-19 % of pixels at 250+ (Sebring, Silverstone, Laguna Seca, means 94-158). A gain bringing
  the sunlit ground to the import's own game's brightness left London at 55 and Macau at 88: too dull for FM3.
- **Foliage** (extras `fm3_foliage`, green cut-outs): FM3's tree cards: the light of the ground (up . sun) with 30 % of
  the card's own |n.l|, and the game's card-angle alpha fade (`fm3_tree_factor`) with a floor of 0.5.
- **The game's own baked vertex light** (extras `fm3_vlit` + `fm3_vlit_mod` k): FM3's `*_nolm` path (texture x
  lerp(DarkColor, LightColor, vertex light)), the light scaled by k / LightColor so it matches the game's texture x k x
  colour (Sega GT Online FVF 0x1c2: k = 1, D3D MODULATE).
- **Water** (extras `fm3_water` + a normal texture): FM3's sea shader, in the material's own colour for imports.
- **The import's own sky** kept: nodes named `skydome_*` follow the camera; unlit material (`KHR_materials_unlit`).
- **Background**: the donor's haze colour (an import's world ends where its game's did: roofs never seen, the sea's edge).

Switches for tests: `FM3_IMPORT_GAIN`, `FM3_IMPORT_SKY` (x LightAmbient), `FM3_IMPORT_AO=0`, `FM3_IMPORT_AO_K`,
`FM3_IMPORT_FOLIAGE=0`, `FM3_IMPORT_FOLIAGE_OWN`, `FM3_IMPORT_FADE_MIN`, `FM3_VLIT_K`.

## Choosing the FM3 donor

The donor gives the sky, the sun's colour and height, the shade level (LightAmbient), the fog and the exposure curve.
Pick by climate and time of day; check DarkColor / LightColor / LightAmbient / Fog in `out/world/<donor>_track.json`:

| donor | DarkColor | LightColor | LightAmbient | sun elev. | use for |
|---|---|---|---|---|---|
| silverstone | 0.01 | 2.15 | 0.25 | 26.8 | overcast-ish northern Europe (London) |
| amalfi | 0.0 | 1.93 | 0.45 | 38.6 | sunny coast (Macau) |
| suzuka | 0.0 | 2.0 | 0.53 | 34.3 | Japan, hazy (Sega GT course04) |
| sebring | 0.15 | 2.0 | 0.52 | 51.9 | flat, high sun |
| sunsetinfield | -0.11 | 1.3 | 0.37 | | **dusk / dark: not for daylight imports** (it blacked out Sega GT) |

`--sun elev,azim` puts the sun where the import's own sky has it. From a sun model's vertices P (world space):
`c = P.mean(0); elev = degrees(asin(c[1] / |c|)); azim = degrees(atan2(c[0], c[2]))`.
Example (Sega GT: its sun billboard `cs04_amb_sun` at 9.4,
-136.5; azimuth = atan2(x, z) of the direction to the sun). `--no-sky` keeps the import's own dome.

## Lessons that save time on the next game

- **Read the game's own code path, not the data alone.** The decisive steps for PGR3/PGR4 (SCNE), GT4 (draw programs
  selecting texture sets) and FM2 (per-draw vertex shaders holding the UV scales) came from the recomp's code or the
  game's shaders, after guessing from data stalled.
- **Godot limits**: a mesh holds at most 256 surfaces (more are dropped silently, with
  `MAX_MESH_SURFACES` errors in the log): split meshes. The console exe fails under bg_run (error 193): use the GUI exe.
- **Measure against the game** (its screenshots, a capture) and against FM3 tracks rendered by the same viewer:
  region means, histograms, dark / clipped shares. Imports differ in authoring conventions (linear vs gamma light
  values in FM4, x1 vs x2 vertex light, axis handedness): find the convention before tuning.
- **Linear-light games (FM4)**: FM4's shaders compute in linear light and take `sqrt` at the end (every track shader,
  the sky's too). Its textures come out as stored, but every plain number in the light (TrackSettings light values,
  material tints, value / blend maps, the sky's scale) counts as its square root under FM3's gamma formulas: Top Gear's
  light values, its sky (saturation 0.39 -> 0.21), Hockenheim's asphalt blend value (0.44 -> 0.66; it drew black).
  Read the game's own shaders (`tools/fm3_trackshader.py <shader.fxobj> --all` disassembles any Xbox 360 `.fxobj`)
  before tuning anything by eye.
- **Name patterns differ per track, even in one game**: FM4's sky domes are `SKY_TOPG_Skydome_001` at Top Gear and
  `SKY_HOCK_001` at Hockenheim; Sega GT's sky is `cs04_amb_sky` / `c13_sky` with texture names that say nothing
  (`amsora_*`). Match on the most stable part (here the model file names) and check a second track before trusting it.
- **Cameras for checks**: `tools/import_views.py <scene.gltf>` (road textures) or `--ai <track>_NN.geo` (any Forza
  track: FM2 / FM3 / FM4 share the AI line format, FORZA-AILINES.md).
- **An import's own sun**: `import_env.py --keep-sun` keeps it (its baked light agrees with it); without, the donor's.
- **Keep imports apart** (`out/imports`), FM3's paths gated, and check FM3 stays byte-identical.
- **Disk**: a PGR city is ~1 GB of `.bin`; G: is the place for scratch (`work/`), C: is nearly full.
