extends RefCounted
# The road's asphalt as the game draws it (2026-12-14; tools/fm3_road.py has the story and the numbers): its own grey copy of the
# track's one flagged grain texture, streaked along the way the car goes the faster it is, with mips of one sample each. Made on the GPU
# here too: 64 angles' strips once (a few a frame), then the picture whenever speed or direction change (the game: every third frame).
# Everything that uses the picture gets this texture instead (world_view.gd _load_tex). FM3_ROADTEX=0: the file's picture;
# FM3_ROADTEX_SPEED=<m/s>: streaks of a fixed speed (tests, frozen pictures).

const ANGLES := 64
const STRIP := """#version 450
layout(local_size_x = 32, local_size_y = 8) in;
layout(set = 0, binding = 0) uniform sampler2D src;
layout(set = 0, binding = 1, rgba8) uniform writeonly image2DArray luma;
layout(set = 0, binding = 2, rgba8) uniform writeonly image2DArray gloss;
layout(push_constant, std430) uniform P { vec4 amount; vec4 contrast; float bright; float dark; float thr; int first; } k;
void main() {
	ivec3 at = ivec3(gl_GlobalInvocationID) + ivec3(0, 0, k.first);
	float a = float(at.z) * 3.14159265 / 64.0;
	vec2 dir = vec2(cos(a), sin(a));
	vec2 q = (vec2(at.xy) + 0.5) / vec2(32.0, 512.0) - 0.5;
	vec2 p = 0.5 + 1.41421356 * vec2(q.x * dir.x - q.y * dir.y, q.x * dir.y + q.y * dir.x);
	int n = int(float(min(textureSize(src, 0).x, textureSize(src, 0).y)) * 1.41421356);
	vec3 ls = vec3(0.0), ln = vec3(1.0), lx = vec3(0.0), gs = vec3(0.0), gn = vec3(1.0), gx = vec3(0.0);
	for (int i = 0; i < n; i++) {
		float f = 2.0 * float(i) / float(n - 1) - 1.0;
		vec3 l, g;
		for (int c = 0; c < 3; c++) {
			vec4 t = textureLod(src, p + dir * (k.amount[c] * f), 0.0);
			l[c] = dot(t.rgb, vec3(0.2126, 0.7152, 0.0722));
			g[c] = t.a;
		}
		ls += l; ln = min(ln, l); lx = max(lx, l);
		gs += g; gn = min(gn, g); gx = max(gx, g);
	}
	ls /= float(n);
	gs /= float(n);
	ls += k.contrast.rgb * mix(k.dark * (ln - ls), k.bright * (lx - ls), greaterThanEqual(ls, vec3(k.thr)));
	gs += k.contrast.rgb * mix(k.dark * (gn - gs), k.bright * (gx - gs), greaterThanEqual(gs, vec3(k.thr)));
	imageStore(luma, at, vec4(ls, 1.0));
	imageStore(gloss, at, vec4(gs, 1.0));
}
"""
const MIX := """#version 450
layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 0) uniform sampler2D src;
layout(set = 0, binding = 1) uniform sampler2DArray luma;
layout(set = 0, binding = 2) uniform sampler2DArray gloss;
layout(set = 0, binding = 3, rgba8) uniform writeonly image2D dst;
layout(push_constant, std430) uniform P { vec4 weight; float angle; float pad0; float pad1; float pad2; } k;
vec2 strip(vec2 uv, int l) {
	float a = float(l) * 3.14159265 / 64.0;
	vec2 d = (uv - 0.5) * 0.70710678;
	vec3 q = vec3(0.5 + vec2(d.x * cos(a) + d.y * sin(a), d.y * cos(a) - d.x * sin(a)), float(l));
	return vec2(dot(textureLod(luma, q, 0.0).rgb, k.weight.xyz), dot(textureLod(gloss, q, 0.0).rgb, k.weight.xyz));
}
vec2 at(ivec2 p, ivec2 n) {  // (one texel of the full picture: grey, gloss)
	vec4 t = texelFetch(src, p & (n - 1), 0);
	vec2 o = vec2(dot(t.rgb, vec3(0.2126, 0.7152, 0.0722)), t.a) * k.weight.w;
	if (k.weight.w < 0.9999) {
		vec2 uv = (vec2(p) + 0.5) / vec2(n);
		float f = k.angle * 64.0 / 3.14159265;
		int l = int(f);
		o += mix(strip(uv, l % 64), strip(uv, (l + 1) % 64), fract(f));
	}
	return o;
}
void main() {
	ivec2 n = textureSize(src, 0), m = imageSize(dst), p = ivec2(gl_GlobalInvocationID.xy);
	if (any(greaterThanEqual(p, m))) {
		return;
	}
	vec2 c;
	if (m.x >= n.x) {
		c = at(p, n);
	} else {  // (a mip: one bilinear sample of the full picture at the texel's centre = the four texels round it)
		ivec2 q = (2 * p + 1) * n / (2 * m);
		c = 0.25 * (at(q, n) + at(q - ivec2(1, 0), n) + at(q - ivec2(0, 1), n) + at(q - ivec2(1, 1), n));
	}
	imageStore(dst, p, vec4(c.xxx, c.y));
}
"""

