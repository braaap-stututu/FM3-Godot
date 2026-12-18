extends Node3D
## The paint and vinyl booth (2026-12-18, the user's: paint and put vinyls on the parts FM3 cannot: plastic bumpers,
## mirrors, chrome / metal, badges, glass, the interior). A car from the library (out/cars/<car>.gltf) on a turntable,
## worked with the mouse (BOOTH.md "Controls"):
##   Paint tab    left click / drag over the car  paints the part(s) under the cursor (colour + finish of the panel)
##                right click a part              back to the game's look;  Alt + click  takes the part's colour
##   Vinyls tab   left click the car              places the chosen vinyl (the ghost shows where);
##                click a placed vinyl            selects it; drag moves it over the surface; wheel resizes it,
##                Shift + wheel turns it; Delete removes it; a new colour recolours it
##   anywhere     left drag off the car / right drag orbits, middle drag pans, wheel zooms (into the cabin)
##   keys         Ctrl+Z / Ctrl+Y undo / redo, Ctrl+S save, 1-5 finish, Tab paint / vinyls, F / S / B / T / I views,
##                [ ] , . size / turn of the chosen vinyl, N / M previous / next vinyl
## Saved as user://booth/<car>.json (the race viewer reads it: world_view.gd _apply_booth / _booth_vinyls).
## Offline: --shot <png> [--demo [--side]] renders one picture; --selftest drives the mouse through every action.

const FINISHES := ["original", "gloss", "matte", "metallic", "chrome"]
const FM4 := preload("res://viewer/fm4_material.gd")
const VB := preload("res://viewer/vinyl_bake.gd")
const DECAL_DEPTH := 0.12

var car_name := ""
var car_root: Node3D
var cam: Camera3D
var yaw := 0.6
var pitch := 0.25
var dist := 5.5
var target := Vector3(0, 0.6, 0)
var colour := Color(0.85, 0.1, 0.1)
var finish := 1
var fm4_tech := ""      # an FM4 material to paint with (fm4_material.gd), "" = the finish buttons
var fm4_tint := true     # an FM4 material takes the picker's colour (off: its own)
var fm4_car := false     # the car was built from FM4's files (<car>_fm4.json): its parts start with FM4's materials
var fm4_menu: OptionButton
var baked := []          # the baked vinyl layers shown: [{"key", "image", "meshes"}] (vinyl_bake.gd)
var baking := false
var sun_light: DirectionalLight3D
var sky_mat: ProceduralSkyMaterial
var world_env: Environment
var lightings := {}       # track -> its lighting (out/booth/lighting.json, tools/booth_lighting.py)
var light_menu: OptionButton
var originals := {}      # MeshInstance3D -> its original materials (per surface)
var parts := {}          # node name -> {"color": [r, g, b], "finish": name}
var decals := []         # [{vinyl, pos, normal, size, rot, color, node}]
var vinyl_mode := false
var vinyls: Array = []   # names
var vinyl_i := 0
var vinyl_size := 0.4
var vinyl_rot := 0.0
var vinyl_dir := ""
var save_dir := "user://booth"
var sel := -1            # selected decal (index into decals)

# mouse state
var drag := ""           # "", "orbit", "pan", "paint", "decal"
var press_pos := Vector2.ZERO
var hover_mi: MeshInstance3D = null
var hover_mat: StandardMaterial3D
var ghost: Decal
var sel_box: MeshInstance3D
var stroke_changed := false

# undo
var undo_stack: Array = []
var redo_stack: Array = []

# UI
var ui: Control
var status_lbl: Label
var hover_lbl: Label
var picker: ColorPicker
var finish_btns: Array = []
var tab_paint: Button
var tab_vinyl: Button
var paint_box: Control
var vinyl_box: Control
var vinyl_list: ItemList
var vinyl_filter: LineEdit
var size_slider: HSlider
var rot_slider: HSlider
var thumbs_loaded := false
var vinyl_tex := {}      # name -> ImageTexture (full size, for decals)


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	car_name = _arg(args, "--car", "HON_CRXDelSol_95")
	var cars_dir := _arg(args, "--cars", ProjectSettings.globalize_path("res://").path_join("../out/cars").simplify_path())
	vinyl_dir = _arg(args, "--vinyls", ProjectSettings.globalize_path("res://").path_join("../out/booth/vinyls").simplify_path())
	var shot := _arg(args, "--shot", "")
	if shot == "" and not args.has("--selftest") and DisplayServer.get_name() != "headless":
		# the project's window is the live mirror's (7680 x 1440, borderless): a normal window here
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
		DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_BORDERLESS, false)
		DisplayServer.window_set_size(Vector2i(1600, 900))
		DisplayServer.window_set_position(Vector2i(80, 60))
	_world()
	_load_car(cars_dir.path_join(car_name + ".gltf"))
	_load_vinyls()
	_ui()
	_load_saved()
	undo_stack.clear()
	if args.has("--selftest"):
		await _selftest(shot)
		get_tree().quit()
		return
	if shot != "":
		if args.has("--demo"):
			_demo()
		if args.has("--view"):
			_view(_arg(args, "--view", "S"))
		if args.has("--light"):
			set_lighting(_arg(args, "--light", "Studio"))
		if args.has("--paint-part"):
			# --paint-part <node name>:<fm4 technique>[:tint] (stills of a material on a part)
			var pp_ := _arg(args, "--paint-part", "").split(":")
			for mi in _meshes(car_root):
				if String(mi.name) == pp_[0]:
					paint(mi, colour, finish, pp_[1], pp_.size() > 2 and pp_[2] == "tint")
					print("booth: painted %s with %s, tile x%.1f (uv/m %.3f)" % [pp_[0], pp_[1], FM4.weave_tile_k(mi), FM4.uv_per_metre(mi)])
		if args.has("--eye"):
			# a camera at a car-space point looking at another (e.g. the driver's eye): stills and --probe
			var e_ := _arg(args, "--eye", "0,1,0").split(",")
			var l_ := _arg(args, "--look", "0,1,-1").split(",")
			set_process(false)
			cam.global_position = car_root.to_global(Vector3(float(e_[0]), float(e_[1]), float(e_[2])))
			cam.look_at(car_root.to_global(Vector3(float(l_[0]), float(l_[1]), float(l_[2]))), Vector3.UP)
			cam.fov = 70
		if not args.has("--eye"):
			_update_cam()
		await get_tree().process_frame
		await get_tree().process_frame
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(shot)
		print("booth: wrote ", shot)
		# --probe x,y[;x,y...]: the part under those pixels (finding a part in a picture)
		for pp in _arg(args, "--probe", "").split(";", false):
			var xy := pp.split(",")
			var hit := _ray(Vector2(float(xy[0]), float(xy[1])))
			print("booth probe %s: %s" % [pp, String(_mesh_of(hit).name) if not hit.is_empty() and _mesh_of(hit) else "(nothing)"])
		get_tree().quit()


