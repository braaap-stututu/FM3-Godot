extends RefCounted
## FM4's car materials in Godot (2026-12-18). tools/fm4_materials.py reads FM4's car effects (one technique per
## material name: shaders_v16.fxobj's 196 and the 145 one-material files) into out/fm4mat/fm4_materials.json + the
## shared textures (carbon weave, leather / plastic grain, stitches, suede's clouds); fm4_car.gdshader draws them.
## Used by the booth (any part can take any FM4 material) and the race viewer (a car built from FM4's own files,
## <car>_fm4.json beside its glTF, draws its parts with FM4's materials). Load with preload(); everything is static.

const SHADER := preload("res://viewer/fm4_car.gdshader")
# drawn as before by their own paths (the paint, glass, lamps, gauges, tyres: the viewer's shaders and lamp code)
# (2026-12-18, live: grilles drew FM4's grille texture as a white lattice without its alpha mask; the exterior model's own
# cabin (interior, seats, wheel) is dimmed by the library as the game shows it through the windows)
const KEEP := ["body", "body_2", "window", "glass", "mirror", "detail_glass", "head_light", "tail_light", "reverse_light",
	"lights_", "gauge", "digital_gauge", "tire", "blur_", "defrost", "emblem", "badge", "reflector", "textured_reflector",
	"interior", "seat", "steering_wheel", "dash", "console"]

# (2026-12-18, live) a car's own parts drawn as the game draws the EVO port: FM3's techniques where FM4's colour reads
# differently. carbon_fiber: FM3's cockpit / exterior carbon is CarbonFiberDiffuseColor 0.2 (/ 0.3), a gamma-space
# constant (shaders_v11), 0.033 linear; FM4's DiffuseColor 0.2 taken as linear drew the diffuser, splitter and skirts
# light grey (the game's near black). FM4's weave (its normal map on the parts' own weave-scale UVs) and clear coat kept;
# FM4's dark weave colour (Shared carbonFiber.xds, as sRGB) over it.
const GAME_LOOK := {"carbon_fiber": {"albedo": [0.0331, 0.0331, 0.0331], "detail": "carbonFiber.png", "detail_gain": 10.2, "roughness": 0.3}}

static var _table := {}
static var _tex := {}
static var _dir := ""


static func table() -> Dictionary:
	if _table.is_empty():
		_dir = ProjectSettings.globalize_path("res://").path_join("../out/fm4mat").simplify_path()
		var p := _dir.path_join("fm4_materials.json")
		if FileAccess.file_exists(p):
			var j = JSON.parse_string(FileAccess.get_file_as_string(p))
			if typeof(j) == TYPE_DICTIONARY:
				_table = j
	return _table


## The materials a person would pick in the booth: FM4's own families, sorted (engine / debug ones left out).
static func pickable() -> Array:
	var out := []
	for k in table():
		var s := String(k)
		if s.begins_with("engine_") or s.contains("debug") or s.begins_with("shaders") or s.contains("lights_") or s == "body":
			continue
		out.append(s)
	out.sort()
	return out


static func _texture(name_: String) -> Texture2D:
	if name_ == "":
		return null
	if _tex.has(name_):
		return _tex[name_]
	var img := Image.load_from_file(_dir.path_join("tex").path_join(name_))
	var t: Texture2D = null
	if img != null:
		img.generate_mipmaps()
		t = ImageTexture.create_from_image(img)
	_tex[name_] = t
	return t


