# Making the Godot renderer faster (research, 2026-11-30)

A desk study only. Nothing was run for it: no Godot, FM3 or Python. It is based on the viewer's code
(`godot/viewer/world_view.gd`, the shaders, `project.godot`, `triple_cameras.gd`), the measurements already in
`LIVE.md` ("Optimizing" and "Optimizing, round 2") and `HANDOFF.md`, the Godot 4.4 to 4.7 release pages and docs, and
the Godot **4.7-stable engine source** (fetched from GitHub; the line references below are to that tag).

Each claim is marked:

- **[code]**: checked in our code.
- **[engine]**: checked in Godot's source or class reference.
- **[docs]**: from the Godot docs or release notes.
- **[exp]**: general experience or estimate, not verified for this setup.

## What limits us today

The measurements we already have show the viewer is **CPU-bound on render submission**, not on the GPU. From `LIVE.md`:

- MSAA, the shadows' GPU cost and the crowd's 36 M triangles changed almost nothing.
- Every reduction in draw calls showed up directly in fps.

Working out a cost per draw from round 2 [exp, derived from our numbers]:

- The cars' small parts stopped casting shadows: 204 fewer shadow draws, and fps went from ~50 to ~52.5. That is
  ~0.95 ms, or **~4.7 µs per draw**.
- The car-body merge gave the same order: ~570 draws for ~5 ms (that one also saved scene-graph work).

So every 1,000 draws removed is worth roughly 4-5 ms on the 9800X3D. At today's 74 fps (13.5 ms a frame), cutting
1,000 draws would bring it to ~110 fps.

On top of that, our GDScript takes ~7 ms a frame (cars 2.7, exposure 1.3, feed 1.3, packets 0.9), and it runs
serially with the render work.

Most of the list below therefore aims at **fewer draws per frame across all passes** and **less main-thread script**.
GPU-side items (MSAA, upscaling, shader cost) only matter once those are fixed, and again at triple 1440p.

## Top 10 actions (prioritized)

| # | Action | Expected gain | Cost / risk |
|---|---|---|---|
| 1 | **A/B test turning off the depth prepass** (`rendering/driver/depth_prepass/enable=false`; can be changed at run time) | Every opaque object is drawn twice in Forward+ today: up to ~30-40% of the main view's submission. **Measure first.** | One line; GPU overdraw goes up (our track shaders are cheap); the picture should be unchanged |
| 2 | **Keep the sun's shadows out of the SubViewports** (cube faces, mirrors, exposure view) with light `layers` against the camera `cull_mask`, plus a shadowless "sun" for those views | Cube ~110 shadow draws per face (~220 a frame), plus 4 cascades for each mirror update and each exposure update | Small; the track shader needs a directional light to be lit at all (see 2) |
| 3 | **One shadow-only proxy per car** (merged opaque body, `SHADOWS_ONLY`), the real parts `cast_shadow = OFF` | Shadow draws ~694 -> ~40-170 (8 cars x 4 cascades x 1-5): **~2-3 ms** | Medium (merge code exists: `_merge_car_body`); damage and parts that came off must update the proxy |
| 4 | **Merge the track further with texture arrays** (`sampler2DArray` with a per-vertex layer), per material family and spatial cell | Main view ~1,800-2,200 draws -> a few hundred; the cube and the triple views gain the same | Large (exporter + track shaders); textures must be grouped by size and format |
| 5 | **A lighter world for the reflection cube**: a separate `World3D` with the same meshes, unshaded, a nearer far plane, no props or crowd | Cube ~1,000 + ~230 draws -> a few hundred | Medium; reflection fidelity (barely visible on paint) |
| 6 | **Retry `--render-thread separate`**, doing the RenderingDevice calls through `RenderingServer.call_on_render_thread` | Overlaps our ~7 ms script with rendering: up to ~1.3-1.5x when both sides are large | Medium; the setting is marked experimental in 4.7 |
| 7 | **Cut the script's per-frame cost**: exposure sum in C++ (mipmaps), cars moved as a few nodes, nothing looked up or allocated per frame | ~2-4 ms of the 7 ms | Small to medium |
| 8 | **Occlusion culling with generated occluders** (`ArrayOccluder3D` from big opaque geometry: buildings, stands, hills), once the track is in cells (4) | Street tracks (CrownJewel, Amalfi): large fewer draws behind buildings; open tracks: little | Medium; costs CPU per viewport; false culling if occluders are wrong |
| 9 | **Visibility ranges from the game's own per-instance LOD distances** (.pvs 80 / 160 / 240 m) instead of by size | Small on CrownJewel (already merged); more on prop-heavy tracks | Small; uses the game's own data, so no Sebring-style mistakes |
| 10 | **Triple screen: three SubViewports, one shared cube / mirror / exposure, side screens with a cheaper sun** (layer trick); measure before an engine multiview patch | Keeps triple cost near 2-2.5x single, not 3x+ | Small for the layer trick, large for the patch |