func _arg(args: PackedStringArray, key: String, d: String) -> String:
	var i := args.find(key)
	return args[i + 1] if i >= 0 and i + 1 < args.size() else d


func _world() -> void:
	var env := WorldEnvironment.new()
	var e := Environment.new()
	var sky := Sky.new()
	sky_mat = ProceduralSkyMaterial.new()
	sky.sky_material = sky_mat
	world_env = e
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
	sun_light = sun
	var lp := ProjectSettings.globalize_path("res://").path_join("../out/booth/lighting.json").simplify_path()
	if FileAccess.file_exists(lp):
		var lj = JSON.parse_string(FileAccess.get_file_as_string(lp))
		if typeof(lj) == TYPE_DICTIONARY:
			lightings = lj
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
	hover_mat = StandardMaterial3D.new()
	hover_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	hover_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	hover_mat.albedo_color = Color(1.0, 0.85, 0.2, 0.22)
	hover_mat.cull_mode = BaseMaterial3D.CULL_DISABLED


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
	if FileAccess.file_exists(path.get_basename() + "_fm4.json"):
		fm4_car = true
		print("booth: FM4 materials on %d parts" % FM4.apply_car(car_root, car_name, true, body_col))
	for mi in _meshes(car_root):
		# the wheels' motion-blur discs (blur_rim / blur_lip): the game fades them in with speed; a car standing still
		# shows its spokes (as world_view.gd _is_blur_wheel)
		if String(mi.name).begins_with("wheel_") and String(mi.name).contains("blur_"):
			mi.visible = false
			continue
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
			var bits := nm.split("_")
			for k in range(bits.size()):
				if bits[k].is_valid_int() and int(bits[k]) <= 3 and k >= 2:
					if not groups.has(int(bits[k])):
						groups[int(bits[k])] = []
					groups[int(bits[k])].append(mi)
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
		if c is MeshInstance3D and c.mesh != null and c != sel_box:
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


func _vinyl_texture(name_: String) -> Texture2D:
	if vinyl_tex.has(name_):
		return vinyl_tex[name_]
	var img := Image.load_from_file(vinyl_dir.path_join(name_ + ".png"))
	if img == null:
		return null
	img.generate_mipmaps()
	var t := ImageTexture.create_from_image(img)
	vinyl_tex[name_] = t
	return t


# ---------------------------------------------------------------- UI

func _ui() -> void:
	var cl := CanvasLayer.new()
	add_child(cl)
	ui = Control.new()
	ui.set_anchors_preset(Control.PRESET_FULL_RECT)
	ui.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cl.add_child(ui)

	var panel := PanelContainer.new()
	panel.anchor_top = 0.0
	panel.anchor_bottom = 1.0
	panel.offset_left = 8
	panel.offset_top = 8
	panel.offset_right = 318
	panel.offset_bottom = -8
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.08, 0.09, 0.11, 0.88)
	sb.set_corner_radius_all(6)
	sb.set_content_margin_all(10)
	panel.add_theme_stylebox_override("panel", sb)
	ui.add_child(panel)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 8)
	panel.add_child(col)

	var title := Label.new()
	title.text = car_name
	title.add_theme_font_size_override("font_size", 18)
	col.add_child(title)

	var tabs := HBoxContainer.new()
	col.add_child(tabs)
	var bg := ButtonGroup.new()
	tab_paint = _button(tabs, "Paint", func(): _set_mode(false), true)
	tab_paint.button_group = bg
	tab_paint.button_pressed = true
	tab_vinyl = _button(tabs, "Vinyls", func(): _set_mode(true), true)
	tab_vinyl.button_group = bg

	picker = ColorPicker.new()
	picker.color = colour
	picker.edit_alpha = false
	picker.presets_visible = false
	picker.sampler_visible = false
	picker.color_modes_visible = false
	picker.sliders_visible = true
	picker.hex_visible = true
	picker.picker_shape = ColorPicker.SHAPE_HSV_RECTANGLE
	picker.custom_minimum_size = Vector2(280, 0)
	picker.color_changed.connect(_on_colour)
	col.add_child(picker)

	# the paint tab
	var pb := VBoxContainer.new()
	paint_box = pb
	col.add_child(pb)
	var fl := Label.new()
	fl.text = "Finish"
	pb.add_child(fl)
	var fr := HBoxContainer.new()
	pb.add_child(fr)
	var fg := ButtonGroup.new()
	for i in FINISHES.size():
		var b := _button(fr, String(FINISHES[i]).capitalize(), func(): _set_finish(i), true)
		b.button_group = fg
		b.add_theme_font_size_override("font_size", 12)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		finish_btns.append(b)
	(finish_btns[finish] as Button).button_pressed = true
	var hint := Label.new()
	hint.text = "Click / drag over the car: paint the part.\nRight click a part: back to original.\nAlt + click: take its colour."
	hint.add_theme_font_size_override("font_size", 12)
	hint.modulate = Color(1, 1, 1, 0.7)
	pb.add_child(hint)
	var ml := Label.new()
	ml.text = "FM4 material (%d)" % FM4.pickable().size()
	pb.add_child(ml)
	fm4_menu = OptionButton.new()
	fm4_menu.focus_mode = Control.FOCUS_NONE
	fm4_menu.add_item("(the finish above)")
	for t in FM4.pickable():
		fm4_menu.add_item(String(t))
	fm4_menu.item_selected.connect(func(i): _set_fm4(fm4_menu.get_item_text(i) if i > 0 else ""))
	pb.add_child(fm4_menu)
	var tint := CheckBox.new()
	tint.text = "in the picker's colour"
	tint.button_pressed = fm4_tint
	tint.focus_mode = Control.FOCUS_NONE
	tint.toggled.connect(func(v): fm4_tint = v)
	pb.add_child(tint)
	var pr := HBoxContainer.new()
	pb.add_child(pr)
	_button(pr, "Whole body", _paint_body)
	_button(pr, "Reset all", _reset_all)

	# the vinyl tab
	var vb := VBoxContainer.new()
	vinyl_box = vb
	vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vb.visible = false
	col.add_child(vb)
	vinyl_filter = LineEdit.new()
	vinyl_filter.placeholder_text = "filter (e.g. a_, f_)"
	vinyl_filter.text_changed.connect(func(_t): _fill_vinyl_list())
	vb.add_child(vinyl_filter)
	vinyl_list = ItemList.new()
	vinyl_list.max_columns = 0
	vinyl_list.icon_mode = ItemList.ICON_MODE_TOP
	vinyl_list.fixed_icon_size = Vector2i(44, 44)
	vinyl_list.fixed_column_width = 52
	vinyl_list.same_column_width = true
	vinyl_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vinyl_list.custom_minimum_size = Vector2(0, 160)
	vinyl_list.item_selected.connect(func(idx): _choose_vinyl(String(vinyl_list.get_item_metadata(idx))))
	vb.add_child(vinyl_list)
	size_slider = _slider(vb, "Size (m)", 0.03, 3.0, vinyl_size, func(v): _set_size(v))
	rot_slider = _slider(vb, "Turn (deg)", -180.0, 180.0, vinyl_rot, func(v): _set_rot(v))
	var vr := HBoxContainer.new()
	vb.add_child(vr)
	_button(vr, "Delete", _delete_selected)
	_button(vr, "Deselect", func(): _select(-1))

	# common: undo / save / views
	var cr := HBoxContainer.new()
	col.add_child(cr)
	_button(cr, "Undo", undo)
	_button(cr, "Redo", redo)
	_button(cr, "Save", save)
	var lr := HBoxContainer.new()
	col.add_child(lr)
	var ll := Label.new()
	ll.text = "Light"
	lr.add_child(ll)
	light_menu = OptionButton.new()
	light_menu.focus_mode = Control.FOCUS_NONE
	light_menu.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	light_menu.add_item("Studio")
	var tracks: Array = lightings.keys()
	tracks.sort()
	for t in tracks:
		light_menu.add_item(String(t))
	light_menu.item_selected.connect(func(i): set_lighting(light_menu.get_item_text(i)))
	lr.add_child(light_menu)
	var vw := HBoxContainer.new()
	col.add_child(vw)
	for v in [["Front", "F"], ["Side", "S"], ["Rear", "B"], ["Top", "T"], ["Cabin", "I"]]:
		var view_key: String = v[1]
		var b := _button(vw, String(v[0]), func(): _view(view_key))
		b.add_theme_font_size_override("font_size", 12)

	status_lbl = Label.new()
	status_lbl.anchor_left = 0.0
	status_lbl.anchor_top = 1.0
	status_lbl.anchor_right = 1.0
	status_lbl.anchor_bottom = 1.0
	status_lbl.offset_left = 330
	status_lbl.offset_top = -30
	status_lbl.add_theme_color_override("font_outline_color", Color.BLACK)
	status_lbl.add_theme_constant_override("outline_size", 4)
	ui.add_child(status_lbl)
	hover_lbl = Label.new()
	hover_lbl.add_theme_color_override("font_outline_color", Color.BLACK)
	hover_lbl.add_theme_constant_override("outline_size", 4)
	hover_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui.add_child(hover_lbl)

	ghost = Decal.new()
	ghost.upper_fade = 0.0
	ghost.lower_fade = 0.0
	ghost.visible = false
	add_child(ghost)
	sel_box = MeshInstance3D.new()
	sel_box.mesh = BoxMesh.new()
	var sm := StandardMaterial3D.new()
	sm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	sm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	sm.albedo_color = Color(0.2, 0.8, 1.0, 0.16)
	sm.no_depth_test = true
	sel_box.material_override = sm
	sel_box.visible = false
	add_child(sel_box)
	_status()


