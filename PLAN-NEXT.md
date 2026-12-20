# PLAN-NEXT: the continuation plan (written 2026-11-26 night)

The user's list of 2026-11-26 ~22:50 (to do until 01:30, then a plan for the rest), in their order, with what was done
that night and what is left. Each item says where to start, the files involved and how to measure it. LIVE.md has the
details of everything done; HANDOFF.md the overall state. Updated 2026-11-27 ~01:05 (the in-car fixes: 4).

**Suggested order (by value against the game and how far each is):** (a) done 2026-11-27: the HUD's race values; (b) the crowd's animations (2: the decoder is located);
(c) the driver's hands (3: dump the Granny files through the recomp); (d) done 2026-11-27: RoadAtlanta's exposure;
(e) done: lamps / lenses on the live cube; (f) slip telemetry (8); (g) the menus (6, 7). Ask the user which first.

## 2026-12-20 evening: the camera and the hitches (LIVE.md "The camera and the hitches")

The driving cameras are Godot's own now (F3: the game's); the car jumps, the corner drift and most hitches fixed, measured hidden at
360 fps. Open: a check on the real screen (the user's eyes; no vsync switching during it), the 13-30 ms view switch, a damaged car's
merge again (3-4 ms), the game's shake as an option (some may want it in the cockpit), look-round with the stick on Godot's camera
(cuts kept as cuts; not tested by hand).

## Start here (2026-12-18): what is left of the user's queue of 2026-12-18

1. **Menus** (MENUS.md): the user wants both kinds and will choose after testing. (a) The game's own menus by Godot:
   the environment select is done (`menus.cmd`); next the game-driven mode (the recomp streams which scenes are up,
   the events and the properties it sets, as the live mirror; the probe hook `FM3_ANARK_LOG` already sees them), then
   the other screens. (b) The "pure Godot" menus: not started (a Godot UI over the same data: frontend.json). Open in
   (a): the game's run-time theme tint (pink title / bars), disc 2 and DLC venues in the list.
2. **Digital dashes:** live on the cockpit; open: the picture ~10 dash px higher than the game's, the tach's yellow idle
   segments and rpm marker, other cars' dash layouts unchecked (one checked: ARX-02a).
3. **Needles:** NIS_510_70's fuel needle (no fit); cars with neither needles nor a dash: none known.
4. **Paint booth** (BOOTH.md): done 2026-12-18: vinyls in the race view, and the mouse editor the user asked for
   (click parts to paint, drag the sky to orbit, vinyls placed / dragged / sized with the mouse, undo, a palette).
   Left: hand drawing, image stickers, FM3's decals.
5. **FM4:** the cars (85 FM3 lacks): through EVO (the user's choice; IMPORT-INGAME.md "FM4's cars through ForzaStudio
   EVO"): the 599 GTO is ported, packaged, races in FM3 and builds for Godot; next the other ~80 (donor + material
   review each), then a live check in Godot. The three new venues race with all 8 cars
   (IMPORT-INGAME.md); ingame_check.py could take the line's height into its projection (Alps' bridge).
6. Older open items: Tokyo's tilted object (PGR3-IMPORT.md), slip telemetry, the items of "Start here (2026-12-12)".

## Start here (2026-12-12): the static world renderer (STATIC-WORLD.md), running until 2026-12-20

The user: "you can do the biggest rewrite stuff now ... 8 whole days", a separate renderer for the track: "go ahead". Done and on by
default; the log with every number is STATIC-WORLD.md. **Correction to the 12-08 / 12-10 notes below ("CPU-bound", "present is the
compositor"): the triple is bound by the GPU's span plus a wait between frames** (`FM3_RD_TIMES=1` prints both sides). Left:
1. The goal, 7680 x 1440 at 360 Hz = 2.78 ms a frame: hidden in-car 360-386 fps median with the monitor off, ~292 with it on (STATIC-WORLD.md,
   2026-12-13): not proven reached; real fullscreen decides.
2. Real screens: exclusive fullscreen again when the user offers them, briefly (2026-12-10: 107-130 fps where hidden gave ~270).
   **Single screen, real (2026-12-20, the user asked; 2560 x 1440 at 360 Hz, 7900 XTX, in-process, `out/live/fg_single_1220`):**
   Montserrat, 8 cars, cockpit view, AI driving, `FM3_VSYNC_TOGGLE=1`, the steady 5 s samples: **vsync 354-360 fps** (the screen's
   limit), **vsync off 490 / 495 / 518 / 541**; the main view 0.75-0.94 ms of GPU; the game steady at 60. Mailbox is not available on
   this display (Godot falls back to vsync). Open: the longest main-thread step in a second is still 6-9.5 ms (Godot's "process",
   a maximum), over the 2.78 ms of a 360 Hz refresh. The triple was not measured.
3. (Done 2026-12-15: pushed, test scenes deleted.) The GPU's split per pass: `FM3_GPU_PROFILE=1` (STATIC-WORLD.md's last section);
   the opaque pass (1.06 of 1.77 ms) is what is left to cut: the track 0.83-0.99 of it, bound by triangles and commands, not pixels;
   class-by-class drawing took 0.05 off; one counted draw a class instead of eight bins was built and measured too (0.791 ->
   0.782 ms: nothing, off), and the cut-outs' own depth first was slower: what is left needs the real screens (item 1).
5. (2026-12-16 day) The 360 Hz stream is the default (LIVE.md's last section). Left: (the post-race camera's ~9.5 cm "car shake" was the
   metric: a still camera, the car driving past; as steady as racing, LIVE.md 2026-12-17 night) the far-crowd item below (2026-12-18: the maples and the exhaust tip match now: New York's chase view at 33 s, the tip dark as the game's); FM2's lightmaps and shaders (FM2-IMPORT.md) if imports go on.
4. Pictures, what is left after 2026-12-16 (small; chase-view tests: freeze late, the game's exposure is still adapting at 33-45 s; the chrome and the kerbs were fixed on the 16th): New York's rear
   window (the game's car shadow map / cube) (2026-12-18: matches, chase view at 33 s: rear window 37 / 44 / 47 vs the game's 34 / 41 / 48; the live cube holds the buildings); the brake lamps' white-hot centres (2026-12-18, a test that brakes: `live_ab.ps1 -Cameras 3 -Gltf <abs>\crownjewel.gltf -Steps "go:5:trigger R 1.0,brake:1:trigger R 0;trigger L 1.0"`, the grid test with the debug pad, chase view at 31 km/h: the CR-X's lamps show no white centre in the game; lit, ours are 0.81-0.87 of its red at BRAKE_ENERGY 7, at 10 0.97 / 0.86 (left / right; two boots): left at 7, the RSX in New York fitted 7); damaged paint more mottled; Sunset's cabin 13-19 % too bright at one spot, CrownJewel's ~10 % (2026-12-18: measure cabins with `-GodotExe <abs>\Godot_libhost.exe`: the stock exe has no FM3Cabin and falls back to mode 3, whose RSX roof is 4 vs the game's 15; with our build RoadAtlanta's RSX roof 13.8 / 13.7, dash 73 / 73, left: centre vents 75 vs 102, left pillar 26.5 vs 33.3); Maple Valley's big maples a little thinner than the game's (2026-12-18, chase view at 40 s with our build: sky through the crowns 0.9 / 1.0 %, 30.5 / 31.4 %, 52.2 / 52.7 % game / ours: matches; the -5.4 % was in-car); a car's chrome in a tunnel; brake
   lights of the others in frozen pictures come from their slowing down; what the game leaves out of its mirrors (crowd, fences, parked cars) is
   in ours on purpose; CrownJewel's rock in the mirrors brighter than the game's (its mirror pass has simpler shaders).

## Before (2026-12-10): pick one, ask the user (state of 2026-12-09 evening)

