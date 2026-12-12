# Track merge: fewer draws for the static world (design, 2026-12-05)

**Superseded (2026-12-12) by the static world renderer, STATIC-WORLD.md:** the GPU makes the draw lists itself; this merge has nothing
left to do while that path is on.

The user's goal: triple 7680x1440 at 360 Hz. Tracy on the live triple race (LIVE.md, 2026-12-05) puts the frame at
~6 ms: our script ~1.7 ms (partly moved to C++ already, engine/modules/fm3live), culling and draw lists for the views
~1.7 ms, the render graph's bookkeeping and submission ~2.0 ms, all on one thread. Recording the draw lists on worker
threads (a local Godot patch, FM3_RD_THREADS) split two thirds of the draws but saved nothing measurable: the cost is
per command in Godot's graph and per object in culling, not the Vulkan recording. So the lever is the number of draws.

## What the draws are (CrownJewel, out/world/crownjewel.gltf)

- 5,062 mesh nodes, each with its own material; 1,035 textures in ~12 sizes (512x512: 409, 256x256: 144, 1024x512:
  118, 128x128: 76, 1024x1024: 64, ...).
- Materials: 2,466 with an FM3 recipe (`extras.fm3`: mode blend 699, rdline2 457, palette 406, mix 225, edge 191, paint4
  177, road1 176, road 99, refl 81, curb 45, opac2 4) and 2,596 standard ones drawn with fm3_baked (albedo x
  lerp(ambient, sun, lightmap); opaque, cut-out with alpha-to-coverage, or blended).
- Merging only identical materials gains little: 4,959 distinct materials; 2,088 without the per-mesh layout lists;
  per 256 m cell 3,327 groups. Every mesh carries `fm3_layouts`, the mask of the layouts (Ribbon_NN) that show it.
- Merged by shader kind and blend mode per cell, with the per-material differences moved into vertex data: 288
  groups at 256 m cells (124 at 512 m) for the whole complex; the main view would draw ~100-150 instead of ~1,800-2,200,
  and the shadow / cube / triple views shrink the same way.

## The plan

Merge at load time in the viewer (C++, FM3Live: fast, every track, no exporter rewrite), per shader family:

1. **fm3_baked, opaque and cut-out** (the ~2,600 standard materials; blended ones stay as they are, they need sorting):
   - textures in one `Texture2DArray` per (size, format, mip count) class, the lightmap pages likewise;
   - per vertex: CUSTOM0 = albedo class / layer, lightmap class / layer; CUSTOM1 = albedo_color; CUSTOM2 = alpha_cut,
     layout mask, flags (clamp_v, tree_fade);
   - a shader variant (fm3_baked_arrays) that picks the class's sampler in a switch and samples with textureGrad
     (derivatives taken before the branch, so mip selection and anisotropy stay exactly as before);
   - layouts: the vertex shader moves a vertex outside the view when its mask misses the current layout's bit (the
     viewer sets one uniform when the layout changes) instead of hiding nodes;
   - merged per 256 m cell (frustum culling stays useful), opaque and cut-out apart (alpha-to-coverage is per shader).
2. **The FM3 recipe family (fm3_blend: blend, palette, mix, edge, road, ...)**: the same with each mode's textures and
   constants; one variant per mode or a mode switch per vertex.
3. **Shadow casters, the reflection cube, the triple views** use the same merged meshes.

Check at each step: offline pictures before / after identical or within filtering noise (compare.gd), draw counts
(fps log), the offline benchmark, the live triple race (Tracy), and the layout switch on a reversed / short layout.

## Step 1, first results (2026-12-05 evening)

Built: `FM3Live.merge` (C++: meshes to world space, two half-float vectors a vertex), `world_view.gd _merge_baked()`
(`FM3_MERGE_BAKED=1`; redone after each layout change), `fm3_baked_array1[_cut].gdshader` (one albedo and one lightmap
array per merged mesh, sampled exactly as fm3_baked). CrownJewel's start view: 725 baked meshes -> 312 merged (16 of 30
albedo classes; the rest stay as they are), ~0.45 s at load; picture against unmerged mean |diff| 0.35 (opaque surfaces
identical; the remaining difference sits on cut-outs and a few objects, not yet explained).

Offline bench (static view, no game), main-view draws and fps:

