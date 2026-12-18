extends Control
## The "pure Godot" environment select (MENUS.md, 2026-12-18): the same screen as the game's (frontend.gd runs the
## game's own Anark scenes), built from Godot Controls instead, from the same data (out/menus/frontend.json, the venues
## from the game's database; the logos, flags and pictures exported by tools/fm3_frontend_data.py). Laid out in the
## game's 1280 x 720 units (measured on its picture) and drawn at the window's own resolution: texts and lines are
## sharp at any size (the game's pictures stay bitmaps). Left / Right (A / D) browse, Enter picks, Esc quits.
##   godot --path frame-ir/godot -s res://menus/pure_frontend_main.gd [-- --shot <png> --steps N --size WxH]

const GREY_HEADER := Color(0.835, 0.835, 0.835)
const GREY_LINE := Color(0.84, 0.84, 0.84)
const GREY_BAR := Color(0.93, 0.93, 0.93)
const REDWOOD := Color(0.42, 0.0, 0.0)
const INK := Color(0.16, 0.16, 0.16)
const YELLOW := Color(0.93, 0.69, 0.05)
const SLOT := 220.0          # a list item's width (game units)
const FOCUS_X := 530.0       # the focused item's left edge
const SLIDE_S := 0.3         # the game's NEXT_SEL / PREV_SEL slide

var root_dir := ""
var venues: Array = []
var sel := 0
var _scroll := 0.0           # the list's position in items (animated towards sel)
var _tex_cache := {}
var _font_bold: Font
var _font_cond: Font
var _font: Font
var _picked := ""


func _ready() -> void:
	root_dir = ProjectSettings.globalize_path("res://").path_join("../out/menus").simplify_path()
	var f := FileAccess.open(root_dir.path_join("frontend.json"), FileAccess.READ)
	if f == null:
		push_error("pure_frontend: no %s (tools/fm3_frontend_data.py)" % root_dir.path_join("frontend.json"))
		return
	venues = (JSON.parse_string(f.get_as_text()) as Dictionary).get("venues", [])
	_font = _sys_font(["Helvetica Neue", "Helvetica", "Arial"], 400, false)
	_font_bold = _sys_font(["Helvetica Neue", "Helvetica", "Arial"], 700, false)
	_font_cond = _sys_font(["Helvetica Neue Condensed", "Arial Narrow", "Bahnschrift Condensed", "Arial"], 700, true)
	set_anchors_preset(Control.PRESET_FULL_RECT)
	var start := OS.get_environment("FE_VENUE")
	sel = int(start) if start != "" else mini(22, venues.size() - 1)
	_scroll = sel
	get_viewport().size_changed.connect(queue_redraw)


static func _sys_font(names: Array, weight: int, condensed: bool) -> Font:
	var sf := SystemFont.new()
	sf.font_names = PackedStringArray(names)
	sf.font_weight = weight
	sf.font_stretch = 75 if condensed else 100
	sf.antialiasing = TextServer.FONT_ANTIALIASING_GRAY
	sf.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO
	return sf


func _tex(rel) -> Texture2D:
	if rel == null or String(rel) == "":
		return null
	var key := String(rel)
	if not _tex_cache.has(key):
		var img := Image.load_from_file(root_dir.path_join("tex").path_join(key))
		var t: Texture2D = null
		if img != null:
			img.generate_mipmaps()
			t = ImageTexture.create_from_image(img)
		_tex_cache[key] = t
	return _tex_cache[key]


func _unhandled_input(e: InputEvent) -> void:
	if e is InputEventKey and e.pressed and not e.echo:
		match e.keycode:
			KEY_RIGHT, KEY_D:
				move(1)
			KEY_LEFT, KEY_A:
				move(-1)
			KEY_ENTER, KEY_KP_ENTER, KEY_SPACE:
				_picked = String(venues[sel]["name"])
				print("pure_frontend: picked %s (%s)" % [_picked, venues[sel]["media"]])
				queue_redraw()
			KEY_ESCAPE:
				get_tree().quit()