func _button(parent: Control, text: String, cb: Callable, toggle := false) -> Button:
	var b := Button.new()
	b.text = text
	b.toggle_mode = toggle
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(cb)
	parent.add_child(b)
	return b


func _slider(parent: Control, text: String, lo: float, hi: float, v: float, cb: Callable) -> HSlider:
	var row := HBoxContainer.new()
	parent.add_child(row)
	var l := Label.new()
	l.text = text
	l.custom_minimum_size = Vector2(80, 0)
	row.add_child(l)
	var s := HSlider.new()
	s.min_value = lo
	s.max_value = hi
	s.step = 0.01
	s.value = v
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	s.focus_mode = Control.FOCUS_NONE
	s.value_changed.connect(cb)
	row.add_child(s)
	return s


func _fill_vinyl_list() -> void:
	if not thumbs_loaded:
		thumbs_loaded = true
	vinyl_list.clear()
	var f := vinyl_filter.text.strip_edges().to_lower()
	for n in vinyls:
		if f != "" and not String(n).to_lower().begins_with(f) and not String(n).to_lower().contains(f):
			continue
		var idx := vinyl_list.add_item(n, _thumb(n))
		vinyl_list.set_item_metadata(idx, n)
		if n == vinyls[vinyl_i]:
			vinyl_list.select(idx)


var _thumbs := {}
func _thumb(n: String) -> Texture2D:
	if _thumbs.has(n):
		return _thumbs[n]
	var img := Image.load_from_file(vinyl_dir.path_join(n + ".png"))
	if img == null:
		return null
	img.resize(44, 44, Image.INTERPOLATE_BILINEAR)
	var t := ImageTexture.create_from_image(img)
	_thumbs[n] = t
	return t


func _set_mode(v: bool) -> void:
	vinyl_mode = v
	paint_box.visible = not v
	vinyl_box.visible = v
	if v and vinyl_list.item_count == 0:
		_fill_vinyl_list()
	if not v:
		_select(-1)
		ghost.visible = false
		bake_vinyls()   # (the vinyls as they will race: baked into the parts' textures)
	else:
		_show_baked(false)
	_status()


func _set_finish(i: int) -> void:
	finish = i
	fm4_tech = ""
	if fm4_menu:
		fm4_menu.select(0)
	_status()


func _set_fm4(t: String) -> void:
	fm4_tech = t
	_status()


func _on_colour(c: Color) -> void:
	colour = c
	if vinyl_mode and sel >= 0:
		_snapshot()
		decals[sel]["color"] = [c.r, c.g, c.b, 1.0]
		(decals[sel]["node"] as Decal).modulate = c
	ghost.modulate = Color(c.r, c.g, c.b, 0.55)


func _choose_vinyl(n: String) -> void:
	vinyl_i = maxi(vinyls.find(n), 0)
	ghost.texture_albedo = _vinyl_texture(n)
	if sel >= 0:
		_snapshot()
		var d: Dictionary = decals[sel]
		d["vinyl"] = n
		(d["node"] as Decal).texture_albedo = ghost.texture_albedo
	_status()


func _set_size(v: float) -> void:
	vinyl_size = v
	if sel >= 0 and absf(float(decals[sel]["size"]) - v) > 1e-4:
		_snapshot(true)
		decals[sel]["size"] = v
		_place_decal(sel)
	_status()


func _set_rot(v: float) -> void:
	vinyl_rot = v
	if sel >= 0 and absf(float(decals[sel]["rot"]) - v) > 1e-4:
		_snapshot(true)
		decals[sel]["rot"] = v
		_place_decal(sel)
	_status()


