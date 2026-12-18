# A race HUD drawn by Godot over the live mirror (2026-11-26; the user: "add the HUD elements, maybe customizable").
# Elements, each with its own place, size and on / off switch in a JSON file:
#   - tach:     a round tachometer (rpm against the car's redline, red zone), the gear in the middle, speed below
#   - speed:    a digital speed readout (km/h or mph)
#   - pedals:   throttle and brake bars
#   - map:      a track map built from the cars' own paths as they drive (no track file needed), a dot per car
#   - info:     the stream's state (game frames, latency) for debugging; off by default
# The data comes from the game's stream (world_view.gd: "FM3E" telemetry, the cars' matrices; v9 (2026-11-27): the race
# clock, the race position and the track segment the viewer counts laps from). The race's lap total is not in the
# stream: "total_laps" in the config.
# Two styles: "game" (default: the game's own layout, place / laps / round tach / map, see _draw_game) and "simple"
# (the elements below, each placed by anchor / offset / scale).
# Config: res://viewer/hud_default.json, overridden key by key by user://fm3_hud.json (and FM3_HUD_CONFIG=<path>);
# FM3_HUD=0 turns the HUD off, H toggles it while running.
extends Control

var cfg := {}
var speed_ms := -1.0
var rpm := -1.0
var redline := 8000.0
var gear := -1
var throttle := 0.0
var brake := 0.0
var cars := {}  # car -> Vector2 (world x, z)
var player := -1
var info := ""
var place := 0  # (the stream's race position, 1-based; 0 = not known)
var lap := -1  # (laps completed, as the game's "LAPS" counter; -1 = not known)
var total_laps := -1  # (the race's lap total: the viewer's lookup in the game's database, else the config's "total_laps")
var race_time := -1.0
var lap_time := -1.0
var last_lap := -1.0
var best_lap := -1.0
# The opponents' name tags (2026-11-30): [screen position (a point above the roof), driver, text height px, metres],
# far first (world_view.gd _hud_feed); drawn centred, the baseline there, flat red as the game's (199, 0, 0).
var tags := []
const TAG_COLOR := Color8(199, 0, 0)
var _trail := []  # the player's path (Vector2), the map's outline
var _bounds := Rect2()
# The map's outline from a whole lap driven before (user://fm3_map_<track>.json, written when a lap completes), so
# the map is there from the grid on, as the game's; the game's own line data (.seg / .irt / .geo) is not decoded yet.
var _outline := []
var _outline_bounds := Rect2()
var _ai_n := 0  # (points of the AI line in _outline; 0 = none given)
var _map_key := []  # (the map polyline's inputs when _map_pts was made)
var _map_pts := PackedVector2Array()
var _track := ""
var _lap_seen := -1
var _lap_from := 0  # (the trail's index where the current lap began)
var _font: Font
# (the game's HUD faces: fontmap.xml maps its UI fonts to Helvetica / Endurance in CAFF vector files (Media/UI/Fonts/
# *.dt, not decoded); Arial Bold is Helvetica Bold's metric twin: the numerals and labels in it, the "/8" in its italic
# in light grey, the clock in it narrowed to 85%, as in the game's pictures; the game's big numerals are a wide heavy
# face, ~1.45 x Arial Bold's width at the same height: Arial Bold widened and emboldened, drawn glyph by glyph)
var _bold: Font
var _bold_it: Font
var _narrow: Font
var _wide: Font
var _wide_it: Font


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	# (2026-12-05, the HUD's draw cost 0.63 ms a frame in the triple race: redrawn every frame though its numbers change
	# only with the game's packets) What moves with the interpolated view every frame, the name tags and the map's cars,
	# is drawn by a child item behind this one (the same layering as before: tags under the panels); the rest is drawn
	# again only when what it shows changes (_static_sig). FM3_HUD_SPLIT=0: everything every frame as before.
	if OS.get_environment("FM3_HUD_SPLIT") != "0":
		_dyn = Control.new()
		_dyn.set_anchors_preset(Control.PRESET_FULL_RECT)
		_dyn.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_dyn.show_behind_parent = true
		_dyn.draw.connect(_draw_dyn)
		# (the map's outline, thousands of points drawn as two wide lines: its own item, drawn again only when the map's
		# key changes; under the dots and the arrow)
		_map_bg = Control.new()
		_map_bg.set_anchors_preset(Control.PRESET_FULL_RECT)
		_map_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_map_bg.show_behind_parent = true
		_map_bg.draw.connect(_draw_map_bg)
		add_child(_map_bg)
		add_child(_dyn)
		_face = Control.new()
		_face.set_anchors_preset(Control.PRESET_FULL_RECT)
		_face.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_face.show_behind_parent = true
		_face.draw.connect(func() -> void:
			var t0_ := Time.get_ticks_usec()
			if _face_args.size() == 6 and String(cfg.get("style", "game")) == "game" and not _el("tach").is_empty():
				_draw_tach_face(_face, _face_args[0], _face_args[1], _face_args[2], _face_args[3], _face_args[4], _face_args[5])
			draw_us += Time.get_ticks_usec() - t0_)
		add_child(_face)
	_font = ThemeDB.fallback_font
	_bold = _sys_font(false)
	_bold_it = _sys_font(true)
	_narrow = _scaled_font(_bold, 0.85, 0.0)
	_wide = _scaled_font(_bold, 1.4, 0.5)
	_wide_it = _scaled_font(_bold_it, 1.25, 0.3)
	# (2026-12-04) the game's own faces when built (tools/fm3_vfont.py -> out/hud_fonts: b = Helvetica Bold, d = its
	# condensed bold, dg3 = the wide heavy numerals); FM3_HUD_GAME_FONTS=0: the stand-ins above
	if OS.get_environment("FM3_HUD_GAME_FONTS") != "0":
		var gb := _game_font("b", [_bold])
		if gb != null:
			_bold = gb
			var gd := _game_font("d", [gb])
			if gd != null:
				_narrow = gd
			var dg := _game_font("dg3", [gb])
			if dg != null:
				_wide = dg
				_wide_it = dg
			print("fm3_hud: the game's HUD fonts (out/hud_fonts)")
	cfg = _load("res://viewer/hud_default.json")
	for p in ["user://fm3_hud.json", OS.get_environment("FM3_HUD_CONFIG")]:
		if p != "" and FileAccess.file_exists(p):
			var o := _load(p)
			for k in o:
				if cfg.get(k) is Dictionary and o[k] is Dictionary:
					for kk in o[k]:
						cfg[k][kk] = o[k][kk]
				else:
					cfg[k] = o[k]


