# Static world renderer: the track drawn by the GPU's own lists (design, 2026-12-12)

The user (2026-12-12): "you can do the biggest rewrite stuff now", eight days (to 2026-12-20). Goal: triple 7680 x 1440 at
360 Hz, i.e. 2.78 ms a frame from the CPU **and** from the GPU. One frame, two paths: what never moves goes through this
one, what moves (cars, crowd for now, HUD) and what must be sorted (glass, blended decals) stays with Godot. Both draw
into the same colour / depth buffers (4x MSAA), so they hide each other as before.

## What bounds the triple (measured first, 2026-12-12, `FM3_RES_TOGGLE=1`, `out/live/res_cj`)

The screens' 3D at full or a quarter of each side, flipped every 5 s in one CrownJewel race (hidden desktop):

| in-car | full | quarter |
|---|---|---|
| fps (frame) | 235 (4.26 ms) | 288 (3.47 ms) |
| the screens' GPU time | 2.77 ms | 0.92 ms |

**The GPU bounds the frame at 4.26 ms, the CPU follows at ~3.5 ms.** This corrects 2026-12-10 ("CPU-bound: the wait for the
GPU is 0.006 ms"): the wait sits in `vkQueuePresentKHR` (0.56 ms), as LIVE.md 2026-12-07 had already found; it is not the
desktop compositor. It explains why the merge and the levels of detail gained nothing: they saved CPU while the GPU was full.
So this path must take work off both: pixels and vertices for the GPU, draws / culling / submission for the CPU.

## The parts

1. **Data** (built at load, from the scene Godot has loaded): all opaque and cut-out track meshes in one vertex buffer and
   one index buffer, world space, cut into **chunks** of neighbouring triangles with one material and one visibility key.
   A chunk: bounding sphere and box, first index, count, material, layout mask, PVS set, class (opaque / cut-out, one- or
   two-sided).
2. **Materials**: a storage buffer, one record per material (recipe, texture numbers, scales, tints, flags), and **one array
   of all the textures** indexed from it (Godot 4.7's Vulkan driver requires non-uniform indexing already). So a material
   change is no longer a state change.
3. **Culling**: a compute pass per view writes the indirect draw commands of the visible chunks: frustum, layout, the
   game's PVS, then (measured one by one) back-facing chunks, too-small chunks, occlusion by the last frame's depth.
   Chunks are written front to back (coarse distance bins).
4. **Drawing**: one or two multi-draw-indirect calls per class inside Godot's own opaque pass, **after** Godot's opaque
   objects, so the cockpit and the cars reject the track behind them. A hook in `RenderForwardClustered` (our patch).
5. **Shading**: one GLSL shader for every recipe: fm3_baked + fm3_blend, the same formulas. The cars' shadow: Godot's
   directional shadow map, sampled only within the cars' shadow radius (the game draws none farther; Godot samples it for
   every pixel).
6. **Views**: the three screens, the live cube's faces, the mirrors, the single window, the exposure view: each runs 3 + 4.

Generic (no FM3 in it): 1, 3, 4 and the buffers of 2. FM3's: the recipes, the PVS / layout data.

## Rules

- Everything behind switches, flipped within one race: `FM3_STATIC=0` is today's path, per material family.
- A family moves over when its pictures match (offline and paused live pairs), and stays only if it is faster.
- Real-screen runs only when the user offers them; hidden runs for A/B.

## Log

- **2026-12-12 ~06:45: the core works.** `engine/modules/fm3live/fm3_static.*` (class FM3Static), `godot/static/*.glsl`, the Godot
  patch (counted indirect draws in RD and the render graph, `FM3StaticHooks` in the opaque pass,
  `VK_KHR_draw_indirect_count`, the non-uniform indexing feature asked for), `world_view.gd _static_build` (`FM3_STATIC=1`,
  `FM3_STATIC_TOGGLE=1` same-boot A/B, `FM3_STATIC_CUT=0` without the cut-outs, `FM3_STATIC_DEFS` shader test switches,
  `FM3_STATIC_CHUNK`). CrownJewel: 3,530 solid meshes -> 15,216 chunks of 128 triangles in 15 classes, 815 textures in one
  table, 120 MB of buffers, built in ~1 s at load; culling 0.015 ms GPU for all views.
  - Pictures against Godot's path: solid **0.0** offline (two views) and live (two paused pairs).
  - **Live triple, same boot (`sw_live1`, solid only, with the profiler): +8.6 % median** (n 82; in-car 204 -> 226), draws
    4,153 -> 2,444, the screens' CPU 1.10 -> 0.88 ms.
  - **Cut-outs** (fences, trees, seats): Godot drew them blended, back to front by group, without depth writes: every hidden
    layer shaded, and far trees painted over near ones (the 1 km groups sort wrongly). Here: alpha to coverage with depth,
    near to far, as the game (alpha to mask). Offline 360 -> 400 fps (+11 %), the transparent pass 0.39 -> 0.09 ms; picture
    0.8 apart, all of it the trees / seats now in the right order.
  - No difference: chunk size (32 to 4,096 triangles), the per-pixel texture index, a depth prepass of its own.
  - Found on the way: every offline triple before today lit the track twice (its cameras saw both suns): fixed.
- **~07:15: cut-outs live, the blended family in.** Live triple, same boot (`sw_live2`, solid + cut-outs, no profiler): **+14.6 %
  median (mean +19.2 %, n 81)**, in-car 264 -> 304 fps, draws 3,440 -> 1,121, the screens' CPU 1.03 -> 0.53 ms; paused pairs
  0.1 (the trees' order). The blended decals and grass (road lines, edges, grass cards: fixed slots in the list, so their
  order holds; 1,024-triangle chunks): picture 0.0 against Godot's blending, offline 398.6 -> 402.0 fps. With the
  compacted scene (in-car 235 before it, another boot) the morning's total is ~235 -> ~304 in-car.
- **~07:20: what bounds it now, and the sky.** The resolution test on the new path (`sw_res`, live in-car): full 305 fps, a quarter
  resolution **407 fps**: the CPU's side of a frame is 2.46 ms (3.47 this morning), under the 2.78 ms of 360 Hz. The GPU is the
  one limit left. Offline, where a 2.43 ms frame goes: the track's texture reads 0.40 ms (16x filtering 0.14 of it), its
  triangles 0.28, its arithmetic 0.13, everything else 1.63. **The sky dome** (Godot painted it over all three screens before
  the track covered most of it) now goes last in the static path (class 4, kept on each view's camera): picture 0.0,
  offline +5.2 % in both views (446 -> 469, 414 -> 436 fps).
- The screen copy for the car glass no longer builds its blurred mip chain (our patch; nothing read it;
  `FM3_GD_SCREEN_MIPS=1` as upstream).
- **~07:35: the 3D crowd in the path** (`people_*.glsl`, `_static_people`; `FM3_STATIC_CROWD=0` Godot's MultiMeshes,
  `FM3_STATIC_CROWD_LOD=mid` one level): every person tested per view, posed in the vertex shader as before (the cheering
  decided once a person in the culling pass), three levels of detail by height on screen (full from 220 px, middle from 60,
  simple below; before: the middle one for all). Picture 0.0; offline 436 -> 444 (one level) / 438 (three) fps of the 484
  without any crowd: in that view the people fill the near stand behind its wall, hidden but posed. Next: occlusion.
- **~08:30: occlusion.** (a) Against the last frame's depth, reduced from the MSAA buffer: up to half of the chunks fall out,
  picture 0.0, but reading the MSAA depth back costs ~0.3 ms a frame for the three screens (439 -> 409 fps); refreshed every 6
  frames +6 % offline, but up to 20 ms old: things would pop in at speed. Dropped. (b) **This frame's occluders** (kept, default
  on; `FM3_STATIC_OCCL=0` off, `FM3_STATIC_OCCL_TOGGLE=1` same-boot A/B): the solid meshes' triangles of at least 1 m2
  (`FM3_STATIC_OCC_AREA`) in chunks of their own, culled, drawn depth-only at 1/8 of the view a side (no MSAA), reduced to the
  farthest of each 3 x 3 and of 8 x 8 of those; chunks and people tested against it (`occlusion.glsl`). Always the frame's own
  camera, so nothing is late. Offline 444 -> 469 and 474 -> 484 fps, picture 0.0 in both views. Occluders from 4 / 20 m2:
  less; from 0.5 / 0.2 / 0.05 m2: the same as 1; chunks of 32 / 64 triangles instead of 128: slower.
- Every track rebuilt with the compacted vertices (`build_all12.ps1`).
- The car glass reads the resolved picture itself instead of a full-size copy of it (our patch, with MSAA only;
  `FM3_GD_SCREEN_COPY=1` as upstream).
- **~08:45: every track, both paths** (`out/live/alltracks2`, two driver's-eye cameras each, single 2560 x 1440, exposure off):
  no track fails; 33 of 41 pictures within 2. The larger ones looked at: Maple Valley 5-6 and Road America 3.4 (trees in the
  right order now), New York 4 (Godot's path drew the buildings' sun shadow on the road offline; the game draws only the
  cars'), Amalfi 3.2 and Autopark 4.2 (a house there twice in one place; seats in order). Speed, the first 22 runs (the rest ran beside a live
  race by mistake: void): +12 to +91 % on one screen, median +41 %.
- **Doubles:** the tracks hold surfaces twice in one place (parked cars, tyre walls, flags in two colours: CrownJewel 16,664
  triangles within one layout). Which one showed was the drawing order; the GPU's lists have none within a distance bin, so
  they would flicker: each node now gets a rank above the earlier nodes it shares triangles with and lies that many
  1e-6 steps nearer (`fm3_static.cpp` "Doubles"); the last in the file wins, as in the game.
- **~09:30: three live triple races, old / new in one boot** (`out/live/l3_*`, everything in, exposure on): CrownJewel +18.5 %
  median (n 80; it ran beside other GPU work by mistake), **Nordschleife +24.2 %** (n 82; in-car draws 6,193 -> 899), **Le Mans
  +15.1 %** (n 80). Build time at load: 1-4 s, 120-620 MB of buffers. Found by the paused pairs: a glTF colour factor (the
  Nordschleife's kerbs, tents, caravans: 0.6, 0.8) reached the new shader unconverted, 1.33x too bright: a Color set on a
  vec4 uniform arrives in linear light in Godot's shaders; fixed, offline at the same camera 0.9, trees and people only.
- **Who waits for whom, measured** (`FM3_RD_TIMES=1`, new in the Vulkan driver patch: every 5 s the CPU's time in fence /
  acquire / submit / present): a live CrownJewel race, 2.9-3.4 ms a frame, 1.2-1.5 ms of it in `vkQueuePresentKHR`; at a
  quarter of the resolution 2.0-2.4 ms with ~0.6 in present. With the present on its own thread (`FM3_GD_PRESENT_THREAD=1`,
  `FM3_PTHREAD_TOGGLE=1`, one boot, n 70) the wait moves to the fence (0.7 + 0.45): +1.4 %, off stays the default. So the
  CPU has ~1.5-1.9 ms of its own work a frame and the GPU is the limit.
- **~10:00: every track again with the colour fix** (`out/live/alltracks3`, 42 pictures): none worse than before, 36 within 2,
  the rest as explained above; no errors. Single 2560 x 1440, all runs alone on the GPU: every track faster, +12 % at least,
  **median +47 %**, the Nordschleife 360 -> 1,085 and 1,029 fps (3x).
- **~10:40: against the game's own frozen picture** (`live_track.ps1`, old and new path in one boot; mean over r g b): Le Mans 25.0 old /
  25.2 new, Nordschleife 16.4 / 16.0, New York 24.5 / 23.7, Maple Valley 25.4 / 25.0. Layouts switched while running (Le Mans, New
  York, CrownJewel): right. Found on the way, not from this path: **a driver beside the car** (New York's grid, Le Mans in a
  race): `_surface_arrays` (2026-12-08) returns the mesh's kept arrays and `_attach_driver` shifted them in place, so every further
  car's driver sat off by the sum of the earlier shifts (the 12-09 "driver floated beside a car" was this); the loose parts'
  index lists had the same flaw (a car merged again after losing a part could be built from the lost part only). Fixed with copies.
- **~12:00: Le Mans' black trees and horizon (exporter, both paths): the frozen race picture 23.1 -> 14.3 against the game.** Found by
  freezing the game in mid-race with its own drawing on (`live_track.ps1 -FreezeAfter 118`, `FM3_AI_PLAYER=1`; a variant may
  name its own scene: `LT_GLTF=<file>`):
  1. **The lightmap atlases fill in parallel**, so "the largest atlas id <= the entry's" was wrong for 50-370 entries a track: 50-190 of
     them read an empty place (black), the others another object's light. `fm3_tex.stx_assign` follows each atlas's own
     sequence of tiles (and its picture): on all 23 tracks every filled tile now has its entry, nearly none is black
     (Le Mans 119 -> 0, Laguna Seca 187 -> 1, Nurburgring GP 210 -> 1). `FM3_EXPORT_ATLAS=0`: as before.
  2. **A model no layout places was drawn for good at the origin** (its instances left out as farther levels of detail: Le Mans 191
     files), among them the horizon cards BGmatte, a black wall across the track. Now left out (`FM3_EXPORT_UNPLACED=1`: as
     before). World-space pieces all stand at (0, 0, 0): their near model is looked for by the same switch distances.
  3. **Horizon cards** (Le Mans' BGmatte, Amalfi's Matte): the game swaps a dummy under the ground for the card beyond 440-900 m:
     extras `fm3_beyond`, hidden by the viewer while nearer (`_beyond_update`). Their shader (diff_opac_2_nolm) writes the
     texture straight out: exported as the vertex light that gives 1.
- **~12:00: cut-outs as the Xbox covers them.** On the triple's side screens whole woods were see-through (both paths): Godot's alpha
  antialiasing edge has its threshold at full opacity, so where a texture is magnified an opaque texel covers half of the
  samples or fewer. Now the alpha itself is the coverage, without a cut (the 360's alpha to mask; `FM3_STATIC_DEFS=A2C_EDGE`: the old).
  Against the game's frozen pictures (mean over r g b): Catalunya 17.6 vs 18.0 (edge at the cut) / 17.8 (with the cut's test),
  Laguna Seca 16.5 vs 16.7 (old), Le Mans 13.6 vs 13.8 (old); the catch fences are a fine mesh as in the game, not black dots.
- **The mirrors see to the horizon** (the sky was missing: `MIRROR_FAR` 300 m, from when distance cost draws; Godot's own path keeps it).
- **The static path is on by default** with our Godot build (`FM3_STATIC=0` off). It takes every track mesh of every track; the cube's
  hybrid merge then finds nothing to do.
- Every track rebuilt with the exporter fixes (`work/backup-2026-11-29/build_all13.ps1`, 38 min).
- **~12:15: road lines drawn nearer by 0.15 %** (`draw_vert.glsl`): the game draws its rdline_* materials with a polygon offset (the capture:
  those 8 draws alone), Amalfi's lines lie within 1 mm of the road: its solid edge lines were dashed.
- **~12:40: Catalunya's kerbs and grass (exporter), the sky's seams.** `shldr_blnd_spec_2` read its two UV pairs swapped: kerb stripes of
  2.1 m for the game's 1.0 m and a light running off (Catalunya, Suzuka, Le Mans, Autopark); every recipe's lightmap pair now
  checked against all meshes of all tracks (scratchpad famlm.py: within 0..1 everywhere). One-texel lights (decals, grass
  tufts): **they are in the track's first atlas, in its right-hand column** (the "source not found" of 2026-12-03); those without
  one take the shade map's value. The sky panels' UVs are kept half a texel inside (a hairline down the sky at each seam).
  Shaders still without a recipe of their own are single-texture ones or tiny (list: scratchpad norecipe, 2026-12-12).
- **~12:50: five more shaders of the game read from its files** (found by the tour of every track in mid-race): the GP's run-off asphalt
  (shldr_*_vclr_rndm: gain 0.7 x vertex colour x skid marks; it was near white), **Motegi's oval** (road_blnd_spec_2: tint 0.16; the
  bare grain before), RoadAmerica's shoulders (shldr_road_blnd_2), Amalfi's and Silverstone's verges (shldr_blnd_uv2_spec_3), CrownJewel's
  rumble strips (shldr_blnd_2uv_spec_vclr_3); vertex tints of *_vert_1 (Maple Valley's concrete walls white for tan) and the
  vertex light of diff_*nolm_vclr_1 (CrownJewel's and Autopark's grandstands). Blend modes 24 (rndm) and 25 (vclr2uv) in both paths.
- **~13:40: two Free Play tracks were never built**: TestTrackinfield is the game's **Sidewinder**, PhysicsTrack its **Benchmark** (skipped as
  test tracks since 2026-11). Now in build_all13; the Benchmark's three own shaders read (blend modes 26 skid4, 27 vclrmix,
  terr_2_blnd_spec_vclr_3). clr_0 (cables, wires, some roofs): the plain unlit colour of the material, as a 4 x 4 texture. What still has no
  recipe: water, glowing signs, a few rocks (ranked by area: the largest is under 0.02 km2).
- **~13:50: 360 fps in-car on the triple (hidden), the goal of 2.78 ms, for the first time** (`out/live/span_cj`, CrownJewel race, full
  resolution, non-PGO DLL: in-car 360 median, outside 427; the next boot 386 / 426; this morning ~305, at the start of the rewrite 235).
  What came on top since the morning: the cut-outs' coverage without Godot's edge formula (`cow` / `cov` runs; fewer discards, more depth).
  `FM3_RD_TIMES=1` now also prints **the GPU's span a frame**: 1.5 ms busy, 0.6 idle until the next frame: the CPU waits 0.45 ms in
  the present. With the present on its own thread (`FM3_PTHREAD_TOGGLE=1`, one boot, n 69) **+3.6 %**, on by default for the triple
  now; the gap stays 0.45 ms (the copy to the hidden desktop: other on real screens). The game's own frames cost
  0.5 ms of GPU at 60 Hz (3 %): nothing left there.
- **~14:10: the game's bloom and final pass in the engine** (`FM3Post`: `fm3_post.*`, `godot/static/post_*.glsl`; `FM3_POST=0`: the canvas
  pass as before, `FM3_POST_BLOOM=0` without bloom). Read whole from a mid-race Motegi capture (`capconsts.ps1 -Drive -Freeze 60`
  without `-Vc`: with it the log stops at its size cap before the post passes) and `hlsldump.ps1`: the scene averaged to 320 x 192;
  bright = max(scene x tone + boost + last frame's bloom x 60 bloomPersist - 1/255 - bloomCutoff, 0) x bloomScale; four more levels
  at half the size each, 7 taps (0.1616, 0.1579, 0.1426, 0.1187 at 0, 1.5, 3.5, 5.5) down then across; the bloom = a fifth of each of
  the five; final = desat(scene + bloom) x tone(luminance) + boost, then the display table. The exporter writes Tone 'bloom'
  [bloomCutoff, bloomScale, bloomPersist] (a setting written twice: the last counts). It replaces Godot's tonemapper for the views
  it is told (a hook in our patch), so it reads the scene before the 8-bit clip: the blend shaders' `out_max` is 64 with it. The
  scene's luminance comes from the same pass: the measuring view (a whole scene render 20 times a second) is gone. Offline,
  CrownJewel: triple 523 (canvas pass) / 526 (no bloom) / 512 fps (bloom), single 1439 / 1482 / 1450.
- **Our scene is the game's** (`live_track.ps1 -Probe`: the frozen game's scene / 4, its bloom and its white point; ours with
  `FM3_POST_VIEW=2 / 3`): Motegi in mid-race, region by region within 0.01, means 0.363 / 0.350. The picture differed by 45 all the same:
  **that boot's exposure was stuck at its brightest** (W 0.520 for 37 s of driving, the scene's mean 0.31-0.40, `tools/research/lumdrive.ps1`
  + `.py`: W and the scene's mean in every shot). Other boots adapt as we do, through Motegi's tunnel too. 3 of 7 boots were stuck: perhaps a NaN in
  the luminance pass's feedback (the recomp's half-float scene can hold one, the Xbox's formats cannot); `-Probe` tells (g8).
- **~17:30: the tour of all 24 environments, and the final pass's tint.** The game frozen mid-race against ours, in-car, mean |diff| r 12-22
  (the HUD and dials included); our W within a few percent of the game's everywhere (`probe_read`: e.g. Fujimi 0.791 / 0.811, Sebring
  0.887 / 0.888, Suzuka 1.074 / 1.078). Found by it: the final pass multiplies the desaturated colour by TrackSettings **DesatPostMod**
  (its pc2; pc1 = DesatLuminosity, pc0 = the desaturation): Tsukuba blue 1.08, the GP 1.03, Sebring 1.03 / 1.02 / 1, Catalunya,
  RoadAtlanta, Silverstone, SunsetInfield; the rest 1. The whole pass recomputed from the game's own scene and bloom gives its picture
  within 1.2-1.75 levels. Tone 'tint' / 'luma', `FM3Post.set_tint` (`FM3_NO_TINT=1` off): Tsukuba's blue 15.8 -> 12.4.
  **Motegi, two healthy boots: 12.7 / 13.1**, the game's fresh mean (g9) 0.349, ours 0.351: bloom and exposure hold facing the sky. A stuck
  boot in between: g8 says neither mean nor L is NaN, so that guess was wrong; `-Probe` g9 now shows the mean itself.

