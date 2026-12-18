extends Node3D
## One FM3 menu screen (an Anark Gameface scene) from tools/fm3_anark.py --export's JSON, with its logic:
## every record's master properties, the animation tracks and the slides (MENUS.md).
## Anark's space: x right, y up, z into the screen, 1 unit = 1 pixel of the 1280 x 720 frame; the camera sits at
## z -600 looking +z, orthographic. Here z is flipped (Godot is right-handed): z_godot = -z.
## Properties: position / rotation (degrees) / scale / pivot (local = T(pos) R S T(-pivot)), opacity 0..100 (times the
## parent's), colours 0..255. A component (kind 7) plays one slide at a time: values = the record's master
## properties, then its Master Slide entry, then the current slide's entry, then that entry's tracks at the slide
## time (cubic Bezier between keys, value controls c1 / c2).
## Drivers: set_slide(component name or record index, slide name, time ms) by hand (the Godot front end) or from
## the game's stream; then evaluate().

var tex_root := ""
var logic := {}
var rec_node := {}        # record index -> Node3D (models, texts, groups, components)
var rec_mat := {}         # record index (material) -> StandardMaterial3D
var rec_img := {}         # record index (image) -> the StandardMaterial3D whose texture it is
var rec_img_uv := {}      # record index (image) -> [MeshInstance3D, surface arrays, raw uvs, rotation deg, last key]
var node_rec := {}        # Node3D -> record index
var comp_of := []         # record index -> its component's record index
var comp_slides := {}     # component record -> [slide indices], [0] = its master
var comp_state := {}      # component record -> [slide index, time ms]
var _tex_cache := {}
var _meshes := []
# The game's text size against Godot's font size: "tracks" (size 14) is 49.5 px wide in the game's environment select
# at 720p, 37 px at font size 14 here (2026-12-18).
var text_scale := 1.34
static var _fonts := {}   # atlas name -> FontFile (or null)


## The game's own face for a scene font name ('e_helvetica67-condensedmedium medium', 'dg5_quartzms'): the vector font
## of the letter(s) before the first '_' (Media/UI/Fonts/fontmap.xml), as tools/fm3_vfont.py's atlas in out/hud_fonts.
static func game_font(scene_font: String) -> Font:
	var key := scene_font.get_slice("_", 0).to_lower()
	if _fonts.has(key):
		return _fonts[key]
	var dir := ProjectSettings.globalize_path("res://").path_join("../out/hud_fonts")
	var f: FontFile = null
	if FileAccess.file_exists(dir.path_join(key + ".json")) and FileAccess.file_exists(dir.path_join(key + ".png")):
		var meta = JSON.parse_string(FileAccess.get_file_as_string(dir.path_join(key + ".json")))
		var img := Image.load_from_file(dir.path_join(key + ".png"))
		if meta is Dictionary and img != null:
			var ppe := int(round(float(meta["px_per_em"])))
			var size := Vector2i(ppe, 0)
			f = FontFile.new()
			f.fixed_size = ppe
			f.fixed_size_scale_mode = TextServer.FIXED_SIZE_SCALE_ENABLED
			f.set_texture_image(0, size, 0, img)
			f.set_cache_ascent(0, ppe, float(meta["ascent"]))
			f.set_cache_descent(0, ppe, float(meta["descent"]))
			for k in meta["glyphs"]:
				var g: Array = meta["glyphs"][k]
				var code := int(k)
				f.set_glyph_advance(0, ppe, code, Vector2(float(g[6]), 0.0))
				f.set_glyph_offset(0, size, code, Vector2(float(g[4]), -float(g[5])))
				f.set_glyph_size(0, size, code, Vector2(float(g[2]), float(g[3])))
				f.set_glyph_uv_rect(0, size, code, Rect2(float(g[0]), float(g[1]), float(g[2]), float(g[3])))
				f.set_glyph_texture_idx(0, size, code, 0)
			if not meta["glyphs"].has("32"):
				f.set_glyph_advance(0, ppe, 32, Vector2(float(meta.get("space", ppe * 0.25)), 0.0))
	_fonts[key] = f
	return f

