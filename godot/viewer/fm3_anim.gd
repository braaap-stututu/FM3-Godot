extends RefCounted
# The track's surfaces the game moves in its vertex shader (2026-12-13): flags, swinging flags with their poles, Ferris
# wheels. tools/fm3_anim.py writes <scene>_anim.json / _anim.bin (the meshes in object space, every instance with its phase)
# and, beside the scenes, anim/<shader>.gdshaderinc: the game's own vertex and pixel shader as Godot functions. Here: a
# MultiMesh a mesh and layout mask, the near and far levels chosen in the vertex shader by each instance's distance.
# FM3_ANIM=0: none (the tracks built since 2026-12-13 then have no flags at all).

const TEMPLATE := """shader_type spatial;
render_mode %CULL%, unshaded, ambient_light_disabled, specular_disabled, shadows_disabled;
#include "res://viewer/fm3_fog.gdshaderinc"
uniform sampler2D t0_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform sampler2D t1_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform sampler2D t2_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform vec4 v3; uniform vec4 v4; uniform vec4 v5; uniform vec4 v6; uniform vec4 v7;
uniform vec4 k0; uniform vec4 k1; uniform vec4 k2; uniform vec4 k3;
uniform vec3 light_ambient = vec3(0.5);
uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);
uniform vec3 ambient = vec3(0.14);
uniform vec3 sun = vec3(1.5);
uniform float out_max = 1.0;
varying vec4 q0; varying vec4 q1; varying vec4 q2; varying vec4 q3; varying vec4 q4; varying vec4 q5;
varying flat float lm_;
%CODE%
void vertex() {
	// (a level of detail out of its range: every vertex in one point)
	float d = distance(CAMERA_POSITION_WORLD, MODEL_MATRIX[3].xyz);
	lm_ = INSTANCE_CUSTOM.w;
	if (d < INSTANCE_CUSTOM.y || d >= INSTANCE_CUSTOM.z) {
		VERTEX = vec3(0.0);
	} else {
		vec4 w0 = vec4(MODEL_MATRIX[0].x, MODEL_MATRIX[1].x, MODEL_MATRIX[2].x, MODEL_MATRIX[3].x);
		vec4 w1 = vec4(MODEL_MATRIX[0].y, MODEL_MATRIX[1].y, MODEL_MATRIX[2].y, MODEL_MATRIX[3].y);
		vec4 w2 = vec4(MODEL_MATRIX[0].z, MODEL_MATRIX[1].z, MODEL_MATRIX[2].z, MODEL_MATRIX[3].z);
		vec3 p;
		vec4 a0; vec4 a1; vec4 a2; vec4 a3; vec4 a4; vec4 a5;
		fm3_anim_vs(VERTEX, NORMAL, UV, UV2, UV2, CUSTOM0.xyz, CUSTOM1.xyz, INSTANCE_CUSTOM.x, TIME, w0, w1, w2, CAMERA_POSITION_WORLD,
			p, a0, a1, a2, a3, a4, a5);
		q0 = a0; q1 = a1; q2 = a2; q3 = a3; q4 = a4; q5 = a5;
		VERTEX = p;
	}
}

void fragment() {
	vec4 c = fm3_anim_ps(q0, q1, q2, q3, q4, q5, light_ambient, sun_dir, ambient, sun, lm_, TIME);
%CUT%	vec3 g = clamp(fm3_fog(c.rgb, VERTEX), 0.0, out_max);
	ALBEDO = mix(g / 12.92, pow((g + 0.055) / 1.055, vec3(2.4)), step(0.04045, g));
}
"""

# The photographers' flashes in the stands (add_anim_camera_flash_1, Autopark and LeMans; its code read 2026-12-13): a quad turned to
# the camera, added: flash.r x graph(step).g x sat(sin) x P[1].z x P[0].rgb x (1 - distance / 200), a step every half turn of
# (phase + time) x P[1].x, the graph P[1].y steps long.
const FLASH := """shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;
uniform sampler2D t0_tex : filter_nearest, repeat_enable, hint_default_black;
uniform sampler2D t1_tex : filter_linear_mipmap, repeat_disable, hint_default_black;
uniform vec4 k0; uniform vec4 k1;
varying flat float f_;
void vertex() {
	float a = (INSTANCE_CUSTOM.x + TIME) * k1.x;
	float g = textureLod(t0_tex, vec2((mod(floor(a / PI), k1.y) + 0.5) / k1.y, 0.1), 0.0).g;
	vec3 o = MODEL_MATRIX[3].xyz;
	f_ = g * max(sin(mod(a, TAU)), 0.0) * k1.z * clamp(1.0 - 0.005 * distance(CAMERA_POSITION_WORLD, o), 0.0, 1.0);
	vec2 s = VERTEX.xy * length(MODEL_MATRIX[0].xyz) * step(0.0005, f_);
	VERTEX = (inverse(MODEL_MATRIX) * vec4(o + INV_VIEW_MATRIX[0].xyz * s.x + INV_VIEW_MATRIX[1].xyz * s.y, 1.0)).xyz;
}
void fragment() {
	vec3 g = min(texture(t1_tex, UV).r * f_ * k0.rgb, vec3(4.0));
	ALBEDO = mix(g / 12.92, pow((g + 0.055) / 1.055, vec3(2.4)), step(0.04045, g));
}
"""

