// The sea (2026-12-01; world_view.gd puts it on the scene's fm3_water materials, FM3_SEA_SHADER=0: Godot's lit
// material). OCEAN_ANIM_NORM_REFL_5 disassembled: the colour is its CubeMap (a pale cyan snapshot of the
// surroundings) looked up by the view reflected off two scrolling copies of NormalMapA, plus the sun's specular.
// Here: a base colour mixed towards the reflected colour by the Fresnel term of the wave normals (so the waves show as
// the reflection's brightness changing), plus the sun's glint; unlit, in gamma space like the track's own shaders.
shader_type spatial;
render_mode unshaded, cull_disabled, blend_mix, depth_draw_opaque;

uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec3 base_col = vec3(0.30, 0.52, 0.54);  // (gamma; looking straight down)
uniform vec3 refl_col = vec3(0.62, 0.80, 0.82);  // (gamma; the cube snapshot's pale cyan)
uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);  // towards the sun, world space
uniform vec3 sun_col = vec3(1.0, 0.98, 0.94);
uniform float tile = 30.0;  // metres per normal-map tile (6: from the road the mips average the waves flat)
uniform float wave = 1.5;  // the normals' slope scale
uniform float refl_k = 1.5;  // (30 / 1.5 / 1.5 fitted: AmalfiGP's sea from the live camera (115, 158, 163), std 35-46,
// the game's (116, 154, 157), std 36-50; the old lit material's std 27-40, no waves seen)
uniform float spec_k = 0.8;
uniform float spec_pow = 180.0;
uniform float alpha = 0.97;
uniform vec2 flow1 = vec2(0.011, 0.007);
uniform vec2 flow2 = vec2(-0.008, 0.013);
uniform int debug_out = 0;  // (1: the first normal sample as colour; FM3_SEA_DEBUG)

varying vec3 wpos;

vec3 to_linear(vec3 c) {
	c = clamp(c, 0.0, 1.0);
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 uv = wpos.xz / tile;
	vec2 n1 = texture(normal_tex, uv + TIME * flow1).rg * 2.0 - 1.0;
	vec2 n2 = texture(normal_tex, uv * 1.7 + TIME * flow2).rg * 2.0 - 1.0;
	vec2 d = (n1 + n2) * wave;
	vec3 nw = normalize(vec3(d.x, 1.0, d.y));
	vec3 v = normalize(CAMERA_POSITION_WORLD - wpos);
	float f = 0.04 + 0.96 * pow(1.0 - clamp(dot(nw, v), 0.0, 1.0), 5.0);
	vec3 r = reflect(-v, nw);
	vec3 c = mix(base_col, refl_col, clamp(f * refl_k, 0.0, 1.0));
	c += sun_col * spec_k * pow(max(dot(r, normalize(sun_dir)), 0.0), spec_pow);
	if (debug_out == 1) {
		c = vec3(n1 * 0.5 + 0.5, 0.0);
	}
	ALBEDO = to_linear(c);
	ALPHA = alpha;
}