Also worth a 5-minute A/B: **`--rendering-driver d3d12`** against Vulkan. Different drivers have different
per-draw CPU cost [exp], and Godot 4.6 made D3D12 the default for new Windows projects [docs].

## 1. Draw calls: the main lever

### 1.1 The depth prepass (biggest cheap experiment)

- **What [engine].** In Forward+ the opaque pass is preceded by a depth-only pass over the same opaque list when
  `rendering/driver/depth_prepass/enable` is true (the default). See `render_forward_clustered.cpp` in 4.7-stable,
  line 2113:
  `depth_pre_pass = (force_depth_pre_pass || GLOBAL_GET_CACHED("rendering/driver/depth_prepass/enable")) && depth_framebuffer.is_valid()`.
  It is forced on only when opaque stencil is used. The class reference says it "can be changed at run-time", and that
  it may reduce performance in scenes with few occluded surfaces.
- **Why it applies [code]:**
  - Our track shader `fm3_baked.gdshader` is two texture reads and a mix. There is no expensive per-pixel lighting for
    the prepass to save.
  - We use none of the features that need the prepass (SSAO / SSIL / SSR / SDFGI). The env settings in
    `world_view.gd` only set the tone mapper.
  - So the prepass is mostly a second submission of ~1,500+ opaque draws on a CPU-bound frame.
  - Caveat [exp]: depth-only draws are cheaper per call than colour draws (simpler pipeline, fewer uniform-set
    binds). Removing them saves less than 2x the opaque cost; how much less has to be measured.
- **Risk:**
  - More GPU overdraw: the car paint is the only heavy shader, and cars are small on screen.
  - Alpha-scissor foliage and fences are then shaded where they are hidden [exp]. The 7900 XTX has a lot of headroom
    today; check the RX 6650 XT too.
  - The picture should not change. Opaque depth is still written in the colour pass, so `hint_depth_texture` users
    (the opt-in fog pass) still work [exp].
- **How:**
  - Add an env switch in `_init` that calls `ProjectSettings.set_setting("rendering/driver/depth_prepass/enable", false)`
    (allowed at run time per the docs), or put `rendering/driver/depth_prepass/enable=false` in `project.godot`.
  - Measure `FM3_FPS_LOG=1` draw calls plus fps, then `live_smooth.ps1 -Seconds 60` both ways in the same boot.
  - Check `compare.gd` gives a difference of ~0.
  - Also add GPU time (see 9) to see whether the GPU becomes the limit.

### 1.2 Merge the track further: texture arrays

- **What.** The track groups are split by (shader, albedo texture, lightmap, parameters).
  - The lightmap atlas already merged groups that differ only by lightmap page: RoadAtlanta went from 5,943 to 1,949
    draws and from 136 to 188 fps [code/LIVE.md].
  - What still splits groups is mostly the **albedo texture**.
  - Put the albedo textures of one size and format into a `Texture2DArray`. Godot spatial shaders support
    `sampler2DArray` [docs]. Write the layer index per vertex (e.g. `CUSTOM0.x`, or a spare UV2 / COLOR channel). Then
    every group that shares a shader and parameters, inside a spatial cell, becomes one mesh.
  - Unlike an atlas, array layers keep `repeat` wrapping and their own mips [exp]. That is what blocked atlasing the
    albedos.
- **Why here:**
  - Main view ~1,800-2,200 draws [LIVE.md].
  - At ~4.7 µs a draw, ~1,500 fewer is ~7 ms.
  - The cube faces, mirrors and the three triple views pay it again each.
- **Cells:** merge per material family **and** spatial cell (e.g. 100-200 m) so frustum culling keeps working.
  Today's merged groups span the whole track. That is why `root.mesh_lod_threshold = 0.0` had to be set
  (`world_view.gd` line ~293), and why occlusion culling (1.4) cannot work yet.
- **Cost / risk:**
  - Exporter work in `fm3_track_export.py`, plus a layer-aware variant of `fm3_baked` / `fm3_blend*`.
  - BC1 and BC3 textures need separate arrays, one per size.
  - VRAM is unchanged: same texels.
  - Alpha-tested and blended materials stay separate. Blended ones have to be sorted anyway [docs].