static func load_json(path: String) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_error("cannot open " + path)
		return {}
	return JSON.parse_string(f.get_as_text())


func build(scene: Dictionary, tex_dir: String) -> void:
	tex_root = tex_dir
	name = scene.get("name", "AnarkScene")
	logic = scene.get("logic", {})
	for m in scene["meshes"]:
		_meshes.append(_mesh(m))
	var by_id := {}
	var made := []
	for nd in scene["nodes"]:
		var n := _node(nd)
		var p := int(nd["parent"])
		if p < 0:
			add_child(n)
		else:
			made[p].add_child(n)
		made.append(n)
		by_id[int(nd["id"])] = n
	# records -> nodes / materials
	var recs: Array = logic.get("records", [])
	for i in recs.size():
		var r: Dictionary = recs[i]
		var k := int(r["kind"])
		if k == 5:
			var owner = rec_node.get(int(r["parent"]))
			if owner is MeshInstance3D and owner.material_override:
				rec_mat[i] = owner.material_override
		elif k == 6 and rec_mat.has(int(r["parent"])):
			rec_img[i] = rec_mat[int(r["parent"])]   # (an image's UV transform: its material's texture)
			var mi = rec_node.get(int(recs[int(r["parent"])]["parent"]))
			if mi is MeshInstance3D and (mi as MeshInstance3D).mesh is ArrayMesh:
				var arr: Array = ((mi as MeshInstance3D).mesh as ArrayMesh).surface_get_arrays(0)
				var raw := PackedVector2Array()
				for uv in arr[Mesh.ARRAY_TEX_UV]:
					raw.append(Vector2(uv.x, 1.0 - uv.y))
				# the image's own values (rotation, position u v, scale u v at 16..20) are the defaults
				var dflt := [0.0, 0.0, 0.0, 1.0, 1.0]
				var tr: Array = (mi as MeshInstance3D).get_meta("tex_raw", [])
				if tr.size() > 20:
					dflt = [float(tr[16]), float(tr[17]), float(tr[18]), float(tr[19]), float(tr[20])]
				rec_img_uv[i] = [mi, arr, raw, dflt, ""]
		elif by_id.has(int(r["id"])) and int(r["id"]) != 0:
			rec_node[i] = by_id[int(r["id"])]
			node_rec[by_id[int(r["id"])]] = i
	comp_of.resize(recs.size())
	for i in recs.size():
		var c := -1
		var j := i
		while j >= 0:
			if int(recs[j]["kind"]) == 7 and j != i:
				c = j
				break
			j = int(recs[j]["parent"])
		comp_of[i] = c
	var slides: Array = logic.get("slides", [])
	for si in slides.size():
		var c = slides[si]["comp"]
		if c == null:
			continue
		if not comp_slides.has(int(c)):
			comp_slides[int(c)] = []
		comp_slides[int(c)].append(si)
	for c in comp_slides:
		var l: Array = comp_slides[c]
		comp_state[c] = [l[1] if l.size() > 1 else l[0], 0.0]


## Events (MENUS.md): the game (or the Godot front end) fires named events (FOCUS, SHOW, INTRO, ...); a command of
## that event runs when its index is live: listed by the current slide of some component (the slide's own list, or
## an entry's). gotoslidename sends the target component to a slide (time 0); setproperty overrides a property
## until the next slide change of the target's component. advance(ms) plays every component's slide by its flags:
## 0x1 plays (else it stays at time 0); at the end 0x10 plays through to the next slide (after onSlideExit's
## commands), else 0x8 stops, else it loops.
var overrides := {}        # record index -> {prop: value}
var events_fired := []

## owner: the component (name or record) the event is fired on; "" = the screen's contract (UIContract).
func fire_event(ev: String, owner = "") -> int:
	var cmds: Array = logic.get("commands", [])
	var recs: Array = logic.get("records", [])
	var live := _live_commands()
	var own := -1
	if owner is int:
		own = owner
	elif owner != "":
		own = _comp_index(owner)
		if own < 0:
			for i in recs.size():
				if recs[i]["name"] == owner:
					own = i
					break
	var ran := 0
	for k in cmds.size():
		var c: Dictionary = cmds[k]
		if c["event"] != ev or not live.has(k):
			continue
		var o := int(c["owner"])
		# a component's events live on its contract record (kind 8, a child of it)
		var oc := o
		if int(recs[o]["kind"]) == 8:
			oc = int(recs[o]["parent"])
		if own >= 0 and o != own and oc != own:
			continue
		if own < 0 and not (int(recs[o]["kind"]) == 8 and oc == 0):
			continue
		_run(c)
		ran += 1
	events_fired.append(ev)
	return ran


