extends RefCounted
# The track's loose objects moved as the game moves them (2026-12-13): cones, brake markers, barriers, poles: every type of
# the game's CollObjects.xml. The stream's "FM3O" datagrams (FM3-ReGPU live_camera.cpp SendProps, tools/live_props.py) give
# each moved object its starting pose and its pose now; <scene>_props.json (tools/fm3_track_export.py) says which copy of
# which mesh it is. An object at rest stays in its type's one mesh (one draw for all); when it first moves, its copy leaves
# that mesh and becomes a node of its own. Positions are interpolated on the same clock as the cars. FM3_PROPS_MOVE=0 off.

var _view  # (world_view.gd)
var _json := {}  # layout -> [per object: [[mesh name, copy], ...]]
var _json_for := ""
var _scene_id := 0
var _layout := -1
var _nodes := {}  # mesh name -> MeshInstance3D
var _arrays := {}  # mesh name -> {arrays, n (vertices a copy), ni (indices a copy), mesh (the original)}
var _moved := {}  # object -> {nodes: [MeshInstance3D], keys: [[t, Transform3D], ...]}
var _in_full := {}
var _warned := false
var count := 0  # (objects moved so far, for the log)


func _init(view) -> void:
	_view = view


func _reset(scene: Node) -> void:
	for o in _moved.values():
		for n in o["nodes"]:
			if is_instance_valid(n):
				(n as Node).queue_free()
	_moved.clear()
	for k in _arrays:
		if _nodes.has(k) and is_instance_valid(_nodes[k]):
			(_nodes[k] as MeshInstance3D).mesh = _arrays[k]["mesh"]
	_arrays.clear()
	_nodes.clear()
	_in_full.clear()
	_scene_id = scene.get_instance_id() if scene != null else 0
	_layout = int(_view._layout)
	if scene == null:
		return
	var f: String = String(_view._gltf_path).get_basename() + "_props.json"
	if f != _json_for:
		_json_for = f
		_json = {}
		if FileAccess.file_exists(f):
			var j = JSON.parse_string(FileAccess.get_file_as_string(f))
			if j is Dictionary:
				_json = j
	for n in scene.find_children("prop_*", "MeshInstance3D", true, false):
		var nm := String(n.name)
		var cut := nm.rfind("__")
		_nodes[nm.substr(0, cut) if cut > 0 else nm] = n


static func _pose(b: PackedByteArray, o: int, s: Vector3) -> Transform3D:
	var r := []
	for k in 4:
		r.append(Vector3(b.decode_float(o + 12 * k), b.decode_float(o + 4 + 12 * k), b.decode_float(o + 8 + 12 * k)) * s)
	return Transform3D(Basis(r[1], r[2], r[3]), r[0])


func packet(b: PackedByteArray, t: float, frame_dt: float, axes: PackedFloat32Array) -> void:
	var scene: Node = _view._scene
	if scene == null or not is_instance_valid(scene):
		return
	if scene.get_instance_id() != _scene_id or int(_view._layout) != _layout:
		_reset(scene)
	var flags := int(b.decode_u32(20))
	if flags & 1:
		_in_full = {}
	var s := Vector3(axes[0], axes[1], axes[2])
	var fresh := []
	for i in int(b.decode_u32(16)):
		var o := 32 + 104 * i
		var ix := int(b.decode_u32(o))
		_in_full[ix] = true
		var d := _pose(b, o + 56, s) * _pose(b, o + 8, s).affine_inverse()
		d.basis = d.basis.orthonormalized()
		if not _moved.has(ix):
			_moved[ix] = {"nodes": [], "keys": [[t - frame_dt, Transform3D.IDENTITY]]}
			fresh.append(ix)
		var keys: Array = _moved[ix]["keys"]
		if t - float(keys[-1][0]) > 3.0 * frame_dt:  # (it lay still: from there on only now)
			keys.append([t - frame_dt, keys[-1][1]])
		if t > float(keys[-1][0]):
			keys.append([t, d])
		else:
			keys[-1][1] = d
		while keys.size() > 64:
			keys.pop_front()
	if flags & 2:
		for ix in _moved:  # (back where it started: a race started again)
			if not _in_full.has(ix):
				_moved[ix]["keys"] = [[t, Transform3D.IDENTITY]]
	if not fresh.is_empty():
		_take_out(fresh, scene)


