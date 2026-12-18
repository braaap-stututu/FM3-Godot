extends Node3D
## The Godot-driven front end (MENUS.md, 2026-12-18): FM3's own environment select (scenes 100 + 122) run by Godot,
## the venues from the game's database (tools/fm3_frontend_data.py -> out/menus/frontend.json). Left / Right (or A / D)
## browse; the screen does what the game's code does (the probe's log): the list NEXT_SEL / PREV_SEL, the items
## FOCUS / BLURRED and SHOWN / HIDDEN, the texts and pictures bound to the screen's slots.
##   godot --path godot -s res://menus/frontend_main.gd [-- --shot <png> [--steps N]]

const AnarkSceneT = preload("res://menus/anark_scene.gd")
const BG := "100_p_pre_backgroundmain"
const ES := "122_f_trk_locselect"

var root_dir := ""
var bg
var es
var venues: Array = []
var sel := 0
var pending_rebind := -1.0
var cam: Camera3D


func _ready() -> void:
	root_dir = ProjectSettings.globalize_path("res://").path_join("../out/menus").simplify_path()
	var j = JSON.parse_string(FileAccess.get_file_as_string(root_dir.path_join("frontend.json")))
	venues = j["venues"] if j is Dictionary else []
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(1, 1, 1)
	e.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	env.environment = e
	add_child(env)
	cam = Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.size = 720.0
	cam.keep_aspect = Camera3D.KEEP_HEIGHT
	cam.near = 1.0
	cam.far = 5000.0
	cam.position = Vector3(0, 0, 600)
	add_child(cam)
	cam.current = true
	bg = _scene(BG, 0)
	es = _scene(ES, 1)
	for ev in ["HIDE_CAREER_BAR", "HIDE_HOME_BUTTON", "RESET_FADE", "HIDE_MESSAGE_BUTTON", "SCREEN_INTRO", "FADE_IN",
			"SHOW_FOOTER", "TITLE_INTRO"]:
		bg.fire_event(ev)
	bg.fire_event("SHOWN", "HelpButton0")
	bg.fire_event("SHOWN", "HelpButton1")
	for k in range(2, 7):
		bg.fire_event("HIDDEN", "HelpButton%d" % k)
	bg.set_text("Text", "SELECT", 0)
	bg.set_text("Text", "BACK", 1)
	bg.set_text("TEXT_SCREEN_TITLE", "ENVIRONMENT SELECT")
	bg.set_text("TEXT_CAR_NAME", "")
	bg.set_image("A_Button_F3", root_dir.path_join("tex/ui4/b_button_f3.png"), 1)   # (fm3_frontend_data.py exports it)
	# The game lays the help buttons out by their labels' widths: B at +102 px after "SELECT" (the capture's button
	# draws at x 85 and 187).
	var x0 = bg.logic["records"][_rec(bg, "HelpButton1")]["props"].get("position.x", null)
	if x0 != null:
		bg.set_prop("HelpButton1", "position.x", float(bg.logic["records"][_rec(bg, "HelpButton0")]["props"].get("position.x", 0.0)) + 102.0)
	# The background's own slide: COMMON shows the header, the left pane and the footer as the game draws them behind
	# the environment select (MAIN_MENU, its first slide, hides the header). FE_BG_SLIDE=<name> picks another.
	var bgs := OS.get_environment("FE_BG_SLIDE")
	bg.set_slide(0, bgs if bgs != "" else "COMMON", 0.0)
	es.fire_event("INTRO_LONG")
	_bind()
	var args := OS.get_cmdline_user_args()
	var i := args.find("--shot")
	if i >= 0:
		var steps := int(args[args.find("--steps") + 1]) if args.has("--steps") else 0
		for s in steps:
			_move(1)
			for f in 30:
				_tick(1.0 / 60.0)
		for f in 400:
			_tick(1.0 / 60.0)
		await get_tree().process_frame
		await get_tree().process_frame
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(args[i + 1])
		if OS.get_environment("ANARK_LIST") == "1":
			print(es.dump_state())
			print(es.list_visible())
			print("BG ", bg.dump_state())
			print(bg.list_visible())
		print("frontend: wrote ", args[i + 1], " at ", venues[sel]["name"] if not venues.is_empty() else "-")
		get_tree().quit()


func _scene(name_: String, layer: int):
	var sc = AnarkSceneT.new()
	add_child(sc)
	sc.build(AnarkSceneT.load_json(root_dir.path_join("scenes").path_join(name_ + ".json")), root_dir.path_join("tex"))
	sc.layer_base = layer * 100000.0
	sc.set_all_time(0.0)
	return sc


func _tex(rel) -> String:
	return root_dir.path_join("tex").path_join(String(rel)) if rel != null else ""


## The selection's data into the screen's slots; the seven list items show the venues around it.
func _bind() -> void:
	if venues.is_empty():
		return
	var v: Dictionary = venues[sel]
	es.set_text("TEXT_1", String(v["location"]))
	es.set_text("TEXT_2", String(v["name"]))
	es.set_text("TEXT_QTY_RIBBONS", str((v["layouts"] as Array).size()))
	if v["flag"] != null:
		es.set_image("LOGO", _tex(v["flag"]))
	if v["picture"] != null:
		for nm in ["LagunaSeca1", "LagunaSeca2", "LagunaSeca3"]:
			es.set_image(nm, _tex(v["picture"]))
	for k in 7:
		var idx := sel + k - 3
		var item := "ENVIRONMENT_LIST_ITEM_%d" % (k + 1)
		var shown := idx >= 0 and idx < venues.size()
		es.fire_event("SHOWN" if shown else "HIDDEN", item)
		es.fire_event("FOCUS" if k == 3 else "BLURRED", item)
		if shown and venues[idx]["logo"] != null:
			es.set_image("Image", _tex(venues[idx]["logo"]), k)
	es.fire_event("FIRST_ITEM_FOCUSED" if sel == 0 else "FIRST_ITEM_UNFOCUSED", "ENVIRONMENT_LIST")
	es.fire_event("LAST_ITEM_FOCUSED" if sel == venues.size() - 1 else "LAST_ITEM_UNFOCUSED", "ENVIRONMENT_LIST")


func _move(d: int) -> void:
	var n := clampi(sel + d, 0, venues.size() - 1)
	if n == sel:
		return
	sel = n
	es.fire_event("NEXT_SEL" if d > 0 else "PREV_SEL", "ENVIRONMENT_LIST")
	pending_rebind = 0.3  # (the list's NEXT / PREVIOUS slide runs 300 ms, then the items show the new neighbours)


func _tick(dt: float) -> void:
	for sc in [bg, es]:
		sc.advance(dt * 1000.0)
		sc.evaluate()
		sc.apply_opacity()
		sc.sort_draw_order()
	if OS.get_environment("FE_SHARED_DEPTH") == "1":
		AnarkSceneT.sort_scenes([bg, es])  # (the one-buffer reading: MENUS.md "Draw order", open)
	if pending_rebind >= 0.0:
		pending_rebind -= dt
		if pending_rebind < 0.0:
			_bind()


func _process(dt: float) -> void:
	_tick(dt)


func _unhandled_input(ev: InputEvent) -> void:
	if ev is InputEventKey and ev.pressed and not ev.echo:
		match (ev as InputEventKey).keycode:
			KEY_RIGHT, KEY_D:
				_move(1)
			KEY_LEFT, KEY_A:
				_move(-1)
			KEY_ESCAPE:
				get_tree().quit()


func _rec(sc, name: String) -> int:
	var recs: Array = sc.logic["records"]
	for i in recs.size():
		if recs[i]["name"] == name:
			return i
	return -1
