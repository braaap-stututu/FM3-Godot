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
    # 3. the mod (the test grid's slot: CrownJewel Ribbon 04 / AI CrownJewel_14_R / Tracks 175; --slot crownjewel14r0
    #    the same race on Ribbon 00's geometry); it extends the slot's visibility cells for the line (see below):
    python tools/import_ingame.py --variant <x> --col ..\work\col\<x>.col --ai ..\work\col\gen --ai-name <x> --no-pit --collobjs-empty --db [--grid-fm4 <FM4 Tracks id>]
    # 4. a race the AI drives (hidden, the test profile imptest, PFP-3 off so our database is read), then the check:
    & .\tools\bg_run.ps1 -Priority belownormal -Env 'FM3_MOD_IMPTRACK=<x>;FM3_MOD_PFP3=off;FM3_PROFILE=imptest' -Cmd 'powershell -ExecutionPolicy Bypass -File tools\live\ingame_drive.ps1 -Out ..\work\ingame\<x> -Seconds 120'
    python tools/ingame_check.py ..\work\ingame\<x> --geo <the mod's CrownJewel_14_R.geo> --col <the mod's .col>
    # 5. watching it: the live viewer with the import's scene in CrownJewel's place
    #    FM3_TRACK_SWAP=crownjewel=<scene> (world_view.gd; the swap wins over CrownJewel's per-layout scenes; with
    #    --offset also FM3_SCENE_OFFSET=<dx>,<dz>)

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
- **The visibility cells (found 2026-12-17 afternoon; this was the load hang):** the game picks the replaced layout's
  visibility cell (.pvs) by the AI line's lap section, about one per 25 waypoints (50 m). CrownJewel 04 has 25 cells;
  a longer line asks for more (Hockenheim's 2,300 waypoints: cells 67-69 at its grid) and `sub_8284D710` reads past
  the cell records: whatever lies behind decides between a hang (Hockenheim: a list of FF0000xx words, walked for
  ever), a crash, or luck (Top Gear, and Sega GT Online's oval once moved: zeros). Found with FM3's
  `src/hooks/region_probe.cpp` (`FM3_REGION_PROBE=1`: each call's id list and records; the record vector holds 25
  entries = the cells). **Fix**: `import_ingame.py` writes the slot's .pvs with at least waypoints / 25 + 16 cells
  (`fm3_pvs.extend_cells`: the last cell copied on, in the cells after the header and in the per-cell lists at the
  file's end). With it Hockenheim races and course 13 at its own place too: no offset is needed (`--offset` stays for
  placing an import elsewhere; the viewer then needs `FM3_SCENE_OFFSET`). Ruled out on the way: the slot's area, the
  crowd, CollObjs, replay cameras, the pit lane.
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
| **Sega GT Online course 13** (oval) | SGTO's own (`sgto_col.py`) | generated (`--rough auto --turn left`) | from the line | moved (243, -485): all 8 cars start on the oval and finish the 2.4 km lap, 2.7-3.4 km in 120 s at 81-102 km/h, on the collision (0.04-0.25 m), chi <= 1.1; **with the per-segment AI data (15:28): all 8 cars 5.8-6.2 km in 150 s at 140-149 km/h, chi <= 0.28** |
| **FM4 Hockenheim** (4.6 km) | FM4's, converted | FM4's | from FM4's rows (250) | with the visibility cells extended (108): 8 cars start on its grid, 7 finish the lap in 117-137 s at 94-101 km/h, 0.08-0.25 m above the collision |
| **PGR3 London, route 1** (3.3 km) | PGR3's route collision + scene patches + walls (`pgr4_col.py`) | **PGR3's own route line** (`--line`, `fm3_geo_gen --no-centre`) | from the line | **all 8 cars race the whole 200 s, 6.1-6.5 km at 109-118 km/h, 0.0-0.4 m above the line, chi <= 0.96 (one 1.50); no falls** (with the per-segment AI data, below) |
| **PGR3 Tokyo, route 1** (2.7 km) | the same tools, first try | PGR3's own route line | from the line | **all 8 cars race the whole 200 s, 2-3 laps (4.8-6.4 km) at 86-116 km/h, no falls** |

## Watching it in Godot (2026-12-17)

`tools/live/ingame_live.ps1 -Gltf <abs>\out\imports\world\<scene>.gltf -Name <x>` (through bg_run, with the mod's
`FM3_MOD_IMPTRACK` and, for an import moved by `--offset`, `FM3_SCENE_OFFSET=<dx>,<dz>`): boots the test grid race, the
live viewer on the import's scene (`FM3_FOLLOW_TRACK=0`), saves Godot's picture and the game's a few times. FM4
Hockenheim (centred: `--offset auto`, -90.8 / -256.5): Godot shows Hockenheim round the game's race (the bumper
camera, the HUD's place and speed, the other cars' names ahead; `out/live/ingame/hockenheim-*-godot.png`); the game's
own picture is grey ground and CrownJewel's distant scenery (its models are the replaced track's).
**The added visibility cells hold every object** (`fm3_pvs.extend_cells` with `union_cell`: all cells merged): with
copies of CrownJewel's last cell the AI cars crawled at Top Gear's own place (60-290 m in 140 s), with the merged
cell they race there (2.2 km in 100 s at 80-82 km/h); the game seems to judge a car's surroundings by its cell.
Hockenheim at its own place crawled (7-25 km/h, with either kind of added cell; centred it raced): **solved with the
per-segment AI data** (FM4's own `Level1..3\Hockenheim_00.bin` and `SegmentProfiles\hockenheim_00` copied in; its
line has 22 segments, CrownJewel's data 13): at its own place all 8 cars race 200 s, 5.5-5.6 km at 98-101 km/h, no
NaN (2026-12-17 15:25). Course 13 and Top Gear race at their own places.

London in Godot (2026-12-17 15:50, `ingame_live.ps1 -Name london5 -First 280`): Godot follows the race on PGR3's
streets at the game's speed (89 / 91, 100 / 101, 123 / 124 km/h, Godot / game HUD), the player in lap 3 of 3 (last lap
1:34.5). London's textures take ~260 s to load and compress at background priority: shots before that come out empty.

