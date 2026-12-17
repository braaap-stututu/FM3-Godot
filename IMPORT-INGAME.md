# Imported tracks in FM3 itself (2026-12-17)

The user's goal: an imported track driven in the actual game, with its barriers / collision and its start / finish
line right, while Godot draws the import (the live mirror, LIVE.md). FM3 needs four things for a layout, none of them
its own models (the game's own models of the replaced track stay, unseen when the mirror is watched):

| what | file | for an import |
|---|---|---|
| collision | `Media\Tracks\<t>\Ribbon_NN\<t>_track_NN.col` | `fm3_col.py` writes FM3's layout from any triangles |
| AI line, its width, walls, racing line; **waypoint 0 = the start / finish line** | `Media\AI\Tracks\<layout>.geo` | Forza: as it is; others: `fm3_geo_gen.py` |
| corners, the AI's alternative lines, pit lane | `.seg`, `.irt`, `.pit` | Forza: as they are; others: generated (`.pit` left out) |
| **the grid** (absolute positions + headings), lap length, pit zones | `Media\DB\gamedb.slt` (SQLite): `StartGridPositions`, `Tracks`, `TrackPittingZones` | `import_ingame.py --db` (grid computed from the AI line) |
| collidable objects (cones) | `Ribbon_NN\CollObjs.xml` | written empty |

All of it goes in a **mod variant** (`<FM3 user>\mods\imptrack@<variant>\game\Media\...`, used only with
`FM3_MOD_IMPTRACK=<variant>`; NOTES.md of the recomp: "Mod variant groups"). Nothing of the game is changed.

## Steps

    # 1. the collision (one of):
    python tools/sgto_col.py --course course13 --out ..\work\col\sgto13_own.col        # Sega GT Online: its own collision
    python tools/import_col.py out\imports\world\<scene>.gltf ..\work\col\<x>.col        # any import: from its scene
    #    (FM4: its own .col is converted inside import_ingame.py, --col-from <.col> --game fm4)
    # 2. the AI files, non-Forza tracks (Forza: use the game's own, --ai <Media\AI\Tracks> --ai-name <base>):
    python tools/fm3_geo_gen.py --col ..\work\col\<x>.col --rough auto [--start x,z] [--turn left|right] --out ..\work\col\gen\<x> --crc-from <an FM3 .geo>
    # 3. the mod (the test grid's slot: CrownJewel Ribbon 04 / AI CrownJewel_14_R / Tracks 175); it prints the offset
    #    it moved the import by (--offset auto, the default: centred on the slot's area; see "Where the import lies"):
    python tools/import_ingame.py --variant <x> --col ..\work\col\<x>.col --ai ..\work\col\gen --ai-name <x> --no-pit --collobjs-empty --db [--grid-fm4 <FM4 Tracks id>]
    # 4. a race the AI drives (hidden, the test profile imptest, PFP-3 off so our database is read), then the check:
    & .\tools\bg_run.ps1 -Priority belownormal -Env 'FM3_MOD_IMPTRACK=<x>;FM3_MOD_PFP3=off;FM3_PROFILE=imptest' -Cmd 'powershell -ExecutionPolicy Bypass -File tools\live\ingame_drive.ps1 -Out ..\work\ingame\<x> -Seconds 120'
    python tools/ingame_check.py ..\work\ingame\<x> --geo <the mod's CrownJewel_14_R.geo> --col <the mod's .col>
    # 5. watching it: the live viewer with the import's scene in CrownJewel's place, moved by the mod's offset
    #    FM3_TRACK_SWAP=crownjewel=<scene>;FM3_SCENE_OFFSET=<dx>,<dz> (world_view.gd; the swap wins over CrownJewel's
    #    per-layout scenes)

## What was measured (FM3's own files, 2026-12-17)

- **`.col`** (`fm3_col.py` docstring has the layout): file header words 0 / 1 are the **cell grid's size** (not
  constants: written as Sebring's 14 x 12 for CrownJewel's 18 x 7, the game found no ground: the cars fell 670 m),
  100 m cells with an 8 m margin, 32-byte vertices whose word at +16 is the **vertex normal** packed x 11 / z 11 /
  y 10 bits (the mean of the faces at the vertex; vertices split at hard edges; up = 0x7fc00000), 32-byte triangles
  (surface << 16, three vertex offsets, the face normal), 12 x 12 lookup squares of 10 m. Rebuilt from its own
  triangles, CrownJewel's collision has the same cells and squares (5 of 11,664 squares differ, by a duplicate
  triangle) and **drives the same in the game** (cars 0.13-0.25 m above it, 1.6 laps in 75 s, as the original).
