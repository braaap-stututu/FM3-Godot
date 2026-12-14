// FM3's car light on a car's plain opaque parts (trim, plastic, grilles, badges, undercarriage; 2026-11-26): every car
// vertex shader in Media/Shaders/Cars/shaders_v11.fxobj carries the same SH constants as the paint's
// (shHemisphericalLightR/G/B c38-40, shDirectionalLightI c36), so the parts are lit like the paint without its reflection
// (fm3_carpaint.gdshader game_amb / game_sun, LIVE.md "The car paint's light, decoded"), in gamma space:
//   colour = albedo x (SHTop a + SHBottom b + SHDir x o2w x smoothstep(..) x max(shadow, 0.25)) [+ a small highlight]
// o2w = 0.375 + 0.541 n.l (measured on the paint), (a, b) = the vertex's baked sky pair (library UV2). Replaces Godot's
// lighting (a flat grey ambient and the sun) on these parts; world_view.gd FM3_CAR_SH=0: off. Wheels stay on Godot's
// lighting (FM3_CAR_SH_WHEELS=1 includes them; their rims are metal and take the old path anyway).
shader_type spatial;
render_mode cull_disabled, ambient_light_disabled, specular_disabled;

uniform sampler2D albedo_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;  // (raw: gamma)
uniform vec4 albedo_color = vec4(1.0);  // (sRGB, as the glTF's base colour shows)
uniform bool use_vertex_color = false;
uniform vec3 sh_top = vec3(0.33, 0.34, 0.36);
uniform vec3 sh_bottom = vec3(0.0);
uniform vec3 sh_dir = vec3(0.78, 0.76, 0.73);
uniform vec2 sun_sh = vec2(0.375, 0.541);
uniform float sh_transition = 0.5;
uniform float sh_transition_width = 0.3;
uniform float min_shadow = 0.25;
uniform float spec_amount = 0.0;  // (a sun highlight: SpecularAmount; 0 = none)
uniform float spec_power = 32.0;
uniform float alpha_cut = -1.0;
// The badges' and emblems' reflection (2026-11-27, user: "the logos / badges not as prominent, as if sunken into the
// model"): their ShaderSettings (Normal.xml badge: SpecularAmount 4, power 128, Fresnel 0.15 .. 1 x (1 - cos)^1.5,
// CubeScale 1; emblem: 1, 75, power 1) make them polished; without it they were matte against the glossy paint. The
// game's Fresnel form as the lamps' (fm3_lamp_game.gdshader): min(max(scale (1 - cos)^power, min), max) x the cube,
// in shade x (1 - StaticEnvLightmapDampner (1 - shadow)).
#include "res://viewer/fm3_livecube.gdshaderinc"
uniform bool refl_on = false;
uniform float fresnel_min = 0.15;
uniform float fresnel_max = 1.0;
uniform float fresnel_scale = 1.0;
uniform float fresnel_power = 1.5;
uniform float cube_scale = 1.0;
uniform float env_damp = 0.5;
uniform vec3 env_fallback = vec3(0.45, 0.52, 0.56);
uniform samplerCube env_cube : filter_linear_mipmap;
uniform bool has_env = false;
uniform vec3 env_flip = vec3(1.0, 1.0, -1.0);
uniform float static_cube_gain = 1.0;
// The wheels' rims (2026-12-13, shaders_v11 container 119, ShaderSettings <rim>, <inner_rim>, ...): the same light at PaintScale, the
// reflection added in full (the paint's way, not traded against the lit colour), the sky by the normal (no baked pair there)
uniform bool rim = false;
uniform float paint_scale = 1.0;
// (measured on the cars ahead on Catalunya: the rims' lit part 183/191/189 at 1, the game's 127/134/136)
uniform float rim_gain = 0.7;
varying vec3 v_env;
varying float v_f;

varying vec3 base_gamma;
varying vec2 env_ab;
varying vec2 v_ab;  // (the pair used: a varying set in vertex() may not be set again)

