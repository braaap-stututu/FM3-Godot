extends SceneTree
## Offline check of a car's digital dash (anark_dash.gd):
##   godot --path godot -s res://menus/dash_render.gd -- <out/dashes> <car> <out.png> [speed m/s] [rpm] [gear]

const DashT = preload("res://menus/anark_dash.gd")

func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var root_dir := a[0]
	var car := a[1].to_lower()
	var d = DashT.create(root_dir.path_join("scenes/dash_%s.json" % car), root_dir.path_join("tex"))
	if d == null:
		print("dash_render: no dash for ", car)
		quit(1)
		return
	root.add_child(d)
	var speed := float(a[3]) if a.size() > 3 else 8.3
	var rpm := float(a[4]) if a.size() > 4 else 6500.0
	var gear := int(a[5]) if a.size() > 5 else 3
	for f in 30:
		d.update(speed, rpm, 9000.0, gear, 8, 8, 1, 2, 12.345, -1.0, -1.0)
		await process_frame
	await RenderingServer.frame_post_draw
	if OS.get_environment("ANARK_LIST") == "1":
		print(d.sc.list_visible())   # (dash units: 1280 x 720, the target is 512 x 288 = x 0.4)
	var img: Image = d.texture().get_image()
	img.save_png(a[2])
	print("dash_render: wrote ", a[2], " ", img.get_size())
	quit(0)
