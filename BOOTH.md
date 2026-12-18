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
