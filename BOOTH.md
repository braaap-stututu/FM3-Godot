# The paint and vinyl booth (Godot)

Started 2026-12-18 (the user: a Godot paint and vinyl booth that also covers what FM3 cannot paint or sticker:
plastic bumpers, wing mirrors, chrome / metal parts and badges, the glass, maybe the interior). FM3's own livery layer
is legacy (memory: livery-system-vision); this one works on every mesh of the car.

    booth.cmd [car]                        (e.g. booth.cmd HON_CRXDelSol_95; the library's out/cars/<car>.gltf)
    godot --path godot -s res://booth/booth_main.gd -- --car <car> [--shot <png> --demo [--side]]   (offline picture)

Controls (mouse first, 2026-12-18 afternoon; the panel on the left holds the colour picker, the finish, the
vinyl palette with thumbnails and a filter, size / turn sliders, Undo / Redo / Save and the views):
- **Paint tab:** left click on the car paints the part under the cursor (any mesh: body, bumpers, mirrors, chrome,
  badges, glass, lamps, the cockpit's seats / dash / headliner) with the panel's colour and finish; keep the button
  down and drag to paint every part you pass (one undo step). The part under the cursor is highlighted and named.
  Right click a part: back to the game's look. Alt + click: take the part's colour. "Whole body" paints every part
  with the car's paint material, "Reset all" undoes every part.
- **Vinyls tab:** pick a vinyl in the palette; a ghost of it follows the cursor over the car; left click places it.
  Click a placed vinyl to select it (a tinted box), drag it over the surface, wheel resizes it, Shift + wheel turns it
  (or the sliders), a new colour recolours it, Delete removes it, Esc deselects.
- **Camera:** left drag off the car (or right drag anywhere) orbits, middle drag pans, wheel zooms (into the cabin);
  view buttons / keys F front, S side, B rear, T top, I the driver's seat.
- **Keys:** Ctrl+Z / Ctrl+Y (Ctrl+Shift+Z) undo / redo (200 steps), Ctrl+S save `user://booth/<car>.json` (loaded on
  the next start, read by the race viewer), 1-5 the finish (original, gloss, matte, metallic, chrome), Tab paint /
  vinyls, [ ] size, , . turn, N / M previous / next vinyl.
- `--selftest [--shot png]` drives real mouse events through every action (paint by click, orbit by dragging the sky,
  undo / redo, right-click reset, place / drag / resize / turn / delete a vinyl, save) and prints ok / FAIL per step:
  18 of 18 ok on FER_599GTO_11 (`out/booth/selftest_599gto.png`). Glass keeps its see-through (the colour at 45 %).

Pieces:
- `tools/fm3_vinyl.py <Media/Livery/vinyls> out/booth/vinyls [--size N]`: FM3's 800 vinyl shapes (decoded: small
  meshes, 36-byte vertices, triangle strips with 0xFFFF restarts) as white masks; the booth tints them.
- `godot/booth/booth.gd`: the car (its database colour from `<car>_colors.json`, the wheels placed from the car's
  `physics/maxdata.xml`: wheelbase, outer tracks, ride height), picking by ray against each mesh's trimesh, paint as a
  material override per part, vinyls as Godot Decals (projected: they land on any surface, glass and chrome too).

Save format (`version` 1): `{"car", "parts": {node name: {"color": [r, g, b], "finish"}}, "vinyls": [{"vinyl", "pos",
"normal", "size", "rot", "color"}]}`, positions in the library glTF's car space.

## FM4 materials (2026-12-18 evening; the user: "make godot have fm4 materials available")
- `tools/fm4_materials.py` reads FM4's car materials: one technique per material name, 196 in `shaders_v16.fxobj`
  (`tools/fm3_fxobj.py techniques()`: technique -> passes -> pixel shader -> its constant table, the layout as EVO's
  `ShaderTextures.cs` reads it) and the one-material effects of `CustomCarShaders.xml` over them: 267 materials, each
  with its constants (DiffuseColor / BlackColor / StitchColor, ReflectionColor, SpecularColor, Glossiness /
  SpecularPower, FresnelIndex, BumpScale, BumpTile / UVTile, GlassColor) and its samplers mapped through Shared.zip's
  `textures.xml` (34 shared textures as PNG: carbon weave, leather / cloth / plastic / headliner grain, the stitches,
  suede's clouds, grilles) -> `out/fm4mat/`. Needs Shared.zip unpacked to `work/fm4/shared` (fm3unzip).
- `godot/viewer/fm4_car.gdshader` + `fm4_material.gd` draw them: the car's own texture x the colour x 2 where the
  technique reads one (nodamage, interior), a shared detail texture and normal map tiled BumpTile times, metal /
  roughness / specular / clear coat from the constants, alpha cut-out where the part's own material had it.
  The constants are the effects' defaults (the game may set some at run time); the mapping to Godot's lighting is
  a reading, not a measured match (no FM4 picture to compare).
- A car built from FM4's own files (`python tools/fm4_car.py --car FER_599GTO_11 --name FER_599GTO_11 --out out/cars`:
  FM4's model under the name the stream gives the EVO port, with `<car>_fm4.json` beside it) has its parts drawn with
  FM4's materials in the booth and the race view (122 parts on the 599 GTO; the paint, glass, lamps, gauges, tyres
  and badges stay the viewer's own). Booth: the "FM4 material" menu (227) paints any part with any of them, in the
  picker's colour (the material's grain kept) or its own; saved as `"finish": "fm4:<name>[:tint]"`.
- Live fixes (2026-12-18 night, the user's comparison of game and Godot pictures): FM4's techniques that paint in the
  body colour (they read nodamage and carry PaintColor / PaintScale: misc, body_3, plastic2, bumper_frame,
  undercarriage, weatherstrip on the 599 GTO) are built as paint (`fm3_car_library.PAINT_EXTRA`, filled by
  fm4_car.py; the wheel / brake ones left out): the body was white with a red band where the game shows it all red.
  The race view leaves the cockpit to its own shaders (they carry the in-car light; FM4's materials there drew light
  grey), and grilles and the exterior model's cabin parts to the viewer's materials (FM4's grille drew as a white
  lattice on the bonnet). The booth keeps FM4's cockpit materials.
- More live fixes (same night, five live runs, `tools/evo/fm3_race_live_599gto.ps1`): FM4's colour textures are stored
  for the Xbox 360's gamma curve, FM3's in sRGB: `fm3_tex.fm4_to_fm3_colour` converts them as fm4_car.py loads them
  (interior: |ours - EVO's FM3 file| 7.3 -> 1.5 levels); parts on nodamage mix the paint in where its alpha is 0
  (fm4_car.gdshader paint_mix); grilles draw as FM4's black (the bonnet vents); techniques with no colour and no
  texture are black (black_glass: the light strips beside the rear window); `--cockpit-from <FM3-format car>` builds the
  cockpit from the EVO port's (the game races that one). HUD: the race clock adds the pieces of the stream clock's
  restarts after the start (it restarted ~23 s in: Godot showed 1.3 s where the game showed 24.6), and the lap row
  shows from the first crossing (fm3_hud.gd). Liveries: the test now runs tools/live_liveries.py (AI race liveries
  come from the running game: the grey Porsche of the first run had none captured).
- The in-car cockpit (fixed 2026-12-18 night, four more live runs): three causes. (1) `out/cars/cabin.json` had no entry
  for the new car (`tools/fm3_cabin.py`, run after new cars): no cabin shadow radius, the sun lit the whole cabin.
  (2) `tools/fm3_car_bump.py` had not run for it: the bump-mapped parts (the dash top's bump_leather) had no second UV,
  every texel read one normal-map texel: the dash top 2x the game's. (3) FM3's `cockpit_carbon_fiber` technique reads no
  interior texture (shaders_v11: carbonFiberSampler and CarbonFiberDiffuseColor 0.2, a gamma-space constant): the FM4
  interior texture under the carbon parts is a light checker, the steering wheel drew light grey; fm4_car.py builds the
  cockpit's carbon as 0.2 gamma (0.033 linear). Live against the game, same moment, in-car (mean luminance): wheel rim
  19.0 / 19.3, rim right 12.5 / 13.4, lower right 18.0 / 22.7, dash top 23.8 / 19.4, A-pillar 13.0 / 7.0. A control
  race with FM3's own 599 (FER_599_06) showed its dash right already (Godot 35.5, game 45.8). FM3's own library cars
  still take the interior texture under carbon too (dark on theirs; the game's technique ignores it): not changed.
- The recipe for an FM4 car in the race view (EVO port installed): `python tools/fm4_car.py --car <car> --name <FM3N>
  --out out/cars --cockpit-from work/assets/cars/<FM3N>` (FM4's model and materials, EVO's FM3 cockpit), then
  `python tools/fm3_car_bump.py work/assets/cars out/cars <FM3N>` (again after every fm4_car.py run: it rewrites the
  glTF) and `python tools/fm3_cabin.py <FM3-files> work/assets/cars out/cars` (or add the car's entry).
- Carbon aero parts (2026-12-18 night, the user: "fix the carbon aero parts"): the 599 GTO's diffuser, front splitter,
  side skirts and front corner pieces (carbon_fiber_28 / 92 / 46 / 51 / 56 / 63) took FM4's carbon (DiffuseColor 0.2
  read as linear, a clear coat): light grey where the game draws near black. The game draws the EVO port with FM3's
  carbon (CarbonFiberDiffuseColor 0.2, gamma): `fm4_material.gd GAME_LOOK` gives a car's own carbon parts 0.033 linear
  with FM4's dark weave colour (Shared carbonFiber.xds) and its weave normal map; their UVs are already weave-scale
  (~200 units a metre, tile 1). Live: the diffuser near black in both. Carbon painted in the booth on another part
  takes the same look, its weave tiled to keep the size (`weave_tile_k`: 200 / the part's UV units per metre; a body
  panel ~0.18 -> x1126). Booth: `--paint-part <node>:<technique>[:tint]` for stills.
- Open (not carbon): the lower rear under the bumper (misc / matte_colors around the exhausts) is lighter in the race
  view than in the game: both games draw them as paint mixed by the texture's alpha with the car's baked light; the race
  view's paint has no baked occlusion (a general lighting difference). The body's paint shows red patches through a
  part painted another colour in the booth (two overlapping meshes; seen before these changes).
- (Done: FM4's carbon on a paint atlas keeps its weave size: weave_tile_k.)

## Vinyls baked into the textures (2026-12-18 evening; the user: "do the vinyl baked into texture thing")
- Decals projected a box: they also marked whatever passed through it (another car, the road, an inner panel).
  Baked, a vinyl lives in the texture space (UV0) of the parts it covers: `godot/viewer/vinyl_bake.gd` draws each
  part it touches flattened into its UV layout on the GPU (`vinyl_bake.gdshader`, POSITION = UV), each texel takes
  the vinyls whose box holds its car-space point and that face its way (|normal . vinyl normal| >= 0.3: nothing
  through to the far side), `vinyl_dilate.gdshader` closes the UV seams (4 texels), and `vinyl_layer.gdshader` lays
  the layer over the part's own material as its `material_overlay` (paint, FM4 materials, chrome alike).
- One layer per texture atlas (the parts on the paint's nodamage share it: 2048 x 2048), parts on no atlas one each
  (512 x 512); up to 64 vinyls a bake; box depth = 0.35 x the size (3-25 cm). FM3 / FM4 UV0 is nearly unique per side
  (left and right share 8-11 % of an FM3 body's paint texels, 0.3 % of the FM4 599 GTO's): there, a vinyl shows on
  both sides.
- Booth: while editing vinyls (Vinyls tab) they show as live decals; back on the Paint tab, and on Save, they are
  baked and shown baked. Save writes `user://booth/<car>_vinyl_<n>.png` + `"vinyl_layers": [{"png", "meshes"}]`
  (version 2); the race view (`world_view.gd _booth_vinyl_layers`) lays them over the named parts and keeps those parts
  out of the body merge; a file without layers still gets decals. Checked: decal and baked pictures of the same three
  vinyls (an asymmetric one included) agree in place and orientation (`out/booth/selftest_599gto_decal.png` /
  `_baked.png`).
- The existing decals could also be limited to chosen parts with Godot's `cull_mask` (render layers), but there are
  only 20 layers for the whole scene, shared between all cars: the bake is exact per part.

## Lighting presets (2026-12-18 evening; the user: the booth lit as the game's tracks)
- `python tools/booth_lighting.py` -> `out/booth/lighting.json`: per exported track (27) the game's sun direction (the
  scene glTF's sun node), LightColor, ShadowColor / LightAmbient, the sky's SH top / bottom and the fog colour
  (`out/world/<scene>_track.json`). The booth's "Light" menu (Studio + the tracks) sets the sun's direction, colour
  and strength and tints the sky (top, horizon = fog, ground); `--light <track>` for stills.

## In the race viewer (2026-12-18)
world_view.gd `_apply_booth` paints a car's booth parts when its library model attaches: each takes a copy of the
car's own paint material (fm3_carpaint, lit as the body) in the booth colour, registered for the per-frame updates
(cube, shade, sun); booth parts stay out of the body merge (`_merge_car_body`), and the livery step leaves them alone
(it repainted them at first). Checked live (career grid, chase view, a test file: the CR-X's black trim blue, chrome
gold): `out/booth/live_crx_booth.png`. FM3_BOOTH=0 off, FM3_BOOTH_DEBUG=1 lists the parts' materials after 3 s.

## Open / next
- **Vinyls in the race view (2026-12-18):** `_booth_vinyls` puts the saved decals (car space) under an anchor node
  registered as a body part at the car's attach matrix, so they move with the car (`world_view: ... N vinyls from the
  paint booth`). A booth file may hold vinyls only. Each decal projects 0.12 m deep along its normal (the booth's own
  set-up): it can also mark another car or the road that passes through that box. Checked live (career grid, chase
  view, a test file with four vinyls: the rear one on the CR-X's tail, following it; `out/booth/live_crx_vinyl.png`).
- `fm3_vinyl.py` (2026-12-18): text vinyls hold 40-byte vertices 4 bytes on from the header's stride (36); read with 36
  their positions came out NaN / 6e36 (garbled shapes). All 800 exported again (f_05: 20 % of the square covered). The reader now takes the first layout with finite, sane positions.
- Hand drawing (pixels with the mouse) and stickers from image files; FM3's 467 decals (`Media/Livery/decals`, another
  layout) not read yet; (the vinyl picker with thumbnails: done, the mouse editor above).
- The FM4 599 GTO (EVO port) shows a white speckle along its sills in Godot's library render (not checked: texture or alpha).
- The left / right wheel sides are guessed from the driver's side (anchors); the axle height from the ride height.
