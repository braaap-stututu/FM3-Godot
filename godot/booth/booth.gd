extends Node3D
## The paint and vinyl booth (2026-12-18, the user's: paint and put vinyls on the parts FM3 cannot: plastic bumpers,
## mirrors, chrome / metal, badges, glass, the interior). A car from the library (out/cars/<car>.gltf) on a turntable:
##   left click        pick a part (any mesh: body, trim, glass, cockpit) / place the chosen vinyl (vinyl mode)
##   right drag, wheel orbit, zoom (down to inside the cabin); I = the driver's seat view
##   P                 paint the picked part with the colour and finish (1 original, 2 gloss, 3 matte, 4 metallic, 5 chrome)
##   R                 the picked part back to the game's look
##   V / Tab           vinyl mode on / off; [ ] the vinyl's size, , . its turn, N / M the previous / next vinyl,
##                     C the vinyl takes the current colour; Delete the last vinyl
##   Ctrl+S            save (user://booth/<car>.json), loaded again on start
## Colour: the picker on the right. Vinyls are FM3's own shapes (tools/fm3_vinyl.py -> out/booth/vinyls/*.png),
## projected as decals: they cover whatever surface they land on, glass and chrome included.
## Offline check: --shot <png> [--demo] renders one picture (the demo paints the first parts and places a vinyl).

const FINISHES := ["original", "gloss", "matte", "metallic", "chrome"]

var car_name := ""
var car_root: Node3D
var cam: Camera3D
var yaw := 0.6
var pitch := 0.25
var dist := 5.5
var target := Vector3(0, 0.6, 0)
var picked: MeshInstance3D = null
var picked_box: MeshInstance3D = null
var colour := Color(0.85, 0.1, 0.1)
var finish := 1
var originals := {}      # MeshInstance3D -> its original materials (per surface)
var parts := {}          # node name -> {"color": [r, g, b], "finish": name}
var decals := []         # [{vinyl, pos, normal, up, size, rot, color, node}]
var vinyl_mode := false
var vinyls: Array = []   # names
var vinyl_i := 0
var vinyl_size := 0.4
var vinyl_rot := 0.0
var vinyl_dir := ""
var save_dir := "user://booth"
var ui_label: Label
var picker: ColorPickerButton
var dragging := false


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	car_name = _arg(args, "--car", "HON_CRXDelSol_95")
	var cars_dir := _arg(args, "--cars", ProjectSettings.globalize_path("res://").path_join("../out/cars").simplify_path())
	vinyl_dir = _arg(args, "--vinyls", ProjectSettings.globalize_path("res://").path_join("../out/booth/vinyls").simplify_path())
	_world()
	_load_car(cars_dir.path_join(car_name + ".gltf"))
	_load_vinyls()
	_ui()
	_load_saved()
	var shot := _arg(args, "--shot", "")
	if shot != "":
		if args.has("--demo"):
			_demo()
		_update_cam()
		await get_tree().process_frame
		await get_tree().process_frame
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(shot)
		print("booth: wrote ", shot)
		get_tree().quit()


func _arg(args: PackedStringArray, key: String, d: String) -> String:
	var i := args.find(key)
	return args[i + 1] if i >= 0 and i + 1 < args.size() else d


func _world() -> void:
	var env := WorldEnvironment.new()
	var e := Environment.new()
	var sky := Sky.new()
	sky.sky_material = ProceduralSkyMaterial.new()
	e.background_mode = Environment.BG_SKY
	e.sky = sky
	e.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	e.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	e.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.environment = e
	add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, 30, 0)
	sun.shadow_enabled = true
	add_child(sun)
	var floor_ := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(30, 30)
	floor_.mesh = pm
	var fm := StandardMaterial3D.new()
	fm.albedo_color = Color(0.32, 0.33, 0.35)
	fm.roughness = 0.6
	floor_.material_override = fm
	add_child(floor_)
	cam = Camera3D.new()
	cam.fov = 50
	cam.near = 0.02
	add_child(cam)
	cam.current = true