func _status() -> void:
	if status_lbl == null:
		return
	var vn: String = vinyls[vinyl_i] if not vinyls.is_empty() else "(no vinyls: run tools/fm3_vinyl.py)"
	var s := "%s   %s   %d parts painted, %d vinyls" % ["VINYLS" if vinyl_mode else "PAINT", ("FM4 " + fm4_tech + (" (tinted)" if fm4_tint else "")) if fm4_tech != "" else "finish " + FINISHES[finish], parts.size(), decals.size()]
	if vinyl_mode:
		s += "   vinyl %s %.2f m %d deg%s" % [vn, vinyl_size, int(vinyl_rot), "   (selected #%d: drag it, wheel size, Shift+wheel turn, Del)" % sel if sel >= 0 else ""]
	s += "     undo %d   Ctrl+S save" % undo_stack.size()
	status_lbl.text = s


## The booth lit as a track of the game (its sun's direction and colour, the sky's light from above and below, the
## fog's colour at the horizon: tools/booth_lighting.py from the exported tracks), or "Studio" (the booth's own).
func set_lighting(track: String) -> void:
	var L: Dictionary = lightings.get(track, {})
	if L.is_empty():
		sun_light.rotation_degrees = Vector3(-50, 30, 0)
		sun_light.light_color = Color(1, 1, 1)
		sun_light.light_energy = 1.0
		var d := ProceduralSkyMaterial.new()
		sky_mat.sky_top_color = d.sky_top_color
		sky_mat.sky_horizon_color = d.sky_horizon_color
		sky_mat.ground_bottom_color = d.ground_bottom_color
		sky_mat.ground_horizon_color = d.ground_horizon_color
		world_env.ambient_light_energy = 1.0
		return
	var f: Array = L["sun_forward"]
	var fwd := Vector3(float(f[0]), float(f[1]), float(f[2])).normalized()
	sun_light.global_basis = Basis.looking_at(fwd, Vector3.UP if absf(fwd.y) < 0.98 else Vector3.FORWARD)
	var sc: Array = L.get("sun", [1, 1, 1]) if L.get("sun") != null else [1, 1, 1]
	var mx := maxf(float(sc[0]), maxf(float(sc[1]), float(sc[2])))
	sun_light.light_color = Color(float(sc[0]) / mx, float(sc[1]) / mx, float(sc[2]) / mx)
	sun_light.light_energy = mx * 0.8
	var lin := func(a, d_: Color) -> Color:
		if a == null:
			return d_
		return Color(maxf(float(a[0]), 0.0), maxf(float(a[1]), 0.0), maxf(float(a[2]), 0.0)).linear_to_srgb()
	var fog: Color = lin.call(L.get("fog"), Color(0.65, 0.7, 0.8))
	sky_mat.sky_top_color = lin.call(L.get("sky_top"), Color(0.38, 0.45, 0.55))
	sky_mat.sky_horizon_color = fog
	sky_mat.ground_horizon_color = fog.darkened(0.3)
	var sh: Color = lin.call(L.get("shadow"), Color(0.3, 0.3, 0.3))
	sky_mat.ground_bottom_color = sh.darkened(0.5)
	world_env.ambient_light_energy = 1.0


func _view(k: String) -> void:
	var b := _bounds(car_root)
	target = Vector3(b.get_center().x, b.size.y * 0.45, b.get_center().z)
	dist = maxf(b.size.length() * 1.1, 3.0)
	match k:
		"F":
			yaw = PI
			pitch = 0.15
		"S":
			yaw = PI * 0.5
			pitch = 0.1
		"B":
			yaw = 0.0
			pitch = 0.15
		"T":
			yaw = 0.6
			pitch = 1.35
		"I":
			target = b.get_center() + Vector3(-b.size.x * 0.18, b.size.y * 0.15, 0.0)
			dist = 0.2


func _update_cam() -> void:
	var off := Vector3(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw)) * dist
	cam.global_position = target + off
	cam.look_at(target, Vector3.UP)


func _process(_d: float) -> void:
	_update_cam()


# ---------------------------------------------------------------- mouse and keys

func _unhandled_input(ev: InputEvent) -> void:
	if ev is InputEventMouseButton:
		_mouse_button(ev as InputEventMouseButton)
	elif ev is InputEventMouseMotion:
		_mouse_motion(ev as InputEventMouseMotion)
	elif ev is InputEventKey and ev.pressed and not ev.echo:
		_key(ev as InputEventKey)


func _mouse_button(mb: InputEventMouseButton) -> void:
	var hit := _ray(mb.position)
	match mb.button_index:
		MOUSE_BUTTON_LEFT:
			if mb.pressed:
				press_pos = mb.position
				if hit.is_empty():
					drag = "orbit"
				elif mb.alt_pressed:
					_eyedrop(hit)
				elif vinyl_mode:
					var di := _decal_at(hit["position"])
					if di >= 0:
						_select(di)
						_snapshot()
						drag = "decal"
					elif not vinyls.is_empty():
						_snapshot()
						add_vinyl(vinyls[vinyl_i], car_root.to_local(hit["position"]), _local_normal(hit), vinyl_size, vinyl_rot, colour)
						_select(decals.size() - 1)
						drag = "decal"
				else:
					_snapshot()
					stroke_changed = false
					drag = "paint"
					_paint_hit(hit)
			else:
				if drag == "paint" and not stroke_changed and not undo_stack.is_empty():
					undo_stack.pop_back()   # a stroke that changed nothing leaves no undo step
				drag = ""
		MOUSE_BUTTON_RIGHT:
			if mb.pressed:
				press_pos = mb.position
				drag = "orbit_r"
			else:
				# a right click (no drag) on a part puts it back
				if drag == "orbit_r" and mb.position.distance_to(press_pos) < 5.0 and not hit.is_empty() and not vinyl_mode:
					var mi := _mesh_of(hit)
					if mi and parts.has(String(mi.name)):
						_snapshot()
						reset(mi)
				drag = ""
		MOUSE_BUTTON_MIDDLE:
			drag = "pan" if mb.pressed else ""
		MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN:
			if not mb.pressed:
				return
			var up := mb.button_index == MOUSE_BUTTON_WHEEL_UP
			if vinyl_mode and sel >= 0 and not hit.is_empty() and _decal_at(hit["position"]) == sel:
				if mb.shift_pressed:
					rot_slider.value = wrapf(float(decals[sel]["rot"]) + (15.0 if up else -15.0), -180.0, 180.0)
				else:
					size_slider.value = clampf(float(decals[sel]["size"]) * (1.1 if up else 1.0 / 1.1), 0.03, 3.0)
			else:
				dist = clampf(dist * (0.9 if up else 1.1), 0.15, 40.0)
	_status()