func _live_commands() -> Dictionary:
	var live := {}
	var slides: Array = logic.get("slides", [])
	for c in comp_state:
		var sl: Dictionary = slides[comp_state[c][0]]
		for a in sl.get("acts", []):
			live[int(a)] = true
		for e in sl["entries"].values():
			for a in e.get("acts", []):
				live[int(a)] = true
	return live


func _run(c: Dictionary) -> void:
	var tgt := int(c["target"])
	if c["cmd"] == "gotoslidename":
		set_slide(tgt, String(c["arg"]), 0.0)
	elif c["cmd"] == "setproperty":
		if not overrides.has(tgt):
			overrides[tgt] = {}
		overrides[tgt][String(c["arg"])] = c["value"]


func advance(ms: float) -> void:
	var slides: Array = logic.get("slides", [])
	var exits := []
	for c in comp_state.keys():
		var st: Array = comp_state[c]
		var sl: Dictionary = slides[st[0]]
		var fl := int(sl["flags"])
		if not (fl & 1):
			continue
		var end := float(sl["end"])
		var t: float = st[1] + ms
		if t >= end:
			if fl & 0x10:
				exits.append([c, t - end])
				t = end
			elif fl & 8:
				t = end
			elif end > 0.0:
				t = fmod(t, end)
		st[1] = t
	for e in exits:
		var c: int = e[0]
		var before: int = comp_state[c][0]
		_slide_exit(c)
		if comp_state[c][0] == before:
			# play through to the next slide of the component
			var l: Array = comp_slides[c]
			var k := l.find(before)
			if k >= 0 and k + 1 < l.size():
				comp_state[c] = [l[k + 1], e[1]]


func _slide_exit(comp: int) -> void:
	var cmds: Array = logic.get("commands", [])
	var live := _live_commands()
	for k in cmds.size():
		var c: Dictionary = cmds[k]
		if c["event"] == "onSlideExit" and int(c["owner"]) == comp and live.has(k):
			_run(c)


## Every component on its first slide (after the master) at time t, or a named slide.
func set_slide(comp, slide_name: String, t_ms: float) -> bool:
	var c := _comp_index(comp)
	if c < 0 or not comp_slides.has(c):
		return false
	for si in comp_slides[c]:
		if logic["slides"][si]["name"] == slide_name:
			comp_state[c] = [si, t_ms]
			return true
	return false


func set_all_time(t_ms: float) -> void:
	for c in comp_state:
		comp_state[c][1] = t_ms


func _comp_index(comp) -> int:
	if comp is int:
		return comp
	var recs: Array = logic.get("records", [])
	for i in recs.size():
		if int(recs[i]["kind"]) == 7 and recs[i]["name"] == comp:
			return i
	return -1


## The game binds data to a screen's slots (texts, images): set a text object's string or a model's image by the
## object's name (the first match, or the n-th), as the Godot front end's driver or the game's stream would.
func set_text(object_name: String, text: String, nth := 0) -> bool:
	var k := 0
	for i in rec_node:
		var n: Node3D = rec_node[i]
		if logic["records"][i]["name"] == object_name and n is Label3D:
			if k == nth:
				(n as Label3D).text = text
				var recs: Array = logic["records"]
				recs[i]["props"]["textstring"] = text
				return true
			k += 1
	return false


func set_prop(object_name: String, prop: String, value, nth := 0) -> bool:
	## A property override on the nth record of that name (as the game's setproperty).
	var k := 0
	var recs: Array = logic["records"]
	for i in recs.size():
		if recs[i]["name"] == object_name:
			if k == nth:
				if not overrides.has(i):
					overrides[i] = {}
				overrides[i][prop] = value
				return true
			k += 1
	return false