## The sun in the cabin (2026-12-12 ~18:00)

The game lights the cabin through a shadow map of its own that earlier sessions missed (they found the 256 x 256 one of the other cars):
a 512 x 512 variance map (ps 80cd4a0d, ShaderSettings calls it `cockpit_shadowMapVariance`; format 16_16), drawn once a frame.
- **What casts** (a mid-race capture's draws #111-145 against the library car's surfaces, by order and index counts): the arms, the mirrors'
  housings, the cabin and the body parts seen from inside; **not** the steering wheel, the needles, the windows or the middle mirror.
- **The projection:** along the sun, centred on the car's origin, orthographic, radius 1.3165 m for the RSX (outside views 2.633), depth
  0 .. 1 over the diameter. The radius fits 1.0614 x the body's half diagonal / 2; taken so for every car.
- **The test** (ps 09716012, 1074f157, c57d2035, the same in all): w = saturate(n.l / 2 + 0.5)^2, S = smoothstep(w); four taps' mean of
  (depth, depth^2); p = v / (v + d^2) with v = variance + 0.001; vis = 1 - S (1 - p^2); then smoothstep(0.65 S + 0.25, 1, vis); the
  sun's factor = min(track light gate, max(that, MinShadowValue)).
- **The materials** (Media/Cars/ShaderSettings/Normal.xml + the car's shadersettings.xml -> `out/cars/cabin.json`, tools/fm3_cabin.py):
  MinShadowValue 0.25, but **1.5 for cockpit_plastic** (never shadowed); two highlights: CockpitDirectionalScalar x factor x (Amount
  (r.l)^Power + Amount2 (r.l)^Power2), cockpit_metal 0.093 / 40 + 0.36 / 5 (the silver trim). Gauge faces and needles: the same light mixed
  with max(SHDir w, MinDiffuse) by UseDiffuseInsteadOfSH, x GaugeEmissiveScale. The flat roof liner and pillars: no shadow, no track gate.
- **Ours:** `FM3Cabin` (engine/modules/fm3live: one draw into 1024 x 1024 R16G16, only when the sun turned > 0.11 deg in the car),
  fm3_cockpit_prt.gdshader mode 6, world_view.gd `_cabin_update`. `FM3_CABIN=0` the old light, `FM3_CABIN_MAP=0` without the map,
  `FM3_CABIN_SPEC=0` without the highlights.
- **Measured (~18:00-19:00), one frozen game picture each, in-car, new / old light:** Fujimi **12.5** / 15.9 (without the map 17.5), Road
  Atlanta **12.5** / 13.9 (15.0), Sebring **13.5** / 15.1, Suzuka 10.5 / 10.7. The shadow's edge crosses the steering wheel where the game's does.
- **The shader's terms against ours** (`live_track.ps1 -Cabin`: the game's cabin shaders edited to show their light, highlight and texture;
  ours with `FM3_CABIN_DBG=1..3`; `tools/research/cabin_terms.py`), Fujimi, mean light game / ours: plastic 0.510 / 0.510, bump plastics
  0.869 / 0.889, 0.338 / 0.336, 0.534 / 0.533, the wheel's leather 0.441 / 0.450, its highlight 0.043 / 0.054 (the game's is broken up by
  the leather's bump map, which we do not have: ours shows as a smooth streak). The dial faces are gauge_emissive (texture x 2).
