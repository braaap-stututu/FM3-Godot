extends RefCounted
## Vinyls baked into a car's own textures (2026-12-18, the user: "do the vinyl baked into texture thing"; BOOTH.md).
## The booth's vinyls are boxes in car space (a point, the surface normal, a size, a turn). Projected as Decals they
## also marked whatever else passed through the box (another car, the road, an inner panel). Baked, each vinyl lives in
## the texture space (UV0) of the parts it covers: a part is drawn flattened into its UV layout on the GPU
## (vinyl_bake.gdshader), each texel takes the vinyls that hold its car-space point and face its way, the seams are
## closed (vinyl_dilate.gdshader), and the result is laid over the part's own material (vinyl_layer.gdshader as the
## part's material_overlay: paint, FM4 materials, chrome alike). One layer per texture group: the parts that sit on one
## texture atlas share its UV space (the paint's nodamage, the interior, ...); parts without a texture get their own.
## Limit: where a car maps its left and right sides to the same texels (8-11 % of an FM3 body's paint texture, 0.3 % of
## the FM4 599 GTO's), a vinyl on one side shows on the other there too. Load with preload(); static.

const BAKE := preload("res://viewer/vinyl_bake.gdshader")
const DILATE := preload("res://viewer/vinyl_dilate.gdshader")
const LAYER := preload("res://viewer/vinyl_layer.gdshader")
const MAX_VINYLS := 64
const VIN_SIZE := 256


## A vinyl's box in car space (unit box: x / z across the vinyl, y along the normal): the booth's Decal set-up, with a
## depth that follows the vinyl's size (a bigger vinyl over a curved panel needs more) but stays thin.
static func box_of(v: Dictionary) -> Transform3D:
	var p: Array = v["pos"]
	var nn: Array = v["normal"]
	var n := Vector3(float(nn[0]), float(nn[1]), float(nn[2])).normalized()
	var ref := Vector3.UP if absf(n.dot(Vector3.UP)) < 0.95 else Vector3.FORWARD
	var x := ref.cross(n).normalized()
	var z := x.cross(n).normalized()
	var b := Basis(x, n, z) * Basis(Vector3.UP, deg_to_rad(float(v["rot"])))
	var s := float(v["size"])
	var depth := clampf(s * 0.35, 0.03, 0.25)
	b = b.scaled_local(Vector3(s, depth, s))
	return Transform3D(b, Vector3(float(p[0]), float(p[1]), float(p[2])))


static func _vinyl_image(dir_: String, name_: String) -> Image:
	var img := Image.load_from_file(dir_.path_join(name_ + ".png"))
	if img == null:
		img = Image.create(VIN_SIZE, VIN_SIZE, false, Image.FORMAT_RGBA8)
	img.convert(Image.FORMAT_RGBA8)
	if img.get_width() != VIN_SIZE or img.get_height() != VIN_SIZE:
		img.resize(VIN_SIZE, VIN_SIZE, Image.INTERPOLATE_BILINEAR)
	img.generate_mipmaps()
	return img


## The parts a set of vinyls touches (their car-space bounds meet a vinyl's box), grouped by the texture they sit on.
## group_of(mi) -> String: the texture group key ("" = the part's own group).
static func targets(car_root: Node3D, meshes: Array, vinyls: Array, group_of: Callable) -> Dictionary:
	var boxes := []
	for v in vinyls:
		var t := box_of(v)
		boxes.append(t * AABB(Vector3(-0.5, -0.5, -0.5), Vector3.ONE))
	var inv := car_root.global_transform.affine_inverse()
	var groups := {}
	for mi in meshes:
		var m3 := mi as MeshInstance3D
		if m3 == null or m3.mesh == null or not m3.is_visible_in_tree():
			continue
		var bb: AABB = (inv * m3.global_transform) * m3.get_aabb()
		var hit := false
		for b in boxes:
			if bb.grow(0.01).intersects(b):
				hit = true
				break
		if not hit:
			continue
		var key := String(group_of.call(m3))
		if key == "":
			key = "part:" + String(m3.name)
		if not groups.has(key):
			groups[key] = []
		groups[key].append(m3)
	return groups


