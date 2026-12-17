# FM4 import test: one track, one car (2026-12-16)

A test of loading **Forza Motorsport 4** (Xbox 360) files into our Godot viewer with the FM3 pipeline, for later mods:
the **Top Gear Test Track** (not in FM3) and the **Ferrari 599 GTO** (`fer_599gto_11`, not in FM3), plus the Audi R8 V10
(`aud_r8v10_10`), which both games ship, as a check of the car reader against FM3's own copy. Input:
`G:\claude code projects\ReGPU-V\work\fm4vk\game\Media` (read-only).

FM4's files are close to FM3's. The **track** needs only version checks in the FM3 exporters. The **car** `.carbin` is
another layout (the FM4 / FH1 serializer), read by a new `tools/fm4_carbin.py` and fed into the unchanged
`fm3_car_library.build`. FM3 results do not change (checked byte for byte, below).

## Regenerate

    cd frame-ir
    # track (~5 min; unpack once, 3 s)
    tools\fm3unzip\fm3unzip.exe <FM4 Media>\Tracks\TopGear\bin.zip work\fm4\tracks\topgear
    python tools\fm3_track_export.py work\fm4\tracks\topgear out\imports\world\fm4_topgear.gltf --pvs <FM4 Media>\Tracks\TopGear\Ribbon_00\topgear_00.pvs
    # cars (~1 min each; unpacks the car and wheel zips itself)
    python tools\fm4_car.py --car fer_599gto_11      # [--media <FM4 Media>]; default car aud_r8v10_10

Run them through `tools\bg_run.ps1` (as for everything here). `build_track.ps1 -MediaRoot <FM4 Media>\Tracks -Track TopGear
-OutName fm4_topgear` works as well, but it unpacks to `..\work\assets\tracks\topgear`.

Check pictures (bg_run.ps1 + world_view.gd `--lit`, the GUI exe `Godot_v4.7.2-stable_win64.exe`; the `_console` exe fails
under bg_run with error 193):

- `out/imports/world/fm4_topgear_check.png`: the exporter's default camera (114.6, 277.8, 333.5 looking at 114.6, 0.4, -165.8)
- `out/imports/world/fm4_topgear_check_low.png`: on the runway, `--look-from -300,2.5,-40 --look-at -60,1,-60`
- `out/imports/cars/fm4check_fm4_fer_599gto_11.png`, `out/imports/cars/fm4_aud_r8v10_10_check.png` and FM3's own R8
  `out/imports/cars/fm4check_AUD_R8V10_10.png`, all from `--look-from 3.6,1.8,-4.2 --look-at 0,0.5,0`

## Results

| | |
|---|---|
| TopGear (Ribbon_00, layouts 0-6 as overlays) | 1,045 model files -> 1,550 meshes (draws), 975,840 triangles, 1.91 M vertices, 89 MB; 1,550 materials, 456 images (410 `.bix`, 16 `.stx` stream copies, 20 CAFF `_0x*.bin`, 4 lightmap atlases + 1 lightmap page, 4 flat colours); 2,746 mesh materials textured (1,728 from the game's files), 2,145 with lightmaps; 1,743 props placed by `.pvs` instances (324 movable: cones, poles, bowling pins); bounds x -999..1790, y -18..51, z -653..927 (glTF, sky dome left out) |
| Ferrari 599 GTO | 226 meshes: 118 body, 60 cockpit, 28 wheel, 20 brake; 108,767 body triangles; bounds x -1.09..1.07, y -0.03..1.17, z -2.28..2.41 m; 7 textures; 10 gauge needles; 18 paint colours from FM4's `gamedb.slt` |
| Audi R8 V10 (FM4 file) against FM3's export of the same car | bounds identical to the mm (x -1.022..1.006, y -0.027..1.118, z -2.220..2.211); body triangles 117,818 vs 116,228; same camera: silhouette IoU 1.000 (141,176 vs 141,175 car pixels, the same bounding box), mean \|diff\| 0.07 over the frame, 0.7 inside the car |

What looks right: the runway and taxiways (asphalt, lines, cracks), grass with its lightmaps, the hangars, the 747 and
the other planes, tree walls, the cones of the layout, the sky at ground level. The car body, glass, lamps, badges and
textures match FM3's export of the R8.

## Differences from FM3 found (and how they are handled)

All behind version checks; FM3's files never reach the new code (checked on every FM3 file: 81 `.pvs` all version 24,
49,363 `.rmb.bin` all version 4, 42,918 `.bix` all `BIX0`, the `.stx` tables 99 %+ regular).