func _load_car(path: String) -> void:
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	if doc.append_from_file(path, st) != OK:
		push_error("booth: cannot load " + path)
		return
	car_root = doc.generate_scene(st)
	add_child(car_root)
	_place_wheels(path)
	# lift the car onto the floor (the tyres' bottom)
	var aabb := _bounds(car_root)
	car_root.position.y -= aabb.position.y
	target = Vector3(aabb.get_center().x, aabb.size.y * 0.45, aabb.get_center().z)
	dist = maxf(aabb.size.length() * 1.1, 3.0)
	# the body's paint: the library's is white (the race viewer sets the database colour): the car's first colour here
	var cols = JSON.parse_string(FileAccess.get_file_as_string(path.get_basename() + "_colors.json")) if FileAccess.file_exists(path.get_basename() + "_colors.json") else {}
	var body_col := Color(0.8, 0.8, 0.82)
	if typeof(cols) == TYPE_DICTIONARY and not cols.is_empty():
		var keys: Array = cols.keys()
		keys.sort_custom(func(a, b): return int(a) < int(b))
		var c0: Array = cols[keys[0]]
		body_col = Color(c0[0], c0[1], c0[2])
	for mi in _meshes(car_root):
		var mats := []
		for s in mi.mesh.get_surface_count():
			var m: Material = mi.get_active_material(s)
			if m is BaseMaterial3D and String(m.resource_name) == "paint":
				m = (m as BaseMaterial3D).duplicate()
				(m as BaseMaterial3D).albedo_color = body_col
				(m as BaseMaterial3D).clearcoat_enabled = true
				mi.set_surface_override_material(s, m)
			mats.append(m)
		originals[mi] = mats
		mi.create_trimesh_collision()


## The library keeps the wheels in wheel space (the race viewer places them from the stream): here from the car's
## physics/maxdata.xml (wheelbase, outer track widths, the wheelbase's bottom centre) and the tyre's own size.
func _place_wheels(path: String) -> void:
	var car := path.get_file().get_basename()
	var md := path.get_base_dir().path_join("../../../work/assets/cars/%s/physics/maxdata.xml" % car).simplify_path()
	var wb := 2.5
	var tf := 1.6
	var tr := 1.6
	var cz := 0.0
	var ride := 0.15
	if FileAccess.file_exists(md):
		var x := FileAccess.get_file_as_string(md)
		wb = _xml_f(x, "Wheelbase", wb)
		tf = _xml_f(x, "FrontTrackOuter", tf)
		tr = _xml_f(x, "RearTrackOuter", tr)
		ride = _xml_f(x, "FrontStockRideHeight", ride)
		var i := x.find("<BottomCenterWheelbasePos")
		if i >= 0:
			cz = _xml_f(x.substr(i, 200), "z", 0.0)
	var groups := {}
	for mi in _meshes(car_root):
		var nm := String(mi.name)
		if nm.begins_with("wheel_") or nm.begins_with("brake_"):
			var parts := nm.split("_")
			for k in range(parts.size()):
				if parts[k].is_valid_int() and int(parts[k]) <= 3 and k >= 2:
					if not groups.has(int(parts[k])):
						groups[int(parts[k])] = []
					groups[int(parts[k])].append(mi)
					break
	if groups.is_empty():
		return
	var rad := 0.3
	var width := 0.2
	for mi in groups.get(0, []):
		if String(mi.name).contains("tire"):
			var a: AABB = mi.get_aabb()
			rad = maxf(a.size.y, a.size.z) * 0.5
			width = a.size.x
	# body space: front at -z (the tail lights face +z); k = 0 LF, 1 RF, 2 RR, 3 LR
	var drv = JSON.parse_string(FileAccess.get_file_as_string(path.get_basename() + "_anchors.json")) if FileAccess.file_exists(path.get_basename() + "_anchors.json") else null
	var left_x := -1.0
	if typeof(drv) == TYPE_DICTIONARY and drv.has("wheel") and float(drv["wheel"][0]) > 0.0:
		left_x = 1.0  # (the driver's side taken as the left)
	var body_bottom := INF
	for mi in _meshes(car_root):
		if not String(mi.name).begins_with("wheel_") and not String(mi.name).begins_with("brake_") and String(mi.name).begins_with("carbin_"):
			body_bottom = minf(body_bottom, (mi.transform * mi.get_aabb()).position.y)
	# the ground lies the ride height below the body's lowest point; the axle a tyre radius above it
	var axle_y := body_bottom - ride + rad if body_bottom < INF else rad
	for k in groups:
		var front: bool = k <= 1
		var left: bool = k == 0 or k == 3
		var half := (tf if front else tr) * 0.5 - width * 0.5
		var pos := Vector3((left_x if left else -left_x) * half, axle_y, cz + (-wb * 0.5 if front else wb * 0.5))
		for mi in groups[k]:
			mi.transform.origin = pos