| | single 2560x1440 (CPU-bound) | triple 7680x1440 (GPU-bound) |
|---|---|---|
| unmerged | 3,615 draws, 803-809 fps | 2,665 draws, 307 fps |
| merged, 256 m cells | 2,637, **870-876 fps (+9 %)** | 1,941, 294-296 fps (-4 %) |
| merged, 64 m cells | 3,107, 835 | 2,284, 293 |

Tried: a first form with all classes in one mesh and a 16-way class switch per pixel (1,999 draws, single +12 %, but
triple -9 % and the picture 0.8 off): removed. Compressed vertex attributes (FM3_MERGE_COMPRESS=1) and 32-512 m cells
change the triple's GPU cost by nothing: it is not vertex size or culling; likely the coarser front-to-back order (no
depth prepass). Next: the live triple race (CPU-bound, where the saving should show), the cut-out difference, then step 2
(the fm3_blend recipe family, the other half of the draws).

Live triple race (one process, Montserrat, AI driving; two boots, which differ by up to ~15 %): merge off 166 fps,
3,966 draws; merge on **146 fps**, 2,909 draws (-27 % draws). The race picture is right (the layout re-merged when the
race loaded: 750 -> 306). So step 1 alone does not pay live: the per-draw CPU saving is smaller than the GPU / other cost
it adds at 7680x1440. Stays off by default. Open questions before step 2: the GPU cost (overdraw from coarser ordering?
measure with the depth prepass on for the merged meshes only, or sort merged cells front to back), a same-boot A/B
(a runtime switch), and whether the draws that remain (the fm3_blend half, cars, crowd, props) dominate.

## Where step 1's GPU cost comes from (2026-12-05 ~21:30, offline triple, 307 fps unmerged, repeats within 0.5 %)

- Not the merging itself: 1 m cells (no real merging, 2,577 draws) cost as much as 256 m cells (292 vs 294 fps); the
  depth prepass does not help either way (so not overdraw from coarser ordering).
- The merged vertex data: one-mesh groups drawn with their *original* material (`FM3_MERGE_ORIGMAT=1`, test): 301 fps
  (-2 %); with Godot's compressed attributes (`FM3_MERGE_COMPRESS=1`) 303 (-1.3 %).
- The array shader: -2.5 % on top. The cut-out threshold and flags read per vertex (now uniforms of each merged mesh,
  the merge groups by them) were part of it and caused most of the picture difference: now **mean |diff| 0.1** against
  the unmerged picture; speed 291 -> 294.
- Live: the reflection cube's faces got cheaper on the CPU with the merge (1.29 -> 1.03 ms; GPU unchanged 0.65 / 0.62).

So the merge saves CPU and costs ~4 % GPU at 7680x1440. Next idea (not built): a hybrid by render layers: the merged
meshes only where the GPU cost is negligible and the draws are many (the reflection cube's 128-px faces, the exposure
view, possibly the side screens), the originals in the full-resolution main / triple views.

## The hybrid and occlusion culling (2026-12-05 ~22:00)

- **Hybrid (`FM3_MERGE_BAKED=2`):** the merged meshes only in the live reflection cube (render layer `MERGE_CUBE_LAYER`
  1<<15, masked out of the main, triple and mirror cameras), the originals everywhere else (they get `CUBE_SKIP_LAYER`).
  Offline the main picture is identical (diff 0.0). Live triple (one boot each): cube CPU 2.89 -> 0.92 ms a frame, cube
  GPU 0.89 -> 0.59, draws 4,087 -> 3,814, 163.5 -> 165 fps (within the boot-to-boot spread).
