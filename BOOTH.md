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

## Open / next
- **The race viewer** does not apply a booth file yet: world_view.gd places each car part itself every frame (much of
  it in C++, FM3Live): per-part overrides fit its material set-up (`_attach_library_car`), the vinyls need decals
  parented to the body part (or baked into a texture per part).
- Hand drawing (pixels with the mouse) and stickers from image files; FM3's 467 decals (`Media/Livery/decals`, another
  layout) not read yet; a vinyl picker with thumbnails (keys only now).
- The left / right wheel sides are guessed from the driver's side (anchors); the axle height from the ride height.
