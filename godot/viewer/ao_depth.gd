extends SceneTree
# ao_depth.gd (2026-12-16): the GPU half of the sky-occlusion bake for imported tracks (tools/import_ao.py, AO-BAKE.md).
# Loads a glTF and renders orthographic depth maps of the whole scene from the directions of a job file, one file per tile:
#   Godot_v4.7.2-stable_win64.exe --path frame-ir/godot -s res://viewer/ao_depth.gd -- --job <job.json>
# job.json (written by import_ao.py): {"gltf": <abs>, "out_dir": <abs>, "max_pending": n, "res": m per texel,
#   "tiles": [{"name", "basis": [x0,x1,x2, y0,y1,y2, z0,z1,z2], "origin": [..], "w", "h", "far"}]}
# Each tile: an orthographic camera (axes x, y, z = towards the sky; it looks along -z) over w x h texels of res m. Every
# pixel holds the distance along -z from the camera to the nearest surface, as 24-bit fixed point t = dist / far in three
# bytes (R hi, G, B lo) of an RGBA16F target (use_hdr_2d: linear, no sRGB step; k/255 are exact in half floats);
# alpha 0 = nothing there. The tile is written raw (w*h*4 halves) to <out_dir>/<name>.raw (via .part, then renamed),
# and the script waits while max_pending .raw files are not yet consumed by import_ao.py.
# Occluders: every surface but blended materials (glTF alphaMode BLEND) and the sky dome (skydome_* / ownskydome_*
# nodes); alphaMode MASK surfaces are cut by their base colour texture's alpha (alphaCutoff). Both faces drawn.

const DEPTH_SHADER := """
render_mode unshaded, cull_disabled, shadows_disabled, fog_disabled;
uniform float far_ = 1000.0;
#ifdef CUT
uniform sampler2D tex : filter_linear_mipmap, repeat_enable, hint_default_white;
uniform float cut = 0.5;
uniform float base_a = 1.0;
#endif
void fragment() {
#ifdef CUT
	if (texture(tex, UV).a * base_a < cut) {
		discard;
	}
#endif
	float v = clamp(-VERTEX.z / far_, 0.0, 1.0) * 16777215.0;
	float b0 = floor(v / 65536.0);
	float r = v - b0 * 65536.0;
	float b1 = floor(r / 256.0);
	float b2 = clamp(floor(r - b1 * 256.0 + 0.5), 0.0, 255.0);
	ALBEDO = vec3(b0, b1, b2) / 255.0;
}
"""

var _job: Dictionary
var _vp: SubViewport
var _cam: Camera3D
var _mats := []  # (every depth material: far_ set per tile)


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var i := args.find("--job")
	if i < 0 or i + 1 >= args.size():
		push_error("ao_depth: --job <job.json>")
		quit(2)
		return
	_job = JSON.parse_string(FileAccess.get_file_as_string(args[i + 1]))
	_run.call_deferred()


func _material(cut: bool, tex: Texture2D, cutoff: float, base_a: float) -> ShaderMaterial:
	var sh := Shader.new()
	sh.code = "shader_type spatial;\n" + ("#define CUT\n" if cut else "") + DEPTH_SHADER
	var m := ShaderMaterial.new()
	m.shader = sh
	if cut:
		m.set_shader_parameter("tex", tex)
		m.set_shader_parameter("cut", cutoff)
		m.set_shader_parameter("base_a", base_a)
	_mats.append(m)
	return m