- **The grid's bounds must cover the replaced track** (`fm3_col.write(extent=)`, `import_ingame.slot_extent`): the
  old track's objects (crowd, props) are looked up in the grid; Sega GT Online's oval alone (10 x 6 cells) crashed the
  game right after loading the spectators (a read at guest 0x100000000).
- **Surfaces**: the triangle's surface is the entry's number in `Media\Physics\surfaceTypes.xml` (FM3: 47; FM4: the
  same 47 then its own 7; Top Gear's ground uses 55, past FM4's list: written as grass).
- **AI files** (`fm3_mlp.py` re-writes all 513 FM3 files byte for byte): coordinates are the collision's,
  (geo X, geo Z height, geo Y) = the game's (x, y, z) (heights within 3 mm on Sebring); the stream's car matrices
  (LIVE.md) are the same space. `fNormal` = the left lateral vector times the half width; the chi values are in half
  widths: kerbs at +-1 (more where kerbs reach out), walls where the collision surface ends or a steep face stands
  (FM3's CrownJewel 14_R: 1.3 to 14), the racing line within about +-0.8. `fPeakCurvature`: radians per waypoint
  (2 m), + = left. `.irt`: five alternative lines per segment as offsets from the racing line (knots in percent,
  two floats each); generated as zero offsets (FM3's own column 5 is so).
- **The grid is in the database, not the AI line**: moving the line's start by 200 m left the cars where they were;
  `StartGridPositions` row 175 (8 places used, positions + heading vectors) matches the test grid's cars within
  0.29 m. FM4 keeps its grid relative to the line (metres back from the start line, metres right, yaw):
  `import_ingame.grid_positions` turns either into FM3's rows (FM3's own grid rebuilt from its line: 0.13-0.45 m).
- **The generator against FM3's own layout** (CrownJewel 14_R from its collision and a lap roughened to every 10th
  point + 1.5 m noise): centre within 0.81 m (median), half width 4.69 m vs 4.57, walls |diff| 0.09 / 0.12 half
  widths, kerbs 0.01, racing line corr 0.80, height 1.6 cm.

## Where the import lies, and what the game needs around it (2026-12-17, Sega GT Online course 13)

The game keeps the replaced track's models, crowd and regions; the import must fit them:
- **Inside the replaced layout's area**: course 13's oval at its own place (reaching 430 m past CrownJewel's area) hung
  the game while loading (`sub_8284D710`, a search over 132-byte records with neighbour lists: the old track's regions);
  moved by (243, -485) into the area it races. `import_ingame.py --offset auto` (the default) centres the import's
  collision on the slot's; the viewer draws the scene moved the same (`FM3_SCENE_OFFSET`). Pick a slot at least as
  large as the import (CrownJewel 04: 1,721 x 630 m).
- **Open: which positions hang.** FM4 Hockenheim (1,593 x 876 m) centred on CrownJewel 04 (1,721 x 630 m) hangs in the
  same function. Not explained by the distance to CrownJewel's placed objects (Hockenheim centred lies within 75 m of
  them; Top Gear, which raced, had 46 % of its line over 150 m away), nor by the crowd, CollObjs or the replay cameras
  (positions by lap fraction). The function walks lists of 132-byte records (an id list ended by -1, 6 remembered as
  visited): a region graph of the old track; a point in none of its regions may cycle for ever. Also ruled out
  (2026-12-17 afternoon): the slot's size (`--slot crownjewel14r0`: the same race on CrownJewel's Ribbon 00 geometry,
  1,721 x 1,224 m, Tracks 175's ReverseIndex set to 0 in the mod's database: Ribbon 00 loaded, the same hang), the
  crowd (`--crowd-empty`), the pit lane (`--no-pit` now writes an empty .pit; with no pit zone in the database the
  game does not even open it). The same Sega GT Online files hung at the oval's own place and raced moved by
  (243, -485): the cause depends on where the line lies, not on its files. Hockenheim's bisects: its collision with
  CrownJewel's own AI files and grid loads; with FM4's line or a line generated on it (`fm3_geo_gen.py`, FM4's line as
  the rough lap) it hangs, at three offsets (centred, (0, 0), (100, -400)) and in both slots: the hang needs an AI line
  lying over the new collision, at some placements. Next: read
  sub_8284D710 / its caller sub_82849878 (which records, built from what), or use a larger slot (a Free Play
  layout: tools/live/live_track.ps1's tour route instead of the test grid).
- **The collision grid spans the replaced layout too** (`fm3_col.write(extent=)`): smaller, the game crashed (a read
  at guest 0x100000000) loading the old track's objects.
- **A floor**: one grass quad 30 m under everything, over the whole grid (`convert_col`), so nothing of the old track
  is looked up over empty space.
- **AI files** (all checked in the game with the generated files):
  - `.irt` knots are waypoint offsets inside the segment, 0 .. length - 1 (23,120 of 23,120 blocks in 80 FM3
    layouts): written as 0 / 100 the AI took 300 ms a frame and the game stalled.
  - `.irt` `trackName` = the file's own name (written as the slot's, `CrownJewel_14_R`).
  - No segment shorter than 20 waypoints (FM3's shortest: 22): with 6-11 waypoint pieces every AI car stopped off the
    track after them.
  - No kinks: the centring moves at most 1.5 m a pass (a whole step jumped onto a crossing road: a 162 degree fold),
    then no step may turn more than 8 degrees (`despike`).
  - Walls at least 0.25 half widths beyond the kerbs (the oval's outer wall is at the asphalt's edge).
- **Generated line against FM3's own** (CrownJewel 14_R, its collision, a roughened lap): the AI races it cleanly, at
  about 80 % of the pace of FM3's hand-made line (the racing line here is an elastic band, not FM3's).