- A `Read` trap: the ID picture's colours shift by a few levels under the windscreen; cabin_terms.py allows for it.

## Cut-outs, as each shader has them (2026-12-12 ~19:00)

White dots in dark trees (RoadAtlanta, left window). RB_COLORCONTROL in three captures, the pixel shaders named by hash (FNV-1a-64 of the
code as in static_shaders.cpp, against the tracks' .fxobj): FM3 draws its cut-outs with alpha to mask on **one** sample a pixel, threshold
1 - offset / 4: offsets 2222 = a plain test at half (bush, treecard, diff_spec_opac*, diff_opac_2, barr_shad ...), 3112 = whole from 0.75
(tree_*, chain_*, diff_opac_2_2sd / clampv), 3102 = the alpha itself (grass). Ours took the alpha for all of them. Now the exporter marks it
(`fm3_cov` 50 / 75, every track rebuilt), and the shader writes the **sample mask** itself (a shader module of its own: one that merely
names gl_SampleMask leaves it undefined on solid surfaces): no more dither dots of the card's alpha to coverage, the same speed. Godot's
reflection counted the mask as a colour output: patched (rendering_shader_container.cpp). `FM3_STATIC_DEFS=COV_PLAIN`: the alpha for all.
**The sky's hairline** was back between mips 0 and 1: the edge clamp now takes half a texel of the mip it reads.
- **Le Mans showed no picture in the tests (~19:10):** the viewer crashed in its first frames, a stack overflow (0xc00000fd in the Application
  log): `Godot_libhost.exe` had the linker's 1 MB stack, Godot's exe 8 MB. Now `/STACK:8388608` (build.cmd, which no longer copies the DLL over
  the installed one unless asked). The game's own exe reserves 16 MB: normal play was never affected. The viewer's log is now flushed at
  every print (project.godot `run/flush_stdout_on_print`): before, a crash or a kill lost its last lines and looked like a hang.

## The cockpit's third light, hoods and missing cars (2026-12-13 ~00:30)

**The tour of all 23 environments again** (in-car, the game frozen mid-race, mean |diff| r): Le Mans 9.5, Suzuka 10.5, Tsukuba 10.7, Road
America 11.4, Mugello 11.8, Fujimi 12.9, Nordschleife 13.2, Road Atlanta 13.2, Sebring 13.4, Catalunya 13.8, Silverstone 13.8, Sunset 13.9,
CrownJewel 14.4, Laguna 14.9, New York 15.1; the worst were the GP 17.4, Autopark 17.6, the test tracks 18.4 / 19.8, Amalfi 20.0, Maple
Valley 21.0 (Motegi 44.7: the game's exposure stuck again). The worst share one thing:
- **`SHCockpitDir`**, a third SH light on the cabin, fixed to the car (TrackSettings, with Theta / Phi in degrees): 8 tracks have one (Amalfi
  2.0, the GP / Physics / Infield 1.0, Maple Valley, Sunset Infield, Suzuka 0.5), we had none. Like the sun's: colour x (1.18 T0 - 2.04 v(d)),
  added inside the ambient's max; **d = (sin Theta cos Phi, -sin Phi, cos Theta cos Phi)** in car space (+z = the tail, +y up). Fitted from the
  game's own light (`live_track.ps1 -Cabin`, c1) against our transfer terms (`FM3_CABIN_DBG=4 / 5`): Physics z -2.08, T0 1.30, residual 0.193
  -> 0.004; Maple Valley (-180, -89) straight up; Suzuka (141, -30) within the fit's noise. `<track>_track.json` 'SHCockpit' dir / angles;
  `FM3_COCKPIT_SHDIR=0` off.
- **A merged cockpit had lost its heading:** the body merge bakes the parts as the car stood, so `inverse(MODEL_MATRIX)` was no longer car space:
  the sun came from the wrong side. `prt_rest` (an instance uniform, the car's axes at the merge) gives it back; `FM3_PRT_REST=0` off.
- **Same frozen pictures, before / heading / both:** Infield 18.4 / 18.3 / **13.6**, Physics 19.6 / 17.7 / **11.9**, GP 18.1 / 18.0 / **13.0**, Maple Valley
  19.5 / 18.9 / **14.8**, Amalfi 21.1 / 20.6 / **15.0**, Suzuka 10.8 / 10.7 / **8.5**.
- **White dots along the dash's edge** were not the cabin's: the car's own sunlit bonnet, 1.2 cm too high. The cockpit file holds every
  hood of the upgrade shop (hooda .. hoodq) and the library kept them all: 80 cars drew up to eight at once. The body's filter stopped at 'g', so 17 cars
  (Integra R, RX-7s, RX-8, MR2, Supra, Evo VI ...) also wore kits h .. z over the stock body, and five Vipers had lost their 'rollcage' to the 'e'.
  `fm3_car.kit_parts`: a lettered part beside an 'a' of its own is another choice. 90 cars rebuilt.
- **19 cars the library did not have** (two downloaded packs and part of a third that were never unpacked: Volvo 242, DeLorean, Pantera, LFA,
  SLS ...): the Volvo drove in most races as nothing. Now 529 cars; `fm3_cabin.py` takes several folders.
- **Autopark's black plants:** cacti (`tree_diff_opac_vclr_2_2sd_nofade`, stride 20) whose light is a vertex colour at byte 12 (uv at 16).
  `FM3_EXPORT_UNLIT=1` lists every mesh no baked light reaches.
- **Checked live on seven tracks (~01:00)**, one frozen picture each, without / with the light and heading fixes: Infield 16.5 / **11.6**, Autopark
  10.1 / **8.8**, Sunset Infield 13.0 / **10.4**, Nordschleife 12.4 / **9.6**, Fujimi 13.1 / **12.8**, Sebring 14.1 / **11.8**, Road Atlanta 9.3 /
  **8.9**. The dash's dots on the Infield 56 -> 4; every car has a model. (The HUD and the dials are in these numbers.)
- The library loads the player's car first, then the nearest: on the Nordschleife it came last and the race began without a cockpit.
- **Done 2026-12-13 (next section):** cones the field knocked over stood where the layout put them (moved props were not streamed): the Nordschleife's row across the
  start of the lap; the wheel leather's bump map; the dials' needles in frozen tests.

## Speed again, and the monitor (2026-12-13 ~03:30)

- **Hidden runs are faster while the monitor is off.** The same DLL, viewer, scene and view, the same picture (|diff| 0.02): 522 fps on
  12-12 at 14:08, 367 now; the single screen 1439 -> 988. Windows' power log (System, id 566): the display off 10:43-23:09 on 12-12; **the 360-386 fps in-car
  "goal reached" of 13:43 fell inside it**. With it on, the hidden triple races in-car at ~292 fps (8 races: 279-296, whatever is switched
  off: the final pass, the cabin, the cut-outs' masks, or 13:43's engine itself). The card's clocks are not the reason (`tools/research/gpuclk.py`:
  3.0 GHz, 98 % busy in both screens' runs); most likely the hidden window's present, ~0.3 ms a 2560 x 1440 frame, 0.8 ms the triple: not tested by
  switching the monitor. So: compare only runs of one display state, and only real exclusive fullscreen tells whether 360 is reached.
- What the 12-12 evening's features cost on the triple, by the GPU's span: the final pass ~0.13 ms, the cut-outs ~0.1, the cabin ~0.06 (one race each).
- **PGO build installed** (trained on a triple in-car race): one screen in-car 460 / 463 against 442.5 / 438.5 fps median (+5 %), triple no difference
  (279 / 295 against 292 / 291: the GPU bounds it). `..\godot_pgo.dll`; the 12-08 one kept as `..\godot_pgo_installed_1208.dll`, the same sources without
  PGO as `..\godot_cov.dll`.
- Video memory (`FM3_VRAM_LOG=1`, triple, offline): CrownJewel 3.7 GB, the Nordschleife 5.1 GB. Flicker (six pictures 4 cm apart, Road Atlanta, the second difference in
  time): the cut-outs' masks 5.59, the plain alpha 5.56: the same. Autopark's cacti are green.

## Things that move: loose objects, flags, wheels, signs (2026-12-13 ~08:00-10:30)

The user: the cones first, "there's maybe different physics objects on other tracks too".

- **Loose objects** (FM3-FORMATS.md "Physics props"): every type of CollObjects.xml with the game's own models (the `.pvs`'s movable
  instances name them: no more guessed marker numbers; Catalunya's 133 barriers, LeMans' 92 cylinders and 37 markers and the turn
  boxes are drawn for the first time). The game streams each moved object ("FM3O", FM3-ReGPU 3e1c6ca); `fm3_props.gd` takes a hit
  object's copy out of its shared mesh and moves it on the cars' clock. Checked on the Infield, the world frozen just after a hit: the
  cone tumbles in the same pose in both pictures. Tools: `tools/live/props_test.ps1` (drive into them, record), `live_props.py`,
  `live_props_replay.py` (the record played to a viewer, no game); `live_track.ps1` with `LT_THROTTLE=1`, `LT_STEER=<x>`,
  `LT_HIT=<s>`: freeze that long after the first hit. Their light: `fm3_rtlit.gdshader` (the game's formula, the sun's highlight too;
  unlit before, too bright away from the sun).
- **Flags, flagpoles, Ferris wheels** stood still and were lit by Godot (the material tables with vertex shader parameters were not
  read: fm3_track `vparams`). Now the game's own vertex and pixel shaders, translated into Godot code when a track is exported
  (`fm3_ucode2gd.py`: symbolic, constants folded; `fm3_anim.py`; the generated code lies in `out/world/anim/`, never in git), each flag
  with its phase (data_x) and its distance levels. Suzuka 131, LeMans 411 instances; cost on Suzuka's grid, triple, offline: 544 ->
  535 fps. `FM3_ANIM=0`: none; exporter `FM3_EXPORT_ANIM=0`: still, as before.
- **Signs** (anim_diff_scroll*, anim_diff_filmstrip*: 24 in New York, Suzuka's screen): scrolled or stepped as the game's shaders do,
  with their glow (`fm3_sign.gdshader`; drawn by Godot, not the static world). `FM3_SIGNS=0`: still. Left: anim_diff_instanceuv_glow_1
  (Autopark's drag tree: which lamp is lit comes from the game).
- Every track rebuilt (`work/build_all5.ps1`).

## The textures, highlights and reflections as the game has them (2026-12-13, afternoon)

Found by freezing the race at 1440p and looking at what differs most (`work/lt_hl.ps1`, `tour14.ps1`, crops). Mean |diff| of the whole
picture with the HUD in it: Catalunya 5.4-7.5, Le Mans 6.4, Silverstone 7.4-8.5, Sebring 7.4-9.5 (10.7 that morning). The game's
picture lies 1 px up-left of ours at 2560 (Direct3D 9's half pixel): `compare.gd --half-pixel` lines them up.

- **The sun's highlight of every track shader** (`tools/fm3_spec.py`), read from the shaders' own code run in numbers: of the base
  texture (`highlight`: walls, tyres, rails, signs), of the mixed layers' alphas or a specular texture (`highlight2`: verges, terrain,
  fences, glazing), with the track's road settings (`highlight_road`: the road's lines, skidded shoulders, the road's edges; two
  overlay shaders have no skid part). Drawn in `draw_frag.glsl` (`sun_highlight*`, tint2.z = kind) and `fm3_glass.gdshaderinc`.
  Sebring's verge 126/135/80 -> 131/140/86 against 132/142/85; its yellow line was brown, now the game's pale yellow.
  `FM3_HIGHLIGHT=0` none, `=1` the first kind only; exporter `FM3_EXPORT_SPEC`.
- **The game's own texture levels** (`fm3_tex.bc_of`, a `.bct` beside each PNG, loaded by `world_view.gd _load_bct`, `FM3_BCT=0` off):
  its mips get ~2 levels darker each (a rounding of its tool: -17 at the smallest), keep their one-bit alpha (thin grass, fences), and
  the lightmaps stop at 5 levels; ours were made from the PNG. No PNG decoding or second compression either: Sebring loads in 3.8 s
  (9.2), the blend recipes' textures are compressed too. Needs our engine (BC1 with its alpha, BC4 read as grey: the patch file).
- **Texture coordinates from the shaders' code** (`fm3_trackshader.uv_bytes`): 136 grass meshes on Sebring (1,675 on Le Mans) had the
  whole texture squeezed flat into every tuft, and their light from a wrong place. The exporter now takes the bytes the shader
  fetches (`FM3_EXPORT_UVCODE=0`: the old rules) and prints where a recipe's differ.
- **Grass by coverage**, not blended (`FM3_GRASS_BLEND=1`): cards over each other cover the same samples; blended they added up to
  dark streaks.
- **Cut-outs**: the alpha is the coverage (`COV_STEPS`: the console's dither), with the factor each vertex shader puts on it (trees
  by angle and distance, chain fences: `fade_factor`). The thresholds of the 12-12 section hold without MSAA only.
- **Standing spectators** were deformed since 12-12 (the first group's bone count used for all); the crowd has five levels now
  (`fm3_spectators.py` levels 2, 3, 5, 6, cards from 5 px): the aerial view 356 -> 391 fps.
- **The cars' reflections**: which cube a car reads was painted onto the game's own cars (`work/cubeprobe.ps1`, the paint's pixel
  shader edited live: `BoolConstant(pb, 130)`): **in the race every car reads the track's fixed cube (staticcarcubemap), the player's
  too in the cockpit view**. Our lookup negated x where the game's world has z negated: all fixed-cube reflections were turned by
  180 degrees, building windows included. The live cube is neither read nor drawn in the cockpit view now
  (`FM3_AI_LIVE=1;FM3_INCAR_CUBE=1`: as before). A red door 67/5/8 -> 79/11/15, the game 83/9/14.
- **Chrome and rims** (`fm3_chrome.gdshader`, `fm3_carsolid.gdshader` rim; shaders_v11 containers 63 / 119): the game's formulas;
  `tools/fm3_car_chrome.py` once per PC writes the 11 cars that change them. The cars ahead are lower-detail models without
  chrome in the game; ours keep full detail. `FM3_CHROME=0` / `=1` (chrome only).
- **Broken lamps**: where a car's damage table has an amount, its lamps and lenses take `damagelights_lod0` (the lamp's own pixel
  shader, container 95 / 96): `tools/fm3_car_damage_tex.py` writes them. FM3 now sends the damage tables without stage B too.
- Loose objects' models had their z the wrong way round (brake boards showed their backs).
- Normals interpolated inside the triangle (centroid, engine patch): most of the white specks on panel edges gone.
- **Lessons**: a track built without `fm3_pvs_cells.py` keeps old visibility cells and loses objects (Catalunya's tyre stacks): part of
  `build_track.ps1` now, the viewer refuses cells that name under 99 % of its nodes. A `varying` written in `vertex()` may not be
  written again in `fragment()`: the whole shader fails and draws white. A shader container's hash in ReGPU: FNV-1a 64 over its
  words but the last three, little-endian, xor 1 for pixel shaders.

### The evening's finds and the speed (2026-12-13)

- **Speed with all of the above**: Suzuka, live triple in the car, hidden, monitor on: **380 and 378 fps** (two boots). 364 with the
  live reflection cube kept, 348.5 with the old textures, highlights and blended grass as well.
- **The blend masks' channels** were taken as alpha or red everywhere; each recipe's shader says which one it reads
  (blue for the five-layer verges, red for the palette props, alpha for one road line). `work/chan.py` lists them per recipe.
- **Thin textures** (a side of 16 texels or less) do not start at the tile's origin but at (0,16) / (16,0) in the console's shared
  page: signs, poles and lamps had a neighbour's pixels (`fm3_tex.decode_stx`).
- Four more recipes: terr_blnd_spec_4, diff_2clr_spec_2, diff_refl_3, diff_spec_refl_glow_3. Still without one: diff_opac_glow_2,
  diff_opac_refl_3, rdedg_ovly_blur_4.
- **CrownJewel's road was white** for half a day: its grain's mean was read from a compressed image (decompress before
  `get_pixel`). Look at every track after a change to the texture loading.
- **Cars' optional wings and skirts**: a kit group whose file has no stock ('a') variant is an option; three cars wore one.
- **Blurred wheels** (over ~4-14 m/s) are cut-out textures: the chrome rule must not take them. A frozen game has no speed, so ours
  showed still wheels there: `FM3_BLUR_TEST=1` (0: still) sets it, `lt_hl.ps1` uses it in the race.
- The game hides single far objects by visibility (Fujimi's hill), ours whole groups: seen, not changed.
- **The spectators' shirts**: a person's record names its figure and class, not which of the two outfits. The game's choice is the
  same on every boot, and does not follow from the record, the index or a count's parity (ten people read off New York's frames;
  `work/crowdlab.py` writes the numbers on a frame). Ours is our own alternation.

## The sun's glare and the buildings' own reflections (2026-12-13, ~19:00-22:00)

**The glare** (towards the sun the game's picture whites out with rays; ours had nothing: since 12-12 the exporter dropped the glow
with the models no layout places). Read from the game's code and its constants, no value fitted:

- The layout's `.pvs` lists SKY_Sun* (a sphere, radius 33) and SKY_SunFlare* (a quad of 1847 units with the rays' texture, 512 x 512)
  among its movable instances, behind the cones: their places round the camera (TrackSettings' SkyboxHeightOffset added to y) and the
  quad's fixed rotation. 12 tracks have them; MapleValley's stands 2807 units out, what a capture had measured on 12-03.
- `sub_82AF4AA8` (the recomp's `out/ppc-rexenon`, read with `work/ppcdis.py`): d = cos(view, sun), a = sat(3d - 2),
  b = 1 + sat(3(a - 2/3)); area = the sphere's visible samples (an occlusion query) x 4/pi x fov x (fov / 45)^2;
  glare = max((area - min^2) / (max^2 - min^2), 0) a b with SunSize min / max, smoothed a frame by SunAdjust.decay. The quad is
  glare x SunAdjust.scale large, and its colour rays.rgb x rays.a x glare x SunAdjust.brightness (c249.z), added before the bloom.
  Checked on a logged lap of Suzuka: 4 % rms (the game's camera vector is not quite the drawn one in the car).
- Ours: `tools/fm3_sun.py` ("Sun" in `<scene>_track.json`, part of the exporter now), `FM3Post.set_sun`: `post_sun.glsl` counts the
  sphere's visible share in each screen's depth, `post_glow.glsl` adds the glow in the final pass, in the game's units, the same on all
  three screens. The recomp scales the query's answer by 0.6 (REGPU_ZPD_SCALE, matched to console footage): so do we.
  `FM3_SUNFLARE=0` none, `FM3_SUN_GAIN` / `FM3_SUN_SIZE` tests. Suzuka, one frozen moment: 18.0 / 15.5 / 13.1 without, 8.5 / 8.0 / 7.5 with.
- Wrong until now: the glow's "5 % visible" threshold (c1 is a constant, not the query), and its direction (TrackSettings' light
  direction is the shadows', not the sun's).

**The buildings' reflections**: every reflective material has its **own cube** (material slot 1, `Cube_MapSampler`; 2-6 a track, 256 x
256, in the `.stx` stream); ours reflected the cars' cube in all of them. `fm3_track_export.cube_png` writes each as one 3 x 2 picture,
`fm3_families.reflective` the recipe ('refl2', mode 29 in `draw_frag.glsl` and `fm3_blend.gdshaderinc`, `fm3_cube`): windows
(diff_spec(_opac)_refl_3 / norm_4), parked cars with their reflection (diff_clr_spec_opac_refl_4), New York's diff_opac_refl_3 and
glow_4. The panes cover samples and write depth, as fences (the game's picture shows the dots), and are drawn by the GPU's lists now
instead of by Godot. Autopark's windows are green and orange as the game's. `FM3_EXPORT_CUBES=0`: the old recipes.
- **One-channel textures (DXT5A) have their value in the alpha too** (the console's swizzle): ours had 1 there, so every pane reflected
  in full (engine: `texture_storage.cpp` RGTC_R, `fm3_tex.py`).

**Spinning rims** were white: ShaderSettings' SpecularColor (0.03 for blur_rim / blur_lip) was left out.

**Tools**: `REGPU_LOG_PS=<hash>,<8 digits>*` with `REGPU_LOG_PS_EVERY=<n>`, `REGPU_LOG_PS_ALL=1` (our ReGPU: constants, texture words
and query answers of chosen pixel shaders; a full REGPU_TRACE_VC trace ended the game), `tools/fm3_shaderhash.py` (a shader file's hashes
as ReGPU names them), `work/ppcdis.py sub_XXXXXXXX` (a game function as PowerPC with its float constants), `work/sym2.py` / `inline.py`
(a track shader's variants as formulas), `work/cubes.py` (which cubes a track's materials read), `work/sunlog.py`, `sunfit*.py`.

**Flags and flashes** (same evening): `fm3_anim.Collector` kept its meshes by `id()`, addresses Python uses again for the next file: flags
replaced each other (Autopark 356 instances, 468 now; every track rebuilt). The stands' camera flashes (`add_anim_camera_flash_1`, Autopark
and LeMans) were black boards: a shader of their own now (`fm3_anim.gd` FLASH).

## Spectators, gloves, road and gauges (2026-12-13, ~22:00-24:00)

- **The spectators faced the wrong way** on every track (yaw = PI - the .crowd angle; a test of which way they look: 93-100 % at the road
  now). `FM3_CROWD3D_MIRROR=0` the old way.
- **Amalfi's black rock**: 61 groups drew with the P[2].z gain of `blend3`, which only the `terr*` shaders have. 14.1 -> 10.4.
- **The cabin's bump maps** (leather, plastic, stitching): `tools/fm3_car_bump.py` writes the second UV (TEXCOORD_2 -> CUSTOM0.xy) and the
  maps (`out/cars/nrm`, `<car>_tex/nrm_*.png`); the second highlight goes by the mapped normal. `FM3_CABIN_BUMP=0`. The native merge of
  the car's parts (`FM3Live::bake_arrays`) kept one CUSTOM0 float of the two and wrote zeros, so only the steering wheel had its leather.
- **The gloves' own materials** (`tools/fm3_driver_maps.py`: fabric, suede, piping; `glove` 1-3 in `fm3_cockpit_prt.gdshader`) and the logo
  in the cabin's light (4, ps 0d59116e: texture x 0.5 + (texture x n.l + 0.4 x highlight^20) x 0.8 x shadow). `FM3_GLOVES=0` the flat colours.
- **CrownJewel's and Fujimi's road by its own code** (mode 31, `road3x`: road_blnd_diff_spec_3, _unlit_3 and the edges
  rdedg_blnd_diff_spec_bump_4); until then a fitted "skids x 0.34 x grain". The shaders lay the grain by the **game's** world x / z, whose
  z is ours mirrored: every recipe with 'xz' (`XZ` in the exporter, the shaders' `v_wpos.z` terms). Our road now matches the game's grain
  pixel for pixel (correlation of the fine detail 0.97; the kerb 0.99, the rock 0.95). CrownJewel 8.3 -> 6.0.
- **CrownJewel's grass** (shldr / terr_blnd_spec_vclr_mix_3): the exact `vclrmix` recipe (vertex colour, the first layer turned by P[0].z,
  P[1] by the vertex alpha) instead of two layers alone: [48 56 44] -> [37 40 30], the game's [38 42 32].
- **Gauges**: 129 of the 436 cars have `NumTicks="0"` in carattribs.xml; their speedometer and tacho stood at 0. The game's rule (8258EAC0,
  called at 821F93D8): between the ticks, with (0, lowest) before the first and (1, highest) after the last; without ticks straight from
  lowest to highest. Highest = the car's top speed (821EE0A0: min(gearing, cube root of power / drag)), the redline, the tank, the boost at
  full pressure; the boost gauge had the engine speed. The numbers come as **"FM3E" v11** (156 bytes; rebuild FM3). `FM3_NEEDLE_LOG=1`.
- **Work scripts**: `flag.py "<prefix>"` (the largest differing areas of finished comparisons), `ray.py <run> <track> x,y ...` (which material
  is at a pixel), `patch3.py <run> x,y,w,h` (mean, fine detail and its correlation), `red.py <shader> <variant>` (a shader's red channel only),
  `whichsh.py <assets> <regex>` (a shader's parameters on a track), `strref.py` / `adrref.py` / `offref.py` (who uses a string, an address, an
  offset in the game's code).
- **Once per PC** after the car library: `fm3_car_bump.py`, `fm3_driver_maps.py`, the arms regenerated by `fm3_driver_fp.py` (their two UVs).

## Water, the live asphalt, sharpness (2026-12-14, ~00:00-01:30)

- **The sea, lakes, rivers and Fujimi's foam by the game's own shaders**: `fm3_anim.water_code` translates them as the flags (fm3_ucode2gd
  knows the console's cube instruction now), with their cube, normal maps, vertex colour (the shore), lightmap and the game's fog (the
  waves go by it); `fm3_anim.gd` WATER_T. Amalfi's sea [104 141 150], the game's [98 135 153]. `FM3_WATER=0` none, `FM3_EXPORT_WATER=0` the
  old fitted ones. The sky's depth is at infinity now (the dome, 5 km round the camera, hid the sea beyond it: the horizon stood 4 px low).
- **The asphalt is a picture the game makes itself, live** ("RoadDetailBlur"; `tools/fm3_road.py` has the story): one texture a track has
  flag 0x10 in the .pvs table; the game draws a grey copy of it (luminance) on the GPU every third frame, **streaked along the driving
  direction, the more the faster** (all streaks from 144 km/h at DetailBlurMPHForMaxBlur 60), and makes its mips with one sample each, so
  it stays rough far off. Ours the same: `godot/viewer/fm3_road.gd` (compute shaders; a Texture2DRD that `_load_tex` gives out instead of
  the file), values in `<scene>_track.json` "RoadTex". Frozen pictures never showed it: with the world the streaks stop
  (`LT_MOVESHOT=1`: `<run>-move.png` just before the freeze). Grain correlation with the game 0.984 (CrownJewel), the colour neutral
  (blue was 0.92 of the game's), streaks: fine detail 3.1 against 2.7 (sharp: 5.5). `FM3_ROADTEX=0`, `FM3_ROADTEX_SPEED=<m/s>`, `_BIAS`.
- **The game's texture sharpness for all**: its fetches carry a mip bias of -0.75 (the asphalt -1.375); with the game's own mips that is
  right for ours too (`_tex_bias`; the old grain biases are 0). Detail 1.00-1.02 of the game's, correlation up on both tracks measured.
- **Road decals** (rdline / rddet_diff_opac_2): x P[0].z and the sun's shine (t0 x P[0].w, power P[1].x) were left out: Mugello's tar cracks
  stood out black where the game's melt into the sunlit road, and the plain lines were 1.25 times too bright. Mugello 8.9 -> 7.8.
- `work/sweep.py` lists every track shader in use with its recipe: > 99 % of the triangles run the game's formula now.

## The cars' shadows and light, mirrors (2026-12-14, ~01:30-03:15)

- **A car's shadow has its whole shape** (Laguna Seca: half of it was cut off 2-3 m from the car): its range goes by the sun's height
  (`_update_car_shadow_tex`; the game's box is 5.4 m to each side across the light), and the light under it is the game's: min(lightmap light,
  DarkColor + (LightColor - DarkColor) x lerp(ShadowColor, 1, s)), the highlights x s (`draw_frag.glsl` shade_light, `fm3_blend.gdshaderinc`
  light()). Shadowed road [47 45 42], the game's [48 45 42]; no second shadow in a tunnel any more.
- **The soft blob under every car** (the game draws it beside the sun's shadow), blended in gamma space and near black; also in the mirrors and
  the cube, where the cars floated. `FM3_MIRROR_SHADOWS=0` none, `=2` in those views only.
- **The track's light per pixel on every car** (`FM3Live.shade_window`, global shader parameters fm3_shade_*): a 128 m window of the shade
  map round the player, cells of 0.5 m now (`fm3_shademap.py`; rebuild the tracks), so a light edge runs across a car as in the game.
  `FM3_SHADE_PX=0` one value a car.
- **Mirrors at 4x MSAA** (chain-link fences came out as dots): `FM3_MIRROR_MSAA=0|2`. They show more than the game's (parked cars, crowd, fences).
- The sixteen tracks, frozen 33 s in, in-car, with the HUD: Suzuka 6.1, Le Mans 6.4, Tsukuba 6.6, New York 6.8, CrownJewel 6.8, Silverstone
  7.1, Road Atlanta 7.0, Amalfi 7.3, Nurburgring GP 7.4, Catalunya 7.6, Motegi 7.6, Sebring 7.8, Mugello 7.8, Laguna Seca 7.8, Road America
  8.0, Sunset 8.5, Maple Valley 9.1 (2026-12-12: 12-22).
- **Bright dots along dark edges** (Amalfi's tunnels): an edge pixel is shaded at its centre, which can lie outside its triangle, on another
  patch of the lightmap atlas. The lightmap's UV is interpolated `centroid` now (`draw_vert.glsl` v_luv).
- **What the night's additions cost** (Suzuka, the live triple, hidden, one race each): everything off 361 fps in the car / 423 outside, all on
  332-357 / 409-414; no single one stands out of the noise.

## Every texture at the game's own sharpness, cut-outs at its own steps (2026-12-14, ~04:20-06:00)

- **The mip bias is set per shader and sampler** (read from the running game with REGPU_LOG_PS over every track shader: `work/biasall.ps1`,
  `biastab.py` -> `tools/fm3_bias.json`, 97.6 % of the triangles): plain textures -1.1875, lightmaps -0.75, road lines and decals -1.59, trees,
  bushes -0.375, asphalt -1.375, normal maps and cubes 0. `tools/fm3_bias.py` gives them to the exporter (recipes' "bias", extras fm3_bias: rebuild
  the tracks), the viewer packs four into the material's `tex_bias` (six bits each), `fm3_bi` in both shaders takes them out again.
  (The -0.75 for all of the section above was the road draws' alone.) `FM3_TEX_BIAS=<b>` one for all as before, `FM3_LM_BIAS`.
- **Cut-outs**: the recomp's main target keeps two bits of alpha (RB_COLOR_INFO format 3), and it is rounded to 0, 1/3, 2/3, 1 before the
  GPU makes coverage of it, dithered over 2 x 2 pixels (our log line "rb colorcontrol" in REGPU_LOG_PS). So leaves are nearly solid from 0.5
  up, and Sunset's footbridge glass (0.58) covers 3 samples in three of four pixels, 2 in the fourth. `draw_frag.glsl` SAMPLE_MASK does the
  same; `FM3_STATIC_DEFS=COV_PLAIN`: the alpha itself, as before. Maple Valley: fine detail's correlation 0.79 -> 0.86.

## The last round: seventeen tracks, Le Mans' stripes, speed (2026-12-14, ~06:00-07:45)

- **Le Mans' blue and orange shoulder stripes** were missing (a road decal left out on 2026-12-01): `rdedg_blnd_diff_spec_decal_high_6` /
  `_low_6` disassembled, blend mode 32 ("decal6"), 172 pieces; only Le Mans has these shaders. Le Mans 7.0 (another spot than before: 7.4).
- **All seventeen tracks**, every track rebuilt, frozen 33 s in, in-car, HUD included (green channel): Road Atlanta 6.0, CrownJewel 6.3,
  Tsukuba 6.5, Suzuka 6.7, Silverstone 6.9, Le Mans 7.0, Motegi 7.1, New York 7.2, Amalfi 7.2, Catalunya 7.5, Nurburgring GP 7.5, Mugello
  7.6, Sebring 8.1, Laguna Seca 8.2, Maple Valley 8.7, Sunset 9.9, Road America 11.3. Runs stop at different spots, so +-1 between two
  tours means nothing. Road America is evenly 4-9 % darker than the game's picture (its exposure was probably still settling when the
  game froze; 8.0 in the tour before).
- **Open:** Sunset's cabin 13-19 % brighter than the game's at that one spot while the view outside matches (the tour before: within 2 %
  on wheel, dash right and pillar); cause not looked for. CrownJewel's cabin ~10 % brighter in both tours.
- **Speed** (Suzuka, live triple, hidden, one race each, before mode 32): 341 fps in the car / 404 outside; with the old sharpness and
  coverage 328 / 407, so those cost nothing measurable. Everything off had been 361 / 423: the whole night costs about 5 %, near the
  +-6 % two boots differ by.

## Where the triple frame's GPU time goes (2026-12-15, ~19:15-20:05)

- **`FM3_GPU_PROFILE=1`**: Godot's own per-pass timestamps (the editor's visual profiler; `FM3Live.profile_enable` / `profile`, new in the
  module: rebuild the engine), summed by name over a frame (the three screens' passes add up), averaged over 5 s, printed as
  "gpu profile". It starts at the first in-car frame. **Not `FM3_PROFILE`: the game reads that as its settings profile's name** (the menu
  route then gets stuck before the manufacturer screen; it cost three runs).
- **Suzuka, live triple race, hidden, 1.77 ms of the GPU a frame:** opaque pass (Godot's cars and cockpit, then the static track in the same
  draw list) 1.06, the game's post (FM3Post's bloom and final pass, under "Tonemap") 0.25, canvas (the three SubViewports into the window
  and the HUD) 0.135, the static world's GPU cull 0.08, sun shadows 0.074, MSAA resolves 0.085, transparent pass 0.055. The GPU's whole
  span is 2.1-2.2 ms (the game's own frame and the present's copy on top); the CPU waits 0.65 in the fence and 0.67 in the present.
- Tried: **two sun cascades instead of four** (`FM3_SUN_SPLITS=2`): 0.073 vs 0.074 ms: nothing, left at four. The post passes are close
  to what reading and writing three 2560 x 1440 pictures costs (~0.08 a screen). The canvas copy is how Godot shows a SubViewport;
  attaching the viewports straight to the screen would save at most ~0.05 ms and touch the Eyefinity fullscreen path: not done.
- What is left to cut is inside the opaque pass. Splitting it (Godot's draws apart from the static track) needs a timestamp between
  the two, i.e. two draw lists: a debug-only engine change, not made yet.
- The engine DLL with the profile hook is installed (non-PGO, same speed: 346 / 410 fps against 337 / 411 with the one before, one race
  each); the one before is `godot_pre_prof.dll`.
- The old test scenes `out/world/crownjewel_cmp*`, `lmtest*` are deleted (2.9 GB; the user's yes).

## The opaque pass split, the track drawn class by class (2026-12-15, ~20:05-21:10)

- **The opaque pass split** (engine patch, only while the profile captures timestamps: Godot's draws and the static world's in two draw
  lists with "FM3 Static Draw" between them): Suzuka, live triple race, **the track 0.83-0.99 ms, Godot's draws (cars, cockpit) 0.22-0.38**
  (the cars in view differ from race to race).
- **What the track's 0.83 ms is not**, each one profiled race: its own depth prepass (`FM3_STATIC_PREPASS=1`) 0.834 vs 0.825 and -7 % fps
  outside; blurrier textures (`FM3_TEX_BIAS=0;FM3_LM_BIAS=0`) 0.83 vs 0.83; MSAA 2x or off (`FM3_GPU_TOGGLE=1`, same race, the profile
  tagged by mode) 0.87 against 0.93 at most. So not overdraw, texture reading or samples: the triangles (1.9 M on Suzuka) and the commands.
- **The commands: 19 shader classes x 8 distance bins, a pipeline bind before each** (~450 indirect draws a screen). Now class by class, its
  eight bins near to far after one bind (`FM3_STATIC_ORDER`, default 1; 0 the old bin-by-bin order; read every 64 frames, so
  `FM3_ORDER_TOGGLE=1` flips it every 5 s in one race and tags the profile): **the track's draw 1.02 -> 0.97 ms, the same race, four pairs
  alike**. Offline pictures in both orders (CrownJewel, Le Mans, Maple Valley): they differ only as much as two renders in the same order
  (CrownJewel 377 vs 362 pixels by more than 8 levels: the crowd and time). A race each with it on: 359 / 408 fps in-car / outside
  (330 / 409 the race before: different cars in view; the same-race number is the one that counts).
- Left: the triangle count itself (LODs are the game's; the bins could merge into one counted draw a class if the cull wrote them
  contiguously, ~150 draws a screen instead of ~450).

## The track's draw taken apart (2026-12-15, ~21:15-23:55)

- **Same-race A/B for any engine switch**: `FM3_AB_TOGGLE=<variable>` flips it between 0 and 1 every 5 s (FM3Static reads its switches
  every 64 frames) and tags the profile; `FM3_SCALE_TOGGLE=1` / `FM3_GPU_TOGGLE=1` tag it by their modes too.
- **One counted draw a class instead of eight bins** (`compact.glsl`, a pass after the cull lays each class's bins one after another,
  nearest first; `FM3_STATIC_MERGE=1`): the draw 0.791 -> 0.782 ms, the cull 0.082 -> 0.092: nothing. Off; pictures equal.
- **Half the resolution** (`FM3_SCALE_TOGGLE=1`, same race): the track's draw 0.80 -> 0.36 ms: ~0.59 of it scales with the pixels.
- **A fixed-camera triple bench** (`work/fb1.ps1`: our engine, `--triple`, `--bench 3000`, the profile; Suzuka from a race camera
  outside the car), the track's draw 1.52 ms: with every pixel a flat colour (`FM3_STATIC_DEFS=FLAT_COLOR`) 1.00, with the smallest mips
  (`ONE_TEXEL`) 1.24. So shading 0.5 (textures 0.28, arithmetic ~0.23), geometry, depth and MSAA 1.0. **The 3D crowd is ~0.5 of it** in
  that view (the scene without its crowd file: 0.99).
- **The game's levels of detail in the static world** (`FM3Static.set_ranges`, a node's band tested per view in `cull.glsl` from the camera
  to its box centre, scaled as Godot's visibility ranges; the viewer hands them over when the scene has them): Suzuka built with
  `FM3_EXPORT_LOD=1` (`out/world/suzuka_lod`, 2,582 ranged groups): 1.517 -> 1.488 ms in that view (-2 %), the picture the same but for a
  few trees on the bank. Not made the exporter's default (every track would need rebuilding for ~2 %); the path is ready.
- **The crowd's far levels at twice the height** (`FM3_STATIC_CROWD_FAR=48,10`): 1.517 -> 1.442 ms, but the people of 24-48 px lose their
  arms' cheering and the stands get gaps (zoomed): not taken. The near levels doubled (`FM3_STATIC_CROWD_LOD=440,120`): -0.02 ms: no.

## The rear-view mirror at the top of the screen (2026-12-16, ~00:00-01:15)

- **Found by the first frozen comparisons outside the cockpit** (`work/tourc.ps1`: `lt_hl.ps1 -Cameras <n>` presses the camera button n
  times before the freeze; 2 = bumper, 3 = chase, 1 = hood): in its hood and bumper views FM3 shows a rear-view mirror at the top of the
  screen; we had none. Not in the chase view (Silverstone, checked).
- **Ours** (`_update_hud_mirror`, `fm3_hud_mirror.gdshader`): a panel 0.57 x 0.151 of the screen's height, its top 0.047 down, centred
  (measured on the game's picture: the same pixels, 820 x 217 at 1440), rounded, a thin dark rim; its picture from a rear camera 1.1 m over
  the player car's centre, 0.5 degrees down, 17 degrees high, the near plane 2.7 m (past the car's tail), left and right as in a mirror.
  Fitted on Sebring's bumper view: the car behind the same size, the yellow line the same; far things matched at 17 degrees. The panel
  is a quad in front of the middle screen's camera (layer `HUD_MIRROR_LAYER`, which the mirrors, the cube and the exposure meter leave
  out), so it passes through the game's post pass like the cockpit's mirrors (tint 1.1). `FM3_HUD_MIRROR=0` off; H hides it with the
  HUD; `FM3_HUD_MIRROR_FOV` / `_UP` / `_PITCH` for tests. Like our cockpit mirrors it shows more than the game's (power lines, parked
  campers, palms).

## Outside the cockpit: the chase views against the game (2026-12-16, ~01:15-02:00)

- **Eight tracks frozen in the chase view** (`work/tourc.ps1 -Cameras 3`, prefix `ch_`, the game's HUD in its picture): Amalfi 4.5,
  CrownJewel 6.0, Sunset 9.0, Catalunya 9.2, Road Atlanta 9.5, Laguna Seca 12.6 (the game braking: a frozen picture cannot carry it
  over), Maple Valley 12.1, New York 15.3 (the game's car had crashed into the tyres). Camera, horizon, the car's place and shape match.
- **Brake lights**: our red lens glowed with the brake, a flat red over the whole lamp; the game lights the bulbs alone (two round lamps
  each side), the lens stays dark. The lens's glow is off now (`FM3_LENS_GLOW=1`: as before); New York with the brakes held on
  (`FM3_BRAKE_TEST=1`, a new test switch) 7.2 -> 6.7, the lamps as the game's.
- **Not changed, found:** the exhaust tips are bright chrome (44) where the game's lie dark (7) under the car: the game's chrome takes
  the car's own shadow map, our cars cast none on themselves. In New York the player's rear window reflects a bright white sky where
  the game's shows the dark buildings (the interior is not it: `FM3_INTERIOR_SOLID=1`, the cabin through the car-solid shader with the
  track's shade, changed nothing). Both need the game's car shadow / cube probed.

## The night's last checks (2026-12-16, ~01:00-02:30)

- **All seventeen tracks in-car again** (`t33_`, frozen 33 s in, the HUD in; green): Le Mans 5.7, Road Atlanta 5.8, Suzuka 5.9, Tsukuba
  6.3, Silverstone 6.4, New York 6.4, Catalunya 6.8, CrownJewel 6.8, Amalfi 7.0, Mugello 7.9, Sebring 8.2, Nurburgring GP 8.6, Motegi 8.7,
  Sunset 8.7, Maple Valley 9.1, Laguna Seca 9.2, Road America 10.5 (its exposure still settling in the game's picture). None worse than
  the 12-14 tour.
- **The trees' fade by the vertex's normal** (`draw_frag.glsl` cut_out; the game's vertex shader takes |n.view| from the vertex normal,
  we took the flat face's from derivatives; `FM3_STATIC_DEFS=FACE_NV` as before): 1,058 pixels of Maple Valley's frame change. Its big
  maples are still thinner than the game's: not this.
- **The game's levels of detail, six race cameras on Suzuka** (`work/lodbench.ps1`, the fixed-camera triple bench, crowd in): the track's
  draw -1 to -3 %, the frame +0.5 %; the pictures the same but for moving water. Not worth rebuilding every track; the path stays ready.
- **CrownJewel's kerbs** (seen from the bumper camera on its ribbon 05 = Free Play index 6, which the tours called "motegi": the viewer
  loads the track the game reports, so those pictures were always CrownJewel's): the game's dark kerb blocks are scratched grey, ours
  were black. `SHLDR_ROAD_BLND_SPEC_3.fxobj` disassembled: a sun highlight R.L ^ P[1].z (10 on every kerb) x (the kerb texture's alpha,
  its scratches, + saturate(lerp(RoadSkid2, RoadSkid, value.r))) x the road's lightmap gate x the shadow; our recipe (fitted from a capture)
  had no highlight. Now in `draw_frag.glsl` MODE 6 (`NO_CURB_SPEC`: as before; the exporter writes P[1].z as tint1.x from the next
  rebuild, 10 until then). That frame 16.1 -> 14.1 with the game's HUD. Only CrownJewel uses the shader. The fallback path
  (`fm3_blend.gdshaderinc`) does not have it.
- `FM3_STATIC_SKIP=<name>+<name>`: meshes left out of the static world by name (tests).
- In-car on the same layout, another moment (`cj3_`): the game's dark kerb blocks light grey, ours near black with or without the
  highlight (8.0 either way). The base (`tex.r x lerp(P[0], 1, value.a)`, P[0] 0, the lightmap as every lit surface) matches the code;
  what else lifts the game's is open.
- **The brake bulbs at the game's BrakeColor 7** (was 2, fitted by eye while the lens glowed too): New York with the brakes held on, the
  lit bulbs' red R 189 -> 246 (game 249). `FM3_BRAKE_ENERGY=<k>`.
- **Free Play's track indices** (`live_track.ps1 -Index`, read from the viewer's "the game loads" line; the viewer reloads the scene the game
  reports, so a wrong name in a tour list still compares the right track): 0 AmalfiGP (ribbon 01), 1 Benchmark (PhysicsTrack), 2 CrownJewel,
  3 Catalunya, 4 Fujimi Kaido, 5 CrownJewel (another ribbon), 6 CrownJewel ribbon 05 (**the tours' "motegi"**), 7 Le Mans, 8 Maple
  Valley, 9 Laguna Seca, 10 Mugello, 11 New York, 12 Nurburgring GP, 13 Nordschleife, 14 Amalfi (ribbon 00), 15 Road America, 16 Road
  Atlanta, 17 Sebring, 18 Autopark, 19 Sidewinder (TestTrackinfield), 20 Silverstone, 21 Sunset, 22 Suzuka, 23 Tsukuba. **24 Motegi** (never
  compared in a tour before: in-car 8.1, mostly the mirrors; a few far trees at the left edge the game does not draw). The ones not in the tours before, in-car: Fujimi 4.7, Nordschleife 6.8, Benchmark 7.2, Autopark 8.8,
  Sidewinder 9.0.
- **Chase views of the tracks compared for the first time** (`ch2_`): Sidewinder 9.0, Autopark 12.7 (the same picture, the sky's purple
  a little paler). **Motegi's chase view is far darker than the game's** (65 / 73 at 33 / 45 s; in-car it matched, 8.1): our exposure
  sits at its ceiling (`k 1.000`: L 0.40 = 102 / 255 against Motegi's Tone lum limits 50-100, so the light curve, white 229.6), the game
  plainly on a darker k (white sky, pale road). Our metered luminance is higher than the game's in that view; why (what the game's
  luminance pass sees from the chase camera) is open: `tools/research/wtrack.ps1` reads the game's W on a Free Play track.
  Measured with the blend forced (`FM3_EXPO_K=<k>`, new test switch), the same frozen game picture: k 0.5 -> 43.5, 0.25 -> 26.1,
  **0 -> 10.2**: the game used the dark curve, so it metered that view at Motegi's lower limit (50 / 255) or below, where our picture
  measures 102. In-car on Motegi and in the other tracks' chase views our metering agrees with the game's; what the game's luminance
  pass sees from Motegi's chase camera is the lead.
  **Resolved, a test artefact:** frozen at 60 s our own metering matches (8.5; forced k 0 now 74.4): at 33 / 45 s the game's exposure was
  still on its way after the camera switch (the race starts in-car, its cockpit limits; the tests set ours at once, FM3_EXPO_INSTANT).
  Chase-view comparisons need a later freeze, or a camera switch before the race.
  Frozen at 60 s (`ch6_`): Laguna Seca's chase view 12.6 -> 8.6, Maple Valley's 12.1 -> 11.1 (its maples).

## Flat cards for the far crowd: measured, not built (2026-12-16, ~07:30-07:55)

- **The people per level of detail** (`stats()` now has `people_levels` / `people_triangles` per view; the bench prints them at its end):
  Suzuka, the fixed-camera triple bench (`work/fb1.ps1`), **1.23 M crowd triangles a frame**: the 440-triangle level 681 people (308 k),
  the 149-triangle level 3,776 (567 k), the 37-triangle level 9,199 (340 k), the 11-triangle level 1,674 (19 k).
- **What cards could save at most** (those people drawn with the game's 11-triangle level, about a card's cost; same bench, the track's
  draw 1.515 ms): under 24 px (`FM3_STATIC_CROWD_FAR=24,24`) 1.480 ms, 396 -> 404 fps; under 60 px (`60,60`) 1.334 ms, 427 fps (+8 %), in
  a view full of stands (in-car far less crowd shows).
- **Not built:** under 24 px the gain is 2 %; down to 60 px the people must keep cheering, and animated cards for 34 body shapes x 28
  animations (~150 frames each) x angles come to hundreds of MB of video memory even at 8 frames and 8 angles, with stepping arms.
  The far levels at twice the height (12-15, rejected) are the same trade with the cheering lost.

## Back-facing chunks: built, measured, off (2026-12-16, morning)

- **The track is already culled in groups of 128 triangles** (chunks along a space-filling curve per mesh; frustum, layout, PVS and this
  frame's occluders per chunk on the GPU); 32 / 64 were slower (2026-12-12). New: **a normal cone per chunk** (the winding normals' mean
  direction and widest angle from it, built at load; none for two-sided, blended or sky classes, nor wider than 80 degrees) and a
  test in `cull.glsl` (`FM3_STATIC_CONE=1`, read every 64 frames; ortho views never; `stats()` `cone_culled` / `cone_chunks` / `cone_agree`).
  The scenes' winding is the reverse of their vertex normals (agreement 0.002), so the cones turn round.
- **Suzuka, the fixed-camera triple bench:** only 1,186 of 15,547 chunks have a cone narrower than 80 degrees (a chunk of 128 neighbours
  mixes faces: both sides of barriers, walls and roofs together); the test drops 60 of ~6,850 visible chunks; the track's draw 1.493 vs
  1.494 ms, 396.7 vs 396.4 fps. Off by default. (Back faces are thrown away before rasterising anyway: only their vertices were
  to save.)

## What each class of the track costs (2026-12-16, morning)

- **Tools:** `FM3_STATIC_SKIPCLASS=<n>` leaves one class out (read every 64 frames); the viewer's `FM3_AB_CYCLE=<variable>:<n>` steps a
  variable through -1 .. n-1, one value every 5 s, and tags the GPU profile with it; `stats()` `class_info` = each class's mode, cut,
  two-sided, chunks, triangles and visible chunks per view (printed at a bench's end). One bench run measures every class
  (`fb1.ps1 -Frames 85000 -Extra "FM3_AB_CYCLE=FM3_STATIC_SKIPCLASS:19"`; scratchpad `clsprof.py` averages per value). Leaving a class
  out also shows what it hid, so a ground class can come out negative.
- **Suzuka, the bench camera (outside, stands; the track's draw 1.531 ms):** cut-outs, two-sided, alpha to coverage (class 5, trees and
  foliage: 198 k triangles) **0.179**; the other two-sided cut-out class (9, 127 k) **0.142**; the blend recipe on solid ground (1, only
  22 k triangles) 0.103; road1, the asphalt (12, 11 k) 0.088; palette (13, 826 k triangles) 0.063; plain baked (2, 364 k) 0.054; the sky
  dome 0.041; everything else under 0.03 each.
- **Second camera (358.8, 601.9, 91.6, low by the track; 0.763 ms):** the sky 0.097, class 5 0.086, plain baked 0.038, the rest small.
- So: **the two-sided cut-outs are a fifth of the track's draw** (their shader writes its own sample mask; nothing early-rejects the
  layers behind a leaf), then the ground's and the road's per-pixel recipes, then the sky's fill. Triangle count matters little: the
  palette class has 44 % of the triangles and costs 0.01-0.06.

## The cut-outs' own depth first: built, slower, off (2026-12-16, ~08:00-08:25)

- `FM3_STATIC_CUTPRE=1` (read every 64 frames): the fm3_baked cut-outs with alpha to coverage (Suzuka's classes 5 and 9, the trees and
  foliage) drawn twice: first their depth alone (the mask shader with the specialisation constant `DEPTH_CUT`: the base texture's
  alpha, `cut_out`'s factor, the same sample mask; no colour), then shaded at equal depth (pipeline passes 3 and 4). Picture equal
  (old vs new: mean 1.2 / 0.8, two renders of the old path 2.0: the crowd and flags move).
- **Slower, same run** (`FM3_AB_TOGGLE=FM3_STATIC_CUTPRE`): the bench camera 1.527 -> 1.558 ms, the low camera 0.763 -> 0.781. So the
  cut-outs cost their triangles and coverage, not layers of leaves shaded over each other. Off.

## Parity checks after the 360 Hz switch (2026-12-16, ~09:30-11:05)

- **Large areas match** (frozen bumper / chase pictures, region means game / ours): sky, road and grass within 1-8 levels on Road America,
  Mugello, Maple Valley, Suzuka and Le Mans; the cockpit (dash top, lower dash, vents, console, pillar, roof, gauges) within ~5 % on all 17
  in-car tour tracks. What is left is in single objects.
- **Maple Valley's maples:** our foliage covers 272 k pixels of a frozen in-car frame against the game's 288 k (-5.4 %), the same with
  `COV_PLAIN` and `FACE_NV` (one boot, three variants): not the coverage handling; which cards are drawn, or the cards' own alpha. Open.
- **The player's exhaust tip / mirror faces** (the chrome recipe, mesh 27 / 84 / 87 of the RSX, baked sky pair present, 0.38 at the tip):
  the player's chrome in the chase view as the fixed cube (a test switch) changed no pixel: not the live cube. Open.
- **The pause screen after the switch to the tick stream:** the viewer's camera stood elsewhere than in the 60 Hz run at the pause (the game
  draws no world under its pause menu, so the pictures cannot tell which is right; the menu overlay and its key are the same). Open: check
  the hand-off camera while paused.
- **CrownJewel's dark kerb blocks, narrowed down** (Free Play 6 in-car, one boot per test, variants against one frozen game picture):
  `FM3_STATIC_SKIPCLASS` takes a list now (`10+11+12`); bisected, the blocks are class 16 = the `Curbing` material (shldr_road_blnd_spec_3,
  our MODE 6), and Godot's own path (`FM3_STATIC=0`) draws them the same: the recipe, not the renderer. On its pixels the game averages
  119 / its dark blocks 88, ours 69 / 33; without the value factor 153 / 71: no single factor fits, the game's dark-to-white ratio is
  higher. The disassembly (`work/red.py shldr_road_blnd_spec_3 2`) is exactly ours: Diff_Spec.r x lerp(P0, 1, Blend_Value.a) x
  lerp(V2LightmapColor1, 2, lightmap.r), P0 0, UV scales P1.xy / P2.xy 1 (one material 2, 1). Left: the base texture's red channel as
  decoded (`bix_008d1`: dark 37, mean 105) and the mip the game reads at that grazing angle. (Also checked: the rumble strips,
  `vclr2uv`, are not these blocks; their vertex alpha at a third moved no visible pixel.)
- **Solved: the kerb highlight's angle term.** The race variant of shldr_road_blnd_spec_3 (`work/red.py ... 1`) adds
  pow(saturate(N . normalize(view + sunDir)), P[1].z) x (base.a + saturate(lerp(RSP1.w, RSP1.z, value.r))) x the lightmap gate x the
  shadow: **the half vector**, where our MODE 6 term (12-16 night) took the reflected one, a ~4 x narrower lobe. Now the half vector
  (`CURB_PHONG`: as before). Same frozen in-car picture (CrownJewel, Free Play 6): on the kerb's pixels ours 120 / game 124 (was 71),
  its dark blocks 83 / 99 (was 35), |diff| 64 -> 26; the frame 7.5 -> 7.2.
- **The in-car tour again after the day's changes** (`t34_`, frozen 33 s, HUD in): Amalfi 7.6, Catalunya 7.2, CrownJewel 6.1 (6.8), Laguna
  Seca 8.8 (9.2), Le Mans 6.7, Maple Valley 8.8, Mugello 7.8, New York 8.0, Nurburgring GP 8.0 (8.6), Road America 11.4, Road Atlanta 9.8,
  Sebring 9.2, Silverstone 6.1, Sunset 9.8, Suzuka 5.9, Tsukuba 6.7. The ones up from the 12-16 night's tour differ by their moment, not
  by the 360 Hz stream (a frozen game sends drawn frames again: the stream follows the physics clock): Road Atlanta on the 60 Hz stream
  in another boot 7.1 with the cabin in shade (bottom row 5-14), in `t34_` the cabin in the sun (bottom row 15-24: our dash top lit where
  the game's lies in the roof's shade). The sunlit cabin is the weak case.
- **The cars' chrome was ~2-4 x too bright** (trim, exhaust tips, mirror housings, chrome rims; every car). Frozen chase pictures, chrome
  found as the pixels a `cube_scale=0` variant changes, compared in 12 px tiles (alignment-tolerant), the game's tile means beside:
  Sebring 63 / 50, Silverstone 72 / 52, Le Mans 72 / 35. The exhaust tip lay in our shadow and lived on the 0.5 floor alone. The game's
  chrome shader (shaders_v11 container 63) has branches our translator cannot follow, but its constants have no MinDiffuse /
  UseDiffuseInsteadOfSH, only ChromeDiffuseScale (0): now `diffuse_scale` 0 and a measured `gain` 0.5 on the reflection
  (`fm3_chrome.gdshader`; `FM3_CHROME_GAIN`, `FM3_CHROME_SET=name=value/...` for tests). Fitted on Sebring / Silverstone
  (|tile - game| 20 / 21 -> 10 / 7), checked on Suzuka 10.0 -> 8.2 and **Le Mans 36.7 -> 8.7** (tile 39 / game 35).
