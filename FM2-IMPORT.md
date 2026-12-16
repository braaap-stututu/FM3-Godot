# FM2 import test: one track, one car (2026-12-16)

A test of loading **Forza Motorsport 2** (Xbox 360) files into our Godot viewer: Laguna Seca and the Acura NSX
(`acu_42_nsx_02`) as glTF, geometry and base textures. All big-endian. Tools (Python + numpy, PIL for PNGs):

| file | what |
|---|---|
| `tools/fm2_rmb.py` | track model reader (`<track>out.NNNNN.rmb.bin`) |
| `tools/fm2_track.py` | track -> `out/world/<track>_fm2.gltf` (+ `.bin`, `_tex/*.png`) |
| `tools/fm2_car.py` | car -> `out/imports/cars/fm2_<car>.gltf` (+ `.bin`, `_tex/*.png`) |
| `tools/fm2_gltf.py` | the small glTF writer both use |

Reuses `fm3_tex.py` (BIX0 / CAFF / `.xds` decoding, unchanged) and `fir_xenos` only for research.

## Regenerate

    cd frame-ir
    python tools/fm2_track.py      # --media "G:\racing games\FM2\game\Media" --track LagunaSeca --ribbon 0 (defaults); ~15 s
    python tools/fm2_car.py        # --car acu_42_nsx_02 --lod 1 (defaults); ~5 s