func _mouse_motion(mm: InputEventMouseMotion) -> void:
	match drag:
		"orbit", "orbit_r":
			yaw -= mm.relative.x * 0.008
			pitch = clampf(pitch + mm.relative.y * 0.008, -1.4, 1.45)
		"pan":
			var s := dist * 0.0015
			target += (-cam.global_transform.basis.x * mm.relative.x + cam.global_transform.basis.y * mm.relative.y) * s
		"paint":
			var hit := _ray(mm.position)
			if not hit.is_empty():
				_paint_hit(hit)
		"decal":
			var hit := _ray(mm.position)
			if not hit.is_empty() and sel >= 0:
				var lp := car_root.to_local(hit["position"])
				var n := _local_normal(hit)
				decals[sel]["pos"] = [lp.x, lp.y, lp.z]
				decals[sel]["normal"] = [n.x, n.y, n.z]
				_place_decal(sel)
	_hover(mm.position)


## What the cursor is over: the part's highlight and name; in vinyl mode the ghost of the chosen vinyl.
func _hover(p: Vector2) -> void:
	var hit := _ray(p)
	var mi: MeshInstance3D = null if hit.is_empty() else _mesh_of(hit)
	if mi != hover_mi:
		if hover_mi and is_instance_valid(hover_mi):
			hover_mi.material_overlay = hover_mi.get_meta("vinyl_overlay") if hover_mi.has_meta("vinyl_overlay") else null
		hover_mi = mi
		if hover_mi and not vinyl_mode and drag != "orbit":
			hover_mi.material_overlay = hover_mat
	if hover_lbl:
		hover_lbl.visible = mi != null and drag == ""
		if mi:
			hover_lbl.text = _part_label(String(mi.name))
			hover_lbl.position = p + Vector2(16, 12)
	ghost.visible = false
	if vinyl_mode and not hit.is_empty() and drag == "" and not vinyls.is_empty() and _decal_at(hit["position"]) < 0:
		if ghost.texture_albedo == null:
			ghost.texture_albedo = _vinyl_texture(vinyls[vinyl_i])
		ghost.modulate = Color(colour.r, colour.g, colour.b, 0.55)
		ghost.size = Vector3(vinyl_size, DECAL_DEPTH, vinyl_size)
		ghost.global_transform = Transform3D(_decal_basis(hit["normal"], vinyl_rot), hit["position"])
		ghost.visible = true


## A part's name for people: carbin_<car>_<material>_<n> -> "material (n)"; the cockpit's and wheels' prefixes kept.
func _part_label(n: String) -> String:
	var s := n
	for pre in ["carbin_", "cockpit_", "wheel_", "brake_"]:
		if s.begins_with(pre):
			s = s.substr(pre.length())
			var c := car_name.to_lower() + "_"
			if s.to_lower().begins_with(c):
				s = s.substr(c.length())
			s = (pre.trim_suffix("_") + ": " if pre != "carbin_" else "") + s
			break
	if parts.has(n):
		s += "   [%s]" % parts[n]["finish"]
	return s


func _key(k: InputEventKey) -> void:
	if k.ctrl_pressed:
		match k.keycode:
			KEY_Z:
				if k.shift_pressed:
					redo()
				else:
					undo()
			KEY_Y:
				redo()
			KEY_S:
				save()
		_status()
		return
	match k.keycode:
		KEY_1, KEY_2, KEY_3, KEY_4, KEY_5:
			(finish_btns[k.keycode - KEY_1] as Button).button_pressed = true
			finish = k.keycode - KEY_1
		KEY_TAB, KEY_V:
			(tab_paint if vinyl_mode else tab_vinyl).button_pressed = true
			_set_mode(not vinyl_mode)
		KEY_BRACKETLEFT:
			size_slider.value = maxf(vinyl_size / 1.18, 0.03)
		KEY_BRACKETRIGHT:
			size_slider.value = minf(vinyl_size * 1.18, 3.0)
		KEY_COMMA:
			rot_slider.value = wrapf(vinyl_rot - 15.0, -180.0, 180.0)
		KEY_PERIOD:
			rot_slider.value = wrapf(vinyl_rot + 15.0, -180.0, 180.0)
		KEY_N:
			_choose_vinyl(vinyls[(vinyl_i - 1 + vinyls.size()) % vinyls.size()]) if not vinyls.is_empty() else null
		KEY_M:
			_choose_vinyl(vinyls[(vinyl_i + 1) % vinyls.size()]) if not vinyls.is_empty() else null
		KEY_DELETE, KEY_BACKSPACE:
			_delete_selected()
		KEY_ESCAPE:
			_select(-1)
		KEY_F, KEY_S, KEY_B, KEY_T, KEY_I:
			_view(OS.get_keycode_string(k.keycode))
	_status()


func _ray(screen: Vector2) -> Dictionary:
	var from := cam.project_ray_origin(screen)
	var to := from + cam.project_ray_normal(screen) * 100.0
	var q := PhysicsRayQueryParameters3D.create(from, to)
	return get_world_3d().direct_space_state.intersect_ray(q)


func _mesh_of(hit: Dictionary) -> MeshInstance3D:
	var body: Node = hit.get("collider")
	return body.get_parent() as MeshInstance3D if body else null


func _local_normal(hit: Dictionary) -> Vector3:
	return (car_root.global_transform.basis.inverse() * (hit["normal"] as Vector3)).normalized()


func _paint_hit(hit: Dictionary) -> void:
	var mi := _mesh_of(hit)
	if mi == null:
		return
	var cur = parts.get(String(mi.name))
	if cur != null and String(cur["finish"]) == _finish_key() and Color(cur["color"][0], cur["color"][1], cur["color"][2]).is_equal_approx(colour):
		return
	paint(mi, colour, finish, fm4_tech, fm4_tint)
	stroke_changed = true
	_status()


func _eyedrop(hit: Dictionary) -> void:
	var mi := _mesh_of(hit)
	if mi == null:
		return
	var c := colour
	if parts.has(String(mi.name)):
		var a: Array = parts[String(mi.name)]["color"]
		c = Color(a[0], a[1], a[2])
	else:
		var m: Material = mi.get_active_material(0)
		if m is BaseMaterial3D:
			c = (m as BaseMaterial3D).albedo_color
	c.a = 1.0
	picker.color = c
	colour = c


func _paint_body() -> void:
	_snapshot()
	for mi in _meshes(car_root):
		var o: Array = originals.get(mi, [])
		for m in o:
			if m is BaseMaterial3D and String((m as BaseMaterial3D).resource_name) == "paint":
				paint(mi, colour, finish, fm4_tech, fm4_tint)
				break
	_status()


func _reset_all() -> void:
	_snapshot()
	for mi in _meshes(car_root):
		if parts.has(String(mi.name)):
			reset(mi)
	_status()