## The material name a library node draws with (carbin_<car>_<material>_<n>, cockpit_<car>_cockpit_<material>[-<part>]_<n>,
## wheel_<car>_<k>_<material>_<n>, brake_<car>_<k>_rotor_<material>_<n>) and its FM4 technique ("" when FM4 has none).
static func technique_of(node_name: String, car: String) -> String:
	var t := table()
	var n := node_name
	var kind := ""
	for pre in ["carbin_", "cockpit_", "wheel_", "brake_"]:
		if n.begins_with(pre):
			kind = pre.trim_suffix("_")
			n = n.substr(pre.length())
			break
	if n.to_lower().begins_with(car.to_lower() + "_"):
		n = n.substr(car.length() + 1)
	n = n.trim_prefix("cockpit_")
	var re := RegEx.create_from_string("^(?:\\d_)?(?:rotor_)?(.*?)(?:-[A-Za-z_]+)?_\\d+$")
	var m := re.search(n)
	if m:
		n = m.get_string(1)
	n = n.trim_suffix("_lod0")
	var cands := []
	match kind:
		"cockpit":
			cands = ["cockpit_" + n, n]
		"wheel":
			cands = ["rim_" + n, n]
		"brake":
			cands = ["brake_" + n, n]
		_:
			cands = [n]
	for c in cands:
		if t.has(c):
			return c
	return ""


## FM4 paints these in the body colour (their technique reads the car's nodamage and carries PaintColor / PaintScale):
## the library builds them as paint (fm4_car.py), the viewer's paint path draws them.
static func is_paint(tech: String) -> bool:
	var e: Dictionary = table().get(tech, {})
	return not e.is_empty() and bool(e["godot"].get("paint", false))


static func is_kept(tech: String) -> bool:
	for k in KEEP:
		if tech == k or tech.begins_with(k) or tech.trim_prefix("cockpit_").begins_with(k):
			return true
	return false


## A ShaderMaterial for an FM4 technique; base: the car's own texture the part sits on (its glTF material's albedo).
static func make(tech: String, base: Texture2D = null, cutout := false, paint := Color(-1, -1, -1), game := false, tile_k := 1.0) -> ShaderMaterial:
	var e: Dictionary = table().get(tech, {})
	if e.is_empty():
		return null
	var g: Dictionary = e["godot"]
	if game and GAME_LOOK.has(tech):
		g = g.duplicate()
		g.merge(GAME_LOOK[tech], true)
	var m := ShaderMaterial.new()
	m.shader = SHADER
	var a: Array = g["albedo"]
	m.set_shader_parameter("albedo", Vector3(a[0], a[1], a[2]))
	var use_base := String(g.get("base", "")) != "" and base != null
	m.set_shader_parameter("use_base", use_base)
	if use_base:
		m.set_shader_parameter("base_tex", base)
	var dt := _texture(String(g.get("detail", "")))
	m.set_shader_parameter("use_detail", dt != null)
	if dt:
		m.set_shader_parameter("detail_tex", dt)
		m.set_shader_parameter("detail_gain", float(g.get("detail_gain", 1.0)))
	var nt := _texture(String(g.get("normal", "")))
	m.set_shader_parameter("use_normal", nt != null)
	if nt:
		m.set_shader_parameter("normal_tex", nt)
		m.set_shader_parameter("normal_scale", float(g.get("normal_scale", 1.0)))
	m.set_shader_parameter("tile", float(g.get("tile", 1.0)) * tile_k)
	m.set_shader_parameter("cutout", cutout and use_base)
	# (2026-12-18, live: the parts on the car's nodamage drew its white where FM4 shows the paint: the rear window's frame)
	if use_base and paint.r >= 0.0 and String(g.get("base", "")) == "nodamage":
		m.set_shader_parameter("paint_mix", true)
		m.set_shader_parameter("paint_col", Vector3(paint.r, paint.g, paint.b))
		m.set_shader_parameter("cutout", false)
	m.set_shader_parameter("metallic_v", float(g["metallic"]))
	m.set_shader_parameter("roughness_v", float(g["roughness"]))
	m.set_shader_parameter("specular_v", float(g["specular"]))
	m.set_shader_parameter("coat", float(g["coat"]))
	m.set_meta("fm4", tech)
	return m


