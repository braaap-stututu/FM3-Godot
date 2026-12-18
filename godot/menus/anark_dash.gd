extends Node
## A car's digital dashboard (MENUS.md "Digital dashboards", 2026-12-18): its Anark scene
## (Media/DigitalGauges/Dash_<car>, tools/fm3_anark.py --export-dashes -> out/dashes/scenes/dash_<car>.json) drawn into
## a 512 x 288 picture, as the game does (its in-car capture: the whole 1280 x 720 scene into that target), which the
## cockpit's digital_gauge part shows through its own UVs. update() feeds it the way the game's code fills the dash's
## contract: TEXT_SPEED / TEXT_GEAR / place / lap texts, CONTROL_PROGRESS_BAR_TACH (and SPEED, FUEL, BOOST) as their
## component's slide time, the shift lights, the ABS / STM / TCS lights off.

const AnarkSceneT = preload("res://menus/anark_scene.gd")

var vp: SubViewport
var sc
var contract := {}
var _bars := {}   # slot -> [component record, slide name, end ms]


static func create(dash_json: String, tex_dir: String):
	if not FileAccess.file_exists(dash_json):
		return null
	var d = new()
	d._build(dash_json, tex_dir)
	return d


func _build(dash_json: String, tex_dir: String) -> void:
	vp = SubViewport.new()
	vp.size = Vector2i(512, 288)
	vp.own_world_3d = true
	vp.transparent_bg = false
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(vp)
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(0, 0, 0)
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
	sc = AnarkSceneT.new()
	vp.add_child(sc)
	var j = AnarkSceneT.load_json(dash_json)
	sc.build(j, tex_dir)
	contract = j.get("logic", {}).get("contract", {})
	for slot in ["CONTROL_PROGRESS_BAR_TACH", "CONTROL_PROGRESS_BAR_SPEED", "CONTROL_PROGRESS_BAR_FUEL",
			"CONTROL_PROGRESS_BAR_BOOST", "CONTROL_SHIFT_LIGHTS", "CONTROL_GEARED_RPM_PROGRESS_BAR"]:
		var c := _comp_of(slot)
		if c >= 0:
			var names: Array = sc.slide_names(c)
			if names.size() > 1:
				_bars[slot] = [c, names[1], _slide_end(c, names[1])]
	for light in ["CONTROL_COCKPIT_LIGHT_ABS", "CONTROL_COCKPIT_LIGHT_STM", "CONTROL_COCKPIT_LIGHT_TCS"]:
		var c2 := _comp_of(light)
		if c2 >= 0:
			sc.set_slide(c2, "OFF", 0.0)


func texture() -> Texture2D:
	return vp.get_texture()


## The object a contract slot names (its path's last part), as a record index; -1 when the dash has no such slot.
func _comp_of(slot: String) -> int:
	var p = contract.get(slot, "")
	if not (p is String) or not String(p).begins_with("parent."):
		return -1
	var nm := String(p).get_slice(".", String(p).get_slice_count(".") - 1)
	var recs: Array = sc.logic.get("records", [])
	for i in recs.size():
		if recs[i]["name"] == nm and int(recs[i]["kind"]) == 7:
			return i
	return -1


func _text(slot: String, s: String) -> void:
	var p = contract.get(slot, "")
	if p is String and String(p).begins_with("parent."):
		sc.set_text(String(p).get_slice(".", String(p).get_slice_count(".") - 1), s)


func _slide_end(c: int, name_: String) -> float:
	for si in sc.comp_slides.get(c, []):
		if sc.logic["slides"][si]["name"] == name_:
			return float(sc.logic["slides"][si]["end"])
	return 1000.0


func _bar(slot: String, frac: float) -> void:
	if _bars.has(slot):
		var b: Array = _bars[slot]
		sc.set_slide(b[0], b[1], clampf(frac, 0.0, 1.0) * float(b[2]))


static func _laptime(t: float) -> String:
	if t < 0.0:
		return "-:--.---"
	return "%d:%02d.%03d" % [int(t / 60.0), int(t) % 60, int(fmod(t, 1.0) * 1000.0)]


## speed m/s, rpm, redline rpm, gear (0 neutral, -1 reverse), place, cars, lap (1-based), laps, lap times s (-1 none)
func update(speed: float, rpm: float, redline: float, gear: int, place: int, cars: int, lap: int, laps: int,
		cur_lap := -1.0, last_lap := -1.0, best_lap := -1.0, fuel := 1.0) -> void:
	var mph := int(contract.get("LIST_SPEED_UNIT", 0)) == 0
	_text("TEXT_SPEED", str(int(round(speed * (2.23694 if mph else 3.6)))))
	_text("TEXT_GEAR", "R" if gear < 0 else ("N" if gear == 0 else str(gear)))
	_text("TEXT_TACH", str(int(rpm)))
	_text("TEXT_RACE_POSITION", str(place))
	_text("TEXT_MAX_RACE_POSITION", str(cars))
	_text("TEXT_CURRENT_LAP", str(lap))
	_text("TEXT_MAX_LAPS", str(laps) if laps > 0 else "-")
	_text("TEXT_CURRENT_LAP_TIME", _laptime(cur_lap))
	_text("TEXT_LAST_LAP_TIME", _laptime(last_lap))
	_text("TEXT_BEST_LAP_TIME", _laptime(best_lap))
	var max_tach := float(contract.get("LONG_MAX_TACH", 0))
	if max_tach <= 0.0:
		max_tach = redline if redline > 0.0 else 9000.0
	_bar("CONTROL_PROGRESS_BAR_TACH", rpm / max_tach)
	_bar("CONTROL_GEARED_RPM_PROGRESS_BAR", rpm / max_tach)
	var max_speed := float(contract.get("LONG_MAX_SPEED", 0))
	if max_speed > 0.0:
		_bar("CONTROL_PROGRESS_BAR_SPEED", speed * (2.23694 if mph else 3.6) / max_speed)
	_bar("CONTROL_PROGRESS_BAR_FUEL", fuel)
	if redline > 0.0:
		_bar("CONTROL_SHIFT_LIGHTS", (rpm - 0.8 * redline) / (0.2 * redline))
	sc.evaluate()
	sc.apply_opacity()
	sc.sort_draw_order()