func _xml_f(x: String, key: String, d: float) -> float:
	var i := x.find(key + "=\"")
	if i < 0:
		return d
	var j := x.find("\"", i + key.length() + 2)
	return float(x.substr(i + key.length() + 2, j - i - key.length() - 2))


func _meshes(n: Node, out: Array = []) -> Array:
	for c in n.get_children():
		if c is MeshInstance3D and c.mesh != null:
			out.append(c)
		_meshes(c, out)
	return out


func _bounds(n: Node) -> AABB:
	var b := AABB()
	var first := true
	for mi in _meshes(n):
		var a: AABB = mi.global_transform * mi.get_aabb() if mi.is_inside_tree() else mi.transform * mi.get_aabb()
		b = a if first else b.merge(a)
		first = false
	return b


func _load_vinyls() -> void:
	var d := DirAccess.open(vinyl_dir)
	if d == null:
		return
	for f in d.get_files():
		if f.ends_with(".png"):
			vinyls.append(f.get_basename())
	vinyls.sort()


func _ui() -> void:
	var cl := CanvasLayer.new()
	add_child(cl)
	ui_label = Label.new()
	ui_label.position = Vector2(12, 8)
	ui_label.add_theme_color_override("font_color", Color.WHITE)
	ui_label.add_theme_color_override("font_outline_color", Color.BLACK)
	ui_label.add_theme_constant_override("outline_size", 4)
	cl.add_child(ui_label)
	picker = ColorPickerButton.new()
	picker.color = colour
	picker.size = Vector2(120, 36)
	picker.anchor_left = 1.0
	picker.anchor_right = 1.0
	picker.offset_left = -140
	picker.offset_right = -20
	picker.offset_top = 12
	picker.offset_bottom = 48
	picker.color_changed.connect(func(c): colour = c)
	cl.add_child(picker)
	_status()


func _status() -> void:
	if ui_label == null:
		return
	var pn := String(picked.name) if picked else "(click a part)"
	var vn: String = vinyls[vinyl_i] if not vinyls.is_empty() else "(no vinyls: run tools/fm3_vinyl.py)"
	ui_label.text = "%s   part: %s   finish: %s (1-5, P paint, R reset)\nvinyl mode %s: %s  size %.2f m  turn %d deg  ([ ] , . N M C Del)   Ctrl+S save   %d parts, %d vinyls" % [
		car_name, pn, FINISHES[finish], "ON" if vinyl_mode else "off (V)", vn, vinyl_size, int(vinyl_rot), parts.size(), decals.size()]


func _update_cam() -> void:
	var off := Vector3(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw)) * dist
	cam.global_position = target + off
	cam.look_at(target, Vector3.UP)


func _process(_d: float) -> void:
	_update_cam()


func _unhandled_input(ev: InputEvent) -> void:
	if ev is InputEventMouseButton:
		var mb: InputEventMouseButton = ev
		if mb.button_index == MOUSE_BUTTON_RIGHT:
			dragging = mb.pressed
		elif mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			dist = maxf(dist * 0.9, 0.15)
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			dist = minf(dist * 1.1, 40.0)
		elif mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
			_click(mb.position)
	elif ev is InputEventMouseMotion and dragging:
		var mm: InputEventMouseMotion = ev
		yaw -= mm.relative.x * 0.008
		pitch = clampf(pitch + mm.relative.y * 0.008, -1.4, 1.4)
	elif ev is InputEventKey and ev.pressed:
		_key(ev as InputEventKey)