func set_image(object_name: String, png_path: String, nth := 0) -> bool:
	var k := 0
	for i in rec_node:
		var n: Node3D = rec_node[i]
		if logic["records"][i]["name"] == object_name and n is MeshInstance3D:
			if k == nth:
				var img := Image.load_from_file(png_path)
				if img == null:
					return false
				img.generate_mipmaps()
				((n as MeshInstance3D).material_override as StandardMaterial3D).albedo_texture = ImageTexture.create_from_image(img)
				return true
			k += 1
	return false


func dump_state() -> String:
	var out := []
	var recs: Array = logic.get("records", [])
	for c in comp_state:
		var st: Array = comp_state[c]
		out.append("%s=%s@%d" % [recs[c]["name"], logic["slides"][st[0]]["name"], int(st[1])])
	return ", ".join(out)


func list_visible() -> String:
	var items := []
	_collect(self, items)
	var out := []
	for it in items:
		if it is MeshInstance3D:
			var bb: AABB = _world(it) * it.get_aabb()
			var m: StandardMaterial3D = it.material_override
			out.append("%-28s x %5d..%5d y %5d..%5d z %6.1f a %.2f rgb %.2f,%.2f,%.2f %s" % [String(it.name).left(28),
				int(bb.position.x + 640), int(bb.end.x + 640), int(360 - bb.end.y), int(360 - bb.position.y), bb.position.z,
				m.albedo_color.a, m.albedo_color.r, m.albedo_color.g, m.albedo_color.b,
				m.albedo_texture.resource_path if m.albedo_texture else ""])
	return "\n".join(out)


func _world(n: Node3D) -> Transform3D:
	var t := n.transform
	var p := n.get_parent()
	while p is Node3D and p != self:
		t = p.transform * t
		p = p.get_parent()
	return t


func slide_names(comp) -> Array:
	var c := _comp_index(comp)
	var out := []
	for si in comp_slides.get(c, []):
		out.append(logic["slides"][si]["name"])
	return out


func evaluate() -> void:
	var recs: Array = logic.get("records", [])
	var slides: Array = logic.get("slides", [])
	var tracks: Array = logic.get("tracks", [])
	for i in recs.size():
		var p: Dictionary = recs[i]["props"].duplicate()
		var c: int = comp_of[i] if int(recs[i]["kind"]) != 7 or i == 0 else comp_of[i]
		if int(recs[i]["kind"]) == 7 and i != 0:
			c = comp_of[i]
		if c >= 0 and comp_state.has(c):
			var master_si: int = comp_slides[c][0]
			var st: Array = comp_state[c]
			var e = slides[master_si]["entries"].get(str(i))
			if e:
				p.merge(e["props"], true)
				# the Master Slide's own animations run on every slide (at the current slide's time)
				for ti in e.get("own", []):
					if int(ti) < tracks.size() and int(tracks[int(ti)]["obj"]) == i:
						p[tracks[int(ti)]["prop"]] = _track_value(tracks[int(ti)]["keys"], float(st[1]))
			var e2 = slides[st[0]]["entries"].get(str(i))
			# An object exists only on the slides that list it. One the Master Slide lists is on every slide, unless
			# another slide of the component lists it too: then only there (the background's HIDE_FLASHING_BUG panel,
			# Master + GROUP_EDITOR, is not drawn on COMMON: the environment select's capture, 2026-12-18).
			if e2 == null and (e == null or _slide_listed(c).has(i)):
				p["__inactive"] = true
			if e2:
				p.merge(e2["props"], true)
				for ti in e2["tracks"]:
					if int(ti) >= tracks.size():
						continue   # (command references are exported apart: 'acts')
					var tr: Dictionary = tracks[int(ti)]
					if int(tr["obj"]) != i:
						continue
					p[tr["prop"]] = _track_value(tr["keys"], float(st[1]))
		if overrides.has(i):
			p.merge(overrides[i], true)
		_apply(i, p)


var _listed := {}