func move(d: int) -> void:
	var n := clampi(sel + d, 0, venues.size() - 1)
	if n == sel:
		return
	sel = n
	var tw := create_tween()
	tw.tween_method(func(v): _scroll = v; queue_redraw(), _scroll, float(sel), SLIDE_S) \
			.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)


# ---- drawing, in the game's 1280 x 720 units (x scaled by the height; wider screens get more list) ----
var _s := 1.0
var _ox := 0.0


func _p(x: float, y: float) -> Vector2:
	return Vector2(_ox + x * _s, y * _s)


func _rect(x: float, y: float, w: float, h: float, c: Color) -> void:
	draw_rect(Rect2(_p(x, y), Vector2(w, h) * _s), c)


func _frame(x: float, y: float, w: float, h: float, c: Color, width: float) -> void:
	draw_rect(Rect2(_p(x, y), Vector2(w, h) * _s), c, false, maxf(1.0, width * _s))


func _hline(x0: float, x1: float, y: float, c: Color, wd := 1.0) -> void:
	_rect(x0, y, x1 - x0, wd, c)


func _vline(x: float, y0: float, y1: float, c: Color, wd := 1.0) -> void:
	_rect(x, y0, wd, y1 - y0, c)


func _text(t: String, x: float, y_centre: float, size: float, c: Color, font: Font, align := HORIZONTAL_ALIGNMENT_LEFT, width := -1.0) -> void:
	var fs := int(round(size * _s))
	var asc := font.get_ascent(fs)
	var desc := font.get_descent(fs)
	var base := _p(x, y_centre).y + (asc - desc) * 0.5
	var w := width * _s if width > 0 else -1.0
	var px := _p(x, 0).x
	if align == HORIZONTAL_ALIGNMENT_RIGHT and width < 0:
		px -= font.get_string_size(t, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
	draw_string(font, Vector2(px, base), t, align if width > 0 else HORIZONTAL_ALIGNMENT_LEFT, w, fs, c)


func _image(t: Texture2D, x: float, y: float, w: float, h: float, a := 1.0, fit := false) -> void:
	if t == null:
		return
	var r := Rect2(_p(x, y), Vector2(w, h) * _s)
	if fit:
		var ts := t.get_size()
		var k := minf(r.size.x / ts.x, r.size.y / ts.y)
		var sz := ts * k
		r = Rect2(r.position + (r.size - sz) * 0.5, sz)
	draw_texture_rect(t, r, false, Color(1, 1, 1, a))


func _draw() -> void:
	var vs := get_viewport_rect().size
	_s = vs.y / 720.0
	_ox = 0.0
	var right := vs.x / _s   # the screen's right edge in game units (1280 at 16:9)
	draw_rect(Rect2(Vector2.ZERO, vs), Color.WHITE)
	if venues.is_empty():
		return
	var v: Dictionary = venues[sel]
	# header: the grey band, its lines, the screen's title
	_rect(0, 0, right, 94, GREY_HEADER)
	_hline(86, right, 36, Color.WHITE)
	_hline(0, right, 86, GREY_BAR, 8)
	_text("ENVIRONMENT SELECT", 97, 70, 36, Color(0.93, 0.93, 0.93), _font_cond)
	# the venue's flag, place and name
	_image(_tex(v.get("flag")), 119, 106, 68, 48)
	_frame(118, 105, 70, 50, GREY_LINE, 1)
	_vline(220, 103, 156, GREY_LINE)
	_text(String(v["location"]), 234, 115, 16, REDWOOD, _font_bold)
	_text(String(v["name"]), 232, 143, 34, INK, _font_bold)
	_hline(86, right, 167, GREY_LINE)
	# the list: each item a column of SLOT units, the focused one at FOCUS_X; neighbours faded
	var first := int(floor(_scroll - FOCUS_X / SLOT)) - 1
	var last := int(ceil(_scroll + (right - FOCUS_X) / SLOT)) + 1
	for k in range(maxi(first, 0), mini(last, venues.size() - 1) + 1):
		var x := FOCUS_X + (k - _scroll) * SLOT
		if x + SLOT < 86 or x > right:
			continue
		var d := absf(k - _scroll)
		var a := lerpf(1.0, 0.3, clampf(d, 0.0, 1.0))
		_vline(x, 168, 199, GREY_LINE)
		var lt := _tex(venues[k].get("logo"))
		if lt != null:
			_image(lt, x + 15, 200, SLOT - 30, 120, a, true)
		else:
			_text(String(venues[k]["name"]), x, 240, 20, Color(INK, a), _font_bold, HORIZONTAL_ALIGNMENT_CENTER, SLOT)
			_text(String(venues[k]["location"]), x, 266, 15, Color(0.4, 0.4, 0.4, a), _font, HORIZONTAL_ALIGNMENT_CENTER, SLOT)
	# left pane (over the list's items that slide past it): its white column, the grey bar and the lines
	_rect(0, 94, 86, 626, Color.WHITE)
	_vline(74, 0, 720, Color(0.8, 0.8, 0.8))
	_vline(85, 0, 654, Color(0.8, 0.8, 0.8))
	_rect(75, 200, 10, 453, GREY_BAR)
	_hline(0, 86, 199, GREY_LINE)
	_hline(86, 90, 167, GREY_LINE)
	# the reticle round the focused item (it stays put; the list slides under it)
	_frame(FOCUS_X + 1.5, 168.5, SLOT - 3, 183, YELLOW, 3)
	# the arrows, their bars, the list's bottom line
	var can_l := sel > 0
	var can_r := sel < venues.size() - 1
	_text("«", 102, 330, 36, Color(0.45, 0.45, 0.45, 1.0 if can_l else 0.25), _font_bold)
	_text("»", 1163 + (right - 1280), 330, 36, Color(0.45, 0.45, 0.45, 1.0 if can_r else 0.25), _font_bold)
	_rect(101, 348, 36, 4, GREY_LINE)
	_rect(1160 + (right - 1280), 348, 36, 4, GREY_LINE)
	_hline(101, 1196 + (right - 1280), 352, GREY_LINE)
	# layouts: "tracks  N", the picture
	var lays: Array = v.get("layouts", [])
	_text("tracks", 515, 380, 16, INK, _font, HORIZONTAL_ALIGNMENT_RIGHT)
	var tri := PackedVector2Array([_p(528, 373), _p(535, 380), _p(528, 387)])
	draw_colored_polygon(tri, Color(0.45, 0.45, 0.45))
	_text(str(lays.size()), 547, 383, 34, INK, _font_bold)
	_hline(351, 530, 410, GREY_LINE)
	_vline(530, 352, 410, GREY_LINE)
	_frame(530, 410, 508, 168, GREY_LINE, 1)
	_image(_tex(v.get("picture")), 534, 414, 500, 160)
	# the layouts' names and lengths, beside the picture (the game shows them on the next screen)
	var y := 430.0
	for l in lays:
		_text(String(l["name"]), 1056, y, 15, INK, _font_bold)
		_text("%.2f km  ·  %d laps" % [float(l["length"]) / 1000.0, int(l["laps"])], 1056, y + 18, 13, Color(0.4, 0.4, 0.4), _font)
		y += 44.0
	# footer: the help bar
	_hline(74, right, 653, GREY_LINE)
	_rect(74, 654, right - 74, 66, Color.WHITE)
	_vline(74, 654, 720, Color(0.8, 0.8, 0.8))
	_image(_tex("ui4/a_button_f3.png"), 93, 656, 30, 30)
	_text("SELECT", 128, 672, 17, Color(0.45, 0.45, 0.45), _font_cond)
	_vline(187, 654, 684, GREY_LINE)
	_image(_tex("ui4/b_button_f3.png"), 195, 656, 30, 30)
	_text("BACK", 230, 672, 17, Color(0.45, 0.45, 0.45), _font_cond)
	if _picked != "":
		_text("picked: " + _picked, 300, 672, 17, REDWOOD, _font_bold)
