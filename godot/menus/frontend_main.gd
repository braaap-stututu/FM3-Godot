extends SceneTree
## Starts the Godot front end (frontend.gd): godot --path frame-ir/godot -s res://menus/frontend_main.gd

func _init() -> void:
	var n := Node3D.new()
	n.set_script(load("res://menus/frontend.gd"))
	root.add_child(n)