func _scaled_font(base: Font, sx: float, embolden: float) -> Font:
	var v := FontVariation.new()
	v.base_font = base
	v.variation_transform = Transform2D(Vector2(sx, 0), Vector2(0, 1), Vector2.ZERO)
	v.variation_embolden = embolden
	v.set_meta("sx", sx)
	v.set_meta("base", base)
	return v


# Draws text in a widened / narrowed face, its glyphs advancing by the base face's widths x the same factor (the
# variation's transform scales the outlines only).
func _draw_text(f: Font, pos: Vector2, text: String, size: int, col: Color, right_w := -1.0) -> void:
	var sx: float = f.get_meta("sx", 1.0)
	var base: Font = f.get_meta("base", f)
	var w := 0.0
	for ch in text:
		w += base.get_char_size(ch.unicode_at(0), size).x * sx
	var x := pos.x + (right_w - w if right_w >= 0.0 else 0.0)
	for ch in text:
		draw_char(f, Vector2(x, pos.y), ch, size, col)
		x += base.get_char_size(ch.unicode_at(0), size).x * sx


# One of the game's vector fonts as a Godot font, from its glyph atlas (tools/fm3_vfont.py: <name>.png, white with
# the coverage as alpha, and <name>.json: px_per_em, ascent, descent, glyphs code -> [x, y, w, h, left, top,
# advance] in pixels, top = the image's top above the baseline); null when not built.
func _game_font(name: String, fallbacks: Array) -> Font:
	var dir := ProjectSettings.globalize_path("res://").path_join("../out/hud_fonts")
	var jp := dir.path_join(name + ".json")
	var pp := dir.path_join(name + ".png")
	if not FileAccess.file_exists(jp) or not FileAccess.file_exists(pp):
		return null
	var meta = JSON.parse_string(FileAccess.get_file_as_string(jp))
	var img := Image.load_from_file(pp)
	if not (meta is Dictionary) or img == null:
		return null
	var ppe := int(round(float(meta["px_per_em"])))
	var size := Vector2i(ppe, 0)
	var f := FontFile.new()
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
	f.fallbacks = fallbacks
	return f


func _sys_font(italic: bool) -> Font:
	var f := SystemFont.new()
	f.font_names = PackedStringArray(["Arial", "Helvetica", "Liberation Sans"])
	f.font_weight = 700
	f.font_italic = italic
	f.fallbacks = [_font]
	return f


static func _load(p: String) -> Dictionary:
	var t = JSON.parse_string(FileAccess.get_file_as_string(p)) if FileAccess.file_exists(p) else null
	return t if t is Dictionary else {}


func _unhandled_input(e: InputEvent) -> void:
	if e is InputEventKey and e.pressed and not e.echo and e.keycode == KEY_H:
		visible = not visible


# (2026-12-08) The name tags alone, every frame while the rest is fed at the hud_hz option's rate (world_view.gd).
func feed_tags(t: Array) -> void:
	tags = t
	if _dyn != null and String(cfg.get("style", "game")) == "game":
		_dyn.queue_redraw()
	else:
		queue_redraw()