# The water (2026-12-13): the sea, lakes, rivers and Fujimi's foam by the game's own shaders (tools/fm3_anim.py water_code), with their
# cube (its six faces as one 3 x 2 picture), normal maps, foam, lightmap and the game's fog. FM3_WATER=0: none.
const WATER_T := """shader_type spatial;
render_mode cull_disabled, unshaded, ambient_light_disabled, specular_disabled, shadows_disabled%MODE%;
global uniform vec3 fm3_fog_color;
global uniform vec4 fm3_fog_k;
uniform sampler2D t0_tex : filter_linear_mipmap, repeat_disable, hint_default_white;
uniform sampler2D t1_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform sampler2D t2_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform sampler2D t3_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform sampler2D t4_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform sampler2D t7_tex : filter_linear_mipmap, repeat_disable, hint_default_white;
uniform vec4 v3; uniform vec4 v4; uniform vec4 v5; uniform vec4 v6; uniform vec4 v7; uniform vec4 v8; uniform vec4 v9;
uniform vec4 k0; uniform vec4 k1; uniform vec4 k2; uniform vec4 k3; uniform vec4 k4; uniform vec4 k5; uniform vec4 k6; uniform vec4 k7; uniform vec4 k8; uniform vec4 k9;
uniform vec4 lm_rect = vec4(0.0, 0.0, 1.0, 1.0);
uniform vec4 road_gloss = vec4(0.0, 0.0, 0.0, 1.0);
uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);
uniform vec3 ambient = vec3(0.14);
uniform vec3 sun = vec3(1.5);
uniform float out_max = 1.0;
varying vec4 q0; varying vec4 q1; varying vec4 q2; varying vec4 q3; varying vec4 q4; varying vec4 q5; varying vec4 q6; varying vec4 q7; varying vec4 q8;
// (the console's cube instruction: tc, sc, 2 x the major axis, the face)
vec4 fm3_cubeop(vec3 d) {
	vec3 a = abs(d);
	if (a.z >= a.x && a.z >= a.y) {
		return vec4(-d.y, d.z < 0.0 ? -d.x : d.x, 2.0 * d.z, d.z < 0.0 ? 5.0 : 4.0);
	}
	if (a.y >= a.x) {
		return vec4(d.y < 0.0 ? -d.z : d.z, d.x, 2.0 * d.y, d.y < 0.0 ? 3.0 : 2.0);
	}
	return vec4(-d.y, d.x < 0.0 ? d.z : -d.z, 2.0 * d.x, d.x < 0.0 ? 1.0 : 0.0);
}
vec3 fm3_cube(vec3 r) {
	vec3 d = normalize(r) * vec3(1.0, 1.0, -1.0);
	vec3 a = abs(d);
	float f, m;
	vec2 s;
	if (a.x >= a.y && a.x >= a.z) {
		f = d.x > 0.0 ? 0.0 : 1.0;
		m = a.x;
		s = vec2(d.x > 0.0 ? -d.z : d.z, -d.y);
	} else if (a.y >= a.z) {
		f = d.y > 0.0 ? 2.0 : 3.0;
		m = a.y;
		s = vec2(d.x, d.y > 0.0 ? d.z : -d.z);
	} else {
		f = d.z > 0.0 ? 4.0 : 5.0;
		m = a.z;
		s = vec2(d.z > 0.0 ? d.x : -d.x, -d.y);
	}
	float n = float(textureSize(t0_tex, 0).y) * 0.5;
	float l = clamp(log2(max(max(length(dFdx(d)), length(dFdy(d))), 1e-6) * n * 0.5 / m), 0.0, 5.0);
	float h = 0.5 * exp2(ceil(l)) / n;
	vec2 uv = clamp(s / m * 0.5 + 0.5, h, 1.0 - h);
	return textureLod(t0_tex, (vec2(mod(f, 3.0), floor(f / 3.0)) + uv) / vec2(3.0, 2.0), l).rgb;
}

vec4 fm3_cubeat(vec3 c) { // (back to the direction, whose screen derivatives have no seams at the faces' edges)
	vec2 s = (c.xy - 1.0) * 2.0 - 1.0;
	int f = int(c.z + 0.5);
	vec3 d = f == 0 ? vec3(1.0, -s.y, -s.x) : f == 1 ? vec3(-1.0, -s.y, s.x) : f == 2 ? vec3(s.x, 1.0, s.y) : f == 3 ? vec3(s.x, -1.0, -s.y)
		: f == 4 ? vec3(s.x, -s.y, 1.0) : vec3(-s.x, -s.y, -1.0);
	return vec4(fm3_cube(d), 1.0);
}
%CODE%
void vertex() {
	vec4 w0 = vec4(MODEL_MATRIX[0].x, MODEL_MATRIX[1].x, MODEL_MATRIX[2].x, MODEL_MATRIX[3].x);
	vec4 w1 = vec4(MODEL_MATRIX[0].y, MODEL_MATRIX[1].y, MODEL_MATRIX[2].y, MODEL_MATRIX[3].y);
	vec4 w2 = vec4(MODEL_MATRIX[0].z, MODEL_MATRIX[1].z, MODEL_MATRIX[2].z, MODEL_MATRIX[3].z);
	vec3 p;
	vec4 a0; vec4 a1; vec4 a2; vec4 a3; vec4 a4; vec4 a5; vec4 a6; vec4 a7; vec4 a8;
	fm3_water_vs(VERTEX, NORMAL, UV, UV2, COLOR, CUSTOM0.xyz, CUSTOM1.xyz, TIME, w0, w1, w2, CAMERA_POSITION_WORLD, vec3(fm3_fog_k.xy, fm3_fog_k.z * fm3_fog_k.w),
		p, a0, a1, a2, a3, a4, a5, a6, a7, a8);
	q0 = a0; q1 = a1; q2 = a2; q3 = a3; q4 = a4; q5 = a5; q6 = a6; q7 = a7; q8 = a8;
	VERTEX = p;
}

void fragment() {
	vec4 c = fm3_water_ps(q0, q1, q2, q3, q4, q5, q6, q7, q8, sun_dir, ambient, sun, road_gloss, lm_rect, %FOG%, TIME);
	vec3 g = clamp(c.rgb, 0.0, out_max);
	ALBEDO = mix(g / 12.92, pow((g + 0.055) / 1.055, vec3(2.4)), step(0.04045, g));
%ALPHA%}
"""