Each extracts its zip once into `work\fm2\<name>\` (plain Deflate, `zipfile`). Check pictures (bg_run.ps1 + world_view.gd
`--lit`): `out/imports/world/lagunaseca_fm2_check.png` (look-from -250,80,60 at -386,-3,-50), `..._check_low.png`
(-330,8,-70 at -400,0,-40); `out/imports/cars/fm2_acu_42_nsx_02_check.png` (3.6,1.8,-4.2 at 0,0.5,0) and the FM3 export of
the same car from the same camera, `..._check_fm3ref.png`: same size, place and orientation.

Results: Laguna Seca 3,159 of 3,243 models (the rest are empty 1.5 KB files), 5,776 draws, 1.19 M triangles, 312
materials, bounds x -984..1501, z -1313..1090 (glTF), 1,290 meshes (per base texture per 200 m tile). NSX: 27 parts,
90 meshes (LOD 1), 18,520 triangles, bounds +-0.95 x -0.04..1.15 x +-2.24 m (FM3's: +-0.95, 1.147, +-2.24).

## Track models: `.rmb.bin` (CAFF "rendergraph 30.06.06.0036")

- **CAFF header** as FM3's (`CAFF21.11.05.0034`): section records of 0x28 bytes from 0x50 (name 8 bytes, size at
  +0x10), the sections back to back from 0x190 in record order: `.gpu` (vertex / index buffers, then shader
  microcode), `.data` (a serialized object: "rendergraph" + version, u32 7, bounds at +0x24 = radius, centre[3],
  half extents[3]; a 3x4 identity at +0x50 on every model; texture slots; D3D objects; the shaders with their D3DX
  constant tables (`c_uvAtlas`, `c_lightMapDarkColour`, `s_sampler0/1`, ...); the material names `shader_<max material>`;
  relocation lists), `.stream` (the draw list). Empty models have no `.gpu`.
- **`.stream`**: u32 header size (0x24) + 8 words, then commands `u16 size, u8 op, u8 0, payload`:
  - `01` draw: u32 primitive (4 = triangle list: the only one on this track), u32 index count, u32 index-buffer object
  - `2e` u32 patch, u32 vertex-buffer object, u32 0x10000 (colour pass; 0 = depth pass), u32 0, u32 shader object
  - `2d` textures: u32 patch, u32 `n << 16 | m`, then n + m pairs (u32 index into the model's `.pvs` texture list,
    u32 `sampler << 16 | k`). With m = 2 the two first pairs are 12 and 13: global textures (outside the model's list):
    the sun's shadow maps (s_shadowMapFar0 / Near0 in the road shaders), not the grain. k is **not** base vs lightmap (varies by shader); the base is found by the `.pvs` flags (below)
  - `03` / `06` vertex / pixel constants (u32 0, u32 `register << 16 | count`, vec4s; VS c64 = (1, 0, 0, 1) always);
    `16` conditional branch (two stream targets), `19` jump; `0c`, `0d`, `1a`, `08`, `05`, `15`, `1d`, `20`, `5c` states
  - a draw may follow two branches with different `2d` sets (roads: full set or lightmap only): the longest is used
- **Buffers**: the vertex-buffer object in `.data` = u32 stride, u32 self, u32 `.gpu` offset, u32 size. Index-buffer
  objects are empty in the file: their `.gpu` offset / size are in a relocation list (u32 object, u32 offset, u32 size,
  u32 1 = 16-bit), found by searching `.data` for the object's offset with size = count x 2.
- **World space**: every model is world-space; no instancing on this track (the `.pvs` has no placements).
  glTF = game with z negated; the game's triangle order is reversed for glTF's counter-clockwise fronts (so the
  rebuilt face normals point up on the terrain).
- **Vertex layouts** (from the data; the vertex shaders' fetch code was not found: the VS microcode in `.gpu` did not
  disassemble):

  | stride | layout | count of draws |
  |---|---|---|
  | 12 | position f32[3] | 20 |
  | 16 | position, UV0 (12) | 15 |
  | 20 | position, UV0 (12), UV1 (16) | 1,396 |
  | 24 | position, normal? (12), UV0 (16), UV1 (20) | 4,264 |
  | 28 | position, colour? (12), normal? (16), UV0 (20), UV1 (24) | 86 |
  | 32 | as 28 + 4 bytes | 2 |

  UVs: 2 x s16 / 32768 (props span 0..1 of their texture). UV1 = the lightmap coordinate (its U is often negative:
  the `.pvs` lightmap rectangles have a negative x scale). The word at 12 / 16 decodes as a 10:10:10 normal (x low;
  |cos| 0.83 against face normals) but its sign / axes disagree with the faces on the terrain: **not used**, normals
  are rebuilt from the faces.

## Placements: `.pvs` version 11 (`Ribbon_00\lagunaseca_00.pvs`)

`FPVS`, u32 11, u32 ?, u32 0x19, u32 73 (cells?) + visibility lists (u32 n + u16[n]; not read); the **texture table**
(found by its first records, as FM3's): u32 count (2,850) + 28-byte records: u32 id (= `_0x<id>.bix` / `.bin`), u32
index (sequential for the 776 whole textures; the atlas records repeat 776), f32 scale x / y, offset x / y (lightmap
rectangle; scale -0.0625 / 0.0625 or 1/512), u32 flags (**0 / 1 / 4 whole texture, 8 / 9 / 12 lightmap**); then u32
model count (3,243) + per model: u32 n + u32[n] texture-table indices (the `2d` pairs index this list) + 52 bytes (u32
flags `01ff0004` etc., f32 (1, 1, 1, 0, -0, -0, -0) on every model, 5 words). After that a short list (6 indices,
770..775: the sky's textures?) and the end. No instance table (FM3's 56-byte records do not exist here).

**Base texture** of a draw: the first bound texture whose table flags are 0 / 1 / 4, that has a file, and is not a
one-channel format (DXT5A 59 / DXN 49 / L8 2: masks); else a flat grey material (54 draws).

## Textures

`_0x<id>.bix` + `_B.bix` (BIX0, as FM3) and `_0x<id>.bin` (CAFF with one texture record, as FM3): `fm3_tex.load_bix`
/ `load_caff_texture` + `decode_stx` decode them unchanged. Formats seen: DXT1, DXT5, DXT5A (lightmaps and masks).
Written as PNG (RGB, RGBA when > 1 % of texels have alpha < 128; those materials MASK + double-sided), at most
1024 px.

## Lightmaps, shaders, terrain (2026-12-16)

`fm2_track.py` now lights the track by its own lightmaps (`--no-lightmaps`: as before). Check pictures (same cameras,
the old ones kept): `out/imports/world/lagunaseca_fm2_check_lm.png`, `..._check_low_lm.png` (rows 200-900: luminance std 37.7 ->
55.1 and 45.1 -> 57.8, Laplacian sharpness 21.3 -> 24.2 and 16.1 -> 36.2 in the low view).

- **Pixel shaders disassembled**: the microcode sits at the end of `.gpu`; `fir_disasm.disasm` decodes it (words read
  little-endian, found by scanning for a program of the size in the `.data` header after `ps_3_0`; CTAB just before
  gives the registers). The lightmapped prop shader (2 samplers): `lmUV = UV1 x |c_uvAtlas.xy| + |c_uvAtlas.zw|` (c168 /
  c169; abs: the .pvs rectangles' negative x scale is only a sign), colour = **2** x albedo x lerp(c_lightMapDarkColour
  c184, c_lightMapLightColour c185, lightmap), then fog (c114). Terrain (`OuterTerrain*`, 4 samplers): s0 lightmap and
  s1 a one-channel mask, both at UV1; s2 layer A at `c_place2d_1_Mtx` x UV0, s3 layer B at `c_place2d_2_Mtx` x UV0;
  colour = 2 x lit x lerp(B, A, mask). The `2d` pairs' low half is the texture coordinate (interpolator) index.
- **Lightmap entries** (.pvs flags): 12 = own `_0x<id>.bix` (128..512 px), 8 = own CAFF `.bin` (64 px), 9 = only a
  tile in the `.stx.bin` atlases (19 x 512 x 512 DXT5A; 32 x 32 / 32 x 16 tiles on a 48-texel grid, rectangle =
  (|sx|, sy, ox, oy) x 512, not mirrored: the 1,394 own pictures box-filtered match their tiles, mean |diff| 2.9).
  Several atlases fill at once: `assign_atlases` (as fm3_tex.stx_assign; 1,217 of 1,219 checkable entries right).
  Own lightmaps take UV1 as is with a repeating sampler (UV1 goes negative, continuous across 0: the game wraps); tiles
  clamp into their padding. One- / two-texel tiles (27 decals) at their centre. Each draw binds one lightmap.
- **Export**: lightmaps packed into `lmpage_NN.png` (4096 wide, grey as RGB), 494 tiled ones as `lm_*.png`; materials
  per (base texture, lightmap page), `occlusionTexture` on TEXCOORD_1 as our FM3 scenes; `lagunaseca_fm2_track.json`
  = TrackSettings.xml DarkColor / LightColor **x 2** (the shader's factor), so the viewer's `--lit` fm3_baked gives the
  game's formula. 5,446 of 5,776 draws lit; 50 with a black lightmap (the river: its shader does not light by it) unlit.
- **Terrain tiling**: op `05` loads VS constants from `.data` (c36 / c72 = the place2d matrices, rows (s, 0, 0, o),
  (0, s, 0, o), on the raw s16 UV0: OuterTerrain 1/256 - 0.5, 3/1024 - 1, i.e. ~15 m repeats instead of ~1 km);
  matched in stream order when the counts agree (`fm2_rmb.place_matrices`): 172 draws, 5 more by the same texture.
- **Second layer**: the 175 terrain draws with own lightmaps get B folded into an RGB lightmap (`blend_lightmap`: x =
  (lit x r - dark) / (light - dark), r = lerp(mean B, mean A, mask) / mean A; the viewer's baked shader has one albedo).
  `--no-blend`, `--no-place` turn these off.

## Car: `.carbin` (ModelSettings 713 / 714)

Unlike FM3 (per-part vertex buffers), **all vertices are in two pools after the last part** and the parts point
nowhere into them:

- **Part**: u32 713 (version), f32 origin[3], min[3], max[3] (min = -max), f32 1.0, f32[3], ... u32 0x35, u8 1,
  u32 1, then the name (u32 length + ASCII), then a vertex-buffer header with no data: u32 2, u32 1 (flags), u32 0
  (count), u32 60 (stride); u32 1, u32 mesh count, meshes. 27 parts on the NSX (body, hooda, trunk, bumpers, skirts,
  lights, glass `lexan*`, seats, steering wheel, interior, mirrors, wing, exhaust).
- **Mesh**: u32 1, u32 3, material name, u32 primitive (6 = strip, 0xFFFF restart), u32 LOD (1..5; no LOD 0 in FM2's
  single carbin), u32 3, u32 index count, u32 index size (2), indices (part-local).
- **Pools**: u32 2, u32 1, u32 count, u32 60, u32 0xDECAF, data; then u32 0xDECAF?, the second pool. 4,063 + 15,424
  = 19,487 vertices = the sum of the parts' vertex counts (largest index + 1). File read to 4 bytes from its end.
- **Which range is which part**: not in the file order (lexanRTL, lexanLTL, then trunk ...). `fm2_car.py` finds it by
  fitting: the ordering in which each part's vertices (xyz * w) lie inside its own half-extents and the ranges cover
  the pool exactly (depth-first search; one solution on the NSX). The real index is probably the draw lists at
  the file start (u32 4, 4, 5, 12, then `part << 16 | mesh` entries; not decoded). **To check on more cars.**
- **Vertex, 60 bytes**: 0 half4 position (car space = origin + xyz * w, as FM3); 8 UV0 = 2 x u16, `(v - 32768) /
  1310.72` (signed-normalised x 25, wrapped: verified by drawing the body's UV wireframe over `nodamage.xds`: it lands
  on the livery's outlines); 12 zero (UV1 unused); 16 normal 11:11:10 (x low, as FM3's car vertex; |cos| 0.95, and the
  strips' own winding agrees with it on 99 %: no reversal needed); 20 damage (11:11:10, 0x3FF = still, as FM3);
  24..59 not decoded (FM3 has baked light, bitangent there).
- **Car space** = FM3's (no axis flip): headlights at z -1.75 in both games' exports.
- **Textures** (`.xds`, `fm3_tex.load_xds` unchanged): `nodamage` 1024 DXT5 (the livery and details), `Lights` 512
  DXT5, `damage`, `damagelights`, `nodamageuncomp` (2048 ARGB, a source copy). Materials: glass names as coloured
  blends, frame / black / plastic / chrome / grille as flat colours (the values of our FM3 export of this car),
  tail / reverse lights and reflectors on `Lights`, everything else on `nodamage`.

## Missing / approximated

- **Track**: lightmaps and the terrain's two layers (above), but layer B only as its mean colour, through the
  lightmap; other shaders still one base texture per draw (roads: colour x grain since 2026-12-16, below; their rubber mask
  not applied); terrain draws
  whose place2d matrices were not matched keep UV0 as is (blurry patches); some concrete walls / tyre walls come out
  dark (lightmap ~0.2: maybe a mirrored or shared lightmap, unchecked); atlas tiles used past their padding are
  clamped (the game reads the neighbour); no reference picture from the game to compare against; the decoded vertex word at 12 / 16 is ignored (normals rebuilt); the sky dome since 2026-12-16 (below); no other ribbons, no crowd / `CollObjs.xml` / `.col`.
- **Car**: LOD 1 only (FM2's best); no wheels, brakes, driver or cockpit (not in the car zip: FM2 keeps wheels
  elsewhere); no paint colour / livery system, no damage; part-to-pool assignment by fitting (above); glass and
  trim colours taken from FM3, not from FM2's shaders.
- Not loaded: shader microcode (VS fetch layouts would settle the vertex formats), `.stream` render states.

**State, 2026-12-16 (checked by eye, `out/imports/world/lagunaseca_fm2_check_lm.png` against `_check.png`):** the lightmaps bring the tree
shadows and the slopes' light, but several terrain pieces show as dark or smeared rectangles (unmatched tiling matrices or other
shaders) and some walls are too dark: not yet better everywhere than the unlit export. `--no-lightmaps` / `--no-blend` / `--no-place`
give the earlier looks.

## In the live race: a body swap (2026-12-16)

`FM3_CAR_SWAP=<the game's car>=<model in out/cars>[,...]` (lowercase; world_view.gd `_swap_body`): a library car's body parts
(`carbin_*`) are replaced by another model's meshes in the same car space, keeping the library car's wheels, brakes and cockpit and
the stream's matrices. `FM3_CAR_SWAP=acu_rsxtypes_02=fm2_acu_42_nsx_02` puts this NSX in place of the player's RSX: checked frozen in the
chase view on Suzuka (`out/live/tracks/sw_pair.png`: the game, ours, ours swapped), 94 parts replaced by 27, livery and lights as
exported. The model's own materials are used; the names it shares with FM3's (glass, chrome, ...) take our car shaders.