func feed(d: Dictionary) -> void:
	speed_ms = d.get("speed", speed_ms)
	rpm = d.get("rpm", rpm)
	if float(d.get("redline", 0.0)) > 1000.0:
		redline = d["redline"]
	gear = d.get("gear", gear)
	throttle = d.get("throttle", throttle)
	brake = d.get("brake", brake)
	cars = d.get("cars", cars)
	player = d.get("player", player)
	info = d.get("info", info)
	place = d.get("place", place)
	lap = d.get("lap", lap)
	total_laps = d.get("total_laps", total_laps)
	race_time = d.get("race_time", race_time)
	lap_time = d.get("lap_time", lap_time)
	last_lap = d.get("last_lap", last_lap)
	best_lap = d.get("best_lap", best_lap)
	tags = d.get("tags", tags)
	var ol = d.get("outline", [])
	if ol is Array and ol.size() > 10 and ol.size() != _ai_n:
		# (the layout's AI line: the map from the start, as the game's; it replaces a driven lap's outline)
		_ai_n = ol.size()
		_outline = []
		for q in ol:
			var v := Vector2(float(q[0]), float(q[1]))
			_outline_bounds = Rect2(v, Vector2.ZERO) if _outline.is_empty() else _outline_bounds.expand(v)
			_outline.append(v)
	if String(d.get("track", "")) != "" and _track == "":
		_track = d["track"]
		var o := _load("user://fm3_map_%s.json" % _track)
		for q in o.get("points", []):
			var v := Vector2(float(q[0]), float(q[1]))
			_outline_bounds = Rect2(v, Vector2.ZERO) if _outline.is_empty() else _outline_bounds.expand(v)
			_outline.append(v)
	if lap != _lap_seen:
		if _lap_seen >= 1 and lap == _lap_seen + 1 and _track != "" and _trail.size() - _lap_from > 20:
			# (a whole lap: its path becomes the track's outline for later starts)
			var pts := []
			for i in range(_lap_from, _trail.size()):
				pts.append([snappedf((_trail[i] as Vector2).x, 0.1), snappedf((_trail[i] as Vector2).y, 0.1)])
			var f := FileAccess.open("user://fm3_map_%s.json" % _track, FileAccess.WRITE)
			if f != null:
				f.store_string(JSON.stringify({"points": pts}))
		_lap_seen = lap
		_lap_from = _trail.size()
	if cars.has(player):
		var p: Vector2 = cars[player]
		if _trail.is_empty() or (_trail[-1] as Vector2).distance_to(p) > 4.0:
			_trail.append(p)
			if _trail.size() > 4000:
				_trail.remove_at(0)
				_lap_from = maxi(_lap_from - 1, 0)
			_bounds = Rect2(p, Vector2.ZERO) if _trail.size() == 1 else _bounds.expand(p)
	if _dyn == null or String(cfg.get("style", "game")) != "game":
		queue_redraw()
		return
	_dyn.queue_redraw()
	var sig := [get_viewport_rect().size, place, cars.size(), lap, total_laps, race_time, lap_time, last_lap, best_lap,
		rpm, redline, gear, speed_ms, throttle, brake, info, visible]
	if sig != _static_sig:
		_static_sig = sig
		queue_redraw()


func _el(name: String) -> Dictionary:
	var e = cfg.get(name, {})
	return e if e is Dictionary and bool(e.get("enabled", true)) else {}


# An element's top-left corner from its anchor ("tl", "tr", "bl", "br") and offset, in pixels at its scale.
func _origin(e: Dictionary, sz: Vector2) -> Vector2:
	var a := String(e.get("anchor", "tl"))
	var off: Array = e.get("offset", [20, 20])
	var s := get_viewport_rect().size  # (under a CanvasLayer the Control's anchors do not resolve: its size stays 0)
	var x := float(off[0]) if a.ends_with("l") else s.x - sz.x - float(off[0])
	var y := float(off[1]) if a.begins_with("t") else s.y - sz.y - float(off[1])
	return Vector2(x, y)


func _col(e: Dictionary, k: String, d: Color) -> Color:
	var c = e.get(k)
	return Color(c[0], c[1], c[2], c[3] if c.size() > 3 else 1.0) if c is Array else d


# mm:ss.mmm, as the game's HUD
static func _clock_text(t: float) -> String:
	if t < 0.0:
		return "--:--.---"
	var ms := int(round(t * 1000.0))
	return "%02d:%02d.%03d" % [ms / 60000, (ms / 1000) % 60, ms % 1000]


func _speed_text(e: Dictionary) -> String:
	if speed_ms < 0.0:
		return "--"
	var mph := String(e.get("units", cfg.get("units", "kmh"))) == "mph"
	return "%d" % roundi(speed_ms * (2.23694 if mph else 3.6))


