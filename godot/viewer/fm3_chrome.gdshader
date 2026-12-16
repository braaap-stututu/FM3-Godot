// FM3's car chrome (2026-12-13, disassembled: shaders_v11 container 63, ShaderSettings <chrome>, <chrome_2>, <badge_chrome>,
// <chrome_rim>): mirror faces, exhaust tips, lamp rings, trim. No texture, no Fresnel: the reflected cube itself, in gamma space,
//   cube x CubeScale x max(shadow, ChromeMaxReflectionShadowAmt 0.5) x lerp(1, 0.65 hl^2, k) x lerp(1, sky light + D, k),
//   k = ChromeUseSHLerp, hl = N.L / 2 + 0.5 (chrome facing away from the sun is dark),
//   D = lerp(sun light, max(half-Lambert squared, MinDiffuse), UseDiffuseInsteadOfSH)  (ChromeDiffuseScale 0). Until then Godot's metal at a quarter
// of its colour: near-black mirror faces and lamp rings on the other cars.
shader_type spatial;
render_mode cull_disabled, ambient_light_disabled, specular_disabled;

#include "res://viewer/fm3_livecube.gdshaderinc"
uniform float cube_scale = 1.0;
uniform float sh_lerp = 1.0;
uniform float refl_shadow = 0.5;
uniform float min_diffuse = 2.0;
uniform float use_diffuse = 0.5;
// (2026-12-16) ChromeDiffuseScale (0 in the game's settings, as this file's header says) on the diffuse term D, and a measured gain:
// frozen chase pictures, Sebring and Silverstone, chrome tiles (12 px, alignment-tolerant) against the game's: ours 63 / 72 vs 50 / 52
// before, 51 / 55 now; |tile - game| 20 / 21 -> 10 / 7. (The shader's branches defeat our translator: the true cause is not read.)
// world_view.gd FM3_CHROME_GAIN / FM3_CHROME_SET=diffuse_scale=1 for the old look.
uniform float diffuse_scale = 0.0;
uniform float gain = 0.5;
uniform vec3 env_fallback = vec3(0.45, 0.52, 0.56);
uniform samplerCube env_cube : filter_linear_mipmap;
uniform bool has_env = false;
uniform vec3 env_flip = vec3(1.0, 1.0, -1.0);
uniform float static_cube_gain = 1.0;
uniform vec3 sh_top = vec3(0.33, 0.34, 0.36);
uniform vec3 sh_bottom = vec3(0.0);
uniform vec3 sh_dir = vec3(0.78, 0.76, 0.73);
uniform vec2 sun_sh = vec2(0.375, 0.541);
uniform bool has_ab = true;  // (the vertex's baked sky pair in UV2; without it, as on the wheels, by the normal)
instance uniform float track_shade = 1.0;
varying vec2 env_ab;
varying vec2 v_ab;  // (the pair used: a varying set in vertex() may not be set again)
varying vec3 v_env;

vec3 to_linear(vec3 c) {
	c = max(c, vec3(0.0));
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

void vertex() {
	env_ab = UV2;
}

void fragment() {
	vec3 n = FRONT_FACING ? NORMAL : -NORMAL;
	vec3 r = (INV_VIEW_MATRIX * vec4(reflect(-VIEW, n), 0.0)).xyz;
	v_ab = env_ab;
	if (!has_ab) {
		float up = (INV_VIEW_MATRIX * vec4(n, 0.0)).y;
		v_ab = vec2(0.5 + 0.5 * up, 0.5 - 0.5 * up);
	}
	v_env = (has_live ? live_cube(r) : (has_env ? texture(env_cube, r * env_flip).rgb * static_cube_gain : env_fallback)) * cube_scale * gain;
	ALBEDO = vec3(1.0);
}

void light() {
	if (LIGHT_IS_DIRECTIONAL) {
		vec3 amb = max(sh_top * v_ab.x + sh_bottom * v_ab.y, vec3(0.0));
		float o2w = max(sun_sh.x + sun_sh.y * dot(NORMAL, LIGHT), 0.0);
		float hl = 0.5 + 0.5 * dot(NORMAL, LIGHT);
		float sh = min(track_shade, ATTENUATION);
		DIFFUSE_LIGHT += to_linear(min(v_env * max(sh, refl_shadow) * mix(1.0, 0.65 * hl * hl, sh_lerp) * mix(vec3(1.0), amb + diffuse_scale * mix(o2w * sh_dir, vec3(max(hl * hl, min_diffuse)), use_diffuse), sh_lerp), vec3(1.0)));
	}
}