## As DLC: an environment of its own (2026-12-17 evening, `tools/import_dlc.py --host`)

**PGR3 London races in FM3 as a new venue of Free Play, nothing of the game replaced:** environment select lists it,
track select shows its layout (3 laps, 3.29 km), the race loads on London's collision and AI line, and all 8 cars
race 150 s at 116-119 km/h, on the line (chi <= 1.17), 0.0-0.3 m above the collision (`work/dlc_envscan.ps1 -Pick 25
-Record 150`, then `ingame_check.py`). Build:

    python tools/import_dlc.py --host Mugello --media ImpLond --name "PGR3 London" --plain-names
        --col <london.col> --ai <dir> --ai-name london1

How FM3's DLC works (Disc 2's track packs 0045 / 0060 as the model): the recomp mounts every finished package in
`<user>\dlc\<name>` (`<name>.license` = mask as 8 hex digits + CRLF, written last; `<name>.title` = UTF-16LE name).
`Media\DLCZips\<x>_pri_<n>.zip` overlay `game:\Media`; `zipmount.xml` mounts others elsewhere (a track's models at
`Tracks\<Name>\bin\`); `stringtables.xml` + `StringTables_pri_<n>.zip` replace whole string tables. Database rows:
`media/db/patch/<priority>_merge.slt` (the recomp unpacks it beside the zip; the game runs `INSERT .. SELECT * FROM
filedb.<table>`: rows with new ids are added). Disc 2's own track rows are already on the disc; a new track brings
its own.

What the package holds (found step by step, each a crash or a hidden venue first):
- **An environment of its own** (`--media`, as long as the host's name): a new ribbon of an existing environment
  crashes the load (CrownJewel 20 and 31, also with CrownJewel's own files), an existing ribbon would replace that
  layout's files for everyone. The host's models (`media\tracks\<host>\bin.zip`, Mugello 68 MB, the smallest)
  copied with their members renamed raw (`<host>out.N.rmb.bin`, `<host>.stx.bin`; LZX data and CRCs as they are,
  `zip_rename`) and mounted at `Tracks\<media>\bin\`; the host's environment files under the new name
  (TrackSettings, cube map, cones, brake markers, smoke; the audio bank keeps its name: the ribbon's audio file says
  `soundbank="Mugello"`); the visibility file's object-set name (`Mugelloout`, length-prefixed) renamed the same way.
- **The rows**: Environments (a venue: `MediaName` = the new name), Tracks (ribbon 0, the host's TrackType: 2 means
  reverse and `<media>_<rb>_R.*` files), StartGridPositions, and the host layout's SplitPoints, GraffitiPoints and
  TrackStartingMerges.
- **The files loose**, in the folder named after the zip (`DLCZips\0001_pri_70\media\...`): the game looks there
  for a file its zips lack, and reads it through the recomp's file system. **Read from a zip of ours by the game's own
  zip reader, every file crashed the race load** (memory corruption ~0.3 s in: vtables of the executable overwritten),
  whatever it held: stored members (method 0) of FM3's own zips are only a few tiny files. So the zip keeps only the
  database patch (unpacked by the recomp). FM3's zips also carry a central-directory extra field 0x1123 = the member
  data's absolute offset: written too (`write_zip`, `fm3_extra`).
- `lzx_stored`: Xbox LZX that only wraps the bytes (uncompressed blocks, one per 32 KB chunk; round-trips through
  src/lzx.cpp's framing), for members the game must read from a zip.

**Names (solved, 2026-12-17 night):** Free Play lists the venue as **"PGR3 London", "London, England", with the UK
flag** (sorted among the others; `--country-from Silverstone`), Track select names the layout; 7 of 8 cars raced the
recorded 120 s at 116-122 km/h from there (the 8th, the player's car, sat on the grid). How:
- The names are `_&<table << 16 | key>` references (Environments table 0x09FA, Tracks 0xC992; keys 0xF000 + 3 x the
  venue's number). An LSB2 `.str` (FM3-FORMATS.md) has three sections, all of which the new keys must be in
  (`lsb2_add`; every disc table round-trips byte for byte): **A** (sorted keys, offsets, the UTF-16BE texts), **B**
  (sorted keys, each with the 1-based index of its identifier name and the name's offset; the ASCII names
  `IDS_DisplayName_16` ... in index order; new: `IDS_Imp_<key>`), **D** (the keys in name order). With A alone the
  venue stayed hidden.
- The game does not apply a package's `StringTables_pri_<n>.zip` of ours (with the disc's Twin Ring Motegi renamed
  in it, the menu kept the disc's name). So the recomp's zip overlay (FM3 `src/kernel/zip_overlay.cpp`, which
  rebuilds the game's zips with mods' files) now also takes an installed package's `overlay\game\...` (laid out as a
  mod; packages first, so a user's mod still wins): `import_dlc.py` writes the 32 tables to
  `<pkg>\overlay\game\media\stringtables\<lang>.zip\{Environments,Tracks}.str`. Each such package ships whole
  tables (the disc's plus its keys): two imported tracks would need their tables merged (open).
- The menus' pictures are each venue's own since (generated logo and minimap, a Godot render as the picture).
- **All five raced as DLC venues** (2026-12-17 ~23:30, `work/dlc_race_all.ps1`: Free Play's list, the venue's first
  layout, 120 s recorded, the race AI driving the player too): every car of every venue raced the whole 120 s on the
  line: FM4 Hockenheim 108-110 km/h, FM4 Top Gear 97-100, PGR3 Tokyo 101-124, Sega GT Course 13 146-161, PGR3 London
  116-122 (one run before).

## FM4's other tracks (2026-12-18): Bernese Alps, Indianapolis, Infineon
The user: import FM4's cars and tracks FM3 (with its DLC) lacks. FM4's disc has five tracks FM3 lacks: Hockenheim and
Top Gear (done 12-17) and Alps, Indi, Infin, now packages 0008 / 0006 / 0007 (`work/fm4_tracks_build.cmd`: unpack +
export the scenes; then per track `import_dlc.py --index N --host Mugello --media ImpXxxx --game fm4 --col <Ribbon_00
col> --ai <Media/AI/Tracks> --ai-name <track>_00 --grid-fm4 <FM4 Tracks id: Indi 230, Alps 240, Infin 260> --picture
<render>`). Free Play lists "FM4 Bernese Alps" (4), "FM4 Indianapolis" (6), "FM4 Infineon" (7) with place, flag and
picture; each raced 120 s (`work/dlc_race_new.ps1`, FM3_LIVE=1 to record; `ingame_check.py`):
- Alps (5,830 m): 7 cars 117-127 km/h, |chi| <= 0.93, 0.10-0.25 m above the collision (start offsets: see the bridge
  note below).
- Indianapolis (4,052 m): 7 cars 75-78 km/h, |chi| <= 0.99, 0.12-0.22 m above the collision.
- Infineon (3,731 m): 7 cars 84-87 km/h, |chi| <= 1.11 (a little past the edge in places), 0.12-0.22 m.
- In those runs the player's car stayed on the grid: the test lacked `FM3_AI_PLAYER=1` (the race AI driving the
  player; yesterday's runs had it). **Again with it (10:14-10:30): all 8 cars race 120 s on each:** Alps 138-154 km/h,
  |chi| <= 0.93, 0.13-0.22 m above the collision; Indianapolis 81-85 km/h, |chi| <= 1.00, 0.13-0.20 m; Infineon
  95-99 km/h, |chi| <= 1.09. Alps' line is closed (5,830 m, 2 m steps) and crosses itself on a bridge (waypoints 540 /
  2755, 15 m apart in height): ingame_check's 2D nearest-waypoint projection jumps there (heights -14.6 m "above the
  line"), which also muddles its start offsets and line crossings for Alps.
- Alps' flag is the host's (Italy): FM3 has flag pictures for 12 countries and no Switzerland.
- Exporter: Alps' reverse layouts 03-05 `.pvs` do not parse (left out, `fm3_track_export.py`).
- FM4's cars (85 FM3 lacks, ~81 without the `_slod` duplicates): through EVO (below; the 599 GTO done).

## FM4's cars through ForzaStudio EVO (2026-12-18 afternoon; the user: "Try evo")
EVO (github gandaina/ForzaStudio-EVO, GPL-3.0, v0.0.9; source cloned to `..\..\ForzaStudio-EVO`, the release to
`..\..\ForzaStudio-EVO-bin`, neither in git) ports FM4 cars to FM3 and writes FM3 DLC packages. It is a WinForms app;
`tools/evo/evoport.cs` calls its port and package code without the window (compile with the .NET Framework 4
`csc.exe /platform:x86 /r:ForzaStudioEVO.exe`, next to ForzaStudioEVO.exe and its config):

    evoport.exe port <FM4 game> <FM3 disc1> <trial out> <FM4 car> <FM3 donor car>
    evoport.exe pack <FM3 disc1> <trial> <content out> <installed dlc folder> free "<pack name>"

Needs, beside the exe: **XNA Framework 3.1** (`Microsoft.Xna.Framework.dll` + `XnaNative.dll` + `msvc*90.dll`, unpacked
from Microsoft's signed `xnafx31_redist.msi` with `msiexec /a`, no install; EVO's maths is XNA's Vector3 / Matrix /
Quaternion) with `useLegacyV2RuntimeActivationPolicy` in `evoport.exe.config`, and **`xcompress.dll`** (Xbox LZX; the
user's own copy from `G:\claude code projects\forza studio`). The FM3 folder must be the disc with zips
(`hl360-forza3\game\disc1`; `FM3-files\game` holds the cars unpacked and is refused). The donor (an FM3 car whose rows
and zip headers are the templates) has to be named. Material issues EVO reports are re-run with its first
recommended choice (599 GTO: `body_3` -> black, `suede` -> metal; the GUI's review would let a person choose).

**Ferrari 599 GTO (FER_599GTO_11, donor FER_599_06), done end to end:**
- Port: 11 models, 20 textures, its dash (gauge 284), sound (engine tuning, 3 harmonic tunings, one FM4 bank), its wheels,
  85 database rows (engine, drivetrain, aero, torque curves; FM4's drag tyre compound left out), PI 0.602 (FM4) ->
  FM3's own calculation S 671, FM3 car id 1313.
- Package: offer 100 = `4D53084D0CCF0064`, files loose in `Media\DLCZips\0064_pri_65` (the layout the recomp reads),
  the merge database `100005_merge.slt`, the 4 aero ids below FM3's largest moved by the packer (1315304-7), string
  table zip priority 250. Installed as `out\user\dlc\4D53084D0CCF0064` + `.license` (`00000000`) + `.title`.
- In FM3 (hidden boot, `tools/evo/fm3_race_599gto.ps1`: Free Play > Ferrari > the 599 GTO; FM3_AI_PLAYER=1,
  FM3_LIVE=1): listed as "2011 Ferrari 599 GTO", S 671, speed 7.8 handling 6.1 acceleration 7.8 launch 7.1 braking
  6.3; raced New York (environment 16 with the DLC venues in the list) 90 s, the player's car leading (1st of 8, lap 2
  of 3), all 8 cars 123-135 km/h average; chase and in-car views correct, its digital dash and needles working
  (`work\evo\race\sheet.png`). Car select shows a second small copy of the car turned on its side (not looked into).
- In Godot: `fm3_car_library.py` reads the ported files as any FM3 car (copied to `work\assets\cars` and
  `work\assets\wheelzips`, the package's merge database as gamedb): 230 meshes, 13 needles, 18 colours ->
  `out/cars/FER_599GTO_11.gltf` (the live mirror's name for it is the stream's FM3N "FER_599GTO_11"). Not yet
  watched live in Godot.
- Left: the other ~80 FM4 cars (each needs a donor and the material review), one pack or several.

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
  holds it. **In the game (2026-12-17, Macau CL00, not finished):** `pgr4_col.py --fm3` writes the route collision in
  the game's frame (the chunk's coordinates are local to its header origin: game = (x + ox, y, z + oz), checked
  against the exported scene: 68 of 72 road points within 0.3 m; no mirror), its faces turned up / walls two-sided
  (PGR winds them either way: half of Macau's flat faces faced down and the cars fell through), surfaces 2 / 9 / 3 / 12
  as asphalt (3 / 12 are road on the outer circuit), the edges not used (they cross the roads: raised into walls they
  stopped every car), holes patched from the scene as 2 m squares (`--fill-gltf --fill-geo`), only a corridor round
  the lap (`--corridor 40`: 24 MB with everything failed loading, FM3's own largest is 17 MB; 9.3 MB loads). The lap
  (`fm3_geo_gen.py --rough outer`, the network's outer loop by the right-hand rule, started on the longest straight):
  7.4-8.3 km. **Open:** found top-down, the lap switches level where roads lie side by side or cross at different
  heights (32 height jumps over 0.5 m even with two-level spots excluded): the AI cars race at 70-77 km/h for about
  1 km, then fall where the line leaves its road. Next: a lap searched on the surface itself (height continuity along
  the path), or PGR's own route path (`<City>_mad.bpr`). (2026-12-17 15:35, with today's tools: PGR4 has no `AI<nn>` chunks
  (PGR3's route lines); the outer lap is now 11.0 km (92 segments) and the patched, walled collision 21.6 MB, past what
  loaded before (9.3 MB yes, 24 MB no): not raced. The earlier Macau races logged thousands of "forgotten" cars: part
  of their losses was the per-segment AI data, fixed now; the lap's level switches remain.)
- **PGR3** (`<City>_game.pak` in PGR3's `Game\Areas`, the same chunk container): per route also **`AI<nn>`, the
  route's own line**: u32 2, 1, ..., then 244-byte records (61 floats) from byte 32: position (game frame, like the
  CL chunk + origin), forward (3..5), lateral (6..8), distance along the route (9; a record every ~6 m), seven
  alternative lines of 6 floats (lateral offset, ?, speed in m/s, height, a flag, ?), and at **54 / 55 the street's two
  edges as lateral offsets** (London route 1: median -11.9 / +5.1 m); the records stop where the distance stops
  rising (a second block follows). London: routes 1-8 close into laps (2.1-4.1 km, ends 3-8 m apart), 9-12 are
  point-to-point. `pgr4_col.py --line <json>` writes the street's middle (between the edges), its height and half
  width; `fm3_geo_gen.py --rough <json> --no-centre` keeps it as the centre, its heights (a city's collision has
  several levels: the line's own heights have no step over 0.1 m) and its half width (measured, pavements and squares
  count as road: 18 m instead of 9.6). The collision (2026-12-17, each found by a car falling):
  - PGR keeps most faces twice (one up, one down: the surface codes pair up, 2 / 9, 3 / 12, 0 / 8, 5 / 13): the down
    twins are dropped, but 432 of London's faces exist only facing down: turned up (dropping every down face left
    1 m cracks across the streets);
  - holes patched from the scene by 2 m cell (`FILL_R` = 26 m round the line; by face centres, large road faces
    left 28 % of the line over holes), counted as covered only at the street's level (an overpass above is not
    cover), the patch the scene face nearest the street's height and **within 3 m** (a roof 27 m up was patched);
  - cells with no surface at the street's level get **4 m walls** (two-sided) on their sides that border road: many
    of London's buildings have no wall in the route collision (a car drove into one at 80 km/h);
  - surfaces 0 / 8 (flat) count as road too (London's streets); 26,118 cells, 59,610 faces, 7.4 MB.
  Results by step: route line + collision with holes: cars fell within 71 m; + patches (12 m): 6 of 8 lap, 2 fall
  where they spun 15-25 m off; + 26 m: 7 of 8 lap; + kept down-only faces + walls + street level: no falls.
  The cars that seemed to "stop dead" at waypoint 1424 (125 km/h to 0, five within 0.4 m) were the stream's doing:
  the game stopped drawing them there (a visibility cell boundary: 1425 = 57 x 25), their drawn matrix stopped being
  one and the stream forgot them while they raced on (the game's HUD: lap 2 of 3, last lap 2:00.4, all eight cars).
  Since 2026-12-17 the stream sends such a car from its physics object (LIVE.md); with it all eight cars stay in the
  recording to the end, every step, no jump over 1 m. **Open:** in that run one AI car braked from 70 to 49 km/h and
  stopped on open asphalt at 105 s (waypoint 1283), the player stuck behind it, the others stopped ~100 m on by
  157 s; in an earlier run the player stopped at 62 s and the rest raced on to 200 s: the AI stops somewhere on
  London's lap, not at one place.
  **Tokyo route 1** (2026-12-17, the same commands with `--city Tokyo`, first try): 35,279 faces after the twins, 9,863
  patch squares, 10,508 wall faces (none inside the street), 5.0 MB; no car falls. **AI stops (open):** five of seven
  AI cars slow to 50-60 km/h and leave the stream together at waypoints 809-812 (63-96 s), their drawn matrix *and*
  their physics rotation no longer valid (so the physics fallback cannot send them: the game seems to take them out of
  the race there, not merely to stop drawing them); the player car drives on. On London the stops were at 1424 and
  1271-1341 in different runs; Tokyo's 809-812 lies just before a segment start (813), London's 1424 before 1427, but
  FM3's own lines have 13 % of segments under 25 waypoints, so the length is not it.
  **Found (2026-12-17, FM3 logs a dropped car's state once, `live: car X out:`): the cars' physics goes NaN** (position,
  rotation, the drawn matrix after it): the car is gone from the race. On Tokyo every AI car (and in one run the player,
  driven by the race AI) brakes hard on a straight from ~94 to ~53 km/h before waypoint ~805 and goes NaN at 809-812;
  car after car, same spot. It happens with generated AI lines only: FM3 CrownJewel with its own line, FM4 Top Gear /
  Hockenheim with theirs never lose a car (0 "forgotten" in their logs), CrownJewel's own collision with a generated
  line did (gentest2). Ruled out: the collision under the spot (14 flat asphalt faces, no thin or degenerate face; no
  NaN or zero normals anywhere), CrownJewel's pit lane (its splines lie elsewhere), straight-after-straight segments
  (FM3: 4 in 6,516; the generator merges them now, still NaN), the .irt's two knots per segment (FM3: 11,883 such),
  the line itself (2.000 m steps, normals perpendicular, walls outside kerbs, no NaN). Left: the .irt's zero offsets
  (FM3's alternative lines differ), the walls' chi zigzag of the 2 m patches (2.9 / 4.0 half widths alternating), and
  what the AI brakes for.
  **The chain (FM3 `FM3_NAN_REC=<file>`: every known car's physics object, the last 360 steps, written when its position
  stops being finite):** on Tokyo (run e) the first car's position went NaN at 137 km/h on flat asphalt (-0.13 m,
  clean faces) at (720.6, 0.36, -428.9), and **every other car died within 0.3 m of that same point** over the next
  35 s (130-157 km/h, the player last): a car reaching the first one's NaN remains dies too. So one death takes the
  field out; the spot changes from run to run (run b: near (830, -359)), and a run can have none (run d, 110 s).
  The first car's own last second shows no runaway: one step before the NaN a block at +392..+408 (values that differ
  per car, ~0.6 / ~1.2 / hundreds) turns to NaN / -1, then the pose; the wheels on surface 0 throughout. Not the
  collision there (flat asphalt), not CrownJewel's cones (Ribbon_04's CollObjs.xml is still the original's, the
  nearest cone 281-630 m away).
  **The first NaN is the race AI's output:** one step before the pose, the throttle (+3408, as the stream reads it)
  and the drivetrain block (+392..+408: in a normal CrownJewel recording too, e.g. +400 ~ 510-1,509, engine speed in
  rad/s) turn NaN; the following cars' AI meets the dead car's NaN position and dies the same way (the chain). Tried
  on Tokyo, NaN deaths per 200 s run: .irt alternative lines all 0 (the default): 0 / 8 (chain) in two runs; fixed
  offsets +-0.2 / +-0.4: 0 (but cars stuck and reset); lines placed at -0.6..+0.6 half widths: 3 (and the cars far off
  the line: not what the floats mean; back to 0); the empty .pit's entrance / exit splines given two far points (FM3's
  always have 2; `import_ingame.py` writes them so now): 3. So not the .pit and not simply the .irt; some runs have
  none. **Open:** which AI input yields the NaN throttle (candidates: the AI line's walls zigzag of the 2 m patches,
  the .irt's lines, the generated line's curvature / segments); an AI car that falls to the safety floor also died
  once. Imported tracks with the game's own AI lines (FM4 Top Gear, Hockenheim) have none.
  **Solved (2026-12-17 ~15:15): the layout's per-segment AI data.** Beside `<layout>.geo / .seg / .irt / .pit`, FM3 has
  `AI\Tracks\Level1..3\<layout>.bin` (the .irt's format: per segment knots, 2 columns, one file per difficulty) and
  `AI\Tracks\SegmentProfiles\<layout>\Default.bin` (`matfSegmentData`, 8 floats a segment; FM3's rows 0 or ~1.0).
  The mod left them out, so the game used CrownJewel_14_R's, sized for its 13 segments: Tokyo's line has 20, and the
  deaths were in segment 14 (London's in 13, 0-based). `import_ingame.py` now writes them for the line (the source's
  own where it has them): Level files with zero offsets, profiles of 1.0 (all 0: the AI cars crawled at 3-8 km/h).
  **Tokyo route 1, 200 s: all 8 cars race the whole time, 2-3 laps (4.8-6.4 km) at 86-116 km/h, no NaN, none
  dropped, chi <= 0.97** (one moment 2.59). Also kept: no straight after a straight, walls / kerbs as the nearest over
  +-3 waypoints (smooth, as FM3's), the empty .pit's two-point entrance / exit splines.
- **GT4**: the course comes from a RAM dump (GT4-IMPORT.md; the dumps are no longer in work\gt4\run: a new one needs a
  hidden GT4 boot); its collision (the "runway") is not decoded; `import_col.py` from the
  scene needs the road's materials named, which GT4's textures are not.