var texture: Texture2DRD = null
var _set := {}
var _rd: RenderingDevice = null
var _size := Vector2i(512, 512)
var _mips := 1
var _src: RID
var _dst: RID
var _luma: RID
var _gloss: RID
var _pipes := {}
var _usets := []
var _strip_set: RID
var _next := 0  # the next angle's strips
var _last := Vector2(-1.0, 0.0)  # s, angle of the picture as it is
var _at := 0  # (when the picture was last made, us)
var _free := []


# The picture's file (its image, uncompressed inside) and the track's values ("RoadTex" in <scene>_track.json).
func setup(img: Image, values: Dictionary) -> bool:
	_rd = RenderingServer.get_rendering_device()
	if _rd == null or img == null:
		return false
	_set = values
	img = img.duplicate()
	if img.is_compressed() and img.decompress() != OK:
		return false
	img.clear_mipmaps()
	img.convert(Image.FORMAT_RGBA8)
	_size = img.get_size()
	if _size.x != nearest_po2(_size.x) or _size.y != nearest_po2(_size.y):
		return false
	_mips = int(log(float(maxi(_size.x, _size.y))) / log(2.0) + 0.5) + 1
	RenderingServer.call_on_render_thread(_create.bind(img.get_data()))
	RenderingServer.force_sync()
	if not _dst.is_valid():
		return false
	texture = Texture2DRD.new()
	texture.texture_rd_rid = _dst
	return true


func _tex(w: int, h: int, layers: int, mips: int, usage: int, data := []) -> RID:
	var f := RDTextureFormat.new()
	f.format = RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM
	f.width = w
	f.height = h
	f.array_layers = layers
	f.texture_type = RenderingDevice.TEXTURE_TYPE_2D_ARRAY if layers > 1 else RenderingDevice.TEXTURE_TYPE_2D
	f.mipmaps = mips
	f.usage_bits = usage | RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
	f.add_shareable_format(RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM)
	f.add_shareable_format(RenderingDevice.DATA_FORMAT_R8G8B8A8_SRGB)
	var r := _rd.texture_create(f, RDTextureView.new(), data)
	_free.append(r)
	return r


func _pipe(name: String, code: String) -> bool:
	var s := RDShaderSource.new()
	s.source_compute = code
	var sp := _rd.shader_compile_spirv_from_source(s)
	if sp == null or sp.compile_error_compute != "":
		print("world_view: the road's texture: ", sp.compile_error_compute if sp != null else "no compiler")
		return false
	var sh := _rd.shader_create_from_spirv(sp)
	_pipes[name] = [sh, _rd.compute_pipeline_create(sh)]
	_free.append(sh)
	return true


func _u(binding: int, type: int, ids: Array) -> RDUniform:
	var u := RDUniform.new()
	u.binding = binding
	u.uniform_type = type
	for i in ids:
		u.add_id(i)
	return u