## Bakes every group: [{"key", "image" (straight RGBA, mipmaps), "meshes": [names]}]. host: a node in the tree for the
## off-screen viewports; res: the layer's size (texels).
static func bake(host: Node, car_root: Node3D, groups: Dictionary, vinyls: Array, vinyl_dir: String, res := 2048) -> Array:
	var out := []
	if vinyls.is_empty() or groups.is_empty():
		return out
	var vs: Array = vinyls.slice(0, MAX_VINYLS)
	if vinyls.size() > MAX_VINYLS:
		push_warning("vinyl_bake: %d vinyls, the first %d baked" % [vinyls.size(), MAX_VINYLS])
	# the vinyls' shapes as one texture array (each name once)
	var names := []
	for v in vs:
		if not names.has(String(v["vinyl"])):
			names.append(String(v["vinyl"]))
	var imgs: Array[Image] = []
	for n in names:
		imgs.append(_vinyl_image(vinyl_dir, n))
	var arr := Texture2DArray.new()
	arr.create_from_images(imgs)
	var bx := PackedVector4Array()
	var by := PackedVector4Array()
	var bz := PackedVector4Array()
	var nr := PackedVector4Array()
	var cl := PackedVector4Array()
	for i in MAX_VINYLS:
		if i < vs.size():
			var v: Dictionary = vs[i]
			var inv := box_of(v).affine_inverse()
			# rows of the 3 x 4 affine (car space -> unit box)
			bx.append(Vector4(inv.basis.x.x, inv.basis.y.x, inv.basis.z.x, inv.origin.x))
			by.append(Vector4(inv.basis.x.y, inv.basis.y.y, inv.basis.z.y, inv.origin.y))
			bz.append(Vector4(inv.basis.x.z, inv.basis.y.z, inv.basis.z.z, inv.origin.z))
			var nn: Array = v["normal"]
			var n := Vector3(float(nn[0]), float(nn[1]), float(nn[2])).normalized()
			nr.append(Vector4(n.x, n.y, n.z, float(names.find(String(v["vinyl"])))))
			var c: Array = v.get("color", [1, 1, 1, 1])
			var col := Color(float(c[0]), float(c[1]), float(c[2])).srgb_to_linear()
			cl.append(Vector4(col.r, col.g, col.b, float(c[3]) if c.size() > 3 else 1.0))
		else:
			bx.append(Vector4.ZERO)
			by.append(Vector4.ZERO)
			bz.append(Vector4.ZERO)
			nr.append(Vector4.ZERO)
			cl.append(Vector4.ZERO)
	var car_inv := Projection(car_root.global_transform.affine_inverse())
	for key in groups:
		# (a part on no texture atlas has its own layer: smaller, it covers one part)
		var r_ := res if not String(key).begins_with("part:") else mini(res, 512)
		var vp := SubViewport.new()
		vp.size = Vector2i(r_, r_)
		vp.transparent_bg = true
		vp.own_world_3d = true
		vp.msaa_3d = Viewport.MSAA_DISABLED
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		host.add_child(vp)
		var cam := Camera3D.new()
		vp.add_child(cam)
		cam.current = true
		var m := ShaderMaterial.new()
		m.shader = BAKE
		m.set_shader_parameter("car_inv", car_inv)
		m.set_shader_parameter("count", vs.size())
		m.set_shader_parameter("bx", bx)
		m.set_shader_parameter("by", by)
		m.set_shader_parameter("bz", bz)
		m.set_shader_parameter("nrm", nr)
		m.set_shader_parameter("col", cl)
		m.set_shader_parameter("vin", arr)
		var mesh_names := []
		for mi in groups[key]:
			var src := mi as MeshInstance3D
			var b := MeshInstance3D.new()
			b.mesh = src.mesh
			b.material_override = m
			b.extra_cull_margin = 16384.0
			b.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			vp.add_child(b)
			b.global_transform = src.global_transform
			mesh_names.append(String(src.name))
		# the dilation pass: a 2D viewport over the baked one
		var vp2 := SubViewport.new()
		vp2.size = Vector2i(r_, r_)
		vp2.transparent_bg = true
		vp2.disable_3d = true
		vp2.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		host.add_child(vp2)
		var tr := TextureRect.new()
		tr.texture = vp.get_texture()
		tr.size = Vector2(r_, r_)
		var dm := ShaderMaterial.new()
		dm.shader = DILATE
		dm.set_shader_parameter("src", vp.get_texture())
		dm.set_shader_parameter("texel", 1.0 / float(r_))
		tr.material = dm
		vp2.add_child(tr)
		for f in 3:
			await RenderingServer.frame_post_draw
		var img := vp2.get_texture().get_image()
		img.convert(Image.FORMAT_RGBA8)
		if OS.get_environment("VINYL_BAKE_DEBUG") != "":
			var raw := vp.get_texture().get_image()
			print("vinyl_bake: %s  %d parts %s  raw used %s  dilated used %s" % [key, mesh_names.size(), str(mesh_names.slice(0, 3)), raw.get_used_rect(), img.get_used_rect()])
			img.save_png(OS.get_environment("VINYL_BAKE_DEBUG").path_join("layer_%s.png" % String(key).replace(":", "_")))
		vp.queue_free()
		vp2.queue_free()
		if img.is_invisible():
			continue
		img.generate_mipmaps()
		out.append({"key": key, "image": img, "meshes": mesh_names})
	return out


## The overlay material for a baked layer (an Image or a Texture2D).
static func layer_material(src) -> ShaderMaterial:
	var t: Texture2D = src if src is Texture2D else ImageTexture.create_from_image(src as Image)
	var m := ShaderMaterial.new()
	m.shader = LAYER
	m.set_shader_parameter("layer", t)
	m.render_priority = 1
	return m