func _slide_listed(c: int) -> Dictionary:
	## The records a component's slides other than its Master Slide list.
	if not _listed.has(c):
		var d := {}
		var slides: Array = logic.get("slides", [])
		for si in comp_slides[c].slice(1):
			for k in slides[si]["entries"]:
				d[int(k)] = true
		_listed[c] = d
	return _listed[c]


static func _track_value(keys: Array, t: float) -> float:
	if keys.is_empty():
		return 0.0
	if t <= float(keys[0][0]):
		return float(keys[0][1])
	for k in range(keys.size() - 1):
		var a: Array = keys[k]
		var b: Array = keys[k + 1]
		if t <= float(b[0]):
			var span := float(b[0]) - float(a[0])
			var s := 0.0 if span <= 0.0 else (t - float(a[0])) / span
			var v0 := float(a[1])
			var v1 := float(b[1])
			var c1 := float(a[2])
			var c2 := float(a[3])
			var u := 1.0 - s
			return u * u * u * v0 + 3.0 * u * u * s * c1 + 3.0 * u * s * s * c2 + s * s * s * v1
	return float(keys[-1][1])


func _f(p: Dictionary, k: String, d: float) -> float:
	return float(p[k]) if p.has(k) else d


func _apply(i: int, p: Dictionary) -> void:
	if rec_img.has(i):
		# The image's UV transform (Anark: uv * scale + position; the intro wipes slide a gradient off a clamped
		# texture, e.g. the masks' positionu 0.5 -> -1.0). Our meshes store v flipped: offset v = 1 - scale v - position v.
		# Measured on the image fields (the .fbf image's matrix against its rotation / position / scale, six masks
		# and a picture of the environment select): texcoord = S * R(rot) * (uv + position), then v -> 1 - v.
		var im: StandardMaterial3D = rec_img[i]
		im.texture_repeat = int(_f(p, "tilingmodehorz", 0)) != 0 or int(_f(p, "tilingmodevert", 0)) != 0
		if not rec_img_uv.has(i):
			return
		var e: Array = rec_img_uv[i]
		var d: Array = e[3]
		var su := _f(p, "scaleu", d[3])
		var sv := _f(p, "scalev", d[4])
		var pu := _f(p, "positionu", d[1])
		var pv := _f(p, "positionv", d[2])
		var rot := deg_to_rad(_f(p, "rotationuv", d[0]))
		var key := "%f %f %f %f %f" % [su, sv, pu, pv, rot]
		if key == e[4]:
			return
		e[4] = key
		var c := cos(rot)
		var sn := sin(rot)
		var out := PackedVector2Array()
		for uv in (e[2] as PackedVector2Array):
			var a: Vector2 = uv + Vector2(pu, pv)
			var q := Vector2(su * (c * a.x - sn * a.y), sv * (sn * a.x + c * a.y))
			out.append(Vector2(q.x, 1.0 - q.y))
		var arr: Array = e[1]
		arr[Mesh.ARRAY_TEX_UV] = out
		var mi: MeshInstance3D = e[0]
		var m := ArrayMesh.new()
		m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
		mi.mesh = m
		return
	if rec_mat.has(i):
		var m: StandardMaterial3D = rec_mat[i]
		var col := m.albedo_color
		if p.has("diffuse.r"):
			col = Color(_f(p, "diffuse.r", 255) / 255.0, _f(p, "diffuse.g", 255) / 255.0, _f(p, "diffuse.b", 255) / 255.0, col.a)
		m.set_meta("base_rgb", col)
		m.set_meta("mat_opacity", _f(p, "opacity", 100.0) / 100.0)
		return
	if not rec_node.has(i):
		return
	var n: Node3D = rec_node[i]
	# defaults: the tree file's transform (the logic stores only what differs)
	var d0: Array = n.get_meta("bsg")
	var pos := Vector3(_f(p, "position.x", d0[0][0]), _f(p, "position.y", d0[0][1]), -_f(p, "position.z", d0[0][2]))
	var rot := Vector3(_f(p, "rotation.x", d0[1][0]), _f(p, "rotation.y", d0[1][1]), _f(p, "rotation.z", d0[1][2]))
	var sc := Vector3(_f(p, "scale.x", d0[2][0]), _f(p, "scale.y", d0[2][1]), _f(p, "scale.z", d0[2][2]))
	var piv := Vector3(_f(p, "pivot.x", 0), _f(p, "pivot.y", 0), -_f(p, "pivot.z", 0))
	var b := Basis.from_euler(Vector3(deg_to_rad(-rot.x), deg_to_rad(-rot.y), deg_to_rad(rot.z)), EULER_ORDER_ZXY)
	b = b * Basis.from_scale(sc)
	n.transform = Transform3D(b, pos - b * piv)
	n.set_meta("anark_opacity", 0.0 if p.has("__inactive") else _f(p, "opacity", float(d0[3]) * 100.0) / 100.0)
	if n is Label3D:
		var l: Label3D = n
		if p.has("textstring"):
			l.text = str(p["textstring"])
		if p.has("font") and p["font"] is String:
			var gf2 := game_font(String(p["font"]))
			if gf2 != null:
				l.font = gf2
		var sz := _f(p, "size", 12.0)
		l.font_size = int(round(sz * 4.0 * text_scale))
		l.pixel_size = 0.25
		l.modulate = Color(_f(p, "textcolor.r", 0) / 255.0, _f(p, "textcolor.g", 0) / 255.0, _f(p, "textcolor.b", 0) / 255.0, 1.0)
		var ha := int(_f(p, "horzalign", 0))
		l.horizontal_alignment = [HORIZONTAL_ALIGNMENT_LEFT, HORIZONTAL_ALIGNMENT_CENTER, HORIZONTAL_ALIGNMENT_RIGHT][clampi(ha, 0, 2)]
		# vertalign 1 centres on the position (the screen title: position y 292 -> centre 68 px, the game's 71)
		var va := int(_f(p, "vertalign", 0))
		l.vertical_alignment = [VERTICAL_ALIGNMENT_TOP, VERTICAL_ALIGNMENT_CENTER, VERTICAL_ALIGNMENT_BOTTOM][clampi(va, 0, 2)]