var _map_bg: Control = null
var _map_w := 1.0
var _dyn: Control = null
var _face: Control = null
var _face_key := []
var _face_args := []  # (the per-frame part: tags and the map; see _ready)
var _static_sig := []
var draw_us := 0  # (the viewer's fps log: microseconds spent in _draw since it last read this)


func _draw() -> void:
	var t0_ := Time.get_ticks_usec()
	_draw_any()
	draw_us += Time.get_ticks_usec() - t0_


func _draw_any() -> void:
	if String(cfg.get("style", "game")) == "game":
		_draw_game()
		return
	var units := String(cfg.get("units", "kmh"))
	var e := _el("tach")
	if not e.is_empty():
		var k := float(e.get("scale", 1.0))
		var r := 90.0 * k
		var o := _origin(e, Vector2(2 * r, 2 * r))
		var c := o + Vector2(r, r)
		draw_circle(c, r, _col(e, "back", Color(0, 0, 0, 0.55)))
		var a0 := deg_to_rad(135.0)
		var sweep := deg_to_rad(270.0)
		var top := ceilf(redline / 1000.0 + 0.5) * 1000.0
		var red_from := a0 + sweep * clampf(redline / top, 0.0, 1.0)
		draw_arc(c, r * 0.86, red_from, a0 + sweep, 24, Color(0.85, 0.1, 0.1), 6.0 * k)
		for i in int(top / 1000.0) + 1:
			var a := a0 + sweep * (float(i) * 1000.0 / top)
			var d := Vector2(cos(a), sin(a))
			draw_line(c + d * r * 0.78, c + d * r * 0.92, Color.WHITE, 2.0 * k)
			draw_string(_font, c + d * r * 0.64 - Vector2(6, -6) * k, str(i), HORIZONTAL_ALIGNMENT_LEFT, -1, int(14 * k))
		if rpm >= 0.0:
			var a := a0 + sweep * clampf(rpm / top, 0.0, 1.0)
			draw_line(c, c + Vector2(cos(a), sin(a)) * r * 0.85, Color(1.0, 0.35, 0.1), 3.0 * k)
		draw_circle(c, 6.0 * k, Color(0.2, 0.2, 0.2))
		var g := "N" if gear == 0 else ("R" if gear < 0 and gear != -1 else ("-" if gear == -1 else str(gear)))
		draw_string(_font, c + Vector2(-14, 18) * k, g, HORIZONTAL_ALIGNMENT_CENTER, 28 * k, int(34 * k))
		draw_string(_font, c + Vector2(-45, 52) * k, _speed_text(e) + (" mph" if units == "mph" else " km/h"), HORIZONTAL_ALIGNMENT_CENTER, 90 * k, int(14 * k))
	e = _el("speed")
	if not e.is_empty():
		var k := float(e.get("scale", 1.0))
		var sz := Vector2(150, 60) * k
		var o := _origin(e, sz)
		draw_rect(Rect2(o, sz), _col(e, "back", Color(0, 0, 0, 0.45)))
		draw_string(_font, o + Vector2(10, 44) * k, _speed_text(e), HORIZONTAL_ALIGNMENT_LEFT, -1, int(40 * k))
		draw_string(_font, o + Vector2(100, 44) * k, "mph" if units == "mph" else "km/h", HORIZONTAL_ALIGNMENT_LEFT, -1, int(14 * k))
	e = _el("pedals")
	if not e.is_empty():
		var k := float(e.get("scale", 1.0))
		var sz := Vector2(40, 120) * k
		var o := _origin(e, sz)
		for i in 2:
			var v := throttle if i == 0 else brake
			var rr := Rect2(o + Vector2(i * 22, 0) * k, Vector2(16, 120) * k)
			draw_rect(rr, Color(0, 0, 0, 0.45))
			var h := rr.size.y * clampf(v, 0.0, 1.0)
			draw_rect(Rect2(rr.position + Vector2(0, rr.size.y - h), Vector2(rr.size.x, h)), Color(0.2, 0.85, 0.3) if i == 0 else Color(0.9, 0.2, 0.2))
	e = _el("map")
	if not e.is_empty() and _trail.size() > 1:
		var k := float(e.get("scale", 1.0))
		var sz := Vector2(200, 200) * k
		var o := _origin(e, sz)
		draw_rect(Rect2(o, sz), _col(e, "back", Color(0, 0, 0, 0.35)))
		var b := _bounds.grow(10.0)
		var f := minf(sz.x / maxf(b.size.x, 1.0), sz.y / maxf(b.size.y, 1.0))
		var mid := o + sz * 0.5
		var to := func(p: Vector2) -> Vector2: return mid + (p - b.get_center()) * f
		var pts := PackedVector2Array()
		for p in _trail:
			pts.append(to.call(p))
		draw_polyline(pts, Color(1, 1, 1, 0.7), 2.0 * k)
		for car in cars:
			draw_circle(to.call(cars[car]), (5.0 if car == player else 3.5) * k, Color(1.0, 0.8, 0.1) if car == player else Color(0.3, 0.6, 1.0))
	e = _el("info")
	if not e.is_empty():
		draw_string(_font, _origin(e, Vector2(400, 20)) + Vector2(0, 16), info, HORIZONTAL_ALIGNMENT_LEFT, -1, 14)


