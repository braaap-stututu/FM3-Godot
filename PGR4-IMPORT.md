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
| `tools/pgr4_tex.py` | texture-set items: `read_texset`, `texsets`, `image` (via `fm3_tex.decode`), `save_png` |
| `tools/pgr4_track.py` | city -> `out/imports/world/pgr4_<city>.gltf` (+ `.bin`); `load_city()` is reused by the check |
| `tools/pgr4_car.py` | car -> `out/imports/cars/pgr4_<car>.gltf` (+ `.bin`, `pgr4_<car>_tex/`) |
| `tools/pgr4_routecheck.py` | the check: `<City>_game.pak`'s route points against the exported surface |

Imports from the PGR3 modules (unchanged): `pgr3_pak` (container), `pgr3_stream2` (`blob`, `read_strm`, `TEX_FMT`).
Reuses `fm3_tex.decode` (Xenos untiling, DXT) and `fm2_gltf` (writer).

## Regenerate

    cd frame-ir
    python tools/pgr4_lzx.py --build   # once per PC (else done on first use; needs the FM3 repo beside Godot)
    python tools/pgr4_track.py         # --city Macau --weather sunny [--areas <disc>\Game\Areas] [--no-instances]; ~7 s
    python tools/pgr4_car.py           # --car Mazda_MX5 [--cars <disc>\Game\Cars] [--lod 1]; ~3 s
    python tools/pgr4_routecheck.py    # numbers below; ~5 s

Intermediates (chunk dumps, item caches, scratch renders) are in `work\pgr4\`; the exporters read the disc directly.
Check pictures (bg_run.ps1, `world_view.gd --lit`, 1600x900, glTF coordinates):

- `out/imports/world/pgr4_macau_check_high.png`: from (1200, 500, 300) at (1800, 0, -700): the peninsula with the Guia hill,
  the reservoir, the high-rise blocks, the Macau-Taipa bridge over the water.
- `out/imports/world/pgr4_macau_check_street_rt09.png`: from RT09's start point (2305.9, 2.8, -1721.9) at (2365, 1.5, -1729.5):
  the track between barriers, lamp posts and gantries (placed templates), an overhead walkway.
- `out/imports/world/pgr4_macau_check_street_rt03.png`: from RT03's start (1518.9, 3, -1330.2) at (1570, 1.5, -1354).
- `out/imports/cars/pgr4_mazda_mx5_check.png`: from (-3.6, 1.8, -4.2) at (0, 0.3, 0) (front three-quarter).
- `out/imports/cars/pgr4_mazda_mx5_check_rear.png`: from (0, 0.42, 3) at (0, 0.38, 1.9): the rear badges read correctly
  (the "mazda" lettering left, the Mazda emblem, the "MX-5" badge right), so the car is not mirrored.

## Results (numbers)

- **Macau**: `Macau_sunny.stream2` (576 MB) holds 10,427 mesh items (all of them STRM resources; 4.65 M vertices)
  among 113,488 empty items and the texture sets. 9,573 world meshes + 9,445 placed template instances (of 9,465
  instance records; 20 dropped because the template does not lie in the record's box) = 19,018 draws,
  **4.86 M triangles**, 238 glTF meshes (one grey material per 200 m tile), `.bin` 306 MB. Bounds (glTF) x -1050..4614,
  y -60..336, z -4118..1630.
- **Template placement check**: with position = raw x f0[4] + f0[1:4], the template lies exactly in its record's box
  (max corner error < 0.05 m) for **99.8 %** of the records; template index shifted by +-1: 21 % / 18 %; random: 4 %.
  With f0[0] as the scale (my first guess): 1.5 %.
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
- City SCNE: the material table moved: u32 6,355 at 0x15a, then (mostly) 28-byte records `u16 0x0160, u16 k,
  (u16 texture resource, u16 slot) x 3, ...` (142 of them do not start with 0x0160: records are not all 28 bytes).
  Texture resources are 13,953 and up (after the meshes).
- Draw leaves carry `u32 n, n x (u16 mesh resource, u16 second id)`, u16 1, u16 0, u16 0, f32 bbox[6] (the second id
  is in the texture range: probably the lightmap page), followed by `u8 1, u16 0x11, u16 5, ...` objects.

## Missing / approximated

- **City materials**: the link mesh -> material is not decoded (the same SCNE object-reader problem as PGR3), so the city
  is one grey material. The textures themselves decode (a sample of 58 random texture resources: facades, shop signs,
  casino fronts, windows; `work/pgr4/macau/tex/`), so the missing piece is only the link. Next step: decode the
  `01 0011 0005` objects after the draw leaves (they probably hold the material reference), or the material table's
  variable-length records.
- No lightmaps (UV1 is read, not exported), no vertex colours (the colour-only items), no SH lighting (SHL), no
  alpha-tested foliage.
- The 66-byte and other matrix records of SCNE / SR## (3,251 matrices not preceded by u32 0, per-route placements) are
  not placed. Per-route sets (SR / PR / BD / AC) are not used: the export is the whole city, all routes' dressing
  included only as far as it is in the world meshes and the main instance list.
- LODs in the city: each mesh resource is one item; whether some are low-detail copies (zone 650 spans the whole city
  with 15 k vertices) is unchecked. No visible doubles in the check pictures.
- **Car**: the rear number plate shows the dashboard atlas (its material's tex2 = slot 7): plates probably come from
  `cartextures.pak` (not read). Two items have no draw node (drawn with material 0). No car paint colour / livery
  (the body uses its material colour), no glass shader, no wheel rotation, damage (the second, damaged lamp
  textures are written but not used) or cockpit separation.
- Some city textures in the sample are normal maps (fmt 10, DXN: shown as red/green); fmt values other than 4 / 7 / 10
  are mapped by guess in `pgr4_tex.FMT` and unchecked.
- Not compared with a frame from the game (PGR4 not booted, by the rules of this test).
