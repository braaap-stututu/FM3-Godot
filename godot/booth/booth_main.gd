extends SceneTree
## Starts the paint and vinyl booth (booth.gd): godot --path frame-ir/godot -s res://booth/booth_main.gd -- --car <name>

func _init() -> void:
	var n := Node3D.new()
	n.set_script(load("res://booth/booth.gd"))
	root.add_child(n)