- **Measure:** `--bench 600` on the frozen grid offline (as RoadAtlanta's 136 -> 188 was measured), then live with
  `FM3_FPS_LOG`.

### 1.3 Automatic instancing and MultiMesh

- **[docs]** Forward+ instances automatically when MeshInstance3Ds share **the same mesh and material**. It applies to
  opaque and alpha-scissor / alpha-hash materials only, not alpha-blend. It does not happen on Mobile or Compatibility.
- Our track and car meshes are each unique, so automatic instancing does nothing for them today.
- Where it could help:
  - Repeated .pvs props (barriers, cones, trees) **if** they were kept as instances of one mesh, not baked into world
    groups. Their per-instance lightmap (a different texture-table entry per instance) breaks it.
  - That can be fixed with an atlas page plus an `instance uniform vec4 lm_rect`.
  - Whether instance uniforms keep automatic instancing in Forward+ is **not verified**. Test with a 1,000-copy
    scene and `RENDER_INFO_DRAW_CALLS_IN_FRAME`.
- MultiMesh is already used for the crowd (512 m cells, 1,945 -> few MultiMeshes) and the skid marks. Nothing more to
  gain there.

### 1.4 Occlusion culling (OccluderInstance3D)

- **[docs]** Occluders are rasterized on the CPU (Embree) into a low-resolution buffer. An object is culled only if
  its AABB is completely hidden.
  - Occluders can be made at run time: `ArrayOccluder3D` with `set_arrays()`. Moving occluders is expensive;
    toggling their visibility is cheap.
  - Settings: `rendering/occlusion_culling/use_occlusion_culling`, `.../occlusion_rays_per_thread`,
    `.../bvh_build_quality`. At run time: `get_tree().root.use_occlusion_culling = true`.
  - The docs say Forward+ already gains less than Mobile because of the depth prepass. That gain is GPU-side. On a
    CPU-bound frame, every culled draw is a submission saved [exp].
- **Why it might apply:** street circuits (CrownJewel's city, Amalfi) and stands or hills hide a lot.
- **Why not yet:**
  - Whole-track merged groups are never fully hidden. This only pays after the cell split (1.2).
  - Also exclude moving cars and the crowd from occluder baking; `cull_mask` is in the docs.
- **What the game ships:** the game's `.pvs` is **not** a potentially-visible set. FM3-FORMATS.md decodes it as
  placements: textures, shaders, instances with LOD distances, models.
  - FM4's v27 has "cells", not decoded for FM3. So there is no ready-made visibility data to reuse.
  - Generate the occluder geometry in the exporter: large opaque faces of buildings, walls, stands and terrain,
    simplified. Write it as an extra glTF node or a `.occ.bin` and load it into `ArrayOccluder3D`.
- **Cost:**
  - CPU raster per viewport [exp: the engine keeps occlusion buffers per viewport]. With the cube and mirrors,
    disable it for those cameras if it costs more than it saves.
  - False culling if occluders stick out of the real geometry.
- **Measure:** fps and draw calls on CrownJewel grid, chase and in-car, `compare.gd` on several views (false
  culling shows as holes).

### 1.5 Visibility ranges / HLOD

- By-size ranges were turned off: on Sebring they hid visible scenery [LIVE.md].
- The game itself gives **per-instance LOD distances** in the .pvs (80 / 160 / 240 m for barriers, -1 for vegetation;
  FM3-FORMATS.md). Using exactly those keeps us as conservative as the game.
- Only meaningful for meshes that stay separate (props), so the gain is small on CrownJewel (64 of 1,928 meshes were
  even candidates). Do it when the exporter is touched anyway.
- For the triple side screens and the cube, a coarser per-viewport rule is possible with layers (see 3).
- Godot's automatic mesh LOD is moot here [exp]:
  - Runtime `GLTFDocument` loading does not generate LODs. Only the editor import does.
  - `mesh_lod_threshold = 0.0` / `4.0` on our viewports therefore changes nothing. Don't spend time on it.

### 1.6 Material count and state changes

- Godot sorts the opaque list by shader and material. Fewer distinct `ShaderMaterial`s mean fewer pipeline and
  uniform-set binds [exp].
- Per-surface materials that differ only by a few uniforms can share one material:
  - Move the per-object values into `instance uniform`s (`GeometryInstance3D.set_instance_shader_parameter`), or
  - Into the vertex data.
  - Per car, paint colour and damage already flow through uniforms. Check whether the library cars create one
    material per surface per car (8 x ~13 after the merge).
- **Avoid per-frame `set_shader_parameter` on many materials** [exp]. Each call marks the material dirty and
  re-uploads its uniform buffer. For values that are the same everywhere (fog, sun, car-shadow data), the global
  shader parameters we already use (`fm3_fog_*`, `fm3_car_k`) are the right tool.

## 2. Shadows

- **Already done [code]:**
  - The track does not cast (`sun.shadow_caster_mask = 0xFFFFF & ~STATIC_LAYER`, line ~625; caster mask is new in
    4.4 [docs]).
  - Small car parts don't cast.
  - The crowd doesn't cast.
  - 4 cascades over 250 m, 4096 atlas (8192 only with `FM3_SHADOW_HQ=1`).
  - The remaining ~694 shadow draws are **cars x 4 cascades**.
- **Shadow proxy per car (top-10 #3):**
  - Build one merged mesh of each car's opaque body (plus 4 wheel proxies, or the wheels merged at rest) with
    `cast_shadow = SHADOW_CASTING_SETTING_SHADOWS_ONLY`, a plain depth material, and the visible parts `OFF`.
  - Expected: ~170 casters -> ~8-40, so ~500-650 fewer shadow draws, **~2.5-3 ms** [exp, from the ~4.7 µs a draw].
  - Damage: rebuild the proxy after a damage change (the dent data already exists). Parts that came off simply drop
    out of the proxy.
  - Measure with `FM3_FPS_LOG=1` (shadow draws), and check the car shadows' area with `compare.gd` (the round-2 check
    was 0.0).
- **Cascades:** 2 splits gave ~+1 fps when shadows were not the bottleneck [LIVE.md]. After the proxy, cascades cost
  little: keep 4 for quality.
- **Not available:** a cached / static shadow map for the directional light. Godot 4 re-renders directional cascades
  every frame and per viewport [exp]. LightmapGI shadowmasks (4.4) need Godot's own lightmaps, not ours.
- **SubViewports draw their own sun shadows.** `LIVE.md` says "Godot has no per-viewport switch for directional
  shadows". That is true as a setting, but **verified [engine]**: `renderer_scene_cull.cpp` (4.7-stable line ~3363)
  skips a directional light whose instance `layer_mask` is not in the camera's visible layers:
  `if (!E->visible || !(E->layer_mask & p_visible_layers)) continue;`. So:
  - Put the real sun on its own layer bit (`sun.layers = SUN_MAIN_LAYER`). Only the main camera (and the triple
    centre) has that bit in its `cull_mask`.
  - Add a second DirectionalLight3D, same direction and colour, **`shadow_enabled = false`**, on `SUN_AUX_LAYER`.
    The cube, mirror and exposure cameras see only that one.
  - This is needed because `fm3_baked` lights the world only through `light()` (`DIFFUSE_LIGHT +=` for directional
    lights). With no directional light at all, the track would go black. With the shadowless sun, `ATTENUATION = 1`:
    the baked look, no car shadows in the reflections and mirrors.
  - Saves the cube's ~110 shadow draws per face (LIVE.md) and 4 cascades per mirror and exposure update.
  - Light `layers` (which cameras see the light) and `light_cull_mask` (which objects it lights) are different
    properties. Keep `light_cull_mask` as today on both.
  - The same trick gives the triple side screens a sun with 2 cascades over a shorter distance (section 6).

## 3. SubViewports: cube, mirrors, exposure

Current state [code]:

- **Live cube:** 6 SubViewports, 2 faces a frame (`UPDATE_ONCE` in turn). Each face is 90° with a 3,000 m far plane,
  `cull_mask` without the cars, cockpit and crowd, and `positional_shadow_atlas_size = 0`.
- **Mirrors:** one of three rendered per frame.
- **Exposure view:** 128x72 every 10 frames, with the main camera's full `cull_mask`.

Proposals:

- **Cube on a cheaper world (top-10 #5):**
  - Use `SubViewport.own_world_3d` / `world_3d = cube_world`: a second `World3D` holding MeshInstance3Ds that
    **share the same Mesh resources** (no extra VRAM), with an unshaded variant material (albedo x lightmap, fog), and
    no props under ~2 m or crowd.
  - With the merged / arrayed track (1.2) this is a few dozen draws per face, and no sun, so no shadow passes.
  - A nearer far plane (the game's fog ends at ~1,600 m on Ladera, FM3-FORMATS.md) and coarser cells for this world
    only.
  - Risk: the reflections change a little. Compare paint regions with `compare.gd`.
  - Cheaper first step: only the shadowless-sun layer trick (section 2) and `far` 1,000-1,500 m (300 / 150 m gave
    ~37 fps vs 31, LIVE.md).
- **Mirrors:**
  - The same shadowless sun.
  - Leave out `CROWD_LAYER` and small props. The mirror camera uses `0xFFFFF & ~COCKPIT_LAYER`, which includes the
    crowd [code].
  - The mirror is 864x192 and far-limited (`MIRROR_FAR`): GPU cost is negligible; it is all submission.
- **Exposure:**
  - Its camera copies `cam.cull_mask`, so every 10th frame draws the whole scene **plus 4 shadow cascades** at
    128x72. That is a periodic spike in frame time, visible in `live_smooth.ps1` as a 10-frame pattern [exp].
  - Give it the shadowless sun and leave out the crowd and small props: luminance is dominated by sky and track.
  - Check that L is unchanged (L 0.4085 was the reference).
- **Exposure sum [code]:**
  - `_expo_sum` loops `get_pixel()` over 9,216 pixels in GDScript (RGBAH: a half-to-float conversion per call).
  - Replace with `im.generate_mipmaps()` (C++) and read the 1x1 mip, or reduce on the GPU.
  - Expected ~1 ms every 10 frames removed, so a hitch removed rather than fps.
  - Check that L stays the same to 3 decimals. Mip averaging of a 128x72 non-power-of-two image is slightly uneven:
    use a 128x64 or 64x32 viewport.
- **Updating:**
  - `UPDATE_ONCE` / `UPDATE_DISABLED` is correct.
  - Note [exp]: a SubViewport in `UPDATE_DISABLED` costs nothing to render, but its nodes are still processed and its
    cameras' transforms updated.
  - Cube faces at the camera position each frame are fine.
- **Godot 4.7 [docs]:** "each render pass gets its own environment uniform buffer". This removes copy dependencies
  between passes. It may already help many-viewport frames like ours; nothing to do.
- **Godot 4.6 [docs]:** reflection probes are now octahedral maps, cheaper to update. Our live cube is our own
  6-viewport cube read by the paint shader, not a ReflectionProbe, so this does not apply.
  - A `ReflectionProbe` with `UPDATE_ALWAYS` would be the engine-side alternative. It still renders 6 faces of the
    whole scene with its own cull mask, so it would not be cheaper per face [exp].

## 4. Anti-aliasing and resolution scaling (GPU side; matters at triple 1440p)

- **Available in 4.7 [engine, `Viewport.xml` 4.7-stable]:** scaling modes are bilinear, FSR 1, FSR 2.2, MetalFX
  spatial / temporal (Apple only) and nearest (new in 4.7). **There is no FSR 3 and no frame generation** in stock
  Godot 4.7.
- **AA [docs]:** MSAA 2/4/8, TAA, FXAA, and SMAA 1x (new in 4.5).
  - FSR 2 brings its own temporal AA ("Use TAA" is ignored with it), and MSAA adds little to it.
  - Mip bias is applied automatically with scaling (`log2(scale)`, minus 0.5 with TAA).
- **For us today:** CPU-bound, so lowering resolution gains ~nothing until items 1-3 land. Keep **MSAA 4x**: it
  matches the game, and FM3's look depends on it.
- **At triple 1440p** (3 x 2560x1440 x 4x MSAA = ~44 M samples a frame) the GPU may become the limit, especially on
  the RX 6650 XT. In that order [exp]:
  1. MSAA 2x + SMAA, or MSAA 2x on the side screens only (per-SubViewport `msaa_3d`).
  2. `scaling_3d_scale` ~0.8 with FSR 1 on the side screens (per viewport).
  3. FSR 2 last. It needs correct motion vectors. Our crowd skinning happens in the vertex shader, and the
     screen-texture glass and alpha-tested fences tend to ghost with temporal methods. Expect artefacts.
- Measure GPU time per viewport (section 9) before deciding.

## 5. Shaders and pipelines

- **Ubershaders (4.4) [docs]:** while a specialized pipeline compiles in the background, Godot draws with a generic
  one, so no hitch. The pipeline cache is on by default (`rendering/rendering_device/pipeline_cache/enable`, 4.7
  ProjectSettings) and persists in `user://`.
  - Remaining risk: the first appearance of a new car or material may cost a frame.
  - Check `live_smooth.ps1` for single long frames when cars load. If found, draw each library car once into a tiny
    hidden SubViewport at load, as a warm-up.
  - The **shader baker (4.5)** only works on export, so it does not apply to our `--path` runs.
- **Per-pixel cost** (GPU, so secondary):
  - `fm3_baked` is cheap. It uses `light()` only for the car-shadow term; that is fine.
  - `textureQueryLod` for alpha-scissor materials only.
  - `cull_disabled` on every track material (render_mode survey of the viewer's shaders) rasterizes back faces too.
    Use `cull_back` where the game culls (most solid track pieces) [exp]: small GPU gain, risk of missing faces if
    the winding is not consistent.
  - The car paint (234 lines, 6 cube textures) is the heaviest shader, but the cars cover little of the screen.
- **Screen-texture reads [code]:**
  - `fm3_carglass` uses `hint_screen_texture`. Godot then copies the opaque picture once per viewport per frame;
    with MSAA, a resolve first [exp].
  - LIVE/HANDOFF already measured glass in gamma space at ~10% (32 -> 29 fps at the time).
  - The opt-in fog pass (`FM3_FOG_PASS=1`) also needs the depth texture. Keep it opt-in.
- **Half precision:** only the **Mobile** renderer uses fp16 (4.5) [docs]. Not a Forward+ setting. Skip.
- **`rendering/shading/overrides/force_vertex_shading`:** irrelevant. We don't use Godot's lighting model on the track.

## 6. Triple screen

Current code [code]: `triple_cameras.gd` makes **three SubViewports** (2560x1440 each, `UPDATE_ALWAYS`, frustum cameras
rotated about the eye point, ReGPU's `triple::View` math).

- **Each view is a full Godot render.** Culling, submission, shadow cascades (the directional shadow is computed per
  camera) and the screen-texture copy are paid three times.
  - Every per-draw saving above therefore pays 3x at triple. Do 1-3 first and measure triple with `--bench`
    (`--triple <layout>`), the M6 target.
- **Shared things [code + exp]:**
  - The live cube, mirrors and exposure must be computed **once**, not per screen. They already are: they depend on
    the car and the camera, not the screen.
  - The exposure should measure the centre view (the game's luminance pass sees its own single camera).
- **Side screens with a cheaper sun (verified mechanism, section 2):**
  - Main sun on `SUN_MAIN_LAYER`, seen only by the centre camera.
  - A side sun: same direction, `SHADOW_PARALLEL_2_SPLITS`, `directional_shadow_max_distance` ~80-120 m, on
    `SUN_SIDE_LAYER`, seen by both side cameras.
  - The two side views still each draw their own cascades. The engine has no shadow-map sharing between cameras.
  - Side cameras can also leave out small props and the crowd by layer, as the game does (the game also has
    reduced-detail side views [exp]).
- **One wide camera instead of three:**
  - Not equivalent. A single planar frustum across three angled monitors gives stretched side screens, and the
    planar projection fails beyond ~120° horizontal FOV.
  - Possible as an approximation (one cull, one shadow set, then a per-screen warp in a post pass). It distorts
    geometry and needs over-rendering at the edges. Not recommended against ReGPU's exact views.
- **Multiview [engine]:**
  - `RendererSceneRender::MAX_RENDER_VIEWS = 2` in 4.7-stable (`renderer_scene_render.h`), so stock multiview cannot
    draw 3 views in one pass.
  - Raising it to 3 (the "Godot 3-view multiview patch" middle option in ARCHITECTURE.md) gives one cull over the
    combined frustum, **one shadow set** and one submission with `VIEW_INDEX`.
  - Requires: an engine fork, layered framebuffers of equal size, and our shaders being multiview-safe (most are;
    `hint_screen_texture` / depth reads need `VIEW_INDEX`).
  - Big win for submission (~3x fewer draws). Large effort. Only if M6 measurements say three SubViewports are short.

## 7. GDScript per-frame cost (~7 ms today)

From `LIVE.md`: cars 2.7, exposure 1.3, feed 1.3, packets 0.9 ms.

- **Exposure:** see section 3 (`generate_mipmaps`, a smaller view). ~1 ms.
- **Cars:**
  - Move one node per car and wheel. After the merge, set the parent's `transform`, not `global_transform` of many
    children (each `global_transform` set computes an inverse and propagates notifications) [exp].
  - Or drive the car instances directly with `RenderingServer.instance_set_transform` on RIDs, bypassing the scene
    tree: ~5-10x cheaper per object [exp].
  - Don't call `find_child`, `get_node` with paths, `String` formatting or `set_shader_parameter` per frame unless the
    value changed.
- **Packets:** parse with `PackedByteArray.decode_*` / `to_float32_array()` in bulk, not per field. Or do the UDP read
  and parse on a `WorkerThreadPool` task and only hand finished structs to `_process` [exp].
- **Feed** (the game's frame copy): if it copies into an `Image` and `ImageTexture.update()` every frame, that is a CPU
  memcpy plus upload. Keep it on its own path; with stage B and no menu, skip it entirely.
- **Render thread (top-10 #6):**
  - `rendering/driver/threads/thread_model` = separate (`--render-thread separate`). Experimental in 4.7: "known
    bugs ... crashing, especially when using particles or resizing" [docs].
  - The earlier test gave ~55 fps with the synchronous read and nothing on top of the async one, but the async read
    then **failed**, so that combination was never really measured.
  - Use `RenderingServer.call_on_render_thread(callable)` (exists in 4.7 [engine]) for `texture_get_rd_texture` /
    `texture_get_data_async`.
  - Potential: script time and render submission overlap, so the frame becomes max(script, render), not their sum.
  - Measure: `live_smooth.ps1` fps and frame-time spread; stability over a long race.
- **Profiling tools:** Godot 4.6 added Tracy / Perfetto / Instruments tracing support for scripts [docs]. It probably
  needs an engine build with the profiler enabled (not checked). Without a rebuild, our `_pf()` markers and
  `Performance.TIME_PROCESS` are enough.

## 8. Textures, VRAM, loading

- **Already [code]:** textures BC1 / BC3 with mipmaps at load (`_bind_textures`: `Image.compress(COMPRESS_S3TC)`),
  anisotropic filtering off (as the game). Runtime sampling is already optimal.
- **Load time only:**
  - The game's textures are DXT already. We decode them to PNG in the exporter and re-compress at load, which is slow
    and costs quality twice.
  - Writing `.dds` (or Godot `.ctex`) in the exporter and loading with `Image.load_dds_from_buffer` / `ResourceLoader`
    would skip both [exp; check the 4.7 API].
  - Matters for the live track switch (FM3T restart) and Motegi's slow start, not for fps.
- **Texture streaming:** none in stock Godot 4.7 (not in the 4.4-4.7 release notes) [docs, absence]. VRAM: 24 GB on the
  7900 XTX is ample; on the RX 6650 XT (8 GB) watch `Performance.RENDER_VIDEO_MEM_USED` for big tracks plus 8 library
  cars.

## 9. Measuring

- **fps / smoothness:** `frame-ir\tools\live\live_smooth.ps1 -Seconds 60` (live), `--bench N` in `world_view.gd`
  (offline, frozen, 60 warm-up frames). Compare variants **within one boot** (CLAUDE.md).
- **Draws per pass:** `FM3_FPS_LOG=1` prints main / shadow / cube draw calls and our `_pf` script times.
  - Add the mirrors and the exposure view to that print. They are the remaining unaccounted viewports.
- **CPU vs GPU per viewport (add this) [engine]:**
  - `RenderingServer.viewport_set_measure_render_time(vp_rid, true)`, then `viewport_get_measured_render_time_cpu()` /
    `_gpu()` and `RenderingServer.get_frame_setup_time_cpu()` (all in the 4.7 class reference).
  - This tells, per variant, whether we are CPU- or GPU-bound. Needed before any AA / scaling decision.
  - For deeper GPU work: Radeon GPU Profiler on the 7900 XTX [exp].
- **Pictures:** `compare.gd` against the previous variant (unchanged ~0.1) and against the game (`live_compare.ps1`).

## 10. Forward+ vs Mobile vs Compatibility

- **Mobile [docs]:**
  - No depth prepass.
  - Lower bandwidth (subpasses), fp16 (4.5).
  - Can beat Forward+ "in simple scenes".
  - **No automatic instancing**, a limit of 8 lights per mesh, no FSR 2 / SSR / SSAO / SDFGI.
  - Our content is close to "simple": baked lighting, one sun.
  - But our cost is CPU submission, which Mobile does not reduce. Disabling the prepass in Forward+ (1.1) gets the
    same main benefit.
  - Worth **one** A/B run (`--rendering-method mobile`; our shaders should compile: `hint_screen_texture`,
    `hint_depth_texture` and `textureQueryLod` exist there) [exp]. Not a direction to invest in unless it wins clearly.
- **Compatibility (OpenGL):** no. It has no RenderingDevice, so it would break the async exposure readback and the
  ReGPU feed path, and it has weaker MSAA and shadows.
- **Driver:** Vulkan vs D3D12 is a cheap A/B (`--rendering-driver d3d12`) [exp]. Keep Vulkan unless D3D12 wins
  clearly: ReGPU and the game feed are Vulkan-side.

## 11. Project settings worth setting

In `frame-ir\godot\project.godot`; most can also be set at run time:

- `rendering/driver/depth_prepass/enable` -> A/B (1.1).
- `rendering/lights_and_shadows/directional_shadow/size` = 4096 (default) unless `FM3_SHADOW_HQ`.
  `.../soft_shadow_filter_quality`: low is cheap; GPU only.
- `rendering/occlusion_culling/use_occlusion_culling` -> only with occluders (1.4).
- `rendering/limits/spatial_indexer/threaded_cull_minimum_instances` (default 1000): culling goes multithreaded
  above it. We have 2,000-3,000 instances, so it is already threaded. Lowering it (e.g. 256) can help the SubViewports
  whose cull lists are smaller [exp]. Cheap A/B.
- `rendering/rendering_device/pipeline_cache/enable` = true (default; keep).
- `application/run/max_fps` / vsync: already off for measuring.

## 12. What not to bother with

- **GPU-only knobs while CPU-bound:** lowering MSAA, resolution scaling, cheaper shadow filtering, shader
  micro-optimization. Round 2 measured MSAA and shadows as ~0 gain. Revisit only when GPU time per viewport says so,
  or at triple 1440p.
- **Godot's mesh LOD:** not generated for runtime glTF loads, and our merged meshes defeat it anyway.
- **SDFGI / VoxelGI / LightmapGI / SSR / SSAO / shadowmasks:** we use the game's baked lightmaps.
- **FSR 2 / TAA now:** ghosting risk with the shader-skinned crowd, alpha-tested fences and screen-texture glass; no
  CPU gain.
- **Half precision, Mobile-specific features, foveation, area lights (4.7), HDR output (4.7):** no fps effect for us.
- **More crowd work:** done (512 m cells, no shadow, out of the cube).
- **Visibility ranges by size:** proven harmful (Sebring). Only the game's own distances (1.5).
- **The M9 custom Vulkan backend** before items 1-6 are measured. The draw count is still ~10x what it could be after
  merging.

## Sources

- Godot 4.4 release notes: ubershaders, shadow caster mask, vertex shading, AgX, Betsy, D3D12 / Metal fallback:
  https://godotengine.org/releases/4.4/
- Godot 4.5 release notes: shader baker (export), stencil, SMAA 1x, Mobile fp16, specular occlusion:
  https://godotengine.org/releases/4.5/
- Godot 4.6 release notes: SSR overhaul, octahedral reflection probes, glow before tonemapping, D3D12 default for new
  Windows projects, Tracy / Perfetto profiling: https://godotengine.org/releases/4.6/
- Godot 4.7 release notes: per-pass environment uniform buffers, nearest scaling, HDR output, AreaLight3D:
  https://godotengine.org/releases/4.7/
- Resolution scaling (FSR 1 / 2, mip bias, MSAA / TAA interaction):
  https://docs.godotengine.org/en/4.7/tutorials/3d/resolution_scaling.html
- Occlusion culling: https://docs.godotengine.org/en/4.7/tutorials/3d/occlusion_culling.html
- Optimizing 3D performance (automatic instancing rules, MultiMesh, transparency, visibility ranges):
  https://docs.godotengine.org/en/4.7/tutorials/performance/optimizing_3d_performance.html
- Renderers overview (Forward+ / Mobile trade-offs): https://docs.godotengine.org/en/4.5/tutorials/rendering/renderers.html
- Internal rendering architecture: https://docs.godotengine.org/en/4.7/engine_details/architecture/internal_rendering_architecture.html
- Engine source, tag 4.7-stable:
  - `servers/rendering/renderer_rd/forward_clustered/render_forward_clustered.cpp` (depth prepass, line 2113; FSR 2
    path)
  - `servers/rendering/renderer_scene_cull.cpp` (directional lights filtered by the camera's layers, line ~3363;
    threaded cull threshold)
  - `servers/rendering/renderer_scene_render.h` (`MAX_RENDER_VIEWS = 2`)
  - `servers/rendering/rendering_server.cpp` (setting names and defaults)
  - `doc/classes/ProjectSettings.xml`, `RenderingServer.xml`, `Viewport.xml`
  - https://github.com/godotengine/godot/tree/4.7-stable
