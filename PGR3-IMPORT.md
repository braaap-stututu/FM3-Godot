# PGR3 import test: London (sunny) and one car (2026-12-16)

A test of loading **Project Gotham Racing 3** (Xbox 360) files into our Godot viewer: London's city as glTF (geometry
of the whole city, templates placed, every draw with its material's base texture) and the Joss Supercar (geometry,
parts with their materials). The containers and stream formats were found from the data; the scene chunk (SCNE) is
read as the game reads it, from the recompiled code (`PGR3ReGPU\out\ppc`, section "SCNE" below; 2026-12-16 evening).
This is written for reuse: PGR4 uses the same `.pak` / `.pak_hrd` / `.stream2` family.

| file | what |
|---|---|
| `tools/pgr3_pak.py` | container walker (`.pak`, `.pak_hrd`, `.gm3`): `chunks(path)` -> {tag: inflated body} |
| `tools/pgr3_stream2.py` | `.stream2` / car SCNE items: mesh items (`read_mesh`, `meshes`, `positions`), texture sets (`read_texset`, `texture_sets`), the STRM index (`read_strm`) |
| `tools/pgr3_scne.py` | the SCNE reader (`parse`: typed tables incl. materials, models, the scene graph with draw items and instances; `texrefs`, `draws`, `instances`, `model_parts`). Also used for PGR4 (`game='pgr4'`) |
| `tools/pgr3_london.py` | city -> `out/imports/world/pgr3_london.gltf` (+ `.bin`, `pgr3_london_tex/`) |
| `tools/pgr3_car.py` | car -> `out/imports/cars/pgr3_<car>.gltf` (+ `.bin`, `_tex/`) |
| `tools/pgr3_routecheck.py` | the check: London_game.pak's route points against the exported surface |

Reuses `fm3_tex.decode` (Xenos untiling and DXT decoding, unchanged) and `fm2_gltf` (writer).

## One route's barriers only (2026-12-17 night)

