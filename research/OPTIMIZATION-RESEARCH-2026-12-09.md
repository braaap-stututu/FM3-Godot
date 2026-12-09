# Optimization research, 2026-12-09: videos, frame studies and papers

One document for the main session. A side session mined 9 videos, 2 frame-study articles and 5 paper searches for
optimizations, and matched each against our renderer: Godot 4.7 Forward+, CPU-bound on draw submission (~4.7 µs a
draw), baked lighting, 4x MSAA, no TAA, plus the live mirror.

**Nothing here is measured, and no code was changed.** Every item is a hypothesis to A/B with the usual tools
(`perf_ab.ps1`, `live_smooth.ps1`, `compare.gd`). The video sources are opinionated (Threat Interactive especially).
Everything is summarized, not quoted.

Parts:
- **A.** Threat Interactive 33, "How To Optimize Almost Every Step In Modern Game Rendering" (2 h)
- **B.** Threat Interactive 14, Half-Life: Alyx and MSAA
- **C.** DOOM (2016) and DOOM Eternal frame studies (Courrèges, Coenen)
- **D.** SimonDev, optimization method
- **E.** Vercidium (voxel engine), Tyroller (delta time), Threat Interactive 25 (textures), plus 5 paper searches (draw
  submission, car reflections, specular/alpha AA, live-mirror pacing, vertex data and crowd)
- **F.** Threat Interactive 26 (Fox Engine / MGSV) and 32 (CryEngine software ray tracing)
- **G.** Ray tracing in Godot 4.7: what exists

## Summary: the ranked experiments across all parts

Already true (checked in code on 2026-12-09, no action):
- Depth prepass off (2026-11-30: +8 fps chase, +7 in-car).
- Cutouts use alpha scissor + alpha-to-coverage with a correct `ALPHA_TEXTURE_COORDINATE`; blended materials use
  `depth_draw_never`.
- Visual smoothing uses frame-rate-independent `1 - exp(-k*dt)`.
- Shadowless sun on the SubViewports; exposure sum through `generate_mipmaps()`.
- Track textures BC1/BC3.

| # | Experiment | Gain | Size | Part |
|---|---|---|---|---|
| 1 | Check `ARRAY_FLAG_COMPRESS_ATTRIBUTES` on track, crowd and merged meshes, and the AABB sizes (16-bit positions: ~6 cm steps over 4 km, so cracks or decal flicker possible) | correctness | minutes | E 2e |
| 2 | Cells + texture arrays + **material-ID parameter table** (per-vertex material index, FM3 constants from a small data texture), so parameter differences stop splitting draws | CPU, the main lever | large | C 2C, E 2a, F 3 |
| 3 | **Baked reflection probes** along the AI line (~20 m, 128² BC6H, ~33 MB for 250, two nearest per car) replace the live cube: -2 cube faces a frame | CPU | large | C 2A, E 2b |
| 4 | **Exposure from the main frame** (compute reduction, async readback) instead of the every-10th-frame exposure render. First check what FM3's W measures | CPU spike | small-medium | C 2B, F 3 |
| 5 | Live clock: offset from the lower envelope, delay by a lateness percentile, rate correction instead of reset; then Hermite interpolation | motion | medium | E 2d |
| 6 | Car paint/glass: clamp highlight peaks + Tokuyoshi geometric specular AA (a few shader lines) | image | small | B, E 2c |
| 7 | Per-car shadow proxy (already planned) with front-face culling | CPU + GPU | medium | F 3 |
| 8 | DDS passthrough of FM3's DXT textures (exact texels, faster load) | fidelity, load | medium | E 1c |
| 9 | `perf_ab.ps1` reports the worst 1 % frame time, plus a written frame budget per system | method | small | D |
| 10 | Castaño coverage-preserving alpha mips (fences, trees at distance) | image | medium | E 2c |
| 11 | Crowd LOD1 (200-500 triangles) + spatial chunks; impostors later. Only at triple 1440p | GPU | medium-large | E 2e |
| 12 | Opt-in ray-traced car reflections (other cars in the paint), behind a switch | look | days | G |


# A. Optimization tips from "How To Optimize Almost Every Step In Modern Game Rendering"

Source: Threat Interactive, video 33 (YouTube `SnNm7rSSvlg`, 2 h 01 min), read from its transcript on 2026-12-09.
Summarized in my own words. The video targets a deferred renderer at 1080p / 60 fps with 2x MSAA. Our setup is
Godot 4.7 Forward+, CPU-bound, with baked lighting and 4x MSAA. The column "For us" says what each tip means here.
Caveat: the channel is strongly opinionated, and many of its claims come from its own captures, not published
benchmarks. Treat each tip as a hypothesis and measure it with `perf_ab.ps1`.

### 1. The tips, in pipeline order

#### Frame start / CPU vs GPU
- Keep start-of-frame compute work small. Don't move work to the GPU that the CPU can do. The GPU's frame is the
  scarce resource.
- Slow CPU-side scripting is the real reason studios push work to the GPU. Fix the scripting instead.

#### Clearing render targets (8:00)
- Clear only the depth buffer. Colour G-buffer targets that every pixel overwrites need no clear.
- Clear only targets that are written sparsely: emissive, skin-only or "dual normal", MSAA coverage.
- Never clear with a full-screen triangle or quad. Use the hardware clear, which is always faster.
- Full-screen passes (AO, tonemap, post) should overwrite their output, not clear and then write.
- "Hijack clear": while a shader writes its main output, it also writes clear values into extra targets at almost
  no cost.
- These are 0.1 ms micro-optimizations, but they add up.

#### Depth prepass (14:21), the most important part
- GPU cost ~ shaded pixel area x shader cost. Depth or stencil testing rejects pixels far faster than shader
  branching does.
- Prepass only large, close, simple geometry, as pure depth: no texture fetches, so no alpha test and no
  per-pixel displacement. Target: under 0.3 ms.
- Do not prepass alpha-tested content (foliage, fences, hair). Its prepass costs about as much as its base pass,
  because each pixel fetches the opacity texture anyway. Measured in the video: 13 % to 40 % faster without the
  prepass.
- Do not prepass distant or small geometry. Quad overdraw costs more than the occlusion gains.
- Pixel shaders run in 2x2 quads. Thin or dense triangles waste quads ("quad overdraw"), and a prepass doubles that
  waste. Think "overlap and quad overdraw", not polygon count. LODs exist to keep triangles at a reasonable size
  on screen.
- Prepass-friendly preprocessing: reorder triangles and keep vertices few bytes.

#### Base pass order (28:53)
1. Alpha-tested content that would have been prepassed (close), with depth write on.
2. Small non-prepassed opaque geometry. Its overdraw is minor.
3. The remaining alpha-tested content, now tested against an almost complete depth buffer.
4. The prepassed geometry, with depth test EQUAL.
- 32-bit depth, reverse Z. RGB10A2 normals are enough.
- LOD transitions: a 2x2 Bayer dither (ALU only, no texture). Dither the shadow-map draws too, or the shadows pop.
- "MSAA coverage" (SV_Coverage): bake flat-edge flags into the vertices, so that only real edges get per-sample
  work.

#### Shadows (39:00)
- Don't render shadow depth where the visible scene can't receive it: cull casters that can't throw a shadow into
  the view.
- Perspective-style shadow maps: fit the shadow resolution to the view's density instead of raising the resolution
  (4x to 8x the cost). Cap at 2048x2048 and shrink with distance.
- Cascades: far cascades can update every few frames (KCD2 renders 5 and staggers the far ones). Careful with fast
  motion ("racing") and camera cuts, which invalidate them. Possible fix: render the far cascade small on a cut.
- Distant shadows should be approximated (impostor atlases, SDF shadows), not alpha-tested geometry.
- Don't let floors and other non-casters cast. Static high-poly and alpha-tested casters in the far cascades are
  the main cost (Crysis 3: 6 cascades in 1.2 ms; target: half that).
- Use barely softened shadows: wide softening causes leaks and costs more.

#### Lighting (lights, GI, SSS)
- Stencil-volume lights (a cheap volume marks the stencil, then the light shades only those pixels) beat tiled
  compute "all lights in one pass".
- Use one full-screen draw per shading model, so each one reads only its own inputs.
- GI: baked probes or grids plus shadow maps, not reflective shadow maps. Bake from a dynamic editor version
  instead of shipping noisy real-time GI.