func _create(data: PackedByteArray) -> void:
	var st := RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
	if not _pipe("strip", STRIP) or not _pipe("mix", MIX):
		return
	_src = _tex(_size.x, _size.y, 1, 1, RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT, [data])
	_luma = _tex(32, 512, ANGLES, 1, st)
	_gloss = _tex(32, 512, ANGLES, 1, st)
	var d := _tex(_size.x, _size.y, 1, _mips, st)
	var rep := RDSamplerState.new()
	rep.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	rep.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	rep.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
	rep.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
	var s0 := _rd.sampler_create(rep)
	rep.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	rep.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	var s1 := _rd.sampler_create(rep)
	_free.append_array([s0, s1])
	var ws := RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
	_strip_set = _rd.uniform_set_create([_u(0, ws, [s0, _src]), _u(1, RenderingDevice.UNIFORM_TYPE_IMAGE, [_luma]),
		_u(2, RenderingDevice.UNIFORM_TYPE_IMAGE, [_gloss])], _pipes["strip"][0], 0)
	for m in _mips:
		var v := _rd.texture_create_shared_from_slice(RDTextureView.new(), d, 0, m)
		_usets.append(_rd.uniform_set_create([_u(0, ws, [s0, _src]), _u(1, ws, [s1, _luma]), _u(2, ws, [s1, _gloss]),
			_u(3, RenderingDevice.UNIFORM_TYPE_IMAGE, [v])], _pipes["mix"][0], 0))
	_dst = d
	_mix(Vector4(0.0, 0.0, 0.0, 1.0), 0.0)


func _strips(first: int, n: int) -> void:
	var a: Array = _set["amount"]
	var c: Array = _set["contrast"]
	var pc := PackedFloat32Array([a[0], a[1], a[2], 0.0, c[0], c[1], c[2], 0.0, _set["bright"], _set["dark"], _set["threshold"]]).to_byte_array()
	pc.append_array(PackedInt32Array([first]).to_byte_array())
	var cl := _rd.compute_list_begin()
	_rd.compute_list_bind_compute_pipeline(cl, _pipes["strip"][1])
	_rd.compute_list_bind_uniform_set(cl, _strip_set, 0)
	_rd.compute_list_set_push_constant(cl, pc, pc.size())
	_rd.compute_list_dispatch(cl, 1, 64, n)
	_rd.compute_list_end()


func _mix(w: Vector4, angle: float) -> void:
	var pc := PackedFloat32Array([w.x, w.y, w.z, w.w, angle, 0.0, 0.0, 0.0]).to_byte_array()
	var cl := _rd.compute_list_begin()
	_rd.compute_list_bind_compute_pipeline(cl, _pipes["mix"][1])
	for m in _mips:
		_rd.compute_list_bind_uniform_set(cl, _usets[m], 0)
		_rd.compute_list_set_push_constant(cl, pc, pc.size())
		_rd.compute_list_dispatch(cl, maxi(1, (_size.x >> m) + 7 >> 3), maxi(1, (_size.y >> m) + 7 >> 3), 1)
	_rd.compute_list_end()


# Once a frame: the player's car's velocity (the game's world, m/s).
func update(v: Vector3) -> void:
	if texture == null:
		return
	if _next < ANGLES:
		RenderingServer.call_on_render_thread(_strips.bind(_next, 4))
		_next += 4
		return
	var s := minf(v.length_squared() * 2.2369 / maxf(float(_set["mph"]) * float(_set["mph"]), 1.0), 1.0)
	var a := fposmod(atan2(v.z, v.x), PI)  # (the grain lies on the game's x and z)
	if absf(s - _last.x) < 0.004 and (s < 0.004 or absf(angle_difference(a * 2.0, _last.y * 2.0)) < 0.005):
		return
	# (at most 60 times a second; the game every third frame)
	var now := Time.get_ticks_usec()
	if now - _at < 16000:
		return
	_at = now
	_last = Vector2(s, a)
	RenderingServer.call_on_render_thread(_mix.bind(Vector4(maxf(1.0 - 3.0 * absf(s - 1.0 / 3.0), 0.0), maxf(1.0 - 3.0 * absf(s - 2.0 / 3.0), 0.0),
		maxf(1.0 - 3.0 * absf(s - 1.0), 0.0), maxf(1.0 - 3.0 * s, 0.0)), a))


func free_all() -> void:
	texture = null
	var rd := _rd
	var l := _free
	_free = []
	RenderingServer.call_on_render_thread(func(): 
		for i in range(l.size() - 1, -1, -1):
			if (l[i] as RID).is_valid():
				rd.free_rid(l[i]))
