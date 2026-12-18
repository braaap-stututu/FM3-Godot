extends SceneTree
## Starts the pure-Godot environment select (pure_frontend.gd).
##   godot --path frame-ir/godot -s res://menus/pure_frontend_main.gd [-- --shot <png> --steps N --size WxH]
## --shot renders offline: N steps right (each the full slide), then saves the picture and quits.

func _init() -> void:
	var args := OS.get_cmdline_user_args()
	var i := args.find("--size")
	if i >= 0:
		var wh := args[i + 1].split("x")
		root.size = Vector2i(int(wh[0]), int(wh[1]))
	var ui := Control.new()
	ui.set_script(load("res://menus/pure_frontend.gd"))
	root.add_child(ui)
	var shot := args.find("--shot")
	if shot < 0:
		return
	var steps := int(args[args.find("--steps") + 1]) if args.has("--steps") else 0
	await process_frame
	for k in steps:
		ui.move(1)
		await create_timer(0.35).timeout
	await create_timer(0.2).timeout
	await RenderingServer.frame_post_draw
	var img := root.get_texture().get_image()
	img.save_png(args[shot + 1])
	print("pure_frontend: wrote %s (%dx%d)" % [args[shot + 1], img.get_width(), img.get_height()])
	quit()
