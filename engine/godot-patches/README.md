# Our local Godot 4.7.2 patches

`fm3-local-4.7.2.patch` is the whole local diff of `..\..\..\..\godot-4.7.2-src` (the 4.7.2-stable release,
commit `ed1daf0`) that the viewer's Godot builds carry: the LibGodot DLL (`Godot\godot.windows.template_release.x86_64.dll`,
loaded by `Godot_libhost.exe` and by FM3 in process) and the Tracy build (`Godot\godot_tracy.dll`). The official
`Godot_v4.7.2-stable_win64.exe` (offline renders, `live_compare.ps1`) has none of them. Exported 2026-12-07.

## What is in it

| Change | Files | Switch | Measured (LIVE.md) |
|---|---|---|---|
| **32-bit colour buffers**: the 3D views render into R11G11B10 float instead of RGBA16F | `renderer_scene_render_rd.cpp` (`_render_buffers_get_preferred_color_format`) | `FM3_GD_COLOR_FORMAT=rgba16f` (upstream), `=rgb10a2` | offline triple 4x MSAA +11.7 %, live ~+11 %; pictures within a level or two |
| **No depth resolve after the transparent pass** unless depth of field, volumetric fog, TAA / upscaling, compositor effects or a debug view need it | `render_forward_clustered.cpp` (the "Resolve" step) | `FM3_GD_DEPTH_RESOLVE=1` (upstream) | offline +4.1 %, pictures equal |
| **Multiview for more than two views** (the triple screens as one XR render, `FM3_MULTIVIEW=1`): `MAX_RENDER_VIEWS` 4, shader `MAX_VIEWS` 4, sky arrays [4], an N-view combined camera, `render_camera` calling it for > 2 views | `renderer_scene_render.h/.cpp`, `renderer_scene_cull.cpp`, `scene_forward_clustered_inc.glsl`, `scene_forward_mobile_inc.glsl`, `sky.glsl` | used only with an XR interface of 3+ views (needs `xr/shaders/enabled`) | identical pictures, 9-11 % slower than three viewports: opt-in |
| **Parallel draw-list recording** in the render graph (secondary command buffers) | `rendering_device_graph.h/.cpp`, `rendering_device.cpp` (`SECONDARY_COMMAND_BUFFERS_PER_FRAME` 32) | `FM3_RD_THREADS>=2` | no measurable gain: off |
| **Tracy zones** (scene cull, forward clustered, render graph, SceneTree::process steps, Vulkan submit / present / acquire; empty in normal builds) | `profiling.h`, `scene_tree.cpp`, `renderer_scene_cull.cpp`, `render_forward_clustered.cpp`, `rendering_device_graph.cpp`, `rendering_device_driver_vulkan.cpp` | a build with `profiler=tracy` | measurement only |
| **Present on a thread of its own** (2026-12-07): `vkQueuePresentKHR` handed to a worker; the next acquire, resize or free of a swap chain waits for it | `rendering_device_driver_vulkan.h/.cpp` | `FM3_GD_PRESENT_THREAD=1` (read every 64 presents: a same-boot A/B can flip it) | live: no gain (213 vs 206 fps): the present's 1.3 ms is the driver waiting on the GPU (GPU 96 % busy); off |
| **Alpha-to-coverage materials in the opaque pass** (2026-12-07): materials writing ALPHA_SCISSOR_THRESHOLD and ALPHA_ANTIALIASING_EDGE drawn opaque with hardware alpha to coverage instead of blended in the transparent pass | `scene_shader_forward_clustered.h/.cpp`, `render_forward_clustered.cpp` | `FM3_GD_A2C_OPAQUE=1` (read at every shader compile: world_view.gd `FM3_A2C_TOGGLE` flips it and recompiles the cut-out shaders) | offline triple: draws 2661 -> 2133 but 324 -> 318 fps (the cut-outs' shading moves from the transparent pass to the opaque one, ~0.6 ms either way); live, one boot: 244.5 vs 261 fps median, means 249.1 vs 245.1, draws -13 %: off |
| **Counted indirect draws and the static world's hooks** (2026-12-12): `draw_list_draw_indexed_indirect_count` in the rendering device and its render graph (`vkCmdDrawIndexedIndirectCount`), the non-uniform texture indexing feature; `FM3StaticHooks {cull, draw}` called by the forward renderer before and inside the opaque pass | `rendering_device.h/.cpp`, `rendering_device_graph.h/.cpp`, `rendering_device_driver*.h/.cpp`, `render_forward_clustered.h/.cpp` | without an `FM3Static` object nothing is called (`FM3_STATIC=0` in the viewer) | STATIC-WORLD.md: triple live +15 to +24 % |
| **No blurred copies of the screen texture** (2026-12-12): the mip chain of the screen texture left out (nothing of ours reads it) | `renderer_scene_render_rd.cpp`, `render_forward_clustered.cpp` | `FM3_GD_SCREEN_MIPS=1` (upstream) | pictures equal |
| **The glass reads the resolved picture itself** (2026-12-12): with MSAA the screen texture is the resolved colour buffer, no full-size copy | `render_forward_clustered.cpp` (`fm3_screen_direct`) | `FM3_GD_SCREEN_COPY=1` (upstream) | live: the copy's 0.10 ms -> 0.01 |
| **Who waits for whom** (2026-12-12): every 5 s the CPU's time in the fence wait, acquire, submit and present, and the GPU's span a frame (first to last timestamp) and the gap to the next | `rendering_device_driver_vulkan.cpp`, `rendering_device.cpp` | `FM3_RD_TIMES=1` | a measurement |
| **A title's own final pass** (2026-12-12): `fm3_post_hook(render target, scene colour, framebuffer, size)` in the tonemapper's place; false = Godot's tonemapper | `renderer_scene_render_rd.h/.cpp` | without an `FM3Post` object nothing is called (`FM3_POST=0` in the viewer) | the game's bloom and exposure on the unclipped scene |
| **The static world's draws timed apart** (2026-12-15): while the frame profile captures timestamps, Godot's opaque draws and the static world's go into two draw lists with "FM3 Static Draw" between them | `render_forward_clustered.cpp` (`_render_list_with_draw_list`) | only with timestamps on (world_view.gd `FM3_GPU_PROFILE=1`) | measurement only |

The environment switches are read once, when the renderer first needs them (the process's environment: FM3 in
process, `bg_run.ps1 -Env`, or `set` before the host).

## Applying and building

```
cd godot-4.7.2-src
git checkout ed1daf0 -- .          (a clean 4.7.2 tree)
git apply ..\Godot\frame-ir\engine\godot-patches\fm3-local-4.7.2.patch
```

The normal DLL (VS 2022 Build Tools; run through `frame-ir\tools\bg_run.ps1`):

```
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat"
py -m SCons platform=windows target=template_release library_type=shared_library accesskit=no d3d12=no ^
    disable_path_overrides=no betsy_export_templates=yes "custom_modules=<Godot>\frame-ir\engine\modules" -j6
copy bin\godot.windows.template_release.x86_64.dll <Godot>\godot.windows.template_release.x86_64.dll
```

The Tracy build: the same with `profiler=tracy "profiler_path=<tracy-0.14.1>"`, copied to `<Godot>\godot_tracy.dll`
(a Tracy build and a normal build share `bin\obj`: rebuild the normal DLL after a Tracy one before installing it).
`lto=full` builds too (~5 min) but gave nothing live (LIVE.md, 2026-12-07).

When this diff changes, export it again: `git -C godot-4.7.2-src diff > frame-ir\engine\godot-patches\fm3-local-4.7.2.patch`.

## PGO build (2026-12-07: kept, live +5.5 % median / +5.8 % mean over three boot pairs)

MSVC profile-guided optimization of the LibGodot DLL. The build links two binaries (the DLL and a small console exe)
with the same linker flags, so build the DLL target alone, or the exe overwrites the profile database. The SCons option
is lowercase `linkflags` (and a path without spaces: SCons splits it).

1. Instrumented: the normal command plus `lto=full "linkflags=/GENPROFILE:PGD=E:\pgo2\fm3.pgd"
   bin\godot.windows.template_release.x86_64.dll`; copy the DLL beside the .pgd.
2. Training: a live in-process race with `FM3_LIBGODOT=<that DLL>` and the MSVC `bin\Hostx64\x64` folder (pgort140.dll)
   on PATH; the instrumented DLL starts in ~70 s. The test scripts kill the game at the end, and the counts are written
   only at a normal unload: dump them while it runs with `pgosweep.exe godot.windows.template_release.x86_64.dll
   E:\pgo2\fm3!1.pgc` (after the racing step, again after the post-race; scratchpad pgo_train2.ps1 did both).
3. Optimized: the same command with `/USEPROFILE:PGD=E:\pgo2\fm3.pgd` (the linker merges the fm3!N.pgc beside the
   .pgd; ~8 min); 56.6 MB, 151 hot functions for speed, the rest for size.

**Rebuilt 2026-12-08 ~16:30** with the day's FM3Live additions (bake_arrays, damage_deform, set_parts_from, be_floats,
damage_match_all): trained on a triple race with the in-car camera (`-InCar`, scratchpad pgo_train3.ps1; old profile
data in `E:\pgo2\old-1207`). Installed as `..\godot.windows.template_release.x86_64.dll` (= `..\godot_pgo.dll`;
yesterday's PGO DLL kept as `..\godot_pgo_1207.dll`, the same sources without PGO as `..\godot_bake.dll`). Single
cockpit races, PGO vs not: 473 / 452.5 vs 262 / 419 fps median (the 262 race an outlier; the clean pair +8 %).

**Again 2026-12-08 ~17:55** with `spin_wheels` (installed; the 16:30 DLL kept as `..\godot_pgo_1208a.dll`, this one also as
`..\godot_pgo_1208b.dll`). A retrain at 19:15 without the in-car error spam (see LIVE.md) measured the same in-car
(379 / 384 vs 386 / 383 fps median): not installed.

**Again 2026-12-13** with FM3Static, FM3Post and FM3Cabin (installed; the 12-08 DLL kept as `..\godot_pgo_installed_1208.dll`): one
screen in-car +5 %, triple the same.

A later engine or module change needs the three steps again (or the DLL built without PGO). Normal and LTO / PGO builds
share bin\obj: building one after the other recompiles everything (~5 min).