var _view
var nodes: Array = []  # [MultiMeshInstance3D, layout mask]
var _shaders := {}
var _textures := {}
var mats: Array = []


func _init(view) -> void:
	_view = view


func build(gltf_path: String, parent: Node) -> int:
	var f := gltf_path.get_basename() + "_anim.json"
	if not FileAccess.file_exists(f):
		return 0
	var items = JSON.parse_string(FileAccess.get_file_as_string(f))
	var bin := FileAccess.get_file_as_bytes(gltf_path.get_basename() + "_anim.bin")
	if not items is Array or bin.is_empty():
		return 0
	var n_inst := 0
	for it in items:
		if it.has("water") and _view._ev("FM3_WATER") == "0":
			continue
		var sh := _shader(String(it["shader"]), bool(it["two_sided"]), gltf_path)
		if sh == null:
			continue
		var mesh := _mesh(it, bin)
		var m := ShaderMaterial.new()
		m.shader = sh
		for i in (5 if it.has("water") else 3):
			var t = it["tex"][i] if i < (it["tex"] as Array).size() else null
			if t != null:
				m.set_shader_parameter("t%d_tex" % i, _texture(String(t), gltf_path))
		for i in (it["vs"] as Array).size():
			m.set_shader_parameter("v%d" % (3 + i), _v4(it["vs"][i]))
		if it.get("lm") != null:
			m.set_shader_parameter("t7_tex", _texture(String(it["lm"]), gltf_path))
			m.set_shader_parameter("lm_rect", _v4(it["lm_rect"]))
		for i in mini((it["ps"] as Array).size(), 10 if it.has("water") else 4):
			m.set_shader_parameter("k%d" % i, _v4(it["ps"][i]))
		_view._apply_track_light(m, gltf_path)
		var tl = _view._track_light_cache.get(gltf_path)
		var am = tl.get("LightAmbient", tl.get("ShadowColor")) if tl is Dictionary else null
		if am is Array:
			m.set_shader_parameter("light_ambient", Vector3(am[0], am[1], am[2]))
		m.set_shader_parameter("sun_dir", _view._sun_to)
		mats.append(m)
		mesh.surface_set_material(0, m)
		var by := {}
		for r in it["inst"]:
			by.get_or_add(int(r[0]), []).append(r)
		for mask in by:
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_custom_data = true
			mm.mesh = mesh
			mm.instance_count = (by[mask] as Array).size()
			for i in mm.instance_count:
				var r: Array = by[mask][i]
				mm.set_instance_transform(i, Transform3D(Basis(Vector3(r[5], r[6], r[7]), Vector3(r[8], r[9], r[10]), Vector3(r[11], r[12], r[13])),
					Vector3(r[14], r[15], r[16])))
				mm.set_instance_custom_data(i, Color(float(r[1]), minf(float(r[2]), 60000.0), minf(float(r[3]), 60000.0), float(r[4])))
			var mi := MultiMeshInstance3D.new()
			mi.name = "anim_%s_%d" % [String(it["shader"]), nodes.size()]
			mi.multimesh = mm
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mi.extra_cull_margin = 4.0
			parent.add_child(mi)
			nodes.append([mi, mask])
			n_inst += mm.instance_count
	return n_inst