func _key(k: InputEventKey) -> void:
	match k.keycode:
		KEY_1, KEY_2, KEY_3, KEY_4, KEY_5:
			finish = k.keycode - KEY_1
		KEY_P:
			if picked:
				paint(picked, colour, finish)
		KEY_R:
			if picked:
				reset(picked)
		KEY_V, KEY_TAB:
			vinyl_mode = not vinyl_mode
		KEY_BRACKETLEFT:
			vinyl_size = maxf(vinyl_size * 0.85, 0.02)
		KEY_BRACKETRIGHT:
			vinyl_size = minf(vinyl_size * 1.18, 5.0)
		KEY_COMMA:
			vinyl_rot -= 15.0
		KEY_PERIOD:
			vinyl_rot += 15.0
		KEY_N:
			vinyl_i = (vinyl_i - 1 + max(vinyls.size(), 1)) % max(vinyls.size(), 1)
		KEY_M:
			vinyl_i = (vinyl_i + 1) % max(vinyls.size(), 1)
		KEY_C:
			if not decals.is_empty():
				decals[-1]["color"] = [colour.r, colour.g, colour.b, 1.0]
				(decals[-1]["node"] as Decal).modulate = colour
		KEY_DELETE:
			if not decals.is_empty():
				(decals.pop_back()["node"] as Node).queue_free()
		KEY_I:
			var b := _bounds(car_root)
			target = b.get_center() + Vector3(-b.size.x * 0.18, b.size.y * 0.15, 0.0)
			dist = 0.2
		KEY_S:
			if k.ctrl_pressed:
				save()
	_status()


func _ray(screen: Vector2) -> Dictionary:
	var from := cam.project_ray_origin(screen)
	var to := from + cam.project_ray_normal(screen) * 100.0
	var q := PhysicsRayQueryParameters3D.create(from, to)
	return get_world_3d().direct_space_state.intersect_ray(q)


func _click(screen: Vector2) -> void:
	var hit := _ray(screen)
	if hit.is_empty():
		return
	var body: Node = hit["collider"]
	var mi := body.get_parent() as MeshInstance3D
	if vinyl_mode and not vinyls.is_empty():
		add_vinyl(vinyls[vinyl_i], car_root.to_local(hit["position"]), car_root.global_transform.basis.inverse() * (hit["normal"] as Vector3),
			vinyl_size, vinyl_rot, colour)
	elif mi:
		picked = mi
	_status()


## Paint a part: its every surface takes the colour with the finish's look (the original's textures kept as the
## colour's detail for "original"; the others are flat car paint, like a wrap).
func paint(mi: MeshInstance3D, c: Color, f: int) -> void:
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	match FINISHES[f]:
		"gloss":
			m.roughness = 0.08
			m.metallic = 0.0
			m.clearcoat_enabled = true
			m.clearcoat = 1.0
		"matte":
			m.roughness = 0.85
		"metallic":
			m.roughness = 0.25
			m.metallic = 0.75
			m.clearcoat_enabled = true
		"chrome":
			m.roughness = 0.03
			m.metallic = 1.0
		_:
			var o = originals.get(mi, [null])[0]
			if o is BaseMaterial3D:
				m = (o as BaseMaterial3D).duplicate()
				m.albedo_color = c
	# glass stays see-through in its colour
	if String(mi.name).contains("glass") or String(mi.name).contains("window"):
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		m.albedo_color.a = 0.45
	mi.material_override = m
	parts[String(mi.name)] = {"color": [c.r, c.g, c.b], "finish": FINISHES[f]}


func reset(mi: MeshInstance3D) -> void:
	mi.material_override = null
	parts.erase(String(mi.name))


