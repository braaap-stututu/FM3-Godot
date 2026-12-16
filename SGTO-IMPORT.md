# Sega GT Online import test: one track, one car (2026-12-16)

A test of loading **Sega GT Online** (original Xbox, Europe; the user's recompilation in
`..\..\sega GT online\sega_gt_online_recompilation`) into our Godot viewer as glTF: geometry and base textures.
Picked so FM3 has neither: **course04** (a Sega GT original harbour / city circuit with a pit straight, grandstands,
a monorail and towers; its in-game name was not looked up) and the **Jiotto Caspita** (`jiotto_caspita.afs`).
All static decoding of the game's files (no runtime capture). Python + numpy, PIL for the PNGs.

| file | what |
|---|---|
| `tools/sgto_xmx.py` | AFS / xiso readers, the `.xmx` model reader, the Xbox DDS decoder, texture keys |
| `tools/sgto_track.py` | course -> `out/imports/world/sgto_<course>.gltf` (+ `.bin`, `_tex/*.png`) |
| `tools/sgto_car.py` | car -> `out/imports/cars/sgto_<car>.gltf` (+ `.bin`, `_tex/*.png`) |

Reuses `fm2_gltf.py` (subclassed for COLOR_0).

## Regenerate

    cd frame-ir
    python tools/sgto_track.py     # --course course04 (default), --tile 200; ~3 s
    python tools/sgto_car.py       # --car jiotto_caspita --model 01a_all --colour 0 (defaults; --paint r,g,b overrides); ~1 s

