extends SceneTree
# Compiles the viewer's car / cockpit / track shaders on the GPU (2026-12-01): one sphere per shader in view for a few
# frames, then quits; compile errors land in the log. Run through tools\bg_run.ps1 (needs a GPU, not --headless):
#   Godot_v4.7.2-stable_win64.exe --path frame-ir\godot -s res://viewer/shader_check.gd

const SHADERS := ["fm3_carpaint", "fm3_carsolid", "fm3_cockpit_prt", "fm3_cockpit", "fm3_blend", "fm3_baked",
	"fm3_carglass", "fm3_crowd", "fm3_water", "fm3_blend_alpha", "fm3_baked_cut", "fm3_glass", "fm3_glass_opac", "fm3_dynlit", "fm3_dynlit_cut", "fm3_sky", "fm3_sunflare"]
var _n := 0


func _init() -> void:
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.position = Vector3(0, 0, 6)
	var sun := DirectionalLight3D.new()
	sun.shadow_enabled = true
	root.add_child(sun)
	var x := -float(SHADERS.size())
	for nm in SHADERS:
		var path := "res://viewer/%s.gdshader" % nm
		if not ResourceLoader.exists(path):
			continue
		var mi := MeshInstance3D.new()
		mi.mesh = SphereMesh.new()
		var sm := ShaderMaterial.new()
		sm.shader = load(path)
		mi.material_override = sm
		mi.position = Vector3(x, 0, 0)
		x += 2.0
		root.add_child(mi)
		mi.set_instance_shader_parameter("track_shade", 0.5)
	print("shader_check: %d shaders in view" % SHADERS.size())


func _process(_d: float) -> bool:
	_n += 1
	if _n == 10:
		print("shader_check: done")
		quit(0)
	return false