| file | FM3 | FM4 | where |
|---|---|---|---|
| zips | LZX (method 21) | the same: `fm3unzip.exe` works unchanged | |
| `.rmb.bin` (track models) | u32 4 at 0 | u32 **6**; everything else reads with `fm3_track.parse` (all 1,045 TopGear files, every section and material table) | `fm3_track.py` unchanged |
| vertex strides | mostly 24 / 28 | mostly **36** (853 of 1,784 sections), 32, 28, 24, 40, 20, 12, 16: FM3's layouts by stride give usable UVs / lightmap UVs | unchanged |
| `.pvs` | version 24: u16 ribbon at 12, cells from 20, 56-byte instances | version **27**: one header word more (ribbon at 16, cell count at 20), **68-byte instances** (three f32 more after data_x: LOD at 32, position at 38, rotation at 50); after the models **three vec u16** (FH1's always / models_a / models_b) then the movable list (68-byte records) instead of FM3's instance + model record | `fm3_pvs.py` (`inst_size`, `fm4_movables_at`), `fm3_collobj.dynamic_models`, `fm3_sun.movables` |
| `.bix` | `BIX0` | `BIX1`, same 28-byte header (the format word has 0x7f in bits 8-15) | `fm3_tex.bix_header` |
| `.stx.bin` (lightmap atlases, stream copies) | fix-up table read as 28-byte records | the table has extra 14-byte `0x0070` entries (only 276 of 565 records in step): the 28-byte reading put every atlas at a wrong offset (black lightmaps, the grass black). Now read as a fix-up stream: `u16 0x74, u16 0x105, u32 object, u32 GPU offset, u32 size` before a `0x020c` entry gives the offsets of the 192 textures with GPU data (all 7 atlases). The other 373 (small stream copies) carry their own addresses in the 128-byte record: u32 base at +0x28, u32 mip chain at +0x2C (0 / 0xFFFFFFFF in the fix-up ones), **counted from the end of the fix-up textures' data** (TopGear 0x3BB000; the last copy ends 0x1000 before the .gpu end). Checked against the `.bix` of the same id box-filtered to the copy's size: median \|diff\| 8.4 over 320 copies (115 before) | `fm3_tex.load_stx` (when < 90 % of records are in step) |
| road shader `road_blnd_diff_spec_trilin_3` | `road_blnd_diff_spec*`: world scale in P[0].x | P[0] = (0, 0, 0, 1), the world x / z scale in **P[1]** (0.0595, 0.0595, 0.0529): with P[0].x the asphalt was read at one texel (a flat runway) | `fm3_families.recipe` (`fm3_tex.FM4` only) |
| sky | one `<track>out.sky.rmb.bin` | the sky domes are **numbered models** `SKY_<track>_Skydome_NNN` (TopGear 001 = clear, 002 = overcast), both placed by the `.pvs`: drawn together they striped the sky. TrackSettings `SkyboxIndex` picks one (TopGear: 1; `TrackSettings1.xml`, the other weather, 2) | `fm3_track_export.py` (version-6 files only) |
| track car cube `staticcarcubemap.xpr` | DXT5 | format **54** `k_2_10_10_10_AS_16_16_16_16` (HDR, 128 px, exponent bias 4 = x16 in the fetch constant; stored values ~22 of 1023) | `fm3_tex` (`enable_fm4()`; FM3's menu scenes' format-54 cubes stay undecoded as before) |
| shader `shldr_diff_spec_decal_mult_norm_5` | (not met) | slot 0 is a speckle mask multiplied over slot 1, the concrete: the aprons came out white with black dots; slot 1 is the base now | `fm3_track_export.py` (version-6 files only) |
| road slot-0 texture flags | 0 / 1 / 4 | also **20** (TopGear's road asphalt `0x16c`): decodes and is used as is | |
| `TrackSettings.xml` | | new fields (`SkyboxIndex`, `filmicTone`, `imageBasedLighting`, `wholeTrackLightmapRadius`, `RoadSpecular` ...); `SkyboxHeightOffset` positive (+430) on TopGear | only SkyboxIndex read |
| car `.carbin` | FM3 layout (`fm3_carbin.py`) | the FM4 / FH1 serializer: root 2 (car, + 0x150 bytes) / 3 (wheel, + 0x44) / 1 (brake part); CBaseCarModelData **version 16**; draw lists of (u16 section, u16 mesh); sections version 5 with glass shards, morph buffers; meshes carry **their own UV transform** (CCarMaterialData: offset u, scale u, offset v, scale v); **32-byte vertices**: s16 x4 position, u16 x2 UV, u16 x2 UV2, s16 x4 tangent-frame quaternion, s16 x4 SH | new `tools/fm4_carbin.py` (all 12 R8 files read to their last byte) |
| car vertex position | half4: xyz x w + part origin | s16 x4 snorm: **origin + xyz x w x \|half extents\|** (one scale for all axes; fitted on the R8: every part's vertices reach its bounds, ratio 0.998-1.000; FH1's note "centre + xyz x half extents" made an egg of the car) | `fm4_carbin.vertices` |
| car normal | 11:11:10 word | from the quaternion (x, y, z, w): the rotation's **first column** (99.2 % of the R8 body's vertices within cos 0.9 of the faces, median cos 1.000; the 11 other conventions <= 28 %) | `fm4_carbin.NORMAL_AXIS` |
| car baked light | byte 20 (the high byte of SH T0) | the same term at byte 24: its high byte gives the same 0..107 scale (R8 body median 97, 95th percentile 107); the SH compression (lo, range) is right after the gauges (-0.338, 0.674, as FM3's) | `fm4_carbin.sections` |
| car textures `.xds` | formats 18 / 20 | formats **53** (and 51 / 52): the DXT formats' `_AS_16_16_16_16` variants, the same blocks | `fm3_tex.FM4_FORMATS` via `enable_fm4()` |
| brake file names | `<car>_caliperlf.carbin` | `<car>_caliperlf_lod0.carbin` | `fm4_car.py` stages the files under FM3's names (`work\fm4\staged`) |
| car database | | the same `Data_Car` / `Combo_Colors` tables in `Media\db\gamedb.slt` | `fm4_car.py` |

## Live swap (not booted)

`FM3_CAR_SWAP=<fm3 car>=fm4_fer_599gto_11_body` (or `..._aud_r8v10_10_body`). The body nodes are `carbin_fm4_<car>_<material>_<n>` in raw car
space, as `_swap_body` expects. But `_swap_body` moves **every** mesh of the model it loads into the body's place, and the
library glTF also holds the wheels (wheel space), brakes and cockpit. So `fm4_car.py` also writes
`out/imports/cars/fm4_<car>_body.gltf`: the same `.bin`, only the 118 (599 GTO) / 112 (R8) `carbin_` nodes. Use that one for the
swap. Not tested live.

## Tools

| file | what |
|---|---|
| `tools/fm4_carbin.py` (new) | FM4 `.carbin` reader in `fm3_carbin`'s shapes (`parse`, `vertices`, `sections`, `is_fm4`); `python tools/fm4_carbin.py <dir>` checks every file reads to its end |
| `tools/fm4_car.py` (new) | unpack, stage under FM3 names, `fm3_car_library.build` with the FM4 reader swapped in, FM4 colours, `_body.gltf` |
| `tools/fm3_pvs.py` | version 27 (header, 68-byte instances, `fm4_movables_at`) |
| `tools/fm3_collobj.py`, `tools/fm3_sun.py` | the movable list's walk and record size by version |
| `tools/fm3_tex.py` | `BIX1`; `FM4_FORMATS` + `enable_fm4()` (51-54, the 2_10_10_10 decoder); the `.stx` fix-up reading for irregular tables |
| `tools/fm3_track_export.py` | `enable_fm4()` for a version-27 `.pvs`; FM4 sky domes by `SkyboxIndex`; the decal-multiply shader's base slot (version-6 models only) |

## FM3 unchanged

Tsukuba (`fm3_track_export.py`, Ribbon_00) and the R8 V10 (`fm3_car_library.py`) exported with the new tools and with a
copy of the tools with these changes taken out (`work\fm4\orig_tools`, run from `work\fm4\base.cmd`): **byte-identical**
`tsukuba.gltf`, `.bin`, `_shade.bin`, `_L01_shade.bin`, `_anim.bin`, `_props.json`, `_pvsnodes.json`, `_track.json`, all
2,817 texture files; `AUD_R8V10_10.gltf`, `.bin`, `_damage.bin`.

## Open / missing

- **Lighting constants**: FM4's TrackSettings (filmic tone map, IBL, the second weather) are not read; the scene uses FM3's
  lighting path. The note "different trackbin variances you have to take into account to match the lighting & lightbox"
  was not followed up (no FM4 game picture to compare against: FM4 was not booted). No numbers against the game.
- **Aerial views**: from high up the sky dome's lower band (grey / olive) shows above the tree line. From the ground it
  is hidden as in the game. **The sign of `SkyboxHeightOffset` is right** (checked 2026-12-16 by the domes' own geometry):
  FM4's `SKY_TOPG_Skydome_001` is modelled lower (y -613.5 .. 2535) than FM3's domes (Tsukuba 87 .. 2502, Laguna Seca
  -6 .. 2046), so its bottom lands at -613.5 + 430 = **-183.5** m below the camera, as Tsukuba's 87 - 275 = -188 (Laguna Seca
  -324); with -430 it would be -1,043. The band from high up is the camera-centred dome itself (its horizon stays at eye
  level while the ground's horizon drops): FM3's domes are placed the same way. Not changed.
- **Dark blotches on the grass: fixed (2026-12-16).** Cause: the grass tufts (`Yellow`, 75 parts), grass shadow / straw / weed
  cards and the tree walls (`VEG_TOPG_Treewall_*`, `Material__27`) take whole lightmaps from four `.stx` stream copies
  (0x164, 0x28f, 0x292, 0x293, 4 x 4 and 32 x 32 DXT1) whose offsets were unknown: read from the wrong place they were
  black. With the record addresses (table above) the exporter's lightmap dump gives 150 of 150 of those parts black ->
  0 (all lightmapped parts: 154 of 2,145 black -> 4, 200,794 -> 62 vertices). Runway view (`--look-from -300,2.5,-40
  --look-at -60,1,-60`), tuft / card pixels darker than 25: 17.4 % -> 12.9 % (p5 0 -> 22; what is left is the shadow
  cards' own dark lightmap, 0x28f = (65, 71, 84), soft green-dark patches as authored); tree-wall pixels darker than 25:
  68.9 % -> 50.2 % (median 2 -> 25). Pictures before: `fm4_topgear_check*_before_stx.png`; after: `fm4_topgear_check.png`,
  `_check_low.png`, `_check_roofs.png` (`--look-from 150,60,40 --look-at 250,5,-120`).
- **The runway is lighter now** (runway view mean 59 -> 82, the roofs view 59 -> 126 on its centre): its second texture
  (0x171, no `.bix`) is a 4 x 4 white stream copy; before it read garbage (0.47 grey) that darkened the road. With white,
  the generic road recipe gives the asphalt texture (0x16c, mean 0.345) as is. The white runway markings (`RDLINE_*`,
  `rdline_blnd_spec_opac_3`, P[0] = 0.0097, P[1].z = 0.6) are now barely brighter than the asphalt (the X 101 on 126):
  FM4's road / paint balance is not fitted (no FM4 game picture). Also open: the asphalt grain looks coarse.
- Dark pixels on roofs and the car park: not stx. The car park's black patches are `Material__25` (clr_0, vertex-lit, the
  plain colour P[0] = (27, 26, 24) of 255); `BuildingPart` roofs get 0.44-0.48 from their own `.bix` lightmap (0xe7). Not
  changed.
- The cube's HDR values are written to 8 bits unscaled (0..~50 of 255) with the x16 exponent in the JSON. Coarse.
- Car: the FM4 shader byte differences the backport note mentions (shadows blacking out FM4 cars in FM3) concern the game's
  own renderer, not ours. Damage morphs (FM4 stores morph buffers, not FM3's per-vertex damage word) are not read: the
  `_damage.bin` is empty, so FM4 cars do not dent. Glass and lamp settings fall back to defaults (no FM4
  `ShaderSettings\Normal.xml` next to the staged cars). The wheels are only placed in a live race (as for every library car).
- Only Ribbon_00's `.pvs` names the default layout (layouts 0-6 are in the scene as overlays; 8-10 have no `.pvs`).
- No other FM4 track or car was tried (all FM4 tracks have the same file types; the reader handles every `.carbin` kind of the R8 and 599).

## FM3 look (2026-12-16 night)

Measured against Silverstone / Sebring / Tsukuba in the same viewer; all changes behind `fm3_tex.FM4` (Tsukuba
re-exported: 2,834 of 2,834 files byte-identical to the reference). Scratch and measuring scripts in `work/fm4_look/`.
- **Runway**: FM4's `road_blnd_diff_spec_trilin_3` is FM3's road3x with the parameter vectors reordered (from the
  track zip's own `.fxobj`, `fm3_trackshader.py --all`): s0 road, s1 BumpBlend, s2 skids (0x16d); c0 skid tint, c1
  asphalt add, c2 scales (0.55, 1, 0.3). The asphalt was read 9x too coarse (grain 4-7 px -> 1 px). The edges
  `rdedg_blnd_diff_spec_bump_4`: s0 shoulder, s1 road, s2 skids, s4 bump; c1 tint, c2 add, c0.z scale.
- **Lawn**: `shldr_blnd_spec_deposit_5` recipe (lerp of A at UV x 6 and dry grass B at UV x 8 by the part's blend map on
  the lightmap UV): luminance mean 61 / std 5.3 -> 116 / 17.9 (Silverstone's verge 103 / 15.9). The deposit layer is
  not drawn.
- **Light**: FM4's TrackSettings light values are linear (its shaders end in sqrt); `fm4_light()` in
  fm3_track_export.py takes square roots of DarkColor, LightAmbient and SH, sets LightColor sqrt(0.9) x 1.75 (the
  median of 27 FM3 scenes), and takes the tone curves, lum limits, bloom and RoadSpec / RoadGloss from Silverstone
  (FM4 has filmicTone, no FM3 Tone); `clr_0` colours square-rooted. RoadTex written by the export.
- Kept FM4's own sky (Silverstone's dome via import_env put its sun glow where Top Gear's sun is not). Open: the sky
  is more saturated (0.40 vs FM3's 0.07-0.13) and darker against the ground; roof specks; 4 black parts.
- Pictures: `out/imports/world/fm4_topgear_look_{low,high,sun,def}.png`, `_before` beside them, references
  `_ref_silverstone_high.png`, `_ref_sebring_low.png`.
- **Sky (2026-12-17)**: FM4's sky shader `SKY_DIFF_1.fxobj` works in linear light and ends in `sqrt` per channel
  (colour = sqrt(texture x SkyScale + the sun's gain); `fm3_trackshader.py` on it). The export (FM4 only) writes the dome
  texture as its square root (`*_fm4sky.png`) and the scale as sqrt(SkyScale). Sky saturation 0.394 -> 0.214 (low view),
  0.387 -> 0.211 (high); luminance 121 -> 174, 143 -> 188 (FM3: Silverstone 0.128 / 229, Sebring 0.190 / 192).

## A second FM4 track: Hockenheim (2026-12-17)

    tools\fm3unzip\fm3unzip.exe "<FM4 Media>\Tracks\Hockenheim\bin.zip" work\fm4\tracks\hockenheim
    python tools\fm3_track_export.py work\fm4\tracks\hockenheim out\imports\world\fm4_hockenheim.gltf --pvs "<FM4 Media>\Tracks\Hockenheim\Ribbon_00\hockenheim_00.pvs"
    python tools\import_views.py x --ai "<FM4 Media>\AI\Tracks\Hockenheim_00.geo" --n 4     # check cameras on its AI line

~10 min (1,983 model files -> 2,420 meshes, 1.69 M triangles, 195 MB; 4 layouts). Fixed on the way (FM4 only):
- **Sky**: Hockenheim's domes are `SKY_HOCK_001 / 002` (Top Gear `SKY_TOPG_Skydome_001`); the pattern is now
  `SKY_(?!Sun)...NNN` (the sun sphere / flare models are not domes). Before, both domes (114 pieces) drew striped.
- **Road (`road_blnd_2`, FM3's road1)**: the blend value map and the tints in FM4's linear light (IMPORTING.md):
  the value map written as its square root (`*_fm4v.png`), P0 as sqrt(P0), P2 as sqrt(g^2 + P2) - g at the grain's mean.
  The start / finish straight now shows the asphalt with its tyre marks.
- **Open: black asphalt on other layouts' road meshes** (material `asphalt`, 3.5 / 255 on screen): its lightmap's `.pvs`
  entry is an atlas rect (0x2df: scale 0.0625, offset 0.766, 0.859, flags 12), but the export binds the 128 px stream
  copy `bix_002df.png` with the mesh's raw lightmap UV (-5.05..-4.77, -5.88..-5.07): neither the copy nor the atlas
  rect maps those coordinates into range. FM4's shader applies `Light_Map_uvOS` (c116) per material in the pixel shader
  and `uvOffsetScale` (c0) per mesh in the vertex shader (both pairs); where FM4 keeps those per-mesh values for this
  stride-36 mesh is not found yet. Also open: blue blotches on the grass (a mask channel drawn as colour).
  **2026-12-17, partial:** FM4 meshes whose atlas lightmap UVs lie far outside 0..1 (median below -0.5 or above 1.5)
  get no lightmap (`fm3_track_export.py`, FM4 only; Tsukuba's export byte-identical with and without the change,
  2,835 files): layout 2's straight, road region mean 3.5 -> 23.8 with its grain back (still dark: the road shader's
  no-lightmap light is low); layout 3's 3.0 unchanged (another cause).
- Pictures `out/imports/world/fm4_hockenheim_look_v00..03.png` (sheet `_look_sheet.png`).