# ---------------------------------------------------------------- decals

func _decal_basis(normal: Vector3, rot: float) -> Basis:
	# Decal projects along its -Y: point Y away from the surface
	var n := normal.normalized()
	var ref := Vector3.UP if absf(n.dot(Vector3.UP)) < 0.95 else Vector3.FORWARD
	var x := ref.cross(n).normalized()
	var z := x.cross(n).normalized()
	return Basis(x, n, z) * Basis(Vector3.UP, deg_to_rad(rot))


func _place_decal(i: int) -> void:
	var d: Dictionary = decals[i]
	var p: Array = d["pos"]
	var n: Array = d["normal"]
	var node: Decal = d["node"]
	node.size = Vector3(float(d["size"]), DECAL_DEPTH, float(d["size"]))
	node.transform = Transform3D(_decal_basis(Vector3(n[0], n[1], n[2]), float(d["rot"])), Vector3(p[0], p[1], p[2]))
	if i == sel:
		_sel_box_update()


## The placed vinyl whose box holds this world point (the smallest such).
func _decal_at(world: Vector3) -> int:
	var best := -1
	var best_size := INF
	for i in decals.size():
		var node: Decal = decals[i]["node"]
		var lp: Vector3 = node.global_transform.affine_inverse() * world
		var h := float(decals[i]["size"]) * 0.5
		if absf(lp.x) <= h and absf(lp.z) <= h and absf(lp.y) <= DECAL_DEPTH * 0.5 + 0.02 and float(decals[i]["size"]) < best_size:
			best = i
			best_size = float(decals[i]["size"])
	return best


func _select(i: int) -> void:
	sel = i
	if i >= 0:
		var d: Dictionary = decals[i]
		vinyl_size = float(d["size"])
		vinyl_rot = float(d["rot"])
		size_slider.set_value_no_signal(vinyl_size)
		rot_slider.set_value_no_signal(vinyl_rot)
		vinyl_i = maxi(vinyls.find(String(d["vinyl"])), 0)
		var c: Array = d["color"]
		picker.color = Color(c[0], c[1], c[2])
		colour = picker.color
	_sel_box_update()
	_status()


func _sel_box_update() -> void:
	if sel < 0 or sel >= decals.size():
		sel_box.visible = false
		return
	var node: Decal = decals[sel]["node"]
	sel_box.global_transform = node.global_transform.scaled_local(Vector3(node.size.x, 0.01, node.size.z) * 1.04)
	sel_box.visible = true


func _delete_selected() -> void:
	var i := sel if sel >= 0 else decals.size() - 1
	if i < 0 or i >= decals.size():
		return
	_snapshot()
	(decals[i]["node"] as Node).queue_free()
	decals.remove_at(i)
	_select(-1)


# ---------------------------------------------------------------- undo

var _merge_key := 0
## The state before a change. merge: slider drags make one step (a snapshot at most every 0.6 s).
func _snapshot(merge := false) -> void:
	var now := Time.get_ticks_msec()
	if merge and now - _merge_key < 600:
		_merge_key = now
		return
	_merge_key = now if merge else 0
	undo_stack.append(_state())
	if undo_stack.size() > 200:
		undo_stack.pop_front()
	redo_stack.clear()


func _state() -> Dictionary:
	var ds := []
	for d in decals:
		var e: Dictionary = d.duplicate(true)
		e.erase("node")
		ds.append(e)
	return {"parts": parts.duplicate(true), "vinyls": ds}


func _restore(s: Dictionary) -> void:
	for mi in _meshes(car_root):
		if parts.has(String(mi.name)):
			reset(mi)
	for d in decals:
		(d["node"] as Node).queue_free()
	decals.clear()
	_apply_state(s)
	_select(-1)


func undo() -> void:
	if undo_stack.is_empty():
		return
	redo_stack.append(_state())
	_restore(undo_stack.pop_back())


func redo() -> void:
	if redo_stack.is_empty():
		return
	undo_stack.append(_state())
	_restore(redo_stack.pop_back())


# ---------------------------------------------------------------- paint, vinyls, files

## Paint a part: its every surface takes the colour with the finish's look (the original's textures kept as the
## colour's detail for "original"; the others are flat car paint, like a wrap).
func _finish_key() -> String:
	return ("fm4:" + fm4_tech + (":tint" if fm4_tint else "")) if fm4_tech != "" else String(FINISHES[finish])


func paint(mi: MeshInstance3D, c: Color, f: int, tech := "", tint := true) -> void:
	if tech != "":
		# an FM4 material: its own look (texture, grain, gloss), in the picker's colour when tinted
		var o = originals.get(mi, [null])[0]
		var base: Texture2D = (o as BaseMaterial3D).albedo_texture if o is BaseMaterial3D else FM4.base_of(mi)
		# (FM4's woven materials keep their weave's size on any part; carbon as the game draws it: FM4.GAME_LOOK)
		var fm := FM4.make(tech, base, o is BaseMaterial3D and (o as BaseMaterial3D).transparency != BaseMaterial3D.TRANSPARENCY_DISABLED,
			Color(-1, -1, -1), true, FM4.weave_tile_k(mi) if tech.contains("carbon") else 1.0)
		if fm:
			if tint:
				fm.set_shader_parameter("use_tint", true)
				fm.set_shader_parameter("tint", Vector3(c.r, c.g, c.b))
			mi.material_override = fm
			parts[String(mi.name)] = {"color": [c.r, c.g, c.b], "finish": "fm4:" + tech + (":tint" if tint else "")}
			return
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
	var tex := _vinyl_texture(name_)
	if tex == null:
		return
	var d := Decal.new()
	d.texture_albedo = tex
	d.modulate = c
	d.upper_fade = 0.0
	d.lower_fade = 0.0
	car_root.add_child(d)
	var n := normal.normalized()
	decals.append({"vinyl": name_, "pos": [pos.x, pos.y, pos.z], "normal": [n.x, n.y, n.z], "size": size_, "rot": rot,
		"color": [c.r, c.g, c.b, c.a], "node": d})
	_place_decal(decals.size() - 1)


## The texture group a part's vinyls bake into: the texture atlas its own material reads (parts on one atlas share its
## UV space), or "" (its own).
func _group_of(mi: MeshInstance3D) -> String:
	var o = originals.get(mi, [null])[0]
	var t: Texture2D = null
	if o is BaseMaterial3D:
		t = (o as BaseMaterial3D).albedo_texture
	elif o is ShaderMaterial:
		var v = (o as ShaderMaterial).get_shader_parameter("base_tex")
		if v is Texture2D and bool((o as ShaderMaterial).get_shader_parameter("use_base")):
			t = v
	return "tex:%d" % t.get_instance_id() if t else ""


