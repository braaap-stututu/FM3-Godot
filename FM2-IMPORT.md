# FM2 import test: one track, one car (2026-12-16)

A test of loading **Forza Motorsport 2** (Xbox 360) files into our Godot viewer: Laguna Seca and the Acura NSX
(`acu_42_nsx_02`) as glTF, geometry and base textures. All big-endian. Tools (Python + numpy, PIL for PNGs):

| file | what |
|---|---|
| `tools/fm2_rmb.py` | track model reader (`<track>out.NNNNN.rmb.bin`) |
| `tools/fm2_track.py` | track -> `out/world/<track>_fm2.gltf` (+ `.bin`, `_tex/*.png`) |
| `tools/fm2_car.py` | car -> `out/cars/fm2_<car>.gltf` (+ `.bin`, `_tex/*.png`) |
| `tools/fm2_gltf.py` | the small glTF writer both use |

Reuses `fm3_tex.py` (BIX0 / CAFF / `.xds` decoding, unchanged) and `fir_xenos` only for research.

## Regenerate

    cd frame-ir
    python tools/fm2_track.py      # --media "G:\racing games\FM2\game\Media" --track LagunaSeca --ribbon 0 (defaults); ~15 s
    python tools/fm2_car.py        # --car acu_42_nsx_02 --lod 1 (defaults); ~5 s

Each extracts its zip once into `work\fm2\<name>\` (plain Deflate, `zipfile`). Check pictures (bg_run.ps1 + world_view.gd
`--lit`): `out/world/lagunaseca_fm2_check.png` (look-from -250,80,60 at -386,-3,-50), `..._check_low.png`
(-330,8,-70 at -400,0,-40); `out/cars/fm2_acu_42_nsx_02_check.png` (3.6,1.8,-4.2 at 0,0.5,0) and the FM3 export of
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
    u32 `sampler << 16 | k`). With m = 2 the two first pairs are 12 and 13: global textures (outside the model's list;
    the road grain?). k is **not** base vs lightmap (varies by shader); the base is found by the `.pvs` flags (below)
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

- **Track**: no lightmaps (UV1 and the `.pvs` atlas rectangles are read; the atlas pages are presumably in
  `LagunaSeca.stx.bin` as FM3's `_a` entries: not tried); no shaders: one base texture per draw, so blended
  terrain shows its first colour layer, and the roads show their grey base only (their grain comes from the global
  textures 12 / 13, not resolved); the decoded vertex word at 12 / 16 is ignored (normals rebuilt); no sky dome
  (`lagunasecaout.sky.rmb.bin`: textures not linked), no other ribbons, no crowd / `CollObjs.xml` / `.col`.
- **Car**: LOD 1 only (FM2's best); no wheels, brakes, driver or cockpit (not in the car zip: FM2 keeps wheels
  elsewhere); no paint colour / livery system, no damage; part-to-pool assignment by fitting (above); glass and
  trim colours taken from FM3, not from FM2's shaders.
- Not loaded: shader microcode (VS fetch layouts would settle the vertex formats), `.stream` render states.