- SSS at full resolution with stencil, or at half resolution only with an ID- and depth-aware upsample.

#### Transparent effects and particles (57:21)
- Low-frequency effects (smoke, sprites) at half resolution with a min/max depth buffer. Fine particles stay at full
  resolution.
- Effects write a "responsive mask" into alpha, so that TAA blends less there (no ghosting).

#### Tonemapping and exposure (1:04:45)
- Light in RGBA16F.
- GT-style curve: a linear middle, a contrast toe and a smooth shoulder. GT7 version: hue-preserving, highlights go
  towards white or yellow, not washed out.
- Auto exposure from a downsampled diffuse-only lighting buffer, which dark materials and emissives don't skew.
- Auto white balance, with artist min/max limits.
- Tonemap through a small 3D LUT (32 or 64) to make the full-screen pass cheap. Sample it non-linearly to avoid
  banding.

#### Anti-aliasing (1:19:38 and 1:24:25)
- The favourite is SMAA 4x / T2X: SMAA plus 2x MSAA plus jitter, blending only the current and the previous frame.
  An infinite history causes smear and ghosting.
- Use a narrow resolve. Wide filters blur textures. If you sharpen, do it inside the TAA pass (an NIS-like filter).
- Use velocity weighting (motion vectors) together with colour clamping. Give foliage and particles motion vectors
  too: from the base pass they are nearly free.
- Blend in time only on edges (an MSAA or SMAA edge mask), so textures stay sharp (TSCMAA idea).
- Programmable sample locations instead of jitter: no texture or lighting shimmer.
- SMAA's 2012 improvements (better contrast, line detection, about 40 % faster) are worth having.
- 60 fps is enough, given two-frame blending. 120+ fps is not needed to hide TAA ghosting.

#### Motion blur and post (1:42:40 and 1:57:29)
- Pack velocity plus depth into one target, so that motion blur reads a single texture.
- Max-velocity tiles with dilation produce blocky outlines. Watch for them, or skip the tiles.
- Blur in one direction only: a trail behind the object, not centred on it (NFS 2015).
- Camera motion blur only up to a certain depth, then fading out (the eye focuses far away).
- Instead of noise, use uniform samples plus a separable second pass (CryEngine, Fox Engine): smooth and noise-free.
- Bloom after motion blur, so streaks bloom.
- Composite effects (flares, lens drops) at half resolution, in one pass together with bloom, grain and grading.
- UI in its own target, gamma applied in the same draw.

### 2. What applies to us (Godot 4.7 Forward+, FM3 live mirror)

