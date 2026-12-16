# PGR3 import test: London (sunny) and one car (2026-12-16)

A test of loading **Project Gotham Racing 3** (Xbox 360) files into our Godot viewer: London's city as glTF (geometry
of the whole city, templates placed, some base textures) and the Joss Supercar (geometry, its textures written beside).
All file formats were found from the data. The recompiled code (`PGR3ReGPU\out\ppc`) was read only as far as noted.
This is written for reuse: PGR4 uses the same `.pak` / `.pak_hrd` / `.stream2` family.

| file | what |
|---|---|
| `tools/pgr3_pak.py` | container walker (`.pak`, `.pak_hrd`, `.gm3`): `chunks(path)` -> {tag: inflated body} |
| `tools/pgr3_stream2.py` | `.stream2` / car SCNE items: mesh items (`read_mesh`, `meshes`, `positions`), texture sets (`read_texset`, `texture_sets`), the STRM index (`read_strm`) |
| `tools/pgr3_scne.py` | the few SCNE (scene graph) structures used: material table, template instances, draw-leaf materials |
| `tools/pgr3_london.py` | city -> `out/imports/world/pgr3_london.gltf` (+ `.bin`, `pgr3_london_tex/`) |
| `tools/pgr3_car.py` | car -> `out/imports/cars/pgr3_<car>.gltf` (+ `.bin`, `_tex/`) |
| `tools/pgr3_routecheck.py` | the check: London_game.pak's route points against the exported surface |

Reuses `fm3_tex.decode` (Xenos untiling and DXT decoding, unchanged) and `fm2_gltf` (writer).

## Regenerate

    cd frame-ir
    python tools/pgr3_london.py     # --areas <disc>\Game\Areas --city London --weather sunny; ~25 s; --no-templates
    python tools/pgr3_car.py        # --cars <disc>\Game\Cars --car Joss_Supercar; ~5 s
    python tools/pgr3_routecheck.py # numbers below