func layout(n: int) -> void:
	for e in nodes:
		if is_instance_valid(e[0]):
			(e[0] as Node3D).visible = n < 0 or (int(e[1]) >> n) & 1 == 1


static func _v4(a: Array) -> Vector4:
	return Vector4(a[0], a[1], a[2], a[3])


func _shader(name: String, two: bool, gltf_path: String) -> Shader:
	if _shaders.has(name):
		return _shaders[name]
	_shaders[name] = null
	if name.begins_with("add_anim_camera_flash"):
		_shaders[name] = Shader.new()
		_shaders[name].code = FLASH
		return _shaders[name]
	var f := gltf_path.get_base_dir().path_join("anim/%s.gdshaderinc" % name)
	if FileAccess.file_exists(f):
		var s := Shader.new()
		if name.begins_with("ocean_") or name.begins_with("lake_") or name.begins_with("river_") or name.begins_with("add_anim_foam"):
			var add := name.begins_with("add_")
			s.code = WATER_T.replace("%MODE%", ", blend_add, depth_draw_never" if add else "").replace("%FOG%", "vec3(0.0)" if add else "fm3_fog_color") \
				.replace("%ALPHA%", "\tALPHA = clamp(c.a, 0.0, 1.0);\n" if name.contains("opac") and not add else "").replace("%CODE%", FileAccess.get_file_as_string(f))
			_shaders[name] = s
			return s
		s.code = TEMPLATE.replace("%CULL%", "cull_disabled" if two else "cull_back").replace("%CODE%", FileAccess.get_file_as_string(f)) \
			.replace("%CUT%", "\tALPHA = c.a;\n\tALPHA_SCISSOR_THRESHOLD = 0.5;\n" if name.contains("opac") else "")
		_shaders[name] = s
	else:
		print("world_view: no %s: its surfaces are left out" % f.get_file())
	return _shaders[name]


func _texture(png: String, gltf_path: String) -> Texture2D:
	if not _textures.has(png):
		var img := Image.load_from_file((gltf_path.get_basename() + "_tex").path_join(png))
		if img != null:
			img.generate_mipmaps()
			if img.get_width() % 4 == 0 and img.get_height() % 4 == 0:
				img.compress_from_channels(Image.COMPRESS_S3TC, Image.USED_CHANNELS_RGBA if img.detect_alpha() != Image.ALPHA_NONE else Image.USED_CHANNELS_RGB)
		_textures[png] = ImageTexture.create_from_image(img) if img != null else null
	return _textures[png]


static func _mesh(it: Dictionary, bin: PackedByteArray) -> ArrayMesh:
	var nv := int(it["nv"])
	var at := int(it["at"])
	var out := []
	for w in [3, 3, 2, 2, 3, 3] + ([4] if it.has("water") else []):
		out.append(bin.slice(at, at + nv * w * 4).to_float32_array())
		at += nv * w * 4
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = _vec3(out[0])
	a[Mesh.ARRAY_NORMAL] = _vec3(out[1])
	a[Mesh.ARRAY_TEX_UV] = _vec2(out[2])
	a[Mesh.ARRAY_TEX_UV2] = _vec2(out[3])
	a[Mesh.ARRAY_CUSTOM0] = out[4]
	if out.size() > 6:
		a[Mesh.ARRAY_COLOR] = out[6].to_byte_array().to_color_array()
	a[Mesh.ARRAY_CUSTOM1] = out[5]
	a[Mesh.ARRAY_INDEX] = bin.slice(at, at + int(it["ni"]) * 4).to_int32_array()
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a, [], {}, (Mesh.ARRAY_CUSTOM_RGB_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT)
		| (Mesh.ARRAY_CUSTOM_RGB_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT))
	return m


static func _vec3(f: PackedFloat32Array) -> PackedVector3Array:
	return f.to_byte_array().to_vector3_array()


static func _vec2(f: PackedFloat32Array) -> PackedVector2Array:
	return f.to_byte_array().to_vector2_array()
