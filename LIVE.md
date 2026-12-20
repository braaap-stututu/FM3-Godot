# LIVE: running the game into Godot (ARCHITECTURE.md M5, the live loop)

Three stages, each usable on its own:

| Stage | What | State |
|---|---|---|
| **A, live mirror** | FM3 runs as normal through ReGPU and streams its camera and cars; Godot draws the same view from the scene built from the game files | **camera and cars done 2026-11-23** |
| B, takeover | ReGPU skips what Godot draws (track first, then cars) and draws the HUD and the rest into a layer Godot composites | not started |
| C, speed | measure against ReGPU's triple-screen frame (M6) | not started |

## Stage A: how to run it

1. Build the scene once: `tools\rebuild_ladera.ps1` (HANDOFF.md section 5) makes `out\world\ladera.gltf`.
2. Start FM3 with the stream on: from the FM3 repo, `$env:FM3_LIVE='1'; .\play.cmd` (or in a running game:
   `Fm3 "env FM3_LIVE 1"` after dot-sourcing `tools\fm3ctl.ps1`). The log says `live: camera stream to 127.0.0.1:7342`.
3. `frame-ir\live.cmd` (from the Godot folder: `& '.\frame-ir\live.cmd'`). Tab = the next camera director (the
   player view, the rear-view mirror), Esc quits. Creating `out\world\live.png.shot` saves the next frame to
   `out\world\live.png`. **F7** cycles the cockpit steering wheel (2026-11-24; start with `--steering-wheel
   game|input|off`):
   - `game` (default): as FM3 turns it. Steering input × the car's `SteeringWheelAngleOverride` turns (CR-X 0.206 =
     74°; its in-car pictures show ~73°); cars without one get 90°, a guess (the game's default is not measured).
   - `input`: 1:1 with a real racing wheel. Steering input × half the wheel's lock (`wheel_lock` in FM3's settings,
     streamed); with a pad, `--wheel-lock DEG` (default 900).
   - `off`: no steering wheel.
   The steering input comes in "FM3E" v2 (player 1's `lx` as the game reads it, from `ReadPad`).

**Start the viewer while the game is at the capture's grid** (the test grid event, before the start): Godot attaches
its car meshes to the streamed cars by where they are at that moment (below). Only the Ladera layout `Ribbon_04` has
its props.

## The stream

`FM3_LIVE=1 | <port> | <ipv4>:<port>` (default 127.0.0.1:7342; read twice a second, so it switches live). FM3's camera
hand-off `sub_821E9B50` (r3 = the presentation view, +4 its camera director) sends one UDP datagram per hand-off,
about 360 a second at the 360 fps cap: `src/hooks/live_camera.cpp` in the FM3 repo (96 bytes, layout at the top of
that file): the director's view matrix (+0xD0: world to camera, row vectors, left-handed), vertical field of view
(+0x110, radians) and active camera vtable. Nothing in the game changes; non-blocking send, nobody listening costs
nothing.

**Cars**: the main view's car loop calls `sub_828329C8` once per car per drawn frame (from 0x82837F0C, r4 = the car
object; the hook in `src/hooks/mirror.cpp` calls `LiveCarDrawn`). The car object keeps its body's world matrix at
**+0x10** (rows = the car's axes, row 3 = position; +0x50 the same, +0x90.. the wheels), found with
`FM3_LIVE_CAR_SCAN=1` (logs every world matrix in each car object and one level of the objects it points to). Each car
is one "FM3K" datagram per drawn frame (96 bytes; layout in `live_camera.cpp`), followed by its wheels ("FM3W");
the player's engine speed and redline come as "FM3E" (2026-11-24: car-physics object +324 / +452 rad/s; the
cockpit tach, PLAN-CARS.md phase 4). In Godot (`world_view.gd`
`_attach_cars`), half a second after the first car datagram every mesh smaller than 6 m that lies wholly inside a car's
box (1.5 m sideways, 2 m up/down, 3.2 m along, in the car's frame) is attached to that car with its offset
`A(0)^-1 * node`; each frame it is placed at `A(t) * offset` (A = the car matrix in glTF space; the z mirror cancels).
This needs no per-model knowledge: carbin cars, captured far cars and the shadow blobs all move the same way.

**Game world to glTF** (fitted on the frozen grid with `tools\live_listen.py --compare out\world\grid.gltf`): FM3's
world with z mirrored, F = diag(1, 1, -1), the same F `fm3_track_export.py` places the track with, and the
director's camera axes as they are (the 180 deg screen turn `fir_world.py` undoes lives in the projection, not in the
view matrix). Result: 0.000 m and 0.00 deg from the captured camera, field of view 53.00 deg on both.
`world_view.gd --live-axes sx,sy,sz,sr,su` overrides the signs (default 1,1,-1,1,1).

## Checks (2026-11-23, second PC: RX 6650 XT)

Frozen grid (`FM3_GRID_TEST=1`), Godot `--live` beside the game, the game's own screenshot against Godot's picture
(`compare.gd`, mean |diff| per channel, 0-255; the offline grid render is 20.3):

| Game camera | Godot camera | mean diff | Note |
|---|---|---|---|
| grid (chase) | 104.29, -0.51, 217.17, fov 53 | 20.0 / 19.1 / 17.9 | as the offline render |
| RB once | 104.30, -0.29, 216.82, fov 53 | 20.8 / 19.9 / 18.7 | |
| RB twice (in-car) | 103.92, -1.75, 222.21, fov 45 | 37.6 / 38.6 / 37.5 (2026-11-24: 20.6 / 19.8 / 18.9, see below) | geometry lines up exactly; the rest is the HUD, the CR-X's gauges and the driver's hands (not in the carbin parts used), the mirror's picture and darker cabin light |

Cars, an AI-driven race (`FM3_GRID_TEST=1` + `FM3_AI_PLAYER=1`: the race AI drives the player's car too), frozen
with `Fm3 "env FM3_FREEZE_TIME 1"` for each pair of pictures. All 8 cars attached (49-87 meshes each):

| Moment | mean diff | Note |
|---|---|---|
| grid | 20.0 / 19.1 / 17.9 | |
| 6 s into the race (71 km/h) | 21.9 / 22.0 / 21.8 | every car where the game has it, the camera following the moving CR-X |
| 15 s, first corner | 35.4 / 33.2 / 31.8 | cars match; the rest is the grandstand crowd (captured as dark static silhouettes), the HUD, a flag and a curb edge line |

Pictures: `tools\live\live_compare.ps1` (game shot via `Save-Fm3Shot`, Godot via the `.shot` trigger): the camera
table is `-Cameras 2`, the car table `-AiPlayer -Steps 'race6:6,race15:9'`.

**Since 2026-11-24 the game renders at 1280x720** like the viewer (`out\user\settings.ini resolution=1280x720`, the
user's 2560x1440 kept as `settings.ini.bak-2560x1440`): the game's shots are native 720p without MSAA instead of 1440p
scaled down, so the baseline moved: grid 20.7-20.8, chase (RB once) 21.4. Video memory on the 8 GB RX 6650 XT: FM3
~3.7 GB at 720p, the desktop compositor ~1.6-1.8 GB (+ Firefox ~0.65 GB if open); the viewer loads its textures
GPU-compressed (BC1/BC3, `world_view.gd _bind_textures`; uncompressed they were 2.8 GB and the viewer died loading,
Vulkan -2) and peaks at ~2.8 GB. **Monitor off:** with only a virtual display (Sunshine VDD / SudoMaker) both FM3 and
Godot fail at start with Vulkan -13 (surface lost) on this PC (2026-11-24): keep the physical monitor on (or set the
virtual display's render GPU; untested).

## The camera and the hitches (2026-12-20: "find the hitches, framespikes and why the camera wasn't particularly smooth")

Measured with every frame and game step recorded: `FM3_FRAME_LOG=<csv>` (with `FM3_FPS_LOG=1`; `_S`, `_AT`), races without
screenshots (`tools/live/stageb_race.ps1`, `-Cycle` = a new view every 7 s), read by `tools/frame_log.py`, `camera_views.py`
(against the game's camera, per view), `camera_replay.py` (the recorded steps through other smoothing). Montserrat, 8 cars, 1440p capped
at 360 fps, hidden; the real screen below.

**The camera was the game's**, and three things made it uneven:
1. The game's cockpit camera shakes by itself: up to ~4 px from one 360 Hz step to the next (p99.9), seen at 360 fps as jitter.
2. The car sent jumped: FM3 (`live_camera.cpp` PhysPose) learnt the drawn body's offset from the physics position as a running
   median that flipped by half or a whole step: up to 129 mm and back, 106 times in 45 s. Learnt standing on the grid now and kept (every
   car's equals the moving value to 0.1 mm): 3 left, one of them a contact. Matching the body to a step by its exact rotation does NOT work
   (it never equals one).
3. Cars and wheels were blended as moves since the attach pose, so turned about the world's origin: 8 mm (p95), 14 mm off the line in
   corners; and the physics rotation slowly stops being an exact one (5 cm after 45 s there). `move_at` (fm3_live.cpp, `_move_at`):
   about the body's own centre. The engine DLL rebuilt (the one before: `godot.windows.template_release.x86_64.pre-pivot.dll`;
   `build.cmd` installs it only with the argument `dll`).

**Now the driving cameras are Godot's** (the user: "i'd recommend making the camera pure godot"; `_own_cam`): cockpit, hood, bumper, chase
near / far ride on the car as shown; the game gives only the mount (where the camera sits on the car, looking round, FOV), smoothed (cockpit
0.8 Hz, hood / bumper 4, chase 8; quick moves pass, cuts stay cuts) and carried on between steps. Replays, fly-over, menus: the game's
camera. **F3** or `FM3_OWN_CAM=0`: the game's everywhere. The player's car comes from the game (`FM3B` v4): the nearest to the camera,
used before, was a rival alongside in the chase views (also for the live cube and the engine sound).

| p95 (p99) | before | after |
|---|---|---|
| picture's pitch unevenness, cockpit, px a frame | 0.08 (0.78) | 0.02-0.04 (0.05-0.14) |
| the car's unevenness in the steps, mm | 0.5 (61) | 0.5 (0.6) |
| the car in the chase picture, mm a frame | 2.1 (2.8-2.9; the game's camera, replayed) | 0.3 (0.4) |
| placement against the game's camera, mean, all views | | under 2 mm |
| slow frames (> 1.6 x median) a second / worst frame | 6.3 / 45 ms | 0.5 / 14 ms (before the tyre effects' fix) |

The prediction past the newest step: the last two steps stay (8 steps: turn error 0.81 px against 0.29).

**Hitches:** every 120 frames `_sun_layers` searched the whole scene for cameras (twice); the PVS shown and hidden whole at each new cell
(only the difference now); damage data, its lattice, sparks and the tyres' smoke / dust made at the first contact or slide (now before the start,
`_damage_ahead`, `FM3_DMG_AHEAD=0` off); the body merge's scan every 600 frames. Left: a view switch 13-30 ms once; a damaged car's parts
merged again 3-4 ms; parts coming off 9 ms. The race's first 25 s (`FM3_FRAME_LOG_AT=0`): worst frame 9 ms (the 30-45 ms
stalls of the first contacts are gone). A backup or compression on the same disk: freezes up to 0.9 s, also outside our code.

**On the real screen** (`out/live/real_1220`, CrownJewel, 2560x1440 uncapped, every view, 55 s recorded): median 1.73 ms (576 fps), p99
2.8, p99.9 4.1, worst 11.3 ms (once, a damaged car: `cars_shade` 5.2 + merge); over 10 ms: 1. The repeating 4 ms ones are a damaged
car's parts set again (`cp_setparts` 3.4 ms after `cp_merge` 1.6). Placement against the game's camera: mean under 1 mm, every view;
the car in the picture p95 0.07-0.27 mm a frame (bumper p99 1.5 once).

**The bottleneck** ("whats the bottleneck?"; `<csv>.gpu.csv`, Godot's own render times; `out/live/gpu_1`, hidden, the same race and views,
536 fps): the frame (1.87 ms) is the main thread's script (0.70) then its draw (1.07), one after the other. Of the draw only ~0.42 ms is
rendering work on the processor (setup 0.11, the main view 0.19, the 7 other views 0.11); the rest is waiting. The graphics card needs
0.87 ms a frame (main view 0.74, mirrors / cube 0.21): busy 47 % of the time. 620 draw calls, 680 objects, 1.3 M primitives (median).
So the processor's single main thread limits, not the card; cutting draw calls or shader cost would not raise the rate much, the
script's 0.7 ms and the wait inside the draw would.
**The wait** ("Find the wait"; `out/live/wait_1`, `FM3_RD_TIMES=1` + `FM3_PTHREAD_TOGGLE=1`, one boot): it is `vkQueuePresentKHR`,
0.35-0.45 ms a frame (fence 0.05, acquire 0.05, submit 0.04); the card busy 0.8-1.1 ms, then idle ~1 ms until the next frame. The
present on a thread of its own (our build's `FM3_GD_PRESENT_THREAD`, on for the triple only until now): 0.17-0.20 ms, 7 alternating
pairs over every view 505 -> 626 fps (frame median 1.63 -> 1.37 ms), every pair faster. On by default for one screen too now
(`FM3_GD_PRESENT_THREAD=0` off). On the real screen (`out/live/real_pt`, the same race, the switch flipping every 5 s, read from the
frame recording's draw time, which steps by 0.24 ms with it): on 626 fps against off 534 (+17 %), frame median 1.55 against 1.79 ms,
each of the 6 periods on faster than the ones beside it.

**CPU load** ("can you look at reducing CPU load?"; `work\cpu_threads.ps1 -Log <godot.log>`: fm3.exe's threads, by name, over 30 s of a
race; hidden, CrownJewel, every view, 1440p uncapped): the process used **3.0 cores**: Godot's main thread 95 % (uncapped, by design), **"guest 9
gpu command processor" 98 %**, guest 3 27 %, an unnamed one 25 %, the rest under 10 % each. The command processor spun: ReGPU's idle sleep
(`REGPU_CP_IDLE_SLEEP_US`, FM3 session 27) was turned on only for a settings.ini cap of 144 or less, decided before stage B holds the game
at 60. FM3 (c534739, `gpu_host.cpp` `CpIdleForCap`, from `frontend_rate.cpp` at every cap change; stage B on at start counts too;
`FM3_CP_SPIN=1` as before): **3.4 %**, the process **2.0 cores**. The game's 360 steps a second as even as before (2.78 ms each), their
arrival the same; Godot 636 fps, the old spinning in another boot 631 and 667 (boots differ): no cost.
What is left (2.1 cores; the sampler now names each thread's start module): Godot's main thread 96 % (uncapped: the user keeps it so);
**the present thread 27 %** (Godot DLL; with `FM3_GD_PRESENT_THREAD=0` it is gone, the process 1.77 cores, but Godot 567 fps: the driver's
work in each vkQueuePresentKHR, the price of the +17 %, growing with the frame rate); guest 3 27 % (the game's simulation, flat, GAME-LOGIC.md);
guest 14 9 %, the XMA decoder 7-8 %, ReGPU's draw worker 7-8 %, guest 7 (the game's render thread, little to do in stage B) 6 %, guest 19
5 %, the rest under 4 % each. Nothing more spins: what is left is work.

**More cores** ("any way we can use the available cores of our cpu better"): Godot's separate render thread once more
(`FM3_GODOT_PRE=--render-thread separate`, now also in `stageb_race.ps1`). First it failed ~4,000 times a second: our module wrote GPU
buffers from the main thread (`FM3Static::people_time`, `set_hidden`, `sync_materials`) and `FM3Cabin::render` drew there. Now those
uploads are made in `_cull` (render thread, under a mutex) and the cockpit shadow goes through `call_on_render_thread` (DLL rebuilt; the one
before: `godot.windows.template_release.x86_64.pre-rtfix.dll`); 9 `free_rid` messages left. Alternating boots, hidden race: separate 576 /
568 fps against 577 / 556; without the frame recorder (its per-frame render statistics sync the threads) 552 against 533 (race medians of
the fps log). Identical boots differ by up to 525-587: **no gain**. The main thread then waits ~0.9 ms a frame for the render thread
(script 1.6 ms there): script and rendering still take turns. Stays off; the parallel draw recording (`FM3_RD_THREADS`) gave nothing before.

## Smoothness (2026-11-23: "the cars/camera is stuttering a lot")

Two causes, both measured and fixed:

1. **Camera and cars from different game steps.** The hand-off camera ("FM3C") comes from the logic thread at 360 Hz;
   a car's matrix changes only once per drawn frame (the game drew 88-123 fps here). Taking the newest of each, the
   car-to-camera offset jumped 6 cm per packet (p95 14 cm): the cars shook against the camera.
   Fix: the car loop's render object (r10) holds the view matrix the frame is drawn with at +0x0 (found with
   `FM3_LIVE_CAM_SCAN=1`); the game sends it as "FM3V" before that frame's cars, and the main view follows only those.
   Offset change against the followed car: **0.06 cm per packet (p95 0.13)**. (`tools/live_record.py` measures this.)
2. **Two frame rates.** The viewer (83-116 fps beside the game on the RX 6650 XT) and the game (84-123 fps; both share
   the GPU) never line up, so the newest frame showed some game frames twice and skipped others. Fix: `world_view.gd`
   buffers the drawn frames with the game's timestamps (host clock mapped by the smallest latency seen), shows the
   moment 1.5 game frames ago (about 18-20 ms here) and blends camera, field of view and each car between the two
   frames around it. `--live-raw` shows the newest frame as before.

Measured with `world_view.gd --live-log <csv>` (per viewer frame: time, shown camera, followed car) and
`tools/live_smoothness.py`, the same AI race:

| | frozen viewer frames | speed jitter median / p95 |
|---|---|---|
| `--live-raw` (newest frame) | 33.0% | 129% / 317% |
| interpolated (default) | 0.8% | 7.7% / 35% |

A full minute (`live_smooth.ps1 -Seconds 60`, interpolated): 6,965 viewer frames at ~113 fps beside the game at ~95,
shown 17.5 ms behind; frozen frames 0.4%, speed jitter median 7.7% / p95 33.9%, car shake median 0.6 cm / p95 2.8 cm.
Per 10 s: frozen 1.9% in the first window (the start, the clock estimate settling), 0.1-0.3% after; jitter median
6.9-8.8%, p95 24-41%; no drift over the minute. The p95 (an occasional uneven step) is the open item; the guess is
the game's own uneven frame times, not checked yet.

### At 60 fps, driving it (2026-11-23, second session)

The user drove the test race through Godot only (`tools\live\drive.ps1`: FM3 at 60 fps with `REGPU_NO_RENDER`, 0
draws; the viewer at 60 fps) and still saw some jitter, guessing the two halves' frame times don't match. Measured
(`live_record.py` "pacing", `live_smoothness.py` "step jitter" = the change of the distance moved per shown frame, what
the eye sees at a fixed refresh):

- The game moves its cars evenly per frame (step change median **0.2%**), but its frames' timestamps (taken on the
  render thread) wobble: 15.2-18.0 ms apart, sd 0.44 ms. Placing frames by those times made the shown motion
  uneven: speed by timestamp changes median 4.2%, p95 16%. The guess was right.
- Fix 1 (`world_view.gd`): game frames on a steady timeline by frame number (one smoothed interval per frame, pulled 2%
  toward the raw time), the viewer's own clock steadied the same way (5% pull), the clock offset a slow average (the
  "smallest seen" estimate crept up 1 ms/s and snapped back).
- What remained is in the game's own motion: on ~12% of frames the step is 4-9% off the trend, often alternating,
  irregularly spaced (no beat between the clocks). Fix 2: `--live-smooth W` (default 1) averages two samples one game
  frame apart around the shown moment, cancelling frame-to-frame alternation, for half a frame more delay.

| 30 s AI race, both at 60 fps | step jitter median / p95 | frames > 4% off the trend | shown behind the game |
|---|---|---|---|
| timestamps as sent (before) | 1.8% / 7.7% | 206 | 27 ms |
| steady timelines | 0.5% / 6.5% | 206 | 27 ms |
| + `--live-smooth 1` (default) | 0.5% / 4.0% | ~75 | 35 ms |

`drive.ps1 -ViewerArgs '--live-smooth 0'` trades the smoothing for 8 ms less delay.

## Test scripts (`tools\live\`)

Both boot FM3's test grid themselves (minimized; the game must be closed and the monitor awake) and close it after.
**Since 2026-11-29 run them through `tools\bg_run.ps1`** (an invisible desktop, idle / below-normal priority) so that
nothing takes the user's focus, e.g. `& .\tools\bg_run.ps1 -Cmd 'powershell -ExecutionPolicy Bypass -File
tools\live\live_compare.ps1 -Cameras 2 -Gltf <abs>\out\world\crownjewel.gltf' -Log <file> -Priority belownormal`.
They set FM3_MINIMIZED, so FM3 shares the script's console (play.cmd `start /b`, fm3ctl `-NoNewWindow`: uncommitted in
the FM3 repo) and Godot starts as its GUI exe: a new console would open in Windows Terminal on the user's desktop.
Windows on that desktop can't be closed from the user's one by CloseMainWindow: the scripts force-stop after a wait.
- `live_compare.ps1 [-AiPlayer] [-Steps 'race6:6,race15:9'] [-Cameras 2]`: the game's screenshot against Godot's
  picture at frozen moments (grid, camera views with RB, race moments); pictures in `out\live\compare\`.
- `live_ab.ps1 -Variants "base:","x:ENV=v;ENV2=w"` (2026-11-30): live_compare once per variant (environment for the
  viewer and the game), pictures kept as `ab-<name>-*`, the lines in `out\live\compare\ab.log`.
- `live_smooth.ps1 [-Seconds 60] [-Tag t] [-ViewerArgs '--live-raw'] [-NoGodot]`: an AI race with the viewer logging
  what it shows, then `tools\live_smoothness.py --window 10`; `-NoGodot` runs `tools\live_record.py` on the stream.
- `drive.ps1 [-Fps 60] [-KeepGameRendering] [-ViewerArgs '...'] [-AiPlayer -Seconds N -Log csv]`: the user drives the
  test race seen only through Godot (game rendering off, both at 60 fps, `FM3_INPUT_BACKGROUND=1` so keyboard and
  wheel work while the viewer is in front); `-AiPlayer -Seconds 30 -Log x.csv` is the unattended version.

## Other tracks (2026-11-24 night)

- **`tools\live\live_track.ps1 -Index N -Gltf <abs>\out\world\<track>.gltf [-FreezeAfter 11]`**: boots FM3 through the
  recomp's tour route (`tools\tour.ps1`: Free Play > Quick Race > Acura RSX Type-S > environment N, its first layout),
  starts the race, freezes the world in the countdown (FreezeAfter 11 = the chase view; 8 = the car intro), starts the
  viewer beside it and compares (`out\live\tracks\<name>-{game,godot,cmp}.png`). Environments: 0 AmalfiGP, 3 Catalunya,
  7 LeMans, 8 MapleValley, 9 LagunaSeca, 10 Mugello, 11 NewYork, 15 RoadAmerica, 16 RoadAtlanta, 17 Sebring,
  20 Silverstone, 21 SunsetInfield, 22 Suzuka, 23 Tsukuba, 24 Motegi (1/2/18/19 Autopark). Free Play's opponents and
  grid slot change every boot, so each run is a new picture.
- **Every car the game can field is in the car library** (500: disc 1's 305 + Disc 2's 199 from the recomp's installed
  packages, `out\user\dlc\*\Media\DLCZips\*_pri_65.zip`, `tools\add_cars.ps1`; ~33 GB in `out\cars`); Disc 2 cars'
  colours come from the packages' `*_merge.slt` databases. The viewer's picture waits for the cars to attach.
- **Track shaders from the game's own code:** `tools\fm3_trackshader.py <track>\shaders\track\<NAME>.fxobj`
  disassembles any track shader (FM3-FORMATS "The track shaders themselves"); recipes written from it in
  `tools/fm3_families.py` (overlay, three-layer value blend, the road blends, road lines, edge decals, shoulder and
  terrain blends) and single-texture shaders' UV scale / gain read from their code (`simple_terms`). Per track:
  TrackSettings DarkColor / LightColor as the static light (`<track>_track.json`), the sky scaled by skyScale / tone
  white point, crowds from the shared `Media\Spectators.zip` sprites where a track has no crowd sheet, `OCCLUD_*`
  occlusion meshes skipped.
- First survey (before most of the fixes): AmalfiGP 49.3, Catalunya 16.6 (fixed first), LeMans 22.6, MapleValley 46.0,
  LagunaSeca 40.3, RoadAmerica 68.0, RoadAtlanta 44.5, Sebring 39.2, Silverstone 24.0, SunsetInfield 26.4, Suzuka
  25.1, Tsukuba 20.2, Motegi 49.0 (player car unnamed); Mugello (viewer stalled) and NewYork (boot route stuck before
  the pre-race menu) gave no picture. **Re-survey (2026-11-24/25, all recipes so far; each boot a new grid slot):**
  AmalfiGP 27.3, Catalunya 16.8, LeMans 22.2, MapleValley 37.7, LagunaSeca 41.4, Mugello 26.3, NewYork 34.2,
  RoadAmerica 26.2, RoadAtlanta 37.3, Sebring 25.3, Silverstone 30.0, SunsetInfield 24.4, Suzuka 25.1, Tsukuba 21.6,
  Motegi 36.2 (r channel; the palette props, LeMans' dual-mix verges and the base-slot fix came during it).
- **Road sun specular (opt-in `FM3_ROAD_SPEC=1`):** the road shaders' shadowed variants add a sun highlight, read
  exactly by running their code in `tools/fir_vs.py` with a live capture's constants (debug server `capture`, boot with
  `REGPU_NO_PACKED_CONSTANTS=1`): c223/c224 are TrackSettings' RoadSpecular/2, RoadSkid/2, RoadGlossiness/2,
  RoadLightmapDark/LightPoint as written; formula in `fm3_blend.gdshaderinc`. Off by default: on MapleValley facing the
  sun it overshoots (glare 253 vs the game's 176; without it 66 vs 193); the reason is still open.
- **Display gamma (measured 2026-11-24):** FM3's display table (ReGPU applies it at present; live switches
  `REGPU_NO_GAMMA` / `REGPU_NO_GAMMA_PWL`) is a fixed toe curve, the same on MapleValley and LagunaSeca: 16 -> 9-12,
  48 -> 33, 80 -> 60, 112 -> 95-98, 144 -> 132-137, 240 -> 244-247. It is not the per-track brightness difference, nor
  highlight compression; our calibration (on the game's shots) already includes it.
- **The game's auto-exposure and tone curve (found 2026-11-25, MapleValley capture):** after the scene, FM3 runs
  a bloom chain (bright pass ps 58dc46c8b0b963ea on a 320x192 copy with c4 = (bloomCutoff, bloomScale), blurs
  c8e364190753a770 / b9c3764fc70c9819, down to 32x32), a luminance pass (ps 4a17014edfabf5f0: the 32x32 bloom
  buffer's average luminance, blended with the previous value by 0.02 a frame = adaptation L), and the final pass
  (vs 2a342f670b5bb28a + ps 5b7efac9b0c87a00): colour = desat((scene + bloom), 0.85) / W + boost/255, where
  W = lerp(DarkCurveWhitePoint, LightCurveWhitePoint, k) / 255 (- 0.0006), k = saturate((L - LumMin/255) * 255 /
  (LumMax - LumMin)); vertex constants vc2 = (LumMin/255, -0.0006, 0, 255/(LumMax-LumMin)), vc3 / vc4 = the dark /
  light curve (black/255, white/255, gamma, boost/255), vc254 = (1,0,0,0), vc255 = (0.1, 1280, 720, 0.5). Verified
  by running the final ps in fir_vs: a linear exposure from 1/W (MapleValley 1.96x dark to 0.88x bright: the 0.88
  caps its glare near 224). The shaders' code: the recomp's `out\user\static_shaders.bin` (pixel shaders, by
  ReGPU's FNV hash) and the debug server's `hlsl <hash>` (vertex shaders). **Next:** the bright pass's formula (it
  also takes its own vertex shader's interpolants) to compute L as the game does, then exposure + bloom as a
  full-screen pass in the viewer, relative to CrownJewel's (our calibration includes its exposure). L is not the
  scene's mean luminance (that estimate contradicts the measurements), and reading the 32x32 texture from guest memory
  gave zeros (resolves stay on the GPU; FM3_WRITEBACK=32x32 did not reach it).
- **The exposure in the viewer (2026-11-25, `fm3_exposure.gdshader`, on for tracks with 'Tone' in their
  `<track>_track.json`; `FM3_NO_EXPOSURE=1` off):** the final pass's formula as a canvas pass over the picture.
  The luminance chain, decoded: the scene is downsampled 1280x720 -> 320x192 -> 64x32 -> 32x32 (plain averages,
  ps c244a21ac3a9be63 / 98c51b1e094205eb), the luminance pass averages it and adapts 2% a frame. The viewer reads its
  own picture back every 10 frames (64x36), undoes the current curve and adapts the same way. Calibration: our
  picture matches CrownJewel's final picture, so S = picture x W_cj / 0.9874 with W_cj = 0.942, read from the running
  game on the test grid by replacing the final pass's output with its interpolant r1.y = 0.1/W (debug server
  `ps 5b7efac9b0c87a00 float4(r1.y * 4.0, ...)` with `REGPU_NO_GAMMA` on; tools/research `wread.ps1`). LagunaSeca:
  game W 0.756, predicted 0.82 from its shot; the whole-frame mean fits, a centre strip did not. **LagunaSeca live
  41.4 -> 18.4.**
- **2026-11-25 morning (exposure on; each boot a new grid view):** LagunaSeca 41.4 -> 18.4, RoadAtlanta 37.3 -> 24.8,
  LeMans 22.2 -> 21.7, Motegi 36.2 -> 46.9 (one run without exposure differences: a stray scene mesh had blocked
  the player's car, fixed; the rest is a too-light road and greyer pit building), MapleValley 38.6, Catalunya 20.9 (its
  FTO unnamed in that run: fixed since, see below). Also fixed: NewYork's road lines (opacity map) and LED ticker
  (UV at byte 12), MapleValley's Castrol barriers (`*_vert_*` UV at byte 20; 16 is a vertex colour), windows coloured
  by their Diffuse texture (slot 2) instead of the SPEC mask (CrownJewel rebuild 19.6 / 18.3 / 17.4), the game's
  name re-send for every car once a second (FM3-ReGPU 8093bc0) and an 8 MB UDP buffer in the viewer.
  Later that morning: road_blnd_2 from its code with a fitted x0.85 (Motegi 46.9 -> 23.4; CrownJewel rebuild
  19.3 / 17.8 / 16.8), car glTFs without NaN (MIT_FTO_98, FER_250GTO_64, FER_GTO_84 had been unreadable: the "B.Giese"
  car missing on three tracks), windows combine as the game does (diffuse + reflection, lit: MapleValley's office
  front), the road sun specular on by default (MapleValley 36.1 -> 25.8). Still open: the road_blnd_2 x0.85's cause,
  the glare's texture (smoother than the game's), the player car's roof darker than the game's (its live cube
  reflection: Motegi 47 vs 104), `VW_BoraVR6_03` in no unpacked archive (a DLC pack?).
- **Car paint reflection (2026-11-25, the car shaders disassembled):** `Media/Shaders/Cars/shaders_v11.fxobj` holds
  every car shader (144 containers: 99 pixel, 45 vertex; `tools/fm3_trackshader.py` reads them): paint = container
  47 (ps e41e183a423e6f1b), window glass = 60 (b117fbafcc1fa980). ReGPU's HLSL translations
  (`FM3-ReGPU recomp/out/rga/ps_*.hlsl`) are the readable form. The paint's reflection, exactly:
  `saturate(F x reflectionScaler x (1 - FresnelKill x lum(paint))) x env x CubeScale x 0.368 d x (1 - dampener x (1 -
  track lightmap))`, F = clamp(FresnelScale x (1 - n.v)^FresnelPower, FresnelMin, FresnelMax) = (1, 1.5, 0.15, 1);
  CubeScale 1.5, FresnelKill 0.2, dampener 0.3 (live cube, player) / 0.5 (static cube); added to the lit paint
  unshadowed. d is per vertex: the vertex shader's `dp4(transfer SH, shCubeMapDampnerLight)`, where the transfer SH
  is the car vertex's 4 x s16 at byte 20 (stride 40), stored as lo + (s/32767 + 1)/2 x range with (lo, range) at
  0x19C of the carbin header's 0x1AC block (CR-X -0.3378 / 0.6887), and shCubeMapDampnerLight is the SH of a
  hemisphere of TrackSettings SHEnvMapTop / SHEnvMapBottom (1 / 0.15 on every track): dc 5.3174 x (top + bottom)/2,
  linear -1.535 x (top - bottom) (fits vc37-40 exactly). 0.368 = 0.2125 x sqrt(3), as the shader computes it. On the
  CR-X body d is ~1.2 facing up, ~0.8 sideways, ~0.35 facing down: the older fit's up^3 weighting (8:1 roof to
  flanks, offset by a 2.25x gain and Fresnel power 4 with no floor) was far steeper than the game's 1.4:1.
  Built: `fm3_carbin.env_sh` (per vertex (a, b), d = top a + bottom b; checked against the vertex shader run in
  fir_vs: max error 0.0008), the library writes it as TEXCOORD_1, `fm3_carpaint.gdshader` game_refl (on;
  `FM3_OLD_PAINT_REFL=1` = the older term; `FM3_PAINT_ENV=<static gain>,<live scale>` for fitting). Glass (container 60) needs no change: lerp(glass, env x CubeScale x
  lightmap dampener, clamp(c191 (1 - n.v)^c216, c189, c190)), the form fm3_carglass already has.
  **Two viewer bugs found on the way (the real cause of the player's dark roof):** (1) the live cube was made only
  when the scene glTF had cars, so on every capture-free track (all but CrownJewel) the player reflected the static
  cube; (2) its six face textures went only to the car materials existing at that moment, so library cars (attached
  later) had unbound samplers: a flat env of 1, a grey haze over the player's car. Both fixed in world_view.gd
  (`_live_cube_texs`, has_live set at registration). **Motegi, same game view (RSX, black; boxes game / before /
  after):** roof 100 / 51 / 62, deck lid 43 / 33 / 54, tail panel 8 / 9 / 17, bumper 6 / 5 / 14, flank 47 / 26 / 35;
  frame 23.4 -> 22.7. CrownJewel grid: 21.1 / 20.1 / 19.5 against 21.3 / 20.2 / 19.7 with the older term (same boot
  conditions).
  **Cubes compared (Motegi, `tools/research/cubecmp.ps1`, same frozen moment):** the game's car cube is t6 at
  1832E000 (six 256x256 faces 0x40000 apart, 2_10_10_10, resolve dumps `<addr>_256x256_v0.png`). Two traps: ReGPU's
  dump writes A2B10G10R10 texels as RGBA8 with alpha forced to 255 (red and green are recoverable, blue's top bits
  are lost), and **the fetch constants carry an exponent adjust** (dword 3 bits 13-18): the live cube is stored at
  1/8 and read x8, the static cube (t7) is read x2, the lightmap x1. With the x8 the game's cube and ours match
  (road 0.34 both, sky 0.5-0.7 both). The static cube's x2 is already absorbed in the older fit's gains; in game_refl
  the static path uses game_env_gain 1: check the AI cars against it.
  **Term by term (`tools/research/paintdbg.ps1`: the game's paint ps edited live to output r7.x x r4, r7.x or r4,
  the viewer with `FM3_PAINT_DEBUG=1|2|3`):** the angle factor and the environment part look the same in both
  (rear faces at the 0.15 floor, edges and the grazing bumper white); box means still differ because the cars sit a
  few pixels apart on screen. Seen but not modelled: the angle factor is x (1 - e1.w), a per-vertex value from the
  vertex data at byte 28 and the damage stream (const 94), clamped by damageClamps; the game's lower body reflects a
  darker ground (its cube sees the car's shadow).
  **Car light per track:** the paint's sun is the game's c179 = TrackSettings SHDir (Motegi 0.8, CrownJewel
  0.78/0.76/0.73, MapleValley 0.9/0.88/0.85), the sky SHTop. `<track>_track.json` now has 'SH' (fm3_track_export.py;
  the existing files patched), and the viewer scales the paint's CrownJewel-fitted sun and sky by them
  (`FM3_NO_TRACK_CAR_LIGHT=1` off). The sun's direction was already right (game psLightDirWS = ours with the glTF's
  z mirror; shadows agree). Godot's own sun light (props, trim, rims) stays one fixed colour on every track.
- **Display table, sky, static cube (2026-11-25 afternoon):**
  - **Display table.** The console's display table (DC_LUT, a toe: 16 -> 6, 32 -> 16, 64 -> 48, 128 -> 115,
    192 -> 185, 240 -> 238) is now applied by `fm3_exposure.gdshader` after the exposure:
    - The table was taken from the game's own shots of the same frozen frames with and without it (REGPU_NO_GAMMA),
      as the median per pixel value.
    - It was found by having the game's paint output constants (live ps edits, `tools/research/gridterms.ps1`):
      0.1 / 0.25 / 0.5 came out 13 / 52 / 119 in the game, 25 / 65 / 129 in ours.
    - Everything that copies the game's formulas had been too light in shade. The road_blnd_2 x0.85 "cause unknown"
      was this table (102 -> 88): `road1_gain` is 1 now.
    - With the table, the final pass takes our picture as the game's scene (`s_scale` 1; before it was W_cj / 0.9874,
      a no-op on CrownJewel).
    - `FM3_NO_TOE=1` turns it off; `FM3_EXPO_SSCALE` overrides the scale.
  - **Sky.** `fm3_track_export.py` gave the sky dome skyScale x 275 / LightCurveWhitePoint: the exposure, from
    before the viewer had the final pass. That exposed the sky twice (Motegi's 1.19x the game's). The sky gain is
    skyScale only (existing scenes patched in place).
  - **Results, live:**
    - CrownJewel grid **19.6 / 17.8 / 16.1** (this morning 21.1 / 20.1 / 19.5; the best yet).
    - Motegi **23.4 -> 14.7**: its open sky 132/174/214 against the game's 132/175/214.
  - **Static car cube scale.** The static car cube's own scale: each `staticcarcubemap.xpr` carries its fetch
    constant, whose exponent adjust the game applies:
    - x1 on CrownJewel, x2 on every other race track, x8 in the menu scenes;
    - our decode of Motegi's file is half the brightness of the game's live cube there;
    - the export writes `<scene>_tex/envcube.json` (`gain`), which the paint's game term uses (`static_cube_gain`).
  - **Checked on the grid** (`tools/research/gridterms.ps1`, `gridcap.ps1`):
    - the game's static cube sampled at face centres matches our decode;
    - the per-car `shCubeMapDampnerLight` varies only with heading;
    - `o[1].w` = 0;
    - the track lightmap under the cars is ~0.9.
  - **Per-car paint on the captured grid:** older fit without the table 14.4, the game's own term with the table
    14.7 (equal).
  - **AI window glass:** now the game's own formula too: the static cube x its gain x CubeScale, the fitted
    env_scale 0.25 retired. Grid glass per car 15.7 at 0.25 -> 13.8, and 14.6 before the table. The player's glass
    keeps its fit (player_env 0.1): the game's live cube sees the player's dark cabin from inside, ours leaves the
    cars out.
- **Engine sound in Godot (2026-11-25, first version):**
  - **Decoding.** FM3's FMOD banks decode: `FM3-files/tools/fsb_extract.py` gives each sound a RIFF/XMA1 header
    (as the game's own .xma music has) and FFmpeg 8.1 (the recomp's thirdparty build, xma1 / xma2 decoders) makes
    PCM with exactly the declared sample counts. Check: every Gallardo exhaust loop's fundamental is exactly
    2.30 x its rpm label / 60.
  - **Converter.** `tools/fm3_engine_audio.py <car> [--preview]` follows the game's chain: Data_Car -> stock engine
    -> `EngineTuning/<engine>_ET.xml` (idle, redline, volumes, the L0 upgrade's layers) -> `HarmonicTuning/*_HT.xml`
    (loops: wavebankindex, rpm_min / rpm_sample / rpm_max, volume; DSP gain curves) -> `Soundbanks/LOD1/*.fsb`. It
    writes the loops (WAV) + `engine.json` to `out/audio/<car>/`; `--preview` renders an idle -> redline sweep.
  - **Player.** `fm3_engine_audio.gd` plays the recipe as FMOD's harmonic engine does (crossfades over the rpm
    ranges' overlaps, pitch = rpm / rpm_sample, the gain curves: PhysicsCoeff weights -> three-point curve).
    `world_view.gd` attaches it to the player's car once FM3N names it and drives it with the stream's rpm and the
    car's own throttle (FM3E v4+). The gain curves' torque inputs (PosTorque / NegTorque) come from the engine's own
    torque curves since the evening (`engine.json` 'torque', from `fm3_car_physics.py`: throttle x full-throttle
    torque / its peak, (1 - throttle) x |engine braking| / its value at the redline); the normalisation is our
    assumption (FMOD's parameter ranges not read yet).
  - **Not yet:** the DSP blocks (expander, load PEQs), burbles / backfires, intake chuff, transmission / turbo /
    tyre / wind / collision sounds (the other .fev families), and the AI cars.
  - **FM2's port** (zer0ducksgiven, MIT): `tools/xmadecode.cpp` (FSB3 XMA decoding) and `tools/mkloops.py`
    (seamless-loop fixes) are worth reading; it has no FMOD reimplementation.
    `FM3-files/research/fm2-decomp-report.md` has the full research.
- **The game's cameras in Godot (2026-11-25, first version, `FM3_GAME_CAM`):**
  - **Sources.** `Media\Camera\CameraSettings.ini` has the in-race cameras' parameters (FollowLowCam / FollowHighCam:
    height above the ground, radius / target offsets, FOV against speed, yaw and height springs; HoodCam, BumperHigh /
    LowCam, CockpitCam, WheelCam). `CameraPhysics.xml` has 29 G-force / slip driven sway and shake layers per camera.
    The database adds per-car `CameraOverrides` and `CarPartPositions` (part 4 = the driver's eye).
    `CarRelativeCams.xml` holds the replay / TV cameras (bounding-box-space keys, 155 cams in groups).
  - **Measured on the running game** (`tools/research/camrec.ps1`: the race AI drives the player's CR-X, RB cycles
    the views, `tools/camrec.py` records the drawn camera + cars, `tools/camfit.py` gives the camera in the car's
    frame), per camera class:

    | Class | Camera | Offset in the car's frame (z = backwards) | FOV |
    |---|---|---|---|
    | 82001C74 | chase near | 4.83 m behind, 1.82 up (2.08 above the ground = HeightMinAboveGround) | 55 -> 58.7 deg, 5 -> 50 m/s |
    | 82001DB4 | chase far | 5.24 behind, 2.03 up (2.29) | as near |
    | 8200206C | cockpit | 0.361 / 0.815 / 0.127 = part 4 + CamCockpitOffset in x and y | 51.3 deg |
    | 82001FF4 | hood | 0.78 ahead, 0.797 up | 53 fixed (HoodCam FOV0) |
    | 82001F7C | bumper | 1.225 ahead, 0.859 up (1.15 above the ground = BumperHighCam RestHeightAboveGround 1.1) | varies with speed |

    The chase cameras swing out +-0.6 m in corners (the yaw spring).
  - `world_view.gd _game_cam` builds them from the player car's pose (still from the stream, until the physics runs
    in Godot) with the INI's springs.
  - **The game's camera layers** (`Media/Camera/CameraPhysics.xml`, read by `_gc_load_layers` from the game's own
    file, `FM3_CAMERA_XML` = another copy, e.g. a mod; `FM3_GAME_CAM_NO_LAYERS=1` off): per camera (FollowCam =
    chase_near, FollowCam2 = chase_far, DriverCam = cockpit, Hood, BumperHigh) the deterministic layers are applied:
    Gs_Longitudinal / Gs_Lateral (the car's acceleration in its own frame, in G) through the three-point curve
    (mirrored = odd), x Param into a car-space offset (metres) or car / camera-space yaw-pitch-roll (degrees), through
    the layer's spring (K, D). The chase cams have only one such layer (a 2.5-4.75 cm lift under acceleration): their
    roll layers are Simplex noise, so the chase gap is not sway. Hood / bumper / cockpit get pitch under acceleration
    (up to ~2 deg), yaw / roll in corners (0.35-2 deg). Left out: noise shakes, slip, collision impulses, surface
    bumps, the speed FOV layer. The game's frames are left-handed: yaw and pitch turn around into Godot's, roll does
    not. **Measured live on the hood camera** (`FM3_GAME_CAM_LOG=1` prints the game's drawn camera and ours as
    pitch / yaw / roll in the stream's car frame with the car's G; 208 moving samples): the game's pitch does not follow
    the longitudinal G there, yaw and roll follow the lateral G at ~0.6 of our G estimate. With those gains
    (`FM3_GAME_CAM_GGAIN`, default `0,0.6`) yaw rms 0.25 -> 0.19 deg, roll 0.13 -> 0.07, pitch unchanged 0.55.
    Whole-frame diffs can't show this: two runs with the same settings differ by up to 5 (the race's positions).
    **2026-11-25 evening: the game's own acceleration** (FM3E v8, the physics object's +2512 in the car's frame) now
    feeds the layers (`FM3_GAME_CAM_ACC=derived` = the positions' second difference as before; `FM3_ACC_LOG=1` logs
    both). Lateral: the two agree (slope 0.91-0.98, r 0.9); longitudinal: the positions' value is noise (r 0.1). Three AI
    races on the hood camera: derived G at gain 0.6 yaw / roll / pitch rms 0.080 / 0.068 / 0.381 deg, the game's G at
    0.6 0.106 / 0.044 / 0.379, at 1.0 0.319 / 0.193 / 0.475: the 0.6 is the game camera's own response, not an
    over-estimate of ours.
    (The offline recordings, `tools/camrec.py`, fitted in the car's frame, said the in-car cameras look up 0.7-0.95
    deg per G of forward acceleration; in the viewer's frame the live log shows none: open.)
  - **A second car** (the Acura RSX Type-S on Catalunya's Free Play race, the race AI driving, `tools/camrec.py`):
    chase near 4.95 m behind / 1.89 up, far 5.29 / 2.09, against the CR-X's 4.83 / 1.82 and 5.24 / 2.03 (car frames,
    medians). The RSX is 0.6 m longer and 0.11 m taller but also drove faster (median 33 against 21 m/s): size and
    speed are not separated, and the fixed rig is within 0.12 m for both cars.
  - **Open:** a per-car rule if a bigger car shows one (a truck or a long GT), the replay cameras.
- **Telemetry from the car-physics object (FM3E v4, FM3-ReGPU b213457):**
  - Dumping the player's physics object while the AI drove found throttle +3408, brake +3412, steering +3416 (the
    block repeats at +2744 / +2780), gear byte +1937, clutch +2672. Engine speed +324 and redline +452 are FH1's
    ICarDynamics offsets; FM3's controls are elsewhere than FH1's +3904.
  - The stream sends them (56-byte packet); the engine sound uses the throttle.
  - **v5 (FM3-ReGPU, 76 bytes):** + the car's speed, m/s (+2792: within 3% of the speed from its positions) and four
    wheel speeds (+4164 + 1040 x i: four 1040-byte wheel blocks; FH1's are 1024 from +3936). In each block, +284 after the speed: the wheel's
    position in the car (CR-X: wheels 0, 1 front at z +0.874, 2, 3 at -1.426: wheelbase 2.30 m = the real car's;
    x -0.731 / +0.731 / +0.725 / -0.725, so 0 and 3 share a side), +108: radius 0.295. The own chase camera's FOV uses that speed when present.
  - **Checked against the game's own telemetry screen** (d-pad UP in a race opens it, RIGHT cycles GENERAL / FRICTION
    / SUSPENSION / BODY ACCELERATION / TIRES, MISC. / HEAT; tools/research/telepage.ps1-style run: shot + 8 KB dump
    per page): GENERAL's speed 74 km/h / 6,135 rpm / gear 2 = the stream's 74.4 / 6,122 / 2. The wheels' order is
    FL, FR, RR, RL (wheel 0 at x -0.731 = left). **v6 (FM3-ReGPU, 92 bytes):** + the tyres' temperatures, deg C: each
    wheel has three zones in deg F at +3492 + 1040 x i, whose mean is the page's value (53.99 / 52.94 / 49.08 / 49.48
    against 54.0 / 52.9 / 49.1 / 49.5 on the same frame). Power / torque are not floats in the first 8 KB (another
    object). **v7 (108 bytes):** + the suspension's position, m, FL FR RR RL (+3440 + 1040 x i, about -0.15 at
    rest): 8 SUSPENSION-page shots with dumps a second apart (the readouts cropped into one picture and read), the
    page's travel (cm) = (value - rest) x 100 (slopes 0.0095-0.0103 m per cm on all four wheels, correlation
    0.85-0.99 with the shot ~0.2 s from the read). Other page values to find the same way: friction % of peak
    (no single-sample match), camber, pressure (cold setting 30 psi at +188 of the wheel block), wear.
  - Not found (8 page samples each, `telepage.ps1`-style runs with the readouts read): BODY ACCELERATION's total G
    (0.34-0.69 G; no vector in the first 8 KB has that magnitude in G or m/s2, the best correlation needs a scale of
    18.9 and an offset: the page probably shows a smoothed value), FRICTION's % of peak per tyre (best fields near
    +4080 + 1040 x i correlate 0.56-0.94 across the wheels: not conclusive).
  - Next: the car's G (for the camera layers: our G from the stream's positions runs ~1.6x the game's), friction.
- **Track fog (2026-11-25 evening; the viewer had none):** TrackSettings.xml `<Fog>` holds up to 8 settings (Enabled,
  Angle = a heading in degrees, Color, Near / NearDensity, Far / FarDensity; parser `sub_8283CE78`, stored from +816 of
  the settings object). The track vertex shaders compute f = clamp(distance x c241.y + c241.z, 0, c241.w) (FogConsts:
  linear from NearDensity at Near to FarDensity at Far, capped there), the pixel shaders lerp their gamma-space colour
  to c242 FogColor by f; the sky's shader and **the car shaders have no fog** (no fog constant in
  `Media/Shaders/Cars/shaders_v11.fxobj`). The viewer: `fm3_track_export.track_fog` writes the enabled settings into
  `<track>_track.json` 'Fog' (all 17 existing files patched in place), `world_view.gd _fog_update` blends the two
  settings around the camera's heading each frame into the global shader parameters `fm3_fog_color` / `fm3_fog_k`
  (project.godot `[shader_globals]`), which the track shaders apply (`fm3_fog.gdshaderinc`: fm3_baked, fm3_baked_blend,
  fm3_blend, fm3_glass). The heading convention was measured on the live RoadAtlanta grid (settings at 30 / 170 / 270 /
  305 deg, the 170 one blue): atan2(forward.x, forward.z) of the viewer's world gave 21.5 / 19.5 / 17.8, the other
  three sign conventions 24.4-27.1, no fog 29.4 / 27.1 / 26.6. Strong fogs: RoadAtlanta 0.4-0.6, Mugello 0.54,
  Silverstone 0.5, NewYork 0.4; CrownJewel's is weak (0.13 / 0.05). `FM3_NO_FOG=1` off, `FM3_FOG_HEADING=sx,sz,offset`
  another convention, `FM3_FOG_PASS=1` a full-screen pass instead (`fm3_fog.gdshader`, fogs the cars too).
  **Survey with fog** (live, each track's Free Play grid; before -> after): RoadAtlanta 33.4 -> 21.7 / 21.2 / 19.5,
  Tsukuba 17.8 -> 15.8, AmalfiGP 24.8 -> 23.0, Catalunya 12.7 -> 11.9, SunsetInfield 19.6 -> 18.9, LeMans 16.4 -> 16.1,
  LagunaSeca 17.2 -> 17.1, Mugello 18.0 -> 17.8, Silverstone 17.0 -> 16.9, RoadAmerica 22.1 -> 21.7, NewYork 25.4 ->
  24.7, Motegi 15.1 -> 15.4, Suzuka 15.9 -> 17.0, Sebring 22.2 -> 23.7, MapleValley 24.0 -> 30.5. MapleValley is the
  same without fog (30.6: the grid slot differs between runs, "3/8" here, which moves a track by several points):
  there the road's sun specular comes out as a hard-edged white patch where the game has a broad grey sheen (with the
  specular off: 39.5, the road dark brown): the specular's shape / mask is wrong on that road: open (the skid lerp's
  ends swapped: 33.3, worse; MapleValley's RoadSkid2 2.01 makes m up to ~3.4 where the skid channel is 0).
- **The crowd** (NewYork's sidewalk people black in ours): the crowd cards are a lit material at TrackSettings' Crowds
  dark factor (0.5), so cards with the sun behind them get only ambient; the game picks between its dark (0.5) and
  light (1.25) factors per person (probably from where they stand). Its crowd shader is in the executable, not found
  yet: open.
- **Open:** bloom (bright pass: exposed scene + 0.42 x last frame's bloom - 1/255 - bloomCutoff, x bloomScale, on
  the HDR scene: needs values above 1, our picture is clipped at 1), the road specular's overshoot (re-check with the
  exposure), one opponent per race without an FM3N name (Silverstone's B.Giese: not the colour-file case); the palette barriers (`diff_clr_spec_2`: a per-model
  palette row, ModelData c148), LeMans' `shldr_blnd_spec_vclr_dualmix_4`, reflective glass `diff_spec_opac_refl_3`,
  MapleValley's Castrol banners and asphalt tone, Catalunya's grass 25% dim.

## Physics in Godot: feasibility (2026-11-25)

The user asked whether zer0ducksgiven/Forza-Motorsport-2-ReGPU (`FM2-decomp` and its other branches) could help run
FM3's physics in Godot with FM3's physics files. Findings (full report: `FM3-files\research\fm2-decomp-report.md`):

- **No branch has physics, FMOD or camera code.** `FM2-decomp` is a Ghidra decompilation pipeline with 13 small
  replaced functions (C runtime, a name hash, one matrix product); its author keeps decompiled game code out of the
  repository on purpose. Useful bits: FM2's physics timing notes (fixed substeps), the XMA / FSB handling through
  FFmpeg (we decode FM3's FSBs the same way now), loop tooling. MIT licence.
- **FM3's physics data is all readable:** `Media\Physics\PhysicsSettings.ini` (~200 tunables: friction scales,
  TCS / ABS / ACS, gravity, shifting), `surfaceTypes.xml` (per-surface friction, rolling resistance, bumps),
  `CollObjects.xml`, per car `physics\maxdata.xml` (collision box + spheres), and the database (`gamedb.slt`:
  `Data_Car`, `Data_Engine`, `List_TorqueCurve`, `List_TireFrictionCurve`, the 47 `List_Upgrade*` tables: mass,
  weight split, springs, dampers, anti-roll bars, gearing, aero, tyre compounds). The executable reads them with the
  SQL strings at 820F7FEE onwards; the physics step runs at `CarPhysicsUpdateHz` 359 (set in `sub_827C9B50`).
- **What the data does not give:** the model itself (how tyre curves, load, slip, camber, temperature and pressure
  combine; the drivetrain and differential; aero). That lives only in the recompiled PowerPC code
  (`out/ppc-rexenon`, thousands of functions, no names).
- **Two ways:**
  1. Reverse-engineer FM3's own model from the recompiled code (find the 359 Hz step, follow it into the tyre / engine
     functions, rewrite them in GDScript / C++ for Godot, check against the live telemetry stream: the FM3E packet
     already carries rpm, throttle, brake, gear, clutch, speed and wheel speeds). Exact, but weeks of work per
     subsystem.
  2. Write a new Godot vehicle model (Godot's own `VehicleBody3D` is too simple; a custom raycast-wheel model with a
     Pacejka-like tyre fitted to FM3's friction curves) fed by FM3's data. Drives like a Forza-ish car within days,
     but not like FM3.
  Recommended: 2 for a playable prototype, with 1 used subsystem by subsystem (engine torque and gearing first: the
  easiest to verify against the stream's rpm / gear / speed).
- **First check of the data against the running game** (`tools/camrec.py` now also records the FM3E telemetry,
  'eng' rows; 9,691 packets over 45 s of the AI driving the test grid's CR-X): the database's units are SI (redline
  `SimRedlineAngVel` 837.76 rad/s = 8000 rpm; tyre 195/60 R14 -> radius 0.2948 m = the wheel block's 0.295). Speed
  from rpm through the stock gearbox (`List_UpgradeDrivetrain` Ordinal 320 -> `List_UpgradeDrivetrainTransmission`
  DrivetrainID 73: 3.166 / 2.052 / 1.416 / 1.103 / 0.87, final 4.266): second gear within 3.4% of the stream's speed
  (729 samples), third 11% off. **Not a tuned gearbox but wheel slip** (corrected the same evening): the Free Play
  RSX (stock) shows the same, speed from rpm / real speed 1.17 / 1.09 / 1.04 in gears 2 / 3 / 4 on Le Mans (falling
  with the gear, as the driven wheels' slip under torque does; a wrong radius or final drive would be one factor),
  and the telemetry page's own rpm / speed pairs give 1.05 (2nd) / 1.03 (3rd) for the CR-X. The stream's wheel
  speeds follow the car's speed within 3% (ground speed at the contact, not the wheels' spin).
- **The engine's torque is exact** (`tools/fm3_car_physics.py <car> [--out json] [--check camrec.npz]`, any of the
  510 cars): the stock camshaft row (`List_UpgradeEngineCamshaft`: redline, stall, TorqueCurveMaxRPM 9500,
  96 entries) picks a full-throttle and a zero-throttle (engine braking) curve in `List_TorqueCurve` (values x
  TorqueScale N m, 100 rpm apart; peak at 7,100 rpm = `SimPeakTorqueAngVel`). Against the game's own telemetry page:
  145.4 / 151.4 / 150.8 N m at 6,135 / 6,826 / 7,346 rpm (page: 145.4 / 151.4 / 150.8) and 93.4 / 108.2 / 116.0 kW
  (page: 93 / 108 / 116). Not yet: how throttle blends the two curves, the drivetrain losses / GameTorqueScale, drag
  units, the tyres. A longitudinal fit (torque through the gearing against the stream's acceleration) needs a
  recording with long full-throttle stretches: the race AI rarely holds full throttle (84 usable samples).
  With every throttle level (three recordings, 2,365 samples in gears 2-3 away from shifts and brakes): torque =
  closed + throttle x (full - closed) through the gearing explains 62% of the measured acceleration with sensible
  values (drivetrain factor 0.73, drag 67 N at 30 m/s, rolling 858 N); throttle x full alone explains 61% but needs a
  negative drag. Residual 1.2 m/s2 (corners, slopes, wheelspin). With the database's gear ratios (torque is
  multiplied by the gear, not by the slip) and a second car (the stock RSX, 75 s at Le Mans incl. the Mulsanne,
  2,721 samples): the blend again gives physical values on both cars (drivetrain factor 0.63 RSX / 0.75 CR-X,
  drag 79 / 94 N at 30 m/s, R2 0.47 / 0.62), throttle x full alone needs negative drag on both. The drag and
  losses are not settled (the fitted drag is small next to real cars'; `BodyAeroLongitudinalDrag` 170 / 134 not yet
  related).
  (The stream's "clutch" field, +2672, sits at ~0.13 while driving: not a plain pedal value.)

## arcanite24's Forza ports: what they give us (2026-11-25 evening)

The user asked whether arcanite24's `pinyon-shift` / `cobalt-shift` recomps help with telemetry. Read-only clones
(not kept in the repo): `github.com/arcanite24/{cobalt-shift, pinyon-shift, pinyon-shift-native}`.

- **cobalt-shift** (FM3, Xbox 360, performance first; 65 files, ports some FM3-ReGPU hooks under MIT): no telemetry,
  physics, camera or audio work. Nothing to take for this project.
- **pinyon-shift** (FH1 recomp, the FM4-era engine): telemetry out over UDP in Forza's Data Out layouts (FM7 Dash 311 B
  / FH4-5 324 B, `telemetry_udp_target` 127.0.0.1:5300, for SimHub etc.) from the car's `ICarDynamics` (car +0x2D90),
  documented in `site/findings/objects.toml` ("Car dynamics"). **FM3's physics object is the same kind of object:**
  engine speed +324 and redline +452 (rad/s) are at the same offsets in both games. FH1's other fields (from +1228 on)
  have moved in FM3 (FH1 idle +1228, limiter +456, gear +2240, speed +3128 read 12 rpm / 1 rpm / - / - in FM3 dumps),
  but the layout carries over: FH1's controls block (+3904: gas, brake, steer, clutch, handbrake) = FM3's +3408
  (throttle, brake, steer +3416; +3420 / +3424 stay 0 while the AI drives: clutch / handbrake candidates, unconfirmed);
  FH1's four 1024-byte wheel blocks (+3936; per wheel +0 suspension position, +12 wheel speed rad/s, +496 slip ratio /
  peak (1 = peak grip), +520 slip angle / peak, +796 ground contact, +337 surface index, +860 spring rest, +828 rate)
  = FM3's 1040-byte blocks (our +4164 wheel speed, +3440 suspension, +3492 tyre temps per 1040). Also FH1: ABS active
  +3020, TCS amount +3004, the game's own rumble inputs. **Our "+2672 clutch" is not a clutch**: 0.12 in 2nd, 0.5-1.0
  in 1st under wheelspin, 0.02-0.14 in 3rd (four recordings): a slip / traction value.
  **Done the same evening: Forza Data Out from the recomp** (FM3-ReGPU `src/hooks/data_out.cpp`, `FM3_DATA_OUT=1` or
  the launcher's "Telemetry out (SimHub)"; FM7 Dash packets on 127.0.0.1:5300, checked on an AI race with
  `tools/analysis/dataout_listen.py` there). New physics-object fields: +2544 position, +2560 velocity, +2512
  acceleration (world; the body matrix's z axis points to the rear). Not found yet: slip ratio / angle. The FRICTION
  page shows each tyre's grip use in % (eight shots with dumps, readings in `out\research\telepage5\
  friction_readings.txt`): no per-wheel field fits (best +3480 + 1040 i, r 0.74). +4140 / +4152 + 1040 i behave like
  tyre loads (front-heavy, up under braking and on the outside in corners). The FM3E stream (Godot) could carry the
  new fields too.
- **pinyon-shift-native** (a clean-room FH1 engine, C++20 / Vulkan; written from specs, not from game code): a full
  car simulation from the game's own data, validated against the real game within 2% (R34: 0-100 km/h 5.83 vs
  5.84 s, braking 8.42 vs 8.57 m/s2, a lap +1.08%, top speed 147.6 vs 147.5 km/h; `docs/SPEC_QUESTIONS.md` Q20-Q40).
  This is the template for "physics in Godot" (option 2 above, but with the game's own rules):
  - Steps: 120 Hz outer step, `CarPhysicsUpdateHz` (359) substeps for tyres / drivetrain / body; semi-implicit Euler.
  - Tyres: the game's own `List_TireFrictionCurve` arrays (no Pacejka): two curves per direction (light / heavy load,
    kgf, blended between `MinLoadCurve` / `MaxLoadCurve`), slip ratio `(w r - vx) / max(|vx|, 1)`, slip angle in
    degrees, combined slip `hypot(sx, sy)` of the peak-normalised values; sidewall stretch from tyre size.
  - Engine: `T = closed + throttle x (full - closed)` (our fit found the same blend); they synthesise the closed curve
    (FH1's DB has only a scalar), FM3's DB has a real zero-throttle curve (`fm3_car_physics.py`). Upgrade TorqueScales
    add, not multiply; `GameTorqueScale` scales only the wheels' torque.
  - Units: aero coefficients are kgf at 150 mph (x 9.80665 / 67.056^2 -> N per (m/s)^2); springs, dampers, bump stops
    and anti-roll bars are per kg of mass; `RelVelClamp` in rpm; `List_UpgradeCarBodyWeight.Mass` in kg (FM3's
    `Data_Car.CurbWeight` in kN, as found here).
  - Clutch / gearbox state machine (`ClutchInTime`, `GearShiftTime`, `ClutchOutTime`), open diffs and LSDs, ABS / TCS,
    brakes (`BrakeTorqueSlider`, bias), suspension with bump stops, aero, all with the tables and columns they read
    (their `libs/cars/src/database.cpp` 550-731: the SQL join chain; `libs/drive/src/from_physics.cpp`).
  - Cameras: they read `CameraSettings.ini` + `CameraPhysics.xml` as we do (same layer types and curves), spring
    damping `SpringDPercent x 2 sqrt(K)`, implicit spring step.
  - Engine sound: loops crossfade by rpm (`log2(1 + t)` on overlaps), pitch from rpm_sample with pitchMin / pitchMax,
    load parameters `a n + b throttle + c posTorque + d |negTorque|` through 3-point curves (posT = T / T_full,
    negT = T / T_closed): the same inputs as our `fm3_engine_audio.gd` recipe.
  How to use it: their source is BSD/clean-room but written for FH1; FM3's tables differ in places (check each column in
  `gamedb.slt`). A Godot car model following their structure, fed by `fm3_car_physics.py`, checked against the FM3E
  stream (rpm, gear, speed, wheel speeds, suspension, tyre temps) is the next physics step.

## Next for stage A (where to continue)

**User's list (2026-11-25 evening): glass shininess / reflections.** The user, comparing the live pictures: the
RSX's rear window and tail lights are not as reflective as the game's (on the Sebring / RoadAtlanta grids the game's
tail lenses look bright and pinkish, ours dark red: `fm3_carlens.gdshader` is only a multiply filter over the lamp, the
game's lens also adds a reflection; the rear window, `fm3_carglass.gdshader`, player_env 0.1). The paint is close now,
but the reflections in it are blurrier than the game's: check the live cube's resolution / mip level used for the
paint lookup against the game's cube (the paint's term: LIVE.md "Car paint reflection").

**Done the same evening (lamps and black glass):** measured on the Sebring RSX (Free Play, chase view, boxes on each
tail lamp) and the CrownJewel grid's CR-X / Eclipse, one boot per track with several viewer variants (scratch scripts:
`live_track.ps1` / `live_compare.ps1` with a loop over environment settings, one Godot start each).
- The game's settings (`Media\Cars\ShaderSettings\Normal.xml`) explain the look: the lamps' **reflectors** are
  mirror-like (`<reflector>` CubeScale 1.5, Fresnel min 0.15) and the RSX's red lens is nearly clear (GlassColor alpha
  0 = 15% opaque head-on); the CR-X's red lens is nearly opaque (GlassColor (0.6, 0, 0, 0.7), max 0.9).
- Lenses now use the game's glass formula (`fm3_carglass.gdshader` with `lens`: no player dimming, no highlight
  glints) instead of the fitted multiply / cloud / reflection chain (`FM3_LENS=filter` = the old chain), plus two
  fitted terms: the lens tints what is behind it (`lens_filter` 0.65; 0.8 matched the RSX's colour, 0.65 scores
  better on both grids' whole frames, Sebring 22.7 -> 21.9) and its own
  colour is lit at 0.35 (`lens_light`: the CR-X's opaque lens 60 / 23 / 20 in the shade of its rear).
- Reflectors, tail-lamp bulbs and black glass get a reflection pass over their lit texture (`fm3_reflector.gdshader`,
  `_add_reflector_pass`): the static car cube x CubeScale x the game's Fresnel (reflector 1.5, bulbs 0.2, black glass
  0.53 / min 0.4), half tinted by the lamp texture (the CR-X's red reflector panel). Switches: `FM3_REFLECTOR`,
  `FM3_BULB`, `FM3_BLACK_GLASS` (scales, 0 = off), `FM3_REFLECTOR_TINT`, `FM3_LENS_FILTER`, `FM3_LENS_LIGHT`,
  `FM3_REFLECTOR_SPEC` (the reflectors' sun highlight, 0: it left hard glints).
- Results (mean |diff| against the game in the region): Sebring RSX tail lamps 67.5 / 56.5 -> 40.4 / 29.9, its whole
  rear 29.7 -> 19.8 (lamps 21 / 5 / 4 -> 69 / 37 / 32, game 114 / 65 / 63: the reflectors and bulbs now show through
  red lenses as in the game; `out\live\rsx_lamps_game_old_new.png`); CrownJewel CR-X rear 16.7 -> 17.6 (its clear
  corner lenses 44.8 -> 29.8, the red bar the same), Eclipse rear 22.8 -> 23.1, whole grid frame 18.6 / 18.0 / 17.3 ->
  18.5 / 18.2 / 17.5. Rejected on the way: an untinted reflector reflection (the CR-X's red panel grey), the bulbs' and
  lenses' sun highlights (glints), lens light 1 (CR-X lens 2x too bright; the RSX's tails liked it slightly).
- **The player's windows reflect more** (`fm3_carglass.gdshader` player_env 0.1 -> 0.5, `FM3_PLAYER_ENV`; the 0.1 was
  fitted before the exposure pass): CrownJewel CR-X rear window 16.6 -> 10.9 (21 / 25 / 23, game 20 / 25 / 29), the
  car 15.9 -> 15.1; Sebring RSX sunroof strip on the roof 58.8 -> 48.2 (it is player glass), rear window 13.6 -> 13.9,
  the car 19.4 -> 19.2.
- **The player's windows at full reflection** (player_env 1.0, after the user pointed out that the dark band under the
  RSX's rear window is what the glass rests on, hidden in the game by the window's reflection): with the cabin at 0.5,
  Sebring RSX rear window 10.4 -> 6.6, the band 7.9 -> 7.4, roof 51.0 -> 35.2, the car 18.5 -> 17.6; CrownJewel CR-X rear
  window 11.6 -> 11.0, whole frame 18.9 / 18.5 / 17.8 -> 18.7 / 18.1 / 17.1. Both are needed: 1.0 with the cabin at 1.0
  gives the RSX window 15.1 (the seats show through). So the player's glass is no longer dimmed (the 0.1 of 2026-11-24
  was fitted before the exposure pass).
- **The player's windows reflect the live cube** (23:20, the final step): a scale on the static cube fitted each track
  differently (RoadAtlanta wanted 2, Sebring 1: the static cubes differ), the game reflects its per-frame cube. With the
  live cube at 1 (`FM3_LIVE_GLASS=0` = static, `FM3_LIVE_GLASS_SCALE`): rear windows Sebring RSX 5.4 (14 / 21 / 27,
  game 12 / 20 / 26), RoadAtlanta RSX 20.6 -> 3.5 (29 / 31 / 28, game 30 / 29 / 25), CrownJewel CR-X 11.0 -> 5.7; the
  RSX's roof (sunroof) 17.6 (was 51 at the start of the evening). **Measuring note:** whole-frame diffs between
  viewer variants carry the viewer's auto-exposure state (it adapts over time; a Sebring pair differed by 1.2 over half
  of all pixels where only the player's glass changed): judge such changes by regions.
- **The dark band round the RSX's rear window** (found by hiding library parts, `FM3_HIDE_PARTS=<name part>,...`): the
  black trim inside the window framed a cabin that was too bright (grey seats; the game's window reads as one dark
  tint). Library cabins now at `CABIN_K` 0.5 (was 1.0; `FM3_CABIN_K`): Sebring RSX rear window 14 -> 10.5, CrownJewel
  CR-X 10.8 -> 11.5, Mazda 19.9 -> 19.7.
- The live cube's faces (`FM3_DUMP_LIVE_CUBE=1`, Sebring) hold the horizon's clouds and buildings and a clear sky
  with the sun overhead; from the chase camera the roof reflects the horizon (grazing angle), so the roof's dimmer
  reflection is not missing sky. Their down face (the road seen from above in sun) is near white (248).
- The roof: with the player's glass at full reflection the RSX's roof paint is 98-102 against the game's 112 (rows
  410-416 of the Sebring chase view); the "half as bright" roof above was mostly the dimmed sunroof glass.
- **Reflection sharpness** (the user, 23:15: ours reflects the clouds, too blurry to recognise): the roof paint's detail
  (mean neighbour difference, Sebring chase view, game 13.7) with the live cube at 128 / 256 / 512 px a face (4x MSAA
  for the larger two, `FM3_LIVE_CUBE=<size>,6,4`): 6.1 / 7.2 / 8.5, the region's difference from the game 13.2 / 13.8 /
  14.0. Size helps partly; even at twice the game's 256 the contrast is half the game's, so the cube's content is
  softer than the game's. Next: the sky dome's texture as the cube's small views render it (its resolution / mip /
  compression: `_bind_textures` compresses to BC1), whether the game's paint also sharpens with the static cube, and
  what a 256 px cube costs in frame rate before making it the default (default stays 128).
  Checked after midnight's start: the sky textures are 2048 px (not the cause); the game's roof has both more spread
  (p5 / p95 69 / 128 against our 72 / 111) and more fine detail per unit of spread (0.039 against 0.021). Floating-point
  cube faces (`FM3_LIVE_CUBE_HDR=1`, values above 1 kept, re-encoded to sRGB in `fm3_livecube.gdshaderinc` so the scale
  stays): p95 111 -> 114 only, so clipping is not it (read without the re-encoding the linear values doubled the
  contrast: spread 77-86, median 100 -> 77). With 256 / 512 px faces the detail is 1.1 / 1.4 (game 2.2). Left: why our
  reflected clouds have less contrast than the game's (the cube's content: fog in the cube views, the sky dome's own
  look in a 90-degree view, the paint's diffuse base), and a frame-rate measurement of the 256 px cube (the test runs
  share the GPU with the game: 1-2 fps logged, meaningless). (Normals are not it: the car library uses the files'
  own 11:11:10 normals, `smooth_normals` only where a mesh has none.)
- **Black glass without reflection again** (2026-11-26, 00:05): the top rows of the RSX's rear window, brighter than the
  game's, were the `black_glass` border under its reflection pass; that region 41.0 -> 11.3 with the pass off
  (`FM3_BLACK_GLASS=<scale>` turns it back on), the car 17.7 -> 16.7. Plain, it is still lighter than the game's
  (32 / 35 / 40 against 18 / 27 / 39). CrownJewel: CR-X rear window 5.9 -> 4.7, the CR-X 14.6 -> 12.7, Eclipse 18.2 ->
  17.9, Mazda 19.8 -> 19.7.
- Lens pinkness, tried and rejected: doubling the reflectors, less texture tint, a lighter lens filter all bring the
  tails' mean closer (up to 104 / 87 / 82, game 114 / 64 / 63) but per pixel worse (36.2 / 29.2 -> 44-57): they add grey
  as fast as red, and our bulbs keep dark centres where the game's lamps are evenly pink.
- **White specks along the Eclipse's tail lamps** (CrownJewel grid, AI car; the right lamp's region 34.5 against the
  game): not a lamp material. They stay with the lenses, bulbs, reverse lamps or the reflection passes hidden
  (`FM3_HIDE_PARTS`, `FM3_REFLECTOR=0`), and sit where the white kerb is behind the car: most likely gaps in the
  library model round the lamp housings (seams / missing parts) showing the background. The grid's car is
  `MIT_EclipseGTS_03`. Rendered alone (world_view.gd now makes a camera for `--look-from` / `--look-at` when a glTF
  has none, e.g. `--gltf out\cars\mit_eclipsegts_03.gltf --lit --look-from 0,1,5 --look-at 0,0.6,0`;
  `FM3_HIDE_PARTS` now also works on such a plain load; `FM3_BG_COLOR=r,g,b` for the unlit background): the specks
  are short white dashes left of the right lamp's big lens, present with each of that lamp's five parts hidden in
  turn (lenses, reflectors, bulb): not holes. **Found and fixed (00:25):** they are the lamp's clear outer cover
  (`glass_1`, material `<glass>`: SpecularAmount 3.5 at power 50): its sun highlight on few, curved polygons drew
  saturated white dashes. The glass highlight weight is now 0 (`fm3_carglass.gdshader` spec_weight, was 0.25;
  `FM3_GLASS_SPEC=<w>`): the Eclipse's right lamp 34.3 -> 24.7, the Eclipse 17.9 -> 17.3, the CR-X 12.6 -> 13.0
  (0.1 kept the dashes).
- The CrownJewel grid's largest differences otherwise: the game's lap counter overlay (top right, not ours to fix) and
  the white kerb stripes on the right, brighter and crisper in ours (141-163 against 115-136): the road-lines item.
- **Done 2026-11-26 morning: the stripes are painted asphalt, now with the game's formula.** The CrownJewel kerb
  stripes are not road lines but `shldr_4clr_blnd_mask` meshes (Asphalt_White / _Orange / ...), drawn by a fitted
  flat-colour recipe (family 'paint'). Disassembled (`SHLDR_4CLR_BLND_MASK_2.fxobj`): g' = grain + mask x P[2] (the
  paint is added to the asphalt grain), colour = g' x P[0] + v x (g' + P[4] - g' x P[0]) x the lightmap; grain at world
  xz x P[1].x, mask (red / green by P[1].y) at UV 16 x P[3].xy, blend value v at the lightmap UV x P[5].xy. New family
  'paint4' (`fm3_families.py`, `fm3_blend.gdshaderinc` mode 19; only CrownJewel's files use this shader). The scene
  rebuilt (`build_track.ps1 -Track CrownJewel -Ribbon 04`: Ribbon_04 is the grid race's layout, the default
  Ribbon_00 lacks most of its props: the grandstand, garages; whole frame 23.2 that way). Live CrownJewel grid against
  last night's final: right stripes 28.4 -> 10.5 (ours 94 / 92 / 84, game 93 / 93 / 89), left stripes 24.1 -> 20.0,
  road 9.8 -> 9.0, the CR-X 12.9 -> 11.4, the grandstand 16.1 -> 16.7; **whole frame 18.4 / 17.8 / 16.9 -> 16.8 /
  16.7 / 16.3** (the rebuild also carries every exporter change since 2026-11-24).
- **Tail lights, the user's first point (2026-11-26, 12:05):** close up, the game's RSX lamps read evenly pink-red with
  the bulb domes as pink chrome; ours had dark maroon domes with white chrome rims. Two causes: (1) the lamp
  reflections were an additive pass drawn in Godot's transparent stage, after the lenses had read the screen behind
  them, so they landed on top of the red lens untinted (also why last night's brighter reflectors looked grey, not
  pink); (2) the bulbs' reflection was tinted by their own dark dimpled texture. Now the reflectors and bulbs are one
  opaque material each (`fm3_lamp.gdshader`: the lit texture + the cube reflection as emission, brake / reverse glow
  as emission too; `FM3_LAMP_PASS=1` = before), bulbs untinted at 15 x <tail_light>'s CubeScale 0.2, and the lens
  filter refitted to 0.45. Sebring RSX tails (one boot): 33.6 / 30.6 -> **25.2 / 23.2** (74 / 45 / 40 -> 83 / 53 / 48,
  game 114 / 64 / 62), rear 18.5 -> 16.7; CrownJewel CR-X rear 14.8 -> 13.0, its red panel 10.4 -> 9.4, Eclipse
  18.7 -> 19.5. Still darker than the game's overall; the amber corners read yellow where the game's are orange. A
  separate light for amber lenses (`FM3_AMBER_LIGHT`, test switch; default = the 0.35 of all lenses): 0.7 / 1.0 gave
  mixed small changes (corner 33.7 -> 32.6 / 36.5, whole frame 22.2 -> 22.5 / 23.5): left as is.
  Brighter reflectors (`FM3_REFLECTOR` 1.5 / 2) with the opaque lamps: tails 23.5 / 24.3 -> 23.3 / 24.8 / 25.3 / 27.3,
  flat: the lamps' remaining darkness (85 / 55 / 49 against 114 / 65 / 63) is not the reflectors' strength. Next to
  try: the bulb texture itself (dark dimpled red: what the game's tail_light shader does with it) and the lens's own
  reflection (lerp(GlassColor, env, f)) at the game's cube brightness.
- **Per-car lamp values** (2026-11-26, the user asked whether taillights differ per car: they do). 393 cars carry
  their own `shadersettings.xml` over `Media\Cars\ShaderSettings\Normal.xml`: `tail_light(_lod0)` BrakeColor in 124
  cars (75 values, 2.6 .. 15 against the default 3.6 / lod0 7), `detail_glass_red` in 148 (43 colours, 27 opacities;
  most CubeScale 1.0 / Fresnel max 0.4 against 1.5 / 1.0), reverse colours in ~120, `textured_reflector` in 14 (9 with
  the RSX's set: CubeMultiplier 2.2, Fresnel min 2.11 > max 0.86, power 7). The lenses already took them
  (`_carmaterials.json`); the lamp parts and glow did not. Now `<car>_lamps.json` (`tools/fm3_car_lamps.py` for built
  libraries, `fm3_car_library.py` for new ones; `fm3_track_export.lamp_params`): reflection scale over the default's,
  the car's Fresnel (the game's min(max(.., min), max)), glow colour over the default's (capped at 4x,
  `FM3_LAMP_GLOW_MAX`). Viewer: `_lamp_settings` / `_lamp_glow`; `FM3_LAMP_DEFAULTS=1` = before. On the RSX the own
  textured-reflector values at x1 made the tails 137 / 102 / 101 (game 114 / 64 / 62): gain `TEXTURED_REFL` 0.3 fitted
  (tails 24.8 / 25.1 against the defaults' 26.0 / 24.5, whole frame 22.5 both): neutral there. The brake glow
  differences (the bulk of the per-car values) show only on braking cars: not yet measured against the game.
- **Black plastic and the tail lamps from the game's shaders** (2026-11-26 afternoon, the user: "fix the taillights
  ..., make the black plastic actually black"). Flat near-black library materials (black, plastic2, frames, rubber,
  undercarriage, tyres) had Godot's default specular 0.5, which lit them grey from the sky: now 0 (`PLASTIC_SPEC`;
  `FM3_PLASTIC_SPEC` / `_K` / `_ROUGH` test switches). Capture-free CrownJewel grid, those pixels 21 / 21 / 21 ->
  14 / 13 / 13 (game 15 / 15 / 15), |diff| 13.2 -> 9.4 and 13.0 -> 8.7 (two boots). NB the default `ladera.gltf` grid
  scene has capture-built cars: library-car tests need `-Gltf out\world\crownjewel.gltf`.
  Lamp shaders read from `shaders_v11.fxobj` (`fm3_trackshader.containers`): tail_light = container 92 (BrakeColor
  c218, brakeReverseAmount c198), reverse = 93, lit glass = 96, detail glass / windows = 60. The tail lamp is
  lerp(lit texture, env x CubeScale, F), F = clamp(FresnelScale x (1 - n.v)^FresnelPower, FresnelMin, FresnelMax) x
  reflectionScaler, the brake colour added x brakeReverseAmount. **No shader has a CubeMultiplier**: dropped from
  `lamp_params`; `TEXTURED_REFL` refitted to 0.6 (RSX tails 24.2 / 24.0 -> 23.2-23.9 / 24.0-24.9). Tried and not kept:
  a self-lit bulb floor (`FM3_LAMP_SELF`, bulbs only: barely visible through the lens; on all lamp parts the grid's
  lamps went 15.4 -> 21.5), a stronger lens filter (0.6 / 0.75 / 0.9: green goes, red does not come: 82 / 32 / 27),
  lens_light 0.6 (RSX tails 22.7 / 23.5 but the grid's lamps 14.5 -> 24.7), amber light 0.15 (amber pixels 22.3 ->
  21.3, whole frame +0.2). The RSX's tails stay less red / bright than the game's (88 / 58 / 53 vs 114 / 64 / 62)
  while the grid cars' lamps are slightly brighter than the game's (73 / 42 / 32 vs 66 / 34 / 32): the difference is
  per car / per light, not one global term. Next: decode container 92's lighting term (r0.x: track lightmap + 0.4?)
  exactly and render the bulbs with it, and the lens (container 60) the same way.
- **Tail lamps and lenses with the game's own formulas** (2026-11-26, decoded from ReGPU's HLSL dumps:
  `REGPU_DUMP_HLSL=1` writes `FM3-ReGPU recomp\out\run\out\hlsl\ps_<hash>.hlsl`; ReGPU packs the constants, `pc[i]` =
  the i-th used register in order, checked against the literals c254 (0.6, 1.5) / c255 (0, 1, 0.4, 0.5)). Which
  shader each car material draws with, from the grid capture (`work\capmap\fetches.json` index lists matched to the
  carbin subsections): tail_light 7f4b46775654ee5b, textured_reflector 0c88abdd1c499126, reverse_light
  a56fcadd0575d570, detail_glass_* **f7841c0a8245eabf** (not the windows' b117fbafcc1fa980), black_glass
  07b55736eed1d328, head_light 588abe1ef63580d2. Lamp parts: lerp(tex x (0.4 + 0.6 x saturate(hl^2)) x lerp(1, lm,
  alpha) + spec, env x CubeScale x (1 - damp (1 - lm)), F) + tex x BrakeColor x brake, hl = N.L / 2 + 1/2, lm = the
  track lightmap under the car (t10), opaque. Lenses: colour = **the lights texture x GlassColor** lit the same way,
  opacity clamp(spec + F + max(texture alpha, GlassColor.a), 0, GlassMaxOpacity), lerp(colour, env, F),
  alpha-blended. Built: `fm3_lamp_game.gdshader` (lamp parts incl. reverse lamps; Godot's sun shadow stands in for
  lm: `lm_shade` 0.3 in shade, `FM3_LAMP_SHADE`), `fm3_carglass.gdshader` game_lens (the car's `lights_lod0.png` on
  the lens UVs), `lamp_params` now exports each lamp's CubeScale / Fresnel / highlight; `FM3_GAME_LAMP=0` = the
  fitted lamps before. Sebring RSX (one boot, the game at 4x MSAA): tails 22.2 / 23.4 -> **19.4 / 18.3**, amber corner
  22.8 -> 16.3, rear 15.9 -> 15.0, colour 105 / 65 / 62 (game 109 / 60 / 59; fitted 86 / 56 / 51). CrownJewel grid
  lamps: without the shadow term 14.6 -> 22.9 (the grid is in the grandstand's shade), with it 15.3 -> 15.9 (shade
  0.3; 0.7 16.4). The fitted gains (BULB_REFL, TEXTURED_REFL, LENS_LIGHT, LENS_FILTER) only serve FM3_GAME_LAMP=0.
- **The game at the viewer's MSAA for comparisons:** the user's settings run FSR 3 (temporal AA; FM3 forces MSAA 1x with
  it); the viewer draws 4x MSAA. Live comparisons now boot FM3 with `FM3_UPSCALER=off FM3_MSAA=4 FM3_AA=off`
  (the log: "ReGPU at 1280x720, msaa 4"). The user's own settings.ini is unchanged.
- **White specks along the cars' panel edges** (the user, 2026-11-26): tested on the capture-free CrownJewel grid
  (game at 4x MSAA). Not back faces (`FM3_CULL_BACK=1`: 1182 -> 1145 specks), not MSAA (`FM3_VIEW_MSAA=1`: more,
  1718), not the windows / lenses / chrome (hidden: 100 / 7 / 50 of ~1180 gone), not broken normals (none in the
  library). They are the paint's own highlight and reflection (off: 58% / 34% gone) on curved edges: added in gamma
  and converted to linear, a gamma 3 highlight became 11 and MSAA averaged it into a white pixel. Now capped at 1
  (gamma) before going linear (`hdr_clamp`, paint and game lamps; `FM3_HDR_CLAMP`): whole frame 15.42 -> 15.07, the
  headrest glints through rear windows gone. (The game has edge highlights too: 1650 by the same count, ours ~1150;
  ours remain more pointed on a few edges.)
- **The PT Cruiser's grey tail lamps** (the user, 2026-11-26): its lamps are a red lens (detail_glass_red) over a
  chrome textured reflector (its own override: Fresnel min 2.41 > max 1, a pure mirror) under a clear outer cover
  (material `glass`, 561 triangles in front of the lens). Lenses drawn magenta (`FM3_LENS_DEBUG=1`) showed only their
  rims: our glass shaders blend by reading the screen as it was before Godot's transparent pass (gamma_blend), so of
  two overlapping transparent parts the later one replaces the earlier; the cover drew after the lens. Lamp covers
  (`_lamp_cover`: `<glass>` on the body model) now blend normally and draw last (`render_priority` 1;
  `FM3_COVER_BLEND=0` = before): the PT's lamps red / pink as in the game, those pixels 28.7 -> 23.6. The capture's
  blend state (`RB_BLENDCONTROL` 0x07060706 = source alpha / one minus source alpha for lenses, lamps and windows;
  depth test greater-or-equal, lenses mostly without depth writes) confirmed plain alpha blending. A lens lift
  (`FM3_LENS_LIFT`, metres along the normal) had no effect: 0.
- The user's own `out\user\settings.ini` now runs FM3 at 4x MSAA with no upscaler (the user: "fsr3 barely works in
  regpu anyway"), the same as the viewer.
- **Car shadows as the game draws them** (2026-11-26, RoadAtlanta's long dark car shadows; open item 1). Decoded:
  `Media\Shaders\Cars\DropShadow.fxobj` (a quad per body / wheel with a soft blob, c_shadowColor, GlobalCarAttribs.xml
  DropShadowSettings; in the capture PS d44a5b5aed142674, 64 x 64 blob, alpha 160 / 255 over the middle) and, from the
  recomp's notes (hooks/car_shadows.cpp), the real car shadows: a 256 x 256 depth map from the sun per car, read by the
  car materials (self-shadowing) and by the track pixel shaders (fd6b3d2a..., 9e50ba14...: two lookups into the
  512 x 512 car shadow image, then min(lit, base x ShadowColor), as our shadow_tint), projected near each car only.
  Tried: drop shadow quads instead of the cars' sun shadows (`FM3_DROP_SHADOW=1`, `fm3_dropshadow.gdshader`): the cars
  lost their self-shadowing (the RSX's rear 72 -> 152, game 89), whole frame 21.1 -> 23.9: opt-in only. Kept: the
  track's received sun shadow counts only within `CAR_SHADOW_R` 2 m (full) .. 3 m (none) of a car
  (`fm3_carshadow.gdshaderinc`, global `fm3_cars` texture of the cars' x / z and `fm3_car_k`, filled each live frame;
  the static shadows are baked in the lightmaps; `FM3_CAR_SHADOW_R=<full>,<zero>`, 0 = before). RoadAtlanta: the changed
  pixels 38.9 -> 28.9, the lower half 17.76 -> 17.42, whole 19.98 -> 19.82 (3 / 4.5 m and 5 / 7 m hardly cut).
- **The exposure adapts by time, and on the game's view** (2026-11-26 evening, Sebring's darkness). Measured first:
  the game's W at Sebring is 0.953 (`tools/research/wtrack.ps1`: the final pass edited live to output its interpolant
  o[1].y = 0.1 / W, display gamma off; a 0.5 constant reads 128), so its adapted L = 0.566, which equals its own scene's
  plain mean luminance (0.58 from the game's shot with the display table and curve undone): the luminance chain's
  decode holds. The viewer adapted 2% a *viewer* frame (it runs at 2 fps beside the game in the tests, so it hardly
  moved before the picture) and started from its start-up camera (an aerial view 262 m up). Now 1 - 0.98^(seconds x 60)
  like the game's 2% a game frame, restarted on the first live packet; world_view.gd logs `exposure: L .. k .. W ..`
  every fifth update. `FM3_EXPO_OLD=1` = before. Viewer W at Sebring 0.946 / 0.966 (two boots; game 0.953).
  CrownJewel grid **15.1 / 15.2 / 15.1 -> 14.8 / 14.7 / 14.3** (same boot). Sebring varies by boot (the frozen moment):
  17.1 on the last one.
  Ruled out on the way: **bloom** (the final pass's t4, read alone: < 1% of the top third at Sebring; it only adds where
  the scene is above ~1.5, 0.2% of pixels; bloomCutoff 2.01 / bloomScale 2), and **the sky's scale** (the game's sky
  shader `SKY_DIFF_1` is the texture alone; `FM3_SKY_K` 1.1 / 1.2 on top of skyScale: 17.1 -> 17.2 / 21.5, the top third
  13.3 -> 12.3 / 21.7: ours is right). Ours still has darks lighter (0-31: 20 vs 15) and highlights darker (192-255:
  ~20 under) than the game's in tone bins (scratch `tonebins.py`): the content's contrast, not the exposure.
  In-car: with the exposure adapting, the fitted in-car x1.5 (`IN_CAR_EXPOSURE`, now `FM3_IN_CAR_EXPOSURE` for tests)
  is taken back by the adaptation (as the game's own adaptation brightens its cockpit view): CrownJewel in-car x1.5
  and x1.0 give the same picture statistics (15.68 both; x1.2 14.53, its picture taken mid-adaptation). So pictures
  taken soon after a camera change carry the adaptation's state: compare after it settles (~3 s of game time).
  **Correction (2026-11-27 00:50):** that test was not in-car. The scratch grid script's camera switch never left the
  chase view (the viewer only saw camera vtable 82001C74, not the in-car 8200206C / 82034FC4), so the x1.5 never
  applied and nothing was "taken back". Use `tools/live/live_compare.ps1 -Cameras 2` for in-car pictures.
  **In-car exposure from the game's cockpit limits (2026-11-27 00:55):** the in-car view had drifted to 40.8 / 35.6 /
  30.9 (CrownJewel, live_compare cam3; 17-18 on Nov 24): the dark cabin pulls the adapted L below TrackLumLimits' 60,
  so the curve sat at its brightest (W 0.57) and the outside burned white. The game adapts in-car within
  TrackSettings `TrackCockpitLumLimits` (CrownJewel 30-117, every track lower than its outside minimum):
  `fm3_track_export.track_tone` writes Tone 'cockpit_lum' (all scenes patched), `_expo_k` uses it in-car
  (`FM3_NO_COCKPIT_LUM=1` = before). In-car **29.3 / 27.4 / 22.8** (W 0.739), grid and chase views unchanged. Still
  in-car: our cabin is near black where the game's dash is grey (the cockpit shader's light), the hands.
  Then the fitted in-car x1.5 (`IN_CAR_EXPOSURE`, from before the exposure pass) set to 1.0: in-car **23.2 / 22.5 /
  19.5** (grid and chase unchanged).
  Then a regression of the same night found and fixed: the SH-lit car parts (`fm3_carsolid`) had taken the library
  cockpit's parts too, before `_register_part` gives them fm3_cockpit.gdshader; their light comes with the directional
  sun only, which the cockpit's render layer leaves out, so the cabin went black. Cockpit parts are excluded now:
  in-car 23.2 / 22.5 / 19.5 -> **19.3 / 18.8 / 17.0** (grid 14.3 / 13.9 / 13.4). Over the last hour: in-car 40.8 / 35.6 /
  30.9 -> 19.3 / 18.8 / 17.0.
- **The car paint's light, decoded** (2026-11-26 evening; the user: "are we using the game's GI?"). The paint (ps
  e41e183a423e6f1b, vs a102319a5aef757b; register names from shaders_v11.fxobj container 47 and the car vertex
  shaders' tables) computes, in gamma space:
  `out = (paint x sunSH + highlights) x shadow + paint x o[5].xyz + reflection`
  - o[5].xyz, the **ambient**: transfer SH . shHemisphericalLightR/G/B (c38-40), the SH of TrackSettings SHTop /
    SHBottom per channel with the same hemisphere projection as shCubeMapDampnerLight (c37): per vertex
    `SHTop x a + SHBottom x b`, (a, b) = `fm3_carbin.env_sh`, already in the library as UV2. Unshadowed.
  - o[2].w, the **sun**: transfer SH . shDirectionalLightI (c36); the pixel shader takes SHDir (c179) x o2w x
    smoothstep((o2w x SHDir.r - (SHTransition - Width)) / 2 Width) (body: 0.5 / 0.3; n.l only with
    UseDiffuseInsteadOfSH). Measured, not derived: the game's o[2].w output by a live ps edit on the grid
    (`tools/research/gridterms.ps1` modes 13 / 14, with the 0.1 / 0.25 / 0.5 patches to undo the display) against
    our n.l per pixel: **o2w = 0.375 + 0.541 n.l** (rms 0.09; the SH-projected cosine; self-occlusion adds little).
  - shadow = min(track-lightmap smoothstep (trackLightMapParams), max(shadow map, MinShadowValue 0.25)), on the
    sun and the highlights.
  - Our decoded ambient against the game's o[5] on the grid: x1.05 median (0.96-1.11 per pixel).
  In `fm3_carpaint.gdshader` (game_amb, game_sun; world_view.gd sets SHTop / SHBottom / SHDir from the track's
  `_track.json`; `FM3_GAME_AMB=0` = the old fitted ambient and sun, `FM3_GAME_SUN=0` = the fitted sun only,
  `FM3_GAME_AMB_K` a test scale; `FM3_PAINT_DEBUG` 13 ambient, 14 n.l, 15 signed n.l, 16 the (a, b) pair). CrownJewel
  grid, paint pixels (the game's own paint mask from the probe): **14.98 -> 12.31**, the player's CR-X 15.6 -> 11.7,
  the AI cars 13.3 -> 14.0, whole frame 14.63 -> 14.39. The ambient alone (with the old fitted sun) was 16.5: the old
  sun x1.35 n.l^2 had been fitted together with a lower ambient.
  Sebring (the RSX is black): the pixels it changes 35.97 -> 34.05, the RSX 12.91 -> 12.92.
  **The other car parts** (trim, plastic, grilles, badges: opaque, not metal, with the baked pair) lit the same way
  (`fm3_carsolid.gdshader`; every car vertex shader carries the same SH constants), instead of Godot's flat grey
  ambient and sun: Sebring, the pixels it changes 50.8 -> 29.7 (they were grey, 77 against the game's 29), the RSX
  12.91 -> 12.70; CrownJewel grid 17.41 -> 12.91 (dark trim 25 -> 14, game 15), whole frame 14.21 -> 14.18.
  `FM3_CAR_SH=0`: off. No highlight on them yet (spec_amount 0; the game's per-material SpecularAmount).
  **Measuring:** the live tests now give the same picture run to run (two identical CrownJewel runs: 0.00, Sebring 0.12;
  before, 11 levels apart): the viewer's exposure updated every 10 frames, 5-10 s at the tests' 1-2 fps, so a picture
  could carry the start-up view's exposure. It now updates every 0.2 s on a slow viewer, the test picture waits for
  three updates on the game's view, and `FM3_EXPO_INSTANT=1` (set by live_compare / live_track) adapts at once, the
  frozen game's settled state. Whole-frame numbers from before this evening carry up to ~1-5 levels of that noise.
  The readback lags the curve by a frame or two, so L converges over several updates (RoadAtlanta 0.41 -> 0.395 ->
  .. 0.362): the picture now waits until L changes by < 0.002 an update. RoadAtlanta (identical runs 0.01 apart),
  old car light -> decoded paint + parts: whole frame 17.1 / 17.7 / 18.9 -> 17.0 / 17.5 / 18.7, the pixels it changes
  23.96 -> 20.30, the RSX 13.82 -> 13.66 (the same scene measured 20.2-22 before the exposure waited: that was noise).
  **The adaptation speed per track:** TrackSettings `ToneMapeDelay` is the luminance pass's blend a frame (MapleValley
  0.02 = the 2% measured in its capture): CrownJewel 0.05, RoadAtlanta 0.023, LeMans 0.15, NewYork 0.1, SunsetInfield /
  Tsukuba 1 (no adaptation lag), RoadAmerica 0.01. `fm3_track_export.track_tone` writes it as Tone 'delay' (all 17
  scenes patched); the viewer adapts by it (frozen-frame tests unaffected: they adapt at once).
  **RoadAtlanta's exposure (solved 2026-11-27, see below: the probe's formula, then our measurement's clipping):** the game's W there is 1.024 (`wtrack.ps1 -Index 16`), ours settles at 0.80 on the
  same moment: the game's scene before the exposure is ~1.15-1.25x ours (per pixel, uniform over sky / road / walls,
  more in the darks: an offset of ~0.07 fits as well as a scale), while Sebring's matched (0.953 vs 0.946-0.966). A
  x1.25 scene scale made RoadAtlanta worse (23.8 -> 24.8, another boot): not a plain scale. Our darks there are ~14
  levels too light (the black RSX's paint reflects bluer and brighter than the game's: rear window 54 / 55 / 51 vs
  46 / 42 / 37; the HUD's dark gauges). Next: which of RoadAtlanta's values differs (skyGain 0.15, DarkColor -0.1,
  LightCurveBlackPoint 10 / Boost -1 are its unusual ones).
  **Then measured directly (same boot):** the game's scene texture (the final pass's t0, output x0.25 by a live ps
  edit, display gamma off) against our picture without the exposure pass (`FM3_NO_EXPOSURE=1`), per block and per
  brightness band: **RoadAtlanta 0.341 vs ours 0.346, Sebring 0.539 vs 0.550 (ratios 0.98-1.01 almost everywhere)**:
  our scene is the game's. The gap is the game's L: Sebring's W 0.923 gives L = 0.539 = its scene mean; RoadAtlanta's
  W 0.764 gives L 0.433 = 1.27x its scene mean, and another boot read W 1.024 at what should be the same moment. So
  the frozen game's L depends on what came before the freeze (likely: FM3_FREEZE_TIME stops the luminance pass's
  time-scaled adaptation, leaving L where the intro camera left it). The earlier "scene x1.25" inversion was this.
  Read twice 30 s apart while frozen, RoadAtlanta's W stays 0.8127 (L 0.464, its scene mean 0.38-0.42): settled or
  stuck, not adapting. Over three RoadAtlanta boots L ~ 0.89 x mean + 0.13; Sebring (two boots) and CrownJewel (game
  0.398, ours 0.409) have no such offset, nor Motegi: scene 0.437 vs ours 0.442 (ratios 0.97-1.00), game W 0.906 vs
  ours 0.900 (both at the light curve's end), frame 14.1. A screen-region crop does not explain it (top-weighted
  fits RoadAtlanta, overshoots Sebring by 9%). **Open:** what lifts RoadAtlanta's L (its unusual values: skyGain
  0.15 (CrownJewel has 0.1 without an offset), DarkColor -0.1, LightCurveBlackPoint 10 / Boost -1, TrackLumLimits
  80-160); next, the luminance pass's input buffer itself (which pass writes the 32x32 it averages, from a capture).
  Our scene matches the game's on three tracks, so the remaining picture differences there are exposure, HUD and
  content, not the lighting.
  **The luminance chain, from a RoadAtlanta capture (2026-11-27, `tools/research/expo.ps1 -Index 16`):** the scene
  (1280 x 720 at the final pass's t0 address) -> `c244a21ac3a9be63` (four bilinear taps at +-1 texel, summed, x pc0.x
  = 1) -> 320 x 192 -> `c244` again -> 64 x 32 (four taps per 5 x 6 block: a regular subsample) -> `98c51b1e094205eb`
  (a loop of taps summed, x 1) -> 32 x 32 -> the luminance pass `4a17014edfabf5f0` (pc0 = 0.2126 / 0.7152 / 0.0722, the
  Rec. 709 weights; pc1.x = **0.023 = RoadAtlanta's ToneMapeDelay**, confirming the adaptation rate), then the bloom's
  bright pass (vc0 = LumMin / 255 0.3137, 255 / (LumMax - LumMin) 3.1875; vc1 = the dark curve's white 145 / 255). Every
  pass scales by 1: the sums are brought back by the resolves' exponent bias (RB_COLOR_INFO). So the game's L is a
  plain average of the scene, as decoded; RoadAtlanta's L ~0.13 above our measured scene mean stays open. Next: the
  intermediate formats (2_10_10_10: a clamp of bright areas?), the subsample's coverage, and reading the 32 x 32 result
  directly (a ps edit of the bright pass, which reads it as vs:t17).
  **Solved the same morning.** The shaders, read whole: `98c5` takes 16 bilinear taps per row of the 64 x 32 (u = k /
  16 + 1 / 32: columns 1-2 of every 4) and averages them (its constant is pc255 = 0.0625 / 0 / 0.03125 / 1, not pc0);
  the luminance pass takes 16 taps down the middle column (v = k / 16 + 1 / 32: every row pair), averages, weights by
  Rec. 709 and blends into last frame's L (t1, k_32_FLOAT at 18C25000) by ToneMapeDelay. The chain simulated on the
  game's own scene (`rap-p6`): 0.3995 against a plain mean of 0.410. A live test (scratchpad `lumstuck.ps1`): the
  luminance pass edited to output its fresh mean (`ps 4a17014edfabf5f0 float4((r0.x + r0.y).xxx, 1)`): the game's L
  0.4009 = the simulation. **Two errors were ours:** (1) the W probe: the final pass's vertex shader makes
  `o[1].y = (0.1 - B) / (W - B)`, not 0.1 / W; B (the curve's black point) is 0 on every track but RoadAtlanta's light
  curve (10 / 255), so only RoadAtlanta's L read ~0.03-0.06 high (the "offset"). `tools/research/wsolve.py` solves a
  probe shot for k / W / L with the track's curves. (2) The viewer measured L on its picture *after* the exposure
  pass, where everything above the white point is clipped: RoadAtlanta's game scene clipped at W averages 0.3666, the
  viewer read 0.367, the game 0.400. Now (world_view.gd `_expo_vp`) a 128 x 72 SubViewport of the same world through a
  copy of the camera, drawn once per measurement (every 10 frames), gives the scene before the pass, as the game's
  chain reads it (`FM3_EXPO_POST=1`: the old way). RoadAtlanta's grid, one boot: game L 0.371 (W 0.661), ours 0.377
  (W 0.670), before 0.334 (W 0.600); whole frame 22.9 -> 17.9. Sebring (little between W 0.97 and 1): both ways L
  0.580, frame 18.7 = 18.7 (game L 0.551, frozen before it settled); Motegi: both at the light curve's end, W 0.900 =
  the game's, 14.3 = 14.3; CrownJewel (two boots) grid 14.0 / chase 14.5 / in-car 17.6 against 14.3 / 14.6 / 18.2.
  The viewer is faster with it (CrownJewel offline, 900 frames x 2: 80.5 vs 77.0 fps): the old way read the whole
  1280 x 720 picture back every 10 frames. Also: while the world is frozen (FM3_FREEZE_TIME) the
  game's L stops adapting (0.390 for 10 s with the fresh mean at 0.401), so a frozen game keeps the L of the moment it
  froze: the live tests' FM3_EXPO_INSTANT is right only once the view has been still a few seconds (RoadAtlanta's
  freeze at 8 s lands on a close-up right after a cut, the game's L still at the top of its curve: use 11 s).
  The same-boot probe: scratch `lensiter.ps1 -Probe` (t0 / W / 0.5 shots after the variants); `wtrack.ps1` numbers
  repeated modes (w1, w1-1).
- **The AI cars' static-cube reflection is looked up wrongly** (2026-11-26 late; the user: the game's Eclipse shows
  a faint white line and blue higher up that ours lacks). Not screen-space: AI cars reflect the track's static car
  cube (their bool word 0x14 sets useStaticCubeMap, b130; the player's 0x13 reads the per-frame cube). The paint's
  reflection term alone (`gridterms.ps1` mode 3 against `FM3_PAINT_DEBUG=3`) shows it: the game's Eclipse flank
  reflects a bright white / yellow band (the grid stripes and kerb), ours is dark there, and ours puts an orange kerb
  on the rear bumper where the game's is grey. Lookup variants on the term (Eclipse paint |d|, all cars): as is 30.2 /
  18.8; x unflipped (`FM3_ENV_FLIP=1,1,1`) 28.7 / 18.0; yaw 90 / -90 (`FM3_ENV_YAW`) worse; yaw 180 (= a z mirror
  instead of x) 26.5 / 17.7; sharper (`FM3_ENV_LOD=1`) 31.2. Full render with the z mirror: Eclipse paint 13.10 ->
  12.87 but the AI cars 14.18 -> 14.48, whole frame unchanged, the flank too orange: no single flip is right.
  The game's cube drawn as tiles over the paint (`gridterms.ps1` mode 20: TFetch(7) at cube coordinates (1 + s,
  1 + t, face) in 64 px tiles) matched against our six faces under 8 orientations: mostly weak (0.2-0.3; few
  pixels per tile), but **the game's face 3 (-Y) correlates 0.66 with our face 2 (+Y, the sky)**: the face order or
  the face images are not what the lookup assumes. **Next:** probe the game's t7 with explicit directions (the
  shader's own CubeOp path, e.g. the six axes and diagonals, one constant colour per shot or one per screen region)
  and sample ours with the same game direction; that fixes face order, flips and env_flip together, and applies to
  every shader reading the static cube (carglass, glass, lamp, lamp_game, lensrefl all use env_flip (-1, 1, 1)).
  **Resolved the same night: it is not the static cube.** The game's t7 drawn as panoramas through the shader's own
  CubeOp lookup (`gridterms.ps1` mode 22: 128 x 64 px tiles of directions, x0.3; the picture repeats at exactly 128 /
  64 px, so the probe works) shows a dark near-field view (road lines, a car body, low sky), not CrownJewel's static
  car cube (mountains, stands, the grid's white stripes): on the grid the AI cars' "static" slot holds a per-frame
  dynamic cube. So the AI paint now reflects our live cube too (`FM3_AI_LIVE=0` = the static cube): the Eclipse's
  reflection term 30.2 -> 22.6, the Eclipse's paint 13.1 -> 11.3, all AI paint 14.3 -> 13.3, whole frame 14.20 ->
  14.17; its flank shows the near lines as in the game (`out/live/eclipse_ai_livecube.png`). Its dampener stays the
  live one (0.3; the game's AI path uses the static 0.5, not tried). The panorama also looks vertically inverted
  against our GL-convention reading, which needs checking before the same change goes to AI glass and lamps.
- **Race HUD** (2026-11-26 night; the user: "add the HUD elements, maybe customizable"): `godot/viewer/fm3_hud.gd`,
  drawn on a CanvasLayer above the exposure pass, fed by world_view.gd `_hud_feed` each live frame: a tachometer
  (rpm against the stream's redline, red zone, gear, speed), throttle / brake bars, a track map that builds itself from
  the player's path (no track file) with a dot per car, a digital speed readout and a debug line (both off by
  default). Each element: enabled, anchor (tl / tr / bl / br), offset, scale, colours; units kmh / mph. Defaults in
  `godot/viewer/hud_default.json`, overridden by `user://fm3_hud.json` or `FM3_HUD_CONFIG=<path>`; H toggles it;
  `FM3_HUD=0` off (live_compare / live_track and the scratch test scripts set it: the game's own HUD stays in its
  picture). `godot/viewer/hud_test.gd` draws it with made-up data. Trap found: a Control under a CanvasLayer has no
  size from its anchors (0 x 0): elements are placed from the viewport's size. Not yet: race position and laps (not in
  the stream), the game's own HUD look.
- **The menus' 3D scenes** are tracks in the game files (`Media/Tracks/UILivery, UIThumBig, UIThumbnail, UITrack,
  UIWhite, UIupgrades`): `build_track.ps1 -Track UIWhite` / `UIupgrades` build now (`fm3_pvs.py`: texture tables of
  one or two entries; `fm3_track_export.py`: empty mesh groups skipped). Rendered they are flat dark grey so far (a
  floor, a backdrop and the sky dome; the menus' light scale differs: their static cube is read x8). PLAN-NEXT.md 6.
- **The 3D crowd, static** (2026-11-26 night; the user: "the animated 3D crowd"): the game's own seated people
  instead of the dark crowd cards. `tools/fm3_spectators.py <FM3-files\game\Media\Spectators> out\spectators` writes
  every model (`models\<Name>_{Sit,Stand}.skinbin`: 14 crowd figures, and the photographer, pit worker and marshal
  standing) with each of its two textures as glTF, at detail levels 0, 2 and 3 (the skinbin's 7 levels); the UVs are
  unsigned 16-bit (u / 65536: checked on all 14 seated figures, faces / shirts / shoes in place; signed + 0.5 or a
  flipped v put faces on chests). `tools/fm3_crowd3d.py <..._track_NN.crowd> out\world\<scene>.gltf` writes the
  layout's people (figure, second index, position, facing) to `<scene>_crowd.json` (done for CrownJewel Ribbon_04,
  Sebring / RoadAtlanta / Motegi Ribbon_00). The viewer (`_crowd3d`, on where the file exists, `FM3_CROWD3D=0` off)
  hides the `crowd_people` cards and draws one MultiMesh per figure and texture (the figure modulo the 14 seated ones,
  the second index modulo 2 picks the texture), facing as the cards (`FM3_CROWD3D_YAW` for tests; 180 is worse),
  level 2 by default (448 triangles; level 3 above 8,000 people: Motegi has 24,299; `FM3_CROWD3D_LOD`). CrownJewel grid
  (one boot): off / level 2 / level 0: the pixels it changes 41.08 / 35.33 / 34.77, whole frame 14.36 / **14.01** /
  14.23 (the first boot: the stands 17.29 -> 15.41). Sebring (few people in view, 3,239 pixels): 41.0 -> 42.0, whole
  16.60 -> 16.62. Not yet: the animations (PLAN-NEXT 2), the game's
  crowd shading (TrackSettings Crowds dark / light: Godot's lighting here), the far crowd's sprites (the 'crowds'
  cards stay), pit crew / marshals (placement unknown).
  Then (00:00): the people's brightness x0.7 (fitted; the game's dark / light crowd shading not decoded) and every
  person in 3D (the game switches to sprites past TrackSettings' SpriteDistance, 150 m on CrownJewel, but its sprites
  are renders of these people; our only far "sprites" are the track's card sheet: `FM3_CROWD3D_SPRITES=1` does the
  switch, cards faded in past the distance). CrownJewel grid, one boot: cards 14.35, people x0.7 + sprites 14.12,
  the track's dark colour unshaded 14.19, **x0.7, all 3D 13.92** (the people's pixels 38.8 -> 29.3, mean 70 / 64 / 58
  against the game's 70 / 65 / 61). Viewer speed with the crowd (live_smooth, 30 s): 23 -> 22 fps.
  Tried: the person's second index as the pose (0 seated, else the standing model; figure 14 = the photographer,
  standing): worse on both (CrownJewel people 30.66 -> 32.99, Sebring 49.9 -> 50.9; `FM3_CROWD3D_POSE=1`). What the
  second index (0-5) and figure 14 mean is open: maybe animation variants (PLAN-NEXT 2).
  Measuring note: two boots' viewer pictures differed by 1.44 on average with the same settings (247 pixels by more
  than 10): a small whole-frame shift between boots; compare variants within one boot.
- **HUD race data from the game** (2026-11-27 morning): race time, place and laps on our HUD, from the game.
  - How they were found (all on the frozen CrownJewel grid race with the AI driving the player, the game's own HUD read
    off shots as the reference): the eight car objects hold no race position (`tools/research/allcars.ps1`: the only
    offset where the cars hold a permutation of 1..8 never changes: a car index at +2316); no float in memory follows
    the wall clock (the game ran ~85% real time minimized); the debug server got **`findf LO HI`** and **`findu LO HI`**
    (FM3-ReGPU `thirdparty/ReGPU/src/debug.cpp`, recorded as `patches/regpu-debug-findf-findu.patch`): on a frozen
    frame, `findf` around the HUD's race time (e.g. 24.293) gave a handful of floats; the one that equalled the HUD again
    after the race ran on is in **each car's physics object at +2772** (24.293 / 33.311 / 42.327 / 51.342 / 60.358 /
    69.378 against the HUD's 24.293 / 33.312 / 42.328 / 51.345 / 60.361 / 69.381). `findhex <physics>` listed the
    objects pointing at the physics object; dumped at two moments, one of them holds the **race position at +280 from
    its pointer** (1-based: 6 -> 5, then 4, with the HUD) and a **track segment at +92** (245 -> 548 along the lap,
    140 right after the line). Its class: the word 500 bytes before the pointer is 0x8286B06C. No lap counter was found
    within 2 KB of it, nor the race's lap total. Scripts: `tools/research/raceclock.ps1`, `allcars.ps1`.
  - The stream: FM3E **v9** (FM3-ReGPU 478cd0f): race clock, place, segment (the recomp finds the participant by a heap
    scan once per physics object). The viewer counts laps from the segment's drops (the first crossing after the grid
    starts lap 1, as the game's "LAPS 0" -> "1"), and from them last / best / current lap times.
  - Checked live (game and viewer side by side after 70 s of race): place 5/8 = 5/8, laps 2 = 2, race time 01:09.650
    (game) / 01:09.647 (viewer), gear 3, 129 km/h on both. The tach now reads 0-10 for redlines up to 10,000 (the
    game's dial for the CR-X's 9,500). With last / best / lap rows (second run, 70 s): race 01:09.378 / 01:09.375,
    last and best 00:50.396 / 00:50.326 (our lap starts when a packet shows the segment's drop, ~70 ms after the game's
    line), lap 00:14.175 / 00:14.172, place 8/8 both. Not yet: the lap total ("/3": `"total_laps"` in the HUD config), a lap counter
    for a viewer started mid-race (it counts from when it starts).
- **Lamps and lenses on the per-frame cube** (2026-11-27): the game's lamp shaders (tail_light 7f4b46775654ee5b,
  textured reflector, reverse) read t3 under bool 130 (the AI cars: the "static" slot, which on the grid holds a
  dynamic cube, as the paint's t7) and t2 otherwise (the player's per-frame cube): `fm3_lamp_game.gdshader` now takes
  the live cube (bound in `_lamp_material`; `FM3_LIVE_LAMP=0` = the static cube), and the lenses do too
  (`fm3_carglass` live_lens; `FM3_LIVE_LENS=0`). CrownJewel grid, one boot each: the lamps' 4,211 pixels 15.53 ->
  10.87 (61 / 28 / 26 against the game's 62 / 27 / 25), the lenses' 3,620 pixels 18.93 -> 12.25, whole frame 14.10 ->
  14.08 and 14.11 -> 14.08.
- **Road lines without a mask** (`rdline_diff_opac_2`, Motegi's white lines; disassembled 2026-11-26): texture x P[0].z
  (0.6 there) x the lightmap, opacity = the texture's alpha. We cut them out at full brightness: solid white edge
  lines where the game's are dimmed and worn. Now exported dimmed by P[0].z and alpha-blended
  (`fm3_track_export.py`). Motegi (rebuilt): the lines' region 18.7 -> 12.9, whole frame 15.0 -> **13.5** (two boots
  that froze at different spots: not a strict A/B, but the line now looks like the game's in both).
- **Per-colour base textures for library cars** (2026-11-26): each Combo_Colors row names its BaseTexture; 44 of the
  510 cars switch it per colour (REN_5Turbo_80: colour 1 `nodamage` = red decals, 2 / 3 `nodamageblue`, 4
  `nodamageblack`; Shelby GT500s, Saleen S281s, the SSC, Volvo C30 ...). The library exported only `nodamage`, so a
  silver-blue R5 Turbo (colour 3) showed red "TURBO" lettering where the game's is blue (RoadAtlanta). New
  `tools/fm3_car_basetex.py work\assets\cars <gamedb.slt> out\cars` adds the alternative textures and
  `<car>_basetex.json` {colour: stem} beside a built library car (run once after fm3_car_library.py; done for all
  44), and world_view.gd swaps them into the paint and nodamage materials when it attaches the car (log line "uses
  base texture"). Checked in a live RoadAtlanta run (the R5 in colour 2 took `nodamageblue`); the decals were too
  small in that boot's frame to compare by eye.
- **Per-track shadow colour** (2026-11-26, 11:15): a car's / person's sun shadow on the track now darkens it to the
  track's `ShadowColor` (TrackSettings.xml, gamma; in linear per channel) instead of one fitted strength 0.85, which
  was CrownJewel's own value (0.32 / 0.37 / 0.45 -> ~0.11 linear = 1 - 0.85 + a blue tint). The values vary: Sebring
  0.20-0.34 (darkest), RoadAtlanta 0.49-0.53, Motegi 0.53-0.63 (lightest). In `<track>_track.json` (exporter; the 17
  existing side files patched), `shadow_tint` in fm3_baked / fm3_baked_blend / fm3_blend, `FM3_NO_SHADOW_COLOR=1` =
  before, `FM3_SHADOW_K=<s>` a single strength for tests. CrownJewel neutral (whole 15.6 -> 15.7, the CR-X's shadow
  11.1 -> 10.8); RoadAtlanta better everywhere (right road 80.3 -> 70.0, mid road 22.1 -> 20.5, whole 16.9 -> 16.6).
  The shadows' length / extent at RoadAtlanta is still the larger part of that gap (below).
- **RoadAtlanta's car shadows are wrong** (found 2026-11-26, open): our cars throw long, dark sun shadows forward and to
  the right across the road where the game's car shadow is short, under the car; the right side of the road 49 / 48 /
  50 against the game's 130 / 127 / 127 in one boot; with the viewer's sun shadows off (`FM3_NO_SHADOWS=1`, test
  switch; `--no-shadows`) 121 / 119 / 123, whole frame 16.8 -> 15.9 (last night's runs show the same). The viewer
  casts them along TrackSettings `ShadowLightDirection` (RoadAtlanta: (0.787, -0.480, 0.615), 29 degrees high, with
  `OverrideShadowLightDirection` 1; Sebring's is steep, -0.79, and looks right). Next: find which direction the game
  uses for car shadows (the override flag suggests the track's direction is not the cars'; check the sign / axis
  conversion against a game shot with a long shadow), and the shadows' darkness (ShadowColor 0.49 / 0.50 / 0.53).
- **The asphalt's fine grain** (the user's "rough asphalt look"): our road recipes equal the game's code (Sebring's
  `road_2blnd_3` decoded: grain at world xz x P1.x, the second layer at UV x P1.yz, v = the blend value's green;
  colour g x P0 + A x v x (g + P2 - g x P0)), and the grain textures have their full mip chains (BIX0: 512 x 512, 10
  mips), but our box-filtered mips averaged the speckle away a few metres out. A mip bias on the base texture only
  (`fm3_blend.gdshaderinc` grain_bias, default -1; `FM3_GRAIN_BIAS`): road detail (mean neighbour difference) Sebring
  near / ahead / right 14.2 / 7.5 / 6.1 -> 16.9 / 10.0 / 7.7 (game 17.1 / 10.3 / 8.3); CrownJewel whole frame 6.6 ->
  8.0 (game 8.7), stripes 9.7 -> 13.6 (game 14.3). Per pixel: Sebring about the same (-2 better: 23.9 -> 23.0),
  CrownJewel 15.3 -> 15.7 (added detail is never pixel-aligned with the game's). A judgement call for the look:
  `FM3_GRAIN_BIAS=0` = before.
- **Per-vertex light for the `*_nolm` track shaders** (2026-11-26 morning): the CrownJewel pit wall (`facility_R`,
  `barr_shad_diff_spec_nolm_1`) had no lightmap in our scene and fell back to Godot's own lighting (greyer, darker).
  Disassembled: texture x lerp(DarkColor c247, LightColor c248, vertex light), the light baked per vertex as an ARGB8
  colour at byte 20 of the stride-24 vertex (A = 255). `fm3_track_export.py` now writes it as COLOR_0 with
  `fm3_vlit` on the material (48 materials on CrownJewel: walls, fences, poles), `fm3_baked.gdshader` use_vlight draws
  it (`FM3_NO_VLIGHT=1`: the old way). Live CrownJewel grid, one boot: wall face 41.6 -> 11.4 (204 / 159 / 123, game
  210 / 164 / 129), wall top 21.4 -> 17.7, the right-side wall 18.2 -> 9.8, **whole frame 17.0 / 16.6 / 15.9 ->
  15.2 / 15.3 / 15.3**. Checked in the code for the kinds CrownJewel uses most (`FM3_DEBUG_MAT=_` lists them):
  `barr_shad_diff_spec_nolm_1` (188 uses), `diff_spec_vert_nolm_1` (84), `diff_nolm_vclr_1` (35) and
  `chain_diff_spec_opac_2_2sd_nolm` (28) all draw texture x lerp(c247, c248, the vertex value); the see-through ones
  (chain fences) keep Godot's lighting (the viewer branch takes opaque materials only). Sebring / RoadAtlanta have
  no such meshes: their `diff_1_nolm` is lit at run time (texture x lerp(shad_color, 1, shadow) x (N.L x sunColor
  + ambColor), constants set per frame) and covers 0.3% of Sebring's grid view. Also tried: no second block
  compression of the textures (`FM3_NO_COMPRESS=1`, test switch): no change (15.3 both).
- **16x anisotropic filtering** (project.godot; was Godot's 4x; the user: the asphalt lacks its rough look in
  general): the road is seen almost edge-on from the cameras, where 4x falls back to blurred mips. One Sebring boot:
  road regions 20.5 / 20.4 / 20.5 -> 19.9 / 19.6 / 20.1, wall 15.9 -> 15.3, whole frame 22.4 -> 21.8; CrownJewel grid
  17.0 / 16.9 / 16.5 -> **16.7 / 16.5 / 16.0**. A finer mip bias (`FM3_MIPBIAS=-0.5 / -1`, test switch) adds detail
  that is not the game's (per pixel worse); `FM3_ANISO=<n>` overrides the level for tests. Still half the game's
  fine detail on the far road (3.7-4.0 against 7.1-11.3, mean neighbour difference): our mips are Godot's box-filtered
  ones from the top level, the game's files carry their own mip chains (not used yet: `_bind_textures` regenerates).
- (Before that) **Track stripes too clean and bright** (the user, 2026-11-26: they lack the worn, driven-over look of the game's
  and its rough asphalt showing through). Cause in the code: the main road-line shader `rdline_blnd_spec_opac_3` is
  baked by `tools/fm3_track_export.py` (~line 1209) as the line texture alone, alpha = its mask, dimmed by a fitted
  0.6. The game's code (captured ps 94e08de1, PLAN-CARS "Road lines") is `lerp(c0 asphalt grey 0.157, t0 line,
  t1 wear mask)`, t1 = material slot 1 (tyre marks / dirt, mostly white; on CrownJewel's start boxes id 632) at the
  lightmap's UV x P2.xy: the mask is what lets the asphalt through where cars drive. Next: export these meshes as a
  family record like `rdline_blnd_diff_spec_opac_3` (fm3_blend.gdshaderinc mode 17: `mix(tint0, t0, t1) * tint1.x`
  with tex1 at uv23 x scale1), tint0 = the material's P0, scale1 = P2.xy, opacity from the mask; drop the fitted 0.6;
  rebuild CrownJewel / Sebring and compare the stripes (CrownJewel grid's right-side kerb stripes: ours 141-163,
  game 115-136).
- Still open: the RSX's lenses are less pink than the game's (G 37 vs 65); a thin strip at the roof's rear edge is
  dark in ours (46) where the game's is bright (139); the top rows of the rear window are brighter in ours (54-60
  against 14-24).
- Paint sharpness: the game's car cube is six 256 x 256 faces with 4x MSAA, three a frame (NOTES); a 256 px / 4x MSAA
  live cube here (`--live-cube 256 --live-cube-faces 3 --live-cube-msaa 4`, or `FM3_LIVE_CUBE=256,3,4`) changed the
  RSX roof's detail 12.0 -> 12.7 only (game 23.0): resolution is not what makes ours softer. The roof reflects about
  half as bright as the game's (52 vs 108; the same clouds, lower contrast); a 1.5x live-cube reflection gives 80 but
  worsens the whole frame (23.2 -> 24.7): the roof alone is under-lit. Next: the RSX's baked sky weight on its roof
  (library UV2, `fm3_carbin.env_sh`) and the Fresnel at the chase camera's angle against a ps edit of the game's paint.

The user's last question was whether to chase the remaining uneven steps or call it good enough: ask.
1. Smoothness left: the speed jitter's p95 (24-41%): check against the game's own frame times (the FM3V timestamps'
   spacing, `live_record.py`) before changing the viewer; the 17-20 ms delay could shrink to ~1 frame if the jitter
   allows.
2. Wheels: spin and steering (the car object's wheel matrices at +0x90.., four placed and their spun/steered copies).
3. The crowd and people: animated in the game, static captured silhouettes here.
4. The player car's interior parts (gauges, driver) for the in-car views.
5. Props for the other layouts (another `.pvs`), other tracks; attaching cars without starting at the capture's grid.
   **Done in a first form (2026-11-24):** `tools/build_track.ps1 -Track <Name> [-Ribbon NN]` builds any track's scene
   from its files; "FM3N" names each car (media name, Combo_Colors colour, paint type: car object +0xC44) and the
   viewer attaches the car library's model (`tools/fm3_car_library.py` -> `out\cars`) to any car the scene lacks.
   Test: `tools\live\live_compare.ps1 -Gltf out\world\crownjewel.gltf` (capture-free CrownJewel: all eight cars from
   the library). Library cars as bright as the captured ones since 2026-11-24 (PLAN-CARS). Capture-free scenes have
   the game's sky (the sky dome's textures: the last .pvs texture entries with flags 1) and sun (TrackSettings.xml
   ShadowLightDirection): live CrownJewel grid vs game 46.0 / 36.0 / 27.1 (grey sky, default sun) -> 21.7 / 21.7 / 20.0
   (captured Ladera: 20.7-20.8); then crowd cards without lightmaps, road lines blended by their mask (fitted colour 0.6),
   library wheels / calipers: **20.4 / 20.2 / 18.5** (game and Godot pictures line up within 1 px in all three views:
   the rest is shading and content: HUD, the player's paint, crowd, lighting); the crowd from the .crowd files (FM3-FORMATS) 20.4 / 20.1 / 18.5; the paint summed in gamma space with refitted
   reflections (PLAN-CARS) 20.2 / 19.9 / 18.2; the game's liveries (below) 19.9 / 18.6 / 18.2.
   **The frozen grid skipped the per-car update (found 2026-11-24):** there the game sends no drawn-camera frames, so the
   viewer took its hand-off path, which only placed the cars: has_live (the player's live cube), brake lights, the
   in-car switch and wheel blur never ran in grid pictures (they did after an RB press and in races). Now both paths run
   `_update_live_cars`. With it: the player's paint on the live cube at x0.3 (CR-X 10.4), its glass dim (the game's
   per-frame cube sees its own cabin: CR-X glass 17.1 -> 12.4), AI glass blended in gamma space at reflection 0.25.
   live_compare's picture also waits for the liveries and 3 frames more, and keeps the viewer's stderr (godot.err.log).
   Live: captured Ladera 19.8 / 18.8 / 17.7 (in-car 19.2 / 18.9 / 17.6), capture-free CrownJewel 19.9 / 18.4 / 18.0.
   **In-car while moving (open):** at 71 km/h our right A-pillar sits left of the game's (race6 in-car 25.9 / 28.2 /
   28.7). The camera's offset from the car grows with speed (-0.23 m at 5-10 m/s, -0.11 m at 30-45 m/s: the game's head
   lean easing as acceleration drops); sampling the cars later or earlier than the camera (`--live-car-lead` ms, new;
   `live_compare.ps1 -ViewerArgs`) does not help (-9 / 0 / 4.5 / 9 ms: 26.2 / 25.9 / 26.5 / 26.9): not a timing gap.
   Next: compare the cockpit's yaw against the camera's in the stream (head turn into corners?).
   **Liveries (custom paint):** `tools/live_liveries.py <FM3 run dir> <gamedb.slt> out\cars\live_liveries <viewer log>`
   while a race is loaded: one traced frame through the debug server, every car-paint draw's t0 read from guest memory
   (peek) and decoded, named by its paint colour (c118 = the car's Combo_Colors RGB, the cars from the viewer's FM3N
   log); the viewer polls the folder and lays each livery over its car's paint colour. 8 cars in ~8 s; the player's
   yellow CR-X 35.0 -> 12.5. Needs ReGPU's debug server (play.cmd has it on). Since 2026-11-30
   `tools\live\liveries.ps1` does it in one hidden boot (through bg_run): needed once per PC / save (out\cars is not
   in git; the first PC lacked it, so its chase view showed the CR-X red): grid 14.2 / 14.9 / 13.1 -> 13.9 / 13.4 /
   13.0, chase 15.4 / 15.7 / 14.0 -> 14.8 / 14.1 / 13.6. Trap (2026-11-30): the liveries are keyed by the car's
   name alone, so another race's run overwrites them (a Free Play race's CR-X replaced the grid's yellow one), and
   without the viewer's car names (its log) the tool guesses cars by colour (it named a GTO and a Supra that were not
   in the RoadAtlanta race and missed the RSX). Fixed the same day: keyed `<car>_c<colour>` and merged into the index
   (the viewer looks that up first, the old name-only key as a fallback); `live_track.ps1 -Liveries` reads the race's
   liveries after the viewer is up, named by its log: on RoadAtlanta 8 more entries, the grid's 8 kept. Still missing:
   the banner on the RSX's rear window (the game draws it on the glass; our liveries reach the paint only).
   Viewer speed there (RX 6650 XT, 720p, MSAA 4x, game uncapped beside it; `live_smooth.ps1 -Gltf`, 30 s): 32 fps,
   the same as the captured Ladera (33); the live reflection cube costs ~40%: `--live-cube-faces 2` 40 fps, `1` 45,
   `--live-cube 0` 52 (faces not rendered keep their last picture: reflections lag; default stays 6). With the game
   capped (`-GameEnv FM3_MAX_FPS=60`) 36 fps and speed jitter median 1.0% / p95 5.2% (uncapped 4.1% / 17.6%), but
   35 ms behind the game instead of 11.
   In-car (2026-11-24, `live_compare.ps1 -Cameras 2`): the cockpit's windows as the game's cockpit_glass (clear, a
   highlight only), the cockpit unlit by the sun (FM3: SHCockpitDir 0; render layer COCKPIT_LAYER) and the in-car
   exposure x1.5 (the game shows the outside brighter from the cockpit), gauges at gain 0.25: capture-free CrownJewel
   34.8 / 36.3 / 36.7 -> 17.0 / 17.6 / 18.4, captured Ladera 37.6 / 38.6 / 37.5 -> 20.6 / 19.8 / 18.9. Left: the HUD,
   the driver's hands, the cluster housing (bluish grey, the game's black).
   Mirrors (`fm3_mirror.gdshader`, `--mirrors 0` = dark glass): one 512x256 viewport per cockpit mirror, rendered
   only in-car; the glass looks itself up through a camera at the reflected eye framing it, the picture comes from a
   rear camera (40 deg, 6 deg up from level, fitted; the middle mirror straight back), as FM3 renders its mirror as a separate scene. The CR-X's
   middle mirror then shows the stands and the run-off behind like the game's, framed a little lower; in-car vs game
   17.4 / 17.8 / 18.6 (dark glass 16.8 / 17.4 / 18.3: a framing offset costs more pixel difference than flat glass).
   Their cost in-car (`live_smooth.ps1 -Cameras 2`, capture-free CrownJewel, 30 s): no mirrors 33 fps, three every frame
   26, one a frame in turn 29, plus a 300 m far plane 30 (kept: one a frame, 300 m). The cabin's plain surfaces: `fm3_cockpit.gdshader` (unshaded: albedo x baked
   brightness x a hemisphere by facing, top 1 / bottom 0.05 fitted; no sun, no sky reflection, which had tinted the dash
   blue): capture-free in-car 17.5 / 17.9 / 17.3; captured Ladera grid 20.0 / 19.2 / 18.1, in-car 19.1 / 18.9 / 17.6.
   Vertical cabin faces still too dark (A-pillar 3 vs the game's 13); tried: the game's SH numbers as a top light (all
   black) and a flat light (roof liner 88 vs 16). live_compare's picture waits (up to 10 s) for the library cars. Open: the player's
   custom paint (the livery layer: the car object holds only the database colour, +0x9A0 etc.,
   `FM3_LIVE_DUMP_CARS=1`), crowd sprites, the sky dome's seam line, the sea's colour.
6. Then stage B: ReGPU skips what Godot draws.

- **The HUD's own files (2026-11-27):** the race HUD is the UI scene `947_hud` (`Media/UI/scenes/ui4`), built from
  the textures of `Media/UI/Textures/I_Map/I_HUD` (`tools/fm3_hud_textures.py`); our tach was first redrawn by eye
  from the game's shot (grid with ours on: 14.3, ours off 14.0-14.3: no whole-frame change). PLAN-NEXT has the list.

## Stage B: the game leaves the race to Godot (2026-11-27, a switch)

- **What the user asked:** boot the game and load into races without the game's own rendering costing the frame rate;
  a switch for now. **How to use it:** `play-godot.cmd` (frame-ir) starts both, stage B on for that run; or launcher Settings "Godot renders races (stage B)" (settings.ini `stage_b=1`; it
  turns the live stream on too), start the game, start `live.cmd` (CrownJewel's scene; another track: `live.cmd --gltf
  <abs>\out\world\<track>.gltf`). The viewer's window shows the game's own frames while the game is in its menus and
  draws the race itself once a stage B race runs. Input still goes to the game (a pad works whichever window has the
  focus).
- **The game's side** (FM3-ReGPU `src/hooks/stage_b.cpp`, NOTES.md 2026-11-27 afternoon): in races it skips the scene
  renderer's world steps, the crowd (`sub_828878C0`), each car's draw after the live stream took it, the mirror, the
  reflection cube and the car shadows, and caps the race at `stage_b_fps` (120). Frozen CrownJewel grid, same boot:
  2,663 -> ~300 draws, 225 -> 360 fps (cap lifted), GPU 1.6 ms a frame left (clears, post-processing, HUD at 4x MSAA).
  The game's window keeps its HUD over a flat grey.
- **The menus in the Godot window:** ReGPU's frame feed (FM3-ReGPU `patches/regpu-frame-feed.patch`, `REGPU_FRAME_FEED`,
  turned on by stage B: `out/run/frame_feed.bin`, ~30 frames a second, read back without waiting for the GPU) with a tag
  (the renderer scenario, stage B active); world_view.gd `_game_feed_update` shows it full-window unless stage B is
  active (`FM3_GAME_FEED=<file>` / `0` off). Checked: the title screen came through; the race was drawn by the viewer.
- **The viewer follows the game's track** ("FM3T", once a second: the last Media/Tracks folder the game opened a file
  in): another track than its scene, with `out/world/<track>.gltf` built, and it starts again on that scene (checked:
  CrownJewel -> RoadAtlanta from Free Play). A track not built is logged with its build command. The game's last frame
  stays up while the game shows nothing new (loading screens).
- **After the user's first drive (2026-11-27):** the game's own HUD and its race menus (pre-race, pause, results) are
  laid over the viewer's race: the game's frame with its flat grey keyed out (the key = the most common colour on a
  sparse grid of the frame; our HUD set aside; `FM3_GAME_HUD=0`: ours instead). The cockpit view shows the player's car
  (the game now streams cars it does not draw). The car shadows' window (2-3 m around each car) follows the cars as
  drawn (interpolated), not their newest packet, which ran a metre ahead at speed: the user's popping shadows under
  moving cars (not checked in motion yet). Behind the game's frames (menus, the pre-race orbit) the viewer draws no 3D
  and no reflection cube (~20 -> 130-290 frames a second, every feed frame shown); a feed read caught mid-write keeps
  what is shown (it flickered to the viewer's own scene). `FM3_SHADOW_HQ=1`: sharper sun shadows (opt-in).
- **Second drive's fixes:** in-car views use a 5 cm near plane (the scenes' 0.3 m cut the roof lining away); the
  pre-race orbit is drawn by the viewer (stage B covers it); the game's overlay treats a grey darker than its key as a
  black layer at that opacity (the pre-race menu's vignette, the HUD's dark panels came out as grey bands), and the key
  only follows mid greys, gradually.
- **Open:** the layout (Ribbon_NN) is not matched (a scene is built for one layout); the race's own menus (pre-race, pause, results) are only in the game's window (the game's flat-grey
  frame could be keyed and laid over the viewer's race); leaving a race back to the menus not yet tested; the game's
  remaining fixed GPU passes in a stage B race.

## The user's notes of 2026-11-27 evening (worked through 14:09-24:00)

- **Wheels not turning (stage B):** the game puts a wheel's spin into its matrix (car +0x190) when it draws the car,
  which stage B skips: the streamed wheels kept steering and suspension only (0-0.6 degrees a viewer frame at 35 m/s).
  The viewer spins them (`_spin_wheels`: about the axle = the car's up x its direction of travel, by distance over a
  0.31 m radius; FM3_WHEEL_SPIN=0 off): 28-85 degrees a viewer frame at 32-41 m/s now. `FM3_WHEEL_LOG=1` logs it.
- **Brake lights:** binary in the game (its own shots: the CR-X's lamps fully lit at a 7% brake, dark at 0). The
  viewer's followed the pedal and faded over 0.25 s, and lit the AI cars' from their deceleration (also when they only
  lifted off): now on / off with no fade, from each car's own brake ("FM3B", FM3-ReGPU live_camera.cpp: every race
  participant's physics object matched to its car).
- **Countdown vignettes:** the overlay's key was the frame's most common grey, which in the countdown is the vignette's
  darkened edge; the undrawn centre then covered the race as a grey ellipse. The key is now the lightest neutral grey
  seen at least 3 times (the game's overlays only darken its undrawn scene): on the game's countdown frame it picks
  the centre grey (0.392, the old rule 0.376); live, the countdown shows the race under the vignette.
- **Badges "sunken":** the game draws them polished (Normal.xml badge: SpecularAmount 4, power 128, Fresnel 0.15 .. 1
  x (1 - cos)^1.5, CubeScale 1; emblem 1 / 75 / power 1); ours were matte (the library's roughness 0.6, no
  reflection) beside the glossy paint. `fm3_carsolid.gdshader` now has the game's Fresnel reflection of the live cube
  (refl_on) with those values for badge* and emblem* (FM3_BADGE_REFL=0: as before). Not yet compared against a game
  close-up.
- **Crash damage (research, next):** the car vertex shaders deform by a 3D damage lattice around the car: the vertex
  position scaled into grid cells (vc4 / vc5 / vc8-10), clamped to the grid (vc7 / vc11), the lattice table at vertex
  fetch 94 (two float4 per entry, interpolated across the cell into one amount), the vertex moved along its own
  direction by it, clamped by vc6 (damageClamps); e.g. vs_0b663c87079d33bf (shadow pass). The damage textures:
  `damage*.xds` / `damagelights*.xds` per car folder.
  **Decoded further (2026-11-27 evening, capture with the game's constant numbers, paint VS a102319a5aef757b):** the
  lattice is 10 x 10 x 10 cells on every car (vc116-118 = 10), fitted to the car: origin vc41 (its back-left-bottom
  corner, e.g. -0.93 / -0.59 / -2.00 m), inverse extent vc42 (0.54 / 0.62 / 0.25 = 1.86 m wide, 1.61 high, 3.98 long),
  the model's position offset vc190, clamps vc58 = 0 .. 1. Table = vertex fetch 94, 1,000 entries x 32 bytes (32,000):
  per cell its 8 corner amounts, blended trilinearly by the position in the cell; the vertex moves by the amount along
  a per-vertex damage direction (vertex stream 95, offset 7, 3 normalized components: not in the car library's export).
  Undamaged: all zero. The game writes the table through the B0000000 mirror of physical memory (e.g. B0DF1000).
  **Not found yet: which table is which car's.** The B pointers sit in allocator-like records (400722xx, stride
  0x40-0x50, no vtable before them) and a render list (460Cxxxx); no pointer to a table, its fetch word (addr | 3) or
  its B address within two levels of the car objects or of the car draw's arguments (r3, r5-r9; scripts in the
  scratchpad: argscan / vbscan / holderscan). Next: hook the call that binds fetch 94 inside the car draw (sub_828329C8)
  and take the address there (with stage B, run that part of the draw and skip the drawing); then stream the 32 KB
  table per car when it changes ("FM3D"), and deform the library car's vertices on the CPU when it does (normals as
  the direction until the direction stream is exported).
- **Crash damage, built (2026-11-27 afternoon):**
  - *Which table is whose:* ReGPU got a fetch watch (`regpu::SetFetchWatch` / `TakeFetchWatch`, FM3-ReGPU patch
    `regpu-fetch-watch.patch`): each draw reading a 32,000-byte vertex fetch 94 records the buffer's address and the
    vertex constants 41, 42, 190, 58 and 11 (vc11 = the draw's world translation), each address once. FM3-ReGPU
    `live_camera.cpp` DamageFrame: while known cars have no table, stage B pauses for 0.5 s (`StageBHold`, the game draws
    its cars), every 2 s; each table goes to the car whose body is nearest vc11 (within 2 m; on the grid 0.75 m off).
    CrownJewel grid: all 8 cars in ~15 s (the first probes see few car draws). Log: `live: car X damage table Y`.
  - *Stream:* "FM3D" v1, 8,080 bytes: car, chunk 0-3, vc41 / vc42 / vc190 / vc58, 8,000 bytes of the table (big-endian
    floats). Tables are hashed 4 times a second; a changed one (and every one every 2 s) is queued and sent one car (4
    packets) a frame, through a 1 MB send buffer: 32 packets at once were mostly dropped (one car's in 15 s).
  - *The formula (paint VS a102319a5aef757b, decoded line by line):* P = car-space position (local x w + vc190);
    g = (P - vc41) x vc42 x 10 per axis; cell = clamp(floor(g), 0, 9), index z x 100 + y x 10 + x, 8 floats: the first
    float4 = the corners at y + 1, the second at y; components (x0 z0), (x1 z0), (x1 z1), (x0 z1); amount =
    lerp(lerp(c.x, c.w, fz), lerp(c.y, c.z, fz), fx) of the y-lerped corners, saturated, clamped to vc58. The vertex
    moves by amount x 2y (x, sqrt(1 - x^2 - z^2), z), (x, y, z) = the stride-40 vertex's damage word at 28 (11:11:10,
    `fm3_carbin.damage_dir`). On the NSX it points inward (cos with the normal -0.2 .. -0.8), 0-30 cm.
  - *Car library:* `<car>_damage.bin` (fm3_car_library.py, `--damage-only` writes just these: 510 cars in ~20 min): per
    body part its positions and directions and the glTF meshes using it. Godot's glTF import drops each mesh's unused
    vertices and keeps positions 16-bit in the mesh box, so the viewer matches by position (0.5 mm grid + neighbours):
    0 of ~70,000 vertices unmatched per car.
  - *Viewer (`world_view.gd` _damage_packet / _damage_update):* a car's new table rebuilds its body meshes' vertices
    (normals unchanged), at most every 0.5 s a car, ~3 ms of work a frame (first time ~0.45 s of work over ~2 s per car,
    including the one-time cell set-up). FM3_DAMAGE=0 off, FM3_DAMAGE_LOG=1 packet counts.
  - *Tested by writing tables* (scratchpad dmgpoke.ps1: grid test + viewer, debug-server `poke` of the cells z 0..2 to
    1.0 on every car): 8 of 8 cars deform, the rear bumpers of the cars ahead push in (374 pixels changed in the view).
    Not yet seen with a real crash; the damage textures (damage*.xds, the scuffs) are not used yet.
  - *A real crash* (scratchpad dmgcrash.ps1: grid test, the virtual pad at full throttle 14 s then full left 4 s into
    the pit wall, frozen, then FM3_STAGE_B 0 live so the game draws its cars): the game's tables changed on 3 cars and
    the viewer applied them (repeat updates ~20 ms of work over ~150 ms; the first ~0.4 s with the cell set-up). The
    game's CR-X lost parts (its rear bumper lies on the ground beside it, two small pieces too) and has scuffs; the
    viewer's CR-X shows neither: **detached parts** are another mechanism (the car's part list / debris objects, not
    the lattice: find which flag hides a part, e.g. by comparing the car's part records before and after) and the
    **scuff texture** (damage*.xds blended by an amount) is not used yet. Shots: scratchpad dmg\crash.png (viewer),
    game-crash-drawn.png (game).
- **Optimizing the viewer (measured, frozen CrownJewel race in stage B, 1280 x 720, vsync off, `FM3_FPS_LOG=1`):** the
  viewer is bound by Godot's draw-call submission on the CPU, not the GPU: 31-36 fps at ~5,800 draw calls; the 3D
  crowd's 36 M of the 43 M triangles, MSAA and the shadows changed nothing. Our own script is ~7 ms a frame (cars 2.7,
  exposure 1.8, feed 1.4, ~135 packets 1.1). The live reflection cube's faces each draw the whole scene: 6 faces a
  frame 31-32 fps, 2 faces 44-46, 1 face 45-51; its far plane at 300 / 150 m ~37. **The cube now renders 2 faces a
  frame** (each renewed every third frame, ~15 times a second; `--live-cube-faces 6` as before). Next (planned):
  fewer draw calls in the main view: the track's meshes are grouped by (shader, texture, lightmap, parameters), 2,454
  on CrownJewel with 842 lightmap textures; packing the lightmaps into atlases in fm3_track_export.py would let the
  groups merge (per material and spatial cell, to keep culling), then rebuild the tracks. The game's per-instance LOD
  distances (.pvs instances, e.g. 80 / 160 / 240 m on ~500 of CrownJewel's 2,635) could then become visibility ranges.
- **Parts knocked off ("FM3P", 2026-11-27 ~16:30-17:00):** after a damage change (1.5 s after it settles) and once when
  all tables are mapped, stage B pauses 0.5 s while ReGPU's fetch watch records, per frame, each vertex buffer read as
  fetch 95 (a car part's vertices) with its size, the draw's translation vc11 and its damage table (fetch 94 = which
  car). In the frame with the most hits, a car's attached parts share its translation exactly (its largest group);
  the rest are loose (hanging / lying; the wheels too). FM3P v2 sends both lists of sizes. The cars at the grid are
  drawn from the main file's LOD 1-5 buffers (24 of 25 / 31 of 32 sizes matched those by part name), so
  `<car>_damage.bin` v3 lists every body part (also those that do not dent: mirrors) with all its buffer sizes. The
  viewer hides a part whose sizes are among the loose ones and not on the car (a mesh, or its triangles in a merged
  mesh: meta src_ranges / idx_now); a part not drawn at all stays (it may be culled or drawn by a shader the probe does
  not see: at the baseline 1-2 parts a car were not found). Crash test (pad into the pit wall): the game lost the front
  bumper and both mirrors; the viewer hid the same three. **The loose parts drawn (FM3P v3, ~17:50):** the probe also
  records c8-c10 (the paint VS's world matrix: P.x c8 + P.y c9 + P.z c10 + c11, game numbering), each loose buffer's
  size goes with its matrix, and the viewer puts a copy of that part (its mesh, or its triangles out of a merged one)
  at it, converted as the streamed car matrices are: the crash test's bumper and mirror lie where the game has them.
  - *The probes' 0.5 s holds and the game feed:* while held the game draws its world, and those frames came to the
    viewer still tagged "stage B" (bit 8): keyed as a HUD over grey, the game's own world would have covered the
    viewer's for the hold. The feed's tag now has bit 9 while held (FM3-ReGPU stage_b.cpp StageBHold); the viewer keeps
    its last overlay for those frames and 0.3 s after (the copies lag a frame or two). Cost: a 0.5 s pause of
  stage B after a crash (the game draws everything for those frames). `FM3_PARTS=0` off, `FM3_PARTS_LOG=1` why a
  report was not applied.
- **Stage B round trip with the viewer (2026-11-27 ~19:55; scratchpad roundtrip.ps1: two tour stops on RoadAtlanta,
  race, cameras, pause, photo mode, quit, post-race, back to the list, the viewer started on roadatlanta.gltf so its
  log covers both races):** no script errors; the viewer ~49-56 fps in the races, ~165 in the menus; the probes ran in
  both races. Two cars showed "1 loose part" at the race-start probe already: a part the game draws at its own
  transform while undamaged (a moving part). Now a car without damage reports no loose parts, and the sizes it draws
  at its own transforms then are remembered and never taken for parts that came off (`_parts_base_loose`;
  FM3_PARTS_BASE=0 off); the crash test still loses its bumper and mirrors.
- **Cars that stop being streamed (2026-11-27 ~19:45):** a new race on the same track keeps the viewer (no FM3T
  restart), and the old race's car objects may be gone: their library models and loose parts stayed where they last
  were. Now a car without "FM3K" for 4 s (while others are streamed) is hidden with its loose parts, and shown again if
  it comes back (`_cars_gone_update`). Stage B only: there every known car is sent each frame; in stage A the game
  sends only the cars it draws (a car behind it would vanish from the viewer's mirror).
- **Every car's own steering (FM3B v2, 2026-11-27 ~19:40):** the AI cars' steering wheels (and now their drivers'
  hands) turned with the player's stick. FM3B now carries each car's steering from its physics object (+3416; the
  player's equals its stick: -1 / -1 at full left), and the viewer turns other cars' wheels by it (FM3_AI_STEER=0: as
  before; FM3_STEER_LOG=1 prints the player's two values).
- **Tyre smoke and skid marks (2026-11-27 ~19:30):** the game draws them in the world steps stage B skips (its stage-B
  frame is plain grey: no particles there). The viewer makes its own from each wheel's lateral slip: the angle between
  the wheel's ground velocity (its centre between viewer frames) and its rolling direction (the axle of its streamed
  matrix, steering included), for every car. Driving checks (`FM3_FX_LOG=1`): AI cars cornering 1-7 degrees, the
  player's handbrake spin 18-90. Smoke from 8 degrees, full at 23, above 5 m/s (the game's threshold is in its code;
  `FM3_FX_SLIP=<from>,<full>`), with the game's tire_smoke parameters (Media\Effects\particles.xml: lifetimes up to
  ~3-4 s, growing, damping 0.6, alpha at most 90 / 255) and texture (the top-left quarter of Effects\smoke.dds);
  skid marks from ~10 degrees, quads of Media\Treadmark.dds laid along the wheel's path (6,000 kept, the oldest
  replaced). `tools/fm3_effects.py` exports the two textures to out\effects. `FM3_FX=0` off, `FM3_FX_TEST=1` every
  wheel smoking (looks: thin wisps at each wheel), `FM3_SHOT_NOW=1` takes a live picture without waiting for the
  exposure. **Compared with the game at the same moment (~22:20, scratchpad smokecmp.ps1: stage B off, the game
  frozen mid-slide, then both pictures):** handbrake turn on asphalt at 63 km/h, our player's slip up to 26.4 degrees
  in the last second (two emitters smoking, 34 skid pieces): ours shows a faint grey wisp and a skid mark behind the
  rear-left wheel, the game's frame none. One sample: the game's threshold may be higher, its smoke slower to build,
  or locked rear wheels (handbrake) treated otherwise; not retuned on one run. (A first try froze too late: the car
  stopped in the gravel at 2 km/h, the game's terrace crowd cheering with arms up beside it.) **More samples (2026-11-28
  ~15:17, frozen 1.4 and 2.0 s into the slide):** at 2.0 s the game shows a faint grey trail and skid marks behind
  the car, ours the same kind, a little denser: the first sample was only early (the game's smoke builds up later).
  The threshold stays. (In these stage-A runs our car shows no damage: the damage tables are mapped only in stage B.) **Dust (~20:15):** the wheel blocks hold the surface: dumps of the
  player's (scratchpad surfdump.ps1: the grid, driving on asphalt, stopped on CrownJewel's gravel trap) differ only at
  +352 (a float, 0 on asphalt, 1.0 on the gravel), +620 (a byte at +621: 0 / 0x2D, a surface id) and +416 (one wheel);
  FM3B v3 streams +352 and +621 per wheel for every car, and the viewer kicks up dust (particles.xml tire_dust: the
  atlas's top-right quarter, alpha up to 120 / 255, lifetimes ~1-2.9 s, growing) from a wheel on a loose surface,
  more with speed (from 3 m/s; skid marks not laid there). Forced on every wheel (`FM3_FX_TEST=2`) it renders as
  brown clouds at the wheels; not yet seen from a real excursion in a picture (the run's car stops in the gravel
  within a second). **Per track (~20:25):** 13 tracks have their own atlas (Tracks\<track>\smoke.dds, the same
  layout: the smoke alike, the dust / grass / dirt quarters in the track's colours, e.g. one dust 179 / 134 / 89 against
  the default 168 / 157 / 129); fm3_effects.py writes them as out/effects/smoke_<track>.png and the viewer takes the one
  named like its glTF (CrownJewel has none: the default). Not seen live on such a track yet.
  **Grass / dirt by surface, done 2026-11-28 ~16:15:** driving onto Road Atlanta's grass verge (scratchpad
  grassdump.ps1, the player's wheel blocks every 0.5 s) the surface byte reads 2 = Grass in surfaceTypes.xml file order
  (asphalt 0): the byte IS that index, and CrownJewel's orange runoff (45) is ConcreteHighFriction (off-road, smoke
  only). The loose-surface float (+352) reads 0 on grass, so the first dust never fired there. Now fm3_effects.py writes
  out/effects/surfaces.json (each surface's SmokeType flags), the viewer reads the four surface bytes FM3B v3 already
  carried and picks the game's particles: dust (sand, shoulder: the atlas's top-right), grass (grass: bottom-left,
  particles.xml tire_grass sizes / lifetimes / alpha 255, thrown up and falling), dirt (dirt, gravel: bottom-right);
  no tyre smoke or skid marks where the surface has no smoke. Seen against the game (scratchpad grassfx.ps1, both
  pictures frozen on the verge): grass bits fly from the wheels of a car driving on the grass.
  (Earlier note:) **Grass / dirt by surface (~20:10, not done):** Physics\surfaceTypes.xml gives each surface type its particles
  (`SmokeType Smoke/Dust/Grass/Dirt`: Asphalt smoke, Gravel and Dirt dirt, Grass grass + dirt, Sand and Shoulder dust)
  and skid colours, but the wheel's byte is not an index into that list: CrownJewel's gravel trap reads 45 (=
  ConcreteHighFriction in file order, SafetyPlastic sorted), asphalt 0. Probably the track's own material list (the
  rmb collision data: not decoded); a grass dump would tell more. The viewer keeps one dust for every loose surface.
  **Sparks (~20:20):** the game draws its collision sparks in the skipped world steps too. The viewer bursts them
  where a car's damage table grows: the lattice cell with the largest increase over the car's previous table (its
  centre through the car's body mesh to the world), thrown outward from the car's centre and a little up, 25 streaks
  (particles.xml `<spark><collision>`: lifetimes 0.7-1.0 s, ~0.2 m random offset, drag; Sparks1.xml's additive orange
  1 / 0.59 / 0.04 fading to 1 / 0.39 / 0.2), two crossed thin quads along each spark's velocity, a pool of 8 one-shot
  emitters. Crash run (scratchpad dmgcrash.ps1): four bursts on the player's car (damage +5, +3, +2, +13 in a cell),
  no errors. `FM3_FX_TEST=3` bursts at each car's front wheel once a second (the grid picture: short yellow-orange
  streaks near the ground); `FM3_SPARKS=0` off. Not compared with the game's own sparks in the same moment.
  **2026-11-28 ~15:58:** sparks from every new damage table as it arrives (up to 4 a second, the game's send rate),
  not only at the deformation (twice a second), from a growth of 0.004 (was 0.01): a scrape grinds the damage up in
  small steps. Crash run: 6 bursts (AI cars' knocks +0.02 / +0.28 / +0.29 too) against 4. Still not every contact: the
  game sparks without damage; exact would be hooking its spark spawn (particles.xml <spark><collision>) in the recomp.
  **HUD look (2026-11-28 ~16:30):** fitted on HUD-on pictures (`FM3_HUD=1` live_compare) against ours: the game's
  panels darken the scene equally in r, g and b (black at an alpha, not a tinted panel): place ~0.26 from x 60 to
  215 then fading out by 300; laps fading in from 0 at x 955 to 0.33 at 1095; the race-time row 0.2 -> 0.42, its
  right half 0.64 (1280 x 720 units). The tach has a black ~0.4 disc to radius ~92 behind the band and a darker
  centre. fm3_hud.gd `_draw_game` draws those (gradient quads, `hgrad`). CrownJewel, the same scene and HUD on: whole
  frame grid 14.3 -> 13.1, chase 15.0 -> 13.4; regions (|diff|) place 45.8 -> 12.4, laps 48.5 -> 15.3, tach 25.9 ->
  22.1, map 23.7 unchanged (out/live/compare/hudon = before, hudon2 = after). Left: the game's bolder / bigger
  numerals, the tach's lower-left shelf, the map's look. The HUD textures in out/hud_tex do not read with
  fir_frame.read_png (mostly 0: check the decoder before using them as masks).
  **live_compare.ps1 pins its scene (FM3_FOLLOW_TRACK=0):** without it the viewer's track follow started it again on
  out/world/crownjewel.gltf when given ladera.gltf, and with a slow start the picture was never taken (two failed
  runs). Earlier default runs since 2026-11-27 may have been CrownJewel pictures; pass `-Gltf` for the scene you mean.
  Regression the same day, CrownJewel, HUD off: grid 14.4 / 14.2 / 13.9, chase 15.1 / 14.6 / 14.1, in-car
  13.6 / 13.0 / 12.7 (as before).
  **HUD, second pass (~16:40-16:50):** the game's faces: fontmap.xml maps its UI fonts to Helvetica / Endurance in
  CAFF vector files (Media/UI/Fonts/*.dt, not decoded); ours are Arial Bold (Helvetica Bold's metric twin) via
  SystemFont, the big numerals widened x1.4 and emboldened (the game's are ~1.45 x Arial Bold's width at the same
  height), the "/8" in bold italic light grey, the clock narrowed to 0.85, drawn glyph by glyph (`_draw_text`: a
  FontVariation's transform scales the outlines, not the advances). The laps panel goes on below its rows. The tach:
  backing measured as darkening (black 0.38 to radius ~94, ~0.5 at 58-73, a dark line at ~84, a lower-left shelf
  fading in from x ~985, bottom edge at y 688), a thinner band (radius 76, 5.5 wide), a grey ring round the centre.
  The map: the game's is mirrored left-right against our world x / z (the player on the left heading up), ~93 x 68
  round (198, 611), a wide translucent line, a bigger arrow. HUD on, CrownJewel: grid 13.1 -> 12.8, chase 13.4 ->
  13.1; regions place 12.4 -> 9.3, laps 15.3 -> 10.3, tach 22.1 -> 20.4, map 23.7 -> 22.5 (out/live/compare/hudon3).
  **The warning-lamp panel (~16:50, open):** its icons are our `cockpit_reflector` subset (UV rows 184-261 of
  interior_lod0, coplanar with the gauge face), a lit cockpit material in the game (Normal.xml cockpit_reflector:
  specular 0.135, MinShadowValue 0.25) that reads 4.3 against our ~90. The in-car tint shots show the panel and the
  turn-signal icons magenta for ps 09716012e9f6b3e1 (an untextured cockpit shader: colour x light, no diffuse map).
  The cockpit shaders' fetch slot 10 (8888 256 x 256, shared by every cockpit and arm draw) is `trackLightmapSampler`
  (the hand shaders' names): the track's lightmap projected onto the car from above (vs 618013738ec64643: world
  position through vc11-13, / w, x 0.5 + 0.5, y flipped; remapped by pc12 in the pixel shader): not the panel's
  cause, but a term we lack for the whole cabin (shade under bridges / trees). Next for the panel: tint 09716012
  alone with long waits and capture in the same boot (see the log-order trap below).
  **The first-person arms, corrected (~16:55-17:05):** in the capture log a draw's `indices (initiator ...)` line comes
  just BEFORE its `draw #n` line; armsdump.ps1 took the one after, so each arm mesh had the next draw's index list:
  the "dark" mesh was the gloves' (11a5ef0a) list, "red" the suede's, "grey" the logo's, and the sleeves' own list
  (draw 710, 19,137 indices) was never read; the 8.5 cm grip shift and LIGHT_K had been fitted to that mix. Fixed
  (armsdump.ps1 pairs the line before; it also reads the gloves' logo texture and retries unmapped pages through the
  other physical mirrors). The four draws, by their constants: 56916c22 the sleeves and fingers (pc46 0.051), 52849793
  the gloves' suede backs (pc45 0.345: the logo lies on it, 100% of its triangles within 5 mm), 11a5ef0a the red
  piping (pc44 0.94 / 0.26 / 0.14, was coloured from pc46), 0fe49247 the logo: its pixel shader writes fetch slot 1
  straight out, alpha-blended, at UV1 (the vertex's dword 9): the Forza logo, 128 x 128 8888, the ApendagesLogo
  shader's logoSampler, read from memory (not in the files by name; Driver.xds is the arms' normal map,
  ApendagesNMLSampler; their colour is the flat DiffuseColor). fm3_driver_fp.py: the logo part textured, unlit and
  blended (the viewer pins it with a material override), the arms left where the game draws them (mid = the CR-X's
  grips), a gain per draw fitted on the glove regions (suede 0.3, sleeves 4.0: FM3_FP_SUEDE_K / FM3_FP_DARK_K).
  In-car (CrownJewel cam3): 13.6 / 13.0 / 12.7 -> **12.7 / 12.2 / 11.9**; glove regions |diff| 46.0 / 49.7 -> 23.7 /
  27.7 (out/live/compare/arms2). **Trap (log order):** any earlier match of "a draw's index list" read the line after
  the draw: the cockpit's draw-to-subset table by first index (the "unresolved" roof / pillar list placed low, ~22:50
  on 2026-11-27) was most likely the same off-by-one; re-check it before using that table again.
- **The cockpit draw table re-checked and the warning-lamp panel fixed (2026-11-30):** paired with the index line
  BEFORE each draw (cap_same.txt, work/session-scripts/cockpit-captures), every in-car draw's material constants match
  the material our decode gives its list (Normal.xml values): 742 ps 417907f8 = cloth (22949; not the gauge faces),
  743 1074f157 = gauge_emissive (23603), 744 1074f157 = gauge_needle (23669: MinDiffuse 0.5, GaugeEmissiveScale 2),
  745 3bb8846d = headliner (3870: CockpitHeadlinerColor 0.24), 746 09716012 = leather (13260: power 25, amount 0.15),
  747 09716012 = metal (5801), 748 2d1bad31 = mirrorMiddle, 749 4d69c593 = mottled, 750 5741ce5e = plastic (6655),
  751 09716012 = reflector (21278: power 3 / 5, amount 0.135), 752 rubber, 753 solid, 741 3a1f68e4 = chrome, 767
  28bc0a23 = badge. So the 2026-11-27 "reversed lists" (roof vs leather) were only that off-by-one: our decode is
  right. ps 09716012 (tools/research/hlsldump.ps1: ReGPU's HLSL from a hidden boot) = interior texture x
  max(the vertex light + sun x min(track lightmap, max(shadow, MinShadowValue)), floor) + specular: textured, lit like
  leather / metal. **The panel's cause:** fm3_car_library.lit_of took the cockpit's `reflector` for a car lamp
  (LAMP_MATERIALS) and gave it no transfer, so the viewer drew it with the old unshaded light. Fixed (no lamps in a
  cockpit), library rebuilt: lamp panel (1400-1560 x 1310-1380 of the in-car 2560 x 1440) game 3.6 / ours 111.6 ->
  **4.4**; cluster 13.4 -> 6.1; in-car **12.5 / 12.0 / 11.8 -> 12.2 / 11.7 / 11.4**; grid / chase unchanged
  (out/live/compare/lamp-litrefl-*). Tried first and dropped: pushing the gauge faces behind the lamp icons (no
  effect: the icons are the reflector alone). Trap: a Godot shader that writes POSITION in a branch outputs it
  undefined where the branch is skipped (needles vanished, dials turned see-through).
  **The needles (same day):** every cockpit needle draw (734 / 736 / 738 in the _min sections, 744 the interior's
  temperature needle) is ps 1074f157 with MinDiffuse 0.5, UseDiffuseInsteadOfSH 0.5, GaugeEmissiveScale 2; from its
  HLSL (constants in the capture's order: pc[0] = c116 ... pc[16] = c255): colour = 2 tex x (0.5 L + 0.5 max(SHDir h,
  0.5)) + specular (0.09 (r.l)^3 + 0.7 (r.l)^5 through the shadow), the faces' draw (743) 0.7 / 0.3. In the game only
  the fuel / temperature needles are white, speedo / tach grey (~138, as ours at GAUGE_GAIN). Tried: one brighter needle
  gain (worse in every gauge region), and the needles lit by fm3_cockpit_prt mode 2 from their transfer (built:
  the library gives gauge_needle its transfer; tex_k 0.5 / 1.0): all four came out alike, regions mixed, in-car 12.2
  either way: reverted. Left: the specular term (view and sun dependent), likely what whitens the fuel needles.
  **The tach's idle fixed:** below a first tick above 0 (the CR-X's tach starts at (0.3, 3000), 0.125 per 1000 after)
  needle_param extended the next segment's slope, so idle read ~0.7 against the game's ~1.15; now from the _min part
  (0 at 0). 112 of the library's 519 gauges start above 0. Tach region 7.9 -> 5.9, cluster 6.1 -> 5.7 (in-car 12.2).
- **The mirrors as the game draws them (2026-11-30):** the in-car capture's rear pass (draws 569-714, one 384 x 128
  target) is shared by all three mirrors: draws 722 / 726 / 748 (ps 54069f49 left, 2fcd748f right, 2d1bad31 middle)
  sample that one picture, each a slice by its mesh UV (u from c181/c182 = 0..0.3 left, c183/c184 = 0..1 middle,
  c185/c186 = 0.7..1 right; every mirror mesh's UV spans 0..1). Its camera, from the track draws' vc128-131 (cap2.txt)
  against the main view's: 15 deg vertical x 61.3 horizontal (aspect 4.5 squeezed into 3:1), looking exactly opposite
  the drawn view (pitch mirrored, the same up and right: a mirrored picture), from the eye + 0.355 m to the screen's
  left (the middle mirror's glass sits at -0.36: the camera is at the mirror's side position), 0.18 up, 0.55 back.
  Built (world_view.gd _update_mirrors_game, default; FM3_MIRROR_GAME=0 the older per-mirror cameras): one 864 x 192
  viewport, Godot's rear camera's picture flipped in u and v (both measured: u only 19.9 / 19.8, neither 23.8 / 25.4,
  both 15.8 / 17.5), pitch as decoded (+-3 deg worse), the glass tint 1.1 (fitted: the game's mirrors 63 / 66).
  Left mirror 18.4 -> 14.5, right 24.8 -> 15.0; **in-car 12.2 / 11.7 / 11.4 -> 11.4 / 10.9 / 10.7**. Left: the
  framing a little high in the left mirror; other cars' mirror camera offsets (only the CR-X measured: the offset is
  in the drawn view's axes, so a car whose eye sits elsewhere relative to its mirrors gets the CR-X's offset).
- **Texture filtering as the game's (2026-11-30):** the project's anisotropic filtering (level 4 = 16x) made our road
  and kerbs grainier than the game's, which samples trilinear: measured in one boot each (temporary override.cfg),
  16x / 4x / off: grid 12.7 / 12.7 / 12.2, chase 13.3 / 13.2 / 12.7 (1280 px, whole frame), near road 16.7 / 16.6 /
  15.1. project.godot now level 0 (off; raise it for a sharper far road than the game's): live_compare **grid 13.4 /
  13.0 / 12.7, chase 14.4 / 13.7 / 13.1, in-car 11.3 / 10.8 / 10.6**; offline Ladera 17.2 / 15.6 / 15.2 -> 17.0 /
  15.4 / 15.0.
- **The library cars had no wheels on the first PC (2026-11-30):** two case-sensitive name matches, both harmless on
  the second PC's folders: fm3_car_library.py looked for `<car>.carbin` against the wheel zip's lowercase file names
  with the mixed-case folder name (MIT_EclipseGTS_03), so no car got wheels ("0 wheel groups"); and world_view.gd's
  regex for a wheel mesh's corner was lowercase-only, so wheels took the body's matrix and sat inside the car. Both
  case-blind now; the library rebuilt (28-32 wheel groups a car). Grid 13.5 / 12.9 / 12.6. The same case trap in
  world_view.gd's _lamp_settings / _lights_texture (each car's own lamp parameters and lights texture never applied:
  the stems are the lowercase file names): grid 13.3 / 12.9 / 12.6. Measured on the Eclipse afterwards: body and rim
  levels within a few steps of the game's (the darker look is shading detail).
- **Wheels for numbered race cars, the gloves' light parts (2026-11-30):** 57 library cars still had no wheels: 19 are
  numbered race variants whose wheel zip is under a sibling's number (ACU_26_ARX01b_08 -> ACU_15_ARX01b_08):
  fm3_car_library.py now falls back to that; the other 38 (DBR9, R10, Vipers, F430GT, DLC ...) have no wheel zip in
  the game folder (DLC zips or other names: open). The first-person arms' light parts (the sleeves / fingers draw
  56916c22) were mid grey where the game's are white-grey: fm3_driver_fp.py's gain 4.0 -> 12 (8 / 12 / 16 / 20: glove
  regions 18.4 / 17.3 / 17.7 / 18.7 left): in-car **11.0 / 10.6 / 10.4**, grid 13.2 / 12.9 / 12.5, chase 14.3 / 13.6
  / 13.1.
- **Opponent name tags (2026-11-30):** the driver's name is a wide string object at car object +0x1350 (UTF-16BE,
  inline up to 7 characters, else a pointer; the length at +0x1360, the capacity at +0x1364), found with
  tools/research/namefind.ps1 (a hidden boot; `find` for AIPlayers last names: "Kato" sat at the Mazda's car +0x1354).
  The player's car holds the profile's name ("Baseline"). FM3N v2 (FM3-ReGPU live_camera.cpp, 104 bytes) carries it;
  the viewer draws each opponent's name in the game style HUD (fm3_hud.gd _draw_tags): flat red (199, 0, 0), Arial
  Bold, centred over a point TAG_LIFT above the car's library body top, capital height 18.75 + 63 / metres px at 1440
  lines (the game's: 24 px at 12 m, 20-21 at 24-48 m). On the grid all seven names appear over their cars as in the
  game; HUD-on grid 12.3 -> 12.1 (r). FM3_NAME_TAGS=0 or the config's "name_tags": false turns them off. Not
  modelled: whatever limits the game's tags by distance or occlusion (TAG_RANGE 250 m here).
- **Black cypresses on CrownJewel's hill (2026-11-30, fixed):** the dark tree silhouettes right of the grid (ours a
  neutral ~30 where the game's are green-grey 44 / 44 / 35) are the `shrub` mesh (tree_diff_opac_2_2sd, stride 24;
  found with an --id render from the live camera, look-from 104.29,-0.51,217.17), not the VEG_X props. Its lightmap
  took UV0 (0..1 per card) since the exporter set no UV1 for tree_ shaders: each card spanned the whole lightmap. The
  lightmap UV is at byte 16 (0..1 over the whole model on CrownJewel and RoadAtlanta; byte 20 is other data):
  fm3_track_export.py now reads it (not for the _vclr variant, whose layout differs). Tree pixels 30 -> 41-44 (game
  40-41), their regions 23.5 / 21.4 -> 16.5 / 15.1; the whole frame within noise (small).
- **Wheels for the other race cars:** a second fallback, the same make and model in any number / year
  (AST_008_DBR9_08 -> AST_007_DBR9_06): 30 of the remaining 38; left without: CHE_Aveo5IE_09, HON_FitSportIE_09,
  NIS_VersaIE_09, PAN_50_LMP01_02, PEU_1_207_DLC, SAL_11_S7R_02, SAL_26_S7R_01, TOY_YarisSIE_08.
- **The HUD map from the start (2026-11-30):** the layouts' AI lines are Media/AI/Tracks/<track>_<NN>.geo, "MLPData"
  files (a text header name:type:count:?:offset, then big-endian arrays): fWaypointX / Y / Z (the game's x, its z, the
  height; a point every 2 m, CrownJewel 04: 613 points, 1,223 m from the grid), normals and chi offsets (walls, curbs,
  the optimal line). tools/fm3_ailines.py -> out/world/ailines.json (147 layouts, glTF x / z = (X, -Y)); the viewer
  picks <track>_<NN> (or _r) from the FM3T packet and the HUD draws it as the map's outline at once. With the whole
  track it showed our map turned 180 deg against the game's (fitted before on a few metres of trail, as a left-right
  mirror only): both axes turned now; HUD-on map region 22.6 -> 22.3, grid 11.9 / 11.2 / 10.9.
- **CrownJewel's pit canopy (2026-11-30):** its net (material Bottom, a cable texture with alpha mean 35 / 255) vanished
  in the smaller mips; fm3_baked.gdshader now scales a cut-out's alpha by 1 + 0.25 x the mip level (0.5 / 1.0 worse):
  the canopy roof is back, the fence below it (the same net, steeper) still missing. Alpha-to-coverage (the game's
  alpha to mask) is not usable here: writing ALPHA_ANTIALIASING_EDGE anywhere turns it on for the whole shader (the pit
  wall went see-through, grid 23).
- **RoadAtlanta, live_track (2026-11-30, rebuilt):** 47.9 and 27.8 in two boots (the game's own exposure differed between
  the freeze moments, as noted before for these one-shot compares; the earlier days 26.8-30.8): no sign of a regression
  from today's changes. Seen: our sky white and the road bright where the game's are hazy grey (exposure at that
  moment), and the sky panels' painted tree line showing through gaps in our 3D trees (the panels are fine: all of
  RoadAtlanta's / CrownJewel's sky textures carry low alpha, sky_gain 1.3 there).
- **The mirror camera on a second car (2026-11-30, tools/research/mirrorcam.ps1 + mirrorcam.py: a Free Play boot with
  REGPU_TRACE_VC, in-car, one capture):** the Acura RSX's rear camera sits at eye + (0.358 right, 0.044 up, 0.538 back),
  the CR-X's at (-0.353, 0.184, 0.556): on the car's centre line (the drivers sit on opposite sides), ~0.55 m behind
  the eye, the height differing; the same 61.3 x 15 deg frustum, the same u slices. The viewer now places it beside the
  eye as the middle mirror's glass, 0.12 m above the glass (the CR-X's: reproduces (-0.362, 0.183, 0.554)), 0.554 back.
  The RSX's height under this rule is not verified (its mirrors did not activate in our view: below).
- **Fixed: the in-car view on a frozen Free Play race (2026-11-30, the RSX on RoadAtlanta, live_track -Cameras 2
  -FreezeAfter 20):** our cockpit stayed hidden and the exterior model's dark cabin showed instead (dash region 11
  against the game's 69, no mirrors): the in-car switch reads the drawn view's camera class (FM3V +84), which is 0
  there, while the followed director's FM3C packets say CCamDriver (8200206C). The switch now falls back to the
  director's class: RSX in-car **56.1 -> 17.3** (dash 42 against 32 in that boot), cockpit, gauges and mirrors as the
  game's; CrownJewel unchanged (11.0). Found with FM3_INCAR_DEBUG=1 (new: the vtable, player and distance each second,
  and a list of the player's cockpit parts on entering). Tried on the way and kept: the body's windows cast no shadow
  in-car (glass); FM3_INCAR_BODY_SHADOW=0 is a test switch (the body hidden in-car). Left: our first-person gloves
  sit on the RSX's lower wheel where the game shows no hands (the arms are the CR-X's pose for every car).
  The mirror camera's height: the RSX decoded 0.044 against the CR-X's 0.184 above the eye, not following the glass:
  now their mean 0.114 (MIRROR_CAM_UP), sideways from the middle mirror's glass, 0.554 back.
- **Suzuka, built and checked (2026-11-30, live_track -Index 22 -FreezeAfter 20, the Free Play RSX):** chase 15.3 /
  15.4 / 15.4 (with -Liveries), in-car **12.5 / 12.4 / 12.5** (cockpit, gauges, mirrors as the game's; our gloves on
  the lower wheel where the game shows none, as on RoadAtlanta). On the FM3 side the drawn view's camera class stays 0
  on a frozen race because no FM3V is sent after the freeze (SendDrawnView sends only when the view changes, before
  the viewer starts): reading the view's own director (render object +4) instead of the last one seen did not change
  that (tried, reverted); the viewer's fallback to the director's FM3C covers it. The gloves: FM3_DRIVER_FP=0 (the
  older Driver.skinbin arms in the cockpit) is worse there (bottom strip 20.3 -> 25.5): the CR-X-posed first-person
  arms stay until a second car's arm pose is read (tools/research/armsdump.ps1 on a Free Play boot). The pit-canopy
  alpha scaling on Suzuka's chain-link fence: without it the mesh vanishes (only the wires remain), with it the mesh
  shows; the two boots froze at different spots, so no number.
- **Sebring, built and checked (2026-11-30, live_track -Index 17 -FreezeAfter 20):** chase 18.7 / 18.9 / 18.2, in-car
  20.6 / 20.9 / 21.3. Open, the biggest seen there: the start line's chequer and the logos painted on the road
  (RDLINE_Sebr_Start_Checker / _logo_Panos_001 / _logo_Mobil_001, family rdline2: lerp(P0 grey 0.157, t0, t1) x P1.z,
  t1 = the road-alpha texture at UV 20) are drawn (an --id render from the live camera finds them) but look like plain
  road. Narrowed the same evening: their textures and t1 are fine (t1 mean 231, the chequer's t0 contrasty), an offline
  lit render from that camera shows them, and so does the live chase view: they vanish in the live in-car view only.
  Not depth precision (the in-car near plane 0.05 m): pulling the blended decals 0.05% / 0.5% of their distance toward
  the camera changed nothing (tried, reverted). **Found and fixed:** with the cockpit's windows hidden
  (FM3_HIDE_PARTS=_cockpit_window) they showed (in-car 22.4 -> 17.7): the car glass shader's gamma_blend reads the
  screen as it was before the transparent pass, so everything transparent behind the windscreen (the blended road
  decals) was replaced by that older picture. The cockpit's glass now blends normally and draws last, as the lamp
  covers already did (FM3_COCKPIT_GLASS_BLEND=0: as before): Sebring in-car **17.9** with the glass on; CrownJewel
  in-car 11.0 -> **10.8 / 10.2 / 10.1**, grid / chase unchanged. The Audi bridge's lettering is faint (open).
- **Open (2026-11-30, last run): the sun through the windscreen.** RoadAtlanta in-car froze once with the sun on the
  game's dash (silver dash, light grey wheel: in-car 26.1) and once with the dash shaded (17.3); ours stays shaded in
  both: our cockpit's sun term (fm3_cockpit_prt mode 1: n.l x Godot's shadow) does not reach the dash where the game's
  does. Look at what casts that shadow in-car (the body is shadow-only there, the cockpit's own parts cast: try
  FM3_INCAR_BODY_SHADOW=0 and a cockpit-roof-only caster set on a sunny freeze).
- **The cars' track lightmap (2026-11-30, research, open):** our cars and cockpits are not shaded under bridges / trees
  / the pit roof (the track casts no sun shadow here: its own shading is in its lightmap). The game shades them through
  fetch 10 (trackLightmapSampler, 8888 256 x 256, projected from above by vc11-13, remapped by TrackSettings
  TrackLightMapParams DarkPoint / LightPoint = c207). Not a file in the track folders. tools/research/tlmdump.ps1 reads
  it from a hidden boot (capture + peek): only noise came back (untiled or tiled, any endian), as with the exposure's
  luminance texture before: a GPU-rendered texture stays on the GPU in ReGPU. Next: ReGPU's resolve dump of that
  target (as tools/research/cubecmp.ps1 does for the cube), or a viewer-side substitute (a light that only the cars
  receive with the track casting into it, Godot 4.4+'s per-light shadow caster mask; costly: the track's triangles in
  the shadow cascades). A top-down render of our own lightmaps would see the tops of bridges, not the road below.
- **The sun through the windscreen (2026-11-30, item 6 of PLAN-NEXT):** the game's own dash went from shaded (17.3) to
  sunlit (26.1) between two boots at the same grid spot and camera: possibly the game's transient state right after the
  freeze (its cockpit shadow not yet drawn), so not a target until seen in motion.
- **Speed on the first PC (2026-11-30, live_smooth.ps1 -Seconds 30, AI race, the game running beside it, hidden
  desktop):** chase 74 fps, no frozen frames, step jitter median 6.4% / p95 24%; in-car 62 fps (the old mirrors 60:
  the shared rear view costs nothing). live_smooth.ps1 now stops the game after its wait (CloseMainWindow does not
  reach the hidden desktop) and uses the PATH's python when Python 3.12 is not installed (also camrec, idat,
  add_cars).
- **The crowd's animations (2026-11-27 ~17:45; PLAN-NEXT 2):** the game animates its 3D people on the GPU: its crowd
  vertex shader 6ee601730a7f9f87 (114 draws on the grid: the near people) skins each person from one 1,201,992-byte
  buffer (fetch 94) that the race load builds by sampling every crowd animation through the codec (sub_82AABED0, at
  normalized times). Decoded (`tools/fm3_crowd_anim.py`): the skeletons in spectators.xml order (Sitting 12 bones:
  Sit_Cheer_01..07; Standing 17: Stand_Idle_*, _Drunk, _Photo, Stand_Cheer_*), each animation's frames at 30 a second,
  one entry per bone and frame (the sizes add up to the byte: 11,664 + 88,502 entries); an entry = three 11:11:10
  normalized vectors: rotation rows r0, r1 and a translation t, the bone's skinning transform relative to the bind
  pose: p' = r0 p.x + r1 p.y + (r0 x r1) p.z + (2 t.x, 3.5 t.y, 2 t.z) (constants c255.x / c254.w), blended over the
  vertex's two bones. A draw's c10.w = its animation's first entry, c10.x = the current frame's (Stand_Idle_Photo at
  62035: posed on the CPU, the photographer raises the camera to the face). The buffer is read from a running game
  (`tools/research/crowd_anim_dump.ps1` -> Godot\work\crowd_anim\crowdbuf.bin, game data). The viewer skins the
  same way in `fm3_crowd.gdshader` (the buffer as a 2048 x 147 float texture; bones / weights in the people's UV2,
  `fm3_spectators.py`; per person INSTANCE_CUSTOM = first entry, frames, bones, start frame: its class's idle list,
  one picked per person, looped at 30 a second). Two viewer shots 8 s apart: the pit workers change pose (one arm
  out, as in the game's frame). Which idle the game picks per person is not known (one is picked per person here).
  **Cheering (~20:25):** each person carries one idle and one cheer animation (its class's lists; Drunk, Photographer,
  Marshall and PitWorker have no cheer list and keep their idle; Sitting's idle is Sit_Cheer_01 anyway) and cheers
  while a car is within 60 m (`FM3_CROWD_CHEER_M`; the game's distance rule is in its code, not spectators.xml): the
  cars' positions in one shared 16 x 1 float texture, updated ten times a second, the choice in the vertex shader.
  Live grid: forced to 1 km the standing people on the right raise their arms (crop mean diff 3.8 against no
  cheering), the photographer keeps his pose; fps unchanged (~50 both ways). On the real grid few people are within
  60 m (the seated grandstand and the pit workers), so the default changes little there. **Fixed ~22:25:** the car
  positions were the library scenes' roots, which stay at (0, 0, 0) (the parts move, not the root): the default 60 m
  cheered only near the world's origin (the 1 km test hid it; seen when the game's terrace cheered beside the stopped
  CR-X and ours did not). Now the positions _update_live_cars draws each car at (`FM3_CHEER_LOG=1` prints both: grid
  cars drawn at ~(100, -3, 222..265), roots (0, 0, 0)). Checked in the game's own moment (smokecmp.ps1, the CR-X stopped in the
  gravel beside the terrace, stage B off): both terraces now cheer (raised arms in a mix of people); ours ~15% darker
  there, the barrier wall just as much (crowd 44.5 vs 52.8, wall 112 vs 127): this view's exposure, not the crowd's
  light. Motegi (24,299 people) live, ~21:20:
  the last steady fps sample 52 with cheering, 49 with `FM3_CROWD_CHEER_M=0` (the loop skipped): no measurable cost
  (these track runs give one or two steady samples; Motegi's frozen-picture difference varies 31-49 by the freeze
  moment, the game's exposure on a black car close-up, as before). `FM3_CROWD_ANIM=0` still people. (Earlier dead ends, kept in PLAN-NEXT 2: the skeleton
  reconstructed from names and weights; not needed, the buffer holds the final transforms.)
- **The cockpit's light (2026-11-27 ~20:40-21:00, opt-in, not finished):** the game's in-car frame captured per camera
  view (scratchpad cockpitcap.ps1; the in-car view draws 18 shader pairs no other view draws), each tinted in turn
  (cockpittint.ps1): ps 3bb8846d34e89025 (vs 6190a07aa58ac0a9) draws the roof liner and the A-pillar in one untextured
  draw; its constants with `REGPU_TRACE_VC=1` (the "(read)" marks map the packed ranks to the game's numbers). Decoded:
  colour = 0.24 (pc116) x (max(dp4(T, A), 0) + 1.5 (pc209) x SHDir colour (pc179 0.78 / 0.76 / 0.73) x max(dp4(T, S), 0)),
  T = the vertex's SH transfer (4 x s16 at byte 20, decompressed by the car's c126 factors: fm3_carbin.sh_transfer),
  A (vc131-133) = the cockpit hemisphere: 5.3174 x (top + bottom) / 2 on T0 (0.798 from SHCockpitTop 0.3), -1.535 x
  (top - bottom) on the up axis, S (vc36) = the sun: 1.18 on T0, -2.04 x its direction on the linear terms; T1 / T2 /
  T3 = car-space +y / -z / +x (checked: world up in car space gives vc131's tilt terms 0.021 / -0.004, the sun in car
  space (0.720, 0.666, 0.194) gives vc36's -1.36 / 0.396 / -1.47 exactly). The same transfer as the paint's env_sh.
  Built: fm3_car_library.py writes T2 / T3 into the cockpit meshes' COLOR (alpha 0.5 marks them; the old brightness in
  blue), fm3_cockpit.gdshader evaluates the light per vertex in car space (`FM3_COCKPIT_PRT=1`; only the CR-X si
  rebuilt so far, in 2.5 s). Result: the light is plausible (offline: interior mean 0.46, the A-pillar parts 0.91) but the
  in-car view gets worse (16.4 -> 20.2: roof 75 vs the game's 18, A-pillar 4.8 vs 13, the old light 17 / 2.0) because
  the materials' colours differ: in the game the roof and pillar are one 0.24 grey draw, ours a bright headliner
  texture and a 0.015 'black'. That draw's index list starts in the `leather` subset (13260, 21604, ...) but is 9,819
  long (leather has 1,237): which subsets / LOD the game draws there, and where 0.24 comes from, are next. (~21:00: the
  "n 9819" is not the index count: the initiator 04D50806 says 0x4D5 = 1,237 indices, 32-bit = exactly the leather
  subset, and its index buffer lies 3,636 indices before the vertex buffer = leather through gauge_needle, the vertex
  buffer = the interior section's 23,687 x 40 bytes. But leather's vertices reach only y 0.60, not the roof (0.98): the
  roof / pillar magenta in the tint run probably came from another draw with the same pixel shader in that run's in-car
  view (the TRACE_VC run's view numbering may differ: check the shot of each run before reading its capture).)
  **Then (~21:05-21:10):** matching our subsets' first indices against the capture's colour-pass draws settles it: the
  headliner (3870 ...) is draw #737, vs 618013738ec64643 / ps 1074f157fdbf9db8 (textured; the vertex SH light plus
  the sun as saturate(n.l) through the shadow map), the 0.24 untextured draw is `leather` (and the tint shots lag the
  edits: don't trust a tint-run's attribution without this index check). Every interior subset's transfer reads as
  lit from above (the downward headliner too), so the transfer's sun term is wrong for those: fm3_cockpit_prt.gdshader
  (used with `FM3_COCKPIT_PRT=1`) is lit by Godot's sun: the transfer's ambient + SHDir x 1.5 x n.l x the sun's
  shadow (the sun then reaches the cockpit layer, the player's cockpit casts). In-car (cam3) against the game: ambient
  only 17.9; + the transfer's sun 20.0 (roof 72 vs 18); + n.l x shadow **16.2 / 15.6 / 14.9** (old light 16.4 / 15.8 /
  15.3; dash middle |diff| 13.9 -> 9.9, cabin bottom 22.4 -> 20.0, roof 2.5 -> 4.3, the A-pillar 2.0 either way: it is
  not a cockpit-shader mesh); x1.3 on the materials 16.4. Within boot noise (~0.2), so not the default yet; only the
  CR-X si is rebuilt with the transfer (`tools/fm3_car_library.py ... out/cars <car>`, 2.5 s a car). Next: the A-pillar's
  mesh (FM3_HIDE_PARTS), the rest of the 618 family's terms (its specular, pc5 / pc14), then rebuild the library.
  (~21:15: `FM3_HIDE_PARTS=cockpit_body` hides the hood, not the pillar; `cockpit_black` leaves the pillar too (2.0
  both); it did respond to the light variants (4.7 with the transfer's sun), so it is one of the a_pillar section's
  other cockpit meshes: plastic2, matte_colors or rubber_trim.)
  Seen in the same in-car crops (~21:40): **the warning-lamp panel** under our fuel gauge glows (white car outline,
  green fuel lamp) where the game's is dim grey: the game draws the gauge_emissive subset (indices 23603 ..., draw #735,
  vs fa88eae10194de84 / ps 417907f8a8ea8a43) as texture x light (the same vertex SH + shadowed sun as the dash, its uv
  scaled by pc116.x = 1), not as an emissive; the icons are in interior_lod0 at full alpha (no mask). Our gauge material
  is emissive (GAUGE_GAIN): to be lit like the dash once the cockpit light is settled (the dial numbers are bright in
  both, so the game's light there is high: check its pc5 / pc7 terms first). Measured (~22:30): lamp panel game 4.3,
  ours 90.5; the dial faces match (speedo 19.0 / 23.7, tach 17.8 / 17.6, fuel 28.6 / 23.4). Our exported texture's
  alpha is 255 over the panel and the dials alike, so it does not single out the markings; why the game's panel is so
  dark is open (its 102 indices match ours: the game draws that quad). (2026-11-28 ~15:15: lighting our gauge faces with the cockpit light
  (`FM3_GAUGE_LIT=1`) makes everything far too bright (cluster 47.8, game 11.9; the glow: 22.2), so the glow stays.
  The interior texture's alpha (interior_lod0.xds, DXT5) is the emissive mask of printed labels (stereo text, hazard
  symbol), 0 on the dials and the lamp panel alike: it does not explain the panel. Our exported interior_lod0.png lost
  that alpha (all 255): an export bug to fix when the labels' glow is wanted.) (~16:20: the gauge-face shader 417907f8 read in full: tex x
  (the vertex SH + the sun through the shadow map), no glow term. The library now gives gauge_emissive its transfer
  (fm3_car_library.py), and `FM3_GAUGE_LIT=1` lights the faces with the cockpit light: speedo 23.5 -> 17.4 (game 19.0),
  tach 17.8 -> 12.2 (17.8), fuel 23.5 -> 12.9 (28.7): mixed, so the glow stays the default. The lamp panel reads ~90
  either way (not the fuel_min section either): in the game the cluster hood shades it (its shadow term); in ours the sun
  reaches it.) **The gloves** are misshapen against the
  game's (palms stretched over the rim): the arms are posed from the carbin grip anchors without the driver's
  animation (Granny / Oodle, still open).
  ~21:45-22:15, **the A-pillar found:** first tries were void: `FM3_HIDE_PARTS` did not hide cockpit meshes in the
  in-car view (the in-car switching made them visible again each frame; fixed: a hidden part keeps meta fm3_hidden).
  Then `cockpit_` hides the pillar, each material alone does not, and only `cockpit_headliner` changes the pillar box
  (11,572 pixels): the pillar trim is part of the headliner mesh (a darker layer behind it). Offline: at the pillar's
  vertices the headliner texture (uv0 in interior_lod0) is dark, mean 27.9 against 127.8 on the roof, the transfer's
  ambient 0.184 vs 0.117. The game's pillar is only a little darker than its roof (13 vs 18): so either the game samples
  that texture elsewhere (its dash / headliner shader 1074f157 scales or picks its uv: the gauge shader 417907f8 scales
  uv by pc116.x) or lights the pillar far more. (~22:15: the uv is the same: vs 618013738ec64643 passes vertex
  element 2 (half2, the one we read as uv0) to o0 unchanged. So it is the light: 1074f157's output is
  tex x light + r1.w, an additive term after the texture (a specular / sheen), which lifts dark-textured trim the most;
  our cockpit has none. Next: that term's constants from draw #737 with `REGPU_TRACE_VC=1`.)
  (~22:15, draw #737's pixel constants from the same capture; ps 1074f157 reads 17, ranks -> numbers: 0 pc116 0.5,
  1 pc117 0.5, 2 pc118 3, 3 pc119 5, 4 pc136 the sun direction, 5 pc179 SHDir colour, 6 pc180 0.09 (TrackSettings
  CockpitSpecularAmount), 7 pc189 0.7, 8 pc190 0.25, 9 pc191 2, 10 pc197 1, 11 pc206 the camera?, 12 pc207 (0.301,
  0.501), 13 pc208 0, 14 pc209 1.5, 15 pc254, 16 pc255. Read so: colour = 2 x tex x lerp(light, max(X, 0.5), 0.5) +
  1.5 x shadow x (0.09 (r.l)^3 + 0.7 (r.l)^5), light = the vertex SH ambient (o4) + 1.5 x SHDir x the sun term, X a
  second light term; the max(.., 0.5) acts as a floor (like the needle's MinDiffuse 0.5) and would bring the dark-
  textured pillar to about the game's 13, but the same reading gives the roof ~79 where the game has 18: one term is
  still misread (X, or the texture's scale). Not built.) **Built ~22:40 as `FM3_COCKPIT_PRT=2`** (fm3_cockpit_prt mode 2,
  re-read: colour = 2 tex (0.5 L + 0.5 max(SHDir h, 0.5)), h = (0.5 n.l + 0.5)^2 a half-Lambert, L = the vertex SH +
  1.5 SHDir n.l vis, vis = max(shadow, 0.25), the specular left out; `FM3_COCKPIT_TEX_K` the texture's scale in the
  game's fetch, unknown): k 0.25 roof 20.0 (game 18.2) but dash 8.6 / 10.3 (game 21.9 / 25.7), pillar 3.0 (13.0),
  in-car 17.4; k 0.4 18.1 (roof 40.9). The dash subsets are other shaders of that family (e.g. plastic = 4d69c593)
  with their own constants: one formula for all cockpit materials does not hold. Mode 1 stays the better opt-in
  (16.2); the default the old fitted light. (The cockpit glass no longer casts in these modes: no change.)
  **The key for next time (~22:45):** the cockpit shaders of that family share one constant layout of *material
  parameters*; the headliner (draw #737) and the plastic (draw #742) differ only there: pc116 0.5 / 0, pc117 0.5 / 0,
  pc118 3 / 1, pc119 5 / 1.2, pc180 0.09 / 0.042, pc189 0.7 / 0.16, pc190 0.25 / 0.35, pc191 2 / 0.25 (the rest equal:
  sun pc136, SHDir pc179, camera pc206, pc207 0.301 / 0.501, pc209 1.5). pc116 / pc117 look like the shadersettings
  names MinDiffuse / UseDiffuseInsteadOfSH (the CR-X's gauge needle sets both to 0.5); pc118 / 119 / 180 / 189 two
  specular powers and amounts; pc190 the shadow floor; pc191 the diffuse scale (2 headliner, 0.25 plastic). The two
  shaders' code differs too (4d69c593 is not 1074f157 with other numbers), so each needs its own read; the defaults
  per material are presumably in the car shader file (Media\Shaders\Cars\shaders_v11.fxobj) or the cars' xds
  materials: find where 0.5 / 3 / 5 / 0.7 / 2 and 0 / 1 / 1.2 / 0.16 / 0.25 come from, then light each subset with its
  own set. (~22:50: shaders_v11.fxobj names them: CockpitHeadlinerColor, CockpitHeadlinerMinDarkness,
  CockpitHeadlinerTextureScale, CockpitClothColor / MinDarkness / TextureScale, CockpitPlasticPaintScale,
  CockpitSpecularAmount / Amount2 / Power / Power2, CockpitGaugeColor, CockpitBumpScale / Bias, CockpitNormalScale,
  MinDiffuse, UseDiffuseInsteadOfSH, MinShadowValue: start from tools/fm3_trackshader.py, which already reads .fxobj
  parameters for the track shaders, to get each cockpit material's defaults; shadersettings.xml overrides per car.)
  (~22:45, done: fm3_trackshader.containers over shaders_v11.fxobj, the registers that differed: containers 65 / 66 and
  71 / 78 are the cockpit pixel shaders: c116 MinDiffuse (default 0), c117 UseDiffuseInsteadOfSH (0), c118 / c119
  CockpitSpecularPower / Power2 (3 / 5), c180 CockpitSpecularAmount (0.3; the draws had 0.09 = TrackSettings
  CockpitSpecularAmount), c189 CockpitSpecularAmount2 (1), c190 MinShadowValue (0.25) or CockpitPlasticPaintScale,
  c191 GaugeEmissiveScale or MinShadowValue; 72 = CockpitGaugeColor 0.5, 77 = CockpitClothTextureScale, 79 =
  CockpitHeadlinerColor 0.7, 74-76 / 82-84 the bump ones (CockpitNormalScale 0.5, CockpitBumpScale / Bias). **Catch:**
  draw #737 (our headliner subset by its indices) had MinDiffuse 0.5, UseDiffuseInsteadOfSH 0.5, c191 2: exactly the
  CR-X's shadersettings for cockpit_gauge_needle (MinDiffuse 0.5, UseDiffuseInsteadOfSH 0.5, GaugeEmissiveScale 2),
  and the gauge-needle draw (#736) comes right before it. Either those registers carry over from the previous draw (the
  trace logs the register file) or our subset -> material names are off by one in the cockpit: settle that first
  (compare the carbin's material table order with the draw order; check draw #742 against the container its shader
  matches).) **Then (~22:50), matched by constant sets:** ps 3bb8846d (draw #738, untextured) is container 79 exactly:
  its one parameter is CockpitHeadlinerColor, c116 = 0.24 in the draw (the CR-X's headliner colour). So the game draws
  the subset at indices 13260 ... (our `leather`) with the headliner shader, and the tint run's roof + pillar magenta
  for 3bb8 fits that; ps 1074f157 (draw #737, indices 3870 ..., our `headliner`) fits containers 65 / 66 / 71 / 78 /
  74-85 (one of the cockpit families). Draws #733-746 all read the same vertex buffer (13CA2160, the interior's
  23,687 vertices), so the 13260 subset really is the low geometry (y <= 0.6): most likely our names are right and
  the game draws `leather` with that flat-colour shader (its parameter merely named CockpitHeadlinerColor), the
  roof + pillar tint being a lagged edit; the alternative (our names permuted) is not excluded. To settle: tint 3bb8
  again with a long wait and look, or render our 13260 subset alone. **Both done (~22:50):** the tint alone with 10-15 s
  waits (scratchpad cockpittint1.ps1): 3bb8 is the roof liner and the right A-pillar in the game, no lag; and our
  `leather` subset hidden changes nothing visible in our in-car view. So the game's roof / pillar shader drew, in the
  other boot's capture, the index list that our decode places low and out of view, with byte-identical vertex data.
  Unresolved; next: tint and capture in the same boot (cockpittint1 + a capture after the tint: the tinted draw's
  index list there), and check our cockpit sections' index lists against the carbin's (which list belongs to which
  part / material). **Same boot (~22:53, cockpittint1.ps1 + a capture, cap_same.txt):** the tinted draw is again #738,
  vs 6190a07aa58ac0a9 / ps 3bb8, 1,237 indices from 13260 (= our `leather`), and it covers the roof and the right
  A-pillar. The in-car draws by first index (ours): 733 c57d2035 chrome, 734 3a1f68e4 cloth, 735 417907f8
  gauge_emissive, 736 1074f157 gauge_needle, 737 1074f157 headliner, 738 3bb8846d leather (= the game's roof / pillar),
  739 09716012 metal, 740 09716012 mirrorMiddle, 741 2d1bad31 mottled, 742 4d69c593 plastic, 743 5741ce5e reflector,
  744 09716012 rubber, 745 09716012 solid. Open: the same index list is low, out-of-view geometry in our decode;
  vs 6190 reads the position as (t.x, t.w, t.y) x t.z + vc180 from its half4 (fetch swizzle t.y, t.x, t.w, t.z then
  .yzx): compare with the textured family's (618013738ec64643) and with fm3_carbin.vertices (x, y, z) x w; a part /
  vertex-base mix-up for this subset is the other candidate. (~22:55, tested: decoding the subset with 6190's component order
  instead spreads it over y -0.28 .. 1.16, no roof; the section offset (0, 0.517, 0.488) equals the draw's vc180, so
  our decode agrees with the game's. Still open.)
  **Decisive (~22:56, cockpittint2.ps1: 1074f157 tinted alone, long waits, same-boot capture):** the game's 3870 list
  (our `headliner`, draw #744 here) lights up only the gauge-cluster surround (471-783 x 593-688; roof box 0.0,
  cluster 0.575 magenta), while the 13260 list (our `leather`) is the roof and the A-pillar. Same vertex buffer for
  both (13CA133C, 947,480 bytes), same index lists: so the game shows the two lists the other way round from our
  decode. (A first guess, that the two vertex-shader families decode positions differently, was a misreading: read
  line by line both do position = permuted (x, y, z) x w + vc180 (618: r2.zxy x w + vc28.zxy, vc28 = vc180), the
  same placement; withdrawn.) Hypotheses left: the roof drawn by both lists at one depth with the later draw (3bb8)
  winning, which hides 1074's roof in its tint (but needs our `leather` list at the roof, which our decode does not
  give); or the capture's index print belonging to another draw. Next: render our 13260 list alone in the viewer
  (look-from the in-car camera) and the game's draw #738 alone (`REGPU_SKIP_SHADERS` / a ps edit to discard all but
  it), and compare where each lands. (~23:00, tried offline: our decoded vertices through vs 6190's opos arithmetic with draw
  #738's vc0-3: the leather list lands off-screen, but the headliner list does not come out as a clean roof band either
  (y 163-697 or 496-587 for the two fetch-order guesses), so the emulation itself is unverified: inconclusive.) (Also
  ruled out ~23:05: a list mix-up. The draws' index-buffer addresses follow our subset order back to back (cap2:
  bump_plastic2 13C7925C + 7,371 x 4 = headliner 13C80588, + 4,022 x 4 = metal 13C84460, + 1,288 x 4 = plastic
  13C85880, ... reflector + 574 x 4 = leather 13C9E890), and the vertex buffer base is the same for all of them.) Also seen: hiding the
  cockpit's `window` gives in-car 16.1 (16.4): the inside of the cockpit glass costs a little. **The driver measured:** `FM3_DRIVER=0` in-car 16.4 -> 15.6 (hands regions |diff| 33.6 ->
  29.8 and 52.4 -> 31.2): the posed-without-animation arms cost more than they add; kept on (the game shows its driver)
  until the animation is in, the user's call.
- **Regression check at the end of the evening (~22:30):** CrownJewel live grid / chase / in-car 14.4 / 15.0 / 16.5
  (earlier 14.3 / 15.0 / 16.4; the grid's crowd now cheers near the cars, in poses of its own). Road Atlanta's
  live_track compare came out 26.8, against 17.3 this afternoon: the game froze at another camera moment (its view
  closer, framed differently); the viewer files of 20:08 (52f04c1) restored for one run gave 30.8 on the same route, so
  not tonight's changes: these one-shot track compares vary with the freeze moment (Motegi 31-49 likewise).
- **The HUD's lap total (2026-11-28 ~16:00):** not near the race participant (a 3-lap and a 2-lap race changed none of
  the candidates there). The game takes it from its database (the executable's queries: `QuickRaceLapCount FROM
  Tracks` for Free Play quick races, `NumLaps FROM Races` for career races); a layout is (Tracks.MediaName,
  RibbonIndex), which the FM3T packet carries. tools/fm3_lapcounts.py -> out/world/lapcounts.json (145 layouts); the
  viewer shows the career count when all career races on the layout agree, else the quick-race count: CrownJewel
  ribbon 4 -> 3 (the test grid's career race; its quick race would be 4), Road Atlanta ribbon 0 -> 2 (the Free Play
  race's "0/2"). The race's mode is not streamed, so a Free Play race on a layout whose career races all agree on
  another count shows that count.
- **The first-person arms (2026-11-28 ~15:35, default):** the player's in-car arms are not Driver.skinbin (that is the
  driver the game draws in the other cars, vs 3fd7a3519ea31c8e, one draw a car): the in-car view draws a 40-byte-vertex
  mesh (8,227 vertices, the Granny hands model decompressed at load) with four in-car-only skinning shaders (vs
  56916c22af0dc846 dark sleeves, 11a5ef0a6d894766 the gloves, 52849793850ea0d3 / 0fe492477011ede7 grey parts; four bones
  a vertex, 3 x float4 rows per bone from c60, stride c255.z = 3, already in world space). tools/research/armsdump.ps1
  boots the grid in-car with `REGPU_TRACE_VC=1`, captures, and reads the vertex buffer and index lists with peek
  through the 0xA0000000 mirror (1 KB reads; the capture gives physical addresses) into work/arms_dump (game data);
  tools/fm3_driver_fp.py skins every vertex with the draw's palette (the shader's statements emulated), takes it into
  the player car's space (a cockpit draw's c8-c11, not mirrored: the anchors' space), splits the hands off within 17 cm
  of the grips, flat colours from each draw's material constant x a fitted 0.07 (no baked light in these meshes;
  `FM3_FP_LIGHT_K`) -> out/cars/driver_fp. The viewer uses it for the cockpit copy (`FM3_DRIVER_FP=0`: the old arms).
  In-car **14.2 -> 13.7 / 13.1 / 12.9**; gloves 38 / 32 against the game's 45 / 44. Then (~15:42) the gloves' centres
  came out 8.5 cm behind the CR-X's carbin grips (x / y within 2 cm, both hands alike): driver.json's mid is now the
  gloves' centre, so the viewer puts them on each car's grips: they sit where the game's do, in-car **13.6 / 12.9 /
  12.7**. Left: the logo / texture (the draws bind only normal maps; the colour pattern is elsewhere),
  draw 0fe49247's index list (peek stops partway), and the pose is the CR-X's grid pose (other cars: shifted to their
  grips; no steering animation beyond the hands turning with the wheel).
- **The roof liner and A-pillar as the game draws them (2026-11-28 ~15:05, default):** whatever the index puzzle
  (the cockpit's light, last paragraphs), the game's roof and A-pillar are one untextured draw (ps 3bb8846d, container
  79): CockpitHeadlinerColor (CR-X 0.24) x (the transfer's ambient + 1.5 SHDir x the transfer's sun term), no shadow.
  Our headliner mesh is those surfaces; fm3_cockpit.gdshader `flat_prt` now draws it so (needs the transfer: every
  library car since the rebuild). In-car (cam3) **16.4 -> 14.7 / 14.0 / 13.7**; A-pillar 2.0 -> 12.8 (game 13.0), roof
  17.1 -> 16.1 (18.2), top band |diff| 8.2 -> 5.9. `FM3_HEADLINER_FLAT=0` the textured one, `FM3_HEADLINER_COLOR=<g>`.
  The colour is the CR-X's (from the capture); other cars' CockpitHeadlinerColor is not read yet (default 0.7 in the
  shader file: per car somewhere, to find). (Found ~15:08: Media/Cars/ShaderSettings/Normal.xml, the global car
  shader settings: `cockpit_headliner` CockpitHeadlinerColor 0.24 for every car, a car's shadersettings.xml may
  override; that file also lists every cockpit material's MinDiffuse / UseDiffuseInsteadOfSH / CockpitSpecular* /
  MinShadowValue / GaugeEmissiveScale (gauge_emissive 2, gauge_needle 5) / CockpitPlasticPaintScale.)
  **Then the lit cockpit light made the default too (~15:10):** fm3_cockpit_prt (the transfer's ambient + SHDir x
  1.5 x n.l x Godot's sun shadow) for every cockpit material, the flat headliner in it: in-car **14.2 / 13.6 / 13.4**
  (flat headliner alone 14.7, the old light 16.4); dash middle |diff| 13.6 -> 10.2; grid / chase unchanged (14.4 /
  15.0). `FM3_COCKPIT_PRT=0` the old light.
- **The library rebuilt (2026-11-27 ~22:58-23:18):** all 510 cars with tools/fm3_car_library.py (none failed), so
  every cockpit carries the SH transfer (COLOR rg / alpha 0.5) for the opt-in cockpit modes. Checked 2026-11-28 00:18:
  grid / chase / in-car 14.3 / 15.0 / 16.4, the same as before. Seen then: live_compare.ps1 can leave fm3 and the
  viewer running after it prints, and a test that waits for fm3 to exit then hangs (the first check after the rebuild
  did, ~23:20 to midnight): close them by hand before the next boot.
- **A stale game feed (fixed ~21:47):** the feed file (the game's own frames for stage B) outlives the game; a boot
  without stage B never rewrites it, and the viewer showed the last boot's menu frame (Road Atlanta's environment
  select, left by the round-trip test) over the whole race (live_compare 164.9). The viewer now takes the feed only
  once its sequence has moved since its own first read (`world_view: the game feed is live` in the log). Default stays
  the old fitted light (in-car 16.5 / 15.8 / 15.4 after the change). The old switch `FM3_COCKPIT_VCOL=0` (no baked
  brightness) was tried too: 17.7, the pillar 4.1.
- **The crowd's light (2026-11-27 ~20:30):** the game's crowd pixel shader b32f44c528968ecc with its constants
  captured on the frozen grid (scratchpad crowdpc.ps1: 114 crowd draws, all alike): colour = albedo x (pc2 + pc0 x
  pc4.x x saturate(n.l)), then the fog (pc3, amount from the vertex shader); pc2 = TrackSettings <Crowds> dark
  (0.492 / 0.512 / 0.541), pc0 = light - dark (1.194 - 0.492 = 0.702 ...), pc1 = the sun direction, pc4.x = 1; no
  shadow term. fm3_crowd.gdshader now does exactly that (unshaded, in gamma like fm3_dynlit), with each track's own
  colours (fm3_track_export.py writes `Crowds` into <track>_track.json; the existing ones were updated in place) and the
  viewer's sun; the fitted x0.7 under Godot's light is gone (`FM3_CROWD3D_K` stays as a factor for tests). Live grid
  against the game: the whole frame 14.3 / 14.0 / 13.5 (before 14.2 / 13.9 / 13.5); mean colour of crowd crops (game /
  now / before): grandstand 89.2 / 90.5 / 89.8, right terrace 26.5 / 30.5 / 27.9, pit wall 117.8 / 123.2 / 121.6: the
  formula is 1-4 levels brighter than the game here, the fit was 0.6-3 (it was fitted on this grid); the gain is the
  other tracks' own crowd colours (Sebring 0.90 / 2.0, Catalunya 0.40 / 1.3), not checked against their games yet.
- **The crowd's classes (2026-11-27 ~17:35):** the .crowd record's second index (0-5, the open question of
  2026-11-26) is the person's crowd class in spectators.xml's crowdclass order: Sitting, Standing, Drunk, Photographer,
  Marshall, PitWorker (CrownJewel Ribbon_04: 1,347 / 1,168 / 0 / 79 / 9 / 24). The viewer draws each class with its
  models (the figure's _Sit / _Stand, Photographer_Stand, Marshall_Stand, Pitworker_Stand); the texture of the figure's
  two is picked per person (not in the record). Before, everyone sat and the class picked the texture. CrownJewel grid:
  the pit wall now shows the game's pit workers and photographer at the same spots; the stands' region against the
  game 15.5 -> 14.8, whole frame the same within noise. `FM3_CROWD3D_CLASS=0` as before.
- **The in-car driver (2026-11-27 ~17:25; PLAN-NEXT 3):** Media\Cars\Driver\Driver.skinbin is the first-person
  driver (arms, hands, legs; 1,156 vertices, 13 bones: the 13-track animations the game samples on the grid; the crowd's
  vertex layout behind a one-level header). `tools/fm3_driver.py` writes it (x mirrored to the library's space,
  triangles reversed, the texture's v flipped: unflipped the hands wore the suit's striped sleeves) as three meshes,
  arms / left hand / right hand. Each car's carbin header (after the exhaust emitters) starts with the driver's anchors:
  the wheel's centre, its axis, the two hand grips, two more points (`tools/fm3_car_anchors.py` -> `<car>_anchors.json`,
  all 510 cars; the CR-X's wheel centre (0.351, 0.546, -0.313) against its cockpit wheel's (0.350, 0.553, -0.280)). The
  viewer adds the meshes to each library car as cockpit parts, moved so the hands' midpoint meets the grips' midpoint;
  both hands turn with the steering needle; the cockpit shader discards their back faces (`cull` 1: the in-car camera
  sits inside the shoulders, double-sided they filled the view). CrownJewel grid in-car against the game: 18.0 (the
  same view without them ~17-19 in earlier runs). Not yet: the arms' steering animation (the Granny SteerLock2Lock
  files, Oodle1). FM3_DRIVER=0 off. The cockpit (gloves included) had gone ~2.5x darker than the game's since its
  2026-11-24 fit (roof liner 7.8 vs 20.0): COCKPIT_GAIN 1.0 -> 2.5 (roof 17.8, dash 19.0 vs 26.9; in-car view 18.0 ->
  16.4; gain 5: 19.9). Vertical faces stay too dark (A-pillar 2.1 vs 14.7).
  **The same driver is in every car (~19:20):** the game draws it once per car (vs 3fd7a3519ea31c8e, 8 draws on the
  grid, its vertex buffer = Driver.skinbin's vertices, 1,156 x 32 bytes, a 512 x 512 DXT5 texture; there is no other
  driver model: no head or torso), so the viewer now adds an outside copy (driver_*, lit as the car's parts, back faces
  culled) to every library car, hidden in the player's own in-car view as the rest of its outside. CrownJewel grid /
  chase / in-car unchanged (14.3 / 15.0 / 16.5).
  The driver's pose (for the arms to follow the wheel): the draw's bone palette is constants vc60 on, 4 rows a bone
  (bone 0 identity with the driver's place in the car, (0.778, -0.150, 0.060)); that value is nowhere in the game's
  readable memory (FM3-ReGPU `tools/analysis/floatscan.py`, the frozen grid): the palette is built in the car's draw and
  written straight into the command ring, so with stage B skipping that draw there is nothing to stream. Left: the
  Granny route (the SteerLock2Lock animations), or running only the driver's part of the car draw.
- **Scuffs (2026-11-27 ~17:00):** the paint VS passes the clamped damage amount on as o[1].w (r3.w is not touched
  after the lattice); the paint PS e41e183a423e6f1b blends texture 2 (the car's damage_lod0, grey scuffs and
  scratches with alpha) as colour x (1 - D.a x a) + D.rgb x a and its highlight x (1 - a). `tools/fm3_car_damage_tex.py`
  writes `<car>_tex/damage_lod0.png` for the library; the viewer puts each vertex's amount in CUSTOM0 when it rebuilds a
  damaged mesh (every vertex in the lattice, also those that do not move) and `fm3_carpaint.gdshader` blends the same
  way (damage_tex, has_damage set only once the mesh carries the amounts). **Not yet seen in a picture:** the poke
  test at 0.6 on the rear cells showed no scuffs in the game either (the game may rewrite the table from its physics
  state), and the chase camera after a crash shows the undamaged rear; the right stick switched to a trackside camera,
  not a look-back. Checked instead with a forced amount on every car (`FM3_SCUFF_TEST=0.6`, ~17:55): the scratches
  and scraped patches sit on the panels where they belong (the texture's UVs are the paint's), paint lightened and
  greyed where scuffed; real crashes apply them only where the lattice has damage.
  (Side finding from that trackside view: near the barrier the game draws standing 3D people, e.g. a photographer
  with a camera, where the viewer has one dark seated figure: PLAN-NEXT 2.)
- **Optimizing, round 2 (2026-11-27 ~16:30; frozen CrownJewel grid, stage B, the game running beside it; scratchpad
  perfab.ps1 starts one game and several viewers in turn, 50 s each; `FM3_FPS_LOG=1` now also prints draw calls by
  pass):** base ~40 fps: main view 2,192 draw calls + 1,314 for its shadows, the live cube ~1,000 + ~230 a frame (2 of
  6 faces). Measured variants: both suns at 2 cascades (`FM3_SUN_SPLITS=2`) ~41, shadows 150 m (`FM3_SHADOW_DIST`)
  ~40, no shadows ~43, 1 cube face a frame ~45, no 3D crowd ~41, MSAA off ~39: the viewer is CPU-bound (our script
  ~7.5 ms of a 25 ms frame: exposure 1.3, feed 1.3, packets 0.9, cars 2.7), not GPU-bound. The objects were the lever:
  8 library cars x ~90 body meshes (+ ~40 wheel / brake). **Car bodies merged by material** (`_merge_car_body`: a car's
  carbin_<car>_<material>_<n> meshes of one glTF material become one, ~54 -> ~13; lamps, glass, lenses, gauges,
  mirrors, badges kept apart; the damage directions follow, meta dmg_src): **~40 -> ~50 fps**, main 2,192 -> 1,828,
  shadows 1,314 -> 898; the picture the same (mean 0.1 between two runs). `FM3_CAR_MERGE=0` off. Visibility ranges
  for small track meshes (`_visibility_ranges`, <= 6 m across, hidden beyond 40 x size; FM3_VIS_K=0 off) hit only 64
  of CrownJewel's 1,928 meshes (the track is already merged into big groups): no measurable change; **off by default
  since ~18:00**: on Sebring they hid 737 of 3,217 meshes, visible scenery among them (live_track against the game
  19.4 / 20.3 / 21.8 without, 22.5 / 23.9 / 25.8 with; FM3_VIS_K=40 to try). Seen in the same Sebring runs: the
  viewer's exposure settles at W ~0.75 (L ~0.38-0.40), the picture brighter than the game's (the 2026-11-26 note had
  W 0.953 matching the game). Most likely the freeze moment, not a fault: this run's frozen view is a close-up with
  the black RSX over half the frame (low L), and a frozen game keeps the L it had adapted to before (the morning's
  note; there L 0.580 both ways). To confirm: `-FreezeAfter 11` or wtrack.ps1 in the same boot.
  Then (~17:30): the cars' lamps, glass, lenses, gauges, mirrors, badges and reflectors cast no sun shadow (each caster
  is drawn again per cascade): shadow draws 898 -> 694, ~50 -> ~52.5 fps, the cars' area identical (0.0);
  `FM3_CAR_SMALL_SHADOWS=1` as before. The in-car driver costs nothing measurable. Left: the live cube's faces draw
  their own sun shadows (~110 calls a face; Godot has no per-viewport switch for directional shadows); 1 face a frame
  would give ~53 (each face then renewed ~8 times a second).
  Then (~18:10): **the exposure's measurement read back asynchronously** (`RenderingDevice.texture_get_data_async`;
  `get_image()` waited for the GPU every 10 frames): live grid ~48 -> ~57 fps (the visibility ranges now off, which cost
  ~3), the same exposure (L 0.4085 both ways) and picture (0.1); `FM3_EXPO_SYNC=1` as before. Godot's separate render
  thread (`--render-thread separate`) gave ~55 with the old read but nothing on top of the async one, and its
  RenderingDevice calls must then come from the render thread (the async read failed): left single-threaded.
  Then (~18:25) **the 3D crowd per 96 m cell** (one MultiMesh's bounds spanned the whole track, so every person was
  drawn in the view, each shadow cascade and the cube faces: Motegi's 24,299 people, 61-81 M primitives -> 9 M), the
  people casting no sun shadow and left out of the reflection cube (CROWD_LAYER): CrownJewel ~55 -> ~59 fps, the stands
  the same but for the poses. Seen on Motegi: the viewer's start is slow, each library car taking 1-2.6 s on the main
  thread (`FM3_ATTACH_TIMING=1`: glTF load ~300 ms, textures ~180, scene 35-850, merge 90-270, set-up 80-270; ~0.45 s
  on CrownJewel), so the live_track picture is taken before the exposure settles (Motegi 30-39 against this morning's
  14.3 is that timing, not the picture). **Library cars now load on a worker thread** (glTF, textures, nodes;
  `_lib_load` / `_library_step`, two at a time; FM3_LIB_THREAD=0 as before): the main thread's share per car ~470 ->
  ~150 ms. And the Motegi live view was 3 fps steady: the 96 m crowd cells made 1,945 MultiMeshes (offline Motegi:
  96 m 161 fps, 256 m 206, **512 m 225 (now the default)**, one cell 245); live Motegi 3 -> 49-59 fps, CrownJewel ~60.
  (This morning's setup, one cell with shadows, gave Motegi 8 fps at 45 M primitives.) Motegi's and Sebring's frozen
  pictures stay brighter than the game's: the frozen close-up of the black RSX, the game's exposure still lagging from
  the shot before (the test's freeze timing), not today's changes.
- **Lightmap atlas in the track export (fm3_track_export.py atlas_lightmaps, on by default, --no-lm-atlas off):** the
  groups were split by their lightmap texture; the lightmaps whose parts keep their UVs in 0..1 (+-0.01, clamped) are
  packed into 4096-wide pages (lmpage_NN.png, 4 px of their own edge around each) and the groups that then differ only
  by page merge. RoadAtlanta: 1,502 of 2,109 lightmaps in 5 pages, meshes 4,569 -> 2,748; the viewer alone (no crowd,
  600 frames) 136 -> 188 fps, 5,943 -> 1,949 draw calls; the same view from both exports differs by 0.5 levels
  (filtering at the padded edges). All tracks rebuilt with it the same evening (CrownJewel -Ribbon 04, the others
  their default layout; Amalfi not in this game folder, unchanged).


## 2026-11-30 evening (until midnight): renderer speed, steering arms, disc 2 tracks

- **Renderer research:** `RENDERER-OPTIMIZATION.md` (a desk study of the viewer and Godot 4.7's source: top 10 list).
  Measured tonight with `tools\live\perf_ab.ps1` (live_smooth once per variant: a temporary `godot\override.cfg`
  and/or viewer environment, `name|cfg lines|ENV=v`), CrownJewel AI race, chase view unless said, the game beside it:
  - **Depth prepass off: chase 79 -> 87 fps (75 -> 85 in the first round), in-car 73 -> 80**; main-view draws
    909 -> 636, in-car 1,184 -> 791. Pictures unchanged (live_ab in one run: grid 13.4 / 13.4, chase 13.8 / 13.8,
    in-car 10.8 / 10.9). **Now off in project.godot**; `FM3_DEPTH_PREPASS=1` turns it back on at run time.
  - The shadowless sun for the side views (`_sun_layers`: the main sun on SUN_MAIN_LAYER for the main cameras, a
    shadowless copy on SUN_AUX_LAYER for the cube faces, mirrors, exposure view; `FM3_SUN_LAYERS=0` off): the cube's
    shadow draws 55 -> 0, but no fps change (79 / 79). Kept (harmless).
  - D3D12 instead of Vulkan: 78 against 75 (noise): stays Vulkan.
  - The live cube: off entirely 86 -> 95 fps, one face a frame 89, small meshes (<= 20 m, `FM3_CUBE_MIN_SIZE`, 175 of
    CrownJewel's 1,901) left out of it 83: stays at two faces. (The fps log's "cube" count sums the six faces' last
    renders; only two are drawn a frame.)
  - The exposure's mean from the image's mip chain instead of a 9,216-pixel GDScript loop: the 3 x 3 -> 1 x 1 mip step
    drops a row and a column (0.50 for an exact 0.74), so it averages the first odd level (3 x 3) by hand: within 0.2%
    of the exact mean (`FM3_EXPO_PIXELS=1` the loop). The packet loop reads each packet's type once.
  - **The car parts' in-car state set only when it changes** (player, view, steering mode, part count; it ran over
    ~800 parts every frame with string tests, an environment read and a shadow-setting call each): **chase 86 -> 101
    fps, in-car 80 -> 91** (round 4 against round 3's base), pictures unchanged (grid 13.2, chase 13.7, in-car 10.8).
  - Hidden car parts (the cockpits outside the in-car view, ~half) no longer placed every frame: chase 101 -> 104,
    in-car 91 -> 93 (round 5; near noise), pictures 13.4 / 13.8 / 10.8. The fps log now also prints each view's
    CPU / GPU render time (`render ms`: main, cube faces, frame setup).
  - Round 6: `rendering/limits/spatial_indexer/threaded_cull_minimum_instances=256` 105 -> 100 fps: left at the
    default. The new `render ms` line: the main view ~0.7 ms CPU and ~0.7 ms GPU of a ~9.5 ms frame (the GPU is far
    from the limit; the rest is outside the measured view render: scripts, culling, the other views).
  - One shadow-only proxy per car (`FM3_CAR_SHADOW_PROXY=1`: the opaque body parts merged, ~65-80 k triangles, the
    parts cast none): shadow draws 669 -> 372, but 101 -> 102 fps and in-car 91 / 91, pictures the same: left opt-in.
  - Left (RENDERER-OPTIMIZATION.md): texture arrays (4), the render thread (6), the rest of the script cost (7).
- **Every scene rebuilt with tonight's exporter fixes** (palettes R G B, tree-card UVs, no plain-colour shell; 21
  tracks, ~25 min at idle): CrownJewel live unchanged (grid 13.4, chase 13.8, in-car 10.8), Ladera offline (rebuild_ladera
  -Compare) **16.9 / 15.2 / 14.9** (17.2 / 15.6 / 15.2 before on this PC).
- **The Nordschleife's verges (open, decoded):** after the shell was left out the verge stays brown: its material is
  `shoulderGrass` with shader **shldr_blnd_spec_uv2_5**, which no recipe in fm3_families.py covers, so it falls back to
  slot 0 alone. Only the two Nurburgring layouts use it (287 models on the Nordschleife, 18 on the GP). Disassembled
  (`python tools\fm3_trackshader.py <FM3-files>\...\Nurburgring\bin\shaders\track\SHLDR_BLND_SPEC_UV2_5.fxobj`):
  five textures, Diffuse_A (s0, uvOS c120), Diffuse_B (s1, c121), Blend_A (s2, c122), Diffuse_C (s3, c123), Blend_B
  (s4, c124), lightmap s7 (c116); colour = lerp(lerp(A, B, Blend_A.a), C, Blend_B.a) x lerp(c247, c248, lightmap),
  then fog. Each layer's UV is the interpolated UV x its uvOS, with a per-layer rotation from the material's c0..c3
  (P[k].z / .w through sin / cos: P = [9, 9, 7.3, 73.4], [10, 10, 0, 6], [9, 9, 0.2, 45], [3, 3, 0, 0]). Needs a
  fifth sampler in fm3_blend.gdshaderinc (a new mode) and the UV routing. Its vertex shader (`--vs`): interpolator 4
  = a 2-float UV x uvOffsetScale (the layers' base UV), 6 and 5 = the two halves of a 4-float fetch (6 = the lightmap
  UV: the pixel shader maps it by Light_Map_uvOS; 5 = a second UV). On SHLDR_Nurb_165 (stride 28): byte 16 the tiled
  UV (46..53), byte 24 the lightmap's (0..1), byte 20 a narrow second UV (-0.16..0.06, 1.72..1.87: the blend masks'?),
  byte 12 unclear (-0.16..13.3, 21.2..21.5). Which layer reads 5 and how the c0..c3 angles rotate them is the part
  left to read. Sebring's EZ-up materials (FM3_DEBUG_MAT=ezup): they differ only in P[1].x (10-35, likely a specular
  power, not the palette row).
- **Frame pacing:** the exposure view every 30 frames instead of 10 (`FM3_EXPO_EVERY`, round 7): step jitter p95
  37.5% vs 36.5%: not the cause; left at 10.
- **The arms follow the steering (the RSX):** the game animates its first-person arms only in a running race (the
  frozen grid's bone palettes never change). `tools\research\armsteer_live.ps1` captures them (Free Play via the tour,
  past the countdown, in-car, the left stick held at each `-Steps` value, REGPU_TRACE_VC; Godot\work\arms_steer_live);
  `fm3_driver_fp.py ... --steer <dir>` makes the stick-0 pose the base and every other pose a blend shape (positions,
  normals; moves up to 0.30 m), driver.json `"steer"`; world_view.gd uses `driver_fp\<car>\driver.gltf` when it exists
  and blends by the streamed stick (piecewise linear; `FM3_DRIVER_STEER=0` off). Checked with the new
  `tools\live\live_steer.ps1` (live, in-car, each stick value: both pictures + compare.gd; `-Crop` takes fractions):
  the hands sit where the game's do at -1, -0.5, 0, 0.5, 1 (hand over hand at full lock, both at the bottom at 0).
  Only the RSX has its poses so far (the arms mesh is the same on every car; the poses are per car).
- **The cockpit in the sun (RoadAtlanta, found tonight, open):** in a running race with the car standing, region
  means game / ours: dash left 108 / 37, dash right 133 / 72, wheel top 66 / 26 (wheel-area compare ~55). Not a
  shadow: all sun shadows off 80 / 45, the body's in-car shadow off (`FM3_INCAR_BODY_SHADOW=0`) 109 / 42; the sun term
  x3 / x6 (`FM3_COCKPIT_SUN_K`) lifts only the sun-facing right side (149-156 against 117-126); the ambient x2.5
  (`FM3_COCKPIT_PRT_K=2.5`) matches the shaded parts (dash left 111 / 109, wheel 62 / 67; compare 46 -> 28). **But the
  game's cockpit changes between boots with the grid slot** (7th or 8th: the player starts in the sun or in the start
  bridge's shade): in a shaded boot the game's dash is 54 (road 204), and ambient x2.5 + sun x0.4 cost the frozen
  CrownJewel in-car 10.8 -> 21.2. So our cockpit light matches the shade (CrownJewel's frozen grid) and lacks the
  sunlit case: the same open item as the cars' track lightmap below (fetch 10: the game lights the cabin by where the
  car stands). Defaults unchanged. `tools\live\live_steer.ps1 -Steps 0 -Name <tag>` + a region-means script was the
  rig (work\backup-2026-11-29\dash_*.ps1).
- **The Nordschleife (Nurburgring) preview:** the overview camera shows a brown void: the game's terrain covers only the
  corridor along the loop (a top-down render shows the whole loop there), and the brown is the environment's
  background. Its one plain-colour shell (material `dark`, shader clr_0, 482 vertices over 7.7 x 6.7 km under the empty
  middle) came out as white patches in our default grey. **Left out** (clr_0 meshes over 2 km across): an ID render
  from the live grid camera showed it lying over the verge beside the start (the brown verge in the live compare),
  so the game cannot be drawing it there.
- **Disc 2 tracks live (live_track -FreezeAfter 20, chase, the Free Play RSX; HUD differences included):**
  Nordschleife (index 13) **18.8**, Nurburgring GP (12) **20.7**, Fujimi Kaido (4) **29.7**, Amalfi Coast and Rally
  di Positano (0, 14) are both AmalfiGP (ribbon 01: the viewer restarts itself on amalfigp.gltf) **23.5**. Seen: the
  GP's yellow tent cyan (its palette entry (180, 218, 213) is (213, 218, 180) read the other way: **fixed**, the 32 x 1
  8888 palettes (endian 2) are R G B A, not B G R A: fm3_tex.py [**wrong, undone 2026-12-01**: the column was misread;
  B G R A is right, see "2026-11-30 late"]; an offline render of the rebuilt GP from the live
  grid camera shows the tent yellow as in the game; `FM3_PAL_SWAP=0` the old reading; scenes built before keep the
  old colours until rebuilt), AmalfiGP's palm fronds missing (trunks only: **fixed**, their byte 12 is a vertex colour, not a UV; the exporter now
  takes bytes 16 / 20 for tree cards whose byte 12 is no 0..1 UV: the palms are back, AmalfiGP 23.5 -> 19.4 in a
  later boot),
  (after all fixes, live: Sebring 18.7 -> **17.8**, Fujimi **24.3** with the hillside blocks gone; Sebring's pit tents
  show a second palette fault: the game's are white, orange, teal, brown and purple, ours nearly all one colour, so the
  per-instance palette row (the .pvs flags' bits 9-13) is likely wrong or 0 for most of them: open. Checked: the
  plain tents (models 22-29: Ezup_type2_blue / red / yellow / green) all carry row 1 in their instance flags (the
  type-1 ones row 5), their materials differ only in P[0].w and P[1].x, and their model records' extra textures are
  lightmaps; so the colour per tent comes from somewhere not yet found (a capture of a tent draw would settle it))
  Fujimi's far hillside tree cards drawn as square blocks (**fixed**: treecard_diff_opac_2_2sd, stride 20, has its
  texture UV at byte 12 and the lightmap's at 16; we sampled both at 16, so each card's cut-out spread over the whole
  wall; an ID render from the live camera named VEG_CrdWall_light_001; a render from there after the fix shows the
  rock face and tree line as in the game. 15 of the tracks use treecard_: all rebuilt), AmalfiGP's sea dark where the game's is turquoise, and a Nordschleife tree in horizontal streaks, the
  Nordschleife's verge grass brown where the game's is green, its cones missing (race props). Trap fixed: the viewer
  that restarts itself on the race's track scene (_live_track) outlived the test and kept UDP 7342, so the next runs
  got no stream; the live scripts now stop it.
- **Disc 2 tracks built:** `build_track.ps1 -MediaRoot <FM3-files\game\Media\Tracks>` (their bin.zip already unpacked
  in `<track>\bin`): Amalfi (1,515 meshes, 3,094 people), FujimiKaido (1,618, 148), Nurburgring (2,032 meshes, 7.7 M
  triangles, 691 MB, 8,408 people), NurburgringF1 (1,371, 25,294). Not yet checked live.

## 2026-11-30 late (23:25-00:55): the Nordschleife's verges and cones, the sea, the Mini's roof, road glare, tent colours

All runs hidden (bg_run.ps1, below normal / idle); scripts in `Godot\work\backup-2026-11-29\` (shldr5_run, props_sea_run,
paintmix_cj, sea2, props_all, gate_ab, gate_cj, gate_seb, pal_seb .ps1, their .log beside them).
- **The Nordschleife's verges (done):** `shldr_blnd_spec_uv2_5` read from the disassembly: colour =
  lerp(lerp(A, B, Blend_A.a), C, Blend_B.a) x the lightmap term; base UV byte 16 (interpolator 4), second UV byte 20
  (5), lightmap 24 (6). A (slot 0) at base x P[0].xy; B (slot 1) at rot(base x P[0].xy, P[0].z); Blend_A (slot 2) at
  rot(second x P[1].xy, P[0].w); C (slot 3) at rot(base x P[2].xy, P[1].z); Blend_B (slot 4) at rot(second x P[3].xy,
  P[1].w); rot = the usual 2D rotation, angles in radians (the shader wraps them through frc). (The scalar ops of the
  disassembly interleave: r6.yz = second x P[1].xy comes from the `muls_prev` scalar slots; Blend_B's u/v order is the
  least sure part.) fm3_families.py `shldr5`, fm3_blend.gdshaderinc mode 20 with a fifth sampler (tex4). Live: the
  verge is green as in the game, region (0..330, 470..560) ours 56 / 63 / 35 against the game's 64 / 67 / 44 (brown
  74 / 63 / 42 before; a bit dark still). Whole frame 26.3 that boot: the car behind was a Mini drawn black (below).
- **Cones (done where the track has the model):** each layout's `CollObjs.xml` lists its physics props (Cone,
  BrakeMarker, LargeBoxBM, CatalunyaBarrier) with position and axes; the cone model is the track's `co_orgcone.bin`
  (or co_cone): a CAFF mesh, decoded far enough to draw (FM3-FORMATS.md "Physics props", `tools/fm3_collobj.py`); its
  texture is not decoded: orange with a white band. The exporter adds them (`props: N cones`): Nurburgring 54,
  RoadAtlanta 31, Sebring 177, Motegi 24, Mugello 0 (its layout has none), LeMans; CrownJewel has cones in its layouts
  but no co_*.bin (Physics\CollObjects.xml names no models): open. Live on the Nordschleife (`nord_cones`): every
  cone where the game's stands. The game moves them when hit: not streamed (they stay put here).
- **The sea (AmalfiGP, Amalfi):** OCEAN_ANIM_NORM_REFL_5 disassembled: the colour is the CubeMap slot (the pale cyan
  snapshot) by the reflected view, waves from NormalMapA, plus the sun's specular. Ours was a fixed dark mirror,
  (83, 85, 64) where the game's sea is (116, 154, 157). Now a turquoise rougher surface (0.30, 0.62, 0.66, rough 0.35):
  offline from the live camera (119, 161, 158). Flat (no waves). `FM3_SEA_OLD=1`: the old.
- **The Mini's roof:** the library paint was colour x (the base layer over white), so the Mini Cooper S's light-grey
  roof panel (nodamage_lod0 alpha 1) took the body colour: black where the game's is white. world_view.gd now gives
  library paint the raw nodamage_lod0 (or the colour's own base texture) with mix(colour, t.rgb, t.a), as the livery
  path did. CrownJewel live 13.3 / 13.8 / 10.9 (13.4 / 13.8 / 10.8). `FM3_PAINT_MIX=0`: as before.
- **Road glare clipping:** the road specular's lightmap gate (lightmap.r - dark) / (light - dark) was unclamped and
  reaches 1.5-4x (every track: the Nordschleife 4.0, AmalfiGP 4.0, Sebring 3.5, CrownJewel 2.4). Saturated to 0..1:
  the Nordschleife's grid road (offline from the live camera) 253 (99% clipped) -> 172, the game's 184; nearer 209 ->
  116, the game's 126. CrownJewel live (live_ab, one boot each) 13.4 / 13.8 / 10.9 -> 13.3 / 13.8 / 10.8. Default on,
  `FM3_ROAD_GATE_CLAMP=0` off. Sebring live, one boot each: clamped 17.4, unclamped 18.3 (18.7 earlier today).
- **Palette props' colour (Sebring's tents):** the .pvs instance's 5th field (bytes 14-17, read as u32 before) is a
  float, ModelData.x: on the palette-shaded instances it takes 0..30 (Sebring's tents 2..27, RoadAtlanta 0..30)
  where the flags' bits 9-13 (our "row" until now) are 4 or 5 on nearly all of them. fm3_pvs.py `data_x`; the exporter
  uses it as the palette column (`FM3_PAL_FLAGS=1`: the flags). With it Sebring's eight pit tents took eight colours,
  but every one with red and blue swapped against the game (teal as yellow, purple as red, brown as blue): **the
  evening's R G B A reading of the 32 x 1 palettes (33b8763) was wrong**; its check, the GP tent turning yellow,
  had the wrong column too. Read B G R A again (fm3_tex.py; `FM3_PAL_SWAP=1` the R G B A) all eight match the game in
  order (yellow, grey, purple, brown, teal, brown; `seb_pal2-*.png`). Sebring live 19.0 that boot (a different grid
  slot; compare tents by eye, region crop in pal_seb2's notes). Every track rebuilt after it (build_all3.ps1).
- **After the full rebuild (build_all3, 21 tracks, ~21 min idle):** CrownJewel live grid 13.4, chase 13.8, in-car 10.8;
  Ladera offline 16.9 / 15.2 / 14.9 (both unchanged). Cones per scene: Nordschleife 54, Sebring 177, SunsetInfield
  53, RoadAtlanta 31, Motegi 24, Suzuka 21, LeMans 12, Silverstone 127 (its own type SilvCone -> co_cone.bin, added
  last: not seen live yet); Mugello's layouts have brake markers only.
- **Left from tonight:** CrownJewel's cone model (its layouts list cones, its folder has no co_*.bin); the cones'
  texture (orange + white band is a stand-in) and other prop types (brake markers, boxes, barriers); the sea's waves;
  the Nordschleife verge a little dark (56 / 63 / 35 vs 64 / 67 / 44); the Mini's roof fix not seen live yet (no Mini
  near the camera in the later boots).

## 2026-12-01 (13:30-01:00): the track's shade under the cars, prop textures, the sea's waves, the cockpit's sun

All runs hidden (bg_run.ps1); scripts and logs in `Godot\work\backup-2026-11-29\` (confirm_1201, shade_ra, ocean_dbg,
perf_run8, cockpit3, ... .ps1 / .log).
- **Confirmations of 2026-11-30 late (live_track):** Silverstone 14.8 / 15.9 / 16.0 (no cone in that view; the road
  glare behind the car measures 193 vs the game's 189, 174 vs 164 further on: fine), RoadAtlanta 15.0 / 14.2 / 14.5,
  the Nurburgring GP 20.7 / 24.1 / 18.0 (as before).
- **The game's track lightmap is a resolved render target:** a capture's resolves land in the recomp's
  `out\run\out\res` as `<address>_WxH_vN.png`; fetch 10's address from tools\research\tlmdump.ps1 (150EA000 on
  CrownJewel's grid) is `150EA000_512x512_v0.png` there: built by 5 draws (#563-567, vs 3bffbf4d / 0ff77731, a 256 x
  256 target, cleared to white) that sample t7 = the track's own lightmaps (DXT1 512 x 512 / 1024 x 512): the track's
  lit surfaces drawn from above around the car. On CrownJewel's grid it is 231-255 everywhere (sunlit; DarkPoint 0.30,
  LightPoint 0.50: gate 1).
- **The shade map (tools/fm3_shademap.py, the exporter writes `<scene>_shade.json / .bin`):** the same from the
  scene: every lit, upward-facing surface (normal y > 0.5) sampled at half a metre, per 1 m cell the highest surface's
  lightmap brightness and the highest one at least 2.5 m below it (a road under a bridge or a tree's crown keeps its
  own), in 32 m tiles. RoadAtlanta 1.31 M cells, 9 MB (a top-down picture shows the tree and building shadows);
  AmalfiGP 0.84 M. TrackSettings TrackLightMapParams in `_track.json` ("TrackLightMap"). The viewer (`_shade_update`)
  takes per car the mean over 3 x 3 m around its origin on the layer it stands on (the top one unless the car is 1.5 m
  below it), smoothsteps it by DarkPoint / LightPoint and sets the instance uniform `track_shade` on the car's parts
  (only when it changes by > 0.02); fm3_carpaint / fm3_carsolid: sh = min(track_shade, max(shadow, MinShadowValue))
  (the game's formula), fm3_cockpit_prt: its sun term x min(shadow, track_shade). `FM3_SHADEMAP=0` off. Live on
  RoadAtlanta: the grid cars 0.83-0.99, a car driving under the start bridge 0.65 -> 0.00, another standing in shade
  0.31. (tools: `godot\viewer\shader_check.gd` compiles the car / track shaders on the GPU, through bg_run.)
- **The cockpit's sun, mode 3 now the default (FM3_COCKPIT_PRT=1 the old):** the game's cabin at RoadAtlanta changes
  between boots with the grid slot (the start bridge's shade), so cockpit A/Bs need one boot: **live_steer.ps1
  -Variants "a:ENV=v,b:ENV=v"** runs several viewers in one boot (each its own pictures `<Name>-<variant>_<x>-*`).
  The track shade under the player's car logs as `track shade <id> <gate> ... player` (0.48 and 0.61 in two boots:
  partly shaded slots). Measured (RoadAtlanta in-car crop 0.2,0.6,0.6,0.4, one boot per row; CrownJewel live_ab):
  | variant | RoadAtlanta boot 1 | boot 2 | boot 3 | CrownJewel in-car |
  |---|---|---|---|---|
  | mode 1 (hard n.l x shadow) | 22.2 | 38.0 / 40.6 / 39.4 | 38.5 | 10.8 |
  | mode 3 (the vertices' PRT sun x min(shadow, track shade)) | 29.8 | 32.3 / 29.7 / 28.0 | - | **10.4** |
  | mode 3, sun x1.5 | | | 26.0 | 11.7 |
  | mode 3, sun x2 | | 22.9 / 24.6 | 23.3 | 13.7 |
  | mode 3 without the shade map | 40.6 | 38.5 | | |
  | mode 4 (3 faded on faces turned from the sun), x2 / x3 | 33.6 / 34.7 (vs 25.7 mode 3 x2) | | | 13.0 / 16.2 |
  Mode 3 x1 is better than mode 1 on both tracks; RoadAtlanta would take x2 (its cabin lit even on faces turned
  from the sun: the wheel and the gloves, light bounced off the sunlit dash in the PRT transfer) where CrownJewel's
  game cabin stays dark (its roof shades it; ours lets more sun onto the inner A-pillar and door). Left: what shades
  CrownJewel's cabin in the game that ours misses (the cockpit's own shadow map?), then the sun x2.
- **The sea's own shader (fm3_water.gdshader):** the lit material showed no waves however strong its normal map (the
  game's waves are the reflection changing with the wave normals); the shader mixes a base colour towards the
  reflected colour by the Fresnel term of two scrolling NormalMapA layers, plus the sun's glint, unlit. 6 m tiles were
  averaged flat by the mips seen from the road: 30 m, slope x1.5, reflection x1.5 fit AmalfiGP from the live camera
  (115, 158, 163), std 35-46 against the game's (116, 154, 157), std 36-50 (the old material 27-40, no waves).
  `FM3_SEA_SHADER=0` the lit material; tests FM3_SEA_BASE / _REFL "r,g,b", _WAVE, _REFL_K, _TILE_M, _SPEC, _DEBUG.
- **Props, their own textures:** a co_*.bin's texture is in the file itself (the .data's 'texture 04.05.05.0032'
  record: format at +0x18, size at +0x24; data at the first 4 KB after the index buffer); cones orange with their
  white band and black base, LeMans' / Tsukuba's green and orange ones, markers, poles. The vertex scan now stops on
  denormals (the index words read as floats), not on values below 1e-5 (a marker's tiny coordinate ended it): every
  model reads but Sebring's markers / turn markers and Mugello's cone. **Brake markers:** CollObjs.xml's GraphicsName
  is only a running index; a marker texture is a strip of numerals and each model's UVs pick one (co_brakemarker0N =
  N), so fm3_collobj.plan() groups a track's markers along its AI line (out\world\ailines.json, the scene's x / z;
  45 points ~ 180 m) and numbers each group N..1 in driving order; RoadAtlanta's 'a' models (the board on the other
  side of its post) for the markers right of the line (a guess, not seen yet). RoadAtlanta 3 x 3 + 2 singles,
  LagunaSeca groups of 4 (01-04), SunsetInfield 4 x 2, Mugello 2 + 1. Silverstone's corner boards (SilvBM1 / 2,
  co_marker<name>.bin) have no rule yet.
- **Separate render thread** (perf_ab round 8, `[rendering] driver/threads/thread_model=2`): chase 111 fps vs 102 /
  107 (base twice), in-car 97 vs 91, but step jitter p95 51% vs 49% (in-car 56% vs 47%) and a frame more latency:
  left off.
- **The CR-X's own steering arms (done):** `tools\research\manuprobe.ps1` (screenshots along the Free Play
  manufacturer screen; `-Manu N` along that maker's car list) found Honda 20 steps right and the CR-X SiR ('91) 4 along
  its list; armsteer_live.ps1 and live_steer.ps1 take `-ManuSteps / -CarSteps` (their own copy of the tour's boot
  steps). The CR-X captured at RoadAtlanta at -1 / -0.5 / 0 / 0.5 / 1 (work\arms_steer_crx), built with
  `python tools\fm3_driver_fp.py ..\work\arms_dump out\cars\HON_CRXsi_91_anchors.json out\cars\driver_fp\hon_crxsi_91
  --steer ..\work\arms_steer_crx` (the poses move the arms up to 0.26 m); the viewer picks it up by the car's name.
  Live (crx_steer.ps1, the CR-X picked): the hands where the game's are at -1, 0 and 1 (hand over hand at full lock);
  CrownJewel's frozen grid unchanged (10.4 with or without: stick 0). That boot's player stood under the start bridge
  (track shade 0.00): the game's gloves 17 where ours were 55 (CrownJewel's sunlit grid: 48 / 51): the arms (no vertex
  light, the old fixed light) now x mix(0.35, 1, track_shade) (fm3_cockpit_prt shade_floor).
- **Frame pacing** (perf_ab round 9, chase, 30 s each): uncapped 95 fps step jitter p95 48%; vsync on the hidden
  desktop changes nothing (95 fps, 46%); `run/max_fps=90` p95 32%, `=60` 20%, but the car shake p95 1.9 -> 4.6 / 7.0 cm
  and speed jitter rises: left uncapped (`--fps N` caps it for a session).
- **After the full rebuild (build_all4; 21 tracks, 26 min):** the Nordschleife live **14.2 / 13.7 / 13.2** (18.1 on
  2026-11-30: its verges, cones with their texture, the road glare), RoadAtlanta 16.1 / 15.1 / 13.4, Sebring 19.0 /
  19.0 / 18.5 (other boots, other grid slots: RoadAtlanta 15.0, Sebring 17.4 earlier), CrownJewel 13.4 / 13.8 / 10.4,
  Ladera offline 16.9 / 15.2 / 14.9. A FujimiKaido file without shader blocks failed the new texture-block line
  (fixed). The shade maps were large where the whole land is lit ground (Autopark 155 MB, the Nordschleife 114,
  Fujimi 79): now only the tiles with some shade within 100 m of the track's AI lines (Autopark 10 MB); rebuilt
  again (build_all5).
- Small: the Nordschleife verge (Blend_B's UV order swapped: no difference; live it was within ~5 of the game in that
  boot) closed; CrownJewel's cone model does not exist in its files (its layouts list cones the game cannot draw
  either: closed); Sebring's markers / turn markers and Mugello's cone (16-byte vertices, UVs elsewhere) are not
  placed by any layout: left; the HUD fonts (`Media\UI\Fonts.zip` *_vector_aa.dt, an undocumented vector format):
  left.
- **The live cube's far plane** (perf_ab round 10; its 2 faces a frame drew 2806 calls against the main view's 1060):
  3000 m (default) 100 / 106 fps, 600 m 104, 300 m 102: noise, not the bound. The fps log's script share is ~1.8 ms
  of a ~10 ms frame (packets 0.72 ms for ~140 a frame, the cars 0.95); the main view 0.7 ms CPU / 1.5 GPU; the game
  runs on the same GPU beside it. Left.
- **build_all5** (16:00-16:23): every scene again with the trimmed shade maps (1.3-29 MB each).
- **The cockpit with the CR-X at RoadAtlanta** (cockpit6.ps1, the car picked; RoadAtlanta wanted the sun x2 with the
  RSX: the car or the light?): boot 1 (the player's shade 0.61) mode 1 18.1, mode 3 13.6, x2 11.8; boot 2 (0.00, under
  the start bridge) 14.3 / 11.1 / 11.2. So it is RoadAtlanta's light, not the RSX: the sun x2 helps where some sun
  reaches the car, while CrownJewel's grid (gate 1) wants x1 (10.4 vs 13.7). Left at x1; next: why CrownJewel's game
  cabin stays darker than ours under the same sun (its inner A-pillar and door: our shadow lets more sun in).
- **The game's track lightmap checked against our shade map** (tools\research\tlm_live.ps1: a running Free Play race
  with the car picked, REGPU_TRACE_VC=1, in-car, a capture; the resolved targets in the recomp's out\run\out\res):
  every car has its own map, the player 256 x 256 (here 15BFE000), each other car 64 x 64 (15C3E000, 1628D000, ...),
  centred on the car (the projection rows put the car's position at the centre). RoadAtlanta, the player under the
  start bridge: the game's map (112, 116, 123) = 0.45 all over, our shade map 0.46 at that car (gate 0 both); the other
  cars' maps white (sunlit), as ours. So the shade map's values agree; the difference left is that the game samples
  its map per pixel (each cabin pixel at its own world position) where we set one value a car: on a shadow edge
  (RoadAtlanta's 7th slot, ours 0.48-0.61) the game's sunlit half gets the full sun. That (not the light's strength)
  is likely why RoadAtlanta's in-car likes the sun x2. Next: the shade per pixel (a small texture around the player
  from the tiles, as the game's 256 x 256, sampled by world x / z in the car shaders).
- **The shade per pixel (opt-in, `FM3_SHADE_PX=1`):** world_view.gd `_shade_px_update` copies a 64 x 64 m window of
  the shade map around the player's car (1 m texels, the layer the car stands on; rebuilt when the car is 8 m from its
  centre: 64 row copies) into a texture the car's own materials sample at each pixel's world x / z (`fm3_shade_px` in
  fm3_carpaint / fm3_carsolid / fm3_cockpit_prt; a fragment -> light varying). The shade maps' empty cells now read
  255 (open) and the low array holds the top value where there is no lower layer (exporter; the existing maps patched).
  Tested at RoadAtlanta with the CR-X (shadepx.ps1): that boot's slot was sunlit (the car's mean 0.90, per pixel ~1.0):
  gloves 55 vs 48 per car (the game 39); the whole-crop numbers (21 vs 13) were the game's own hands moving between the
  variants (its idle hand animation: in-boot variants are noisy in-car); the second boot's car had rolled off its
  slot. CrownJewel unchanged (10.4). Left opt-in until a boot with a shadow edge across the car shows it.
- **Stage B: into a race and back out (tested; the open item "leaving a race back to the menus"):**
  `tools\live\stageb_exit.ps1` boots with FM3_STAGE_B=1 / FM3_LIVE=1 (hidden, the tour route), starts the live viewer
  on RoadAtlanta, races, pauses, quits, takes the post-race menu to the track select and back to the environment
  select, a game and a viewer picture at each step (out\live\stageb). All seven steps: the environment select through
  the game's frame feed; the race drawn by the viewer with the game's HUD laid over; the pause menu and the post-race
  menu laid over the viewer's race / replay; the track select and the environment select after the race through the
  feed again (the viewer went back to the game's frames by itself). The feed read 0.14 ms on average, 8 ms at most.
- **Stage B's cost in a race** (stageb_exit.ps1 -RaceSeconds 40, RoadAtlanta, chase view, the game's perf lines and the
  viewer's fps log): stage B on: the game at its 120 fps cap, 8.3 ms a frame, **372 draws, GPU 1.6 ms**; the viewer
  265-272 fps (main view 150-670 draws, the cube 1811). Stage B off (the live mirror): the game 236 fps, 3,140 draws,
  GPU 3.6 ms, its draw thread 73-77% busy. So in stage B the game's own frame is ~1.6 ms of GPU (clears, post, HUD):
  little left to take out.
- **Fujimi's speckled road (fixed) and AmalfiGP's cobbles:** Fujimi's asphalt is `road_blnd_diff_spec_unlit_3`
  (disassembled: road, skids, two bump-blend fetches, the lightmap and a shadow map: not decoded yet), drawn by our
  generic `road` recipe; with the mip bias -1 that gives the decoded road recipes the game's grain (2026-11-26) it came
  out speckled. The generic `road` and the cobbles' `ovly` recipes now sample without the bias
  (`FM3_GRAIN_BIAS_GENERIC=-1` the old; `FM3_GRAIN_BIAS` still overrides all). Road detail (mean neighbour difference)
  game / ours: Fujimi live near 10.6 / 10.9 (31.7 before), ahead 4.6 / 4.4, right 7.1 / 5.9; AmalfiGP offline ahead
  5.5 / 5.1 (8.4 before), right 8.6 / 8.0 (13.5). Whole frames as before (Fujimi 24.5, AmalfiGP 19.5, CrownJewel 13.4 /
  13.8 / 10.4: grain never lines up pixel for pixel).
- **Parked cars and other palette props with a reflection** (`diff_clr_spec_opac_refl_4`, on nearly every track: no
  recipe, so drawn with their white base texture; Fujimi's car park all white where the game's are dark green, grey,
  blue): disassembled (the colour variant of DIFF_CLR_SPEC_OPAC_REFL_4.fxobj): diffuse (slot 2) at UV x P[1].xy x
  P[0].w x lerp(diffuse, palette colour, paint mask (slot 3)), the palette (slot 4) at u = ModelData.x / 32, + the
  cube by the spec map (slot 0: left out). fm3_families.py: the `palette` mode with those slots. Fujimi offline: the
  cars dark green / brown / grey now. CrownJewel live 13.4 / 13.8 / 10.4, Ladera 16.9 / 15.2 / 14.9 (unchanged).
  Fujimi's zebra crossing: an exact ID render (FM3_NO_EXPOSURE=1 keeps the ID colours) put a material 'sidewalk'
  over it, shader `rdline_diff_opac_2` (road decals, 14 tracks), no recipe: drawn opaque by its texture, a smeared
  grey band. Disassembled: t0.rgb x P[0].z x the lightmap, opacity t0.a, t0 at UV x P[0].xy: the opac2 mode with t0
  as its own opacity. Offline: the crossing's stripes separate now (still less contrast than the game's); the game's
  two cones there have no model in Fujimi's files.
- **Recipes for shaders that had none** (tools\research\norecipe2.py: meshes per shader without a recipe, disc 2
  included, the one-texture opacity shaders too). Done this evening, each disassembled:
  - `rddet_diff_opac_2` (road cracks / patches: the Nordschleife, MapleValley, Mugello, Sebring) and
    `rdline_mip_diff_opac_2` (the Nurburgring's lines): the same code as the zebra decal (opacity = t0.a; cracks' alpha
    at most 180 of 255, cut out at 0.5 before);
  - `shldr_blnd_spec_2` (verges on Catalunya, Suzuka, LeMans, Autopark): A (slot 1) at UV x P[1].xy x B (slot 0) at
    the lightmap's UV x P[0].xy x P[0].z, blend mode 21 (`mul2`);
  - Amalfi's `shldr_diff_spec_ovly_vendor_2` / `road_diff_spec_ovly_blur_detailscale_2`: the overlay code of
    road_diff_spec_ovly_2, the second texture at world x / z x P[0].z (vendor) / the first at world x / z x P[0].x
    (blur_detailscale): the `ovly` mode (AmalfiGP 35 -> 111 meshes; not yet seen against a game picture).
  Left in the list: the generic cut-out paths (grass / tree / bush / chain cards: drawn with alpha already),
  `diff_spec_opac_2` (1,544 meshes, two textures), `chain_diff_spec_opac_2_2sd`, `rdedg_blnd_diff_spec_low_3`,
  `terr_blnd_spec_3` / `shldr_blnd_spec_3` where the existing recipe's parameter test fails (Amalfi, NurburgringF1).
- **Evening check after build_all6** (check_1201b.ps1; every scene rebuilt with the parked cars, the decals, the
  shldr_blnd_spec_2 verges): Suzuka **14.2** / 14.7 / 14.1 (15.3 on 11-30), Catalunya **10.5** / 10.7 / 10.8, LeMans
  14.0 / 13.3 / 12.1, the Nordschleife 13.7 / 13.3 / 12.8, CrownJewel 13.4 / 13.8 / 10.4, Ladera 16.9 / 15.2 / 14.9.
  LeMans rebuilt after it with the low road-edge recipe.
- **Two blend recipes' parameter tests relaxed** (the materials drew slot 0 alone): `shldr_blnd_spec_3` with
  P[0] = (1, 1, 0.7, 1.5) and P[2].z 10 (NurburgringF1, Amalfi: their grass / dirt / gravel verges; the test wanted
  P[0].w >= 5): the recipe's own layout (A at UV x P[0].xy, B x P[1].rgb at UV x P[2].xy); `terr_blnd_spec_3` with a
  zero-intensity specular vector (AmalfiGP's cement / rock / lemon grove / grass: P[1] = (4, 4, 0, 10); only when no
  other vector matches). The Nurburgring GP live **19.6 / 22.7 / 16.8** (20.7 / 24.1 / 18.0 before); AmalfiGP blend
  meshes 19 -> 78 (few in the offline view). Le Mans rebuilt for the road edges, Amalfi / Autopark / LeMans again for
  the terrain recipe (terr_rebuild.ps1).
- **More recipes (disassembled):** `rdedg_blnd_diff_opac_3` (Suzuka, the GP: the road_blnd_2 colour + an opacity map,
  blend mode 22 `road1o`), `rdedg_blnd_diff_spec_low_3` (Fujimi, LeMans: the blend recipe with A at world x / z),
  `shldr_blnd_spec_5` (MapleValley, the Nordschleife, the GP: the five-texture shoulder blend, Blend_B at the
  lightmap's UV), `shldr_blnd_2` (the GP, Motegi, NewYork, RoadAtlanta: the road_blnd_2 code), Amalfi's
  `rdedg_ovly_blnd_diff_spec_3` (the overlay of V.rgb on lerp(A, B, V.a), blend mode 23 `edgeovly`).
- **Final live checks** (check_1201c.ps1): Suzuka 14.3, the GP 21.5 (19.6 in the boot before: another grid slot; its
  grass was already ~30% too bright on 11-30: 137 / 174 / 92 vs the game's 105 / 130 / 73), AmalfiGP **18.5** (19.5),
  LeMans **12.7** (14.0), Fujimi **23.4** (24.5), CrownJewel 13.4 / 13.8 / 10.4, Ladera 16.9 / 15.2 / 14.8.
- **MapleValley after the shldr_blnd_spec_5 rebuild** (s5_rebuild.ps1): live **21.9** / 20.3 / 19.9 (24.0-25.8 in the
  earlier checks). The Nordschleife and the GP rebuilt with it too.
- **The GP's too-bright grass, found:** an exact ID render from the live camera (FM3_NO_EXPOSURE=1 --id) put material
  `Grass` (no recipe, colour factor 1) over the grass; FM3_DEBUG_MAT=grass on a debug export: 63 meshes of
  `shldr_diff_spec_vclr_1` and 46 of `shldr_diff_spec_1`, both P[0] = (1, 1, 0.7, 1.5). The plain one got its x0.7
  (fm3_trackshader.simple_terms' gain) and the vclr one did not: its pixel code multiplies the texture's `r1.yzzz` by
  c0.z on the vector side and `.x` on the scalar side, which the gain pattern (`.xyzz` only) missed. The pattern now
  takes any colour swizzle except `.wwww` (NewYork's glow shaders multiply the alpha by c0.w); over all 993 track
  shader files it adds only this one gain. NurburgringF1 rebuilt, live (gp_grass.ps1): **19.0** / 22.0 / 16.6 (21.5 /
  19.6 in the boots before); the grass strip left of the grid (0-300 x 340-385) **98 / 121 / 68 vs the game's 96 /
  118 / 63** (was 137 / 174 / 92 vs 105 / 130 / 73). The shader also multiplies by the vertex colour, not carried on
  the generic path (left out: the gain alone matches).
- **MapleValley's road glare, checked (open):** ours is flat white at the lower left (mean 207, neighbour difference
  2.4) where the game's keeps the asphalt's grain (176, 21.8); the shaded road is as sharp in both (3.5 vs 2.8). Ruled
  out, each measured: the formula (road_3clr_blnd_2's full pixel shader run in fir_vs with MapleValley's RoadSpec
  (-0.404, 1.413, 0.025, 2.01) gives a specular of 1-2.7 at the highlight, ours the same / 1.265: the lightmap gate's
  clamp); the runtime constants (a MapleValley capture, `work\backup-2026-11-29\capconsts_g.ps1` = research/capconsts
  with this PC's paths: the road draws' pc223 / pc224 as our json, TimeGain.w 1, sunColor 1, sunDir (0.4231, 0.5294,
  -0.7353) = our sun node exactly); the grain's mips (the file's own mip chain is box-like: alpha std 16.0 / 9.2 vs
  box 16.3 / 9.7); the grain bias (-3 offline: neighbour difference 2.2 -> 4.3); keeping values above 1
  (`FM3_HDR=1`, new opt-in: 2.2 -> 3.1; MapleValley's white point tops out at 290 / 255 = 1.14, so a 1.5 specular clips
  anyway); the normals (ours rebuilt from the geometry, the file's 10:10:10 ones within 0.22 deg on 40 MapleValley road
  meshes). The game's glare pixels (110-229) put its specular at ~0.2-0.7 there: ~3x less than ours. Left: the
  lightmap at the road and the shadow map's term (the specular scales linearly with the shadow sample, as the sun's
  diffuse does; what the game's two s_grayscaleShadowMap fetches hold there is not known).
- **Shaders surveyed as "no recipe" that need none:** `diff_spec_opac_2` (texture x P[0].z x lightmap, opacity its
  alpha: what the generic path does) and `chain_diff_spec_opac_2_2sd` (texture x lightmap, opacity alpha x fade).
- **LeMans' road edges, four recipes** (disassembled; fm3_families.py): `rdedg_blnd_diff_spec_high_4` /
  `_decal_high_6`: lerp(A x P[0], B + P[3], V.r), A at the first UV x P[1].xy, B at world x / z x P[1].w (the exporter
  now places a world-x/z second source too); `_low_4` / `_decal_low_6`: low_3's lerp(A + P[0], B x P[2], V.r) with B at
  the first / second UV. Left out: the offset map's rotated copy (anti-tiling), the road decals, the small P offsets.
- **LeMans with the four road-edge recipes** (blend meshes 334 -> 657, exactly the four shaders' 323): live **12.7 /
  12.1 / 11.7**.
- **Distant textures: the recomp draws with 16x anisotropic filtering** (the user: "the biggest remaining visual issues
  are anisotropy related, at least the distant stuff"). The console's fetch constants (MapleValley capture, dword 3
  bits 25-27) ask for none on nearly every texture (2:1 on the road's value map), which is why 2026-11-30 turned ours
  off "as the game"; but ReGPU gives its surface sampler 16x unless the launcher's "Anisotropy as the game asks" is on
  (src/gpu_host.cpp, ReGPU renderer.cpp SamplerAnisotropy), and this PC's out\user\settings.ini has
  `aniso_from_game=0`. The fetch constants also carry LOD biases (dword 4 bits 12-21, 1/32 steps): track diffuse
  -1.1875 (456 fetches, 27 shaders), lightmaps -0.75 (564), the road grain -1.375 and its value map -0.75 + 2:1 from
  ROAD_3CLR_BLND_2.fxobj's own sampler-state block (pairs (sampler << 16 | state, value): state 0x1c the LOD bias,
  0x24 the max anisotropy); cars / HUD 0. Sharpness (mean neighbour difference), MapleValley's live camera, ours
  rendered at 2560 and halved as the game's picture: far road game 6.25 / ours 5.08 / 4x aniso 6.22 / 16x 6.51 / the
  game's biases (`FM3_TEX_BIAS=-1.1875 FM3_LM_BIAS=-0.75`, new opt-in switches in fm3_baked / fm3_blend) 5.89; mid
  road 6.93 / 4.87 / 6.07 / 6.06 / 5.34; buildings 5.83 / 5.86 / 6.28 / 6.29 / 6.37; trees 19.99 / 21.93 / 22.02 /
  22.02 / 22.82. Anisotropy closes the road's gap; the biases alone do less and sharpen the trees past the game's.
- **16x anisotropic filtering again, the project default** (project.godot level 4; `FM3_ANISO=0` = off for A/Bs).
  Live A/B on CrownJewel, one boot each (live_ab.ps1 "off:,a16:FM3_ANISO=16"): mean |diff| grid 13.4 -> 13.8, chase
  13.7 -> 14.2, in-car 10.4 -> 10.5 (the per-pixel score punishes grain that never lands on the game's pixels), but the
  sharpness of the distant road reaches the game's: grid near-left road game 7.95 / off 5.60 / 16x 7.62, mid road
  9.85 / 9.06 / 10.15; chase left 8.54 / 5.65 / 8.23, mid 8.26 / 7.19 / 8.54. Side by side (out\live\compare
  aniso_crop_*.png) the asphalt, the painted stripes and the kerbs' texture match the game with 16x and smear into
  flat bands without it. Rule kept from now on: judge texture filtering by sharpness per region, not the whole-frame
  mean difference.
- **Fujimi after 16x: the generic road's grain bias +1 and the road edges' offsets** (edges_add.ps1). 16x made the
  generic road recipe (Fujimi's undecoded `road_blnd_diff_spec_unlit_3`) speckled again (near-right road detail 19.1
  vs the game's 9.6): its grain bias is now +1 (`GRAIN_BIAS_GENERIC`; the cobbles' ovly keeps 0; FM3_GRAIN_BIAS_GENERIC
  =<b> tests, the albedo bias is now grain_bias + tex_bias). The dark left lane (78 / 70 / 68 vs the game's 136 / 126 /
  123) was the shoulder `rdedg_blnd_diff_spec_low_3`: the recipe had left out "P[0]'s small offset on A", which is
  0.19 on a grain of mean 0.125 (A + P[0] = 2.5x A). The blend mode now adds `add0` / `add1` (low kinds A + P[0], high
  kinds B + P[3]). Fujimi live **23.1 -> 17.3** (the road beside the car 9.5 vs the game's 8.4); LeMans 12.9 / 12.2 /
  11.5 (12.7 / 12.1 / 11.7).
- **Every track under 16x** (check_a16.ps1, one boot each; grid slots differ per boot): AmalfiGP 20.3 (18.5 before),
  Catalunya 12.5 (10.5), MapleValley **18.7** (21.9), the GP 19.5 (19.0), the Nordschleife 13.8 (14.2), RoadAtlanta 18.9
  (15-16), Sebring **15.8** (17-19), Silverstone 12.9, Suzuka 14.3 (14.3). Sharpness per tile (8 x 6, tiles.py in the
  session scratchpad): no over-sharpening anywhere (AmalfiGP ours 11.6 vs the game's 13.7 over all tiles, Catalunya 5.9
  / 6.2, RoadAtlanta 8.7 / 8.3); the worse three are boot differences: their worst tiles are the cars and the near road
  (RoadAtlanta's frame was frozen after the start: the cars sit elsewhere in the two pictures).
- **AmalfiGP's cliff and cobbles under 16x** (the user's distant-detail point, continued). An AmalfiGP capture
  (capconsts.ps1 -Index 0): the terrain draws (`terr_blnd_spec_norm_5`, ps 9b342d6b) sample all four layers at LOD bias
  -1.1875, the lightmap -0.75, the normal map (DXN 512 x 512) at 0 with 2:1. Offline from the live camera, sharpness
  (game / ours before / now): cliff tiles 26.9 / 22.3 / 27.7, 30.4 / 27.2 / 31.8, 29.5 / 24.8 / 29.9 with the terrain
  at `tex_bias` -1 (BLEND3_TEX_BIAS; -1.1875 overshoots ~8% with 16x); the cobbles (ovly) 14.4 / 20.1 / 14.4 with
  grain bias +1.5 (GRAIN_BIAS_OVLY; +1 16.3, +2 13.5). Live AmalfiGP **20.3 -> 19.2**. Also the terrain's in-race
  normal-map lighting, run in fir_vs with the captured constants (c224 = RoadGloss (3, 17, 0.6, 0.7), P[2] = (7.2, 12,
  1, 0), c247 0 / c248 1.93): below the lightmap gate the diffuse light changes by ~0.75 x the change of N.L from the
  flat normal; above it a specular term (left out). Blend mode 9 now has that relief (derivative tangent frame,
  `relief_k` 0.75, FM3_RELIEF_K / FM3_RELIEF_FLIP tests), but **open:** our slot 4 texture is a 64 x 64 near-flat map
  (_0x2CF.bin, 49 KB) where the game fetches a 512 x 512 DXN one: the material's slot 4 points elsewhere than the
  game's t4 (the relief has no visible effect until that is found).
- **Correction, the cobbles:** the +1.5 above came from an offline region that held the game's car (offline renders have
  no cars); live the near cobbles went blurry. The game's two-texture road draws all sample at -1.19 / -1.375. Live A/B
  on AmalfiGP (agp_ovly_ab.ps1, one boot each), the ovly grain bias 0 / -1: mean |diff| 21.5 / **19.4**, sharpness over
  the tiles 0.87 / 0.96 of the game's, no tile too sharp: `GRAIN_BIAS_OVLY` -1. Rule: offline sharpness regions must
  avoid where the game's picture has cars.
- **Dark signs (refl recipe):** the GP's Mercedes-Benz banner (`stripe`, `diff_spec_refl_3` [b78, b49, b78]) drew as a
  dark reflection: `has_diffuse` compared the SPEC mask's and the diffuse's textures, the same one here. Disassembled:
  colour = (diffuse (sampler 2 = slot 2) + SPEC.a x P[0].x x the cube) x P[0].w x the lightmap. Now: a diffuse whenever
  slot 2 is filled (33 materials: the GP 28, one each on Catalunya, LeMans, the Nordschleife, RoadAmerica,
  SunsetInfield; rebuilt). The GP live 19.7 (19.5); the banner's lettering back (its blue still darker than the game's).
- **Cut-outs with alpha-to-coverage** in their own shader (fm3_baked_cut.gdshader = fm3_baked.gdshaderinc with
  FM3_A2C; only alpha-scissor materials get it, so the opaque world cannot go see-through as on 11-30). First look on
  the GP: the chain-link fences nearly vanish at a distance (thin wires' averaged alpha), where the game shows the mesh;
  A/B with a cut-out texture bias (FM3_CUT_BIAS, the game's -1.1875) running.
- **Cut-outs, decided** (cut_ab.ps1, the GP, one boot each): coverage + the game's bias -1.1875 **19.7 / 22.6 / 17.4**,
  plain cut + bias 20.1 / 22.9 / 17.5, the old cut at 0 20.0 / 22.6 / 19.0; side by side the chain-link fences read as
  the game's diamond mesh with coverage + bias, speckled with the old. Default now (fm3_baked_cut for every alpha-scissor
  track material, tex_bias -1.1875 on cut-outs; FM3_A2C=0, FM3_CUT_BIAS=<b> tests).
- **The sky's horizon band (open):** the GP's sky (and Suzuka's) is a deeper blue than the game's near the horizon
  (top-left 104 / 151 / 204 vs 135 / 194 / 221). Live A/B on the GP raising the dome (`FM3_SKY_DY`, new test switch;
  one boot each): 0 / 340 / 675 m: sky bands closest at 340 (y 60-90: 93 / 156 / 254 vs the game's 84 / 158 / 255; at
  0 71 / 137 / 245; 675 far too pale) but the whole frame 19.8 / 22.8 / 17.6, 21.0 / 21.9 / 22.1, 28.8 / 32.7 / 32.9:
  not settled on one track; the dome stays where SkyboxHeightOffset puts it.
- **Amalfi's low-resolution textures (the user, ~22:10):** 61 of AmalfiGP's textures (259 material slots) come from
  the .stx stream's 32 px copies (51) or 64 px CAFF copies (10): several town buildings' base textures
  (BLDG_Amfi_CheckerGeneric_A_001, Castle_003, PTA02_Hotel_001, PTA02_005, PTA03_007), the terrain's third layer
  (Rock#3, Grass#3) and its normal map. Their full-size .bix are not in AmalfiGP's bin.zip (3,287 entries), though the
  stx names them from AmalfiGP's own source folder: where the game gets them is open (its frame also draws 30 objects
  with 32 x 32 base textures). live.cmd opens the viewer at 1920 x 1080 where the game renders 2560 x 1440.
  **Settled:** disc 2's AmalfiGP (unpacked, 3,235 files) is the same (no 0x3F5 / 0x231, the same 64 x 64 0x2CF); each
  of those .stx stream entries occupies exactly a padded 32 x 32 (32 KB DXT5 / 16 KB DXT1 with tiling and packed mips),
  no larger copy inside. The shipped game has no full-size version of those 61 textures anywhere, so it draws them at
  32 px too (its frame fetches 30 such 32 x 32 base textures): not a deficit of ours. What reads as lower resolution is
  more likely the viewer window (live.cmd's 1920 x 1080 vs the game's 2560 x 1440) and the far-detail filtering
  (16x / biases, fixed tonight).
- live.cmd and tools\live\drive.ps1 now open the viewer at 2560 x 1440, the game's size, so the pictures line up
  pixel for pixel (the user, 2026-12-01; `--size 1920x1080` for a lighter window).
- **refl recipe's gain:** DIFF_SPEC_REFL_3's pixel shader re-read: (diffuse + spec.a x P[0].x x cube) x **P[0].w** x
  the lightmap light; the viewer multiplied by P[2].z (right for _norm_4 only). New recipe field `gain` (P[0].w in _3,
  P[2].z in _norm_4; old scenes fall back to tint1.z). The GP: 44 of 45 refl materials have P[0].w = 1 (the banner
  `stripe` too: P = (0.8, 1, 1, 1), (1, 1, 2, 40)), one 0.8; GP rebuilt. So the banner's darker blue is not a missing
  gain: its inputs (the cube, the lightmap, the texture) remain to check. fm3_glass added to shader_check.
  Live GP after the rebuild: 19.6 / 22.5 / 17.0 (unchanged). The main stand's whole front is darker than the game's,
  not just the banner (regions in gp_gain-cmp.png, game / ours): banner (30, 42, 53) / (21, 27, 33), the glass band
  under it (40, 52, 59) / (23, 25, 25: the game's is sky-blue), the DUNLOP band (29, 35, 33) / (20, 23, 21). A boot
  with `FM3_GLASS_PART=2` (the glass = its cube reflection only) left those regions as they were (26, 29, 31 on the
  band): so the band is either not a refl material or the live reflection cube path skips debug_part. Next: an ID
  render of the stand from a live camera (which materials), then their lightmap / cube.
## 2026-12-02 (12:55-): glass recipes, A/B tooling (bg_run -Env, live_track -Variants), Fujimi, MapleValley's skid

- **See-through windows (2026-12-02):** the ID render (live camera, unlit `--id`: with `--lit` the ID colours are
  tone-mapped and decode wrong) named the stand's bands: the banner `stripe` and `blackshort` (diff_spec_refl_3), the
  glass band and the DUNLOP band one mesh `windows` = **`diff_spec_opac_refl_3`, which had no recipe** (drawn as the
  plain baked texture, opaque). Its main pixel shader (ps at 5360 of 3): the refl_3 colour, (diffuse + spec.a x P[0].x
  x cube) x P[0].w x light, and **alpha = P[1].z + (1 - P[1].z) x diffuse.a** (P[1].z 0.6 on `windows`), blended. Now
  the refl recipe with `opacity` = P[1].z and fm3_glass_opac.gdshader (fm3_glass.gdshaderinc with FM3_GLASS_OPAC,
  blend_mix; `FM3_GLASS_OPAC=0` = the old opaque glass). The GP: 42 materials (the stand, shelters, gazebo, box
  trucks). Offline from the live camera the glass band 17 / 19 / 18 -> 24 / 30 / 29 and the stand's interior and
  people show through as in the game; banner 16 / 19 / 21 -> 17 / 20 / 23. **Live GP 19.6 / 22.5 / 17.0 -> 19.2 / 22.0 /
  16.5**; game / ours: glass band (40, 53, 60) / (33, 40, 40) (was 23, 25, 25), DUNLOP band (27, 32, 31) / (25, 29, 26),
  banner (30, 42, 54) / (22, 29, 36) (open: the game's glass and banner bluer, the cube's share).
- **bg_run's environment (2026-12-02): A/Bs of 12-01 / 12-02 run as `bg_run -Cmd "cmd /c set X=v&& prog"` were
  void:** the command line runs inside a .cmd file, which parses the `&&` itself, so X lands in a throwaway child cmd
  and prog runs on the defaults (`FM3_GLASS_PART=2`, the GP `FM3_A2C=0` run, `FM3_ALPHA_MIP_K`, `FM3_DYN_CUT`,
  `FM3_PROPS=0` on the debug exports). A/Bs through live_ab / job scripts (Set-Item env: in PowerShell) were fine.
  New: `bg_run.ps1 -Env 'A=1;B=x'` (set lines in the .cmd file, checked); and **`live_track.ps1 -Variants
  "a:,b:ENV=v;ENV=v"`**: one boot, one frozen game picture, one viewer per variant (boots differ by grid slot: two
  runs' pictures do not compare, the game vs game difference between two GP boots was 23).
- **Glass x the static cube's gain:** the game reads the static cube with its fetch constant's exponent (x2 on race
  tracks, envcube.json) wherever it samples it; the track glass took it at x1 (the car paint had it). Now
  `cube_gain` in fm3_glass (`FM3_GLASS_CUBE_GAIN` tests). One GP boot, -Variants: x1 20.0 / 22.7 / 17.3, **x2 19.9 /
  22.6 / 17.0**; the glass band 30.1 -> 28.6 from the game, the garage glass behind the fence 19.8 -> 18.3. Also the
  opac recipe's `tint1` no longer takes P[2] (there the specular power, (40, 0, 0): a red debug view).
- **The GP's chain-link fences** (`chainlink1`, baked with a lightmap, alpha-to-coverage): fainter than the game's
  (neighbour difference 4.1 vs 7.5 over the pit fence); `FM3_A2C=0` 5.2 but the frame 20.1 (worse): left on. Offline
  (no MSAA) `FM3_ALPHA_MIP_K` 0.25 / 0.6 / 1.2 and `FM3_CUT_BIAS` 0 barely change it: open. The garage glass behind it
  stays darker (24 vs 33). Also new: the sun-lit (no lightmap) cut-outs get the baked cut-outs' treatment
  (fm3_dynlit_cut.gdshader: alpha down the mips, the -1.1875 bias, alpha-to-coverage; `FM3_DYN_CUT=0` = the old
  discard); the GP fence is not one of them (no measured effect yet).
- **The glass, checked per track in one boot each (live_track -Variants, 2026-12-02 afternoon):** after the full
  rebuild, new vs old (`FM3_GLASS_OPAC=0;FM3_GLASS_CUBE_GAIN=1`) on 11 tracks: the new glass was worse on Sebring
  (+1.8), Fujimi (+1.0), MapleValley (+0.5-1.0), Catalunya (+0.3), AmalfiGP (+0.2), equal elsewhere. Causes:
  - **materials at opacity 1** (P[1].z = 1: Sebring's motorhomes, parked cars, fire trucks) have alpha 1 whatever the
    texture, but sat in Godot's transparent pass: cars behind them showed through. Now blended only below 1.
  - **whole buildings at opacity 0** (Fujimi's houses, Amalfi's buildings: textures almost all alpha 255) in a
    transparent pass that wrote no depth (Fujimi +3 after the first fix). fm3_glass_opac now `depth_draw_always`:
    Fujimi, AmalfiGP and the GP new = old to 0.1.
  - **the static cube's x2 on the glass**: worse on MapleValley (+1.5), Catalunya (+0.4), Sebring (+0.3), the GP
    -0.1 to -0.3: back to x1 (`FM3_GLASS_CUBE_GAIN` tests). So the GP stand's gain is the recipe (the reflection
    added) more than the blend; the earlier "19.6 -> 19.2" was across two boots.
  - `fir_frame.read_png` returns alpha 255 always (an RGBA file's alpha dropped): the first alpha check of the glass
    textures read 255 everywhere through it. Their real alpha (decoded): the GP windows 100-255, mean 165.
- **12-01's cut-out and sky A/Bs again, in one GP boot** (theirs were one boot per variant): current (coverage +
  bias -1.1875) **18.2 / 21.0 / 16.5**, `FM3_A2C=0` 18.4 / 21.3 / 16.7, coverage off and bias 0 18.4 / 21.3 / 16.7,
  `FM3_SKY_DY=340` 20.3 / 21.3 / 21.9. Both conclusions stand: alpha-to-coverage on, the sky dome at 0.
- **MapleValley's glare, one more input ruled out:** the road draws' `t11` (s_grayscaleShadowMap) is the cars' shadow
  map (a resolve dump from the AmalfiGP capture, `out\run\out\res\18708000_512x512_v0.png`: white except under the
  cars), so it cannot scale the open road's specular 3x down. The diffuse matches the game everywhere there (road
  centre 122 / 130, wall 227 / 206, shade 16 / 16): only the specular is off. Note MapleValley's RoadSkid2 = 2.01 (Sebring
  1.0, Catalunya 0.8): m = lerp(RS, RS2, grain.a) + lerp(RoadSkid2, RoadSkid, skid) adds up to +2 where our skid
  input (road_3clr: t1.r x t1.a) is near 0; the game's glare (m ~0.2-0.7) fits skid ~1. The skid input is the next
  suspect (open). Checked: the game's road_3clr_blnd_2 (shadowed variant, ps at 4032) takes skid = Blend_Value.r x .a
  (r8.y after `mul r8.e = r8.xxyz, r8.wwww`) and lerp(RoadSkid2, RoadSkid, skid), as ours; our Blend_Value textures
  (bix_00f3c 256 x 1024 = the capture's t1 size, 0034f, 0033d, 00f35) give r x a mean 0.45-0.56 (p10 0.22-0.40), a skid
  term ~1.0 on its own: m > 1 -> white. For the game's m the skid there must be ~0.9: where it samples Blend_Value
  (c121 Blend_Value_uvOS x P[1].yz, the UV set) is the remaining difference; needs a per-pixel capture.
  Later: every MapleValley road draw (ps bd874dc8, 10 draws) binds **t0 (Blend_B: the grain, whose alpha is the
  specular mask) = an ARGB8 512 x 512 at 0585A000**, not a track DXT5 like our bix_0033c (512 x 512 DXT5, alpha mean 21);
  draws #200-#20x read that texture with scissors 128 / 64 / 32 and resolve the copies (0599A000 ...): the game makes
  its mips at runtime. Where 0585A000 comes from is open (the next lead for the glare: dump it from a .fir capture,
  REGPU_FIR_CAPTURE, M1.md "How to capture"). `Media\Tracks\wfp.xds` (512 x 512 ARGB8, the same fetch word 84000002)
  is only a "Property of Turn 10 Studios" watermark, not it.
- **The road grain is grey in the game:** the recomp's resolve dumps (`out\run\out\res`, written by a debug-server
  capture) hold `0585A000_1024x1024_v0.png` from the MapleValley capture (12-01 19:53): the road's t0 is a render
  target (512 x 512 at 2x), made once at load, and its colour is **exactly the file grain's luminance** (vs bix_0033c:
  correlation 1.000 with 0.299 / 0.587 / 0.114, 0.996 with r / b alone; mean 85.7 vs 86.6; flipped or transposed ~0):
  r = g = b. CrownJewel's road shaders (3596e8e6, c252f6ac, 9e50ba14, fd6b3d2a in grid-single-1f.fir) bind the same
  kind (ARGB8 512 x 512 at 05CE3000, no data in the .fir: a render target). Our generic road mode already took the
  luminance (mode 2); modes 10 / 11 / 12 / 18 drew the brown rgb. Now `fm3_grain()` there (`FM3_GRAIN_LUM=0`: the rgb).
  The dump's alpha is 255 everywhere (the dump's, or the target's: whether the specular mask changes too is open).
  One boot each, grey / rgb: **CrownJewel grid 13.4 / 13.3 / 13.1 vs 13.7 / 13.6 / 13.6**, chase 13.9 vs 14.1, in-car
  equal; Sebring 17.7 / 17.6 / 16.0 vs 17.4 / 17.6 / 16.8; MapleValley b 19.4 vs 19.6; LeMans, the Nordschleife,
  Suzuka r -0.1, Catalunya r +0.1; the rest equal. Kept.
  The runtime copy's alpha (the specular mask) tried in one MapleValley boot (`FM3_SPEC_MASK`, test switch: 0 the
  file's alpha, 1 zero, 2 the grain's luminance): 23.8 / 20.7 / 19.7, 23.6 / 20.5 / 19.4, 24.0 / 21.1 / 20.3; the
  glare region (20-300, 450-700) game 153 (neighbour difference 14.2) vs 163 / 160 / 167 (8.5 / 8.2 / 6.4). The mask is
  not the driver (the skid term is); the file's alpha stays.
- **Viewer speed after the day's changes** (perf_ab, CrownJewel AI race, 30 s, the user gaming beside it): chase 93 /
  97 / 102 fps (98 over the run), in-car 80 / 84 / 87 (87); before 100-106 / 91-97: within ~5%.
- **Offline Ladera (rebuild_ladera -Compare) now 16.3 / 18.2 / 20.0** (was 16.9 / 15.2 / 14.9): the sky formula's
  skyGain x alpha (CrownJewel 0.1, its capture-based sky alpha ~1: x1.1 in gamma) makes the offline sky ~10% brighter
  than the 11-29 capture's screenshot (top 110 / 162 / 215 vs 105 / 147 / 188; `FM3_SKY_SHADER=0` 98 / 146 / 193 and
  16.8 / 15.5 / 15.3); the grey grain is neutral there (16.5 / 18.2 / 19.8 without). Live against the running game the
  same scene scored better with it (grid 13.5 vs 13.6, chase 14.1 vs 14.2, in-car 10.5 vs 10.6): the live picture is the
  reference; the offline one predates today's exposure state.
- **The decoded recipes' grain bias -1 -> -0.5** (GRAIN_BIAS_DECODED; every blend mode but the generic road, the
  overlay and paint4): the tile survey had the Nordschleife's mid road and Suzuka's verges sharper than the game's.
  One boot each, -1 / -0.5 / 0: the Nordschleife 15.0 / 15.0 / 14.9, Suzuka 13.5 / 13.4 / 13.3, the GP 15.7 / 15.5 /
  15.4, CrownJewel grid 13.4 / 13.3 (chase 13.9 / 13.8, in-car 10.5 / 10.4); sharpness ours / game over the tiles 1.13 /
  1.11 / 1.07, 1.06 / 1.04 / 1.02, the GP 1.05 / **1.00** / 0.95: -0.5 (0 goes softer than the game).
- **Final sweep of the day (22:10-22:52, every change in, one boot each):** AmalfiGP 18.6 / 18.9 / 18.4, Fujimi 16.0 /
  14.8 / 14.3, LeMans 13.9 / 13.2 / 12.1, Catalunya 9.9 / 10.0 / 10.0, MapleValley 21.5 / 20.6 / 20.0, the GP 16.0 / 17.4 /
  16.4, the Nordschleife 15.5 / 15.0 / 14.8, RoadAtlanta 16.4 / 15.3 / 13.4, Sebring 17.9 / 17.7 / 16.3, Silverstone 14.2 /
  15.3 / 15.4, Suzuka 13.6 / 14.2 / 13.5; **CrownJewel (live_ab) grid 13.3 / 13.2 / 13.0, chase 13.8 / 13.6 / 13.2, in-car
  10.4 / 10.1 / 9.8** (12-01: 13.8 / 14.2 / 10.5). Free Play scores move ~±2 with the grid slot between boots.
- **The cockpit's sun on Free Play (the RSX), one boot each, in-car (live_track -Cameras 2), FM3_COCKPIT_SUN_K 1 /
  1.5 / 2:** Sebring 16.4 / 19.1 / 23.0, the GP 18.1 / **15.5** / 16.7; the cabin's lower half game 77 / 68 vs ours
  60 / 49 at x1 (darker), but on Sebring more sun lights the wrong faces (error 26 -> 30 -> 36). Track by track, not a
  car constant (CrownJewel's CR-X x1, RoadAtlanta x2, the GP x1.5, Sebring x1): what shades / lights the game's cabin
  per track stays open; x1 kept. Also: the GP's fences are all LOD 0 (every GP mesh is): the game's far fence
  panels vanish by alpha test on their mips, not a LOD swap. Raising the cockpit's ambient (FM3_COCKPIT_PRT_K 1 / 1.3 /
  1.6) behaves the same (the GP 18.1 / 15.3 / 15.6, Sebring 16.9 / 18.8 / 22.0): the game's dash top is sunlit grey
  where ours is dark; a global factor over-lights Sebring's other faces.
- **The player's car top band** (roof + upper rear window, rows 400-430): darker than the game's on several tracks
  (MapleValley 48 vs 89, RoadAtlanta 54 vs 89, the GP 42 vs 68; Silverstone, the Nordschleife, Sebring close); in the
  game the window's top is bright (the sky at a grazing angle) and its lower part dark: a steeper Fresnel than ours.
  Open (the per-car glass constants come from the game; an override would be a guess).
- `shldr_blnd_diff_spec_vclr_rndm_3` (the GP's last no-recipe shader: Concrete_Concrete 26, Concrete_Skids 6,
  Asphalt_002 1): a rotated-UV second layer, a blend map, a fourth layer and the vertex colour; not in the grid view
  (0% of its pixels), left.
- **Fujimi's lamps, settled (2026-12-03):** a capture of Fujimi's grid (capconsts -Index 4, cap-fujimi.log): the 8
  lamp draws (ps a0407595, pc0 = 2.3 1 1 0) bind t0 = the 256 x 512 atlas bix_00092 and t7 = a lightmap tile (c247 0.01,
  c248 2.2): the formula below holds. The atlas's alpha (the glow mask) covers only the pedestrian signal's figure and
  green dot: the car traffic light's lamps have no alpha, so no glow in the game either (their green is painted lit).
  Nothing to add: the plain path draws them as the game does.
## 2026-12-03 (19:00-): the unchecked tracks, Positano's road, Motegi's sun

- **Eight tracks never checked live** (one boot each, live_track): Laguna Seca 14.2 / 13.9 / 13.7, Mugello 15.5 /
  15.4 / 14.7, New York 20.6 / 20.7 / 22.0, Positano 23.7 / 24.2 / 23.0, Road America 16.4 / 17.0 / 17.1, Sunset
  Peninsula 16.3 / 16.1 / 16.7, Tsukuba 15.1 / 14.9 / 19.6, **Motegi 61.9 / 59.3 / 59.4**.
- **Positano's road streaked:** `road_asphalt` = `road_diff_spec_ovly_blur_detailscale_2` at stride 20 (one UV
  pair, byte 16, the lightmap's too); the recipe required two UV pairs, so these meshes kept the overlay texture alone
  at its own UV (stretched streaks where the game has smooth asphalt). The recipe now takes the one pair for both
  (fm3_families.py); Amalfi and AmalfiGP rebuilt. The road is the game's smooth grey (live 23.0, another boot).
- **Motegi faces the sun:** the game's frame is washed out (white sky, glow over the right half, a lens flare): its
  bloom on the HDR scene plus the sun (`SKY_Sun_001`, shader sun_contribution, and `SKY_SunFlare_001`), neither drawn
  by us. Tried in one boot: `FM3_HDR=1` renders the whole frame far darker (mean 71 vs 116: the HDR path is broken
  as it stands), and an opt-in Godot glow (`FM3_BLOOM=1` with FM3_HDR; FM3_BLOOM_CUT / _K) adds nothing without an HDR
  source. Needs: the HDR path fixed, the sun drawn, then the bloom (open).
  **The HDR path was only saved wrong (fixed 21:40):** offline, the same view with and without FM3_HDR=1 had the same
  exposure (L 0.366, W 0.696) but the HDR picture's road was 20 where the normal one is 77 = 77 left linear
  (0.302 -> 0.074): _root_picture encoded to sRGB only float images, and the HDR window's image came back 8-bit but
  linear. Now encoded whenever FM3_HDR is on: offline the two match exactly (road 77, sky 138 / 164 / 190). Live,
  one Motegi boot: normal 13.5 / 13.6 / 13.5, HDR 13.5 / 13.7 / 13.5, + glow at threshold 1.0 equal, at 0.7 x2 14.0 /
  14.5 / 14.4 (worse). **This boot's slot did not face the sun: Motegi's 61.9 was one sun-facing slot**, and only such
  a view can test the bloom (still needs the sun disc drawn). The 12-01 "HDR gains nothing" measurements were made
  with the dark saved pictures too. The sun disc: on the GP `SKY_Sun_001` (shader sun_contribution, stride 12, no
  textures) is in the scene as an untextured lit mesh at the name table's 0.6 grey, not centred on the camera like the
  dome (skydome_ nodes only); on Motegi none exported. Next: decode sun_contribution, place it with the dome, draw it
  unlit and bright (above 1 under FM3_HDR), then the bloom on a sun-facing boot.
- **`rdline_blnd_spec_opac_alph_3`** (road lines, LagunaSeca 188 / MapleValley 69 / Mugello 83 materials with the
  rdline2 mode now): disassembled, the same code as rdline_blnd_spec_opac_3: added to that recipe. Live (other boots):
  Mugello 16.2, LagunaSeca 18.6 (its earlier 14.2 froze at another moment: the cars elsewhere), MapleValley 21.6.
- **Mugello's grid boxes are black, open:** game white. Material__240151742 (`rdline_blnd_spec_opac_3`, the road-marking
  atlas bix_0060f over the road alpha 5f5, P[0] black, x 0.8): with the new debug switch `FM3_BLEND_DEBUG` (1 = the
  unlit colour, 2 = the light alone; fm3_blend) the colour is white as in the game, **the light is black**: the lines'
  lightmap lookup (lmpage_01, the placed instance's atlas rect; slot 7 = 60d, an stx entry) lands on black. Ruled out:
  preferring the material's own lightmap over the instance's (same), the lightmap UV without the mesh's UV tile (3 x 1,
  offset -1: no change on the lines, and other meshes moved). Then (a Mugello capture, cap-mugello.log): the game's
  line draws (ps 955ae0b2, 432 of them) bind t7 = a 512 x 512 lightmap with **c116 = (0.9668, 0.2168, 1/512, 1/512): one
  texel**, uniform light over each line (the .pvs rect's scale passes our `< 0.9` test: it is (sx, sy, ox, oy)).
  Our scene's TEXCOORD_1 on those meshes samples lmpage_00/01 at 198-228 (bright), yet the shader's light term is
  black there (FM3_BLEND_DEBUG=2), and `FM3_SHADOW_K=0` changes nothing: the alpha shader (fm3_blend_alpha) is not
  sampling what the glTF holds. Next: read UV2 / light_tex inside fm3_blend_alpha for mode 14 (e.g. a debug output of
  UV2), and check the material gets ao_texture in _blend_material (has_lightmap / light_tex) for the BLEND_ALPHA path.
  **Found and fixed:** FM3_BLEND_DEBUG=3 / 4 (UV2 as colour / the lightmap sample): the lines' own lightmap is the stx
  atlas entry 60d, rect (1/512, 1/512, 0.9668, 0.2168) = the game's c116: one texel, at (495, 111) of the 512 x 512
  atlas 1306, which is in the atlas's **empty right column (x 480-511, black in the file's atlas)**: the game's runtime
  atlas has the decals' light there (its source not found). The exporter now (a) maps a rect of at most 2 texels to its
  centre (no bilinear / mip bleed from neighbours), (b) when that texel is black in our atlas, drops the lightmap, and
  the blend shader lights decals without one (modes 13 / 14 / 17) at the track's full light. Mugello's grid boxes and
  the left edge line are white as in the game. All scenes rebuilt (~20:30). Live, one boot each (21:00-21:24): Mugello
  14.8 / 14.8 / 14.5 (was 16.2 / 15.9 / 15.8), LagunaSeca 14.9 / 14.2 / 13.9 (18.6, another freeze moment), Catalunya
  10.1, Sebring 18.0, the GP 15.4 / 16.7 / 15.4, Silverstone 14.2, Suzuka 12.3 / 12.5 / 12.3 (13.6), MapleValley 26.4
  (a slot facing the glare: the known open glare, not the decals).
- **Fujimi's traffic-light lamps (open, see above: settled):** the lit lamp is `Material__37` = `diff_glow_1` (P = (2.3, 1, 1, 0), (5.8,
  0, 0, 0)); its pixel shader: t0.rgb x (1 + t0.a x P[0].x) x the lightmap light (t0 at UV x P[0].yz). A recipe for it
  (tried, reverted): the lamp came out darker than the plain path draws it (the instance's .pvs lightmap is dark
  inside the housing, and the exporter attaches it even without the shader's slot 7). Before trying again: what
  lights the game's lamp (its t7 for that draw in a capture).
- **Fujimi (live 21-24, the third worst):** grey translucent wedges in the sky (top left, above the road) =
  `TERR_FUJI_MT_008` (`diff_opac_clampv_2`, a mountain card cut out by its alpha): alpha-to-coverage drew its mid alpha
  translucent; with `FM3_A2C=0` the mountain is solid as in the game. Alpha-to-coverage is now only on the thin
  cut-outs (chain / tree / bush / treecard shaders, exporter extras `fm3_a2c`; `FM3_A2C_ALL=1` = every cut-out as
  before), and `*_clampv_*` shaders sample V clamped (extras `fm3_clampv`; no visible effect here). Also seen: the
  power lines (`OBJ_Fuji_PowerLines_001`: no texture, no UV, the 0.85 grey fallback) white where the game's are dark;
  a cone beside the grid in the game, none in ours.
  - Live, one boot each, coverage on chain / tree / bush only vs every cut-out vs off: Fujimi 17.5 / 21.1 / 17.4, the
    GP 20.2 / 20.0 / 20.3, Sebring equal. The GP's fences are `diff_opac_*` (fence, meshfence, grate, barbed): so
    **coverage on every cut-out but the `*_clampv_*` cards** (`FM3_A2C_THIN=1` at export = chain / tree / bush only).
    Then Fujimi 17.5 / 16.0 / 15.2 (all 21.5, off 17.2), the GP 16.2 / 19.1 / 15.2 (= all; off 16.5 / 19.4 / 15.4).
  - **The power lines:** shader `clr_0`, whose pixel shader outputs P[0].rgb unlit (+ fog; specular strength P[1].x
    = 0): (0.196, 0.196, 0.196) on Fujimi's. The exporter's untextured meshes took a colour guessed from the name
    ('line' -> 0.85 white); now `clr_*` materials take P[0] (gamma -> linear) and are unlit (`FM3_CLR_FLAT=0` at export:
    the old guess). The wires dark as in the game. (The Nordschleife's 'dark' shell, clr_0, also takes its own P[0].)
  - **All 11 tracks after the rebuild** (2026-12-02 ~17:30, live_track -Variants, the new coverage rule vs coverage on
    every cut-out, one boot each): AmalfiGP 19.6 / 20.0 / 19.0 (all +0.1), **Fujimi 21.0 / 18.3 / 17.3 (all +2.0)**,
    LeMans 13.0 / 12.4 / 11.9, Catalunya 10.2 / 10.3 / 10.5, MapleValley 26.6 / 23.6 / 23.0, the GP 19.5 / 22.3 / 17.1,
    the Nordschleife 15.5 / 15.2 / 14.8, RoadAtlanta 18.3 / 18.2 / 18.9, Sebring 17.1 / 17.0 / 16.1, Silverstone 16.4 /
    17.7 / 17.8 (all +0.1), Suzuka 13.1 / 13.2 / 12.8: never worse. (Scores across boots move with the grid slot.)
  - MapleValley's road3 recipe samples Blend_Value at the lightmap UV x P[1].yz as the game's code (c121 x c1.yz): the
    UV scale is not the skid difference either.
  - **Cones on tracks without a cone model** (fm3_collobj.plan): FujimiKaido and CrownJewel ship no co_*cone.bin, so
    their layouts' cones were left out; now another track's (the first in name order with one; each track's file
    differs a little, the same orange cone; `FM3_CONE_FALLBACK=0` off). Fujimi's two grid cones now stand where the
    game draws them (the crosswalk, the right edge). CrownJewel (Ribbon_04, 18 cones): none in the grid / chase / in-car
    views; a test build without the scene's 3D crowd read 13.9 / 14.4 / 10.7 vs 13.8 / 14.2 / 10.6, the difference
    being the crowd, not the cones.
- **The sky's formula (the horizon band, fixed):** SKY_DIFF_DESAT_1's main pixel shader (disassembled): colour =
  texture.rgb x (SkyScale.x + TimeGain.y x texture.a), in gamma space; the captures' runtime constants: c222 =
  (skyScale, 0, cubeSkyScale, cubeSkyGain), c249 = (time, **skyGain**, 0, 1) (MapleValley 1.25 / 1.2, AmalfiGP 1.2 /
  0.11 = their TrackSettings). We drew texture x skyScale on the linear colour, no skyGain. Now fm3_sky.gdshader (the
  exporter writes extras fm3_sky_scale / fm3_sky_alpha; `FM3_SKY_SHADER=0` = the old). The GP's sky textures' alpha
  0.2-0.4 (skyGain 0.4). **One GP boot: 20.1 / 22.9 / 17.4 -> 16.4 / 17.5 / 16.4**; game / new / old: sky top left
  (143, 212, 244) / (136, 203, 242) / (114, 171, 241), high (81, 156, 255) / (78, 150, 255) / (70, 136, 245), horizon
  (163, 232, 248) / (157, 226, 250) / (127, 185, 249). (The 340 m dome of 12-01 was chasing this.)
  All scenes rebuilt; one boot per track, new / old (`FM3_SKY_SHADER=0`): AmalfiGP 19.0 / 19.0, Fujimi 17.2 / 17.2,
  LeMans 13.3 / 13.3, Catalunya 10.1 / 10.1, MapleValley **21.7 / 22.0**, the GP **16.0 / 17.3 / 16.3 vs 19.6 / 22.5 /
  17.3**, the Nordschleife 13.8 / 13.9, RoadAtlanta 18.8 / 18.7, Sebring 17.4 / 17.2 (slightly worse), Silverstone
  14.5 / 14.0 / 14.2 vs 14.4 / 14.3 / 14.4, Suzuka **12.7 / 13.3 / 13.1 vs 13.3 / 13.8 / 13.2**; CrownJewel (live_ab)
  grid 13.5 / 13.3 / 13.1 vs 13.6 / 13.4 / 13.2, chase 14.1 vs 14.2, in-car 10.5 vs 10.6.
- **Sebring's pit building glass front black** (tile survey: (92, 97, 99) vs the game's (121, 127, 125)): an ID render
  named `BLDG_Sebr_Pit_Bldg_Window_Long` = `diff_spec_opac_refl_norm_4`, P = (0.8, 1, 1, 0.3), (1, 1, 1, 2), (40,
  0.01, 0, 0), (1, 1, 1, 0); the recipe's gain was P[2].z = 0 (black; before 12-02 the viewer's tint1.z, the same 0).
  Its pixel shader (ps at 4112): no final c0.w / P[2].z multiply; alpha = (c1.z - c0.w) x diffuse.a + c0.w = lerp(P[0].w,
  P[1].z, diffuse.a). Now gain 1 and opacity floor P[0].w for that variant. The front is light reflective glass as in
  the game; one boot, blended 19.3 / 19.4 / 18.8 vs opaque 19.2 / 19.3 / 18.7.
- **The cut-outs' alpha down the mips (alpha_mip_k 0.25) stays:** the GP's farther pit fence shows no mesh in the game
  (only posts) where ours draws the panels; `FM3_ALPHA_MIP_K=0` in one boot each: the GP 15.9 / 17.1 / 15.8 vs 16.0 /
  17.2 / 16.0, Sebring 18.4 vs 18.5, but Silverstone **14.2 / 14.8 / 15.1 vs 12.5 / 12.7 / 12.8**, the Nordschleife 15.6
  vs 15.4, CrownJewel grid 13.9 vs 13.7. (Refl gains other than 1, 0.6-0.9 on 327 materials: 326 are
  diff_spec_refl_3's P[0].w, the multiply its code has.)
- **The player's car glass x0.7** (fm3_carglass live_glass_scale): the RSX's rear window lighter than the game's on 10
  of 11 tracks after the sky formula (the live cube sees the brighter sky): Catalunya 36 / 46 / 51 vs 20 / 30 / 35,
  Silverstone 37 / 41 / 42 vs 16 / 22 / 28. One boot each, 1.0 / 0.7 / 0.5: Sebring 15.6 / 15.5 / 15.5, Silverstone g
  15.4 / 15.3 / 15.3, Catalunya 11.0 / 10.9 / 10.8, CrownJewel grid 13.6 / 13.5: 0.7.

## 2026-12-03 (23:00-): the sun (the grey ball dropped, the sun glow drawn)

- **How the game draws its sun** (two MapleValley captures with vertex constants, `capconsts.ps1 -Vc`, new switch;
  `-LookBackAt s` = FM3_LOOK_BACK_AT, the camera looking back): two draws after the sky, only when the sun is near the
  view (none in a look-back frame). (1) The sun sphere (SKY_Sun_001 / SKY_SunSphere_001, `sun_contribution`, radius 33,
  stride 12) inside an occlusion query, with the sky's pixel shader: never seen, it only counts the sun's visible pixels.
  We drew it as a grey 0.6 lit ball at the world's origin: **dropped** (exporter). (2) The sun glow: SKY_SunFlare_* (a
  4-vertex quad, 1847 units across round its origin, `flare_diff_opac_rgba`, the sun's rays texture, 512 x 512, the
  .pvs's first texture), additive (ONE, ONE), no depth test, through a matrix the CPU builds each frame (vs
  c14664244ceb5e8b: pos x vc1 + vc2, then the matrix; ps 6d57c2b9113d56b4: colour = tex.rgb x tex.a x c2.z x c0.x,
  c0 = P[0] = 1). The sphere's matrix (vc128-131): unscaled, the sun 2420 deep at the top edge of the view = **2807 units
  from the camera** (0.67 degrees radius). The glow shares its translation; in that frame its rotation / scale part was
  all zero: the query had passed 0 samples (the sun just above the frame) - the glow shrinks with what the query sees.
  The exporter skipped flare_ meshes: now exported (nodes `sunflare_`, the sky's UV reading; `FM3_SUNFLARE=0` = the old).
- **The viewer** (fm3_sunflare.gdshader, world_view.gd `_setup_sunflare`): the quad turned to the camera along the
  sun's direction at the measured scale (1 / 2807 per quad unit: the rays reach ~18 degrees round the sun), additive,
  no depth test; its brightness x the unoccluded share of the sun's disc (25 depth samples: on screen and nothing nearer
  than 1500 units - not 2807: the sky dome, 1749 high, is nearer than that overhead and hid the sun from itself; the
  first render added nothing). Tests: FM3_SUNFLARE_SIZE, _GAIN, _OCCL (0 = always visible). Open: c2.z (not set for the
  draw in the capture; the last value written was 0.855, taken as 1); the game shrinks the quad with the occlusion,
  ours dims it; colour space (added after the gamma -> linear of each, not in the game's space).
- **Measured:** offline MapleValley looking at the sun from 40 m up: 37% of our frame is already pure white from the
  sky texture alone; the glow changes 5062 pixels (max +42) on the hills and trees under the sun, the same with the
  occlusion off (5060). Live, one MapleValley boot: glow / none **31.0 / 26.1 / 22.7 both** (the grid camera does not see
  the sun; this boot froze in a camera cut, the game's close-up of the car's nose against ours a step behind: the 31).
  Scenes with the sun rebuilt (Autopark, Catalunya, CrownJewel, LagunaSeca, MapleValley, Mugello, RoadAtlanta,
  Silverstone, Suzuka, Tsukuba, NurburgringF1, FujimiKaido: one sunflare node each, no sphere) and Ladera
  (rebuild_ladera -Compare 16.3 / 18.2 / 19.9, was 16.3 / 18.2 / 20.0: the grid view does not see the sun).
- **Motegi has no sun meshes at all** (none of its 2637 model files holds flare_ / sun_contribution): its washed-out
  sun-facing slot (61.9) is not this glow. Its sky (sun elevation 38 degrees, above the top of the frame) and the
  game's exposure / bloom remain the suspects (open: needs that slot again; the grid slot is random per boot).

## 2026-12-04 (00:00-02:00): a sun in view, New York's dark glass buildings

- **The sun glow in the game, hunted:** the AI lines' start headings against each track's sun (sun elevation 16.5-52
  degrees): Autopark (Sedona, Free Play 18) 16.5 degrees up but behind the grid; Silverstone 7 degrees off the heading
  at 26.8 up (the top edge). Captures: Camino Viejo (index 2, Montserrat: no sun draw), Sedona (sun behind: the glow's
  matrix with w < 0), Sedona looking back (`capconsts -LookBackAt 120`; new: `live_track.ps1 -LookBackAt`): the sun in
  frame (ndc -0.66 / -0.40) but behind the stand's roof, the query 0 of 4363 samples passed: no glow. The game's glow
  is rare at a grid; the white sky round the sun there is its sky texture (and bloom). One Sedona look-back boot (a
  camera-cut freeze): glow / none 20.7 / 18.6 / 18.9 both, HDR 20.2 / 18.0 / 18.4, **FM3_BLOOM 32.7** (Godot's glow as
  set up is far off: not usable as is).
- **Freezes in camera cuts:** three of five boots froze in a pre-race close-up at `-FreezeAfter 8` (the game's
  picture a cinematic shot, ours another): `-FreezeAfter 12` landed in the race (timer 1.1 s) on New York.
- **New York's glass-fronted buildings near black (fixed):** in a live boot the upper-right buildings read (11, 14, 17)
  where the game's are (56, 65, 74), the shop front left (13, 14, 13) vs (28, 33, 34). An ID render from the live
  camera: Material__11507 (diff_spec_opac_refl_3, opacity 0.45) and Material__38061; their lightmap is lit (mean 59-78
  at the vertices), offline opaque / x4 cube changed nothing, `FM3_NO_SHADOWS=1` gave 68 / 28 (the game 56 / 28): **the
  glass shader took Godot's raw sun shadow map** (the other buildings' shadows, x0.15, on top of their lightmap), while
  fm3_baked / fm3_blend take it only near the cars (fm3_carshadow.gdshaderinc: the game has no shadow map of the
  track). fm3_glass now does the same, with the track's ShadowColor (`FM3_GLASS_SHADOW_RAW=1` = the old; offline
  renders have no cars and keep the raw map). One New York boot: **19.1 / 19.1 / 20.0 vs 20.7 / 21.2 / 21.2**; Sebring
  17.8 / 17.5 / 15.7 both.
- **New York's road** is 1.15-1.2x darker and yellower than the game's in two boots (road (118, 120, 102) vs (139, 139,
  123)); the road1 textures are neutral grey, fog is under 1% that near: open (the lightmap or the spec term).

## 2026-12-04 (13:00-14:40): lightmaps per layout, textures read from the running game

- **Input kept apart from the user's games:** every boot I start sets FM3_MINIMIZED=1, which turns on
  FM3_VIRTUAL_PAD_ONLY (no XInput pad, wheel, keyboard or mouse read, the wheel system and its force feedback not
  started; the virtual pad is the debug server's, in-process). FM3 commit 00a1dc4 closes the last gap: such boots no
  longer start SDL's pad scan (it opened PlayStation / Nintendo pads: lightbar, rumble). FM3_PAD_TEST still works.
- **New tools:** `FM3_LOOK_STICK=<rx>,<ry>` (FM3 1beade9: the right stick held anywhere, read on every poll, so the
  debug server's `env` turns the camera while the game runs); `tools/research/sunsweep.ps1` (a boot that turns the
  chase / bumper camera around the car and takes a picture each way, -Rb N camera presses, -Capture);
  `tools/research/captex.ps1` (a draw's texture read from the game's memory with peek: -Ps shader, -Slot, -Pc a
  constant's text, -All every matching draw), `captex_decode.py` (decode it), `lmcompare.py` (match a runtime
  lightmap to the exported files, fit the difference).
- **The sun glow, still not seen unoccluded:** the stick's angle maps to the camera's yaw around the car (stick
  (sin a, cos a) looks a degrees from the heading). Sedona from the bumper view (2 RB presses), the sun's bearing:
  the game issues the occlusion query and the glow draw, **query passed 0 of 4424 samples**, the glow's matrix zero:
  the sun (16.5 deg up, the lowest of all grids) sits on the grandstand's roof line. Camino Viejo: a rock face. Every
  other grid has the sun 25-52 deg up, above the level views (half height 22.5 deg). The glow's pixel constants
  there: c0 = (1, 0, 0, 0), c1 = the sun direction; c2 not set in that frame. Next if wanted: an AI-driven lap with
  the stick toward the sun (FM3_AI_PLAYER) to find an open-sky moment.
- **New York's road: lightmaps are per layout (found):** the game's road draws bind whole-lightmap .bix files
  59D, 5A1, 5A3 ... 5AD (all 8 road draws, read from memory, byte-identical to the files); our scene uses 59C, 5A0,
  5A2 ... The layout files say why: `NewYork_00.pvs` places model 250 with lightmap 5A0, `newyork_01.pvs` with
  5A1 (instances carry their own lightmap; layout 01's set is a separate bake, ~15-20% brighter on the road). The
  tour races New York **layout 01**; our scene was built for 00 (build_track's default, the first .pvs). A layout-01
  scene (`out\world\newyork_01.gltf`, build_track -Ribbon 01 -OutName newyork_01; the viewer takes it for that race
  by itself), one boot, same game picture: **19.7 / 21.1 / 20.7 vs 20.3 / 21.3 / 21.4**; road near left ours/game
  0.86 -> **0.97**, near right 0.97 -> 1.00, far 0.89 -> 0.97; the building tops 0.97 -> 0.88 (their lightmaps differ
  per layout too: open). Kept as a stopgap until the layout overlays (PLAN-NEXT). Other runtime road lightmaps
  matched our files exactly (Ladera, Suzuka, Laguna Seca, Mugello, Sunset Peninsula: all raced layout 00).
  **AmalfiGP and Le Mans race layout 01 against layout-00 scenes too** (viewer logs): the same mismatch likely.
- **Road decals' light:** the game's runtime lightmap atlas for the decals is assembled at load from the stx
  entries (its layout matches none of the file atlases, so the file atlas's black right column is not where the
  game reads); the decals' texel in one read: (230, 235, 235), ~0.9 of full where ours falls back to 1.0. Kept.
- **MapleValley's glare, a lead ruled out:** the road draws' skid textures (t1, read from memory: 33F, 341, 343,
  345, 359, 35B, 35D, 35F) are files our scene has too (each its own road piece); their r x a means 0.26-0.48. Open:
  the per-pixel capture of the road draw.
- **HUD fonts (`Media\UI\Fonts\*_vector_aa.dt`):** CAFF ('CAFF21.11.05.0034'), a `.data` section ('vfont.12.07.06.0035',
  metrics, then 40-byte glyph records: code point, advance, offsets / counts into the mesh, x offset) and a `.gpu`
  section (the glyph meshes). shift-engine's FH1 notes describe the same kind (vertex = 4 half floats x, y, u, v;
  u16 indices; coverage from u^2 - v, the x sign marking the anti-aliasing skirt). A reader is still to write.
- **(14:40-15:10) The HUD in the game's own fonts:** `tools/fm3_vfont.py` decodes every `*_vector_aa.dt` (the layout
  above, settled): a glyph record = code, advance, vertex byte offset / count, first index / triangle count, x offset
  (the mesh starts at x 0; drawn at pen + offset); vertices (|x|, y, u, v) in em with **the x sign = the triangle's
  side s** (one sign per triangle), inside where **s (u^2 - v) < 0** (curves carry (-1, 1), (0, -1), (1, 1)); the
  metrics block's totals check (A: 180,162 vertices, 259,650 indices = the .gpu size). The faces: a / b Helvetica
  regular / bold, d / e condensed bold / regular, boing a script, dg1-dg5 digit faces (dg3 the wide heavy numerals,
  dg2 / dg4 / dg5 LCD styles), sym 4 symbols. Atlases at 96 px/em in `out\hud_fonts` (game data, not in git);
  fm3_hud.gd uses b (labels), d (lap times), dg3 (place / laps / gear / speed numerals), falling back to b;
  `FM3_HUD_GAME_FONTS=0` = the Arial stand-ins. `godot/tests/hud_shot.gd` renders the HUD offline with sample values.
- **Layout lightmaps elsewhere:** AmalfiGP has one .pvs for every layout (no mismatch; its layout-01 scene deleted).
  Le Mans: lemans_01.pvs places 16,507 instances vs 7,520 (the full circuit), 73 of 1,808 shared models change their
  lightmap; a live A/B did not switch to `lemans_01.gltf` (590 MB) in time (13.6 / 12.8 / 12.5 both): left for the
  overlays (the scene stays in out\world).
- **Shaders without a recipe (norecipe2.py, all tracks):** by meshes grass_diff_opac_2_2sd 16,777, treecard 3,623,
  chain_diff_opac_2_2sd 1,606, diff_spec_opac_2 1,544, chain_diff_spec_opac_2_2sd 1,371, ...: cut-outs and plain
  diffuse / specular the generic path draws; exact recipes need each shader's HLSL (hlsldump.ps1) and a check.
- **MapleValley's glare (fixed):** the road's pixel shader (ps bd874dc89c3a303d, ReGPU's HLSL from hlsldump.ps1)
  computes m = lerp(RoadSpecular, RoadSpecular2, grain.a) + **saturate(lerp(RoadSkid2, RoadSkid, t1.r x t1.a))**
  (its c223 = TrackSettings' RoadSpecular line; t1 at in5.xy x c5.zw x P[1].yz + c5.xy); ours had no saturate, and
  MapleValley's RoadSkid2 = 2.01 put the skid term at ~2. fm3_blend now clamps it (`FM3_SKID_SAT=0` = the old). One
  boot: **19.0 / 17.7 / 16.6 vs 21.7 / 20.8 / 20.3**; the glare (lower left) ours/game 1.20 -> **1.02**, road centre
  1.08 -> 1.03. Only tracks with RoadSkid / RoadSkid2 > 1 change (MapleValley 2.01, New York 1.1).
- **Silverstone's corner boards (placed, a heuristic):** fm3_collobj.py SIGNS: SilvBM1 / SilvBM2 take
  co_marker<shape><side>.bin by the corner after the board on the AI line (50 points ~200 m: total turn < 45 deg easy,
  < 120 plain / turn, more hook; two direction changes of >= 20 deg a jog, three a wobble); nearest available model
  otherwise. Silverstone 00: 3 right, 1 left, 2 easy right, 1 easy left, 1 jog left (were not drawn). Not checked
  against the game's pictures (small, off the grid view); FM3_CORNER_SIGNS=0 = none.
- **The cockpit's sun, per track (narrowed):** the cabin shader 09716012 (ReGPU's HLSL) takes the sun as c179 (the
  track's SHDir) x c209 (CockpitDirectionalScalar, 1.5 on CrownJewel and RoadAtlanta alike) x a wrapped n.l x min(its
  shadow map, the track lightmap's gate saturate((lm - c207.x) / (c207.y - c207.x)), TrackLightMapParams): what ours
  already uses. Its form tried as `FM3_COCKPIT_PRT=5` (half-Lambert squared): worse in-car on all three (RoadAtlanta
  21.8 vs 17.6 for mode 3, Sebring 18.7 vs 16.9, the GP 18.3 vs 18.1); kept opt-in. With mode 3 the sunlit parts
  match: dash top 94 vs the game's 92 (RoadAtlanta), 150 vs 152 (Sebring); roof / pillars 68 / 67, 56 / 56. The gap
  left is the **lower cabin** (61 vs 72, 47 vs 65): the silver trim panel around the vents and gauges is ~200 in the
  game, ~110 in ours (a reflective material: the in-car capture's cube-map draws are ps b117fbaf (121), f7841c0a (90),
  e41e183a (54) ...; which one draws the trim is the next step), not the sun.
  A test gain on materials named *metal* (cockpit_metal_interior_lod0, 7 meshes of the RSX) changed nothing (the
  name does not reach _cockpit_material's BaseMaterial3D, or the trim is another material): removed. One more boot
  each, mode 3: Sebring 17.3 / 16.8 / 16.4 (trim band 35 vs the game's 76), RoadAtlanta 21.3 (52 vs 81). Next: an ID
  render of the in-car view (which mesh is the trim), then that draw's shader in a capture.
- **The sun glow: blocked at the grids.** Every grid where the sun can be in a level view (Sedona / Camino Viejo /
  Sidewinder, 16.5 deg up) has it behind a stand or rock from the grid; the others have it 25-52 deg up, above the
  views. An open-sky frame needs a lap with the camera turned toward the sun (the live stream's car heading -> the
  FM3_LOOK_STICK angle, then a capture): a tool of its own, not built.
- **The cockpit, part by part (FM3_COCKPIT_ID=1, new: each cockpit surface a flat id colour, logged as
  "cockpit id r g b: <mesh> surface <s> <material> <texture>"; the in-car view is fixed to the car, so its pixels line
  up with any boot's in-car picture):** Sebring's RSX, game / ours: cockpit_plastic (14% of the frame, the dash's
  silver trim and surrounds) **49 / 23**, cockpit_leather 58 / 36, rubber_trim 25 / 14, grille 14 / 4; the bump-mapped
  plastic 74 / 80, arms and gloves 183 / 182, 241 / 242 (match). RoadAtlanta: plastic 54 / 46, leather 80 / 47. So the
  gap is per material, not the sun. Tried: `FM3_COCKPIT_PLAIN_NOPRT=1` (the plain surfaces lit by the hemisphere, not
  the vertex transfer): Sebring 18.0 -> 16.4 (plastic 23 -> 44), RoadAtlanta 17.4 -> 18.1 (the plastic's mean closer,
  46 -> 49 of 54, its pixels worse: the transfer's occlusion pattern is right, its level per track is not); leather
  unchanged (it has no transfer data). The transfer's sun lobe sign checked (`FM3_PRT_SUN_LIN`): the current -2.04 is
  best (Sebring 18.1 vs +2.04 24.6, 0 21.0; RoadAtlanta 21.3 / 25.9 / 23.4). Both switches opt-in. Open: why
  Sebring's transfer-lit plastic is half the game's with its grid slot sunlit (gate 1.00) and RoadAtlanta's 0.85;
  the leather's (and rubber's) level.
- **The cockpit's sun without Godot's shadow map (now the default):** mode 3's sun was min(Godot's ATTENUATION, the
  track gate); in Godot's shadow map the track's buildings shade our cabin where the game's (its own shadow map holds
  the car; the world's shade comes from the track lightmap's gate) is sunlit. The gate alone, one boot each, in-car:
  **Sebring 15.0 / 14.7 / 14.6 vs 17.7 / 17.3 / 17.0, RoadAtlanta 15.7 / 15.1 / 14.9 vs 17.8 / 17.2 / 16.8, CrownJewel
  17.8 / 18.1 / 18.2 vs 19.4 / 19.6 / 19.6.** `FM3_COCKPIT_NO_ATT=0` = as before. (Also fixed on the way: the tour's
  screen classifier read environment select as "other" when the cursor box's green was 212 (> 210): FM3 1ffee09.)
- **The sun glow, from the game (sunlap.ps1 + sunlap.py, new):** an AI-driven Autopark (Sedona) race with the camera
  turned toward the sun from the live stream (the camera packets `FM3C` v1; the view looks along +fwd of the stream's
  view matrix; FM3_LOOK_STICK fed back), a capture whenever the sun is within 6 deg of the view's bearing and inside its
  height. Every grid-like moment gave 0 samples passed; in open sky **48 of 2468 (1.9%)**: the glow's draw then had its
  matrix zero and **c1 = (0.05, 0.0209)**: c1.y = the query's visible fraction, c1.x = a 5% threshold below which the
  game draws no glow. A later frame passed 179 of 2361 (7.6%), but that capture missed the glow's draw (1540 draws,
  a partial frame); there the sun sat at the picture's top edge in a sky saturated white, where a glow adds nothing
  visible. fm3_sunflare.gdshader now draws nothing below 5% visible (`vis_min`), as the game. The glow's own size and
  strength stay unmeasured (it only shows against a saturated sky). Also fixed: tour_state's cursor-box test (the box
  pulses: green 212-246; FM3 6f04853), which stuck boots at environment select.
- **RoadAtlanta's brake markers (partly):** in the game a white board with blue numerals ("300" stacked), post under
  the board's centre; ours a black board. Their UVs are not half floats (NaN: `7fd1 71f2`): read now as unsigned
  16-bit normalised (fm3_collobj.load_uv falls back to it when the f16 are not finite) - the NaN gone, but the board
  still samples the texture's dark band: the decoded 128 x 128 texture (two rows of numerals "2 3 1 2" / "0 0 0 0",
  black bands, a few junk blocks in a corner) does not fit the game's vertical "3 0 0" at 128 / 64 / 32 / 256 widths:
  its layout (or the data offset) is still wrong. The 'a' models are a different board style (offset toward local +x
  and lower), not "the other side": 8 of RoadAtlanta's 11 markers have local +x toward the track (where the lean
  rule would take 'a'); the game picture's marker is the plain, centred one. Open.
  **Fixed (later):** the marker texture's data sits at the second 4 KB boundary after the index buffer (0x2000), not
  the first: decoded there it is a 3 x 3 grid of numerals ("1 2 3" over two rows of "0 0 0": the columns read 100 /
  200 / 300 top to bottom, co_brakemarker0N's column N). fm3_collobj.load_texture now takes, of the first four 4 KB
  candidates, the decode with the fewest black texels (markers 0x2000 with 10% black vs 49%; cones, Laguna Seca's and
  Silverstone's markers keep 0x1000). And the props are drawn unlit (world_view.gd: `prop_` meshes with a texture,
  `FM3_PROP_UNLIT=0` lit as before): lit by Godot's sun without a lightmap the board facing away from the sun was ~30,
  the game's ~200. Live RoadAtlanta (one boot): the "300" board white with blue numerals as the game's (was black);
  whole frame 16.5 / 15.4 / 13.5 vs 16.4 / 15.3 / 13.5 lit (a few pixels).
- **Road decals' light from the surface under them:** their one-texel lightmap (a .pvs atlas piece, flags 9) is black
  in both candidate file atlases (Mugello's 60D: 51A and 62B both 0 at (495, 111)): the game fills that atlas column
  at load (one read: ~0.9). The exporter now lights such decals from the shade map under each vertex
  (fm3_shademap.sample: the top layer's lightmap value, the lower one below a bridge; COLOR_0, fm3_blend use_dlight:
  mix(ambient, sun, that) instead of the full light), `FM3_DECAL_SHADE=0` = full light. Mugello rebuilt (76 decal
  parts); live one boot: 15.0 / 14.9 / 14.2 vs 15.0 / 15.0 / 14.2 (its grid lines are in the sun: the same light;
  the change is for decals in shade). Other scenes take it at their next build.
- **Every scene rebuilt (build_all6, 17:22-17:52 by its clock, 21 tracks, no errors)** with the day's exporter changes
  (decal light from the shade map, marker textures at their real offset, Silverstone's corner boards); AmalfiGP again
  after: **shldr_blnd_spec_norm_5** (Amalfi / AmalfiGP's shoulders, 59 meshes, the largest no-recipe shader there) is the
  terrain's blend3 pixel shader without P[2] (SHLDR_BLND_SPEC_NORM_5.fxobj disassembled with fm3_trackshader.py:
  lerp(lerp(A, B, v.g), C, v.b) x v.r x c0 x the lightmap light; the fetch swizzle 5c8 = (x, y, -, z)): fm3_families
  BLEND3 takes both (blend3 meshes 119 on AmalfiGP). Live, one boot each: **AmalfiGP 18.1 / 18.4 / 17.7** (12-02 18.6 /
  19.6), **Fujimi 16.8 / 15.3 / 14.4**. Fujimi's road (road_blnd_diff_spec_unlit_3, the generic road recipe) against
  the game away from the HUD: right lane 1.00-1.01, near left 0.94-0.96: close enough, its full decode (162 words:
  bump, specular, shadow map) not needed for now. (The game pictures of these boots show the HUD's tach at the lower
  right: regions there are not comparable.)

## 2026-12-04 night: layouts as overlays

- **What the files say:** every Ribbon_NN of a track has the same model table and texture table (NewYork, LeMans,
  CrownJewel checked: 0 texture entries differ; the models' texture lists identical; only their shader-index lists
  differ, unused by the exporter) and its own instance list: LeMans 00 7,520 instances, 01 16,507 (4,140 shared);
  CrownJewel 00 and 06 share 472; NewYork 00 / 01 share 1,823, 144 of them with another lightmap (the 01 bake).
- **Built:** `fm3_track_export.py` takes the union: an instance = model, position, rotation, lightmap entry, palette
  column; each with the mask of the layouts that place it; groups split by mask (material extras `fm3_layouts`, none =
  all). Per layout too: CollObjs props, the crowd cards (layouts with byte-identical files share), the shade map
  (`<scene>_L<NN>_shade.json`), the 3D crowd (`tools/crowd3d_layouts.ps1` -> `<scene>_L<NN>_crowd.json`).
  `<scene>_layouts.json` = {default, layouts}; --pvs's layout is the default (CrownJewel 04). FM3_LAYOUTS=0: one layout.
  Viewer: `--layout N` / FM3_LAYOUT; live, the stream's ribbon switches it in place (meshes, shade map, 3D crowd);
  a scene that holds the ribbon wins over `<track>_NN.gltf`.
- **Checked offline** (NewYork, road at the grid, 1280 x 720): union as 01 vs the old newyork_01 scene **0.1**, as 00
  vs the old newyork scene 0.3; the two old scenes differ 0.9 there. **Live** (NewYork, index 11): the viewer started
  on 00 and switched to 01 itself ("the game races layout 01"); 19.8 / 20.5 / 22.0 (another boot than the stopgap's
  19.7 / 21.1 / 20.7: boots do not compare). The stopgaps newyork_01 / lemans_01 deleted.
- **Sizes** (build_all7): CrownJewel 387 -> 663 MB (10 layouts, 4,862 meshes), LeMans 490 -> 736, Catalunya 410 ->
  421, NewYork 245 -> 266; single-layout tracks unchanged.
- **Cost, measured** (CrownJewel grid, layout 04, live_smooth 30 s through perf_ab, FM3_FOLLOW_TRACK=0; against the
  same track built for 04 alone, FM3_LAYOUTS=0): fps 92 / 90 (union) vs 88 / 89 (one layout), two boots each; one boot
  each with FM3_FPS_LOG=1, three 5-s samples: main-view draw calls 1,402-1,930 vs 1,797-1,966, primitives 3.7-6.6 M
  vs 7.0-10.9 M. **No cost; fewer triangles:** the one-layout export placed every model its .pvs does not instance
  once at the origin as world geometry (models of the other layouts, drawn in model space: 1,988 meshes); the union
  places them where their layouts do and hides them otherwise (1,666 meshes shown of 4,862).

## 2026-12-04 late night: the sun glow's size fixed; RoadAtlanta's cabin leather still open

- **The glow, measured against the game:** `sunlap.ps1` now saves the stream's camera at each capture
  (`sunlap-<k>.cam.json`, game space, look along +fwd) and takes two more captures of the frozen moment once the sun
  passes the 5% gate. Autopark, 7.4% of the sun visible (176 of 2379): the game drew its glow (ps 6d57c2b9; c0.x 1,
  c2.z = pc120.z 1: no extra gain in the shader). Ours rendered from that camera (`--look-from/--look-at`, new
  `FM3_FOV` for the offline camera's field of view): the sky is saturated around the sun in both; on the buildings
  below it (non-sky pixels) the glow added, by distance from the sun at 2560 x 1440: **game 22 / 17 / 12 / 2**
  (200-300 / 300-450 / 450-650 / 650-900 px), ours 1.3 / 0.6 / 0 / 0. Fitted: quad 2 / 2807 per unit (twice the sun
  distance's scale), gain 2.5 -> **18 / 23 / 7 / 0.5** (1.75x / gain 3: 16 / 19 / 4 / 0.2; 2x / 2.7: 20 / 26 / 8 / 0.6;
  the game's halo falls off flatter than the rays texture: its three 64 x 64 lens-flare sprites, ps d44a5b5a, draws
  #1626-1628, are not drawn by us). And the glow is a gate, not a factor: the game drew it at full strength at 7.4%
  visible; ours no longer scales by the visible share (`FM3_SUNFLARE_FRAC=1` as before). The glow's vertex matrix in the
  trace (vc3-6) is not usable (not marked read: stale values).
- **The cabin (RoadAtlanta's leather), tried, none kept:** (1) the parts without transfer data given the sun
  (`FM3_NOPRT_SUN=1`): pictures identical, no visible part takes that path (the leather is the bump-mapped
  `cockpit_bump_leather`, transfer-lit). (2) The cabin shader's sun factor is min(shadow, max(track gate,
  MinShadowValue)) (ReGPU's HLSL of ps 09716012: light = max(vertex light + sun x that, floor) x texture + specular;
  MinShadowValue 0.25 = Media/Cars/ShaderSettings/Normal.xml, the in-car capture's pc180): `FM3_COCKPIT_MINSHADOW=0.25`
  helps the bump parts in shade but over-lights the plain plastic (14% of the frame: game 15, ours 16 -> 25), in-car
  RoadAtlanta 15.1 -> 16.5. (3) With it the cabin's own shadow (`FM3_CABIN_SUN=1`: a second sun lighting the cockpit
  layer only, its shadow cast by the cockpit model, glass excluded): worse, RoadAtlanta 16.1 -> 18.6 / 20.8, Sebring
  14.1 -> 18.6 (the dash in shadow where the game's is sunlit). All opt-in. The per-part picture (new
  `tools/research/cockpit_parts.py` with `FM3_COCKPIT_ID=1;FM3_NO_EXPOSURE=1`, now unique ID colours) varies per grid
  slot: RoadAtlanta's leather 0.6-0.76 of the game's in three boots, Sebring's sunlit leather 1.7x the game's.
  Open: the game's cabin vertex light (vertex shader fa88eae1, its constants need `capconsts.ps1 -Vc`; new `-Rb 2`
  takes the in-car view).
- **The cabin, continued (after midnight):** the cabin vertex shader (vs fa88eae1, ReGPU HLSL; in-car capture
  `capconsts.ps1 -Index 16 -Rb 2 -Vc`) takes the sky light as vc131-133 = (1.0635, -0.6138, 0.0144, 0.0002) per
  channel and the sun's transfer as vc130 = (1.18, 2.05): **exactly our vertex light** (0.5 x 5.3174 x 0.4, -1.535 x
  0.4; the sun's 1.18 / 2.04). The cabin's other pixel shaders: 28bc0a23, 417907f8, c57d2035 (the bump parts; HLSL in
  the recomp's out/run/out/hlsl). So the gap is in the pixel side's sun and shadow: (a) `FM3_BUMP_MINSHADOW=1` (the 0.25
  floor on the bump parts only; the plain 09716012 parts match without it): per part closer, the frame not (RoadAtlanta
  16.1 -> 16.3); opt-in. (b) The cabin sun (`FM3_CABIN_SUN=1`) had a second fault: the exposure meter's view (the side
  views' SUN_AUX_LAYER) saw no cabin light, metered a dark cabin and brightened the whole picture; it now has an aux
  copy (with its shadow off it matches the old picture exactly, Sebring 14.0). With its shadow: Sebring 14.0 -> 16.5,
  per part (game / old / cabin sun): plastic 50 / 53 / 25, bump leather 41.5 / 71 / 12, bump plastic3 59 / 58 / 37.
  So the car's own shadow is the leather's missing term in the sun (the game's 41.5 lies between our sunlit 71 and
  shadowed 12), but our cockpit model shades the dash plastic that the game's shadow leaves sunlit: the game's shadow
  map holds less of the cabin than our cockpit model (which parts: open). Bias (0.3 / 4), body-only casters
  (`FM3_CABIN_SUN_CASTERS=2`), two cascades (`FM3_CABIN_SUN_SPLITS=2`): no better. All opt-in; the default cabin is as
  before. Next: which cockpit meshes cast in the game's shadow map (its shadow pass draws, in the capture).
- **The game's shadow pass, traced (2026-12-05 ~00:40):** in the in-car capture the depth-only draws are a 256 x 256
  target (scissor 0,0-256,256, pitch 320; 365 draws: vs 14fdb120 / fbfa00af / fab225d2 / 268c90e5 / 6738027f, ps
  80cd4a0d / 8be0d463), and none has a cockpit draw's index count (12510, 5949, 1695, ... of vs fa88eae1): **the game's
  car shadow map holds the cars' exterior bodies only, no cockpit meshes.** Ours now does the same with
  `FM3_CABIN_SUN=1` (the player's shadow-only body on PLAYER_SHADOW_LAYER, the cabin sun's only casters; the
  cockpit casts nothing): still worse (Sebring 14.2 -> 16.7, RoadAtlanta 16.2 -> 17.4), and per part exactly as with
  cockpit casters or body casters via the caster mask (dash plastic 24 vs the game's 50, leather 12 vs 41): **three
  caster sets, one result**: the cabin's darkening under this light does not come from its casters' geometry. Open:
  what shades the cabin under a shadowed cockpit-only directional light in Godot (an empty-caster test, the shadow's
  fade / range); until then the cabin keeps the gate-only sun (default).

## 2026-12-05 (00:22-): picture gaps

- **The cabin, settled part:** in the in-car capture the game's car shadow map (256 x 256, the projection vc20-22:
  ~18 x 12 m) holds the nearby AI cars; the player's car (the cockpit draws' world matrix) projects to (1.83, 0.68),
  **outside it**: in-car the game shades the cabin by the track lightmap's gate only, as our default. The leather's
  gap (Sebring sunlit: game 41, ours 71) lies in the bump shader's sun term (ps c57d2035: sun colour x scalar x the
  vertex sun transfer x min(shadow, max(gate, floor)) with a per-pixel bumped n.l and a specular lobe): open.
- **Level of detail (new, default):** the .pvs instance flags' bits 12-13 are the LOD level; levels 1 / 2 standing
  where a level-0 instance does are that object's farther models (NewYork 444 of 480, CrownJewel 269 of 410, Sebring
  4,011 of 4,051), and all were drawn at once. fm3_track_export.py leaves them out (FM3_LOD_ALL=1 keeps them): New York
  976 instances, Sebring 8,373 (544 -> 426 MB, 4.76 -> 3.64 M triangles), the grid view 0.7 apart. build_all8 rebuilds
  every track with it.
- **Cut-outs, the game's alpha test:** the captures' draws say `alpha ref 0.0627451` (16 / 255, alpha greater) with
  alpha to mask; ours cuts at 0.5. Live, one boot each, FM3_ALPHA_CUT (new test switch) 0.0627: New York 19.5 -> 19.8,
  Catalunya 10.2 -> 10.3; 0.25: equal. Kept at 0.5.
- **New York's bare maple (right of the start gantry; the game's is a full crown):** its leaf cards are drawn (ID
  render) but show 7-17% of their area. Ruled out: the layout masks (bare in both layouts and in a one-layout build),
  the UV channel (byte 16, raw / untiled, u / v mirrored: none better; raw took the rooftop trees' leaves away), the
  material's uvOS (P = (1, 1, 0, 0): identity), the LOD overlap, the texture's decode (soft leaves, 67% empty). Found:
  **tree_diff_opac_2_2sd's vertex shader multiplies the alpha by 1.2 k (1 + 0.0066 d), k = 3.5151 (|n.v| - cos 65)**
  (edge-on cards fade, facing ones up to ~3x; n = the stored normal, bytes 20-23 DEC3N = the card's face normal):
  now in the cut-out shader for tree_* (non-vclr) materials (exporter extras fm3_treefade, viewer FM3_TREEFADE_VIEW=0
  off): the rooftop trees fill out; the street maple's crown cards still sample mostly empty atlas (crown pixels:
  texture alpha 0.076, factor 0.51). Open: a capture of that tree's draw. Debug views: FM3_SHOW_ALPHA=1 (UV / alpha),
  =2 (the tree factor).
- **Motegi's washed-out slot:** the game's sky white and the pit building blown out by a sun just off frame: bloom /
  exposure, not geometry (no sun meshes there); not doable offline.
- **Lens flares:** the game's three 64 x 64 sprites (ps d44a5b5a) have no loose files in Media (Effects holds particles
  only): their textures need a live read (captex).
- **Later (01:00-01:30):** the bump shader's facing term read off the in-car capture (pc253 = (3, 0.001, **0.65**, 0.5):
  F = (0.65 smoothstep(((n.l + 1) / 2)^2))^2, at most 0.42; the plain 09716012 has the same constants in pc254 /
  pc255). Live, one boot each (in-car): **worse**, Sebring 15.6 -> 16.9, RoadAtlanta 20.5 -> 22.1 (bump plastic 80 ->
  34, the game's 74; leather 70 -> 29, the game's 40); on the plain parts too (FM3_PLAIN_NL=1) 20.3 / 23.0. Opt-in
  (FM3_BUMP_NL=1): it multiplies the game's own vertex sun transfer, which ours is not. The tree fade, New York one
  boot: 19.9 / 20.6 / 22.1 vs 19.9 / 20.7 / 22.1 (neutral; the street maple stays bare in both, also at cut-out bias
  0 / +1). Kept (the game's formula; the rooftop trees fill out offline). The user's `fm3 --wheel-probe` held the game
  00:44-01:13 (left alone). build_all8 (LOD) rebuilt every track; build_all8b redoes AmalfiGP / Autopark / Catalunya
  (built before the tree flag) and the per-layout 3D crowds.
- **After the rebuilds (01:37):** build_all8 + 8b done, no errors (AmalfiGP 270 farther-LOD instances left out,
  Autopark 4,529, Catalunya 5,003, New York 976, Sebring 8,373; tree-fade materials: AmalfiGP 15, Autopark 38,
  Catalunya 66, New York 27); out\world 13.8 GB (was ~16 after the layouts). Live sanity check, Catalunya grid, another
  boot than the evening's: 10.5 / 10.7 / 10.6 (the old scene 10.2 / 10.1 / 10.2 that boot; boots differ by slot).

## 2026-12-05 (11:30-): stage B, one window with Godot's HUD

- **Stage B re-checked with today's scenes** (`tools\live\stageb_exit.ps1 -RaceSeconds 40`, RoadAtlanta): all seven
  steps pass; in the race the game at its 120 cap, **296 draws, GPU 1.2 ms** a frame (372 / 1.6 ms on 11-27); the
  viewer ~240 fps.
- **One window (user request)**: `FM3_GODOT_WINDOW=1` (FM3-ReGPU `src/godot_window.cpp`; `play-godot.cmd` sets it):
  the game's window is made in the background and hidden; keyboard input counts while the game's or a Godot window is
  in front (`GameWindowHasFocus`), pads / wheels as before; the game closes itself (WM_CLOSE: it saves) 3 s after the
  last Godot process is gone. Checked by the round trip (hidden from 1.2 s; "the Godot viewer closed: closing the
  game", closed by itself in 3-4 s). Not testable automatically: the keyboard through the Godot window (test boots
  use the virtual pad): for the user to try. The game's mouse pointer in its menus does not work with the window
  hidden.
- **Godot's HUD in stage B races**: while the race runs (`_race_running`: started, the HUD's race time moved in the
  last 0.5 s, not all laps done) the viewer's HUD and no game overlay; paused, before the start and after the finish
  the game's frame (its menus) as before. `FM3_GAME_HUD=1` = the game's overlay always (the old), `=0` never.
- **The race time**: on the full route the streamed clock (physics +2772) runs on from the race's load (ours
  01:31.4 against the game's 00:08.8). `tools\research\racestart.ps1` (new: two frozen samples, HUD shots, 4 KB dumps
  of the physics object and participant): **physics +2776 = the HUD's race time** (4.2167 / 11.9843 vs 00:04.217 /
  00:11.984; +2772 - HUD = 81.419 both times). FM3E v10 streams it; the viewer uses it (and its stopping for
  `_race_running`). Round trip: game 00:09.005, ours 00:09.014.
- **One window, continued:** the mouse: in FM3_GODOT_WINDOW mode the game reads the pointer in the foreground Godot
  window (FM3-ReGPU `GodotPointerWindow`, input/mouse.cpp: clicks and pointing in the menus, the camera while driving;
  the wheel's d-pad does not reach the game); the viewer hides its arrow while a stage B race runs with its HUD.
  No console windows: play.cmd starts fm3.exe with a hidden console under FM3_GODOT_WINDOW (its log in
  out\run\fm3.log), and play-godot.cmd starts Godot detached (live.cmd `FM3_LIVE_DETACH=1`). Round trip passes through
  that start. For the user to check on the desktop: no console window, the keyboard and mouse through the Godot window.
- **The window across track changes:** the viewer still starts again on another track's scene (in-place switching
  would mean resetting ~60 globals set up in `_init`); the new viewer now opens where the old one was, at its size, or
  maximized / fullscreen as it was (Godot's `--position` / `--maximized` / `--fullscreen` and the viewer's `--size`);
  the game's exit watch never fires on that swap (the new one starts first). Checked: CrownJewel -> RoadAtlanta in a
  one-window round trip, the race drawn by the new viewer (its race time 00:09.022). The window is titled "Forza
  Motorsport 3" when live. Open: switching scenes in place (no new window at all).
- **The user's first one-window race (Ladera):** the wheels were "sideways as if they had an absurd camber" and
  rotated with that tilt. Cause: `_spin_wheels` (stage B's own wheel spin) turned each wheel in world space after its
  streamed pose (steering, camber, suspension), about the car's straight axle: a steered / cambered wheel tumbled.
  Now the spin is applied first, in the wheel's attach-time pose about its axle there, then the pose. Check: a driven
  stage B race (`FM3_AI_PLAYER=1`, stageb_exit.ps1's new mid-race shot `2b-racing`), the post-race replay's cars side
  on: upright wheels. In that race Godot's HUD matched the game's: place 3/8, laps 1/2, race 22.394 vs 22.411, lap
  19.188 vs 19.205, 134 km/h, 3rd. Also: the viewer's log is lost when it restarts on another track (two copies wrote
  Godot's one log file): live.cmd now passes `--log-file out\live\viewer.log`, a restart its own viewer-<time>.log.
  Open: "the HUD did weird things when I backed into a wall" (asked).
- **The user's video (Ladera, 13:24) and the fixes:** (1) the wheels "wobbly", a screenshot with the right-side wheels
  turned ~90 degrees: the first fix took the travel axle back through the car's move, not the wheel's own attach
  frame. Now the axle is the wheel's own attach-time axis most along the travel axle (x, as the library's wheels are
  built), signed to match. (2) The game's overlay all race long (its messages "car ahead", "use rewind", and a blurry
  1280 x 720 HUD over the window): +2776 stayed 0.00 in some races (a driven race: the clock restarted at the start,
  the HUD time never moved), and the v10 branch skipped the clock-restart start. Now either starts the race; the HUD
  time is only used once seen above 0. Check: `running true, mode 0` from the start. (A "car moving" fallback fired in
  the intro, before the green: dropped.) (3) Dust on one wheel of every car on asphalt: that wheel's surface byte
  reads 118 / 119 (the table has 53; the player's 0, 0, 0, 118) and fell back to the loose-surface value. An unknown
  surface now takes its axle partner's: 0 dust emitters on asphalt (8 before). (4) The crowd's animations ran on while
  paused: they run on `fm3_game_time` (a global, project.godot), which the viewer stops while the race clock stands.
  (5) The user's race was ribbon 14 (Ladera reversed): Ribbon_10..19 have no .pvs, so the scene's layout is N - 10
  (their own CollObjs / cameras: open). The viewer log now prints the race state and the player's wheel surfaces every
  5 s. (6) "The steering wheel sticks around" (a wheel floating on the track after a rewind, user video 01:44): after
  a crash the damage probe ("FM3P") reports the exterior model's steering wheel (in its "interior" mesh, drawn at its
  own turning matrix) as loose, so it was hidden and its copy left where the car was. `_loose_on_car`: a loose part
  whose centre lies where it sits on the car in one of the car's last ~3 s of streamed matrices (`_car_hist`) stays
  on the car. Against the newest frame it measured 5-6 m (the report comes later than its frame); against the
  history 0.04 m (Scion tC, Citroen DS3; `FM3_PARTS_LOG=1` prints it; `FM3_PARTS_ONCAR=0` off). Open: the "crunchy"
  rpm gauge (not reproduced).
- **The user's next round (2026-12-05 ~14:30, photo-mode shots on Montserrat):** (1) "The mountain is see-through":
  in photo mode (renderer scenario 0 with the track loaded, stage B "active") the game draws its own world, and keyed
  on the grey its pale rock let the viewer's picture through in shards. A game frame with under 8 % of the undrawn
  grey (16 x 10 grid, `_feed_grey`, in the 5 s race line) is shown whole: photo mode grey 0.03 -> mode 1; pause 0.53,
  race HUD 0.91 -> keyed as before (`FM3_FEED_WORLD=0` keyed always). Checked on Montserrat (`stageb_exit.ps1 -Index
  2 -Gltf <abs>\crownjewel.gltf -Photo`): both photo pictures clean. (2) "The wheels move further than the cars and
  clip through them": `FM3_WHEEL_REL=1` showed the streamed wheels slide along the body by ~2.9 ms x speed (6 cm at
  21 m/s, 9.6 cm at 33 m/s; the wheel matrices are from another moment than the body's). `_pin_wheels`: each wheel
  keeps its attach-time place along and across the car, height / steering / camber as streamed (0.000 along the car
  at 25 m/s after; `FM3_WHEEL_PIN=0` off). The spin pivot (wheel meshes' centre) was already the matrix origin
  (<= 2 mm). (3) The drivers' hands turned with the player's stick on every car, paused and in photo mode too: the
  outside driver's hands copied the cockpit steering wheel's needle; now only the cockpit's hands turn, and another
  car without its own steering stands. (4) Flat grey brake discs: the exporter gave rotors / calipers flat colours;
  their UVs point at the disc drawn in the car's own nodamage texture (CR-X uv 0.83-0.99 / 0.01-0.17, alpha 255; the
  Scion's and NSX's likewise): `fm3_car_library.py` uses it (library rebuilt 2026-12-05 ~15:00).

## 2026-12-05 (15:20-): Godot as a library (LibGodot), first step to one process

The user: "do a library build first, measure performance and load therein and check for issues" (before merging Godot
into fm3.exe). Godot 4.7.2 built from source as a DLL (`..\godot-4.7.2-src`, a shallow clone of 4.7.2-stable beside
the Godot folder; `tools\libhost\build_libgodot.cmd`, ~5 min) and `tools\libhost\libhost.cpp` -> `Godot_libhost.exe`
in the Godot folder (`tools\libhost\build.cmd`): it loads the DLL, `libgodot_create_godot_instance` with its own
command line (the same arguments as Godot's exe), then `GodotInstance.start()` and `iteration()` until it returns
true, called through the GDExtension interface (method hashes from `--dump-extension-api`). This is what fm3.exe would
do. Named Godot* so the one-window mode and the tests find it.

**Issues found on the way (all fixed in the build options):** (1) release builds refuse `--path`
(`disable_path_overrides=no`; a shipped game would pack the project instead). (2) Release builds lack the CPU BC
compressor (etcpak registers it only with TOOLS_ENABLED): every `img.compress(S3TC)` failed (427 errors) and the
textures stayed uncompressed, +900 MB video memory and +1.5 GB RAM. `betsy_export_templates=yes` adds the GPU
compressor, which the editor exe already uses (compress_with_gpu is on by default). (3) Screen reader and D3D12 need
extra SDKs: left out (`accesskit=no d3d12=no`). Left as they are: "Could not load global script cache" (once at start;
the viewer has no class_name scripts it depends on), "Unable to initialize Windows common controls" (the host has no
manifest; only native dialogs), the 7 leaked textures at exit (the official exe prints the same).

**Measured** (`live_smooth.ps1 -Seconds 60 -Gltf <abs>\crownjewel.gltf [-GodotExe <abs>\Godot_libhost.exe]`, the AI
driving on the grid, both within one session; the script now samples the viewer's CPU / memory / video memory / 3D
engine each second, `<Tag>-load.csv`): still picture of CrownJewel DLL vs exe mean |diff| 0.7 (the crowd's
animation time); load time 21 vs 22 s.

| | viewer fps | cores busy (avg / max) | private memory | video memory | 3D engine | frozen frames | step jitter median / p95 |
|---|---|---|---|---|---|---|---|
| exe (official 4.7.2 editor build) | 101 | 1.07 / 1.27 | 5110 MB | 4016 MB | 14 % | 0 | 4.9 / 33.0 % |
| DLL (release template, LibGodot) | 123 | 1.12 / 1.42 | 5137 MB | 4016 MB | 14 % | 0 | 1.5 / 31.2 % |

The DLL is ~20 % faster (the first run, before the compressor fix: 110 vs 103) at the same memory; the gain is the
release build (no editor / debug code), not the library form. Not yet tried: the host inside fm3.exe's process, the
one-window stage B mode (FM3_GODOT_WINDOW) with the host, and a packed project (.pck) instead of `--path`.

## 2026-12-05 (16:00-): Godot inside fm3.exe, triple screens live

The user: "go on" (after the LibGodot measurements); end goal true triple-screen 7680x1440 at 360 Hz.

- **One process works** (FM3 351f8db, frame-ir ea4d0ca): `FM3_GODOT_INPROC=1` (play-godot.cmd sets FM3_LIBGODOT and
  FM3_GODOT_ARGS; `stageb_exit.ps1 -InProc` for tests). FM3's godot_window.cpp loads the DLL on its own thread once the
  game's window is hidden, creates the instance with the viewer's arguments and runs `iteration()` until Godot quits,
  then posts WM_CLOSE to the game. Data still over the loopback stream and the feed file. Checked through the whole
  tour route on Montserrat: menus, pre-race, race, pause, photo mode, quit, track select, environment select.
- **Issues found:** (1) Godot's `--path` makes the project folder the process's working directory: in one process the
  game's relative paths followed (the feed went to frame-ir\godot\frame_feed.bin, the viewer saw no menus): the game
  puts its directory back after Godot's setup and start, and the feed path is absolute. (2) The viewer's restart on
  another track would start fm3.exe again: in one process it stays on its scene (logged; in-place scene switching is
  open). (3) LibGodot 4.7 makes one instance per process (no re-creation).
- **Photo mode, again:** in photo mode the game shows a still of its own world (drawn once) with ~320 draws a frame,
  like the HUD, so ReGPU's new per-frame draw count in the feed header (+40, logged as "game draws") does not tell it
  apart. The earlier grey-share test flipped the pause menu and pre-race screens (vignettes darken the grey) to the
  bare frame. Now: front-end setup (tag scenario 0) after the race started, and under 8 % undrawn grey. Pause and
  pre-race stay keyed (checked over a whole run), photo mode is shown whole.
- **Measured, the same Montserrat race (stageb_exit -RaceSeconds 40, AI driving, 1280x720 unless said), viewer fps
  in the race (median, from the 5 s log lines):** official exe separate 139; DLL separate 177; DLL in fm3.exe 182 and
  151 (two boots). Boot-to-boot spread is ~+-15 %, so one process is neither measurably faster nor slower than two;
  the gain over the official exe is the release build. The game runs the same either way (120 fps stage B cap,
  ~1.7 ms GPU).
- **Triple screens live** (`--triple res://bench/g1/layout_auto.json --size 2560x1440`, 3 x 2560 x 1440 =
  7680 x 1440, in one process): fixed for live use (no save-and-quit at frame 8, the window's own camera off, 4x MSAA
  default, the main camera's far plane instead of the layout's 4 km, which cut the sky dome and far mountains).
  **137-139 fps median** (48-177), 3,938 draw calls, 5.1 M triangles; single 1280x720 in one process 152 fps,
  2,836 draws. The GPU absorbs the 12x pixels; the frame is CPU-bound. Where the ~7.2 ms goes (fps log): the
  reflection cube's two faces 2.0 ms CPU, live_step 1.3, cars 0.95, feed 0.55, packets 0.25, the rest (~2.2) the
  three screens and engine. 360 Hz needs ~2.6x.
- **Profiling:** Godot 4.7.2 builds with Tracy zones (`profiler=tracy profiler_path=<tracy>`: 91 zones in the
  rendering server plus every GDScript call). Tracy 0.14.1 is cloned beside the Godot source; building its capture /
  csv-export tools was not allowed by the session's permission check (third-party code built and possibly fetching
  dependencies): the user decides.
- **Offline benchmark** (new `tools\live\bench_offline.ps1`: world_view --bench 600 on CrownJewel's start view, no
  game; repeats within 0.5 %): single 2560x1440 4x MSAA: official exe 634 fps, DLL **806** (+27 %, the release build);
  triple 7680x1440 4x MSAA: 304 / 306 (the same: **GPU-bound**). Triple with the DLL by MSAA, with / without sun
  shadows: 4x 307 / 324, **2x 364 / 390**, none 461 / 502. So on the GPU side 360 Hz triple needs 2x MSAA (or a
  cheaper AA); the live gap (~138) is the CPU side: scripts, the reflection cube, the game beside it.
- **The reflection cube A/B** (perf_ab, one boot each, CrownJewel grid, AI): base 102 fps, far plane 800 m 103, one
  face a frame (FM3_LIVE_CUBE=128,1) 107, both 109. Small and near the boots' noise; the 800 m far plane would drop the
  sky from the paint's reflection. Defaults unchanged; one face a frame is the candidate, after a picture check.
- **LTO** (`lto=full`, godot_lto.dll beside godot_nolto.dll; libhost picks with FM3_LIBGODOT): offline single 815 -> 823
  and 806 -> 820, triple 460 / 461: ~1 %, not kept (the plain build stays the default, quicker to rebuild).
- **The game's frame not read while a race runs** (header only; b780fc3): feed 0.55 -> 0.13 ms a frame; triple race in
  one process 153 fps median (137 before, boots differ); pause still overlaid.
- **Where the triple race frame goes now** (one process, 153 fps = 6.5 ms; fps log medians): live_step 1.27 (of it the
  cars' update 0.91, of that placing each car part 0.65, effects 0.11, state 0.07, shading / mirrors 0.07), the
  reflection cube's two faces 0.85 CPU, frame setup 0.29, packets 0.21, feed 0.13: ~2.8 ms measured; the other ~3.7
  ms is Godot drawing the three SubViewports (not covered by our timers: a profiler's job, Tracy). Next in script:
  the cars as one node each with their parts under it (RENDERER-OPTIMIZATION 7), not ~1,000 part transforms a frame.
- **Seen, open:** in the triple pause picture a translucent band through the rocks behind the pause table, reaching
  into the right screen (Godot's own picture: out\live\triple_light\3-pause-godot.png; faintly in the race picture of
  triple_inproc2 too).
- **Triple-view artefacts, narrowed down:** (1) the sky dome followed the window's camera, which stood at the start in
  triple mode: fixed (b8b2b4b). (2) What remains: sky-coloured **triangle shards on Montserrat's big mountain** (and a
  blurred quad in the right screen when paused there). Not the near plane: 0.3 m (frustum scaled) shows the same
  (out\live\triple_near2). Whole triangles, so likely missing / wrongly culled triangles in the far mountain model
  (the track export), visible from these angles; probably also behind the user's first "see-through mountain" photo
  shot. Next: fly to it offline (fly-track / --look-from) and check that model's faces and culling.
- **Mountain shards, offline repro (out\live\shards):** the same spot rendered offline (`--look-from 85.20,-77.44,1048.30
  --look-at 180.06,-83.64,1017.26`, the camera ends up under the road but sees the mountain): single view clean,
  `--triple` shows the shards. Not the projection (a plain perspective camera of the same frustum: identical), not the
  LOD threshold (root uses 0.0 too), not the near plane. The patches are **translucent** (the mountain shows through
  them). Then with the sky dome moved away (FM3_SKY_DY=-60000) the patches show the plain background instead: they
  are **holes in the mountain** (partly transparent pixels of it), not a layer drawn over it, and only in the triple
  SubViewports, never in the window's own view of the same spot. Next: compare the window's and the SubViewports'
  settings that touch alpha (alpha-to-coverage / scissor with MSAA, use_hdr_2d, the mountain's blend mask in alpha)
  and render the triple with one SubViewport set like the window. Ruled out so far: the projection, the near plane,
  the LOD threshold, the sky dome, the fog (FM3_NO_FOG=1: identical patches). Not alpha either: the saved triple
  picture's alpha is 255 over the whole mountain (52,000 pixels sampled), so those pixels are the background colour:
  **pieces of the mountain are not drawn in the SubViewports** (culled or depth-failed), polygon-shaped like its
  chunks. Visibility ranges are off (FM3_VIS_K unset). **In --id mode (flat colour per mesh) the same triple view
  shows the mountain whole**: the geometry is drawn; the holes come from its material. Correction (checked after): the plain blend shader is
  opaque; only the decal modes (opac2, rdline2, rdline3, road1o) use fm3_blend_alpha.gdshader (`#define FM3_ALPHA`,
  `ALPHA = alpha_v` from a layer texture's alpha, depth_draw_never). So the lead is **decal polygons lying on the
  mountain** that show the background instead of the rock under them, only in the SubViewports (the window's view of the same spot is whole). Next: what
  differs for blended materials between the window and a SubViewport (draw order of the base layer under the blend
  layer; the window's use_hdr_2d; transparent sorting with the SubViewport cameras), e.g. force the blend layer opaque
  where alpha_v is 1 and compare. **Tested: not the decals** (the four decal modes drawn with the opaque shader,
  temporary FM3_DECAL_OPAQUE_TEST: byte-identical picture, so no decal is in that view). Still open: an opaque
  material that shows the background in polygons only in the SubViewports (the dome and fog tests change the patch
  colour, so the patches show whatever is behind). Next idea: one SubViewport created with the window's settings
  copied (scaling, filtering, HDR, debanding) to find the setting; or Godot's opaque sorting / depth with three
  cameras sharing one world.
- **Tracy profile of the triple race** (the user approved building Tracy's tools; `godot_tracy.dll` = the DLL with
  `profiler=tracy profiler_path=..\tracy-0.14.1`, plus a local patch in godot-4.7.2-src core/profiling/profiling.h
  that empties the per-GDScript-call zones: with them a 60 s capture held 6 frames of ~9 s each; `stageb_exit.ps1
  -TracyCapture <tracy-capture.exe>` with `FM3_LIBGODOT=<godot_tracy.dll>`; export `tracy-csvexport [-e] race.tracy`):
  9,705 frames in 60 s (162 fps, 6.19 ms a frame), out\live\tracy_triple2. Per frame: **our GDScript 2.29 ms (37 %)**;
  RenderingServer::draw 3.89 ms = **culling / draw lists for 11.3 viewport renders 1.63 (26 %)** (3 screens, 2 cube
  faces, mirrors, exposure view, ...; ~0.14 ms each) + **the render graph's command recording and submission 1.81
  (29 %)** (_execute_frame 1.05, draw_graph.end 0.76) + scene update 0.34. For 360 Hz (2.78 ms): the script to C++ /
  fewer per-frame calls, fewer viewport renders a frame, and the command recording (one thread today).
- **Script cost, the user's request ("cutting script cost, as well as anything visually lossless"), measured with
  Tracy on the same triple race:** first 2.29 ms script / 161 fps; now **2.17 ms / 164 fps** (-5 %, near the runs'
  noise). Kept (lossless): every environment read cached (`_ev()`, static; ~340 reads, many per frame and per part;
  the offline picture identical, 0.0), the HUD map's outline transformed only when it changes (fm3_hud.gd; ~460
  lambda calls a frame), the wheel parts' per-frame name check dropped. **Tried and removed:** moving each library
  car's scene root (and then wheel nodes + top_level cockpit parts) instead of placing parts one by one: pictures
  identical (frozen grid, chase and in-car: 0.0), but placement got slower (0.69 -> 0.82 -> 1.31 ms): moving a root
  makes Godot update every node under it, hidden ones included, which the old loop skips. The "11.3 viewport renders a
  frame" is Godot's zone per active viewport, entered before it checks whether that viewport draws this frame (the
  cube's other faces, mirrors, exposure view): not wasted renders. (`FM3_VP_LOG=1` lists the SubViewports not
  disabled; note Godot never resets a SubViewport's UPDATE_ONCE property after drawing, so it shows mode 1.)
  Conclusion: GDScript-level tweaks are exhausted at ~5 %; the real cut is moving the per-frame work (parts, packets,
  sampling) into compiled code (a GDExtension / the LibGodot host).
- **FM3Live, the viewer's hot paths in C++** (the user: "try that"; "bigger engine reworks are fine"): an engine
  module in our Godot build (`engine/modules/fm3live`, `custom_modules` in tools\libhost\build_libgodot.cmd; ~10-30 s
  incremental). world_view.gd uses it when ClassDB has it (`FM3_NATIVE=0` or the official exe: the GDScript paths).
  (1) **Part placement** (`set_parts` once / when parts change, `place()` a frame; gauges with needles stay in
  GDScript): frozen grid GDScript vs C++ pictures identical in chase and in-car (0.0); triple race `cars_parts`
  0.65 -> **0.13 ms**, live_step 1.27 -> 0.85, 153 -> 162 fps. (2) **Stream sampling** (`sample()`, _sample step for
  step with the engine's math; `_sample_gd` the GDScript): `FM3_NATIVE_CHECK=1` runs both every frame: 109,443 live
  samples, largest difference **0**.
- **Tracy with FM3Live** (godot_tracy.dll rebuilt with the module; out\live\tracy_triple6), the same triple race:
  script (process self) **2.29 -> 1.68 ms a frame** (-27 %); viewports 1.63 -> 1.72 and the render graph 1.81 -> 2.11
  (these follow what the race shows: each boot's race differs); 161 -> 166 fps. Left in GDScript: packet decoding
  (0.21 ms; a dozen packet types updating viewer state: a larger port), effects / state / shading (~0.25), the HUD.
  The engine side is now the larger share: culling and draw lists for the views (~1.7) and the render graph's command
  recording (~2.0), single-threaded.
- **Both engine levers tried (2026-12-05 evening; TRACK-MERGE.md):** (1) **Parallel draw-list recording**, a local
  Godot patch (rendering_device_graph.cpp `_run_draw_list_parallel`, secondary command buffers on worker threads,
  `FM3_RD_THREADS=<n>`, default off; `FM3_RD_STATS=1`): pictures identical, offline single +3 %, live triple no
  measurable change though two thirds of the draws were recorded in parallel: the cost is Godot's graph bookkeeping,
  not the Vulkan recording. (2) **Track merge step 1** (`FM3_MERGE_BAKED=1`, default off): CrownJewel's baked meshes
  725 -> 312 in texture arrays; offline single +9 %, triple -4 % (GPU), live triple 166 -> 146 fps across two boots.
  Neither is on by default; the merge needs its GPU cost understood before step 2.
- **Late evening (2026-12-05 ~22:00-23:30; the user: "build the hybrid, research further optimization and test all of
  it"; TRACK-MERGE.md has the tables).** Same-boot A/B switches now exist because two boots differ by up to 15 %:
  `FM3_OCC_TOGGLE=1`, `FM3_MERGE_TOGGLE=1`, `FM3_WHEEL_SHADOW_AB=1` (each flips its variant every 5 s with the fps log;
  parse by mode). Results in the live triple race (CrownJewel, AI driving), all **off by default**:
  - occlusion culling (`FM3_OCCLUDERS=1`, the track's large opaque meshes as occluders): offline road view +6-8 %,
    live **off 151.5 / on 133-138 fps** (the occluder raster per view per frame costs more than the 13 % draws saved);
  - the full track merge (`FM3_MERGE_BAKED=1`): draws -20 to -28 % both boots, fps +7 % in a slow boot (142), -2 % in a
    fast one (175); the hybrid (`=2`, cube only) with occlusion 139;
  - wheel / brake shadows trimmed to tyre + rims (`FM3_WHEEL_SHADOW=lite`): screen shadow draws 400 -> 266, fps 166 ->
    167, picture 0.008.
  So with the PC otherwise idle, draw count no longer bounds the live triple frame. The fps log now counts the triple
  screens and the cube's real draws a frame (2 of 6 faces: ~1,150); `FM3_DRAW_CENSUS=1` lists each screen's surfaces by
  kind (the track ~1,500 of ~2,300; each car 60-90, 44 of them wheel / brake parts).
- **FM3's PVS decoded** (FM3-FORMATS.md "Visibility cells"): 58 cells per layout, each 10-26 % of the instances; the
  cells are equal lap-fraction sections (cell k at lap fraction ~k/58, z mirrored), so the cell can come from lap
  progress. Not used yet: the viewer's meshes are material groups spanning the lap (a node's cell union is nearly
  everything); it would need the exporter to split groups by cell.
- **Tracy, current build:** the capture with the 20:20 `godot_tracy.dll` showed `process` 2.82 ms (cars_parts 1.24 ms:
  that DLL's FM3Live predates tonight's changes), so the Tracy DLL is being rebuilt with the current module.
- **Tracy with the rebuilt `godot_tracy.dll`** (out\live\tracy_triple8, 167 fps): views' culling / draw lists 1.76 ms,
  process 1.66, render graph 1.24 + 0.90, scene update 0.32: as at 21:00. New timers in the fps log: `process_all` (the
  viewer's whole _process: ~0.9 ms, of it live_step ~0.7) and `hud_draw` (fm3_hud.gd's drawing): **the HUD took 0.63 ms
  a frame**, redrawn every frame though its numbers change with the game's packets. Now split (`FM3_HUD_SPLIT=0` the
  old way): the panels / tach / texts drawn again only when what they show changes, the name tags and the map's cars on
  a child item every frame (behind the panels, as before), the map's outline (two wide lines over the whole AI line) on
  its own item drawn when the map changes: **0.63 -> 0.25 ms** a frame, and with the tach's face (segments, numbers, backing) on its own item drawn when its size or redline changes **0.16 ms**; the race pictures' HUD unchanged by eye (laps
  panel, map).
- **Open: a slow car-parts mode in some boots.** In 4 of 10 boots tonight the fps log's cars_parts was 1.1-1.3 ms a frame
  for the whole race instead of 0.13 (tracy_triple7 / triple9, live_mergetoggle, live_occ_toggle; Tracy process 2.3-2.8
  ms instead of 1.66), so A/Bs across boots and even the slow merge boot are confounded by it. Not the Tracy DLL (it
  happens with both). Sub-timers now split the step (cp_cheer, cp_pin, cp_spin, cp_setparts, cp_place); three boots
  with them were all fast (cp_spin 0.05, cp_place 0.05). Next: more boots until a slow one shows which sub-step.
- **Found: the slow car-parts mode** (2026-12-06 ~00:40). Every slow boot had a car without a library model in the
  race (the DLC Volvo 242 Turbo 83; none of the fast boots did). FM3_LIB_SKIP_NTH=<n> (test) treats the n-th queued car
  so: cp_spin 0.05 -> **1.14 ms**: _wheel_hub found no wheel parts for it, cached nothing, and scanned all ~2,000 car
  parts 16 times a frame. Fixed (_hub_miss: the miss remembered until _parts_gen changes). **Verified live** at 01:12 (a boot with FM3_LIB_SKIP_NTH=3, the BMW 3.0 CSL model-less: cp_spin 0.05, cars_parts 0.13, hud_draw 0.15-0.19 ms). First the
  two verify boots died of low virtual memory (Windows' resource-exhaustion log: another program, GCC.exe, held ~24 GB,
  fm3.exe 15-17 GB; fm3 then failed with 0xc0000409). Live runs stopped for the night because of it.
- **The engine's frame in detail** (2026-12-06 ~01:00; local Tracy zones in godot-4.7.2-src, empty in normal builds:
  renderer_scene_cull.cpp SC _scene_cull / SC light shadow cull / SC _render_scene / SC scene_render->render_scene;
  render_forward_clustered.cpp FC _render_scene / _fill_render_list / _render_list_with_draw_list / _pre_opaque_render /
  shadow begin, end; rendering_device_graph.cpp RDG end / _run_render_commands / _group_barriers / wait secondary;
  scene_tree.cpp ST ... per step of SceneTree::process). Offline triple (CrownJewel start view, 2,665 draws, 438-440
  fps, out\live\tracy_off1-3), self time per frame: draw-list recording 0.51 ms (18 lists), the graph's command
  recording 0.45 (30 calls), culling 0.42 (~50 threaded chunks), submit / present 0.66, waiting for the GPU 0.38, scene
  and forward-renderer setup ~0.39; barriers 0.02, render-list filling 0.06. So per draw ~0.35 us of recording plus
  ~0.17 us of culling, three screens each paying the fixed per-pass costs (4 shadow cascades + opaque + alpha).
  **Measuring lesson:** Tracy's offline "process" of 1.13 ms a frame was one 2,671 ms scene-load frame averaged in
  (steady ~0.14); the live captures start in the race (largest process frame 10.7 ms), so their 1.66 ms is real (the
  script ~0.9 + the HUD 0.63 before tonight's fix).
- **Live triple race with the zones** (out\live\tracy_triple10, 01:20, after the HUD and hub fixes): 8,682 frames in 50 s
  (174 fps, 5.77 ms a frame). Self time a frame: submit / present (_execute_frame) **1.61 ms** (offline 0.66; vsync is
  off in project.godot, so it is the driver's submit and waiting for a swapchain image: the GPU is shared with the
  game), our script 0.94, draw-list recording 0.81 (22 lists), culling 0.78 (82 chunks), the graph's command recording
  0.76 (84 calls), forward / scene setup 0.66 (5.1 scene renders: 3 screens + ~2 cube faces), scene update 0.31,
  transform notifications 0.24. Process 1.66 -> 1.18 ms (the HUD). Next lever candidates: the per-scene-render fixed
  cost (~0.13 ms each; the cube's 2 faces a frame), culling (threaded already), the present wait. **Present mode tested** (FM3_VSYNC_TOGGLE=1, one boot): vsync off 160.5 fps median,
  on 161.5; mailbox is not offered by this driver (Godot falls back to vsync on). So the 1.6 ms is the driver and the
  GPU shared with the game, not a present-mode wait; vsync stays off.
- **2026-12-06 morning (the user: "keep optimizing"):** (1) **The hybrid merge fixed and on by default**
  (TRACK-MERGE.md last section: the cube drew the 724 sources and their merged meshes; now the cube's draws 1,173 ->
  805 a frame, 154 -> 159 fps within one boot, `FM3_HYB_TOGGLE=1`; offline screens identical but for reflection
  specks). (2) The cube's faces a frame follow a refresh rate (`FM3_CUBE_HZ`, default 60, the game's ~60 cubes a
  second): 2 at today's fps, 1 above ~240 fps. (3) **Direct placement** of the plain car parts into the RenderingServer
  (FM3Live `set_direct`; `FM3_PLACE_DIRECT=1`, `FM3_PLACE_TOGGLE=1`): Tracy across two boots, transform flush 0.245 ->
  0.210 ms, process 1.28 -> 1.20 ms: ~1 %, so opt-in only (mirrors and parts with children always go through their
  nodes). (4) The test DLL beside the host (`..\godot.windows.template_release.x86_64.dll`) is the 2026-12-06 build now
  (the 2026-12-05 21:05 one kept as `godot_lib_20261205.dll`). Seen in a race picture, not from these changes (an earlier
  picture has the same): **a guardrail drawn untextured (flat brown)** on Montserrat's right verge late in the lap, and a
  tan beam on the left of another spot: exporter groups without a texture; open.
- **Check with the hybrid on by default** (live_compare -Cameras 2, CrownJewel grid, 2026-12-06 ~11:45): game vs Godot
  grid 13.4 / 13.2 / 13.0, chase 13.8 / 13.4 / 12.9, in-car 10.3 / 9.8 / 9.6 (as before); the in-car mirrors (rear and
  side) show the stands and track as the game's.
- **Godot's separate render thread** (2026-12-06 12:29-13:10, `--render-thread separate` through `FM3_GODOT_PRE` in
  stageb_exit.ps1, six boots alternating, hidden, memory-gated): race fps medians off 161 / 169 / 163, separate 164.5 /
  165 / 162 (both ~164). No gain: the render side (~4.5 ms) is the long pole and the frames still sync; stays off.
- **The triple screens as ONE multiview render** (2026-12-06 14:48-15:40, `FM3_MULTIVIEW=1`, `godot/triple_xr.gd`): an
  XRInterfaceExtension hands Godot's XR path the three screens' cameras as its views; one SubViewport (`use_xr`) renders
  them into a 3-layer texture array (one cull, one draw-list recording), each screen shows its layer (a canvas shader
  sampling the viewport texture as a sampler2DArray). Needs (1) our Godot build with three local engine patches in
  `godot-4.7.2-src` (not in any repo): `MAX_RENDER_VIEWS` 2 -> 4 (renderer_scene_render.h; `MAX_VIEWS 4` in
  scene_forward_clustered_inc.glsl / scene_forward_mobile_inc.glsl, sky.glsl's arrays [4]), an N-view path in
  `CameraData::set_multiview_camera` (combined camera at the views' mean origin along the middle view, its frustum the
  smallest that holds every view's far corners), and `RendererSceneCull::render_camera` calling it for more than two
  views (it set no camera at all for 3: a crash); (2) the project setting `xr/shaders/enabled=true` (the multiview
  shader variants; the tests wrote a temporary `godot/override.cfg`). Pictures: identical to the three viewports
  (offline triple, mean |diff| 0.006 / 255, shadows included). **Speed: slower.** Offline bench (3 rounds of 1,500
  frames each, alternating): 318 vs 357 fps (-11 %), draws 2,201 vs 2,665; live in one boot (`FM3_MV_TOGGLE=1`, every
  5 s, 12 periods each, CrownJewel race): 139 vs 154 fps (-9 %). Why: every draw rasterizes into all three layers, so an
  object seen by one screen costs its vertices three times (6,600 draw-views instead of 2,665), more GPU time than the
  CPU saves. Stays opt-in (off by default); the engine patches are harmless when unused (the normal path is unchanged).
- **The game's visibility cells (PVS)** (2026-12-06 15:40-16:15, `FM3_PVS=1`; FM3-FORMATS.md Visibility cells): each
  layout's `.pvs` lists per cell (a section of the lap) the instances seen from it. (1) fm3_track_export.py writes
  `<scene>_pvsnodes.json` (per glTF node, per layout, the .pvs instances it holds; "always" for world-space files and
  crowds) and `<scene>_pvsboxes.json` (per layout each instance's x / z box from its placed geometry); (2)
  `tools/fm3_pvs_cells.py <scene.gltf> <Media/Tracks/Track> out/world/ailines.json` -> `<scene>_pvs.json`: the file has
  no cell positions, so each point of the layout's AI line gets the cell holding most of the instances whose boxes are
  within 25 m, widened by neighbour cells (+-1..3) until it holds all of them (else that point is off); (3)
  world_view.gd hides, while the camera (the game's, `_set_view`) is within 40 m of the line, the nodes none of whose
  instances that cell range sees: shadows-only when they cast one, else layer mask 0, at the RenderingServer only (the
  nodes' own visible / layers stay for the layouts and the merge). **Two things the first tries got wrong:** the road
  is world-space pieces (instances at the origin), so positions say nothing: the geometry's boxes do; and an object's
  levels of detail are instances at one place while the exporter keeps the nearest only, and a far cell lists the far
  level: without counting the levels together, buildings and rocks across the valley went missing. **Check** (offline,
  `FM3_PVS_SHOTS=<file>`: each camera drawn with the hiding on and off in one run, `FM3_EXPO_INSTANT=1`, 30 frames
  each): layout 04, 32 views (16 points round the lap, forward and back) and layout 02, 22 views: at most 0.047 % of a
  picture's pixels differ by > 16, one-pixel slivers of far kerbs; whole frames 1,705 and 1,026 pixels. (Without fixed
  exposure the pairs differed by up to 40 % of the frame even with nothing hidden: the exposure settling.) **Speed**
  (live, in-process, CrownJewel layout 02 race, triple, one boot, `FM3_PVS_TOGGLE=1` every 5 s, 11-12 periods each):
  fps median 157 -> 183 (+17 %), mean 159.5 -> 171.1 (+7 %), screens' draws 2,010 -> 1,190 (-41 %); the cube's 801 ->
  560 (its unmerged nodes); that with 307 of layout 02's 721 line points off (no range covered what is near: the layout
  passes the same hill twice). **Then (16:40) the lap's order:** the cells as one pass round the lap (each point's cell
  the previous one's or 1..2 further, dynamic programming over how many near instances each cell holds), a point no
  range covers taking its cell +-2: no point off on any CrownJewel layout; 28 views at layout 02's formerly-off points
  (~1,200 nodes hidden each): at most 0.041 % of a picture, dotted road-edge lines (decals' depth ties) and far
  fragments, nothing missing by eye. **Every track (16:45-17:10):** all scenes rebuilt with the sidecars (work\backup-2026-11-29\build_all4.log,
  Sebring skipped as before), `tools\pvs_all.ps1` -> every layout with an AI line has cells, no point off. Checked in
  pictures with the game time held and a third picture (on, off, on again: the noise floor; tree cards and crowds move
  otherwise): Fujimi Kaido 00 (2,859 of 4,092 points by the lap order) 22 views 0 pixels; Amalfi 00 90 pixels beyond
  noise; Suzuka 00 at most 0.041 %; Le Mans 01 lost a far row of trees looking back down a straight (1.47 %): the
  ranges now keep the cells of up to 400 m of lap behind (at most 1/12 of a layout's cells; Le Mans 9, CrownJewel 1-4),
  then 0.059 % at most (tree-card speckle). **Live on the normal scene** (`crownjewel.gltf`, the viewer following the
  race's layout 02, one boot, FM3_PVS_TOGGLE): fps median 164 -> 169.5, mean 162.4 -> 172.5 (+6 %), draws 3,432 ->
  2,442 (-29 %), screens' 2,217 -> 1,636. live_compare -Cameras 2 with it on (default): grid 13.2 / 12.9 / 12.6, chase
  13.8 / 13.3 / 12.9, in-car 10.4 / 9.9 / 9.6 (this morning without: 13.4 / 13.2 / 13.0, 13.8 / 13.4 / 12.9, 10.3 / 9.8
  / 9.6).
- **The game's own frame in a stage B race (2026-12-06 17:20-17:50):** what is left of item 6 of the list ("stage B,
  ReGPU stops drawing what Godot draws"). FM3 now applies a change of `FM3_STAGE_B_FPS` during a race at once
  (stage_b.cpp, FM3-ReGPU 8c0b402), and the viewer's `FM3_SBFPS_TOGGLE=1` flips the game's race cap in this process's
  environment every 5 s (in-process only; `FM3_SBFPS_LOW`, default 30). Live, CrownJewel race, triple, one boot each:
  **cap 30 vs 120: viewer fps median 206.5 vs 160 (+29 %), mean 212.6 vs 161.9**, same draws; cap 60 vs 120: median
  178.5 vs 174 (+3 %), mean 186.4 vs 174.9 (+7 %). The game's perf lines in such a race: 1.8-2.4 ms of GPU a game frame
  (240-560 draws), its draw thread 5-20 % busy: at 120 a second about a quarter of the GPU's time, on a picture nobody
  sees but for menus. What it is (`tools\research\capconsts.ps1 -StageB`, a capture of a stage B pre-race frame,
  CrownJewel): 296 draws: ~120 clear quads over the frame's EDRAM tiles, ~100 post-processing (exposure downsamples
  at 640 / 320 / 160 wide, then a chain of full 2560x1440 passes: bloom, tone map), ~95 the HUD, one final pass, all on
  an empty scene, at the game's 2560x1440 with 4x MSAA and FSR 1 (100 %). Levers: (a) a lower race cap (60: a few %;
  30: +29 %, at the cost of the stream's rate: the viewer interpolates further behind); (b) skip the game's post chain
  (and its clears) while stage B is active and the viewer draws its own HUD: needs the guest function that issues it
  (not in mirror.cpp's scene steps; ReGPU's capture does not record callers); (c) the game's scene scale / MSAA only
  while stage B is active (start-time settings now; the menus and the garage still need them).
  **Then the game at 1x MSAA** (`FM3_MSAA=1` at boot; in the one-window mode the game's frames reach the screen only
  through the feed, at most 1280 wide, so its MSAA shows nowhere): four boots alternating, CrownJewel race, triple:
  4x 175.5 / 181 fps (viewer race median), 1x 185.5 / 184.5 (~+4 %, both 1x boots above both 4x); the game's GPU a
  frame 1.77 -> 1.62 ms. So the game's GPU passes are a small part of what the 30 cap saved; the rest scales with the
  game's frame rate itself. Next lead (not built: it is ReGPU's presenter, and thirdparty\ReGPU carries the
  uncommitted fir tap): the game still presents its own swapchain 120 times a second beside Godot's (Tracy put Godot's
  present at 1.6 ms); skipping that present (and its acquire / blit) while stage B is active in the one-window mode.
- **Sebring** rebuilt with the PVS sidecars too (it was left out of build_all3 / build_all4 as it had been built on
  its own): the same 2,243 meshes / materials / 674 images as before, no material different; its cells written. Per layout (CrownJewel): 1,324..3,398 nodes by instances, a median 540..2,652 hidden. Opt-in for now; the
  scenes need a rebuild with the new exporter for the sidecars (`out\world\crownjewel_pvs.gltf` has them; a scene
  under another name than `<track>.gltf` does not follow the race's layout: FM3_LAYOUT then).
- **Evening (2026-12-06 19:00-21:00): the frame is GPU-bound now.** (1) FM3's race cap in stage B is 60 by default
  (stage_b.cpp, the game's original cap; the user, "makes sense"): live viewer 185-196 fps median (175-181 at 120).
  (2) **The game's logic thread** (the user asked: FM3 ticks at 360 Hz while it draws at 60): the camera hand-off runs
  at 360 a second and its camera changes on every step, but the cars' bodies (car object +0x10, what the stream sends)
  do not move there in a stage B race (0 changes a second; they move ~120 a second in the replay): the matrix comes from
  the frame's car path, not the logic step. `FM3_LIVE_TICK=1` (FM3 live_camera.cpp) sends camera and cars from the
  hand-off: parked (the cars would need their pose from the physics objects; +2544 position known, orientation not;
  the player's physics object was not even known in AI-driven races). (3) **The game's present** skipped in the
  one-window stage B (ReGPU patch regpu-skip-present, `FM3_SKIP_PRESENT=1`): the viewer ran slower, 182 vs 205 fps
  median within one boot (`FM3_PRESENT_TOGGLE`): opt-in only. (4) **Tracy, live triple, cap 60, PVS on** (210 fps with
  Tracy): `_execute_frame` (submit / present) 1.52 ms, script 0.85, culling 0.82, graph recording 0.50, draw lists 0.49.
  **Half-resolution screens** (`FM3_SCALE_TOGGLE`, one boot): 292 vs 196.5 fps: GPU-bound. Offline triple bench
  (`bench_offline.ps1`, 1,000 frames, repeats within 0.5 %): 4x MSAA 251 fps, 2x 290, off 357; 4x without shadows
  261; without the sun glow's depth read 267.5. Godot's own GPU profile (`--gpu-profile`, all three screens): opaque
  1.59 ms, transparent 0.55, resolve 0.45, canvas 0.23, sky 0.18, MSAA resolve after opaque 0.17 (the car glass's
  screen read and the sun glow's depth read), tonemap 0.10, depth copy 0.08; total 3.6 of a 4.0 ms frame. Lossless
  cuts made: **the procedural sky no longer drawn as the background** (only reflections / ambient; background = its
  ground colour, what the hidden layouts' holes showed from above): 251.8 -> 259.3 fps, track-level pictures equal
  (<= 436 px > 16), `FM3_BG_SKY=1` the old; **no depth resolve after the transparent pass** (a local engine patch,
  render_forward_clustered.cpp: only with depth of field, volumetric fog, TAA / upscaling, compositor effects or
  debug views; `FM3_GD_DEPTH_RESOLVE=1` the old): 259.2 -> 269.9 fps, pictures equal (583 px > 16, noise). The
  depth prepass off (`rendering/driver/depth_prepass/enable=false`) changed nothing (251.5 vs 251.6). What is left on
  the GPU is MSAA's fill (opaque pass) and the transparent pass: the big levers there change the picture (2x MSAA
  +15 %, a lower 3D scale with an upscaler): the user's call. **Local Godot patches now** (godot-4.7.2-src, in no
  repo): MAX_RENDER_VIEWS 4 + the N-view camera (multiview), the depth-resolve skip, Tracy zones, parallel draw lists.
- **GPU, 2026-12-06 21:00-22:45 (the user: "MSAA has to be kept"; GPU first):** (1) **32-bit colour buffers**: a local
  engine patch (renderer_scene_render_rd.cpp `_render_buffers_get_preferred_color_format`): the 3D views render into
  R11G11B10 float instead of RGBA16F (`FM3_GD_COLOR_FORMAT=rgba16f` the old; `=rgb10a2` clips above 1: 1.5 % of pixels
  off). Offline triple, 4x MSAA, alternating twice: 334 -> 373 fps (+11.7 %); pictures: mean 0.29 levels, 0.3 % of
  pixels > 2 levels apart (the bright ones: the blue's 5-bit mantissa), the darkest 0.04 %, 282 scattered pixels > 16.
  Live in process, four boots alternating: 32-bit 223 / 253, 16-bit 215.5 / 215 fps median (race pictures normal).
  (live_compare runs the official exe: not a test of this.) (2) **The sun glow hidden while the sun's disc is on no
  screen** (world_view.gd `_flare_cull`, at the RenderingServer; its shader shows nothing then, but its depth read made
  every screen copy its depth each frame): offline 372 -> 398 fps (+7 %), pictures equal (364 px > 16);
  `FM3_FLARE_CULL=0` the old. (3) The car glass's screen read stays (its gamma-space blend is the game's look). (4) The
  game's own frame no longer costs the viewer: cap 30 vs 60 within one boot 182 vs 180.5 fps. (5) The absolute offline
  numbers rose between 20:45 and 22:00 with no build change (269.7 -> 334 for the same 16-bit setting): something else
  used the GPU earlier; compare only within one run.
- **GPU, cont. (22:45-23:15):** (6) **The game's final pass on each screen's picture** (`_expo_per_screen`: the screens'
  containers draw their viewports through the exposure shader reading TEXTURE; before, a window-wide ColorRect read the
  screen, which made Godot copy the 7680 x 1440 window): offline 398 -> 411.7 fps (+3.4 %), window pictures identical
  (0 pixels; `FM3_SAVE_WINDOW=1` saves the window in triple benches); `FM3_EXPO_PER_SCREEN=0` the old. Godot's GPU
  profile now 2.24 ms a triple frame (was 3.6): opaque 1.25, transparent 0.52, canvas 0.20, resolve 0.08, tonemap 0.06.
  The frame queue (`frame_queue_size` 3, 4 swapchain images): no change (397.6-399.6). Bigger merge cells for the cube
  (`FM3_MERGE_CELL` 1024 / 4096): no change offline. **Live now** (half resolution, one boot): 249.5 vs 273 fps (+9 %;
  +49 % before tonight's GPU work): the race is CPU-bound again; the full-resolution race 196.5 -> 249.5 fps median
  between the two same-boot tests (+27 %). The cube at half its refresh (`FM3_CUBEHZ_TOGGLE`): +2 %. **Tracy, live**
  (260 fps with Tracy, 3.85 ms): process (script) 0.92, rendering 2.93 = scene renders 1.12 (culling 0.77 of it), graph
  recording 0.52, submit / present 0.90 (was 1.52).
- **CPU, 23:15-00:10:** Godot's separate render thread again, now that the race is CPU-bound (four boots alternating,
  `FM3_GODOT_PRE=--render-thread separate`): 237.5 / 232 vs single 245.5 / 236 fps: no gain (and the exposure's async
  read fails there: "can only be called from the render thread"). **LTO** (`lto=full`, ..\godot_lto2.dll, picked
  with `FM3_LIBGODOT`, loaded as logged): four boots alternating, 244.5 / 218 vs the normal build 248 / 218: no gain;
  not kept. Next: PLAN-NEXT.md "Start here (2026-12-07)".
- **Wheels as one skinned mesh per car (2026-12-07 00:30-01:30; the user: "do 1 and 2")** (`world_view.gd`
  `_wheel_skin_*`, default on, `FM3_WHEEL_SKIN=0` the separate parts; `FM3_WSKIN_TOGGLE=1` flips every 5 s): each car's
  wheel parts (wheel index >= 0: tyre, rims, blur meshes, discs; the calipers are body parts) baked in their attach-time
  pose into RenderingServer instances with a 4-bone skeleton, one instance per (blur kind, shadow casting, layers), one
  surface per material **by content** (each part had its own copy of its material: by object nothing merged), the bones
  = the spun wheel moves the parts got; visibility, shadow casting, layers, track_shade and the blur fade copied from a
  part each frame; the parts lose their meshes (meta `fm3_wskin_mesh`) and leave the C++ placement. 32-40 wheel parts a
  car -> 5 surfaces. Live (one boot each, three runs): screens' draws ~1,570 -> ~1,455, their shadow draws ~340 -> ~200;
  fps median 229 / 206 / 212 (parts) vs 226 / 222 / 206 (skin), means 223 / 204 / 204 vs 235 / 227 / 209: a few %, noisy
  (the skinning's compute pass costs some GPU). Pictures: the race pictures show the wheels in their arches; the paired
  paused pictures came out empty (see below), so spin and the blur fade are not checked by eye yet.
- **G: ran full (01:10)**: race pictures and the paired pictures were 0-byte files. Today's 178 test folders of
  out\live (18 GB of race pictures; their numbers are in this file) moved to `E:\fm3-test-archive\2026-12-06` (G: 12.7 GB
  free after). Each live race run writes ~200 MB of pictures.
- **One visible race at High priority (the user's request, 2026-12-07 01:25):** the same in-process triple race on the
  user's desktop, the game process (Godot inside it) at High, its window restored and in front (a scratch copy of
  stageb_exit.ps1; the tour boot always starts minimized): race fps median **203** (17 periods; all periods over 100
  fps: 224.5) against the hidden below-normal run of the same build minutes before, 220 (219). Not faster: the visible
  window presents to the real monitor (7680 x 1440 on the user's screen, composited by Windows), and boots differ by up
  to ~15 %. **Found: Windows marks Godot's window ("Frame IR Godot backend", class Engine) as hung** (IsHungAppWindow true,
  the process responding, Godot drawing at ~190 fps): a problem only seen now, as every test ran on the hidden desktop.
  GodotInstance::iteration does call process_events(); suspect Godot 4.7's Windows pump leaving WM_INPUT (raw mouse) in
  the queue for its buffered read, which in this in-process mode trips the hang detection (Windows may then show a
  frozen ghost of the window). Open: to fix before real use.
- **Fixed (01:45): Godot's window "not responding" in process.** Reproduced on the hidden desktop too (a watcher over
  EnumDesktopWindows("fm3bg") + IsHungAppWindow every 3 s: hung on 101 of 101 looks, from the menus on). The window's
  thread is Godot's loop (the busiest thread, ~100 % of a core) and runs Godot's pump every frame, but Godot 4.7's pump
  only peeks message ranges (WM_INPUT, WM_MOUSEMOVE, WM_NCMOUSEMOVE left to their own reads), which Windows does not
  count as the queue being looked at. FM3's host loop (FM3 godot_window.cpp `RunGodotInProc`) now makes one unfiltered
  `PeekMessageW(..., PM_NOREMOVE)` before each Godot iteration (removes nothing): hung on 0 of 100 looks; race 208 fps
  median (220 the boot before: boots differ). `FM3_GODOT_PEEK=0`: without it.
- **2026-12-07 afternoon: where the live frame goes, and the game's unused draws left out** (the user: "optimize
  autonomously until 2 AM"). **The live triple race is GPU-bound**, not CPU-bound as thought: Tracy (with new zones
  around Vulkan's submit / present / acquire in our Godot build) put **1.31 ms of the 4.19 ms frame in
  `vkQueuePresentKHR`** (submit 0.05, acquire 0.04); presenting on a thread of its own (`FM3_GD_PRESENT_THREAD=1`, new,
  engine/godot-patches) moved the wait, not removed it (the worker blocked 3.35 ms a present, the main thread then on
  the frame fence 0.74 + the present 0.52; same boot 206 vs 213 fps): the driver throttles to the GPU. Windows' GPU
  counters during the race: **3D engine 96 % busy: fm3.exe (Godot + the game) 83 %, dwm 13 %** (idle dwm < 0.3 %: it
  is composing our 7680 x 1440 window at every present; offline 17 %; this PC has one 2560 x 1440 monitor at 360 Hz).
  Godot's live GPU profile (`FM3_GODOT_PRE=--gpu-profile`, 66 racing samples): **3.36 ms a triple frame** (opaque
  1.67, transparent 1.03, canvas 0.14, copy screen 0.11, resolve 0.10, shadows 0.10, MSAA resolve 0.09, tonemap 0.09)
  against 2.2 offline. Tried, not kept: D3D12 (the official exe, offline triple: 249 vs Vulkan 279 fps, dwm 7-11 % vs
  17 %); cut-out (alpha-to-coverage edge) materials drawn opaque with hardware alpha to coverage
  (`FM3_GD_A2C_OPAQUE=1`, new in the patch: draws 2661 -> 2133 but 324 -> 318 fps; their ~0.6 ms is shading, not
  sorting: in the transparent pass 0.80 -> 0.21 ms, opaque 1.38 -> 2.01). A per-shader GPU attribution toggle
  (`FM3_GPUATTR_TOGGLE=1` with `--gpu-profile`, hides one shader's meshes every other 5 s) was too noisy in a moving
  race to rank groups.
  **Kept: the game's draws left out while the viewer's race runs** (FM3 `stage_b.cpp` + world_view.gd
  `_game_draws_update`): in a stage B race the game still drew its HUD and post-processing (~1.7 ms of GPU a game
  frame, ~10 % at 60 Hz) although the viewer neither shows nor reads that picture while racing (its own HUD; the
  feed's header only). The viewer sets `FM3_GAME_DRAWS_UNUSED=1` in the process's environment while `_race_running()`
  (0 when paused, before the start, after the finish); FM3 (read 4 times a second) sets ReGPU's `REGPU_NO_RENDER`
  while stage B is active, in the one-window mode, not held for the damage probes. The viewer takes no feed picture
  for 400 ms after the game draws again (its first frames may be undrawn). Measured first by the game's cap (30 vs 60
  within one boot: 224 vs 211 fps), then the skip itself (`FM3_DRAWSKIP_TOGGLE=1`, one boot): **228.5 vs 201 fps
  median (+13.7 %), means 230.9 vs 199.4 (+15.8 %)**; the pause menu still shows over the race. `FM3_DRAWS_SKIP=0`
  (FM3's side): never.
  **PVS hiding out of Godot's culling tree** (world_view.gd `_pvs_tick`: the cells' hidden non-casters by
  `instance_set_visible(false)` instead of a layer mask of 0, which left them in every view's culling; `FM3_PVS_VIS=0`
  the old; `FM3_PVSVIS_TOGGLE=1` same boot): 246 vs 228 fps median, means 234.9 vs 232.9, draws a frame 2361 -> 2059:
  kept. The installed LibGodot DLL is now the build with this patch (both new switches off by default; the previous
  one kept as `godot_lib_20261206.dll`).
- **2026-12-07 evening: the AI cars' bodies merged, the wheel skins opt-in.** With the game's draws skipped the frame is
  about balanced (Tracy: ~3.1 ms of CPU work, present 1.1; Godot's GPU profile 3.1 ms; the 3D engine still 94 % busy:
  fm3 79 %, dwm 15 %). Hiding every AI car within one boot (`FM3_CARHIDE_TOGGLE=1`, diagnostic): +5 % median / +11 %
  mean fps but no GPU time saved in Godot's profile: their cost is CPU (~70 draws and ~80 moving instances a car).
  (1) **The wheel skins are opt-in now** (`FM3_WHEEL_SKIN=1`): GPU-bound, their compute skinning (~100k wheel vertices
  a car every frame) cost more than the ~440 draws they saved (same boot 223.5 vs 229 fps median, the parts faster).
  The four wheels are not shared copies (left / right mirrored meshes, front / rear brakes differ): no MultiMesh.
  (2) **Each AI car's body merged** (world_view.gd `_body_merge_*`, `FM3_BODY_MERGE=0` off, `FM3_BMERGE_TOGGLE=1` same
  boot with paired paused pictures, `FM3_BMERGE_LOG=1` why parts stay parts): its rigid opaque body parts baked in their
  place on the car into one RenderingServer instance per (shadow casting, layers), one surface per material by content,
  moved with the car each frame; ~33 parts -> 18 surfaces in 2 instances (40-60 ms a car, one car a frame). Left as
  parts: the player's car, wheels, gauges, cockpit parts, lamps whose glow changes (`_light_mats`), see-through
  materials (Godot's own rule: ALPHA without a scissor threshold, blend modes, screen / depth reads; fm3_carsolid and
  fm3_lamp_game are alpha-tested, so opaque), parts with children or overlays; a car's merge is undone at its first
  damage or loose part (the damage job deforms the part meshes). Same boot: **248 vs 231 fps median (+7.4 %), means
  237.3 vs 229.1 (+3.6 %)**; two paired paused pictures (six AI cars in view) byte-identical before and after the
  switch.
  (3) **Fully faded wheel parts out of the colour pass** (FM3Live.place, engine/modules/fm3live; `FM3_FADE_HIDE=0` off,
  `FM3_FADEHIDE_TOGGLE=1` same boot): the wheels' sharp and blurred meshes cross-fade with speed by instance
  transparency, and at transparency 1 Godot still drew them (in the transparent pass, for every car and view). Faded
  out now = shadows-only (Godot's shadow pass ignores transparency, so the picture is unchanged), or hidden if the part
  casts none; set when its state changes. Same boot: **253 vs 236 fps median (+7.2 %), means 245.4 vs 239.9**, draws
  2355 -> 2119. The installed DLL has it (`..\godot_fade.dll` the same build). Not kept: the full track merge for the
  screens (`FM3_MERGE_BAKED=1`, same boot 223.5 vs 237: slower, coarser culling); the cube at half refresh (no
  measurable difference, 230.5 vs 243 median, means 234 vs 230).
  (4) Lamp and sun-glow material parameters set only when they change (each set queued a uniform upload; ~50 lamp
  materials a frame before). **All of the day's lossless changes together** (`FM3_TODAY_TOGGLE=1`, one boot, 180 s of
  race: the game's draws left out, PVS out of the culling tree, AI bodies merged, faded wheel parts shadows-only):
  **232 vs 199.5 fps median (+16 %), means 222.2 vs 197.9 (+12 %)**; the wheel skins' switch to opt-in comes on top.
  (5) **The track shaders' car-shadow loop skipped where the sun is not shadowed** (fm3_carshadow.gdshaderinc: every
  track pixel looped over the cars, a texel fetch each, to limit Godot's sun shadow to near the cars; where the sun's
  attenuation is 1 the result is 1 whatever the loop finds, so it is left out: exact). `fm3_car_k.w` 2 with it, 1
  without (`FM3_CSHADOW_TOGGLE=1`, one boot): 238 vs 224 fps median, means 236.1 vs 233.3. Mirror material parameters
  set once instead of every frame. A frozen-frame GPU attribution (`stageb_exit.ps1 -PauseSeconds`,
  `FM3_GPUATTR_TOGGLE=1` cycling only while paused) needs longer holds: 1-2 samples a group in 330 s, and hiding an
  opaque group exposes what is behind it (the transparent pass grows), so per-group totals stayed noisy.
  (6) **The AI cars' wheels merged too** (world_view.gd `_body_merge_*`, `FM3_WHEEL_MERGE=0` off, `FM3_WMERGE_TOGGLE=1`
  same boot with paired paused pictures): each wheel's parts in one instance per (wheel, blur kind, shadow, layers),
  moved with that wheel's move (spun in stage B), the blur fade and the faded-out shadows-only state set per instance as
  FM3Live.place does for parts; the hubs computed before the parts' meshes are taken (as for the skins). A car 61-66
  parts -> 10 instances, ~35 surfaces (75 ms, one car a frame). Same boot: **270 vs 250 fps median (+8 %), means 255.6
  vs 251.6**; both paired paused pictures (AI cars in view) byte-identical. Tyre fx script 0.13 -> 0.09 ms a frame
  (wheel inverses cached, switches read once, emitters left alone while off).
  (7) The player's car merged too outside the in-car view (`FM3_PLAYER_MERGE=0` off; pictures identical; the test
  race's view kept it as parts most of the time, so its gain is not measured). The sun's shadows altogether
  (`FM3_SHADOWOFF_TOGGLE=1`, diagnostic): 281 vs 266 fps median (~6 %). **Shadow proxies for the merged groups**
  (`FM3_SHADOW_PROXY=0` off, `FM3_SPROXY_TOGGLE=1` same boot with paired pictures): a group's opaque surfaces cast
  through one depth-only surface per cull mode (exact where the material neither moves vertices nor cuts out: the car
  shaders, alpha_cut < 0; normals kept for the normal bias), the drawn instance casts none: 253 vs 240 fps median, means
  246.7 vs 243.1, pictures byte-identical. Not kept: trilinear instead of 16x anisotropic lightmaps (+0.7 % offline).
  (8) **The merges survive damage now.** Found with the merge log: late in a race no car was merged (every car had
  some damage, and a car's merge was undone for good at its first). Now a car is unmerged while its damage changes (the
  damage job, a part coming off) and merged again from its deformed parts 2 s after the last change; the paint's damage
  amounts (CUSTOM0) are carried into the merged meshes; a part coming off frees the merge first (the cut rewrites the
  parts' own meshes). **Fixed: unmerged parts showed at stale places for a few frames** (paired paused pictures: two AI
  cars missing 4 frames after the switch) - the parts are now put where the merged instance drew them. The player's car
  is merged in the in-car view too (cockpit included; gauges, mirrors and what the view hides left out; rebuilt when the
  view changes). The merged groups' transforms are placed in C++ (FM3Live.set_merged / place_merged; the per-group
  GDScript sync cost ~0.2 ms a frame with ~20 groups a car) and their state set only when the car's state changes.
  `FM3_BMERGE_TOGGLE` now swaps (parts' meshes back / merged instances hidden) instead of rebuilding every car at each
  switch. Same boot, 180 s race with damage: merged 272 vs parts 259 fps median, means 260.1 vs 260.2; script 0.59 vs
  0.55 ms; paired pictures across a switch 0.0 mean difference.
  **The day's changes together again (20:45, `FM3_TODAY_TOGGLE=1`, the merges swapped not rebuilt, the car-shadow
  shortcut included; 180 s race with damage, one boot): 246 vs 207 fps median (+19 %), means 235.2 vs 208.6 (+13 %),
  draws a frame 3,075 -> 2,300.** The wheel skins' switch to opt-in comes on top (it cannot be toggled with them).
  Not kept: the cut-outs (fm3_baked_cut and its array variant) drawn opaque with hardware alpha to coverage live
  (`FM3_A2C_TOGGLE=1`: the engine switch is read at each shader compile and the two shaders compiled again; one boot):
  244.5 vs 261 fps median, means 249.1 vs 245.1, draws -13 %; pictures 0.3-0.6 apart (the same as two frames of the
  paused scene apart). Smaller track-merge cells: not tried again (TRACK-MERGE.md: 1 m cells cost as much as 256 m, the
  merged meshes' texture-array shader is the cost).
  **PGO build of Godot (22:30): kept.** Three alternating boot pairs (today's build vs PGO, 90 s races, CrownJewel triple):
  medians 242.5 / 225 / 248 vs 250 / 248 / 257 (+5.5 % average), means 227.7 vs 240.9 average (+5.8 %); PGO ahead in
  every pair on the median. Procedure in engine/godot-patches/README.md (DLL target alone, pgosweep while the game runs).
  A review of the merge code (a subagent) found: mirrored part offsets would bake inside-out triangles (winding now
  reversed when det < 0), the player's merge following `_live_player` / `_was_in_car` which can lag (now this frame's
  player and view), one stale frame on an undo inside the sync (this frame's moves stored first); no script errors in
  the six boots after the fixes. `stageb_exit.ps1 -InCar`: the in-car view (RB twice) for the racing seconds.
  **Cockpit cam (the user's question, 22:27-22:53; `stageb_exit.ps1 -InCar`, CrownJewel, 4x MSAA, today's build before
  PGO, 90 s races):** triple 3 x 2560 x 1440: 190.5 / 243 fps median (means 188.9 / 229.4) over two boots; single
  2560 x 1440: 378 / 404.5 median (means 359.3 / 387.6). The in-car picture checked. The PGO DLL is installed as the
  default since 22:55 (`..\godot_merged.dll` = the same sources without PGO).
- **Single screen, cockpit cam, profiled (2026-12-08 ~00:55, the user; Tracy + Godot's GPU profile, CrownJewel 2560 x 1440
  4x MSAA, out\live\tracy_single1):** 2.71 ms a frame with Tracy (~370 fps), **CPU-bound**: the GPU 60 % busy (dwm none
  with a monitor-sized window), Godot's GPU frame 1.13 ms (opaque 0.60, transparent 0.29, canvas 0.07, shadows 0.05,
  copy screen 0.03, resolves 0.05, tonemap 0.02: ~880 fps of GPU). CPU a frame: **our script 0.80** (live_step 0.59 =
  cars 0.34 + packets / sampling / feed ~0.25; HUD 0.09), transform flush 0.14, viewport renders 0.69 (8 viewports,
  2.1 scene renders: the view, the cube faces, the mirror), draw lists 0.30, graph recording 0.32, culling 0.21, scene
  update 0.13, present 0.26, **_free_pending_resources 0.17** (0.02 in the triple chase-view capture: something in the
  in-car view frees GPU resources every frame; to find). Shift engine's ~800 fps is a 1.25 ms frame: our script alone
  is 0.8.
- **The per-frame resource frees (2026-12-08 01:00-01:40, the user: "find those resource frees"):** counted in our Godot
  build (`FM3_RD_FREE_LOG=1`, RenderingDevice frees per frame by type and size; in the patch): **17-22 GPU buffers a
  frame**, nothing else, all from the HUD: each car's dot on the map (`draw_circle`, a 64-segment polygon: a 1,584-byte
  vertex and a 768-byte index buffer), the player's arrow (triangle + outline) every frame, and the panels' gradient
  strips (`draw_polygon`) at each value change; Godot's 2D renderer makes a vertex and an index buffer for every
  polygon each redraw and frees them after. **Fixed** (fm3_hud.gd): the dots and the arrow are Polygon2D / Line2D nodes
  made once and moved, the strips a 2-texel texture drawn texel centre to texel centre (flat ones a rectangle); the HUD
  pictures before / after pixel-identical (tests in the scratchpad, map and panels compared pixel by pixel); racing
  0.21 buffer frees a frame. Tracy, single cockpit, before / after (two boots): 2.707 -> 2.467 ms a frame, script 0.795
  -> 0.737, rendering 1.733 -> 1.662. The 0.17 ms of Tracy's `_free_pending_resources` zone stayed: the grouped zone
  also covers the GPU timestamps' read-back, which only runs while profiling (`--gpu-profile`, and the fps log's
  measured viewports) - a profiling artefact, not in normal play.
- **2026-12-08 afternoon (the user: "continue until 23:00"): the merges' rebuild hitches removed.** A single-screen
  cockpit race (PGO build, the HUD fix): **425 fps median, 410 mean**. Its script split showed the car merges rebuilt
  ~70 times a race (every car again 2 s after each damage change), **60-80 ms each on the main thread: a stutter at
  every rebuild**, and each one rebuilding the C++ part list (`cp_setparts` 0.15 ms a frame on average). Now: the
  arrays baked in C++ (FM3Live.bake_arrays, the GDScript's steps; 60-80 -> ~20 ms), each mesh's surface arrays kept on
  the mesh (surface_get_arrays reads it back from the GPU), the shaders' uniform names cached for the material
  signatures, a damaged car merged again 4 s (not 2) after its last change, and **the build off the main thread**
  (`_body_merge_build` collects, a WorkerThreadPool task groups / bakes / makes the meshes, `_body_merge_poll` applies
  it unless the car's parts changed meanwhile; one at a time): main thread 0 ms median per build (37 at most: a car's
  first, its meshes read back once), the worker ~20 ms. Paired paused pictures across the merge switch: 0.0 (4 of 4).
  **Damage deformation's vertex loop in C++** (FM3Live.damage_deform, the same arithmetic): a race with much contact
  showed `cars_state` at 0.94 ms a frame (270 fps single cockpit; 0.04-0.06 in a cleaner race): the damage job (up to
  3 ms a frame, a part's mesh at a time, again at every new damage table) ran its per-vertex lattice interpolation in
  GDScript. Checked against the GDScript on the same inputs (`FM3_DMG_VERIFY=1`, 188 parts): positions identical,
  amounts within 7e-9. A car's damage application 30+ ms of work -> ~5.5 ms; `cars_state` below 0.07 ms.
  The C++ part list straight from `_car_parts` (FM3Live.set_parts_from) and the merges' full scan of the parts only
  when something changed (a part change, a build pending, a damaged car's 4 s wait ending; every 600 frames as a
  fallback; it ran every 60): `cp_setparts` 0.066 -> 0.029 ms, the script 0.805 -> 0.743 ms a frame while racing
  (single cockpit, 400 fps median, 135 merge builds off the main thread in that race).
  **The damage preparation kept** (`_damage_start`: the prepared parts were keyed by the whole lattice record, whose
  amount clamps change with the damage: every job prepared every part again, per-vertex GDScript and a GPU read-back
  of its mesh; `cars_state` 1.1 ms a frame in a race with contact): keyed by the lattice's origin and extent, the only
  inputs of the preparation. Next race (single cockpit, 9 damage jobs): `cars_state` 0.14 ms, **429 fps median, 421.5
  mean**, the script 0.81 ms. **The in-car mirror at most 60 times a second** (`FM3_MIRROR_HZ=60`, opt-in: the game
  redraws its mirror at its own 60 Hz; ours drew it every frame, a whole scene render; `FM3_MIRRORHZ_TOGGLE=1`): same
  boot 265.5 vs 251.5 fps median, means 282 vs 274, draws -238 (single cockpit).
  Damage packets without GDScript byte loops: each changed 8000-byte chunk spliced in natively (was 8000 byte writes),
  the big-endian table to floats in C++ (FM3Live.be_floats; ~1-2 ms in GDScript, twice per new table: the deformation
  and the sparks), "any damage" by `PackedFloat32Array.count`; the damage job's budget 1 ms a frame (was 3: a job's
  ~5 ms over ~5 frames instead of 3 ms frame-time spikes). Checked in a race (`FM3_DMG_VERIFY=1`): the C++ swap equal on
  18 of 18 tables, the deformation on 101 parts.
- **2026-12-08 ~15:30-16:30: the stall frames named and the in-race ones removed.** The fps log now prints real frame
  times (`frame ms median / p99 / max`, from the clock: Godot's `_delta` is smoothed) and a **slow-frame logger** (a
  frame over 30 ms: the script's sections in it), with timing per packet type (`pk_damage`, `pk_parts`, `pk_track`),
  `_show_drawn` and `_attach_cars`. Single cockpit races showed three kinds: (1) **540-690 ms frames = the test's own
  screenshot saves** (each right after "saved viewer.png": `_root_picture().save_png`, not in play); (2) **a car's
  damage data at its first contact, ~125 ms on the main thread** (a stall per car, several in a race): now the file
  and the damage texture (decoded, mipmaps) are read on a worker at the car's attach (`_damage_prefetch`,
  `FM3_DMG_PREFETCH=0` off) and the directions matched to the parts' vertices in C++ (`FM3Live.damage_match_all`: each
  part group's position table built once; per part it rebuilt the body's table, ~60 ms): **~20 ms a car**, the same
  matches (0 vertices missed on every car, as before); (3) library cars attached at the race start, 100-260 ms each:
  their base-texture PNGs now decoded on the library worker (`_lib_pre_images`, `FM3_LIB_PRE_TEX=0` off), the
  "meshes" step 67-82 -> 52-54 ms a car (the rest: ~160 meshes' set-up, the merge ~25 ms; race start only). Twelve
  more `surface_get_arrays` read-backs go through the per-mesh cache (`_surface_arrays`). Single cockpit (godot_bake.dll,
  ft9): **416 fps median, frame p99 median 5.09 ms, max median 7.11 ms** (ft4 before: 407, 5.43, 19.36).
  **The PGO DLL rebuilt with these module changes and installed as the default** (engine/godot-patches/README.md):
  single cockpit 473 / 452.5 fps median vs 419 for the same sources without PGO (frame p99 median 4.85 vs 5.34 ms).
  Then (~16:50-17:35): **one car's damage data load a frame** (`FM3_DMG_ONE_A_FRAME=0` off: three cars hit together
  had loaded in one 83 ms frame; now 30-33 ms at most); **the wheels' spin in C++** (`FM3Live.spin_wheels`, the
  GDScript `_spin_wheels_gd` the fallback; `FM3_SPIN_VERIFY=1` runs both: largest difference 0.000000000 over a race);
  **idle dust emitters skipped** in `_fx_update` (looked at only while dust is on or one still emits) and **the cars'
  track shade sampled at most every 8 ms** (`_shade_update`, 9 lightmap cells a car). The script 0.68 -> 0.58 ms a
  frame racing (`update_cars` 0.34 -> 0.25), single cockpit 435.5 fps median without PGO (419 before). Tracy (single
  cockpit, today's sources, out\live\tracy_single3): 2.52 ms a frame (2.71 last night), script 0.68 (0.80), the rest
  Godot's: draw-list recording ~0.55, culling 0.21, scene update 0.13, present 0.40. Draw calls by pass (fps log):
  the main view 300-2,200 (fps follows it: ~2,800 draws ~350-385 fps, ~600-900 ~450-480), shadows 10-270, the
  reflection cube ~500-840 a frame (2 of 6 faces). **Triple cockpit with the PGO DLL: 209 fps median** (GPU-bound;
  its 1.2-2.4 s frames are the test's 7680-pixel screenshot saves).
- **2026-12-08 ~18:00-18:55: the real cockpit numbers, and the in-car +38 %.** (1) **The tests' in-car switch was
  unreliable:** the game keeps its last camera across boots, and `stageb_exit.ps1 -InCar` pressed RB twice, landing on
  the chase view in about half of the day's boots, so earlier "single cockpit" figures (~400-470) were partly chase-view
  races; the real in-car was **273-281 fps** (chase ~435). Now the viewer writes the view's kind to `<out>.view`
  (and prints "view in-car") and `-InCar` presses RB until it reads 1; the fps log's lines carry "in-car N%" and the
  scratchpad's race_fps.py splits racing windows into in-car / chase. (2) **Tracy found the in-car cost** outside the
  script's own section timers: its script zone 2.06 ms a frame against 0.68 in `process_all`. The log held 155,520
  `ERROR: Condition "mesh.is_null()"` from `set_blend_shape_value`: the player's first-person arms, posed by the
  steering through blend shapes every frame (`_update_fp_steer`), had been merged into the in-car body merge (since
  the morning), their meshes taken; ~17 failing calls a frame, each printing an engine error. **Fixed**: meshes with
  blend shapes are not mergeable (`_body_mergeable`), `_update_fp_steer` skips a part without a mesh. Single cockpit
  (PGO DLL, two races): **in-car 382.5 / 384 fps median** (273 / 281 before), 0 errors; **triple in-car 226 fps
  median** (209 before, GPU-bound). Lesson: grep the race log for repeated ERROR lines after a change (an engine
  error a frame costs ~0.1 ms and hides from the section timers).
  Then (19:15-20:05): the PGO DLL retrained without the error spam measured the same in-car (379 / 384 vs 386 / 383
  fps median: the installed one stays); Catalunya in-car 339 fps median with no repeated engine errors; **a car's
  damage match on a worker** (`FM3_DMG_ASYNC=0` off: the first contact collects the parts' vertices, 5-10 ms, the C++
  match runs on a worker, a later frame applies it, 4-9 ms; a race: 0 damage frames over 30 ms, 7 before; the same
  matches); the library attach's mesh step timed by kind (`FM3_ATTACH_TIMING=1`: materials 34-46 ms a car, glass
  10-14, plain surfaces 9-17; race start only) and its RegEx compiled once.
  Then (20:10-20:20): **the mirror through the merged track meshes** (`FM3_MIRROR_MERGED=1`, opt-in;
  `FM3_MIRRORMERGE_TOGGLE=1`): one boot in-car 385.5 vs 386 fps median, draws 1,927 vs 1,823: no gain, off.
  **The in-car mirror at 60 Hz, measured in-car** (`FM3_MIRRORHZ_TOGGLE=1`, one boot, 17 of 21 racing windows in-car):
  **433 vs 391 fps median (+10.7 %)**, draws 1,181 vs 1,630: still opt-in (`FM3_MIRROR_HZ=60`), the user's call
  (the mirror's view would step at the game's own 60 Hz).
- **2026-12-08 ~20:40-21:10, the user: "make the mirror thing an option, maybe also the HUD at 60 Hz":** the viewer's
  options file: `res://viewer/options_default.json`, overridden key by key by `user://fm3_options.json` (on this PC
  `%APPDATA%\Godot\app_userdata\Frame IR Godot backend\fm3_options.json`; the log names it at start: "world_view:
  options"), an environment variable winning for tests. `"mirror_hz"`: the in-car mirror's view at most n times a
  second (0 every frame, the default; 60 as the game: in-car +10.7 %, its view stepping at 60 Hz; `FM3_MIRROR_HZ`).
  `"hud_hz"`: the HUD (gauges, map, name tags) fed and redrawn at most n times a second (0 every frame; `FM3_HUD_HZ`;
  `FM3_HUDHZ_TOGGLE=1` a same-boot A/B): in-car one boot 443 vs 422 fps median (+5 %, means 444 vs 454: small, noisy),
  ~490 fewer draws a frame (the HUD's 2D draws). At 60 Hz the name tags trail their cars slightly (asked the user).
  Then (the user: name tags at the full rate; a key in the viewer): with `hud_hz` set, the name tags are still fed
  every frame (`fm3_hud.gd feed_tags`), only the gauges and map at the option's rate; **F5** switches the mirror and
  **F6** the HUD between every frame and 60 Hz, saved to `user://fm3_options.json` (F8 / F12 are ReGPU's, F10 Windows'
  menu key). Checked in a race through a test hook (on, off, saved; removed after).
- **2026-12-08 ~22:40-23:00: AMD's Radeon GPU Profiler, captured hidden.** The Radeon Developer Tool Suite
  (2026-10-02, from gpuopen.com, every exe AMD-signed) in `G:\claude code projects\tools-amd\rdts`. A capture from the
  hidden desktop works with **RadeonDeveloperPanelCLI alone** (`-m profiling -p fm3 -o <file>.rgp`, its stdin given
  "c" once the race is in-car; scratchpad rgp_capture2.ps1); started together with RadeonDeveloperServiceCLI it failed
  ("Failed to create router"). First capture: `out\live\rgp\triple_incar.rgp` (357 MB, triple in-car race). **Open:**
  the process has two Vulkan devices (ReGPU's and Godot's) and the trace came from the first to connect ("client
  7736"), probably ReGPU's: check in RGP's GUI which device it is (the CLI has no device choice). Reading an .rgp needs
  RadeonGPUProfiler.exe's GUI (no command-line export). ETW is not set up (`scripts\AddUserToGroup.bat` as
  administrator; only for DX12 / memory naming).
- **2026-12-09: back-face culling on the track, an upper bound (research item 10).** `FM3_TRACKCULL_TOGGLE=1`
  (same boot) switches the seven track shaders (`fm3_baked`, `_cut`, `_array1`, `_array1_cut`, `_baked_blend`,
  `fm3_blend`, `_blend_alpha`) between `cull_disabled` and `cull_back` and compiles them again. (Reading back
  `Shader.code` after setting it gives the old text in the running viewer, though the new code is applied, so the toggle
  keeps its own state.) Triple 2560x1440, CrownJewel, installed PGO DLL; boot `out/live/live_tcull1`:
  - steady post-race view (1819 draws): culled 247 / 254 / 252 / 262 / 248 fps against two-sided 233 / 226 / 236 / 231,
    **about +9 %** (GPU-bound). In the race the periods are too mixed to read.
  - **Not lossless:** the paused pair shows tree cards gone on the left screen (seen from their back side). So
    all-culled is not an option. Only materials that FM3 itself culls may switch, the foliage and card shaders never,
    which leaves a smaller gain than 9 %. Next step, if wanted: read FM3's cull state per material in the exporter (an
    extra like `fm3_cull`) and choose the shader's cull mode from it.
  - Test harness note: on the hidden desktop the boot route's `python` resolved to the WindowsApps alias (the menu
    navigation then fails with "stuck: wanted assists"); put `%LOCALAPPDATA%\Python\bin` first on PATH in the run
    script.
- **2026-12-09 afternoon: FM3's cull state and car shadows per track material (kept, on by default).** Read from the
  CrownJewel grid capture (`work/fir/grid-single-2.fir`): each track draw's PA_SU_SC_MODE_CNTL (0x2205, cull bits) and
  whether its main pass binds the car shadow map (t11), matched to the track files by index buffer (427 meshes; 	ools/fir_trackstate.py, fir_read's draws now carry
  the two registers).
  - **Cull:** 378 meshes drawn with back faces culled, 49 two-sided: the `*_2sd` shaders (trees, grass, chains, cards)
    and `diff_spec_ovly_2` (the grandstand's burlap); six other meshes came out two-sided in the capture (a tree wall, a
    banner, a road line, a car wall), likely state left from the draw before (not followed). No file field carries it
    (the subsection header words and the material record checked).
  - **Car shadows:** the main pass binds t11 for `road*`, `rdline*`, `rdedg*`, `shldr*` and `barr_shad*` (most of their
    draws), almost never for `terr*`, `tree*`, the `diff_*` walls / buildings, cards and fences (chain fences 11 of
    30, grass 2 of 10). FM3 draws no car shadow on its terrain, trees and buildings; ours drew it on everything.
  - The exporter (`fm3_track_export.py`) marks one-sided groups (glTF `doubleSided` false; `FM3_EXPORT_CULL=0` off)
    and the car-shadow receivers (extras `fm3_cshadow`; `FM3_EXPORT_CSHADOW=0` off). The viewer gives those track
    ShaderMaterials shader copies with `cull_back` and, for the non-receivers, `shadows_disabled` (Godot skips the
    sun's shadow lookups there): `_track_variant_apply` / `_track_variants_commit`, the merge keeps the flags in its
    group key. Scenes without the marks keep their shadows. `FM3_TRACK_CULL=0` / `FM3_TRACK_NOSH=0` off;
    `FM3_TRACKCULL2_TOGGLE=1` / `FM3_CSHADOW2_TOGGLE=1` same-boot A/B with paired paused pictures.
  - Triple 2560x1440, CrownJewel, same boot (`out/live/live_tcull2`, `live_csh1`): **culling +3.5 %** in the steady
    post-race view (254 / 245 / 242 / 244 / 247 vs 240 / 236 / 236 / 237 / 237 fps), +1-3 % before the race;
    **car shadows only where the game draws them +5.6 % median over 61 paired periods, +9 % in the steady view**
    (264-280 vs 242-245). Paired paused pictures identical (mean |diff| 0.0) for both. An earlier test, cut-outs
    alone without shadows (`live_cutsh2`), +2-3 %.
  - Every scene rebuilt with the marks (work/backup-2026-11-29/build_all9 / build_all10.ps1, then pvs_all: the node
    indices moved, so `<scene>_pvs.json` must follow any rebuild).
- **2026-12-09 afternoon: where the triple GPU frame goes now, and two shader fixes (kept).**
  - Godot's GPU profile within one boot (`--gpu-profile` + `FM3_CSHADOW2_TOGGLE=1`, `out/live/live_gprof1`; the
    profile prints only ~3 blocks a second, medians of ~170 per mode): **2.95 -> 2.64 ms a triple frame** with the car
    shadows only where the game draws them (transparent pass 0.92 -> 0.76; opaque 1.33, canvas 0.16, resolves 0.22,
    copy 0.11, shadows 0.08, tonemap 0.07). For comparison 12-07: 3.36 (opaque 1.67, transparent 1.03).
  - Per shader group, offline (static CrownJewel triple, `--bench`, `FM3_HIDE_SHADER=<shader>` hides one group; a new
    offline switch): baseline 330 / 331.6 fps; hidden **fm3_blend 381** (2,018 surfaces, the recipes: +15 %),
    fm3_baked_cut 361 (+9 %), the 3D crowd 357 (+8 %), fm3_baked 353 (+7 %), fm3_blend_alpha 341, StandardMaterial3D
    339, the rest within 2 %. (The live per-group toggle `FM3_GPUATTR_TOGGLE` gets only ~3 profile blocks per hidden
    group: noise, not usable.)
  - **fm3_blend's recipe as a constant:** its shaders branch on a uniform `mode` over ~20 recipes, so every surface ran
    with the registers of the largest. `_track_variant` now also compiles one copy per mode (`FM3_MODE_CONST`, the
    variant system's third axis): offline triple 337.5 / 339 -> 347.6 / 346.5 fps (+2.8 %, two rounds), pictures
    identical; live same boot (`live_mc2`) +2 % in the steady view, about even before the race.
    `FM3_BLEND_MODECONST=0` off, `FM3_MODECONST_TOGGLE=1`.
  - **The crowd's cheer loop** read all 16 car slots per vertex; it now stops at the first empty slot and the first
    near car (lossless): offline 347 -> 352.7 fps (+1.6 %, no cars there: the most it saves).
  - Single screen, the shader variants cost no CPU: `FM3_CSHADOW2_TOGGLE` on the single in-car view +0.6 % median.
  - **The full track merge on the screens again** (`FM3_MERGE_BAKED=1 FM3_MERGE_TOGGLE=1`, single, `live_fmerge1`):
    merged in-car racing 414 / 391 / 393 / 387 / 376 vs sources 365 / 396 / 365 / 360 / 349, but after the race mixed
    (801 vs 891, 921 vs 863): paired median +1.6 %, not kept (the hybrid stays).
  - **The live cube's whole cost** (`FM3_CUBEOFF_TOGGLE=1`: no faces drawn, single in-car, `live_cubeoff1`): +8 % while
    racing in-car (400-459 vs 367-412 fps), ~+1 % in the chase view after the race. That bounds what baked probes
    could save on one screen.
  - **The cube without the small things** (`FM3_CUBE_LITE=1`, `FM3_CUBELITE_TOGGLE=1`: 1,443 decal and cut-out meshes
    out of its faces, single in-car, `live_cubelite1`): no gain (paired +0.5 %, in-car 372-459 vs 382-448 fps): the
    cube's cost is not in its small meshes. Off (an option).
- **2026-12-09 ~16:30: the reflection cube redrawn by distance (an option, off by default; F9).** Tracy, single
  in-car (`out/live/tracy_incar3`, 2.68 ms a frame): viewports 0.85 ms (3.1 scene renders a frame: the view, ~1 cube
  face, the mirror, the exposure view), frame end 0.92 (present 0.44, render-graph recording 0.41), script 0.66 (update_cars
  0.37: cars_parts 0.18, mostly in C++ already), scene update 0.13; the fps log: cube faces 0.30 ms of CPU a frame.
  Option `cube_step` (options_default.json 0, user://fm3_options.json; `FM3_CUBE_STEP=<m>`; **F9** toggles 0 / 5 and
  saves): a whole cube (six faces, at most the rate's faces a frame) each time the player's car has moved that far from
  the last cube's centre, nothing in between; the reflection then moves in steps. Same boot (`FM3_CUBESTEP_TOGGLE=1`,
  5 m, single in-car, `live_cubestep1`): **+8 % while racing in-car** (376-472 vs 319-412 fps), the same as no cube
  at all (`FM3_CUBEOFF_TOGGLE`); unchanged on the grid and after the race. The user's call (a look change).
- **2026-12-09 ~17:00: the exposure view at most 20 times a second (kept).** The view off entirely (`FM3_EXPOOFF_TOGGLE`,
  single, `live_expooff1`): +4 % in-car, +5 % after the race. It measured every 10 frames, 40 a second at 400 fps, each
  a whole scene render; the adaptation is by time already (`_expo_adapt`), so now each measurement also waits 50 ms
  (`FM3_EXPO_HZ`, default 20; 0 = every 10 frames as before; below 200 fps nothing changes). Same boot (`FM3_EXPOHZ_TOGGLE`,
  `live_expohz1`): +6 % after the race (930-976 vs 890-905 fps), +20 % on the grid, in-car racing within the noise;
  the steady exposure the same (L 0.3866).
- **2026-12-09 ~17:20: the day's switchable changes together** (`FM3_TODAY2_TOGGLE=1`: culling and car shadows where the game
  has them, the blend recipes as constants, the exposure at 20 Hz; the crowd loop comes on top), same boot, 90 s races:
  **triple +6.4 % median over 65 paired periods** (in-car racing ~+8 %: 222-260 vs 196-263 fps; after the race
  265-271 vs 257-265), **single +4.3 %** (after the race 939-950 vs 884-904; in-car racing within the noise). Boots
  `live_today2_tri` / `live_today2_single`.
- **2026-12-09 ~17:50: two shadow cascades instead of four** (`FM3_SPLITS_TOGGLE=1`, same boot): single +1.1 % median, triple 0
  (`live_splits_single` / `_tri`): the shadows are cheap now; four stay. (The game's own car shadow is a 256 x 256 map per
  car near it; ours is sharper either way.) Per-person crowd LOD (LOD 3, 162 triangles, for far people instead of LOD 2's
  532) not tried: Godot picks a multimesh's visibility range by its bounds, so it needs small crowd cells, which cost draws.
- **2026-12-09 ~18:40: a library car's set-up spread over frames (kept; `FM3_LIB_SLICE=0` off).** At the race start each car held
  one frame for 100-260 ms (`lib_liveries` in the slow-frame log). Now `_attach_library_car` yields every 6 ms of its
  meshes' loop and around the body merge (25-50 ms, a frame of its own), the car hidden until complete, one car at a time,
  and the body-merge and C++ parts-list rebuilds wait until it is (they ran at each slice: ~25-40 ms each). Single in-car`,
  `live_slice2`: each car over 6-16 frames, the script's share of those frames 2-9 ms (one 36 ms rebuild per car); the
  frames around them still take 30-60 ms, Godot's own work as the new cars' materials appear (pipelines, uploads), no
  longer 100-270. Racing picture checked (cars, cockpit, mirror).
- **2026-12-09 ~19:20, offline triple (static CrownJewel, --bench 1500, two rounds each):** the depth prepass on (override.cfg)
  **-7.5 %** (352.9 / 355.9 -> 327.5 / 326.2 fps): stays off; the 3D crowd at LOD 3 (162 triangles) for everyone instead of
  LOD 2 (532) +1.4 % (353.5 / 355.8 -> 359.5 / 359.4): the most a per-person distance LOD could give, not worth smaller
  crowd cells; (by accident) the full LOD 0 crowd -6 %.
- **2026-12-09 ~17:00: mirrored track instances' winding (exporter fix).** The .pvs rotations carry det -1 by the file's convention
  (F makes them proper); the few with det +1 are real mirror images (RoadAmerica 26, RoadAtlanta 17, Tsukuba 16,
  NurburgringF1 7, Nurburgring 4, LagunaSeca 2, NewYork 2, Sebring 1, CrownJewel 0): with back faces culled they drew
  inside out (and their smoothed normals pointed inwards). `fm3_track_export.py` now reverses their triangles
  (`FM3_EXPORT_MIRROR_WIND=0` as before); those eight tracks rebuilt (+ PVS cells, `work/backup-2026-11-29/build_mirror.ps1`).
  Offline RoadAmerica at two mirrored pieces, culled vs two-sided: identical (0.0); a third view 0.1: the back of a
  one-sided sign no longer shows, as in the game.
  - **Fix (same evening):** consecutive cars kept `_lib_attaching` set, so the parts list / body merges were not rebuilt
    between them: a finished car's parts stood where attached and a driver floated unplaced (RoadAtlanta, live_track`,
    `ra_1209`: 27.8 / 28.8 / 30.7 vs 25.3 / 26.6 / 28.6 without slicing). Now one settle frame after each car (`_lib_settle`).
    Again one frozen game picture, three variants (`ra_1209b`): new 56.2 / 57.4 / 58.4, no slicing 56.3 / 57.5 / 58.5, the
    old settings 56.4 / 57.7 / 58.7 (that boot's game picture much darker: its countdown exposure), no floating driver.
- **2026-12-09 ~17:55, plain races with today's defaults (no toggles, 90 s, in-car forced):** single in-car **394 fps median**
  (352-424; 12-08: 383), triple in-car **246** (12-08: 226). Separate boots, in line with the same-boot results.
- **2026-12-09 ~18:30: the track split into spatial cells (exporter `FM3_EXPORT_CELL=<m>`, testing).** The Nordschleife at triple in-car
  ran 133 fps median with ~37 M primitives a frame: the exporter's groups (one per material over the whole 20 km lap) are
  drawn whole wherever a view sees any part, so each screen and cube face took nearly all 6.8 M triangles. Now a part's
  triangles can go to the cell of their centroid (vertices compacted per cell, the PVS mapping kept, '#C<x>_<z>' in the
  group key). Nordschleife at 256 m: 2,627 -> 11,644 meshes, the same triangles; the game's PVS then hides a median
  10,776 of 11,567 nodes per line point; offline picture against the uncelled scene 0.1 (same camera). **Live triple in-car
  178 fps median vs 133 (+34 %)**, primitives 37 M -> 6.6 M, draws 4,273 -> 8,527, the cube 1.73 / 2.72 ms CPU / GPU -> 0.92 /
  0.75. Also on the Nordschleife: `cube_step` 5 m at triple +12 % median (+18 % in-car racing).
  - **Cell sizes, live in-car medians (separate boots, `out/live/live_nord_c*`, `live_cj_c*`):** Nordschleife triple 133 (none) /
    178 (256 m) / 203 (512) / 210 (1024); CrownJewel triple 246 / 265 / 280 / 294, single 394 / 410 / 433 / 427 (draws
    1,986 / 2,313 / 1,653 / 1,683: with small enough nodes the game's PVS hides whole cells). 512 and 1024 tie within
    the boot spread; **default 1024 m** (fewer meshes: CrownJewel 5,078 -> 5,912). `FM3_EXPORT_CELL=0`: one group per
    material as before. Every track rebuilt with it (`work/backup-2026-11-29/build_all11.ps1`, then pvs_all).
  - **The sliced attach made opt-in (`FM3_LIB_SLICE=1`) the same evening:** with 1024 m cells on Catalunya (`cat_1209c`, one frozen
    game picture: 22.7 / 22.3 / 21.8) a third-person driver hung beside a car again, despite the settle frame; cause not
    found yet (the driver is added after the merge, before the meshes' loop, in both paths). Off until it is.
    **Correction (same evening):** the Catalunya figure is a fixed object (one of the 3D crowd's marshals / pit workers at the
    pit wall): with slicing on and off against one frozen picture (`cat_1209d`, 22.6 / 22.3 / 21.9 vs 22.8 / 22.5 / 22.1) it
    stands at the same place in both, as in the earlier run with other cars. The Road Atlanta driver was the real bug, fixed
    by the settle frame; slicing is on by default again.
  - **Fair numbers (the cell variants had no 3D crowd: its files exist per real scene only; the baselines had it).** With the
    rebuilt scenes (1024 m cells, crowd included), live in-car medians: **Nordschleife triple 133 -> 234 fps** (`live_nord_cells_tri`,
    8,408 people), **CrownJewel triple 246 -> 306**, **single 394 -> 445** (`live_cj_cells_*`, 2,627 people). The cell-size
    comparison above stands (all its variants alike without the crowd). Still to look at: the start's 1.5-2.6 s stalls on the
    Nordschleife (the cube's hybrid merge 2.3 s, live_step 1.5-2.6 s), before the race view.
  - **Checks after the full rebuild (one frozen game picture each):** Suzuka 16.4 / 16.8 / 18.7, Le Mans 25.0 / 25.4 / 26.3, no
    holes or missing pieces; on Le Mans the player's black Acura shows a white sun highlight on the hood that the game's has not
    (car paint, not today's track changes: open). The start's stalls on big tracks: the cube's hybrid merge reads every
    candidate texture back from the GPU (`get_image()` in `_merge_baked`) to build its texture arrays (Nordschleife 2.3 s, 51
    albedo classes; CrownJewel 0.56 s), during the menus; to fix: keep the images from load or move it off the main thread.
- **2026-12-09 ~20:30: the cube's hybrid merge on a worker (kept; `FM3_MERGE_ASYNC=0` off).** Its time split (Nordschleife, offline):
  candidates 13 ms, texture read-backs 116, arrays 113, **the C++ merges 1.8 s** (12 M vertices into 1,476 meshes), nodes ~80. The
  merges now run as a worker group task; the cube draws the sources until the merged meshes exist, then they replace them
  (`_merge_async_poll`; a layout change's newer merge waits for and drops an older one). Live Nordschleife (`live_nord_async`):
  the main thread 266 ms + 80 ms instead of ~2.3 s; in-car triple 251 fps. The other 1.5-2.6 s stalls of that run follow the test's
  own screenshots (`viewer.png`), as before.
  - **One screen on the Nordschleife** (both with the crowd; `nurburgring_c0` = the same build without cells): in-car **294 -> 369 fps**,
    chase 341 -> 456 (primitives 20.6 M -> 4.6 M a frame, draws 2,727 -> 3,087): no single-screen regression from the cells.
  - **The cube's merge cells larger** (`FM3_MERGE_CELL`, Nordschleife triple): 256 m (default) / 1024 / 4096: in-car 225 / 232 / 227 fps,
    the cube's draws a frame 2,767 / 2,307 / 2,091 (6 faces), its CPU 2.04 / 1.70 / 1.58 ms: within the boot spread, the default stays.
- **2026-12-09 ~23:10: the triple's off-screen work measured (`FM3_WASTE_CENSUS=1`, `_waste_census`).** Every 10 s, per screen: the
  visible meshes whose box touches its frustum (as Godot culls; the PVS applied) and, of their triangles, those with some part in
  the frustum (per-vertex plane codes; checked against `unproject_position` on every 97th vertex: no disagreement). Screens only
  (no shadows, cube or mirror); back faces and occlusion not counted. In-car averages of a frame (11 / 9 samples), all three screens
  (`out/live/waste_nur`, `waste_cj`; sums by the scratch `waste_sum.py`):
  - **Nordschleife:** 2,533 draws, 172 with no triangle in view (7 %); 3.74 M triangles sent, 2.54 M in view (68 %), 1.19 M off-screen.
  - **CrownJewel:** 2,027 draws, 171 empty (8 %); 1.75 M sent, 0.90 M in view (51 %), 0.86 M off-screen.
  - A side screen facing a wall or open ground sends 0.15-0.5 M triangles with almost none in view (whole 1 km cells cut
    by its frustum edge).
  - **What it is worth:** little. The cell sizes of the same day are the test of tighter culling: 512 m and 1024 m cells
    tie within the boot spread (Nordschleife 203 / 210, CrownJewel 280 / 294), so the off-screen triangles (vertex work,
    clipped before any pixel) are not what bounds the frame. The ~170 empty draws are ~7 % of the draw recording (~0.03 ms
    CPU). Taking them away for free needs culling finer than a draw (GPU-driven per-cluster culling: TRACK-MERGE's later
    phases), not smaller cells. Occlusion (what is in view but behind a hill or wall) is not measured yet.
- **2026-12-09 ~23:50: FM3's track levels of detail, built and measured; a loss, off by default.** The .pvs instance's flags bits
  12-13 are its level (Sebring, one tree: 348 / 36 / 24 triangles for levels 0 / 1 / 2; level 3 pairs with 0 only) and its
  u16[3] the switch distances (100 / 200 / 500, 200 / 500, 500 / 700 m; -1 always, NaN none). `fm3_track_export.py lod_ranges`
  (`FM3_EXPORT_LOD=1`): an object's levels get consecutive bands, the last to infinity (nothing vanishes); `#R<b>_<e>` groups in
  cells of a quarter of the switch distance, widened by the cell's half diagonal; extras `fm3_range`. Viewer `_lod_apply`:
  visibility ranges x window height / 720 (`FM3_LOD_SCALE`), `FM3_LOD=0` / `FM3_LOD_TOGGLE` = the near model everywhere; the
  cube's merge leaves ranged groups out. Sebring: 14,948 instances by distance, 3,190 -> 9,546 meshes. Offline from four
  points on the racing line (2560 x 1440): on vs off **0.0**, the old scene vs the new one off 0.0-0.3. **Live triple, same
  boot (`out/live/lod_seb`):** fps **-3.7 %** paired median (n 82): primitives 5.20 -> 4.39 M a frame, draws 5,381 -> 6,446.
  Cells of half the switch distance (`FM3_LOD_CELL_DIV=2`, 7,716 meshes, `lod_seb2`): **-4 %** (n 84). Likely cause (not
  measured apart): the triple frame is CPU-bound (Tracy the same night, TRACK-MERGE.md: culling 0.63 ms a frame scales with
  mesh instances, and the levels tripled them), plus the overlap bands' doubled tree cards. The levels wait for a merged /
  GPU-driven track renderer. Test scenes deleted afterwards.
- **2026-12-10 ~00:30: the full merge on the screens again, and a Tracy capture of the triple** (TRACK-MERGE.md, last section):
  merge -0.2 % same boot; the triple frame 3.52 ms is CPU-bound (GPU wait 0.006 ms): views 1.36 (culling 0.63, lists 0.58),
  render graph 0.53, **present 0.56**, script 0.72. The merge cuts culling 0.11 ms only.
- **2026-12-10 ~01:30: the fullscreen test, first try on the user's real screens (Eyefinity 7680 x 1440 at 240 Hz, RX 7900 XTX).**
  `FM3_FS_TOGGLE=1` (cycles window / fullscreen / exclusive every 5 s) does not work in-process: the window reports
  exclusive fullscreen at (0, 0), 7680 x 1440, from the start, on the hidden desktop too, and `window_set_mode(WINDOWED)`
  does not take. Stopped early (`out/live/fs_cj_vis`); the user saw the picture off-centre (not explained yet).
  **The real finding: on the real screens the race ran 107-130 fps in-car** (CrownJewel triple), against ~250-300 for the same
  race on the hidden desktop. Every hidden-desktop fps so far is without a real present (the test scripts never turn vsync
  off, and the hidden desktop does not block on it); on the 240 Hz screens a frame that misses 4.17 ms waits for the next
  refresh, so FIFO vsync halves the rate to ~120. To measure next, on the real screens: present modes (`FM3_VSYNC_TOGGLE=1`:
  vsync / off / mailbox) for the real throughput.
  **Correction (02:55, the cause found):** not vsync. On the real screens the in-process viewer opens in exclusive fullscreen
  (mode 4) at 7680 x 1440, so at frame 2 the triple setup took `root.size` (7680) as each screen's size: three 7680 x 1440
  views (root clamped to 16,384 wide), the left one filling the display (the user: "pointing to the left") and three times
  the pixels. A desktop screenshot showed the left view's A-pillar and mirror in the middle monitor. **Fixed:** a window
  already as wide as two 16:9 screens is split in three (`_screen_size = root.size.x / 3`); the hidden desktop's windowed
  start (2560 x 1440 grown to 7680) is unchanged. Re-run on the real screens (`out/live/vs_cj_vis2`, screenshots in `desk/`:
  forward view centred, HUD right), CrownJewel triple, present mode cycled every 5 s, medians:

  | present | in-car | other (grid, chase, post-race) |
  |---|---|---|
  | vsync (FIFO, 240 Hz) | 228 (205-237) | 231 |
  | off | 231 (201-276) | 264 (185-314) |
  | mailbox | 233 (213-240) | 234 |

  So on the user's screens the in-car triple already runs near the 240 Hz refresh with vsync (no halving), and the viewer
  is already exclusive fullscreen there: the planned fullscreen test is moot. Uncapped in-car 231 on the real screens
  against 306 on the hidden desktop (12-09, another boot): the real present costs something the hidden desktop does not
  show; real-screen numbers are the ones that count for the user.
- **2026-12-10 ~03:10: hidden triple tests open like the real screens.** The project's window is borderless 7680 x 1440
  (`project.godot`); on the user's Eyefinity desktop it comes up exclusive fullscreen, on the hidden desktop windowed (then
  `--size` shrinks it and the triple grows it again), so the fullscreen path never ran hidden. New viewer flag
  `--exclusive-fullscreen`; `stageb_exit.ps1` adds it to every `--triple` run (`FM3_TEST_WINDOWED=1` as before). Checked
  (`out/live/fsx_hidden`): the hidden run logs the same window as the real one (mode 4, 7680 x 1440 at 0, 0; three
  2560 x 1440 screens). Real screens (the user's) only on request and short; hidden fps stay higher than real (no real
  present), so hidden runs are for same-boot A/Bs.
- **2026-12-12: the static world renderer, on by default (its own log: STATIC-WORLD.md).** For live tests: `live_track.ps1
  -FreezeAfter <s>` with `FM3_AI_PLAYER=1` in the environment freezes the game in mid-race with its own drawing on: the best check there
  is of everything that is not in sight of the grid (it found the black trees and the drivers beside their cars). `LT_GLTF=<file>` in a
  variant names its scene, `LT_WAIT=<s>` the viewer's time to load the cars. `FM3_RD_TIMES=1`: the CPU's waits and the GPU's span.
- **2026-12-13: the car library's steps, in order** (new cars or a new PC; each car folder in `work/assets/cars`, its wheels in
  `work/assets/wheelzips`, the packs' `*_merge.slt` in `work/assets/dlc_db` for the colours): `fm3_car_library.py`, `fm3_car_anchors.py`,
  `fm3_car_basetex.py`, then `fm3_cabin.py <FM3-files> work/assets/cars out/cars` (the cabins' materials and shadow radius, all cars at once).
  A log line "no library model" names a car still missing: the downloaded packs are in `<FM3 repo>/Project Forza Plus 3/Disc 2 and DLCs`.

## 2026-12-16: the cars and camera from the game's 360 Hz physics steps (the user: "find the raw physics data ... it runs at 360hz")

- **What the logic step holds** (FM3 `FM3_PHYS_REC=<file>`: the player's 8 KB physics object, 16 KB car object, drawn body and
  camera at every logic step; scratchpad `physan*.py`): the physics position (+2544) changes on all 360 steps a second; the
  drawn body (car +0x10, the stream's car matrix so far) is rewritten ~125 times a second, irregularly (1, 4 or 6 steps
  apart), each time **an exact copy of the physics state 2 steps earlier** (median error 0.0 mm) at a fixed offset in the
  car's frame ((0, -0.3007, 0.2837) m on the CR-X; learnt per car at runtime). The physics object holds no orientation at
  that rate (no matrix, quaternion or clean angular velocity; the wheel blocks hold per-wheel frames that follow the body
  within ~0.25 degrees); car +80 / +912 are the previous body. (The 12-06 note "the cars do not move at the tick" was
  measured before the start: in the race they move ~120-135 times a second.)
- **Now (FM3 `live_camera.cpp`, default on):** the tick stream (`FM3_LIVE_TICK`, now on unless `0`) sends the camera at every
  logic step and each car with **the physics position of that step** plus the drawn rows, and the step those rows belong to
  (FM3K version 2, `rotAge` at bytes 80-83; `FM3_LIVE_PHYSPOS=0` the drawn body). The viewer (`_rot_key`) blends each car's
  rows between their keyframes in the stored frames (`FM3_ROT_KEYS=0` off) and shows the game 4 steps behind
  (`FM3_LIVE_DELAY_TICK`, ~14.5 ms with the smoothing; it was 35 ms at the drawn 60 Hz frames).
- **Measured** (`work`-style race, Suzuka in-car triple, AI driving, `--live-log` + `live_smoothness.py`, the racing minute):
  | | camera step jitter median / p95 | car shake median / p95 | shown behind |
  |---|---|---|---|
  | drawn 60 Hz frames (before) | 1.0 % / 9-10 % | 0.02-0.05 / 0.14-1.6 cm | 35 ms |
  | tick stream, drawn bodies | 0.7 % / 2.0-2.4 % | 8-9 / 20-22 cm | 7.6 ms |
  | + physics positions, rows blended, 8 steps | 1.4-2.1 % / 3.7-4.5 % | 0.03-0.05 / 0.1-0.9 cm | 25.6 ms |
  | **+ 4 steps (default)** | **0.9-1.2 % / 2.5-3.5 %** | **0.03-0.06 / 0.2-2.1 cm** | **~14.5 ms** |
  Frozen in-car pictures against the game: Suzuka 6.1, CrownJewel 7.1 (5.9 / 6.8 in the last tour, another moment); aligned.
- `FM3_LIVE_MARGIN=1`: the slack between the moment shown and the newest frame every 5 s; `FM3_LIVE_DELAY=<frames>` /
  `FM3_LIVE_SMOOTH=<w>` override the delay and smoothing.
- **Paused** the logic thread's camera went on moving (the viewer showed another place behind the pause menu than the 60 Hz path's
  in-car view): FM3 now uses the tick stream only while the player's physics clock (+2704) moves (`LiveTickActive`); paused, before
  the start, in the menus and replays the drawn frames as before. Same race again (`sync_gate`): camera step jitter p95 2.5-3.7 %,
  cars 0.03-0.07 cm median; the pause shows the in-car view on the track.
- **Chase view** (same race, Suzuka, the view the race starts in; `ch_tick` / `ch_drawn` with `FM3_LIVE_TICK=0`): camera step jitter
  p95 2.3-2.9 % against 6.8-8.6 % on the drawn frames, medians 0.8-1.0 % against 0.9-1.2 %; cars 0.02-0.05 cm median both ways. After the
  finish both show ~9.5 cm car shake (the post-race camera; not from this change).
- **Cost:** the viewer's rate in the racing minute (15 s windows, in-car triple, hidden) 358 / 316 / 334 / 369 fps on the drawn frames,
  357 / 315 / 337 / 376 and 340 / 305 / 328 / 369 on the tick stream (two boots): the same within the boots' spread.
- **Speed with all of the day's changes** (`work/spd1.ps1`, Suzuka triple race, hidden, `sp_fin`): 356 fps in-car / 408 outside (median),
  within the 12-15/16 runs' 329-359 / 406-411.

## 2026-12-17: the car bodies' orientation at every logic step (the user: "*really* try looking for angle/orientation of the vehicle bodies")

- **Found:** the physics object holds the body's rotation at **+5728** (3 rows of 4 floats, 16 bytes apart; an identical
  copy at +6768), changing on 97 % of the 360 Hz logic steps (orthonormal to 2e-5). The drawn body's rows are exactly
  it **2 steps later with the third row negated** (`diag(1, 1, -1) M(t - 2)`: median error 0 over 1,800 steps). The
  2026-12-16 search covered the same 8 KB and missed it (it looked for clean angular velocities and quaternions).
  Found with the recorder extended (FM3 `FM3_PHYS_REC_PTRS=<n>`: the physics object's next 24 KB and 2 KB at n pointer
  targets per step) and `tools/research/physorient.py` (per float: correlation with each drawn element at the drawn
  rewrites, lagged; groups of 9 = matrices), then the exact signed axis permutation by search.
- **Now (FM3 `live_camera.cpp` `PhysPose`, default on, `FM3_LIVE_PHYSROT=0` off):** every car's packet in the tick
  stream carries the rows of its own physics object at that step (rotAge 0; a rotation not orthonormal falls back to
  the drawn rows). The viewer's row blending (`_rot_key`) has nothing left to do.
- **Measured** (`tools/live/live_smooth.ps1 -Gltf <abs>\out\world\crownjewel.gltf`: the test grid race, AI driving, 60 s,
  hidden, 125 viewer fps; `--live-log` now logs the followed car's forward / up axes too and `tools/live_smoothness.py`
  reports how much the car's turn per frame changes from one frame to the next):

  | run | shown behind | camera step jitter p95 | car shake median / p95 | body turn change forward median / p95 / p99 | up p95 |
  |---|---|---|---|---|---|
  | drawn rows, 4 steps (before) | 14.5 ms | 9.7 % | 0.07 / 0.25 cm | 0.0092 / 0.088 / 0.351 deg | 0.029 deg |
  | **physics rows, 4 steps (default)** | 14.5 ms | 8.1 %, 7.9 % (two boots) | 0.06 / 0.21 cm | **0.0017 / 0.011 / 0.03-0.04 deg** | 0.018-0.020 deg |
  | physics rows, 3 steps | 11.7 ms | 11.0 % (13.2 % unsmoothed) | 0.06 / 0.21 cm | 0.0018 / 0.014 / 0.06-0.08 deg | 0.018-0.020 deg |
  | physics rows, 2 steps | 8.9 ms | 23.7 % | 0.07 / 0.23 cm | 0.0018 / 0.023 / 0.105 deg | 0.021 deg |
  | physics rows, 1 step | 6.2 ms | 35.8 %, 0.1 % frozen frames | 0.06 / 0.21 cm | 0.0023 / 0.033 / 0.137 deg | 0.019 deg |

  The body's frame-to-frame turning is 5-8 times steadier at the same delay; the delay stays 4 steps (shorter costs the
  camera's steadiness: the steps do not arrive evenly enough, below).
- **Why not shorter** (`FM3_LIVE_MARGIN=1`, 2 steps = 8.9 ms behind, 12 windows of 5 s): the newest step lies a median
  9.5 ms past the moment the viewer needs, yet 6-11 % of the viewer's frames find nothing newer (p1 -2 to -15 ms,
  p0.1 down to -17 ms): the logic steps reach the stream in bursts (a few steps per rendered game frame), not evenly
  at 2.8 ms. The delay has to cover a burst's gap; 4 steps does with margin. Lower needs the game to step evenly (its
  logic thread paced by its own clock), not a viewer change.

### Each step's own moment, and the moment past the newest step (2026-12-17)

- **Step times** (FM3 `live_camera.cpp`, default on, `FM3_LIVE_STEPTIME=0` off): the tick stream's camera and cars
  carried the host time each step was *sent* at: 2.5-3.06 ms apart (p5-p95), only 5 % within 0.05 ms of 1/360 s,
  because the steps reach the stream in bursts. Now a step clock: +1/360 s a step, pulled 0.2 % a step towards the host
  clock, started again after a gap over 50 ms. Recorded: 100 % of steps 2.776 ms apart.
- **Extrapolation** (world_view.gd `_extrap`, FM3Live `around()`; default on for the tick stream, `FM3_LIVE_EXTRAP=<ms>`,
  15, `0` off): a moment past the newest step carries the last two steps' motion on (camera, cars, wheels) instead of
  holding the newest. Error of that, measured on a recorded race (every car, 10 ms ahead): with the send times
  median 1.96 cm, p95 4.2, p99 8.0 cm; **with the step times median 0.04 cm, p95 0.09, p99 0.14-0.33 cm** (15 ms:
  0.07 / 0.18 cm; a crash's sudden stop: up to ~0.3-0.5 m for that one moment).
- **So the delay drops** (default with the extrapolation on: **0 steps, no smoothing, 2.0 ms behind**; 4 steps without):

  | run (60 s each, test grid race) | shown behind | camera step jitter p95 | car shake median / p95 | body turn change p95 / p99 |
  |---|---|---|---|---|
  | 4 steps, send times (before today) | 14.5 ms | 9.7 % | 0.07 / 0.25 cm | 0.088 / 0.351 deg (drawn rows) |
  | 4 steps, step times | 14.5 ms | 8.8 % | 0.06 / 0.22 cm | 0.012 / 0.055 deg |
  | 1 step + extrapolation, step times | 6.2 ms | 7.4-7.7 % | 0.06 / 0.23 cm | 0.011 / 0.031-0.037 deg |
  | **0 steps, no smoothing + extrapolation (default)** | **2.0 ms** | **7.9-8.0 %** | 0.06-0.07 / 0.22 cm | **0.011 / 0.040 deg** |
  | 0 steps, smoothed | 3.4 ms | 7.3 %, 0.5 % frozen frames | 0.06 / 0.23 cm | 0.011 / 0.034 deg |

- FM3Live (the project's own Godot build) extrapolates the same once rebuilt (`extrap_ms()` marks such a build); an
  older build does not sample while the extrapolation is on (GDScript does), so its delay is right either way.
- **In-car** (`live_smooth.ps1 -Cameras 2`, the same race, 60 s): this morning's setting (drawn rows, send times, 4 steps,
  no extrapolation: `FM3_LIVE_EXTRAP=0;FM3_LIVE_PHYSROT=0;FM3_LIVE_STEPTIME=0`) against today's defaults:

  | in-car | shown behind | camera step jitter p95 | car shake median / p95 | body turn change p95 / p99 |
  |---|---|---|---|---|
  | this morning | 14.5 ms | 6.3 % | 0.14 / 0.49 cm | 0.060 / 0.110 deg |
  | **now** | **2.0 ms** | 6.4 % | 0.15 / 0.52 cm | **0.009 / 0.022 deg** |

  (Both runs show ~1 % frozen frames, around the camera switches at the start: not from today's changes.)

### Cars the game does not draw (2026-12-17)

The stream sent each known car from its drawn body (car +0x10), every step since the tick stream; a car the game stops
drawing (culled: beyond the camera's visibility cell) gets a drawn matrix that is no longer one, and the stream
**forgot** it (`live: car X forgotten`, rate-limited in the log). On PGR3's London (imported, IMPORT-INGAME.md) six of
eight AI cars dropped out at one spot of the lap while they raced on. Now such a car is sent from its physics object
alone (`PhysOnly` in `src/hooks/live_camera.cpp`): the rotation at +5728 (third row negated, as drawn) and the position
+2544 plus the offset learnt while it was drawn (the median of the last 32). London race, 200 s: every car in the
stream on every step to the end (72,047 samples each), no forgotten car, largest step between samples 0.21 m (one 0.94 m
in a collision). Godot therefore keeps drawing the cars the game culls (behind the player, round a corner), moving.

### Shown at the moment it is seen: a lead (2026-12-17)

A frame reaches the screen about one viewer frame after it is built (vsync off, 120-140 fps: 7-8 ms). `FM3_LIVE_LEAD=<ms>`
(world_view.gd `_live_lead`, **default 6**) moves the moment shown that much later, past the newest step, and the
extrapolation carries cars and camera there: "shown -4.0 ms behind" (2 ms behind before). Two things made it steady:
- **the cap** (`FM3_LIVE_EXTRAP`, 15 -> **30 ms**): with the lead the moment shown is often more than 15 ms past the newest
  step when steps arrive in a burst; held at the cap it stood, then jumped (8 ms lead: camera step jitter p95 19-20 %);
- **the span** (`FM3_LIVE_EXTRAP_SPAN=<steps>`, **default 8**): the motion carried on is that over the last 8 steps, not
  the last two's (one uneven step set the direction for the whole stretch).

Chase view, 60 s each (one boot each):

| lead / span / cap | shown | camera step jitter p95 | car shake median / p95 | body turn change p95 / p99 |
|---|---|---|---|---|
| 0 / 1 / 15 (this morning's) | 2.0 ms behind | 6.9-7.2 % | 0.06 / 0.23-0.27 cm | 0.010-0.011 / 0.025 deg |
| 8 / 1 / 15 | 6 ms ahead | 19.9 % | 0.07 / 0.29 cm | 0.019 / 0.109 deg |
| 8 / 8 / 15 | 6 ms ahead | 19.3 % | 0.07 / 0.38 cm | 0.018 / 0.087 deg |
| 4 / 8 / 15 | 2 ms ahead | 7.7 % | 0.07 / 0.30 cm | 0.012 / 0.029 deg |
| 8 / 8 / 30 | 6 ms ahead | 7.2 % | 0.07 / 0.44 cm | 0.013 / 0.031 deg |
| **6 / 8 / 30 (default)** | **4 ms ahead** | **7.1 %** | 0.06 / 0.34 cm | 0.012 / 0.029 deg |

In-car (`-Cameras 2`): default 4 ms ahead, camera p95 5.1 %, shake 0.13 / 0.60 cm, body 0.0087 / 0.0180 deg; this
morning's 2 ms behind, 5.2 %, 0.14 / 0.58 cm, 0.0081 / 0.0177 deg. The prediction's error, every car of a recorded race
(London, 200 s, step times), median / p95 / p99: 10 ms ahead with the span of 8 0.013 / 0.14 / 0.33 cm, 15 ms 0.022 /
0.25 / 0.59 cm, 20 ms 0.030 / 0.38 / 0.93 cm; a crash's worst moment 20 ms ahead 0.94 m (6.8 m with a span of 1).
`FM3_LIVE_LEAD=0;FM3_LIVE_EXTRAP_SPAN=1;FM3_LIVE_EXTRAP=15`: this morning's behaviour.

### The post-race "car shake" is the metric (2026-12-17 night)

The ~9.5 cm car shake after the finish (PLAN-NEXT item 5) is the car driving past the post-race camera, which stands
still (live_smooth.ps1 -Seconds 330 through the finish, CrownJewel test grid, chase view: after 140 s the camera does
not move on 23-55 % of frames and the car-to-camera offset changes by its own 10-16 cm a frame at 38 m/s and 240 fps).
Measured as what the eye judges, the change of that per-frame offset change (`live_smoothness.py` "car motion change",
new): after the finish median 0.06-0.09 cm, p95 0.29-0.46, p99 0.72-1.48 cm, while racing 0.02-0.04 / 0.34-0.65 /
0.79-1.74 cm: as steady. Nothing to fix.

**2026-12-18 night: car interiors and the cockpit roof.** Seen from the chase camera our RSX's seats showed through the
rear window: `CABIN_K` (the exterior model's own cabin) 0.5 -> 0.3, measured on one frozen game picture per track (Road
Atlanta rear window p90 28.0 -> 22.3, game 23.3; Sebring |diff| 5.0 -> 4.07, p90 34.0 -> 25.0, game 24.4). In-car (RB five
times from the Free Play start: hood, bumper, chase, far chase, cockpit) the RSX's roof lining came out a flat 4 where the
game's is 15, but only in the stock Godot the test scripts start (`Godot_v4.7.2-stable_win64_console.exe`: no FM3Cabin
class, so COCKPIT_MODE 3); the CR-X's flat lining fits there (15.7 / 16.1), and with our build (`-GodotExe
<abs>\Godot_libhost.exe`, mode 6, as play-godot.cmd) the RSX's roof is 13.8 / 13.7 and the dash 73 / 73. **Cabin
comparisons need `-GodotExe ...Godot_libhost.exe`.** (`FM3_HEADLINER_FLAT=0`, the textured lining, is wrong on the CR-X:
roof 73 vs 16.) Left with our build: the centre vents 75 vs 102, the left pillar 26.5 vs 33.3.
Since then `live_track.ps1` and `live_compare.ps1` start the viewer with `Godot_libhost.exe` when it is there
(`FM3_STOCK_GODOT=1`: the stock exe) and run compare.gd on the stock console exe. Numbers from before 2026-12-18 with the
stock exe (most chase / bumper tests) differ in the cockpit's light; outside it the two builds were not compared in one boot. (`live_compare.ps1` alone defaults to the
capture scene ladera.gltf; `live_ab.ps1` passes crownjewel.gltf: compare like with like.) CABIN_K 0.3 on the CR-X career grid (live_ab, our build): bumper 12.8 -> 12.7, chase 12.8 -> 12.7 (g), in-car 7.7 both.

**2026-12-18 (day): the cockpit's digital dash and the paint booth in the live viewer.** A cockpit surface
`cockpit_<car>_cockpit_digital_gauge-*` takes the car's Anark dash (menus/anark_dash.gd: a 512 x 288 SubViewport, fed
each frame like the HUD: speed, rpm, redline, gear, place, laps, lap times) through its own UV0, x 0.73 (FM3_DASH_K);
only the player's is drawn (FM3_DASH_ALL=1 all, FM3_DASH=0 none). In-car test of a dash car:
`live_steer.ps1 -Index 23 -Gltf <abs>\roadatlanta.gltf -Steps 0 -CarSteps 12 -Views 5` (the ARX-02a; Free Play's index
23 = Road Atlanta since three FM4 venues joined the list; 5 presses of RB reach its in-car view). Booth files
(`user://booth/<car>.json`) paint the library car's parts (`_apply_booth`; they stay out of the body merge and the
livery step); FM3_BOOTH=0 off. DLC race tests that should race the player's car need `FM3_AI_PLAYER=1`.