## Bakes the vinyls into the parts' textures and shows them that way (the decals hidden). Returns the layers.
func bake_vinyls() -> Array:
	while baking:
		await get_tree().process_frame
	baking = true
	var vs: Array = _state()["vinyls"]
	_show_baked(false)
	baked.clear()
	if not vs.is_empty():
		for d in decals:
			(d["node"] as Decal).visible = false
		var groups := VB.targets(car_root, _meshes(car_root), vs, _group_of)
		baked = await VB.bake(self, car_root, groups, vs, vinyl_dir, 2048)
		for d in decals:
			(d["node"] as Decal).visible = true
	_show_baked(true)
	baking = false
	return baked


## The baked layers on their parts (material_overlay) and the decals off, or the other way round (editing vinyls).
func _show_baked(on: bool) -> void:
	var by_name := {}
	for mi in _meshes(car_root):
		by_name[String(mi.name)] = mi
		(mi as MeshInstance3D).material_overlay = null
		(mi as MeshInstance3D).remove_meta("vinyl_overlay")
	for d in decals:
		(d["node"] as Decal).visible = not (on and not baked.is_empty())
	if not on:
		return
	for L in baked:
		var m := VB.layer_material(L["image"])
		for n in L["meshes"]:
			if by_name.has(n):
				(by_name[n] as MeshInstance3D).material_overlay = m
				(by_name[n] as MeshInstance3D).set_meta("vinyl_overlay", m)


func save() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(save_dir))
	var s := _state()
	var layers := await bake_vinyls()
	if vinyl_mode:
		_show_baked(false)
	# the baked layers beside the file (the race viewer lays them over the parts: world_view.gd _apply_booth)
	var lj := []
	for i in layers.size():
		var png := "%s_vinyl_%d.png" % [car_name, i]
		(layers[i]["image"] as Image).save_png(ProjectSettings.globalize_path(save_dir.path_join(png)))
		lj.append({"png": png, "meshes": layers[i]["meshes"]})
	var f := FileAccess.open(save_dir.path_join(car_name + ".json"), FileAccess.WRITE)
	f.store_string(JSON.stringify({"car": car_name, "version": 2, "parts": s["parts"], "vinyls": s["vinyls"], "vinyl_layers": lj}, " "))
	f.close()
	print("booth: saved ", ProjectSettings.globalize_path(save_dir.path_join(car_name + ".json")))
	if status_lbl:
		status_lbl.text = "saved " + ProjectSettings.globalize_path(save_dir.path_join(car_name + ".json"))


func _apply_state(j: Dictionary) -> void:
	var by_name := {}
	for mi in _meshes(car_root):
		by_name[String(mi.name)] = mi
	for nm in j.get("parts", {}):
		if by_name.has(nm):
			var e: Dictionary = j["parts"][nm]
			var c: Array = e["color"]
			var fk := String(e["finish"])
			if fk.begins_with("fm4:"):
				var bits := fk.split(":")
				paint(by_name[nm], Color(c[0], c[1], c[2]), 0, bits[1], bits.size() > 2 and bits[2] == "tint")
			else:
				paint(by_name[nm], Color(c[0], c[1], c[2]), maxi(FINISHES.find(fk), 0))
	for v in j.get("vinyls", []):
		var p_: Array = v["pos"]
		var n_: Array = v["normal"]
		var c_: Array = v["color"]
		add_vinyl(v["vinyl"], Vector3(p_[0], p_[1], p_[2]), Vector3(n_[0], n_[1], n_[2]), float(v["size"]), float(v["rot"]),
			Color(c_[0], c_[1], c_[2], c_[3]))


func _load_saved() -> void:
	var p := save_dir.path_join(car_name + ".json")
	if not FileAccess.file_exists(p):
		return
	var j = JSON.parse_string(FileAccess.get_file_as_string(p))
	if typeof(j) == TYPE_DICTIONARY:
		_apply_state(j)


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
	if OS.get_cmdline_user_args().has("--side"):
		yaw = PI * 0.5
	print("booth: demo painted %d parts, %d vinyls" % [done, decals.size()])
	_status()


# ---------------------------------------------------------------- self test (real input events)

func _ev_button(p: Vector2, btn: MouseButton, down: bool, shift := false) -> void:
	var e := InputEventMouseButton.new()
	e.position = p
	e.global_position = p
	e.button_index = btn
	e.pressed = down
	e.shift_pressed = shift
	get_viewport().push_input(e)


func _ev_move(p: Vector2, rel: Vector2) -> void:
	var e := InputEventMouseMotion.new()
	e.position = p
	e.global_position = p
	e.relative = rel
	get_viewport().push_input(e)


func _frames(n := 2) -> void:
	for i in n:
		await get_tree().process_frame