## A vinyl as a projected decal at a point of the car (car space), facing along the surface normal.
func add_vinyl(name_: String, pos: Vector3, normal: Vector3, size_: float, rot: float, c: Color) -> void:
	var img := Image.load_from_file(vinyl_dir.path_join(name_ + ".png"))
	if img == null:
		return
	img.generate_mipmaps()
	var d := Decal.new()
	d.texture_albedo = ImageTexture.create_from_image(img)
	d.modulate = c
	d.size = Vector3(size_, 0.12, size_)
	d.upper_fade = 0.0
	d.lower_fade = 0.0
	# Decal projects along its -Y: point Y away from the surface
	var n := normal.normalized()
	var ref := Vector3.UP if absf(n.dot(Vector3.UP)) < 0.95 else Vector3.FORWARD
	var x := ref.cross(n).normalized()
	var z := x.cross(n).normalized()
	var b := Basis(x, n, z) * Basis(Vector3.UP, deg_to_rad(rot))
	d.transform = Transform3D(b, pos)
	car_root.add_child(d)
	decals.append({"vinyl": name_, "pos": [pos.x, pos.y, pos.z], "normal": [n.x, n.y, n.z], "size": size_, "rot": rot,
		"color": [c.r, c.g, c.b, c.a], "node": d})


func save() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(save_dir))
	var ds := []
	for d in decals:
		var e: Dictionary = d.duplicate()
		e.erase("node")
		ds.append(e)
	var f := FileAccess.open(save_dir.path_join(car_name + ".json"), FileAccess.WRITE)
	f.store_string(JSON.stringify({"car": car_name, "version": 1, "parts": parts, "vinyls": ds}, " "))
	print("booth: saved ", ProjectSettings.globalize_path(save_dir.path_join(car_name + ".json")))


func _load_saved() -> void:
	var p := save_dir.path_join(car_name + ".json")
	if not FileAccess.file_exists(p):
		return
	var j = JSON.parse_string(FileAccess.get_file_as_string(p))
	if typeof(j) != TYPE_DICTIONARY:
		return
	var by_name := {}
	for mi in _meshes(car_root):
		by_name[String(mi.name)] = mi
	for nm in j.get("parts", {}):
		if by_name.has(nm):
			var e: Dictionary = j["parts"][nm]
			var c: Array = e["color"]
			paint(by_name[nm], Color(c[0], c[1], c[2]), maxi(FINISHES.find(String(e["finish"])), 0))
	for v in j.get("vinyls", []):
		var p_: Array = v["pos"]
		var n_: Array = v["normal"]
		var c_: Array = v["color"]
		add_vinyl(v["vinyl"], Vector3(p_[0], p_[1], p_[2]), Vector3(n_[0], n_[1], n_[2]), float(v["size"]), float(v["rot"]),
			Color(c_[0], c_[1], c_[2], c_[3]))


## The offline check: paint a bumper-like part, the mirrors and a chrome part, put two vinyls on the side and the glass.
func _demo() -> void:
	var ms := _meshes(car_root)
	var done := 0
	for mi in ms:
		var nm := String(mi.name)
		if nm.contains("mirror") or nm.contains("chrome") or nm.contains("bumper") or nm.contains("plastic") or nm.contains("badge"):
			paint(mi, Color(0.05, 0.35, 0.9) if done % 2 == 0 else Color(1.0, 0.75, 0.0), 1 + done % 4)
			done += 1
	if not vinyls.is_empty():
		var b := _bounds(car_root)
		add_vinyl(vinyls[0], Vector3(b.get_center().x, b.size.y * 0.35, b.end.z) - car_root.position, Vector3(0, 0, 1), 0.6, 0.0, Color(1, 1, 1))
		add_vinyl(vinyls[min(5, vinyls.size() - 1)], Vector3(b.get_center().x, b.size.y * 0.75, b.end.z - 0.2) - car_root.position, Vector3(0, 0.3, 1).normalized(), 0.4, 30.0, Color(0.9, 0.1, 0.1))
	yaw = 0.0
	pitch = 0.18
	var side := OS.get_cmdline_user_args().has("--side")
	if side:
		yaw = PI * 0.5
	print("booth: demo painted %d parts, %d vinyls" % [done, decals.size()])
	_status()