## The track in the live race, and its axes (2026-12-16)

- **Axes fixed:** FM2's model files hold z already as glTF has it (-game z). FM2's and FM3's AI lines
  (`Media/AI/Tracks/lagunaseca_00.geo`) are the same points to the millimetre (same world), and unflipped the track's surface lies on
  FM3's line at its height (median 0.01 m). The export flipped z, so the scene was a mirror image; now neither flipped nor rewound.
- **`FM3_TRACK_SWAP=<the game's track>=<scene>`** (world_view.gd `_live_track`): another scene for the game's track, e.g.
  `lagunaseca=lagunaseca_fm2`; the viewer also makes a camera now for a scene without one when live (it quit before). Checked frozen
  in the chase view (`out/live/tracks/ts3_pair.png`): FM3's race on FM2's Laguna Seca, the cars on the road at the start straight.
- Left: the roads' own textures (a flat sand colour now), the sky dome, the lightmaps' dark rectangles (above).

## Roads and sky (2026-12-16)

Check pictures (`--lit`): `out/imports/world/lagunaseca_fm2_check_road_b.png` is the start straight in the live picture's direction
(look-from -364.7,4.5,-254.4 at -324.8,1.5,-323.4, about 1.5 m above FM3's AI line). `..._check_road.png` looks the other
way (from the AI line's start -354.7,3.1,-271.7 at -384.6,4.6,-220.0). `..._check_road_hi.png` uses the old high camera
(-250,80,60 at -386,-3,-50). `..._check_road_hi_noblend.png` is the same view from a `--no-blend` export: the dark
rectangles stay (see below).

- **Roads** (`road_grain`, `save_road_texture`; `--no-road` gives the old export). The road shaders are `shader_Road_*`,
  `Shoulder_*` and `Rumblestrip_*`. Their pixel shader was disassembled from model 168's `.gpu` with `fir_disasm` (0x30c
  bytes at `.gpu` 0x560). They bind:
  - s0 / s1: the shadow maps;
  - s2: the lightmap (at `c_uvAtlas` c170);
  - a near-flat colour texture: 0x10f (32 px, mean 0.66) or 0xbe (128 px, mean 0.5), std ~2. This is why the road was a
    flat sand colour once lit warm;
  - right after it, **the grain**: 0xbf, a 512 px DXT5A noise, `.pvs` flags **20**;
  - a rubber mask at UV0 (the racing line's streaks: 0x15b, 0x72e ...);
  - a second noise, 0xc1.

  Colour = colour x grain (`mad r1 = t3 x t4`). For the grain's coordinate, the model's `.data` holds two place2d
  matrices for the op-05 loads (c72 / c76). One is (0.00938, 0, 0, 0.2; 0, 0.00938, 0, 0.2; 0, 0, 0.0156, 0). The other
  is world-planar: rows (0.3, 0, 0, 0.5), (0, 0, -0.3, 0.5) on the position, so u = 0.3 x + 0.5 and v = -0.3 z + 0.5
  (a 3.3 m repeat). `place_matrices` missed both: the 0.3 matrix takes its v from z, and with only one of the two matched,
  the count check dropped them.
  Export: the draw's UV0 becomes that world-planar coordinate, and its texture `<colour>_<grain>.png` = mean colour x grain
  (grey asphalt, mean 0.42 / 0.32). Materials are `fm2_<colour>_road*` and meshes `tile_*_road*`; 115 draws. The road is
  now grey with its grain (`check_road_b.png`). Which of the two matrices belongs to 0xbf and which to 0xc1 is not
  settled; 0xbf at 0.3 / m looks right.
  Not applied: the rubber mask (per draw at UV0: the darker racing line), the second noise (0.45 x 0xc1 + 0.55 x (1 -
  rubber): a specular term?), the per-draw `c5` (PS reg 5: 1.2 / 0.8, a brightness?), and the shadow maps.
- **Sky dome** (`export_sky`, `--no-sky`), from `lagunasecaout.sky.rmb.bin`:
  - One 16-byte vertex buffer: position, then a u16 UV pair at 12 = value / 16384 (fm2_rmb's s16 / 32768, x 2).
  - Five draws, `shader_sky_cap` and `sky1..4`: a 1294 m dome round the origin, y -75..337.
  - Draw k binds entry k of the **`.pvs` sky list**: after the models come zero words, then u32 n and n texture-table
    indices (`read_pvs` 'sky'). On Laguna Seca these are 770..775: id b1d (the cap, 1024 px), b1e..b21 (the four
    panorama panels, 512 x 1024 DXT5, the alpha a gain) and b22 (the sun's star, DXT5A).
  - Not exported: b22's 4-vertex quad and the stride-12 occlusion mesh.

  The dome is written as FM3's is (fm3_track_export): nodes `skydome_<k>` at the origin, which the viewer keeps on its
  camera (its log says "5 sky dome meshes"). The vertices are raised by SkyboxHeightOffset (5 m). Materials are unlit
  RGBA with a clamped sampler and extras `fm3_sky_scale` 1 (FM2 has no skyScale) and `fm3_sky_alpha` = skyGain 0.08.
  The viewer draws them with its fm3_sky shader (the static renderer's sky class).
- **Dark rectangles on the terrain**: fixed later the same day (next section). The `cndgt` reading above was a red herring.

## Terrain lightmaps against FM3, and cut-outs (2026-12-16)

The reference is FM3's own Laguna Seca. Both games share the world (same AI line), and `out/world/lagunaseca.gltf` is
lit by FM3's lightmaps. Its lightmap value was sampled at 7.9 M points (4 per lightmapped triangle) into 2 m x 2 m x 2 m
cells. Each FM2 draw's lightmap was then sampled at the same points under each coordinate variant, and the two were
correlated per draw.

- Atlas-tile draws (word 20 = UV1) correlate at a median **0.56**: the method works. Draws with their own lightmap (flags
  12 / 8) gave about 0 under every variant of word 20 (as is, -u, -v, -u-v, swap, abs, x2, x0.5, u16, clamp) and at
  word 16.
- **The cause: the terrain keeps its lightmap coordinate in the word at 12** (as an s16 pair it spans 0..1 in both axes).
  fm2_rmb read that word as a 10:10:10 "normal", which explains the old "|cos| 0.83, disagrees on the terrain". Plotting
  FM3's values in word-20 space showed a thin line across the lightmap, so the old export stretched one row of texels
  over each piece: the dark / smeared rectangles. At word 12 the own-lightmap draws whose word 12 spans 0..1 correlate
  at **0.72** (119 draws; 0.00 at word 20).
  Rule (`fm2_track.lightmap_source`; fm2_rmb keeps the word as `w12`): an own lightmap on stride 24 whose word 12 lies in
  0..1 and spans more than 0.3 in u and v takes word 12. That is 277 draws, 138 of them the OuterTerrain shader's 174
  stride-24 draws. `--lm-word20` restores the old behaviour.
- Pictures from the high camera: block luminance (80 x 32 blocks, rows 250-900) against FM3's render correlates **0.185 ->
  0.499**, and blocks more than 60 darker than FM3 drop 160 -> 95. Files: `out/imports/world/lagunaseca_fm2_check_lmfix_hi.png`
  (FM2 now), `..._check_lmfix_fm3ref_hi.png` (FM3's scene, same camera), `..._check_road_hi.png` (FM2 before).
- Still open: the other 1,241 own-lightmap draws on stride 24 (objects) match at neither word (best: word 16, 0.14).
  Their layout is unknown, and some may simply differ from FM3's models. A few terrain pieces stay dark (the 35
  OuterTerrain draws whose word 12 is not in 0..1). The layer UV of the terrain (word 16 now; word 20 would give
  15 m repeats instead of 22) is unchecked.
- **Cut-outs / floating pieces**: the pieces floating above the start straight were the start bridge and the pagoda,
  drawn as alpha cut-outs because their DXT5 textures carry a low alpha (the pagoda's 0x2d: mean 50) that is not an
  opacity. The stream says which draws alpha-test: op `0c` render state **0x150 = 1** (alpha test on), 0x154 = 0x97
  (its reference); fences, flags and trees set it, the bridge and the pagoda's body do not. `fm2_rmb` records it per
  draw (`atest`), and `fm2_track` makes a draw without it opaque (`OPAQUE` flag in the group key; `--alpha-any` restores
  the old behaviour). The start view is `out/imports/world/lagunaseca_fm2_check_lmfix_start.png`; FM3's from the same camera is
  `..._check_lmfix_fm3ref_start.png`. Bridge and pagoda are solid now. The bridge's banner shows a blurry texture (0xc5),
  not FM3's signs: its base texture choice is unchecked, as with the mainbarriers' concrete above.

## A car FM3 does not have: Chrysler ME Four-Twelve (2026-12-16)

`python tools/fm2_car.py --car chr_me412_05` -> `out/imports/cars/fm2_chr_me412_05.gltf`: 25 parts, 66 meshes, 19,857 triangles, bounds
+-1.00 x -0.05..1.05 x -2.39..2.30 m (the real car about 4.6 x 2.0 m). Check pictures `out/imports/cars/fm2_chr_me412_05_check.png` (front)
and `..._check_rear.png`: body, glass, cockpit, both wings (the race kit's and the stock one are both drawn), no wheels, no paint.

- **Part headers are not always before their names.** On this car the eight glass pieces' headers (713, origin, bounds) sit inside
  the previous parts' data, more than 0x800 bytes before the name. `find_headers` now collects every header in the file (any byte
  offset) and the k-th part takes the k-th one (25 headers, 25 parts; the NSX exports unchanged).
- The pool fitting (`assign_ranges`) remembers failed (start, parts left) states and tries one of each pair of identical parts
  (left / right): the ME412's search did not finish in 10 minutes before, 0.2 s now.

## Kept apart from FM3's content (2026-12-16)

Every import (FM2, FM4, PGR3, PGR4, GT4, Sega GT Online) writes to `out/imports/world` and `out/imports/cars`, never to FM3's
`out/world` / `out/cars`: FM3's car passes (`fm3_cabin`, `fm3_car_lamps`, `fm3_car_damage_tex`, `fm3_car_anchors`, ...) list every
glTF in `out/cars` and would otherwise take the imports in. The live viewer uses an import only through `FM3_CAR_SWAP` /
`FM3_TRACK_SWAP`, which look in `out/imports/...` first. FM4's additions to the FM3 exporters run only for FM4 files (FM4's own
file versions, and `fm3_tex.FM4`, set by `enable_fm4()`, for the texture reader); Tsukuba re-exported byte-identical to the export
made with the tools from before the imports. Intermediates: `frame-ir/work/<game>/` (git-ignored).

## Car paint, texture coordinates from the vertex shaders, the river (2026-12-16, later)

- **Car paint** (`fm2_car.py car_colours`, `paint_over`): FM2's `Media\DB\gamedb.slt` has the same `Data_Car` / `Combo_Colors`
  tables as FM3 / FM4 (RGB = 0xRRGGBB: the Ferraris' first colours are c00000 / ff0001). The body material ('body') now takes
  `nodamage`'s RGB over the paint by its alpha (alpha 0 = plain paint, as FM3's car library): `<out>_tex/body_paint.png`, plus
  `fm2_<car>_colors.json`. `--colour <Sequence>` / `--paint r,g,b` choose. ME Four-Twelve: one colour, 0xB7B7B1 metallic (silver;
  91 % of its body triangles sit on alpha < 128): mean colour of the car's pixels 134 -> 93 (`out/imports/cars/fm2_chr_me412_05_check_paint.png`
  against `..._check.png`). NSX #42: its only colour is **0xFF0090**, the placeholder every `HasLivery = 1` car carries; the livery in
  `nodamage.xds` covers the whole body (alpha >= 128 on 100 % of the body triangles), so the paint is set to white and the
  render is pixel-identical (`fm2_acu_42_nsx_02_check_paint.png`).
- **Texture coordinates** (`fm2_rmb.vertex_programs` / `uv_exports`, `fm2_track.vs_coords`; `--no-vs` = before): the cause of the
  blurry bridge banner, the wrong walls and much of "objects match at neither word". The vertex shaders are in `.gpu` after the
  buffers: each main program starts 16-aligned right after its literal constants (c255, big-endian vec4), its first clause
  fetches the position (fmt 57) and the UV words as **integer** 16_16 (not normalised), then `mul eK = word x c255.comp`. The
  scales differ per shader: the start bridge's (model 96 draw 1) c255 = (1/8192, 1/32768, 0, 0): word 16 x 1/32768 = its
  lightmap, word 20 x **1/8192** = the banner texture (4 x the old reading); the guardrail's: word 16 / 32768, word 20 / 16384;
  model 5: word 20 / 4096 (a texture repeating 7.6 times). The binds' kinds (low half of a `2d` pair) are the texture
  coordinates: the model's own binds' distinct kinds, in order, = the program's UV exports in export order (checked on these
  three). The old reading took word 16 as the base and word 20 as the lightmap on every stride-24 draw: on the bridge type
  (and on 1,305 of 1,752 draws of the most common bind pattern) they are the other way round, which the UV-overlap test
  confirms (word 16 non-overlapping = a lightmap chart). Programs are mapped to draws by the shader object of op `2e`: the
  next vertex-shader header in `.data` (`0x102a11xx` + `vs_3_0`, not `0x102a1101` = the depth pass), the k-th header = the
  k-th main program in `.gpu` (used only when the counts agree). Applied to 3,380 draws' base and 3,239 draws' lightmap
  coordinates; draws where the kinds and exports do not pair up (terrain with its place2d `dp4`s, some tree cards with one
  `mul` export) keep the old rules (`lm at word 12` now 209 draws). Black lightmaps dropped 50 -> 8.
- **The river** was purple: `shader_water` binds its wave normal map 0x59 (mean (0.49, 0.49, 1.0)) before the water colour 0x5b;
  `base_bind` now passes over normal maps (`is_normal_map`). It is the blue-grey of FM3's water now.
- Pictures (same cameras; `_before` = `--no-vs` with the old tools, `_fm3ref` = FM3's `out/world/lagunaseca.gltf`):
  `out/imports/world/lagunaseca_fm2_check_vs_start[_before|_fm3ref].png` (from -322,4,-318 at -352,5.5,-250: the bridge now shows
  TEXACO / Coca-Cola / mazda LAGUNA SECA as FM3's, the pit building its windows, the right wall its signs),
  `..._check_vs_hi[...]` (the old high camera), `..._check_vs_water[_fm3ref].png` (-200,25,-40 at -270,-4,60). Block luminance
  (80 x 32 blocks, rows 250-890) against FM3: start view correlation 0.388 -> **0.523**, mean |diff| 43.4 -> 38.3; high view
  0.504 -> **0.628**, 43.3 -> 34.9.
- Still open: green X-shaped cards seen from the high camera on the water's edge near the island (cross-quad tree cards; their
  draws keep the old coordinates: their program's second UV export is not a `mul`); FM3 has nothing there. The left pit wall
  at the start is plain concrete where FM3 has ROAD&TRACK boards (maybe FM2's own art). Literal constants other than c255 and
  exports through `mad` / `dp4` are not decoded.

## FM3 look (2026-12-17)

`python tools/import_env.py out/imports/world/lagunaseca_fm2.gltf --from lagunaseca --keep-track-json --no-sky`: FM3's own
Laguna Seca gives the TrackSettings FM2's lacked (Tone = the exposure curve, Fog, SH, the sun and its glare, ShadowColor);
FM2's DarkColor / LightColor (its lightmaps' scale) and its sky stay. Rerun after `fm2_track.py` (it rewrites the
`_track.json`). **Water**: the one model of `shader_water` (model 38, its wave normal map 0x59 bound before the colour 0x5b)
is marked `fm3_water` with the normal map and `fm3_water_col` (the colour texture's mean, a dark teal): FM3's sea shader
in that colour; other shaders that bind normal maps (bump: the grey 0x1, 11,600 triangles) are not water. Block luminance
against FM3 (as above): high view corr 0.676 -> 0.675, mean |diff| 32.0 -> 29.3; start view corr 0.542 -> 0.549, 37.0 ->
34.5 (the `_check_vs_*` baselines re-measured with today's viewer). Pictures `out/imports/world/lagunaseca_fm2_look_{hi,start}.png`.
Still open: the green X-shaped cards on the lake (their UVs).

