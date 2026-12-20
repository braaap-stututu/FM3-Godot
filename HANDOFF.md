# HANDOFF: the FM3 renderer-replacement project, where it stands (2026-12-18)

**2026-12-20 (the user: "find the hitches, framespikes and why the camera wasn't particularly smooth"; "making the camera pure
godot"):** LIVE.md "The camera and the hitches". The driving cameras ride on Godot's car (F3 / `FM3_OWN_CAM=0` the game's);
FM3 learns the car's offset standing and sends the player's car (`FM3B` v4: FM3 rebuilt); cars blended about their own centre
(engine DLL rebuilt, the old one kept as `...pre-pivot.dll`); slow frames 6.3 -> 0.5-1 a second, worst 45 -> 13 ms. Frame recorder
`FM3_FRAME_LOG`, `tools/frame_log.py`, `camera_views.py`, `camera_replay.py`. Committed locally (frame-ir, FM3-ReGPU), not pushed.

**2026-12-19 (the user: reduce the project's size on disk):** G: went from 19 to 122 GB free, nothing deleted.
- **Disk space:** `tools/shrink.ps1` (through bg_run; again after live tests or new builds). (1) ReGPU's `png.cpp` wrote
  PNGs uncompressed: 27,404 files 81.4 -> 12.9 GB (`tools/png_repack.py`: the decompressed stream unchanged, filter 0 rows
  kept for fm3_shaders.py / fm3_track_export.py, checked file by file). (2) `out/cars`, `out/world`, `out/imports` (.bin
  .gltf .json .bct) under Windows LZX (`compact /exe:lzx`): 63.6 -> 26 GB; Ladera renders the same picture, loads in
  19.2 s (uncompressed 18.2 / 21.9), a car's file reads ~30 ms slower.
- `thirdparty/ReGPU/src/png.cpp` now compresses as it writes (its own small deflate; a 1440p shot 14-127 ms, before 150;
  5-69 % of the old size). Pushed: ReGPU `41fa2ca` on `fm3deck`, the recomp's
  pin moved to it (from 921046b); the fir tap stays uncommitted on top. Built into build/rel/fm3.exe and checked.
- `work/assets/cars` and `wheelzips` are links into `FM3-files/game/Media`: the EVO port FER_599GTO_11 lies there too
  (Cars and Wheels, 2026-12-18), not one of the game's own cars.

**2026-12-18 (day, the user's queue: menus, FM4 imports, cockpit gauges, the paint booth; PLAN-NEXT "Start here
(2026-12-18)"):**
- **The game's menus in Godot** (MENUS.md): FM3's Anark Gameface scenes (`Media/UI/scenes/ui4`, 115 screens, and the
  263 digital dashes) decoded whole (`tools/fm3_anark.py`: .fbf objects / meshes / texts, .bsg tree, .bgf logic:
  records, Bezier tracks, slides, events, commands) and run by `godot/menus/anark_scene.gd` (slides, events, commands,
  the game's fonts). `menus.cmd`: the environment select driven by Godot (the game's event sequence from a probe hook,
  FM3 `src/hooks/anark_probe.cpp`; venues from the game's database, `tools/fm3_frontend_data.py`), drawn as the game draws
  it (checked against the game's picture and a frame capture: order, slide membership, image UV transforms, texts).
  The "pure Godot" menus and the game-driven stream are the next steps (the user decides between them after testing).
- **Digital dashes live** (113 cars without needles): the car's dash scene in a 512 x 288 SubViewport on the cockpit's
  digital_gauge surface (its own UV0), fed like the HUD; checked in-car against the game (ARX-02a, Road Atlanta).
- **Needles:** 82 more cars' needles (an exporter regex dropped `_min/_mid/_max` kit parts; out/cars rebuilt); the RSX's
  move (speedo matches the game).
- **Paint booth** (BOOTH.md, `booth.cmd`): any part paintable (bumpers, mirrors, chrome, badges, glass, interior), five
  finishes, the game's 800 vinyls as decals (`tools/fm3_vinyl.py`); saved per car; the race viewer paints the parts
  (checked live: the CR-X's trim blue, chrome gold). Vinyls in the race view: open.
- **FM4's Bernese Alps, Indianapolis, Infineon as DLC venues** (8 import venues now; IMPORT-INGAME.md): named with
  flags and pictures; all 8 cars race on each (the "player stays on the grid" of the first runs was the test lacking
  `FM3_AI_PLAYER=1`). 83 library cars rebuilt in the morning had lost their wheels (wrong wheel folder): rebuilt with
  `work/assets/wheelzips` (every car has wheels again).
  FM4's cars: through ForzaStudio EVO (the user's choice; `tools/evo/evoport.cs` runs its port without the window,
  IMPORT-INGAME.md): the **Ferrari 599 GTO** is ported, packaged as DLC offer 100, listed in Free Play, raced 90 s in
  the lead (all 8 cars 123-135 km/h) with its dash and needles working, and built into `out/cars` for Godot. The
  other ~80 next.
- **Paint booth, mouse editor** (afternoon, the user's request; BOOTH.md "Controls"): a panel (colour, finish, vinyl
  palette with thumbnails, sliders, undo / redo / save, views), click / drag to paint parts, drag off the car to orbit,
  vinyls placed with a ghost preview, selected, dragged, resized and turned with the mouse; `--selftest` 18 of 18 ok.

**2026-12-18 night (the user's "work on what you can for 8 hours"):** car interiors seen through the windows darker
(`CABIN_K` 0.5 -> 0.3: Road Atlanta, Sebring, the CR-X grid); the cockpit roof right with our build, dark only in the
stock-Godot fallback, so **`live_track.ps1` / `live_compare.ps1` now start the viewer with `Godot_libhost.exe`**
(`FM3_STOCK_GODOT=1`: the stock exe; LIVE.md's last entry); Tokyo's road no longer magenta (PGR3 exporter: the colour map
past a layered material's normal map, PGR3-IMPORT.md; Tokyo re-exported and finished, London's export unchanged).
Checked and matching now: New York's rear window, the exhaust tip, Maple Valley's maples (chase view). New test recipe:
live_compare / live_ab steps carry debug-pad commands (`-Steps "go:5:trigger R 1.0,brake:1:trigger R 0;trigger L 1.0"`):
the CR-X braking, lamps 0.81-0.87 of the game's red at BRAKE_ENERGY 7, left as is (PLAN-NEXT). Open: Tokyo's tilted
object at the route start (PGR3-IMPORT.md), slip telemetry (two rounds inconclusive; the viewer computes its own).

**Pitfall (found 2026-12-17 night): a file named `G:\claude` breaks every picture comparison.** Godot's console wrapper
(`Godot_v4.7.2-stable_win64_console.exe`, used by live_track / live_compare for compare.gd) starts the main exe with an
unquoted path; a file `G:\claude` (a live-viewer log written there on 12-16 by an unquoted path) made it fail with
"CreateProcess failed, error 193", and every comparison line came out empty. The file is moved to
`work/stray_live_log_2026-12-16_0831.csv`; if comparisons go silent again, look for `G:\claude`.

**2026-12-17 (evening/night): imports as FM3 DLC.** `tools/import_dlc.py --host Mugello --media ImpLond --name "PGR3
London" --country-from Silverstone ...` builds a DLC package (`<user>\dlc\4D53084DFFFF0001`): PGR3 London is a venue of
its own in Free Play (named, UK flag), races (8 AI cars, 116-122 km/h), nothing of the game replaced. Its own
environment from a renamed copy of Mugello's models (68 MB); files loose beside the patch zip (the game's zip reader
crashed on ours); names through all three LSB2 sections and the recomp's zip overlay (FM3 commit: packages' overlay
folders). IMPORT-INGAME.md "As DLC". **Five venues now** (`--index 1-5`): PGR3 London, PGR3 Tokyo, FM4 Top Gear, FM4
Hockenheim, Sega GT Course 13, each named with flag, a generated logo and minimap and a Godot-rendered picture
(`fm3_xds.py`; Mugello's images measured: 8888 tiled .xds), all five packages carrying every import's names. PGR3
scenes now keep only the raced route's barriers (`pgr3_london.py --route-line --route-col`, PGR3-IMPORT.md). Open:
Tokyo's road texture (magenta in Godot), a half-cut sign over Tokyo's road at 300 m.

**2026-12-17 (afternoon): PGR3 London in FM3 with PGR3's own route line; culled cars kept in the stream; the mirror 4 ms
ahead.** PGR3's city paks carry each route's own line (`AI<nn>`: position, edges, heights; IMPORT-INGAME.md "PGR3"):
London route 1 (3.3 km) races in FM3 on PGR3's route collision, patched by 2 m cell at the street's level, with walls
round cells that have no surface (`pgr4_col.py --line --fill-gltf --fill-geo`, `fm3_geo_gen.py --no-centre`): no car
falls (it took six races: cracks of down-only faces, overpass / roof "cover", buildings without walls); Tokyo route 1
the same way, first try. **AI cars died mid-race on every generated line** (their physics NaN, the race AI's throttle
first, then each car reaching the dead one): the game used the replaced layout's per-segment AI data
(`AI\Tracks\Level1..3\<layout>.bin`, `SegmentProfiles\<layout>\Default.bin`, 13 segments) for longer lines;
`import_ingame.py` now writes them: **London and Tokyo, all 8 cars race 200 s at 86-118 km/h** (found with FM3's new
`FM3_NAN_REC`). The stream forgot cars the game stopped drawing (beyond
the camera's visibility cell) although they raced on: now sent from their physics objects (FM3 `PhysOnly`). The viewer
shows the moment the frame is seen: a 6 ms lead carried by the extrapolation (motion over 8 steps, cap 30 ms), **4 ms
ahead of the newest step instead of 2 behind**, as steady (chase 7.1 % camera jitter p95, in-car 5.1 %; LIVE.md end).

**2026-12-17 (day): imports raced in FM3 itself, and the live mirror 2.0 ms behind (IMPORT-INGAME.md, LIVE.md end).**
An import goes into FM3 as a mod variant `imptrack@<x>` (off unless `FM3_MOD_IMPTRACK=<x>`) in the test grid's slot
(CrownJewel Ribbon 04 / AI CrownJewel_14_R / gamedb Tracks 175): collision (`fm3_col.py` writes FM3's .col; FM4's
converted, Sega GT Online's own via `sgto_col.py`, any scene via `import_col.py`), AI files (Forza's as they are;
others generated by `fm3_geo_gen.py` from the collision, the lap found on the road), the grid / length / pits in
gamedb.slt (`import_ingame.py --db`; FM3's grid is in the database, not the AI line). Checked by AI-driven races
(`tools/live/ingame_drive.ps1` + `tools/ingame_check.py`): **FM4 Top Gear** and **Sega GT Online course 13** start on
their grids and finish their laps on their collision, and **FM4 Hockenheim** too since the load hang was found (the
game picks the replaced layout's visibility cell by the line's lap section; longer lines read past its 25 cells:
`import_ingame.py` now extends the slot's .pvs with cells holding every object). Hockenheim races centred on the slot
(`--offset auto`; at its own place its AI crawls, open), and Godot draws it round the game's race
(`tools/live/ingame_live.ps1`, `FM3_TRACK_SWAP` + `FM3_SCENE_OFFSET`). PGR4 Macau: its route collision decoded,
placed and loading in FM3 (`pgr4_col.py --fm3`), its lap open (a top-down lap switches level at bridges). PGR4's route collision decoded (`pgr4_col.py`), its route path not found; GT4's
collision not decoded. **Live mirror:** the car bodies' orientation found at every 360 Hz step (physics +5728; body
turning jitter p95 0.088 -> 0.011 deg), each step stamped with its own moment (FM3 step clock) and the viewer
extrapolating past the newest step: **2.0 ms behind instead of 14.5**, as steady (camera jitter p95 7.9 %).

**2026-12-17: imports generalised and documented (IMPORTING.md = the general recipe; per game `<GAME>-IMPORT.md`
"Import another ..." sections):** one finish command `tools/import_finish.ps1` (import_env + import_ao + pictures),
check cameras `tools/import_views.py` (road textures, or `--ai <geo>` on any Forza AI line). FM3-look fixes: Sega GT
Online (its own sky unlit, prelit draws as FM3's vertex-lit shader at the game's x1, the sun at its billboard; Suzuka's
light), GT4 (Amalfi's sky, PS2 vertex light x1.5: hill 52.0 -> 43.1 mean |diff| against the game's frame), FM2 Laguna
(FM3 Laguna's TrackSettings, its water as FM3's sea in its own colour: 32.0 -> 29.3 against FM3's Laguna), FM4 sky in
linear light (saturation 0.39 -> 0.21); the made-up lightmap stops at 1 as FM3's. Second imports: Sega GT course13 +
Dome Zero, FM4 Hockenheim (open: one atlas lightmap's UVs, blue grass blotches), PGR3 Tokyo (open: ground missing
around the routes), PGR4 St Petersburg (texture sets over 256 slots: 21 -> 98.6 % textured; its river is not in the files: stand-in
`import_env.py --water-plane <y>`; PGR4-IMPORT.md "Import another city"). **AI lines: FM2 / FM3 / FM4 share one format**
(FORZA-AILINES.md: 304 of 336 FM3/FM4 files byte-identical, FM4-only tracks' 112 files already FM3's; Top Gear's line
on our export 100 % within 1 m). **FM4 in the actual FM3**: feasibility study FM4-IN-FM3.md (the recomp's mod overlay
replaces loose files and zip members; per-file FM3 vs FM4 differences; a 3-step plan; nothing booted yet). Tsukuba
re-export byte-identical after every `fm3_*` change.

**2026-12-16 late night: imports in FM3's look (`out/imports/imports_look_sheet.png`):** `tools/import_env.py <import.gltf> --from
<fm3 scene>` gives an import an FM3 track's sky dome, sun and `_track.json` (London <- silverstone, Macau <- amalfi; rerun after every
re-export) and marks its green cut-outs as foliage; with `env_from` in its `_track.json` the viewer lights the import's opaque surfaces
by FM3's lightmap formula made up per pixel (`fm3_import.gdshader`: LightAmbient x sky occlusion + n.l x the sun's shadow, its own
buildings casting; foliage as FM3's tree cards: the ground's light, the card-angle fade with a floor 0.5), background = the donor's
haze. `tools/import_ao.py` bakes the sky occlusion per vertex on the GPU (AO-BAKE.md; London 26.6 M vertices in 91 s), used at 0.6.
PGR: meshes split at 256 surfaces (816 / 2,171 dropped surfaces a render before), water by shader 0x139 (the viewer's sea, Macau in
its own colour); lightmaps still undecoded. FM4 Top Gear (FM4-IMPORT.md "FM3 look"): runway / edge / lawn recipes from FM4's own
shaders, FM4's linear light values square-rooted, FM3 tone from Silverstone. Switches: FM3_IMPORT_LOOK=0, FM3_IMPORT_FOLIAGE=0,
FM3_IMPORT_AO=0 / _AO_K, FM3_IMPORT_FADE_MIN. Open: Macau's white buildings clip in full sun, Top Gear's sky saturated, not tried live.

**2026-12-16 night: imports kept apart, then textured (`out/imports/imports_sheet_textured.png`):** every import writes to
`out/imports/{world,cars}` (FM3's car passes list `out/cars`); the live swaps look there first; FM4 code in FM3's exporters runs only
for FM4 files / `fm3_tex.FM4` (Tsukuba byte-identical to the pre-import tools after every change). Textures: PGR3 London 0.4 % -> 99.96 %
and PGR4 Macau 0 % -> 97.5 % textured (SCNE read as the game does), Joss materials; GT4 texture sets from the draw programs (4,068 of
4,104 recorded calls agree), PSMT4/8 decode fix, props, Escudo wheels; FM2 per-shader texture coordinates (banners, pit building),
paint from gamedb; Sega GT Caspita's paint from the game's table; FM4 Top Gear's stream-copy lightmaps (black parts 154 -> 4), runway
scale. Open: PGR lightmaps / water, GT4 sky, FM4 road brightness unfitted, FM2 tree cards on the water.

**2026-12-16 evening: a track and a car from each other game (FM2-, FM4-, PGR3-, PGR4-, GT4-, SGTO-IMPORT.md; contact sheet
`out/imports/imports_sheet.png`):** all to glTF in `out/world` / `out/cars`, intermediates in `frame-ir/work/` (now git-ignored), tools
`tools/<game>_*.py`. **FM2** Chrysler ME Four-Twelve (fm2_car: headers paired in file order). **FM4** Top Gear Test Track (lightmaps,
props, 7 layouts) and Ferrari 599 GTO (wheels, cockpit, paints; `_body.gltf` for FM3_CAR_SWAP), through the FM3 exporters with
version-gated FM4 paths (FM3 outputs byte-identical; FM4's R8 = FM3's R8, IoU 1.000). **PGR3** London (10.4 M triangles, props placed;
textures on 135 of 4,298 world meshes) and Joss Supercar (untextured). **PGR4** Macau (4.9 M triangles, untextured; stream2 = LZX) and
Mazda MX-5 (textured). Open for both PGRs: SCNE's mesh-to-material link. **GT4** Grand Canyon and Suzuki Escudo Pikes Peak from RAM
dumps of a hidden race (the disc's course / race-car blocks are unreadable); no wheels, course texture sets guessed. **Sega GT
Online** course04 and Jiotto Caspita (complete; props unplaced). None booted in FM3's live race yet; none compared with its own game.

**2026-12-16 day ( LIVE.md's last section, STATIC-WORLD.md from "Flat cards for the far crowd" on, FM2-IMPORT.md):**
the user: improve the syncing from the game's 360 Hz physics, graphics parity, and import a circuit and a car from another game.
**Syncing:** the physics object's position (+2544) changes on all 360 logic steps; the drawn body (car +0x10) is a copy of the physics
state 2 steps earlier, rewritten ~125 times a second; there is no orientation at 360 Hz. FM3 now (default) streams the camera and
every car from the logic thread while the player's physics clock runs (`FM3_LIVE_TICK=0` the drawn frames), each car with the physics
position of the step and its rows as timed keyframes (FM3K v2), which the viewer blends; it shows the game ~14.5 ms behind (35 before).
Camera step jitter p95 in-car 9-10 % -> 2.5-3.5 %, chase 6.8-8.6 % -> 2.3-2.9 %, cars as steady. **Parity:** CrownJewel's dark kerb
blocks (the kerb highlight's half vector, from the race variant of its shader: blocks 35 -> 83, game 99); large areas measured within a
few levels everywhere. **FM2:** Laguna Seca and the Acura NSX from Forza Motorsport 2's files to glTF (`tools/fm2_*.py`, FM2-IMPORT.md;
geometry and base textures; later its lightmaps, asphalt and sky, the axes fixed: FM2 and FM3 share Laguna Seca's world). **Live
imports:** `FM3_CAR_SWAP=<car>=<model>` (a library car's body from another model, e.g. the FM2 NSX for the RSX) and
`FM3_TRACK_SWAP=<track>=<scene>` (FM2's Laguna Seca under FM3's race). **Chrome** was 2-4 x too bright on every car (now
ChromeDiffuseScale 0 and a measured 0.5: Le Mans' chrome tiles 36.7 -> 8.7 from the game). Measured and left off: far-crowd cards (+2 % / +8 % at most), back-facing chunk cones, the cut-outs' own
depth pass (slower); the track's 19 classes costed (`FM3_STATIC_SKIPCLASS=a+b`, `FM3_AB_CYCLE`). **Needed after pulling:** FM3 rebuilt,
the engine DLL rebuilt.
**2026-12-15 evening to 2026-12-16 morning (where we stopped; STATIC-WORLD.md from "Where the triple frame's GPU time goes" on):** the
user: "keep optimizing and improving the visuals for the next 9 hours". **The GPU frame taken apart** (`FM3_GPU_PROFILE=1`: Godot's own
per-pass timestamps through `FM3Live.profile`; the track's draws timed apart in our engine patch; `FM3_AB_TOGGLE=<var>` flips an engine
switch every 5 s in one race): Suzuka triple 1.77 ms, the track 0.8-1.0 of it, two thirds geometry and the 3D crowd, a third shading.
Kept: the track drawn class by class (-0.05 ms). Tried and left off: merged bins, a depth prepass, the game's LODs (`FM3_EXPORT_LOD=1`:
-2 % in a close view; the GPU cull handles them now, `FM3Static.set_ranges`), coarser crowd levels (the cheering arms go). **Outside the
cockpit for the first time against the game** (`work/tourc.ps1 -Cameras n`): the rear-view mirror at the top of the screen in the hood
and bumper views (`_update_hud_mirror`, fitted on Sebring), brake lights that light the bulbs rather than flood the lens, at the game's
BrakeColor 7; CrownJewel's kerbs with the game's own highlight on their scratches (Free Play index 6 is CrownJewel ribbon 05: the tours
called it "motegi"; Motegi is 24: STATIC-WORLD.md has the whole index list). All 17 tracks in-car again: 5.7-10.5, none worse; five more
never compared before (Fujimi 4.7, Nordschleife 6.8, Benchmark 7.2, Motegi 8.1, Autopark 8.8, Sidewinder 9.0); the bumper view on 11 tracks; speed unchanged (Suzuka triple 329-337 / 406-409 fps hidden).
Open: the exhaust tips and New York's rear window (the game's car shadow map / cube), damaged paint more mottled than the game's,
CrownJewel's dark kerb blocks in-car, Maple Valley's maples (not the fade, the LODs or the culling).
**Needed after pulling:** the engine DLL rebuilt (FM3Live.profile, FM3Static set_ranges / compact, the opaque-pass split under the
profile); nothing to rebuild in the tracks.
**2026-12-13 evening to 2026-12-14 morning (where we stopped; STATIC-WORLD.md from "The sun's glare" on):** the user's "keep optimizing and
improving the visuals for the next 24h". The sun's glare, the buildings' own reflections, spectators facing the road, the cabin's leather,
gloves and gauges (129 cars' needles stood at 0), CrownJewel's and Fujimi's road and grass and all water by the game's own shaders, **the
asphalt as the game makes it (streaked along the driving direction by speed, `fm3_road.gd`)**, each texture at the game's own sharpness
(`tools/fm3_bias.json`), cut-outs at the recomp's own coverage steps, the cars' whole shadows by the game's formula, the track's light
per pixel on every car, mirrors at 4x MSAA. Seventeen tracks frozen in mid-race against the game: mean |diff| 6-10 with the HUD, Road America 11 (12-22 on 12-12).
All of it together costs about 5 % of the triple's speed (341 / 404 fps in-car / outside, hidden, Suzuka). **Needed on another PC / after pulling:** the new engine DLL (FM3Live.shade_window,
two-float bakes), FM3 rebuilt ("FM3E" v11), every track rebuilt; once per PC `fm3_car_bump.py`, `fm3_driver_maps.py`, `fm3_driver_fp.py`.
**2026-12-13 afternoon (STATIC-WORLD.md, its last section):** the sun's highlight of every track shader, the game's own texture mips
(.bct files), texture coordinates from the shaders' code (the grass stood flat), grass by coverage, the cars on the fixed reflection
cube the right way round (no live cube in the cockpit view), chrome and rims, broken lamps. Once per PC: `fm3_car_damage_tex.py`,
`fm3_car_chrome.py`; after pulling: the new engine DLL, FM3 rebuilt, every track rebuilt (`work/build_all8.ps1`).
**2026-12-13 morning (STATIC-WORLD.md "Things that move"):** cones, markers, barriers, poles have the game's own models and move when
a car hits them (stream "FM3O": rebuild FM3); flags wave, Ferris wheels turn, New York's signs scroll (the game's shaders translated
at export); every track rebuilt. The user then: "keep optimizing and improving the visuals for the next 24h" (to 2026-12-14 ~08:00).
**2026-12-13 (STATIC-WORLD.md, its last sections):** the game's final pass tint, its cabin shadow map and cabin materials
(FM3Cabin, `out/cars/cabin.json` from `tools/fm3_cabin.py`, once per PC and after new cars), the cut-outs' coverage per shader, the
cockpit's third light (SHCockpitDir) and a merged cockpit's lost heading; 90 cars without the hoods and body kits they wore at once,
19 cars of two unpacked packs added (529 in all). Mid-race, frozen, in-car against the game: mean |diff| 8.8-15 on the tracks measured
since (it was 12-22 on 12-12). The engine DLL with all of it (PGO) is installed.
**The 360 fps below was measured with the monitor off**: with it on, hidden runs give ~292 in-car on the triple (STATIC-WORLD.md's last
section); real fullscreen is still to be measured with the user.
**2026-12-12 (where we stopped; STATIC-WORLD.md is the log, newest last):** the user gave eight days (to Sunday 2026-12-20, the PC
kept awake by `tools/keep_awake.ps1`) for "the biggest rewrite": **the static world renderer**. The whole track (solid,
cut-outs, decals, sky, 3D crowd) is drawn from lists the GPU makes itself (FM3Static, `engine/modules/fm3live/fm3_static.*`,
`godot/static/*.glsl`, hooks in our Godot build), on by default (`FM3_STATIC=0`: Godot's own drawing). Same boot, live
triple: CrownJewel +18.5 %, Nordschleife +24 %, Le Mans +15 %; one screen offline +12 to +200 %, median +47 %. Found by freezing the
game in mid-race and comparing (`live_track.ps1 -FreezeAfter 60`, `FM3_AI_PLAYER=1`), and fixed: black trees (the lightmap
atlases' real tiles, `fm3_tex.stx_assign`), black horizon walls at Le Mans, models no layout places drawn at the origin, AI
drivers sitting beside their cars, see-through woods on the side screens, mirrors without a sky, pop-up headlights drawn up
and down at once. **The goal of 360 fps on the triple reached hidden** (in-car 360-386 median). The game's bloom and final pass in the
engine (FM3Post). Every track rebuilt (`build_all13.ps1`). Pushed up to d7a83a2.
**2026-12-09 evening (where we stopped; PLAN-NEXT.md "Start here (2026-12-10)", LIVE.md's last bullets):** the day's
optimization (the user: "until midnight"): FM3's cull state and car-shadow receivers per track material (from the grid
capture, exporter + shader copies; every scene rebuilt), the blend recipes compiled per mode, the crowd's cheer loop,
the exposure view at 20 Hz, library cars set up over several frames at the race start. Same boot, together: triple
+6.4 %, single +4.3 %; pictures identical. Then **the track split into 1024 m cells** (exporter default; every track
rebuilt): Nordschleife triple in-car 133 -> 234 fps, CrownJewel triple 246 -> 306, single 394 -> 445 (Nordschleife single 294 -> 369). Mirrored
instances' winding fixed. New option cube_step (F9, off). All committed locally; not pushed.
**2026-12-09 (where we stopped; PLAN-NEXT.md "Start here (2026-12-10)"):** a side session wrote
`research/OPTIMIZATION-RESEARCH-2026-12-09.md` (videos, DOOM frame studies, papers; 12 ranked experiments, none
measured). Measured one of them: back-face culling on every track shader, triple 1440p, about +9 % in a steady view but
tree cards vanish from behind, so only materials FM3 culls may switch (`FM3_TRACKCULL_TOGGLE`, LIVE.md last bullet).
Three local commits since the last push (c9e6b44). Next: the user picks from PLAN-NEXT (TRACK-MERGE step 2 with a
material-ID table, per-material culling from the exporter, the foliage cost at triple).
**2026-12-08 evening (where we stopped; LIVE.md last bullets, the user: "continue until 23:00"):** the afternoon's
hitches removed: the merges' rebuilds off the main thread (C++ bake), the damage deformation / byte loops in C++, a
car's damage data prefetched at attach and matched in C++ (~125 -> ~20 ms at a first contact), library textures
decoded on the worker; real frame-time percentiles and a slow-frame logger in the fps log. **Correction (18:00):** many
"cockpit" races were chase-view (the game keeps its camera across boots; `-InCar` now presses until the viewer says
in-car). Real numbers after the evening's fix (blend-shape meshes kept out of the merges: ~17 engine errors a frame
in-car): **single cockpit 382.5-384 fps median (was 273-281), chase ~430-460, triple cockpit 226**. The PGO DLL with
all of today's module changes (spin_wheels included) is the default.
**2026-12-08 ~01:45 (where we stopped; LIVE.md last bullets):** after the evening below: the AI cars' wheels merged,
shadow proxies, merges kept through damage (re-merged 2 s after the last change; a stale-place bug on unmerging found
and fixed), the player's car merged in-car too, merged groups placed in C++ (FM3Live.place_merged), a code review's
three fixes, the car-shadow loop skipped where the sun is unshadowed, tyre-fx and lamp / mirror parameter sets only on
change, the HUD's per-frame GPU buffers gone (~17 a frame), and a **PGO build of Godot, installed as the default DLL**
(+5.5 % median over three boot pairs; procedure in engine/godot-patches/README.md; `..\godot_merged.dll` = the same
sources without PGO). The day's changes together, one boot: +19 % median (246 vs 207). **Cockpit cam now:** triple
190.5-243 fps median, single 378-404.5 (before PGO and the HUD fix); single screen is CPU-bound (GPU 1.13 ms of a
2.5-2.7 ms frame; our script ~0.75 ms). Next candidates (the user chooses): the per-frame script in C++, one shadow set
for the three screens, a GPU-driven track renderer (the big one).
**2026-12-07 evening (where we stopped; LIVE.md last bullets, the user: "optimize autonomously until 2 AM"):** the live
triple race turned out **GPU-bound** (Windows' 3D engine 92-96 % busy: fm3 ~78 %, dwm ~15 % composing our 7680 x 1440
window at every present; Tracy's 1.3 ms "present" is the driver waiting on the GPU, so a present thread in the engine
gained nothing). Kept, all lossless, measured within one boot: **the game's draws left out while the viewer's race
runs** (FM3 stage_b.cpp + world_view.gd: ReGPU's REGPU_NO_RENDER while the viewer sets FM3_GAME_DRAWS_UNUSED=1;
+14 % median), **PVS hiding out of Godot's culling tree** (+8 % median), **the AI cars' bodies merged per material**
(+7 % median, paired paused pictures byte-identical), **fully faded wheel parts shadows-only** (FM3Live, +7 % median),
wheel skins opt-in again (their compute skinning cost more than it saved, +2.4 %), lamp / glow material sets only on
change. Together (`FM3_TODAY_TOGGLE=1`, one boot): **232 vs 199.5 fps median (+16 %)**. Tried, not kept: present on
its own thread (`FM3_GD_PRESENT_THREAD=1`), cut-outs in the opaque pass with hardware alpha to coverage
(`FM3_GD_A2C_OPAQUE=1`), D3D12, the full track merge, a half-rate cube. The installed LibGodot DLL carries the new
engine switches (both off) and the FM3Live change (patch exported, engine/godot-patches/README.md). Next: the
transparent pass (~1.07 ms of Godot's 3.5 ms GPU frame; a frozen-frame attribution is in LIVE.md once it ran),
then PLAN-NEXT.md "Start here (2026-12-07)".
**2026-12-07 ~00:15 (where we stopped):** the evening's performance work (LIVE.md last bullets; the user: MSAA stays,
GPU first, then CPU). **Live triple race 196.5 -> 249.5 fps median** (same-boot tests, +27 %), all without a visible
change: the procedural sky not drawn as the background; no depth resolve after the transparent pass (local engine
patch); **32-bit R11G11B10 colour buffers** (local engine patch, +11.7 % offline, ~+11 % live; `FM3_GD_COLOR_FORMAT=
rgba16f` the old); the sun glow hidden while the sun is on no screen (+7 % offline); the game's final pass on each
screen's picture (+3.4 %). Stage B's race cap is 60 by default (FM3 b6d3c13). Live is CPU-bound again (half
resolution only +9 %): Tracy 3.85 ms = script 0.92 + rendering 2.93 (scene renders 1.12, graph recording 0.52,
submit / present 0.90). Measured and dropped: the frame queue, the separate render thread (again), half-rate cube
(+2 %), bigger cube merge cells, skipping the game's present (slower), the game cap 30, the logic-thread car stream
(the cars' pose is not updated there in a stage B race). MSAA 2x set at runtime is slower live (runtime switch);
set from boot not measured. Local Godot patches (godot-4.7.2-src, in no repo): multiview views, the depth-resolve
skip, the colour format, Tracy zones, parallel draw lists. Next: PLAN-NEXT.md "Start here (2026-12-07)".

**2026-12-06 ~16:30:** the afternoon's engine-level list (LIVE.md last bullets). (1) Godot's separate
render thread: no gain, off. (2) The baked shaders share `fm3_baked_core.gdshaderinc` (pictures identical). (3) The
triple screens as ONE multiview render (`FM3_MULTIVIEW=1`, triple_xr.gd + local engine patches: MAX_RENDER_VIEWS 4,
an N-view camera; needs `xr/shaders/enabled`): identical pictures but 9-11 % slower (every draw in all three layers),
opt-in. (4) **The game's PVS works**: exporter sidecars (`<scene>_pvsnodes.json` / `_pvsboxes.json`),
`tools/fm3_pvs_cells.py` (`tools/pvs_all.ps1` for every track) -> `<scene>_pvs.json`; the viewer hides the nodes the
camera's cell does not see, **on by default live** (FM3_PVS=0 off; off offline, flying, and past 25 m from the AI
line). Checked in pictures (on vs off in one run, layouts 02 / 04, 82 views: at most 0.047 % of a picture, one-pixel
slivers); live +17 % median fps, -41 % screen draws (CrownJewel layout 02, one boot). Every track rebuilt for the
sidecars (work\backup-2026-11-29\build_all4.log; Sebring skipped as in build_all3). (5) Stage B's leftover: the
game's own frame (post chain, clears, HUD on an empty scene, ~2 ms GPU at 120 a second) costs the viewer up to ~29 %
(FM3_SBFPS_TOGGLE: race cap 30 vs 120 within one boot; 60 vs 120: +3-7 %). Levers and the capture: LIVE.md last
bullet; a cross-boot test of the game at 1x MSAA in stage B (its post passes pay 4x samples on ReGPU) followed.

**2026-12-06 ~11:45:** the hybrid track merge was broken (the reflection cube drew its sources and
their merged meshes); fixed and **on by default** with our Godot build (cube draws -31 %, 154 -> 159 fps in one boot;
TRACK-MERGE.md last section). The cube's faces a frame follow a 60 Hz refresh (FM3_CUBE_HZ). Direct part placement
(FM3_PLACE_DIRECT) measured at ~1 %: opt-in. Open: an untextured (flat brown) guardrail in a Montserrat race picture
(LIVE.md last bullet). Next: PLAN-NEXT.md "Start here (2026-12-06)", the engine-level lever.

**2026-12-06 ~01:10 (where we stopped):** after the 12-05 late work below: (1) the slow car-parts mode found and fixed
(a car without a library model, e.g. the DLC Volvo 242, made `_wheel_hub` rescan every part 16 times a frame: 1.1 ms;
verified live at 01:12: cp_spin 0.05 ms with a model-less car); it
had also confounded several of the evening's cross-boot A/Bs. (2) The race HUD drawn only when its values change (0.63
-> 0.16 ms a frame). (3) Local Tracy zones in godot-4.7.2-src (renderer, render graph, SceneTree::process; empty in
normal builds) and the engine's frame split (LIVE.md last bullet). Live tests were stopped at ~00:55 because another
program (GCC.exe, ~22-24 GB) left too little virtual memory: two boots died (0xc0000409). Before booting FM3, check
free commit memory (fm3 needs ~16 GB). Live frame now (01:20, 174 fps, Tracy with the local zones): present 1.6 ms (driver / shared
GPU; vsync and mailbox make no difference), script 0.94, draw-list recording 0.81, culling 0.78, graph recording 0.76,
scene setup 0.66 for 5.1 scene renders (3 screens + 2 cube faces). The levers left are engine-level: fewer scene
renders a frame or cheaper ones (GPU-driven culling / indirect draws, shift-engine style).

**2026-12-05 late (where we stopped, ~23:30):** performance work for the triple 7680x1440 goal, all measured with
same-boot A/B switches (LIVE.md last bullets, TRACK-MERGE.md): occlusion culling, the full / hybrid track merge and a
wheel-shadow trim all cut draws but none raises the live triple fps reliably (all off by default): draw count is no
longer the bound. What did pay: the race HUD redrawn only when its values change (0.63 -> 0.16 ms a frame). FM3's PVS decoded (58 lap-fraction cells; FM3-FORMATS.md). C++ hot paths (FM3Live module), parallel
draw-list recording (local Godot patch, FM3_RD_THREADS) built earlier today. Tracy with the rebuilt
`..\godot_tracy.dll` (167 fps): views 1.76 ms, process 1.66, render graph 2.1, scene 0.3; the triple mountain shards (SubViewports only) still open.

**2026-12-05 (where we stopped):** stage B in one window (FM3_GODOT_WINDOW), the user's race fixes (wheels pinned and
spun about their own axle, HUD race time FM3E v10, dust, crowd pause, photo mode shown whole, drivers' hands, textured
brakes: library rebuilt, the floating steering wheel). Then **Godot built as a library** (LibGodot 4.7.2 from source,
`..\godot-4.7.2-src`, `tools\libhost`) and **running inside fm3.exe** (`FM3_GODOT_INPROC=1`, play-godot.cmd; FM3
351f8db): a whole stage B route works in one process. **Triple screens live** at 7680x1440 in one process: ~138 fps,
CPU-bound (reflection cube 2.0 ms of ~7.2). User's end goal: triple 7680x1440 at 360 Hz, and cars / tracks from many
other games later (keep the asset input engine-neutral). LIVE.md's last two sections have the numbers. Open: Tracy
profiling (its tools' build was not permitted in-session: ask the user), the cube A/B (RENDERER-OPTIMIZATION.md), in-place
scene switching in one process, the "crunchy" rpm gauge. Nothing pushed since 84c728c (frame-ir) / FM3 local commits.

**2026-11-30 midday ("continue"):** the cockpit draw table re-checked (every in-car draw paired with the index line
before it: the game's material constants match our decode, so the 2026-11-27 "reversed lists" were that off-by-one)
and the **warning-lamp panel fixed** (fm3_car_library.lit_of took the cockpit's `reflector` for a car lamp: no
transfer, the old unshaded light): panel 111.6 -> 4.4 (game 3.6), in-car **12.2 / 11.7 / 11.4** (was 12.5), grid /
chase unchanged; the whole car library rebuilt with it. New: tools/research/hlsldump.ps1 (ReGPU's HLSL of any shader
from a hidden boot). Then ("continue"): the needles read from the game's shader (lit trials reverted: no gain;
the fuel needles' white is its specular term, open) and the tach's idle angle fixed (needle_param below a first tick
above 0: tach region 7.9 -> 5.9). The liveries (the player's yellow paint) read on this PC
(new tools\live\liveries.ps1): **grid 13.9 / 13.4 / 13.0, chase 14.8 / 14.1 / 13.6, in-car 12.2 / 11.7 / 11.4**.
The mirrors drawn as the game does (one rear camera decoded from the capture, each mirror a slice): **in-car 11.4 /
10.9 / 10.7**. Every run went through bg_run; focus_watch logged no foreground change by FM3 / Godot / consoles.

**2026-11-30 afternoon ("continue until at least 17:40"):** texture filtering as the game's (anisotropic off: grid
13.9 -> 13.4); the library cars had **no wheels** on this PC (two case-sensitive name matches; plus the per-car lamp
settings never applied; numbered race cars now take a sibling's wheels): library rebuilt; the first-person gloves'
light parts at the game's level; **opponent name tags** (the driver name found at car +0x1350, FM3N v2 from the FM3
repo's live_camera.cpp, committed there as 3226a82; drawn red in the game-style HUD); the tree cards' lightmap UV
(byte 16 for tree_diff_opac_*: CrownJewel's black cypresses). Live: **grid 13.2 / 12.9 / 12.5, chase 14.3 / 13.6 /
13.1, in-car 11.0 / 10.6 / 10.4** (HUD off); with our HUD on grid 12.1 / 11.3 / 10.9. Speed: chase 74 fps, in-car 62
(the game running beside it). Later that afternoon: the HUD map from the layout's AI line at once (Media/AI/Tracks
.geo decoded: tools/fm3_ailines.py; the map turned as the game's), baked cut-outs keep their alpha down the mips (the
pit canopy), the mirror camera placed from the middle mirror (a second car decoded: tools/research/mirrorcam.*), the
cockpit light per track (SHCockpit), and **the in-car view on Free Play races fixed** (the switch fell back to nothing
when the drawn view's camera class was 0: the RSX's cockpit hidden behind the exterior's dark cabin; RoadAtlanta in-car
56.1 -> 17.3). Evening: liveries keyed by car + colour (live_track -Liveries for Free Play races), Suzuka and Sebring
built and checked, and the cockpit glass blends normally (its gamma_blend hid the road decals behind the windscreen:
Sebring in-car 22.4 -> 17.9). **Final, CrownJewel (HUD off): grid 13.4 / 12.9 / 12.6, chase 14.3 / 13.6 / 13.2,
in-car 10.8 / 10.2 / 10.1**; HUD on grid 11.9; Suzuka chase 15.3 / in-car 12.5, Sebring 18.7 / 17.9, RoadAtlanta
in-car 17.3. New tools: live_ab.ps1, fm3_ailines.py, research/{hlsldump, namefind, mirrorcam}. All in LIVE.md
(entries dated 2026-11-30).

**2026-11-30 evening ("work until midnight, and research how to optimize the Godot renderer"):** the research is
`RENDERER-OPTIMIZATION.md` (desk study, top 10); measured with the new `tools\live\perf_ab.ps1`: **depth prepass off**
(project.godot; chase 79 -> 87 fps, in-car 73 -> 80, pictures unchanged) and **the car parts' in-car state set only
when it changes** (it ran over ~800 parts every frame): **chase 86 -> 101 fps, in-car 80 -> 91**, CrownJewel live
grid 13.2 / chase 13.7 / in-car 10.8. Tried and left: the shadowless sun for the side views (kept, no gain), D3D12,
one cube face a frame, small meshes out of the cube, one shadow proxy per car (opt-in, no gain). The exposure mean
from the mip chain (exact to 0.2%). **The RSX's arms follow the steering** (the game's own poses from a running race,
blend shapes: armsteer_live.ps1, fm3_driver_fp.py --steer, live_steer.ps1). Every track scene is built now (disc 2:
Amalfi, FujimiKaido, Nurburgring, NurburgringF1; build_track -MediaRoot). Found: the game's cockpit is sunlit or in
the start bridge's shade depending on the grid slot; ours matches the shade only (LIVE.md "The cockpit in the sun").
The livery system is legacy for the user (memory: a free sticker / paint / wrap system later). Later that evening:
the hidden car parts no longer placed each frame (**chase 104, in-car 93 fps**); the disc 2 tracks checked live
(Nordschleife 18.1, Nurburgring GP 20.7, AmalfiGP 19.4, Fujimi 24.3); exporter fixes found there: the 32 x 1 palettes
are R G B A (the GP's yellow tent was cyan), tree cards whose byte 12 is no UV (AmalfiGP's palms), treecard_* UVs at
byte 12 (Fujimi's square forest blocks, a Nordschleife tree), the Nordschleife's plain-colour shell left out; every
scene rebuilt (CrownJewel live unchanged 13.4 / 13.8 / 10.8, Ladera offline 16.9 / 15.2 / 14.9, Sebring 17.8). The
live scripts now stop a viewer that restarted itself on the race's track scene (it kept the UDP port). Open from it:
the Nordschleife's shoulder shader (decoded, not implemented), the per-instance palette row (Sebring's tents), the
sunlit cockpit (a plan in PLAN-NEXT). All in LIVE.md "2026-11-30 evening".

**2026-12-01 ("continue until 1 AM"):** the game's track lightmap found as a resolved render target (the track's
lightmaps drawn from above) and rebuilt as a **shade map** per scene (tools/fm3_shademap.py, `<scene>_shade.*`): each
car's `track_shade` gates its paint's sun as the game's formula and the cockpit's; **cockpit mode 3** (the vertices'
PRT sun x min(shadow, track shade)) by default: RoadAtlanta in-car ~38 -> ~29, CrownJewel in-car 10.8 -> 10.4;
the first-person arms dim in shade. **Props:** the co_*.bin models' own textures (cones with their white band and
black base, green cones, markers, poles) and **brake markers** numbered along the AI line. **The sea's own shader**
(waves as the reflection changing: AmalfiGP (115, 158, 163) vs the game's (116, 154, 157), waves visible). **The
CR-X's own steering arms** (Free Play car pick in armsteer_live / live_steer, tools/research/manuprobe.ps1). Measured
and left: Godot's render thread (+6% fps, worse pacing), frame caps (even steps, more car shake). The Nordschleife
live 18.1 -> 14.2. All in LIVE.md "2026-12-01".

**2026-12-01 evening (19:30-01:00):** the last recipes' scenes rebuilt (MapleValley, the Nurburgring, NurburgringF1,
Motegi, NewYork, RoadAtlanta, Amalfi); MapleValley live **21.9** (24-26 before). **The GP's too-bright grass fixed**: an
ID render from the live camera found material `Grass` = `shldr_diff_spec_vclr_1`, whose x0.7 gain the term reader
missed (its pixel code splits the multiply across the vector and scalar sides); fm3_trackshader's gain pattern widened
(only this shader changes of 993): grass 137 / 174 / 92 -> **98 / 121 / 68, game 96 / 118 / 63**, the GP live 19.0.
**MapleValley's road glare** (ours flat white where the game's keeps the asphalt's grain; neighbour difference 2.4 vs
21.8): the game's own shader run with MapleValley's RoadSpec gives a specular of 1-2.7 (ours the same x 1/1.265, the
gate clamp), the mips are the file's own (box-like), the sun and the constants' order check out; an opt-in HDR path
(`FM3_HDR=1`: colour above 1, float viewport, exposure on the linear picture) gains nothing there (W tops at 1.14).
LeMans' four `rdedg_*` road-edge kinds got recipes (323 meshes; live 12.7 / 12.1 / 11.7). **Distant textures (the
user: "the biggest remaining visual issues are anisotropy related")**: the recomp draws every surface texture with
**16x anisotropic filtering** (ReGPU's default; `aniso_from_game=0` in out\user\settings.ini), not trilinear as the
console's fetch constants ask, so the 2026-11-30 "off, as the game" was wrong: **16x is the project default again**
(also the lightmaps, the third / fourth blend layers, the crowd; `FM3_ANISO=0` = off). The far road's sharpness now
matches the game's (grid near-left 5.60 -> 7.62, game 7.95); the whole-frame mean difference rises a little (grid 13.4
-> 13.8, chase 13.7 -> 14.2, in-car 10.4 -> 10.5): judge filtering by sharpness per region, not by that score. The
fetch constants' LOD biases (track diffuse -1.1875, lightmaps -0.75) are opt-in switches (`FM3_TEX_BIAS`,
`FM3_LM_BIAS`): with 16x they over-sharpen trees, left off. Under 16x the generic road recipe's grain takes a +1
bias, and the road edges' left-out offsets were not small (Fujimi's shoulder 2.5x too dark): **Fujimi 23.1 -> 17.3**.

**2026-12-01 late (21:00-23:30):** more recipes and filtering under 16x: the `rdedg` high_4 / low_4 / decal kinds take
their placed-position second layer (uv2 = x, z) and both offsets (add0 / add1); the terrain blend (terr_blnd_spec_norm_5)
reads its normal-map slot as a relief term (opt-in strength: ours is a 64 px stand-in for the game's 512 DXN); the
refl recipe's detail slot test fixed; **cut-outs (fences, wires) get alpha-to-coverage** in their own shader
(fm3_baked_cut.gdshader, `FM3_A2C=0` off) with the game's -1.1875 bias so thin wires stay; the cobbles' grain bias -1
(a live A/B; the offline +1.5 had the game's car in its region). Live: GP 19.5, MapleValley 18.7, LeMans 11.5, AmalfiGP
19.2, no track over-sharpened. AmalfiGP's "lower resolution" (the user): 61 of its textures exist only as 32 px stream
copies on both discs, so the game draws them at 32 px too; the visible gap was the viewer window: **live.cmd and
drive.ps1 now open at 2560 x 1440, the game's size** (the user: pictures must line up pixel for pixel). Open: the GP
banner's blue too dark, MapleValley's glare ~3x, the sky's horizon band (a 340 m dome matched the sky, worsened the frame).

**2026-12-02 (from 12:55, "continue until 3 AM"):** testing tools first: **`bg_run.ps1 -Env 'A=1;B=x'`** (a `cmd /c
set X=v&& prog` in -Cmd silently drops X: those A/Bs of 12-01 / 12-02 were void, redone) and **`live_track.ps1
-Variants "a:,b:ENV=v"`** (one boot, one frozen game picture, a viewer per variant: two boots' pictures do not compare,
the grid slot moves). Found and fixed with them: the GP stand's window band = `diff_spec_opac_refl_3` (no recipe:
opaque texture) -> the refl recipe with the game's opacity, blended only below opacity 1 and writing depth (the first
version made Sebring's motorhomes see-through and Fujimi's houses break up); the static cube's x2 is not for the glass;
**Fujimi** (the third worst): grey wedges in the sky were mountain cards (`diff_opac_clampv_2`) drawn translucent by
alpha-to-coverage -> coverage on every cut-out but the clampv cards (Fujimi 21.0 vs 23.0 in one boot, the GP's fences
keep it); its power lines (`clr_0`) now the game's dark grey (clr_* materials take P[0], unlit); its grid cones
(tracks without a cone model borrow another track's). 12-01's cut-out and sky conclusions re-checked in one boot (both
stand). MapleValley's glare: the formula, constants, textures and Blend_Value UV all match the game's; our skid
input (Blend_Value r x a ~0.5) adds ~1 of specular where the game's must be ~0.1: open, needs a per-pixel capture.
All 21 scenes rebuilt (~16:40); 11-track sweep: LIVE.md "2026-12-02".
Evening: **the sky's formula** (SKY_DIFF_DESAT_1 disassembled: texture x (skyScale + skyGain x alpha), gamma space;
we had skyScale on the linear colour, no skyGain): fm3_sky.gdshader, **the GP 19.6 / 22.5 / 17.3 -> 16.0 / 17.3 /
16.3** in one boot, Suzuka -0.6, MapleValley -0.3, CrownJewel -0.1 (the "horizon band" of 12-01). **Sebring's pit
glass front** was black (`diff_spec_opac_refl_norm_4`'s gain taken from P[2].z = 0; its code has none). The player's
car glass x0.7 (lighter than the game's after the brighter sky). **The road grain** is a grey runtime copy in the game
(a resolve dump: exactly the file grain's luminance): road modes 10 / 11 / 12 / 18 now grey, CrownJewel grid 13.7 ->
13.4. Kept after one-boot tests: alpha_mip_k 0.25 (0 hurt Silverstone +1.7). MapleValley's glare still open (the
game's road t0 alpha unknown). All 21 scenes rebuilt (~19:40). Later: the decoded recipes' grain bias -0.5
(sharpness ours / game 1.00 on the GP); Fujimi's lamps decoded (diff_glow_1), a recipe reverted. **Final (22:50):
CrownJewel grid 13.3 / 13.2 / 13.0, chase 13.8, in-car 10.4** (12-01: 13.8 / 14.2 / 10.5); Free Play: LIVE.md.

**2026-12-03 (19:00-21:30, "continue for three hours"):** the eight tracks never checked live measured (LIVE.md
"2026-12-03"); **Positano's road** was streaked (stride-20 overlay meshes got no recipe: fixed); **Mugello's grid
lines black** (their one-texel lightmap sits in the file atlas's empty right column: decals now take the rect's centre,
and the full light where that texel is empty; Mugello 16.2 -> 14.8, Suzuka 13.6 -> 12.3, LagunaSeca 14.9); the
`_alph_3` road-line shader joins the road-line recipe; Fujimi's lamps settled from a capture (nothing missing). Open:
**Motegi faces the sun** in some slots (the game's bloom + sun disc wash its frame out; another slot reads 13.5).
Later: the HDR path's darkness was its saved pictures (linear, not encoded): fixed, HDR = normal live; the sun disc
and bloom are next, MapleValley's glare, the cockpit sun per track. New test switches: FM3_BLEND_DEBUG (1 unlit colour,
2 light, 3 UV2, 4 lightmap sample), FM3_BLOOM (with FM3_HDR). Every scene rebuilt (~20:30).
**23:00- ("push and fix the sun issues"): pushed** (41 commits to live-mirror), then **the sun** (LIVE.md "the sun"):
the game's sun is a glow quad (SKY_SunFlare_*, flare_diff_opac_rgba) placed by the CPU 2807 units out and shrunk by an
occlusion query on the sun sphere (sun_contribution, never visible). The sphere was our grey ball: dropped; the glow is
now drawn (fm3_sunflare.gdshader: billboard, additive, dimmed by 25 depth samples over the sun's disc). The 12 scenes
with a sun and Ladera rebuilt. Motegi has no sun meshes (its washed slot is exposure / bloom, open). Captures with
vertex constants: `capconsts.ps1 -Vc [-LookBackAt s]`.
**2026-12-04 (00:00-02:00, "another 2 hours"):** the game's sun glow is rare at a grid (sun behind roofs or out
of frame; Sedona looked back: hidden by the stand); **New York's glass buildings near black: the glass shader took
the raw sun shadow map** (now near the cars only, as the baked track: NY 20.7 -> 19.1, Sebring equal). Godot's bloom
(FM3_BLOOM) is far off (32.7 vs 20.2). `live_track.ps1 -LookBackAt`; use `-FreezeAfter 12` (8 froze in camera cuts).
New York's road 15% darker / yellower: open. LIVE.md "2026-12-04".

**2026-11-30 late (23:25-00:55, "another 90 minutes"):** the Nordschleife's verges green (the five-texture shoulder
blend, shldr_blnd_spec_uv2_5, blend mode 20); **cones** from each layout's CollObjs.xml with the track's co_*.bin
model (tools/fm3_collobj.py; Nordschleife 54, Sebring 177, RoadAtlanta 31, Motegi 24, LeMans 12; CrownJewel's model
not found); AmalfiGP's sea turquoise (was a dark mirror; (119, 161, 158) vs the game's (116, 154, 157)); library
cars' paint = mix(colour, base layer, alpha) (the Mini's white roof was black; CrownJewel unchanged); **the road
glare's lightmap gate clamped to 0..1** (Nordschleife glare 253 clipped -> 172, game 184; CrownJewel 13.3 / 13.8 /
10.8, Sebring 17.4 vs 18.3); **palette props: the instance's ModelData.x (a .pvs float) is the palette column, and
the palettes are B G R A after all** (the evening's R G B A was wrong; Sebring's eight pit tents now match the game
in order). Every track rebuilt after (build_all3.ps1). All in LIVE.md "2026-11-30 late".

**Where we stopped (2026-12-05, ~12:10):** stage B, one window (`FM3_GODOT_WINDOW`, play-godot.cmd: the game's window hidden, keyboard through the Godot window, the game closes with it) with Godot's HUD while the race runs and the game's menus otherwise; FM3E v10 race time (LIVE.md "stage B, one window"). For the user to try: the keyboard through the Godot window. Before that, ~01:10: picture gaps worked (LIVE.md "2026-12-05"): farther-LOD instances left out (they were all drawn at once; build_all8 rebuilds every track, build_all8b redoes AmalfiGP / Autopark / Catalunya for the tree flag), the tree cards' alpha factor from tree_diff_opac_2_2sd's vertex shader (rooftop trees fill out; New York's street maple still thin: open), the game's in-car shadow map excludes the player's car (our gate-only cabin sun is right), the bump cabin parts' facing term decoded (0.65; FM3_BUMP_NL on by default, not yet measured live: the user's fm3 --wheel-probe held the game). Before that, late night: the sun glow's size measured against the game and fixed (2x the quad, gain 2.5, a 5% gate instead of a factor; LIVE.md "late night"); RoadAtlanta's cabin leather still open: the vertex light matches the game exactly; the missing term is the car's own shadow in the cabin, the game's car shadow map holds the exterior bodies only (traced), but ours darkens the dash the same way whatever casts (FM3_CABIN_SUN=1, opt-in; LIVE.md "after midnight" and "shadow pass, traced"). Before that, night: layouts are overlays now (LIVE.md "2026-12-04 night: layouts as overlays"): each track's one scene holds every layout (instances, lightmaps, props, crowd, shade map; build_all7 rebuilt all 21, out\world 14 -> ~16 GB), the viewer shows the race's layout and switches in place (New York live: 00 -> 01 by itself). The stopgaps newyork_01 / lemans_01 are deleted. Measured: no cost (CrownJewel fps 90-92 vs 88-89 one-layout, fewer draw calls and triangles: the old export drew other layouts' models at the origin). Open: RoadAtlanta's cabin leather; the glow's size. Before that, evening: the user's list of open picture items worked through (LIVE.md "2026-12-04 (13:00-14:40)" and the entries after it): MapleValley's glare fixed (the road shader saturates its skid term: 21.7 -> 19.0), New York's road (lightmaps are per layout: newyork_01 stopgap), the cockpit sun (gated by the track lightmap only: in-car -1.6 to -2.7 on three tracks), the HUD in the game's own fonts (tools/fm3_vfont.py), the sun glow gated at 5% visible as the game (tools/research/sunlap.ps1 found it), brake markers readable (texture offset, unlit props), decals lit from the shade map, Silverstone's corner boards (heuristic), Amalfi's shoulder recipe; every scene rebuilt. Open: RoadAtlanta's cabin leather (57 vs 80), the glow's own size (only against a white sky), the layout overlays (PLAN-NEXT top). Before that, ~14:40: nothing is half done (LIVE.md "2026-12-04 (13:00-14:40)": lightmaps are per layout, New York fixed by a layout-01 scene; textures read from the running game). Before that, 02:00: Next session: PLAN-NEXT.md "Start here (2026-12-03)" (+ HANDOFF top).
frame-ir's local `main` = GitHub's `live-mirror` (pushed 2026-12-03 23:00 and again after the sun work, the user: "push
and fix the sun issues"; push with `git push origin main:live-mirror` only when the user says; GitHub `main` stays the
2026-11-22 state). The FM3 repo has one local commit, 3226a82 (FM3N v2, the driver names; fm3.exe rebuilt with it), not pushed. The FM3 repo keeps two
uncommitted edits on purpose (the user's choice: play.cmd `start /b`, tools\fm3ctl.ps1 `-NoNewWindow`, both under
FM3_MINIMIZED): leave them, the background tests need them.

**2026-11-29 evening: back on the first PC (G:), restored from `Godot\FM3-Godot-continue`.** frame-ir, FM3-ReGPU
(9fb2cb5; ReGPU re-pinned 921046b with the uncommitted fir tap + frame-feed-pause patch), notes, memory and work files
restored; fm3.exe and fm3unzip rebuilt. Regenerated on G: (logs in `work\backup-2026-11-29\regen-*.log`, script
`regen_data.ps1` there): FM3-files\game (194,424 files, 193,042 zip members CRC-checked, 0 bad), the car library (510
cars + basetex, lamps, anchors, driver_fp, driver), CrownJewel Ribbon_04, lapcounts, effects, spectators + crowd
animation, HUD textures, the CR-X's engine audio. `work\assets\cars` / `wheelzips` are junctions into
FM3-files\game\Media\Cars / Wheels. Checks: rebuild_ladera -Compare 17.2 / 15.6 / 15.2; live_compare CrownJewel grid 14.2 / 14.9 / 13.2, chase 15.4 / 15.8 / 14.0, in-car 12.5 / 12.0 / 11.8 (second PC: 14.4, 15.0, 12.7). The in-car view first measured 28.5: the car library had been built without `work\assets\shadersettings\Normal.xml` (a game-data copy not in the handoff), so every car's glass and lamps fell back to defaults and the windscreen darkened the outside to ~0.65; `fm3_track_export.car_settings` now also finds the game's own `Media\Cars\ShaderSettings\Normal.xml` beside the car files (the junction's target) and warns when it finds neither. **The user now wants nothing I start to show up
or take focus** (they game meanwhile): `tools\bg_run.ps1` runs any command line on an invisible desktop at idle /
below-normal priority (`tools\quiet_start.ps1`; `tools\focus_watch.ps1` logs foreground changes: zero in a whole
live_compare run). Tests that boot FM3 must open no console of their own: a new console goes to Windows Terminal, which opens on the user's desktop even from fm3bg (FM3's `play.cmd` now uses `start /b` with FM3_MINIMIZED, `fm3ctl.ps1` -NoNewWindow, uncommitted in the FM3 repo; the live / research scripts start Godot's GUI exe, not the console launcher). A stray file `G:\claude` (a 2026-11-21 GPU log from a mis-quoted redirect) made Godot's console
launcher fail with error 193 (it starts `G:\claude code projects\...` unquoted); moved to work\backup-2026-11-29.

**2026-11-28 ~16:40-17:10 ("please continue"):** the in-car view **13.6 -> 12.7 / 12.2 / 11.9**: the arms' dump
paired each draw with the next draw's index list (fixed in tools/research/armsdump.ps1: in the capture log the
`indices` line comes BEFORE its draw), so the sleeves were missing and the colours shuffled; now the game's sleeves,
suede backs, red piping and its Forza logo (read from memory, unlit and blended) sit where the game draws them. HUD:
Arial Bold faces widened like the game's numerals, the tach's backing / band / centre and the map (mirrored, smaller)
measured from the game (HUD on: grid 12.8, chase 13.1). The lamp panel: its icons are the `cockpit_reflector` subset;
open (LIVE.md). Grid 14.4 / chase 15.0 unchanged. Trap: the cockpit draw-to-subset table from 2026-11-27 likely has
the same off-by-one.

**2026-11-28 ~16:00-16:40 ("please go fix all of those"):** grass / dirt / dust by the wheel's surface, sparks from
every damage table, the HUD lap total from the game's database, the HUD panels and tach backing fitted to the game's
(HUD on: grid 14.3 -> 13.1, chase 15.0 -> 13.4); live_compare.ps1 now keeps the scene it is given (FM3_FOLLOW_TRACK=0:
pass `-Gltf`). Regression: grid 14.4, chase 15.1, in-car 13.6 (unchanged). Open: lamp panel, numeral style, glove
texture (PLAN-NEXT section 0).

**2026-11-28 afternoon (15:04-15:55; the user: "work on all of these", PLAN-NEXT section 0):** the in-car view
**16.4 -> 13.6 / 13.0 / 12.7** (grid 14.3, chase 15.0 unchanged; stage B round trip passes; fps unchanged):
- The roof liner and A-pillar drawn as the game draws them (one flat CockpitHeadlinerColor 0.24 x the vertices' SH
  transfer light; the colour from Media/Cars/ShaderSettings/Normal.xml, which lists every cockpit material's
  parameters): A-pillar 2 -> 12.8 against the game's 13.
- The lit cockpit light (the transfer's ambient + the sun x Godot's shadow) is now the default (`FM3_COCKPIT_PRT=0`
  the old one).
- The game's own first-person arms: read out of the running game (tools/research/armsdump.ps1: vertex buffer, index
  lists and bone palette of its in-car arm draws), skinned in its pose by tools/fm3_driver_fp.py, gloves put on each
  car's grips (`FM3_DRIVER_FP=0` the old arms). Plain colours: the glove texture / logo are not in those draws.
- Looked at and left open (PLAN-NEXT section 0): the warning-lamp panel, grass / dirt by surface (the track's
  collision file is not decoded), sparks while scraping (no contact signal), the HUD lap total (not near the race
  participant: a race with 2 laps changed none of the candidates), the HUD drawn from the game's textures (greyscale
  masks composited by the undecoded HUD scene). The smoke threshold was checked again: the game smokes too, later.

**2026-11-27 evening session (14:09 -> midnight; the user's notes, PLAN-NEXT section 0; ended 2026-11-28 ~00:20; next: PLAN-NEXT section 0's open list):**
- From the user's list: brake lights binary per car (FM3B), the countdown vignette key, wheels spinning in stage B,
  glossy badges. **Crash damage, end to end:** each car's damage lattice mapped through a ReGPU fetch watch and
  streamed (FM3D), the library cars bent on the CPU (loaded when a car is first damaged); parts the game knocks off
  hidden on the car and drawn where the game draws them (FM3P v3: the bumper and mirrors lie beside the car as in
  the game); the scuff texture blended as the game's paint shader does. The probes' 0.5 s stage B holds no longer
  let the game's world over the viewer (feed tag bit 9).
- **The crowd:** the record's second index is its class (seated / standing / photographer / marshal / pit worker,
  drawn with those models: the pit wall matches the game), and the people are **animated with the game's own baked
  animations** (its crowd buffer decoded: GPU skinning in fm3_crowd.gdshader; the buffer is dumped from a running game
  by tools/research/crowd_anim_dump.ps1, then tools/fm3_crowd_anim.py).
- **The in-car driver:** the game's arms and gloves (Driver.skinbin) on each car's wheel grips (carbin anchors), hands
  turning with the wheel (no Granny animation yet).
- **Optimizing:** lightmap atlas (all tracks rebuilt), live cube 2 faces a frame, car bodies merged by material,
  small car parts without sun shadows, the exposure measurement read back asynchronously: the live CrownJewel grid
  with the game running ~31 -> ~57 fps over the day. Visibility ranges by size turned off (they hurt Sebring).
- Since ~18:15: the 3D crowd per 512 m cell, no shadows, out of the cube (Motegi live 3 -> ~55 fps: the 96 m cells
  were the slowdown), library cars loading on a worker thread, the cockpit light x2.5 (in-car 18.0 -> 16.4), the
  driver in every car (the game draws Driver.skinbin once per car), each car's own steering for its wheel and hands
  (FM3B v2), tyre smoke and skid marks from each wheel's slip angle (the game's tire_smoke parameters and textures),
  parts probes at most every 5 s. Visibility ranges by size off (they hurt Sebring). Regression checks: CrownJewel
  grid 14.3 / chase 15.0 / in-car 16.5, RoadAtlanta 17.3 (morning 17.9); Sebring / Motegi frozen pictures brighter
  than the game's from the test's freeze moment (a black car close-up), not today's changes.
- LIVE.md has each in detail ("Crash damage, built", "Parts knocked off", "Scuffs", "The crowd's classes", "The
  crowd's animations", "The in-car driver", "Optimizing, round 2", "Tyre smoke and skid marks", "Every car's own
  steering"); FM3-ReGPU NOTES.md the game side.
- ~19:40-20:10: **dust on loose surfaces** (FM3B v3: each wheel's surface byte, +621 in its physics block; the game's
  tire_dust parameters and the atlas' dust quarter): forced on every wheel (`FM3_FX_TEST=2`) it renders as brown
  clouds at the wheels; a real gravel excursion not yet seen in a picture. Loose parts in FM3B too.
- ~20:10-21:00: **collision sparks** (a burst where a car's damage table grows; the game's spark parameters), **per-track
  smoke atlases**, **the crowd cheers** when a car is within 60 m (the classes' cheer lists, in the crowd shader),
  **the crowd lit by the game's own formula** (its crowd pixel shader decoded: TrackSettings Crowds dark / light by
  n.l, per track), and **the cockpit's light decoded** (the vertices' SH transfer against the cockpit hemisphere and
  the sun; built opt-in `FM3_COCKPIT_PRT=1`, not default: the game's cockpit material colours are the open part).
  Grass / dirt by surface: the wheel's surface byte is not the surfaceTypes.xml index (open).
- ~21:00-22:00: the cockpit light's lit variant (the transfer's ambient + the sun as n.l through Godot's shadow, as
  the game's headliner / dash shader does): in-car 16.2 vs 16.4, within boot noise, so still opt-in
  (`FM3_COCKPIT_PRT=1`); the in-car view's biggest errors found: the A-pillar (ours 2, the game 13; not yet which mesh)
  and **the driver** (`FM3_DRIVER=0` 16.4 -> 15.6: the arms without the game's animation cost more than they add; kept
  on, the user's call). **Fixed: a stale game feed** (the viewer showed an earlier boot's menu frame over the race when
  the game ran without stage B); round trip re-run: passes. Performance re-checked: live grid ~60 fps steady, the
  crowd's cheering and light cost nothing measurable (Motegi too).
- ~22:00-22:30: **fixed: the crowd's cheering used the cars' scene roots** (they stay at the origin; cheering only
  happened near it): now the cars' drawn positions; checked against the game in its own frozen moment (both terraces
  cheer). `FM3_HIDE_PARTS` now works in the in-car view; the in-car A-pillar is part of the headliner mesh (dark
  texture there; the game's dash / headliner shader constants decoded, one term still misread). Smoke against the
  game at the same moment: at 26 degrees of slip ours smokes, the game's frame does not yet (one sample). In-car open
  list: the pillar, the warning-lamp panel (game 4.3, ours 90.5), the driver's arms (cost 0.8 of the in-car score).
- ~22:30-23:00: the cockpit's draws mapped to our subsets (same-boot tint + capture: LIVE.md "The cockpit's light");
  the cockpit shaders' parameters named from shaders_v11.fxobj (MinDiffuse, UseDiffuseInsteadOfSH, CockpitSpecular*,
  MinShadowValue, CockpitHeadlinerColor ...); open contradiction: in the game the roof / A-pillar are drawn from the
  index list our decode places low and out of view (and our roof list is the game's cluster surround). That is the
  first job next session: it likely explains the cabin's remaining errors. Final regression: grid / chase / in-car
  14.4 / 15.0 / 16.5; stage B round trip passes.
- ~23:00-00:20: the whole car library rebuilt (510 cars, none failed; every cockpit now carries the SH transfer for
  the opt-in cockpit modes) and checked: grid / chase / in-car 14.3 / 15.0 / 16.4, unchanged. live_compare.ps1 now
  force-closes the game and viewer at its end (a minimized game had stayed up and stalled the next test).

**2026-11-27 afternoon: stage B, as a switch** (user: boot the game and race without its own rendering costing the
frame rate). Launcher "Godot renders races (stage B)" / settings.ini `stage_b=1`: in races the game stops drawing the
world, cars, crowd, mirror, reflections and shadows (2,663 -> ~300 draws, GPU 1.6 ms a frame left) and runs at 120 fps;
`live.cmd` shows the game's own frames while it is in its menus (ReGPU frame feed), follows the track the game loads
("FM3T": restarts on out/world/<track>.gltf) and draws the race. FM3-ReGPU 8436d61, 93bc399, 57a4175; LIVE.md
"Stage B" has how to use it and what is open (the race's own menus over the viewer, the layout, leaving a race).

**2026-11-27 morning (09:38-11:40):** HUD race values from the game (FM3E v9: race clock, place, segment -> laps;
FM3-ReGPU 478cd0f), the game's luminance chain decoded tap by tap, and RoadAtlanta's "exposure offset" solved: our W
probe ignored the curve's black point, and the viewer measured L after its own exposure pass (brights clipped); it
now measures the scene before it through a small view of the same world (RoadAtlanta 22.9 -> 17.9, CrownJewel grid
14.0 / chase 14.5 / in-car 17.6, viewer +4% fps). Our HUD on against the game's: within noise of ours off; the race
time now holds 00:00.000 on the grid as the game's; left on the HUD: lap total, the minimap on a first start (a driven lap is now kept per track), opponent name tags
(PLAN-NEXT); the tach is redrawn in the game's shapes. LIVE.md and PLAN-NEXT.md have the details.

**Start the next session here (stopped 2026-11-27 ~01:05, after a full day and night of sessions).** Everything is
committed and pushed (frame-ir `live-mirror` = master; FM3-ReGPU unchanged since 2026-11-25, `origin/main`).
**`PLAN-NEXT.md` is the work plan** (the user's list of 2026-11-26 22:50, item by item: what was done, what is left,
where to start, how to measure). LIVE.md has every result in detail.

State at the end (CrownJewel grid, live against the game at 4x MSAA, `live_compare.ps1` / scratch cjiter):
- **Whole frame 13.92-14.12** (boots vary ~0.2; this morning 15.2). In-car (cam3) **19.3 / 18.8 / 17.0** (40.8 an hour
  before the end). Our scene before the exposure matches the game's own scene texture within ~2% on RoadAtlanta,
  Sebring and Motegi: the remaining differences are exposure (RoadAtlanta's L), the HUD (~31% of the grid's
  difference), the crowd's animation / shading, the driver's hands, content.
- **Decoded and in today:** the exposure adapting by time (ToneMapeDelay per track), the cockpit's exposure limits
  (TrackCockpitLumLimits), the car paint's light (SH ambient + sun from the vertex shader's terms, measured from the
  game's own outputs), the same light on the other car parts (`fm3_carsolid`, not the cockpit), AI cars' paint and
  windows reflecting the per-frame cube (the game's AI "static" cube slot holds a dynamic cube), the static 3D crowd
  (the game's own people, `tools/fm3_spectators.py` + `tools/fm3_crowd3d.py`), a HUD in the game's layout
  (`fm3_hud.gd`), the menus' scenes building, car shadows near the cars only, lamps / lenses / black plastic.
- **Measuring rules learned today:** the test picture waits for the exposure to settle (FM3_EXPO_INSTANT); compare
  variants within one boot (boots differ ~0.2); scratch cjiter's camera switch does not reach the in-car view (use
  `tools/live/live_compare.ps1 -Cameras 2`); probe the game's own shader values with live ps edits
  (`tools/research/gridterms.ps1` modes 13/14/20-22, `wtrack.ps1`, scratch-style `lensiter -Probe`).
- **Open, by value (PLAN-NEXT.md):** crowd animations (decoder `sub_82AADA30` in the recomp), the driver (Granny
  Oodle1: dump via the recomp), the HUD's race values (HUD `sub_821F19A8`; physics clock +2704), RoadAtlanta's
  exposure offset, slip telemetry (+4172 / +3444 candidates), the menus' exposure and car, the static cube's
  orientation for lamps / lenses, the game's menus shown in the viewer.

The day in order (2026-11-26, all measured live against the game, mostly on the CrownJewel grid). Morning:
- **Painted asphalt from the game's code** (`shldr_4clr_blnd_mask`, family 'paint4'): the grain runs through the
  paint; CrownJewel's stripes 28.4 -> 10.5. The CrownJewel scene must be built with **`-Ribbon 04`** (the grid
  race's layout; the default Ribbon_00 lacks the grandstand and garages).
- **Per-vertex light for `*_nolm` track shaders** (fences, walls, the pit wall: texture x lerp(dark, light, vertex
  light)); the pit wall 41.6 -> 11.4.
- **16x anisotropic filtering** and a **-1 mip bias on the road grain** (the asphalt's fine speckle, the user's
  "rough asphalt look"; `FM3_GRAIN_BIAS=0` = before: a judgement call, shown to the user).
- CrownJewel grid whole frame: 18.4 / 17.8 / 16.9 (last night) -> **15.2 / 15.3 / 15.3** (15.7 with the grain bias).
Then (another hour, to ~11:35): car / people shadows in each track's `ShadowColor` (RoadAtlanta 16.9 -> 16.6,
CrownJewel neutral); library cars' per-colour base textures (`tools/fm3_car_basetex.py`, 44 cars: e.g. the R5
Turbo's blue decals); `rdline_diff_opac` road lines dimmed and blended as the game's code (Motegi 15.0 -> 13.5).
Rebuilt today: CrownJewel (-Ribbon 04), RoadAtlanta, Sebring, Motegi. The other tracks need a rebuild for the new
road lines, but first check their `*_nolm` shaders (the per-vertex light rule was verified on CrownJewel only).
Then (12:05, the user: "start with the taillights"): lamp reflectors and bulbs drawn as one opaque material so the
lenses tint their reflection (`fm3_lamp.gdshader`), lens filter 0.45: Sebring RSX tails 33.6 / 30.6 -> 25.2 / 23.2,
CrownJewel CR-X rear 14.8 -> 13.0 (picture sent to the user). Still a little darker / redder than the game's.
Then per-car lamp values (the user's question; LIVE.md "Per-car lamp values"): `<car>_lamps.json` for all 510 library
cars, the viewer scales reflectors / bulbs / brake and reverse glow by each car's own shadersettings (RSX neutral;
brake glow per car not yet measured against a braking car in the game).
Then (afternoon) black plastic without Godot's grey sheen (grid plastic 13.2 -> 9.4) and the lamp shaders read from the
game (CubeMultiplier is unused there; textured reflector refit 0.6); the RSX's tails are still less red than the
game's (LIVE.md "Black plastic and the tail lamps").
Then (late afternoon) tail lamps and lenses with the game's decoded formulas (RSX tails 22.2 / 23.4 -> 19.4 / 18.3),
live comparisons with the game at 4x MSAA as the viewer (`FM3_UPSCALER=off FM3_MSAA=4`), and the white edge specks
traced to HDR highlights (capped). LIVE.md "Tail lamps and lenses with the game's own formulas", "White specks".
Then: the PT Cruiser's grey tails were its clear lamp cover wiping out the red lens (transparent parts blending from
the same screen copy): covers now blend normally, last. FM3's settings.ini is at 4x MSAA, no upscaler.
Then (evening): the car shadows decoded (per-car sun depth maps projected near the car; drop shadow quads): the
track now takes the cars' sun shadows within 2-3 m of a car only (RoadAtlanta 19.98 -> 19.82).
Then (19:00): the viewer's exposure adapted per viewer frame from its start-up camera; now by time like the game's
(W at Sebring 0.946-0.966 against the game's 0.953; CrownJewel grid 15.1 / 15.2 / 15.1 -> 14.8 / 14.7 / 14.3). Bloom
(< 1%) and the sky's scale ruled out (LIVE.md "The exposure adapts by time").
Then (20:00-22:15): the car light decoded from the paint's vertex / pixel shaders (LIVE.md "The car paint's light,
decoded"): ambient = SHTop a + SHBottom b from the library's baked sky pair, sun = SHDir x (0.375 + 0.541 n.l, measured
from the game's own o[2].w) x the SHTransition smoothstep; the paint and the other plain car parts (fm3_carsolid)
use it instead of fitted values / Godot's lighting (CrownJewel paint 15.3 -> 12.2, parts 17.4 -> 12.9; Sebring parts
50.8 -> 29.7). Live tests are now repeatable (identical runs 0.00 apart; before up to 11 levels of exposure timing).
Our scene before the exposure now matches the game's own scene texture within ~2% on RoadAtlanta, Sebring and Motegi
(read by a live edit of the game's final pass); the exposure matches on Sebring / Motegi / CrownJewel, while
RoadAtlanta's game L sits ~0.13 above its scene mean (open, LIVE.md). Adaptation speed per track (ToneMapeDelay).
Then (22:50-01:30, the user's list: cubemap, crowd / pit crew / driver animations, HUD, front end, menus; **the
plan for what is left is `PLAN-NEXT.md`**): the AI cars' paint reflects the per-frame cube as the game's does (its
"static" t7 is a dynamic cube: Eclipse paint 13.1 -> 11.3, AI paint 14.3 -> 13.1 with the game's 0.5 dampener); a
customizable race HUD (`fm3_hud.gd`); the menus' scenes build; the crowd's skinbin and anim formats and the driver's
Granny files examined (decoder addresses in PLAN-NEXT); slip telemetry hunted with `tools/research/physdump.ps1`.
Later the same night: the AI windows reflect the per-frame cube too (their sky blue), the HUD in the game's own layout
(`"style": "game"`), and **the 3D crowd** (static: the game's own seated people from `Media/Spectators`, placed from the
.crowd files, `tools/fm3_spectators.py` + `tools/fm3_crowd3d.py`). CrownJewel grid **13.92** (whole frame, best yet;
boots vary ~0.2). The animations, the driver, the menus' integration and the HUD's race values are in PLAN-NEXT.md.
Open, in order: RoadAtlanta's car shadows (still too long / dark where the game's are short / faint;
`FM3_NO_SHADOWS=1` gives 16.8 -> 15.9 there); reflection contrast (our reflected clouds have less contrast than the game's); the RSX
lenses less pink; slip ratio / angle for the telemetry. The other tracks were not rebuilt except Sebring and
RoadAtlanta (no paint4 / vertex-lit meshes there).
The evening of 2026-11-25 below has the glass / lamps / Data Out / FM3E v8 / arcanite24 work.

Read this first on a new machine or in a new session. Then **`LIVE.md`** (the current work: running the game live
into Godot), `M1.md` (the detailed log of the offline pipeline, newest work at the end of stage 2), `FM3-FORMATS.md`
(every file format we decoded) and `ARCHITECTURE.md` (the long-term plan).

**Every game file, unpacked (2026-11-25):** `..\..\FM3-files\` (beside `Godot\` and `FM3-ReGPU recomp\`; game data,
never commit it). `game\` is the game's `game:\` drive with Disc 1 and all 8 DLC packs mounted as the game mounts
them (194,424 files, 27.6 GB, every zip member CRC-checked); `manifest.csv` gives each file's source. **Read
`FM3-files\CATALOGUE.md` before looking for any game data:** what every file type is, what reads it, what links to
what (database columns, executable paths), and the traps:
- every `.tga` name means the `.xds`;
- the game's database is `gamedb.slt` + `Media\DB\patch\*`;
- DLC zips mount per `zipmount.xml`.

**Where we stopped (2026-11-23, second PC):** the live mirror (LIVE.md stage A) works: FM3 streams its camera and
cars over UDP (`FM3_LIVE=1`), `live.cmd` draws the same race in Godot, smooth after the fixes of that day (frozen
viewer frames 0.4%, speed jitter median 7.7% over a minute). Open question to the user: chase the remaining uneven
steps (jitter p95 24-41%) or move on (wheels, crowd, then stage B). LIVE.md "Next for stage A" has the list.

**Later the same night: cars, `PLAN-CARS.md`** (its "Progress" section is the current state). Cars come from their
own files (`tools/fm3_carbin.py`, LOD 0 bodies, `.xds` textures), window glass runs the game's shader formula, and
the in-car camera shows the car's cockpit model with working-looking gauges (CR-X matches the game's cluster). The
frame-ir repo now has a remote: GitHub `braaap-stututu/FM3-Godot`, branch `live-mirror` (pushing it is allowed);
FM3-ReGPU and ReGPU are still local only.

**2026-11-24 (second PC), see `PLAN-CARS.md` "Progress, 2026-11-24" and `LIVE.md`:** car materials from the game's
own table (`Media\Cars\ShaderSettings`), brake / reverse lights, wheels and brakes from the files, steering wheel
modes (F7), rpm and steering / brake input in the stream (FM3E); the viewer loads textures GPU-compressed (8 GB card)
and FM3 runs at 1280x720. Other tracks: all 17 parse completely (`tools/fm3_track_audit.py`), any track builds
without a capture (`tools/build_track.ps1 -Track <Name>`), and cars come from a car library named by the game
(FM3N, `tools/fm3_car_library.py`): the live mirror runs on a capture-free scene. Afternoon of 2026-11-24: library
cars match the captured ones (mirrored nodes + Color-to-vec4 linearisation, PLAN-CARS), capture-free tracks get the
game's sky textures and sun (TrackSettings `ShadowLightDirection`), and the live capture-free CrownJewel grid
measured 20.4 / 20.1 / 18.5 against the game by the afternoon.

**2026-11-25 (where we stopped): exposure and the car shaders.** The game's exposure runs in the viewer
(`fm3_exposure.gdshader`), the road shaders and windows follow the game's code, and the car shaders were disassembled
(`Media/Shaders/Cars/shaders_v11.fxobj`; LIVE.md "Car paint reflection"). Car paint now uses the game's exact
reflection term, with the per-vertex sky weight baked in the car vertices (`fm3_carbin.env_sh`, library TEXCOORD_1;
the library was rebuilt). Two viewer bugs behind the player's dark roof were fixed: no live cube on capture-free
tracks, and library cars without its textures. Motegi frame 23.4 -> 22.7; CrownJewel grid 21.1 / 20.1 / 19.5. Next:
our live cube matches the game's (its x8 exponent adjust), the paint terms match per term; per-track car light from SHDir / SHTop (LIVE.md "Car paint reflection").

**2026-11-25 afternoon: moving game systems into Godot** (LIVE.md "Engine sound in Godot", "The game's cameras in
Godot", "Telemetry from the car-physics object", "Physics in Godot: feasibility"):
- display toe (the game's DC_LUT) in the exposure pass; survey 12.7 (Catalunya) to 25.4 (NewYork), RoadAtlanta 33.4
  (sun haze); Tsukuba (Ribbon_01) 17.8 / 17.1 / 20.9, Motegi 15.1;
- engine sound from the game's files (`tools/fm3_engine_audio.py`, `fm3_engine_audio.gd`): FSB loops pitched and
  crossfaded by rpm, live from the stream's rpm and throttle;
- the game's cameras rebuilt in Godot without the game's camera (`FM3_GAME_CAM=chase_near|chase_far|hood|bumper|
  cockpit`), the chase spring from CameraSettings.ini, the deterministic CameraPhysics.xml layers read from the game's
  own file;
- telemetry FM3E v5 (FM3-ReGPU 838763d, local): throttle, brake, gear, clutch, speed, wheel speeds;
- physics: no usable code in the FM2 repository; FM3's data is all readable, its model is only in the recompiled
  code: options and a recommendation in LIVE.md;
- **track fog** (the viewer had none): TrackSettings `<Fog>`'s directional settings, applied by the track shaders as
  the game does (cars unfogged); RoadAtlanta 29.4 -> 21.5 live; a full survey with fog: LIVE.md "Track fog";
- all 451 FSB sound banks decode (the 23 FSB3 'basic header' banks too: `FM3-files\tools\fsb_extract.py`);
- telemetry checked against the game's own telemetry screen (d-pad UP in a race): FM3E v6 tyre temperatures, v7
  suspension positions (FM3-ReGPU f4cb614, local); `tools/fm3_car_physics.py` exports a car's drivetrain, and its
  engine torque / power equal the telemetry page's (145.4 / 151.4 / 150.8 N m); the engine sound's torque inputs use it.

**2026-11-25 evening (to midnight): pushed, arcanite24's ports, lamps, telemetry out.** The user allowed pushing the
FM3-ReGPU commits (pushed to origin/main, 580ecb6..f4cb614 and on). Their question, whether arcanite24's
`pinyon-shift` / `cobalt-shift` help with telemetry: cobalt-shift (FM3) has none; pinyon-shift (FH1) maps the same
car-physics object (engine +324 / redline +452 identical) and sends Forza Data Out packets; its clean-room sibling
`pinyon-shift-native` simulates FH1's cars from the game's own tables within 2% of the real game: the template for
physics in Godot (LIVE.md "arcanite24's Forza ports"). Found in our dumps: world position +2544, velocity +2560,
acceleration +2512; +2672 is not a clutch. **Forza Data Out** from the recomp (FM3-ReGPU `src/hooks/data_out.cpp`,
`FM3_DATA_OUT=1` or the launcher's "Telemetry out (SimHub)": FM7 Dash packets for SimHub / motion rigs, checked on an
AI race). User's list item "glass shininess" (LIVE.md "Next for stage A", all measured against the game): lamp lenses
on the game's glass formula with mirror reflectors / bulbs / black glass behind them (`fm3_reflector.gdshader`; Sebring
RSX tails 67.5 / 56.5 -> 40.4 / 29.9), the player's windows at full reflection and library cabins at 0.5 (the user:
the band under the rear window is hidden in the game by the glass's reflection); finally the player's windows reflect
the live cube as the game's do: rear windows against the game Sebring RSX 5.4, RoadAtlanta RSX 3.5 (was 20.6),
CrownJewel CR-X 5.7 (was 16.6), the RSX's roof / sunroof 58.8 -> 17.6. Paint sharpness: a 256 px / 4x MSAA live cube (the game's size)
changed nothing measurable; the roof's "half as bright" was the dimmed sunroof glass (roof paint now 98-102 against
112). Slip ratio / angle not found yet.
After midnight (the user: 90 more minutes on the known differences): reflection blur is not the cube's clipping
(floating-point faces, `FM3_LIVE_CUBE_HDR`, change nothing) and only partly its size; our reflected clouds have less
contrast than the game's (open, LIVE.md "Next for stage A"). Fixed: the black-glass reflection pass off (the RSX
rear window's bright top border 41.0 -> 11.3, the CR-X 14.6 -> 12.7) and no sun highlight on car glass (the white
dashes on the Eclipse's lamp covers, 34.3 -> 24.7). The viewer can render a car library model alone now
(`--look-from` makes a camera; `FM3_HIDE_PARTS`, `FM3_BG_COLOR` for part hunts).
FM3E v8 streams the car-frame acceleration; the rebuilt cameras' G layers use it (hood camera as good as with the
positions' G, gain 0.6 confirmed: the game's camera answers lateral G at 0.6).

**Night of 2026-11-24/25: the other tracks** (LIVE.md "Other tracks"). All 15 Free Play tracks
build and run live (`tools\live\live_track.ps1`); the car library has all 500 cars incl. Disc 2; track shaders are read
from the game's own `.fxobj` files (`tools/fm3_trackshader.py`) and many recipes written from that code; re-survey
16.8 (Catalunya) to 41.4 (LagunaSeca). Found and decoded the game's auto-exposure / tone curve / bloom (final pass:
desat(scene + bloom) / W with W from the track's tone curve by adapted luminance): the next step, as a full-screen
pass in the viewer. The road's sun specular is in, opt-in (`FM3_ROAD_SPEC=1`) until then. FM3-ReGPU has one more local
commit (FM3N names cars without a colour file).

**Evening of 2026-11-24 (21:00):** the live capture-free CrownJewel grid **19.8 / 18.3 / 17.9** (in-car
17.1 / 17.5 / 17.0), the captured Ladera live **19.8 / 18.8 / 17.7** (in-car 19.2 / 18.9 / 17.6). Done that evening (details in PLAN-CARS "Paint
research" and LIVE.md stage A item 5):
- car paint: the light summed in gamma space like the game, the reflection weighted by how far a surface faces up, the
  sun's diffuse as n.l^2 (fitted from debug normal / albedo renders), metallic's second highlight; per-car paint 16.8 ->
  14.9 offline;
- the player's custom paint: `tools/live_liveries.py` reads every car's livery texture from the running game through
  the debug server and the viewer lays it over the car's colour (the CR-X yellow, 35.0 -> 10.4 live);
- tail-light lenses cloudy (`fm3_lenscloud.gdshader`), the reflection pass at 0.01;
- glass: blended in gamma space (screen texture: ~10% viewer fps, 32 -> 29), the player's glass with the dim
  reflection of the game's per-frame cube, AI glass 0.25;
- **the frozen grid skipped the per-car update** (no drawn-camera frames there): has_live, brake lights, the in-car
  switch and wheel blur now run on both paths (`_update_live_cars`);
- track paint stripes x1.1; plastic2 matte; amber lens cloud desaturated;
- track textures from their own CAFF `_0x<id>.bin` (full size; the `.stx` copy is smaller) and `diff_spec_ovly`'s UV
  scale (the grandstand canopy: smooth fabric instead of blotches); the crowd shaded by TrackSettings' Crowds colour;
- `fm3_dynlit` (the game's formula for unlightmapped track surfaces, with static shadows from a second sun): better
  but 29 -> 23 fps, so opt-in (`FM3_DYNLIT=1`; `=2` the shader alone);
- found: the moving in-car view's cockpit drifts against the camera (not a timing gap, `--live-car-lead`).
Open: the AI cars' windows lack the game's sky blue (the Eclipse 26), the Eclipse's amber signal areas, the pit wall
(barr_*_nolm: face brighter and warmer in the game, cap darker), the distant scene brighter than the game's in the
darks (not the fog: TrackSettings' fog is light blue), the crowd's 3D figures near the camera, the sea's colour
(AmalfiGP), the other multi-texture shaders without a recipe (track_audit.md), Suzuka's tree walls (bush_diff_opac_2_2sd: UVs span
~0-1 over a whole wall, drawn as streaks; the game's tiling unknown without a capture). Keep the physical monitor on (a
virtual display alone gives Vulkan -13 on this PC).

## 1. What the project is

A system that runs as little of an old console game as possible and hands its rendering to a modern renderer through
a scene-level interface. Pilot: **Forza Motorsport 3** (Xbox 360) through the user's static recompilation with its
GPU emulator **ReGPU** (Vulkan fork). Motivation: FM3 on three 1440p screens tops out at ~130-146 fps in ReGPU because
the draw thread translates ~9,000 Xenos draws per frame; the same scene in Godot renders at ~250-290 fps (M0 / M1).

Two ways of getting the scene into Godot exist now:
1. **From a captured frame** (`.fir` files written by ReGPU's fir tap): every draw's geometry, transform, textures and
   shader constants. Used for the camera, the cars' placement and materials, and everything dynamic.
2. **From the game's own files** (`Media\Tracks\<track>\bin.zip`, `.pvs`, `.stx.bin`, `Media\Cars\*.carbin`): the whole
   track complex, its props, sky, lightmaps, and whole cars. This is the direction that scales (no capture needed for
   static content).

Current result: the whole **CrownJewel** complex (Ladera + Montserrat + Iberian circuit, one geometry set; the test
layout is Ladera short reverse = `Ribbon_04`) renders in Godot from the files, textured, with FM3's baked lighting,
window glass with the game's environment cube, and the grid cars rebuilt from their car files. Against the recomp's
own screenshot of the same grid frame the mean pixel difference is **20.3** (per channel, 0-255; it was 70 at the
start); much of the rest is the HUD. Fly through it with `fly-track.cmd`. Since 2026-11-23 it also follows the
running game live (camera and cars, `live.cmd`, LIVE.md): beside the game the same frame differs by 20.0 on the grid
and 21.9 six seconds into an AI-driven race.

## 2. Folder layout

The root was `G:\claude code projects\` on the first PC. On the second PC (from 2026-11-22) G: is taken by another
partition, so the root there is **`C:\claude code projects\handoff-2026-11-22\`** (holding `Godot\` and
`FM3-ReGPU recomp\` side by side). The scripts find each other relative to their own folders (section 4), so any root
works as long as the two folders stay side by side. The table uses the first PC's root.

| Path | What |
|---|---|
| `G:\claude code projects\Godot\` | Godot 4.7.2 (`Godot_v4.7.2-stable_win64.exe`, console exe, mono folder), `CLAUDE.md` |
| `...\Godot\frame-ir\` | **the project repo** (git, local only, no remote): docs, tools (Python), Godot viewer, profiles |
| `...\Godot\frame-ir\out\world\` | generated scene (git-ignored, game-derived): `grid.gltf`, `ladera.gltf` (+ `.bin`, `_tex`), `capmap\` |
| `...\Godot\work\fir\` | the frame captures: `grid-single-1f.fir` (+ `.png` = the game's screenshot of that frame), `grid-triple-*.fir` |
| `...\Godot\work\assets\` | game files extracted with `fm3unzip`: `crownjewel` (bin.zip of the track), `carbins` (510 cars), `wheels` (567), plus Amalfi/Catalunya |
| `...\Godot\work\scratch-scripts\` | throwaway analysis scripts from the sessions (not needed, kept for reference) |
| `G:\claude code projects\FM3-ReGPU recomp\` | the FM3 recomp (git, origin github.com/braaap-stututu/FM3-ReGPU); `build\rel\fm3.exe` |
| `...\FM3-ReGPU recomp\thirdparty\ReGPU\` | ReGPU submodule: **holds the fir tap** (see section 6) |
| `...\reference\rexglue recomp reference\hl360-forza3\game\disc1\Media` | the game's files (Disc 1) |
| `...\hl360-forza3\user\0000000000000000\4D53084D\00000002\*\Media\DLCZips` | Disc 2 / DLC car packs |
| `C:\Users\<you>\.claude\projects\G--claude-code-projects-Godot\memory\` | Claude's memory for this folder (a copy is in the zip: `claude-memory\`) |

## 3. Setting up the other PC

1. Unpack the zips to `G:\claude code projects\` (they contain `Godot\`, `FM3-ReGPU recomp\` and `claude-memory\`).
   Without a G: drive, see section 4.
2. **Python 3** (3.12+; here 3.15.2) with **numpy** (`pip install numpy`). Nothing else is needed (no PIL, no scipy: PNG
   reading/writing is done by hand in the tools).
3. Godot is in the zip (no install). FM3: `build\rel\fm3.exe` is prebuilt; `play.cmd` runs it with the Disc 1 files and
   the saves in `out\user`. Rebuilding FM3 needs its toolchain: `tools\get-toolchain.ps1` in the FM3 repo (portable
   clang-cl / ninja / cmake), see its README and CLAUDE.md.
4. Copy `claude-memory\*` into `C:\Users\<you>\.claude\projects\G--claude-code-projects-Godot\memory\` (the folder
   name follows the working directory `G:\claude code projects\Godot`; create it if missing).
   Second PC (2026-11-23), already set up: Python 3.12.10 + numpy 2.5.5 (user site), VS 2022 Build Tools (MSVC
   14.44, CMake 3.31.6, Ninja 1.12.1), Windows SDK 10.0.26100, LLVM 23.1.6, .NET 9.0.321, Git, gh, 7-Zip, RenderDoc
   1.47, Inno Setup 6 (per user), DXC in the FM3 repo's `thirdparty\dxc` (`tools\get-toolchain.ps1 -Parts dxc`), RGA
   2.15 in `<root>\tools\rga-2.15`; installed by the user: Vulkan SDK 1.4.363.1 with its optional parts
   (`VULKAN_SDK` machine-wide; CMake still prefers `thirdparty\dxc`), AMD Ryzen Master Monitoring SDK
   (`C:\Program Files\AMD\RyzenMasterMonitoringSDK`; nothing uses it yet), Radeon Developer Tool Suite
   2026-10-02-1872 (RGP, RMV, RRA, RGA, Developer Panel) in `<root>\tools\`, as on the first PC.
   **That PC's GPU is an RX 6650 XT (RDNA 2, gfx1032, driver 26.11.2), not the 7900 XTX**: fps and GPU times are not
   comparable with the first PC's numbers, and RGA runs need `-Asic gfx1032`.
5. Check: `powershell -ExecutionPolicy Bypass -File frame-ir\tools\rebuild_ladera.ps1 -Compare` should end with
   `compare: mean |diff| r 20.0 g 18.9 b 17.8` (2026-11-24). Then `frame-ir\fly-track.cmd`.

## 4. Paths (relative since 2026-11-22)

No script hard-codes the drive any more: each finds the FM3 repo as `FM3-ReGPU recomp` beside the `Godot` folder.
- `frame-ir\tools\rebuild_ladera.ps1`: `-Fm3` defaults to `<Godot folder>\..\FM3-ReGPU recomp`; everything else is
  relative to the Godot folder.
- `frame-ir\tools\fm3unzip\build.cmd`, `gamelogic\*.ps1`, `m0\results-2026-11-22\m0.ps1`: same rule.
- `frame-ir\fly.cmd`, `fly-track.cmd`: relative (`%~dp0`).
- FM3 repo scripts (`play.cmd`, `tools\fm3ctl.ps1`, `fm3_route.ps1`, `tour.ps1`, `tools\analysis\*`, ...) are relative
  to their own folder.
- Still absolute: FM3's CMake build folders (`build\rel\CMakeCache.txt` was configured on `G:`). Running the prebuilt
  `fm3.exe` is fine; **rebuilding FM3 elsewhere needs a fresh configure** of `build\rel` (see the FM3 repo's
  README/CLAUDE.md), and the FM3 docs' `G:/claude code projects/tools/...` (RGA, Radeon Developer Tools) were not
  copied to the second PC.

## 5. The pipeline, step by step (what `rebuild_ladera.ps1` runs)

1. **Capture** (only when a new frame is wanted; the current ones are in `work\fir`): run FM3 with the fir tap
   (`play.cmd`, ReGPU's debug server on port 7341), then `m0\results-2026-11-22\fircap.ps1 -Out <file>.fir -Frames 1
   -Mode single -Shot <file>.png` (see M1.md "How to capture"). The game must be at the grid of Ladera short reverse.
2. **`tools\fir_world.py <fir> --gltf out\world\grid.gltf --material-map <dir>`** with `FM3_ASSETS=<carbins>;<wheels>`:
   runs every captured vertex shader numerically and symbolically (`fir_vs.py`), recovers the camera (53.00 deg) and
   each draw's object-to-world matrix, runs the pixel shaders per vertex for texture coordinates and colours, applies
   the material rules (`profiles\fm3\materials.json` by pixel-shader hash, `car_materials.json` by carbin material
   name), and writes the glTF plus a material map (`materials.json`, `fetches.json`, PNGs).
3. **`tools\fm3_track_texmap.py`**: matches captured draws to track meshes by index list, fits their UVs, writes
   `track_materials.json`.
4. **`tools\fm3_track_export.py <bin.zip dir> out\world\ladera.gltf --camera-from --dynamic-from --carbins --texmap --pvs`**:
   the whole track from `.rmb.bin` model files (`fm3_track.py`: every subsection, material table, vertex layouts),
   textures from `.bix` / `.stx.bin` (`fm3_tex.py`), the `.pvs` (`fm3_pvs.py`) for texture links, props and lightmaps,
   shader-family recipes (`fm3_families.py`: terrain blends, road, paint, curbs, road edges, shoulder mix, windows),
   the sky dome, the layout's environment cube (`staticcarcubemap.xpr`), cars rebuilt from `.carbin` (`fm3_car.py`),
   and the capture's people/crowd/far cars.
5. **Viewer** `godot\viewer\world_view.gd` (`--gltf --out --size --lit [--fly] [--look-from x,y,z --look-at x,y,z]
   [--id] [--filmic] [--triple layout.json] [--bench N]`) with shaders `fm3_baked.gdshader` (lightmapped world),
   `fm3_baked_blend.gdshader` (grass decals), `fm3_blend.gdshader` (shader families), `fm3_glass.gdshader` (windows).
   `compare.gd` stacks two images and prints the mean difference.

Debug helpers: `fir_pick.py <fir> x,y` (draws under a pixel), `fir_disasm.py <fir> <shader hash> [--pixel]`,
`world_view.gd --id` (one flat colour per mesh, writes `<out>.ids.txt`), env `FIR_DUMP_CONSTS=seq,...`,
`fm3_shaders.py` (per track shader: which material slot each hardware slot reads, and its UV transform).

## 6. State of every repository (nothing is pushed)

- **frame-ir** = GitHub **[FM3-Godot](https://github.com/braaap-stututu/FM3-Godot)** (remote `origin`, branch `main`,
  public): the FM3 application, full history. Remote **`upstream`** =
  **[GodotRenderOffloadForRecomps](https://github.com/braaap-stututu/GodotRenderOffloadForRecomps)** (public): the general
  framework (specs, core, Godot side, ReGPU patches, `tools/fir_*`, the FM3 profile as an example), imported from here
  and merged back with `-s ours` so the histories are linked. Its local clone: `G:\claude code projects\GodotRenderOffloadForRecomps`
  (first PC only).
  **Workflow:** general changes (specs, core, capture tools, Godot side) are made in the upstream clone, committed and
  pushed there, then `git fetch upstream && git merge upstream/main` here; FM3-specific work (fm3_* tools, FM3 shaders,
  profiles/fm3 tuning, docs about FM3) is committed here and pushed to origin. Game data never goes into either.
  **Second PC (2026-11-23):** the zip copy had no remote; `origin` was added and GitHub's main + the plan branch
  `ccr-f9067cdb-8wxfaw` (PLAN-CARS.md, FM3-FORMATS.md) merged into the day's local work, pushed as branch
  **`live-mirror`**. That work mixes general pieces (`world_view.gd --live`, the live tools, `tools/live/`) and FM3 ones
  (car shaders, fm3_* tools); it has not been split into the upstream repo yet (no clone of it on this PC).
- **FM3-ReGPU recomp**: committed, not pushed: `main` 15+ ahead of `origin/main` (5e993eb on; 2026-11-23 added the
  relative paths `5c4fc3f`, the live stream `9bbdca0`, `c0e0891`, `e428295`, `de95bd4`, `16b833c`, and
  `FM3_INPUT_BACKGROUND` `2396d3e`; check `git status -sb`). Untracked `FM3 DLC\` and `Project Forza Plus 3\` (game
  data, never commit). On the second PC `build\rel` was rebuilt from scratch with the live stream (the first PC's
  build kept as `build\rel-g`).
- **ReGPU** (`thirdparty\ReGPU`): checked out detached at `604dd2b` (what FM3 main pins) **with the fir tap applied
  as uncommitted changes** (`src\gpu\gpu.cpp`, `renderer.cpp` modified; `fir_tap.cpp/.h`, `frame_ir.h` new). The tap
  is also committed on branch **`vulkan`** as `d828ed8` + `d540cb0`, **not pushed** (`origin/vulkan` is 2 behind).
  `build\rel\fm3.exe` contains the tap. Do not push without the user's go-ahead.

## 7. Issues met and how they were fixed (chronological, short; M1.md has the long form)

| Problem | Cause | Fix |
|---|---|---|
| Wireframe mirrored left-right | FM3's scene target reaches the screen rotated 180 deg, not y-flipped | `--flip-scene` rotates x and y |
| "Missing silver car" | the mirrored wireframe of the dark car | (same) |
| No shadows anywhere | the unlit sky dome cast a shadow over everything | sky never casts shadows |
| Hangar see-through | texture alpha is a specular mask, not coverage | alpha test by re-running the pixel shader with alpha 0 and 1 |
| Black plastic trim missing | draws with only runtime-environment textures were dropped | colour from the shader output |
| Wrong track (Amalfi, Catalunya) | shared props matched there too | whole-track match; Ladera = folder CrownJewel |
| Track hills black | `.pvs` atlas ids read as `.bix` ids | lightmap atlases are in `<track>.stx.bin` (CAFF); id-range rule |
| Grey/flat track parts | parser read only the first subsection of each section | sequential reader of every subsection |
| Props missing | placement frame unknown | world = F (R^T p + pos), F = diag(1,1,-1); layout = Ribbon_04 |
| Lightmaps too dark | sRGB decode of gamma-space lightmaps | FM3's formula in gamma space + Godot's linear tone mapper |
| Black infields, gravel-noise roads | multi-texture shaders rendered with slot 0 only | shader families (fm3_families.py) from the capture + disassembly |
| Grid-area seam / checker curbs | captured single textures kept in the captured area; curbs treated as road | families everywhere; curb family |
| Garden "islands" | lightmap tiled 20x (wrong UV pair) | mix family: mask + lightmap at byte 24 |
| Grass tufts flat, striped bush cards | UV0 at byte 12 for these layouts; Godot imports BLEND as alpha+prepass | per-layout UV offsets; `_blended()` in the viewer |
| Building glass flat grey | reflection not drawn | game's `staticcarcubemap.xpr` cube, fitted to the game's pixels |
| Cars: interior reflected on every car | reflection probe placed inside the CR-X | probe above the cars |
| Wiper grey, palette colours | sRGB texel stored as a linear glTF factor | convert to linear |
| Mazda white / Focus grey | carbin match named paint panels "black"/"plastic2" | paint shader wins over carbin names; paint fallback |
| Car pieces missing up close, badges | capture holds only what the frame drew | whole cars from `.carbin` (fm3_car.py), rigid fit to the capture |
| Car shadows invisible | shadow strength applied in linear space | 0.85 linear (= the game's 0.42 displayed) |
| (2026-11-23) FM3 and Godot fail at start: `vkGetPhysicalDeviceSurfaceCapabilitiesKHR` -13 | the DisplayPort monitor slept and dropped off (Windows: no monitor) | wake the monitor; not a code bug (a 70-line Vulkan test failed the same) |
| Live camera axes unknown | director view matrix vs glTF space | fitted on the frozen grid: F = diag(1,1,-1), axes unchanged, 0.000 m / 0.00 deg |
| Live cars and camera shook | the 360 Hz hand-off camera runs ahead of the drawn frame's cars | the drawn camera (render object r10+0x0, "FM3V"): offset jump 6 -> 0.06 cm |
| Live judder (33% frozen viewer frames) | viewer and game frame rates differ | timestamped frame buffer, interpolated 1.5 game frames late: 0.4-0.8% |
| Five far grid cars low-detail | their captured LOD draws are not in the carbin, so no fit | place every carbin car by the game's car matrix (`--car-matrices`, work\fir\grid-cars.json): exact to 0.1 mm |
| Far cars white | their paint draws were named after other carbin materials | the paint-shader material (has a metallic-roughness texture) among the car's own draws |
| Paint colours too light (Mazda near white) | the paint shader scales c118 by c119.x (0.8 solid, 0.6 metallic); and the export never recopied changed capture textures | `color_scale_const` [119,0]; recopy when the source is newer |
| Paint flat, glass clear | Godot clear coat; car glass alpha 0.65 | `fm3_carpaint.gdshader` (lit colour with sky/ground ambient + Fresnel cube reflection + sun highlight, FM3's constants c216/c189/c180, metallic by c191) and `fm3_carglass.gdshader` (dark body, opacity 0.95, grazing reflections), fitted with `tools/car_regions.py`: paint median luminance off 14.2 -> 2.2, glass medians ~50 -> around the game's |

## 8. Open items (next steps, roughly by value)

**Running live (2026-11-23): stage A, the live mirror, works**: FM3 streams its drawn camera and every car
(`FM3_LIVE`), `frame-ir\live.cmd` follows them in Godot with interpolation. Everything about it (how to run, the
stream, the car matrix, the checks, smoothness, test scripts in `tools\live\`, what comes next) is in **`LIVE.md`**.
The items below (the offline scene) still apply.

1. Cars (2026-11-23 the user asked to "fix the cars completely"; done: all eight from their carbin, paint and glass
   shaders, live wheel matrices; then the same day: wheel motion blur, shadows, live reflections, see below). Left: a
   faint stripe on the Eclipse's doors (normals?), the C4's highlights too strong, far cars' glass reflecting the
   player car's cube (one cube for all cars; the game has one per car?), cars not reflected in each other (layer 2 is
   left out of the cube). Not cars: the race's traffic cones (placed by the race, not in the .pvs) are missing, and the
   game's full-screen motion blur at speed.
   - Shadows fell backwards: fir_world.py converted the sun with the capture's x mirror; the sun constants are in the
     game's world (= the paint shader's c136), mapped by F = diag(1,1,-1) like the car matrices. Fixed in the export.
   - Wheel motion blur: the captured `blur_*` wheel meshes are hidden at rest and fade in between 4 and 14 m/s (the car's
     speed from its streamed positions), the sharp ones fade out (GeometryInstance3D.transparency). A frozen game reads
     as speed 0: check it with `tools\live\live_compare.ps1 -NoFreeze`.
   - Live reflections: `--live-cube N` (default 128 px a face, 0 = the static cube): six cameras at the player car render
     viewports every frame (as the game renders its car cube every frame), looked up by the car shaders
     (`fm3_livecube.gdshaderinc`); car meshes on render layer 2, which the cube leaves out. Paint per-pixel diff 18.0 ->
     16.0 on the grid, live race at 12 s 28.2 -> 24.7; glass reflection refitted to 3.5.
2. (done 2026-11-23: car paint reflections, see item 1.)
3. Road-edge and shoulder-grass recipes are inferred (no captured example); the lake has no animated normals;
   chain-link fences' UVs; props only for Ribbon_04 (other layouts: pick another `.pvs`).
4. Tail-light lens brightness per car; the CR-X headlights/trunk are fitted from the file (movable parts).
5. Bigger plan (ARCHITECTURE.md): stream the scene from ReGPU live (Frame IR) instead of offline glTF, LibGodot
   embedding, triple screen in the core, then other tracks/games.

## 9. How we work (the user's preferences)

- Commit locally after finished steps; push FM3-Godot / GodotRenderOffloadForRecomps when a step is done and the user
  wants it shared (they set these repos up on 2026-11-22); FM3-ReGPU and ReGPU only when the user asks.
- Never commit game data; exports stay in git-ignored `out\`.
- Check that `fm3.exe` is not running before booting or building FM3.
- frame-ir files use LF line endings; the FM3 repo uses autocrlf.
- The user often follows over Remote Control: finish turns with a short report and one clear question.
- Iterate visually: render, compare against the game's screenshot (`compare.gd`), measure regions, then fix.