## Results in the game (AI drives the player, test grid slot)

| track | collision | AI line | grid | result |
|---|---|---|---|---|
| FM3 CrownJewel 14_R (check) | rebuilt | moved 200 m | FM3's | 1.3-1.65 laps in 75 s, as the original |
| **FM4 Top Gear** | FM4's, converted | FM4's | from FM4's rows | all 8 cars start on Top Gear's grid and finish the 2.9 km lap (90-119 s, 85-103 km/h) |
| FM3 CrownJewel 14_R, generated AI | rebuilt | generated from the collision | from the line | the AI races on the road (chi <= 1.3), ~80 % of FM3's pace |
| **Sega GT Online course 13** (oval) | SGTO's own (`sgto_col.py`) | generated (`--rough auto --turn left`) | from the line | moved (243, -485): all 8 cars start on the oval and finish the 2.4 km lap, 2.7-3.4 km in 120 s at 81-102 km/h, on the collision (0.04-0.25 m), chi <= 1.1 |

## Per game

- **FM4** (and FM2: FM3 already has FM2's only track): everything from the game's own files. `--grid-fm4 <id>` reads
  the grid from FM4's `gamedb.slt` (Top Gear 220, Hockenheim 250).
- **Sega GT Online**: its own collision (`sgto_col.py`: `col_<course>_coli.zip`, the oval's road / walls / lawn);
  no AI line found in the course archives, so the lap is found on the road (`--rough auto`); course 13's collision has
  only the oval (the infield road course is scenery), run anticlockwise (`--turn left`), the start line beside the
  grandstands (`--start`).
- **PGR4** (`<City>_game.pak`): per route `RT` (gates: position + direction, 13 for Macau's route 0, then more
  records), `CL` (the route's collision, little-endian: u32 size, u32 vertex count, u32 4, f32 origin x / z, f32 16,
  1/16, a 256-entry offset table, the vertices as f32 x, y, z, then 256 blocks: u32 a, u16, u16, **u32 triangles**,
  u32, 8 bytes, 16-byte triangle records: three (u16 index low bits, u16 (flag << 8) | index bits 16-23), u32 -1;
  then edge records; `pgr4_col.py`: 90,291 faces, 12,459 barrier edges; CL00 is the whole street network, every
  route's streets), `CV` (boxes:
  min / max corners + an id: a spatial index). The route's own path is not in RT (only its gates and local offsets);
  the remaining per-city file `<City>_mad.bpr` ('BZR2', 693 KB; not zlib or XMem LZX at its header offsets) probably
  holds it. Not driven in the game yet.
- **GT4**: the course comes from a RAM dump (GT4-IMPORT.md; the dumps are no longer in work\gt4\run: a new one needs a
  hidden GT4 boot); its collision (the "runway") is not decoded; `import_col.py` from the
  scene needs the road's materials named, which GT4's textures are not.