# These objects' copies out of their meshes, each a node of its own.
func _take_out(ixs: Array, scene: Node) -> void:
	var rows: Array = _json.get(str(_layout if _layout >= 0 else 0), [])
	if rows.is_empty():
		if not _warned:
			_warned = true
			print("world_view: loose objects: no %s for layout %d: they stay where they started" % [_json_for.get_file(), _layout])
		return
	var touched := {}
	for ix in ixs:
		if int(ix) >= rows.size():
			continue
		for e in rows[int(ix)]:
			var nm: String = e[0]
			var copy := int(e[1])
			var mi := _nodes.get(nm) as MeshInstance3D
			if mi == null or mi.mesh == null:
				continue
			if not _arrays.has(nm):
				var a0: Array = mi.mesh.surface_get_arrays(0)
				var total := 0
				for r in rows:
					for q in r:
						total += int(q[0] == nm)
				var nv := (a0[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
				var ni := (a0[Mesh.ARRAY_INDEX] as PackedInt32Array).size()
				if total == 0 or nv % total != 0 or ni % total != 0:
					print("world_view: loose objects: %s: %d vertices, %d indices are not %d copies" % [nm, nv, ni, total])
					_nodes.erase(nm)
					continue
				@warning_ignore("integer_division")
				_arrays[nm] = {"arrays": a0, "n": nv / total, "ni": ni / total, "mesh": mi.mesh}
			var st: Dictionary = _arrays[nm]
			var src: Array = st["arrays"]
			var n: int = st["n"]
			var ni_: int = st["ni"]
			var part := []
			part.resize(Mesh.ARRAY_MAX)
			var v := (src[Mesh.ARRAY_VERTEX] as PackedVector3Array).slice(copy * n, (copy + 1) * n)
			part[Mesh.ARRAY_VERTEX] = v
			for k in [Mesh.ARRAY_NORMAL, Mesh.ARRAY_TEX_UV, Mesh.ARRAY_COLOR]:
				if src[k] != null:
					part[k] = src[k].slice(copy * n, (copy + 1) * n)
			var idx := (src[Mesh.ARRAY_INDEX] as PackedInt32Array).slice(copy * ni_, (copy + 1) * ni_)
			for k in idx.size():
				idx[k] -= copy * n
			part[Mesh.ARRAY_INDEX] = idx
			var am := ArrayMesh.new()
			am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, part)
			var node := MeshInstance3D.new()
			node.name = "loose_%d_%s" % [ix, nm]
			node.mesh = am
			node.material_override = mi.get_active_material(0)
			node.cast_shadow = mi.cast_shadow
			node.layers = mi.layers
			scene.add_child(node)
			_moved[ix]["nodes"].append(node)
			# its triangles in the shared mesh: all on its first vertex, nothing drawn
			var ia: PackedInt32Array = src[Mesh.ARRAY_INDEX]
			for k in range(copy * ni_, (copy + 1) * ni_):
				ia[k] = copy * n
			src[Mesh.ARRAY_INDEX] = ia
			touched[nm] = true
	for nm in touched:
		var m := ArrayMesh.new()
		m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _arrays[nm]["arrays"])
		m.surface_set_material(0, (_nodes[nm] as MeshInstance3D).mesh.surface_get_material(0))
		var am_ := (_nodes[nm] as MeshInstance3D).get_active_material(0)
		(_nodes[nm] as MeshInstance3D).mesh = m
		(_nodes[nm] as MeshInstance3D).set_surface_override_material(0, am_)
	count += ixs.size()
	print("world_view: loose objects: %d moved by now" % _moved.size())


# Every moved object where it was at game time t (INF: the newest).
func show(t: float) -> void:
	for o in _moved.values():
		if (o["nodes"] as Array).is_empty():
			continue
		var keys: Array = o["keys"]
		var i := keys.size() - 1
		while i > 0 and float(keys[i][0]) > t:
			i -= 1
		var d: Transform3D = keys[i][1]
		if i + 1 < keys.size() and t != INF and t > float(keys[i][0]):
			d = d.interpolate_with(keys[i + 1][1], clampf((t - float(keys[i][0])) / maxf(1e-6, float(keys[i + 1][0]) - float(keys[i][0])), 0.0, 1.0))
		if o.get("at") == d:
			continue
		o["at"] = d
		for n in o["nodes"]:
			(n as Node3D).transform = d