A city's scene holds **every route's closures** (barriers, panels, tarps, walls across the streets); the game shows a
route's own. Seen from route 1's own line in London: a chevron wall at 225 m, a tarp wall at 760 m, panels at
1,030 m, a concrete wall at 2,630 m across the street (the race drove through them: route 1's collision has none).
`pgr3_london.py --route-line <json> --route-col <col>` (the route's line from `pgr4_col.py --line`: middle, height,
half width; its own collision `pgr4_col.py --fm3`, no fill) leaves out every steep triangle inside the street's
width (a 1 m grid, every height the lap passes) standing on the road (lower edge -1 to +2.5 m of it) with no wall of
the route's collision within 1.5 m (cells along the wall triangles themselves: their bounding boxes covered open road).
London route 1: 277,825 triangles out, the four closures gone, the route's fences, kerbs, gantries and Admiralty Arch
kept; Tokyo route 1: 303,784. Not decoded: the per-route chunks themselves (SR00-12: spatial trees of placements,
PR00-12: bit masks), which would give the game's own answer.

    python tools/pgr3_london.py --route-line ../work/col/london_r1.json --route-col ../work/col/london_cl01_raw.col
    python tools/pgr3_london.py --city Tokyo --route-line ../work/col/tokyo_r1.json --route-col ../work/col/tokyo_cl01_raw.col

## Regenerate

    cd frame-ir
    python tools/pgr3_london.py     # --areas <disc>\Game\Areas --city London --weather sunny; ~65 s; --no-templates; --maxtex 1024
    python tools/pgr3_car.py        # --cars <disc>\Game\Cars --car Joss_Supercar [--lod 1]; ~5 s
    python tools/pgr3_routecheck.py # numbers below

Intermediate dumps are in `work\pgr3\` (chunk bodies by `python tools/pgr3_pak.py <file> <dir>`); the exporters read
the disc files directly. Check pictures (bg_run.ps1, `world_view.gd --lit`, glTF coordinates):

- `out/imports/world/pgr3_london_check_high.png`: overview from (700, 350, -500) at (200, 0, 0). The Thames, Westminster Bridge,
  the clock tower, the embankment with its tree row (placed templates), Whitehall's blocks.
- `out/imports/world/pgr3_london_check_street.png`: from route point RT01[0] + 1.8 m, (534.4, 8.6, -63.6) at (532.3, 8, -40).
- `out/imports/world/pgr3_london_check_street2.png`: from RT07[0], (-286.6, 6.8, 249.3) at (-297.4, 6, 222). The race track:
  crowd barriers on both sides, the start-light gantry overhead.
- `out/imports/cars/pgr3_joss_supercar_check.png`: from (3.6, 1.8, -4.2) at (0, 0.3, 0), the same camera as the FM2 NSX check;
  `_check_rear.png` from (-2.2, 1.3, 4.6), `_check_front.png` from (0.9, 0.5, -3) at (0, 0.15, -1.6).
- The pictures before the material link (flat grey, 2026-12-16 afternoon) are kept as `*_before.png` beside each.

## Import another city (2026-12-17)

    python tools/pgr3_london.py --city Tokyo                       # ~3 min; also Las_Vegas, New_York, Nurburgring (disc Areas)
    python tools/pgr3_routecheck.py "<disc>\Game\Areas" Tokyo      # the city's route points against its surface
    & .\tools\import_finish.ps1 -Gltf out\imports\world\pgr3_tokyo.gltf -From suzuka -Views '<route cameras>'

- **Cameras from the route points** (`pgr3_routecheck.route_points(<city>_game.pak)`: RTnn records, glTF coordinates
  as they are): the first point of a route, 1.8 m up, looking 40 m towards its second point (the snippet in
  HANDOFF.md / `work/look/tokyo_views.txt` made `rt01..rt04`).
- **Tokyo**: 149,808 draws, 11.9 M triangles (99.6 % textured), 2,205 materials, 2,123 textures; route check 65 of 77
  points on a surface (median 0.27 m above); AO bake 108 s (+102 MB). **Open: large ground areas around the routes are
  missing** (`pgr3_tokyo_look_sheet.png`; an id render at RT01 shows a road strip and open background beside it): the
  route check finds surface under 65 points, so pieces exist, but the ground beyond them does not: probably streamed
  zones or graph nodes the London-based reading does not reach for Tokyo. Not investigated further.
- **Layered materials' colour map** (2026-12-18): Tokyo's road (shader 320, four layers of shader 305) lists normal maps
  first, as DXN (fmt 10) or as DXT (fmt 4) with G = 0, B = 0.5, and the whole road came out magenta. When a material's
  first texture is such a normal map the exporter now takes the next texture over all its layers that is not one (the
  asphalt: set 21502 slot 6, fmt 7, grey 68); a first texture that is merely missing stays untextured as before (walking
  on in that case too gave 53 London materials an olive texture from another layer). Tokyo: 2,168 textured materials,
  none on a normal map; London exported to a scratch path: every material's texture as in its current scene.
- **Open: Tokyo's tilted object at the route start** (the `t0300` view, ~8 m ahead on the right: a windscreen-like
  panel on a slanted roof, wheel-arch shapes, a leaning post with a yellow top). The instances around it (PGR3 x
  884-906, z 178-196) all stand upright (up row ~(0, 1, 0)); many carry an x scale of 0.5 with a translation ~50 m up
  and still fit their boxes (models 550 / 568 / 854 / 2692 ...): either that is PGR3's own (mirrored, offset) placement
  convention or a misread. Settle it with PGR3's own picture of that spot (`work/pics/probe_obj.py` lists them).
- Donor: suzuka (Japan). London: silverstone.

## Results

- **London** (2026-12-16 evening, with the SCNE reader): 6,894 mesh items in `London_sunny.stream2` (3.76 M vertices,
  7.15 M strip indices). SCNE: 75,770 graph nodes, 13,695 draw items, 2,594 models, 42,520 template instance nodes.
  Exported: 7,647 world draws (each a strip range of one mesh with one material) + 42,488 placed instances (32 have no
  model or mesh; **0** lie outside their box, against 1,545 rejected with the old `template + 1` guess) giving 145,643
  template part draws = 153,290 draws, **12.87 M triangles**, 103 tile meshes (one primitive per material),
  3,221 materials (3,117 textured), 2,817 textures (PNG, at most 1024 px). Bounds (glTF) x -1541..1211,
  y -354..183, z -1326..1844. The `.bin` is 1.0 GB (positions, normals, UVs as float32).
- **Textured share, before -> after**: triangles 0.38 % (39,463 of 10.38 M) -> **99.96 %** (12,869,963 of 12,874,730);
  world draws 135 of 4,298 meshes -> 7,531 of 7,647 draws (98.5 %; 99.7 % of their triangles); template parts 0 ->
  145,621 of 145,643. The rest are draws whose material has no texture of its own (London's table 7 / 0 shaders).
  Check pictures: the overview shows St James's Park (paths, lake, trees), Trafalgar Square's fountains, Whitehall's
  facades and roofs; street views: the start gantry's "START / FINISH" and the sponsor boards read correctly (not
  mirrored), Big Ben, paving and kerbs. The long stray triangles of the old export are gone (they were the degenerate
  joins between draws of one index buffer, and wrong template meshes).
- **Route check** (`pgr3_routecheck.py`, unchanged numbers): the 58 route points of `London_game.pak` (RT00..RT12)
  against the world meshes. 39 have a surface 0.8 to 2 m under them; the median is 1.59 m and 90 % are within 2.17 m.
  The offset is the same within each route (RT08: 0.95 to 0.97 m, RT12: 1.97 to 1.99 m), so the points are probably
  car or camera origins above the road. The other 19 have no world triangle within -3..+2 m: they are over template
  pieces, under bridges, or (0, 0) records.
- **Handedness**: glTF = game with z negated. Checked against the real map. In the overview, the Palace and clock tower
  are on the far side of Westminster Bridge and the tree-lined embankment is on the near side. Walking north along the
  embankment, the river is on your right and Whitehall on your left, as in London. Signs read correctly.
- **Joss Supercar**: 77 mesh items; 77 model nodes in SCNE (76 meshes; item 77 is not named by any). LOD 0:
  78,589 triangles (the old export drew LOD 0 and LOD 1 together: 94,264), 102 materials of the car's 107. Triangles:
  16,797 textured (rims, brake discs, gauges, badges, Sabelt belts, carbon-fibre parts), 13,845 body paint, 46,375
  in their material's own colour (trim, tyres, interior), 1,572 glass. Bounds x +-0.939, y -0.335..0.838 (the tyres
  now reach y = wheel centre - radius), z -2.094..2.071.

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

## SCNE (scene graph): read as the game reads it

Found from the recompiled code (2026-12-16 evening); `tools/pgr3_scne.py` mirrors it and parses London's 10,446,120
bytes to the **exact end** (and Macau's, see PGR4-IMPORT.md). Function names are PGR3ReGPU's `sub_` names.

- **Reader**: big-endian, unaligned reads (`sub_8219FA18` reads n bytes). A version stack: the chunk's word (London 5,
  cars 0; pushed by `sub_82286000`, which checks the tag "SCNE"), then each object's version while it is read. Fields
  exist only above a version (`r.ver > k` in the code).
- **Object refs** (`sub_8223A370`): u8 present, u16 class, u16 version. The class's descriptor comes from a factory map
  (`sub_82158980`) filled at start-up by `sub_8222D790(descriptor, class)`; the reader is slot 5 of the descriptor's
  vtable. Classes in the scene: 1 = model (`sub_82205A80`), 2 = model + u16 + u8 + u8 (`sub_82206058`), 17 = draw item
  (`sub_8224CF30`). (Registered classes 1..18: `reg.py` in the session scratch lists them from `out\pgr3.bin`.)
- **Scene** (`sub_82285EC8` -> `sub_822427A8`, `sub_822437F8`, then u32 N inline mesh objects `sub_82231608`, cars only):
  1. typed tables (`sub_82242158`): u32 N; per table u32 n (0 = none), a declaration (u32 m, m x (u16 type, u16 usage,
     u16 index); `sub_8222EC08`), u32 count, count records of the declared types (`sub_82237D50`: sizes 0/2: 2,
     1/3/4/5/6/14/15/22/23/24: 4, 7/8/17/21: 8, 9: 12, 10: 16). Type 6 = **texture ref (u16 slot in the set, u16
     texture-set resource)**, type 21 = table ref (u32 table, u32 record), type 1 usage 2 = ARGB colour.
     London has 8 tables: 0: 6 shader-constant records (u16 0x138, ...); **1: the 3,670 materials** (u16 shader
     324..330, 3 texture refs, a table ref, u8 x4); 2: 2 (no texture); 3: 199 single-texture records (u16 0xc9);
     4: 61 (u16 0x131, 3 texture refs); 5: 290 layered materials (u16 0x140, 4 refs to table 4, 12 floats);
     6: 7 (u16 0x141, 8 refs); 7: 3 (u16 0x139).
     *Earlier reading*: the "26-byte material records" of the first notes were these, read 2 bytes off (as u16 k,
     (tex, slot) x 3): the resource was right, the texture within the set often not.
  2. models: u32 n, n x object ref (class 1 / 2). Model = u32 n parts x (v > 2: u32 k, k x (u32 index start, u16
     count) = one range per LOD; else one; u16, u16, u16; v > 0: u32 key; [v > 3: u32, PGR4]), then u32 n material
     lists x (u32 k, k x material ref, u32 **mesh**). A material ref (`sub_82201850`) = u32 table, u32 record, u32, u32,
     [v > 1] u32. List 0 holds the parts' materials, in part order; its trailing u32 is the model's mesh: the STRM
     resource in cities (model + 1 for models 0..2,432, model - 1 from 2,434 on: resources 2,593/2,594 are textures),
     the inline object index in cars (0 is the texture set, so mesh item = index - 1).
  3. u32 n x `sub_82204420` (material lists; 0 in London); v > 2: u32 n x `sub_8223D6F8` (u32, u32, then three
     counted arrays of 4 / 12 / 12 bytes; 5 in London).
  4. typed tables again (`sub_82242348`): London: 24,140 records of 4 matrices (the 66-byte records), 30,640 lightmap
     atlas records (u16, texture ref, 8 bytes, table ref: the 22-byte records), 11,563 of 3 matrices, ...
  5. vertex declarations: u32 n x (u32 m, m x (u16 stream, u16 offset, u16 type, u8 method, u16 usage, u8 index)).
  6. the graph (`sub_822437F8`, recursive): node = u16 a, u16 b, u16 c; case = (c & 7) | (b << 3 & 0x18) (with
     a = 1 for the 0x20 bit); f32 bbox[6]; then by case: 0 children; 1 object + children; 3 u32 + children
     (London: a LOD / distance value); 9 object (leaf); 11 u32; 10 template instance; 2 instance + children.
     Children = u32 n, n nodes. Instance (`sub_82242DD0`) = u32 (radius), u16 **model**, u32 n x material list
     (0 in London), f32 4x4 row-vector matrix, [v > 1] u32, u32. (The old "112-byte instance records" are these nodes;
     the old "draw leaves" were node headers + draw items.)
- **Draw item** (class 17, version 2 in London): u32 index start, u16 index count, u16 type, u16, u16, [v > 0] u32 key,
  [v > 2] u32 (PGR4), **material ref**, a second ref (London: table 3 / 2: the lightmap), u32 n, n x u16 resources.
- **The link, proven**: (1) the 7,652 draw items whose first resource is a mesh cover its strip indices exactly:
  their ranges tile the index buffer from 0 to its end with no overlap (all but 4 of the 4,303 meshes drawn;
  0 duplicate ranges), and every one of London's 4,298 world meshes has draws; (2) the further u16 resources of a draw are the
  texture sets it streams: 1,919 of 2,020 are the sets its material names (the rest the lightmap's); (3) every material
  ref is in range of its table (8,528 of 8,528); (4) the instances' models place all 42,488 meshes inside their
  boxes. Visually: signs, boards and facades read correctly, the park and squares have their textures.
- **Diffuse**: the material's first texture ref. Ref 2 / 3 are the normal map (DXN when present) and a second map;
  they point mostly to the shared set 18,950 (slots 0 / 1 are **empty slots: one 0 byte**, the "no texture" of the
  materials; `pgr3_stream2.read_texset` now reads them). Tables without texture refs of their own (5, 6) use their
  first referenced layer's (`texrefs`). Alpha-tested when the decoded texture has cut-out alpha (> 1 % of texels
  under 128): a texture heuristic, not the material's own flags (the u8 x4 / table ref of the material are not decoded).
- **Texture sets** can have up to 76 records (set 18,996): `read_texset` accepted 64.
- Lightmap table: the 22-byte records above (u16 2, u32 mesh resource, ...); the 512 px fmt-4 lightmap pages do
  **not** decode as DXT1 (noise). Not used.

## Missing / approximated

- **Look pass (2026-12-16 night, `pgr3_london.py`, `pgr3_scne.py`, `pgr4_tex.py`)**:
  - **Dropped geometry**: 12 tile meshes had up to 437 primitives; Godot keeps 256 surfaces a mesh, so 816
    primitives were lost (816 `MAX_MESH_SURFACES` errors a render). Tiles are now split into meshes of at most 256
    primitives (`MAX_SURF`; 116 meshes): **0 errors**. The restored ones are mostly template parts (embankment trees).
  - **Untextured materials** keep their own glTF material (`pgr3_t<table>_m<rec>`, colour from the record when it
    has one, `pgr_shader` in extras) instead of one shared grey.
  - **Water**: shader **0x139** (313; table 7, 3 records: two table refs = -1, 8 floats, an RGBA that is 0 in London)
    is the water: record 0 = the Thames (27 triangles, 1.05 M m2 flat at y -3.8), 1 = St James's Park lake (74,700 m2,
    y 1.0), 2 = Trafalgar Square's fountains (941 m2). Plus the materials lying level on it (`pgr3_scne.water_materials`):
    t1 m3624, the two textured patches at the bridges (0.1 m above the river, where its mesh has holes). These 4
    materials get extras `fm3_water` and a normal map, so the viewer's sea shader draws them. The water names no
    texture of its own and the city files hold no wave normal map (the shared sets' DXN maps are facades / kerbs), so
    `pgr4_tex.wave_normal` writes a generated tileable one (`pgr3_london_tex/water_normal.png`).
  - **Grey look, checked against the data** (nothing to fix in the exporter): the foliage textures are coloured (the
    15 largest masked foliage materials: mean saturation 0.23..0.61, olive-green, e.g. r19001_9 rgb 0.21 0.23 0.15);
    channel order is right (red buses, red phone boxes). The trees' vertex colour (type 1 usage 4, the 36-byte
    layout) is pure grey (10,608 vertices of 300 meshes: saturation 0, mean 104 / 255): AO-like shading, not a tint.
    The layered materials' (table 5) first layer is the one with colour (the others: the shared grey 19156 slot 3
    detail / blend layers). 21 % of triangles have a texture of saturation < 0.05; they are genuinely grey (barriers,
    asphalt, chain fence, paving). The material's table-0 ref (u16 0x138 record: flags 0 / 2 / 4 / 6 / 8 / 0x10, f32)
    is **not** the alpha test: tree cards with flag 0 have cut-out alpha, flagged materials (4, 0x21 in Macau) are
    opaque DXT1; alpha stays from the texture.
- **Lightmaps**: not decoded (see PGR4-IMPORT.md "Lightmaps": the same 512 px fmt-4 pages; DXT1 / DXT5A / CTX1 /
  DXN, 4 endian modes, tiled / linear all give block noise). No vertex colours, no SH lighting (SHL). Normal maps are
  not exported (except the generated water one).
- Graph nodes of case 3 (u32 value + children: probably LOD distances) are all exported: no LOD switching. No
  doubles were seen in the check pictures (the draws of one mesh tile its index buffer).
- The 66-byte matrix records (table 2 of the second typed tables) are not placed (their meaning is unknown).
- The `.bin` is large (1.0 GB; `--no-templates` drops the 11.4 M template triangles).
- **Car**: which ref a shader class uses for colour is read from the textures it names, not from the shaders
  (`pgr3_car.py` docstring): classes 6 / 7 use ref 0; 2 / 3 / 8 colour 0 with ref 2 as a colour map / decal when it is
  not a normal map; 1 is the body paint (drawn red: the player's colour); 4 glass. Unchecked against the game; the
  cockpit is too dark in the viewer to check the belts' logos in place. No wheel rotation, damage, cockpit separation.
- Not compared with a frame from the game (no capture taken, by the rules of this test).