| Tip | Our state | Action |
|---|---|---|
| Don't prepass everything | Prepass **already off** (2026-11-30: chase 79 -> 87 fps, in-car 73 -> 80). | Possible next step: a partial prepass. Godot has no per-mesh switch, but `depth_draw_always` / material `render_priority` give some control. Only worth it if we become GPU-bound (triple 1440p). |
| Alpha-tested content without a prepass, drawn early with depth write | **Already done** (checked 2026-12-09): cutouts use `ALPHA_SCISSOR_THRESHOLD` + alpha-to-coverage in our own shaders. Blended materials (Godot's "alpha + prepass" imports) are switched to `fm3_baked_blend` with `depth_draw_never`, so they are not drawn twice. | Nothing to do. |
| Quad overdraw, LODs at the right on-screen size | Already in memory: LOD distances scale with pixels per angle. | Godot has no quad-overdraw view. RenderDoc can show one. Worth a check on the crowd (36 M triangles) and on distant props. |
| Dithered LOD transitions | Godot has `visibility_range_fade_mode` = self/dependencies (dithered alpha). | If we use visibility ranges (RENDERER-OPT 1.5), use fade mode "self". It is ALU dither, as recommended. |
| Shadows: no non-casters, no small casters, fewer cascades | The track does not cast. The cars' small parts are already off. A per-car proxy is planned (top 10 #3). | Matches the advice. Also: far cascades every N frames is impossible in Godot (cascades are re-rendered every frame and per viewport), and racing invalidates them anyway. Prefer 2 splits plus a short `max_distance`. |
| Don't render shadows in views that don't need them | The shadowless sun for SubViewports is planned (RENDERER-OPT 2). | Same advice. Keep it. |
| Clears | Godot clears its targets itself. | Only our own SubViewports: `clear_mode = NEVER` where the sky or full-screen content covers everything (the cube faces and the exposure view are full sky plus track). Small gain, GPU only. |
| Half-resolution effects | We have hardly any particles yet (smoke, tyre spray later). | When we add tyre smoke or spray: a half-resolution SubViewport composited with depth, or simple `billboard` plus `proximity_fade`. |
| Tonemap: GT-style curve, LUT, exposure from diffuse lighting | We copy FM3's own tonemap and exposure W (shader values probed). | Fidelity to FM3 wins, so no change. Note: exposure from diffuse-only lighting is what avoids the dark-asphalt exposure drift. Useful if we ever go beyond FM3's look. |
| AA: MSAA plus SMAA, avoid a long TAA history | 4x MSAA. RENDERER-OPT 4 lists "MSAA 2x + SMAA" for triple 1440p. | The video supports exactly that choice. Avoid TAA and FSR2 (their history smear also needs motion vectors we don't have for the crowd). |
| Motion vectors cheap from the base pass | Godot writes them only when TAA, FSR or motion blur is active. | Only relevant if we add TAA or motion blur. |
| Motion blur one-directional, depth-limited | None. | Optional for later (a racing game benefits): a post shader with depth-limited camera blur plus object trails. Low priority. |
| Bloom after motion blur, flares at half resolution | We have FM3's bloom. | No action. |

### 3. Concrete experiments worth trying (in order)
1. ~~Cutout materials as alpha scissor~~: already the case (scissor + A2C, blends without depth write).
2. **`clear_mode = NEVER`** on the cube and exposure SubViewports (when fully covered). Small, but free.
3. **Visibility-range fade "self"** when HLOD / visibility ranges land (dithered transitions, no popping).
4. **Triple 1440p**: MSAA 2x + SMAA 1x against MSAA 4x (already planned), with no TAA.
5. **Later, if GPU-bound:** a quad-overdraw check in RenderDoc on the crowd and props, then tighten their LODs.

# B. Optimization tips from "Near Photorealism Driven By MSAA" (Half-Life: Alyx analysis)

Source: Threat Interactive, video 14 (YouTube `jNR5EiqA05c`, 25 min), read from its transcript on 2026-12-09.
Summarized in my own words. A frame analysis of Half-Life: Alyx on desktop (1080p / 60 fps, 4x MSAA, forward
rendering, mostly baked lighting). The whole frame costs ~6.4 ms, 37 % of an RTX 3060. **This setup is close to
ours** (Forward+, baked light, 4x MSAA), so more of it applies than with video 33. Opinionated channel: measure
before believing.

### 1. What the frame does

| Step | Cost | Note |
|---|---|---|
| Clear the 4096x4096 shadow atlas, dynamic shadows | 0.3 ms | Dynamic shadows only very close to the camera; everything else is baked (shadows, AO, indirect light). |
| Volumetric fog from the shadow map | 0.7 ms | |
| Depth prepass (4x MSAA, 100k+ triangles) | < 0.5 ms | Leaves out alpha-tested geometry and small objects that occlude little. Stable, unlike Days Gone or Jedi Survivor (> 1 ms). |
| MSAA depth copied to a 1080p target | 0.3 ms | Feeds dynamic indirect shadows: AO proxies, like The Last of Us capsule shadows or UE distance-field shadows, 5 to 8 draws. |
| Forward base pass (lighting in the same pass) | ~30 µs a draw | More per draw than a deferred G-buffer draw (15-23 µs), but no G-buffer bandwidth, no 1 ms lighting pass and no costly AA pass at the end. |
| Particles, fog, bloom on downsampled targets | ~1 ms | |
| Colour grading | 0.7 ms | |
| UI | 0.06 ms | |

### 2. The tips

#### Base pass
- Draw alpha-tested content first, with alpha-to-coverage (opacity mips filtered for A2C). Its depth then hides
  pixels behind it from the costly lighting.
- The expensive draws ("outliers") are expensive for three reasons: a large share of the screen, many textures (5 or
  6 per draw), and bad topology. Estimate: fixing 8 outliers and the prepass exclusions gains ~20 %, about 10 fps.
- **Texture packing:** cost grows with the number of textures per draw. Alyx uses BC1 colour + BC7 (normal XY + 2
  properties) + BC4 AO. Better: BC3 (colour + AO in alpha), or the 1-bit alpha in BC1's alpha, so AO fits in the BC7.
  Fewer fetches, same data.
- **Topology:** long thin "zigzag" strips waste 2x2 quads, and MSAA multiplies that waste on every edge.
  "Max-area" triangulation (more triangles, but wider ones) is cheaper than fewer thin ones. Flat areas should be
  cheap, so detail can go elsewhere.
- A mesh that stands out in the prepass has a mesh problem. In the base pass it also gets MSAA times its lighting.

#### Lighting model (realism, not speed)
- Alyx uses Blinn-Phong + Lambert, which looks artificial despite the good lightmaps. GGX specular, and
  Oren-Nayar / Burley / Chan diffuse, look more real. This has nothing to do with forward vs deferred.

#### Specular aliasing without TAA
- **Mip filtering of normal and roughness maps:** ordinary mip generation lets normals shimmer. Filter the mips so
  that lost normal variance turns into roughness (Toksvig / LEAN-style). Alyx, CryEngine and the IW engine do it.
  Unreal leaves it to TAA.
- **Geometric specular AA in the shader:** ~5 lines (Vlachos, Valve), using screen derivatives of the normal to raise
  roughness. Improved by NVIDIA, then by Square Enix (Tokuyoshi-Kaplanyan). **Godot has the Square Enix version
  built in** ("screen-space roughness limiter").

#### What MSAA really does
- MSAA adds real sub-pixel geometry, not blur: lines and corners that edge detection (FXAA/SMAA) cannot recover.
  Textures stay sharp, because a pixel fully inside a triangle is shaded once.
- It also helps geometric specular aliasing: more samples of thin, badly sampled normals, and the resolve lowers
  their contrast. Most temporal instability shows in the world normals.
- TAA = one sample a frame with a jitter pattern. It oversamples textures too, so they blur. Fix: jitter the UVs in
  step with the camera jitter (cheap).
- MSAA's cost depends on quad overdraw, topology and the amount of A2C content, not a fixed "-50 fps". If 4x MSAA
  doubles your geometry cost, the topology is the problem. 2x is too little without temporal jitter; 8x rarely pays.
  **4x is the sweet spot.**

#### Fresnel edge-normal AA (Johan Hammes, ex-Slightly Mad Studios)
- Aliasing sits on silhouette edges, where flat triangles give implausible normals. In reality an edge seen at a
  grazing angle mirrors its background (Fresnel).
- Shader change: near the edges, bend the normal so that the reflection vector grazes. Then reflections (SSR from a
  half-resolution copy of the previous frame, or a cube map) blend the edge into the background, and the jaggies
  vanish without any AA. The Fresnel approximation needs a small tweak, so grazing vectors really mirror.
- Needs well-baked high-poly normals (he names Marmoset and InstaLOD). Low-poly meshes with errors don't benefit.

### 3. What applies to us

| Tip | Our state (checked 2026-12-09) | Action |
|---|---|---|
| Alpha-tested content with alpha-to-coverage under MSAA | **Already done:** the cutout materials use `ALPHA_SCISSOR_THRESHOLD` + `ALPHA_ANTIALIASING_EDGE` (`fm3_baked.gdshaderinc`, `_dynlit`, `_array1`). Blended materials use `depth_draw_never`, with no prepass. | Nothing to do. Optional: check that the opacity mips keep coverage (A2C thins out at distance unless the mips are coverage-preserving, a known problem with grass and fences). |
| Short dynamic shadows, everything else baked | Same: the track is baked (lightmaps from the files), only the cars cast, over 250 m with 4 cascades. | Alyx keeps dynamic shadows "very close". The per-car proxy and a shorter `directional_shadow_max_distance` fit this. |
| Prepass only good occluders | Prepass off. | Matches: our track shaders are cheap, so the prepass didn't pay. |
| 4x MSAA is the sweet spot | 4x MSAA. | Keep it. On triple 1440p, 2x + SMAA is the planned fallback. The video says 2x alone is too little. |
| Fewer textures per draw (packing) | Track materials sample FM3's own textures plus the lightmap. | Low priority (CPU-bound). If the GPU becomes the limit: pack the lightmap or detail mask into a spare alpha channel at export. |
| Topology / quad waste | The meshes are FM3's own (made for 720p). | Nothing to change in the meshes. LOD scaling by pixels per angle (already in memory) keeps triangles from getting thin. |
| Specular AA: roughness limiter, normal-mip filtering | The track shaders use `specular_disabled` (baked look). The car paint and solid shaders have reflections. Checked: the car paint and glass shaders are also `specular_disabled` and compute the Fresnel cube reflection and the sun highlight themselves (`fm3_carpaint.gdshader`, `fm3_carglass.gdshader`), so **Godot's roughness limiter has no effect here**. | If the car highlights shimmer in motion: add the derivative trick in our shaders (a few lines: widen the sun highlight / lower `spec_power` where `fwidth(NORMAL)` is large). Measure shimmer with `live_smooth` captures, not by eye. |
| Fresnel edge-normal AA | Car paint reflects the cube map, and car silhouettes against the sky are where shimmer shows. | **Interesting for the cars:** bend the edge normals towards grazing in the car paint shader, so the cube reflection blends the silhouette. Only if it stays faithful to FM3's look (compare with the recomp). |
| Lighting model (GGX etc.) | We copy FM3's own shading. | Fidelity first, so no change. |
| Half-resolution particles, fog, bloom | FM3's bloom; hardly any particles. | Same note as video 33. |

# C. What the DOOM (2016) and DOOM Eternal frame studies offer us

Sources, read 2026-12-09, summarized in my own words:
- Adrian Courrèges, "DOOM (2016) - Graphics Study" (id Tech 6, Vulkan, RenderDoc captures, about 1,331 draws a frame).
- Simon Coenen, "DOOM Eternal - Graphics Study" (2020, id Tech 7, Vulkan).

Both games are **forward renderers with 60 fps budgets**, like ours (Godot Forward+), so most of it is comparable.
Our frame is limited by draw submission (CPU), so their draw-count tricks matter more to us than their GPU tricks.

### 1. Techniques, short

| Technique | DOOM 2016 | DOOM Eternal |
|---|---|---|
| Forward lighting | Clustered: 16x8 tiles x 24 log depth slices (3,072 clusters), built on the CPU. Lights, decals and probes are binned. Thin G-buffer (normal + specular) for SSR. | Fully forward, no G-buffer. Lights and decals binned on the GPU by a compute software rasterizer (256 px, then 32 px tiles, bitfields). |
| Depth prepass | Every opaque mesh: gun, static, dynamic. Dynamic meshes also write velocity. Static velocity comes from depth + camera. | The same. |
| Culling | Umbra, plus GPU occlusion queries on grouped boxes, read a few frames late and conservative. | HiZ (max-depth mips) for light and decal culling. |
| Draw calls | Normal per-mesh draws. | **One big vertex/index pool. A compute pass builds one indirect index buffer that merges unrelated meshes, even with different materials, into one draw. Bindless textures. Only a few uber shaders (~500 pipelines).** |
| Shadows | One 8k atlas. Static shadows cached; a light is re-rendered only when something dynamic moves in it. Tile size by distance. | The same caching. Atlas share by importance, screen size and distance. Sun: cascades. 3x3 PCF. |
| Reflections | SSR from the previous frame, plus **static 128x128 cube probes** (dozens per level, in an array), blended by proximity in the pixel's cluster. SSR falls back to the probes. | SSR inside the forward uber shader. Static cube probes as the fallback. |
| Particles | Lighting computed **per sprite in a 4k atlas** at low resolution, independent of screen resolution. Simulated in compute. | Lighting in 2k atlases per system. Command-driven compute simulation. |
| Blur chain | Scene downsampled early to ~40 px. **One chain serves glass refraction** (pick a level by roughness) and bloom. | The same idea for transparency. |
| Exposure | **HDR frame halved down to 2x2**; the average luminance drives exposure. | Downsampled to 1x1. |
| AA / motion blur | TAA with a jitter of half a pixel every other frame. Motion blur from velocity. | Motion blur: 2 separable passes of 4 taps, the gun excluded. |
| Post | One shader: distortion, bloom, vignette, dirt, flares, exposure, tonemap (Uncharted 2 curve), grading. UI in its own LDR premultiplied target, composited last. | One compute shader for all of it. UI composited in the tonemap. |
| Amortization | Shadows only update when something moves. | The sky LUT is updated over 32 frames. |

### 2. What applies to us

#### A. Static reflection probes along the track instead of the live cube (new, promising)
- Today: the live cube renders 2 of 6 faces a frame at the camera position, with a `cull_mask` **without cars,
  cockpit or crowd** (RENDERER-OPTIMIZATION.md 3). So it only ever shows static world and sky, which is exactly
  what DOOM bakes.
- Proposal, DOOM style: bake cube probes once per track, offline with our own renderer (the same view the live cube
  renders). Put one every ~15-25 m along the AI racing line (`out/world/ailines.json`, every layout's line already
  exists), plus a few for pit lane and run-offs.
  - Store them in a `CubemapArray`. At run time, each car (or each car part via an instance uniform) blends the two
    nearest probes by distance.
  - Sun and sky are fixed per track in FM3, so nothing goes stale.
- Gain: **2 cube faces of submission every frame go away** (each a full track view), plus their culling.
- Bonus: every car gets a reflection from its *own* position. Today the other cars probably reflect the player's
  camera surroundings. Check how the paint shader reads the cube.
- Cost and risk:
  - Memory: 128² RGBA8 with mips ~0.5 MB a probe; 300 probes ~150 MB. 64² or BC6H would be far less.
  - Parallax: a probe 10 m away reflects a slightly shifted world. Low-frequency car paint hides most of it; the
    blend by distance covers the rest.
  - Fidelity check: FM3 itself renders its cube live (FM3-FORMATS / LIVE "Car paint reflection"). Compare paint
    regions against the recomp with `compare.gd` and live_compare in chase and in-car views.
  - Keep the live cube as a fallback (env switch) for A/B.

#### B. Exposure from the main frame, not a separate render
- Today: the exposure SubViewport (128x72) re-renders the scene every 10th frame (with the shadowless sun since then).
  Its sum is already done with `generate_mipmaps()`.
- DOOM measures luminance by downsampling the frame it already drew. The Godot route is a `CompositorEffect` (after
  opaque or after transparent) with a compute reduction to 1x1, read back asynchronously
  (`RenderingDevice.buffer_get_data_async`, 4.4+). There is no stall and no extra scene render.
- Check first what FM3's exposure W measures (its own frame including cars and cockpit, or a separate pass?).
  `wtrack.ps1` can show it. If it is the game's own frame, the main frame is even the more faithful input.
- Gain: removes the periodic 10-frame spike (submission of a whole scene).

#### C. Fewer draws: merge across materials (confirms the plan)
- DOOM Eternal's core CPU trick is merging unrelated meshes with different materials into one draw, through a shared
  vertex pool, bindless textures and a few uber shaders.
- The Godot equivalent is what RENDERER-OPTIMIZATION 1.2 / TRACK-MERGE.md already plan: texture arrays (our
  "bindless"), a layer index per vertex, one shader per family, split into spatial cells.
- Go one step further: fold the material *parameters* into a per-vertex or array index too, so that fewer
  `fm3_baked` variants exist (Eternal: ~500 pipelines for the whole game). Every distinct material is a separate
  draw in Godot.

#### D. Occlusion: conservative and late is fine
- DOOM 2016 groups several meshes per occlusion box and accepts a result that is a few frames old, with
  conservative tests against popping. That is the same idea as Godot's `OccluderInstance3D` after the cell split
  (1.4). No new action; it shows that coarse groups are enough.

#### E. For later (when these features come)
- **Tyre smoke / spray:** light the particles per sprite (or per emitter) at low resolution, not per pixel. In
  Godot, an unshaded particle material that takes its colour from the lightmap and sun at the particle position
  (a vertex or `instance` value) is the cheap equivalent of DOOM's lighting atlas.
- **Motion blur**, if ever: velocity from depth + camera for the static world (no per-mesh velocity), cars only
  with their own velocity, 2 separable passes of a few taps, **own car / cockpit excluded** (as DOOM excludes the
  gun).
- **One blur chain, many users:** if we add glass blur, heat haze or our own bloom, share one downsample chain, as
  DOOM does.
- **HUD:** already a Godot CanvasLayer, so nothing to do. DOOM's ~120 unbatched UI draws show the UI needs no
  heroics.

#### Not for us
- **Static shadow caching:** Godot re-renders directional cascades every frame, and only the cars cast anyway.
- **Clustered / GPU light binning:** Godot Forward+ already does clustering. We have one sun and few lights.
- **Megatexture / virtual texturing:** dropped by id themselves (the feedback came a frame late). Our track
  textures fit in VRAM.
- **SSR, SSDO, volumetric froxels:** FM3 has none of these; fidelity to the game comes first.
- **Compute skinning:** Godot already skins in compute. Our crowd is a MultiMesh with vertex animation.

### 3. Order of experiments
1. **B (exposure from the main frame):** small, removes a periodic whole-scene render. First check what FM3's W
   measures.
2. **A (static probes along the AI line):** larger. Removes 2 cube faces a frame and improves the other cars'
   reflections. Needs an offline bake step plus a paint shader change. A/B with `perf_ab.ps1` and `compare.gd` on
   paint regions.
3. **C (merge further):** already on the plan; Eternal confirms it is the main lever for a CPU-bound forward
   renderer.

# D. Tips from "Most Optimization Advice Misses the REAL Problem" (SimonDev)

Source: SimonDev (YouTube `phbaxNPJxss`, 20 min), read from its transcript on 2026-12-09. Summarized in my own words.
Not a rendering technique video: it is about **how to approach optimization**, shown with a forest of trees drawn
in a browser (draw calls -> instancing -> culling -> LODs -> impostors). The author was an optimizer on Prototype
(2005-06). References include the DOOM Eternal study we already read.

### 1. The method

1. **Set a budget first.** At 60 fps the frame is 16.7 ms, CPU and GPU each, and every system gets a share. DOOM
   Eternal's passes each have a budget on the target hardware.
2. **Profile, don't guess.** Manual timings get you far; a profiler gets you further.
   - **Top-down:** start at the frame and drill into what takes the time.
   - **Bottom-up:** find small functions used everywhere (a matrix update, say) and make them fast.
   - Check CPU against GPU first, to know which side is the bottleneck.
3. **Loop:** fix the biggest problem, profile again, take the next biggest one.
4. **Low-hanging fruit first:** share materials and meshes (modest gain), then GPU instancing. The demo went from
   ~800 to ~30,000 trees, and the CPU cost dropped to almost nothing, so the GPU became the limit.
5. **Control the input, not only the processing.** Changing the data you feed a system often pays more than tuning
   the code that processes it. "Do the stupid things offline."
   - Hardware likes large contiguous memory and predictable access and branches. Cache misses cost orders of
     magnitude more than an instruction.
   - Packed arrays instead of objects behind pointers with virtual calls; that also makes SIMD possible. This is why
     ECS frameworks exist.
   - **Meshes:** weld duplicate vertices, reorder for the vertex cache, quantize. Normals and tangents octahedral (a
     whole tangent frame fits in 4 bytes), positions as 16-bit integers with scale and offset, UVs quantized,
     textures GPU-compressed. Smaller data means better bandwidth and more of it fits in the cache.
6. **Know the "speed of light":** how fast it could go if everything were perfect. Returns diminish as you get close;
   stop when the effort no longer pays.
7. **Do less work:** the same output for less work. Frustum culling, spatial division to reject big regions at once,
   occlusion culling.
8. **Cheat where nobody notices:** fog that limits draw distance (Silent Hill), loading hidden in elevator rides
   (Mass Effect), LODs (fewer triangles and less quad overdraw), billboards in the fog, **octahedral impostors**
   (snapshots from many angles, lit through stored normals; convincing even fairly close).
9. **Mind the worst case, not only the average.** A rare 1 fps hitch is worse than a slightly lower average.
   Prototype example: one shared particle budget handed out by importance (closer effects get more), so 1 explosion
   or 100 cost about the same. Modern variant: dynamic resolution.

### 2. What applies to us

| Point | Our state | Action |
|---|---|---|
| Budget per system | We know the frame (CPU-bound, ~4.7 µs a draw), GDScript ~7 ms (cars 2.7, exposure 1.3, feed 1.3, packets 0.9; RENDERER-OPTIMIZATION 7). | Write the budget down explicitly: e.g. for 60 fps on the second PC, main view X ms of draws, cube Y, mirrors Z, scripts W. Then every change is judged against its share. `FM3_FPS_LOG` already prints the parts. |
| Profile top-down, CPU vs GPU | `_pf()` markers, `FM3_FPS_LOG`, `perf_ab.ps1`. | Matches. Note: Godot 4.6+ supports Tracy / Perfetto tracing (needs an engine build with it), which gives the top-down view inside the engine's own submission (RENDERER-OPT 7). |
| Low-hanging fruit: share materials, instancing | Crowd and skid marks are MultiMeshes. Props are baked into world groups. | RENDERER-OPT 1.3 / 1.6 (instancing repeated props, fewer distinct materials) is exactly this step. |
| Control the input: do it offline | **We own the exporter** (`fm3_track_export.py`), so this is our strongest lever: everything the viewer does at load or every frame that could be precomputed. | (a) Merges, texture arrays, cells, occluder geometry and probe bakes all belong in the exporter (already the plan). (b) Write the textures as DDS instead of PNG then recompressing at load (RENDERER-OPT 8, load time). (c) **Vertex compression:** corrected 2026-12-09: runtime `GLTFDocument` sets `ARRAY_FLAG_COMPRESS_ATTRIBUTES` by default, so loaded meshes are probably already compressed. Only meshes we build ourselves with `ArrayMesh` need the flag. Note the 16-bit position precision over large merged surfaces (Part E 2e). GPU bandwidth only, not CPU submission. |
| Data-oriented GDScript | Per-frame scripts loop over nodes (cars, wheels, packets). | RENDERER-OPT 7 already lists the fixes: bulk `PackedByteArray.decode_*`, `RenderingServer.instance_set_transform` on RIDs instead of scene-tree transforms, no per-frame `get_node` or string work. This video explains why those win (contiguous, no indirection). |
| Speed of light | ~4.7 µs a draw, so 1,500 draws = ~7 ms whatever we do per draw. | The speed of light for submission is *fewer draws*, not faster draws. That is why merging (1.2) beats any per-draw tuning. |
| Do less: culling, spatial division | Merged groups span the whole track, so frustum culling barely helps (RENDERER-OPT 1.2). | Spatial cells (100-200 m) first, then occlusion culling. Same order as the video. |
| Cheat: fog, LODs, impostors | FM3's own fog ends at ~1,600 m on Ladera; game LOD distances scale with resolution (memory). | (a) Far planes of the cube and mirrors at the game's fog end (RENDERER-OPT 3). (b) **Impostors for the crowd and distant trees:** the 3D crowd has 36 M triangles (GPU side). Octahedral impostors or plain billboards beyond ~50-100 m would cut most of it. Only if the GPU becomes the limit (triple 1440p). Check how FM3 itself draws distant spectators before choosing (fidelity); details in Part E 2e. |
| Worst case over average | Known spikes: the exposure view every 10th frame, the 2 cube faces a frame, a track switch. `live_smooth.ps1` measures frame-time spread. | Report the **frame-time spread / worst frames** in `perf_ab` results, not only the mean fps. Exposure from the main frame (Part C 2B) removes one spike. Later, tyre smoke: one shared particle budget handed out by distance, so a pile-up at turn 1 can't tank the frame. |

### 3. Takeaways for our process
1. Add a written **frame budget** table to RENDERER-OPTIMIZATION.md for the target (60 fps, second PC, single and
   triple screen).
2. Make `perf_ab.ps1` report the **worst 1 % frame time** next to the mean fps (checked 2026-12-09: it reports no
   percentile or worst-frame figure today; `live_smooth.ps1` measures motion smoothness separately).
3. Keep putting work into the **exporter** (offline) rather than the viewer (load time / per frame).

# E. Three more videos and a paper search: what helps our renderer

Read 2026-12-09. Everything is summarized in my own words. Earlier notes in this folder:
Part A, Part B, Part C, Part D.
Our situation: Godot 4.7 Forward+, CPU-bound on draw submission (~4.7 µs a draw), baked lighting, 4x MSAA, no TAA,
plus a live mirror that interpolates the game's streamed camera and cars.

### Part 1: the videos

#### 1a. Vercidium, "I Optimised My Game Engine Up To 12000 FPS" (YouTube `40JzyaOYJeY`, 12 min)
A voxel world, step by step (50 -> 2,500 -> 4,000 -> 6,500 -> 12,000 -> 14,000+ fps):
1. **Fewer triangles:** chunks of 32³, hidden faces between voxels left out (115 M -> 1.2 M triangles), coplanar
   faces with the same texture merged (greedy meshing).
2. **Smaller vertices:** position, normal and texture id packed into one 32-bit integer (6 bits per axis inside a
   chunk, 3 bits for 6 normals, 7 bits of texture id), unpacked with bit masks in the vertex shader. The chunk's
   world position comes from a uniform. 24 MB -> 3.4 MB.
3. **Instancing:** one 4-vertex base quad (triangle strip), and one 32-bit record per face as instance data,
   stretched in the vertex shader. Memory a sixth again, and 4 vertex-shader runs per face instead of 6.
4. **One draw for everything:** all chunks in one big buffer, the per-chunk ranges in an indirect buffer, the chunk
   positions in a storage buffer indexed by `gl_DrawID` (multi-draw indirect). CPU time almost gone.
5. Bonus: six meshes per chunk, one per face direction, so whole groups of back faces are skipped before the vertex
   shader. With the direction in the storage buffer, both merge directions fit and the count falls to 79 k triangles.

**For us:**
- Steps 1 and 2 are exporter work on meshes we don't design (FM3's own). Godot already packs vertices (see 2e).
- Step 3 = MultiMesh, which we already use for the crowd and skid marks.
- Step 4 is the same multi-draw-indirect idea as DOOM Eternal. **In Godot 4.7 it is only reachable through a
  hand-written `CompositorEffect` pass that bypasses Godot's materials and lights (see 2a).** Our equivalent within
  stock Godot is the cell merge with texture arrays.
- Step 5's lesson, "skip work for faces that can't be seen before it starts": our track shaders all use
  `cull_disabled`. If FM3's meshes don't need two-sided rendering everywhere, back-face culling would halve the
  rasterization of closed meshes (GPU only). Check against the game's own cull state per material.

#### 1b. Jonas Tyroller, "Dear Game Developers, Stop Messing This Up!" (YouTube `yGhfUcPjXuE`, 22 min), on delta time
- Delta time is the time between the last two frames, so it always lags one frame. A hitch shows up one frame late.
- In a fixed update, multiply by the fixed step or by nothing.
- Under acceleration, `speed * dt` is only approximate. The exact form for constant acceleration is half the speed
  change before the move and half after (the area under the speed curve). Good enough at high fps; it drifts at low
  fps.
- Never multiply an instant event (a jump impulse) by dt.
- **Smoothing with `lerp(a, b, k)` per frame depends on the frame rate.** The frame-rate-independent form is
  `lerp(a, b, 1 - pow(0.5, dt * speed))` (or `1 - exp(-dt * k)`).
- Test at a low frame-rate cap and at time scale 0.

**For us (checked in the code):**
- The visual smoothing already uses the exponential form: engine rpm `1 - exp(-delta*30)`, throttle
  `1 - exp(-dt*6)`, gauge speed `1 - exp(-dt*5)`.
- The constant per-sample filters in the live clock (`_view_dt` 0.02, `_frame_dt` 0.02, `_clock_off` 0.01, the 5 %
  pull of `_view_t`, `world_view.gd` ~6754 / 6915 / 6921) are estimators per sample, not per-frame visual lerps. That
  is intended. Their time constant in seconds does change with the viewer's refresh rate (60 vs 144 Hz). See 2d for
  a better clock.

#### 1c. Threat Interactive, "How Textures & GPU Utilization Make Or Break Optimization" (YouTube `sjZX5u3I4rM`, 18 min)
- A Dead Space Remake study (automated texture packing, A/B on Series X): texture-heavy base-pass draws are bound by
  texture fetch, with lots of ALU headroom left. More shader maths would be nearly free; fewer or smaller textures
  are what speeds them up.
- In their tests **BC1 is very efficient, and BC7 costs nearly as much as uncompressed.** BC4/BC5 cost a lot for
  what they hold. Normals degrade badly in BC1; colour survives it well.
- Render-target formats: pass only the bits a pass needs. Example: the shadow mask should be 8 bits (Callisto) or 16
  (Days Gone), not 32 (UE).
- Lights: split a light's draw by stencil, so the expensive extra inputs (skin) are fetched only on the 4 % of
  pixels that need them.
- A draw's cost is roughly pixel invocations x bits read. If a draw is bound by invocations, adding maths or a larger
  shadow map costs little; extra filter taps cost more.

**For us:**
- Track textures are BC1/BC3 (Godot `COMPRESS_S3TC` at load, `world_view.gd` ~4378): the cheap formats. Good.
- But the exporter decodes FM3's DXT to PNG, and Godot re-encodes them, so the quality loss happens twice and loads
  are slow. **Passing FM3's original DXT blocks through as DDS** keeps the exact game texels and skips the encode.
  This was already in RENDERER-OPTIMIZATION 8; this video adds the fidelity argument.
- Bandwidth is not our limit today (CPU-bound). The format lesson matters at triple 1440p: keep BC1 where FM3 had
  DXT1, and don't move to BC7.
- The live cube and exposure targets: use the smallest format that is still correct (HDR only where it is needed).

### Part 2: research papers and talks

#### 2a. Cutting draw submission (the main bottleneck)
- **Persson, "Graphics Gems for Games" (SIGGRAPH 2012, Just Cause 2), merge-instancing:** different meshes in one
  instanced draw through vertex pulling. Its static form is our plan: merged cells plus a `Texture2DArray` and a
  layer index per vertex. **Usable now** (exporter work).
- **Godot's auto-instancing (Forward+ only):** same mesh and same material, opaque or alpha-scissor only. The docs:
  20,000 objects with 100 materials is far faster than with 20,000. Auto-instancing still culls per object, so a
  MultiMesh stays cheaper (a user measured ~2 ms against <1 ms). **Fewer distinct materials** (RENDERER-OPT 1.6) is
  therefore a lever of its own.
- **MultiMesh `use_indirect` (4.4, PR #99455):** a compute shader can set the instance count with no readback (GPU
  culling). Still one indirect draw per surface, so not a batching tool.
- **"Approaching Zero Driver Overhead" (GDC 2014), Haar & Aaltonen "GPU-Driven Rendering Pipelines" (SIGGRAPH 2015),
  Wihlidal (GDC 2016):** multi-draw indirect, cluster culling, bindless. Draws fall 1-2 orders of magnitude; geometry
  time gains <10 %. Godot 4.4+ has `RenderingDevice.draw_list_draw_indirect` (no count-buffer variant), but **only in
  your own draw lists, not in the scene renderer**. A `CompositorEffect` can draw into the scene's colour and depth,
  but then Godot's lights, fog and materials are gone, and no worked example of that exists. reduz's "GPU driven
  renderer" design gist has been unimplemented since 2023; mesh shaders have no PR.
- **Aaltonen, "Modern Mobile Rendering @ HypeHype" (REAC 2023):** 10,000 unique draws at 60 fps on a $99 phone, by
  making each draw cheap. That shows our 4.7 µs a draw is Godot's per-draw path, not the hardware. Practical lesson
  for us: sort by pipeline and material, and have fewer distinct ones.
- **Verdict:** within stock 4.7 the order stays: merge cells with texture arrays -> fewer materials -> occlusion
  culling (which also thins the cube faces and mirrors) -> MultiMeshes split into spatial chunks. GPU-driven
  rendering needs a fork.

#### 2b. Car reflections (supports the probe plan in Part C 2A)
- No public Turn 10 talk covers FM2-4 cube maps.
- **GTA V (Courrèges 2015):** renders a 6x128² HDR cube every frame from very low-poly scenery, ~30 draws a face.
  **Cars and people excluded**, then converted to a dual paraboloid. Cars not reflecting other cars is shipping
  practice.
- **Assetto Corsa CSP (racing-sim extension):** baked probes at positions, nearest one used, static by default.
  Dynamic mode updates a face every few frames; including cars is an opt-in "expensive" setting.
- **Forza 4 / Horizon (press analysis):** reflections and mirrors refresh at their own rate. Horizon's hood view
  reuses the previous frame. GT Sport reportedly shared one cube across all cars.
- **Lagarde & Zanuttini (SIGGRAPH 2012), parallax-corrected cube maps:** probe influence volumes and normalized
  weights. Box-projected lookups (exact only on flat surfaces, but they fix walls sliding wrongly). Specular probes
  64-128².
- **Karis (SIGGRAPH 2013):** prefilter the probe mips offline (roughness -> mip). For us: match FM3's own
  gloss-to-mip mapping (check the paint shader's HLSL with `hlsldump.ps1`), not GGX by default.
- **Godot 4.6+ ReflectionProbe** is octahedral and blends up to 4 per pixel, but still renders its faces itself, and
  there is no documented way to feed it a baked file. **Don't use ReflectionProbe nodes; bake our own.**
- **Plan, refined:**
  - Bake offline, one probe every ~20 m along the AI line (30-40 m on open straights, extra probes at bridges,
    tunnels and the pit entry).
  - 128²x6 with a full mip chain as BC6H: ~130 KB a probe, ~33 MB for 250.
  - Per car, the two bracketing probes by position along the line, smoothstep weights, set through instance
    uniforms. Always two probes, so no popping.
  - Optional box parallax per segment; A/B it.
  - Other cars: leave them out first (as today). Later, possibly analytic boxes for the 2-4 nearest cars in the paint
    shader (no draws), or one small time-sliced cube with only nearby cars for the camera car.
  - Gain: the 2 cube faces a frame go away entirely.

#### 2c. Specular and alpha anti-aliasing without TAA
- **Geometric specular AA:**
  - Vlachos (GDC 2015) is empirical.
  - Kaplanyan et al. (HPG 2016) and **Tokuyoshi & Kaplanyan (I3D 2019)** are the compact standard (Unity HDRP
    ships it): `k = min(2*SIGMA2*(dot(dFdx(N),dFdx(N)) + dot(dFdy(N),dFdy(N))), KAPPA)`, `alpha² += k`, with
    SIGMA2 ≈ 1/(2π) and KAPPA ≈ 0.18. These constants were not verified from the paper; check them.
  - The JCGT 2021 version is more stable at grazing angles.
  - **For our custom paint and glass shaders:** convert the Blinn-Phong exponent `a2 = 2/(n+2)`, add k, and convert
    back `n' = 2/a2 - 2`. Keep the highlight's normalization consistent, so a wider highlight is dimmer, not a blob.
  - For the cube: raise the lookup LOD to match (`textureLod(cube, R, max(lod_from_rough, textureQueryLod(...).y))`).
  - Cost: a few ALU operations. A shader edit only.
- **Normal-map mips** (Toksvig, LEAN/CLEAN, Han et al. 2007) turn lost normal variance into roughness. Only relevant
  where FM3 uses normal maps with specular. Export-time work.
- **Alpha test under minification:**
  - Godot's `ALPHA_ANTIALIASING_EDGE` is Golus's sharpened alpha-to-coverage, including a `0.25 x mip` alpha boost.
    **Our shaders already set `ALPHA_TEXTURE_COORDINATE = uv * textureSize(...)` correctly** (`fm3_baked.gdshaderinc`
    50, `_array1` 38, `_dynlit` 35).
  - Possible next step: **Castaño coverage-preserving alpha mips** at export (fences and trees stop thinning out at
    distance, at zero runtime cost). If done, neutralize Godot's built-in mip boost, or the cutouts get too thick.
  - Hashed alpha (Wyman & McGuire 2017) needs TAA. Not for us.
- **MSAA edge quality:**
  - SMAA 1x on top of MSAA catches what MSAA misses.
  - **The resolve averages HDR samples:** a single very bright highlight sample dominates its edge pixel and aliases.
    The proper fix is a tonemapped resolve (Karis 1/(1+luma)), which needs engine work. The cheap version is to
    **clamp the highlight and reflection peaks inside the paint and glass shaders**.
  - Programmable sample positions and per-sample shading are not exposed by Godot.

#### 2d. Live mirror: clock, interpolation, present timing
- **Mirror Networking `SnapshotInterpolation`** (the closest ready design):
  - Never jump the playback clock. Advance it by `dt * timescale`, with timescale 1, 1.02 (catch up) or 0.96 (slow
    down) when the lead drifts more than one interval; slowing down is faster than speeding up.
  - Buffer = (interval + jitter std-dev)/interval + 1 intervals.
- **Fiedler "Snapshot Interpolation":** survive packet gaps; Hermite with velocities clearly beats linear at the same
  rate.
- **Photon Fusion, Ramjee et al. (INFOCOM 1994), Moon et al. (1998):**
  - Size the delay by a **percentile** of lateness (P95-P99), or by mean + 4 x deviation.
  - Raise it quickly on a spike, lower it slowly, always through the rate, never with a step.
- **Moon, Skelly, Towsley (INFOCOM 1999), clock skew:** estimate the offset from the **lower envelope** (the
  smallest delays) of `receive - stamp`, not the mean. A line under all points also gives the skew.
- **Ladavac (Croteam, GDC 2018):** advance time by the display interval, not the CPU frame time, or motion stutters
  at a locked 60.
  - Godot: `_process` delta is already smoothed (`application/run/delta_smoothing`, default on);
    `Time.get_ticks_usec()` is raw.
  - Godot 4.7 has no present-wait or present timestamps (PR #106221 is still open).
- **Murphy, "Believable Dead Reckoning" (Game Engine Gems 2):** on a gap, extrapolate for at most ~0.1-0.25 s, then
  blend back with projective velocity blending over ~100-200 ms instead of snapping.
- **For us, compared with LIVE.md's current clock:**
  1. Our `_view_t` already advances by a smoothed frame interval with a 5 % pull and a reset on a hitch. Consider
     replacing the reset with a **rate correction** (Mirror style), and deriving the step from refresh multiples
     (`DisplayServer.screen_get_refresh_rate()`) or the smoothed `_process` delta.
  2. `_clock_off` is a slow mean (0.01). Try the **lower envelope** (minimum or 5th percentile of `now - t` over 1-2 s).
  3. Choose the interpolation delay from a measured **percentile of lateness**, not a fixed value. Log how often
     extrapolation happens.
  4. **Hermite / Catmull-Rom** for car and camera positions, with tangents from neighbouring snapshots and the real
     timestamps (intervals are irregular). It removes the velocity kinks at each snapshot; measure with
     `live_smoothness.py` (jerk percentiles).
  5. The camera and the cars on the **same playback time and scheme** (already the case, as far as LIVE.md says; keep
     it so).
  - Each is an A/B with `live_smooth.ps1`; no change without numbers.

#### 2e. Vertex data, small triangles, crowd
- **Correction to Part D:** Godot's runtime `GLTFDocument` sets
  `ARRAY_FLAG_COMPRESS_ATTRIBUTES` **by default** (positions 16-bit over the surface AABB, octahedral normals, the
  tangent as an angle, UVs 16-bit). It is cleared only for skinned or morphed meshes, missing normals, non-
  perpendicular tangents, or `force_disable_compression`. So our loaded track meshes are probably already
  compressed. Meshes we build ourselves with `ArrayMesh.add_surface_from_arrays` are not, unless we pass the flag.
  - **Check:** `mesh.surface_get_format(i) & Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES` on track, crowd and merged meshes.
  - **Precision risk:** 16-bit positions over the AABB means a 1 km surface is quantized to ~1.5 cm, 4 km to ~6 cm.
    Track-wide merged surfaces could show cracks or decal z-fighting. Spatial cells (planned anyway) fix it, or
    `force_disable_compression` on those.
  - Measured gain of the compression: ~0 on desktop Forward+, ~10 % on Mobile. Bandwidth only.
- **Small triangles:** GPUs shade 2x2 quads; at pixel-sized triangles ~8x the needed work (Fatahalian et al.); keep
  triangles at ~10 px or more; 4x MSAA multiplies the cost on edge-dense meshes (crowds are all edges).
- **Crowd (36 M triangles):**
  - LOD by height on screen: a person is ~2,780/d px tall at 1440p, 50° FOV, so ~46 px at 60 m. Full mesh only
    within ~15-25 m.
  - A simplified 200-500-triangle LOD1 with the same vertex animation (meshoptimizer `simplify_with_attributes`)
    probably removes most of the triangles before any impostor work.
  - Animated impostors (Geopostors, I3D 2005) below ~80-100 px: a frontal ±90° view grid is enough, because
    spectators face the track.
  - **Split the crowd MultiMeshes into spatial chunks** (per stand segment) with visibility ranges: Godot culls a
    MultiMesh as one AABB.
  - Only once the GPU is the limit (triple 1440p).
- **meshoptimizer** (Kapoulkine): in Godot's own importer (PR #94241, 4.4) vertex-cache ordering gave ~17 % frame
  time on vertex-heavy scenes (prepass -33 %, shadows -25 %). From script: `SurfaceTool.optimize_indices_for_cache()`,
  `ImporterMesh.optimize_indices()` / `generate_lods()`. A Python binding (`pip install meshoptimizer`, builds with
  MSVC) or `gltfpack -noq` could do it in the exporter. GPU-side only.

### Part 3: what to try, in order

| # | Experiment | Side | Size | Measure with |
|---|---|---|---|---|
| 1 | Check `ARRAY_FLAG_COMPRESS_ATTRIBUTES` on track, crowd and merged meshes, and the AABB sizes (precision) | correctness | minutes | a print in the viewer |
| 2 | Clamp highlight and reflection peaks, plus the Tokuyoshi roughness term in the paint and glass shaders | image (car-edge shimmer) | small | `live_compare` on paint regions, shimmer in motion |
| 3 | Live clock: lower-envelope offset, percentile delay, rate correction instead of reset | motion | medium | `live_smooth.ps1`, `live_smoothness.py` jerk P99 |
| 4 | Hermite interpolation for cars and camera | motion | small-medium | same |
| 5 | Baked probes along the AI line replace the live cube | CPU (-2 faces a frame) | large | `perf_ab.ps1`, `compare.gd` on paint |
| 6 | Cells + texture arrays + fewer materials (already planned) | CPU (main lever) | large | `--bench`, `FM3_FPS_LOG` |
| 7 | DDS passthrough of FM3's DXT textures | fidelity + load time | medium | region sharpness, load time |
| 8 | Castaño alpha mips (fences, trees, crowd cards) | image at distance | medium | `compare.gd` on far fences |
| 9 | Crowd LOD1 + spatial chunks; impostors later | GPU (triple 1440p) | medium-large | `perf_ab` at 1440p |
| 10 | Back-face culling where FM3 culls | GPU | small | `perf_ab`, check for missing faces |

# F. Fox Engine (MGSV) and the CryEngine software ray-tracing demo: tips for us

Read 2026-12-09, summarized in my own words. Both are Threat Interactive frame analyses (an opinionated channel:
measure before believing).
- Video 26, "Why Fox Engine Is So Crazy Optimized" (YouTube `aB5qxp6SPPQ`, 22 min): one high-action frame of
  Metal Gear Solid V: The Phantom Pain on PC, under 11 ms.
- Video 32, "This Vendor Agnostic Ray Tracing Runs 120FPS" (YouTube `yxSrDAOB2xc`, 27 min): a CryEngine demo with
  compute-shader (software) ray-traced reflections. 13.8 ms in the debugger, ~30 % faster in the demo itself.

### 1. Fox Engine frame (deferred, 2015)

- **Partial prepass of terrain only,** drawn first; the prepassed content is shaded last in the base pass. The video
  says ~50 more large objects would have cost ≤0.3 ms and **halved** the most expensive draw, because half its
  pixels were overwritten later.
- **One 8x8 Bayer texture** used by almost every material for LOD fades, hair fades and alpha-test edges.
- **Small G-buffer thanks to material IDs:**
  - No base colour in the lighting pass; albedo is blended in at the resolve.
  - The specular colour and other parameters come from a **small per-material-ID lookup table**, not from G-buffer
    channels.
  - Fewer and smaller textures per asset: mostly BC1 plus a BC4, which is very cheap per pixel.
- **SSAO** at half resolution, with depth packed into the same target, so the blur reads one texture.
- **Indirect light** from a probe atlas, at half resolution, upsampled with depth. Naive upsampling looks blocky in
  dark areas.
- **Lights:** stencil volumes first, so lighting only runs on pixels inside the light. 16 shadowed lights with 4k
  shadow maps in ~1 ms; the biggest shadow cost is *clearing* the 4k maps.
- **Shadow pass with front-face culling:** fewer acne problems, and floors and terrain hardly cast, which is cheap.
  But faces (nose, lips) lose detail. The video's conclusion: engines should expose the shadow cull mode per
  material, so each case can use the right one.
- **Alpha-tested shadow casters** (two tree meshes) cost an extra ~0.24 ms. Opacity should be in a separate small
  texture, so the depth pass doesn't fetch RGB it never uses. Distant shadows needn't be 4k.
- **Exposure:** the diffuse lighting buffer (without albedo) is downsampled to 32x32 and read for auto exposure.
  Dark materials and emissives don't skew it.
- **Post:** bloom luminance stored in the alpha of the tonemapped frame. Lens effects on a half-resolution target
  (51 µs). Motion blur at half resolution. A tonemapper close to GT's ("tonemapping is the technical base, grading
  is the art").
- **Planar reflections** (sunglasses in cutscenes) rendered the same way as the main view, at a small resolution.
- **Lesson on foliage:** close foliage LODs should cut out the leaf shapes in geometry, so fewer pixels go through
  the alpha test.

### 2. CryEngine software ray-tracing demo

- **Clears:** clear depth only. G-buffer targets that get overwritten need no clear. This demo still clears three
  targets for nothing, and one of them is never used.
- **Base pass:** about half its cost comes from a few heavy materials (up to ~8 high-resolution, poorly packed
  textures; BC5 is called expensive). 21 % of their pixels are overwritten later. Rule of thumb: 3-4 textures per
  material at most.
- **A partial prepass of only the large near objects** (enabled through CryEngine config commands) gained **7 %,
  ~1 ms**. Depth-only drawing was measured ≥80 % cheaper than the textured draw.
- **Copies:** copying depth with a full-screen triangle costs ~2.7 M pixel-shader runs at 1080p; a compute shader
  is cheaper.
- **Ray-traced reflections** at ~70 % of the native pixel count (between checkerboard and full resolution).
  Upsampled spatially and accumulated over 2 frames, so it resolves quickly in motion. Glass alternates lines
  between the exterior reflection and the view through the glass.
- **Light culling** with geometric light bounds against a downsampled depth was faster than the compute-based
  binning seen elsewhere.
- **Shadow masks** use stencil volumes, so the costly projection only runs inside the light.
- **SMAA** stores its edge pixels in the stencil, so the blend pass only runs there. Here SMAA misses basic edges,
  and the TAA compensates by blurring.
- **Bad cube maps hurt realism more than no cube maps** (the video's conclusion from this demo and Callisto
  Protocol).
- **SSR** here costs more than the ray tracing, which they call plainly unoptimized.

### 3. What applies to us

| Tip | Our state | Action |
|---|---|---|
| Material ID + small parameter table instead of many materials | Our track materials split by shader, texture and parameters; each distinct material is a separate draw in Godot (RENDERER-OPT 1.6). | **Strongest link to our CPU problem.** Fox Engine's ID-to-table pattern is how to let many FM3 materials share one Godot material: write a material index per vertex (or in the texture-array layer record), and read the per-material constants (FM3's shader constants, alpha cut, blend flags) from a small data texture with `texelFetch`. Combined with texture arrays, groups that today split by parameters merge into one draw. Exporter work plus one shader variant. |
| Partial prepass of big near occluders only | Prepass off (it was a whole-scene prepass, a second submission of ~1,500 draws on a CPU-bound frame). | Not now. A partial one isn't possible per mesh in stock Godot (prepass is global). If the GPU ever becomes the limit, a large terrain/road cell drawn first via `render_priority` is the closest cheap approximation. |
| Shadow cull mode per material; front-face culling for cheap casters | Only cars cast; our materials use `cull_disabled`, so both faces go into the shadow map. | Small GPU win for car shadows: the per-car shadow proxy (RENDERER-OPT top 10 #3) can use its own material with `cull_front` (Fox Engine's trick). That gives fewer acne problems and half the rasterized faces. Godot also has `Light3D.shadow_reverse_cull_face`. Check the car shadow area with `compare.gd` (the round-2 check was 0.0). |
| Alpha-tested casters: opacity apart from colour | No alpha-tested casters (track and crowd don't cast). | Nothing to do. If cutout car parts (grilles) cast through the proxy, leave them out of it. |
| 8x8 Bayer dither for LOD fades | No LOD fades yet. | When visibility ranges or HLOD come: dither in our own shader (Godot's built-in fades switch to the transparent path). |
| Exposure from diffuse lighting at 32x32 | Exposure view re-renders the scene every 10 frames. | Same idea as Part C 2B (exposure from the main frame). Fox Engine adds: measure lighting without albedo, if FM3's W allows it. FM3's own method decides. |
| Planar reflections at small resolution | Mirrors: 864x192 SubViewports, one of three a frame. | Already that pattern. |
| Clear only depth; no full-screen-triangle copies | Godot manages its own clears. Our SubViewports can use `clear_mode = NEVER` when they are fully covered (already in Part A experiments). | Nothing new. |
| 3-4 textures per material, BC1 over BC5/BC7 | FM3 materials are DXT1/DXT5 plus our lightmap. | Fine. Keep FM3's DXT (DDS passthrough, Part E 1c). |
| "Bad cube maps are worse than none" | Our car paint reflects the live cube. | A warning for the baked-probe plan: probes that show the wrong surroundings (too far apart, no parallax) can look worse than today. A/B against the recomp with `compare.gd` on paint regions before switching. |
| Software RT, SSR, tiled light culling, SMAA stencil | FM3 has none of these; we copy FM3's look. | Not applicable. |

### 4. New experiments from these two videos
1. **Material-ID parameter table** (extends experiment 6 of Part E, "cells + texture arrays
   + fewer materials"): per-vertex material index plus a constants texture, so shader-parameter differences stop
   splitting draws. Measure draws and fps with `--bench` and `FM3_FPS_LOG`.
2. **Front-face-culled car shadow proxy** (with the proxy experiment): fewer acne problems, fewer rasterized faces.
   Check the shadow area with `compare.gd`.

# G. Ray tracing in Godot 4.7: what exists (2026-12-09)

- **Godot 4.7 has hardware ray tracing only as a low-level `RenderingDevice` API.** PR #99119 "Vulkan raytracing
  plumbing" was merged 2026-01-27, milestone 4.7. It is experimental and Vulkan only:
  - `blas_create` / `blas_build`, `tlas_create` / `tlas_build`
  - `raytracing_pipeline_create`, then `raytracing_list_begin`, `raytracing_list_bind_raytracing_pipeline`,
    `raytracing_list_bind_uniform_set`, `raytracing_list_set_push_constant`, `raytracing_list_trace_rays`,
    `raytracing_list_end`
  - the shader binding table: `hit_sbt_*`
  - feature checks `SUPPORTS_RAY_QUERY` and `SUPPORTS_RAYTRACING_PIPELINE`
  - Fixes land only in 4.8: PR #122051 "Fix various raytracing issues", merged 2026-08-04.
- **Godot's own renderer uses none of it.** SSR, SSIL, SDFGI, VoxelGI and ReflectionProbe are not ray traced.
- Both PCs support Vulkan ray tracing: the 7900 XTX (RDNA 3) and the RX 6650 XT (RDNA 2).
- **The most visible use would be ray-traced car reflections:** the paint would show the other cars, nearby track and
  the car's own wheels and mirrors. Shape of it:
  1. A BLAS for each merged track mesh and each car model, built at load.
  2. A TLAS with the 8 car matrices, updated every frame.
  3. A reduced-resolution ray pass over the paint pixels. Hits shaded with albedo x lightmap; this needs every track
     texture reachable from one shader, and the planned texture arrays help.
  4. The paint shader reads the result, with the cube as fallback for misses.
  - Effort: days.
  - Risks: an experimental API, and how to hook it into Godot's frame (a CompositorEffect or our own RD pass on the
    render thread).
  - It departs from FM3's look, so opt-in only.
- **A quick first look instead:** Godot's built-in SSR (environment switch). On-screen content only; it needs the
  depth prepass back on and probably changes to our custom paint shaders.