func _run() -> void:
	var t0 := Time.get_ticks_msec()
	DisplayServer.window_set_size(Vector2i(64, 64))
	var gltf_path: String = _job["gltf"]
	var gj = JSON.parse_string(FileAccess.get_file_as_string(gltf_path))
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	state.handle_binary_image = 0  # (textures discarded: only the cut-out ones are loaded, below)
	if doc.append_from_file(gltf_path, state) != OK:
		push_error("ao_depth: cannot read " + gltf_path)
		quit(1)
		return
	var scene := doc.generate_scene(state)
	print("ao_depth: loaded %s in %d ms" % [gltf_path.get_file(), Time.get_ticks_msec() - t0])
	# Godot material -> glTF material index
	var midx := {}
	var gmats := state.get_materials()
	for k in gmats.size():
		if gmats[k] != null:
			midx[gmats[k].get_instance_id()] = k
	var opaque_m := _material(false, null, 0.0, 1.0)
	var none_m := ShaderMaterial.new()
	none_m.shader = Shader.new()
	none_m.shader.code = "shader_type spatial;\nrender_mode unshaded;\nvoid fragment() { discard; }\n"
	var cut_cache := {}
	var tex_cache := {}
	var n_op := 0
	var n_cut := 0
	var n_skip := 0
	var ex_names := {}
	for gn in _job.get("exclude_nodes", []):  # (the sky: import_ao.py is_sky)
		var en := state.get_scene_node(int(gn))
		if en != null:
			en.set_meta("ao_exclude", true)
		ex_names[String(gj["nodes"][int(gn)].get("name", "")).validate_node_name()] = true
	var n_ex := 0
	var stack: Array[Node] = [scene]
	var dead: Array[Node] = []
	while not stack.is_empty():
		var nd: Node = stack.pop_back()
		for c in nd.get_children():
			stack.append(c)
		if nd is Light3D:
			dead.append(nd)
			continue
		if not (nd is MeshInstance3D):
			continue
		var mi := nd as MeshInstance3D
		var nm := String(mi.name)
		if nm.begins_with("skydome_") or nm.begins_with("ownskydome_") or mi.mesh == null or mi.has_meta("ao_exclude") or ex_names.has(nm):
			mi.visible = false
			n_ex += 1
			continue
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		for s in mi.mesh.get_surface_count():
			var m := mi.mesh.surface_get_material(s)
			var gi = midx.get(m.get_instance_id() if m != null else 0, -1)
			var gm: Dictionary = gj["materials"][gi] if gi >= 0 else {}
			var mode: String = gm.get("alphaMode", "OPAQUE")
			if mode == "BLEND":
				mi.set_surface_override_material(s, none_m)
				n_skip += 1
			elif mode == "MASK" and gm.get("pbrMetallicRoughness", {}).has("baseColorTexture"):
				if not cut_cache.has(gi):
					var ti: int = gm["pbrMetallicRoughness"]["baseColorTexture"]["index"]
					var si: int = gj["textures"][ti]["source"]
					if not tex_cache.has(si):
						var img := Image.load_from_file(gltf_path.get_base_dir().path_join(String(gj["images"][si]["uri"]).uri_decode()))
						if img != null and not img.is_empty():
							img.generate_mipmaps()
							tex_cache[si] = ImageTexture.create_from_image(img)
						else:
							tex_cache[si] = null
					var fac = gm["pbrMetallicRoughness"].get("baseColorFactor", [1, 1, 1, 1])
					cut_cache[gi] = _material(true, tex_cache[si], float(gm.get("alphaCutoff", 0.5)), float(fac[3])) \
						if tex_cache[si] != null else opaque_m
				mi.set_surface_override_material(s, cut_cache[gi])
				n_cut += 1
			else:
				mi.set_surface_override_material(s, opaque_m)
				n_op += 1
	for d in dead:
		d.get_parent().remove_child(d)
		d.free()
	print("ao_depth: surfaces opaque %d, cut-out %d (%d textures), blended skipped %d, sky nodes hidden %d; set up in %d ms" % [
		n_op, n_cut, tex_cache.size(), n_skip, n_ex, Time.get_ticks_msec() - t0])

	_vp = SubViewport.new()
	_vp.own_world_3d = true
	_vp.use_hdr_2d = true
	_vp.transparent_bg = true
	_vp.msaa_3d = Viewport.MSAA_DISABLED
	_vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
	_vp.use_taa = false
	_vp.use_debanding = false
	_vp.scaling_3d_scale = 1.0
	_vp.mesh_lod_threshold = 0.0
	_vp.positional_shadow_atlas_size = 0
	_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(_vp)
	var env := Environment.new()
	env.background_mode = Environment.BG_CLEAR_COLOR
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	env.tonemap_exposure = 1.0
	var we := WorldEnvironment.new()
	we.environment = env
	_vp.add_child(we)
	_vp.add_child(scene)
	_cam = Camera3D.new()
	_cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	_cam.keep_aspect = Camera3D.KEEP_HEIGHT
	_cam.current = true
	_vp.add_child(_cam)

	var out_dir: String = _job["out_dir"]
	var max_pending := int(_job.get("max_pending", 3))
	var res: float = _job["res"]
	var t_render := 0
	var t_read := 0
	var t_wait := 0
	var tiles: Array = _job["tiles"]
	for ti in tiles.size():
		var tl: Dictionary = tiles[ti]
		var b: Array = tl["basis"]
		var o: Array = tl["origin"]
		_vp.size = Vector2i(int(tl["w"]), int(tl["h"]))
		_cam.global_transform = Transform3D(Basis(Vector3(b[0], b[1], b[2]), Vector3(b[3], b[4], b[5]), Vector3(b[6], b[7], b[8])),
			Vector3(o[0], o[1], o[2]))
		_cam.size = float(tl["h"]) * res
		_cam.near = 0.01
		_cam.far = float(tl["far"]) * 1.001 + 1.0
		for m in _mats:
			m.set_shader_parameter("far_", float(tl["far"]))
		var tw := Time.get_ticks_msec()
		while _pending(out_dir) >= max_pending:
			OS.delay_msec(100)
			if FileAccess.file_exists(out_dir.path_join("abort")):
				quit(3)
				return
		t_wait += Time.get_ticks_msec() - tw
		var tr := Time.get_ticks_msec()
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		t_render += Time.get_ticks_msec() - tr
		var td := Time.get_ticks_msec()
		var img := _vp.get_texture().get_image()
		if img.get_format() != Image.FORMAT_RGBAH:
			push_error("ao_depth: render target format %d, not RGBAH" % img.get_format())
			quit(1)
			return
		var part := out_dir.path_join(String(tl["name"]) + ".part")
		var f := FileAccess.open(part, FileAccess.WRITE)
		f.store_buffer(img.get_data())
		f.close()
		DirAccess.rename_absolute(part, out_dir.path_join(String(tl["name"]) + ".raw"))
		t_read += Time.get_ticks_msec() - td
		if ti % 8 == 0 or ti == tiles.size() - 1:
			print("ao_depth: tile %d / %d (%dx%d)" % [ti + 1, tiles.size(), tl["w"], tl["h"]])
	print("ao_depth: %d tiles, render %d ms, read back + write %d ms, waited %d ms, total %d ms; video memory %.0f MB" % [
		tiles.size(), t_render, t_read, t_wait, Time.get_ticks_msec() - t0,
		Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0])
	var fd := FileAccess.open(out_dir.path_join("done"), FileAccess.WRITE)
	fd.store_string("ok")
	fd.close()
	quit(0)


func _pending(dir: String) -> int:
	var n := 0
	for f in DirAccess.get_files_at(dir):
		if f.ends_with(".raw"):
			n += 1
	return n
