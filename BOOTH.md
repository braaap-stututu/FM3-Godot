# The paint and vinyl booth (Godot)

Started 2026-12-18 (the user: a Godot paint and vinyl booth that also covers what FM3 cannot paint or sticker:
plastic bumpers, wing mirrors, chrome / metal parts and badges, the glass, maybe the interior). FM3's own livery layer
is legacy (memory: livery-system-vision); this one works on every mesh of the car.

    booth.cmd [car]                        (e.g. booth.cmd HON_CRXDelSol_95; the library's out/cars/<car>.gltf)
    godot --path godot -s res://booth/booth_main.gd -- --car <car> [--shot <png> --demo [--side]]   (offline picture)

Controls: left click picks a part (any mesh: body, bumpers, mirrors, chrome, badges, glass, lamps, the cockpit's
seats / dash / headliner) or, in vinyl mode, places the chosen vinyl where the click lands; right drag orbits, the wheel
zooms (into the cabin), I jumps to the driver's seat; 1-5 the finish (original, gloss, matte, metallic, chrome), P paints
the picked part with the picker's colour, R restores it; V / Tab vinyl mode, N / M the previous / next vinyl, [ ] size,
, . turn (15 degrees), C recolours the last vinyl, Delete removes it; Ctrl+S saves `user://booth/<car>.json`, loaded on the
next start. Glass keeps its see-through (the colour at 45 %).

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
  layout) not read yet; a vinyl picker with thumbnails (keys only now).
- The left / right wheel sides are guessed from the driver's side (anchors); the axle height from the ride height.