- **Occlusion culling (`FM3_OCCLUDERS=1`):** Godot's raycast occlusion culling with occluders built at load from the
  track itself: the opaque fm3_baked / fm3_blend meshes (no cut-outs) whose box is >= 30 m (`FM3_OCC_MIN`), one
  ArrayOccluder3D per 256 m cell in world space; on for the window, the triple screens and the cube. Pictures identical
  (diff 0.0) in both views below. Offline, CrownJewel:

  | view | variant | single 2560x1440 | triple 7680x1440 |
  |---|---|---|---|
  | road level (eye 303.4, 2.3, 128.6) | off | 848 fps, 2,925 draws | 298 fps, 2,497 draws |
  | | occlusion | **916 (+8 %)**, 2,172 draws | **316 (+6 %)**, 1,179 draws |
  | | merge | ~898 | 282 |
  | | occlusion + merge | 902 | 287 |
  | high start view | occlusion | -14 % (little hidden, the raster costs) | same |

  **Live (same boot, `FM3_OCC_TOGGLE=1` cycles off / screens / screens + cube every 5 s; triple race, CrownJewel):**
  off 151.5 fps median (mean 145.5), screens 133 (137.9), screens + cube 138 (137.5); screen draws 2,110 -> 1,828,
  the cube ~1,150 a frame either way. Separate boots had said 149 -> 154 (within the 15 % boot spread). So live it
  costs more than it saves: the occluders (438k triangles in 34 cells) are rasterized per view per frame. **Off by
  default**; to try later: far fewer occluder triangles (simplified hulls), or occlusion only for the main screen.
  So offline occlusion pays where the track hides itself (the driver's view: hills, walls, buildings) and costs where it
  does not (overhead views); merge and occlusion do not add up (the merged cells are too large to hide).
- **FM3's own PVS** (FM3-FORMATS.md, "Visibility cells"): decoded; each of the layout's 58 cells lists the 10-26 % of
  instances visible from it. Not usable yet: how the game picks the camera's cell is not in the file.

## What the triple screens draw, and the wheels' shadows (2026-12-05 ~22:50)

- **Draw census** (`FM3_DRAW_CENSUS=1`: every 5 s the surfaces in each screen's frustum by top node and shader; an
  upper bound, no occlusion / LOD): live triple race, ~2,300 surfaces over the three screens, of them the track
  ~1,500 (fm3_baked_cut ~450, fm3_blend ~450-500, fm3_baked ~250-300, StandardMaterial3D ~100-150, multimesh ~120),
  each car 60-90 (44 of them its 4 wheels x (8 wheel + 3 brake) parts, separate draws: left / right are mirrored and
  front / rear brakes differ, so one MultiMesh per part does not fit; skinning or a shader with four wheel transforms
  would). Fps log: screens ~2,100-2,800 + 700-800 shadow draws, the cube ~1,200 a frame (2 of 6 faces).
- **Wheel shadows** (`FM3_WHEEL_SHADOW=lite`: only tyre, rim and outer rim cast; `FM3_WHEEL_SHADOW_AB=1` flips it every
  5 s and saves paused pictures): screens' shadow draws 400 -> 266, fps 166 -> 167 (no change); picture mean |diff|
  0.008 (432 pixels > 8, soft ground shadow under the wheels) against a noise floor of 1.1. Opt-in, not default:
  shadow draws are cheap here.

## The full merge again, within one boot (2026-12-05 ~23:00; `FM3_MERGE_TOGGLE=1` flips merged / sources every 5 s)

| boot | merge off: fps median (mean) | merge on | screen draws off -> on | cube draws a frame |
|---|---|---|---|---|
| 1 | 142 (132.0) | 151.5 (150.2) | 2,190 -> 1,700 | 1,120 -> 810 |
| 2 | 175 (171.7) | 171 (168.9) | 2,268 -> 1,828 | 1,109 -> 804 |

The draws fall by ~20-28 % both times; the frame rate follows only in the slow boot (142: likely the GPU shared with
something else then), not in the fast one. So with the PC otherwise idle the draw count is not what bounds the live
triple frame any more; the merge stays off by default (`FM3_MERGE_BAKED=1` on). Next: a Tracy capture of the current
build to see what does bound it (per-viewport fixed costs, the render graph, the game's own thread in the process).

## The hybrid fixed, and now the default (2026-12-06 ~11:15)

The hybrid (`FM3_MERGE_BAKED=2`) never took its sources out of the cube: they got `CUBE_SKIP_LAYER` added (`|=`) but
kept layer 1, which the cube's mask (0x9FFB5) also matches, so the cube drew the 724 sources **and** their 333 merged
meshes (logged: sources' layers 0x20001, now 0x20000). Fixed: layer 1 taken off (every other camera and the suns'
light masks include CUBE_SKIP_LAYER). Within one boot (`FM3_HYB_TOGGLE=1`, every 5 s, 12 windows each): the cube's
draws a frame 1,173 -> 805 (-31 %), fps median 154 -> 159 (mean 154.2 -> 155.2). Offline the screens' picture with the
hybrid against no merge: 368 of 11 M pixels differ (70 by more than 8), all specks on the parked cars' paint (the cube's
reflection). **Default now** with our Godot build (`_merge_setting()`; `FM3_MERGE_BAKED=0` off, `=1` the full merge).
The earlier hybrid numbers (2026-12-05) were measured with the broken layers.


## Step 2: the plan (2026-12-08 evening, the user: "start with the big one"; runs over several days)

**Where it stands.** Single cockpit (in-car forced) ~383 fps median, CPU-bound: Tracy 2.88 ms a frame = script 0.66,
Godot's rendering ~2.2 (draw-list recording ~0.73, culling 0.24, scene update 0.12, present 0.42). The fps follows
the draw count (fps log: the main view 300-2,200 draws, the reflection cube ~500-840 a frame, shadows 10-270): ~2,800
draws ran ~350-385 fps, ~600-900 ~450-480. Triple cockpit 226, GPU-bound (Godot's GPU frame ~3.4 ms: opaque 1.67,
transparent 1.03): the merge helps only its CPU part, and step 1 cost the GPU ~4 % offline at 7680 x 1440, so for
the triple the merge is chosen per view by A/B (on where the view is CPU-bound: the window, the cube, the mirror,
the shadow casters; the triple screens only if it measures better).

**Phases (each measured before the next: offline pictures with compare.gd, paired paused live pictures, same-boot
toggles, Tracy):**
1. A fresh census of the single cockpit's draws by family (`FM3_DRAW_CENSUS=1`, in-car forced) and of what the PVS
   hides, to size each phase.
2. **Keep the PVS working with merged meshes.** The game's PVS (on live since 2026-12-06: +17 %, -41 % draws) hides
   nodes by cell; a merged mesh spanning cells cannot be hidden. Merge only meshes with the same PVS visibility set
   (the same cells see them) within a 256 m cell, so each merged group is hidden as a whole: the PVS saving stays and
   the merge works within it.
3. **Find step 1's GPU cost** (~4 % triple offline: the extra vertex data ~2 %, the array shader ~2.5 %): per-group
   uniforms instead of per-vertex values where the merge groups allow, compressed attributes, the array sampling
   without a per-pixel class switch. Goal: the merged picture within filtering noise and no GPU cost, so the merge can
   be on in every view.
4. **The fm3_blend recipe family** (blend, palette, mix, edge, road, curb, paint4: the other half of the track's
   draws): their textures and constants into arrays / per-group uniforms, one shader variant per mode; the blended
   road decals (rdline2, ...) merged per cell in their original order (coplanar on the road, drawn after the opaque
   road), the truly see-through ones left as they are.
5. **Layouts in the shader** (the planned per-vertex layout mask; today the merge is redone after a layout change).
6. **The shadow casters and the cube from the same merged meshes** (the cube already uses step 1's).
7. Only if culling / recording still dominate after 2-6: a GPU-driven path in our Godot build (one multi-draw-indirect
   per merged family, culled per cluster in a compute pass); a local engine patch, much larger.

**Expected:** the main view's track draws from ~300-2,000 to ~100-300 and the cube's by about half; single cockpit
toward ~500 fps if the per-draw cost holds. The triple gains little unless phase 3 removes the GPU cost.

**Phase 1, the census (2026-12-08 21:20; live_census1, single cockpit in-car forced, CrownJewel, 63 samples, visible
nodes in the window's frustum after the PVS, an upper bound without Godot's culling of LOD / ranges):** 1,217 surfaces
median (241-2,500): the track's **fm3_blend 266** (max 581), **fm3_baked_cut 197** (410), **fm3_baked 136** (415),
StandardMaterial3D 65, fm3_blend_alpha 31, fm3_glass 26, fm3_baked_blend 12; the crowd's multimesh 122; each car's
glass 12-21 (the car bodies are merged). So the track's opaque / cut-out families are ~600 of ~1,200 (about half each
for step 1's baked family and the fm3_blend recipes), the rest small groups.

**Phase 2, sizing (2026-12-08 21:30; out/world/crownjewel_pvs.json, 5,055 nodes):** per layout, the nodes the PVS ever
hides and their distinct "hidden in" cell sets: layout 2 (the race above): 75 cells, **3,371 nodes never hidden**
(one set: merged freely), 1,684 hidden in 499 distinct sets (the largest 29 nodes, 203 singletons); layout 0: 18
cells, 3,966 never hidden, 1,089 in 133 sets; layout 9: 147 cells, 1,698 never hidden, 3,357 in 1,250 sets. So exact
sets keep two thirds of the nodes fully mergeable and split the rest finely. Planned: cluster the hidden nodes by
similar sets within a 256 m cell and hide a merged group only in the cells where **all** its members are hidden (the
intersection: never hides anything visible; some of the PVS saving given up where sets differ), the cluster size
chosen by measuring draws against PVS-hidden surfaces.

**Phase 2, first version (2026-12-08 21:30): the PVS for merged meshes, exact sets.** `_merge_baked` adds each
source's "hidden in" cells (this layout) to the group key; `_pvs_tick` hides a merged mesh in those cells with its
sources (`_merge_pvs`; `FM3_MERGE_PVS=0` off; `FM3_MERGEPVS_TOGGLE=1` a same-boot A/B with paired paused pictures).
Live, single cockpit in-car, hybrid (the merged meshes are the reflection cube's): CrownJewel layout 2 750 baked
meshes -> 628 merged (333 without the split), merged meshes in 75 cells; **the cube's draws 842 -> 653.5 a frame
(-22 %)**, fps median 429 vs 428 (means 428 vs 471, noisy); the paused pictures across the switch identical (mean
|diff| 0.0, two pairs): on by default. Next: the similar-set clustering (fewer merged meshes), then phase 3.

## The full merge on the screens again, after the 1024 m cells (2026-12-10 ~00:30)

- **Same boot, CrownJewel triple** (`FM3_MERGE_BAKED=1 FM3_MERGE_TOGGLE=1`, `out/live/mrg_cj`): 953 baked meshes -> 665
  merged at the grid, 1,020 -> 838 for the race layout; fps paired median **-0.2 %** (n 84; medians 269 off / 277 on).
- **Tracy, triple race, CrownJewel** (`godot_tracy.dll` of 12-08; `out/live/tracy_tri1210`, merge `tracy_tri1210m`; separate
  boots, ~11,300 frames each). The frame is **CPU-bound**: the wait for the GPU is 0.006 ms a frame.

  | ms a frame | hybrid (default) | full merge |
  |---|---|---|
  | whole frame (Main::iteration) | 3.52 | 3.57 |
  | script | 0.72 | 0.73 |
  | render viewports | 1.36 | 1.38 |
  | of it culling (81 calls) | 0.63 | 0.52 |
  | draw lists | 0.58 | 0.59 |
  | render graph commands | 0.53 | 0.54 |
  | **present (vkQueuePresentKHR)** | **0.56** | 0.55 |
  | scene update | 0.15 | 0.15 |

  The merge takes 0.11 ms off culling and nothing off the draw lists or the graph: step 1's merge (the baked family only,
  ~950 of the ~5,900 meshes) does not reach what the CPU spends. **Present is 0.56 ms (16 % of the frame)**: the windowed
  present through the compositor; the Eyefinity fullscreen test (PLAN-NEXT 6) goes at that, no picture change.
- **So for the track merge:** phases 4-6 (the fm3_blend family, layouts, shadows) would have to cut culling and the per-view
  lists much more than step 1 did to show; culling scales with the number of mesh instances (CrownJewel 5,912 since the
  cells), the draw lists with the draws per view. Before more merging: measure the per-view list cost against draws
  (the cube's 6 faces, the shadows, the three screens) to see which views carry it.
- **Paused views, same boot** (`out/live/mrg_pause`; `FM3_MERGE_TOGGLE=1`, the game paused, so each pair is the same
  picture): in-car, the screens' draws 2,564 -> 2,228 (-13 %) with the merge, fps 245-248 -> 251-255 (**+2.5 %**, about
  0.1 ms for 336 draws, ~0.3 us a draw); the post-race view (wide, ~4.9 M primitives) 3,252 -> 2,892 draws, fps 207-211 ->
  204-207 (**-1.5 %**: there the GPU side of the merged meshes shows). So a draw costs ~0.3 us of CPU at triple; the
  screens' ~2,200-3,300 draws are ~0.7-1 ms of the 3.5-4 ms frame. A merge phase that takes another ~13 % of the screens'
  draws is worth ~+2-3 % in-car; all of the track's draws together at most ~+20-25 %, and only where the GPU has room.