Intermediate dumps are in `work\pgr3\` (chunk bodies by `python tools/pgr3_pak.py <file> <dir>`); the exporters read
the disc files directly. Check pictures (bg_run.ps1, `world_view.gd --lit`, glTF coordinates):

- `out/imports/world/pgr3_london_check_high.png`: overview from (700, 350, -500) at (200, 0, 0). The Thames, Westminster Bridge,
  the clock tower, the embankment with its tree row (placed templates), Whitehall's blocks.
- `out/imports/world/pgr3_london_check_street.png`: from route point RT01[0] + 1.8 m, (534.4, 8.6, -63.6) at (532.3, 8, -40).
- `out/imports/world/pgr3_london_check_street2.png`: from RT07[0], (-286.6, 6.8, 249.3) at (-297.4, 6, 222). The race track:
  crowd barriers on both sides, the start-light gantry overhead.
- `out/imports/cars/pgr3_joss_supercar_check.png`: from (3.6, 1.8, -4.2) at (0, 0.3, 0), the same camera as the FM2 NSX check.

## Results

- **London**: 6,894 mesh items in `London_sunny.stream2` (3.76 M vertices, 7.15 M strip indices); 4,298 world-space
  meshes + 34,183 placed template instances (of 35,728 records; 1,545 rejected, see below) = 38,481 draws,
  **10.38 M triangles**, 209 glTF meshes (per material per 200 m tile), 102 materials, 99 textures (PNG, at most 1024 px).
  Bounds (glTF) x -1541..1211, y -354..183, z -1326..1844. The `.bin` is 630 MB (positions, normals, UVs as float32).
- **Route check** (`pgr3_routecheck.py`): the 58 route points of `London_game.pak` (RT00..RT12) against the world
  meshes. 39 have a surface 0.8 to 2 m under them; the median is 1.59 m and 90 % are within 2.17 m. The offset is the
  same within each route (RT08: 0.95 to 0.97 m, RT12: 1.97 to 1.99 m), so the points are probably car or camera origins
  above the road. The other 19 have no world triangle within -3..+2 m: they are over template pieces, under bridges,
  or (0, 0) records.
- **Handedness**: glTF = game with z negated. Checked against the real map. In the overview, the Palace and clock tower
  are on the far side of Westminster Bridge and the tree-lined embankment is on the near side. Walking north along the
  embankment, the river is on your right and Whitehall on your left, as in London. The textures read correctly
  (the sign texture r05540: plain text).
- **Joss Supercar**: 77 mesh items, 64 parts exported, 94,264 triangles, bounds x +-0.939, y -0.233..0.838,
  z -2.094..2.071. Our FM3 cars are +-0.95..1.01 wide and +-2.24..2.33 long, also front at -z. 40 textures written to
  `pgr3_joss_supercar_tex/` (livery logos, rims, brake discs, gauges, normal maps); they are not mapped onto the parts yet.

## Container: `.pak` / `.pak_hrd` / `.gm3`

- The file starts with a 4-byte magic, `ENDI` or `ENSW`, then 8 bytes: 0 in the cities, `01 00..` in cars.
- Then chunks: `tag[4]`, u32 LE word (a version), u32 LE size (bit 31 = zlib body). They go back to back to the exact
  end of the file. Tags are padded with NUL (`PVS\0`).
- Bodies are big-endian. The one exception: `London_game.pak`'s RI / AI / CL chunks are little-endian (`RI01` starts
  `02000000 01000000 fc010000`, floats LE). RT and CV are big-endian.
- `London_sunny.pak`:
  - RT00..12 (983 bytes each, the same)
  - STRM (3.0 MB)
  - SCNE (10.4 MB)
  - SR00..12 (1.5 to 1.9 MB: per-route placements: position, scale 2.06, 1.0; 64-byte records)
  - PR00..12 (bit masks, probably per-route visibility)
  - PVS, SHL (5.1 MB: a probe grid of SH lighting: positions + coefficients)
  - TIME, NULL
- `London_game.pak`:
  - per route: RT (BE), CL (collision, ~1.1 MB), RI / AI (LE lines), CV (BE)
  - GTME, NULL
- **RT route points**: records `01 0003 0002` followed by f32 x, y, z (BE). 1 to 9 per route.
- Cars: `.pak_hrd` holds SCNE (uncompressed, 1.8 MB, everything inline) and MISC (2.3 KB). MISC starts with the four
  wheels: f32 x, y, z, radius each, front pair first, then matrices.

## `.stream2` and STRM (the city's streamed meshes and textures)

- **STRM** (in the scene `.pak`):
  - u32 n = 356 zones, then n x (u32 offset, u32 size) into the `.stream2`.
  - u32 resource count (20,825). Per resource: u32 k, then k records of (u32 zone, u32 offset in the zone, u32 stored
    size, u32 size). These are the levels at which the item is stored. Stored size 0x14 = an empty item.
  - The parse ends exactly at the end of the chunk.
- **The resource index** (0..20824) is the id SCNE uses for meshes and texture sets. In London:
  - 1..~2600: templates (props)
  - 2600..18300: world meshes mixed with textures
  - 18950..20824: texture sets
- **Items** all start with the blob version u32 `0x00080005`.
- **Data blob**: u32 count, u32 0, u32 raw size, u32 compressed size, then a zlib stream (`78 da`). In texture
  records it is u32 1, raw, 0, raw, compressed.
- **Mesh item**:
  - `00080005`, u32 k (vertex streams: 2 in the cities, 1 in cars), u32 nv, u32 ne, ne x (u16 type, u16 usage,
    u16 index), the VB0 blob
  - f32 x7 (f0)
  - if k = 2: u32 nv, u32 1, (6, 3, 1), the VB1 blob (4 bytes a vertex: the lightmap UV), f32 x7 (f1)
  - the IB blob (u16), then u32 0, u32 0
  - The element list has the same encoding as SCNE's vertex declarations (the game's reader `sub_8222EC08`: u32 n,
    n x 3 u16).
- **Element types** (the sizes add up to the stride on all 7 layouts):

  | type | size | meaning |
  |---|---|---|
  | 7 | 8 | position: s16 x4 (w always 6305) |
  | 22 | 4 | 10:10:10 signed, x in the low bits. Usage 2 index 0 is the normal; median \|cos\| against the face normals is 0.9995. Indices 1 and 2 are probably the tangent frame |
  | 6 | 4 | UV: s16 x2 |
  | 4 | 4 | usage 5: colour |
  | 24 | 4 | usage 5, x4: probably bone or colour data |
  | 1 | 4 | usage 4 |
  | 8 | 8 | usage 5 |

  Usage 1 = position, 2 = normal / tangent, 3 = texcoord, 4 / 5 = other. London's layouts (stride, count):
  - 16 (pos, n, uv): 2,795
  - 28 (+ 2 frame words + colour): 2,092
  - 24: 914
  - 48 (4 x type 24, 4 UVs, type 1): 790 (trees?)
  - 16 (pos, uv, type 1): 247
  - 20: 44
  - 36: 12
- **Decoding** (verified):
  - position = f0[1:4] + xyz x f0[4]. f0[4] is a power of two (1/4096 .. 1/16).
  - UV0 = raw x f0[0] + (f0[5], f0[6]).
  - f1 = (UV1 scale, FLT_MAX x3, inf, UV1 offset u, v). Used for the lightmap UV, not exported.
  - The scale was first taken as f0[0]: a 2,320-vertex mesh came out 5 cm wide. With f0[4], it filled the 5.6 m box
    its SCNE leaf gives.
  - Cars have f0 = (1, 0, 0, 0, 1, 0, 0): position = raw x **1e-4 m**. Found from MISC: the tyre meshes' centres
    x 1e-4 are the wheel centres (x 0.7648, z 1.367) and their half heights the radii (0.339).
- **Index buffers** are triangle strips with alternating winding. There are no restarts in the city; cars use 0xFFFF.
  The strips do not keep one winding: against the decoded normals, 56 % of triangles face one way and 44 % the other.
  So every triangle is turned to agree with its vertices' normals (`pgr3_london.orient`).
- **Texture set item**:
  - `00080005`, u32 0, u32 0, u32 n, then n records.
  - Each record: u8 1, u32 w, u32 h, u32 W, u32 H, u16 fmt, i32 mips. If mips is -1, there is no data at this level.
    Otherwise: i32 0 / -1, u32 0x80000000, then the data blob (the Xenos-tiled mip chain, base level first).
  - In cars, 1 byte follows each texture's data, and the 43-record set ends early: the reader is tolerant.
  - A resource is stored at several levels (zones). The record with the largest w x h that has data is the full-size one.
  - fmt 4 = DXT1, 7 = DXT5, 10 = DXN (`TEX_FMT`). Endian 1, tiled, pitch = width (`fm3_tex.decode`).
  - The set's records are its textures, e.g. a facade's diffuse + normal map.
- Every zlib block of the file is accounted for: 22,670 texture blocks (fmt 4: 20,385, 10: 1,337, 7: 947) and the
  21,006 mesh blobs.

## SCNE (scene graph): what is known

The game reads it with a polymorphic object reader: `sub_82285EC8` (London's path), `sub_822427A8`, `sub_822437F8`,
then u32 N objects of 104 bytes (`sub_82231608`). Each object reference is a u8 present flag, u16 class id and
u16 version, and goes through the factory `sub_82158980`. Values are big-endian and unaligned (`sub_8219FA18` reads n
bytes). No strings. Structures found from the data:

- **Material table** at 0xb8, after u32 3,670. Each record is 26 bytes:
  - u16 0x0144, u16 k
  - 3 x (u16 texture resource, u16 slot)
  - u32 0, u16 m, u16 X, u8 a, u8 b

  The common slot triples are (4, 1, 0) and (0, 1, 0). The slot-0 texture is taken as the diffuse; this is checked
  only by eye, on the decoded pictures.
- **Template table** at 0x1e08d..0xbd78d: one variable-length record per template mesh resource 1..2590 (u32
  resource, 01 0001 0003, ...). Probably draw states and shader constants. Not decoded.
- **Lightmap table**: 22-byte records:
  - u16 2, u32 mesh resource, u16 0x000b, u32 texture resource (0x4b2b ..), f32 u, f32 v

  This is probably the lightmap atlas placement. The 512 px fmt-4 lightmap pages do **not** decode as DXT1
  (noise). Not used.
- **Template instances**: 112-byte records, 35,728 in London:
  - u32 type (3 / 4), u32 id, u16 1, u16 1, u16 2
  - f32 bbox[6], f32 radius (206 / 256 / 280)
  - **u16 template**, u32 0
  - f32 4x4 matrix (row vectors, translation in row 3)

  The mesh is STRM resource **template + 1**. Placed by the matrix, 94 % of them lie inside their box with equal
  margins on both sides (0.1..2.5 m). Offsets of 0 or -1 fit far worse. The rest are dropped. The templates sit
  round (0, -50, 0); the translation's y of ~57 brings them to street level. The 24,139 shorter 66-byte records
  (u16 6 + 4x4 matrix) are not placed (trees? lights?).
- **Draw leaves**: u32 n, n x u16 (mesh resource, then a second id), u16 1, u16 1, u16 1..4, f32 bbox[6], u8 1,
  u16 0x11, u16 2, ...
  - Only ~150 of them carry an explicit material reference: u16 0x0144 (or 0x8144), u16 material index.
  - Others carry other class ids there (0x1170 | 0x8000 seen).

## Missing / approximated

- **Materials of most world meshes**: only 135 of 4,298 world meshes get their material from SCNE; the others are
  flat grey. The link (draw leaf -> material) needs the SCNE object reader. Next step: decode the 104-byte objects
  of `sub_82231608` and the class ids of the references, or search the data for the class-0x1170 references.
  Templates have no texture at all.
- No lightmaps (the pages did not decode, see above), no vertex colours, no SH lighting (SHL), no alpha-tested
  foliage (no material).
- Template instances: a few may still be the wrong mesh. The 66-byte matrix records are not placed.
- LODs: each mesh resource has one stored version; whether some resources are low-detail copies of others is unchecked.
  No visible doubles in the check pictures.
- The `.bin` is large (630 MB; `--no-templates` drops the 6 M template triangles).
- **Car**: parts are classified into flat-colour materials (body red, tyre, rim, glass, lamp, trim) by size and place.
  The texture of each part is not decoded (the same SCNE problem; the textures are written beside). 13 of the 77
  mesh items gave no triangles. No wheel rotation, LODs, damage or cockpit separation.
- Not compared with a frame from the game (no capture taken, by the rules of this test).