# The game's own HUD layout (style "game"; measured from the game's 1280 x 720 picture on the CrownJewel grid): the
# position panel top left, laps and lap time top right, the round tach bottom right (0-10 x 1000 rpm over 222 degrees
# clockwise from straight down, red from the redline, the gear in the middle, km/h at its lower left), the track map
# bottom left with a green arrow for the player. Drawn in 1280 x 720 units scaled to the window. Race position, laps
# and lap time are not in the stream yet: shown as "-".
func _draw_dyn() -> void:
	var t0_ := Time.get_ticks_usec()
	if String(cfg.get("style", "game")) == "game":
		_draw_tags(_dyn)
		_draw_map(_dyn)
	draw_us += Time.get_ticks_usec() - t0_


func _draw_tags(ci: CanvasItem) -> void:
	if not bool(cfg.get("name_tags", true)):
		return
	for t in tags:
		var h := float(t[2])
		var fs := int(round(h / 0.716))  # (Arial Bold's capital height: 0.716 of its size)
		var tw := _bold.get_string_size(String(t[1]), HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
		ci.draw_string(_bold, (t[0] as Vector2) - Vector2(tw * 0.5, 0.0), String(t[1]), HORIZONTAL_ALIGNMENT_LEFT, -1, fs, TAG_COLOR)


func _draw_game() -> void:
	if _dyn == null:
		_draw_tags(self)
		_draw_map(self)
	var vs := get_viewport_rect().size
	var u := minf(vs.x / 1280.0, vs.y / 720.0)
	var off := Vector2((vs.x - 1280.0 * u) * 0.5, (vs.y - 720.0 * u) * 0.5)
	var P := func(x: float, y: float) -> Vector2: return off + Vector2(x, y) * u
	var white := Color(1, 1, 1, 0.95)
	var grey := Color(0.78, 0.78, 0.8, 0.9)
	# (the game's panels are plain black over the scene, fitted 2026-11-28 on its HUD-on grid shot against ours: a
	# multiplicative darkening, equal in r, g and b; the place panel ~0.26 fading out to the right, the laps panel
	# fading in from its left to ~0.33, the race-time row ~0.2-0.42 then 0.64)
	# (2026-12-08: no polygons: Godot's 2D renderer made a vertex and an index buffer for each draw_polygon at every redraw
	# and freed them after. A flat strip is a rectangle; a gradient one a 2-texel texture sampled from texel centre to
	# texel centre over the same rectangle: the same linear blend the vertex colours gave)
	var hgrad := func(x0: float, x1: float, y0: float, y1: float, a0: float, a1: float) -> void:
		var r := Rect2(P.call(x0, y0), P.call(x1, y1) - P.call(x0, y0))
		if a0 == a1:
			draw_rect(r, Color(0, 0, 0, a0))
		else:
			draw_texture_rect_region(_grad_tex(a0, a1), r, Rect2(0.5, 0.0, 1.0, 1.0))
	var e := _el("place")
	if not e.is_empty():
		hgrad.call(60, 215, 33, 77, 0.26, 0.26)
		hgrad.call(215, 300, 33, 77, 0.26, 0.0)
		_draw_text(_wide, P.call(80, 69), str(place) if place > 0 else "-", int(29 * u), white)
		_draw_text(_wide_it, P.call(106, 57), "/" + str(cfg.get("cars", cars.size() if cars.size() > 0 else "-")), int(17 * u), grey)
		draw_string(_bold, P.call(289, 61), "PLACE", HORIZONTAL_ALIGNMENT_LEFT, -1, int(15 * u), white)
	e = _el("laps")
	if not e.is_empty():
		hgrad.call(955, 1095, 33, 79, 0.0, 0.33)
		hgrad.call(1095, 1217, 33, 79, 0.33, 0.33)
		draw_string(_bold, P.call(963, 61), "LAPS", HORIZONTAL_ALIGNMENT_LEFT, -1, int(15 * u), white)
		var lt := str(lap) if lap >= 0 else "-"
		_draw_text(_wide, P.call(1176, 70), lt, int(32 * u), white, 0.0)
		_draw_text(_wide_it, P.call(1179, 58), "/" + (str(total_laps) if total_laps > 0 else str(cfg.get("total_laps", "-"))), int(20 * u), grey)
		hgrad.call(955, 1015, 79, 101, 0.2, 0.2)
		hgrad.call(1015, 1082, 79, 101, 0.2, 0.42)
		hgrad.call(1082, 1208, 79, 101, 0.64, 0.64)
		# (the game's rows: race time, then last, best and the current lap once there are any)
		var rows := [[race_time, "race"]]
		if last_lap >= 0.0:
			rows.append([last_lap, "last"])
		if best_lap >= 0.0:
			rows.append([best_lap, "best"])
		# (the game shows the current lap from the first crossing on: "race" and "lap" on lap 1, 2026-12-18 New York)
		if lap_time >= 0.0:
			rows.append([lap_time, "lap"])
		for i in rows.size():
			var y := 79.0 + 22.0 * i
			if i > 0:
				hgrad.call(955, 1208, y, y + 22, 0.4, 0.4)
			_draw_text(_narrow, P.call(963, y + 17), _clock_text(float(rows[i][0])), int(16 * u), white)
			_draw_text(_narrow, P.call(1196, y + 17), String(rows[i][1]), int(16 * u), white, 0.0)
		# (the game's panel goes on below the rows, to y ~110 under the first, its right edge beside them)
		var yb := 79.0 + 22.0 * rows.size()
		hgrad.call(955, 1095, yb, yb + 9, 0.0, 0.33)
		hgrad.call(1095, 1217, yb, yb + 9, 0.33, 0.33)
		hgrad.call(1208, 1217, 79, yb, 0.33, 0.33)
	e = _el("tach")
	if not e.is_empty():
		# (the game's dial, measured on its grid shot 2026-11-27: a band of 25 segments at radius ~72-82, grey getting
		# lighter towards the redline and red past it, no disc behind it; the numbers inside the band; a thin fuel arc
		# on from 10 round to the pump icon at the lower right; a dark centre of radius ~39 with the gear; a short needle
		# from the centre's edge)
		var c: Vector2 = P.call(1121, 599)
		var a0 := deg_to_rad(95.0)
		var sweep := deg_to_rad(222.0)
		var top := 10000.0 if redline <= 10000.0 else ceilf(redline / 2000.0) * 2000.0  # (the game's dial: 0-10 for a 9,500 rpm CR-X)
		# (the game's backing, measured 2026-11-28 on its HUD-on shots as darkening of the scene: black 0.38 out to
		# radius ~94, ~0.5 at radius 58-73 inside the band, a dark line at ~84; a shelf at the lower left, fading in
		# from x ~985 to ~0.2 at the dial, its bottom edge level at y 688)
		if _face == null:
			_draw_tach_face(self, c, u, P, a0, sweep, top)
		else:
			var fk_ := [c, u, top, redline]
			if fk_ != _face_key:
				_face_key = fk_
				_face_args = [c, u, P, a0, sweep, top]
				_face.queue_redraw()
		if rpm >= 0.0:
			var a := a0 + sweep * clampf(rpm / top, 0.0, 1.0)
			var d := Vector2(cos(a), sin(a))
			draw_line(c + d * 41.0 * u, c + d * 66.0 * u, Color(0.95, 0.12, 0.1), 5.0 * u)
		var g := "N" if gear == 0 else ("-" if gear < 0 else str(gear))
		var gw := _bold.get_string_size(g, HORIZONTAL_ALIGNMENT_LEFT, -1, int(42 * u)).x * 1.3
		_draw_text(_wide, c + Vector2(-gw * 0.5, 16 * u), g, int(42 * u), white)
		var mph := String(cfg.get("units", "kmh")) == "mph"
		draw_string(_bold, P.call(1008, 650), "MPH" if mph else "KM/H", HORIZONTAL_ALIGNMENT_LEFT, -1, int(13 * u), grey)
		_draw_text(_wide, P.call(1019, 681), _speed_text(e), int(24 * u), white)


func _draw_map(ci: CanvasItem) -> void:
	var vs := get_viewport_rect().size
	var u := minf(vs.x / 1280.0, vs.y / 720.0)
	var off := Vector2((vs.x - 1280.0 * u) * 0.5, (vs.y - 720.0 * u) * 0.5)
	var P := func(x: float, y: float) -> Vector2: return off + Vector2(x, y) * u
	var e := _el("map")
	var from_outline := _outline.size() > 1
	var line: Array = _outline if from_outline else _trail
	if not e.is_empty() and line.size() > 1:
		# (the game's map, from its CrownJewel grid shot 2026-11-28: ~93 x 68 round (198, 611), the track mirrored
		# left-right against our world x / z (the player on the left heading up), a wide translucent light line)
		var sz := Vector2(90, 75) * u
		var b := (_outline_bounds if from_outline else _bounds).grow(10.0)
		var f := minf(sz.x / maxf(b.size.x, 1.0), sz.y / maxf(b.size.y, 1.0))
		var mid: Vector2 = P.call(198, 611)
		var bc := b.get_center()
		# (2026-11-30, with the whole track's AI line: the game's map has the CrownJewel grid at the bottom left and the
		# track going up and right, i.e. both axes turned against our world x / z, not only x as fitted on a few metres)
		var to := func(p: Vector2) -> Vector2: return mid + Vector2(bc.x - p.x, bc.y - p.y) * f
		# (2026-12-05, script cost: the outline (thousands of points of the AI line) was transformed through a lambda
		# every frame; it changes only with the line, its bounds, the scale or the map's place: kept until one does)
		var key_ := [line.size(), from_outline, f, mid, bc, null if from_outline else line[line.size() - 1]]
		if key_ != _map_key:
			_map_key = key_
			_map_w = u
			if _map_bg != null and ci != self:
				_map_bg.queue_redraw()
			_map_pts = PackedVector2Array()
			for p in line:
				_map_pts.append(to.call(p))
			if from_outline:
				_map_pts.append(_map_pts[0])
		var pts := _map_pts
		if _map_bg == null or ci == self:
			ci.draw_polyline(pts, Color(0.8, 0.8, 0.8, 0.45), 7.0 * u)
			ci.draw_polyline(pts, Color(0.88, 0.88, 0.88, 0.3), 3.0 * u)
		if ci != self:
			# (2026-12-08: the dots and the arrow as nodes made once and moved: drawn here, each draw_circle / polygon /
			# polyline made a vertex and an index buffer every frame (Godot's 2D polygons), ~9 a frame)
			_map_markers(ci, cars, to, u)
		else:
			for car in cars:
				if car != player:
					ci.draw_circle(to.call(cars[car]), 3.0 * u, Color(0.9, 0.9, 0.9))
			if cars.has(player):
				var pp: Vector2 = to.call(cars[player])
				var dir := _map_dir()
				var n := Vector2(-dir.y, dir.x)
				var tri := PackedVector2Array([pp + dir * 16.0 * u, pp - dir * 9.0 * u + n * 8.0 * u, pp - dir * 9.0 * u - n * 8.0 * u])
				ci.draw_colored_polygon(tri, Color(0.1, 0.85, 0.15))
				tri.append(tri[0])
				ci.draw_polyline(tri, Color(0, 0, 0, 0.5), 1.5 * u)
	elif ci != self:
		_map_markers(ci, {}, Callable(), u)


# The player's heading on the map (the map is turned against the world: the trail's last step, reversed).
func _map_dir() -> Vector2:
	var dir := Vector2(0, -1)
	if _trail.size() > 2:
		dir = ((_trail[-1] as Vector2) - (_trail[-2] as Vector2)).normalized()
		dir = -dir  # (the map's turn)
	return dir


var _dot_nodes: Array = []  # Polygon2D, one per other car
var _dot_r := -1.0
var _arrow: Polygon2D = null
var _arrow_line: Line2D = null
var _arrow_u := -1.0
var _grad_cache := {}  # Vector2(a0, a1) -> ImageTexture


# A 2 x 1 texture, black with alpha a0 then a1 (linear filtering: drawn over texel centre 0 .. 1, the strip's blend).
func _grad_tex(a0: float, a1: float) -> Texture2D:
	var k := Vector2(a0, a1)
	if not _grad_cache.has(k):
		var im := Image.create(2, 1, false, Image.FORMAT_RGBAF)
		im.set_pixel(0, 0, Color(0, 0, 0, a0))
		im.set_pixel(1, 0, Color(0, 0, 0, a1))
		_grad_cache[k] = ImageTexture.create_from_image(im)
	return _grad_cache[k]


func _map_markers(ci: CanvasItem, cars_: Dictionary, to: Callable, u: float) -> void:
	# the other cars' dots: the 64-point circle draw_circle draws, radius 3 u
	var r := 3.0 * u
	if r != _dot_r:
		_dot_r = r
		var circ := PackedVector2Array()
		for i in 64:
			var a := TAU * float(i) / 64.0
			circ.append(Vector2(cos(a), sin(a)) * r)
		for d in _dot_nodes:
			(d as Polygon2D).polygon = circ
	var n_ := 0
	for car in cars_:
		if car == player:
			continue
		if n_ >= _dot_nodes.size():
			var d := Polygon2D.new()
			d.color = Color(0.9, 0.9, 0.9)
			var circ2 := PackedVector2Array()
			for i in 64:
				var a := TAU * float(i) / 64.0
				circ2.append(Vector2(cos(a), sin(a)) * r)
			d.polygon = circ2
			ci.add_child(d)
			_dot_nodes.append(d)
		var dn := _dot_nodes[n_] as Polygon2D
		dn.position = to.call(cars_[car])
		dn.visible = true
		n_ += 1
	for i in range(n_, _dot_nodes.size()):
		(_dot_nodes[i] as Polygon2D).visible = false
	# the player's arrow: its triangle and outline in the arrow's own frame (pointing up), turned and moved
	if _arrow == null:
		_arrow = Polygon2D.new()
		_arrow.color = Color(0.1, 0.85, 0.15)
		_arrow_line = Line2D.new()
		_arrow_line.default_color = Color(0, 0, 0, 0.5)
		_arrow_line.joint_mode = Line2D.LINE_JOINT_SHARP
		ci.add_child(_arrow)
		ci.add_child(_arrow_line)
	if u != _arrow_u:
		_arrow_u = u
		var d0 := Vector2(0, -1)
		var n0 := Vector2(-d0.y, d0.x)
		var tri := PackedVector2Array([d0 * 16.0 * u, -d0 * 9.0 * u + n0 * 8.0 * u, -d0 * 9.0 * u - n0 * 8.0 * u])
		_arrow.polygon = tri
		tri.append(tri[0])
		_arrow_line.points = tri
		_arrow_line.width = 1.5 * u
	var on := cars_.has(player)
	_arrow.visible = on
	_arrow_line.visible = on
	if on:
		var pp: Vector2 = to.call(cars_[player])
		var rot := Vector2(0, -1).angle_to(_map_dir())
		_arrow.position = pp
		_arrow.rotation = rot
		_arrow_line.position = pp
		_arrow_line.rotation = rot


func _draw_map_bg() -> void:
	var t0_ := Time.get_ticks_usec()
	if _map_pts.size() > 1 and String(cfg.get("style", "game")) == "game":
		_map_bg.draw_polyline(_map_pts, Color(0.8, 0.8, 0.8, 0.45), 7.0 * _map_w)
		_map_bg.draw_polyline(_map_pts, Color(0.88, 0.88, 0.88, 0.3), 3.0 * _map_w)
	draw_us += Time.get_ticks_usec() - t0_


# The tach's face (2026-12-05: everything of the dial but the needle, the gear and the speed; on its own item behind
# the HUD, drawn again only when its place, size or redline changes)
func _draw_tach_face(ci: CanvasItem, c: Vector2, u: float, P: Callable, a0: float, sweep: float, top: float) -> void:
	ci.draw_circle(c, 94.0 * u, Color(0, 0, 0, 0.38))
	ci.draw_arc(c, 65.5 * u, 0.0, TAU, 64, Color(0, 0, 0, 0.2), 15.0 * u)
	ci.draw_arc(c, 84.0 * u, 0.0, TAU, 64, Color(0, 0, 0, 0.4), 3.0 * u)
	var shelf := PackedVector2Array([P.call(985, 630), P.call(1121, 630), P.call(1121, 688), P.call(985, 688)])
	ci.draw_polygon(shelf, PackedColorArray([Color(0, 0, 0, 0.0), Color(0, 0, 0, 0.2), Color(0, 0, 0, 0.2), Color(0, 0, 0, 0.0)]))
	var n_seg := 25  # (the game's: five between 8 and 10)
	var gap := deg_to_rad(1.8)
	for i in n_seg:
		var f0 := float(i) / n_seg
		var f1 := float(i + 1) / n_seg
		var col := Color(0.85, 0.12, 0.12, 0.95) if f1 * top > redline + 1.0 else Color.from_hsv(0.0, 0.0, lerpf(0.45, 0.92, f0), 0.95)
		ci.draw_arc(c, 76.0 * u, a0 + sweep * f0 + gap * 0.5, a0 + sweep * f1 - gap * 0.5, 4, col, 5.5 * u)
	var fa0 := a0 + sweep + deg_to_rad(4.0)
	ci.draw_arc(c, 79.0 * u, fa0, fa0 + deg_to_rad(58.0), 24, Color(0.85, 0.85, 0.88, 0.85), 3.0 * u)
	var pump: Vector2 = c + Vector2(cos(fa0 + deg_to_rad(66.0)), sin(fa0 + deg_to_rad(66.0))) * 80.0 * u
	ci.draw_rect(Rect2(pump - Vector2(4, 5) * u, Vector2(8, 11) * u), Color(0.85, 0.85, 0.88, 0.85))
	ci.draw_rect(Rect2(pump - Vector2(2.5, 3.5) * u, Vector2(5, 3) * u), Color(0.15, 0.15, 0.17, 0.9))
	for k in 6:
		var f := float(k) / 5.0
		var a := a0 + sweep * f
		var d := Vector2(cos(a), sin(a))
		ci.draw_string(_bold, c + d * 60.0 * u - Vector2(5, -5) * u, str(int(f * top / 1000.0)), HORIZONTAL_ALIGNMENT_LEFT, -1, int(13 * u), Color(0.75, 0.75, 0.78, 0.9))
	# (the game's centre: a lighter grey ring to radius ~48 round a dark disc of ~37)
	ci.draw_circle(c, 48.0 * u, Color(0.16, 0.16, 0.17, 0.55))
	ci.draw_circle(c, 37.0 * u, Color(0.05, 0.05, 0.06, 0.92))