func _selftest(shot: String) -> void:
	var keep := OS.get_cmdline_user_args().has("--keep")   # (tests of the race view: the result stays in user://booth)
	if not keep:
		save_dir = "user://booth_selftest"
	_view("S")
	_update_cam()
	await _frames(4)
	var vp := get_viewport().get_visible_rect().size
	# a point on the car (its centre's projection, nudged until the ray hits) and one on the sky
	var b := _bounds(car_root)
	var on_car := cam.unproject_position(b.get_center())
	var sky := Vector2(vp.x - 40, 40)
	var ok := {}
	ok["ray hits the car"] = not _ray(on_car).is_empty()
	ok["sky misses"] = _ray(sky).is_empty()
	# 1 paint by click
	picker.color = Color(0.1, 0.4, 0.95)
	colour = picker.color
	_ev_move(on_car, Vector2.ZERO)
	_ev_button(on_car, MOUSE_BUTTON_LEFT, true)
	_ev_button(on_car, MOUSE_BUTTON_LEFT, false)
	await _frames()
	var part_name := String(_mesh_of(_ray(on_car)).name) if not _ray(on_car).is_empty() else ""
	ok["click paints the part"] = parts.has(part_name)
	# 2 orbit by left drag on the sky (no paint)
	var y0 := yaw
	var n_parts := parts.size()
	_ev_button(sky, MOUSE_BUTTON_LEFT, true)
	for i in 10:
		_ev_move(sky + Vector2(-8 * (i + 1), 0), Vector2(-8, 0))
	_ev_button(sky + Vector2(-80, 0), MOUSE_BUTTON_LEFT, false)
	await _frames()
	ok["sky drag orbits"] = absf(yaw - y0) > 0.3 and parts.size() == n_parts
	yaw = y0
	_update_cam()
	await _frames()
	# 3 undo the paint, redo it
	undo()
	ok["undo unpaints"] = not parts.has(part_name)
	redo()
	ok["redo paints"] = parts.has(part_name)
	# 4 right click resets the part
	_ev_button(on_car, MOUSE_BUTTON_RIGHT, true)
	_ev_button(on_car, MOUSE_BUTTON_RIGHT, false)
	await _frames()
	ok["right click resets"] = not parts.has(part_name)
	# 5 vinyl: place, drag, resize by wheel, turn by shift+wheel, delete
	tab_vinyl.button_pressed = true
	_set_mode(true)
	await _frames()
	ok["vinyl list filled"] = vinyl_list.item_count == vinyls.size()
	_choose_vinyl(vinyls[0] if not vinyls.is_empty() else "")
	_ev_move(on_car, Vector2.ZERO)
	await _frames()
	ok["ghost shows"] = ghost.visible
	_ev_button(on_car, MOUSE_BUTTON_LEFT, true)
	_ev_button(on_car, MOUSE_BUTTON_LEFT, false)
	await _frames()
	ok["click places a vinyl"] = decals.size() == 1 and sel == 0
	var p0: Array = decals[0]["pos"].duplicate() if decals.size() > 0 else [0, 0, 0]
	var to := on_car + Vector2(60, -20)
	_ev_button(on_car, MOUSE_BUTTON_LEFT, true)
	for i in 6:
		_ev_move(on_car.lerp(to, (i + 1) / 6.0), (to - on_car) / 6.0)
	_ev_button(to, MOUSE_BUTTON_LEFT, false)
	await _frames()
	var p1: Array = decals[0]["pos"] if decals.size() > 0 else [0, 0, 0]
	ok["drag moves the vinyl"] = decals.size() == 1 and Vector3(p0[0], p0[1], p0[2]).distance_to(Vector3(p1[0], p1[1], p1[2])) > 0.05
	var s0 := float(decals[0]["size"]) if decals.size() > 0 else 0.0
	_ev_button(to, MOUSE_BUTTON_WHEEL_UP, true)
	await _frames()
	ok["wheel resizes it"] = decals.size() > 0 and float(decals[0]["size"]) > s0 * 1.05
	var r0 := float(decals[0]["rot"]) if decals.size() > 0 else 0.0
	_ev_button(to, MOUSE_BUTTON_WHEEL_UP, true, true)
	await _frames()
	ok["shift+wheel turns it"] = decals.size() > 0 and absf(float(decals[0]["rot"]) - r0 - 15.0) < 0.01
	var d0 := dist
	_ev_button(sky, MOUSE_BUTTON_WHEEL_UP, true)
	await _frames()
	ok["wheel off the car zooms"] = dist < d0
	# a second vinyl on the other half, then save, delete, undo
	_select(-1)
	var on2 := cam.unproject_position(b.get_center() + Vector3(0, 0, b.size.z * 0.3))
	_ev_button(on2, MOUSE_BUTTON_LEFT, true)
	_ev_button(on2, MOUSE_BUTTON_LEFT, false)
	await _frames()
	ok["second vinyl"] = decals.size() == 2
	var key := InputEventKey.new()
	key.keycode = KEY_DELETE
	key.pressed = true
	get_viewport().push_input(key)
	await _frames()
	ok["Delete removes it"] = decals.size() == 1
	undo()
	ok["undo brings it back"] = decals.size() == 2
	await save()
	var saved = JSON.parse_string(FileAccess.get_file_as_string(save_dir.path_join(car_name + ".json")))
	ok["saved file"] = typeof(saved) == TYPE_DICTIONARY and saved["vinyls"].size() == 2
	ok["vinyls baked into layers"] = typeof(saved) == TYPE_DICTIONARY and saved.get("vinyl_layers", []).size() >= 1
	var baked_px := 0
	for L in baked:
		baked_px += int((L["image"] as Image).get_used_rect().get_area())
	ok["baked layer has pixels"] = baked_px > 100
	var ov := 0
	for mi in _meshes(car_root):
		if mi.has_meta("vinyl_overlay"):
			ov += 1
	print("booth selftest: %d baked layers, %d parts carry them, used area %d texels" % [baked.size(), ov, baked_px])
	for L in saved.get("vinyl_layers", []) if typeof(saved) == TYPE_DICTIONARY and not keep else []:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(save_dir.path_join(String(L["png"]))))
	# FM4 material by click (carbon fibre, in its own colour)
	tab_paint.button_pressed = true
	_set_mode(false)
	_set_fm4("carbon_fiber")
	fm4_tint = false
	_ev_button(on_car, MOUSE_BUTTON_LEFT, true)
	_ev_button(on_car, MOUSE_BUTTON_LEFT, false)
	await _frames()
	var pm := _mesh_of(_ray(on_car))
	ok["FM4 carbon fibre by click"] = pm != null and pm.material_override is ShaderMaterial and String((pm.material_override as ShaderMaterial).get_meta("fm4", "")) == "carbon_fiber" and String(parts.get(String(pm.name), {}).get("finish", "")) == "fm4:carbon_fiber"
	ok["FM4 materials listed"] = fm4_menu.item_count > 100
	if not keep:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(save_dir.path_join(car_name + ".json")))
		DirAccess.remove_absolute(ProjectSettings.globalize_path(save_dir))
	var fails := 0
	for k in ok:
		print("booth selftest: %-26s %s" % [k, "ok" if ok[k] else "FAIL"])
		if not ok[k]:
			fails += 1
	print("booth selftest: %d of %d ok (part %s)" % [ok.size() - fails, ok.size(), part_name])
	# decal vs baked: an asymmetric vinyl on the side, big, both ways (orientation and place must match)
	if shot != "":
		_view("S")
		_update_cam()
		await _frames(2)
		var asym: String = "f_05" if vinyls.has("f_05") else String(vinyls[min(3, vinyls.size() - 1)])
		var hit2 := _ray(cam.unproject_position(b.get_center() + Vector3(0, 0.05, -b.size.z * 0.12)))
		if not hit2.is_empty():
			_snapshot()
			add_vinyl(asym, car_root.to_local(hit2["position"]), _local_normal(hit2), 0.7, 20.0, Color(0.05, 0.05, 0.05))
		tab_vinyl.button_pressed = true
		_set_mode(true)
		_ev_move(Vector2(5, 5), Vector2.ZERO)
		await _frames(3)
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(shot.get_basename() + "_decal.png")
		tab_paint.button_pressed = true
		_set_mode(false)
		await _frames(1)
		while baking:
			await get_tree().process_frame
		await _frames(3)
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(shot.get_basename() + "_baked.png")
		print("booth: wrote %s_decal.png / _baked.png (%d baked layers)" % [shot.get_basename(), baked.size()])
	if keep:
		await save()
	if shot != "":
		_ev_move(on_car + Vector2(-120, 30), Vector2.ZERO)
		await _frames(3)
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(shot)
		print("booth: wrote ", shot)