func _node(nd: Dictionary) -> Node3D:
	var n: Node3D
	var t: String = nd.get("type", "")
	if t == "model" and int(nd["mesh"]) < _meshes.size():
		var mi := MeshInstance3D.new()
		mi.mesh = _meshes[int(nd["mesh"])]
		mi.material_override = _material(nd)
		mi.set_meta("tex_raw", nd.get("tex_raw", []))
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		n = mi
	elif t == "text":
		var l := Label3D.new()
		l.text = nd.get("text", "")
		var gf := game_font(String(nd.get("font", "")))
		if gf != null:
			l.font = gf
		l.shaded = false
		l.double_sided = true
		l.no_depth_test = true
		l.outline_size = 0
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
		l.vertical_alignment = VERTICAL_ALIGNMENT_TOP
		n = l
	else:
		n = Node3D.new()
	n.name = "%s_%d" % [String(nd.get("name", "n")).replace(".", "_").replace(":", "_").replace("/", "_"), int(nd["id"])]
	n.set_meta("anark_opacity", float(nd["opacity"]))
	# (the tree file's rotation is in radians, the logic's in degrees: the list's PREV arrow is the NEXT one turned
	# by -pi about z)
	var r0: Array = nd["rot"]
	n.set_meta("bsg", [nd["pos"], [rad_to_deg(float(r0[0])), rad_to_deg(float(r0[1])), rad_to_deg(float(r0[2]))],
			nd["scale"], float(nd["opacity"])])
	var p0 := Vector3(float(nd["pos"][0]), float(nd["pos"][1]), -float(nd["pos"][2]))
	n.transform = Transform3D(Basis.from_scale(Vector3(float(nd["scale"][0]), float(nd["scale"][1]), float(nd["scale"][2]))), p0)
	return n


func _mesh(m: Dictionary) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for v in m["verts"]:
		st.set_uv(Vector2(float(v[6]), 1.0 - float(v[7])))
		st.add_vertex(Vector3(float(v[0]), float(v[1]), -float(v[2])))
	var idx: Array = m["idx"]
	var i := 0
	while i + 2 < idx.size():
		st.add_index(int(idx[i]))
		st.add_index(int(idx[i + 2]))
		st.add_index(int(idx[i + 1]))
		i += 3
	return st.commit()