vec3 to_linear(vec3 c) {
	c = max(c, vec3(0.0));
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

// the track's light under this car (world_view.gd _shade_update from <scene>_shade.bin, 2026-12-01): the game's
// trackLightmapSampler smoothstep (TrackLightMapParams), min'ed with the shadow on the sun term; 1 = in the open
instance uniform float track_shade = 1.0;
// (2026-12-01) the shade per pixel for the player's car, as the game samples its track lightmap at each pixel's own
// position: a window of the scene's shade map around the car (world_view.gd _shade_px_update); off (z = 0): track_shade
global uniform sampler2D fm3_shade_tex : filter_linear, repeat_disable, hint_default_white;
global uniform vec4 fm3_shade_win;  // window origin x / z (scene metres), 1 / size, 0 = off
global uniform vec2 fm3_shade_dl;  // TrackLightMapParams DarkPoint / LightPoint
varying float v_ts;

float fm3_shade_px(vec3 wp) {
	if (fm3_shade_win.z <= 0.0) {
		return track_shade;
	}
	vec2 uv = (wp.xz - fm3_shade_win.xy) * fm3_shade_win.z;
	if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) {
		return track_shade;
	}
	return smoothstep(fm3_shade_dl.x, fm3_shade_dl.y, texture(fm3_shade_tex, uv).r);
}

void vertex() {
	env_ab = UV2;
}

void fragment() {
	v_ts = fm3_shade_px((INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz);
	vec4 t = texture(albedo_tex, UV);
	base_gamma = t.rgb * albedo_color.rgb * (use_vertex_color ? COLOR.rgb : vec3(1.0));
	ALBEDO = vec3(1.0);
	v_ab = env_ab;
	if (rim) {
		base_gamma *= paint_scale;
		float up = (INV_VIEW_MATRIX * vec4(FRONT_FACING ? NORMAL : -NORMAL, 0.0)).y;
		v_ab = vec2(0.5 + 0.5 * up, 0.5 - 0.5 * up);
	}
	v_env = vec3(0.0);
	v_f = 0.0;
	if (refl_on) {
		vec3 n = FRONT_FACING ? NORMAL : -NORMAL;
		vec3 r = (INV_VIEW_MATRIX * vec4(reflect(-VIEW, n), 0.0)).xyz;
		float cosv = clamp(abs(dot(n, VIEW)), 0.0, 1.0);
		v_f = min(max(fresnel_scale * pow(1.0 - cosv, fresnel_power), fresnel_min), fresnel_max);
		v_env = (has_live ? live_cube(r) : (has_env ? texture(env_cube, r * env_flip).rgb * static_cube_gain : env_fallback)) * cube_scale * v_f;
	}
	if (alpha_cut >= 0.0) {
		ALPHA = t.a * albedo_color.a;
		ALPHA_SCISSOR_THRESHOLD = alpha_cut;
	}
}

void light() {
	if (LIGHT_IS_DIRECTIONAL) {
		vec3 amb = max(sh_top * v_ab.x + sh_bottom * v_ab.y, vec3(0.0));
		float o2w = max(sun_sh.x + sun_sh.y * dot(NORMAL, LIGHT), 0.0);
		float x = clamp((o2w * sh_dir.r - (sh_transition - sh_transition_width)) / (2.0 * sh_transition_width), 0.0, 1.0);
		float sh = min(v_ts, max(ATTENUATION, min_shadow));
		vec3 lit = amb + sh_dir * o2w * x * x * (3.0 - 2.0 * x) * sh;
		float rl = max(dot(reflect(-LIGHT, NORMAL), VIEW), 0.0);
		vec3 spec = sh_dir * pow(rl, spec_power) * spec_amount * sh;
		vec3 refl = v_env * (1.0 - env_damp * (1.0 - sh));
		DIFFUSE_LIGHT += to_linear((base_gamma * lit * (rim ? 1.0 : 1.0 - v_f) + spec + refl) * (rim ? rim_gain : 1.0));
	}
}
