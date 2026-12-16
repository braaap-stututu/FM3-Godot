# GT4 import (test, 2026-12-16)

Gran Turismo 4 (PS2, USA v1.01, the user's GT4ReGPU recomp) into glTF for our viewer: one course
(Grand Canyon, not in FM3) and one car. Geometry and base textures; a first pass for future mods.

## Regenerate

```
cd frame-ir\tools
python gt4_vol.py list crs                       # the GT4.VOL tree (ISO path: gt4_vol.ISO_DEFAULT)
python gt4_unpack.py car/pack1/pk0100 ..\work\gt4\pk0100   # a file's PDI deflate blocks
python gt4_car.py ..\work\gt4\run\ram_45.bin escudo_pikespeak_98 --addr 0x1AEA980   # the race's car, from RAM
python gt4_car.py car/pack1/pk0100 pk0100        # a disc car pack (pk0100 = Audi RS6, in FM3)
python gt4_track.py ..\work\gt4\run\ram_80.bin grandcanyon   # -> out\imports\world\gt4_grandcanyon.gltf (+ _tex)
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
- **MDLS**: 0x0C base (0 in files, own address in RAM: pointers absolute), 0x18 low u16 shape count,
  0x3C -> shape pointer table, 0x44 -> texture set, then the draw programs (bytecode: `2B n` LOD n,
  `04 s` draw shape s). Shape: u32 self, f32 position scale (0 = floats), u16 flags, u16 units, u16
  verts, u16; then per unit u32 pointer (files: relative to the shape), u16 quadwords, u16 texture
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
  units). 508 world shapes -> 716 meshes (per texture per 128 m tile), 190849 vertices, 122547
  triangles, bounds x -880..315, y -150..99, z -669..889 m (float world positions: metres). 134
  shapes near the origin skipped (props: trees, tents, people placed by matrices not yet decoded;
  the course's own tree cards and tents placed in world space are in). Top view `work\gt4\top.png`,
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

## Course texture sets

The course's MDLS points at 12 Tex1: 38/49/22/38/1/22 entries, twice. Which one a shape uses is the
draw program's choice (bytecode after the bounds table at MDLS 0x38: per entry 8 corner points,
then `2B 00 04 nn` ...; not decoded). Heuristic in gt4_track.py: shape flags 0x25 -> set 2 (all of
those are props near the origin, skipped); a shape whose texture numbers pass 38 -> set 1; else set 0.
Result: 696 meshes on set 0 (terrain, dirt road: right), 22 on set 1 (the pit building: plausible
truss and garages, `ga2.png`). With every flag-0 shape on set 1 (`ga1.png`) the dirt became dark
asphalt with white marks: wrong, so sets are not per flag; some set-0 shapes may still be wrong.

## Open

1. Course texture-set choice: decode the draw program (heuristic above).
2. Car wheels: not added. The CAR4 has the wheel MDLS (two of 4 shapes, x 0..1.08, y/z +-1.70: a
   normalised wheel, scaled at run time) and a tyre/rim MDLS (9 shapes), but no wheel positions or
   sizes were found in it (its first section is cameras; the second the hull outline points); they
   are in the spec database (specdb, not decoded). Lamp shapes 0..15 (placed by matrices) also left out.
3. Props near the origin (134 shapes) and their placement matrices.
4. A purely static path for courses and race cars: the opaque (encrypted?) blocks.
