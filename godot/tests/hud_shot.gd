extends SceneTree
# (2026-12-04) The race HUD with sample values, offline: a picture to check its fonts / layout without the game.
#   Godot_v4.7.2-stable_win64.exe --path frame-ir/godot -s res://tests/hud_shot.gd -- <out.png> [WxH]
# (FM3_HUD_GAME_FONTS=0: the stand-in fonts, for an A/B)

func _initialize() -> void:
	var args := Array(OS.get_cmdline_user_args())
	var out: String = args[0] if args.size() > 0 else "user://hud_shot.png"
	var sz := Vector2i(2560, 1440)
	if args.size() > 1 and String(args[1]).contains("x"):
		var p := String(args[1]).split("x")
		sz = Vector2i(int(p[0]), int(p[1]))
	root.size = sz
	var bg := ColorRect.new()
	bg.color = Color(0.35, 0.38, 0.42)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.add_child(bg)
	var layer := CanvasLayer.new()
	var hud: Control = load("res://viewer/fm3_hud.gd").new()
	layer.add_child(hud)
	root.add_child(layer)
	await process_frame
	hud.feed({"speed": 41.7, "rpm": 6200.0, "redline": 8000.0, "gear": 3, "place": 4, "lap": 1, "total_laps": 3,
		"race_time": 72.105, "lap_time": 12.345, "last_lap": 59.76, "best_lap": 59.76, "cars": {0: Vector2(0, 0)}, "player": 0})
	for i in 4:
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png(out)
	print("hud_shot: ", out)
	quit()
