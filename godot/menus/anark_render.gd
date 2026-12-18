extends SceneTree
const AnarkSceneT = preload("res://menus/anark_scene.gd")
## Render FM3 menu scenes (tools/fm3_anark.py --export) to a PNG, offline:
##   godot -s res://menus/anark_render.gd -- <out dir of the export> <out.png> <scene> [<scene> ...] [--size 1280x720]
## Scenes are stacked in the order given (first = back). Orthographic camera: 720 units high at any size, so the
## picture is sharp at whatever --size asks for.

func _init() -> void:
	var a := OS.get_cmdline_user_args()
	if a.size() < 3:
		print("usage: anark_render.gd <export dir> <out.png> <scene>... [--size WxH]")
		quit(2)
		return
	var root_dir := a[0]
	var out := a[1]
	var size := Vector2i(1280, 720)
	var scenes := []
	var slides := []   # "scene/component=slide@ms"
	var t_all := 100000.0
	var events := []   # "scene:EVENT" fired in order, then --play ms of time
	var play_ms := 0.0
	var i := 2
	while i < a.size():
		if a[i] == "--slide":
			slides.append(a[i + 1])
			i += 2
			continue
		if a[i] == "--event":
			events.append(a[i + 1])
			i += 2
			continue
		if a[i] == "--play":
			play_ms = float(a[i + 1])
			i += 2
			continue
		if a[i] == "--time":
			t_all = float(a[i + 1])
			i += 2
			continue
		if a[i] == "--size":
			var p := a[i + 1].split("x")
			size = Vector2i(int(p[0]), int(p[1]))
			i += 2
			continue
		scenes.append(a[i])
		i += 1
	var vp := SubViewport.new()
	vp.size = size
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	vp.transparent_bg = false
	vp.own_world_3d = true
	vp.msaa_3d = Viewport.MSAA_4X
	root.add_child(vp)
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(0.5, 0.5, 0.5)
	e.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	env.environment = e
	vp.add_child(env)
	var cam := Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.size = 720.0
	cam.keep_aspect = Camera3D.KEEP_HEIGHT
	cam.near = 1.0
	cam.far = 5000.0
	cam.position = Vector3(0, 0, 600)
	vp.add_child(cam)
	cam.current = true
	var k := 0
	for s in scenes:
		var sc = AnarkSceneT.new()
		vp.add_child(sc)
		sc.build(AnarkSceneT.load_json(root_dir.path_join("scenes").path_join(s + ".json")), root_dir.path_join("tex"))
		sc.layer_base = k * 100000.0
		sc.set_all_time(t_all)
		for spec in slides:
			var parts: PackedStringArray = spec.split("=")
			var lhs: PackedStringArray = parts[0].split("/")
			if lhs[0] != s:
				continue
			var rhs: PackedStringArray = parts[1].split("@")
			var tm := t_all if rhs.size() < 2 else float(rhs[1])
			var comp = lhs[1]
			if comp.is_valid_int():
				comp = int(comp)
			if not sc.set_slide(comp, rhs[0], tm):
				print("no slide ", spec, " ; ", sc.slide_names(comp))
		for ev in events:
			var ep: PackedStringArray = ev.split(":")
			if ep[0] == s:
				var en: String = ep[1]
				var owner := ""
				if en.contains("."):
					owner = en.get_slice(".", 0)
					en = en.get_slice(".", 1)
				print(s, " ", ep[1], ": ", sc.fire_event(en, owner), " commands")
		var left := play_ms
		while left > 0.0:
			sc.advance(minf(16.0, left))
			left -= 16.0
		sc.evaluate()
		print(s, ": ", sc.dump_state())
		if OS.get_environment("ANARK_LIST") == "1":
			print(sc.list_visible())
		sc.apply_opacity()
		sc.sort_draw_order()
		k += 1
	for f in 4:
		await process_frame
	await RenderingServer.frame_post_draw
	var img := vp.get_texture().get_image()
	img.save_png(out)
	print("wrote ", out, " ", img.get_size())
	quit(0)