**2026-12-09 (13:30-24:00, the user: "continue the optimization until midnight"; LIVE.md's last bullets):** kept, all on
by default and lossless against the game (paired paused pictures identical; Catalunya against a frozen game picture
26.8 / 25.4 / 24.6 new vs 26.8 / 25.5 / 24.6 old):
- FM3's own cull state and car-shadow receivers per track material, read from the grid capture
  (`tools/fir_trackstate.py`), written by the exporter (glTF doubleSided, extras fm3_cshadow), applied as shader copies
  (`_track_variant`); every scene rebuilt (build_all9 / build_all10 + pvs_all).
- The fm3_blend recipes compiled one per mode (`FM3_MODE_CONST`), the crowd's cheer loop stops early, the exposure view
  at most 20 times a second, a library car's race-start set-up spread over frames (100-260 ms stalls -> 2-9 ms of
  script a frame).
- Together (`FM3_TODAY2_TOGGLE`, same boot): triple +6.4 %, single +4.3 % median; the triple GPU frame 2.95 -> 2.64 ms
  (car shadows alone). Plain races, in-car: single 394 fps median (12-08: 383), triple 246 (226).
- The exporter reverses mirrored instances' winding (culling drew them inside out; eight tracks rebuilt).
- **The biggest one (evening): the track split into 1024 m spatial cells** (exporter, default now; every track
  rebuilt). Before, each material's group spanned the whole lap, so every view drew nearly all of a track's triangles
  (Nordschleife ~37 M primitives a triple frame). Live in-car medians: Nordschleife triple 133 -> 234 fps, CrownJewel
  triple 246 -> 306, single 394 -> 445 (Nordschleife single 294 -> 369); the game's PVS now hides whole cells. Pictures unchanged (offline 0.1).
- Race start: library cars set up over several frames (no 100-260 ms stalls; a settle frame between cars).
- New options (the user's call, off): `cube_step` (F9, the reflection cube redrawn every 5 m: +8 % in-car racing on one
  screen, the reflection moves in steps), next to mirror_hz (F5) and hud_hz (F6).
- Tried, no gain: two shadow cascades, the cube without decals / cut-outs, the full track merge on the screens.

Where the frame goes now: single in-car (Tracy) 2.68 ms = viewports 0.85 (the view, ~1 cube face, mirror, exposure),
frame end 0.92 (present 0.44, render-graph recording 0.41), script 0.66, scene update 0.13. Triple GPU (offline per
group): fm3_blend +15 % when hidden, cut-outs +9 %, the crowd +8 %, fm3_baked +7 %.

