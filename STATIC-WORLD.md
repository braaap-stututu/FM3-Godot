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