## A mesh's texture units per metre (the median over up to 400 triangles of its first surface). FM4's carbon parts carry
## weave-scale UVs (~200 a metre on the 599 GTO's diffuser, splitter, skirts); a body panel's are the paint atlas's
## (~0.3): a weave material painted there tiles by weave_tile_k() to keep the weave's size.
static func uv_per_metre(mi: MeshInstance3D) -> float:
	if mi.mesh == null or mi.mesh.get_surface_count() == 0:
		return 0.0
	var a := mi.mesh.surface_get_arrays(0)
	var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
	var u = a[Mesh.ARRAY_TEX_UV]
	var ix = a[Mesh.ARRAY_INDEX]
	if u == null or (u as PackedVector2Array).is_empty():
		return 0.0
	var uv := u as PackedVector2Array
	var r := []
	var n: int = (ix as PackedInt32Array).size() / 3 if ix != null else v.size() / 3
	var step := maxi(1, n / 400)
	for t in range(0, n, step):
		var i0: int = ix[3 * t] if ix != null else 3 * t
		var i1: int = ix[3 * t + 1] if ix != null else 3 * t + 1
		var e3 := v[i0].distance_to(v[i1])
		if e3 > 1e-4:
			r.append(uv[i0].distance_to(uv[i1]) / e3)
	if r.is_empty():
		return 0.0
	r.sort()
	return float(r[r.size() / 2])


const WEAVE_UV_PER_M := 200.0
static func weave_tile_k(mi: MeshInstance3D) -> float:
	var k := uv_per_metre(mi)
	return clampf(WEAVE_UV_PER_M / k, 1.0, 4000.0) if k > 1e-3 else 1.0


## The albedo texture a mesh's current material shows (the car's own atlas), for make()'s base.
static func base_of(mi: MeshInstance3D) -> Texture2D:
	# the mesh's own glTF material first (the viewers replace it with shaders whose texture parameters differ)
	if mi.mesh != null and mi.mesh.get_surface_count() > 0:
		var own := mi.mesh.surface_get_material(0)
		if own is BaseMaterial3D and (own as BaseMaterial3D).albedo_texture != null:
			return (own as BaseMaterial3D).albedo_texture
	var cur := mi.get_active_material(0)
	if cur is BaseMaterial3D:
		return (cur as BaseMaterial3D).albedo_texture
	if cur is ShaderMaterial:
		for p in ["base_tex", "albedo_tex", "texture_albedo"]:
			var v = (cur as ShaderMaterial).get_shader_parameter(p)
			if v is Texture2D:
				return v
	return null


## Whether a mesh's current material cuts its texture out by alpha (rim spokes, grilles, badges).
static func cut_of(mi: MeshInstance3D) -> bool:
	var cur: Material = mi.mesh.surface_get_material(0) if mi.mesh != null and mi.mesh.get_surface_count() > 0 else null
	if not (cur is BaseMaterial3D):
		cur = mi.get_active_material(0)
	return cur is BaseMaterial3D and (cur as BaseMaterial3D).transparency != BaseMaterial3D.TRANSPARENCY_DISABLED


## Every part of a car built from FM4's files takes its FM4 technique (the KEEP and paint ones stay). cockpit: the
## cockpit model's parts too (the booth; the race view keeps its own cockpit shaders, which hold the in-car light: the
## sun reaches the cockpit only through them, FM4's materials there came out light grey, 2026-12-18). Returns the count.
static func apply_car(root: Node, car: String, cockpit := true, paint := Color(-1, -1, -1)) -> int:
	var n := 0
	var stack: Array = [root]
	while not stack.is_empty():
		var nd: Node = stack.pop_back()
		for c in nd.get_children():
			stack.append(c)
		if not (nd is MeshInstance3D) or (nd as MeshInstance3D).mesh == null:
			continue
		var mi := nd as MeshInstance3D
		if not cockpit and String(mi.name).begins_with("cockpit_"):
			continue
		var tech := technique_of(String(mi.name), car)
		if tech.begins_with("grille"):
			tech = "black"  # (FM4's grille: a shared alpha grille over black; the vents read dark in the game)
		if tech == "" or is_kept(tech) or is_paint(tech):
			continue
		var m := make(tech, base_of(mi), cut_of(mi), paint, true)
		if m == null:
			continue
		for s in mi.mesh.get_surface_count():
			mi.set_surface_override_material(s, m)
		mi.set_meta("fm4", tech)
		n += 1
	return n