Input: the afs files the recomp keeps extracted in `sega GT online\release\cache\xbox-utility\afs\` (239 archives);
if one is missing it is read from `Sega GT Online (Europe).xiso.iso` (`sgto_xmx.read_xiso`, the disc filesystem as the
recomp's `tools\export_all_textures.py` walks it). Each afs's zips are extracted once into `work\sgto\<afs>\<zip>\`.
Any other course / car: `--course course10`, `--car s600` (not checked).

Check pictures (bg_run.ps1 + world_view.gd, 1600x900):
- `out/imports/world/sgto_course04_check.png` (`--textured`, look-from -500,180,-350 at -150,0,-50): the whole circuit, towers,
  grandstands, sky dome, sea
- `out/imports/world/sgto_course04_low.png` (`--textured`, 100,12,-120 at -300,4,-90): the pit lane; the sign text reads the
  right way round (this is how the axes were settled, below)
- `out/imports/world/sgto_course04_top.png` (`--textured`, -100,1100,-99 at -100,0,-100): from above
- `out/imports/cars/sgto_jiotto_caspita_check.png` (`--lit`, 3.6,1.8,-4.2 at 0,0.5,0, FM2-IMPORT's car camera), `..._check_rear.png`
  (-3,1.4,4.6), and the FM3 export of `ACU_15_ARX01b_08` from the same camera, `..._check_fm3ref.png`: same place,
  orientation and size.

## Import another course / car (2026-12-17)

    python tools/sgto_track.py --course course13                     # ~3 s (any courseNN in the recomp's afs cache)
    python tools/import_views.py out/imports/world/sgto_course13.gltf --n 4      # check cameras along the road
    & .\tools\import_finish.ps1 -Gltf out\imports\world\sgto_course13.gltf -From sebring -EnvArgs '--no-sky --sun 80,54' -Views '<from import_views>'
    python tools/sgto_car.py --car dom_zero                          # ~1 s (any <car>.afs)

- **The course's sky and sun** are found by the model file names: `*_sky.xmx` (course04 `cs04_amb_sky`, course13 `c13_sky`;
  texture names vary: `amsora_day01a`, *sora* = sky) becomes the `skydome_*` node; `*_sun*.xmx` (billboards) are left out.
  For `--sun`, the sun model's centre gives the direction: course04 9.4 / -136.5, course13 80.0 / 54.0 (elevation /
  azimuth = asin(y / r), atan2(x, z)); print it with the snippet in IMPORTING.md.
- **Donor by look**: course04 (a Japanese harbour, low evening sun) suzuka; course13 (an American speedway with an infield,
  noon) sebring.
- **Roads** for `import_views.py`: texture names `road_*` (course04) or `ame_romen_*` (course13; *romen* = road surface).
- **A car's factory paint**: `sgto_car.MODEL_ID` needs the game's model number: search the recomp's
  `src/qol/factory_paints_data.inc` for the maker's colour names, each line ends `pid N (m=<model> c=<colour>)`
  (Dome: "Dome Silver Metallic", m=18). Without it the paint is a dark-red placeholder (`--paint r,g,b` overrides).
- **Several models for one name**: dom_zero's archive holds `dom_zero_01a_all` and a near copy `dom_zoro_01a_all`; the tool
  takes the one named after the archive.
- Results: course13 266 models, 2,137 draws (2,097 prelit), 33,662 triangles, sky + sun found, pictures
  `out/imports/world/sgto_course13_look_v00..03.png`. Dome Zero: 10,179 triangles, 17 materials, 7 textures, silver
  (0.698, 0.718, 0.678), `out/imports/cars/sgto_dom_zero_check.png`.

## Results

- **course04**: 497 models in `xmx_course04.zip`, 439 used, 2,219 draws, 57,357 triangles, 79,733 vertices
  (1,857 draws FVF 0x112, 362 FVF 0x1c2), 211 materials, 201 textures (all 2,180 textured draws resolved, archive
  0x01f), 975 meshes (per material per 200 m tile). Track bounds (glTF = game, metres, sky dome / sea / far city
  left out) about x -1023..1025, y -25..236, z -545..427; the sky dome is r 1,938 m.
  Strip order agrees with the decoded vertex normals on 99.76 % of 54,116 triangles (the rest are flipped to agree).
- **Jiotto Caspita** (`jio_casp_01a_all.xmx`): 11,803 triangles, 13 materials, 5 textures (casp_texall, casp_tire,
  casp_cltip, casp_ami, casp_wheel01a_t11), bounds x +-1.021, y 0.01..1.094, z +-2.26 m (the real car about
  4.3 x 1.96 x 1.0 m; FM3's ARX-01b export: +-1.01, -0.32..1.03, +-2.3). Strip order agrees with the normals on
  99.86 %.

## AFS archives (`afs\*.afs`)

`AFS\0`, u32 count, count x (u32 offset, u32 size), then (u32 offset, u32 size) of a name table of count x 48 bytes
(32-byte name + dates). Every entry is a plain-Deflate zip:
- `pic_<x>.zip`: DDS textures; `xmx_<x>.zip`: models (`.xmx`); `col_<x>.zip`: collision (`.col`, not read);
  `svi_<x>.zip`: shadow volumes (not read).
- Courses: `courseNN.afs` (forward) / `courseNNr.afs` (reverse layouts, own models and textures), with
  `xmx_<c>_low` (a low model), `xmx_<c>_mirr` (the mirror's view), `xmx_<c>_hs*`; not used.
- Cars: `<car>.afs` = pic / svi / xmx. Car model files `<maker>_<car>_01a_all` (the whole car, wheels in place),
  `_01a_body` / `_02a_body` / `_03a_body` (LODs: 7,172 / 4,941 / 2,363 vertices), wheels `_w01a_fl..rr` / `_w03a_*` in
  wheel space (radius 0.316 m), lamps `_lh01a..04a`, the number plate `_zekken`, wing, shadow `_kage_*`.

## `.xmx` model (`'LDMX' 'XOBX' u32 0x00050000 u32 size`)

Every offset is from file offset 0x10. Tags are four characters stored reversed (`LEDM` = MDEL, `RTAM` = MATR,
`MNXT` = TXNM, `VPRG` = GRPV, `XTRV` = VRTX, `XDNI` = INDX).
- `LEDM` header at 0x10: +0x1c f32 centre[3] (+ radius), +0x28 u32 material count, +0x2c u32 offset of the material
  records, +0x30 u32 total vertices.
- Material records, **0xE8 bytes** each (after `RTAM`): +4 u32 flags (`0x99xx`, high bits vary), +0xc f32 centre[3],
  +0x1c three ARGB words, f32 power, +0x34 f32 RGBA x 4 (diffuse, ambient, specular, emissive), f32 power, +0x78 u32
  draw count, u32 draw-record offset, 2 u32 (counts), u32 4, u32 0, then **4 texture stages x 5 words**:
  u32 texture key, u32 stage flags, f32, 0, 0.
- `MNXT` is empty in every file seen; `VPRG` draw records, **0x48 bytes**: +0 u32 0x18c / 0x180 / 0x10c / 0x100 (not
  decoded), +8 u32 vertex count, +0x10 u32 vertex offset, +0x28 u32 **FVF**, +0x2c u32 stride, +0x40 u32 index offset,
  +0x44 u32 index count. Index data (`XDNI`) are u16 **triangle strips** (degenerate joins); every index is below
  the draw's vertex count (checked on all 518 files of course04 + the car).
- Vertex formats (D3D FVF): **0x112** (24 bytes) position f32[3], normal NORMPACKED3 (x 11, y 11, z 10 bits signed),
  UV f32[2] (lit models: cars, most track pieces); **0x1c2** (28) position, diffuse ARGB (baked vertex light, mean
  0.46), specular ARGB, UV (prelit track pieces). Written as COLOR_0 (the viewer multiplies the albedo by it).
- **Axes**: right-handed, y up. Verified by the sign text (MOTOROLA / pit boards): with z negated (as for a D3D
  left-handed space) it read mirrored, unchanged it reads correctly. Track: metres (pit building, lamp posts 12 m,
  palms 30 m). Cars: **decimetres**, nose towards **+z** (the exhausts, number plate and wing are at -z):
  glTF = (-x, y, -z) x 0.1, a half turn without a mirror.
- **Winding**: the strip's triangles (odd ones swapped) are counter-clockwise fronts in that space, as glTF; checked
  against the decoded normals (99.8 %) and the few that disagree are flipped.

## Textures

- **Texture key** (a stage's first word): `archive << 20 | (1 + index)`, index into the pic zip's DDS names **sorted
  byte-wise** (uppercase first; the zip's own order is not sorted on every course). Archive 0x01f = course04,
  0x087 = jiotto_caspita, 0x084 = course13 (checked against the recomp's `pack_hd_textures.py`, which names keys and
  files: 0x01f000e4 = road_01_M, 0x0840003f = ame_romen_j0_M, 0x08400073 = c02_ovl_allshiba1_M in course13).
- The base texture: the first stage whose flags have 0x8000 and none of 0x0e00; stages with 0x0e00 (0x8e70 / 0x8e73
  / 0x8e90 / 0x8ae40 / 0x8ae70) bind the environment / specular cube (`ET3render`, `ET4render_spec` on the cars).
  0x9100 on the wheels is a second (blur) wheel texture, not used.
- DDS (`sgto_xmx.decode_dds`, as the recomp's `export_all_textures.py`): DXT1/3/5 as stored (linear blocks), 32 / 16 /
  8 bpp Morton-swizzled. Written as PNG (RGB, or RGBA when the alpha is used), at most 1024 px (all are smaller).
- **Alpha**: only on materials with flag bits **0x10040** (course04: 0x99x0 / 0x1990x / 0x1940 with alpha textures in
  nearly every draw; 0x9902 / 0x9904 draws with alpha textures used it as a window / gloss mask: shown as cut-outs it
  speckled the towers) -> MASK when > 1 % of texels have alpha < 128, else BLEND; materials with diffuse alpha < 1
  (car glass 0.45 / 0.8) BLEND.
- **Car paint**: the body material is white, untextured, with the cube stages: the game colours it at run time from its
  paint table in `default.xbe` (`sgto_car.game_paint`, 2026-12-16; read as the recomp's `src/qol/factory_paints.cpp` does:
  u8 colour count at VA 0x40c648 + model, u32 pointer at 0x40c388 + 4 x model to u16 paint ids, 0x1c-byte entries at
  0x406388: ambient, **diffuse**, specular as D3DCOLOR B, G, R, A, then floats). The Caspita is model 41 with one colour, paint
  202: diffuse (140, 140, 140), a silver (the recomp's own "enhanced" table calls it Caspita Silver Metallic, 0x989BA0; the
  original value is used here). `--colour`, `--model-id` (other cars: `MODEL_ID` in sgto_car.py has only the Caspita),
  `--paint` overrides. Check picture `out/imports/cars/sgto_jiotto_caspita_check_paint.png` (silver; the old `_check.png` had
  the dark-red placeholder).

## Left out / open

- Course **props in their own space** (`cs04_parts_tree01..05`, palms `yashi*`, lamp posts `gaitou*`) and the
  helicopter: their placements were not found (not in the xmx zip; maybe `coursepos.afs` (`cd0NN.dat`, `cw0NN.dat`)
  or the game code). The **projected shadow decals** (`04_shadows_*`, `col_*_kage`) and sun billboards are skipped.
- Not read: collision (`col`), shadow volumes (`svi`), the `_low` / `_mirr` / `_hs` models, the reverse layout
  (`course04r.afs`), the draw-record word +0 and the material's second ARGB / power (specular).
- The vertex light (FVF 0x1c2) is used as is (mean 0.46); whether the game doubles it (modulate 2x) was not checked
  against the recomp's pictures.
- The in-game course name; only course04 and one car were built and looked at.

## FM3 look (2026-12-17)

`python tools/import_env.py out/imports/world/sgto_course04.gltf --from suzuka --no-sky --sun 9.4,-136.5`, then
`tools/import_ao.py` (IMPORTING.md). The course's own sky dome is kept (`skydome_sgto_amb_sky01`, unlit; the texture
name starts with `amb_sky`); the sun goes where the game's sun billboard is (`cs04_amb_sun`: elevation 9.4, azimuth
-136.5). Prelit draws (FVF 0x1c2) get their own materials (`*_vl`, extras `fm3_vlit`, `fm3_vlit_mod` 1: D3D MODULATE,
texture x colour; not checked against a game frame of this course) and are drawn by FM3's vertex-lit shader; the lit
draws (0x112) by the import shader with the AO bake (160 materials). Sunset Infield as the donor blacked the scene out
(its DarkColor -0.11, LightColor 1.3, a dusk fog): Suzuka's daylight values instead. Picture
`out/imports/world/sgto_course04_look_8.png`.
