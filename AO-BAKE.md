# AO-BAKE: sky occlusion per vertex for imported tracks (2026-12-16)

The viewer lights an import (`out/imports/world/*.gltf`, another game's track) with FM3's lightmap formula
(`godot/viewer/fm3_import.gdshaderinc`): colour = albedo x lerp(DarkColor, LightColor, sky x **ao** + n.l x sun
visibility). `ao` is COLOR_0.r of a primitive whose material has extras `{"fm3_ao": true}`, otherwise 1.
`tools/import_ao.py` writes that COLOR_0.

## What it computes

For every vertex of every opaque, textured, lit primitive: the cosine-weighted share of the upper hemisphere that the
scene leaves open:

    ao = 1/N sum_d [n.d > 0  and  nothing above the vertex along d]

N directions d (default 48) on a Fibonacci spiral over the unit disk, lifted to the hemisphere (cosine-weighted
around +Y; the lowest is 5.9 deg above the horizon). So a flat open plane = 1, an open vertical wall = 0.5 (the half
behind it is its own building), the floor of a closed box = 0.

Receivers: not the sky (nodes `skydome_*`, `ownskydome_*`, anything with `sky` in its name, import_env's nodes,
`--exclude <regex>`), not cars, not `alphaMode BLEND`, not `KHR_materials_unlit`, not untextured (the viewer's
import shader only takes textured surfaces), triangles only. **Primitives that already have COLOR_0** (baked vertex
light: Sega GT Online's 189) are left alone, and so is every primitive whose material is shared with a skipped one:
`fm3_ao` is per material, and the viewer turns `use_vcol` off where it is set. Meshes used by several nodes get the
mean over their instances.

Occluders: everything but BLEND materials and the sky; MASK materials cut by their texture's alpha (alphaCutoff);
both faces.

## Method (GPU depth maps + numpy)

1. `import_ao.py` gathers the receivers' world positions and normals (normals from the faces if NORMAL is missing),
   and per direction plans an orthographic view: axes x, y, z = d; the map covers the **receivers'** footprint (an
   occluder of a vertex lies on the vertex's own ray, so it projects onto the same texel) and its depth range all
   occluders. Texel `--res` (0.4 m), tiles of at most `--tile` (8192) texels a side. It writes `job.json` into
   `<scene>_ao_tmp\` and starts Godot.
2. `godot/viewer/ao_depth.gd` loads the glTF (textures discarded, the cut-out ones loaded from their PNGs), hides the
   sky, sets an unshaded depth material on every surface, and renders each tile into a SubViewport with `use_hdr_2d`
   (RGBA16F, linear: no sRGB step). Each pixel: t = distance along -d / far as 24-bit fixed point in R, G, B (k/255 is
   exact in half floats), alpha 0 = empty. Every tile is written raw (`<name>.raw`, w x h x 4 halves); Godot waits
   while 3 are unread (`--max-pending`), so the disk never holds more than ~1.6 GB.
3. Python reads each tile as it arrives, decodes only the texels under the vertices, and tests each vertex moved
   0.5 texel along its normal: open if map depth >= vertex depth - res x (0.3 + 0.7 tan(angle n, d)) (tan capped at
   5), or the texel is empty. Deletes the tile.
4. COLOR_0 = (ao, ao, ao, 1), VEC4 UNSIGNED_BYTE normalized, one bufferView (byteStride 4) for all of them, written
   into the .bin; `fm3_ao: true` on the materials.

## The file, re-runs, import_env

- `extras.fm3_ao_bake = {bin_len, bin_end, materials, dirs, res, stats}` on the glTF: the bake's byte range and the
  materials it flagged. A second run (or `--strip`) removes the bake first (COLOR_0s, flags, accessors, the
  bufferView, its bytes), so the file does not grow. The original data is never rewritten; only bytes after the bake
  (import_env's few hundred kB) move.
- With `tools/import_env.py` (`extras.fm3_env`), either order: the bake's bytes go **before** import_env's (its
  `bin_len` moves with them) and its accessors / bufferView before import_env's trailing tagged block, so
  import_env's own strip-and-append keeps working. Checked on Sega GT Online: env -> ao -> env -> ao and ao -> env ->
  ao -> env leave a consistent glTF (every view / accessor inside the .bin, the dome intact), and `--strip` after
  env -> ao -> env gives byte-identical .gltf and .bin to env alone.
- `--keep-backup` keeps the .gltf as it was in `<gltf>.pre_ao` (the .bin's original bytes are not touched anyway).
- `--keep-maps` keeps the tiles (`*.kept`) for inspection.

## Commands

Run from `frame-ir` through the hidden runner (the script starts Godot; never on the user's desktop):

    & .\tools\bg_run.ps1 -Cmd 'python "<abs>\frame-ir\tools\import_ao.py" "<abs>\scene.gltf"' -Log <abs log> -Priority belownormal

Options: `--dirs 48 --res 0.4 --tile 8192 --max-pending 3 --exclude <regex> --keep-backup --keep-maps --strip
--godot <exe>` (default: `Godot_v4.7.2-stable_win64.exe` beside `frame-ir`). Godot's own output goes to
`<scene>_ao_godot.log`.

To view: the scene needs `<name>_track.json` with `env_from` (`python tools/import_env.py <gltf> --from amalfi`).

## Numbers (first PC, 7900 XTX; 48 directions, 0.4 m)

| scene | receivers | vertices | tiles / texels | time | memory |
|---|---|---|---|---|---|
| Sega GT Online course 4 | 693 primitives, 145 materials (71 materials / 317 primitives skipped: vertex colours) | 60,183 | 95 / 2.6 G | 66-91 s | VRAM 431 MB, Python ~0.1 GB |
| PGR4 Macau (740 MB .bin) | 13,911 primitives, 6,431 materials (6 / 176 skipped: unlit or untextured-shared) | 18,653,048 | 253 / 10.0 G | 402 s | VRAM 1.6 GB, Python arrays 448 MB (peak ~2 GB) |

Macau: glTF load 20.6 s + set-up 6.7 s in Godot; rendering 3.5 s; **read-back and writing the tiles 360 s** (the
bottleneck: `get_image()` of an RGBA16F target, ~1.4 s per 40 Mtexel tile); decode + test in Python 78 s (overlapped).
The .bin grows by 74.6 MB (4 bytes a vertex). Sega GT Online: +241 kB.

Share of vertices per tenth of ao (0-0.1, ..., 0.9-1.0):

| scene | histogram | mean | up-facing (n.y > 0.9) | walls (abs n.y < 0.3) | down-facing |
|---|---|---|---|---|---|
| Sega GT Online | .073 .050 .064 .126 .297 .055 .062 .061 .122 .088 | 0.513 | 0.735 | 0.382 | 0.025 |
| PGR4 Macau | .183 .124 .154 .148 .161 .080 .075 .043 .023 .009 | 0.340 | 0.549 | 0.287 | 0.033 |

Macau is a dense city (most vertices are facades, signs, fences; the ground is mostly streets between buildings).

### Checks

- Synthetic scene (`work\ao\make_synth.py`: a 200 m ground, two 40 m high blocks 10 m apart, a closed 20 x 6 x 20 m
  box with a floor inside): open ground (more than 40 m from everything) 0.959; street centre 0.125; ground at the
  wall base 0.154; roofs 1.000; outer wall at mid height 0.478 (0.5 expected); street-side wall at the base 0.193,
  at the top 0.512; floor inside the closed box 0.000 (all its vertices).
- Map self-test (the steepest direction, up-facing vertices against their own texel): Sega GT Online median
  |depth - map| 0.21 m (= the 0.2 m normal offset), the encoded bytes within 0.124 / 255 of integers.
- Against CPU ray casts (Moller-Trumbore on the real triangles within 250 m, the same 48 directions, MASK as opaque
  vs not) for 120 random receivers within 20 m of Macau's street camera: the road vertices match exactly (e.g. 0.729
  / 0.729); overall the bake is higher, mean 0.340 vs 0.215, because 53 % of the rays the ray cast finds blocked hit
  within 0.5 m (inside corners, sills, ledges touching the vertex), which the depth bias ignores. With ray hits
  closer than 0.5 m ignored: 0.340 vs 0.287 (mean |diff| 0.062); closer than 1 m: 0.340 vs 0.314 (0.048; up-facing
  0.632 vs 0.631). So the bake is the hemisphere's occlusion by things more than ~0.5-1 m away, at 0.4 m resolution.

### Pictures

Before / after pairs rendered back to back with the same viewer (`work\ao\pair_*_before.png` /
`pair_*_after.png`; "before" = `<scene>_noao.gltf`, the baked glTF without its COLOR_0s and flags, same .bin; made
by `work\ao\noao_copy.py`). Region means (0-255) in `work\ao\pairs.txt`.

| view | whole frame | regions (before -> after) |
|---|---|---|
| Sega GT Online straight (-201,8.2,-131) | 115.7 -> 92.0 | road near 141 -> 99, road far 139 -> 110, left wall base 74 -> 64, right barrier 140 -> 69, tower 136 -> 135 |
| Macau street | 161.2 -> 133.3 | road near 178 -> 152, road mid 173 -> 145, left building's ground floor 135 -> 91, right fence 85 -> 42, sky 216 -> 216 |
| Macau high | 192.8 -> 177.0 | |

Faces in the sun's shadow with a low ao get only `sky x ao` and go very dark (Macau's gantry backs and signs facing
the camera, the fence's shaded side).

## Limitations

- Resolution: occluders thinner than a texel (0.4 m: poles, wires, railings) are missed or caught by chance;
  occluders closer than ~0.5-1 m to the vertex are ignored (bias), so inside corners are not darkened at the vertex.
- Per vertex: large triangles get a linear blend of their corners (a long road strip with few vertices gets no
  contact shadow along its kerb). Re-meshing is out of scope.
- Primitives with their own vertex colours (Sega GT Online) get no bake; neither do the materials they share.
- Meshes instanced by several nodes get one averaged value (none in the two scenes tested).
- Read-back bound: ~36 s per Gtexel on the 7900 XTX. Fewer directions (`--dirs 32`) or `--res 0.5` scale it
  linearly / quadratically.