Candidates:
1. (Decided 2026-12-09 night: cube_step, mirror_hz and hud_hz all stay off by default; the user's options only.)
2. **Baked reflection probes** (research item 3) only if cube_step's steps show: the same ~+8 %, no steps, but a bake
   step and parallax to check against the recomp.
3. **TRACK-MERGE.md step 2** (phases 2-5) for the draw count, now on top of the cells (draws per view went up with
   them on big tracks: Nordschleife triple ~5,100); the full merge on screens measured +1.6 % before the cells.
   (The game's own per-instance LODs: built and measured 2026-12-09 night, -3.7 % / -4 % on Sebring triple because draws
   rise; off by default, `FM3_EXPORT_LOD=1`. Retry them on top of a merged / GPU-driven track renderer. The off-screen
   census the same night: 32-49 % of the screens' triangles off-screen, but triangles do not bound the frame.)
4. (Measured offline 12-09: a crowd LOD would give at most +1.4 %, the depth prepass costs 7.5 %: neither.)
5. (Done 12-09 evening: the cube's merge moved to a worker, no start stall left but the tests' own screenshots.)
   Le Mans: the player's paint shows a white hood highlight the game's has not.
6. **Next (2026-12-09 night, the user's pick after the LODs): the user runs Eyefinity** (one wide desktop), so the triple view can be one fullscreen
   surface: test exclusive fullscreen / independent flip at triple against today's windowed present (dwm measured
   13-15 % of the triple frame). Lossless if it works. Also still open: the RGP capture of 12-08 (which device).

Test notes: run scripts put `%LOCALAPPDATA%\Python\bin` first on PATH (the hidden desktop finds the WindowsApps
`python` otherwise); `Shader.code` read back after setting it can be stale in the running viewer (toggles keep their
own state); `--check-only` (headless) catches GDScript parse errors before a boot; the same-boot toggle periods with a
shader swap carry a 60-80 ms compile frame each (not a real hitch). Scratch tools of the day (abstat, gpuprof,
hide_gp, tracy_sum) are described in LIVE.md.

## Start here (2026-12-08 evening): where performance stands, what is left (ask the user)

Measured with the in-car view forced (`stageb_exit.ps1 -InCar` now presses until the viewer says in-car; the fps log
splits in-car / chase), PGO DLL, CrownJewel 2560 x 1440 4x MSAA: **single cockpit ~383 fps median** (chase ~430-460;
Catalunya in-car 339), **triple cockpit 226** (GPU-bound). Tracy in-car: 2.88 ms a frame = script 0.66, Godot's
rendering ~2.2 (draw-list recording ~0.73, culling 0.24, present 0.42, scene update 0.12). The stall frames left are
a car's damage load at its first contact (~30 ms, one a frame) and the library cars' attach at the race start
(~80-130 ms each); the 0.5-2.4 s ones in test races are the tests' own screenshots. Options for the user:
1. The in-car mirror at 60 Hz (`FM3_MIRROR_HZ=60`, as the game draws it; measured in-car 2026-12-08 20:15: 433 vs 391
   fps median, +10.7 %, -450 draws): a look change
   (its view steps at 60 Hz), so the user's call.
2. The rest of the script in C++ (`update_cars` 0.25, `feed` 0.06, `sample` 0.06 ms): a few % each.
3. The draw count (fps follows it: the main view 300-2,200 draws, the reflection cube ~500-840): the GPU-driven /
   merged track renderer is the big lever. **The user chose it (2026-12-08 evening; several days of running later this
   week): the plan is TRACK-MERGE.md "Step 2", started with phase 1 (the census).**
4. After any change: grep the race log for repeated `ERROR` lines (an engine error a frame costs ~0.1 ms and hides
   from the section timers; 17 a frame cost the in-car view 38 % for a day).
5. **Research to pick ideas from (2026-12-09, side session):** `research/OPTIMIZATION-RESEARCH-2026-12-09.md`. It covers 9
   videos, the DOOM frame studies and 5 paper searches, with a ranked list of 12 experiments at its top. Nothing in it
   is measured. Its premises use the 11-30 numbers (CPU-bound, ~4.7 µs a draw), so check each item against the state
   above (TRACK-MERGE step 2, triple view GPU-bound). Leads that fit now:
   - a material-ID parameter table so that parameters stop splitting merged draws;
   - baked reflection probes instead of the live cube;
   - exposure measured from the main frame;
   - the live clock and Hermite interpolation;
   - geometric specular AA on the paint;
   - the opt-in ray-traced car reflections (Godot 4.7's RenderingDevice API).

## Start here (2026-12-07): the CPU side of the live triple frame (the user: MSAA 4x stays)

(**Evening 2026-12-07, HANDOFF top / LIVE.md:** the race is GPU-bound after all (3D engine 92-96 %); kept: the game's
unused draws skipped, PVS out of the culling tree, AI bodies merged, faded wheel parts shadows-only, wheel skins
opt-in: +16 % median together within one boot. Left from the list below: PGO (a gamble), the rest of the script in
C++ (~0.6 ms now), culling. New lead: the transparent pass, ~1.07 ms of Godot's ~3.5 ms GPU frame.)
(Done 2026-12-07: Godot's window "not responding" in process, fixed in FM3's host loop; LIVE.md.)

The live triple race (CrownJewel, in process, stage B) runs ~240-250 fps and is CPU-bound (half resolution +9 %). Tracy
(tools: scratchpad build_tracy_only.cmd -> ..\godot_tracy.dll, stageb_exit.ps1 -TracyCapture, tracy-csvexport -e):
script 0.92 ms, scene renders 1.12 (culling 0.77), graph recording 0.52, submit / present 0.90. Leads, by size:
- **PGO build of Godot** (MSVC: compile /GL, link /LTCG /GENPROFILE, a training race + the offline bench with
  pgort140.dll beside the DLL, then /LTCG:PGOptimize); LTO alone gave nothing live (LIVE.md last bullet), so PGO is
  a gamble now.
- **Wheels as one skinned mesh per car** (each car 60-90 draws, 44 of them its 4 wheels x 11 parts; one skin with a bone
  per wheel and per brake: ~11 draws a car, in every screen, the cube and the shadows).
- **The rest of the per-frame script in C++** (FM3Live: live_step 0.45, update_cars 0.33).
- **Culling** (0.77 ms for 4.4 scene renders): fewer instances (PVS hides by layer mask: still culled).
- Whether the game's car cube shows other cars (a capture: then the cube could leave them out).
- MSAA 2x set from boot (not at runtime) live, if the user ever wants it.

## Start here (2026-12-06): the engine-level lever for triple 7680x1440 at 360 Hz (the user said yes, next session)

The script side is done (HUD 0.16 ms, car parts 0.13 ms, FM3Live C++). The live triple frame (174 fps, 5.8 ms; LIVE.md
last bullets, HANDOFF.md top) is now Godot's single-threaded renderer work: present 1.6 ms, draw-list recording 0.81,
culling 0.78, graph command recording 0.76, scene setup 0.66 for 5.1 scene renders (3 screens + 2 cube faces). Draw
count alone no longer moves fps (TRACK-MERGE.md: merge / occlusion / wheel shadows tested within one boot). Options to
weigh first, then build the best one:
- fewer scene renders a frame: the cube at fewer faces a frame (lossless only if its refresh stays at or above the
  game's), or one render for all three screens where the layout allows;
- cheaper scene renders: GPU-driven culling and indirect draws for the static track (shift-engine's approach:
  geometry resident in GPU arenas, compute frustum + Hi-Z culling, split-bindless textures), as a Godot module or a
  RenderingDevice path beside the normal renderer;
- the local Tracy zones (godot-4.7.2-src, empty in normal builds) measure each step; use same-boot toggles for A/Bs
  and check free commit memory before booting FM3 (~16 GB).

## Start here (2026-12-03, first PC G:)

**2026-12-04 evening:** the open picture list is done as far as the game shows (HANDOFF top, LIVE.md 2026-12-04 entries); left: RoadAtlanta's cabin leather (late night: three tries, none better; next the cabin vertex shader's constants, LIVE.md), the glow's size (done late night). New tools: captex.ps1 (any texture from the running game), sunlap.ps1 (a sun-facing AI lap), FM3_COCKPIT_ID=1 (cockpit part IDs), tests/hud_shot.gd.

**2026-12-05 ~01:10:** to measure live first (the game was busy): the bump facing term (`late.ps1`-style A/B: in-car Sebring / RoadAtlanta, FM3_BUMP_NL=0 vs on, FM3_PLAIN_NL=1), the tree fade (New York, FM3_TREEFADE_VIEW=0 vs on). Open: New York's street maple, the lens-flare sprites (a live texture read), Motegi's bloom.

**Done 2026-12-04 night (LIVE.md): layouts as overlays** (the plan below, as built: the hide list is the per-instance layout mask; lightmap swaps ride on it). Left: per-layout PreRaceCams / TrackSegCams (not used yet), (the draw-call cost: measured, none; LIVE.md). The plan as written: **layouts as overlays, not scenes.** Replaces "the other layouts' scenes" below
(`build_layouts.ps1` would re-export the whole track per layout: ~34 scenes, ~22 GB). The game keeps each track once
(`Media\Tracks\<Track>\bin`) and each layout as a small `Ribbon_NN` folder (Amalfi: 37-136 KB each; Ribbon_00 13 MB):
`CollObjs.xml` (cones / props), PreRaceCams / TrackSegCams, and on some a `.pvs`, `.col`, `.crowd`. Plan: keep one
scene per track (as now, 14 GB for all); the exporter writes a small per-layout overlay (its CollObjs props, crowd,
cameras, its PVS, the AI line from ailines.json); the viewer loads the base and applies the race's layout overlay,
switching on a layout change without a rebuild. Check first whether a layout's `.pvs` / `.col` hides parts of the base
(closed-off road): then the overlay also carries a hide list. **Layouts also change lightmaps** (2026-12-04, LIVE.md): each layout file places instances with their own lightmap (New York 00: 5A0, 01: 5A1, a separate bake): the overlay must carry the per-instance lightmap swaps (or a second lightmap page). The tour races layout 01 on New York, AmalfiGP and Le Mans; `out\world\newyork_01.gltf` is a stopgap scene until then. Disk now (2026-12-04): Godot 98 GB = out\cars 41 (the
car .bin meshes 37 GB, raw float32, ~70 MB a car: quantize / dedupe later, ~3-5x), out\world 14, out\live 11 (test
pictures, deletable), work 28 (extracted inputs 23.5).

**2026-12-03 evening (HANDOFF top, LIVE.md "2026-12-03"):** every Free Play environment now measured live (Laguna
Seca 14.9, Mugello 14.8, New York 20.6, Positano 23.0, Road America 16.4, Sunset Peninsula 16.3, Tsukuba 15.1, Motegi
61.9); fixed Positano's road and road decals' dark lightmaps. **Late (23:00-, LIVE.md "the sun"): the sun glow is
drawn** (SKY_SunFlare_* quad, measured from a capture: 2807 units out, additive, dimmed by its occlusion; the
sun_contribution sphere is only the game's occlusion probe: dropped, it was a grey ball); Motegi has no sun meshes, so
its 61.9 slot is not the glow. **12-04 night:** New York's glass buildings fixed (shadow map); the game's glow is rare
at grids (Sedona look-back: behind the stand); FM3_BLOOM as set up scores far worse (32.7 vs 20.2); New York's road
15% dark / yellow (open, next to look at). Suggested next, in order of payoff: (1) **The sun-facing frame**: a live boot / capture
with the sun in view (the grid cameras rarely see it: elevations 26-52 degrees; FM3_LOOK_BACK_AT looks back but not up)
to check the glow's size, the occlusion shrink vs our dimming and c2.z; then the bloom (FM3_BLOOM with FM3_HDR,
bloomCutoff / bloomScale per track; the HDR path works since 12-03 21:40) on such a frame, and Motegi's washed-out
slot (exposure / bloom); (2) where the game gets the
decals' one-texel light (the stx atlas's empty right column), instead of the full-light fallback; (3) MapleValley's
glare; (4) the cockpit sun per track.

**2026-12-02 (HANDOFF top, LIVE.md "2026-12-02"):** one-boot A/Bs now: `live_track.ps1 -Variants "a:,b:ENV=v"` (any
Free Play track; two boots' pictures do not compare) and `bg_run.ps1 -Env 'A=1'` (never `cmd /c set X=v&&` in -Cmd:
dropped). Done: see-through reflective glass (`diff_spec_opac_refl_3`), alpha-to-coverage on every cut-out but the
clampv mountain cards (Fujimi -2), clr_* plain colours (Fujimi's wires), cones on tracks without a cone model. One-boot
scores ~17:30: AmalfiGP 19.6, Fujimi 21.0, LeMans 13.0, Catalunya 10.2, MapleValley 26.6, GP 19.5, Nordschleife 15.5,
RoadAtlanta 18.3, Sebring 17.1, Silverstone 16.4, Suzuka 13.1 (r channel; boots move them ~±2). Evening: the sky's
own formula (the GP -3.6), Sebring's pit glass, the car glass x0.7, the road grain grey as the game's runtime copy
(CrownJewel grid 13.4 / 13.3 / 13.1). Scores ~21:00 (grain sweep): AmalfiGP 19.6, Fujimi 17.3, LeMans 13.9, Catalunya
10.0, MapleValley 21.3, GP 14.3, Nordschleife 15.5, RoadAtlanta 16.8, Sebring 17.7, Silverstone 14.7, Suzuka 12.7.
Then the decoded recipes' grain bias -0.5 (sharpness = the game's). **Final, 22:50:** CrownJewel grid 13.3 / 13.2 /
13.0, chase 13.8 / 13.6 / 13.2, in-car 10.4 / 10.1 / 9.8 (12-01: 13.8 / 14.2 / 10.5); AmalfiGP 18.6, Fujimi 16.0, LeMans
13.9, Catalunya 9.9, MapleValley 21.5, GP 16.0, Nordschleife 15.5, RoadAtlanta 16.4, Sebring 17.9, Silverstone 14.2,
Suzuka 13.6 (r; one boot each). Offline Ladera 16.3 / 18.2 / 20.0 (the sky formula vs the old screenshot; live better).
Open: MapleValley's glare (LIVE.md: the game's road grain is a runtime copy; its alpha, the specular mask, unknown;
the skid term is the bigger part), the GP's farther fences (the game shows no mesh there), Fujimi's traffic-light lamps
(`diff_glow_1` decoded, a recipe came out darker: LIVE.md).

State at the end of 2026-12-01 (HANDOFF top; LIVE.md "2026-12-01" has every measurement): **16x anisotropic
filtering is the default again** (the recomp draws so; the far road now as sharp as the game's), with it CrownJewel
live_compare (HUD off) **grid 13.8, chase 14.2, in-car 10.5** (13.4 / 13.7 / 10.4 without: the per-pixel score
punishes grain that never lines up; judge filtering by per-region sharpness); Ladera offline 16.9 / 15.2 / 14.9
(before 16x); the Nordschleife 14.2 (18.1 on 11-30); the GP 19.5 (its grass fixed), MapleValley 18.7, LeMans 11.5;
RoadAtlanta 15-16 (18.9 under 16x), Sebring 15.8, Fujimi 17.3, AmalfiGP 19.2, Catalunya 12.5, Silverstone 12.9,
Suzuka 14.3 (boots differ by grid slot). Late 12-01: cut-outs with alpha-to-coverage (fm3_baked_cut), rdedg recipes
with offsets, live.cmd at 2560 x 1440 (the game's size). Open visual items: the GP main stand's front 1.4-2x too dark
(banner, glass band, DUNLOP band; the refl gain is right: LIVE.md, an ID render next), MapleValley's glare ~3x, the sky's horizon band, the terrain normal map (64 px stand-in vs 512 DXN). Viewer
speed (CrownJewel AI race): chase ~100-106 fps, in-car ~91-97; in a stage B race ~270 fps.
Nothing in flight, the tree clean, all committed on frame-ir main; GitHub `live-mirror` has up to 2026-12-01, **12-02's commits not pushed**. Generated on this PC
and current: the car library, out\cars\live_liveries, out\cars\driver_fp\{acu_rsxtypes_02, hon_crxsi_91},
out\world\ailines.json, and **every track scene** (21, build_all6 + LeMans / Autopark again: shade maps, prop models
with textures and markers, the sea's shader, parked cars, decals, verges). Scripts and logs of every run:
`Godot\work\backup-2026-11-29\` (build_all6.ps1 = rebuild all).
How to work on this PC:
- Start every program through `tools\bg_run.ps1` (invisible desktop, idle / below-normal, 4 math threads); never
  Start-Process FM3, Godot or a console on the user's desktop, never open a new console (it lands in Windows
  Terminal on their desktop); start Godot's GUI exe there, not _console.exe.
- The user games meanwhile: keep builds narrow (`ninja -j 6`), a few workers for Python.
- Before booting: fm3.exe closed, the monitor awake. **Compile-check before committing or building**
  (`python -m py_compile`, `godot\viewer\shader_check.gd` through bg_run for shaders, `--check-only` for GDScript).
- Live checks per track: `tools\live\live_track.ps1 -Index <tour index> -Gltf <abs gltf> -FreezeAfter 20 -Name <tag>`
  (indices: tour.ps1 $TourEnvs: 0 Amalfi Coast, 3 Catalunya, 4 Fujimi, 7 Le Mans, 12 Nurburgring GP, 13 Nordschleife,
  14 Positano, 16 RoadAtlanta, 17 Sebring, 20 Silverstone, 22 Suzuka). In-car / cockpit A/Bs: `live_steer.ps1 -Variants
  "a:ENV=v,b:ENV=v"` (one boot), `-ManuSteps 20 -CarSteps 4` = the CR-X (Honda; tools\research\manuprobe.ps1 finds
  others). The grid slot changes per boot: for one look, render offline from the live camera the viewer logs
  (`--look-from O --look-at O - 20 Z`; offline renders have no cars and run darker than live).
- Stage B: `tools\live\stageb_exit.ps1` (into a race and back out, pictures at each step; `-RaceSeconds N -StageB 0/1`
  for the frame rates).

**Suggested next (ask the user which):**
0. **MapleValley's road glare** (the worst track, 26.6): our skid input (Blend_Value r x a ~0.5) adds ~1 of specular
   where the game's must be ~0.1 (LIVE.md "2026-12-02"); a per-pixel capture of the road draw (its t1 sample at the
   glare) would settle it. (The GP stand: done 12-02, the window band's glass recipe.)
1. **The user's call: the other layouts' scenes** (`tools\build_layouts.ps1`: ~34 scenes, ~22 GB beside the 14 GB
   now, ~45 min at idle; the viewer already picks `<track>_<NN>.gltf` for the race's layout). Not run: disk space.
2. The cockpit's sun: RoadAtlanta's in-car wants the sun x2 where CrownJewel's wants x1 (LIVE.md table); the
   per-pixel shade (`FM3_SHADE_PX=1`, opt-in) needs a boot with a shadow edge across the player's car to judge; what
   shades CrownJewel's cabin in the game that ours misses.
3. Props: Silverstone's corner boards (SilvBM1 / 2: no rule found for which co_marker<name>.bin), RoadAtlanta's 'a'
   markers' side (a guess), boxes / Catalunya's barriers (no models found). (Fujimi's crossing cones: done 12-02.)
4. Shaders still without a recipe (`python tools\research\norecipe2.py`): `chain_diff_spec_opac_2_2sd`,
   `terr_blnd_spec_3` / `shldr_blnd_spec_3` on Amalfi / NurburgringF1 (the recipe's parameter test), `rdedg_*`
   high / decal kinds (LeMans); Fujimi's road shader (`road_blnd_diff_spec_unlit_3`, the generic recipe); the
   zebra's contrast.
5. Renderer speed: the script's packet loop (~0.7 ms for ~140 packets a frame), texture arrays (RENDERER-OPTIMIZATION).
6. The HUD fonts (`Media\UI\Fonts.zip` *_vector_aa.dt: an undocumented vector format).

**Evening of 2026-11-30 (HANDOFF top):** the viewer 74 -> 101 fps in the chase view, 62 -> 91 in-car (depth prepass
off, the car parts' state set on change; RENDERER-OPTIMIZATION.md for what is left: texture arrays, the render
thread, the rest of the script). The RSX's arms follow the steering. Every track scene is built (disc 2 too).
Open, in the order I'd suggest (ask the user which first; CLAUDE.md "Next" also lists wheels, crowd, stage B):
1. Section 0's leftovers: ~~the warning-lamp panel~~ and ~~the draw-to-subset table~~ done 2026-11-30 (in-car
   12.2; LIVE.md "The cockpit draw table re-checked"); left: the fuel / temperature needles' white (the game's
   1074f157 specular term; lighting them from their transfer did not separate them: LIVE.md; the tach's idle angle
   fixed), the track lightmap on the cabin (fetch
   10, `trackLightmapSampler`, gates the cabin's sun in ps 09716012), the HUD fonts (CAFF .dt).
2. The driver's animations (section 3: Granny / Oodle1 via the recomp).
3. ~~The player's car red in Godot, yellow in the game~~ (done 2026-11-30: the liveries were never read on this PC;
   `tools\live\liveries.ps1`; grid 13.9, chase 14.8).
4. Stage B onward (LIVE.md "Stage B"), the menus (6, 7), telemetry (8).
5. ~~Sebring's road decals vanishing in-car~~ (fixed 2026-11-30: the cockpit glass's gamma_blend hid everything
   transparent behind it; Sebring in-car 22.4 -> 17.9, CrownJewel in-car 10.8).
6. The cockpit in the sun: the game's cabin is sunlit or shaded by where the car stands (RoadAtlanta's grid slots 7
   / 8: the start bridge's shade); ours always matches the shade (LIVE.md "The cockpit in the sun", 2026-11-30
   evening). Needs the game's per-position cabin light (fetch 10, the track lightmap) or a substitute; a global gain
   breaks CrownJewel (in-car 10.8 -> 21.2). Plan for the substitute: the exporter writes a top-down "shade map" per
   track (the lightmap brightness of the highest surface on a ~1 m grid, as the game projects its trackLightmap from
   above, vc11-13); the viewer samples it under the player car and scales the cockpit ambient between the shaded fit
   (prt_k 1, CrownJewel's grid) and the sunlit one (~2.5, RoadAtlanta's sunny slot), remapped by TrackSettings
   TrackLightMapParams DarkPoint / LightPoint (c207). Check on both RoadAtlanta slots (7th / 8th) and CrownJewel.
6b. The other cars' steering arms (only the RSX has its poses: armsteer_live.ps1 needs a Free Play car pick for
   others); the frame-step unevenness at ~100 fps uncapped (live_smooth step jitter p95 26-31% -> 41%; the exposure
   view's full render every 10th frame is a suspect).
6c. Tracks (live_track, 2026-11-30 evening; all scenes rebuilt with the palette / tree-card fixes): the road surface
   grainier and brighter than the game's on Fujimi and AmalfiGP (the `road` family's asphalt scale or detail mix:
   needs a capture of a road draw), the GP's grass a little brighter. Live: Nordschleife 18.8, GP 20.7, AmalfiGP
   19.4, Fujimi 25.1 (before the tree-card fix). **Done 2026-11-30 late** (LIVE.md "2026-11-30 late"): the
   Nordschleife's verges (shoulder blend), cones (CollObjs.xml + co_*.bin), the sea's colour, the road glare's gate,
   the palette props' colour (ModelData.x, B G R A). Left from it: CrownJewel's cone model, the cones' texture and the
   other prop types (brake markers, boxes, Catalunya's barriers), the sea's waves, the Nordschleife verge a bit dark,
   the Mini's roof fix not yet seen live.
7. Seen on 2026-11-30, small (LIVE.md has each): the first-person gloves on cars other than the CR-X (its pose for
   all: on the RSX they sit on the lower wheel where the game shows none); the pit canopy's fence (the same net seen
   steeper still vanishes); RoadAtlanta's sky / exposure in its one-shot compares; the 8 cars without a wheel zip;
   the _vclr tree shader's lightmap UV; the drawn view's camera class being 0 on frozen Free Play races (the viewer
   now falls back to the director's: worth a look on the FM3 side, live_camera.cpp FM3V +84).
Every track is built on this PC (2026-12-01 00:40).

## 0. The user's list of 2026-11-27 ~14:09 (work until midnight; LIVE.md "The user's notes of 2026-11-27 evening")

Status 2026-11-27 ~18:15: everything on the list has been worked on (HANDOFF top: the summary). Left from it: the
in-car driver's animations (Granny, Oodle1), the live cube's own shadow draws. Done since (LIVE.md): tyre smoke,
skid marks, dust, per-track smoke atlases, collision sparks, the crowd's cheers (~20:25). Open from those: grass /
dirt particles by surface (the wheel's surface byte is not the surfaceTypes.xml index: CrownJewel gravel = 45),
sparks while scraping without new damage, checking smoke / sparks against the game's own in the same moment.
Also ~21:00: the crowd lit by the game's formula (done); the cockpit's light decoded (LIVE.md "The cockpit's light").
The older items below are updated where done (2, 3).

**Where the evening ended (~22:45), the open list in order of what it would gain (in-car 16.5 is the weakest view):**
1. The in-car cabin: each cockpit subset is drawn by its own shader of the 618013738ec64643 family (headliner
   1074f157, plastic 4d69c593, ...; the colour-pass draws matched to our subsets by their first indices: LIVE.md);
   read each one's constants with a `REGPU_TRACE_VC=1` capture (the "(read)" marks give the packed ranks) and light
   our subsets per shader. Opt-in modes so far: `FM3_COCKPIT_PRT=1` (the transfer's ambient + n.l x Godot's shadow,
   16.2) and `=2` (the headliner shader for all, 17.4). Only the CR-X si's cockpit has the transfer data (rebuild the
   library: tools/fm3_car_library.py, 2.5 s a car, ~20 min for all). First settle the catch in LIVE.md "The cockpit's light" (~22:45):
   the headliner draw carries the gauge needle's MinDiffuse / UseDiffuseInsteadOfSH / GaugeEmissiveScale (stale
   registers, or our cockpit subset names off by one); the parameter names per register are now known
   (shaders_v11.fxobj containers 65 / 66 / 71 / 78). Lead (~22:50): the flat-colour shader with CockpitHeadlinerColor 0.24
   (container 79) draws the subset we name `leather` (low geometry): probably the game's shader for leather, not a
   naming error (LIVE.md has how to settle it). **Settled differently (~22:56):** in the game the 3870 list is the
   cluster surround and the 13260 list the roof + pillar, the reverse of our decode with the same buffer and lists:
   first job next time = find out why (LIVE.md "The cockpit's light", last paragraph: the position decodes agree;
   isolate draw #738 in the game and our 13260 list in the viewer).
2. The A-pillar (ours 2, the game 13: our headliner's dark texture there), the warning-lamp panel (game 4.3, ours 90.5:
   our gauge material glows), the driver's arms (`FM3_DRIVER=0` scores 15.6 against 16.4: the animation is missing).
3. Tyre smoke's threshold (at 26 degrees of slip the game's frame showed none yet: one sample, smokecmp.ps1),
   grass / dirt by surface (a grass dump on a track with grass verges), sparks while scraping.

**2026-11-28 afternoon (the user: "work on all of these"):** done: the roof liner / A-pillar drawn as the game's flat
headliner, the lit transfer light for the whole cockpit by default, the game's own first-person arms (in-car 16.4 ->
13.6; LIVE.md); the smoke threshold checked again (the game smokes too, a little later: kept). Looked at, not done:
- The warning-lamp panel: the game's interior texture alpha is a label-glow mask (0 on the panel and the dials):
  not the cause; lighting the gauges like the dash is far too bright (`FM3_GAUGE_LIT=1`): open.
- **Done later (16:00-16:40, "please go fix all of those"; LIVE.md):** grass / dirt / dust by surface (the byte is
  the surfaceTypes.xml index); sparks from every new damage table (scrapes too; exact = hook the game's spark spawn);
  the HUD lap total from the game's database (fm3_lapcounts.py); the HUD look fitted to the game's (panels and tach
  backing: with the HUD on, grid 14.3 -> 13.1, chase 15.0 -> 13.4). Then (16:40-17:10, "continue"): the HUD's faces,
  tach and map (HUD on: grid 12.8, chase 13.1); the arms' dump fixed (each draw had the next draw's index list) and
  the gloves' logo read from the game: in-car 13.6 -> 12.7. Still open: the lamp panel (its icons are
  `cockpit_reflector`; tint ps 09716012 alone and capture in the same boot), the track lightmap projected onto the
  cabin (fetch 10, `trackLightmapSampler`: not drawn by us), the cockpit draw-to-subset table (built with the same
  index-line off-by-one: re-check), the HUD fonts themselves (CAFF .dt, not decoded).
- The old lens chain (`fm3_lensrefl`, off by default) on the static cube: no visible effect, left; the game's idle
  choice per person: not in the files (random in its code), left as is.
- The first-person arms: placed on the grips (in-car 13.6); no glove texture / logo, the CR-X's pose for every car.

## 1. The cubemap (done for the paint; finish for the other shaders)

Done: the AI cars' paint reflects the per-frame (live) cube (`FM3_AI_LIVE=0` = the static cube). Found by drawing the
game's t7 as panoramas through the shader's own CubeOp lookup (`tools/research/gridterms.ps1` mode 22): on the grid
the AI's "static" slot holds a near-field dynamic cube, not the track's static car cube. Eclipse paint 13.1 -> 11.3.
Left (the AI dampener is done: the game's StaticEnvLightmapDampner 0.5 for AI paint, 13.28 -> 13.10):
- The rebuilt panorama looks vertically inverted against the GL-convention reading of our faces: check which cube the
  game binds there (a capture: t7's address against the player's t6 / the static cube's), and whether every AI car
  reflects the same cube (one shared per-frame cube from the player's position?) or its own.
- AI windows: done (the live cube, `FM3_AI_LIVE_GLASS=0` = before; their sky blue, 27.5 -> 19.3 on the windows).
  Lamps and lenses: done 2026-11-27 (the live cube: lamps 15.53 -> 10.87, lenses 18.93 -> 12.25). Left: `fm3_lensrefl`
  (the old lens chain, off by default) still reads the static cube.
- Where the static cube is really used (menus? other tracks' AI?): the orientation test (mode 22 + scratch
  `cubefit.py`-style per-face matching) once a frame is found that binds it.

## 2. Animated 3D crowd, pit crew, marshals, photographers

**Done 2026-11-27 evening:** the people are animated with the game's own baked animations (decoded from its crowd
buffer; LIVE.md "The crowd's animations") and drawn by crowd class (seated / standing / photographer / marshal / pit
worker; LIVE.md "The crowd's classes"); cheers when cars pass done ~20:25. Left: the game's idle choice per person, the crowd's
shading. The notes below are the research that led there.

**Done that night, static:** the crowd is drawn with the game's own 3D people (seated pose, real textures; LIVE.md
"The 3D crowd, static"; CrownJewel grid 14.36 -> 14.01). Left: the animations below, the crowd's shading (TrackSettings
Crowds dark / light), the far sprites, standing crowds, pit crew / marshals / photographers' placement.

Found: all in `Media\Spectators\` (FM3-files): `spectators.xml` (models, textures, sprite cells), 31 skinned models
`models\<Name>_{Sit,Stand}.skinbin` (Adam ... Stephanie, plus Marshall_Stand, Photographer_Stand, Pitworker_Stand),
29 animations `anims\{Sit,Stand}_{Cheer,Idle}_NN.anim.bin`, `sprites.xds` (the far crowd's sprites, already used),
`shadow.dds`.
- `.skinbin` (first look, Pitworker_Stand, 94,936 bytes, big-endian): a header of 7 (start, count) u16 pairs after two
  (1, 7) words (sub-meshes or LODs: 0x0fc6/0x08e2, 0x18a8/0x0540, 0x1de8/0x01d4, 0x1fbc/0x0102, 0x20be/0x0075,
  0x2133/0x0027), then 0x870 = 2160 vertices of 36 bytes: u32 1, position 3 x f32, normal 3 x f32, 4 bytes (packed UV?),
  4 bytes bone indices / weights (`06 00 ff 00` = bone 6 at 255). Then the index lists and presumably the skeleton.
- `.skinbin` decoded further the same night: big-endian; header words (1, 7) (1, 7) (1, 0xfc6), then 7 (start, count)
  u16 pairs = **7 LODs** over one index list (4038 / 2274 / 1344 / 468 / 258 / 117 / 39 indices, triangle lists; sum
  8538), at 0x50 the vertex count (2160) and at 0x54 the vertices, 36 bytes: u32 1, position 3 x f32 (model space, bind
  pose: a 1.84 m person, feet at y 0), normal 3 x f32, UV 2 x s16 (full range: scale to check against the texture),
  bone index 0, bone index 1 (0-16: **17 bones**), weight 0, weight 1 (u8, summing to 255). Then u32 1, u32 index count,
  the u16 indices, and two trailing words (vertex count, index count). **No skeleton in the model.**
- `.anim.bin`: CAFF, one `.data` section holding an `animation` record ('animation\0' '00.00.00.0036'): 17 bones (0x11),
  150 frames (0x96), duration 4.966 s (30 fps), compression **'QUAT_BITSTREAM'** (rotations as a packed bitstream),
  a float 1.0, offsets to per-bone data; at the end the bone names with each 4-byte word byte-swapped
  ('R_enoRgelppu_' -> '...Bone_R_UpperLeg...'). The bind pose (bone positions) must come from here too.
  **The game's decoder, found:** the string is at image offset 0xC1F380 of the recomp's decrypted image
  (`FM3-ReGPU recomp/out/fm3.bin`), followed by its codec table: 0x82AABED0 (sample at a time: f1 = time),
  0x82AABE78 and 0x82AABEB0 (setup / decode with r5 = 0 / 1). Their work is in `sub_82AAE048` (176 lines of the
  recompiled C++, `out/ppc-rexenon/ppc_recomp.144.cpp`), `sub_82AADFC8` (77), `sub_82AAD858` (287), `sub_82AADA30`
  (827, calls `sub_82AAD690` x6, `sub_825303A0`, `sub_82A06898`). Port those to Python (`tools/fm3_anim.py`), check by
  decoding Stand_Idle_01 and comparing a bone's rotation against a live dump (the debug server's `peek` on a
  spectator's bone palette), then export glTF animations.
**Found 2026-11-27 ~17:15 (the animation path):** at the CrownJewel grid the game's crowd is **static sprite cards**
(36 rect-list draws, vs 4c93e5152da49ff7, the 2048 x 1024 'crowds' sheet, one 1/32 x 1/8 cell per card; two captures
2 s apart with the world running differ only in the camera constants). The 3D people are a near LOD. The race load
samples every animation of the loaded crowd class through the codec sub_82AABED0 (21 calls of 17-track instances at
~12.6 s; the old log kept only 8 animations, so it missed them): on CrownJewel only the **standing** set (Stand_Idle_01..10
without 02, _Drunk, _Photo, Stand_Cheer_01..11 without 07; spectators.xml crowd classes Sitting / Standing / Drunk /
Photographer / Marshall / PitWorker, each with idle and cheer lists). The instance's own data is at +0x00 (A-range
physical mirror; +0x0C is shared); FM3-ReGPU `anim_dump.cpp` (FM3_ANIM_DUMP=1) now dumps each over its full length
(frames at record +34, durations 2.7-30.4 s) to out/run/anim_dump; copies in `Godot/work/crowd_anim` (game data, not
committed); matched to files by (duration, frames) at record +28 / +34. **The samples are per-bone rotations relative to
the bind pose** (quaternion, translation always 0, scale 1; t = 0 often identity): idles move 0-10 degrees (Stand_Idle_07
up to 41), cheers up to ~70, the photographer up to ~100 (corrected ~17:10: the codec's time is normalized 0..1, the first dumps sampled past 1 and
extrapolated; re-dumped: idles 0-5 degrees, cheers 10-22, the photographer's arms 73 / 93, each loops). **Left: the skeleton** (not in the .skinbin): parents from the
bone names (byte-swapped words at the anim file's end: spine, head, shoulders, upper / lower arm, hand, upper / lower
leg, foot, L / R) or from the models' shared bone weights, joint pivots from the vertices two bones share, and whether
the rotations are in model axes (check on Stand_Idle_Photo: the camera raised to the face). Done since: the hierarchy
from the names and pivots from shared weights (`tools/research/crowd_skeleton.py`: hips 0.93 m, knees 0.54, shoulders
~1.45, wrists 0.94 on Photographer_Stand); posing on CPU (`crowd_pose.py`) with rotations about those pivots in model
axes did not bring the camera to the face with either quaternion convention: the bones' bind frames are still unknown
(next: the skinned crowd draw's bone palette in a capture near a photographer, i.e. the game's final matrices). Then glTF skins +
animations in fm3_spectators.py and the standing people where the game uses them (where its 3D LOD shows them).
Steps: (1) `tools/fm3_skinbin.py`: vertices, indices, bones -> glTF with a Skeleton (check against a frame capture of
the crowd: the captured skinned draws' vertex shader has the bone palette); (2) the anim CAFF: tracks per bone
(rotation quaternions, maybe compressed), frame rate; (3) Godot: the crowd's people (`.crowd` cells, already placed
as captured / sprite silhouettes) as instanced skinned meshes; for thousands of people bake the animations into
vertex-animation textures and draw with MultiMesh; (4) where pit crew / marshals / photographers stand: probably
`CollObjs.xml` / the `.crowd` file's types per person (check a pit-lane frame).

## 3. The driver (first person) and its animations

**Done 2026-11-27 evening (static):** the arms and hands from Driver.skinbin on each car's wheel grips (carbin
anchors), the hands turning with the wheel (LIVE.md "The in-car driver"). Left: the arms' animations (below).

Found: `Media\Cars\Driver\`: `Driver.skinbin` (hands and arms, the same skinbin format as the crowd), `Driver.xds`,
and Granny 3D files (`.gr2`, magic 29de6cc0..., little-endian 32-bit, file format 7): `DriverLOD0.gr2` (2.1 MB: the
skeleton + mesh), `Hands.gr2`, `FlexFingers.gr2`, `Lateral.gr2` / `Longitudinal.gr2` (body sway), `SteerLock2Lock*`
(Large / Small, _B, _ROT: steering animations sampled by the wheel angle), `RotatingPaddleShift*`,
`ShiftStick*Console*` (gear changes), plus `driver.anim.bin` (CAFF). `Media\DriverHands\` too.
Checked that night: every driver .gr2 is Granny file format 7 with its sections compressed by **Oodle1** (compression
type 2; one 1.66 MB section stored plain in DriverLOD0 / Hands): open readers rarely do Oodle1. Easiest route: let the
recomp decompress them (the game's own Granny runtime does at load: hook its section decompressor / GrannyReadEntireFile
and dump the decompressed file), then read the plain GR2 with a documented layout (opengr2 / LSLib). Then: export
skeleton + animations to glTF; in the viewer drive them from the stream: steering (FM3E v2 steer x lock: pick the
SteerLock2Lock frame), gear changes (FM3E gear: paddle or stick by the car's type), lateral / longitudinal sway from
the car-frame acceleration (FM3E v8). Seat position: the cockpit model's driver anchor (find in `_cockpit.carbin`).

## 4. The biggest remaining differences (measured, 2026-11-26 / 27)

CrownJewel grid whole frame 13.92-14.12 (boots vary ~0.2), in-car (live_compare cam3) 19.3 / 18.8 / 17.0.
- In-car: our dash a little darker than the game's (`FM3_COCKPIT_GAIN` for tests: the cockpit shader's light was
  fitted with the old x1.5 in-car exposure, now 1.0), the driver's hands (3), the HUD.
- Done 2026-11-27: RoadAtlanta's exposure. No offset in the game: our W probe ignored the curve's black point
  (RoadAtlanta's alone is nonzero; `tools/research/wsolve.py` now), and the viewer measured L after its exposure pass,
  where the brights are clipped; it now measures the scene before it (a small view of the same world). RoadAtlanta's
  grid 22.9 -> 17.9; LIVE.md has the chain decoded tap by tap.
- The HUD (top corners, speedometer) in every game picture: ~31% of the grid's remaining difference; ours, in the
  game's layout, could be switched on in the comparisons once it shows the real race values (see 5).
- The crowd: static now (2); its animation, the game's dark / light crowd shading (x0.7 fitted), pose / second index.
- Paint reflections' contrast (the player's roof: our live cube's content softer than the game's).
- The distant pit buildings / flags / crowd (CrownJewel), kerb stripes' brightness.
- AI paint 13.3 / player 11.3 / parts ~13 on the CrownJewel grid; the cars' highlights on the SH-lit parts (spec 0).

## 5. HUD (v1 done, customizable)

`godot/viewer/fm3_hud.gd` + `hud_default.json`: tach with redline and gear, speed, throttle / brake bars, a track map
that builds itself from the player's path with a dot per car; each element's anchor / offset / scale / on-off, units
(kmh / mph) in `user://fm3_hud.json` (or `FM3_HUD_CONFIG=<path>`); H toggles; `FM3_HUD=0` off (the test scripts set it).
Done later that night: style "game" (the default) draws the game's own layout, measured from its picture (place
panel top left, laps + lap time top right, the round tach bottom right: 0-10 over 222 degrees clockwise from straight
down, red from the redline, gear, km/h; the map bottom left with a green arrow); style "simple" keeps the free-placed
elements. The HUD is ~31% of the CrownJewel grid's remaining difference, so with real race values it could also be
switched on in the comparisons.
**Done 2026-11-27:** race time, place, laps and last / best / lap times from the game (FM3E v9; LIVE.md "HUD race data"),
checked against the game's HUD to a few ms. Left: the race's lap total, a lap counter for a viewer started mid-race,
and switching the HUD on in the comparisons. Measured 2026-11-27 (CrownJewel, ours on against the game's own): grid
13.9 / chase 14.6 / in-car 17.9 against 14.0 / 14.5 / 17.6 with ours off: within boot noise, so our HUD neither closes
nor widens the gap yet. Seen side by side on the grid: the race time (fixed: held at 0 until the start, the physics
clock runs through the countdown), the lap total ("/-" against "/3"), no minimap on a fresh start (ours is drawn from the
cars' driven path; since 2026-11-27 a whole lap's path is kept in `user://fm3_map_<track>.json` and drawn from the
next start on; the game's own line data `.seg` / `.irt` / `.geo` would give it at once: not decoded), no opponent name tags (the game's red names over the cars ahead), and the tach's style (redrawn
2026-11-27 to the game's shapes: segmented band, fuel arc and pump, small dark centre, short needle; the fuel level
is not streamed: the arc is drawn full). **But the game draws it from its own textures** (found after the user asked,
2026-11-27): the race HUD is the UI scene `Media/UI/scenes/ui4/947_hud.{bgf,bsg,fbf}` (Anark: AnarkBGF), whose .fbf
names `I_Map/I_HUD/I_HUD_Tach_BKG` (the dial's body, 241 x 187), `I_HUD_Tach_RED` (the redline arc, 180 x 180),
`I_HUD_Tach_Needle`, `I_HUD_ICON_Fuel`, `I_HUD_Fuel_Level`, the panels `I_HUD_LapAndPlace_bkgd` /
`I_HUD_RaceTime_{top,mid,btm}_bkgd`, and more (`tools/fm3_hud_textures.py` exports all 81 to out/hud_tex; the needle
decodes with alpha 0: check its format). **Next for the HUD:** draw ours from these textures, the layout read from
947_hud (element names in the .bgf: GAUGE_ANALOG.RPM_ANALOG, FUEL_ANALOG, TEXT_GEAR_ANALOG, Elements.RPM and
MPH.Redline, I_HUD_MiniMap with CUSTREND_MINIMAP = the map is a custom render; the format is not decoded), until
then positions fitted on the game's shots. The fonts are named there too (helvetica63-extendedmedium,
helvetica67-condensedmedium: `Media/UI/Fonts/*.dt`). (The old route, for reference: the HUD's own code reads them; the tach's rpm getter is called
for the HUD from 0x821F2044 (`FM3-ReGPU recomp/src/hooks/live_camera.cpp` notes), so the HUD update function around
that return address also fetches position / lap / lap time: read it in `out/ppc-rexenon` and follow its other getters
to the race object, then stream them in FM3E. (Searching the image for the time format: `%02d.%03d` is at image offset
0x12E708, but image offsets do not map linearly to guest addresses: get the section map from the xex before turning
offsets into addresses.)
Also tried: `tools/research/carobjdump.ps1` (dumps a car object over a race): no car object holds the physics
object's address directly, so the first car was dumped (maybe not the player's): no clean timer or lap counter. The
physics object does hold a clock: **+2704 rises exactly 1 s per second** (18.8 -> 39.3 s over a run; copies per wheel
at +3472 + 1040 i): with the start-line crossing (or the race start) it gives lap times. The HUD function is
`sub_821F19A8` (1710 lines of the recompiled code, ~40 callees; `out/ppc-rexenon/ppc_recomp.1.cpp`).)
the game's own HUD look (its textures and fonts are in `Media\UI*` / the executable's Scaleform-like UI files: find
them, then draw the same gauges); a small in-viewer editor (drag elements, save the JSON).

## 6. Front end (menus' scenes: lighting and locations)

The menus' 3D scenes are tracks in the game's files: `Media\Tracks\UILivery`, `UIThumBig`, `UIThumbnail`, `UITrack`,
`UIWhite`, `UIupgrades` (each with TrackSettings lighting, a .pvs layout, models, a static car cube; the static cube
is read x8 there). `tools/build_track.ps1 -Track UIWhite` builds them like any track (fixed that night: small texture
tables in `fm3_pvs.py`, empty mesh groups in `fm3_track_export.py`). Rendered from (6, 2.2, 6) both come out flat dark
grey: the scenes are small (a floor, a backdrop line, the sky dome) and need the menus' exposure (their static cube is
read x8 there: the menus run at another light scale). Left: their exposure / light scale, place a library car where
the menu shows it
(the car's spot: the scene's camera / car transform from a capture of the menu), its turntable, and the menus'
cameras.

## 7. The game and its menus, integrated (kept separate)

**Started 2026-11-27 with stage B (LIVE.md "Stage B"):** option (a) below is built: ReGPU's frame feed brings the
game's frames into the viewer's window while the game is in its menus; the viewer draws the race. Next: the viewer
loads the track the game loads (from the game's file opens), the race's own menus over the viewer (the game's frame
keyed on its flat grey), then the menus' 3D scenes (6).
Before: Options: (a) the viewer shows the game's own frame (ReGPU's final picture) as a texture while the game is
in a menu, switching to its own rendering on the track (needs a frame-sharing path from ReGPU: a shared D3D12 / Vulkan
texture, or the existing screenshot path at lower rate); (b) rebuild the menus' 2D UI in Godot from the game's UI
files (large). (a) first: it keeps the game's menus exactly as they are.

## 8. Telemetry still missing

Tried that night (`tools/research/physdump.ps1`: the AI driving; `physdrive.ps1`: the debug pad's throttle, brake and
full steering lock, 2084 dumps of the 8 KB physics object; analysis like scratch `slipfind2.py`): the slip computed
from the +2792 car speed and the +4164 wheel speeds stays ~0 even at a full-throttle launch (traction control, or
+4164 is not the wheel's rotation speed), so it cannot identify the field. Candidates by behaviour (wheel block i at
+1040 i): **+4172 lateral** (0 driving straight, 1.7 -> 3.8 front-left and -1.5 -> -7.5 rear-right at full lock at
16 m/s: a slip angle in degrees or a lateral force, sign by side / axle), **+3444 longitudinal** (-0.24 at full
throttle, +0.40 braking hard), **+4176** (rises through braking 0.11 -> 0.49). Settle them with the game's telemetry
FRICTION page beside the same dumps (`telepage.ps1`-style shots while `physdrive.ps1`'s inputs run). The body matrix
was not found as three orthonormal rows between +2300 and +2800 (needed for the car's own slip angle).

Slip ratio / angle (FH1's per-wheel +496 / +520 in its 1024-byte blocks: look at FM3's 1040-byte blocks +496..+540),
friction %, camber, tyre pressure (+188 of the wheel block, cold 30 psi) and wear, clutch / handbrake (+3420 / +3424
candidates), race position and laps (for the HUD).

## 9. FM3's own physics / handling (later; noted 2026-12-04)

Not needed while the game runs the physics (stages A / B); worth it once Godot drives without the game, or for
telemetry. The user's idea: trace / reverse engineer / decompile FM3's physics and handling ourselves, as is already
being done for FM2 (the same family: much should carry over).

**Prior art: shift-engine** (github.com/arcanite24/shift-engine, docs arcanite24.github.io/shift-engine; GPL-3.0:
read for ideas, copy no code). A clean-room native engine for Forza Horizon 1 (Vulkan / Metal / DX12 / WebGPU), written
only from specs that a separate session derives from a horizon1-recomp (docs/SPEC_QUESTIONS.md: 232 questions, 59
open). Its physics (`libs/drive`, page site/pages/physics.md has the equations and constants): a 6-DOF body at 120 Hz
x 3 substeps of 360 Hz, raycast suspension, tyres blending a light- and a heavy-load friction curve with combined slip
s = hypot(slip / peak slip, angle / peak angle), the four wheel speeds solved together across the diffs (solve_4x4),
ABS / TCS / STM from the settings, aero with pitch-dependent downforce, voxel damage, rewind; AI speed / steering
planner from each car's physics; FM7 Dash / FH4 UDP telemetry out (section 8: a ready target format); the game's UI4
scenes and vector fonts (maybe related to FM3's `*_vector_aa.dt`, section 5 / item 6: not checked).
Every number comes from the disc: `libs/cars/physics.h` collects a car's rows by "<table>.<column>"
(Data_Car / CarBody / Engine / Drivetrain, List_TorqueCurve, List_TireCompound, the friction multi-curves, springs,
anti-roll bars, the fitted upgrade rows with their MassDiff / TorqueScale deltas), PhysicsSettings.ini for the global
tunables, SurfaceTypes.xml for grip / bumpiness; `libs/drive/from_physics.h` maps them to its parameters.

**FM3 has the same data** (an earlier schema): `FM3-files\game\Media\DB\gamedb.slt` is SQLite, 177 tables:
Data_Car 510, Data_CarBody 510, Data_Engine 525, Data_Drivetrain 510, List_TorqueCurve 2898, List_TireCompound 8,
List_TireFrictionCurve 32, List_TireFrictionMultiCurve, List_SpringDamperPhysics, List_AntiSwayPhysics,
List_AeroPhysics, List_DamageModDef 10, the List_Upgrade* tables (patches: DB\patch\40xx_merge.slt, DLC the same);
`Media\Physics\PhysicsSettings.ini` (StabilityManageSpeed 22, AirbornGravityScale 1.25, ...) and
`Media\Physics\surfaceTypes.xml` (106 surfaces: FrictionScale, LateralCoeff / LongCoeff, SurfaceNoise*).
Start, if we do it: read a car's rows the same way, then check a model against the live physics object (section 8's
physdump / physdrive dumps: the game is the oracle), and lean on the FM2 work for the code side.
Also usable as comparison material (the user, 2026-12-04): shift-engine's model run on the same car's rows (FH1's
schema is close to FM3's) gives a second set of numbers to compare our model and the game's dumps against.