func _tex(rel: String) -> Texture2D:
	if rel == "":
		return null
	if _tex_cache.has(rel):
		return _tex_cache[rel]
	var img := Image.load_from_file(tex_root.path_join(rel))
	var t: Texture2D = null
	if img:
		img.generate_mipmaps()
		t = ImageTexture.create_from_image(img)
	_tex_cache[rel] = t
	return t


func _material(nd: Dictionary) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.no_depth_test = true
	m.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	var c := Color(1, 1, 1, 1)
	if nd.has("material"):
		var d: Array = nd["material"]["diffuse"]
		c = Color(float(d[0]), float(d[1]), float(d[2]), float(nd["material"]["opacity"]))
	m.albedo_color = c
	m.set_meta("base_rgb", c)
	m.set_meta("mat_opacity", c.a)
	var rel = nd.get("texture", null)
	if rel != null:
		m.albedo_texture = _tex(String(rel))
	return m


## Opacity down the tree, then the draw order: back to front by depth, ties in tree order (Anark draws a layer's
## objects sorted by z; equal z keeps the scene order).
func apply_opacity(n: Node = self, parent_op := 1.0) -> void:
	for c in n.get_children():
		var op := parent_op
		if c.has_meta("anark_opacity"):
			op *= float(c.get_meta("anark_opacity"))
		if c is MeshInstance3D and c.material_override:
			var m: StandardMaterial3D = c.material_override
			var col: Color = m.get_meta("base_rgb")
			col.a = float(m.get_meta("mat_opacity")) * op
			m.albedo_color = col
			c.visible = col.a > 0.001
		elif c is Label3D:
			c.modulate.a = op
			c.visible = op > 0.001
		apply_opacity(c, op)


var layer_base := 0.0   # scenes stack: each scene's items sort above the scenes below (offset per scene)

func sort_draw_order() -> void:
	# The game's menu draws (the environment select's capture, 2026-12-18): depth test GREATER with depth writes on a
	# reversed depth range (viewport z scale -1): nearer wins, and on equal depth the first drawn (the earlier in the
	# scene's list) stays; alpha test on, so a fully transparent draw (a finished wipe, a faded object) leaves nothing.
	# As a painter's order: Godot's own depth sort (nearer later), ties the earlier on top.
	# ANARK_ORDER=farther: the other reading (farther on top), kept for comparison.
	var items := []
	_collect(self, items)
	if OS.get_environment("ANARK_ORDER") == "farther":
		var keyed := []
		for k in items.size():
			var gz: float = _world(items[k]).origin.z
			keyed.append([-gz, -k, items[k], gz])
		keyed.sort_custom(func(a, b): return a[0] < b[0] - 0.001 or (absf(a[0] - b[0]) <= 0.001 and a[1] < b[1]))
		var rank := 0
		for e in keyed:
			(e[2] as GeometryInstance3D).sorting_offset = layer_base + rank * 10.0 - float(e[3])
			rank += 1
		return
	var n := items.size()
	for k in n:
		(items[k] as GeometryInstance3D).sorting_offset = layer_base + (n - k) * 0.0005


## Several screens drawn together (the background, then the screen over it, as the game draws them into one depth
## buffer): the same rule across all of them, the draw order being scene by scene, each in its list order.
static func sort_scenes(scenes: Array) -> void:
	var keyed := []
	var gi := 0
	for sc in scenes:
		var items := []
		sc._collect(sc, items)
		for it in items:
			var gz: float = sc._world(it).origin.z
			keyed.append([-gz, -gi, it, gz])
			gi += 1
	keyed.sort_custom(func(a, b): return a[0] < b[0] - 0.001 or (absf(a[0] - b[0]) <= 0.001 and a[1] < b[1]))
	var rank := 0
	for e in keyed:
		(e[2] as GeometryInstance3D).sorting_offset = rank * 10.0 - float(e[3])
		rank += 1


func _collect(n: Node, out: Array) -> void:
	for c in n.get_children():
		if (c is MeshInstance3D or c is Label3D) and c.visible:
			out.append(c)
		_collect(c, out)
