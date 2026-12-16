# GT4 import (test, 2026-12-16)

Gran Turismo 4 (PS2, USA v1.01, the user's GT4ReGPU recomp) into glTF for our viewer: one course
(Grand Canyon, not in FM3) and one car. Geometry and base textures; a first pass for future mods.

## Regenerate

```
cd frame-ir\tools
python gt4_vol.py list crs                       # the GT4.VOL tree (ISO path: gt4_vol.ISO_DEFAULT)
python gt4_unpack.py car/pack1/pk0100 ..\work\gt4\pk0100   # a file's PDI deflate blocks
python gt4_car.py ..\work\gt4\run\ram_45.bin escudo_pikespeak_98 --addr 0x1AEA980 --wheels "0.861,0.185,-1.270,0.190;0.879,0.184,1.270,0.190"   # the race's car, from RAM
python gt4_car.py car/pack1/pk0100 pk0100        # a disc car pack (pk0100 = Audi RS6, in FM3)
python gt4_track.py ..\work\gt4\run\ram_80.bin grandcanyon   # -> out\imports\world\gt4_grandcanyon.gltf (+ _tex)
python gt4_setcheck.py <vu1rec.bin> <ram.bin> [--sequential]  # texture-set rule against a VU1 recording
python gt4_texcheck.py <primlog folder> <ram.bin>             # our texture decoding against the game's
python gt4_wheels.py <vu1rec.bin> <ram.bin> <CAR4 address>    # wheel placements from a VU1 recording
```

The course needs an EE RAM dump of a race (below). To make one (hidden, through bg_run, from our own
copy of the exe in `work\gt4\run`: gt4pc.exe, openxr_loader.dll, fonts, gen, a gt4.ini with
1280x720 windowed, wheel off, memory_card none):

```
& tools\bg_run.ps1 -Priority belownormal -Cmd 'cd /d "<run>" && "<run>\gt4pc.exe" --boot "<iso>"' -Log <run>\run1.log `
  -Env 'GT4_HIDDEN=1;GT4_AUDIO=0;GT4_DIRECT_RACE=grandcanyon;GT4_SHOT=50,80;GT4_SHOT_RAM=1;GT4_RUN_SECONDS=85'
```
(about 2 minutes; writes frame_<t>.png and ram_<t>.bin = EE RAM from 0x600000; exits by itself.)
A car of one's choice: `GT4_DIRECT_RACE=grandcanyon,<car label>` (labels from the game's GTID table, e.g.
escudo_pikespeak_98, 2000gt_67-style names; the table sits in RAM after the bytes `GTID`: u32 count,
(u32 string offset, u32 id) pairs, then u16-length-prefixed labels). ram_45.bin is the Escudo run
(`GT4_SHOT=45;GT4_RUN_SECONDS=47`); its CAR4s are at EE 0x01A54980 (another car) and 0x01AEA980 (the Escudo).

## Formats (decoded here)

- **GT4.VOL** (RoFS): header magic `RoFS` bitwise NOT; names NOT-ed, ended by 0xFF; directory entry
  `name | 1<<24, n, child[n]` (child[0] = parent), file `name | t<<24, sector, size, stored size`
  (t 0 raw, 2 compressed). 2722 files. `gt4_vol.py`.
- **PDI deflate block**: `C5 EE F7 FF`, u32 -size, raw deflate. Big files (cars, crs) are runs of
  such blocks, each sector aligned. But some blocks are neither PDI nor plain (entropy 7.96; raw
  inflate fails at byte 9): the first block of every `crs/cNNNN` and the first 6 KB of each car pack.
  Encrypted or another packer; the game's decoder was not found in the decomp (the RoFS classes are
  `RoFS::Deflated::PageManager` / `IInflator`, around func_0060B8C0). Courses therefore come from RAM.
  Note: `crs/` is not "courses" only: c0012 is fonts / IME dictionaries, c0032.. hold 20 CAR4 each.
- **CAR4** (car pack, in the clear): offsets at 0x10..; MDLS model sets (body + LODs at w[6], others:
  wheels and smaller parts, not exported), `Pat0` blocks.
- **MDLS**: 0x0C base (0 in files, own address in RAM: pointers absolute), 0x16 u16 model count,
  0x18 low u16 shape count, 0x1E u16 texture LODs, 0x38 -> models (40 bytes: byte 1 bounding points,
  +4 -> points, +0x18 -> draw program), 0x3C -> shape pointer table, 0x44 -> per texture LOD a list of
  Tex1. Draw programs: the bytecode of `ModelSet2___render` (GT4ReGPU `src/game/runtime/model_render.c`),
  interpreted by `gt4_mdls.draws` (see "Course texture sets" below).
  Shape: u32 self, f32 position scale (0 = floats), u16 flags, u16 units, u16 verts, u16; then per unit u32 pointer (files: relative to the shape), u16 quadwords, u16 texture
  (low byte; unit texture n = Tex1 entry n-1, 0 none). `gt4_mdls.py`.
- **Units** are VIF code for VU1 as in the native renderer's notes (positions at 00: V3-32 floats or
  V3-16 ints x scale; UV at 40: V2-32 or V2-16 4.12; colours at 80: V4-8, or V3-8 normals; then
  STMASK + masked S-8 at 40 writing the strip counts). `gt4_vif.py` replays them into a VU memory
  picture and makes strip triangles.
- **Tex1**: u16 textures, u16 uploads, -> entries (0x28: GS TEX0 .. CLAMP), -> uploads (12 bytes: data
  pointer, DBP, DBW, w, h; PSMCT32). `gt4_tex.py` writes the uploads into an emulated 4 MB GS memory
  with the PS2 swizzles and reads every TEX0 back (PSMCT32/16, PSMT8, PSMT4, CLUT CSM1 with CSA).

## Results

- Course `out\imports\world\gt4_grandcanyon.gltf`: course MDLS at EE 0x00C34B00 (8.1 MB, 642 shapes, 5026
  units). Every draw of the course's programs (below): 508 world shapes plus 831 placed props, 1122
  meshes (per set and texture per 128 m tile), 909887 vertices, 610449 triangles, bounds x -315..880,
  y -150..99, z -669..889 m (float world positions: metres; the old note had x mirrored). Top view `work\gt4\top.png`,
  aerial `work\gt4\track_aerial.png`: whole circuit, pits, canyon walls, in place.
- Car `out\imports\cars\gt4_escudo_pikespeak_98.gltf`: **Suzuki Escudo Pikes Peak (1998)**, not in FM3
  (no Suzuki at all there). From the race's RAM: the cars a race loads are not byte-equal to any clear
  CAR4 on the disc (sizes, geometry and texel bytes searched in every car/ and crs/ block): the race
  models must come from the opaque blocks. Body LOD 0 (shapes 16..23 of 54), 4503 vertices, 3239
  triangles, 31 materials; 5.07 m long (wing included), 2.33 m wide, 1.44 m high. Lifted 0.33 m:
  ground at y -0.328 (FM3: median -0.327 over 36 cars, 10-90 % -0.356..-0.301). Front -z.
  `work\gt4\escudo_final.png` (rear 3/4: SUZUKI on wing and doors reads right).
- `car/pack1/pk0100` (disc) is an Audi RS6, which FM3 has; the disc packs are not mapped to names
  (no table found; the GTID label table maps labels to ids, not to packs).
- Textures: car 54 entries decoded (logos, lamps, windows coherent: swizzles right); course sets 0
  (38) and 1 (49).

## Orientation (settled)

No mirror: GT4's axes are glTF's (y up; cars front -z). Two checks: with x mirrored the Escudo's
SUZUKI wing lettering read backwards (`work\gt4\escudo1.png`), unmirrored it reads right
(`escudo_final.png`); the unmirrored top view (`work\gt4\top2.png`) has the course outline of the HUD
map (`work\gt4\hudmap.png`, cropped from frame_80.png) the same way round: hairpin complex top
left, long left side, zigzag bottom middle, right side up to the pit straight across the top. No
readable banner was found at ground level (the banners use texture sets not exported).

## Brightness

The GS modulates texture x vertex colour / 128 (0x80 = 1.0): texels are written doubled (clamped
at 255), alpha doubled (0x80 opaque), vertex colours /128 clamped to 1 (COLOR_0). The ground views
(`work\gt4\ga2.png`, pits at 300, 42, 60) are now of normal brightness.

## Course texture sets and props (decoded 2026-12-16)

**Rule.** The draw program picks the set: opcode `2B s` (44: u16) selects Tex1 number s of the list for the
current texture LOD (`(*(self+0x44))[lod][s]`, then `func_00499728` / `func_0049CE88` make it current); the
following `04 n` / `05 n16` draw shape n, whose unit texture numbers index that Tex1 (entry n-1). `2B` is not
a LOD (the old note was wrong; that also misled gt4_car's LOD guess). LOD is opcode 7 (16 bytes, n, n
branch offsets by distance; branch 0 nearest). Other opcodes on the way: 12 / 13 push / pop matrix, 15 load,
16 M = N * M (inline 4x4, row vectors v' = v M), 17 translate in the matrix's frame, 18 scale, 20 / 21 / 22
rotate X / Y / Z in degrees (`gfx_matrix.c`), 68-76 the same from the model's variables (`*(*(self+0x7C)+4)`),
10 bounds test, 6 / 77 switches on a callback / a variable (77: the crowd's and flags' animation frames),
80 / 81 an external texture set (registerExternalTexSet: environment map, wheel blur). `gt4_mdls.draws`
walks every model's program along the nearest path (LOD 0, visible, callback 0, variables from RAM) and
returns (model, shape, set, matrix, external, stack depth) per draw.

Result for Grand Canyon (1205 models, 642 shapes): 1339 draws of 556 shapes; every shape has exactly one
set. Shapes per set (all 642): before (heuristic) 502 / 10 / 130 / 0 / 0 / 0, after 101 / 78 / 113 / 102 /
43 / 205 for sets 0..5; only 198 shapes kept the same set. Texture LOD 0 only (the game used it in every
recorded call).

**Proof at run time** (`gt4_setcheck.py`): a hidden race with `GT4_NATIVE=0;GT4_VU1_RECORD=<file>,<from>,
<every>,<count>`: each record is a VU1 call with its data memory; TOP is VU state word 232; at TOP+D9 an A+D
block holds the GS registers the program sends, TEX0_1 among them. The unit is found by its first three
positions; the predicted entry's TEX0 must equal the recorded one (all fields but CLD, TBP and CBP
included: the Tex1 in RAM carry absolute GS addresses). Programs entered 0x28 bytes later do not send the
block (stale; measured in a sequential recording: 0 of 7400 calls changed it), so the sparse check counts
only the sending entries (`SEND`), the sequential one tracks the TEX0 in force.
- Sequential (every call, 15000 at 75 s, `run\vu1rec_all.bin` + `ram_76.bin`): 4068 agree, 36 disagree
  (the shapes not on our path), 24 shapes; old heuristic 2412.
- Sparse (every 7th from 70 s, 20000, `run\vu1rec.bin` + `ram_78.bin`): 3620 agree, 0 against the rule;
  5 calls of 3 shapes our path does not draw (607, 614, 615: other variable branches, recorded set 4);
  50 shapes; old heuristic 1751 of 3625.
- Set 4 (one 64x64 glow) is drawn with ALPHA 0x8000000048 = Cs x As + Cd: additive light flares;
  gt4_track writes them as a cut-out of the bright core (`--additive 4,2:5`; 2:5 is the same glow in set 2,
  shapes 297 / 301, not in any recording: inferred). Without it they showed as dark squares
  (`cmp\dirt_final.png` vs `dirt_final3.png`).

**Props.** The 134 shapes near the origin are placed by the programs themselves (push, translate,
rotate Y or a full matrix, draw, pop): 831 placed draws (69 shapes: tents, vans, trucks, trees, crowd,
flags, trusses, the start arch); exported in place. The scene grew to 1122 meshes, 909887 vertices,
610449 triangles (the crowd: shapes 282 / 284, 1678 vertices, 330 instances, half of it).

**Texture decoding bug (fixed).** PSMT4 / PSMT8 column tables: odd columns are the even one with its halves
exchanged (v ^ 64 / v ^ 32, PCSX2's columnTable4/8); gt4_tex had rows r +- 2, one nibble off: rows 4-7 and
12-15 of every block wrong (letters on banners chopped, 'dotted' pit building, car decals). Proof
(`gt4_texcheck.py`): a hidden race with `GT4_PRIMLOG=80;GT4_PRIMLOG_GAME=1;GT4_PRIMLOG_FRAMES=1;
GT4_PRIMLOG_TEX=1` dumps the textures the game's GS emulation made (`run\prim\`); 43 course textures of
that frame compared: before mean |diff| 5.8 (max 13.1, 6 of 43 exact), after 0.0 for all 43.

**Pictures** (`work\gt4\cmp\`, `*_before` = `work\gt4\before\` scene, `*_final` now): pit building
(`pit2_*`), start / grandstands (`start_*`), dirt road and paddock (`dirt_*`, `dirt_final2`), high view
(`high_*`), the game's own camera at 80 s (`game80_*_fov36.png` vs `run\frame_80.png`; camera from the VU1
recording `run\vu1rec_cam.bin`: eye 502.34, 36.85, 24.77, forward 0.999, -0.03, 0.027; the game's
projection is 60 deg wide, `FM3_FOV=36` vertical in 16:9 lines up) and `banner_zoom_final.png` (game /
now / before: the RED LINE boards in the same places, reading the same way). Region mean |diff| against
the game frame (lighting and sky differ, so only a weak measure): hill 58.6 -> 53.2, ground 28.6 -> 28.3,
left banner 48.1 -> 45.3.

## Car (2026-12-16)

- Body from the first model's draw program (LOD branch 0): shapes 16, 17, 20, 21, 22, 23. Left out: the lamps
  0..15 (under a pushed matrix the game's code fills) and 18 / 19, drawn with external set 0 (environment
  map layers; before they were exported with entry 0 of the car's set on top of the paint).
- The car's three Tex1 (33 / 28 / 26) are all set 0 in its program, so its set choice was right; the
  texture fix above made its decals read (`cmp\rear34_carafter.png`, `side_carafter.png` vs `_carbefore`).
- Wheels (`gt4_wheels.py`): measured in a VU1 recording of the Escudo's race (`run\escudo_rec\`,
  CAR4 at 0x01AEAC00 there): wheel call matrix x inverse of the body's (shape 16), scales unfolded. The
  wheel model set is CAR4 word 11 (radius 1.70 normalised); front centres (+-0.861, 0.185, -1.270), rear
  (+-0.879, 0.184, 1.270), scale 0.190 (radius 0.323 m), 33 calls agreeing to 1 mm. Right wheels are the
  left ones turned 180 deg about y (the game's matrices). With wheels the ground is the tyres' bottom: lift
  0.189 (ground at -0.327 as FM3's median). Hubs look black: the rim may take the external (blur) set.

## Open

1. Wheels come from a recording, not from the spec database (specdb not decoded): another car needs its own
   recorded race (`gt4_wheels.py`). Lamps 0..15 still left out (their matrices come from game code).
2. Shapes on other branches are not exported: 86 shapes (other LODs, other animation frames of crowd and
   flags; 3 of them were drawn in the recording with set 4).
3. Additive flares approximated as cut-outs; the viewer has no additive mode.
4. A purely static path for courses and race cars: the opaque (encrypted?) blocks.

## FM3 look (2026-12-17)

`python tools/import_env.py out/imports/world/gt4_grandcanyon.gltf --from amalfi` (Amalfi's cloudy sky, sun and
TrackSettings; IMPORTING.md). Every course material carries the PS2's baked vertex light, so the exporter marks them
`fm3_vlit` (FM3's vertex-lit track shader) with `fm3_vlit_mod` 1.5: from the game's own camera (frame_80, FM3_FOV=36)
region means ours / game: hill 125 / 121 (before 80), ground 113 / 100 (84), sky 197 / 153 (61, the old dark-grey
background); mean |diff| hill 52.0 -> 43.1, ground 38.2 -> 26.2, sky 92.4 -> 53.6. At 1.0 the hill was 82 (FM3's
exposure darkened it). No AO bake (every primitive already has vertex colours). Picture
`out/imports/world/gt4_grandcanyon_look_game80.png`.
