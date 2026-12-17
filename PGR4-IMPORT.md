# PGR4 import test: Macau (sunny) and the Mazda MX-5 (2026-12-16)

A test of loading **Project Gotham Racing 4** (Xbox 360) files into our Godot viewer, for future mods: one city FM3 does
not have (Macau) as glTF, with geometry of the whole city and its templates placed, and one car FM3 does not have
(Mazda MX-5, NC) with geometry, materials and textures. All formats were found from the data (the PGR4 recomp is an exe
only: nothing of it was read). PGR4 is PGR3's file family: see `PGR3-IMPORT.md` (written beside this, by the PGR3 import)
for what is shared; this file lists what is the same and what differs.

| file | what |
|---|---|
| `tools/pgr4_lzx.py` | XMem LZX decompression (PGR4's `.stream2` blobs): the FM3 recomp's `src/lzx.cpp`, built once into `work/pgr4/lzx/pgr4_lzx.dll` (MSVC via the FM3 repo's `tools/vcenv.cmd`), called with ctypes |
| `tools/pgr4_scne.py` | geometry items (car SCNE and `.stream2`): `read_item`, `items`, `decode` (vertex elements), `strip_to_list` |
| `tools/pgr4_tex.py` | texture-set items: `read_texset` (`only=` one slot's data), `best_slot` (largest stored version of a slot over a resource's levels), `texsets`, `image` (via `fm3_tex.decode`), `save_png` |
| `tools/pgr4_track.py` | city -> `out/imports/world/pgr4_<city>.gltf` (+ `.bin`, `pgr4_<city>_tex/`); draws, instances and materials from `pgr3_scne.parse(..., 'pgr4')`; `load_city()` is reused by the check |
| `tools/pgr4_car.py` | car -> `out/imports/cars/pgr4_<car>.gltf` (+ `.bin`, `pgr4_<car>_tex/`) |
| `tools/pgr4_routecheck.py` | the check: `<City>_game.pak`'s route points against the exported surface |

Imports from the PGR3 modules: `pgr3_pak` (container), `pgr3_stream2` (`blob`, `read_strm`, `TEX_FMT`), `pgr3_scne`
(the SCNE reader, with `game='pgr4'`).
Reuses `fm3_tex.decode` (Xenos untiling, DXT) and `fm2_gltf` (writer).

## Regenerate

    cd frame-ir
    python tools/pgr4_lzx.py --build   # once per PC (else done on first use; needs the FM3 repo beside Godot)
    python tools/pgr4_track.py         # --city Macau --weather sunny [--areas <disc>\Game\Areas] [--no-instances] [--no-textures]; ~2.5 min
    python tools/pgr4_car.py           # --car Mazda_MX5 [--cars <disc>\Game\Cars] [--lod 1]; ~3 s
    python tools/pgr4_routecheck.py    # numbers below; ~5 s

Intermediates (chunk dumps, item caches, scratch renders) are in `work\pgr4\`; the exporters read the disc directly.
Check pictures (bg_run.ps1, `world_view.gd --lit`, 1600x900, glTF coordinates):

- `out/imports/world/pgr4_macau_check_high.png`: from (1200, 500, 300) at (1800, 0, -700): the peninsula with the Guia hill,
  the reservoir, the high-rise blocks, the Macau-Taipa bridge over the water.
- `out/imports/world/pgr4_macau_check_street_rt09.png`: from RT09's start point (2305.9, 2.8, -1721.9) at (2365, 1.5, -1729.5):
  the track between barriers, lamp posts and gantries (placed templates), an overhead walkway.
- `out/imports/world/pgr4_macau_check_street_rt03.png`: from RT03's start (1518.9, 3, -1330.2) at (1570, 1.5, -1354).
- The pictures before the material link (one grey material) are kept as `*_before.png` beside each.
- `out/imports/cars/pgr4_mazda_mx5_check.png`: from (-3.6, 1.8, -4.2) at (0, 0.3, 0) (front three-quarter).
- `out/imports/cars/pgr4_mazda_mx5_check_rear.png`: from (0, 0.42, 3) at (0, 0.38, 1.9): the rear badges read correctly
  (the "mazda" lettering left, the Mazda emblem, the "MX-5" badge right), so the car is not mirrored.

## Results (numbers)

- **Macau** (2026-12-16 evening, with the SCNE reader): `Macau_sunny.stream2` (576 MB) holds 10,427 mesh items (all
  of them STRM resources; 4.65 M vertices) among 113,488 empty items and the texture sets. SCNE parses to its exact end:
  95,591 graph nodes, 17,666 draw items, 2,154 models, 55,096 template instance nodes. Exported: 15,990 world draws
  (every one of the 8,273 drawn world meshes; their ranges tile the index buffers, all but 7) + 54,184 placed instances
  (217 outside their box, 695 without a model / mesh) giving 109,470 template part draws = 125,460 draws,
  **10.66 M triangles**, 236 tile meshes, 6,579 materials (6,431 textured), 6,082 textures (PNG, at most 1024 px),
  `.bin` 736 MB. Bounds (glTF) x -1050..4614, y -48..336, z -4118..1630.
  The earlier pattern search found 9,465 instance records (the ones with u32 0 before an exactly orthogonal matrix);
  the graph has 55,096 (52,072 distinct positions: not LOD copies).
- **Textured share, before -> after**: 0 % (one grey material, 4.86 M triangles) -> **97.5 %** of triangles
  (10,392,284 of 10,662,974). The rest: materials without texture refs (table 9: 206,869 triangles, 5 records
  `u16 0x15d, f32, table ref (0, n)`; probably glass / emissive), and 148 materials whose set did not decode.
  Check pictures: the peninsula with the Guia hill's trees, the casino, the bridge; street views: road with the grid
  boxes and lane markings, facades with shop signs (Chinese characters, "Edificio Marbela") reading correctly.
- **Template placement**: template t = model t of the SCNE, whose material list 0 ends with the mesh resource
  (model + 1, + 2 or + 10 in Macau: the "t-th mesh resource" rule of the first notes held for the 9,465 found then).
- **Route check** (`pgr4_routecheck.py`): Macau_game.pak's RT00..RT12 hold 31 points (2 per route, RT00 9). 30 have a
  surface within 10 m under or over them: median 1.00 m above it, 24 within 2 m, 10 within 0.5 m. Per route the offset
  is constant (RT01, RT09..RT12: 1.00 m on both points; RT05: 2.00; RT07: 0.00), so the points are car/camera origins
  above the road, as in PGR3. RT08 is 6.15 m above (a deck or bridge over it?), one point has no surface within 10 m.
  A top view (all RT floats in red over the triangles, `work/pgr4` scratch) puts every route on the exported roads.
- **Mazda MX-5**: 73 mesh items, 71 draw nodes, 60 materials, 38 texture slots (35 decoded, 3 empty). LOD 0: 81,315
  triangles, 44 glTF materials (35 textured), bounds x +-0.952, y -0.304..0.987, z -1.940..2.050 (4.0 m long,
  1.90 m with mirrors; the real NC is 4.02 m). LOD 1 (`--lod 1`): 12,766 triangles. Our FM3 cars are +-1.0 wide and
  +-2.3 long, front at -z: the same. Wheel centres from MISC (+-0.745, 0, +-1.165, radius 0.304) = the tyre meshes'
  centres and half heights to 1 mm (the per-car position scale 6.5637e-5 comes out the same on all three axes, ratios
  1.0000).
- **Ultima GTR** (same script, `--car Ultima_GTR`, output in `work/pgr4/scratch`): 56 items, 55 nodes, 86 materials,
  63,513 triangles, scale 6.6398e-5 (axes 1.0000 / 1.0001 / 1.0000). So the car path is not MX-5 specific.

## What is shared with PGR3

- Container (`pgr3_pak`): ENDI / ENSW, chunks tag + u32 + u32 size (bit 31 = zlib). PGR4's walk reaches every file's
  end. City .pak tags: RT, AD (new), STRM, SCNE, AC (new), SR / PR / BD per route, PVS, SHL, TIME, NULL; game .pak: RT,
  CL (little-endian, ~3.4 MB), CV, GTME.
- STRM: zones + resources exactly as `pgr3_stream2.read_strm` (Macau: 666 zones, 20,176 resources; up to 10 levels each).
- Mesh items: the same layout (element list, VB blob, f32 x7, optional streams, IB blob, u32 0 x2). City
  position = raw x f0[4] + f0[1:4]; UV0 = raw x f0[0] + f0[5:7] (PGR3's decoding holds).
- Index buffers: triangle strips with alternating winding; cities without restarts (stitched with degenerates), cars
  with 0xFFFF restarts. Strips do not keep one winding: triangles are turned to agree with the vertex normals.
- Template instances (SCNE): f32 bbox[6], f32 radius, u16 template, u32 0, f32 4x4 matrix (row vectors, translation in
  row 3). All matrices have det < 0 (game handedness). Found here by the matrix itself (last column 0,0,0,1, orthogonal
  3x3 x scale) with u32 0 in front.
- Texture records: u8 1, u32 w, h, W, H, u16 fmt, i32 mips; data = i32 0, u32 0x80000000, blob (u32 1, raw, 0, raw,
  packed). fmt 4 / 7 / 10 = DXT1 / DXT5 / DXN, big-endian, tiled (`fm3_tex.decode(data, w, h, TEX_FMT[fmt], 1)`).
- Handedness: glTF = game with z negated (city), car x negated (as PGR3). Checked on the car by its badges (read
  correctly) and the decoded city textures (shop signs, a FedEx sign: plain text in texture space).

## What differs in PGR4

- **`.stream2` blobs are XMem LZX, not zlib**: blob version `0x00080006`; the body is chunks of (0xFF, u16 BE raw size,
  u16 BE packed size, LZX frame) or (u16 packed size) for full 32 KB frames, with LZX state carried across chunks
  (FM3's zip method 21). Car SCNE (inline) still uses zlib and version `0x00080005`. `pgr4_scne.blob_any` takes both.
- **Template index**: template t = the t-th mesh resource in resource order (resources 1..2163 in Macau, 9 of which are
  not meshes), not resource t + 1 (PGR3): with t + 1, 7,303 of 9,465 records fell outside their box.
- New vertex element types: 9 (f32 x3 position, 1,339 small city meshes), 8 (f32 x2), 4 / 24 (4 bytes, usage 5),
  up to 11 elements and kinds up to 6 streams. 3,507 colour-only items (kind 1, one element (1, 4, 0); 3.1 M colours):
  probably the per-instance or per-mesh baked vertex lighting. Not used.
- Texture sets: a slot can be empty (one 0 byte), and a record without data (mips = -1) is followed by u32 0. The
  resource levels hold parts of the mip chain (small levels carry the tail); the full-size record is the largest one
  with data (as PGR3's `texture_sets`).
- Cars: positions are raw x a **per-car scale** (MX-5 6.5637e-5, Ultima 6.6398e-5; PGR3 had a constant 1e-4), found
  as the whole-car box of the header (the largest box symmetric in x) over the raw extent. UVs: raw / 320 (raw range
  0..320 on every atlas-mapped part; checked visually on lamps, rims, badges, gauges). A kind-2 car item's second stream
  appends vertices (it has positions; the index buffer counts both); in cities the second stream is parallel (UV1).
- Car header (decoded, used by `pgr4_car.py`):
  - u32 1, u32 materials (60), u32 11, ... from 0x50: 42-byte material records: u16 a, u16 0x96, u16 tex0, 0, u16 tex1,
    0, u16 tex2, 0, u16 shader, 0, ARGB x4, ... tex = texture-set slot (0 = none). Diffuse = tex0, else tex2. The
    pairs tex0 / tex2 on lamps are clean / damaged versions (t17 / t18, t19 / t20, t21 / t22).
  - vertex declarations, then one **draw node per mesh item** (matched by box: f32 bbox[6] = the item's box to 0.01 m):
    u8 1, u16 2, u16 4, u32 N, N range records (u32 n, n x (u32 index start, u16 index count), 14 bytes), u32 1, u32 N,
    N material entries (20 bytes: u32 0, u16 0, u16 material, ...; +16 bytes when the next word is 1).
    **Pair 0 of every range is LOD 0, pair 1 LOD 1**: both LODs share the item's vertex and index buffers.
- **City SCNE** = PGR3's (PGR3-IMPORT.md, "SCNE": the same reader, version word 5) with three more fields, found from
  the data and checked by the parse ending at the chunk's exact end (10,219,868 bytes):
  - model parts (class 1 version 4): one more u32 after the key (0 in Macau);
  - draw items (class 17 version 5): one more u32 after the key;
  - template instances: one more u32 at the end (0).
  16 typed tables: table 1 = the 6,355 materials (u16 shader 0x160, 3 texture refs (slot, set), u16, table ref; the
  "28-byte records at 0x15a" of the first notes), table 8 = 153 materials with 10 texture refs, 6 = 64 layered
  materials (3 table refs), 4 = 160 lightmap records (u16 0xcb, 2 texture refs: the draws' second ref), ...
  Diffuse = the material's first texture ref, as PGR3 (`pgr3_scne.texrefs`).
- **Texture sets** in the `.stream2`: a record without data (mips -1) is followed by u32 0 in some sets and directly by
  the next record in others (the shared template set 16,262): `pgr4_tex.read_texset` now takes both. A stored blob
  of a 0x00080006 item is LZX even when its first byte is 0x78 (it was taken for zlib).

## Missing / approximated

- **City materials**: decoded (above). Alpha-tested when the texture has cut-out alpha (> 1 % of texels under 128):
  a texture heuristic (the table-0 flags are not the alpha test, PGR3-IMPORT.md). Layered materials show their first
  layer; normal maps are not exported.
- **Look pass (2026-12-16 night, `pgr4_track.py`, `pgr3_scne.py`, `pgr4_tex.py`)**:
  - **Dropped geometry**: 23 tile meshes had more than 256 primitives (up to 566): **2,171** primitives were lost in
    Godot (`MAX_MESH_SURFACES` errors, one a lost surface). Tiles are split into meshes of at most 256 primitives
    (266 meshes): **0 errors**.
  - **Untextured materials** keep their own glTF material (`pgr4_t<table>_m<rec>`, colour from the record,
    `pgr_shader` in extras) instead of one grey: table 9 (shader 0x15d, 5 records, f32 100 / 50 / 150 / 80, 521 k strip
    indices) and the water.
  - **Water**: shader **0x139** (table 12, 3 records: two table refs = -1, 8 floats (wave-like: 30, 0.04, 3, 7, 30,
    80, 30, 500), RGBA): record 0 = the sea (352 triangles, 10.5 M m2 at y -1.9, colour 0.196 0.204 0.169 a 0.96),
    2 = Nam Van lake (388,000 m2, 0.24 grey a 0.95), 1 = a pond (80 triangles, a 0.65). They get extras
    `fm3_water` and the generated wave normal map (`pgr4_macau_tex/water_normal.png`, `pgr4_tex.wave_normal`: the
    water names no texture). The large beige surface of the old pictures (t1 m0365, 2.8 M m2 at y 0.6, concrete
    r13964_46 + its DXN 47) is land (the reclaimed area west of the peninsula), not water: left as it is.
  - **Grey look, checked against the data**: every diffuse ref of the city is fmt 4 or 7 (5,340 / 973; 115 missing):
    the guessed formats of `pgr4_tex.FMT` are never used and no DXN map is used as colour. The foliage textures are
    coloured (the 15 largest masked materials: saturation 0.29..0.55, e.g. r16180_18 rgb 0.32 0.38 0.25). 11 % of the
    triangles have a texture of saturation < 0.05 (barriers, road, concrete, bus / van atlases: genuinely grey).
- **Lightmaps** (not exported): table 4's 160 records (u16 0xcb, texture ref x2 = the same (0, set), u16 0x00ff) are
  the draws' second ref. Each names a set with one 512 x 512 fmt-4 record (mips 2: 163,840 bytes = the base + one
  mip as DXT1 sizes). Decoded tiled the pages show the right large-scale shapes (a coastline edge, constant areas), but
  every 4 x 4 block is noise against its neighbours: mean neighbour difference 12.6 (a DXT1 diffuse of the same
  city: 3.7). Tried DXT1 / DXT5A / DXN / CTX1, endian 0..3, tiled / linear, widths 128..2048, tiling as 4 / 8 /
  16-byte blocks: none smooth. UV1 (stream 2, raw x f1[0] + f1[5:7]) of the 17 draws on page 0 spans u 0..1,
  v 0..0.13 (an atlas strip). Not exported: they would not be plausible lightmaps.
- No vertex colours (the colour-only items are unmapped to meshes), no SH lighting (SHL).
- The per-route placements (SR##) and the matrix records of SCNE's second typed tables are not placed; the graph's
  instances are (all routes' dressing that is in the main graph). Per-route sets (SR / PR / BD / AC) are not used: the export is the whole city, all routes' dressing
  included only as far as it is in the world meshes and the main instance list.
- LODs in the city: each mesh resource is one item; whether some are low-detail copies (zone 650 spans the whole city
  with 15 k vertices) is unchecked. No visible doubles in the check pictures.
- **Car**: the rear number plate shows the dashboard atlas (its material's tex2 = slot 7): plates probably come from
  `cartextures.pak` (not read). Two items have no draw node (drawn with material 0). No car paint colour / livery
  (the body uses its material colour), no glass shader, no wheel rotation, damage (the second, damaged lamp
  textures are written but not used) or cockpit separation.
- fmt values other than 4 / 7 / 10 are mapped by guess in `pgr4_tex.FMT` and unchecked (no city diffuse uses them).
- Not compared with a frame from the game (PGR4 not booted, by the rules of this test).

## Import another city (St Petersburg, 2026-12-17)

The exporter takes any city of `Game\Areas` (`<City>_<weather>.pak` + `.stream2`):

    python tools/pgr4_track.py --city St_Petersburg          # ~3 min, 23.7 M triangles, 187,891 draws
    python tools/pgr4_routecheck.py --city St_Petersburg     # route points against the surface (views)
    & .\tools\import_finish.ps1 -Gltf out\imports\world\pgr4_st_petersburg.gltf -From silverstone `
        -EnvArgs '--water-plane 97.8' -Views (Get-Content work\look\spb_views.txt)   # look, AO, pictures (IMPORTING.md)

What a second city needed:

- **Texture sets of more than 256 slots**: `pgr4_tex.read_texset` rejected any set over 256 records as corrupt.
  St Petersburg's main set (18051) has 397: only **21.0 %** of the triangles were textured. Limit 1024: **98.6 %**
  (10,016 textures). The exporter now prints the untextured triangles by reason and the six largest untextured
  materials with their shader and texture refs: the first thing to read when a city comes out grey.
- **No water in the files we read**: no material of the water shader 0x139 (Macau's sea and lake), and no mesh at all
  under the Neva and the canals (the embankments end at y 98, the streets at ~100). The water is probably in what is
  not placed (the 341 draws without a model, per-route sets). Stand-in: `import_env.py --water-plane <y>` adds one quad
  under the whole city with FM3's water shader (`--water-col`, default 0.20 0.24 0.25; `--water-refl`, default
  0.46 0.53 0.56: FM3's open-sea cyan 0.62 0.80 0.82 made the river glow at street level); the ground hides it elsewhere.
  Find the height from the lowest meshes beside the river (their accessor min y).
- **Shader 0x15d** (table 9, 10 untextured materials, 230 k triangles at street level, in pairs over the same area):
  still unknown. Hiding it changes no pixel of the checked views (so it is not what covers the street).
- Donor **silverstone** (daylight, as London); the views from `pgr4_routecheck.route_points` spread over the city
  (`work/look/spb_views.txt`); one of four stood facing a wall: pick views by eye after the first pictures.
